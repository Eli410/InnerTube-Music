import AVFoundation
import Combine
import MediaPlayer
import Network
import OSLog
#if canImport(UIKit)
import UIKit
#endif

private final class PlaybackNetworkPathObserver: @unchecked Sendable {
    static let shared = PlaybackNetworkPathObserver()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.eli.innertubemusic.playback-network-path")
    private let lock = NSLock()
    private var latestDescription = "status unknown"

    private init() {
        latestDescription = Self.describe(monitor.currentPath)
        monitor.pathUpdateHandler = { [weak self] path in
            self?.lock.withLock {
                self?.latestDescription = Self.describe(path)
            }
        }
        monitor.start(queue: queue)
    }

    func snapshot() -> String {
        lock.withLock { latestDescription }
    }

    private static func describe(_ path: NWPath) -> String {
        let status: String
        switch path.status {
        case .satisfied: status = "satisfied"
        case .requiresConnection: status = "requires connection"
        case .unsatisfied: status = "unsatisfied"
        @unknown default: status = "unknown"
        }
        let interfaces: [(NWInterface.InterfaceType, String)] = [
            (.cellular, "cellular"),
            (.wifi, "wifi"),
            (.wiredEthernet, "wired ethernet"),
            (.loopback, "loopback"),
            (.other, "other")
        ]
        let interface = interfaces.first(where: { path.usesInterfaceType($0.0) })?.1 ?? "none"
        return [
            "status \(status)",
            "interface \(interface)",
            "expensive \(path.isExpensive)",
            "constrained \(path.isConstrained)",
            "IPv4 \(path.supportsIPv4)",
            "IPv6 \(path.supportsIPv6)",
            "DNS \(path.supportsDNS)"
        ].joined(separator: "; ")
    }
}
#if canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
private func centerCroppedSquare(_ image: UIImage) -> UIImage {
    guard image.size.width > 0, image.size.height > 0 else { return image }

    let edge = min(image.size.width, image.size.height)
    let squareSize = CGSize(width: edge, height: edge)
    let scale = max(edge / image.size.width, edge / image.size.height)
    let drawSize = CGSize(
        width: image.size.width * scale,
        height: image.size.height * scale
    )
    let drawRect = CGRect(
        x: (edge - drawSize.width) / 2,
        y: (edge - drawSize.height) / 2,
        width: drawSize.width,
        height: drawSize.height
    )
    let format = UIGraphicsImageRendererFormat.preferred()
    format.scale = image.scale
    format.opaque = false
    return UIGraphicsImageRenderer(size: squareSize, format: format).image { _ in
        image.draw(in: drawRect)
    }
}
#elseif canImport(AppKit)
private func centerCroppedSquare(_ image: NSImage) -> NSImage {
    guard image.size.width > 0, image.size.height > 0 else { return image }

    let edge = min(image.size.width, image.size.height)
    let squareSize = CGSize(width: edge, height: edge)
    let scale = max(edge / image.size.width, edge / image.size.height)
    let drawSize = CGSize(
        width: image.size.width * scale,
        height: image.size.height * scale
    )
    let drawRect = CGRect(
        x: (edge - drawSize.width) / 2,
        y: (edge - drawSize.height) / 2,
        width: drawSize.width,
        height: drawSize.height
    )
    return NSImage(size: squareSize, flipped: false) { _ in
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1)
        return true
    }
}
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
    let loudnessDb: Double?
    let bitrate: Int
    let client: String
    let candidateIndex: Int
    let streamGeneration: Int?
    let playerFetches: [PlaybackPlayerFetch]
    let poEvents: [PlaybackPOEvent]
    let streamCandidates: [PlaybackStreamCandidate]
    let resolutionContext: String
    let diagnosticsCapturedUptime: TimeInterval
    let clientPreparationMilliseconds: Double?
    let firstCandidateReadyMilliseconds: Double?
    let allPlayerRequestsSettledMilliseconds: Double?
    let bridgeCompletedMilliseconds: Double?
    let selectedPlayerCompletedMilliseconds: Double?
    let selectedCandidateReadyMilliseconds: Double?
    let headers: [String: String]
    let delivery: AudioStream.Delivery
    let contentLength: Int64
    let duration: Double
}

private struct CachedPlaybackSource {
    let source: PlaybackSource
    let cachedAt: Date
    let cachedPrefix: Data?
    let cachedMediaFile: PlaybackCachedMediaFile?
}

private struct InFlightPlaybackSource {
    let id: UUID
    let generation: Int
    let task: Task<PlaybackSource, Error>
}

private struct PreparedPlayback {
    let source: PlaybackSource
    let cachedPrefix: Data?
    let cachedMediaFile: PlaybackCachedMediaFile?
}

private struct PlayerItemBundle {
    let item: AVPlayerItem
    let resourceLoader: ProgressiveMediaResourceLoader?
    let cachedMediaFile: PlaybackCachedMediaFile?
    let diagnostics: ActivePlaybackDiagnostics
}

private struct PreparedSuccessor {
    let track: Track
    let predecessorTrackID: String
    let predecessorItem: AVPlayerItem
    let targetQueueIndex: Int
    let queueStructureRevision: Int
    let playbackCacheGeneration: Int
    let preparedPlayback: PreparedPlayback
    let bundle: PlayerItemBundle
    let enqueuedUptime: TimeInterval
    var readyUptime: TimeInterval?
}

private struct QueuePreloadProfile {
    let id: UUID
    let startedUptime: TimeInterval
    var sessionPreparationMilliseconds: Double?
    var streamLookupMilliseconds: Double?
    var streamValidationMilliseconds: Double?
    var sourceResolutionMilliseconds: Double?
    var prefixFetchMilliseconds: Double?
    var mediaFetchMilliseconds: Double?
    var totalMilliseconds: Double?
    var prefixByteCount = 0
    var mediaByteCount = 0
    var delivery: String?
    var failure: String?
}

private struct ActivePlaybackLoadTrace {
    let id: UUID
    let timestamp: Date
    let startedUptime: TimeInterval
    let track: Track
    let preloadState: PlaybackPreloadState
    let preloadProfileID: UUID?
    var delivery: String?
    var bitrate: Int?
    var sourceClient: String?
    var sourceCandidateIndex: Int?
    var streamGeneration: Int?
    var playerFetches: [PlaybackPlayerFetch] = []
    var poEvents: [PlaybackPOEvent] = []
    var streamCandidates: [PlaybackStreamCandidate] = []
    var resolutionContext: String?
    var resolutionAgeMilliseconds: Double?
    var clientPreparationMilliseconds: Double?
    var firstCandidateReadyMilliseconds: Double?
    var allPlayerRequestsSettledMilliseconds: Double?
    var bridgeCompletedMilliseconds: Double?
    var selectedPlayerCompletedMilliseconds: Double?
    var selectedCandidateReadyMilliseconds: Double?
    var blockedAfterSelectedPlayerMilliseconds: Double?
    var blockedAfterSelectedCandidateMilliseconds: Double?
    let initialNetworkPath: String
    var cachedPrefixByteCount = 0
    var playerItemIdentity: ObjectIdentifier?
    var observedPlayerStartMilliseconds: Double?
    var firstMediaAdvanceMilliseconds: Double?
    var initialEstimatedAudibleMilliseconds: Double?
    var initialOutputRoute: String?
    var audibleEstimateBaseMilliseconds: Double?
    var routeOutputLatencyMilliseconds: Double?
    var routeIOBufferMilliseconds: Double?
    var estimatedAudibleMilliseconds: Double?
    var outputRoute: String?
    var outputRouteSignature: String?
    var stages: [PlaybackLogStage]
}

private struct OutgoingPlaybackTransfer {
    let snapshot: PlaybackTransferSnapshot
    let shouldResumeOnRollback: Bool
}

private struct IncomingPlaybackBackup {
    let transferID: UUID
    let queue: PlaybackQueue
    let currentTrack: Track?
    let wantsPlayback: Bool
    let automixTrackIDs: Set<String>
    let homeGeneratedTrackIDs: Set<String>
    let rotationTrackIDs: Set<String>
    let seenTrackIDs: Set<String>
    let exhaustedAutomixProfileKey: String?
    let automixSelectionSession: AutomixSelectionSession?
    let automixCandidateBuffer: [AutomixCandidate]
    let automixRemoteSessionID: String?
    let automixRemoteHasContinuation: Bool
    let automixRemoteNativeRankOffset: Int
    let automixRemoteContinuationDepthOffset: Int
    let automixSelectionProfileKey: String?
    let automixPreferredSeedID: String?
    let automixUnproductivePageCount: Int
    let automixMaximumNativeRank: Int
    let automixMaximumContinuationDepth: Int
    let automixNearBoundaryRetryTrackID: String?
    let prefetchNearBoundaryRetryKey: String?
    let boundaryWaitingTrackID: String?
    let elapsed: Double
    let duration: Double
    let resolvedPlaybackDuration: Double
    let audioQualityLabel: String?
    let activeLoudnessDb: Double?
    let errorMessage: String?
    let playerItem: AVPlayerItem?
    let resourceLoader: ProgressiveMediaResourceLoader?
    let cachedMediaFile: PlaybackCachedMediaFile?
    let diagnostics: ActivePlaybackDiagnostics?
    let nowPlayingArtwork: MPMediaItemArtwork?
    let listeningSession: ListeningSessionTracker
    let playbackHabitSessionID: UUID
    let playbackHabitID: UUID
    let resolvedPlaybackHabitIDs: Set<UUID>
    let queueStructureRevision: Int
}

private struct ActivePlaybackDiagnostics {
    let source: PlaybackSource
    let audioQuality: AudioQualityPreference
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

private final class EqualizerItemProcessing: NSObject {
    let processor = EqualizerAudioProcessor()
    var preparation: Task<Bool, Never>?
    var trackLoadingTask: Task<Void, Never>?
    var isPrepared = false
    var isUnavailable = false
}

private struct EqualizerItemReplacement {
    let id: UUID
    let originalItem: AVPlayerItem
    let candidate: PlayerItemBundle
    let originalResourceLoader: ProgressiveMediaResourceLoader?
    let originalCachedMediaFile: PlaybackCachedMediaFile?
    let originalDiagnostics: ActivePlaybackDiagnostics?
    let position: Double
}

enum PlaybackPreferenceContext: Equatable {
    case intentional
    case homeGenerated
    case rotation
}

enum PlaybackTransferError: LocalizedError, Equatable {
    case noCurrentPlayback
    case localOwnershipRequired
    case transferAlreadyInProgress
    case transferNotPrepared
    case transferIDMismatch
    case seekFailed

    var errorDescription: String? {
        switch self {
        case .noCurrentPlayback:
            "There is no current playback session to transfer."
        case .localOwnershipRequired:
            "This device does not currently own playback."
        case .transferAlreadyInProgress:
            "Another playback transfer is already in progress."
        case .transferNotPrepared:
            "Playback has not finished preparing for transfer."
        case .transferIDMismatch:
            "The playback transfer no longer matches the active request."
        case .seekFailed:
            "The receiving device could not seek to the transferred position."
        }
    }
}

@MainActor
final class PlaybackProgressState: ObservableObject {
    @Published fileprivate(set) var elapsed: Double = 0
    @Published fileprivate(set) var duration: Double = 0

    /// Updates progress displayed by a playback presentation. PlayerStore uses
    /// the same state for local AVPlayer samples, while handoff can maintain a
    /// separate read-only instance for playback owned by another device.
    func update(elapsed: Double, duration: Double) {
        let sanitizedDuration = duration.isFinite ? max(duration, 0) : 0
        let sanitizedElapsed = elapsed.isFinite ? max(elapsed, 0) : 0
        self.duration = sanitizedDuration
        self.elapsed = sanitizedDuration > 0
            ? min(sanitizedElapsed, sanitizedDuration)
            : sanitizedElapsed
    }
}

@MainActor
final class PlayerStore: ObservableObject {
    private static let maximumDisplayedQueueTrackCount = 30
    private static let maximumPrefetchedAutomixTrackCount = 5
    private static let maximumPrefetchedArtworkCount = 4
    private static let queuePreloadDuration: TimeInterval = 10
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
    @Published private(set) var displayedQueueTracks: [Track] = []
    @Published private(set) var automixTrackIDs: Set<String> = []
    @Published private(set) var isLoadingAutomix = false
    @Published private(set) var hasLocalPlaybackOwnership = true
    @Published private(set) var localPlaybackOwnershipRevision: Int64 = 0
    @Published private(set) var playbackPositionDiscontinuityRevision: UInt64 = 0
    @Published private(set) var companionCommandAvailabilityRevision: UInt64 = 0
    @Published private(set) var companionArtworkData: Data?
    @Published var errorMessage: String?
    @Published private(set) var equalizerStatusText = "Play a song to preview the equalizer."

    private(set) var playbackIntentRevision: UInt64 = 0

    let progress = PlaybackProgressState()
    var elapsed: Double { progress.elapsed }
    var duration: Double { progress.duration }
    /// Handoff uses this only while a newly claimed destination is waiting for
    /// AVPlayer to report `.playing`; ordinary presence still uses `isPlaying`.
    var hasPendingPlaybackIntent: Bool { wantsPlayback }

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
        guard acceptsLocalPlaybackCommands else { return false }
        return queue.currentAndUpcomingTracks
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
    private let playbackLog: PlaybackLogStore
    private let equalizer: EqualizerStore
    private let equalizerItems = NSMapTable<AVPlayerItem, EqualizerItemProcessing>(
        keyOptions: .weakMemory, valueOptions: .strongMemory
    )
    private var equalizerConversionTask: Task<Void, Never>?
    private var equalizerConversionID: UUID?
    private var equalizerConversionAttempt: String?
    private var equalizerRouteKey: String?
    private var equalizerReplacement: EqualizerItemReplacement?
    private var equalizerRollbackID: UUID?
    private var equalizerRollbackPosition: Double?
    private var equalizerReplacementTimeout: Task<Void, Never>?
    private var equalizerSwapInProgress: Bool {
        equalizerReplacement != nil || equalizerRollbackID != nil
    }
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
    private let player = AVQueuePlayer()
    private var queue = PlaybackQueue()
    private var homeGeneratedTrackIDs = Set<String>()
    private var rotationTrackIDs = Set<String>()
    private var timeObserver: Any?
    private var timeObserverID = UUID()
    private var playerObservers: Set<AnyCancellable> = []
    private var itemObservers: Set<AnyCancellable> = []
    private var preparedSuccessorObserver: AnyCancellable?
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
    private let mediaCache = PlaybackMediaCache.shared
    private let hlsCache = PlaybackHLSCache.shared
    private var mediaDownloads: [String: PlaybackMediaDownload] = [:]
    private var inFlightPlaybackSources: [String: InFlightPlaybackSource] = [:]
    private var queuePreloadProfiles: [String: QueuePreloadProfile] = [:]
    private var playbackCacheGeneration = 0
    private var activeResourceLoader: ProgressiveMediaResourceLoader?
    private var activeCachedMediaFile: PlaybackCachedMediaFile?
    private var activePlaybackDiagnostics: ActivePlaybackDiagnostics?
    private var activeLoudnessDb: Double?
    private var playbackRequestID = UUID()
    private var activePlaybackLoadTrace: ActivePlaybackLoadTrace?
    private var startupTimeObserver: Any?
    private var startupTimeObserverID = UUID()
    private var playbackTraceFinalizationTask: Task<Void, Never>?
    private var preparedSuccessor: PreparedSuccessor?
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
    private var outgoingTransfer: OutgoingPlaybackTransfer? {
        didSet { publishCompanionCommandAvailabilityChange(from: oldValue, to: outgoingTransfer) }
    }
    private var pendingIncomingTransfer: PlaybackTransferSnapshot? {
        didSet {
            publishCompanionCommandAvailabilityChange(
                from: oldValue,
                to: pendingIncomingTransfer
            )
        }
    }
    private var incomingRestoreTransferID: UUID? {
        didSet {
            publishCompanionCommandAvailabilityChange(
                from: oldValue,
                to: incomingRestoreTransferID
            )
        }
    }
    private var incomingPlaybackBackup: IncomingPlaybackBackup? {
        didSet {
            publishCompanionCommandAvailabilityChange(
                from: oldValue,
                to: incomingPlaybackBackup
            )
        }
    }
    private var installedIncomingTransferID: UUID?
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
    private var artworkPrefetchTask: Task<Void, Never>?
    private var artworkPrefetchTaskID = UUID()
    private var artworkPrefetchAttemptedTrackIDs = Set<String>()
    private var nowPlayingArtwork: MPMediaItemArtwork?
#if os(iOS)
    private var isAudioSessionInterrupted = false
    private var audioSessionInterruptionReasonRawValue: UInt?
    private var playbackRequestedDuringAudioInterruption = false
    private var needsAudioSessionActivationRetry = false
    private var audioSessionActivationRetryTask: Task<Void, Never>?
    private var audioSessionActivationRetryCount = 0
#endif
    private let artworkCache: NSCache<NSString, MPMediaItemArtwork> = {
        let cache = NSCache<NSString, MPMediaItemArtwork>()
        cache.countLimit = 8
        return cache
    }()

    private var acceptsLocalPlaybackCommands: Bool {
        Self.allowsLocalPlaybackCommands(
            hasLocalOwnership: hasLocalPlaybackOwnership,
            hasOutgoingTransfer: outgoingTransfer != nil,
            hasIncomingTransfer: incomingRestoreTransferID != nil ||
                pendingIncomingTransfer != nil || incomingPlaybackBackup != nil
        )
    }

    /// Companion surfaces can use this to avoid claiming that a command was
    /// accepted while a playback ownership transfer intentionally blocks it.
    var canAcceptCompanionPlaybackCommands: Bool {
        acceptsLocalPlaybackCommands
    }

    /// Reserves the next catalog/playback choice. Any later phone, CarPlay,
    /// Siri, or Watch command advances the same revision and makes the older
    /// result ineligible to start playback. Async catalog searches also disarm
    /// an older pending startup so it cannot begin while the replacement search
    /// is still running or after that replacement fails.
    @discardableResult
    func reservePlaybackIntent(disarmingPendingStartup: Bool = false) -> UInt64 {
        cancelEqualizerConversion()
        if disarmingPendingStartup {
            disarmPendingPlaybackStartup()
        }
        playbackIntentRevision &+= 1
        return playbackIntentRevision
    }

    func isPlaybackIntentCurrent(_ revision: UInt64) -> Bool {
        playbackIntentRevision == revision
    }

    private func disarmPendingPlaybackStartup() {
        guard wantsPlayback, !isPlaying else { return }

        recordPlaybackLoadStage(
            "Playback request cancelled",
            details: "A newer playback intent replaced this request"
        )
        finishPlaybackLoadTrace(
            outcome: .cancelled,
            failure: "A newer playback intent replaced this request."
        )
        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        cancelAutomaticPlaybackRetry(resetAttemptCount: true)
        cancelRecommendationRequest()
#if os(iOS)
        cancelAudioSessionActivationRetry(resetAttemptCount: true)
        playbackRequestedDuringAudioInterruption = false
#endif
        queueTransitionStartedAt = nil
        boundaryWaitingTrackID = nil
        wantsPlayback = false
        isLoading = false
        player.pause()
        deactivateAudioSessionAfterAbandonedStartup()
        updateNowPlaying()
    }

    private func publishCompanionCommandAvailabilityChange<T>(
        from oldValue: T?,
        to newValue: T?
    ) {
        guard (oldValue == nil) != (newValue == nil) else { return }
        companionCommandAvailabilityRevision &+= 1
    }

    static func allowsLocalPlaybackCommands(
        hasLocalOwnership _: Bool,
        hasOutgoingTransfer: Bool,
        hasIncomingTransfer: Bool
    ) -> Bool {
        !hasOutgoingTransfer && !hasIncomingTransfer
    }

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
        settings: AppSettingsStore,
        playbackLog: PlaybackLogStore,
        equalizer: EqualizerStore? = nil
    ) {
        self.youtube = youtube
        self.lyrics = lyrics
        self.listeningHistory = listeningHistory
        self.playbackHabits = playbackHabits
        self.settings = settings
        self.playbackLog = playbackLog
        self.equalizer = equalizer ?? EqualizerStore()
        _ = PlaybackNetworkPathObserver.shared
        // Playback sources require app-owned headers or a custom resource
        // loader. Keep AVPlayer on-device so AirPlay routes rendered audio
        // instead of asking the receiver to open those sources itself.
        player.allowsExternalPlayback = false
        // The logical PlaybackQueue remains authoritative so listening-history
        // and Automix accounting complete before the prepared successor moves.
        player.actionAtItemEnd = .pause
        clearOrphanedPlaybackFiles()
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeSettings()
        observeEqualizer()
    }

    deinit {
        if let automixRemoteSessionID {
            let youtube = youtube
            Task { @MainActor in
                try? await youtube.endAutomixSession(sessionID: automixRemoteSessionID)
            }
        }
        preparationTask?.cancel()
        equalizerConversionTask?.cancel()
        equalizerReplacementTimeout?.cancel()
        playbackRetryTask?.cancel()
        recommendationTask?.cancel()
        prefetchTask?.cancel()
        inFlightPlaybackSources.values.forEach { $0.task.cancel() }
        lyricsLoadTask?.cancel()
        artworkTask?.cancel()
        artworkPrefetchTask?.cancel()
        playbackTraceFinalizationTask?.cancel()
#if os(iOS)
        audioSessionActivationRetryTask?.cancel()
#endif
        activeResourceLoader?.invalidate()
        preparedSuccessor?.bundle.resourceLoader?.invalidate()
        mediaSession.invalidateAndCancel()
        artworkSession.invalidateAndCancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let startupTimeObserver { player.removeTimeObserver(startupTimeObserver) }
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Keeps UI-rate work out of background audio playback. Lyrics, queue
    /// preparation, current-track streaming, and remote commands remain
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
                at: player.currentTime(),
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
            samplePlaybackProgress(at: player.currentTime(), publishesUI: true)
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
        let selectionUptime = ProcessInfo.processInfo.systemUptime
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
        recoverAudioSessionForExplicitPlaybackIfNeeded()
        let coalescesActiveLoad = Self.shouldCoalescePlaybackSelection(
            requestedTrackID: track.id,
            currentTrackID: currentTrack?.id,
            wantsPlayback: wantsPlayback,
            isPlaying: isPlaying,
            activeLoadTrackID: activePlaybackLoadTrace?.track.id
        )
        if !coalescesActiveLoad {
            creditPlaybackThroughCurrentTimeIfNeeded()
            recordManualDepartureFromCurrentTrack()
        }
        cancelRecommendationRequest()
        resetAutomixSelectionState()
        queueStructureRevision += 1
        automixTrackIDs.removeAll()
        queue.select(track, from: tracks)
        homeGeneratedTrackIDs = preferenceContext != .intentional
            ? Set(queue.tracks.map(\.id))
            : []
        rotationTrackIDs = preferenceContext == .rotation
            ? Set(queue.tracks.map(\.id))
            : []
        if let intentionalTrackID {
            homeGeneratedTrackIDs.remove(intentionalTrackID)
        }
        seenTrackIDs = Set(queue.tracks.map(\.id))
        exhaustedAutomixProfileKey = nil
        automixPreferredSeedID = track.id
        if coalescesActiveLoad {
            recordPlaybackLoadStage(
                "Repeated selection reused active load",
                details: "Queue context updated without restarting playback preparation"
            )
            publishQueue()
            if player.currentItem != nil {
                requestPlayerPlayback()
            }
            ensureAutomixTail()
            return
        }
        playbackHabitSessionID = UUID()
        playbackHabitID = UUID()
        resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
        consecutiveAutomixPlaybackFailureCount = 0
        listeningSession.begin(trackID: track.id)
        recordPlaybackHabit(.intentionalSelection, for: track)
        startPlayback(track, selectionUptime: selectionUptime)
        publishQueue()
        ensureAutomixTail()
    }

    static func shouldCoalescePlaybackSelection(
        requestedTrackID: String,
        currentTrackID: String?,
        wantsPlayback: Bool,
        isPlaying: Bool,
        activeLoadTrackID: String?
    ) -> Bool {
        wantsPlayback &&
            !isPlaying &&
            requestedTrackID == currentTrackID &&
            requestedTrackID == activeLoadTrackID
    }

    private func playbackPreloadState(
        for trackID: String,
        cachedPlayback: PreparedPlayback?
    ) -> PlaybackPreloadState {
        if let cachedPlayback {
            let cachedByteCount = cachedPlayback.cachedPrefix?.count ?? 0
            if Self.hasCompleteCachedMedia(
                cachedByteCount: cachedByteCount,
                contentLength: cachedPlayback.source.contentLength
            ) {
                return .mediaReady
            }
            return cachedByteCount > 0 ? .prefixReady : .sourceReady
        }
        if let inFlight = inFlightPlaybackSources[trackID],
           inFlight.generation == playbackCacheGeneration {
            return .inProgress
        }
        return .notPreloaded
    }

    private func beginPlaybackLoadTrace(
        for track: Track,
        preloadState: PlaybackPreloadState,
        isAutomaticRetry: Bool,
        selectionUptime: TimeInterval? = nil
    ) {
        if let trace = activePlaybackLoadTrace {
            let elapsed = Self.elapsedMilliseconds(since: trace.startedUptime)
            if playbackTraceReachedOutputDeadline(
                trace,
                elapsedMilliseconds: elapsed,
                requiresActiveTransport: true
            ) {
                finishPlaybackLoadTrace(outcome: .playing)
            } else if trace.observedPlayerStartMilliseconds != nil {
                finishPlaybackLoadTrace(
                    outcome: .cancelled,
                    failure: "Playback was superseded before the estimated output deadline."
                )
            } else {
                finishPlaybackLoadTrace(
                    outcome: .cancelled,
                    failure: "Superseded by another playback request."
                )
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        let startedUptime = min(selectionUptime ?? now, now)
        let preloadProfile = queuePreloadProfiles[track.id]
        activePlaybackLoadTrace = ActivePlaybackLoadTrace(
            id: UUID(),
            timestamp: Date().addingTimeInterval(startedUptime - now),
            startedUptime: startedUptime,
            track: track,
            preloadState: preloadState,
            preloadProfileID: preloadProfile?.id,
            initialNetworkPath: PlaybackNetworkPathObserver.shared.snapshot(),
            stages: [
                PlaybackLogStage(
                    name: "Playback requested",
                    elapsedMilliseconds: 0,
                    details: isAutomaticRetry ? "Automatic retry" : nil
                ),
                PlaybackLogStage(
                    name: "Queue preload check",
                    elapsedMilliseconds: 0,
                    details: preloadState.title
                ),
                PlaybackLogStage(
                    name: "Background network work at request",
                    elapsedMilliseconds: 0,
                    details: [
                        "queue prefetch active \(prefetchTrackID != nil)",
                        "in-flight source resolutions \(inFlightPlaybackSources.count)"
                    ].joined(separator: "; ")
                )
            ]
        )
    }

    private func recordPlaybackLoadStage(
        _ name: String,
        durationMilliseconds: Double? = nil,
        details: String? = nil,
        traceID: UUID? = nil,
        elapsedMilliseconds: Double? = nil
    ) {
        guard var trace = activePlaybackLoadTrace,
              traceID == nil || trace.id == traceID else { return }
        let elapsed = elapsedMilliseconds
            ?? Self.elapsedMilliseconds(since: trace.startedUptime)
        trace.stages.append(PlaybackLogStage(
            name: name,
            elapsedMilliseconds: elapsed,
            durationMilliseconds: durationMilliseconds,
            details: details
        ))
        activePlaybackLoadTrace = trace
    }

    private func finishPlaybackLoadTrace(
        outcome: PlaybackLoadOutcome,
        failure: String? = nil
    ) {
        guard let trace = activePlaybackLoadTrace else { return }
        playbackTraceFinalizationTask?.cancel()
        playbackTraceFinalizationTask = nil
        removeStartupTimeObserver()
        let profile = queuePreloadProfiles[trace.track.id].flatMap {
            $0.id == trace.preloadProfileID ? $0 : nil
        }
        let actualElapsedMilliseconds = Self.elapsedMilliseconds(
            since: trace.startedUptime
        )
        let entry = PlaybackLogEntry(
            id: trace.id,
            timestamp: trace.timestamp,
            trackID: trace.track.id,
            title: trace.track.title,
            artist: trace.track.artist,
            preload: PlaybackPreloadMetrics(
                state: trace.preloadState,
                sessionPreparationMilliseconds: profile?.sessionPreparationMilliseconds,
                streamLookupMilliseconds: profile?.streamLookupMilliseconds,
                streamValidationMilliseconds: profile?.streamValidationMilliseconds,
                sourceResolutionMilliseconds: profile?.sourceResolutionMilliseconds,
                prefixFetchMilliseconds: profile?.prefixFetchMilliseconds,
                mediaFetchMilliseconds: profile?.mediaFetchMilliseconds,
                totalMilliseconds: profile?.totalMilliseconds,
                prefixByteCount: profile?.prefixByteCount ?? 0,
                mediaByteCount: profile?.mediaByteCount,
                details: profile?.failure
            ),
            delivery: trace.delivery,
            bitrate: trace.bitrate,
            sourceClient: trace.sourceClient,
            sourceCandidateIndex: trace.sourceCandidateIndex,
            streamGeneration: trace.streamGeneration,
            playerFetches: trace.playerFetches.isEmpty ? nil : trace.playerFetches,
            poEvents: trace.poEvents.isEmpty ? nil : trace.poEvents,
            streamCandidates: trace.streamCandidates.isEmpty ? nil : trace.streamCandidates,
            resolutionContext: trace.resolutionContext,
            resolutionAgeMilliseconds: trace.resolutionAgeMilliseconds,
            clientPreparationMilliseconds: trace.clientPreparationMilliseconds,
            firstCandidateReadyMilliseconds: trace.firstCandidateReadyMilliseconds,
            allPlayerRequestsSettledMilliseconds: trace.allPlayerRequestsSettledMilliseconds,
            bridgeCompletedMilliseconds: trace.bridgeCompletedMilliseconds,
            selectedPlayerCompletedMilliseconds: trace.selectedPlayerCompletedMilliseconds,
            selectedCandidateReadyMilliseconds: trace.selectedCandidateReadyMilliseconds,
            blockedAfterSelectedPlayerMilliseconds: trace.blockedAfterSelectedPlayerMilliseconds,
            blockedAfterSelectedCandidateMilliseconds: trace.blockedAfterSelectedCandidateMilliseconds,
            initialNetworkPath: trace.initialNetworkPath,
            finalNetworkPath: PlaybackNetworkPathObserver.shared.snapshot(),
            cachedPrefixByteCount: trace.cachedPrefixByteCount,
            outcome: outcome,
            totalMilliseconds: outcome == .playing
                ? (trace.estimatedAudibleMilliseconds ?? actualElapsedMilliseconds)
                : actualElapsedMilliseconds,
            observedPlayerStartMilliseconds: trace.observedPlayerStartMilliseconds,
            firstMediaAdvanceMilliseconds: trace.firstMediaAdvanceMilliseconds,
            initialEstimatedAudibleMilliseconds: trace.initialEstimatedAudibleMilliseconds,
            initialOutputRoute: trace.initialOutputRoute,
            audibleEstimateBaseMilliseconds: trace.audibleEstimateBaseMilliseconds,
            routeOutputLatencyMilliseconds: trace.routeOutputLatencyMilliseconds,
            routeIOBufferMilliseconds: trace.routeIOBufferMilliseconds,
            estimatedAudibleMilliseconds: trace.estimatedAudibleMilliseconds,
            outputRoute: trace.outputRoute,
            stages: trace.stages.sorted {
                $0.elapsedMilliseconds < $1.elapsedMilliseconds
            },
            failure: failure
        )
        activePlaybackLoadTrace = nil
        let playbackLog = playbackLog
        Task { @MainActor in
            playbackLog.record(entry)
        }
    }

    private static func elapsedMilliseconds(since uptime: TimeInterval) -> Double {
        max((ProcessInfo.processInfo.systemUptime - uptime) * 1_000, 0)
    }

    private func playbackTraceMatchesCurrentItem(
        _ trace: ActivePlaybackLoadTrace
    ) -> Bool {
        guard let item = player.currentItem,
              let itemIdentity = trace.playerItemIdentity else { return false }
        return ObjectIdentifier(item) == itemIdentity &&
            currentTrack?.id == trace.track.id
    }

    private func playbackTraceReachedOutputDeadline(
        _ trace: ActivePlaybackLoadTrace,
        elapsedMilliseconds: Double,
        requiresActiveTransport: Bool
    ) -> Bool {
        Self.confirmsPlaybackOutputDeadline(
            firstMediaAdvanceWasObserved: trace.firstMediaAdvanceMilliseconds != nil,
            elapsedMilliseconds: elapsedMilliseconds,
            estimatedAudibleMilliseconds: trace.estimatedAudibleMilliseconds,
            routeIOBufferMilliseconds: trace.routeIOBufferMilliseconds,
            currentItemMatches: playbackTraceMatchesCurrentItem(trace),
            transportIsActive: !requiresActiveTransport ||
                (wantsPlayback && player.timeControlStatus == .playing)
        )
    }

    static func confirmsPlaybackOutputDeadline(
        firstMediaAdvanceWasObserved: Bool,
        elapsedMilliseconds: Double,
        estimatedAudibleMilliseconds: Double?,
        routeIOBufferMilliseconds: Double?,
        currentItemMatches: Bool,
        transportIsActive: Bool
    ) -> Bool {
        guard firstMediaAdvanceWasObserved,
              elapsedMilliseconds.isFinite,
              let estimatedAudibleMilliseconds,
              estimatedAudibleMilliseconds.isFinite,
              currentItemMatches,
              transportIsActive else { return false }
        let ioBuffer = routeIOBufferMilliseconds.flatMap { value in
            value.isFinite ? max(value, 0) : nil
        } ?? 0
        return elapsedMilliseconds >= max(estimatedAudibleMilliseconds, 0) + ioBuffer
    }

    private func startPlayback(
        _ track: Track,
        automaticRetryPosition: Double? = nil,
        selectionUptime: TimeInterval? = nil
    ) {
        cancelEqualizerConversion()
        equalizerRollbackID = nil
#if os(iOS)
        cancelAudioSessionActivationRetry(resetAttemptCount: true)
#endif
        let isAutomaticRetry = automaticRetryPosition != nil
        if !isAutomaticRetry { mediaCache.allowSaving(for: track.id) }
        let cachedPlayback = cachedPlaybackIfUsable(for: track.id)
        beginPlaybackLoadTrace(
            for: track,
            preloadState: playbackPreloadState(
                for: track.id,
                cachedPlayback: cachedPlayback
            ),
            isAutomaticRetry: isAutomaticRetry,
            selectionUptime: selectionUptime
        )
        let loadTraceID = activePlaybackLoadTrace?.id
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
        removeAllPlayerItems()
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        activeCachedMediaFile = nil
        activePlaybackDiagnostics = nil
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
#if os(iOS)
        let audioSessionActivationStartedAt = ProcessInfo.processInfo.systemUptime
        if activatePlaybackAudioSession() {
            let session = AVAudioSession.sharedInstance()
            recordPlaybackLoadStage(
                "Audio session activated",
                durationMilliseconds: Self.elapsedMilliseconds(
                    since: audioSessionActivationStartedAt
                ),
                details: "Route: \(Self.audioOutputsDescription(session.currentRoute.outputs)); reported output latency: \(Self.formatted(max(session.outputLatency * 1_000, 0))) ms; I/O buffer: \(Self.formatted(max(session.ioBufferDuration * 1_000, 0))) ms"
            )
        }
#endif
        if !isAutomaticRetry {
            artworkTask?.cancel()
            artworkTask = nil
            setNowPlayingArtwork(
                artworkCache.object(forKey: Self.artworkCacheKey(for: track))
            )
        }
        updateNowPlaying()
        if !isAutomaticRetry {
            loadNowPlayingArtwork(for: track)
        }

        if let cachedPlayback {
            Self.logger.info(
                "Queue playback cache hit for \(track.id, privacy: .public); prefix=\(cachedPlayback.cachedPrefix?.count ?? 0, privacy: .public) bytes"
            )
            recordPlaybackLoadStage(
                "Playback source available",
                durationMilliseconds: 0,
                details: cachedPlayback.cachedPrefix?.isEmpty == false
                    ? "Validated source and cached audio prefix"
                    : "Validated source"
            )
            installPreparedPlayback(
                cachedPlayback,
                for: track,
                automaticRetryPosition: automaticRetryPosition
            )
            return
        }

        Self.logger.info("Queue playback cache miss for \(track.id, privacy: .public)")
        let resolutionStartedAt = ProcessInfo.processInfo.systemUptime
        preparationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let preparedPlayback = try await resolvePlayback(
                    for: track,
                    traceID: loadTraceID
                )
                try Task.checkCancellation()

                guard playbackRequestID == requestID else { return }
                recordPlaybackLoadStage(
                    "Playback source available",
                    durationMilliseconds: Self.elapsedMilliseconds(since: resolutionStartedAt),
                    details: "Resolved and validated for foreground playback"
                )
                installPreparedPlayback(
                    preparedPlayback,
                    for: track,
                    automaticRetryPosition: automaticRetryPosition
                )
            } catch is CancellationError {
            } catch {
                guard playbackRequestID == requestID else { return }
                preparationTask = nil
                recordPlaybackLoadStage(
                    "Playback preparation failed",
                    durationMilliseconds: Self.elapsedMilliseconds(since: resolutionStartedAt),
                    details: error.localizedDescription
                )
                finishPlaybackLoadTrace(
                    outcome: .failed,
                    failure: error.localizedDescription
                )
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
                deactivateAudioSessionAfterAbandonedStartup()
                errorMessage = error.localizedDescription
                emitPlaybackFailureHaptic()
                updateNowPlaying()
            }
        }
    }

    private func installPreparedPlayback(
        _ preparedPlayback: PreparedPlayback,
        for track: Track,
        automaticRetryPosition: Double?,
        requestsPlayback: Bool = true
    ) {
        let source = preparedPlayback.source
        if activePlaybackLoadTrace?.track.id != track.id {
            beginPlaybackLoadTrace(
                for: track,
                preloadState: playbackPreloadState(
                    for: track.id,
                    cachedPlayback: preparedPlayback
                ),
                isAutomaticRetry: automaticRetryPosition != nil
            )
            recordPlaybackLoadStage(
                "Playback source available",
                details: "Prepared before player installation"
            )
        }
        if var trace = activePlaybackLoadTrace {
            trace.delivery = source.delivery.rawValue
            trace.bitrate = source.bitrate > 0 ? source.bitrate : nil
            trace.sourceClient = source.client
            trace.sourceCandidateIndex = source.candidateIndex
            trace.streamGeneration = source.streamGeneration
            trace.playerFetches = source.playerFetches
            trace.poEvents = source.poEvents
            trace.streamCandidates = source.streamCandidates
            trace.resolutionContext = source.resolutionContext
            trace.resolutionAgeMilliseconds = max(
                (ProcessInfo.processInfo.systemUptime - source.diagnosticsCapturedUptime) * 1_000,
                0
            )
            trace.clientPreparationMilliseconds = source.clientPreparationMilliseconds
            trace.firstCandidateReadyMilliseconds = source.firstCandidateReadyMilliseconds
            trace.allPlayerRequestsSettledMilliseconds = source.allPlayerRequestsSettledMilliseconds
            trace.bridgeCompletedMilliseconds = source.bridgeCompletedMilliseconds
            trace.selectedPlayerCompletedMilliseconds = source.selectedPlayerCompletedMilliseconds
            trace.selectedCandidateReadyMilliseconds = source.selectedCandidateReadyMilliseconds
            trace.blockedAfterSelectedPlayerMilliseconds = {
                guard let completed = source.bridgeCompletedMilliseconds,
                      let ready = source.selectedPlayerCompletedMilliseconds else { return nil }
                return max(completed - ready, 0)
            }()
            trace.blockedAfterSelectedCandidateMilliseconds = {
                guard let completed = source.bridgeCompletedMilliseconds,
                      let ready = source.selectedCandidateReadyMilliseconds else { return nil }
                return max(completed - ready, 0)
            }()
            trace.cachedPrefixByteCount = preparedPlayback.cachedPrefix?.count ?? 0
            activePlaybackLoadTrace = trace
        }
        audioQualityLabel = source.audioQualityLabel
        let traceID = activePlaybackLoadTrace?.id
        let traceStartedUptime = activePlaybackLoadTrace?.startedUptime
        let bundle = makePlayerItemBundle(
            preparedPlayback,
            for: track,
            onFirstBytes: { [weak self] origin, byteCount in
                let elapsed = traceStartedUptime.map {
                    max(
                        (ProcessInfo.processInfo.systemUptime - $0) * 1_000,
                        0
                    )
                }
                Task { @MainActor [weak self] in
                    self?.recordPlaybackLoadStage(
                        "First media bytes supplied",
                        details: "\(byteCount) bytes from \(origin.rawValue); this is asset input, not audible output",
                        traceID: traceID,
                        elapsedMilliseconds: elapsed
                    )
                }
            },
            onLoadingRequestEvent: { [weak self] event in
                guard let traceID else { return }
                let elapsed = traceStartedUptime.map {
                    max(
                        (ProcessInfo.processInfo.systemUptime - $0) * 1_000,
                        0
                    )
                }
                Task { @MainActor [weak self] in
                    switch event {
                    case .started(let request):
                        self?.recordPlaybackLoadStage(
                            "Media byte request",
                            details: [
                                "id \(request.id.uuidString)",
                                request.requestsAllDataToEndOfResource
                                    ? "all remaining bytes"
                                    : "bounded range",
                                "requested offset \(request.requestedOffset)",
                                "current offset \(request.currentOffset)",
                                "requested length \(request.requestedLength)",
                                "resolved end \(request.resolvedEnd) of \(request.contentLength)",
                                "cached prefix \(request.cachedPrefixByteCount) bytes"
                            ].joined(separator: "; "),
                            traceID: traceID,
                            elapsedMilliseconds: elapsed
                        )
                    case .chunk(let chunk):
                        self?.recordPlaybackLoadStage(
                            "Media byte chunk supplied",
                            durationMilliseconds: chunk.durationMilliseconds,
                            details: ([
                                "request \(chunk.requestID.uuidString)",
                                chunk.origin.rawValue,
                                "range \(chunk.startOffset)-\(chunk.endOffset)",
                                "\(chunk.byteCount) bytes"
                            ] + [chunk.networkMetrics].compactMap { $0 })
                                .joined(separator: "; "),
                            traceID: traceID,
                            elapsedMilliseconds: elapsed
                        )
                    case .finished(
                        let request,
                        let completed,
                        let cachedByteCount,
                        let networkByteCount,
                        let networkFetchCount,
                        let requestElapsedMilliseconds
                    ):
                        self?.recordPlaybackLoadStage(
                            completed
                                ? "Media byte request completed"
                                : "Media byte request interrupted",
                            durationMilliseconds: requestElapsedMilliseconds,
                            details: [
                                "id \(request.id.uuidString)",
                                "cached \(cachedByteCount) bytes",
                                "network \(networkByteCount) bytes in \(networkFetchCount) fetches"
                            ].joined(separator: "; "),
                            traceID: traceID,
                            elapsedMilliseconds: elapsed
                        )
                    }
                }
            }
        )
        player.automaticallyWaitsToMinimizeStalling = source.delivery != .progressive
        if source.delivery != .progressive {
            recordPlaybackLoadStage(
                "First-byte timing delegated",
                details: "HLS networking is managed inside AVPlayer"
            )
        }
        let item = bundle.item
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
        guard installAsOnlyPlayerItem(item) else {
            bundle.resourceLoader?.invalidate()
            activePlaybackDiagnostics = nil
            activeResourceLoader = nil
            activeCachedMediaFile = nil
            handlePlaybackFailure(
                fallback: "AVQueuePlayer rejected the prepared current item."
            )
            return
        }
        activePlaybackDiagnostics = bundle.diagnostics
        activeResourceLoader = bundle.resourceLoader
        activeCachedMediaFile = bundle.cachedMediaFile
        activeLoudnessDb = source.loudnessDb
        applyEffectiveVolume()
        observe(item)
        reconcilePreparedSuccessor()
        recordPlaybackLoadStage(
            "Player item installed",
            details: bundle.cachedMediaFile == nil
                ? source.delivery.rawValue
                : "\(source.delivery.rawValue); direct local full cache"
        )
        if let automaticRetryPosition {
            performSeek(to: automaticRetryPosition)
        }
        preparationTask = nil
        updateNowPlaying()
        if requestsPlayback {
            requestPlayerPlayback()
        }
    }

    private func makePlayerItemBundle(
        _ preparedPlayback: PreparedPlayback,
        for track: Track,
        reportsResourceLoaderFailures: Bool = true,
        onFirstBytes: (@Sendable (
            ProgressiveMediaResourceLoader.FirstByteOrigin,
            Int
        ) -> Void)? = nil,
        onLoadingRequestEvent: (@Sendable (
            ProgressiveMediaResourceLoader.LoadingRequestEvent
        ) -> Void)? = nil
    ) -> PlayerItemBundle {
        let source = preparedPlayback.source
        let resourceLoader: ProgressiveMediaResourceLoader?
        let cachedMediaFile: PlaybackCachedMediaFile?
        let asset: AVURLAsset
        if let file = preparedPlayback.cachedMediaFile,
           (source.delivery == .hls && FileManager.default.fileExists(atPath: file.url.path)) || Self.shouldUseLocalCachedMediaFile(
               delivery: source.delivery,
               cachedFileByteCount: file.byteCount,
               contentLength: source.contentLength,
               fileExists: FileManager.default.fileExists(atPath: file.url.path)
           ) {
            resourceLoader = nil
            cachedMediaFile = file
            asset = source.delivery == .hls ? AVURLAsset(url: file.url) : AVURLAsset(
                url: file.url,
                options: [
                    AVURLAssetOverrideMIMETypeKey: source.mimeType,
                    AVURLAssetPreferPreciseDurationAndTimingKey: false
                ]
            )
        } else if source.delivery == .progressive {
            let loader = ProgressiveMediaResourceLoader(
                sourceURL: source.url,
                headers: source.headers,
                contentLength: source.contentLength,
                cachedPrefix: preparedPlayback.cachedPrefix,
                mediaDownload: !settings.songCachingEnabled || Self.hasCompleteCachedMedia(
                    cachedByteCount: preparedPlayback.cachedPrefix?.count ?? 0,
                    contentLength: source.contentLength
                ) ? nil : mediaDownload(for: track, source: source),
                onFirstBytes: onFirstBytes,
                onLoadingRequestEvent: onLoadingRequestEvent,
                reportsFailures: reportsResourceLoaderFailures
            )
            resourceLoader = loader
            cachedMediaFile = nil
            asset = loader.makeAsset(mimeType: source.mimeType)
        } else {
            resourceLoader = nil
            cachedMediaFile = nil
            asset = hlsCache.asset(
                url: source.url, headers: source.headers, title: track.title,
                metadata: mediaMetadata(for: track, source: source)
            )
        }
        let item: AVPlayerItem
        if let automaticallyLoadedAssetKeys = Self.automaticallyLoadedAssetKeys(
            for: source.delivery
        ) {
            // AVPlayerItem(asset:) automatically loads `duration` before the
            // item becomes ready. YouTube's fragmented MP4 audio makes that
            // trigger sparse probes across nearly the whole file. The bridge
            // already supplies duration, so progressive playback can begin
            // without putting that metadata scan on the critical path.
            item = AVPlayerItem(
                asset: asset,
                automaticallyLoadedAssetKeys: automaticallyLoadedAssetKeys
            )
        } else {
            item = AVPlayerItem(asset: asset)
        }
        let playbackDuration = track.playbackDuration(
            resolvedDuration: source.duration,
            mediaDuration: 0
        )
        if playbackDuration > 0 {
            item.forwardPlaybackEndTime = CMTime(
                seconds: playbackDuration,
                preferredTimescale: 600
            )
        }
        if source.delivery == .progressive {
            prepareEqualizer(for: item)
        }
        return PlayerItemBundle(
            item: item,
            resourceLoader: resourceLoader,
            cachedMediaFile: cachedMediaFile,
            diagnostics: ActivePlaybackDiagnostics(
                source: source,
                audioQuality: settings.audioQuality,
                delivery: source.delivery,
                mimeType: source.mimeType,
                bitrate: source.bitrate,
                contentLength: source.contentLength,
                cachedPrefixByteCount: preparedPlayback.cachedPrefix?.count ?? 0
            )
        )
    }

    static func automaticallyLoadedAssetKeys(
        for delivery: AudioStream.Delivery
    ) -> [String]? {
        delivery == .progressive ? [] : nil
    }

    @discardableResult
    private func installAsOnlyPlayerItem(_ item: AVPlayerItem) -> Bool {
        removeAllPlayerItems()
        guard player.canInsert(item, after: nil) else {
            Self.logger.error("AVQueuePlayer rejected a new current item")
            return false
        }
        player.insert(item, after: nil)
        return true
    }

    private func removeAllPlayerItems() {
        cancelEqualizerConversion()
        equalizerReplacementTimeout?.cancel()
        equalizerReplacementTimeout = nil
        equalizerRollbackID = nil
        equalizerRollbackPosition = nil
        discardPreparedSuccessor(removeFromPlayer: false)
        player.removeAllItems()
    }

    private func discardPreparedSuccessor(removeFromPlayer: Bool = true) {
        preparedSuccessorObserver?.cancel()
        preparedSuccessorObserver = nil
        guard let successor = preparedSuccessor else { return }
        preparedSuccessor = nil
        if removeFromPlayer,
           successor.bundle.item !== player.currentItem,
           player.items().contains(where: { $0 === successor.bundle.item }) {
            player.remove(successor.bundle.item)
        }
        successor.bundle.resourceLoader?.invalidate()
    }

    static func canPromotePreparedSuccessor(
        requestedTrackID: String,
        preparedTrackID: String,
        currentTrackID: String?,
        predecessorTrackID: String,
        currentQueueIndex: Int?,
        targetQueueIndex: Int,
        queueStructureRevision: Int,
        preparedQueueStructureRevision: Int,
        playbackCacheGeneration: Int,
        preparedPlaybackCacheGeneration: Int,
        itemHasFailed: Bool = false
    ) -> Bool {
        !itemHasFailed &&
            requestedTrackID == preparedTrackID &&
            currentTrackID == predecessorTrackID &&
            currentQueueIndex == targetQueueIndex &&
            queueStructureRevision == preparedQueueStructureRevision &&
            playbackCacheGeneration == preparedPlaybackCacheGeneration
    }

    static func estimatedAudibleOutputMilliseconds(
        firstMediaAdvanceMilliseconds: Double,
        routeOutputLatencySeconds: Double
    ) -> Double {
        let mediaAdvance = firstMediaAdvanceMilliseconds.isFinite
            ? max(firstMediaAdvanceMilliseconds, 0)
            : 0
        let routeLatency = routeOutputLatencySeconds.isFinite
            ? max(routeOutputLatencySeconds * 1_000, 0)
            : 0
        return mediaAdvance + routeLatency
    }

    private static func bufferedSecondsFromStart(in item: AVPlayerItem) -> Double {
        item.loadedTimeRanges.reduce(0) { result, value in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = CMTimeRangeGetEnd(range).seconds
            guard start.isFinite,
                  end.isFinite,
                  start <= 0.05 else { return result }
            return max(result, end)
        }
    }

    private func preparedSuccessorIsReadyForImmediatePlayback(
        _ successor: PreparedSuccessor
    ) -> Bool {
        Self.hasImmediatePlaybackReadiness(
            isReadyToPlay: successor.bundle.item.status == .readyToPlay,
            bufferedSecondsFromStart: Self.bufferedSecondsFromStart(
                in: successor.bundle.item
            )
        )
    }

    static func hasImmediatePlaybackReadiness(
        isReadyToPlay: Bool,
        bufferedSecondsFromStart: Double
    ) -> Bool {
        isReadyToPlay &&
            bufferedSecondsFromStart.isFinite &&
            bufferedSecondsFromStart >= 0.5
    }

    static func canPrepareQueueSuccessor(
        delivery: AudioStream.Delivery,
        hasCompleteCachedMedia: Bool,
        allowsSourceOnlyProgressive: Bool
    ) -> Bool {
        delivery == .hls || hasCompleteCachedMedia || allowsSourceOnlyProgressive
    }

    private func reconcilePreparedSuccessor(
        allowsSourceOnlyProgressive: Bool = false
    ) {
        guard let currentIndex = queue.currentIndex,
              queue.tracks.indices.contains(currentIndex),
              queue.tracks.indices.contains(currentIndex + 1),
              let currentTrack,
              let currentItem = player.currentItem,
              let currentDelivery = activePlaybackDiagnostics?.delivery else {
            discardPreparedSuccessor()
            return
        }
        let nextTrack = queue.tracks[currentIndex + 1]
        if let successor = preparedSuccessor,
           let cached = cachedPlaybackSources[nextTrack.id],
           isUsable(cached),
           cached.source.url == successor.preparedPlayback.source.url,
           successor.track.id == nextTrack.id,
           successor.predecessorTrackID == currentTrack.id,
           successor.targetQueueIndex == currentIndex + 1,
           successor.queueStructureRevision == queueStructureRevision,
           successor.playbackCacheGeneration == playbackCacheGeneration,
           hasExactPlayerOrder(for: successor) {
            return
        }
        discardPreparedSuccessor()

        guard let preparedPlayback = cachedPlaybackIfUsable(for: nextTrack.id),
              Self.canPrepareQueueSuccessor(
                  delivery: preparedPlayback.source.delivery,
                  hasCompleteCachedMedia: Self.hasCompleteCachedMedia(
                      cachedByteCount: preparedPlayback.cachedPrefix?.count ?? 0,
                      contentLength: preparedPlayback.source.contentLength
                  ),
                  allowsSourceOnlyProgressive: allowsSourceOnlyProgressive || !settings.songCachingEnabled
              ),
              preparedPlayback.source.delivery == currentDelivery,
              player.items().count == 1 else { return }

        let bundle = makePlayerItemBundle(
            preparedPlayback,
            for: nextTrack,
            reportsResourceLoaderFailures: false,
            onFirstBytes: { origin, byteCount in
                Task { @MainActor in
                    Self.logger.info(
                        "Prepared successor received \(byteCount, privacy: .public) bytes from \(origin.rawValue, privacy: .public)"
                    )
                }
            }
        )
        guard player.canInsert(bundle.item, after: currentItem) else {
            bundle.resourceLoader?.invalidate()
            return
        }
        let enqueuedUptime = ProcessInfo.processInfo.systemUptime
        preparedSuccessor = PreparedSuccessor(
            track: nextTrack,
            predecessorTrackID: currentTrack.id,
            predecessorItem: currentItem,
            targetQueueIndex: currentIndex + 1,
            queueStructureRevision: queueStructureRevision,
            playbackCacheGeneration: playbackCacheGeneration,
            preparedPlayback: preparedPlayback,
            bundle: bundle,
            enqueuedUptime: enqueuedUptime,
            readyUptime: bundle.item.status == .readyToPlay
                ? enqueuedUptime
                : nil
        )
        player.insert(bundle.item, after: currentItem)
        observePreparedSuccessor(bundle.item, trackID: nextTrack.id)
        Self.logger.info(
            "Enqueued prepared successor \(nextTrack.id, privacy: .public)"
        )
    }

    private func observePreparedSuccessor(_ item: AVPlayerItem, trackID: String) {
        preparedSuccessorObserver?.cancel()
        preparedSuccessorObserver = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                Task { @MainActor in
                    guard let self,
                          let item,
                          var successor = self.preparedSuccessor,
                          successor.track.id == trackID,
                          successor.bundle.item === item else { return }
                    switch status {
                    case .readyToPlay:
                        if successor.readyUptime == nil {
                            successor.readyUptime = ProcessInfo.processInfo.systemUptime
                            self.preparedSuccessor = successor
                            Self.logger.info(
                                "Prepared successor ready for \(trackID, privacy: .public)"
                            )
                        }
                    case .failed:
                        let error = item.error
                        if successor.bundle.cachedMediaFile != nil {
                            self.mediaCache.remove(trackID: trackID, quality: self.settings.audioQuality.rawValue)
                        }
                        self.cachedPlaybackSources.removeValue(forKey: trackID)
                        self.discardPreparedSuccessor()
                        if self.prefetchTrackID == trackID {
                            self.prefetchTask?.cancel()
                            self.prefetchTask = nil
                            self.prefetchTrackID = nil
                            self.prefetchTaskID = UUID()
                        }
                        if let error {
                            Self.logger.error(
                                "Prepared next item failed for \(trackID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                            )
                        }
                        if self.canRunQueuePrefetch {
                            self.startNextPrefetchIfNeeded()
                        }
                    case .unknown:
                        break
                    @unknown default:
                        break
                    }
                }
            }
    }

    private func promotePreparedSuccessor(
        to track: Track,
        selectionUptime: TimeInterval?
    ) -> Bool {
        guard let successor = preparedSuccessor,
              let cached = cachedPlaybackSources[track.id],
              isUsable(cached),
              cached.source.url == successor.preparedPlayback.source.url,
              Self.canPromotePreparedSuccessor(
                  requestedTrackID: track.id,
                  preparedTrackID: successor.track.id,
                  currentTrackID: currentTrack?.id,
                  predecessorTrackID: successor.predecessorTrackID,
                  currentQueueIndex: queue.currentIndex,
                  targetQueueIndex: successor.targetQueueIndex,
                  queueStructureRevision: queueStructureRevision,
                  preparedQueueStructureRevision: successor.queueStructureRevision,
                  playbackCacheGeneration: playbackCacheGeneration,
                  preparedPlaybackCacheGeneration: successor.playbackCacheGeneration,
                  itemHasFailed: successor.bundle.item.status == .failed
              ),
              hasExactPlayerOrder(for: successor) else {
            return false
        }

        // A valid successor may still be parsing or filling its forward
        // buffer when the user advances. Keep that exact item and resource
        // loader: rebuilding here throws away every byte and asset key that
        // AVFoundation has already prepared. The trace below distinguishes a
        // ready item from an in-progress promotion.

#if os(iOS)
        cancelAudioSessionActivationRetry(resetAttemptCount: true)
#endif
        let preloadState: PlaybackPreloadState = successor.bundle.item.status == .readyToPlay
            ? .playerItemReady
            : .playerItemPreparing
        beginPlaybackLoadTrace(
            for: track,
            preloadState: preloadState,
            isAutomaticRetry: false,
            selectionUptime: selectionUptime
        )
        if var trace = activePlaybackLoadTrace {
            let source = successor.preparedPlayback.source
            trace.delivery = source.delivery.rawValue
            trace.bitrate = source.bitrate > 0 ? source.bitrate : nil
            trace.sourceClient = source.client
            trace.sourceCandidateIndex = source.candidateIndex
            trace.streamGeneration = source.streamGeneration
            trace.playerFetches = source.playerFetches
            trace.poEvents = source.poEvents
            trace.streamCandidates = source.streamCandidates
            trace.resolutionContext = source.resolutionContext
            trace.resolutionAgeMilliseconds = max(
                (ProcessInfo.processInfo.systemUptime - source.diagnosticsCapturedUptime) * 1_000,
                0
            )
            trace.clientPreparationMilliseconds = source.clientPreparationMilliseconds
            trace.firstCandidateReadyMilliseconds = source.firstCandidateReadyMilliseconds
            trace.allPlayerRequestsSettledMilliseconds = source.allPlayerRequestsSettledMilliseconds
            trace.bridgeCompletedMilliseconds = source.bridgeCompletedMilliseconds
            trace.selectedPlayerCompletedMilliseconds = source.selectedPlayerCompletedMilliseconds
            trace.selectedCandidateReadyMilliseconds = source.selectedCandidateReadyMilliseconds
            trace.blockedAfterSelectedPlayerMilliseconds = {
                guard let completed = source.bridgeCompletedMilliseconds,
                      let ready = source.selectedPlayerCompletedMilliseconds else { return nil }
                return max(completed - ready, 0)
            }()
            trace.blockedAfterSelectedCandidateMilliseconds = {
                guard let completed = source.bridgeCompletedMilliseconds,
                      let ready = source.selectedCandidateReadyMilliseconds else { return nil }
                return max(completed - ready, 0)
            }()
            trace.cachedPrefixByteCount = successor.preparedPlayback.cachedPrefix?.count ?? 0
            activePlaybackLoadTrace = trace
        }

        cancelAutomaticPlaybackRetry(resetAttemptCount: true)
        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        cancelEqualizerConversion()
        listeningSeekRequestID = UUID()
        listeningSession.rebaseline()
        boundaryWaitingTrackID = nil
        let oldResourceLoader = activeResourceLoader
        let oldCachedMediaFile = activeCachedMediaFile
        player.pause()

        preparedSuccessorObserver?.cancel()
        preparedSuccessorObserver = nil
        preparedSuccessor = nil
        currentTrack = track
        loadLyricsForCurrentTrackIfNeeded()
        progress.elapsed = 0
        resolvedPlaybackDuration = successor.preparedPlayback.source.duration
        audioQualityLabel = successor.preparedPlayback.source.audioQualityLabel
        didEmitPlaybackReadyHaptic = false
        didEmitPlaybackFailureHaptic = false
        progress.duration = track.playbackDuration(
            resolvedDuration: resolvedPlaybackDuration,
            mediaDuration: 0
        )
        activePlaybackDiagnostics = successor.bundle.diagnostics
        activeResourceLoader = successor.bundle.resourceLoader
        activeCachedMediaFile = successor.bundle.cachedMediaFile
        activeLoudnessDb = successor.preparedPlayback.source.loudnessDb
        applyEffectiveVolume()
        player.automaticallyWaitsToMinimizeStalling =
            successor.preparedPlayback.source.delivery != .progressive
        isLoading = true
        isPlaying = false
        wantsPlayback = true
        errorMessage = nil
#if os(iOS)
        let activationStartedAt = ProcessInfo.processInfo.systemUptime
        if activatePlaybackAudioSession() {
            let session = AVAudioSession.sharedInstance()
            recordPlaybackLoadStage(
                "Audio session confirmed for prepared handoff",
                durationMilliseconds: Self.elapsedMilliseconds(since: activationStartedAt),
                details: "Route: \(Self.audioOutputsDescription(session.currentRoute.outputs)); reported output latency: \(Self.formatted(max(session.outputLatency * 1_000, 0))) ms; I/O buffer: \(Self.formatted(max(session.ioBufferDuration * 1_000, 0))) ms"
            )
        }
#endif
        artworkTask?.cancel()
        artworkTask = nil
        setNowPlayingArtwork(
            artworkCache.object(forKey: Self.artworkCacheKey(for: track))
        )
        loadNowPlayingArtwork(for: track)

        itemObservers.removeAll()
        observe(successor.bundle.item)
        withExtendedLifetime(oldCachedMediaFile) {
            player.advanceToNextItem()
        }
        guard player.currentItem === successor.bundle.item else {
            oldResourceLoader?.invalidate()
            successor.bundle.resourceLoader?.invalidate()
            activeResourceLoader = nil
            activeCachedMediaFile = nil
            activePlaybackDiagnostics = nil
            recordPlaybackLoadStage(
                "Prepared handoff rebuilt",
                details: "AVQueuePlayer advanced unexpectedly; reinstalling the already-resolved source"
            )
            installPreparedPlayback(
                successor.preparedPlayback,
                for: track,
                automaticRetryPosition: nil
            )
            return true
        }
        oldResourceLoader?.invalidate()
        let readyLeadMilliseconds = successor.readyUptime.map {
            max((ProcessInfo.processInfo.systemUptime - $0) * 1_000, 0)
        }
        let preparationLeadMilliseconds = max(
            (ProcessInfo.processInfo.systemUptime - successor.enqueuedUptime) * 1_000,
            0
        )
        let bufferedSeconds = successor.bundle.item.loadedTimeRanges.first.map {
            CMTimeRangeGetEnd($0.timeRangeValue).seconds
        } ?? 0
        recordPlaybackLoadStage(
            "Prepared player item promoted",
            details: [
                successor.bundle.item.status == .readyToPlay
                    ? "item was ready"
                    : "item was still preparing",
                readyLeadMilliseconds.map {
                    "ready for \(Self.formatted($0)) ms before selection"
                },
                "attached to AVQueuePlayer for \(Self.formatted(preparationLeadMilliseconds)) ms",
                "buffered \(Self.formatted(bufferedSeconds)) s",
                successor.bundle.cachedMediaFile == nil
                    ? nil
                    : "direct local full cache"
            ].compactMap { $0 }.joined(separator: "; ")
        )
        updateNowPlaying()
        requestPlayerPlayback()
        return true
    }

    private func hasExactPlayerOrder(for successor: PreparedSuccessor) -> Bool {
        let items = player.items()
        return player.currentItem === successor.predecessorItem &&
            items.count == 2 &&
            items[0] === successor.predecessorItem &&
            items[1] === successor.bundle.item
    }

    func togglePlayback() {
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
        guard let currentTrack else { return }
        if wantsPlayback, isPlaying || isLoading {
            creditPlaybackThroughCurrentTimeIfNeeded()
            cancelAutomaticPlaybackRetry(resetAttemptCount: false)
            queueTransitionStartedAt = nil
            wantsPlayback = false
            boundaryWaitingTrackID = nil
            player.pause()
            isLoading = false
            deactivateAudioSessionAfterAbandonedStartup()
        } else {
            resumeCurrentPlaybackIntentionally(currentTrack)
        }
        updateNowPlaying()
    }

    func setPlaybackActive(_ shouldPlay: Bool) {
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
        guard let currentTrack else { return }
        if shouldPlay {
            guard !isPlaying, !(wantsPlayback && isLoading) else { return }
            resumeCurrentPlaybackIntentionally(currentTrack)
        } else {
            guard wantsPlayback || isPlaying || isLoading else { return }
            creditPlaybackThroughCurrentTimeIfNeeded()
            cancelAutomaticPlaybackRetry(resetAttemptCount: false)
            queueTransitionStartedAt = nil
            wantsPlayback = false
            boundaryWaitingTrackID = nil
            player.pause()
            isLoading = false
            deactivateAudioSessionAfterAbandonedStartup()
            updateNowPlaying()
        }
    }

    private func resumeCurrentPlaybackIntentionally(_ currentTrack: Track) {
        recoverAudioSessionForExplicitPlaybackIfNeeded()
        if player.currentItem == nil || player.currentItem?.status == .failed {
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

    static func volumeNormalizationGain(
        loudnessDb: Double?,
        isEnabled: Bool
    ) -> Double {
        guard isEnabled,
              let loudnessDb,
              loudnessDb.isFinite,
              loudnessDb > 0 else { return 1 }
        return min(max(pow(10, -loudnessDb / 20), 0), 1)
    }

    static func effectivePlaybackVolume(
        masterVolume: Double,
        loudnessDb: Double?,
        normalizationEnabled: Bool
    ) -> Double {
        let clampedMasterVolume = min(max(masterVolume, 0), 1)
        let normalizationGain = volumeNormalizationGain(
            loudnessDb: loudnessDb,
            isEnabled: normalizationEnabled
        )
        return min(max(clampedMasterVolume * normalizationGain, 0), 1)
    }

    private func applyEffectiveVolume() {
        player.volume = Float(Self.effectivePlaybackVolume(
            masterVolume: volume,
            loudnessDb: activeLoudnessDb,
            normalizationEnabled: settings.volumeNormalizationEnabled
        ))
    }

    func setVolume(_ value: Double) {
        guard acceptsLocalPlaybackCommands else { return }
        let clampedValue = min(max(value, 0), 1)
        volume = clampedValue
        applyEffectiveVolume()
    }

    func companionPlaybackSnapshot() -> (elapsed: Double, duration: Double) {
        playbackSnapshot()
    }

    /// A background companion request must not remain armed after iOS reclaims
    /// its startup window; otherwise stream resolution could resume much later
    /// and begin unexpected audio.
    @discardableResult
    func cancelPendingCompanionPlayback(
        trackID: String,
        playbackIntentRevision expectedRevision: UInt64
    ) -> Bool {
        guard acceptsLocalPlaybackCommands,
              isPlaybackIntentCurrent(expectedRevision),
              currentTrack?.id == trackID,
              wantsPlayback,
              !isPlaying else { return false }

        reservePlaybackIntent()
        disarmPendingPlaybackStartup()
        return true
    }

    /// Immediately freezes this device while it is requesting an incoming
    /// handoff. The existing queue and play intent are retained so a rejected
    /// request can restore them, but no local audio can overlap the source or
    /// the incoming restore.
    func beginIncomingTransfer(transferID: UUID) throws {
        if let incomingPlaybackBackup {
            guard incomingPlaybackBackup.transferID == transferID,
                  incomingRestoreTransferID == nil,
                  pendingIncomingTransfer == nil else {
                throw PlaybackTransferError.transferAlreadyInProgress
            }
            return
        }
        guard outgoingTransfer == nil,
              incomingRestoreTransferID == nil,
              pendingIncomingTransfer == nil else {
            throw PlaybackTransferError.transferAlreadyInProgress
        }

        reservePlaybackIntent()
        incomingPlaybackBackup = makeIncomingPlaybackBackup(
            transferID: transferID
        )
        creditPlaybackThroughCurrentTimeIfNeeded()
        wantsPlayback = false
        boundaryWaitingTrackID = nil
        player.pause()
        isPlaying = false
        isLoading = false
        cancelAutomaticPlaybackRetry(resetAttemptCount: false)
        cancelRecommendationRequest()
        updateRemoteCommandAvailability()
        updateNowPlaying()
    }

    /// Captures the complete queue and exact queue position without changing
    /// playback. This is suitable for presence updates; an actual takeover
    /// should use `pauseAndCaptureOutgoingTransfer` for its final snapshot.
    func transferSnapshot(
        sessionID: UUID,
        transferID: UUID = UUID(),
        sourceDeviceID: String,
        sourceDeviceName: String,
        ownershipRevision: Int64
    ) throws -> PlaybackTransferSnapshot {
        guard hasLocalPlaybackOwnership else {
            throw PlaybackTransferError.localOwnershipRequired
        }
        guard acceptsLocalPlaybackCommands else {
            throw PlaybackTransferError.transferAlreadyInProgress
        }
        guard ownershipRevision >= localPlaybackOwnershipRevision else {
            throw PlaybackTransferError.transferIDMismatch
        }
        return try makeTransferSnapshot(
            sessionID: sessionID,
            transferID: transferID,
            sourceDeviceID: sourceDeviceID,
            sourceDeviceName: sourceDeviceName,
            ownershipRevision: ownershipRevision,
            shouldResume: wantsPlayback
        )
    }

    /// Freezes source playback and returns the final authoritative snapshot.
    /// The queue and player item remain installed so a failed transfer can be
    /// rolled back without resolving the stream again.
    func pauseAndCaptureOutgoingTransfer(
        sessionID: UUID,
        transferID: UUID,
        sourceDeviceID: String,
        sourceDeviceName: String,
        ownershipRevision: Int64
    ) throws -> PlaybackTransferSnapshot {
        if let outgoingTransfer {
            guard outgoingTransfer.snapshot.transferID == transferID else {
                throw PlaybackTransferError.transferAlreadyInProgress
            }
            return outgoingTransfer.snapshot
        }
        guard incomingRestoreTransferID == nil,
              pendingIncomingTransfer == nil,
              incomingPlaybackBackup == nil else {
            throw PlaybackTransferError.transferAlreadyInProgress
        }
        guard hasLocalPlaybackOwnership else {
            throw PlaybackTransferError.localOwnershipRequired
        }
        guard ownershipRevision >= localPlaybackOwnershipRevision else {
            throw PlaybackTransferError.transferIDMismatch
        }

        reservePlaybackIntent()
        let shouldResume = wantsPlayback
        creditPlaybackThroughCurrentTimeIfNeeded()
        player.pause()
        isPlaying = false
        isLoading = false
        let snapshot: PlaybackTransferSnapshot
        do {
            snapshot = try makeTransferSnapshot(
                sessionID: sessionID,
                transferID: transferID,
                sourceDeviceID: sourceDeviceID,
                sourceDeviceName: sourceDeviceName,
                ownershipRevision: ownershipRevision,
                shouldResume: shouldResume
            )
        } catch {
            if shouldResume {
                requestPlayerPlayback()
            }
            updateNowPlaying()
            throw error
        }
        wantsPlayback = false
        boundaryWaitingTrackID = nil
        cancelAutomaticPlaybackRetry(resetAttemptCount: false)
        outgoingTransfer = OutgoingPlaybackTransfer(
            snapshot: snapshot,
            shouldResumeOnRollback: shouldResume
        )
        updateNowPlaying()
        return snapshot
    }

    /// Resolves the destination's own stream, installs the full queue, and
    /// completes an exact seek while remaining paused and non-owning.
    func restoreIncomingTransfer(_ snapshot: PlaybackTransferSnapshot) async throws {
        try snapshot.validated()
        guard snapshot.ownershipRevision >= localPlaybackOwnershipRevision else {
            throw PlaybackTransferError.transferIDMismatch
        }
        guard outgoingTransfer == nil,
              incomingRestoreTransferID == nil,
              pendingIncomingTransfer == nil,
              incomingPlaybackBackup == nil
                || incomingPlaybackBackup?.transferID == snapshot.transferID else {
            throw PlaybackTransferError.transferAlreadyInProgress
        }

        try beginIncomingTransfer(transferID: snapshot.transferID)
        incomingRestoreTransferID = snapshot.transferID

        // `beginIncomingTransfer` already froze the destination at intent time.
        // Keep enforcing that invariant while its stream is resolved and sought.
        creditPlaybackThroughCurrentTimeIfNeeded()
        wantsPlayback = false
        boundaryWaitingTrackID = nil
        player.pause()
        isPlaying = false
        isLoading = false
        cancelAutomaticPlaybackRetry(resetAttemptCount: false)
        cancelRecommendationRequest()
        setLocalPlaybackOwnership(false, revision: snapshot.ownershipRevision)

        let incomingTrack = snapshot.tracks[snapshot.currentIndex]
        let cachedPlayback = cachedPlaybackIfUsable(for: incomingTrack.id)
        beginPlaybackLoadTrace(
            for: incomingTrack,
            preloadState: playbackPreloadState(
                for: incomingTrack.id,
                cachedPlayback: cachedPlayback
            ),
            isAutomaticRetry: false
        )
        let loadTraceID = activePlaybackLoadTrace?.id
        recordPlaybackLoadStage(
            "Incoming handoff requested",
            details: "Preparing playback while ownership transfers"
        )
        let resolutionStartedAt = ProcessInfo.processInfo.systemUptime
        do {
            let preparedPlayback = try await resolvePlayback(
                for: incomingTrack,
                traceID: loadTraceID
            )
            try Task.checkCancellation()
            guard incomingRestoreTransferID == snapshot.transferID else {
                throw PlaybackTransferError.transferIDMismatch
            }
            recordPlaybackLoadStage(
                "Playback source available",
                durationMilliseconds: Self.elapsedMilliseconds(since: resolutionStartedAt),
                details: "Resolved for incoming handoff"
            )

            var restoredQueue = PlaybackQueue()
            try restoredQueue.restore(
                tracks: snapshot.tracks,
                currentIndex: snapshot.currentIndex
            )

            creditPlaybackThroughCurrentTimeIfNeeded()
            cancelRecommendationRequest()
            cancelAutomaticPlaybackRetry(resetAttemptCount: true)
            preparationTask?.cancel()
            preparationTask = nil
            playbackRequestID = UUID()
            listeningSeekRequestID = UUID()
            boundaryWaitingTrackID = nil
            player.pause()
            removeAllPlayerItems()
            activeResourceLoader = nil
            activeCachedMediaFile = nil
            activePlaybackDiagnostics = nil
            itemObservers.removeAll()
            installedIncomingTransferID = snapshot.transferID

            queue = restoredQueue
            queueStructureRevision += 1
            automixTrackIDs = snapshot.automixTrackIDs
            homeGeneratedTrackIDs = snapshot.homeGeneratedTrackIDs
            rotationTrackIDs = snapshot.rotationTrackIDs
            seenTrackIDs = snapshot.seenTrackIDs
            clearAutomixSelectionStateWithoutEndingRemoteSession()
            automixPreferredSeedID = snapshot.preferredAutomixSeedID
            exhaustedAutomixProfileKey = nil
            consecutiveAutomixPlaybackFailureCount = 0
            playbackHabitSessionID = UUID()
            playbackHabitID = UUID()
            resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)

            let track = incomingTrack
            currentTrack = track
            wantsPlayback = false
            isPlaying = false
            isLoading = true
            errorMessage = nil
            progress.elapsed = snapshot.position
            progress.duration = snapshot.duration
            listeningSession.begin(trackID: track.id)
            listeningSession.beginSeek()
            loadLyricsForCurrentTrackIfNeeded()
            artworkTask?.cancel()
            artworkTask = nil
            setNowPlayingArtwork(
                artworkCache.object(forKey: Self.artworkCacheKey(for: track))
            )
            loadNowPlayingArtwork(for: track)
            publishQueue()

            installPreparedPlayback(
                preparedPlayback,
                for: track,
                automaticRetryPosition: nil,
                requestsPlayback: false
            )

            let installedDuration = track.playbackDuration(
                resolvedDuration: preparedPlayback.source.duration,
                mediaDuration: player.currentItem?.duration.seconds ?? 0
            )
            let seekPosition = installedDuration > 0
                ? min(snapshot.position, installedDuration)
                : snapshot.position
            let seekFinished = await seekPlayerExactly(to: seekPosition)
            try Task.checkCancellation()
            guard incomingRestoreTransferID == snapshot.transferID else {
                throw PlaybackTransferError.transferIDMismatch
            }
            guard seekFinished else {
                throw PlaybackTransferError.seekFailed
            }

            listeningSession.endSeek(at: seekPosition)
            progress.elapsed = seekPosition
            isLoading = false
            recordPlaybackLoadStage(
                "Handoff position ready",
                details: "Seeked to \(Self.formatted(seekPosition)) seconds"
            )
            pendingIncomingTransfer = snapshot
            incomingRestoreTransferID = nil
            updateNowPlaying()
        } catch {
            recordPlaybackLoadStage(
                "Incoming handoff failed",
                details: error.localizedDescription
            )
            finishPlaybackLoadTrace(
                outcome: .failed,
                failure: error.localizedDescription
            )
            let isStillActiveRestore = incomingRestoreTransferID == snapshot.transferID
            if isStillActiveRestore {
                incomingRestoreTransferID = nil
                wantsPlayback = false
                player.pause()
                isPlaying = false
                isLoading = false
            }
            throw error
        }
    }

    /// Claims local ownership and starts the already-restored item only after
    /// its exact seek has completed.
    func commitIncomingTransfer(transferID: UUID) throws {
        guard let snapshot = pendingIncomingTransfer else {
            throw PlaybackTransferError.transferNotPrepared
        }
        guard snapshot.transferID == transferID else {
            throw PlaybackTransferError.transferIDMismatch
        }
        guard incomingRestoreTransferID == nil else {
            throw PlaybackTransferError.transferNotPrepared
        }

        pendingIncomingTransfer = nil
        discardIncomingPlaybackBackup(transferID: transferID)
        localPlaybackOwnershipRevision = max(
            localPlaybackOwnershipRevision,
            snapshot.ownershipRevision
        )
        hasLocalPlaybackOwnership = true
        updateRemoteCommandAvailability()
        wantsPlayback = snapshot.shouldResume
        if snapshot.shouldResume {
            isLoading = player.currentItem?.status == .unknown
            requestPlayerPlayback()
        } else {
            recordPlaybackLoadStage(
                "Playback prepared",
                details: "Transferred playback was paused"
            )
            finishPlaybackLoadTrace(outcome: .prepared)
            player.pause()
            isPlaying = false
            isLoading = false
        }
        updateNowPlaying()
    }

    /// Abandons a prepared destination after its ownership claim fails and
    /// restores the destination's previous queue, player item, and play intent.
    func rollbackIncomingTransfer(transferID: UUID) {
        let matchesPreparingTransfer = incomingRestoreTransferID == transferID
        let matchesPreparedTransfer = pendingIncomingTransfer?.transferID == transferID
        let matchesBackup = incomingPlaybackBackup?.transferID == transferID
        guard matchesPreparingTransfer || matchesPreparedTransfer || matchesBackup else { return }
        reservePlaybackIntent()
        restoreIncomingPlaybackBackup(transferID: transferID)
    }

    /// Releases a source transfer after an authoritative outcome where the
    /// captured play intent must not be restored. This does not prove that the
    /// intended destination committed, so it deliberately preserves the queue.
    func finalizeOutgoingTransfer(transferID: UUID) {
        guard let transfer = outgoingTransfer,
              transfer.snapshot.transferID == transferID else { return }
        outgoingTransfer = nil
        setLocalPlaybackOwnership(
            false,
            revision: max(
                localPlaybackOwnershipRevision,
                transfer.snapshot.ownershipRevision
            )
        )
    }

    /// Completes a confirmed handoff to its intended destination. Once Cloud
    /// has committed that ownership change, the source no longer retains a
    /// duplicate current song or queue.
    func completeOutgoingHandoff(transferID: UUID) {
        guard let transfer = outgoingTransfer,
              transfer.snapshot.transferID == transferID else { return }
        outgoingTransfer = nil
        setLocalPlaybackOwnership(
            false,
            revision: max(
                localPlaybackOwnershipRevision,
                transfer.snapshot.ownershipRevision
            )
        )
        clearTransferredPlaybackAndQueue()
    }

    /// Moves an already-paused source snapshot to a replacement request without
    /// restoring playback between the two transactions. The original resume
    /// intent remains attached to the new request.
    @discardableResult
    func retargetOutgoingTransfer(
        from oldTransferID: UUID,
        to newTransferID: UUID
    ) -> Bool {
        guard let transfer = outgoingTransfer,
              transfer.snapshot.transferID == oldTransferID else { return false }
        let old = transfer.snapshot
        let replacement = PlaybackTransferSnapshot(
            schemaVersion: old.schemaVersion,
            sessionID: old.sessionID,
            transferID: newTransferID,
            sourceDeviceID: old.sourceDeviceID,
            sourceDeviceName: old.sourceDeviceName,
            ownershipRevision: old.ownershipRevision,
            capturedAt: old.capturedAt,
            tracks: old.tracks,
            currentIndex: old.currentIndex,
            position: old.position,
            duration: old.duration,
            shouldResume: transfer.shouldResumeOnRollback,
            automixTrackIDs: old.automixTrackIDs,
            homeGeneratedTrackIDs: old.homeGeneratedTrackIDs,
            rotationTrackIDs: old.rotationTrackIDs,
            seenTrackIDs: old.seenTrackIDs,
            preferredAutomixSeedID: old.preferredAutomixSeedID
        )
        outgoingTransfer = OutgoingPlaybackTransfer(
            snapshot: replacement,
            shouldResumeOnRollback: transfer.shouldResumeOnRollback
        )
        return true
    }

    /// Cancels a source transfer and restores only the intent captured for the
    /// same transfer ID. A stale acknowledgement cannot resume a newer session.
    func rollbackOutgoingTransfer(transferID: UUID) {
        guard let transfer = outgoingTransfer,
              transfer.snapshot.transferID == transferID else { return }
        reservePlaybackIntent()
        let canRestoreOwnership = hasLocalPlaybackOwnership &&
            localPlaybackOwnershipRevision <= transfer.snapshot.ownershipRevision
        outgoingTransfer = nil
        guard canRestoreOwnership else {
            wantsPlayback = false
            player.pause()
            isPlaying = false
            isLoading = false
            updateRemoteCommandAvailability()
            updateNowPlaying()
            return
        }
        localPlaybackOwnershipRevision = max(
            localPlaybackOwnershipRevision,
            transfer.snapshot.ownershipRevision
        )
        hasLocalPlaybackOwnership = true
        updateRemoteCommandAvailability()
        wantsPlayback = transfer.shouldResumeOnRollback
        if transfer.shouldResumeOnRollback {
            requestPlayerPlayback()
        } else {
            player.pause()
            isPlaying = false
            isLoading = false
        }
        updateNowPlaying()
    }

    /// Applies the coordinator's latest Cloud ownership record. Ownership
    /// controls Handoff publication, not ordinary on-device playback; an actual
    /// transfer freezes playback in its explicit prepare/restore operations.
    func setLocalPlaybackOwnership(_ ownsPlayback: Bool, revision: Int64) {
        guard revision >= 0, revision >= localPlaybackOwnershipRevision else { return }
        localPlaybackOwnershipRevision = revision
        hasLocalPlaybackOwnership = ownsPlayback
        updateRemoteCommandAvailability()
        updateNowPlaying()
    }

    /// Fences audio when the coordinator observes this exact Cloud ownership
    /// epoch move to another device. This is intentionally separate from the
    /// ordinary ownership setter because a device that was never the session
    /// owner may still keep an unrelated local queue.
    func stopForHandoffOwnershipLoss(revision: Int64) {
        guard revision >= localPlaybackOwnershipRevision else { return }
        reservePlaybackIntent()
        creditPlaybackThroughCurrentTimeIfNeeded()
        wantsPlayback = false
        boundaryWaitingTrackID = nil
        player.pause()
        isPlaying = false
        isLoading = false
        cancelAutomaticPlaybackRetry(resetAttemptCount: false)
        cancelRecommendationRequest()
        setLocalPlaybackOwnership(false, revision: revision)
    }

    private func makeIncomingPlaybackBackup(
        transferID: UUID
    ) -> IncomingPlaybackBackup {
        IncomingPlaybackBackup(
            transferID: transferID,
            queue: queue,
            currentTrack: currentTrack,
            wantsPlayback: wantsPlayback,
            automixTrackIDs: automixTrackIDs,
            homeGeneratedTrackIDs: homeGeneratedTrackIDs,
            rotationTrackIDs: rotationTrackIDs,
            seenTrackIDs: seenTrackIDs,
            exhaustedAutomixProfileKey: exhaustedAutomixProfileKey,
            automixSelectionSession: automixSelectionSession,
            automixCandidateBuffer: automixCandidateBuffer,
            automixRemoteSessionID: automixRemoteSessionID,
            automixRemoteHasContinuation: automixRemoteHasContinuation,
            automixRemoteNativeRankOffset: automixRemoteNativeRankOffset,
            automixRemoteContinuationDepthOffset: automixRemoteContinuationDepthOffset,
            automixSelectionProfileKey: automixSelectionProfileKey,
            automixPreferredSeedID: automixPreferredSeedID,
            automixUnproductivePageCount: automixUnproductivePageCount,
            automixMaximumNativeRank: automixMaximumNativeRank,
            automixMaximumContinuationDepth: automixMaximumContinuationDepth,
            automixNearBoundaryRetryTrackID: automixNearBoundaryRetryTrackID,
            prefetchNearBoundaryRetryKey: prefetchNearBoundaryRetryKey,
            boundaryWaitingTrackID: boundaryWaitingTrackID,
            elapsed: progress.elapsed,
            duration: progress.duration,
            resolvedPlaybackDuration: resolvedPlaybackDuration,
            audioQualityLabel: audioQualityLabel,
            activeLoudnessDb: activeLoudnessDb,
            errorMessage: errorMessage,
            playerItem: player.currentItem,
            resourceLoader: activeResourceLoader,
            cachedMediaFile: activeCachedMediaFile,
            diagnostics: activePlaybackDiagnostics,
            nowPlayingArtwork: nowPlayingArtwork,
            listeningSession: listeningSession,
            playbackHabitSessionID: playbackHabitSessionID,
            playbackHabitID: playbackHabitID,
            resolvedPlaybackHabitIDs: resolvedPlaybackHabitIDs,
            queueStructureRevision: queueStructureRevision
        )
    }

    private func clearAutomixSelectionStateWithoutEndingRemoteSession() {
        automixSelectionSession = nil
        automixCandidateBuffer.removeAll()
        automixRemoteSessionID = nil
        automixRemoteHasContinuation = false
        automixRemoteNativeRankOffset = 0
        automixRemoteContinuationDepthOffset = 0
        automixSelectionProfileKey = nil
        automixUnproductivePageCount = 0
        automixMaximumNativeRank = 0
        automixMaximumContinuationDepth = 0
        automixNearBoundaryRetryTrackID = nil
        prefetchNearBoundaryRetryKey = nil
    }

    private func restoreIncomingPlaybackBackup(transferID: UUID) {
        guard let backup = incomingPlaybackBackup,
              backup.transferID == transferID else { return }

        recordPlaybackLoadStage(
            "Incoming handoff cancelled",
            details: "The previous local playback state was restored"
        )
        finishPlaybackLoadTrace(
            outcome: .cancelled,
            failure: "Incoming handoff was rolled back."
        )
        incomingRestoreTransferID = nil
        pendingIncomingTransfer = nil
        cancelRecommendationRequest()
        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        player.pause()

        if installedIncomingTransferID == transferID {
            removeAllPlayerItems()
            activeResourceLoader?.invalidate()
            itemObservers.removeAll()
            activeResourceLoader = backup.resourceLoader
            activeCachedMediaFile = backup.cachedMediaFile
            activePlaybackDiagnostics = backup.diagnostics
            if let item = backup.playerItem {
                observe(item)
                installAsOnlyPlayerItem(item)
            }
        }

        queue = backup.queue
        currentTrack = backup.currentTrack
        automixTrackIDs = backup.automixTrackIDs
        homeGeneratedTrackIDs = backup.homeGeneratedTrackIDs
        rotationTrackIDs = backup.rotationTrackIDs
        seenTrackIDs = backup.seenTrackIDs
        exhaustedAutomixProfileKey = backup.exhaustedAutomixProfileKey
        automixSelectionSession = backup.automixSelectionSession
        automixCandidateBuffer = backup.automixCandidateBuffer
        automixRemoteSessionID = backup.automixRemoteSessionID
        automixRemoteHasContinuation = backup.automixRemoteHasContinuation
        automixRemoteNativeRankOffset = backup.automixRemoteNativeRankOffset
        automixRemoteContinuationDepthOffset = backup.automixRemoteContinuationDepthOffset
        automixSelectionProfileKey = backup.automixSelectionProfileKey
        automixPreferredSeedID = backup.automixPreferredSeedID
        automixUnproductivePageCount = backup.automixUnproductivePageCount
        automixMaximumNativeRank = backup.automixMaximumNativeRank
        automixMaximumContinuationDepth = backup.automixMaximumContinuationDepth
        automixNearBoundaryRetryTrackID = backup.automixNearBoundaryRetryTrackID
        prefetchNearBoundaryRetryKey = backup.prefetchNearBoundaryRetryKey
        boundaryWaitingTrackID = backup.boundaryWaitingTrackID
        progress.elapsed = backup.elapsed
        progress.duration = backup.duration
        resolvedPlaybackDuration = backup.resolvedPlaybackDuration
        audioQualityLabel = backup.audioQualityLabel
        activeLoudnessDb = backup.activeLoudnessDb
        applyEffectiveVolume()
        errorMessage = backup.errorMessage
        setNowPlayingArtwork(backup.nowPlayingArtwork)
        listeningSession = backup.listeningSession
        playbackHabitSessionID = backup.playbackHabitSessionID
        playbackHabitID = backup.playbackHabitID
        resolvedPlaybackHabitIDs = backup.resolvedPlaybackHabitIDs
        queueStructureRevision = backup.queueStructureRevision

        incomingPlaybackBackup = nil
        installedIncomingTransferID = nil
        wantsPlayback = backup.wantsPlayback && backup.currentTrack != nil
        isPlaying = false
        isLoading = wantsPlayback && player.currentItem?.status == .unknown
        artworkTask?.cancel()
        artworkTask = nil
        lyricsLoadTask?.cancel()
        lyricsLoadTask = nil
        lyricsLoadTrackID = nil
        loadLyricsForCurrentTrackIfNeeded()
        if let currentTrack {
            loadNowPlayingArtwork(for: currentTrack)
        }
        publishQueue()
        updateRemoteCommandAvailability()
        if wantsPlayback {
            requestPlayerPlayback()
        }
        updateNowPlaying()
    }

    private func discardIncomingPlaybackBackup(transferID: UUID) {
        guard let backup = incomingPlaybackBackup,
              backup.transferID == transferID else { return }
        backup.resourceLoader?.invalidate()
        if let sessionID = backup.automixRemoteSessionID {
            let youtube = youtube
            Task { @MainActor in
                try? await youtube.endAutomixSession(sessionID: sessionID)
            }
        }
        incomingPlaybackBackup = nil
        installedIncomingTransferID = nil
    }

    private func makeTransferSnapshot(
        sessionID: UUID,
        transferID: UUID,
        sourceDeviceID: String,
        sourceDeviceName: String,
        ownershipRevision: Int64,
        shouldResume: Bool
    ) throws -> PlaybackTransferSnapshot {
        guard let currentIndex = queue.currentIndex,
              queue.tracks.indices.contains(currentIndex),
              currentTrack != nil else {
            throw PlaybackTransferError.noCurrentPlayback
        }
        let playback = playbackSnapshot()
        let snapshot = PlaybackTransferSnapshot(
            sessionID: sessionID,
            transferID: transferID,
            sourceDeviceID: sourceDeviceID,
            sourceDeviceName: sourceDeviceName,
            ownershipRevision: ownershipRevision,
            tracks: queue.tracks,
            currentIndex: currentIndex,
            position: playback.elapsed,
            duration: playback.duration,
            shouldResume: shouldResume,
            automixTrackIDs: automixTrackIDs,
            homeGeneratedTrackIDs: homeGeneratedTrackIDs,
            rotationTrackIDs: rotationTrackIDs,
            seenTrackIDs: seenTrackIDs,
            preferredAutomixSeedID: automixPreferredSeedID
        )
        try snapshot.validated()
        return snapshot
    }

    private func seekPlayerExactly(to seconds: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            player.seek(
                to: CMTime(seconds: max(seconds, 0), preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { finished in
                continuation.resume(returning: finished)
            }
        }
    }

    func seek(to seconds: Double) {
        reservePlaybackIntent()
        performSeek(to: seconds)
    }

    private func performSeek(to seconds: Double) {
        guard acceptsLocalPlaybackCommands else { return }
        let target = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        let requestID = UUID()
        let trackID = currentTrack?.id
        let rollbackID = equalizerRollbackID
        if rollbackID != nil { equalizerRollbackPosition = target }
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
                if let rollbackID, self.equalizerRollbackID == rollbackID {
                    if !finished {
                        self.failEqualizerRollback(id: rollbackID)
                        return
                    }
                    self.equalizerRollbackID = nil
                    self.equalizerRollbackPosition = nil
                    self.equalizerReplacementTimeout?.cancel()
                    self.equalizerReplacementTimeout = nil
                }
                if finished {
                    let currentTime = self.player.currentTime()
                    self.listeningSession.endSeek(at: currentTime.seconds)
                    self.samplePlaybackProgress(
                        at: currentTime,
                        publishesUI: self.shouldPublishPlaybackProgress
                    )
                    self.playbackPositionDiscontinuityRevision &+= 1
                    self.updateNowPlaying()
                } else {
                    // A superseded or failed seek must not leave listen tracking
                    // permanently suspended for the rest of the song.
                    self.listeningSession.rebaseline()
                }
                if rollbackID != nil {
                    self.requestPlayerPlayback()
                } else if finished {
                    self.reconcileEqualizerPlayback()
                }
            }
        }
    }

    private func retryPlaybackIntentionally(_ track: Track) {
        recoverAudioSessionForExplicitPlaybackIfNeeded()
        playbackHabitID = UUID()
        resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
        consecutiveAutomixPlaybackFailureCount = 0
        listeningSession.begin(trackID: track.id)
        recordPlaybackHabit(.intentionalSelection, for: track)
        startPlayback(track)
    }

    func addToQueue(_ track: Track) {
        guard acceptsLocalPlaybackCommands else { return }
        guard let currentTrack else {
            play(track)
            return
        }

        let shouldAdvanceFromBoundary = boundaryWaitingTrackID == currentTrack.id && wantsPlayback
        guard queue.enqueue(track, beforeTrackIDs: automixTrackIDs) else { return }

        reservePlaybackIntent()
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
        let selectionUptime = ProcessInfo.processInfo.systemUptime
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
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

        let selectsPreparedSuccessor = queue.currentIndex.map {
            queueIndex == $0 + 1
        } ?? false
        guard let selectedTrack = queue.selectTrack(at: queueIndex) else { return }
        playQueuedTrack(
            selectedTrack,
            intentional: true,
            selectionUptime: selectionUptime,
            preservesPreparedSuccessor: selectsPreparedSuccessor
        )
    }

    func removeDisplayedQueueTracks(at offsets: IndexSet) {
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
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
        rotationTrackIDs.subtract(result.removedTracks.map(\.id))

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
        guard acceptsLocalPlaybackCommands,
              displayedQueueTracks.indices.contains(index),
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
        guard acceptsLocalPlaybackCommands else { return }
        guard queue.shuffleUpcoming(excludingTrackIDs: automixTrackIDs) else { return }

        reservePlaybackIntent()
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
              !automixTrackIDs.contains(targetTrackID) else {
            return false
        }

        let destinationDisplayedIndex = targetDisplayedIndex
            + (targetDisplayedIndex > sourceDisplayedIndex ? 1 : 0)
        return reorderDisplayedQueueTrack(
            from: sourceDisplayedIndex,
            to: destinationDisplayedIndex
        )
    }

    /// Moves one displayed, non-Automix upcoming occurrence into an insertion
    /// slot. The destination follows SwiftUI's collection move convention and
    /// is measured before the source item is removed.
    @discardableResult
    func reorderDisplayedQueueTrack(
        from sourceDisplayedIndex: Int,
        to destinationDisplayedIndex: Int
    ) -> Bool {
        guard acceptsLocalPlaybackCommands,
              displayedQueueTracks.indices.contains(sourceDisplayedIndex),
              canReorderDisplayedQueueTrack(at: sourceDisplayedIndex),
              !automixTrackIDs.contains(displayedQueueTracks[sourceDisplayedIndex].id),
              let currentTrackID = currentTrack?.id,
              let currentDisplayedIndex = displayedQueueTracks.firstIndex(where: {
                  $0.id == currentTrackID
              }),
              let currentQueueIndex = queue.currentIndex else {
            return false
        }

        let standardQueueEndIndex = displayedQueueTracks.indices.first(where: { index in
            index > currentDisplayedIndex
                && automixTrackIDs.contains(displayedQueueTracks[index].id)
        }) ?? displayedQueueTracks.endIndex
        guard destinationDisplayedIndex > currentDisplayedIndex,
              destinationDisplayedIndex <= standardQueueEndIndex,
              destinationDisplayedIndex != sourceDisplayedIndex,
              destinationDisplayedIndex != sourceDisplayedIndex + 1 else {
            return false
        }

        let trackID = displayedQueueTracks[sourceDisplayedIndex].id
        let sourceQueueIndex = displayedQueueStartIndex + sourceDisplayedIndex
        let destinationQueueIndex = displayedQueueStartIndex + destinationDisplayedIndex
        guard queue.tracks.indices.contains(sourceQueueIndex),
              queue.tracks[sourceQueueIndex].id == trackID,
              sourceQueueIndex > currentQueueIndex,
              destinationQueueIndex > currentQueueIndex,
              destinationQueueIndex <= queue.tracks.endIndex else {
            return false
        }

        let sourceOffset = sourceQueueIndex - currentQueueIndex
        let destinationOffset = destinationQueueIndex - currentQueueIndex
        queue.moveCurrentAndUpcoming(
            from: IndexSet(integer: sourceOffset),
            to: destinationOffset
        )

        reservePlaybackIntent()
        queueStructureRevision += 1
        cancelRecommendationRequest()
        resetAutomixSelectionState(clearPreferredSeed: false)
        exhaustedAutomixProfileKey = nil
        publishQueue()
        ensureAutomixTail()
        return true
    }

    func next() {
        let selectionUptime = ProcessInfo.processInfo.systemUptime
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
        recoverAudioSessionForExplicitPlaybackIfNeeded()
        recordManualDepartureFromCurrentTrack()
        wantsPlayback = true
        queueTransitionStartedAt = selectionUptime
        advanceQueue(selectionUptime: selectionUptime)
    }

    func previous() {
        let selectionUptime = ProcessInfo.processInfo.systemUptime
        reservePlaybackIntent()
        guard acceptsLocalPlaybackCommands else { return }
        guard let currentTrack else { return }
        recoverAudioSessionForExplicitPlaybackIfNeeded()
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
            if wantsPlayback, !isPlaying {
                requestPlayerPlayback()
            }
            return
        }
        guard let previousTrack = queue.takePrevious(before: currentTrack) else { return }
        playQueuedTrack(
            previousTrack,
            intentional: true,
            selectionUptime: selectionUptime
        )
    }

    private func advanceQueue(selectionUptime: TimeInterval? = nil) {
        guard acceptsLocalPlaybackCommands, wantsPlayback, let currentTrack else { return }
        if let nextTrack = queue.takeNext(after: currentTrack) {
            playQueuedTrack(nextTrack, selectionUptime: selectionUptime)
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
        updateNowPlaying()
    }

    private func playQueuedTrack(
        _ track: Track,
        intentional: Bool = false,
        selectionUptime: TimeInterval? = nil,
        preservesPreparedSuccessor: Bool = false
    ) {
        creditPlaybackThroughCurrentTimeIfNeeded()
        if intentional {
            recordManualDepartureFromCurrentTrack()
            consecutiveAutomixPlaybackFailureCount = 0
            if !preservesPreparedSuccessor {
                queueStructureRevision += 1
            }
            cancelRecommendationRequest()
            resetAutomixSelectionState()
            automixTrackIDs.remove(track.id)
            homeGeneratedTrackIDs.remove(track.id)
            automixPreferredSeedID = track.id
            exhaustedAutomixProfileKey = nil
        }
        playbackHabitID = UUID()
        resolvedPlaybackHabitIDs.removeAll(keepingCapacity: true)
        listeningSession.begin(trackID: track.id)
        if intentional {
            recordPlaybackHabit(.intentionalSelection, for: track)
        }
        let promotedPreparedSuccessor = promotePreparedSuccessor(
            to: track,
            selectionUptime: selectionUptime
        )
        if !promotedPreparedSuccessor {
            if intentional, preservesPreparedSuccessor {
                queueStructureRevision += 1
            }
            startPlayback(track, selectionUptime: selectionUptime)
        }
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
        guard acceptsLocalPlaybackCommands,
              settings.automixEnabled,
              !displayedQueueTracks.isEmpty else { return }
        let isNeededAtPlaybackBoundary = boundaryWaitingTrackID != nil
        let upcomingTrackCount = queue.currentAndUpcomingTracks.dropFirst().count
        let isNeededForContinuity = wantsPlayback && upcomingTrackCount == 0
        let canFillProactively = isHandsetPresentationActive &&
            player.currentItem?.status == .readyToPlay &&
            player.timeControlStatus == .playing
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
        recordPlaybackLoadStage(
            "Playback request cancelled",
            details: "Playback was cleared before startup completed"
        )
        finishPlaybackLoadTrace(
            outcome: .cancelled,
            failure: "Playback was cleared before startup completed."
        )
        cancelRecommendationRequest()
        resetAutomixSelectionState()
        cancelAutomaticPlaybackRetry(resetAttemptCount: true)
        preparationTask?.cancel()
        preparationTask = nil
        playbackRequestID = UUID()
        player.pause()
        removeAllPlayerItems()
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        activeCachedMediaFile = nil
        activePlaybackDiagnostics = nil
        itemObservers.removeAll()
        artworkTask?.cancel()
        artworkTask = nil
        setNowPlayingArtwork(nil)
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
        updateRemoteCommandAvailability()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
#if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
#endif
    }

    private func clearTransferredPlaybackAndQueue() {
        clearPlayback()
        queue = PlaybackQueue()
        queueStructureRevision += 1
        automixTrackIDs.removeAll()
        homeGeneratedTrackIDs.removeAll()
        rotationTrackIDs.removeAll()
        seenTrackIDs.removeAll()
        exhaustedAutomixProfileKey = nil
        boundaryWaitingTrackID = nil
        consecutiveAutomixPlaybackFailureCount = 0
        publishQueue()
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
        reconcileEqualizerPlayback()
        guard acceptsLocalPlaybackCommands, wantsPlayback, !equalizerSwapInProgress else { return }
        if equalizer.effectiveProfile?.isEnabled == true,
           let item = player.currentItem,
           let processing = equalizerItems.object(forKey: item),
           !processing.isPrepared, !processing.isUnavailable {
            return
        }
#if os(iOS)
        guard activatePlaybackAudioSession() else {
            // AVPlayer can continue rendering even while the audio session is
            // interrupted. Never issue a play request until iOS allows this
            // session to become active again.
            player.pause()
            isPlaying = false
            updateNowPlaying()
            return
        }
#endif
        player.play()
    }

    /// An interruption-began notification is not guaranteed to have a matching
    /// end notification. This is especially relevant when a CarPlay route
    /// disconnect is followed by app suspension. An explicit user
    /// command is authoritative, so let setActive(true) determine whether a
    /// real interruption still prevents playback instead of trusting a stale
    /// in-memory flag forever.
    private func recoverAudioSessionForExplicitPlaybackIfNeeded() {
#if os(iOS)
        guard Self.shouldRecoverAudioSessionForExplicitPlayback(
            isInterrupted: isAudioSessionInterrupted,
            isExplicitPlaybackRequest: true
        ) else { return }

        let reason = audioSessionInterruptionReasonRawValue.map(String.init)
            ?? "unknown"
        Self.logger.info(
            "Explicit playback is reactivating audio after an interruption without a matching end notification; reason=\(reason, privacy: .public)"
        )
        isAudioSessionInterrupted = false
        audioSessionInterruptionReasonRawValue = nil
        // Preserve this intent in case a genuine interruption-ended
        // notification arrives after the explicit reactivation attempt.
        playbackRequestedDuringAudioInterruption = true
#endif
    }

    private func deactivateAudioSessionAfterAbandonedStartup() {
#if os(iOS)
        cancelAudioSessionActivationRetry(resetAttemptCount: true)
        playbackRequestedDuringAudioInterruption = false
        guard !wantsPlayback, !isPlaying else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        } catch {
            let nsError = error as NSError
            Self.logger.info(
                "Unable to deactivate abandoned startup audio session: domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
            )
        }
#endif
    }

#if os(iOS)
    @discardableResult
    private func activatePlaybackAudioSession() -> Bool {
        if isAudioSessionInterrupted {
            playbackRequestedDuringAudioInterruption = true
            return false
        }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            cancelAudioSessionActivationRetry(resetAttemptCount: true)
            return true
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
            return false
        }
    }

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

    private func resolveStream(
        for track: Track,
        traceID: UUID?,
        requiredDelivery: AudioStream.Delivery? = nil
    ) async throws -> PlaybackSource {
        Self.logger.info("Resolving YouTube playback")
        let sessionPreparationStartedAt = ProcessInfo.processInfo.systemUptime
        await youtube.prepareForPlayback()
        recordPlaybackLoadStage(
            "Playback session prepared",
            durationMilliseconds: Self.elapsedMilliseconds(
                since: sessionPreparationStartedAt
            ),
            traceID: traceID
        )
        try Task.checkCancellation()
        var lastError: Error = PlaybackPreparationError.invalidStream
        var rejectedPlaybackVideoIDs = Set<String>()

        // A cold session needs time to finish client/player/attestation setup.
        // Retry once in that same generation so we do not discard the freshly
        // prepared minter and visitor identity. Only then rebuild it once.
        for attempt in 0..<3 {
            let attemptStartedAt = ProcessInfo.processInfo.systemUptime
            do {
                let streamLookupStartedAt = ProcessInfo.processInfo.systemUptime
                let resolution = try await youtube.streams(
                    for: track,
                    forceRefresh: attempt == 2,
                    excludingPlaybackVideoIDs: rejectedPlaybackVideoIDs
                )
                recordPlaybackLoadStage(
                    "Stream candidates resolved",
                    durationMilliseconds: Self.elapsedMilliseconds(
                        since: streamLookupStartedAt
                    ),
                    details: "Attempt \(attempt + 1)",
                    traceID: traceID
                )
                if let resolvedVideoID = resolution.resolvedVideoID,
                   resolvedVideoID != track.id {
                    recordPlaybackLoadStage(
                        "Unavailable catalog source replaced",
                        details: "\(track.id) → \(resolvedVideoID)",
                        traceID: traceID
                    )
                }
                resolution.diagnostics?.logMessages.forEach {
                    Self.logger.info("InnerTube playback diagnostic: \($0, privacy: .public)")
                }
                let validationStartedAt = ProcessInfo.processInfo.systemUptime
                do {
                    let source = try await playableSource(
                        from: resolution.streams,
                        diagnostics: resolution.diagnostics,
                        resolutionContext: "foreground selection",
                        traceID: traceID,
                        preferredDelivery: requiredDelivery
                    )
                    if let resolvedVideoID = resolution.resolvedVideoID,
                       resolvedVideoID != track.id {
                        do {
                            try await youtube.confirmPlaybackAlias(
                                originalVideoID: track.id,
                                resolvedVideoID: resolvedVideoID
                            )
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            Self.logger.info(
                                "Unable to cache validated playback replacement: \(error.localizedDescription, privacy: .public)"
                            )
                        }
                    }
                    recordPlaybackLoadStage(
                        "Stream validated",
                        durationMilliseconds: Self.elapsedMilliseconds(
                            since: validationStartedAt
                        ),
                        details: "Candidate #\(source.candidateIndex): \(source.client) \(source.delivery.rawValue)",
                        traceID: traceID
                    )
                    return source
                } catch {
                    if let resolvedVideoID = resolution.resolvedVideoID,
                       resolvedVideoID != track.id {
                        rejectedPlaybackVideoIDs.insert(resolvedVideoID)
                    }
                    recordPlaybackLoadStage(
                        "Stream validation failed",
                        durationMilliseconds: Self.elapsedMilliseconds(
                            since: validationStartedAt
                        ),
                        details: "Attempt \(attempt + 1): \(error.localizedDescription)",
                        traceID: traceID
                    )
                    throw error
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                recordPlaybackLoadStage(
                    "Stream attempt failed",
                    durationMilliseconds: Self.elapsedMilliseconds(
                        since: attemptStartedAt
                    ),
                    details: "Attempt \(attempt + 1): \(error.localizedDescription)",
                    traceID: traceID
                )
                lastError = error
                if Self.isTerminalPlaybackResolutionError(error) {
                    recordPlaybackLoadStage(
                        "Terminal stream failure",
                        details: "Unavailable catalog video; retries skipped",
                        traceID: traceID
                    )
                    break
                }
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
                    details: "Track ID: \(track.id); attempt: \(attempt + 1)"
                )
                do {
                    let retryDelayStartedAt = ProcessInfo.processInfo.systemUptime
                    try await Task.sleep(nanoseconds: 500_000_000)
                    recordPlaybackLoadStage(
                        "Stream retry delay",
                        durationMilliseconds: Self.elapsedMilliseconds(
                            since: retryDelayStartedAt
                        ),
                        traceID: traceID
                    )
                } catch {
                    throw CancellationError()
                }
            }
        }
        throw lastError
    }

    private func cachedPlaybackIfUsable(
        for videoID: String,
        requiredDelivery: AudioStream.Delivery? = nil
    ) -> PreparedPlayback? {
        guard mediaCache.isSavingAllowed(for: videoID) else { return nil }
        let delivery = requiredDelivery ?? (equalizer.effectiveProfile?.isEnabled == true ? .progressive : nil)
        if let cached = cachedPlaybackSources[videoID], isUsable(cached),
           let file = cached.cachedMediaFile,
           FileManager.default.fileExists(atPath: file.url.path),
           delivery == nil || cached.source.delivery == delivery {
            return PreparedPlayback(source: cached.source, cachedPrefix: cached.cachedPrefix, cachedMediaFile: file)
        }
        if let resource = mediaCache.resource(trackID: videoID, quality: settings.audioQuality.rawValue),
           delivery == nil || resource.metadata.delivery == delivery?.rawValue {
            let data = resource.metadata.delivery == "progressive" ? try? resource.data() : nil
            let metadata = resource.metadata
            let source = PlaybackSource(
                url: resource.file.url,
                mimeType: metadata.mimeType,
                audioQualityLabel: metadata.audioQualityLabel,
                loudnessDb: metadata.loudnessDb,
                bitrate: metadata.bitrate,
                client: "Disk cache",
                candidateIndex: 0,
                streamGeneration: nil,
                playerFetches: [], poEvents: [], streamCandidates: [],
                resolutionContext: "persistent song cache",
                diagnosticsCapturedUptime: ProcessInfo.processInfo.systemUptime,
                clientPreparationMilliseconds: nil,
                firstCandidateReadyMilliseconds: nil,
                allPlayerRequestsSettledMilliseconds: nil,
                bridgeCompletedMilliseconds: nil,
                selectedPlayerCompletedMilliseconds: nil,
                selectedCandidateReadyMilliseconds: nil,
                headers: [:], delivery: metadata.delivery == "hls" ? .hls : .progressive,
                contentLength: metadata.contentLength, duration: metadata.duration
            )
            cachedPlaybackSources[videoID] = CachedPlaybackSource(
                source: source, cachedAt: Date(), cachedPrefix: data, cachedMediaFile: resource.file
            )
        }
        guard let cached = cachedPlaybackSources[videoID], isUsable(cached),
              delivery == nil || cached.source.delivery == delivery else {
            return nil
        }
        return PreparedPlayback(
            source: cached.source,
            cachedPrefix: cached.cachedPrefix,
            cachedMediaFile: cached.cachedMediaFile
        )
    }

    private func mediaDownload(
        for track: Track, source: PlaybackSource, audioQuality: AudioQualityPreference? = nil
    ) -> PlaybackMediaDownload {
        let quality = audioQuality ?? settings.audioQuality
        let key = PlaybackMediaCache.key(trackID: track.id, quality: quality.rawValue)
        if let download = mediaDownloads[key], download.sourceURL == source.url { return download }
        let download = PlaybackMediaDownload(
            sourceURL: source.url,
            headers: source.headers,
            metadata: mediaMetadata(for: track, source: source, audioQuality: quality),
            cache: mediaCache,
            cachedResource: mediaCache.resource(trackID: track.id, quality: quality.rawValue)
        )
        // With saving off, callers may still request a short startup prefix.
        // Do not retain that buffer or start downloading the rest of the song.
        guard settings.songCachingEnabled else { return download }
        mediaDownloads[key] = download
        // This task belongs to the song, not the current queue or player item.
        // Continue saving it even if the listener skips or preload is promoted.
        let generation = playbackCacheGeneration
        Task(priority: .utility) { [weak self] in
            do {
                let resource = try await download.complete()
                guard let self else { return }
                if self.mediaDownloads[key] === download { self.mediaDownloads[key] = nil }
                guard self.playbackCacheGeneration == generation,
                      self.settings.audioQuality == quality,
                      Self.retainsPrefetchedSource(
                          trackID: track.id, currentTrackID: self.currentTrack?.id,
                          upcomingTrackIDs: Set(self.prefetchTracks.map(\.id))
                      ) else { return }
                self.cachedPlaybackSources[track.id] = CachedPlaybackSource(
                    source: source, cachedAt: Date(), cachedPrefix: try resource.data(),
                    cachedMediaFile: resource.file
                )
                self.reconcilePreparedSuccessor()
            } catch {
                if let self, self.mediaDownloads[key] === download { self.mediaDownloads[key] = nil }
                if !(error is CancellationError) {
                    AppErrorReporter.record(error, source: "Playback Cache", message: "Unable to finish saving song audio.")
                }
            }
        }
        return download
    }

    private func mediaMetadata(
        for track: Track, source: PlaybackSource, audioQuality: AudioQualityPreference? = nil
    ) -> PlaybackMediaCache.Metadata {
        PlaybackMediaCache.Metadata(
            trackID: track.id, quality: (audioQuality ?? settings.audioQuality).rawValue, mimeType: source.mimeType,
            audioQualityLabel: source.audioQualityLabel, loudnessDb: source.loudnessDb,
            bitrate: source.bitrate, contentLength: source.contentLength, duration: source.duration,
            delivery: source.delivery.rawValue, title: track.title, artist: track.artist
        )
    }

    /// Cache management leaves the active player and its file lease intact.
    /// Older preloads lose permission to publish, including during a clear-all.
    func removeCachedSongs(trackIDs: Set<String>? = nil) async throws {
        let affectedIDs = trackIDs ?? Set(queue.tracks.map(\.id))
            .union(cachedPlaybackSources.keys)
            .union(mediaDownloads.values.map(\.trackID))
        mediaCache.suppressSaving(for: affectedIDs)
        hlsCache.cancelDownloads(trackIDs: trackIDs)
        mediaDownloads = mediaDownloads.filter { !affectedIDs.contains($0.value.trackID) }
        invalidatePrefetchedPlaybackForQualityChange()
        let cache = mediaCache
        try await Task.detached(priority: .utility) {
            try cache.removeSongs(trackIDs: trackIDs)
        }.value
    }

    var knownCachedSongTracks: [Track] {
        queue.tracks + listeningHistory.records.map(\.track)
    }

    private func resolvePlayback(
        for track: Track,
        traceID: UUID?,
        requiredDelivery: AudioStream.Delivery? = nil
    ) async throws -> PreparedPlayback {
        let videoID = track.id
        if let cachedPlayback = cachedPlaybackIfUsable(for: videoID, requiredDelivery: requiredDelivery) {
            return cachedPlayback
        }

        if let cached = cachedPlaybackSources[videoID], !isUsable(cached) {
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
                let delivery = requiredDelivery ?? (equalizer.effectiveProfile?.isEnabled == true ? .progressive : nil)
                if playbackCacheGeneration == inFlight.generation,
                   delivery == nil || source.delivery == delivery {
                    if let cachedPlayback = cachedPlaybackIfUsable(for: videoID, requiredDelivery: requiredDelivery) {
                        return cachedPlayback
                    }
                    return PreparedPlayback(
                        source: source,
                        cachedPrefix: nil,
                        cachedMediaFile: nil
                    )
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
            source: try await resolveStream(for: track, traceID: traceID, requiredDelivery: requiredDelivery),
            cachedPrefix: nil,
            cachedMediaFile: nil
        )
    }

    private func synchronizeQueuePrefetch() {
        prefixCacheRevision += 1
        let cacheRevision = prefixCacheRevision
        guard queue.currentIndex != nil else {
            discardPreparedSuccessor()
            prefetchTracks = []
            prefetchAttemptedTrackIDs.removeAll()
            artworkPrefetchAttemptedTrackIDs.removeAll()
            artworkPrefetchTask?.cancel()
            artworkPrefetchTask = nil
            artworkPrefetchTaskID = UUID()
            cachedPlaybackSources.removeAll()
            queuePreloadProfiles.removeAll()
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

        let currentAndUpcomingTracks = queue.currentAndUpcomingTracks
        let current = currentAndUpcomingTracks.prefix(1)
        prefetchTracks = Self.queuePrefetchCandidates(
            from: currentAndUpcomingTracks,
            automixTrackIDs: automixTrackIDs,
            maximumAutomixCount: Self.maximumPrefetchedAutomixTrackCount
        )

        let prefetchedTrackIDs = Set(prefetchTracks.map(\.id))
        let retainedTrackIDs = prefetchedTrackIDs.union(current.map(\.id))
        prefetchAttemptedTrackIDs.formIntersection(prefetchedTrackIDs)
        artworkPrefetchAttemptedTrackIDs.formIntersection(prefetchedTrackIDs)
        let staleTrackIDs = cachedPlaybackSources.compactMap { trackID, cached in
            !retainedTrackIDs.contains(trackID) || !isUsable(cached) ? trackID : nil
        }
        for trackID in staleTrackIDs {
            cachedPlaybackSources.removeValue(forKey: trackID)
            prefetchAttemptedTrackIDs.remove(trackID)
        }
        queuePreloadProfiles = queuePreloadProfiles.filter {
            retainedTrackIDs.contains($0.key)
        }
        Task {
            await prefixCache.retain(
                trackIDs: retainedTrackIDs,
                revision: cacheRevision
            )
        }
        // Keep an unfinished source lookup when the old "next" track becomes
        // current so foreground playback can adopt it. Cancel only the queue
        // bookkeeping task; the shared song download continues independently.
        cancelPrefetchIfNeeded(
            keepingPrefixesFor: prefetchedTrackIDs,
            keepingSourcesFor: retainedTrackIDs
        )
        reconcilePreparedSuccessor()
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
                  mediaCache.isSavingAllowed(for: $0.id) &&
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
            defer { finishQueuePrefetchTaskIfCurrent(taskID: taskID) }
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
                    reconcilePreparedSuccessor()
                    if var profile = queuePreloadProfiles[track.id] {
                        profile.totalMilliseconds = Self.elapsedMilliseconds(
                            since: profile.startedUptime
                        )
                        queuePreloadProfiles[track.id] = profile
                    }
                    Self.logger.info(
                        "Queue source ready for \(track.id, privacy: .public) via HLS; byte-prefix warming is not applicable"
                    )
                    return
                }

                if let successor = preparedSuccessor,
                   successor.track.id == track.id,
                   preparedSuccessorIsReadyForImmediatePlayback(successor) {
                    if var profile = queuePreloadProfiles[track.id] {
                        profile.totalMilliseconds = Self.elapsedMilliseconds(
                            since: profile.startedUptime
                        )
                        queuePreloadProfiles[track.id] = profile
                    }
                    Self.logger.info(
                        "Queue player item ready for \(track.id, privacy: .public); skipping duplicate prefix download"
                    )
                    return
                }

                let prefixStartedAt = ProcessInfo.processInfo.systemUptime
                let existingPrefix = cachedPlaybackSources[track.id].flatMap { cached -> Data? in
                    guard cached.source.url == source.url,
                          let prefix = cached.cachedPrefix,
                          !prefix.isEmpty else {
                        return nil
                    }
                    return prefix
                }
                let prefix: Data
                if let existingPrefix {
                    prefix = existingPrefix
                    Self.logger.info(
                        "Reusing \(prefix.count, privacy: .public) cached queue bytes for \(track.id, privacy: .public)"
                    )
                } else {
                    prefix = try await prefetchPrefix(for: track, source: source)
                }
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
                    cachedPrefix: prefix,
                    cachedMediaFile: cached.cachedMediaFile
                )
                if var profile = queuePreloadProfiles[track.id] {
                    profile.prefixFetchMilliseconds = existingPrefix == nil
                        ? Self.elapsedMilliseconds(since: prefixStartedAt)
                        : 0
                    profile.totalMilliseconds = Self.elapsedMilliseconds(
                        since: profile.startedUptime
                    )
                    profile.prefixByteCount = prefix.count
                    queuePreloadProfiles[track.id] = profile
                }
                Self.logger.info(
                    "Queue prefix ready for \(track.id, privacy: .public): \(prefix.count, privacy: .public) bytes"
                )

                guard settings.songCachingEnabled else {
                    reconcilePreparedSuccessor()
                    return
                }

                // AVQueuePlayer may probe a non-current progressive item, but
                // it does not guarantee or advertise ready/buffered state before
                // promotion. Keep the prefix available for an early skip, then
                // finish each upcoming track in the background so later queue
                // selections can be satisfied entirely from local bytes.
                let mediaFetchStartedAt = ProcessInfo.processInfo.systemUptime
                let media = try await prefetchCompleteMedia(
                    prefix: prefix,
                    for: track,
                    source: source
                )
                try Task.checkCancellation()
                guard prefetchTracks.contains(where: { $0.id == track.id }),
                      let prefetched = cachedPlaybackSources[track.id],
                      prefetched.source.url == source.url else {
                    await prefixCache.remove(track.id)
                    return
                }
                cachedPlaybackSources[track.id] = CachedPlaybackSource(
                    source: source,
                    cachedAt: prefetched.cachedAt,
                    cachedPrefix: media.data,
                    cachedMediaFile: media.file
                )
                if let successor = preparedSuccessor,
                   successor.track.id == track.id,
                   !preparedSuccessorIsReadyForImmediatePlayback(successor),
                   (successor.preparedPlayback.cachedPrefix?.count ?? 0) < media.data.count {
                    discardPreparedSuccessor()
                }
                reconcilePreparedSuccessor()
                if var profile = queuePreloadProfiles[track.id] {
                    profile.mediaFetchMilliseconds = Self.elapsedMilliseconds(
                        since: mediaFetchStartedAt
                    )
                    profile.totalMilliseconds = Self.elapsedMilliseconds(
                        since: profile.startedUptime
                    )
                    profile.mediaByteCount = media.data.count
                    queuePreloadProfiles[track.id] = profile
                }
                Self.logger.info(
                    "Full queue media ready for \(track.id, privacy: .public): \(media.data.count, privacy: .public) bytes"
                )
            } catch is CancellationError {
                // Queue warming is best-effort and cancellation is expected
                // after queue edits or when the track becomes current.
            } catch {
                // Source validation may have succeeded even when optional
                // prefix warming failed. Preserve that work by preparing a
                // source-only successor instead of waiting for selection to
                // construct a brand-new item.
                if prefetchTracks.contains(where: { $0.id == track.id }) {
                    reconcilePreparedSuccessor(allowsSourceOnlyProgressive: true)
                }
                if var profile = queuePreloadProfiles[track.id] {
                    profile.totalMilliseconds = Self.elapsedMilliseconds(
                        since: profile.startedUptime
                    )
                    profile.failure = error.localizedDescription
                    queuePreloadProfiles[track.id] = profile
                }
                AppErrorReporter.record(
                    error,
                    source: "Playback Prefetch",
                    message: "Unable to prefetch a queued track.",
                    details: "Track ID: \(track.id)"
                )
                // Queue warming is best-effort and must never affect playback.
            }

        }
    }

    private func finishQueuePrefetchTaskIfCurrent(taskID: UUID) {
        guard prefetchTaskID == taskID else { return }
        prefetchTask = nil
        prefetchTrackID = nil
        guard canRunQueuePrefetch else { return }
        startNextPrefetchIfNeeded()
    }

    private var canRunQueuePrefetch: Bool {
        acceptsLocalPlaybackCommands && Self.allowsQueuePrefetch(
            playbackIsReady: player.currentItem?.status == .readyToPlay,
            playbackIsPlaying: player.timeControlStatus == .playing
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
        startArtworkPrefetchIfNeeded()
        startNextPrefetchIfNeeded()
    }

    private func startArtworkPrefetchIfNeeded() {
        guard artworkPrefetchTask == nil else { return }
        let candidates = prefetchTracks
            .prefix(Self.maximumPrefetchedArtworkCount)
            .filter {
                artworkCache.object(forKey: Self.artworkCacheKey(for: $0)) == nil &&
                    !artworkPrefetchAttemptedTrackIDs.contains($0.id)
            }
        guard !candidates.isEmpty else { return }

        artworkPrefetchAttemptedTrackIDs.formUnion(candidates.map(\.id))
        let taskID = UUID()
        artworkPrefetchTaskID = taskID
        artworkPrefetchTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            for track in candidates {
                guard !Task.isCancelled,
                      prefetchTracks.contains(where: { $0.id == track.id }) else {
                    break
                }
                guard let artwork = await downloadNowPlayingArtwork(
                    for: track,
                    reportsErrors: false
                ) else {
                    continue
                }
                guard !Task.isCancelled,
                      prefetchTracks.contains(where: { $0.id == track.id }) ||
                        currentTrack?.id == track.id else {
                    break
                }
                artworkCache.setObject(
                    artwork,
                    forKey: Self.artworkCacheKey(for: track)
                )
                if currentTrack?.id == track.id, nowPlayingArtwork == nil {
                    setNowPlayingArtwork(artwork)
                    updateNowPlaying()
                }
            }
            guard artworkPrefetchTaskID == taskID else { return }
            artworkPrefetchTask = nil
        }
    }

    private func playbackSourceResolutionTask(
        for track: Track
    ) -> Task<PlaybackSource, Error> {
        if let cached = cachedPlaybackIfUsable(for: track.id) {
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
        let preloadProfileID = UUID()
        let preloadStartedAt = ProcessInfo.processInfo.systemUptime
        queuePreloadProfiles[track.id] = QueuePreloadProfile(
            id: preloadProfileID,
            startedUptime: preloadStartedAt
        )
        let task = Task(priority: .utility) { [weak self] () throws -> PlaybackSource in
            guard let self else { throw CancellationError() }
            let sessionPreparationStartedAt = ProcessInfo.processInfo.systemUptime
            await youtube.prepareForPlayback()
            if var profile = queuePreloadProfiles[track.id],
               profile.id == preloadProfileID {
                profile.sessionPreparationMilliseconds = Self.elapsedMilliseconds(
                    since: sessionPreparationStartedAt
                )
                queuePreloadProfiles[track.id] = profile
            }
            try Task.checkCancellation()
            let streamLookupStartedAt = ProcessInfo.processInfo.systemUptime
            let resolution = try await youtube.streams(for: track)
            if var profile = queuePreloadProfiles[track.id],
               profile.id == preloadProfileID {
                profile.streamLookupMilliseconds = Self.elapsedMilliseconds(
                    since: streamLookupStartedAt
                )
                queuePreloadProfiles[track.id] = profile
            }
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
            let validationStartedAt = ProcessInfo.processInfo.systemUptime
            do {
                source = try await playableSource(
                    from: resolution.streams,
                    diagnostics: resolution.diagnostics,
                    resolutionContext: "queue preload",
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
                source = try await playableSource(
                    from: resolution.streams,
                    diagnostics: resolution.diagnostics,
                    resolutionContext: "queue preload"
                )
            }
            if var profile = queuePreloadProfiles[track.id],
               profile.id == preloadProfileID {
                profile.streamValidationMilliseconds = Self.elapsedMilliseconds(
                    since: validationStartedAt
                )
                queuePreloadProfiles[track.id] = profile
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
                cachedPrefix: nil,
                cachedMediaFile: nil
            )
            if var profile = queuePreloadProfiles[track.id],
               profile.id == preloadProfileID {
                profile.sourceResolutionMilliseconds = Self.elapsedMilliseconds(
                    since: preloadStartedAt
                )
                profile.delivery = source.delivery.rawValue
                profile.totalMilliseconds = profile.sourceResolutionMilliseconds
                queuePreloadProfiles[track.id] = profile
            }
            if settings.songCachingEnabled {
                if source.delivery == .progressive {
                    _ = mediaDownload(for: track, source: source)
                } else {
                    _ = hlsCache.asset(url: source.url, headers: source.headers, title: track.title,
                                       metadata: mediaMetadata(for: track, source: source))
                }
            }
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
            cachedByteCount: cached.cachedPrefix?.count ?? 0,
            contentLength: cached.source.contentLength
        )
    }

    static func isQueuePlaybackFullyWarmed(
        delivery: AudioStream.Delivery,
        cachedByteCount: Int,
        contentLength: Int64
    ) -> Bool {
        delivery == .hls || hasCompleteCachedMedia(
            cachedByteCount: cachedByteCount,
            contentLength: contentLength
        )
    }

    static func hasCompleteCachedMedia(
        cachedByteCount: Int,
        contentLength: Int64
    ) -> Bool {
        guard cachedByteCount >= 0,
              contentLength > 0,
              let expectedByteCount = Int(exactly: contentLength) else {
            return false
        }
        return cachedByteCount >= expectedByteCount
    }

    static func shouldUseLocalCachedMediaFile(
        delivery: AudioStream.Delivery,
        cachedFileByteCount: Int,
        contentLength: Int64,
        fileExists: Bool
    ) -> Bool {
        guard delivery == .progressive,
              fileExists,
              let expectedByteCount = Int(exactly: contentLength),
              expectedByteCount > 0 else { return false }
        return cachedFileByteCount == expectedByteCount
    }

    static func retainsPrefetchedSource(
        trackID: String,
        currentTrackID: String?,
        upcomingTrackIDs: Set<String>
    ) -> Bool {
        trackID == currentTrackID || upcomingTrackIDs.contains(trackID)
    }

    static func queuePrefetchCandidates(
        from currentAndUpcomingTracks: [Track],
        automixTrackIDs: Set<String> = [],
        maximumAutomixCount: Int = 5
    ) -> [Track] {
        var seenIDs = Set<String>()
        var prefetchedAutomixCount = 0
        var candidates: [Track] = []
        let automixLimit = max(maximumAutomixCount, 0)

        for track in currentAndUpcomingTracks.dropFirst() {
            guard seenIDs.insert(track.id).inserted else { continue }
            if automixTrackIDs.contains(track.id) {
                guard prefetchedAutomixCount < automixLimit else { continue }
                prefetchedAutomixCount += 1
            }
            candidates.append(track)
        }
        return candidates
    }

    private func prefetchPrefix(
        for track: Track,
        source: PlaybackSource
    ) async throws -> Data {
        let byteCount = Self.prefixByteCount(for: source)
        guard byteCount > 0 else { throw PlaybackPreparationError.invalidStream }
        return try await mediaDownload(for: track, source: source)
            .data(in: 0...Int64(byteCount - 1))
    }

    private func prefetchCompleteMedia(
        prefix: Data,
        for track: Track,
        source: PlaybackSource
    ) async throws -> PlaybackPrefixCache.Resource {
        if let resource = mediaCache.resource(trackID: track.id, quality: settings.audioQuality.rawValue) {
            return PlaybackPrefixCache.Resource(data: try resource.data(), file: resource.file)
        }
        let resource = try await mediaDownload(for: track, source: source).complete()
        return PlaybackPrefixCache.Resource(data: try resource.data(), file: resource.file)
    }

    private static func prefixByteCount(for source: PlaybackSource) -> Int {
        guard source.contentLength > 0 else { return 0 }
        let averageBytesPerSecond = source.duration > 0
            ? Double(source.contentLength) / source.duration
            : Double(max(source.bitrate, 0)) / 8
        let estimatedBytes = averageBytesPerSecond * queuePreloadDuration + 64 * 1_024
        let boundedBytes = min(
            Double(source.contentLength),
            max(estimatedBytes, 64 * 1_024)
        )
        return Int(min(boundedBytes.rounded(.up), Double(Int.max)))
    }

    private func isUsable(_ cached: CachedPlaybackSource) -> Bool {
        if let file = cached.cachedMediaFile,
           FileManager.default.fileExists(atPath: file.url.path) { return true }
        if cached.source.delivery == .progressive,
           Self.hasCompleteCachedMedia(
               cachedByteCount: cached.cachedPrefix?.count ?? 0,
               contentLength: cached.source.contentLength
           ) {
            // A complete local resource no longer depends on the signed remote
            // URL, so it remains playable after that URL expires.
            return true
        }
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
        diagnostics: StreamDiagnostics? = nil,
        resolutionContext: String,
        traceID: UUID? = nil,
        preferredDelivery: AudioStream.Delivery? = nil
    ) async throws -> PlaybackSource {
        let candidates = preferredDelivery.map { delivery in
            streams.filter { $0.delivery == delivery }
        } ?? streams
        let playerFetches = (diagnostics?.players ?? []).map { player in
            PlaybackPlayerFetch(
                requestIndex: player.requestIndex,
                client: player.client,
                status: player.status,
                startOffsetMilliseconds: player.startOffsetMilliseconds,
                poTokenMilliseconds: player.poTokenMilliseconds,
                infoStartOffsetMilliseconds: player.infoStartOffsetMilliseconds,
                infoDurationMilliseconds: player.infoDurationMilliseconds,
                completionOffsetMilliseconds: player.completionOffsetMilliseconds,
                durationMilliseconds: player.durationMilliseconds,
                error: player.error
            )
        }
        let streamCandidates = diagnostics?.attempts.map { attempt in
            PlaybackStreamCandidate(
                client: attempt.client,
                delivery: attempt.delivery,
                status: attempt.status,
                candidateIndex: attempt.candidateIndex,
                tokenBinding: attempt.tokenBinding,
                detail: attempt.error ?? attempt.reason,
                readyOffsetMilliseconds: attempt.readyOffsetMilliseconds
            )
        } ?? []
        let poEvents = diagnostics?.po.map { event in
            PlaybackPOEvent(
                stage: event.stage,
                status: event.status,
                binding: event.binding,
                client: event.client,
                detail: event.error ?? event.reason,
                startOffsetMilliseconds: event.startOffsetMilliseconds,
                durationMilliseconds: event.durationMilliseconds
            )
        } ?? []
        var recoverableNetworkError: Error?
        var rejectedCandidates: [String] = []
        let orderedCandidates = Self.equalizerOrderedStreams(
            candidates,
            quality: settings.audioQuality,
            // Progressive audio shares its downloads with the persistent cache.
            // Preserve quality ordering within that delivery and retain HLS fallback.
            equalizerEnabled: true
        )
        for stream in orderedCandidates {
            try Task.checkCancellation()
            guard let url = URL(string: stream.url),
                  let candidateIndex = streams.firstIndex(where: {
                      $0.url == stream.url &&
                          $0.client == stream.client &&
                          $0.delivery == stream.delivery
                  }),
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
                let contentLength = try await probe(
                    url: url,
                    stream: stream,
                    headers: headers,
                    candidateIndex: candidateIndex,
                    traceID: traceID
                )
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
                    loudnessDb: stream.loudnessDb,
                    bitrate: stream.bitrate,
                    client: stream.client,
                    candidateIndex: candidateIndex,
                    streamGeneration: diagnostics?.generation,
                    playerFetches: playerFetches,
                    poEvents: poEvents,
                    streamCandidates: streamCandidates,
                    resolutionContext: resolutionContext,
                    diagnosticsCapturedUptime: ProcessInfo.processInfo.systemUptime,
                    clientPreparationMilliseconds: diagnostics?.clientPreparationMilliseconds,
                    firstCandidateReadyMilliseconds: diagnostics?.firstCandidateReadyMilliseconds,
                    allPlayerRequestsSettledMilliseconds: diagnostics?.allPlayerRequestsSettledMilliseconds,
                    bridgeCompletedMilliseconds: diagnostics?.completedMilliseconds,
                    selectedPlayerCompletedMilliseconds: diagnostics?.players?.first(where: {
                        stream.client == $0.client || stream.client.hasPrefix("\($0.client)-")
                    })?.completionOffsetMilliseconds,
                    selectedCandidateReadyMilliseconds: diagnostics?.attempts.first(where: {
                        $0.candidateIndex == candidateIndex
                    })?.readyOffsetMilliseconds,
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
                rejectedCandidates.append(
                    "\(stream.client) \(stream.delivery.rawValue) " +
                        "(\(stream.bitrate) bps): \(error.localizedDescription)"
                )
            }
        }
        if preferredDelivery == nil, !rejectedCandidates.isEmpty {
            AppErrorReporter.record(
                message: "Every compatible media candidate was rejected.",
                source: "Media Probe",
                details: rejectedCandidates.prefix(8).joined(separator: "\n")
            )
        }
        if let recoverableNetworkError {
            throw recoverableNetworkError
        }
        throw candidates.isEmpty ?
            PlaybackPreparationError.invalidStream :
            PlaybackPreparationError.candidatesRejected
    }

    private func probe(
        url: URL,
        stream: AudioStream,
        headers: [String: String],
        candidateIndex: Int,
        traceID: UUID?
    ) async throws -> Int64 {
        if stream.delivery == .hls {
            let startedAt = ProcessInfo.processInfo.systemUptime
            do {
                try await probeHLS(url: url, stream: stream, headers: headers)
                if let traceID {
                    recordPlaybackLoadStage(
                        "Candidate HLS validation",
                        durationMilliseconds: Self.elapsedMilliseconds(since: startedAt),
                        details: "Candidate #\(candidateIndex); \(stream.client); succeeded",
                        traceID: traceID
                    )
                }
                return 0
            } catch {
                if let traceID {
                    recordPlaybackLoadStage(
                        "Candidate HLS validation",
                        durationMilliseconds: Self.elapsedMilliseconds(since: startedAt),
                        details: "Candidate #\(candidateIndex); \(stream.client); failed; \(Self.safeDiagnosticError(error))",
                        traceID: traceID
                    )
                }
                throw error
            }
        }

        let (data, http, _) = try await diagnosticProbeRange(
            url: url,
            headers: headers,
            start: 0,
            end: 1_023,
            label: "Candidate head probe",
            client: stream.client,
            candidateIndex: candidateIndex,
            traceID: traceID
        )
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
            let (coverageData, coverageHTTP, _) = try await diagnosticProbeRange(
                url: url,
                headers: headers,
                start: start,
                end: end,
                label: "Candidate tail probe",
                client: stream.client,
                candidateIndex: candidateIndex,
                traceID: traceID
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

    private func diagnosticProbeRange(
        url: URL,
        headers: [String: String],
        start: Int64,
        end: Int64,
        label: String,
        client: String,
        candidateIndex: Int,
        traceID: UUID?
    ) async throws -> (Data, HTTPURLResponse, String?) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            let result = try await probeRange(
                url: url,
                headers: headers,
                start: start,
                end: end
            )
            if let traceID {
                recordPlaybackLoadStage(
                    label,
                    durationMilliseconds: Self.elapsedMilliseconds(since: startedAt),
                    details: ([
                        "Candidate #\(candidateIndex)",
                        client,
                        "range \(start)-\(end)",
                        "HTTP \(result.1.statusCode)",
                        "\(result.0.count) bytes"
                    ] + [result.2].compactMap { $0 }).joined(separator: "; "),
                    traceID: traceID
                )
            }
            return result
        } catch {
            if let traceID {
                recordPlaybackLoadStage(
                    label,
                    durationMilliseconds: Self.elapsedMilliseconds(since: startedAt),
                    details: [
                        "Candidate #\(candidateIndex)",
                        client,
                        "range \(start)-\(end)",
                        "failed",
                        Self.safeDiagnosticError(error)
                    ].joined(separator: "; "),
                    traceID: traceID
                )
            }
            throw error
        }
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

            let (playlistData, playlistHTTP, _) = try await probeRequest(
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
            let (mediaByteCount, mediaHTTP, _) = try await probePrefix(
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

    private static func safeDiagnosticError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            return "URL error \(urlError.code.rawValue) (\(urlError.code))"
        }
        if let playbackError = error as? PlaybackPreparationError {
            return playbackError.localizedDescription
        }
        return String(describing: type(of: error))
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
    ) async throws -> (Data, HTTPURLResponse, String?) {
        try await probeRequest(url: url, headers: headers, range: start...end)
    }

    private func probeRequest(
        url: URL,
        headers: [String: String],
        range: ClosedRange<Int64>?
    ) async throws -> (Data, HTTPURLResponse, String?) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        if let range {
            request.setValue(
                "bytes=\(range.lowerBound)-\(range.upperBound)",
                forHTTPHeaderField: "Range"
            )
        }

        let metricsCollector = PlaybackURLSessionMetricsCollector()
        let (data, response) = try await mediaSession.data(
            for: request,
            delegate: metricsCollector
        )
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw PlaybackPreparationError.invalidStream
        }
        return (data, http, metricsCollector.summary())
    }

    private func probePrefix(
        url: URL,
        headers: [String: String],
        range: ClosedRange<Int64>,
        maximumBytes: Int
    ) async throws -> (Int, HTTPURLResponse, String?) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue(
            "bytes=\(range.lowerBound)-\(range.upperBound)",
            forHTTPHeaderField: "Range"
        )

        let metricsCollector = PlaybackURLSessionMetricsCollector()
        let (bytes, response) = try await mediaSession.bytes(
            for: request,
            delegate: metricsCollector
        )
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw PlaybackPreparationError.invalidStream
        }
        guard (200...299).contains(http.statusCode) else {
            return (0, http, metricsCollector.summary())
        }

        // URLSession.data(for:) buffers a complete response when a server
        // ignores Range. Streaming and stopping here keeps the validation probe
        // bounded even in that case.
        var iterator = bytes.makeAsyncIterator()
        var byteCount = 0
        while byteCount < maximumBytes, try await iterator.next() != nil {
            byteCount += 1
        }
        try Task.checkCancellation()
        return (byteCount, http, metricsCollector.summary())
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

    private func observePlayer() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                Task { @MainActor in self?.handleTimeControlStatus(status) }
            }
            .store(in: &playerObservers)

        player.publisher(for: \.reasonForWaitingToPlay)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reason in
                Task { @MainActor in
                    guard let self, self.activePlaybackLoadTrace != nil else { return }
                    self.recordPlaybackLoadStage(
                        "AVPlayer waiting reason changed",
                        details: reason?.rawValue ?? "none"
                    )
                }
            }
            .store(in: &playerObservers)

        installTimeObserver()
        let endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            guard let endedItem = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self,
                      self.acceptsLocalPlaybackCommands,
                      !self.equalizerSwapInProgress,
                      endedItem === self.player.currentItem else { return }
                let snapshot = self.playbackSnapshot(at: self.player.currentTime())
                self.samplePlaybackProgress(
                    at: self.player.currentTime(),
                    publishesUI: self.shouldPublishPlaybackProgress,
                    isPlayingOverride: true
                )
                if let track = self.currentTrack,
                   self.listeningSession.trackID == track.id,
                   self.listeningSession.finish(duration: snapshot.duration) {
                    self.recordQualifiedListen(to: track)
                }
                if let track = self.currentTrack,
                   self.resolvedPlaybackHabitIDs.insert(self.playbackHabitID).inserted {
                    if self.automixTrackIDs.contains(track.id) {
                        self.automixSelectionSession?.record(track, outcome: .completed)
                    }
                    self.recordPlaybackHabit(
                        .naturalCompletion,
                        for: track,
                        progress: snapshot.elapsed,
                        duration: snapshot.duration
                    )
                }
                self.queueTransitionStartedAt = self.wantsPlayback
                    ? ProcessInfo.processInfo.systemUptime
                    : nil
                self.advanceQueue()
            }
        }
        let stalledObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main) { [weak self] notification in
            guard let stalledItem = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self,
                      self.acceptsLocalPlaybackCommands,
                      stalledItem === self.player.currentItem else { return }
                self.isLoading = self.wantsPlayback
            }
        }
        let failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            guard let failedItem = notification.object as? AVPlayerItem else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self,
                      self.acceptsLocalPlaybackCommands,
                      failedItem === self.player.currentItem else { return }
                if self.equalizerSwapInProgress {
                    self.handleEqualizerReplacementFailure()
                    return
                }
                self.handlePlaybackFailure(error: error)
            }
        }
        notificationObservers = [endObserver, stalledObserver, failedObserver]
#if os(iOS)
        let routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleAudioRouteChange(notification)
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
        settings.$songCachingEnabled
            .removeDuplicates()
            .sink { [weak self] isEnabled in
                guard let self else { return }
                // Revoke writes immediately, including work already downloading.
                self.mediaCache.setSavingEnabled(isEnabled)
                if !isEnabled { self.hlsCache.cancelDownloads() }
                self.mediaDownloads.removeAll()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Rebuild only upcoming work; leave active playback and
                    // source resolution intact when the switch changes.
                    self.prefetchTask?.cancel()
                    self.prefetchTask = nil
                    self.prefetchTaskID = UUID()
                    self.prefetchTrackID = nil
                    self.prefetchAttemptedTrackIDs.removeAll()
                    self.prefetchNearBoundaryRetryKey = nil
                    self.discardPreparedSuccessor()
                    self.synchronizeQueuePrefetch()
                    if self.settings.songCachingEnabled,
                       self.activeCachedMediaFile == nil,
                       let track = self.currentTrack,
                       let diagnostics = self.activePlaybackDiagnostics,
                       !diagnostics.source.url.isFileURL {
                        let source = diagnostics.source
                        if source.delivery == .progressive {
                            _ = self.mediaDownload(
                                for: track, source: source, audioQuality: diagnostics.audioQuality
                            )
                        } else {
                            _ = self.hlsCache.asset(
                                url: source.url, headers: source.headers, title: track.title,
                                metadata: self.mediaMetadata(
                                    for: track, source: source, audioQuality: diagnostics.audioQuality
                                )
                            )
                        }
                    }
                }
            }
            .store(in: &playerObservers)

        settings.$volumeNormalizationEnabled
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.applyEffectiveVolume()
                }
            }
            .store(in: &playerObservers)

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
        discardPreparedSuccessor()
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
        queuePreloadProfiles.removeAll()
        prefixCacheRevision += 1
        let revision = prefixCacheRevision
        Task {
            await prefixCache.retain(trackIDs: [], revision: revision)
        }
        synchronizeQueuePrefetch()
    }

    private func handleAutomixSettingChange(isEnabled: Bool) {
        guard acceptsLocalPlaybackCommands else { return }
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
        refreshEqualizerStatus()
        guard !equalizerSwapInProgress else { return }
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
               isPlaying: isPlayingOverride ?? (player.timeControlStatus == .playing)
        ) {
            recordQualifiedListen(to: track)
        }

        if allowsContinuityRetry {
            retryContinuityWorkNearBoundaryIfNeeded(snapshot: snapshot)
        }
    }

    private func recordQualifiedListen(to track: Track) {
        let isRotationPlayback = rotationTrackIDs.contains(track.id)
        let isIntentional = !automixTrackIDs.contains(track.id)
            && !homeGeneratedTrackIDs.contains(track.id)
        let preferenceWeight: Double
        if automixTrackIDs.contains(track.id) {
            preferenceWeight = 0.1
        } else if isRotationPlayback && !isIntentional {
            preferenceWeight = 0
        } else if homeGeneratedTrackIDs.contains(track.id) {
            preferenceWeight = 0.2
        } else {
            preferenceWeight = 1
        }
        listeningHistory.recordListen(
            to: track,
            preferenceWeight: preferenceWeight,
            isIntentional: isIntentional,
            isRotationPlayback: isRotationPlayback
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
              player.timeControlStatus == .playing,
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
                // HLS delegates warming to AVPlayer. Any progressive source
                // that is not completely cached should retry its background
                // download while reusing the already-validated URL and any
                // prefix bytes from the first attempt.
                guard cached.source.delivery == .progressive,
                      !Self.hasCompleteCachedMedia(
                          cachedByteCount: cached.cachedPrefix?.count ?? 0,
                          contentLength: cached.source.contentLength
                      ) else {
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
        if let position = equalizerReplacement?.position ?? equalizerRollbackPosition {
            return (position, progress.duration)
        }
        let rawElapsed = (time ?? player.currentTime()).seconds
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

    private func creditPlaybackThroughCurrentTimeIfNeeded() {
        guard let currentTrack,
              listeningSession.trackID == currentTrack.id,
              isPlaying || player.timeControlStatus == .playing else { return }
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
                    if self.equalizerSwapInProgress {
                        if status == .failed { self.handleEqualizerReplacementFailure() }
                        return
                    }
                    if let item {
                        self.recordPlayerItemDiagnosticState("Player item status changed", item: item)
                    }
                    switch status {
                    case .unknown:
                        self.isLoading = self.wantsPlayback || self.incomingRestoreTransferID != nil
                    case .readyToPlay:
                        Self.logger.info(
                            "AVPlayer item ready for \(self.currentTrack?.id ?? "<none>", privacy: .public)"
                        )
                        self.recordPlaybackLoadStage("Player item ready")
                        self.emitPlaybackReadyHaptic()
                        self.requestPlayerPlayback()
                        // Playback and item readiness can arrive in either
                        // order. The matching time-control callback handles
                        // ready-first; this call handles playing-first. The
                        // existing prefetch guards make both edges idempotent.
                        self.startSpeculativePrefetchIfNeeded()
                    case .failed:
                        if self.acceptsLocalPlaybackCommands {
                            self.handlePlaybackFailure(error: item?.error)
                        } else {
                            self.isLoading = false
                        }
                    @unknown default:
                        self.handlePlaybackFailure(fallback: "The audio player entered an unknown state.")
                    }
                }
            }
            .store(in: &itemObservers)

        item.publisher(for: \.isPlaybackBufferEmpty)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, item === self.player.currentItem else { return }
                    self.recordPlayerItemDiagnosticState("Player buffer-empty changed", item: item)
                }
            }
            .store(in: &itemObservers)

        item.publisher(for: \.isPlaybackLikelyToKeepUp)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, item === self.player.currentItem else { return }
                    self.recordPlayerItemDiagnosticState("Player keep-up changed", item: item)
                }
            }
            .store(in: &itemObservers)

        item.publisher(for: \.isPlaybackBufferFull)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, item === self.player.currentItem else { return }
                    self.recordPlayerItemDiagnosticState("Player buffer-full changed", item: item)
                }
            }
            .store(in: &itemObservers)

        item.publisher(for: \.loadedTimeRanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, item === self.player.currentItem else { return }
                    self.recordPlayerItemDiagnosticState("Player loaded ranges changed", item: item)
                }
            }
            .store(in: &itemObservers)
    }

    private func recordPlayerItemDiagnosticState(_ event: String, item: AVPlayerItem) {
        guard activePlaybackLoadTrace != nil else { return }
        recordPlaybackLoadStage(
            event,
            details: [
                "status \(Self.playerItemStatusDescription(item.status))",
                "bufferEmpty \(item.isPlaybackBufferEmpty)",
                "bufferFull \(item.isPlaybackBufferFull)",
                "likelyToKeepUp \(item.isPlaybackLikelyToKeepUp)",
                "loadedRanges \(Self.timeRangesDescription(item.loadedTimeRanges))",
                "waiting \(player.reasonForWaitingToPlay?.rawValue ?? "none")"
            ].joined(separator: "; ")
        )
    }

    private func removeStartupTimeObserver() {
        startupTimeObserverID = UUID()
        if let startupTimeObserver {
            player.removeTimeObserver(startupTimeObserver)
            self.startupTimeObserver = nil
        }
    }

    private func observeFirstMediaAdvance(
        traceID: UUID,
        item: AVPlayerItem,
        baseline: Double
    ) {
        removeStartupTimeObserver()
        let observerID = UUID()
        startupTimeObserverID = observerID
        startupTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.02, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak item] time in
            Task { @MainActor in
                guard let self,
                      let item,
                      self.startupTimeObserverID == observerID,
                      self.player.currentItem === item,
                      self.activePlaybackLoadTrace?.id == traceID else { return }
                let seconds = time.seconds
                guard seconds.isFinite, seconds > baseline + 0.001 else { return }
                self.recordFirstMediaAdvance(traceID: traceID)
            }
        }
    }

    private func recordFirstMediaAdvance(traceID: UUID) {
        guard var trace = activePlaybackLoadTrace,
              trace.id == traceID,
              trace.firstMediaAdvanceMilliseconds == nil else { return }
        let elapsed = Self.elapsedMilliseconds(since: trace.startedUptime)
        trace.firstMediaAdvanceMilliseconds = elapsed
        activePlaybackLoadTrace = trace
        removeStartupTimeObserver()
        recordPlaybackLoadStage(
            "Media timeline first advanced",
            details: "Observed by a 20 ms periodic probe; this precedes physical output",
            traceID: traceID,
            elapsedMilliseconds: elapsed
        )
        updateEstimatedAudibleOutput(
            baseElapsedMilliseconds: elapsed,
            traceID: traceID,
            basis: "first media-timeline advance"
        )
    }

    private func updateEstimatedAudibleOutput(
        baseElapsedMilliseconds: Double,
        traceID: UUID,
        basis: String,
        isVerifiedRouteTransition: Bool = false
    ) {
        guard var trace = activePlaybackLoadTrace, trace.id == traceID else { return }
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let routeLatency = max(session.outputLatency * 1_000, 0)
        let ioBuffer = max(session.ioBufferDuration * 1_000, 0)
        let estimate = Self.estimatedAudibleOutputMilliseconds(
            firstMediaAdvanceMilliseconds: baseElapsedMilliseconds,
            routeOutputLatencySeconds: session.outputLatency
        )
        let routeDescription = Self.audioOutputsDescription(session.currentRoute.outputs)
        if trace.initialEstimatedAudibleMilliseconds == nil {
            trace.initialEstimatedAudibleMilliseconds = estimate
            trace.initialOutputRoute = routeDescription
        }
        trace.audibleEstimateBaseMilliseconds = baseElapsedMilliseconds
        trace.routeOutputLatencyMilliseconds = routeLatency
        trace.routeIOBufferMilliseconds = ioBuffer
        trace.estimatedAudibleMilliseconds = estimate
        trace.outputRoute = routeDescription
        trace.outputRouteSignature = Self.audioOutputSignature(
            session.currentRoute.outputs
        )
#else
        let estimate = baseElapsedMilliseconds
        if trace.initialEstimatedAudibleMilliseconds == nil {
            trace.initialEstimatedAudibleMilliseconds = estimate
        }
        trace.audibleEstimateBaseMilliseconds = baseElapsedMilliseconds
        trace.estimatedAudibleMilliseconds = estimate
#endif
        activePlaybackLoadTrace = trace
        var estimateDetails = [
            "estimate based on \(basis)",
            isVerifiedRouteTransition
                ? "verified output-route transition"
                : "initial output route"
        ]
#if os(iOS)
        estimateDetails.append(
            "route-reported output latency \(Self.formatted(trace.routeOutputLatencyMilliseconds ?? 0)) ms"
        )
        estimateDetails.append(
            "I/O buffer \(Self.formatted(trace.routeIOBufferMilliseconds ?? 0)) ms logged separately"
        )
        estimateDetails.append("route \(trace.outputRoute ?? "none")")
#endif
        estimateDetails.append("not a physical-speaker callback")
        recordPlaybackLoadStage(
            "Estimated audible output",
            details: estimateDetails.joined(separator: "; "),
            traceID: traceID,
            elapsedMilliseconds: trace.estimatedAudibleMilliseconds
        )
        schedulePlaybackTraceFinalization(traceID: traceID)
    }

    private func schedulePlaybackTraceFinalization(traceID: UUID) {
        guard let trace = activePlaybackLoadTrace,
              trace.id == traceID,
              trace.firstMediaAdvanceMilliseconds != nil,
              trace.estimatedAudibleMilliseconds != nil else { return }
        playbackTraceFinalizationTask?.cancel()
        let observedStart = trace.observedPlayerStartMilliseconds ?? 0
        // Keep the trace correlated briefly so a post-start CarPlay/AirPlay
        // route change can replace an unrealistically small initial estimate.
        let settlementDeadline = observedStart + 4_000
        let audibleDeadline = (trace.estimatedAudibleMilliseconds ?? observedStart)
            + (trace.routeIOBufferMilliseconds ?? 0)
        let routeStabilityDeadline = (trace.audibleEstimateBaseMilliseconds ?? observedStart)
            + 1_000
        let targetElapsed = max(
            settlementDeadline,
            audibleDeadline,
            routeStabilityDeadline
        )
        let remainingMilliseconds = max(
            targetElapsed - Self.elapsedMilliseconds(since: trace.startedUptime),
            0
        )
        playbackTraceFinalizationTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(remainingMilliseconds * 1_000_000)
                )
            } catch {
                return
            }
            guard let self,
                  let currentTrace = activePlaybackLoadTrace,
                  currentTrace.id == traceID,
                  currentTrace.observedPlayerStartMilliseconds != nil else {
                return
            }
#if os(iOS)
            let session = AVAudioSession.sharedInstance()
            let currentSignature = Self.audioOutputSignature(
                session.currentRoute.outputs
            )
            if let recordedSignature = currentTrace.outputRouteSignature,
               recordedSignature != currentSignature {
                let elapsed = Self.elapsedMilliseconds(
                    since: currentTrace.startedUptime
                )
                recordPlaybackLoadStage(
                    "Output route changed before timing settlement",
                    details: "Route identity changed without a correlated notification; estimate resampled",
                    traceID: traceID,
                    elapsedMilliseconds: elapsed
                )
                updateEstimatedAudibleOutput(
                    baseElapsedMilliseconds: elapsed,
                    traceID: traceID,
                    basis: "verified output-route identity change",
                    isVerifiedRouteTransition: true
                )
                return
            }
#endif
            let elapsed = Self.elapsedMilliseconds(since: currentTrace.startedUptime)
            if playbackTraceReachedOutputDeadline(
                currentTrace,
                elapsedMilliseconds: elapsed,
                requiresActiveTransport: true
            ) {
                finishPlaybackLoadTrace(outcome: .playing)
            } else {
                finishPlaybackLoadTrace(
                    outcome: .unconfirmed,
                    failure: "Playback did not remain active through the estimated output deadline."
                )
            }
        }
    }

    private func schedulePlaybackTraceConfirmationWatchdog(traceID: UUID) {
        guard let trace = activePlaybackLoadTrace, trace.id == traceID else { return }
        playbackTraceFinalizationTask?.cancel()
        let targetElapsed = (trace.observedPlayerStartMilliseconds ?? 0) + 15_000
        let remainingMilliseconds = max(
            targetElapsed - Self.elapsedMilliseconds(since: trace.startedUptime),
            0
        )
        playbackTraceFinalizationTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(remainingMilliseconds * 1_000_000)
                )
            } catch {
                return
            }
            guard let self,
                  let currentTrace = activePlaybackLoadTrace,
                  currentTrace.id == traceID,
                  currentTrace.firstMediaAdvanceMilliseconds == nil ||
                    currentTrace.estimatedAudibleMilliseconds == nil else {
                return
            }
            recordPlaybackLoadStage(
                "Audible timing unconfirmed",
                details: "AVPlayer reported playing, but the media timeline did not advance within the 15 second observation window",
                traceID: traceID
            )
            finishPlaybackLoadTrace(
                outcome: .unconfirmed,
                failure: "Transport started, but media/output timing could not be confirmed."
            )
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        if equalizerSwapInProgress {
            isPlaying = false
            isLoading = wantsPlayback
            return
        }
        if status == .playing, !acceptsLocalPlaybackCommands {
            wantsPlayback = false
            player.pause()
            isPlaying = false
            isLoading = false
            updateNowPlaying()
            return
        }
        if activePlaybackLoadTrace != nil {
            recordPlaybackLoadStage(
                "AVPlayer time-control changed",
                details: [
                    "status \(Self.timeControlStatusDescription(status))",
                    "reason \(player.reasonForWaitingToPlay?.rawValue ?? "none")",
                    "rate \(Self.formatted(player.rate))"
                ].joined(separator: "; ")
            )
        }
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
            if let trace = activePlaybackLoadTrace,
               trace.observedPlayerStartMilliseconds != nil {
                let elapsed = Self.elapsedMilliseconds(since: trace.startedUptime)
                if playbackTraceReachedOutputDeadline(
                    trace,
                    elapsedMilliseconds: elapsed,
                    requiresActiveTransport: false
                ) {
                    finishPlaybackLoadTrace(outcome: .playing)
                } else if trace.firstMediaAdvanceMilliseconds != nil || !wantsPlayback {
                    finishPlaybackLoadTrace(
                        outcome: wantsPlayback ? .unconfirmed : .cancelled,
                        failure: wantsPlayback
                            ? "Playback transport was interrupted before the estimated output deadline."
                            : "Playback was paused before the estimated output deadline."
                    )
                }
            }
        }

        switch status {
        case .playing:
#if os(iOS)
            cancelAudioSessionActivationRetry(resetAttemptCount: true)
#endif
            consecutiveAutomixPlaybackFailureCount = 0
            isPlaying = true
            isLoading = false
            if var trace = activePlaybackLoadTrace,
               trace.observedPlayerStartMilliseconds == nil,
               let item = player.currentItem {
                let elapsed = Self.elapsedMilliseconds(since: trace.startedUptime)
                trace.playerItemIdentity = ObjectIdentifier(item)
                trace.observedPlayerStartMilliseconds = elapsed
                activePlaybackLoadTrace = trace
                recordPlaybackLoadStage(
                    "AVPlayer entered playing",
                    details: "Transport state only; audio may not have reached the output route",
                    traceID: trace.id,
                    elapsedMilliseconds: elapsed
                )
                let baseline = player.currentTime().seconds
                observeFirstMediaAdvance(
                    traceID: trace.id,
                    item: item,
                    baseline: baseline.isFinite ? baseline : 0
                )
                schedulePlaybackTraceConfirmationWatchdog(traceID: trace.id)
            }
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
        if activeCachedMediaFile != nil, let currentTrack {
            // A cache entry may have survived a disk or decoder failure. Drop
            // it before the normal retry path can select the same file again.
            mediaCache.remove(trackID: currentTrack.id, quality: settings.audioQuality.rawValue)
            cachedPlaybackSources.removeValue(forKey: currentTrack.id)
            activeCachedMediaFile = nil
            if wantsPlayback {
                startPlayback(currentTrack, automaticRetryPosition: max(progress.elapsed, 0))
                return
            }
        }
        creditPlaybackThroughCurrentTimeIfNeeded()
        let event = player.currentItem?.errorLog()?.events.last
        let loadFailure = error?.localizedDescription
            ?? event?.errorComment
            ?? fallback
        recordPlaybackLoadStage(
            "Player failed",
            details: loadFailure
        )
        finishPlaybackLoadTrace(
            outcome: .failed,
            failure: loadFailure
        )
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
        activeCachedMediaFile = nil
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
            creditPlaybackThroughCurrentTimeIfNeeded()
            audioSessionInterruptionReasonRawValue = (
                notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? NSNumber
            )?.uintValue
            isAudioSessionInterrupted = true
            playbackRequestedDuringAudioInterruption = false
            audioSessionActivationRetryTask?.cancel()
            audioSessionActivationRetryTask = nil
            // Do not rely on AVAudioSession to pause AVPlayer implicitly. In
            // particular, an already-buffered item can otherwise keep playing
            // over an incoming or active phone call.
            player.pause()
            isPlaying = false
            isLoading = false
            updateNowPlaying()
        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = options.contains(.shouldResume)
                || playbackRequestedDuringAudioInterruption
                || needsAudioSessionActivationRetry

            isAudioSessionInterrupted = false
            audioSessionInterruptionReasonRawValue = nil
            playbackRequestedDuringAudioInterruption = false
            guard wantsPlayback else { return }
            guard shouldResume else {
                wantsPlayback = false
                isLoading = false
                updateNowPlaying()
                return
            }
            requestPlayerPlayback()
        @unknown default:
            break
        }
    }

    private func handleAudioRouteChange(_ notification: Notification) {
        let rawReason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?
            .uintValue
        let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        let previousRoute = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
            as? AVAudioSessionRouteDescription
        let session = AVAudioSession.sharedInstance()
        // Pause only for a disconnected device. Connecting or selecting a new
        // output should preserve playback even when the route identity changes.
        if reason == .oldDeviceUnavailable {
            // Use the normal pause path to clear playback intent and retries, so
            // buffering or an interruption ending cannot restart on the phone.
            setPlaybackActive(false)
        }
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
        if let trace = activePlaybackLoadTrace {
            let elapsed = Self.elapsedMilliseconds(since: trace.startedUptime)
            let currentSignature = Self.audioOutputSignature(
                session.currentRoute.outputs
            )
            let previousSignature = previousRoute.map {
                Self.audioOutputSignature($0.outputs)
            } ?? trace.outputRouteSignature
            let outputIdentityChanged = previousSignature.map {
                $0 != currentSignature
            } ?? false
            recordPlaybackLoadStage(
                "Audio output route changed",
                details: "\(Self.routeChangeReasonDescription(reason)); \(Self.audioOutputsDescription(session.currentRoute.outputs)); output latency \(Self.formatted(max(session.outputLatency * 1_000, 0))) ms; output identity \(outputIdentityChanged ? "changed" : "unchanged")",
                traceID: trace.id,
                elapsedMilliseconds: elapsed
            )
            if trace.observedPlayerStartMilliseconds != nil,
               trace.firstMediaAdvanceMilliseconds != nil,
               outputIdentityChanged,
               trace.outputRouteSignature != currentSignature {
                updateEstimatedAudibleOutput(
                    baseElapsedMilliseconds: elapsed,
                    traceID: trace.id,
                    basis: "output-route transition after transport start",
                    isVerifiedRouteTransition: true
                )
            }
        } else {
            Self.logger.debug("Audio route details: \(details, privacy: .public)")
        }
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

    private static func audioOutputSignature(
        _ outputs: [AVAudioSessionPortDescription]
    ) -> String {
        guard !outputs.isEmpty else { return "none" }
        return outputs.map { output in
            let channelCount = output.channels?.count ?? 0
            return "\(output.uid)|\(output.portType.rawValue)|\(channelCount)"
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
        guard acceptsLocalPlaybackCommands,
              wantsPlayback,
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
        removeAllPlayerItems()
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        activeCachedMediaFile = nil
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
                  self.acceptsLocalPlaybackCommands,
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

    static func shouldRecoverAudioSessionForExplicitPlayback(
        isInterrupted: Bool,
        isExplicitPlaybackRequest: Bool
    ) -> Bool {
        isInterrupted && isExplicitPlaybackRequest
    }

    static func isTerminalPlaybackResolutionError(_ error: Error) -> Bool {
        guard let serviceError = error as? YouTubeServiceError else { return false }
        if case .videoUnavailable = serviceError {
            return true
        }
        return false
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
            guard let self, self.acceptsLocalPlaybackCommands else {
                return .commandFailed
            }
            self.reservePlaybackIntent()
            guard let currentTrack = self.currentTrack else {
                return .commandFailed
            }
            self.resumeCurrentPlaybackIntentionally(currentTrack)
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.acceptsLocalPlaybackCommands else {
                return .commandFailed
            }
            self.reservePlaybackIntent()
            self.creditPlaybackThroughCurrentTimeIfNeeded()
            self.cancelAutomaticPlaybackRetry(resetAttemptCount: false)
            self.queueTransitionStartedAt = nil
            self.wantsPlayback = false
            self.boundaryWaitingTrackID = nil
            self.player.pause()
            self.isLoading = false
            self.updateNowPlaying()
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self,
                  self.acceptsLocalPlaybackCommands,
                  self.currentTrack != nil else {
                return .commandFailed
            }
            self.togglePlayback()
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, self.acceptsLocalPlaybackCommands else {
                return .commandFailed
            }
            self.next()
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            guard let self, self.acceptsLocalPlaybackCommands else {
                return .commandFailed
            }
            self.previous()
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self,
                  self.acceptsLocalPlaybackCommands,
                  let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            self.seek(to: event.positionTime)
            return .success
        }
        updateRemoteCommandAvailability()
    }

    private func updateRemoteCommandAvailability() {
        let commands = MPRemoteCommandCenter.shared()
        let isControllable = acceptsLocalPlaybackCommands && currentTrack != nil
        commands.playCommand.isEnabled = isControllable
        commands.pauseCommand.isEnabled = isControllable
        commands.togglePlayPauseCommand.isEnabled = isControllable
        commands.nextTrackCommand.isEnabled = isControllable
        commands.previousTrackCommand.isEnabled = isControllable
        commands.changePlaybackPositionCommand.isEnabled = isControllable
    }

    private func updateNowPlaying() {
        updateRemoteCommandAvailability()
        guard let track = currentTrack else { return }
        let snapshot = playbackSnapshot()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPersistentID: NSNumber(
                value: Self.nowPlayingPersistentID(for: track.id)
            ),
            MPMediaItemPropertyMediaType: NSNumber(value: MPMediaType.music.rawValue),
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.id,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate:
                player.timeControlStatus == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        if let albumName = track.albumName, !albumName.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = albumName
        }
        if let currentIndex = queue.currentIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.tracks.count
        }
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
        artworkTask = Task { [weak self] in
            guard let self else { return }
            guard let artwork = await downloadNowPlayingArtwork(
                for: track,
                reportsErrors: true
            ), !Task.isCancelled,
                  currentTrack?.id == track.id else {
                if currentTrack?.id == track.id { artworkTask = nil }
                return
            }
            artworkCache.setObject(
                artwork,
                forKey: Self.artworkCacheKey(for: track)
            )
            setNowPlayingArtwork(artwork)
            artworkTask = nil
            updateNowPlaying()
        }
    }

    private func downloadNowPlayingArtwork(
        for track: Track,
        reportsErrors: Bool
    ) async -> MPMediaItemArtwork? {
        // Prefer the catalog image. It is already large enough for car and
        // lock-screen surfaces, and arrives much sooner than the 1200px
        // fallback on constrained Bluetooth/cellular sessions.
        let urls = [track.artwork, track.largeArtwork]
            .compactMap { $0 }
            .reduce(into: [URL]()) { result, url in
                if !result.contains(url) { result.append(url) }
            }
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
                let squareImage = centerCroppedSquare(image)
                return MPMediaItemArtwork(boundsSize: squareImage.size) { _ in
                    squareImage
                }
            } catch is CancellationError {
                return nil
            } catch {
                if reportsErrors {
                    Self.logger.error("Artwork download failed: \(error.localizedDescription, privacy: .public)")
                    AppErrorReporter.record(
                        error,
                        source: "Artwork",
                        message: "Unable to download now-playing artwork.",
                        details: "Track ID: \(track.id)"
                    )
                }
            }
        }
        return nil
    }

    private static func artworkCacheKey(for track: Track) -> NSString {
        "\(track.id)\u{1F}\(track.artworkURL)" as NSString
    }

    /// MediaPlayer's persistent ID is numeric. FNV-1a gives every YouTube
    /// content ID the same stable value across app launches, unlike Hasher.
    static func nowPlayingPersistentID(for contentIdentifier: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in contentIdentifier.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    private func setNowPlayingArtwork(_ artwork: MPMediaItemArtwork?) {
        nowPlayingArtwork = artwork
#if canImport(UIKit)
        guard let sourceImage = artwork?.image(
            at: CGSize(width: 112, height: 112)
        ) else {
            companionArtworkData = nil
            return
        }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(
            size: CGSize(width: 112, height: 112),
            format: format
        ).image { _ in
            sourceImage.draw(in: CGRect(x: 0, y: 0, width: 112, height: 112))
        }
        companionArtworkData = image.jpegData(compressionQuality: 0.72)
#else
        companionArtworkData = nil
#endif
    }
}

extension PlayerStore {
    /// Preserve quality ordering inside each delivery group. EQ compatibility
    /// must not accidentally turn Data Saver into the highest-bitrate choice.
    static func equalizerOrderedStreams(
        _ streams: [AudioStream],
        quality: AudioQualityPreference,
        equalizerEnabled: Bool
    ) -> [AudioStream] {
        let ordered = quality.ordered(streams)
        guard equalizerEnabled else { return ordered }
        return ordered.filter { $0.delivery == .progressive }
            + ordered.filter { $0.delivery != .progressive }
    }

    private func observeEqualizer() {
        equalizer.$effectiveProfile
            .sink { [weak self] _ in
                // @Published emits before storage changes. Read the committed
                // profile on the actor, including its latest output identity.
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let profile = self.equalizer.effectiveProfile
                    let key = "\(profile?.outputID ?? "none")|\(profile?.isEnabled == true)"
                    if key != self.equalizerRouteKey {
                        self.equalizerRouteKey = key
                        self.cancelEqualizerConversion(resetAttempt: false)
                        self.equalizerConversionAttempt = nil
                    }
                    for processing in self.equalizerItems.objectEnumerator()?.allObjects as? [EqualizerItemProcessing] ?? [] {
                        self.updateEqualizerProcessor(processing.processor)
                    }
                    self.reconcileEqualizerPlayback()
                    self.requestPlayerPlayback()
                }
            }
            .store(in: &playerObservers)
    }

    private func updateEqualizerProcessor(_ processor: EqualizerAudioProcessor) {
        let profile = equalizer.effectiveProfile
        processor.update(
            enabled: profile?.isEnabled == true,
            bandGains: (profile?.bandGains ?? Array(repeating: 0, count: EqualizerProfile.frequencies.count)).map { NSNumber(value: $0) },
            preamp: profile?.preampDB ?? 0
        )
    }

    @discardableResult
    private func prepareEqualizer(for item: AVPlayerItem) -> EqualizerItemProcessing {
        if let existing = equalizerItems.object(forKey: item) { return existing }
        let processing = EqualizerItemProcessing()
        updateEqualizerProcessor(processing.processor)
        equalizerItems.setObject(processing, forKey: item)
        processing.trackLoadingTask = Task { @MainActor [weak self, weak item, weak processing] in
            guard let item, let processing else { return }
            do {
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                try Task.checkCancellation()
                guard !processing.isUnavailable else { return }
                guard let track = tracks.first,
                      let mix = processing.processor.makeAudioMix(for: track) else {
                    throw PlaybackPreparationError.invalidStream
                }
                self?.updateEqualizerProcessor(processing.processor)
                item.audioMix = mix
                processing.isPrepared = true
            } catch {
                processing.isUnavailable = true
            }
        }
        processing.preparation = Task { @MainActor [weak self, weak item, weak processing] in
            guard let processing else { return false }
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            while !processing.isPrepared, !processing.isUnavailable,
                  ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 25_000_000) }
                catch { break }
            }
            if !processing.isPrepared {
                processing.isUnavailable = true
                processing.trackLoadingTask?.cancel()
            }
            if let self, self.player.currentItem === item {
                self.refreshEqualizerStatus()
                self.requestPlayerPlayback()
            }
            return processing.isPrepared
        }
        return processing
    }

    private func refreshEqualizerStatus() {
        let text: String
        if equalizer.activeOutput == nil {
            text = "Connect an audio output to preview the equalizer."
        } else if currentTrack == nil || !acceptsLocalPlaybackCommands {
            text = "Play a song on this device to preview the equalizer."
        } else if equalizer.effectiveProfile?.isEnabled != true {
            text = "Equalizer is off for this output."
        } else if equalizerConversionTask != nil || equalizerSwapInProgress {
            text = "Preparing live preview… Playback may briefly rebuffer."
        } else if let item = player.currentItem,
                  let processing = equalizerItems.object(forKey: item) {
            if processing.isUnavailable || processing.processor.hasUnsupportedAudioFormat {
                text = "Equalizer unavailable for this song."
            } else if !processing.isPrepared {
                text = "Preparing live preview…"
            } else if isPlaying {
                text = processing.processor.hasPreparedAudio
                    ? "Adjustments are playing live on this output."
                    : "Preparing live preview…"
            } else {
                text = "Resume the song to hear your adjustments."
            }
        } else {
            text = "Equalizer unavailable for this song."
        }
        if equalizerStatusText != text { equalizerStatusText = text }
    }

    private func reconcileEqualizerPlayback() {
        refreshEqualizerStatus()
        guard equalizer.effectiveProfile?.isEnabled == true,
              acceptsLocalPlaybackCommands, wantsPlayback, !equalizerSwapInProgress,
              equalizerConversionTask == nil,
              activePlaybackDiagnostics?.delivery == .hls,
              let item = player.currentItem, item.status == .readyToPlay,
              let track = currentTrack,
              let outputID = equalizer.activeOutput?.id else { return }
        let attempt = "\(playbackRequestID)|\(ObjectIdentifier(item))|\(outputID)|\(playbackCacheGeneration)"
        guard attempt != equalizerConversionAttempt else { return }
        equalizerConversionAttempt = attempt
        let conversionID = UUID()
        equalizerConversionID = conversionID
        let requestID = playbackRequestID
        let generation = playbackCacheGeneration
        equalizerConversionTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            var candidate: PlayerItemBundle?
            do {
                let prepared = try await self.resolvePlayback(
                    for: track, traceID: nil, requiredDelivery: .progressive
                )
                try Task.checkCancellation()
                let bundle = self.makePlayerItemBundle(
                    prepared, for: track, reportsResourceLoaderFailures: false
                )
                candidate = bundle
                let processing = self.prepareEqualizer(for: bundle.item)
                guard await processing.preparation?.value == true else {
                    throw PlaybackPreparationError.invalidStream
                }
                try Task.checkCancellation()
                guard self.equalizerConversionID == conversionID,
                      self.playbackRequestID == requestID,
                      self.playbackCacheGeneration == generation,
                      self.player.currentItem === item,
                      self.equalizer.activeOutput?.id == outputID,
                      self.equalizer.effectiveProfile?.isEnabled == true,
                      self.acceptsLocalPlaybackCommands else {
                    throw CancellationError()
                }
                await self.commitEqualizerReplacement(
                    bundle, prepared: prepared, original: item, id: conversionID
                )
            } catch {
                if self.player.currentItem !== candidate?.item {
                    candidate?.resourceLoader?.invalidate()
                }
            }
            guard self.equalizerConversionID == conversionID else { return }
            self.equalizerConversionID = nil
            self.equalizerConversionTask = nil
            self.refreshEqualizerStatus()
        }
        refreshEqualizerStatus()
    }

    private func commitEqualizerReplacement(
        _ bundle: PlayerItemBundle,
        prepared: PreparedPlayback,
        original: AVPlayerItem,
        id: UUID
    ) async {
        // Capture at commit, after networking: the user may have listened for
        // several seconds while the compatible stream was being prepared.
        creditPlaybackThroughCurrentTimeIfNeeded()
        let position = currentPlaybackElapsed()
        let replacement = EqualizerItemReplacement(
            id: id, originalItem: original, candidate: bundle,
            originalResourceLoader: activeResourceLoader,
            originalCachedMediaFile: activeCachedMediaFile,
            originalDiagnostics: activePlaybackDiagnostics,
            position: position
        )
        equalizerReplacement = replacement
        equalizerReplacementTimeout?.cancel()
        equalizerReplacementTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) }
            catch { return }
            guard let self, self.equalizerReplacement?.id == id else { return }
            self.cancelEqualizerConversion(resetAttempt: false)
        }
        listeningSeekRequestID = UUID()
        listeningSession.beginSeek()
        player.pause()
        isLoading = wantsPlayback
        discardPreparedSuccessor()
        itemObservers.removeAll()
        player.replaceCurrentItem(with: bundle.item)
        observe(bundle.item)
        let finished = await seekPlayerExactly(to: position)
        guard equalizerReplacement?.id == id,
              player.currentItem === bundle.item else { return }
        guard finished, bundle.item.status != .failed else {
            cancelEqualizerConversion(resetAttempt: false)
            return
        }
        activeResourceLoader = bundle.resourceLoader
        activeCachedMediaFile = bundle.cachedMediaFile
        activePlaybackDiagnostics = bundle.diagnostics
        activeLoudnessDb = prepared.source.loudnessDb
        audioQualityLabel = prepared.source.audioQualityLabel
        resolvedPlaybackDuration = prepared.source.duration
        player.automaticallyWaitsToMinimizeStalling = false
        applyEffectiveVolume()
        listeningSession.endSeek(at: player.currentTime().seconds)
        equalizerReplacement = nil
        equalizerReplacementTimeout?.cancel()
        equalizerReplacementTimeout = nil
        replacement.originalResourceLoader?.invalidate()
        samplePlaybackProgress(at: player.currentTime(), publishesUI: true)
        playbackPositionDiscontinuityRevision &+= 1
        reconcilePreparedSuccessor()
        requestPlayerPlayback()
        isLoading = wantsPlayback && player.timeControlStatus != .playing
        updateNowPlaying()
    }

    /// Restore synchronously before a newer command sees the player. The seek
    /// completion gates resume and cannot restore over another track/handoff.
    private func cancelEqualizerConversion(resetAttempt: Bool = true) {
        if resetAttempt, equalizerConversionTask != nil {
            equalizerConversionAttempt = nil
        }
        equalizerConversionTask?.cancel()
        equalizerConversionTask = nil
        equalizerConversionID = nil
        guard let replacement = equalizerReplacement else { return }
        equalizerReplacementTimeout?.cancel()
        equalizerReplacementTimeout = nil
        equalizerReplacement = nil
        guard player.currentItem === replacement.candidate.item else {
            replacement.candidate.resourceLoader?.invalidate()
            return
        }
        equalizerRollbackID = replacement.id
        equalizerRollbackPosition = replacement.position
        let rollbackSeekID = UUID()
        listeningSeekRequestID = rollbackSeekID
        equalizerReplacementTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) }
            catch { return }
            self?.failEqualizerRollback(id: replacement.id)
        }
        player.pause()
        itemObservers.removeAll()
        player.replaceCurrentItem(with: replacement.originalItem)
        activeResourceLoader = replacement.originalResourceLoader
        activeCachedMediaFile = replacement.originalCachedMediaFile
        activePlaybackDiagnostics = replacement.originalDiagnostics
        replacement.candidate.resourceLoader?.invalidate()
        observe(replacement.originalItem)
        player.seek(
            to: CMTime(seconds: replacement.position, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.equalizerRollbackID == replacement.id,
                      self.listeningSeekRequestID == rollbackSeekID else { return }
                guard finished else {
                    self.failEqualizerRollback(id: replacement.id)
                    return
                }
                self.equalizerRollbackID = nil
                self.equalizerRollbackPosition = nil
                self.equalizerReplacementTimeout?.cancel()
                self.equalizerReplacementTimeout = nil
                guard self.player.currentItem === replacement.originalItem else { return }
                self.listeningSession.endSeek(at: self.player.currentTime().seconds)
                self.samplePlaybackProgress(at: self.player.currentTime(), publishesUI: true)
                self.reconcilePreparedSuccessor()
                self.requestPlayerPlayback()
                self.isLoading = self.wantsPlayback && self.player.timeControlStatus != .playing
                self.updateNowPlaying()
            }
        }
    }

    private func handleEqualizerReplacementFailure() {
        if let rollbackID = equalizerRollbackID {
            failEqualizerRollback(id: rollbackID)
        } else {
            cancelEqualizerConversion(resetAttempt: false)
        }
    }

    private func failEqualizerRollback(id: UUID) {
        guard equalizerRollbackID == id else { return }
        equalizerRollbackID = nil
        equalizerRollbackPosition = nil
        equalizerReplacementTimeout?.cancel()
        equalizerReplacementTimeout = nil
        listeningSession.rebaseline()
        wantsPlayback = false
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        isLoading = false
        isPlaying = false
        errorMessage = "Unable to restore the song’s position after equalizer preview. Tap Play to retry."
        refreshEqualizerStatus()
        updateNowPlaying()
    }
}
