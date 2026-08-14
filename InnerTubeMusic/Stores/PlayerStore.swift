import AVFoundation
import Combine
import MediaPlayer
import OSLog
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

private enum PlaybackPreparationError: LocalizedError {
    case invalidStream
    case candidatesRejected
    case httpStatus(client: String, status: Int)
    case emptyResponse(client: String)

    var errorDescription: String? {
        switch self {
        case .invalidStream:
            "YouTube did not return a playable HLS or MP4 audio stream."
        case .candidatesRejected:
            "YouTube did not provide a stream that passed playback verification. Try this song again in a moment."
        case .httpStatus(let client, let status):
            "YouTube \(client) streaming was rejected with HTTP status \(status)."
        case .emptyResponse(let client):
            "YouTube \(client) returned an empty media response."
        }
    }

}

private struct PlaybackSource {
    let url: URL
    let mimeType: String
    let audioQualityLabel: String?
    let bitrate: Int
    let headers: [String: String]
    let delivery: AudioStream.Delivery
    let contentLength: Int64
    let duration: Double
}

private struct CachedPlaybackSource {
    let source: PlaybackSource
    let cachedAt: Date
    let cachedPrefix: Data?
}

private struct InFlightPlaybackSource {
    let id: UUID
    let generation: Int
    let task: Task<PlaybackSource, Error>
}

private struct PreparedPlayback {
    let source: PlaybackSource
    let cachedPrefix: Data?
}

private struct ActivePlaybackDiagnostics {
    let delivery: AudioStream.Delivery
    let mimeType: String
    let bitrate: Int
    let contentLength: Int64
    let cachedPrefixByteCount: Int
}

private struct HLSReference {
    let url: URL
    let isPlaylist: Bool
    let byteRange: ClosedRange<Int64>?
}

enum PlaybackPreferenceContext: Equatable {
    case intentional
    case homeGenerated
}

@MainActor
final class PlaybackProgressState: ObservableObject {
    @Published fileprivate(set) var elapsed: Double = 0
    @Published fileprivate(set) var duration: Double = 0
}

@MainActor
final class PlayerStore: ObservableObject {
    private static let maximumDisplayedQueueTrackCount = 30
    private static let maximumPrefetchedTrackCount = 1
    private static let automaticPlaybackRetryDelays: [UInt64] = [
        1_000_000_000,
        2_000_000_000,
        4_000_000_000
    ]
    private static let audioSessionActivationRetryDelays: [UInt64] = [
        250_000_000,
        500_000_000,
        1_000_000_000,
        2_000_000_000,
        4_000_000_000,
        8_000_000_000
    ]
    private static let foregroundProgressInterval = 0.1
    private static let backgroundProgressInterval = 1.0
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "Playback"
    )

    @Published private(set) var currentTrack: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var audioQualityLabel: String?
    @Published private(set) var volume: Double = 1
    @Published private(set) var vocalMixPhase = VocalMixSupport.inactivePhase
    @Published private(set) var vocalLevel: Double = 1
    @Published private(set) var displayedQueueTracks: [Track] = []
    @Published private(set) var automixTrackIDs: Set<String> = []
    @Published private(set) var isLoadingAutomix = false
    @Published var errorMessage: String?

    let progress = PlaybackProgressState()
    var elapsed: Double { progress.elapsed }
    var duration: Double { progress.duration }

    var nonAutomixQueueTrackCount: Int {
        guard let currentTrackID = currentTrack?.id else { return 0 }
        return displayedQueueTracks.lazy
            .filter {
                $0.id == currentTrackID || !self.automixTrackIDs.contains($0.id)
            }
            .count
    }

    var upcomingAutomixTrackCount: Int {
        queue.currentAndUpcomingTracks
            .dropFirst()
            .lazy
            .filter { self.automixTrackIDs.contains($0.id) }
            .count
    }

    var canShuffleUpcomingQueueTracks: Bool {
        queue.currentAndUpcomingTracks
            .dropFirst()
            .lazy
            .filter { !self.automixTrackIDs.contains($0.id) }
            .prefix(2)
            .count == 2
    }

    private let youtube: YouTubeService
    private let lyrics: LyricsStore
    private let listeningHistory: ListeningHistoryStore
    private let playbackHabits: PlaybackHabitStore
    private let settings: AppSettingsStore
    private let mediaSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()
    private let artworkSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()
    private let player = AVPlayer()
    private var queue = PlaybackQueue()
    private var homeGeneratedTrackIDs = Set<String>()
    private var timeObserver: Any?
    private var timeObserverID = UUID()
    private var playerObservers: Set<AnyCancellable> = []
    private var itemObservers: Set<AnyCancellable> = []
    private var notificationObservers: [NSObjectProtocol] = []
    private var preparationTask: Task<Void, Never>?
    private var playbackRetryTask: Task<Void, Never>?
    private var automaticPlaybackRetryCount = 0
    private var consecutiveAutomixPlaybackFailureCount = 0
    private var recommendationTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var prefetchTaskID = UUID()
    private var prefixCacheRevision = 0
    private var prefetchTrackID: String?
    private var prefetchTracks: [Track] = []
    private var prefetchAttemptedTrackIDs: Set<String> = []
    private var cachedPlaybackSources: [String: CachedPlaybackSource] = [:]
    private var inFlightPlaybackSources: [String: InFlightPlaybackSource] = [:]
    private var playbackCacheGeneration = 0
    private var activeResourceLoader: ProgressiveMediaResourceLoader?
    private var activePlaybackDiagnostics: ActivePlaybackDiagnostics?
    private var playbackRequestID = UUID()
    private var recommendationRequestID = UUID()
    private var queueStructureRevision = 0
    private var boundaryWaitingTrackID: String?
    private var displayedQueueStartIndex = 0
    private var seenTrackIDs: Set<String> = []
    private var exhaustedAutomixProfileKey: String?
    private var automixSelectionSession: AutomixSelectionSession?
    private var automixCandidateBuffer: [AutomixCandidate] = []
    private var automixRemoteSessionID: String?
    private var automixRemoteHasContinuation = false
    private var automixRemoteNativeRankOffset = 0
    private var automixRemoteContinuationDepthOffset = 0
    private var automixSelectionProfileKey: String?
    private var automixPreferredSeedID: String?
    private var automixUnproductivePageCount = 0
    private var automixMaximumNativeRank = 0
    private var automixMaximumContinuationDepth = 0
    private var automixNearBoundaryRetryTrackID: String?
    private var prefetchNearBoundaryRetryKey: String?
    private var wantsPlayback = false
    private var resolvedPlaybackDuration: Double = 0
    private var didEmitPlaybackReadyHaptic = false
    private var didEmitPlaybackFailureHaptic = false
    private var queueTransitionStartedAt: TimeInterval?
    private var listeningSession = ListeningSessionTracker()
    private var playbackHabitSessionID = UUID()
    private var playbackHabitID = UUID()
    private var resolvedPlaybackHabitIDs: Set<UUID> = []
    private var listeningSeekRequestID = UUID()
    private var activeHandsetPresentationIDs: Set<UUID> = []
    private var visibleProgressPresentationIDs: Set<UUID> = []
    private var lyricsLoadTask: Task<Void, Never>?
    private var lyricsLoadTrackID: String?
    private var artworkTask: Task<Void, Never>?
    private var nowPlayingArtwork: MPMediaItemArtwork?
#if os(iOS)
    private var isAudioSessionInterrupted = false
    private var playbackRequestedDuringAudioInterruption = false
    private var needsAudioSessionActivationRetry = false
    private var audioSessionActivationRetryTask: Task<Void, Never>?
    private var audioSessionActivationRetryCount = 0
    private var bufferedVocalMixPlayer: BufferedVocalMixPlayer?
    private var vocalMixPreparationTask: Task<Void, Never>?
    private var vocalMixProgressTask: Task<Void, Never>?
    private var vocalMixRequestID = UUID()
    private var vocalMixTrackID: String?
    private var vocalMixSource: VocalMixMediaSource?
    private var vocalMixResumePosition: Double = 0
    private var vocalMixSeekInFlight = false
    private var lastReducedVocalLevel: Double = 0.15
#endif
    private var activePreparedPlayback: PreparedPlayback?
    private let artworkCache: NSCache<NSString, MPMediaItemArtwork> = {
        let cache = NSCache<NSString, MPMediaItemArtwork>()
        cache.countLimit = 8
        return cache
    }()
    private let prefixCache = PlaybackPrefixCache(
        directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("InnerTubeMusicPlayback", isDirectory: true)
            .appendingPathComponent("QueuePrefixes", isDirectory: true)
    )

    init(
        youtube: YouTubeService,
        lyrics: LyricsStore,
        listeningHistory: ListeningHistoryStore,
        playbackHabits: PlaybackHabitStore,
        settings: AppSettingsStore
    ) {
        self.youtube = youtube
        self.lyrics = lyrics
        self.listeningHistory = listeningHistory
        self.playbackHabits = playbackHabits
        self.settings = settings
        // Playback sources require app-owned headers or a custom resource
        // loader. Keep AVPlayer on-device so AirPlay routes rendered audio
        // instead of asking the receiver to open those sources itself.
        player.allowsExternalPlayback = false
        clearOrphanedPlaybackFiles()
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeSettings()
    }

    deinit {
        if let automixRemoteSessionID {
            let youtube = youtube
            Task { @MainActor in
                try? await youtube.endAutomixSession(sessionID: automixRemoteSessionID)
            }
        }
        preparationTask?.cancel()
        playbackRetryTask?.cancel()
        recommendationTask?.cancel()
        prefetchTask?.cancel()
        inFlightPlaybackSources.values.forEach { $0.task.cancel() }
        lyricsLoadTask?.cancel()
        artworkTask?.cancel()
#if os(iOS)
        audioSessionActivationRetryTask?.cancel()
        vocalMixPreparationTask?.cancel()
        vocalMixProgressTask?.cancel()
#endif
        activeResourceLoader?.invalidate()
        mediaSession.invalidateAndCancel()
        artworkSession.invalidateAndCancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Keeps UI-rate work out of background audio playback. Lyrics, one-track
    /// queue preparation, current-track streaming, and remote commands remain
    /// active while presentation-only work waits for a visible scene.
    func setPresentationActive(_ isActive: Bool, for presentationID: UUID) {
        let wasActive = isHandsetPresentationActive
        if isActive {
            activeHandsetPresentationIDs.insert(presentationID)
        } else {
            activeHandsetPresentationIDs.remove(presentationID)
        }
        let isNowActive = isHandsetPresentationActive
        guard wasActive != isNowActive else { return }

        if !isNowActive {
            // Re-anchor lock-screen elapsed time once. MediaPlayer advances it
            // from this value and the playback rate without periodic writes.
            updateNowPlaying()
        }

        installTimeObserver()

        if isNowActive {
            samplePlaybackProgress(
                at: currentPlaybackTime(),
                publishesUI: shouldPublishPlaybackProgress
            )
            loadLyricsForCurrentTrackIfNeeded()
            synchronizeQueuePrefetch()
            ensureAutomixTail()
        }
    }

    func setProgressPresentationVisible(_ isVisible: Bool, for presentationID: UUID) {
        let wasVisible = isProgressPresentationVisible
        if isVisible {
            visibleProgressPresentationIDs.insert(presentationID)
        } else {
            visibleProgressPresentationIDs.remove(presentationID)
        }
        guard wasVisible != isProgressPresentationVisible else { return }
        installTimeObserver()
        if shouldPublishPlaybackProgress {
            samplePlaybackProgress(at: currentPlaybackTime(), publishesUI: true)
        }
    }

    private var shouldPublishPlaybackProgress: Bool {
        isHandsetPresentationActive && isProgressPresentationVisible
    }

    private var isHandsetPresentationActive: Bool {
        !activeHandsetPresentationIDs.isEmpty
    }

    private var isProgressPresentationVisible: Bool {
        !visibleProgressPresentationIDs.isEmpty
    }

    private func loadLyricsForCurrentTrackIfNeeded() {
        guard let currentTrack else { return }
        guard lyricsLoadTrackID != currentTrack.id else { return }

        lyricsLoadTask?.cancel()
        let trackID = currentTrack.id
        lyricsLoadTrackID = trackID
        let lyrics = lyrics
        lyricsLoadTask = Task { [weak self] in
            await lyrics.load(currentTrack)
            guard let self, lyricsLoadTrackID == trackID else { return }
            lyricsLoadTask = nil
            lyricsLoadTrackID = nil
        }
    }

    func play(
        _ track: Track,
        in tracks: [Track]? = nil,
        preferenceContext: PlaybackPreferenceContext = .intentional,
        intentionalTrackID: String? = nil
    ) {
        creditPlaybackThroughCurrentTimeIfNeeded()
        recordManualDepartureFromCurrentTrack()
        cancelRecommendationRequest()
        resetAutomixSelectionState()
        queueStructureRevision += 1
        automixTrackIDs.removeAll()
        queue.select(track, from: tracks)
        homeGeneratedTrackIDs = preferenceContext == .homeGenerated
            ? Set(queue.tracks.map(\.id))
            : []
        if let intentionalTrackID {
            homeGeneratedTrackIDs.remove(intentionalTrackID)
        }
        seenTrackIDs = Set(queue.tracks.map(\.id))
        exhaustedAutomixProfileKey = nil
        automixPreferredSeedID = track.id
        playbackHabitSessionID = UUID()
        playbackHabitID = UUID()
        resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
        consecutiveAutomixPlaybackFailureCount = 0
        listeningSession.begin(trackID: track.id)
        recordPlaybackHabit(.intentionalSelection, for: track)
        startPlayback(track)
        publishQueue()
        ensureAutomixTail()
    }

    private func startPlayback(
        _ track: Track,
        automaticRetryPosition: Double? = nil
    ) {
#if os(iOS)
        cancelAudioSessionActivationRetry(resetAttemptCount: true)
        resetVocalMixForTrackChange()
#endif
        let isAutomaticRetry = automaticRetryPosition != nil
        if !isAutomaticRetry {
            cancelAutomaticPlaybackRetry(resetAttemptCount: true)
        }
        preparationTask?.cancel()
        preparationTask = nil
        automixNearBoundaryRetryTrackID = nil
        prefetchNearBoundaryRetryKey = nil
        playbackRequestID = UUID()
        let requestID = playbackRequestID
        listeningSeekRequestID = UUID()
        listeningSession.rebaseline()
        boundaryWaitingTrackID = nil

        player.pause()
        player.replaceCurrentItem(with: nil)
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        activePlaybackDiagnostics = nil
        activePreparedPlayback = nil
        itemObservers.removeAll()

        currentTrack = track
        loadLyricsForCurrentTrackIfNeeded()
        progress.elapsed = automaticRetryPosition ?? 0
        resolvedPlaybackDuration = 0
        if !isAutomaticRetry {
            audioQualityLabel = nil
            didEmitPlaybackReadyHaptic = false
            didEmitPlaybackFailureHaptic = false
            progress.duration = track.playbackDuration(mediaDuration: 0)
        }
        isLoading = true
        isPlaying = false
        wantsPlayback = true
        errorMessage = nil
        if !isAutomaticRetry {
            artworkTask?.cancel()
            artworkTask = nil
            nowPlayingArtwork = artworkCache.object(forKey: track.id as NSString)
        }
        updateNowPlaying()
        if !isAutomaticRetry {
            loadNowPlayingArtwork(for: track)
        }

        if let cachedPlayback = cachedPlaybackIfUsable(for: track.id) {
            Self.logger.info(
                "Queue playback cache hit for \(track.id, privacy: .public); prefix=\(cachedPlayback.cachedPrefix?.count ?? 0, privacy: .public) bytes"
            )
            installPreparedPlayback(
                cachedPlayback,
                for: track,
                automaticRetryPosition: automaticRetryPosition
            )
            return
        }

        Self.logger.info("Queue playback cache miss for \(track.id, privacy: .public)")
        preparationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let preparedPlayback = try await resolvePlayback(for: track.id)
                try Task.checkCancellation()

                guard playbackRequestID == requestID else { return }
                installPreparedPlayback(
                    preparedPlayback,
                    for: track,
                    automaticRetryPosition: automaticRetryPosition
                )
            } catch is CancellationError {
            } catch {
                guard playbackRequestID == requestID else { return }
                preparationTask = nil
                if scheduleAutomaticPlaybackRetry(after: error, for: track) {
                    return
                }
                recordExhaustedPlaybackFailure(for: track)
                AppErrorReporter.record(
                    error,
                    source: "Playback",
                    message: "Unable to prepare the selected track.",
                    details: "Track ID: \(track.id)"
                )
                if advancePastFailedAutomixTrack(track) {
                    return
                }
                queueTransitionStartedAt = nil
                isLoading = false
                isPlaying = false
                wantsPlayback = false
                errorMessage = error.localizedDescription
                emitPlaybackFailureHaptic()
                updateNowPlaying()
            }
        }
    }

    private func installPreparedPlayback(
        _ preparedPlayback: PreparedPlayback,
        for track: Track,
        automaticRetryPosition: Double?
    ) {
        let source = preparedPlayback.source
        activePreparedPlayback = preparedPlayback
        audioQualityLabel = source.audioQualityLabel
        activePlaybackDiagnostics = ActivePlaybackDiagnostics(
            delivery: source.delivery,
            mimeType: source.mimeType,
            bitrate: source.bitrate,
            contentLength: source.contentLength,
            cachedPrefixByteCount: preparedPlayback.cachedPrefix?.count ?? 0
        )

        let asset: AVURLAsset
        if source.delivery == .progressive {
            let resourceLoader = ProgressiveMediaResourceLoader(
                sourceURL: source.url,
                headers: source.headers,
                contentLength: source.contentLength,
                cachedPrefix: preparedPlayback.cachedPrefix
            )
            asset = resourceLoader.makeAsset(mimeType: source.mimeType)
            activeResourceLoader = resourceLoader
            player.automaticallyWaitsToMinimizeStalling = false
        } else {
            asset = AVURLAsset(
                url: source.url,
                options: [
                    AVURLAssetOverrideMIMETypeKey: source.mimeType,
                    "AVURLAssetHTTPHeaderFieldsKey": source.headers
                ]
            )
            player.automaticallyWaitsToMinimizeStalling = true
        }
        let item = AVPlayerItem(asset: asset)
        resolvedPlaybackDuration = source.duration
        if source.duration.isFinite, source.duration >= 1 {
            let lyrics = lyrics
            Task {
                await lyrics.updateResolvedPlaybackDuration(
                    source.duration,
                    for: track
                )
            }
        }
        let playbackDuration = track.playbackDuration(
            resolvedDuration: source.duration,
            mediaDuration: 0
        )
        if duration != playbackDuration {
            progress.duration = playbackDuration
        }
        if playbackDuration > 0 {
            item.forwardPlaybackEndTime = CMTime(
                seconds: playbackDuration,
                preferredTimescale: 600
            )
        }
        observe(item)
        player.replaceCurrentItem(with: item)
        if let automaticRetryPosition {
            seek(to: automaticRetryPosition)
        }
        preparationTask = nil
        updateNowPlaying()
        requestPlayerPlayback()
    }

    func togglePlayback() {
        guard let currentTrack else { return }
#if os(iOS)
        if isVocalMixEngaged {
            if wantsPlayback {
                creditPlaybackThroughCurrentTimeIfNeeded()
                wantsPlayback = false
                bufferedVocalMixPlayer?.pause()
                isPlaying = false
            } else if duration > 0,
                      currentPlaybackElapsed() >= max(duration - 0.25, 0) {
                wantsPlayback = true
                advanceQueue()
            } else {
                wantsPlayback = true
                requestPlayerPlayback()
            }
            isLoading = false
            updateNowPlaying()
            return
        }
#endif
        if wantsPlayback {
            creditPlaybackThroughCurrentTimeIfNeeded()
            cancelAutomaticPlaybackRetry(resetAttemptCount: false)
            queueTransitionStartedAt = nil
            wantsPlayback = false
            boundaryWaitingTrackID = nil
            player.pause()
            isLoading = false
        } else if player.currentItem == nil || player.currentItem?.status == .failed {
            retryPlaybackIntentionally(currentTrack)
        } else if duration > 0,
                  currentPlaybackElapsed() >= max(duration - 0.25, 0) {
            wantsPlayback = true
            advanceQueue()
        } else {
            wantsPlayback = true
            requestPlayerPlayback()
        }
        updateNowPlaying()
    }

    func setPlaybackActive(_ shouldPlay: Bool) {
        guard currentTrack != nil, shouldPlay != wantsPlayback else { return }
        togglePlayback()
    }

    func setVolume(_ value: Double) {
        let clampedValue = min(max(value, 0), 1)
        volume = clampedValue
        player.volume = Float(clampedValue)
#if os(iOS)
        bufferedVocalMixPlayer?.setVolume(Float(clampedValue))
#endif
    }

    func toggleVocalMix() {
#if os(iOS)
        guard VocalMixSupport.isAvailable else { return }
        switch vocalMixPhase {
        case .unavailable:
            break
        case .idle, .failed:
            beginVocalMixPreparation()
        case .loadingModel, .buffering:
            cancelVocalMixPreparation(resumeOriginalPlayback: true)
        case .active:
            if vocalLevel < 0.98 {
                lastReducedVocalLevel = vocalLevel
                setVocalLevel(1)
            } else {
                setVocalLevel(lastReducedVocalLevel)
            }
        }
#endif
    }

    func setVocalLevel(_ value: Double) {
#if os(iOS)
        let clampedValue = min(max(value, 0), 1)
        vocalLevel = clampedValue
        bufferedVocalMixPlayer?.setVocalLevel(Float(clampedValue))
#endif
    }

    func commitVocalLevel() {
#if os(iOS)
        if vocalLevel < 0.98 {
            lastReducedVocalLevel = vocalLevel
        }
#endif
    }

#if os(iOS)
    private var isVocalMixPreparing: Bool {
        switch vocalMixPhase {
        case .loadingModel, .buffering:
            true
        case .unavailable, .idle, .active, .failed:
            false
        }
    }

    private var isVocalMixEngaged: Bool {
        isVocalMixPreparing || vocalMixPhase == .active
    }

    private func beginVocalMixPreparation() {
        guard VocalMixSupport.isAvailable else { return }
        guard let track = currentTrack else { return }

        creditPlaybackThroughCurrentTimeIfNeeded()
        let startTime = currentPlaybackElapsed()
        vocalMixResumePosition = startTime
        vocalMixSeekInFlight = false
        vocalMixPhase = .loadingModel(
            progress: 0,
            status: "Finding a separable stream"
        )
        vocalLevel = lastReducedVocalLevel
        player.pause()
        isPlaying = false
        isLoading = false
        updateNowPlaying()

        vocalMixPreparationTask?.cancel()
        let requestID = UUID()
        vocalMixRequestID = requestID
        vocalMixTrackID = track.id
        vocalMixPreparationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let preparedPlayback: PreparedPlayback
                if let activePreparedPlayback,
                   activePreparedPlayback.source.delivery == .progressive {
                    preparedPlayback = activePreparedPlayback
                } else {
                    let source = try await resolveProgressiveStream(for: track.id)
                    try Task.checkCancellation()
                    preparedPlayback = PreparedPlayback(source: source, cachedPrefix: nil)
                }

                guard vocalMixRequestID == requestID,
                      currentTrack?.id == track.id else { return }
                let source = VocalMixMediaSource(
                    sourceURL: preparedPlayback.source.url,
                    mimeType: preparedPlayback.source.mimeType,
                    headers: preparedPlayback.source.headers,
                    contentLength: preparedPlayback.source.contentLength,
                    duration: preparedPlayback.source.duration > 0
                        ? preparedPlayback.source.duration
                        : duration,
                    cachedPrefix: preparedPlayback.cachedPrefix
                )
                vocalMixSource = source
                vocalMixPreparationTask = nil
                prepareVocalMixRenderer(source: source, startTime: startTime)
            } catch is CancellationError {
            } catch {
                guard vocalMixRequestID == requestID,
                      currentTrack?.id == track.id else { return }
                vocalMixPreparationTask = nil
                failVocalMix(
                    message: error.localizedDescription,
                    resumeOriginalPlayback: true
                )
            }
        }
    }

    private func prepareVocalMixRenderer(
        source: VocalMixMediaSource,
        startTime: Double
    ) {
        guard VocalMixSupport.isAvailable else {
            failVocalMix(
                message: VocalMixSupport.unavailableReason,
                resumeOriginalPlayback: true
            )
            return
        }

        vocalMixPreparationTask?.cancel()
        vocalMixProgressTask?.cancel()
        vocalMixProgressTask = nil

        let requestID = UUID()
        vocalMixRequestID = requestID
        vocalMixResumePosition = startTime
        vocalMixPhase = .loadingModel(progress: 0, status: "Loading vocal model")
        isPlaying = false
        isLoading = false

        let renderer = bufferedVocalMixPlayer ?? BufferedVocalMixPlayer()
        renderer.eventHandler = { [weak self, weak renderer] event in
            guard let self, let renderer else { return }
            self.handleVocalMixEvent(
                event,
                renderer: renderer,
                requestID: requestID
            )
        }
        bufferedVocalMixPlayer = renderer
        renderer.prepare(
            source: source,
            startTime: startTime,
            vocalLevel: Float(vocalLevel),
            masterVolume: Float(volume),
            shouldPlay: wantsPlayback && !isAudioSessionInterrupted
        )
    }

    private func handleVocalMixEvent(
        _ event: BufferedVocalMixPlayer.Event,
        renderer: BufferedVocalMixPlayer,
        requestID: UUID
    ) {
        guard vocalMixRequestID == requestID,
              bufferedVocalMixPlayer === renderer,
              currentTrack?.id == vocalMixTrackID else { return }

        switch event {
        case .loadingModel(let progress, let status):
            vocalMixPhase = .loadingModel(progress: progress, status: status)
        case .buffering(let bufferedSeconds, let targetSeconds):
            vocalMixPhase = .buffering(
                bufferedSeconds: bufferedSeconds,
                targetSeconds: targetSeconds
            )
        case .ready:
            vocalMixPhase = .active
            isPlaying = renderer.isPlaying
            isLoading = false
            if vocalMixSeekInFlight {
                listeningSession.endSeek(at: renderer.currentTime)
                vocalMixSeekInFlight = false
            } else {
                listeningSession.rebaseline()
            }
            startVocalMixProgressUpdates(requestID: requestID)
            if renderer.isPlaying {
                startSpeculativePrefetchIfNeeded()
                ensureAutomixTail()
            }
            AppHaptics.success()
            updateNowPlaying()
        case .finished:
            isPlaying = false
            samplePlaybackProgress(
                at: CMTime(seconds: renderer.currentTime, preferredTimescale: 600),
                publishesUI: true,
                isPlayingOverride: true
            )
            completeCurrentPlaybackNaturally()
        case .failed(let message):
            failVocalMix(message: message, resumeOriginalPlayback: true)
        }
    }

    private func startVocalMixProgressUpdates(requestID: UUID) {
        vocalMixProgressTask?.cancel()
        vocalMixProgressTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self,
                      self.vocalMixRequestID == requestID,
                      case .active = self.vocalMixPhase,
                      let renderer = self.bufferedVocalMixPlayer else { return }
                self.samplePlaybackProgress(
                    at: CMTime(seconds: renderer.currentTime, preferredTimescale: 600),
                    publishesUI: self.shouldPublishPlaybackProgress,
                    isPlayingOverride: renderer.isPlaying,
                    allowsContinuityRetry: true
                )
                self.isPlaying = renderer.isPlaying
                let delay = self.shouldPublishPlaybackProgress
                    ? UInt64(Self.foregroundProgressInterval * 1_000_000_000)
                    : UInt64(Self.backgroundProgressInterval * 1_000_000_000)
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
            }
        }
    }

    private func cancelVocalMixPreparation(resumeOriginalPlayback: Bool) {
        let resumeTime = max(
            bufferedVocalMixPlayer?.currentTime ?? vocalMixResumePosition,
            0
        )
        vocalMixRequestID = UUID()
        vocalMixPreparationTask?.cancel()
        vocalMixPreparationTask = nil
        vocalMixProgressTask?.cancel()
        vocalMixProgressTask = nil
        bufferedVocalMixPlayer?.stop()
        bufferedVocalMixPlayer = nil
        vocalMixTrackID = nil
        vocalMixSource = nil
        if vocalMixSeekInFlight {
            listeningSession.endSeek(at: resumeTime)
        }
        vocalMixSeekInFlight = false
        vocalMixPhase = VocalMixSupport.inactivePhase
        vocalLevel = 1
        isPlaying = false
        seekOriginalPlayer(
            to: resumeTime,
            resumePlayback: resumeOriginalPlayback && wantsPlayback
        )
    }

    private func failVocalMix(message: String, resumeOriginalPlayback: Bool) {
        let resumeTime = max(
            bufferedVocalMixPlayer?.currentTime ?? vocalMixResumePosition,
            0
        )
        vocalMixRequestID = UUID()
        vocalMixPreparationTask?.cancel()
        vocalMixPreparationTask = nil
        vocalMixProgressTask?.cancel()
        vocalMixProgressTask = nil
        bufferedVocalMixPlayer?.stop()
        bufferedVocalMixPlayer = nil
        vocalMixTrackID = nil
        vocalMixSource = nil
        if vocalMixSeekInFlight {
            listeningSession.endSeek(at: resumeTime)
        }
        vocalMixSeekInFlight = false
        vocalMixPhase = VocalMixSupport.isAvailable
            ? .failed(message: message)
            : .unavailable
        vocalLevel = 1
        isPlaying = false
        seekOriginalPlayer(
            to: resumeTime,
            resumePlayback: resumeOriginalPlayback && wantsPlayback
        )
    }

    private func seekOriginalPlayer(to seconds: Double, resumePlayback: Bool) {
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.samplePlaybackProgress(
                    at: self.player.currentTime(),
                    publishesUI: true
                )
                if resumePlayback {
                    self.requestPlayerPlayback()
                } else {
                    self.updateNowPlaying()
                }
            }
        }
    }

    private func resetVocalMixForTrackChange() {
        vocalMixRequestID = UUID()
        vocalMixPreparationTask?.cancel()
        vocalMixPreparationTask = nil
        vocalMixProgressTask?.cancel()
        vocalMixProgressTask = nil
        bufferedVocalMixPlayer?.stop()
        bufferedVocalMixPlayer = nil
        vocalMixTrackID = nil
        vocalMixSource = nil
        vocalMixSeekInFlight = false
        vocalMixResumePosition = 0
        vocalMixPhase = VocalMixSupport.inactivePhase
        vocalLevel = 1
    }
#endif

    func companionPlaybackSnapshot() -> (elapsed: Double, duration: Double) {
        playbackSnapshot()
    }

    func seek(to seconds: Double) {
        let target = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
#if os(iOS)
        if case .active = vocalMixPhase, let source = vocalMixSource {
            creditPlaybackThroughCurrentTimeIfNeeded()
            listeningSession.beginSeek()
            vocalMixSeekInFlight = true
            progress.elapsed = target
            vocalMixResumePosition = target
            prepareVocalMixRenderer(source: source, startTime: target)
            updateNowPlaying()
            return
        }
        if isVocalMixPreparing {
            resetVocalMixForTrackChange()
        }
#endif
        let requestID = UUID()
        let trackID = currentTrack?.id
        creditPlaybackThroughCurrentTimeIfNeeded()
        listeningSeekRequestID = requestID
        listeningSession.beginSeek()
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor in
                guard let self,
                      self.listeningSeekRequestID == requestID,
                      self.currentTrack?.id == trackID,
                      self.listeningSession.trackID == trackID else { return }
                if finished {
                    let currentTime = self.player.currentTime()
                    self.listeningSession.endSeek(at: currentTime.seconds)
                    self.samplePlaybackProgress(
                        at: currentTime,
                        publishesUI: self.shouldPublishPlaybackProgress
                    )
                    self.updateNowPlaying()
                } else {
                    // A superseded or failed seek must not leave listen tracking
                    // permanently suspended for the rest of the song.
                    self.listeningSession.rebaseline()
                }
            }
        }
    }

    private func retryPlaybackIntentionally(_ track: Track) {
        playbackHabitID = UUID()
        resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
        consecutiveAutomixPlaybackFailureCount = 0
        listeningSession.begin(trackID: track.id)
        recordPlaybackHabit(.intentionalSelection, for: track)
        startPlayback(track)
    }

    func addToQueue(_ track: Track) {
        guard let currentTrack else {
            play(track)
            return
        }

        let shouldAdvanceFromBoundary = boundaryWaitingTrackID == currentTrack.id && wantsPlayback
        guard queue.enqueue(track, beforeTrackIDs: automixTrackIDs) else { return }

        queueStructureRevision += 1
        cancelRecommendationRequest()
        resetAutomixSelectionState(clearPreferredSeed: false)
        exhaustedAutomixProfileKey = nil
        seenTrackIDs.insert(track.id)
        publishQueue()

        if shouldAdvanceFromBoundary {
            advanceQueue()
        } else {
            ensureAutomixTail()
        }
    }

    func playDisplayedQueueTrack(at index: Int) {
        guard displayedQueueTracks.indices.contains(index),
              currentTrack != nil else { return }

        let queueIndex = displayedQueueStartIndex + index
        guard queue.tracks.indices.contains(queueIndex),
              queue.tracks[queueIndex].id == displayedQueueTracks[index].id else { return }

        if queueIndex == queue.currentIndex {
            if !wantsPlayback {
                togglePlayback()
            }
            return
        }

        guard let selectedTrack = queue.selectTrack(at: queueIndex) else { return }
        playQueuedTrack(selectedTrack, intentional: true)
    }

    func removeDisplayedQueueTracks(at offsets: IndexSet) {
        let queueIndices = IndexSet(offsets.compactMap { offset in
            guard displayedQueueTracks.indices.contains(offset) else { return nil }
            let queueIndex = displayedQueueStartIndex + offset
            guard queue.tracks.indices.contains(queueIndex),
                  queue.tracks[queueIndex].id == displayedQueueTracks[offset].id else { return nil }
            return queueIndex
        })
        let shouldResumePlayback = wantsPlayback
        let result = queue.removeTracks(at: queueIndices)
        guard !result.removedTracks.isEmpty else { return }

        let removedAutomixTracks = result.removedTracks.filter {
            automixTrackIDs.contains($0.id)
        }
        for track in removedAutomixTracks {
            automixSelectionSession?.record(track, outcome: .removed)
            let isCurrent = track.id == currentTrack?.id
            if isCurrent {
                resolvedPlaybackHabitIDs.insert(playbackHabitID)
            }
            let snapshot = isCurrent ? playbackSnapshot() : nil
            recordPlaybackHabit(
                .automixRemoval,
                for: track,
                progress: snapshot?.elapsed,
                duration: snapshot?.duration,
                isAutomix: true,
                playbackID: isCurrent ? playbackHabitID : nil
            )
        }
        if result.removedCurrent,
           let currentTrack,
           !automixTrackIDs.contains(currentTrack.id) {
            recordManualDepartureFromCurrentTrack()
        }

        queueStructureRevision += 1
        cancelRecommendationRequest()
        resetAutomixSelectionState(clearPreferredSeed: false)
        exhaustedAutomixProfileKey = nil
        automixTrackIDs.subtract(result.removedTracks.map(\.id))
        homeGeneratedTrackIDs.subtract(result.removedTracks.map(\.id))

        if result.removedCurrent {
            guard let replacement = result.currentTrack else {
                clearPlayback()
                publishQueue()
                return
            }
            creditPlaybackThroughCurrentTimeIfNeeded()
            playbackHabitID = UUID()
            resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
            listeningSession.begin(trackID: replacement.id)
            startPlayback(replacement)
            if !shouldResumePlayback {
                wantsPlayback = false
                isLoading = false
                updateNowPlaying()
            }
        }

        publishQueue()
        ensureAutomixTail()
    }

    func canReorderDisplayedQueueTrack(at index: Int) -> Bool {
        guard displayedQueueTracks.indices.contains(index),
              let currentTrackID = currentTrack?.id,
              let currentDisplayedIndex = displayedQueueTracks.firstIndex(where: {
                  $0.id == currentTrackID
              }) else {
            return false
        }
        return index > currentDisplayedIndex
            && !automixTrackIDs.contains(displayedQueueTracks[index].id)
    }

    func shuffleUpcomingQueueTracks() {
        guard queue.shuffleUpcoming(excludingTrackIDs: automixTrackIDs) else { return }

        queueStructureRevision += 1
        cancelRecommendationRequest()
        resetAutomixSelectionState(clearPreferredSeed: false)
        exhaustedAutomixProfileKey = nil
        publishQueue()
        ensureAutomixTail()
    }

    @discardableResult
    func reorderDisplayedQueueTrack(_ trackID: String, over targetTrackID: String) -> Bool {
        guard trackID != targetTrackID,
              let sourceDisplayedIndex = displayedQueueTracks.firstIndex(where: {
                  $0.id == trackID
              }),
              let targetDisplayedIndex = displayedQueueTracks.firstIndex(where: {
                  $0.id == targetTrackID
              }),
              canReorderDisplayedQueueTrack(at: sourceDisplayedIndex),
              canReorderDisplayedQueueTrack(at: targetDisplayedIndex),
              !automixTrackIDs.contains(trackID),
              !automixTrackIDs.contains(targetTrackID),
              let currentQueueIndex = queue.currentIndex else {
            return false
        }

        let sourceQueueIndex = displayedQueueStartIndex + sourceDisplayedIndex
        let targetQueueIndex = displayedQueueStartIndex + targetDisplayedIndex
        guard sourceQueueIndex > currentQueueIndex,
              targetQueueIndex > currentQueueIndex else {
            return false
        }

        let sourceOffset = sourceQueueIndex - currentQueueIndex
        var destinationOffset = targetQueueIndex - currentQueueIndex
        if targetQueueIndex > sourceQueueIndex {
            destinationOffset += 1
        }
        queue.moveCurrentAndUpcoming(
            from: IndexSet(integer: sourceOffset),
            to: destinationOffset
        )

        queueStructureRevision += 1
        cancelRecommendationRequest()
        resetAutomixSelectionState(clearPreferredSeed: false)
        exhaustedAutomixProfileKey = nil
        publishQueue()
        ensureAutomixTail()
        return true
    }

    func next() {
        recordManualDepartureFromCurrentTrack()
        wantsPlayback = true
        advanceQueue()
    }

    func previous() {
        guard let currentTrack else { return }
        boundaryWaitingTrackID = nil
        guard currentPlaybackElapsed() <= 4 else {
            creditPlaybackThroughCurrentTimeIfNeeded()
            consecutiveAutomixPlaybackFailureCount = 0
            cancelRecommendationRequest()
            resetAutomixSelectionState()
            automixTrackIDs.remove(currentTrack.id)
            automixPreferredSeedID = currentTrack.id
            exhaustedAutomixProfileKey = nil
            playbackHabitID = UUID()
            resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
            listeningSession.begin(trackID: currentTrack.id)
            recordPlaybackHabit(.intentionalSelection, for: currentTrack)
            seek(to: 0)
            return
        }
        guard let previousTrack = queue.takePrevious(before: currentTrack) else { return }
        playQueuedTrack(previousTrack, intentional: true)
    }

    private func advanceQueue() {
        guard wantsPlayback, let currentTrack else { return }
        if let nextTrack = queue.takeNext(after: currentTrack) {
            playQueuedTrack(nextTrack)
        } else if settings.automixEnabled {
            waitForAutomix(after: currentTrack)
        } else {
            finishAtEndOfQueue()
        }
    }

    private func finishAtEndOfQueue() {
        creditPlaybackThroughCurrentTimeIfNeeded()
        queueTransitionStartedAt = nil
        boundaryWaitingTrackID = nil
        wantsPlayback = false
        isPlaying = false
        isLoading = false
        player.pause()
#if os(iOS)
        bufferedVocalMixPlayer?.pause()
#endif
        updateNowPlaying()
    }

    private func playQueuedTrack(_ track: Track, intentional: Bool = false) {
        creditPlaybackThroughCurrentTimeIfNeeded()
        if intentional {
            recordManualDepartureFromCurrentTrack()
            consecutiveAutomixPlaybackFailureCount = 0
            queueStructureRevision += 1
            cancelRecommendationRequest()
            resetAutomixSelectionState()
            automixTrackIDs.remove(track.id)
            automixPreferredSeedID = track.id
            exhaustedAutomixProfileKey = nil
        }
        playbackHabitID = UUID()
        resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
        listeningSession.begin(trackID: track.id)
        if intentional {
            recordPlaybackHabit(.intentionalSelection, for: track)
        }
        startPlayback(track)
        publishQueue()
        ensureAutomixTail()
    }

    private func waitForAutomix(after seed: Track) {
        creditPlaybackThroughCurrentTimeIfNeeded()
        boundaryWaitingTrackID = seed.id
        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        player.pause()
        isPlaying = false
        isLoading = true
        errorMessage = nil
        updateNowPlaying()
        ensureAutomixTail()
    }

    private func ensureAutomixTail() {
        guard settings.automixEnabled, !displayedQueueTracks.isEmpty else { return }
        let isNeededAtPlaybackBoundary = boundaryWaitingTrackID != nil
        let upcomingTrackCount = queue.currentAndUpcomingTracks.dropFirst().count
        let isNeededForContinuity = wantsPlayback && upcomingTrackCount == 0
        let canFillProactively = isHandsetPresentationActive && isPlaying
        guard isNeededAtPlaybackBoundary || isNeededForContinuity || canFillProactively else {
            return
        }

        // Automix is a low-water-mark operation. Existing regular queue tracks
        // count toward the target just as much as generated tracks do. Locked
        // playback keeps only the single successor required for continuity.
        let targetUpcomingTrackCount = automixUpcomingTarget
        let profileTracks = queue.tracks.filter {
            !automixTrackIDs.contains($0.id)
        }
        let profileKey = automixProfileKey(for: profileTracks)
        var neededCount = max(targetUpcomingTrackCount - upcomingTrackCount, 0)
        guard neededCount > 0,
              !profileTracks.isEmpty else { return }

        prepareAutomixSelectionSession(
            profileTracks: profileTracks,
            profileKey: profileKey
        )

        let bufferedTracks = appendBufferedAutomixCandidates(limit: neededCount)
        if !bufferedTracks.isEmpty {
            publishQueue()
            neededCount = max(
                targetUpcomingTrackCount - queue.currentAndUpcomingTracks.dropFirst().count,
                0
            )
            exhaustedAutomixProfileKey = nil
            if boundaryWaitingTrackID == currentTrack?.id, wantsPlayback {
                boundaryWaitingTrackID = nil
                advanceQueue()
                return
            }
        }

        guard neededCount > 0, recommendationTask == nil else { return }
        if exhaustedAutomixProfileKey == profileKey {
            if boundaryWaitingTrackID == currentTrack?.id {
                finishRecommendationLoading(
                    requestID: recommendationRequestID,
                    error: "Automix reached the end of closely related songs for this queue."
                )
            }
            return
        }

        guard automixRemoteSessionID == nil || automixRemoteHasContinuation else {
            exhaustedAutomixProfileKey = profileKey
            if boundaryWaitingTrackID == currentTrack?.id {
                finishRecommendationLoading(
                    requestID: recommendationRequestID,
                    error: "YouTube Music did not return any more closely related songs."
                )
            }
            return
        }

        let seedTracks = stableAutomixSeedTracks(from: profileTracks)
        requestRecommendations(
            for: profileTracks,
            seedTracks: seedTracks,
            profileKey: profileKey,
            count: neededCount
        )
    }

    private func prepareAutomixSelectionSession(
        profileTracks: [Track],
        profileKey: String
    ) {
        guard automixSelectionProfileKey != profileKey || automixSelectionSession == nil else {
            return
        }

        resetAutomixSelectionState(clearPreferredSeed: false)
        automixSelectionProfileKey = profileKey
        let playHistoryTracks = automixHistoryTracks()
        // Generated tracks sit after the explicit queue. Preserve the actual
        // ordered tail across a reset so the next refill cannot repeat an
        // artist or album beside recommendations that are already queued.
        let selectionHistoryTracks = playHistoryTracks + queue.tracks
        automixSelectionSession = AutomixSelectionSession(
            intentTracks: profileTracks,
            historyTracks: selectionHistoryTracks,
            seenTrackIDs: seenTrackIDs,
            configuration: AutomixSelectionConfiguration(
                minimumQuality: 0.09,
                agreementTarget: 1
            )
        )
        seenTrackIDs.formUnion(playHistoryTracks.map(\.id))

        if let preferredID = automixPreferredSeedID,
           !profileTracks.contains(where: { $0.id == preferredID }) {
            automixPreferredSeedID = nil
        }
        if automixPreferredSeedID == nil {
            automixPreferredSeedID = stableAutomixSeedTracks(from: profileTracks).first?.id
        }
    }

    private func stableAutomixSeedTracks(from profileTracks: [Track]) -> [Track] {
        if let preferredID = automixPreferredSeedID,
           let preferred = profileTracks.first(where: { $0.id == preferredID }) {
            return [preferred]
        }
        if let currentTrack,
           !automixTrackIDs.contains(currentTrack.id),
           profileTracks.contains(where: { $0.id == currentTrack.id }) {
            return [currentTrack]
        }
        return AutomixRecommendationMixer.representativeSeeds(
            from: profileTracks,
            maximumCount: 1
        )
    }

    private func automixHistoryTracks() -> [Track] {
        let recent = listeningHistory.recentRecords(limit: 12).reversed().map(\.track)
        let recentIDs = Set(recent.map(\.id))
        let rotation = listeningHistory.weightedProfileTracks(maximumRecordCount: 12)
            .filter { !recentIDs.contains($0.id) }
        return Array((rotation + recent).suffix(20))
    }

    @discardableResult
    private func appendBufferedAutomixCandidates(limit: Int) -> [Track] {
        guard limit > 0,
              var selectionSession = automixSelectionSession,
              !automixCandidateBuffer.isEmpty else { return [] }

        let habitSnapshot = playbackHabits.snapshot(sessionID: playbackHabitSessionID)
        automixCandidateBuffer.removeAll { candidate in
            let signal = habitSnapshot.candidateSignal(for: candidate.track)
            let trackSignal = habitSnapshot.trackSignals[candidate.track.id] ?? .neutral
            return signal.wasRejectedInSession ||
                (trackSignal.evidenceCount >= 3 &&
                    (signal.avoidance >= 0.35 || signal.skipRate >= 0.72)) ||
                signal.failureRisk >= 0.55
        }
        guard !automixCandidateBuffer.isEmpty else { return [] }

        var trackAffinity: [String: Double] = [:]
        for candidate in automixCandidateBuffer {
            let track = candidate.track
            let signal = habitSnapshot.candidateSignal(for: track)
            let durationBias = (signal.durationAffinity - 0.5) * 0.12
            trackAffinity[track.id] = min(max(
                signal.selectionAffinity + durationBias,
                -1
            ), 1)
        }

        let result = selectionSession.select(
            from: automixCandidateBuffer,
            limit: limit,
            habitSignals: AutomixHabitSignals(
                trackAffinity: trackAffinity
            )
        )
        automixSelectionSession = selectionSession
        automixCandidateBuffer = result.retainedCandidates
        let appended = queue.appendRecommendationsToTail(
            result.tracks,
            limit: limit
        )
        automixTrackIDs.formUnion(appended.map(\.id))
        seenTrackIDs.formUnion(appended.map(\.id))
        return appended
    }

    private var automixUpcomingTarget: Int {
        isHandsetPresentationActive ? 5 : 1
    }

    private func requestRecommendations(
        for profileTracks: [Track],
        seedTracks: [Track],
        profileKey: String,
        count: Int
    ) {
        guard recommendationTask == nil, count > 0, !seedTracks.isEmpty else { return }
        let requestID = UUID()
        let structureRevision = queueStructureRevision
        let seedIDs = seedTracks.map(\.id)
        let existingSessionID = automixRemoteSessionID
        let existingSessionHasContinuation = automixRemoteHasContinuation
        let existingNativeRankOffset = automixRemoteNativeRankOffset
        let existingContinuationDepthOffset = automixRemoteContinuationDepthOffset
        let maximumNativeRank = automixMaximumNativeRank
        let maximumContinuationDepth = automixMaximumContinuationDepth
        let excludedTrackIDs = seenTrackIDs
            .union(automixSelectionSession?.seenTrackIDs ?? [])
            .union(automixCandidateBuffer.map { $0.track.id })
        recommendationRequestID = requestID
        isLoadingAutomix = true

        recommendationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page: AutomixSessionPage
                let nativeRankOffset: Int
                let continuationDepthOffset: Int
                do {
                    let fetched = try await fetchAutomixPage(
                        seedIDs: seedIDs,
                        existingSessionID: existingSessionID,
                        hasContinuation: existingSessionHasContinuation,
                        excludingIDs: excludedTrackIDs,
                        existingNativeRankOffset: existingNativeRankOffset,
                        existingContinuationDepthOffset: existingContinuationDepthOffset,
                        maximumNativeRank: maximumNativeRank,
                        maximumContinuationDepth: maximumContinuationDepth
                    )
                    page = fetched.page
                    nativeRankOffset = fetched.nativeRankOffset
                    continuationDepthOffset = fetched.continuationDepthOffset
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    Self.logger.warning(
                        "Stateful Automix failed; using a one-page radio fallback: \(error.localizedDescription, privacy: .public)"
                    )
                    let batches = try await youtube.recommendationBatches(for: seedIDs)
                    page = AutomixSessionPage(
                        sessionID: "",
                        candidates: batches.flatMap { batch in
                            batch.tracks.enumerated().map { rank, track in
                                AutomixCandidate(
                                    track: track,
                                    seedID: batch.seedID,
                                    nativeRank: rank + 1
                                )
                            }
                        },
                        hasContinuation: false,
                        didRestart: true
                    )
                    nativeRankOffset = existingSessionID == nil ? 0 : maximumNativeRank
                    continuationDepthOffset = existingSessionID == nil
                        ? 0
                        : maximumContinuationDepth + 1
                }
                try Task.checkCancellation()
                guard recommendationRequestID == requestID,
                      queueStructureRevision == structureRevision,
                      automixProfileKey(for: queue.tracks.filter {
                          !self.automixTrackIDs.contains($0.id)
                      }) == profileKey else { return }

                recommendationTask = nil
                isLoadingAutomix = false
                if page.sessionID.isEmpty {
                    endAutomixRemoteSession()
                } else {
                    automixRemoteSessionID = page.sessionID
                    automixRemoteHasContinuation = page.hasContinuation
                    automixRemoteNativeRankOffset = nativeRankOffset
                    automixRemoteContinuationDepthOffset = continuationDepthOffset
                }

                let normalizedCandidates = page.candidates.map { candidate in
                    AutomixCandidate(
                        track: candidate.track,
                        seedID: candidate.seedID,
                        nativeRank: candidate.nativeRank + nativeRankOffset,
                        continuationDepth: candidate.continuationDepth +
                            continuationDepthOffset
                    )
                }
                var buffered = Set(automixCandidateBuffer)
                for candidate in normalizedCandidates where buffered.insert(candidate).inserted {
                    automixCandidateBuffer.append(candidate)
                }
                automixMaximumNativeRank = max(
                    automixMaximumNativeRank,
                    normalizedCandidates.map(\.nativeRank).max() ?? 0
                )
                automixMaximumContinuationDepth = max(
                    automixMaximumContinuationDepth,
                    normalizedCandidates.map(\.continuationDepth).max() ?? 0
                )
                let currentUpcomingTrackCount = queue.currentAndUpcomingTracks
                    .dropFirst()
                    .count
                let currentlyNeededCount = max(
                    automixUpcomingTarget - currentUpcomingTrackCount,
                    0
                )
                guard currentlyNeededCount > 0 else {
                    exhaustedAutomixProfileKey = nil
                    return
                }
                let appended = appendBufferedAutomixCandidates(
                    limit: min(count, currentlyNeededCount)
                )
                if appended.isEmpty {
                    automixUnproductivePageCount += 1
                } else {
                    automixUnproductivePageCount = 0
                }
                let remainingNeededCount = max(
                    automixUpcomingTarget - queue.currentAndUpcomingTracks.dropFirst().count,
                    0
                )
                let canContinue = automixRemoteHasContinuation &&
                    automixUnproductivePageCount < 2
                exhaustedAutomixProfileKey = remainingNeededCount > 0 && !canContinue
                    ? profileKey
                    : nil
                if !appended.isEmpty {
                    publishQueue()
                }

                guard !appended.isEmpty else {
                    if canContinue {
                        ensureAutomixTail()
                        return
                    }
                    if boundaryWaitingTrackID == currentTrack?.id {
                        AppErrorReporter.record(
                            message: "YouTube Music did not return any new Automix songs.",
                            source: "Automix"
                        )
                        finishRecommendationLoading(
                            requestID: requestID,
                            error: "YouTube Music did not return any new Automix songs."
                        )
                    }
                    return
                }

                if boundaryWaitingTrackID == currentTrack?.id, wantsPlayback {
                    boundaryWaitingTrackID = nil
                    advanceQueue()
                } else if remainingNeededCount > 0 && canContinue {
                    ensureAutomixTail()
                }
            } catch is CancellationError {
            } catch {
                guard recommendationRequestID == requestID,
                      queueStructureRevision == structureRevision else { return }
                recommendationTask = nil
                isLoadingAutomix = false
                Self.logger.error("Automix lookup failed: \(error.localizedDescription, privacy: .public)")
                AppErrorReporter.record(
                    error,
                    source: "Automix",
                    message: "Unable to load related songs."
                )
                if boundaryWaitingTrackID == currentTrack?.id {
                    finishRecommendationLoading(
                        requestID: requestID,
                        error: "Unable to continue with Automix. \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    private func fetchAutomixPage(
        seedIDs: [String],
        existingSessionID: String?,
        hasContinuation: Bool,
        excludingIDs: Set<String>,
        existingNativeRankOffset: Int,
        existingContinuationDepthOffset: Int,
        maximumNativeRank: Int,
        maximumContinuationDepth: Int
    ) async throws -> (
        page: AutomixSessionPage,
        nativeRankOffset: Int,
        continuationDepthOffset: Int
    ) {
        if let existingSessionID, hasContinuation {
            do {
                let page = try await youtube.continueAutomixSession(
                    sessionID: existingSessionID,
                    excludingIDs: excludingIDs,
                    limit: 30
                )
                return (
                    page,
                    existingNativeRankOffset,
                    existingContinuationDepthOffset
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try? await youtube.endAutomixSession(sessionID: existingSessionID)
                let restarted = try await youtube.startAutomixSession(
                    seedIDs: seedIDs,
                    excludingIDs: excludingIDs,
                    limit: 30
                )
                return (AutomixSessionPage(
                    sessionID: restarted.sessionID,
                    candidates: restarted.candidates,
                    hasContinuation: restarted.hasContinuation,
                    didRestart: true
                ), maximumNativeRank, maximumContinuationDepth + 1)
            }
        }
        let page = try await youtube.startAutomixSession(
            seedIDs: seedIDs,
            excludingIDs: excludingIDs,
            limit: 30
        )
        return (page, 0, 0)
    }

    private func automixProfileKey(for tracks: [Track]) -> String {
        tracks.map(\.id).sorted().joined(separator: "\u{1F}")
    }

    private func finishRecommendationLoading(requestID: UUID, error: String) {
        guard recommendationRequestID == requestID else { return }
        recommendationTask = nil
        isLoadingAutomix = false
        queueTransitionStartedAt = nil
        boundaryWaitingTrackID = nil
        wantsPlayback = false
        isPlaying = false
        isLoading = false
        errorMessage = error
        emitPlaybackFailureHaptic()
        updateNowPlaying()
    }

    private func cancelRecommendationRequest() {
        recommendationTask?.cancel()
        recommendationTask = nil
        recommendationRequestID = UUID()
        isLoadingAutomix = false
        boundaryWaitingTrackID = nil
    }

    private func endAutomixRemoteSession() {
        let sessionID = automixRemoteSessionID
        automixRemoteSessionID = nil
        automixRemoteHasContinuation = false
        automixRemoteNativeRankOffset = 0
        automixRemoteContinuationDepthOffset = 0
        guard let sessionID else { return }
        let youtube = youtube
        Task { @MainActor in
            try? await youtube.endAutomixSession(sessionID: sessionID)
        }
    }

    private func resetAutomixSelectionState(clearPreferredSeed: Bool = true) {
        endAutomixRemoteSession()
        automixSelectionSession = nil
        automixCandidateBuffer.removeAll()
        automixSelectionProfileKey = nil
        automixUnproductivePageCount = 0
        automixMaximumNativeRank = 0
        automixMaximumContinuationDepth = 0
        if clearPreferredSeed {
            automixPreferredSeedID = nil
        }
    }

    private func publishQueue() {
        let window = queue.displayWindow(lookbackLimit: 0)
        displayedQueueStartIndex = window.startIndex
        displayedQueueTracks = Array(
            window.tracks.prefix(Self.maximumDisplayedQueueTrackCount)
        )
        synchronizeQueuePrefetch()
    }

    private func clearPlayback() {
        creditPlaybackThroughCurrentTimeIfNeeded()
#if os(iOS)
        resetVocalMixForTrackChange()
#endif
        cancelRecommendationRequest()
        resetAutomixSelectionState()
        cancelAutomaticPlaybackRetry(resetAttemptCount: true)
        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        activePlaybackDiagnostics = nil
        activePreparedPlayback = nil
        itemObservers.removeAll()
        artworkTask?.cancel()
        artworkTask = nil
        nowPlayingArtwork = nil
        currentTrack = nil
        queueTransitionStartedAt = nil
        progress.elapsed = 0
        resolvedPlaybackDuration = 0
        audioQualityLabel = nil
        progress.duration = 0
        wantsPlayback = false
        isPlaying = false
        isLoading = false
        listeningSession.reset()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
#if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
#endif
    }

    private func configureAudioSession() {
#if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback,
                mode: .default,
                policy: .longFormAudio
            )
        } catch {
            AppErrorReporter.record(
                error,
                source: "Audio Session",
                message: "Unable to configure the playback audio session."
            )
        }
#endif
    }

    private func requestPlayerPlayback() {
        guard wantsPlayback else { return }
#if os(iOS)
        if isAudioSessionInterrupted {
            playbackRequestedDuringAudioInterruption = true
            return
        }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            cancelAudioSessionActivationRetry(resetAttemptCount: true)
        } catch {
            let isFirstFailure = audioSessionActivationRetryCount == 0
            needsAudioSessionActivationRetry = true
            scheduleAudioSessionActivationRetry()
            if isFirstFailure {
                AppErrorReporter.record(
                    error,
                    source: "Audio Session",
                    message: "Unable to activate the playback audio session; retrying."
                )
            } else {
                let nsError = error as NSError
                Self.logger.info(
                    "Audio-session activation retry failed: domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
            }
        }
        if isVocalMixPreparing {
            // play() also records the renderer's desired state before it is ready.
            bufferedVocalMixPlayer?.play()
            return
        }
#endif
#if os(iOS)
        if case .active = vocalMixPhase, let bufferedVocalMixPlayer {
            player.pause()
            bufferedVocalMixPlayer.play()
            isPlaying = bufferedVocalMixPlayer.isPlaying
            isLoading = false
            if isPlaying {
                startSpeculativePrefetchIfNeeded()
                ensureAutomixTail()
            }
            updateNowPlaying()
            return
        }
#endif
        player.play()
    }

#if os(iOS)
    private func scheduleAudioSessionActivationRetry() {
        guard wantsPlayback,
              !isAudioSessionInterrupted,
              audioSessionActivationRetryTask == nil,
              let delay = Self.audioSessionActivationRetryDelayNanoseconds(
                  forAttempt: audioSessionActivationRetryCount + 1
              ) else { return }

        audioSessionActivationRetryCount += 1
        audioSessionActivationRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self else { return }
            self.audioSessionActivationRetryTask = nil
            guard self.wantsPlayback, !self.isPlaying else { return }
            self.requestPlayerPlayback()
        }
    }

    private func cancelAudioSessionActivationRetry(resetAttemptCount: Bool) {
        audioSessionActivationRetryTask?.cancel()
        audioSessionActivationRetryTask = nil
        needsAudioSessionActivationRetry = false
        if resetAttemptCount {
            audioSessionActivationRetryCount = 0
        }
    }
#endif

    private func resolveStream(for videoID: String) async throws -> PlaybackSource {
        Self.logger.info("Resolving YouTube playback with HLS preference")
        await youtube.prepareForPlayback()
        try Task.checkCancellation()
        var lastError: Error = PlaybackPreparationError.invalidStream

        // A cold session needs time to finish client/player/attestation setup.
        // Retry once in that same generation so we do not discard the freshly
        // prepared minter and visitor identity. Only then rebuild it once.
        for attempt in 0..<3 {
            do {
                let resolution = try await youtube.streams(
                    for: videoID,
                    forceRefresh: attempt == 2
                )
                resolution.diagnostics?.logMessages.forEach {
                    Self.logger.info("InnerTube playback diagnostic: \($0, privacy: .public)")
                }
                return try await playableSource(from: resolution.streams)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                guard attempt < 2 else { break }
                if attempt == 0 {
                    Self.logger.error("All YouTube stream candidates failed; retrying once in the prepared session: \(error.localizedDescription, privacy: .public)")
                } else {
                    Self.logger.error("Prepared-session retry failed; rebuilding the playback session once: \(error.localizedDescription, privacy: .public)")
                }
                AppErrorReporter.record(
                    error,
                    source: "Playback Stream",
                    message: attempt == 0
                        ? "All stream candidates failed; retrying."
                        : "The prepared playback session failed; rebuilding it.",
                    details: "Track ID: \(videoID); attempt: \(attempt + 1)"
                )
                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    throw CancellationError()
                }
            }
        }
        throw lastError
    }

#if os(iOS)
    private func resolveProgressiveStream(for videoID: String) async throws -> PlaybackSource {
        Self.logger.info("Resolving a progressive stream for Vocal Mix")
        await youtube.prepareForPlayback()
        try Task.checkCancellation()
        var lastError: Error = PlaybackPreparationError.invalidStream

        for attempt in 0..<3 {
            do {
                let resolution = try await youtube.streams(
                    for: videoID,
                    forceRefresh: attempt == 2
                )
                resolution.diagnostics?.logMessages.forEach {
                    Self.logger.info("Vocal Mix stream diagnostic: \($0, privacy: .public)")
                }
                return try await playableSource(
                    from: resolution.streams,
                    preferredDelivery: .progressive
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                guard attempt < 2 else { break }
                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    throw CancellationError()
                }
            }
        }
        throw lastError
    }
#endif

    private func cachedPlaybackIfUsable(for videoID: String) -> PreparedPlayback? {
        guard let cached = cachedPlaybackSources[videoID], isUsable(cached) else {
            return nil
        }
        return PreparedPlayback(
            source: cached.source,
            cachedPrefix: cached.cachedPrefix
        )
    }

    private func resolvePlayback(for videoID: String) async throws -> PreparedPlayback {
        if let cachedPlayback = cachedPlaybackIfUsable(for: videoID) {
            return cachedPlayback
        }

        if cachedPlaybackSources[videoID] != nil {
            cachedPlaybackSources.removeValue(forKey: videoID)
            prefetchAttemptedTrackIDs.remove(videoID)
            await prefixCache.remove(videoID)
        }

        // If speculative work is still resolving this exact successor, adopt
        // that work instead of cancelling it and starting the expensive bridge
        // lookup again at the playback boundary. Prefix warming remains
        // optional: foreground playback waits only for the validated source.
        if let inFlight = inFlightPlaybackSources[videoID],
           inFlight.generation == playbackCacheGeneration {
            Self.logger.info(
                "Adopting in-flight queue source resolution for \(videoID, privacy: .public)"
            )
            do {
                let source = try await inFlight.task.value
                try Task.checkCancellation()
                if playbackCacheGeneration == inFlight.generation {
                    if let cachedPlayback = cachedPlaybackIfUsable(for: videoID) {
                        return cachedPlayback
                    }
                    return PreparedPlayback(source: source, cachedPrefix: nil)
                }
                Self.logger.info(
                    "Discarding adopted queue source after audio-quality generation changed"
                )
            } catch is CancellationError {
                try Task.checkCancellation()
                // The speculative owner may have been invalidated. A still-live
                // foreground request falls through to normal stream resolution.
            } catch {
                Self.logger.error(
                    "Speculative source resolution failed before handoff: \(error.localizedDescription, privacy: .public)"
                )
                AppErrorReporter.record(
                    error,
                    source: "Playback Prefetch",
                    message: "A preloaded queue source failed before playback could use it.",
                    details: "Track ID: \(videoID)"
                )
            }
        }

        return PreparedPlayback(
            source: try await resolveStream(for: videoID),
            cachedPrefix: nil
        )
    }

    private func synchronizeQueuePrefetch() {
        prefixCacheRevision += 1
        let cacheRevision = prefixCacheRevision
        guard queue.currentIndex != nil else {
            prefetchTracks = []
            prefetchAttemptedTrackIDs.removeAll()
            cachedPlaybackSources.removeAll()
            cancelPrefetchIfNeeded(
                keepingPrefixesFor: [],
                keepingSourcesFor: []
            )
            lyrics.synchronizePrefetch([])
            Task {
                await prefixCache.retain(trackIDs: [], revision: cacheRevision)
            }
            return
        }

        let activeWindow = queue.currentAndUpcomingTracks.prefix(
            Self.maximumPrefetchedTrackCount + 1
        )
        let upcoming = activeWindow.dropFirst().prefix(
            Self.maximumPrefetchedTrackCount
        )
        let current = activeWindow.prefix(1)
        var seenIDs = Set<String>()
        prefetchTracks = upcoming.filter {
            seenIDs.insert($0.id).inserted
        }

        let prefetchedTrackIDs = Set(prefetchTracks.map(\.id))
        let retainedTrackIDs = prefetchedTrackIDs.union(current.map(\.id))
        prefetchAttemptedTrackIDs.formIntersection(prefetchedTrackIDs)
        let staleTrackIDs = cachedPlaybackSources.compactMap { trackID, cached in
            !retainedTrackIDs.contains(trackID) || !isUsable(cached) ? trackID : nil
        }
        for trackID in staleTrackIDs {
            cachedPlaybackSources.removeValue(forKey: trackID)
            prefetchAttemptedTrackIDs.remove(trackID)
        }
        Task {
            await prefixCache.retain(
                trackIDs: retainedTrackIDs,
                revision: cacheRevision
            )
        }
        // Keep an unfinished source lookup when the old "next" track becomes
        // current so foreground playback can adopt it. Its optional prefix
        // download is canceled because playback must not wait for all ten
        // seconds of audio to finish warming.
        cancelPrefetchIfNeeded(
            keepingPrefixesFor: prefetchedTrackIDs,
            keepingSourcesFor: retainedTrackIDs
        )
        startSpeculativePrefetchIfNeeded()
    }

    private func cancelPrefetchIfNeeded(
        keepingPrefixesFor prefixTrackIDs: Set<String>,
        keepingSourcesFor sourceTrackIDs: Set<String>
    ) {
        if let prefetchTrackID, !prefixTrackIDs.contains(prefetchTrackID) {
            prefetchTask?.cancel()
            prefetchTask = nil
            self.prefetchTrackID = nil
            prefetchTaskID = UUID()
        }

        let discardedSourceIDs = inFlightPlaybackSources.keys.filter {
            !sourceTrackIDs.contains($0)
        }
        for trackID in discardedSourceIDs {
            inFlightPlaybackSources.removeValue(forKey: trackID)?.task.cancel()
        }
    }

    private func startNextPrefetchIfNeeded() {
        guard canRunQueuePrefetch,
              prefetchTask == nil,
              let track = prefetchTracks.first(where: {
                  !isQueuePlaybackFullyWarmed(for: $0.id) &&
                      !prefetchAttemptedTrackIDs.contains($0.id)
              }) else {
            return
        }

        prefetchAttemptedTrackIDs.insert(track.id)
        prefetchTrackID = track.id
        let taskID = UUID()
        prefetchTaskID = taskID
        let sourceTask = playbackSourceResolutionTask(for: track)
        Self.logger.info("Starting queue source prefetch for \(track.id, privacy: .public)")
        prefetchTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                let source = try await sourceTask.value
                try Task.checkCancellation()

                // The track may have become current while its source was being
                // resolved. Foreground playback adopts sourceTask directly, so
                // do not make it wait for the full prefix download.
                guard prefetchTracks.contains(where: { $0.id == track.id }) else {
                    return
                }
                guard source.delivery == .progressive else {
                    Self.logger.info(
                        "Queue source ready for \(track.id, privacy: .public) via HLS; byte-prefix warming is not applicable"
                    )
                    return
                }

                let prefix = try await prefetchPrefix(for: track, source: source)
                try Task.checkCancellation()
                guard prefetchTracks.contains(where: { $0.id == track.id }),
                      let cached = cachedPlaybackSources[track.id],
                      cached.source.url == source.url else {
                    await prefixCache.remove(track.id)
                    return
                }
                cachedPlaybackSources[track.id] = CachedPlaybackSource(
                    source: source,
                    cachedAt: cached.cachedAt,
                    cachedPrefix: prefix
                )
                Self.logger.info(
                    "Queue prefix ready for \(track.id, privacy: .public): \(prefix.count, privacy: .public) bytes"
                )
            } catch is CancellationError {
                // Queue warming is best-effort and cancellation is expected
                // after queue edits or when the track becomes current.
            } catch {
                AppErrorReporter.record(
                    error,
                    source: "Playback Prefetch",
                    message: "Unable to prefetch the next track.",
                    details: "Track ID: \(track.id)"
                )
                // Queue warming is best-effort and must never affect playback.
            }

            guard prefetchTaskID == taskID else { return }
            prefetchTask = nil
            prefetchTrackID = nil
            guard canRunQueuePrefetch else { return }
            startNextPrefetchIfNeeded()
        }
    }

    private var canRunQueuePrefetch: Bool {
        Self.allowsQueuePrefetch(
            playbackIsReady: player.currentItem?.status == .readyToPlay,
            playbackIsPlaying: isPlaying
        )
    }

    static func allowsQueuePrefetch(
        playbackIsReady: Bool,
        playbackIsPlaying: Bool
    ) -> Bool {
        playbackIsReady && playbackIsPlaying
    }

    private func startSpeculativePrefetchIfNeeded() {
        lyrics.synchronizePrefetch(
            canRunQueuePrefetch ? prefetchTracks : []
        )
        guard canRunQueuePrefetch else { return }
        startNextPrefetchIfNeeded()
    }

    private func playbackSourceResolutionTask(
        for track: Track
    ) -> Task<PlaybackSource, Error> {
        if let cached = cachedPlaybackSources[track.id], isUsable(cached) {
            return Task<PlaybackSource, Error> {
                cached.source
            }
        }
        if let existing = inFlightPlaybackSources[track.id],
           existing.generation == playbackCacheGeneration {
            return existing.task
        }

        inFlightPlaybackSources.removeValue(forKey: track.id)?.task.cancel()
        let taskID = UUID()
        let generation = playbackCacheGeneration
        let task = Task(priority: .utility) { [weak self] () throws -> PlaybackSource in
            guard let self else { throw CancellationError() }
            await youtube.prepareForPlayback()
            try Task.checkCancellation()
            let resolution = try await youtube.streams(for: track.id)
            try Task.checkCancellation()
            if let details = Self.queuePrefetchFailureDetails(
                from: resolution.diagnostics,
                trackID: track.id
            ) {
                AppErrorReporter.record(
                    message: "Queue preloading encountered recoverable stream-resolution failures.",
                    source: "Playback Prefetch",
                    details: details
                )
            }
            let source: PlaybackSource
            do {
                source = try await playableSource(
                    from: resolution.streams,
                    preferredDelivery: .progressive
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // HLS cannot provide a reusable byte prefix, but caching its
                // already-resolved and validated URL still removes the costly
                // bridge/client-resolution work from the queue boundary.
                Self.logger.info(
                    "Progressive queue prefetch unavailable for \(track.id, privacy: .public); validating HLS fallback"
                )
                AppErrorReporter.record(
                    error,
                    source: "Playback Prefetch",
                    message: "Progressive queue preloading failed; trying the HLS fallback.",
                    details: "Track ID: \(track.id)"
                )
                source = try await playableSource(from: resolution.streams)
            }
            try Task.checkCancellation()
            guard playbackCacheGeneration == generation,
                  Self.retainsPrefetchedSource(
                      trackID: track.id,
                      currentTrackID: currentTrack?.id,
                      upcomingTrackIDs: Set(prefetchTracks.map(\.id))
                  ) else {
                throw CancellationError()
            }

            cachedPlaybackSources[track.id] = CachedPlaybackSource(
                source: source,
                cachedAt: Date(),
                cachedPrefix: nil
            )
            Self.logger.info(
                "Validated queue source ready for \(track.id, privacy: .public)"
            )
            return source
        }
        inFlightPlaybackSources[track.id] = InFlightPlaybackSource(
            id: taskID,
            generation: generation,
            task: task
        )

        Task { [weak self] in
            _ = try? await task.value
            guard let self,
                  inFlightPlaybackSources[track.id]?.id == taskID else {
                return
            }
            inFlightPlaybackSources.removeValue(forKey: track.id)
        }
        return task
    }

    private static func queuePrefetchFailureDetails(
        from diagnostics: StreamDiagnostics?,
        trackID: String
    ) -> String? {
        guard let diagnostics else { return nil }

        let poFailures = diagnostics.po.compactMap { event -> String? in
            guard event.status == "failed" else { return nil }
            let scope = [event.binding, event.client]
                .compactMap { $0 }
                .joined(separator: "/")
            let detail = event.error ?? event.reason ?? "No failure detail"
            return "PO \(event.stage)\(scope.isEmpty ? "" : " [\(scope)]"): \(detail)"
        }
        let attemptFailures = diagnostics.attempts.compactMap { attempt -> String? in
            guard attempt.status == "failed" else { return nil }
            let detail = attempt.error ?? attempt.reason ?? "No failure detail"
            return "\(attempt.client) \(attempt.delivery): \(detail)"
        }
        let failures = poFailures + attemptFailures
        guard !failures.isEmpty else { return nil }

        return ([
            "Track ID: \(trackID)",
            "Bridge generation: \(diagnostics.generation)"
        ] + Array(failures.prefix(10))).joined(separator: "\n")
    }

    private func isQueuePlaybackFullyWarmed(for trackID: String) -> Bool {
        guard let cached = cachedPlaybackSources[trackID], isUsable(cached) else {
            return false
        }
        return Self.isQueuePlaybackFullyWarmed(
            delivery: cached.source.delivery,
            hasCachedPrefix: cached.cachedPrefix != nil
        )
    }

    static func isQueuePlaybackFullyWarmed(
        delivery: AudioStream.Delivery,
        hasCachedPrefix: Bool
    ) -> Bool {
        delivery == .hls || hasCachedPrefix
    }

    static func retainsPrefetchedSource(
        trackID: String,
        currentTrackID: String?,
        upcomingTrackIDs: Set<String>
    ) -> Bool {
        trackID == currentTrackID || upcomingTrackIDs.contains(trackID)
    }

    private func prefetchPrefix(
        for track: Track,
        source: PlaybackSource
    ) async throws -> Data {
        let byteCount = Self.prefixByteCount(for: source)
        guard byteCount > 0 else { throw PlaybackPreparationError.invalidStream }

        let (data, response) = try await probeRange(
            url: source.url,
            headers: source.headers,
            start: 0,
            end: Int64(byteCount - 1)
        )
        try Task.checkCancellation()
        guard response.statusCode == 206,
              Self.response(response, exactlyCovers: 0...Int64(byteCount - 1)),
              data.count == byteCount else {
            throw PlaybackPreparationError.invalidStream
        }
        guard prefetchTracks.contains(where: { $0.id == track.id }) else {
            throw CancellationError()
        }

        try await prefixCache.store(data, for: track.id, sourceURL: source.url)
        guard prefetchTracks.contains(where: { $0.id == track.id }) else {
            await prefixCache.remove(track.id)
            throw CancellationError()
        }
        return data
    }

    private static func prefixByteCount(for source: PlaybackSource) -> Int {
        guard source.contentLength > 0 else { return 0 }
        let seconds = 10.0
        let averageBytesPerSecond = source.duration > 0
            ? Double(source.contentLength) / source.duration
            : Double(max(source.bitrate, 0)) / 8
        let estimatedBytes = averageBytesPerSecond * seconds + 64 * 1_024
        let boundedBytes = min(
            Double(source.contentLength),
            max(estimatedBytes, 64 * 1_024)
        )
        return Int(min(boundedBytes.rounded(.up), Double(Int.max)))
    }

    private func isUsable(_ cached: CachedPlaybackSource) -> Bool {
        let minimumExpiration = Date().addingTimeInterval(60)
        if let value = URLComponents(
            url: cached.source.url,
            resolvingAgainstBaseURL: false
        )?.queryItems?.first(where: { $0.name == "expire" })?.value,
           let timestamp = TimeInterval(value) {
            return Date(timeIntervalSince1970: timestamp) > minimumExpiration
        }
        return cached.cachedAt.addingTimeInterval(30 * 60) > minimumExpiration
    }

    private func playableSource(
        from streams: [AudioStream],
        preferredDelivery: AudioStream.Delivery? = nil
    ) async throws -> PlaybackSource {
        let candidates = preferredDelivery.map { delivery in
            streams.filter { $0.delivery == delivery }
        } ?? streams
        var recoverableNetworkError: Error?
        for stream in settings.audioQuality.ordered(candidates) {
            try Task.checkCancellation()
            guard let url = URL(string: stream.url),
                  stream.delivery == .hls || stream.mimeType.lowercased().hasPrefix("audio/mp4") else {
                continue
            }
            let headers = [
                "User-Agent": stream.userAgent,
                "Origin": "https://www.youtube.com",
                "Referer": "https://www.youtube.com/",
                "Accept-Encoding": "identity"
            ]
            do {
                let contentLength = try await probe(url: url, stream: stream, headers: headers)
                let isTokenized = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .contains(where: { $0.name == "pot" }) == true
                Self.logger.info("Using YouTube \(stream.client, privacy: .public) \(stream.delivery.rawValue, privacy: .public) streaming; PO token=\(isTokenized, privacy: .public)")
                let mimeType = stream.mimeType
                    .split(separator: ";", maxSplits: 1)
                    .first
                    .map(String.init) ?? stream.mimeType
                guard stream.delivery == .hls || contentLength > 0 else {
                    throw PlaybackPreparationError.invalidStream
                }
                return PlaybackSource(
                    url: url,
                    mimeType: mimeType,
                    audioQualityLabel: stream.audioQualityLabel,
                    bitrate: stream.bitrate,
                    headers: headers,
                    delivery: stream.delivery,
                    contentLength: contentLength,
                    duration: stream.duration.flatMap {
                        $0.isFinite && $0 > 0 ? $0 : nil
                    } ?? 0
                )
            } catch {
                if Self.isRecoverablePlaybackNetworkError(error) {
                    recoverableNetworkError = error
                }
                Self.logger.error("YouTube \(stream.client, privacy: .public) media probe failed: \(error.localizedDescription, privacy: .public)")
                AppErrorReporter.record(
                    error,
                    source: "Media Probe",
                    message: "A \(stream.client) \(stream.delivery.rawValue) stream was rejected.",
                    details: "Bitrate: \(stream.bitrate)"
                )
            }
        }
        if let recoverableNetworkError {
            throw recoverableNetworkError
        }
        throw candidates.isEmpty ?
            PlaybackPreparationError.invalidStream :
            PlaybackPreparationError.candidatesRejected
    }

    private func probe(url: URL, stream: AudioStream, headers: [String: String]) async throws -> Int64 {
        if stream.delivery == .hls {
            try await probeHLS(url: url, stream: stream, headers: headers)
            return 0
        }

        let (data, http) = try await probeRange(url: url, headers: headers, start: 0, end: 1_023)
        Self.logger.info("YouTube \(stream.client, privacy: .public) \(stream.delivery.rawValue, privacy: .public) probe returned HTTP \(http.statusCode, privacy: .public)")
        guard (200...299).contains(http.statusCode) else {
            throw PlaybackPreparationError.httpStatus(client: stream.client, status: http.statusCode)
        }
        guard !data.isEmpty else {
            throw PlaybackPreparationError.emptyResponse(client: stream.client)
        }
        let contentLength = Self.contentLength(from: http, url: url)

        // A Google Video URL without the required GVS PO token can serve only
        // the opening media window and then switch to HTTP 403. Validate a
        // distant range before handing a progressive URL to AVPlayer.
        if contentLength > 1_048_576 {
            let end = contentLength - 1
            let start = max(1_048_576, end - 1_023)
            let (coverageData, coverageHTTP) = try await probeRange(
                url: url,
                headers: headers,
                start: start,
                end: end
            )
            Self.logger.info("YouTube \(stream.client, privacy: .public) progressive coverage probe returned HTTP \(coverageHTTP.statusCode, privacy: .public)")
            guard coverageHTTP.statusCode == 206 else {
                throw PlaybackPreparationError.httpStatus(
                    client: stream.client,
                    status: coverageHTTP.statusCode
                )
            }
            guard !coverageData.isEmpty else {
                throw PlaybackPreparationError.emptyResponse(client: stream.client)
            }
            let expectedContentRange = "bytes \(start)-\(end)/\(contentLength)"
            guard coverageHTTP.value(forHTTPHeaderField: "Content-Range") == expectedContentRange,
                  coverageData.count == Int(end - start + 1) else {
                throw PlaybackPreparationError.invalidStream
            }
        }

        return contentLength
    }

    private func probeHLS(
        url: URL,
        stream: AudioStream,
        headers: [String: String]
    ) async throws {
        var playlistURL = url
        var visited = Set<URL>()

        // YouTube may return either a media playlist or a master playlist whose
        // first entry points at another playlist. Keep the traversal bounded so
        // a malformed or cyclic response cannot hold playback preparation open.
        for _ in 0..<3 {
            guard visited.insert(playlistURL).inserted else {
                throw PlaybackPreparationError.invalidStream
            }

            let (playlistData, playlistHTTP) = try await probeRequest(
                url: playlistURL,
                headers: headers,
                range: nil
            )
            Self.logger.info("YouTube \(stream.client, privacy: .public) HLS playlist probe returned HTTP \(playlistHTTP.statusCode, privacy: .public)")
            guard (200...299).contains(playlistHTTP.statusCode) else {
                throw PlaybackPreparationError.httpStatus(
                    client: stream.client,
                    status: playlistHTTP.statusCode
                )
            }
            guard !playlistData.isEmpty else {
                throw PlaybackPreparationError.emptyResponse(client: stream.client)
            }
            let responseURL = playlistHTTP.url ?? playlistURL
            guard let reference = Self.selectedHLSReference(
                in: playlistData,
                relativeTo: responseURL
            ) else {
                throw PlaybackPreparationError.invalidStream
            }

            if reference.isPlaylist {
                playlistURL = reference.url
                continue
            }

            // A manifest can be readable while later media is rejected. The
            // parser selects the last complete segment in a media playlist so
            // this exercises timeline coverage, not merely the opening grace
            // window. Byte-range playlists retain their declared offset.
            let requestedRange: ClosedRange<Int64>
            if let byteRange = reference.byteRange {
                requestedRange = byteRange.lowerBound...min(
                    byteRange.upperBound,
                    byteRange.lowerBound + 1_023
                )
            } else {
                requestedRange = 0...1_023
            }
            let (mediaByteCount, mediaHTTP) = try await probePrefix(
                url: reference.url,
                headers: headers,
                range: requestedRange,
                maximumBytes: Int(requestedRange.count)
            )
            Self.logger.info("YouTube \(stream.client, privacy: .public) HLS media probe returned HTTP \(mediaHTTP.statusCode, privacy: .public)")
            guard (200...299).contains(mediaHTTP.statusCode) else {
                throw PlaybackPreparationError.httpStatus(
                    client: stream.client,
                    status: mediaHTTP.statusCode
                )
            }
            let mediaType = mediaHTTP.value(forHTTPHeaderField: "Content-Type")?
                .lowercased() ?? ""
            guard !mediaType.contains("mpegurl"),
                  !mediaType.contains("text/html"),
                  !mediaType.contains("application/json") else {
                throw PlaybackPreparationError.invalidStream
            }
            if reference.byteRange != nil,
               !Self.response(mediaHTTP, exactlyCovers: requestedRange) {
                throw PlaybackPreparationError.invalidStream
            }
            guard mediaByteCount > 0 else {
                throw PlaybackPreparationError.emptyResponse(client: stream.client)
            }
            return
        }

        throw PlaybackPreparationError.invalidStream
    }

    private static func selectedHLSReference(
        in data: Data,
        relativeTo playlistURL: URL
    ) -> HLSReference? {
        guard let text = String(data: data, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            return nil
        }

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var audioPlaylists: [(group: String?, score: Int, reference: HLSReference)] = []
        var variantPlaylists: [(audioGroup: String?, reference: HLSReference)] = []
        var completeSegments: [HLSReference] = []
        var partialSegments: [HLSReference] = []
        var pendingVariantAudioGroup: String?
        var expectsVariantURI = false
        var expectsSegmentURI = false
        var pendingGap = false
        var pendingByteRange: (length: Int64, offset: Int64?)?
        var previousByteRange: (url: URL, upperBound: Int64)?

        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA:"),
               hlsAttribute(named: "TYPE", in: line)?.uppercased() == "AUDIO",
               let value = hlsAttribute(named: "URI", in: line),
               let url = resolvedHTTPURL(value, relativeTo: playlistURL) {
                let isDefault = hlsAttribute(named: "DEFAULT", in: line)?.uppercased() == "YES"
                let isAutoselect = hlsAttribute(named: "AUTOSELECT", in: line)?.uppercased() == "YES"
                audioPlaylists.append((
                    hlsAttribute(named: "GROUP-ID", in: line),
                    isDefault ? 0 : (isAutoselect ? 1 : 2),
                    HLSReference(url: url, isPlaylist: true, byteRange: nil)
                ))
                continue
            }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                expectsVariantURI = true
                pendingVariantAudioGroup = hlsAttribute(named: "AUDIO", in: line)
                continue
            }
            if line.hasPrefix("#EXTINF:") {
                expectsSegmentURI = true
                continue
            }
            if line == "#EXT-X-GAP" {
                pendingGap = true
                continue
            }
            if line.hasPrefix("#EXT-X-BYTERANGE:"),
               let value = line.split(separator: ":", maxSplits: 1).last {
                pendingByteRange = hlsByteRange(String(value))
                continue
            }
            if line.hasPrefix("#EXT-X-PART:"),
               hlsAttribute(named: "GAP", in: line)?.uppercased() != "YES",
               let value = hlsAttribute(named: "URI", in: line),
               let url = resolvedHTTPURL(value, relativeTo: playlistURL) {
                let range = hlsAttribute(named: "BYTERANGE", in: line)
                    .flatMap(hlsByteRange)
                    .flatMap { resolvedByteRange($0, for: url, previous: &previousByteRange) }
                partialSegments.append(HLSReference(url: url, isPlaylist: false, byteRange: range))
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let url = resolvedHTTPURL(line, relativeTo: playlistURL) else {
                continue
            }

            if expectsVariantURI {
                variantPlaylists.append((
                    pendingVariantAudioGroup,
                    HLSReference(url: url, isPlaylist: true, byteRange: nil)
                ))
                expectsVariantURI = false
                pendingVariantAudioGroup = nil
                continue
            }

            if expectsSegmentURI {
                let range = pendingByteRange.flatMap {
                    resolvedByteRange($0, for: url, previous: &previousByteRange)
                }
                if !pendingGap {
                    completeSegments.append(
                        HLSReference(url: url, isPlaylist: false, byteRange: range)
                    )
                }
                expectsSegmentURI = false
                pendingGap = false
                pendingByteRange = nil
                continue
            }

            let pathSuggestsPlaylist = url.pathExtension.lowercased() == "m3u8"
            if pathSuggestsPlaylist {
                variantPlaylists.append((nil, HLSReference(url: url, isPlaylist: true, byteRange: nil)))
            } else {
                completeSegments.append(HLSReference(url: url, isPlaylist: false, byteRange: nil))
            }
        }

        // A later segment is a materially stronger GVS authorization check
        // than the first segment, which can fall inside YouTube's grace window.
        if let segment = completeSegments.last ?? partialSegments.last { return segment }

        let firstVariantGroup = variantPlaylists.first?.audioGroup
        if let matchingAudio = audioPlaylists
            .filter({ firstVariantGroup == nil || $0.group == firstVariantGroup })
            .min(by: { $0.score < $1.score }) {
            return matchingAudio.reference
        }
        if let audio = audioPlaylists.min(by: { $0.score < $1.score }) {
            return audio.reference
        }
        return variantPlaylists.first?.reference
    }

    private static func hlsAttribute(named name: String, in line: String) -> String? {
        let marker = "\(name)="
        guard let start = line.range(of: marker) else { return nil }
        let remainder = line[start.upperBound...]
        if remainder.first == "\"" {
            let quoted = remainder.dropFirst()
            guard let end = quoted.firstIndex(of: "\"") else { return nil }
            return String(quoted[..<end])
        }
        let end = remainder.firstIndex(of: ",") ?? remainder.endIndex
        return String(remainder[..<end])
    }

    private static func resolvedHTTPURL(_ value: String, relativeTo baseURL: URL) -> URL? {
        guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              url.scheme == "https" || url.scheme == "http" else {
            return nil
        }
        return url
    }

    private static func hlsByteRange(_ value: String) -> (length: Int64, offset: Int64?)? {
        let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
        guard let length = parts.first.flatMap(Int64.init), length > 0 else { return nil }
        let offset = parts.count == 2 ? Int64(parts[1]) : nil
        return (length, offset)
    }

    private static func resolvedByteRange(
        _ value: (length: Int64, offset: Int64?),
        for url: URL,
        previous: inout (url: URL, upperBound: Int64)?
    ) -> ClosedRange<Int64>? {
        let lowerBound: Int64
        if let offset = value.offset {
            lowerBound = offset
        } else if let previous, previous.url == url {
            lowerBound = previous.upperBound + 1
        } else {
            lowerBound = 0
        }
        guard lowerBound >= 0, value.length <= Int64.max - lowerBound else { return nil }
        let upperBound = lowerBound + value.length - 1
        previous = (url, upperBound)
        return lowerBound...upperBound
    }

    private static func response(
        _ response: HTTPURLResponse,
        exactlyCovers range: ClosedRange<Int64>
    ) -> Bool {
        guard response.statusCode == 206,
              let value = response.value(forHTTPHeaderField: "Content-Range") else {
            return false
        }
        let fields = value.split(separator: " ", maxSplits: 1)
        guard fields.count == 2, fields[0].lowercased() == "bytes" else { return false }
        let coverage = fields[1].split(separator: "/", maxSplits: 1).first ?? ""
        let bounds = coverage.split(separator: "-", maxSplits: 1)
        guard bounds.count == 2,
              let lowerBound = Int64(bounds[0]),
              let upperBound = Int64(bounds[1]) else {
            return false
        }
        return lowerBound == range.lowerBound && upperBound == range.upperBound
    }

    private func probeRange(
        url: URL,
        headers: [String: String],
        start: Int64,
        end: Int64
    ) async throws -> (Data, HTTPURLResponse) {
        try await probeRequest(url: url, headers: headers, range: start...end)
    }

    private func probeRequest(
        url: URL,
        headers: [String: String],
        range: ClosedRange<Int64>?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        if let range {
            request.setValue(
                "bytes=\(range.lowerBound)-\(range.upperBound)",
                forHTTPHeaderField: "Range"
            )
        }

        let (data, response) = try await mediaSession.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw PlaybackPreparationError.invalidStream
        }
        return (data, http)
    }

    private func probePrefix(
        url: URL,
        headers: [String: String],
        range: ClosedRange<Int64>,
        maximumBytes: Int
    ) async throws -> (Int, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue(
            "bytes=\(range.lowerBound)-\(range.upperBound)",
            forHTTPHeaderField: "Range"
        )

        let (bytes, response) = try await mediaSession.bytes(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw PlaybackPreparationError.invalidStream
        }
        guard (200...299).contains(http.statusCode) else { return (0, http) }

        // URLSession.data(for:) buffers a complete response when a server
        // ignores Range. Streaming and stopping here keeps the validation probe
        // bounded even in that case.
        var iterator = bytes.makeAsyncIterator()
        var byteCount = 0
        while byteCount < maximumBytes, try await iterator.next() != nil {
            byteCount += 1
        }
        try Task.checkCancellation()
        return (byteCount, http)
    }

    private static func contentLength(from response: HTTPURLResponse, url: URL) -> Int64 {
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let total = contentRange.split(separator: "/", maxSplits: 1).last,
           let value = Int64(total) {
            return value
        }
        if let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init) {
            return value
        }
        return response.statusCode == 200 ? response.expectedContentLength : 0
    }

    private static var playbackDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("InnerTubeMusicPlayback", isDirectory: true)
    }

    private func clearOrphanedPlaybackFiles() {
        guard FileManager.default.fileExists(atPath: Self.playbackDirectory.path) else { return }
        do {
            try FileManager.default.removeItem(at: Self.playbackDirectory)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Playback Cache",
                message: "Unable to remove an old playback cache."
            )
        }
    }

    private func completeCurrentPlaybackNaturally() {
        let snapshot = playbackSnapshot()
        if let track = currentTrack,
           listeningSession.trackID == track.id,
           listeningSession.finish(duration: snapshot.duration) {
            recordQualifiedListen(to: track)
        }
        if let track = currentTrack,
           resolvedPlaybackHabitIDs.insert(playbackHabitID).inserted {
            if automixTrackIDs.contains(track.id) {
                automixSelectionSession?.record(track, outcome: .completed)
            }
            recordPlaybackHabit(
                .naturalCompletion,
                for: track,
                progress: snapshot.elapsed,
                duration: snapshot.duration
            )
        }
        queueTransitionStartedAt = wantsPlayback
            ? ProcessInfo.processInfo.systemUptime
            : nil
        advanceQueue()
    }

    private func observePlayer() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                Task { @MainActor in self?.handleTimeControlStatus(status) }
            }
            .store(in: &playerObservers)

        installTimeObserver()
        let endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? AVPlayerItem === self?.player.currentItem else { return }
            Task { @MainActor in
                guard let self else { return }
                self.samplePlaybackProgress(
                    at: self.player.currentTime(),
                    publishesUI: self.shouldPublishPlaybackProgress,
                    isPlayingOverride: true
                )
                self.completeCurrentPlaybackNaturally()
            }
        }
        let stalledObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? AVPlayerItem === self?.player.currentItem else { return }
            Task { @MainActor in self?.isLoading = self?.wantsPlayback == true }
        }
        let failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? AVPlayerItem === self?.player.currentItem else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in self?.handlePlaybackFailure(error: error) }
        }
        notificationObservers = [endObserver, stalledObserver, failedObserver]
#if os(iOS)
        let routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.recordAudioRouteChange(notification)
            }
        }
        notificationObservers.append(routeChangeObserver)

        let interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleAudioSessionInterruption(notification)
            }
        }
        notificationObservers.append(interruptionObserver)
#endif
    }

    private func observeSettings() {
        settings.$audioQuality
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.invalidatePrefetchedPlaybackForQualityChange()
                }
            }
            .store(in: &playerObservers)

        settings.$automixEnabled
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isEnabled in
                Task { @MainActor [weak self] in
                    self?.handleAutomixSettingChange(isEnabled: isEnabled)
                }
            }
            .store(in: &playerObservers)
    }

    private func invalidatePrefetchedPlaybackForQualityChange() {
        playbackCacheGeneration += 1
        prefetchNearBoundaryRetryKey = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchTaskID = UUID()
        prefetchTrackID = nil
        inFlightPlaybackSources.values.forEach { $0.task.cancel() }
        inFlightPlaybackSources.removeAll()
        prefetchAttemptedTrackIDs.removeAll()
        cachedPlaybackSources.removeAll()
        prefixCacheRevision += 1
        let revision = prefixCacheRevision
        Task {
            await prefixCache.retain(trackIDs: [], revision: revision)
        }
        synchronizeQueuePrefetch()
    }

    private func handleAutomixSettingChange(isEnabled: Bool) {
        guard !isEnabled else {
            exhaustedAutomixProfileKey = nil
            ensureAutomixTail()
            return
        }

        let wasWaitingAtBoundary = boundaryWaitingTrackID != nil
        cancelRecommendationRequest()
        resetAutomixSelectionState()
        exhaustedAutomixProfileKey = nil
        if wasWaitingAtBoundary {
            finishAtEndOfQueue()
        }
        guard let currentIndex = queue.currentIndex else { return }
        let generatedIndices = IndexSet(queue.tracks.indices.filter { index in
            index > currentIndex && automixTrackIDs.contains(queue.tracks[index].id)
        })
        let result = queue.removeTracks(at: generatedIndices)
        guard !result.removedTracks.isEmpty else { return }
        queueStructureRevision += 1
        automixTrackIDs.subtract(result.removedTracks.map(\.id))
        publishQueue()
    }

    private func installTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }

        let seconds = shouldPublishPlaybackProgress
            ? Self.foregroundProgressInterval
            : Self.backgroundProgressInterval
        let observerID = UUID()
        timeObserverID = observerID
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: seconds, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, self.timeObserverID == observerID else { return }
                self.samplePlaybackProgress(
                    at: time,
                    publishesUI: self.shouldPublishPlaybackProgress,
                    allowsContinuityRetry: true
                )
            }
        }
    }

    private func samplePlaybackProgress(
        at time: CMTime,
        publishesUI: Bool,
        isPlayingOverride: Bool? = nil,
        allowsContinuityRetry: Bool = false
    ) {
        let snapshot = playbackSnapshot(at: time)

        if publishesUI {
            if abs(duration - snapshot.duration) > 0.001 {
                progress.duration = snapshot.duration
            }
            if abs(elapsed - snapshot.elapsed) > 0.001 {
                progress.elapsed = snapshot.elapsed
            }
        }

        if let track = currentTrack,
           listeningSession.trackID == track.id,
           listeningSession.update(
               elapsed: snapshot.elapsed,
               duration: snapshot.duration,
               isPlaying: isPlayingOverride ?? isPlaying
        ) {
            recordQualifiedListen(to: track)
        }

        if allowsContinuityRetry {
            retryContinuityWorkNearBoundaryIfNeeded(snapshot: snapshot)
        }
    }

    private func recordQualifiedListen(to track: Track) {
        let preferenceWeight: Double
        if automixTrackIDs.contains(track.id) {
            preferenceWeight = 0.1
        } else if homeGeneratedTrackIDs.contains(track.id) {
            preferenceWeight = 0.2
        } else {
            preferenceWeight = 1
        }
        listeningHistory.recordListen(
            to: track,
            preferenceWeight: preferenceWeight
        )
        if !resolvedPlaybackHabitIDs.contains(playbackHabitID) {
            recordPlaybackHabit(.qualifiedPlay, for: track)
        }
    }

    private func recordManualDepartureFromCurrentTrack() {
        guard let track = currentTrack,
              resolvedPlaybackHabitIDs.insert(playbackHabitID).inserted else { return }
        let snapshot = playbackSnapshot()
        let isEarlyDeparture = snapshot.duration > 0
            ? snapshot.elapsed / snapshot.duration < 0.40
            : snapshot.elapsed < 30
        if isEarlyDeparture, automixTrackIDs.contains(track.id) {
            automixSelectionSession?.record(track, outcome: .skippedEarly)
        }
        recordPlaybackHabit(
            .earlyManualSkip,
            for: track,
            progress: snapshot.elapsed,
            duration: snapshot.duration
        )
    }

    private func recordPlaybackHabit(
        _ outcome: PlaybackHabitOutcome,
        for track: Track,
        progress: Double? = nil,
        duration: Double? = nil,
        isAutomix: Bool? = nil,
        playbackID: UUID? = nil
    ) {
        let isCurrentTrack = currentTrack?.id == track.id
        let snapshot = isCurrentTrack && (progress == nil || duration == nil)
            ? playbackSnapshot()
            : nil
        playbackHabits.record(
            track: track,
            outcome: outcome,
            progress: progress ?? snapshot?.elapsed,
            duration: duration ?? snapshot?.duration ?? track.duration,
            isAutomix: isAutomix ?? (
                automixTrackIDs.contains(track.id) || homeGeneratedTrackIDs.contains(track.id)
            ),
            sessionID: playbackHabitSessionID,
            playbackID: playbackID ?? (isCurrentTrack ? playbackHabitID : nil)
        )
    }

    private func recordExhaustedPlaybackFailure(for track: Track) {
        guard resolvedPlaybackHabitIDs.insert(playbackHabitID).inserted else { return }
        if automixTrackIDs.contains(track.id) {
            automixSelectionSession?.record(track, outcome: .playbackFailed)
        }
        recordPlaybackHabit(.playFailure, for: track)
    }

    /// A bad generated stream should not end an otherwise healthy queue. Keep
    /// this bounded so a run of broken recommendations cannot loop forever.
    private func advancePastFailedAutomixTrack(_ failedTrack: Track) -> Bool {
        guard currentTrack?.id == failedTrack.id,
              automixTrackIDs.contains(failedTrack.id),
              consecutiveAutomixPlaybackFailureCount < 3 else { return false }

        if let nextTrack = queue.takeNext(after: failedTrack) {
            consecutiveAutomixPlaybackFailureCount += 1
            queueTransitionStartedAt = ProcessInfo.processInfo.systemUptime
            wantsPlayback = true
            playQueuedTrack(nextTrack)
            return true
        }
        guard settings.automixEnabled else { return false }
        consecutiveAutomixPlaybackFailureCount += 1
        queueTransitionStartedAt = ProcessInfo.processInfo.systemUptime
        wantsPlayback = true
        waitForAutomix(after: failedTrack)
        return true
    }

    private func retryContinuityWorkNearBoundaryIfNeeded(
        snapshot: (elapsed: Double, duration: Double)
    ) {
        guard wantsPlayback,
              isPlaying,
              snapshot.duration > 0,
              snapshot.duration - snapshot.elapsed <= 30,
              let currentTrack else { return }

        if queue.currentAndUpcomingTracks.dropFirst().isEmpty,
           recommendationTask == nil,
           automixNearBoundaryRetryTrackID != currentTrack.id {
            automixNearBoundaryRetryTrackID = currentTrack.id
            exhaustedAutomixProfileKey = nil
            ensureAutomixTail()
        }

        guard let nextTrack = prefetchTracks.first,
              prefetchTask == nil,
              prefetchAttemptedTrackIDs.contains(nextTrack.id) else { return }
        if let cached = cachedPlaybackSources[nextTrack.id] {
            if isUsable(cached) {
                // HLS has no byte prefix to warm. A progressive source without
                // a prefix is only partially warm and should retry the byte
                // download while reusing its already-validated URL.
                guard cached.source.delivery == .progressive,
                      cached.cachedPrefix == nil else {
                    return
                }
            } else {
                cachedPlaybackSources.removeValue(forKey: nextTrack.id)
                Task {
                    await prefixCache.remove(nextTrack.id)
                }
            }
        }
        let retryKey = "\(currentTrack.id)\u{1F}\(nextTrack.id)"
        guard prefetchNearBoundaryRetryKey != retryKey else { return }
        prefetchNearBoundaryRetryKey = retryKey
        prefetchAttemptedTrackIDs.remove(nextTrack.id)
        startNextPrefetchIfNeeded()
    }

    private func playbackSnapshot(at time: CMTime? = nil) -> (elapsed: Double, duration: Double) {
        let rawElapsed: Double
#if os(iOS)
        if time == nil, isVocalMixEngaged {
            rawElapsed = bufferedVocalMixPlayer?.currentTime ?? vocalMixResumePosition
        } else {
            rawElapsed = (time ?? player.currentTime()).seconds
        }
#else
        rawElapsed = (time ?? player.currentTime()).seconds
#endif
        let safeElapsed = rawElapsed.isFinite ? max(rawElapsed, 0) : 0
        let itemDuration = player.currentItem?.duration.seconds ?? 0
        let resolvedDuration = currentTrack?.playbackDuration(
            resolvedDuration: resolvedPlaybackDuration,
            mediaDuration: itemDuration
        ) ?? 0
        let safeDuration = resolvedDuration.isFinite ? max(resolvedDuration, 0) : 0
        let boundedElapsed = safeDuration > 0
            ? min(safeElapsed, safeDuration)
            : safeElapsed
        return (boundedElapsed, safeDuration)
    }

    private func currentPlaybackElapsed() -> Double {
        playbackSnapshot().elapsed
    }

    private func currentPlaybackTime() -> CMTime {
#if os(iOS)
        if isVocalMixEngaged {
            return CMTime(
                seconds: bufferedVocalMixPlayer?.currentTime ?? vocalMixResumePosition,
                preferredTimescale: 600
            )
        }
#endif
        return player.currentTime()
    }

    private func creditPlaybackThroughCurrentTimeIfNeeded() {
        guard let currentTrack,
              listeningSession.trackID == currentTrack.id,
              isPlaying || player.timeControlStatus == .playing else { return }
#if os(iOS)
        if isVocalMixEngaged, let bufferedVocalMixPlayer {
            samplePlaybackProgress(
                at: CMTime(
                    seconds: bufferedVocalMixPlayer.currentTime,
                    preferredTimescale: 600
                ),
                publishesUI: shouldPublishPlaybackProgress,
                isPlayingOverride: true
            )
            return
        }
#endif
        samplePlaybackProgress(
            at: player.currentTime(),
            publishesUI: shouldPublishPlaybackProgress,
            isPlayingOverride: true
        )
    }

    private func observe(_ item: AVPlayerItem) {
        itemObservers.removeAll()
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                Task { @MainActor in
                    guard let self, item === self.player.currentItem else { return }
                    switch status {
                    case .unknown:
                        self.isLoading = self.wantsPlayback
                    case .readyToPlay:
                        Self.logger.info(
                            "AVPlayer item ready for \(self.currentTrack?.id ?? "<none>", privacy: .public)"
                        )
                        self.emitPlaybackReadyHaptic()
                        self.requestPlayerPlayback()
                    case .failed:
                        self.handlePlaybackFailure(error: item?.error)
                    @unknown default:
                        self.handlePlaybackFailure(fallback: "The audio player entered an unknown state.")
                    }
                }
            }
            .store(in: &itemObservers)
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
#if os(iOS)
        if isVocalMixEngaged {
            if case .active = vocalMixPhase {
                isPlaying = bufferedVocalMixPlayer?.isPlaying == true
            } else {
                isPlaying = false
            }
            isLoading = false
            updateNowPlaying()
            return
        }
#endif
        let wasPlaying = isPlaying
        if wasPlaying, status != .playing {
            // Credit the final interval before a pause or stall. Background
            // sampling is intentionally coarse, so waiting for the next tick
            // could otherwise lose nearly a second of real playback.
            samplePlaybackProgress(
                at: player.currentTime(),
                publishesUI: shouldPublishPlaybackProgress,
                isPlayingOverride: true
            )
        }

        switch status {
        case .playing:
#if os(iOS)
            cancelAudioSessionActivationRetry(resetAttemptCount: true)
#endif
            consecutiveAutomixPlaybackFailureCount = 0
            isPlaying = true
            isLoading = false
            if let transitionStartedAt = queueTransitionStartedAt {
                let milliseconds = max(
                    (ProcessInfo.processInfo.systemUptime - transitionStartedAt) * 1_000,
                    0
                )
                Self.logger.info(
                    "Queue handoff reached playing in \(milliseconds, format: .fixed(precision: 1)) ms"
                )
                queueTransitionStartedAt = nil
            }
        case .waitingToPlayAtSpecifiedRate:
            isPlaying = false
            isLoading = wantsPlayback
        case .paused:
            isPlaying = false
            if boundaryWaitingTrackID == nil,
               let currentItem = player.currentItem,
               currentItem.status != .unknown {
                isLoading = false
            }
        @unknown default:
            isPlaying = false
        }
        if status == .playing {
            startSpeculativePrefetchIfNeeded()
            ensureAutomixTail()
        }
        updateNowPlaying()
    }

    private func handlePlaybackFailure(error: Error? = nil, fallback: String = "Unable to play this audio stream.") {
        creditPlaybackThroughCurrentTimeIfNeeded()
        let event = player.currentItem?.errorLog()?.events.last
        let diagnosticDetails = playbackFailureDiagnosticDetails(
            error: error,
            fallback: fallback
        )
        let retryError = error ?? event.map {
            NSError(
                domain: $0.errorDomain,
                code: $0.errorStatusCode,
                userInfo: [NSLocalizedDescriptionKey: $0.errorComment ?? fallback]
            )
        }
        if let retryError,
           let currentTrack,
           scheduleAutomaticPlaybackRetry(after: retryError, for: currentTrack) {
            return
        }

        let failedTrack = currentTrack
        if let failedTrack {
            recordExhaustedPlaybackFailure(for: failedTrack)
        }

        if let error {
            let nsError = error as NSError
            Self.logger.error("AVPlayer failed: domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .public)")
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
                Self.logger.error("AVPlayer underlying error: domain=\(underlying.domain, privacy: .public) code=\(underlying.code, privacy: .public) description=\(underlying.localizedDescription, privacy: .public)")
            }
            if let event {
                let detail = event.errorComment?.isEmpty == false ? event.errorComment! : fallback
                Self.logger.error("AVPlayer error log: domain=\(event.errorDomain, privacy: .public) code=\(event.errorStatusCode, privacy: .public) detail=\(detail, privacy: .public)")
            }
            errorMessage = error.localizedDescription
            AppErrorReporter.record(
                error,
                source: "AVPlayer",
                message: "Audio playback failed.",
                details: diagnosticDetails
            )
        } else if let event {
            let detail = event.errorComment?.isEmpty == false ? event.errorComment! : fallback
            Self.logger.error("AVPlayer error log: domain=\(event.errorDomain, privacy: .public) code=\(event.errorStatusCode, privacy: .public) detail=\(detail, privacy: .public)")
            errorMessage = "\(detail) (\(event.errorDomain), \(event.errorStatusCode))"
            AppErrorReporter.record(
                message: detail,
                source: "AVPlayer",
                details: diagnosticDetails,
                errorDomain: event.errorDomain,
                errorCode: event.errorStatusCode
            )
        } else {
            Self.logger.error("AVPlayer failed without an NSError or error-log event")
            errorMessage = fallback
            AppErrorReporter.record(
                message: fallback,
                source: "AVPlayer",
                details: diagnosticDetails
            )
        }
        if let failedTrack, advancePastFailedAutomixTrack(failedTrack) {
            return
        }

        wantsPlayback = false
        queueTransitionStartedAt = nil
        isPlaying = false
        isLoading = false
        player.pause()
        emitPlaybackFailureHaptic()
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        updateNowPlaying()
    }

    private func playbackFailureDiagnosticDetails(
        error: Error?,
        fallback: String
    ) -> String {
        let item = player.currentItem
        var lines = [
            "Track ID: \(currentTrack?.id ?? "<none>")",
            "Player: timeControl=\(Self.timeControlStatusDescription(player.timeControlStatus)); rate=\(Self.formatted(player.rate)); wantsPlayback=\(wantsPlayback); allowsExternalPlayback=\(player.allowsExternalPlayback); externalPlaybackActive=\(player.isExternalPlaybackActive)",
            "Position: elapsed=\(Self.formatted(CMTimeGetSeconds(player.currentTime()))); published=\(Self.formatted(progress.elapsed)); duration=\(Self.formatted(progress.duration))",
            "Item: status=\(item.map { Self.playerItemStatusDescription($0.status) } ?? "none"); bufferEmpty=\(item?.isPlaybackBufferEmpty ?? false); bufferFull=\(item?.isPlaybackBufferFull ?? false); likelyToKeepUp=\(item?.isPlaybackLikelyToKeepUp ?? false); loadedRanges=\(Self.timeRangesDescription(item?.loadedTimeRanges ?? []))",
            "Waiting reason: \(player.reasonForWaitingToPlay?.rawValue ?? "none")"
        ]

        if let source = activePlaybackDiagnostics {
            lines.append(
                "Source: delivery=\(source.delivery.rawValue); mime=\(source.mimeType); bitrate=\(source.bitrate); contentLength=\(source.contentLength); cachedPrefix=\(source.cachedPrefixByteCount)"
            )
        } else {
            lines.append("Source: unavailable")
        }

#if os(iOS)
        lines.append(Self.audioSessionDescription(AVAudioSession.sharedInstance()))
#endif

        if let error {
            lines.append(contentsOf: Self.errorChainDescriptions(error))
        } else {
            lines.append("Error chain: unavailable; fallback=\(fallback)")
        }

        if let errorEvents = item?.errorLog()?.events {
            lines.append("Item error log: events=\(errorEvents.count)")
            for (index, logEvent) in errorEvents.suffix(3).enumerated() {
                lines.append(
                    "Item error[\(index)]: domain=\(logEvent.errorDomain); code=\(logEvent.errorStatusCode); comment=\(logEvent.errorComment ?? "<none>"); playbackSession=\(logEvent.playbackSessionID ?? "<none>")"
                )
            }
        } else {
            lines.append("Item error log: unavailable")
        }

        if let accessEvent = item?.accessLog()?.events.last {
            lines.append(
                "Item access: requests=\(accessEvent.numberOfMediaRequests); bytes=\(accessEvent.numberOfBytesTransferred); transferDuration=\(Self.formatted(accessEvent.transferDuration)); startupTime=\(Self.formatted(accessEvent.startupTime)); indicatedBitrate=\(Self.formatted(accessEvent.indicatedBitrate)); observedBitrate=\(Self.formatted(accessEvent.observedBitrate)); durationWatched=\(Self.formatted(accessEvent.durationWatched)); playbackType=\(accessEvent.playbackType ?? "<none>")"
            )
        } else {
            lines.append("Item access: unavailable")
        }

        return lines.joined(separator: "\n")
    }

#if os(iOS)
    private func handleAudioSessionInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        switch type {
        case .began:
            isAudioSessionInterrupted = true
            playbackRequestedDuringAudioInterruption = false
            audioSessionActivationRetryTask?.cancel()
            audioSessionActivationRetryTask = nil
            if isVocalMixEngaged {
                // This also prevents a still-preparing renderer from auto-starting
                // while the audio session is interrupted.
                bufferedVocalMixPlayer?.pause()
                isPlaying = false
                updateNowPlaying()
            }
        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = options.contains(.shouldResume)
                || playbackRequestedDuringAudioInterruption
                || needsAudioSessionActivationRetry

            isAudioSessionInterrupted = false
            playbackRequestedDuringAudioInterruption = false
            guard wantsPlayback, shouldResume else { return }
            requestPlayerPlayback()
        @unknown default:
            break
        }
    }

    private func recordAudioRouteChange(_ notification: Notification) {
        let rawReason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?
            .uintValue
        let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        let previousRoute = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
            as? AVAudioSessionRouteDescription
        let session = AVAudioSession.sharedInstance()
        let details = [
            "Reason: \(Self.routeChangeReasonDescription(reason)); raw=\(rawReason.map(String.init) ?? "<none>")",
            "Previous outputs: \(Self.audioOutputsDescription(previousRoute?.outputs ?? []))",
            Self.audioSessionDescription(session),
            "Player: timeControl=\(Self.timeControlStatusDescription(player.timeControlStatus)); rate=\(Self.formatted(player.rate)); wantsPlayback=\(wantsPlayback); allowsExternalPlayback=\(player.allowsExternalPlayback); externalPlaybackActive=\(player.isExternalPlaybackActive)",
            "Item: status=\(player.currentItem.map { Self.playerItemStatusDescription($0.status) } ?? "none"); trackID=\(currentTrack?.id ?? "<none>")"
        ].joined(separator: "\n")

        Self.logger.info(
            "Audio route changed: reason=\(Self.routeChangeReasonDescription(reason), privacy: .public); outputs=\(Self.audioOutputsDescription(session.currentRoute.outputs), privacy: .public)"
        )
        AppErrorReporter.record(
            message: "The audio output route changed.",
            source: "Audio Route",
            details: details
        )
        if wantsPlayback, needsAudioSessionActivationRetry {
            requestPlayerPlayback()
        }
    }

    private static func audioSessionDescription(_ session: AVAudioSession) -> String {
        "Audio session: category=\(session.category.rawValue); mode=\(session.mode.rawValue); policy=\(session.routeSharingPolicy.rawValue); outputs=\(audioOutputsDescription(session.currentRoute.outputs)); sampleRate=\(formatted(session.sampleRate)); channels=\(session.outputNumberOfChannels); outputLatency=\(formatted(session.outputLatency)); ioBufferDuration=\(formatted(session.ioBufferDuration)); otherAudioPlaying=\(session.isOtherAudioPlaying)"
    }

    private static func audioOutputsDescription(
        _ outputs: [AVAudioSessionPortDescription]
    ) -> String {
        guard !outputs.isEmpty else { return "none" }
        return outputs.map { output in
            let channelCount = output.channels?.count ?? 0
            return "\(output.portType.rawValue)(channels=\(channelCount))"
        }.joined(separator: ",")
    }

    private static func routeChangeReasonDescription(
        _ reason: AVAudioSession.RouteChangeReason?
    ) -> String {
        guard let reason else { return "unavailable" }
        switch reason {
        case .unknown:
            return "unknown"
        case .newDeviceAvailable:
            return "newDeviceAvailable"
        case .oldDeviceUnavailable:
            return "oldDeviceUnavailable"
        case .categoryChange:
            return "categoryChange"
        case .override:
            return "override"
        case .wakeFromSleep:
            return "wakeFromSleep"
        case .noSuitableRouteForCategory:
            return "noSuitableRouteForCategory"
        case .routeConfigurationChange:
            return "routeConfigurationChange"
        @unknown default:
            return "unknown(\(reason.rawValue))"
        }
    }
#endif

    private static func errorChainDescriptions(_ error: Error) -> [String] {
        var lines: [String] = []
        var current: NSError? = error as NSError
        var seen: Set<ObjectIdentifier> = []
        var depth = 0

        while let nsError = current, depth < 8 {
            let identifier = ObjectIdentifier(nsError)
            guard seen.insert(identifier).inserted else {
                lines.append("Error chain[\(depth)]: cycle detected")
                break
            }
            let reason = nsError.localizedFailureReason
                .flatMap { $0.isEmpty ? nil : $0 } ?? "<none>"
            let hexCode = String(
                format: "0x%08X",
                UInt32(bitPattern: Int32(truncatingIfNeeded: nsError.code))
            )
            let userInfoKeys = nsError.userInfo.keys
                .map { String(describing: $0) }
                .sorted()
                .joined(separator: ",")
            lines.append(
                "Error chain[\(depth)]: domain=\(nsError.domain); code=\(nsError.code) (\(hexCode)); reason=\(reason); userInfoKeys=\(userInfoKeys.isEmpty ? "<none>" : userInfoKeys)"
            )
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return lines
    }

    private static func timeControlStatusDescription(
        _ status: AVPlayer.TimeControlStatus
    ) -> String {
        switch status {
        case .paused:
            return "paused"
        case .waitingToPlayAtSpecifiedRate:
            return "waiting"
        case .playing:
            return "playing"
        @unknown default:
            return "unknown(\(status.rawValue))"
        }
    }

    private static func playerItemStatusDescription(
        _ status: AVPlayerItem.Status
    ) -> String {
        switch status {
        case .unknown:
            return "unknown"
        case .readyToPlay:
            return "readyToPlay"
        case .failed:
            return "failed"
        @unknown default:
            return "unknown(\(status.rawValue))"
        }
    }

    private static func timeRangesDescription(_ values: [NSValue]) -> String {
        guard !values.isEmpty else { return "none" }
        return values.prefix(3).map { value in
            let range = value.timeRangeValue
            return "\(formatted(CMTimeGetSeconds(range.start)))-\(formatted(CMTimeGetSeconds(CMTimeRangeGetEnd(range))))"
        }.joined(separator: ",")
    }

    private static func formatted<T: BinaryFloatingPoint>(_ value: T) -> String {
        let doubleValue = Double(value)
        guard doubleValue.isFinite else { return String(describing: doubleValue) }
        return String(format: "%.3f", doubleValue)
    }

    @discardableResult
    private func scheduleAutomaticPlaybackRetry(
        after error: Error,
        for track: Track
    ) -> Bool {
        guard wantsPlayback,
              currentTrack?.id == track.id,
              Self.isRecoverablePlaybackNetworkError(error) else { return false }
        if playbackRetryTask != nil { return true }
        guard let delay = Self.automaticPlaybackRetryDelayNanoseconds(
            forAttempt: automaticPlaybackRetryCount + 1
        ) else { return false }

        // A retry can fail while rebuilding, when AVPlayer has no current item.
        // Preserve the published position in that case instead of falling back
        // to the zero time reported by an empty player.
        let resumePosition = max(progress.elapsed, currentPlaybackElapsed())
        automaticPlaybackRetryCount += 1
        let attempt = automaticPlaybackRetryCount

        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        player.pause()
        itemObservers.removeAll()
        player.replaceCurrentItem(with: nil)
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        isPlaying = false
        isLoading = true
        errorMessage = "Network interrupted. Retrying playback…"
        AppErrorReporter.record(
            error,
            source: "Playback Retry",
            message: "A network interruption triggered an automatic playback retry.",
            details: "Track ID: \(track.id); attempt: \(attempt)"
        )
        updateNowPlaying()

        playbackRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self,
                  self.wantsPlayback,
                  self.currentTrack?.id == track.id else { return }
            self.playbackRetryTask = nil
            self.startPlayback(
                track,
                automaticRetryPosition: resumePosition
            )
        }
        return true
    }

    private func cancelAutomaticPlaybackRetry(resetAttemptCount: Bool) {
        playbackRetryTask?.cancel()
        playbackRetryTask = nil
        if resetAttemptCount {
            automaticPlaybackRetryCount = 0
        }
    }

    static func automaticPlaybackRetryDelayNanoseconds(forAttempt attempt: Int) -> UInt64? {
        guard attempt > 0, automaticPlaybackRetryDelays.indices.contains(attempt - 1) else {
            return nil
        }
        return automaticPlaybackRetryDelays[attempt - 1]
    }

    static func audioSessionActivationRetryDelayNanoseconds(forAttempt attempt: Int) -> UInt64? {
        guard attempt > 0,
              audioSessionActivationRetryDelays.indices.contains(attempt - 1) else {
            return nil
        }
        return audioSessionActivationRetryDelays[attempt - 1]
    }

    static func isRecoverablePlaybackNetworkError(_ error: Error) -> Bool {
        let recoverableCodes: Set<URLError.Code> = [
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
            .notConnectedToInternet,
            .secureConnectionFailed,
            .internationalRoamingOff,
            .callIsActive,
            .dataNotAllowed
        ]
        var currentError: NSError? = error as NSError
        for _ in 0..<8 {
            guard let nsError = currentError else { break }
            if nsError.domain == NSURLErrorDomain,
               recoverableCodes.contains(URLError.Code(rawValue: nsError.code)) {
                return true
            }
            currentError = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }

        // The WebKit bridge crosses a JavaScript boundary, so native URL error
        // metadata is sometimes reduced to its message before it reaches Swift.
        let message = error.localizedDescription.lowercased()
        return [
            "timed out",
            "connection was lost",
            "appears to be offline",
            "not connected to the internet",
            "secure connection to fail",
            "could not connect to the server",
            "cannot connect to host"
        ].contains { message.contains($0) }
    }

    private func emitPlaybackReadyHaptic() {
        guard isHandsetPresentationActive, !didEmitPlaybackReadyHaptic else { return }
        didEmitPlaybackReadyHaptic = true
        AppHaptics.success()
    }

    private func emitPlaybackFailureHaptic() {
        guard isHandsetPresentationActive, !didEmitPlaybackFailureHaptic else { return }
        didEmitPlaybackFailureHaptic = true
        AppHaptics.error()
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if (self.player.currentItem == nil || self.player.currentItem?.status == .failed),
               let currentTrack = self.currentTrack {
                self.retryPlaybackIntentionally(currentTrack)
            } else if self.duration > 0,
                      self.currentPlaybackElapsed() >= max(self.duration - 0.25, 0) {
                self.wantsPlayback = true
                self.advanceQueue()
            } else {
                self.wantsPlayback = true
                self.requestPlayerPlayback()
            }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            self?.creditPlaybackThroughCurrentTimeIfNeeded()
            self?.cancelAutomaticPlaybackRetry(resetAttemptCount: false)
            self?.queueTransitionStartedAt = nil
            self?.wantsPlayback = false
            self?.boundaryWaitingTrackID = nil
            self?.player.pause()
#if os(iOS)
            self?.bufferedVocalMixPlayer?.pause()
#endif
            self?.isPlaying = false
            self?.isLoading = false
            self?.updateNowPlaying()
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        commands.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        let snapshot = playbackSnapshot()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate:
                isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        if let nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = nowPlayingArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
#if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = player.timeControlStatus == .playing ? .playing : .paused
#endif
    }

    private func loadNowPlayingArtwork(for track: Track) {
        guard nowPlayingArtwork == nil else { return }
        let urls = [track.largeArtwork, track.artwork]
            .compactMap { $0 }
            .reduce(into: [URL]()) { result, url in
                if !result.contains(url) { result.append(url) }
            }
        guard !urls.isEmpty else { return }
        artworkTask = Task { [weak self] in
            guard let self else { return }
            for url in urls {
                do {
                    var request = URLRequest(url: url, timeoutInterval: 30)
                    request.httpShouldHandleCookies = false
                    let (data, response) = try await artworkSession.data(for: request)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse,
                          (200...299).contains(http.statusCode) else { continue }
#if canImport(UIKit)
                    guard let image = UIImage(data: data) else { continue }
#elseif canImport(AppKit)
                    guard let image = NSImage(data: data) else { continue }
#endif
                    guard currentTrack?.id == track.id else { return }
                    let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    artworkCache.setObject(artwork, forKey: track.id as NSString)
                    nowPlayingArtwork = artwork
                    artworkTask = nil
                    updateNowPlaying()
                    return
                } catch is CancellationError {
                    return
                } catch {
                    Self.logger.error("Artwork download failed: \(error.localizedDescription, privacy: .public)")
                    AppErrorReporter.record(
                        error,
                        source: "Artwork",
                        message: "Unable to download now-playing artwork.",
                        details: "Track ID: \(track.id)"
                    )
                }
            }
            if currentTrack?.id == track.id { artworkTask = nil }
        }
    }
}
