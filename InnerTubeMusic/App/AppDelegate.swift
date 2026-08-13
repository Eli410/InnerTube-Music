import Intents
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private static let playbackStartupGracePeriodNanoseconds: UInt64 = 25_000_000_000
    private static let playbackStartupPollIntervalNanoseconds: UInt64 = 250_000_000

    private var intentPlaybackBackgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]
    private var intentPlaybackMonitors: [UUID: Task<Void, Never>] = [:]

    func applicationWillTerminate(_ application: UIApplication) {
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

        let services = AppServices.shared
        if playIntent.resumePlayback == true,
           let currentTrack = services.player.currentTrack {
            if !services.player.isPlaying && !services.player.isLoading {
                services.player.togglePlayback()
            }
            if !services.player.isPlaying {
                keepRunningUntilPlaybackStarts(
                    trackID: currentTrack.id,
                    application: application
                )
            }
            completionHandler(INPlayMediaIntentResponse(code: .success, userActivity: nil))
            return
        }

        let requestedQuery = MediaIntentQuery.searchText(from: playIntent)
        let query = requestedQuery ?? "music"
        if let requestedQuery {
            services.searchHistory.record(requestedQuery)
        }
        Task { @MainActor in
            do {
                let results = try await services.youtube.search(query)
                try Task.checkCancellation()
                guard let track = results.tracks.first else {
                    AppErrorReporter.record(
                        message: "Media intent search returned no playable tracks",
                        source: "AppDelegate.mediaIntent",
                        details: "Query length: \(query.count)"
                    )
                    completionHandler(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                    return
                }
                services.player.play(track)
                keepRunningUntilPlaybackStarts(
                    trackID: track.id,
                    application: application
                )
                completionHandler(INPlayMediaIntentResponse(code: .success, userActivity: nil))
            } catch {
                AppErrorReporter.record(
                    error,
                    source: "AppDelegate.mediaIntent",
                    message: "Unable to handle play media intent",
                    details: "Query length: \(query.count)"
                )
                completionHandler(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
            }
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
        let requestID = UUID()
        let backgroundTaskIdentifier = application.beginBackgroundTask(
            withName: "Siri Media Playback"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishIntentPlaybackBackgroundTask(
                    requestID,
                    application: application
                )
            }
        }

        guard backgroundTaskIdentifier != .invalid else { return }
        intentPlaybackBackgroundTasks[requestID] = backgroundTaskIdentifier
        intentPlaybackMonitors[requestID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(
                by: .nanoseconds(Int64(Self.playbackStartupGracePeriodNanoseconds))
            )

            while !Task.isCancelled, clock.now < deadline {
                let player = AppServices.shared.player
                guard player.currentTrack?.id == trackID else { break }
                if player.isPlaying || (!player.isLoading && player.errorMessage != nil) {
                    break
                }

                do {
                    try await Task.sleep(
                        nanoseconds: Self.playbackStartupPollIntervalNanoseconds
                    )
                } catch {
                    break
                }
            }

            finishIntentPlaybackBackgroundTask(requestID, application: application)
        }
    }

    private func finishIntentPlaybackBackgroundTask(
        _ requestID: UUID,
        application: UIApplication
    ) {
        intentPlaybackMonitors.removeValue(forKey: requestID)?.cancel()
        guard let taskIdentifier = intentPlaybackBackgroundTasks.removeValue(
            forKey: requestID
        ) else { return }
        application.endBackgroundTask(taskIdentifier)
    }
}
