import Intents
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == PlaybackHLSCache.sessionIdentifier else {
            completionHandler()
            return
        }
        PlaybackHLSCache.shared.handleBackgroundEvents(completion: completionHandler)
    }

    private static let mediaSearchDeadlineNanoseconds: UInt64 = 20_000_000_000
    private static let playbackStartupGracePeriodNanoseconds: UInt64 = 25_000_000_000
    private static let playbackStartupPollIntervalNanoseconds: UInt64 = 250_000_000
    private static let handoffRemoteNotificationWaitTimeout: TimeInterval = 24
    private static let handoffRemoteNotificationHardTimeout: TimeInterval = 25

    private var intentPlaybackBackgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]
    private var intentPlaybackMonitors: [UUID: Task<Void, Never>] = [:]
    private var intentSearchTasks: [UUID: Task<Void, Never>] = [:]
    private var intentPlaybackRequests: [
        UUID: (trackID: String, revision: UInt64)
    ] = [:]
    private var handoffRemoteNotificationBackgroundTasks: [
        UUID: UIBackgroundTaskIdentifier
    ] = [:]
    private var handoffRemoteNotificationWaiters: [UUID: Task<Void, Never>] = [:]
    private var handoffRemoteNotificationTimeouts: [UUID: Task<Void, Never>] = [:]
    private var handoffRemoteNotificationCompletions: [
        UUID: (UIBackgroundFetchResult) -> Void
    ] = [:]

    private final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
        private weak var appDelegate: AppDelegate?
        private weak var application: UIApplication?
        private var resolvedTrack: Track?
        private var resolvedPlaybackIntentRevision: UInt64?

        init(appDelegate: AppDelegate, application: UIApplication) {
            self.appDelegate = appDelegate
            self.application = application
        }

        func resolveMediaItems(
            for intent: INPlayMediaIntent,
            with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void
        ) {
            Task { @MainActor [weak self] in
                guard let self else {
                    completion([.unsupported(forReason: .serviceUnavailable)])
                    return
                }

                if intent.resumePlayback == true,
                   AppServices.shared.player.currentTrack != nil {
                    resolvedTrack = nil
                    resolvedPlaybackIntentRevision = nil
                    completion([.notRequired()])
                    return
                }

                guard AppServices.shared.player.canAcceptCompanionPlaybackCommands else {
                    resolvedTrack = nil
                    resolvedPlaybackIntentRevision = nil
                    completion([.unsupported(forReason: .serviceUnavailable)])
                    return
                }

                let query = MediaIntentQuery.searchText(from: intent) ?? "music"
                let playbackIntentRevision = AppServices.shared.player.reservePlaybackIntent(
                    disarmingPendingStartup: true
                )
                do {
                    let results = try await AppDelegate.searchWithMediaDeadline(
                        query,
                        youtube: AppServices.shared.youtube
                    )
                    try Task.checkCancellation()
                    guard AppServices.shared.player.isPlaybackIntentCurrent(
                        playbackIntentRevision
                    ), let track = results.tracks.first else {
                        AppErrorReporter.record(
                            message: "Media intent resolution found no playable tracks",
                            source: "AppDelegate.mediaIntentResolution",
                            details: "Query length: \(query.count)"
                        )
                        resolvedTrack = nil
                        resolvedPlaybackIntentRevision = nil
                        completion([.unsupported()])
                        return
                    }

                    resolvedTrack = track
                    resolvedPlaybackIntentRevision = playbackIntentRevision
                    completion([.success(with: MediaIntentQuery.mediaItem(for: track))])
                } catch {
                    AppErrorReporter.record(
                        error,
                        source: "AppDelegate.mediaIntentResolution",
                        message: "Unable to resolve play media intent",
                        details: "Query length: \(query.count)"
                    )
                    resolvedTrack = nil
                    resolvedPlaybackIntentRevision = nil
                    completion([.unsupported(forReason: .serviceUnavailable)])
                }
            }
        }

        func handle(
            intent: INPlayMediaIntent,
            completion: @escaping (INPlayMediaIntentResponse) -> Void
        ) {
            Task { @MainActor [weak self] in
                guard let self,
                      let appDelegate,
                      let application else {
                    completion(
                        INPlayMediaIntentResponse(code: .failure, userActivity: nil)
                    )
                    return
                }
                appDelegate.handlePlayMediaIntent(
                    intent,
                    resolvedTrack: resolvedTrack,
                    playbackIntentRevision: resolvedPlaybackIntentRevision,
                    application: application,
                    completion: completion
                )
            }
        }

        func confirm(
            intent: INPlayMediaIntent,
            completion: @escaping (INPlayMediaIntentResponse) -> Void
        ) {
            Task { @MainActor in
                let nowPlayingInfo = self.resolvedTrack.map(
                    MediaIntentQuery.nowPlayingInfo(for:)
                ) ?? MediaIntentQuery.nowPlayingInfo(from: intent)
                completion(
                    AppDelegate.playMediaIntentResponse(
                        code: .ready,
                        nowPlayingInfo: nowPlayingInfo
                    )
                )
            }
        }
    }

    private static func playMediaIntentResponse(
        code: INPlayMediaIntentResponseCode,
        nowPlayingInfo: [String: Any]?
    ) -> INPlayMediaIntentResponse {
        let response = INPlayMediaIntentResponse(code: code, userActivity: nil)
        response.nowPlayingInfo = nowPlayingInfo
        return response
    }

    private static func searchWithMediaDeadline(
        _ query: String,
        youtube: YouTubeService
    ) async throws -> MusicSearchResults {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(
            by: .nanoseconds(Int64(mediaSearchDeadlineNanoseconds))
        )
        let searchTask = Task { @MainActor in
            try await youtube.search(query)
        }
        let timeoutTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: mediaSearchDeadlineNanoseconds)
            } catch {
                return
            }
            searchTask.cancel()
        }
        defer { timeoutTask.cancel() }
        let results = try await withTaskCancellationHandler {
            try await searchTask.value
        } onCancel: {
            searchTask.cancel()
        }
        guard clock.now < deadline else { throw CancellationError() }
        return results
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppServices.shared.watchCompanion.activate()
        application.registerForRemoteNotifications()
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Task {
            await AppServices.shared.playbackHandoff.refresh()
        }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let requestID = UUID()
        handoffRemoteNotificationCompletions[requestID] = completionHandler

        let backgroundTaskIdentifier = application.beginBackgroundTask(
            withName: "Playback Handoff Notification"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishHandoffRemoteNotification(
                    requestID,
                    result: .failed,
                    application: application
                )
            }
        }
        if handoffRemoteNotificationCompletions[requestID] != nil,
           backgroundTaskIdentifier != .invalid {
            handoffRemoteNotificationBackgroundTasks[requestID] = backgroundTaskIdentifier
        } else if backgroundTaskIdentifier != .invalid {
            application.endBackgroundTask(backgroundTaskIdentifier)
        }

        guard handoffRemoteNotificationCompletions[requestID] != nil else { return }
        handoffRemoteNotificationTimeouts[requestID] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(
                        Self.handoffRemoteNotificationHardTimeout * 1_000_000_000
                    )
                )
            } catch {
                return
            }
            self?.finishHandoffRemoteNotification(
                requestID,
                result: .failed,
                application: application
            )
        }
        handoffRemoteNotificationWaiters[requestID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await AppServices.shared.playbackHandoff
                .handleRemoteNotificationAndWaitForOutgoingTransfer(
                    timeout: Self.handoffRemoteNotificationWaitTimeout
                )
            let result: UIBackgroundFetchResult = switch outcome {
            case .newData:
                .newData
            case .noData:
                .noData
            case .failed:
                .failed
            }
            finishHandoffRemoteNotification(
                requestID,
                result: result,
                application: application
            )
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        for requestID in Array(handoffRemoteNotificationCompletions.keys) {
            finishHandoffRemoteNotification(
                requestID,
                result: .failed,
                application: application
            )
        }
        intentSearchTasks.values.forEach { $0.cancel() }
        intentSearchTasks.removeAll()
        intentPlaybackMonitors.values.forEach { $0.cancel() }
        intentPlaybackMonitors.removeAll()
        for taskIdentifier in intentPlaybackBackgroundTasks.values {
            application.endBackgroundTask(taskIdentifier)
        }
        intentPlaybackBackgroundTasks.removeAll()
        AppServices.shared.lyricsWidget.shutdown()
        AppServices.shared.discordPresence.shutdown()
    }

    func application(
        _ application: UIApplication,
        handlerFor intent: INIntent
    ) -> Any? {
        guard intent is INPlayMediaIntent else { return nil }
        return PlayMediaIntentHandler(appDelegate: self, application: application)
    }

    /// Funnels success, timeout, expiration, and termination through one path.
    /// Removing the waiter does not cancel it: an already-started ownership
    /// transaction must be allowed to finish after iOS reclaims background time.
    private func finishHandoffRemoteNotification(
        _ requestID: UUID,
        result: UIBackgroundFetchResult,
        application: UIApplication
    ) {
        guard let completion = handoffRemoteNotificationCompletions.removeValue(
            forKey: requestID
        ) else { return }
        handoffRemoteNotificationWaiters.removeValue(forKey: requestID)
        handoffRemoteNotificationTimeouts.removeValue(forKey: requestID)?.cancel()
        if let backgroundTaskIdentifier = handoffRemoteNotificationBackgroundTasks.removeValue(
            forKey: requestID
        ) {
            application.endBackgroundTask(backgroundTaskIdentifier)
        }
        completion(result)
    }

    func application(
        _ application: UIApplication,
        handle intent: INIntent,
        completionHandler: @escaping (INIntentResponse) -> Void
    ) {
        guard let playIntent = intent as? INPlayMediaIntent else {
            AppErrorReporter.record(
                message: "Unsupported media intent received",
                source: "AppDelegate.mediaIntent",
                details: "Intent type: \(String(describing: type(of: intent)))"
            )
            completionHandler(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
            return
        }

        handlePlayMediaIntent(
            playIntent,
            application: application,
            completion: completionHandler
        )
    }

    private func handlePlayMediaIntent(
        _ playIntent: INPlayMediaIntent,
        resolvedTrack: Track? = nil,
        playbackIntentRevision reservedPlaybackIntentRevision: UInt64? = nil,
        application: UIApplication,
        completion: @escaping (INPlayMediaIntentResponse) -> Void
    ) {
        let services = AppServices.shared
        let playbackIntentRevision = reservedPlaybackIntentRevision
            ?? services.player.reservePlaybackIntent(
                disarmingPendingStartup: playIntent.resumePlayback != true
            )
        guard services.player.isPlaybackIntentCurrent(playbackIntentRevision) else {
            completion(
                Self.playMediaIntentResponse(
                    code: .failure,
                    nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(from: playIntent)
                )
            )
            return
        }
        for requestID in Array(intentSearchTasks.keys) {
            finishIntentPlaybackBackgroundTask(requestID, application: application)
        }

        guard services.player.canAcceptCompanionPlaybackCommands else {
            completion(
                Self.playMediaIntentResponse(
                    code: .failure,
                    nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(from: playIntent)
                )
            )
            return
        }

        if playIntent.resumePlayback == true,
           let currentTrack = services.player.currentTrack {
            if !services.player.isPlaying {
                let backgroundRequestID = beginIntentPlaybackBackgroundTask(
                    application: application
                )
                guard backgroundRequestID != nil || application.applicationState == .active else {
                    completion(
                        Self.playMediaIntentResponse(
                            code: .failure,
                            nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(for: currentTrack)
                        )
                    )
                    return
                }
                if !services.player.isLoading {
                    services.player.setPlaybackActive(true)
                }
                if let backgroundRequestID {
                    monitorIntentPlaybackBackgroundTask(
                        backgroundRequestID,
                        trackID: currentTrack.id,
                        application: application
                    )
                }
            }
            completion(
                Self.playMediaIntentResponse(
                    code: .success,
                    nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(for: currentTrack)
                )
            )
            return
        }

        let requestedQuery = MediaIntentQuery.searchText(from: playIntent)
        let query = requestedQuery ?? "music"
        if let requestedQuery {
            services.searchHistory.record(requestedQuery)
        }

        let backgroundRequestID = beginIntentPlaybackBackgroundTask(
            application: application
        )
        guard backgroundRequestID != nil || application.applicationState == .active else {
            completion(
                Self.playMediaIntentResponse(
                    code: .failure,
                    nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(from: playIntent)
                )
            )
            return
        }

        let operation = Task { @MainActor [weak self] in
            guard let self else {
                completion(Self.playMediaIntentResponse(code: .failure, nowPlayingInfo: nil))
                return
            }
            do {
                let track: Track
                if let resolvedTrack {
                    track = resolvedTrack
                } else {
                    let results = try await Self.searchWithMediaDeadline(
                        query,
                        youtube: services.youtube
                    )
                    try Task.checkCancellation()
                    guard let firstTrack = results.tracks.first else {
                        AppErrorReporter.record(
                            message: "Media intent search returned no playable tracks",
                            source: "AppDelegate.mediaIntent",
                            details: "Query length: \(query.count)"
                        )
                        completion(
                            Self.playMediaIntentResponse(
                                code: .failure,
                                nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(from: playIntent)
                            )
                        )
                        if let backgroundRequestID {
                            finishIntentPlaybackBackgroundTask(
                                backgroundRequestID,
                                application: application
                            )
                        }
                        return
                    }
                    track = firstTrack
                }

                guard services.player.isPlaybackIntentCurrent(playbackIntentRevision),
                      services.player.canAcceptCompanionPlaybackCommands,
                      backgroundRequestID.map({
                          self.intentPlaybackBackgroundTasks[$0] != nil
                      }) ?? true else {
                    completion(
                        Self.playMediaIntentResponse(
                            code: .failure,
                            nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(from: playIntent)
                        )
                    )
                    if let backgroundRequestID {
                        finishIntentPlaybackBackgroundTask(
                            backgroundRequestID,
                            application: application
                        )
                    }
                    return
                }

                if let backgroundRequestID {
                    intentSearchTasks.removeValue(forKey: backgroundRequestID)
                }
                services.player.play(track)
                if let backgroundRequestID {
                    monitorIntentPlaybackBackgroundTask(
                        backgroundRequestID,
                        trackID: track.id,
                        application: application
                    )
                } else {
                    keepRunningUntilPlaybackStarts(
                        trackID: track.id,
                        application: application
                    )
                }
                completion(
                    Self.playMediaIntentResponse(
                        code: .success,
                        nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(for: track)
                    )
                )
                NotificationCenter.default.post(
                    name: .carPlaySiriPlaybackQueued,
                    object: services.player
                )
            } catch {
                AppErrorReporter.record(
                    error,
                    source: "AppDelegate.mediaIntent",
                    message: "Unable to handle play media intent",
                    details: "Query length: \(query.count)"
                )
                completion(
                    Self.playMediaIntentResponse(
                        code: .failure,
                        nowPlayingInfo: MediaIntentQuery.nowPlayingInfo(from: playIntent)
                    )
                )
                if let backgroundRequestID {
                    finishIntentPlaybackBackgroundTask(
                        backgroundRequestID,
                        application: application
                    )
                }
            }
        }
        if let backgroundRequestID {
            intentSearchTasks[backgroundRequestID] = operation
        }
    }

    /// Siri launches the app in the background for audio intents. The player
    /// still has to resolve and install the stream after `play` returns, so
    /// retain a bounded slice of execution time until background audio has
    /// actually taken over process lifetime.
    private func keepRunningUntilPlaybackStarts(
        trackID: String,
        application: UIApplication
    ) {
        guard let requestID = beginIntentPlaybackBackgroundTask(
            application: application
        ) else { return }
        monitorIntentPlaybackBackgroundTask(
            requestID,
            trackID: trackID,
            application: application
        )
    }

    private func beginIntentPlaybackBackgroundTask(
        application: UIApplication
    ) -> UUID? {
        let requestID = UUID()
        let backgroundTaskIdentifier = application.beginBackgroundTask(
            withName: "Siri Media Playback"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.expireIntentPlaybackBackgroundTask(
                    requestID,
                    application: application
                )
            }
        }

        guard backgroundTaskIdentifier != .invalid else { return nil }
        intentPlaybackBackgroundTasks[requestID] = backgroundTaskIdentifier
        return requestID
    }

    private func monitorIntentPlaybackBackgroundTask(
        _ requestID: UUID,
        trackID: String,
        application: UIApplication
    ) {
        guard intentPlaybackBackgroundTasks[requestID] != nil else { return }
        let player = AppServices.shared.player
        let expectedRevision = player.playbackIntentRevision
        intentPlaybackRequests[requestID] = (trackID, expectedRevision)
        intentPlaybackMonitors.removeValue(forKey: requestID)?.cancel()
        intentPlaybackMonitors[requestID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(
                by: .nanoseconds(Int64(Self.playbackStartupGracePeriodNanoseconds))
            )

            var expired = true
            while !Task.isCancelled, clock.now < deadline {
                let player = AppServices.shared.player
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
                expireIntentPlaybackBackgroundTask(
                    requestID,
                    application: application
                )
            } else {
                finishIntentPlaybackBackgroundTask(
                    requestID,
                    application: application
                )
            }
        }
    }

    private func expireIntentPlaybackBackgroundTask(
        _ requestID: UUID,
        application: UIApplication
    ) {
        if let request = intentPlaybackRequests[requestID] {
            AppServices.shared.player.cancelPendingCompanionPlayback(
                trackID: request.trackID,
                playbackIntentRevision: request.revision
            )
        }
        finishIntentPlaybackBackgroundTask(requestID, application: application)
    }

    private func finishIntentPlaybackBackgroundTask(
        _ requestID: UUID,
        application: UIApplication
    ) {
        intentSearchTasks.removeValue(forKey: requestID)?.cancel()
        intentPlaybackMonitors.removeValue(forKey: requestID)?.cancel()
        intentPlaybackRequests.removeValue(forKey: requestID)
        guard let taskIdentifier = intentPlaybackBackgroundTasks.removeValue(
            forKey: requestID
        ) else { return }
        application.endBackgroundTask(taskIdentifier)
    }
}
