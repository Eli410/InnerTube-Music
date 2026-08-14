import Combine
import Foundation

private enum DiscordConfiguration {
    static var applicationID: UInt64 {
        let value = Bundle.main.object(
            forInfoDictionaryKey: "DiscordApplicationID"
        )
        if let value = value as? String, let applicationID = UInt64(value) {
            return applicationID
        }
        if let value = value as? NSNumber {
            return value.uint64Value
        }
        return 0
    }
}

enum DiscordPresencePhase: Equatable {
    case unlinked
    case linked
    case authorizing
    case connecting
    case ready
    case reconnecting
    case waiting
    case disconnecting
    case failed
}

@MainActor
final class DiscordPresenceStore: ObservableObject {
    private struct PlaybackSample {
        let trackID: String
        let elapsed: Double
        let uptime: TimeInterval
        let isPlaying: Bool
    }

    private struct SubmissionKey: Equatable {
        let content: DiscordActivityPayload.ContentKey
        let timestampRevision: UInt64
    }

    private struct QueuedPresence {
        let payload: DiscordActivityPayload
        let key: SubmissionKey
    }

    @Published private(set) var phase: DiscordPresencePhase = .unlinked
    @Published private(set) var isLinked = false
    @Published private(set) var isReady = false
    @Published private(set) var errorMessage: String?

    var isAvailable: Bool {
        ITMDiscordSDKBridge.isAvailable
    }

    var isBusy: Bool {
        switch phase {
        case .authorizing, .connecting, .disconnecting:
            true
        default:
            false
        }
    }

    var statusText: String {
        guard isAvailable else { return "Not included in this build" }
        return switch phase {
        case .unlinked:
            "Not connected"
        case .linked:
            settings.discordPresenceEnabled
                ? "Connected; waiting for Discord"
                : "Connected; sharing off"
        case .authorizing:
            "Waiting for authorization"
        case .connecting:
            "Connecting"
        case .ready:
            settings.discordPresenceEnabled ? "Sharing enabled" : "Connected"
        case .reconnecting:
            "Reconnecting"
        case .waiting:
            "Waiting for Discord"
        case .disconnecting:
            "Disconnecting"
        case .failed:
            "Connection needs attention"
        }
    }

    private let settings: AppSettingsStore
    private let player: PlayerStore
    private let lyrics: LyricsStore
    private let credentialsStore: DiscordCredentialsStoring
    private let bridge: ITMDiscordSDKBridge
    private let applicationID: UInt64

    private var credentials: DiscordCredentials?
    private var observers: Set<AnyCancellable> = []
    private var desiredPresence: QueuedPresence?
    private var lastSentKey: SubmissionKey?
    private var lastFailedKey: SubmissionKey?
    private var lastPlaybackSample: PlaybackSample?
    private var timestampRevision: UInt64 = 0
    private var updateInFlight = false
    private var isPresenceCleared = true
    private var lastUpdateStartedUptime: TimeInterval?
    private var presenceNotBeforeUptime: TimeInterval?
    private var sessionNotBeforeUptime: TimeInterval?
    private var sessionGeneration: UInt64 = 0
    private var connectionAttemptID: UInt64 = 0
    private var isStartingSession = false
    private var isRefreshing = false
    private var isShuttingDown = false
    private var sessionRetryAttempt = 0
    private var presenceRetryTask: Task<Void, Never>?
    private var sessionRetryTask: Task<Void, Never>?

    init(
        settings: AppSettingsStore,
        player: PlayerStore,
        lyrics: LyricsStore,
        credentialsStore: DiscordCredentialsStoring =
            KeychainDiscordCredentialsStore(),
        applicationID: UInt64 = DiscordConfiguration.applicationID
    ) {
        self.settings = settings
        self.player = player
        self.lyrics = lyrics
        self.credentialsStore = credentialsStore
        self.applicationID = applicationID
        bridge = ITMDiscordSDKBridge(applicationID: applicationID)

        guard isAvailable else {
            settings.discordPresenceEnabled = false
            phase = .failed
            errorMessage = "Install the Discord Social SDK and regenerate the project to enable Discord."
            return
        }

        configureBridgeCallbacks()
        restoreCredentials()
        observePlayback()

        if applicationID == 0 {
            phase = .failed
            errorMessage = "DiscordApplicationID is missing from the app configuration."
        } else if settings.discordPresenceEnabled, isLinked {
            beginSession()
        }
    }

    deinit {
        presenceRetryTask?.cancel()
        sessionRetryTask?.cancel()
    }

    func connect() {
        guard isAvailable else {
            phase = .failed
            errorMessage = "Discord support is not included in this build."
            return
        }
        guard applicationID != 0 else {
            phase = .failed
            errorMessage = "Discord is not configured for this build."
            return
        }
        guard !isBusy else { return }

        errorMessage = nil
        isShuttingDown = false
        sessionNotBeforeUptime = nil
        sessionRetryAttempt = 0
        phase = .authorizing
        bridge.authorize { [weak self] accessToken, refreshToken, expiresIn, error in
            Task { @MainActor [weak self] in
                self?.finishAuthorization(
                    accessToken: accessToken,
                    refreshToken: refreshToken,
                    expiresIn: expiresIn,
                    error: error
                )
            }
        }
    }

    func disconnect() {
        guard !isBusy else { return }
        let token = credentials?.refreshToken ?? credentials?.accessToken

        sessionGeneration &+= 1
        connectionAttemptID &+= 1
        cancelRetryTasks()
        desiredPresence = nil
        updateInFlight = false
        presenceNotBeforeUptime = nil
        lastSentKey = nil
        lastFailedKey = nil
        isPresenceCleared = true
        isReady = false
        isStartingSession = false
        isRefreshing = false
        isShuttingDown = false
        sessionRetryAttempt = 0
        credentials = nil
        isLinked = false
        settings.discordPresenceEnabled = false
        errorMessage = nil
        phase = token == nil ? .unlinked : .disconnecting
        bridge.clearPresence()

        do {
            try credentialsStore.clear()
        } catch {
            report(
                error,
                message: "The saved Discord session could not be removed."
            )
        }

        guard let token else {
            bridge.shutdown()
            return
        }
        bridge.revoke(token: token) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                phase = .unlinked
                if let error {
                    report(
                        error,
                        message: "Discord was disconnected locally, but token revocation failed."
                    )
                }
            }
        }
    }

    func openConnectedGamesSettings() {
        guard isReady else {
            errorMessage = "Connect to Discord before opening its activity settings."
            return
        }
        bridge.openConnectedGamesSettings { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, let error else { return }
                report(
                    error,
                    message: "Discord could not open Connected Games settings."
                )
            }
        }
    }

    /// Best-effort process teardown. This intentionally leaves the linked
    /// credentials in Keychain so the next launch can reconnect.
    func shutdown() {
        sessionGeneration &+= 1
        connectionAttemptID &+= 1
        cancelRetryTasks()
        isShuttingDown = true
        desiredPresence = nil
        updateInFlight = false
        presenceNotBeforeUptime = nil
        bridge.clearPresence()
        bridge.shutdown()
        isReady = false
        isPresenceCleared = true
        phase = isLinked ? .linked : .unlinked
    }

    private func configureBridgeCallbacks() {
        bridge.connectionStateHandler = { [weak self] state, error in
            Task { @MainActor [weak self] in
                self?.handleConnectionState(state, error: error)
            }
        }
        bridge.tokenExpirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshCredentials()
            }
        }
    }

    private func restoreCredentials() {
        do {
            credentials = try credentialsStore.load()
            isLinked = credentials != nil
            phase = isLinked ? .linked : .unlinked
            if !isLinked, settings.discordPresenceEnabled {
                settings.discordPresenceEnabled = false
            }
        } catch {
            credentials = nil
            isLinked = false
            settings.discordPresenceEnabled = false
            phase = .failed
            report(error, message: "The saved Discord session could not be loaded.")
        }
    }

    private func observePlayback() {
        Publishers.CombineLatest3(
            player.$currentTrack,
            player.$isPlaying,
            player.$isLoading
        )
        .sink { [weak self] _, _, _ in
            self?.evaluatePresence()
        }
        .store(in: &observers)

        lyrics.$phase
            .sink { [weak self] _ in
                self?.evaluatePresence()
            }
            .store(in: &observers)

        settings.$discordPresenceEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in
                // @Published sends from willSet. Defer one MainActor turn so
                // session guards observe the same value delivered here.
                Task { @MainActor [weak self] in
                    guard let self,
                          settings.discordPresenceEnabled == enabled else { return }
                    sharingPreferenceChanged(enabled)
                }
            }
            .store(in: &observers)

        Timer.publish(every: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self,
                      settings.discordPresenceEnabled,
                      isLinked else { return }
                evaluatePresence()
            }
            .store(in: &observers)
    }

    private func sharingPreferenceChanged(_ enabled: Bool) {
        guard enabled else {
            sessionRetryTask?.cancel()
            sessionRetryTask = nil
            sessionNotBeforeUptime = nil
            sessionRetryAttempt = 0
            requestPresenceClear()
            if isLinked {
                phase = .linked
            }
            return
        }
        guard isLinked else {
            settings.discordPresenceEnabled = false
            return
        }
        isShuttingDown = false
        sessionRetryAttempt = 0
        if bridge.isReady {
            isReady = true
            phase = .ready
            evaluatePresence()
        } else {
            beginSession()
        }
    }

    private func finishAuthorization(
        accessToken: String?,
        refreshToken: String?,
        expiresIn: TimeInterval,
        error: Error?
    ) {
        if let error {
            phase = .unlinked
            errorMessage = error.localizedDescription
            bridge.shutdown()
            AppErrorReporter.record(
                error,
                source: "Discord",
                message: "Discord authorization failed."
            )
            return
        }
        guard let accessToken, !accessToken.isEmpty,
              let refreshToken, !refreshToken.isEmpty else {
            phase = .failed
            errorMessage = "Discord did not return a complete account session."
            bridge.shutdown()
            return
        }

        let credentials = DiscordCredentials(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expirationDate: Date().addingTimeInterval(max(expiresIn, 0))
        )
        do {
            try credentialsStore.save(credentials)
        } catch {
            try? credentialsStore.clear()
            revokeSilently(refreshToken)
            phase = .failed
            report(
                error,
                message: "Discord linked the account, but the session could not be saved securely."
            )
            return
        }

        self.credentials = credentials
        isLinked = true
        errorMessage = nil
        sessionRetryAttempt = 0
        settings.discordPresenceEnabled = true
        beginSession()
    }

    private func beginSession() {
        guard applicationID != 0,
              settings.discordPresenceEnabled,
              isLinked,
              let credentials,
              !isStartingSession,
              !isRefreshing else { return }

        if bridge.isReady {
            isReady = true
            phase = .ready
            evaluatePresence()
            return
        }
        if credentials.expirationDate <= Date().addingTimeInterval(24 * 60 * 60) {
            refreshCredentials()
            return
        }
        connect(using: credentials.accessToken)
    }

    private func connect(using accessToken: String) {
        guard !isStartingSession else { return }
        isStartingSession = true
        phase = .connecting
        let generation = sessionGeneration
        connectionAttemptID &+= 1
        let attemptID = connectionAttemptID

        bridge.connect(accessToken: accessToken) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self,
                      generation == sessionGeneration,
                      attemptID == connectionAttemptID else { return }
                isStartingSession = false
                guard settings.discordPresenceEnabled else {
                    isReady = bridge.isReady
                    phase = .linked
                    requestPresenceClear()
                    return
                }
                if let error {
                    phase = .failed
                    report(error, message: "Discord could not connect.")
                    if isRetryable(error) {
                        scheduleSessionRetry(after: retryDelay(for: error, fallback: 5))
                    }
                } else if bridge.isReady {
                    isReady = true
                    phase = settings.discordPresenceEnabled ? .ready : .linked
                    evaluatePresence()
                } else {
                    phase = .connecting
                }
            }
        }
    }

    private func refreshCredentials() {
        guard settings.discordPresenceEnabled,
              isLinked,
              let credentials,
              !isRefreshing else { return }
        isRefreshing = true
        phase = .connecting
        let generation = sessionGeneration

        bridge.refresh(token: credentials.refreshToken) {
            [weak self] accessToken, refreshToken, expiresIn, error in
            Task { @MainActor [weak self] in
                guard let self, generation == sessionGeneration else { return }
                isRefreshing = false
                if let error {
                    invalidateLinkedSession(
                        after: error,
                        message: "The Discord session could not be refreshed. Connect again."
                    )
                    return
                }
                guard let accessToken, !accessToken.isEmpty,
                      let refreshToken, !refreshToken.isEmpty else {
                    let error = NSError(
                        domain: ITMDiscordSDKErrorDomain,
                        code: 1201,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Discord returned an incomplete refreshed session."
                        ]
                    )
                    invalidateLinkedSession(
                        after: error,
                        message: "The Discord session could not be refreshed. Connect again."
                    )
                    return
                }

                let refreshed = DiscordCredentials(
                    accessToken: accessToken,
                    refreshToken: refreshToken,
                    expirationDate: Date().addingTimeInterval(max(expiresIn, 0))
                )
                do {
                    try credentialsStore.save(refreshed)
                } catch {
                    invalidateLinkedSession(
                        after: error,
                        message: "The refreshed Discord session could not be saved securely. Connect again."
                    )
                    revokeSilently(refreshToken)
                    return
                }

                self.credentials = refreshed
                errorMessage = nil
                sessionRetryAttempt = 0
                connect(using: refreshed.accessToken)
            }
        }
    }

    private func handleConnectionState(
        _ state: ITMDiscordConnectionState,
        error: Error?
    ) {
        if let error {
            report(error, message: "Discord reported a connection problem.")
        }

        switch state {
        case .disconnected:
            isReady = false
            if isShuttingDown {
                phase = isLinked ? .linked : (errorMessage == nil ? .unlinked : .failed)
            } else if !isLinked {
                phase = errorMessage == nil ? .unlinked : .failed
            } else if settings.discordPresenceEnabled {
                phase = error == nil ? .connecting : .failed
                if !isStartingSession {
                    scheduleSessionRetry(after: 3)
                }
            } else {
                phase = .linked
            }
        case .connecting, .connected:
            isReady = false
            phase = settings.discordPresenceEnabled ? .connecting : .linked
        case .ready:
            guard isLinked else {
                isReady = false
                bridge.shutdown()
                phase = errorMessage == nil ? .unlinked : .failed
                return
            }
            isReady = true
            isStartingSession = false
            connectionAttemptID &+= 1
            sessionRetryTask?.cancel()
            sessionRetryTask = nil
            sessionNotBeforeUptime = nil
            sessionRetryAttempt = 0
            phase = settings.discordPresenceEnabled ? .ready : .linked
            errorMessage = nil
            lastSentKey = nil
            lastFailedKey = nil
            timestampRevision &+= 1
            // The server's presence state is unknown after every reconnect.
            isPresenceCleared = false
            evaluatePresence()
        case .reconnecting:
            isReady = false
            phase = settings.discordPresenceEnabled ? .reconnecting : .linked
        case .disconnecting:
            isReady = false
            phase = isLinked ? .linked : .disconnecting
        case .waiting:
            isReady = false
            phase = settings.discordPresenceEnabled ? .waiting : .linked
        @unknown default:
            isReady = false
            phase = isLinked ? .linked : .unlinked
        }
    }

    private func evaluatePresence() {
        guard settings.discordPresenceEnabled, isLinked else {
            requestPresenceClear()
            return
        }
        guard let track = player.currentTrack,
              player.isPlaying || player.isLoading else {
            requestPresenceClear()
            return
        }

        let snapshot = player.companionPlaybackSnapshot()
        updateTimestampRevision(
            trackID: track.id,
            elapsed: snapshot.elapsed,
            isPlaying: player.isPlaying
        )

        let syncedLyrics: SyncedLyrics?
        if lyrics.currentTrackID == track.id,
           case .available(let value) = lyrics.phase {
            syncedLyrics = value
        } else {
            syncedLyrics = nil
        }

        let payload = DiscordActivityPayload.make(
            track: track,
            lyrics: syncedLyrics,
            elapsed: snapshot.elapsed,
            duration: snapshot.duration,
            isPlaying: player.isPlaying
        )
        let key = SubmissionKey(
            content: payload.contentKey,
            timestampRevision: timestampRevision
        )
        desiredPresence = QueuedPresence(payload: payload, key: key)
        drainPresenceUpdates()
    }

    private func updateTimestampRevision(
        trackID: String,
        elapsed: Double,
        isPlaying: Bool
    ) {
        let uptime = ProcessInfo.processInfo.systemUptime
        defer {
            lastPlaybackSample = PlaybackSample(
                trackID: trackID,
                elapsed: elapsed,
                uptime: uptime,
                isPlaying: isPlaying
            )
        }

        guard let previous = lastPlaybackSample,
              previous.trackID == trackID else {
            timestampRevision &+= 1
            return
        }
        if previous.isPlaying != isPlaying {
            timestampRevision &+= 1
            return
        }
        guard isPlaying, elapsed.isFinite, previous.elapsed.isFinite else { return }

        let expectedElapsed = previous.elapsed + max(uptime - previous.uptime, 0)
        if abs(elapsed - expectedElapsed) > 1.5 {
            timestampRevision &+= 1
        }
    }

    private func requestPresenceClear() {
        desiredPresence = nil
        lastPlaybackSample = nil
        presenceRetryTask?.cancel()
        presenceRetryTask = nil
        presenceNotBeforeUptime = nil
        if updateInFlight {
            // Clear immediately for privacy, then clear once more when the
            // in-flight update completes in case that older update lands last.
            if isReady || bridge.isReady {
                bridge.clearPresence()
            }
            return
        }
        performPresenceClearIfNeeded()
    }

    private func performPresenceClearIfNeeded() {
        guard !isPresenceCleared else { return }
        guard isReady || bridge.isReady else { return }
        bridge.clearPresence()
        isPresenceCleared = true
        lastSentKey = nil
        lastFailedKey = nil
    }

    private func drainPresenceUpdates() {
        guard !updateInFlight else { return }
        guard let desiredPresence else {
            performPresenceClearIfNeeded()
            return
        }
        guard settings.discordPresenceEnabled, isLinked, isReady else { return }
        guard desiredPresence.key != lastSentKey,
              desiredPresence.key != lastFailedKey else { return }

        let uptime = ProcessInfo.processInfo.systemUptime
        if let presenceNotBeforeUptime,
           presenceNotBeforeUptime > uptime {
            schedulePresenceDrain(after: presenceNotBeforeUptime - uptime)
            return
        }
        self.presenceNotBeforeUptime = nil

        if let lastUpdateStartedUptime {
            let remaining = 1 - (uptime - lastUpdateStartedUptime)
            if remaining > 0 {
                schedulePresenceDrain(after: remaining)
                return
            }
        }

        presenceRetryTask?.cancel()
        presenceRetryTask = nil
        updateInFlight = true
        isPresenceCleared = false
        lastUpdateStartedUptime = uptime
        let generation = sessionGeneration
        let submitted = desiredPresence

        bridge.update(presence: submitted.payload.bridgePayload) {
            [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, generation == sessionGeneration else { return }
                updateInFlight = false
                if let error {
                    if isRetryable(error) {
                        let delay = retryDelay(for: error, fallback: 2)
                        presenceNotBeforeUptime =
                            ProcessInfo.processInfo.systemUptime + delay
                        schedulePresenceDrain(after: delay)
                    } else {
                        lastFailedKey = submitted.key
                        if isReady || bridge.isReady {
                            bridge.clearPresence()
                            isPresenceCleared = true
                        }
                        lastSentKey = nil
                        report(error, message: "Discord rejected the activity update.")
                    }
                } else {
                    presenceNotBeforeUptime = nil
                    lastSentKey = submitted.key
                    lastFailedKey = nil
                    errorMessage = nil
                }
                drainPresenceUpdates()
            }
        }
    }

    private func schedulePresenceDrain(after delay: TimeInterval) {
        guard presenceRetryTask == nil else { return }
        let generation = sessionGeneration
        presenceRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.nanoseconds(for: delay))
            guard let self,
                  !Task.isCancelled,
                  generation == sessionGeneration else { return }
            presenceRetryTask = nil
            drainPresenceUpdates()
        }
    }

    private func scheduleSessionRetry(after delay: TimeInterval) {
        let uptime = ProcessInfo.processInfo.systemUptime
        let requestedDelay = min(max(delay, 0), 60 * 60)
        let requestedDeadline = uptime + requestedDelay

        if let sessionRetryTask, let sessionNotBeforeUptime {
            let extendedDeadline = max(
                sessionNotBeforeUptime,
                requestedDeadline
            )
            guard extendedDeadline > sessionNotBeforeUptime else { return }
            sessionRetryTask.cancel()
            self.sessionRetryTask = nil
            self.sessionNotBeforeUptime = extendedDeadline
            scheduleSessionRetryTask(
                at: extendedDeadline,
                generation: sessionGeneration
            )
            return
        }

        guard sessionRetryAttempt < 5 else {
            sessionRetryTask?.cancel()
            sessionRetryTask = nil
            sessionNotBeforeUptime = nil
            phase = .failed
            errorMessage =
                "Discord could not reconnect automatically. Turn sharing off and on to retry."
            return
        }

        let backoff = min(pow(2, Double(sessionRetryAttempt)) * 2, 60)
        let deadline = max(requestedDeadline, uptime + backoff)
        sessionRetryAttempt += 1
        sessionNotBeforeUptime = deadline
        scheduleSessionRetryTask(at: deadline, generation: sessionGeneration)
    }

    private func scheduleSessionRetryTask(
        at deadline: TimeInterval,
        generation: UInt64
    ) {
        let delay = max(
            deadline - ProcessInfo.processInfo.systemUptime,
            0
        )
        sessionRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.nanoseconds(for: delay))
            guard let self,
                  !Task.isCancelled,
                  generation == sessionGeneration else { return }
            sessionRetryTask = nil
            sessionNotBeforeUptime = nil
            guard settings.discordPresenceEnabled, isLinked else { return }
            beginSession()
        }
    }

    private func cancelRetryTasks() {
        presenceRetryTask?.cancel()
        presenceRetryTask = nil
        sessionRetryTask?.cancel()
        sessionRetryTask = nil
        sessionNotBeforeUptime = nil
    }

    private func invalidateLinkedSession(after error: Error, message: String) {
        sessionGeneration &+= 1
        connectionAttemptID &+= 1
        cancelRetryTasks()
        desiredPresence = nil
        updateInFlight = false
        presenceNotBeforeUptime = nil
        lastSentKey = nil
        lastFailedKey = nil
        lastPlaybackSample = nil
        if isReady {
            bridge.clearPresence()
        }
        bridge.shutdown()
        isPresenceCleared = true
        isReady = false
        isStartingSession = false
        isRefreshing = false
        isShuttingDown = false
        sessionRetryAttempt = 0
        credentials = nil
        isLinked = false
        settings.discordPresenceEnabled = false
        phase = .failed
        errorMessage = message

        do {
            try credentialsStore.clear()
        } catch {
            AppErrorReporter.record(
                error,
                source: "Discord",
                message: "The invalid Discord session could not be removed from Keychain."
            )
        }
        AppErrorReporter.record(
            error,
            source: "Discord",
            message: message
        )
    }

    private func isRetryable(_ error: Error) -> Bool {
        let value = (error as NSError).userInfo[ITMDiscordRetryableErrorKey]
        return (value as? NSNumber)?.boolValue == true
    }

    private func retryDelay(
        for error: Error,
        fallback: TimeInterval
    ) -> TimeInterval {
        let value = (error as NSError).userInfo[ITMDiscordRetryAfterErrorKey]
        let retryAfter = (value as? NSNumber)?.doubleValue ?? 0
        return min(max(retryAfter, fallback, 1), 60 * 60)
    }

    private func report(_ error: Error, message: String) {
        errorMessage = message
        AppErrorReporter.record(
            error,
            source: "Discord",
            message: message
        )
    }

    private func revokeSilently(_ token: String) {
        Task { @MainActor [bridge] in
            try? await bridge.revoke(token: token)
        }
    }

    private static func nanoseconds(for delay: TimeInterval) -> UInt64 {
        let seconds = min(max(delay, 0), 60 * 60)
        return UInt64((seconds * 1_000_000_000).rounded(.up))
    }
}
