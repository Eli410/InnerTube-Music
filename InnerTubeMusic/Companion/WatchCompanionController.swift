import Combine
import Foundation
import OSLog
import UIKit
import WatchConnectivity

/// The Apple Watch is a remote control, never a second music client. This
/// controller is the only place where Watch Connectivity commands cross into
/// phone-owned search, recommendation, and playback services.
@MainActor
final class WatchCompanionController: NSObject {
    private static let processGenerationDefaultsKey =
        "com.eli.innertubemusic.watch.phone-process-generation"
    private static let companionSearchDeadlineNanoseconds: UInt64 = 20_000_000_000
    private static let playbackStartupGracePeriodNanoseconds: UInt64 = 25_000_000_000
    private static let playbackStartupPollIntervalNanoseconds: UInt64 = 250_000_000
    private static let maximumRememberedCommandCount = 50
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "Watch Companion"
    )

    private let player: PlayerStore
    private let youtube: YouTubeService
    private let library: LibraryStore
    private let listeningHistory: ListeningHistoryStore
    private let searchHistory: SearchHistoryStore
    private let homeRecommendations: HomeRecommendationsStore
    private let session: WCSession?
    private let phoneProcessID = UUID()
    private let phoneProcessGeneration = WatchCompanionController.nextProcessGeneration()

    private var observers = Set<AnyCancellable>()
    private var sequence: UInt64 = 0
    private var stateSendTask: Task<Void, Never>?
    private var latestPlaybackIntentCommandID: UUID?
    private var processedResponses: [UUID: WatchCompanionResponse] = [:]
    private var processedCommandOrder: [UUID] = []
    private var processingCommandIDs = Set<UUID>()
    private var playbackBackgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]
    private var playbackMonitors: [UUID: Task<Void, Never>] = [:]
    private var playbackSearchTasks: [UUID: Task<MusicSearchResults, Error>] = [:]
    private var activePlaybackSearchTasks: [UUID: Task<MusicSearchResults, Error>] = [:]
    private var playbackRequests: [UUID: (trackID: String, revision: UInt64)] = [:]
    private var homeRefreshTask: Task<Void, Never>?
    private var homeRefreshTimeoutTask: Task<Void, Never>?
    private var homeRefreshBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(
        player: PlayerStore,
        youtube: YouTubeService,
        library: LibraryStore,
        listeningHistory: ListeningHistoryStore,
        searchHistory: SearchHistoryStore,
        homeRecommendations: HomeRecommendationsStore
    ) {
        self.player = player
        self.youtube = youtube
        self.library = library
        self.listeningHistory = listeningHistory
        self.searchHistory = searchHistory
        self.homeRecommendations = homeRecommendations
        session = WCSession.isSupported() ? .default : nil
        super.init()

        observePhoneState()
    }

    func activate() {
        guard let session else { return }
        if session.delegate !== self {
            session.delegate = self
        }
        if session.activationState != .activated {
            session.activate()
        }
    }

    private func observePhoneState() {
        Publishers.CombineLatest4(
            player.$currentTrack,
            player.$isPlaying,
            player.$isLoading,
            player.$errorMessage
        )
        .sink { [weak self] _, _, _, _ in
            self?.scheduleStateSend()
        }
        .store(in: &observers)

        Publishers.CombineLatest(
            player.$displayedQueueTracks,
            player.$automixTrackIDs
        )
        .sink { [weak self] _, _ in
            self?.scheduleStateSend()
        }
        .store(in: &observers)

        player.$playbackPositionDiscontinuityRevision
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleStateSend() }
            .store(in: &observers)

        player.$companionCommandAvailabilityRevision
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleStateSend() }
            .store(in: &observers)

        player.$companionArtworkData
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleStateSend() }
            .store(in: &observers)

        library.$favorites
            .sink { [weak self] _ in self?.scheduleStateSend() }
            .store(in: &observers)

        listeningHistory.$records
            .sink { [weak self] _ in self?.scheduleStateSend() }
            .store(in: &observers)

        Publishers.CombineLatest(
            homeRecommendations.$automixTracks,
            homeRecommendations.$discoveryTracks
        )
        .sink { [weak self] _, _ in
            self?.scheduleStateSend()
        }
        .store(in: &observers)
    }

    private func scheduleStateSend() {
        guard stateSendTask == nil else { return }
        stateSendTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            stateSendTask = nil
            publishState()
        }
    }

    private func publishState() {
        guard let session,
              session.activationState == .activated,
              session.isPaired,
              session.isWatchAppInstalled else { return }

        let state = makeState()
        do {
            try session.updateApplicationContext(
                WatchCompanionProtocol.message(
                    state,
                    key: WatchCompanionProtocol.stateKey
                )
            )
        } catch {
            Self.logger.error(
                "Unable to update Watch state: \(error.localizedDescription, privacy: .public)"
            )
        }

        guard session.isReachable else { return }
        do {
            let message = try WatchCompanionProtocol.message(
                state,
                key: WatchCompanionProtocol.stateKey
            )
            session.sendMessage(message, replyHandler: nil) { error in
                Self.logger.debug(
                    "Watch state delivery deferred: \(error.localizedDescription, privacy: .public)"
                )
            }
        } catch {
            Self.logger.error(
                "Unable to encode Watch state: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func receive(
        _ message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) async {
        let command: WatchCompanionCommand
        do {
            command = try WatchCompanionProtocol.value(
                WatchCompanionCommand.self,
                from: message,
                key: WatchCompanionProtocol.commandKey
            )
        } catch {
            replyHandler([WatchCompanionProtocol.errorKey: error.localizedDescription])
            return
        }

        if let response = processedResponses[command.id] {
            reply(response, using: replyHandler)
            return
        }
        guard processingCommandIDs.insert(command.id).inserted else {
            reply(
                WatchCompanionResponse(
                    commandID: command.id,
                    accepted: false,
                    message: "That request is already being handled."
                ),
                using: replyHandler
            )
            return
        }

        let response = await handle(command)
        processingCommandIDs.remove(command.id)
        remember(response)
        reply(response, using: replyHandler)
        scheduleStateSend()
    }

    private func reply(
        _ response: WatchCompanionResponse,
        using replyHandler: @escaping ([String: Any]) -> Void
    ) {
        do {
            replyHandler(try WatchCompanionProtocol.message(
                response,
                key: WatchCompanionProtocol.responseKey
            ))
        } catch {
            replyHandler([WatchCompanionProtocol.errorKey: error.localizedDescription])
        }
    }

    private func remember(_ response: WatchCompanionResponse) {
        processedResponses[response.commandID] = response
        processedCommandOrder.append(response.commandID)
        while processedCommandOrder.count > Self.maximumRememberedCommandCount {
            processedResponses.removeValue(forKey: processedCommandOrder.removeFirst())
        }
    }

    private func handle(_ command: WatchCompanionCommand) async -> WatchCompanionResponse {
        guard command.version == WatchCompanionProtocol.version else {
            return rejection(
                command,
                message: WatchCompanionMessageError
                    .unsupportedVersion(command.version)
                    .localizedDescription
            )
        }

        if command.kind != .requestSnapshot {
            latestPlaybackIntentCommandID = command.id
            for task in activePlaybackSearchTasks.values {
                task.cancel()
            }
            for requestID in Array(playbackSearchTasks.keys) {
                finishPlaybackBackgroundTask(requestID)
            }
            guard player.canAcceptCompanionPlaybackCommands else {
                return rejection(
                    command,
                    message: "Playback is moving between devices. Try again in a moment."
                )
            }
        }

        switch command.kind {
        case .requestSnapshot:
            refreshHomeRecommendationsIfNeeded()
            return acceptance(command)

        case .setPlaying:
            guard let shouldPlay = command.isPlaying,
                  player.currentTrack != nil else {
                return rejection(command, message: "Nothing is ready to play on iPhone.")
            }
            let backgroundRequestID = shouldPlay
                ? beginPlaybackBackgroundTask()
                : nil
            guard !shouldPlay || hasPlaybackExecutionBudget(backgroundRequestID) else {
                return rejection(
                    command,
                    message: "Open InnerTube Music on iPhone and try again."
                )
            }
            player.setPlaybackActive(shouldPlay)
            if shouldPlay, let trackID = player.currentTrack?.id {
                monitorPlaybackBackgroundTask(
                    backgroundRequestID,
                    trackID: trackID
                )
            } else if let backgroundRequestID {
                finishPlaybackBackgroundTask(backgroundRequestID)
            }
            return acceptance(command)

        case .seek:
            guard let position = command.position, position.isFinite,
                  player.currentTrack != nil else {
                return rejection(command, message: "That playback position is unavailable.")
            }
            let startingPositionRevision = player.playbackPositionDiscontinuityRevision
            let backgroundRequestID = beginPlaybackBackgroundTask()
            guard hasPlaybackExecutionBudget(backgroundRequestID) else {
                return rejection(
                    command,
                    message: "Open InnerTube Music on iPhone and try again."
                )
            }
            player.seek(to: position)
            monitorPlaybackPositionChange(
                backgroundRequestID,
                startingPositionRevision: startingPositionRevision
            )
            return acceptance(command)

        case .next:
            guard player.currentTrack != nil else {
                return rejection(command, message: "Nothing is playing on iPhone.")
            }
            let startingTrackID = player.currentTrack?.id
            let backgroundRequestID = beginPlaybackBackgroundTask()
            guard hasPlaybackExecutionBudget(backgroundRequestID) else {
                return rejection(
                    command,
                    message: "Open InnerTube Music on iPhone and try again."
                )
            }
            player.next()
            monitorPlaybackTransition(
                backgroundRequestID,
                startingTrackID: startingTrackID
            )
            return acceptance(command)

        case .previous:
            guard player.currentTrack != nil else {
                return rejection(command, message: "Nothing is playing on iPhone.")
            }
            let startingTrackID = player.currentTrack?.id
            let startingPositionRevision = player.playbackPositionDiscontinuityRevision
            let restartsCurrentTrack = player.companionPlaybackSnapshot().elapsed > 4
            let backgroundRequestID = beginPlaybackBackgroundTask()
            guard hasPlaybackExecutionBudget(backgroundRequestID) else {
                return rejection(
                    command,
                    message: "Open InnerTube Music on iPhone and try again."
                )
            }
            player.previous()
            monitorPlaybackTransition(
                backgroundRequestID,
                startingTrackID: startingTrackID,
                restartingPositionFromRevision: restartsCurrentTrack
                    ? startingPositionRevision
                    : nil
            )
            return acceptance(command)

        case .playMix:
            guard let kind = command.mixKind,
                  let first = tracks(for: kind).first else {
                return rejection(command, message: "That mix is not available on iPhone yet.")
            }
            let tracks = tracks(for: kind)
            guard startPlayback(first, in: tracks, kind: kind) else {
                return rejection(
                    command,
                    message: "Open InnerTube Music on iPhone and try again."
                )
            }
            return acceptance(command, message: "Playing \(kind.title).")

        case .playMixTrack:
            guard let kind = command.mixKind,
                  let trackID = command.trackID else {
                return rejection(command, message: "That song is no longer available.")
            }
            let tracks = tracks(for: kind)
            guard let track = tracks.first(where: { $0.id == trackID }) else {
                return rejection(command, message: "That song is no longer in this mix.")
            }
            guard startPlayback(
                track,
                in: tracks,
                kind: kind,
                intentionalTrackID: track.id
            ) else {
                return rejection(
                    command,
                    message: "Open InnerTube Music on iPhone and try again."
                )
            }
            return acceptance(command, message: "Playing \(track.title).")

        case .searchAndPlay:
            guard let rawQuery = command.query,
                  let query = WatchCompanionProtocol.normalizedSearchQuery(rawQuery) else {
                return rejection(command, message: "Tell me which song or artist to find.")
            }
            let playbackIntentRevision = player.reservePlaybackIntent(
                disarmingPendingStartup: true
            )
            return await searchAndPlay(
                query,
                for: command,
                playbackIntentRevision: playbackIntentRevision
            )
        }
    }

    private func searchAndPlay(
        _ query: String,
        for command: WatchCompanionCommand,
        playbackIntentRevision: UInt64
    ) async -> WatchCompanionResponse {
        let backgroundRequestID = beginPlaybackBackgroundTask()
        guard hasPlaybackExecutionBudget(backgroundRequestID) else {
            return rejection(
                command,
                message: "Open InnerTube Music on iPhone and try again."
            )
        }
        searchHistory.record(query)
        let searchClock = ContinuousClock()
        let searchDeadline = searchClock.now.advanced(
            by: .nanoseconds(Int64(Self.companionSearchDeadlineNanoseconds))
        )

        let searchTask = Task { @MainActor [youtube] in
            try await youtube.search(query)
        }
        activePlaybackSearchTasks[command.id] = searchTask
        if let backgroundRequestID {
            playbackSearchTasks[backgroundRequestID] = searchTask
        }
        let timeoutTask = Task { @MainActor in
            do {
                try await Task.sleep(
                    nanoseconds: Self.companionSearchDeadlineNanoseconds
                )
            } catch {
                return
            }
            searchTask.cancel()
        }
        defer {
            timeoutTask.cancel()
            activePlaybackSearchTasks.removeValue(forKey: command.id)
            if let backgroundRequestID {
                playbackSearchTasks.removeValue(forKey: backgroundRequestID)
            }
        }

        do {
            let results = try await withTaskCancellationHandler {
                try await searchTask.value
            } onCancel: {
                searchTask.cancel()
            }
            try Task.checkCancellation()
            guard searchClock.now < searchDeadline else {
                if let backgroundRequestID {
                    finishPlaybackBackgroundTask(backgroundRequestID)
                }
                return rejection(command, message: "The search took too long. Try again.")
            }
            guard latestPlaybackIntentCommandID == command.id else {
                if let backgroundRequestID {
                    finishPlaybackBackgroundTask(backgroundRequestID)
                }
                return rejection(
                    command,
                    message: "A newer playback request replaced that search."
                )
            }
            guard player.isPlaybackIntentCurrent(playbackIntentRevision) else {
                if let backgroundRequestID {
                    finishPlaybackBackgroundTask(backgroundRequestID)
                }
                return rejection(
                    command,
                    message: "A newer playback request replaced that search."
                )
            }
            guard backgroundRequestID.map({ playbackBackgroundTasks[$0] != nil }) ?? true else {
                return rejection(command, message: "The search took too long. Try again.")
            }
            guard player.canAcceptCompanionPlaybackCommands else {
                if let backgroundRequestID {
                    finishPlaybackBackgroundTask(backgroundRequestID)
                }
                return rejection(
                    command,
                    message: "Playback is moving between devices. Try again in a moment."
                )
            }
            guard let track = results.tracks.first else {
                if let backgroundRequestID {
                    finishPlaybackBackgroundTask(backgroundRequestID)
                }
                return rejection(command, message: "No songs matched that search.")
            }

            player.play(track)
            monitorPlaybackBackgroundTask(backgroundRequestID, trackID: track.id)
            return acceptance(
                command,
                message: "Playing \(track.title) by \(track.artist)."
            )
        } catch {
            if let backgroundRequestID {
                finishPlaybackBackgroundTask(backgroundRequestID)
            }
            if latestPlaybackIntentCommandID != command.id {
                return rejection(
                    command,
                    message: "A newer playback request replaced that search."
                )
            }
            if !player.isPlaybackIntentCurrent(playbackIntentRevision) {
                return rejection(
                    command,
                    message: "A newer playback request replaced that search."
                )
            }
            if error is CancellationError || searchClock.now >= searchDeadline {
                return rejection(command, message: "The search took too long. Try again.")
            }
            AppErrorReporter.record(
                error,
                source: "Watch.search",
                message: "Apple Watch search failed",
                details: "Query length: \(query.count)"
            )
            return rejection(
                command,
                message: "Search is unavailable on iPhone right now."
            )
        }
    }

    private func startPlayback(
        _ track: Track,
        in tracks: [Track],
        kind: WatchCompanionMixKind,
        intentionalTrackID: String? = nil
    ) -> Bool {
        let backgroundRequestID = beginPlaybackBackgroundTask()
        guard hasPlaybackExecutionBudget(backgroundRequestID) else { return false }
        player.play(
            track,
            in: tracks,
            preferenceContext: Self.preferenceContext(for: kind),
            intentionalTrackID: intentionalTrackID
        )
        monitorPlaybackBackgroundTask(backgroundRequestID, trackID: track.id)
        return true
    }

    nonisolated static func preferenceContext(
        for kind: WatchCompanionMixKind
    ) -> PlaybackPreferenceContext {
        switch kind {
        case .favorites: .intentional
        case .rotation: .rotation
        case .familiar, .recent, .discovery: .homeGenerated
        }
    }

    private func hasPlaybackExecutionBudget(_ requestID: UUID?) -> Bool {
        requestID != nil || UIApplication.shared.applicationState == .active
    }

    private func acceptance(
        _ command: WatchCompanionCommand,
        message: String? = nil
    ) -> WatchCompanionResponse {
        WatchCompanionResponse(
            commandID: command.id,
            accepted: true,
            message: message,
            state: makeState()
        )
    }

    private func rejection(
        _ command: WatchCompanionCommand,
        message: String
    ) -> WatchCompanionResponse {
        WatchCompanionResponse(
            commandID: command.id,
            accepted: false,
            message: message,
            state: makeState()
        )
    }

    private func makeState() -> WatchCompanionState {
        sequence &+= 1
        let snapshot = player.companionPlaybackSnapshot()
        let status: WatchCompanionPlaybackStatus
        if player.currentTrack == nil {
            status = .idle
        } else if player.errorMessage != nil {
            status = .failed
        } else if player.isLoading {
            status = .loading
        } else if player.isPlaying {
            status = .playing
        } else {
            status = .paused
        }

        return WatchCompanionState(
            version: WatchCompanionProtocol.version,
            phoneProcessID: phoneProcessID,
            phoneProcessGeneration: phoneProcessGeneration,
            sequence: sequence,
            canControlPlayback: player.canAcceptCompanionPlaybackCommands,
            track: player.currentTrack.map(companionTrack),
            artworkData: player.companionArtworkData,
            playback: WatchCompanionPlayback(
                trackID: player.currentTrack?.id,
                status: status,
                elapsed: snapshot.elapsed,
                duration: snapshot.duration,
                sampledAt: Date()
            ),
            mixes: makeMixes(),
            errorMessage: player.errorMessage
        )
    }

    private func makeMixes() -> [WatchCompanionMix] {
        let allTracks: [WatchCompanionMixKind: [Track]] = [
            .favorites: tracks(for: .favorites),
            .familiar: tracks(for: .familiar),
            .rotation: tracks(for: .rotation),
            .recent: tracks(for: .recent),
            .discovery: tracks(for: .discovery)
        ]
        let kinds = WatchCompanionHomePlan.orderedKinds(
            rotationCount: allTracks[.rotation, default: []].count,
            recentCount: allTracks[.recent, default: []].count,
            favoriteCount: allTracks[.favorites, default: []].count,
            familiarCount: allTracks[.familiar, default: []].count,
            discoveryCount: allTracks[.discovery, default: []].count
        )
        return kinds.map { kind in
            let tracks = allTracks[kind, default: []]
            return WatchCompanionMix(
                kind: kind,
                tracks: tracks.prefix(WatchCompanionProtocol.maximumTracksPerMix)
                    .map(companionTrack),
                totalTrackCount: tracks.count
            )
        }
    }

    private func tracks(for kind: WatchCompanionMixKind) -> [Track] {
        switch kind {
        case .favorites:
            library.favorites
        case .familiar:
            homeRecommendations.automixTracks
        case .rotation:
            listeningHistory.rotationRecords(limit: 20).map(\.track)
        case .recent:
            listeningHistory.recentRecords(limit: 12).map(\.track)
        case .discovery:
            homeRecommendations.discoveryTracks
        }
    }

    private func companionTrack(_ track: Track) -> WatchCompanionTrack {
        WatchCompanionTrack(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.albumName,
            duration: track.duration
        )
    }

    private static func nextProcessGeneration(
        defaults: UserDefaults = .standard
    ) -> UInt64 {
        let previous = (defaults.object(forKey: processGenerationDefaultsKey) as? NSNumber)?
            .uint64Value ?? 0
        let next = previous == .max ? previous : previous + 1
        defaults.set(NSNumber(value: next), forKey: processGenerationDefaultsKey)
        return next
    }

    private func refreshHomeRecommendationsIfNeeded() {
        guard homeRefreshTask == nil, !homeRecommendations.isRefreshing else { return }

        homeRefreshBackgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "Apple Watch Home Refresh"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishHomeRefresh(cancelOperation: true)
            }
        }
        guard homeRefreshBackgroundTask != .invalid ||
                UIApplication.shared.applicationState == .active else { return }
        homeRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await homeRecommendations.refresh(
                historyRecords: listeningHistory.records,
                favorites: library.favorites
            )
            guard !Task.isCancelled else { return }
            finishHomeRefresh(cancelOperation: false)
            scheduleStateSend()
        }
        homeRefreshTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: Self.companionSearchDeadlineNanoseconds
                )
            } catch {
                return
            }
            self?.finishHomeRefresh(cancelOperation: true)
        }
    }

    private func finishHomeRefresh(cancelOperation: Bool) {
        let operation = homeRefreshTask
        homeRefreshTask = nil
        if cancelOperation {
            operation?.cancel()
        }
        homeRefreshTimeoutTask?.cancel()
        homeRefreshTimeoutTask = nil
        if homeRefreshBackgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(homeRefreshBackgroundTask)
            homeRefreshBackgroundTask = .invalid
        }
    }

    private func beginPlaybackBackgroundTask() -> UUID? {
        let requestID = UUID()
        let identifier = UIApplication.shared.beginBackgroundTask(
            withName: "Apple Watch Playback"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.expirePlaybackBackgroundTask(requestID)
            }
        }
        guard identifier != .invalid else { return nil }
        playbackBackgroundTasks[requestID] = identifier
        return requestID
    }

    private func monitorPlaybackBackgroundTask(
        _ requestID: UUID?,
        trackID: String
    ) {
        guard let requestID, playbackBackgroundTasks[requestID] != nil else { return }
        let expectedRevision = player.playbackIntentRevision
        playbackRequests[requestID] = (trackID, expectedRevision)
        playbackMonitors.removeValue(forKey: requestID)?.cancel()
        playbackMonitors[requestID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(
                by: .nanoseconds(Int64(Self.playbackStartupGracePeriodNanoseconds))
            )

            var expired = true
            while !Task.isCancelled, clock.now < deadline {
                guard player.isPlaybackIntentCurrent(expectedRevision) else {
                    expired = false
                    break
                }
                guard player.currentTrack?.id == trackID else {
                    expired = false
                    break
                }
                if player.isPlaying || (!player.isLoading && player.errorMessage != nil) {
                    expired = false
                    break
                }
                do {
                    try await Task.sleep(
                        nanoseconds: Self.playbackStartupPollIntervalNanoseconds
                    )
                } catch {
                    expired = false
                    break
                }
            }
            if expired, !Task.isCancelled {
                expirePlaybackBackgroundTask(requestID)
            } else {
                finishPlaybackBackgroundTask(requestID)
            }
        }
    }

    /// Queue navigation can pause on the old item while PlayerStore fetches an
    /// Automix successor. Keep the phone alive through both that boundary and
    /// the new item's stream startup.
    private func monitorPlaybackTransition(
        _ requestID: UUID?,
        startingTrackID: String?,
        restartingPositionFromRevision startingPositionRevision: UInt64? = nil
    ) {
        guard let requestID, playbackBackgroundTasks[requestID] != nil else { return }
        let expectedRevision = player.playbackIntentRevision
        if let startingTrackID {
            playbackRequests[requestID] = (
                startingTrackID,
                expectedRevision
            )
        }
        playbackMonitors.removeValue(forKey: requestID)?.cancel()
        playbackMonitors[requestID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(
                by: .nanoseconds(Int64(Self.playbackStartupGracePeriodNanoseconds))
            )

            var expired = true
            while !Task.isCancelled, clock.now < deadline {
                guard player.isPlaybackIntentCurrent(expectedRevision) else {
                    expired = false
                    break
                }
                let didChangeTrack = player.currentTrack?.id != startingTrackID
                if didChangeTrack {
                    if let trackID = player.currentTrack?.id {
                        playbackRequests[requestID] = (
                            trackID,
                            expectedRevision
                        )
                    }
                    if player.isPlaying || (!player.isLoading && player.errorMessage != nil) {
                        expired = false
                        break
                    }
                } else if let startingPositionRevision {
                    if player.playbackPositionDiscontinuityRevision != startingPositionRevision {
                        expired = false
                        break
                    }
                } else if !player.isLoading && !player.isLoadingAutomix {
                    expired = false
                    break
                }

                do {
                    try await Task.sleep(
                        nanoseconds: Self.playbackStartupPollIntervalNanoseconds
                    )
                } catch {
                    expired = false
                    break
                }
            }
            if expired, !Task.isCancelled {
                expirePlaybackBackgroundTask(requestID)
            } else {
                finishPlaybackBackgroundTask(requestID)
            }
        }
    }

    private func monitorPlaybackPositionChange(
        _ requestID: UUID?,
        startingPositionRevision: UInt64
    ) {
        guard let requestID, playbackBackgroundTasks[requestID] != nil else { return }
        let expectedIntentRevision = player.playbackIntentRevision
        playbackMonitors.removeValue(forKey: requestID)?.cancel()
        playbackMonitors[requestID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(
                by: .nanoseconds(Int64(Self.playbackStartupGracePeriodNanoseconds))
            )

            var expired = true
            while !Task.isCancelled, clock.now < deadline {
                guard player.isPlaybackIntentCurrent(expectedIntentRevision) else {
                    expired = false
                    break
                }
                if player.playbackPositionDiscontinuityRevision != startingPositionRevision {
                    expired = false
                    break
                }
                do {
                    try await Task.sleep(
                        nanoseconds: Self.playbackStartupPollIntervalNanoseconds
                    )
                } catch {
                    expired = false
                    break
                }
            }
            if expired, !Task.isCancelled {
                expirePlaybackBackgroundTask(requestID)
            } else {
                finishPlaybackBackgroundTask(requestID)
            }
        }
    }

    private func expirePlaybackBackgroundTask(_ requestID: UUID) {
        if let request = playbackRequests[requestID] {
            player.cancelPendingCompanionPlayback(
                trackID: request.trackID,
                playbackIntentRevision: request.revision
            )
        }
        finishPlaybackBackgroundTask(requestID)
    }

    private func finishPlaybackBackgroundTask(_ requestID: UUID) {
        playbackSearchTasks.removeValue(forKey: requestID)?.cancel()
        playbackMonitors.removeValue(forKey: requestID)?.cancel()
        playbackRequests.removeValue(forKey: requestID)
        guard let identifier = playbackBackgroundTasks.removeValue(forKey: requestID) else {
            return
        }
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

extension WatchCompanionController: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                Self.logger.error(
                    "Watch Connectivity activation failed: \(error.localizedDescription, privacy: .public)"
                )
            } else if activationState == .activated {
                if session.isPaired, session.isWatchAppInstalled {
                    refreshHomeRecommendationsIfNeeded()
                }
                publishState()
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.scheduleStateSend()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor [weak self] in
            self?.publishState()
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        Task { @MainActor [weak self] in
            guard let self else {
                replyHandler([
                    WatchCompanionProtocol.errorKey: "The iPhone app is unavailable."
                ])
                return
            }
            await receive(message, replyHandler: replyHandler)
        }
    }
}
