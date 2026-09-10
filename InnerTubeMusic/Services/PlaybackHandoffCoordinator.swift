import Combine
import Foundation

struct PlaybackHandoffTiming: Sendable {
    var requestAcknowledgementTimeout: TimeInterval = 20
    var preparedCommitTimeout: TimeInterval = 60
    var pollInterval: TimeInterval = 0.25
    var ownerRefreshInterval: TimeInterval = 3
    var presencePublishInterval: TimeInterval = 15

    static let standard = PlaybackHandoffTiming()
}

@MainActor
final class PlaybackHandoffCoordinator: NSObject, ObservableObject {
    private static let claimReservationDuration: TimeInterval = 30

    @Published private(set) var isLocalOwner: Bool
    @Published private(set) var remoteSummary: RemotePlaybackSummary?
    @Published private(set) var transferPhase: PlaybackHandoffTransferPhase = .idle
    @Published private(set) var transferError: String?
    @Published private(set) var canTakeOver = false
    @Published private(set) var shouldAdvertise = false

    let device: PlaybackHandoffDevice
    /// A display-only timeline for a session owned by another device. It must
    /// never be written into PlayerStore's local AVPlayer progress.
    let remoteProgress = PlaybackProgressState()

    var shouldShowTakeover: Bool {
        guard !isLocalOwner,
              remoteSummary != nil else { return false }
        return canTakeOver
            || transferPhase.isInProgress
            || (takeoverIntentInProgress
                && remoteSummary?.track?.isPlaying == true)
    }

    /// Keeps the remote song on the ordinary now-playing surfaces even when
    /// another destination has temporarily made takeover unavailable. Button
    /// eligibility is intentionally handled separately by `canTakeOver`.
    var shouldPresentRemotePlayback: Bool {
        guard !isLocalOwner,
              let remoteTrack = remoteSummary?.track else { return false }
        return remoteTrack.isPlaying
            || latestSession?.session.state != .active
            || (latestSession?.session.playbackReservedUntil.map { $0 > Date() } ?? false)
            || transferPhase.isInProgress
    }

    private let player: PlayerStore
    private let store: PlaybackSessionStoring
    private let timing: PlaybackHandoffTiming
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var latestSession: VersionedPlaybackHandoffSession?
    private var lastReconciledSessionID: UUID?
    private var lastReconciledOwnerID: String?
    private var lastReconciledOwnershipRevision: Int64?
    private var cancellables = Set<AnyCancellable>()
    private var refreshInProgress = false
    private var lastRefreshSucceeded = true
    private var lastPublishedPositionDiscontinuityRevision: UInt64?
    private var presenceTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var outgoingTask: Task<Void, Never>?
    private var remoteProgressTask: Task<Void, Never>?
    private var takeoverIntentInProgress = false
    private var frozenRemoteProgressRequestID: UUID?
    private var activeDestinationRequestID: UUID?
    private var activeOutgoingRequestID: UUID?
    private weak var advertisedActivity: NSUserActivity?
    private var streamChannel: PlaybackHandoffStreamChannel?

    convenience init(player: PlayerStore) {
        self.init(
            player: player,
            store: CloudPlaybackSessionStore(),
            device: PlaybackHandoffDevice.persistent(),
            timing: .standard
        )
    }

    init(
        player: PlayerStore,
        store: PlaybackSessionStoring,
        device: PlaybackHandoffDevice,
        timing: PlaybackHandoffTiming = .standard
    ) {
        self.player = player
        self.store = store
        self.device = device
        self.timing = timing
        isLocalOwner = player.hasLocalPlaybackOwnership
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        decoder = JSONDecoder()
        super.init()

        observePlayer()
        updatePublishedState()
        monitorTask = Task { [weak self] in
            await self?.bootstrapAndMonitor()
        }
    }

    deinit {
        presenceTask?.cancel()
        monitorTask?.cancel()
        outgoingTask?.cancel()
        remoteProgressTask?.cancel()
        streamChannel?.close()
    }

    func clearTransferError() {
        transferError = nil
        if transferPhase == .failed {
            transferPhase = .idle
        }
        updatePublishedState()
    }

    /// Explicitly fetches the mutable session record. CloudKit notifications are
    /// only hints; every state transition is validated against this fresh value.
    func refresh() async {
        _ = await refreshSession()
    }

    @discardableResult
    private func refreshSession() async -> Bool {
        if refreshInProgress {
            while refreshInProgress {
                guard !Task.isCancelled else { return false }
                await Task.yield()
            }
            return lastRefreshSucceeded
        }

        refreshInProgress = true
        defer { refreshInProgress = false }

        do {
            try await store.prepare()
            if let envelope = try await fetchCompatibleSession() {
                latestSession = envelope
                reconcile(envelope)
            } else {
                latestSession = nil
                try await createInitialSessionIfNeeded()
            }
            lastRefreshSucceeded = true
            return true
        } catch {
            lastRefreshSucceeded = false
            if transferPhase.isInProgress {
                setFailure(error)
            }
            return false
        }
    }

    /// Some schema-1 builds persisted `warming` and `ready` while prewarming a
    /// destination. Those states were later removed from the transfer protocol,
    /// but the CloudKit singleton can outlive either app version. Decode them and
    /// atomically cancel the interrupted transaction instead of treating the
    /// entire playback record as corrupt.
    private func fetchCompatibleSession(
    ) async throws -> VersionedPlaybackHandoffSession? {
        guard var envelope = try await store.fetchSession() else { return nil }

        var recoveryAttempts = 0
        while true {
            let legacy = envelope.session
            guard legacy.state.requiresLegacyRecovery else { return envelope }
            guard shouldRecoverLegacySession(legacy) else { return envelope }
            guard recoveryAttempts < 4 else {
                throw PlaybackHandoffError.invalidSession
            }
            recoveryAttempts += 1

            let recovered = PlaybackHandoffSession(
                schemaVersion: legacy.schemaVersion,
                sessionID: legacy.sessionID,
                owner: legacy.owner,
                ownershipRevision: legacy.ownershipRevision,
                state: .active,
                request: nil,
                snapshotID: nil,
                summary: legacy.summary?.reportingPlayback(false)
            )

            do {
                let saved = try await store.saveSession(
                    recovered,
                    condition: .ifUnchanged(version: envelope.version)
                )
                if let snapshotID = legacy.snapshotID {
                    try? await store.deleteSnapshot(id: snapshotID)
                }
                return saved
            } catch {
                // A conditional save can commit and still lose its response.
                // Refetch before deciding whether recovery failed or another
                // device advanced the session concurrently.
                guard let current = try await store.fetchSession() else {
                    throw error
                }
                if exactLegacyRecovery(recovered, matches: current.session) {
                    if let snapshotID = legacy.snapshotID {
                        try? await store.deleteSnapshot(id: snapshotID)
                    }
                    return current
                }
                guard current != envelope else { throw error }
                envelope = current
            }
        }
    }

    /// A passive updated device must not cancel a still-live transfer between
    /// two older peers. Either participant can safely roll back a protocol it no
    /// longer implements, and any device can repair an abandoned transaction.
    private func shouldRecoverLegacySession(
        _ session: PlaybackHandoffSession,
        at date: Date = Date()
    ) -> Bool {
        guard let request = session.request,
              session.snapshotID != nil else {
            return true
        }
        return request.isExpired(at: date)
            || session.owner.id == device.id
            || request.destination.id == device.id
    }

    private func exactLegacyRecovery(
        _ expected: PlaybackHandoffSession,
        matches current: PlaybackHandoffSession
    ) -> Bool {
        current.schemaVersion == expected.schemaVersion
            && current.sessionID == expected.sessionID
            && current.owner == expected.owner
            && current.ownershipRevision == expected.ownershipRevision
            && current.state == .active
            && current.request == nil
            && current.snapshotID == nil
    }

    func handleRemoteNotification() async {
        await refresh()
    }

    /// Keeps a notification window open until the source has durably prepared
    /// its paused snapshot or the transaction reaches a terminal state. Timing
    /// out never cancels the coordinator transaction.
    func handleRemoteNotificationAndWaitForOutgoingTransfer(
        timeout: TimeInterval
    ) async -> PlaybackHandoffRemoteNotificationOutcome {
        let observedBeforeRefresh = latestSession
        let deadline = Date().addingTimeInterval(max(timeout, 0))

        guard await refreshSession() else { return .failed }

        guard let requestID = activeOutgoingRequestID else {
            return latestSession != observedBeforeRefresh ? .newData : .noData
        }

        while true {
            let session = latestSession?.session
            let reachedPrepared = session?.owner.id == device.id
                && session?.state == .prepared
                && session?.request?.id == requestID
                && session?.snapshotID != nil
            if reachedPrepared {
                return latestSession != observedBeforeRefresh ? .newData : .noData
            }

            if transferPhase == .failed {
                return .failed
            }
            let isTerminal = activeOutgoingRequestID != requestID
                || outgoingTask == nil
            if isTerminal {
                return latestSession != observedBeforeRefresh ? .newData : .noData
            }

            guard !Task.isCancelled else { return .failed }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return .failed }
            do {
                try await sleep(
                    seconds: min(max(timing.pollInterval, 0.01), remaining)
                )
            } catch {
                return .failed
            }
        }
    }

    /// Moves playback from the current remote owner. This method intentionally
    /// does not throw: UI observes `transferPhase` and `transferError`.
    func takeOver() async {
        await takeOver(advertisedIdentity: nil)
    }

    private func takeOver(
        advertisedIdentity: PlaybackHandoffActivityIdentity?
    ) async {
        // Reserve the intent before the first suspension. Main-actor methods
        // are reentrant across awaits, so the request UUID alone is too late to
        // prevent a double tap from starting two fetch/CAS transactions.
        guard !takeoverIntentInProgress,
              activeDestinationRequestID == nil else { return }
        let requestID = UUID()
        takeoverIntentInProgress = true
        transferPhase = .requesting
        transferError = nil
        updatePublishedState()
        freezeRemoteProgress(for: requestID)
        defer {
            releaseRemoteProgressFreeze(for: requestID)
            takeoverIntentInProgress = false
            updatePublishedState()
        }

        do {
            try player.beginIncomingTransfer(transferID: requestID)
            try await performTakeover(
                advertisedIdentity: advertisedIdentity,
                requestID: requestID
            )
        } catch {
            player.rollbackIncomingTransfer(transferID: requestID)
            setFailure(error)
        }
    }

    /// Configures the NSUserActivity created by SwiftUI's `userActivity`
    /// modifier. Only the current owner advertises it.
    func configure(_ activity: NSUserActivity) {
        advertisedActivity = activity
        activity.delegate = self
        activity.title = handoffTitle
        activity.isEligibleForHandoff = shouldAdvertise
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.supportsContinuationStreams = true
        activity.requiredUserInfoKeys = Set([
            PlaybackHandoffActivityKeys.sessionID,
            PlaybackHandoffActivityKeys.ownerDeviceID,
            PlaybackHandoffActivityKeys.ownershipRevision
        ])
        update(activity: activity)
    }

    /// Handles native Handoff. Continuation streams accelerate the same
    /// CloudKit transaction; CloudKit remains the authoritative ownership lock.
    func continueUserActivity(_ activity: NSUserActivity) {
        guard activity.activityType == PlaybackHandoffActivityKeys.activityType else { return }
        guard let advertisedIdentity = PlaybackHandoffActivityIdentity(
            userInfo: activity.userInfo
        ) else {
            setFailure(PlaybackHandoffError.staleActivity)
            return
        }
        activity.getContinuationStreams { [weak self] input, output, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let input, let output {
                    self.installStream(input: input, output: output)
                }
                await self.takeOver(advertisedIdentity: advertisedIdentity)
            }
        }
    }

    private func bootstrapAndMonitor() async {
        await refresh()
        var lastPresencePublish = Date.distantPast

        while !Task.isCancelled {
            do {
                try await sleep(seconds: timing.ownerRefreshInterval)
            } catch {
                return
            }
            await refresh()

            if player.hasLocalPlaybackOwnership,
               Date().timeIntervalSince(lastPresencePublish) >= timing.presencePublishInterval {
                lastPresencePublish = Date()
                await publishPresence()
            }
        }
    }

    private func observePlayer() {
        player.$hasLocalPlaybackOwnership
            .removeDuplicates()
            .sink { [weak self] ownsPlayback in
                guard let self else { return }
                isLocalOwner = ownsPlayback
                updatePublishedState()
                schedulePresencePublish()
            }
            .store(in: &cancellables)

        player.$currentTrack
            .map { $0?.id }
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                updatePublishedState()
                schedulePresencePublish()
            }
            .store(in: &cancellables)

        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                updatePublishedState()
                schedulePresencePublish()
            }
            .store(in: &cancellables)

        player.$playbackPositionDiscontinuityRevision
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.schedulePresencePublish()
            }
            .store(in: &cancellables)

        player.progress.$duration
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.schedulePresencePublish()
            }
            .store(in: &cancellables)
    }

    private func schedulePresencePublish() {
        guard player.hasLocalPlaybackOwnership || player.isPlaying else { return }
        presenceTask?.cancel()
        presenceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
            } catch {
                return
            }
            await self?.publishPresence()
        }
    }

    private func createInitialSessionIfNeeded() async throws {
        guard player.currentTrack != nil,
              player.hasLocalPlaybackOwnership || player.isPlaying else {
            updatePublishedState()
            return
        }

        let session = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: device,
            ownershipRevision: max(player.localPlaybackOwnershipRevision, 0),
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: localTrackSummary()
        )

        do {
            let saved = try await store.saveSession(session, condition: .createIfMissing)
            latestSession = saved
            lastPublishedPositionDiscontinuityRevision =
                player.playbackPositionDiscontinuityRevision
            reconcile(saved)
        } catch {
            // Another device may have created the singleton between our fetch
            // and save. Fetch it and honor that owner instead of overwriting it.
            if let current = try await fetchCompatibleSession() {
                latestSession = current
                reconcile(current)
            } else {
                throw error
            }
        }
    }

    private func publishPresence() async {
        guard player.hasLocalPlaybackOwnership || player.isPlaying else { return }

        do {
            guard let current = try await fetchCompatibleSession() else {
                try await createInitialSessionIfNeeded()
                return
            }
            latestSession = current
            let session = current.session

            if session.owner.id != device.id {
                guard Self.shouldClaimPlayback(
                    session: session,
                    deviceID: device.id,
                    hasCurrentTrack: player.currentTrack != nil,
                    isPlaying: player.isPlaying
                ), let summary = localTrackSummary() else {
                    reconcile(current)
                    return
                }
                let claimed = PlaybackHandoffSession(
                    sessionID: session.sessionID,
                    owner: device,
                    ownershipRevision: session.ownershipRevision + 1,
                    state: .active,
                    request: nil,
                    snapshotID: nil,
                    summary: summary
                )
                let saved = try await store.saveSession(
                    claimed,
                    condition: .ifUnchanged(version: current.version)
                )
                latestSession = saved
                lastPublishedPositionDiscontinuityRevision =
                    player.playbackPositionDiscontinuityRevision
                player.setLocalPlaybackOwnership(
                    true,
                    revision: saved.session.ownershipRevision
                )
                reconcile(saved)
                return
            }

            guard player.hasLocalPlaybackOwnership,
                  session.state == .active else {
                reconcile(current)
                return
            }

            if session.playbackReservedUntil != nil,
               activeDestinationRequestID != nil {
                // An ambiguous/lost claim response can let the monitor observe
                // our committed ownership before restorePreparedTransferAndClaim
                // returns. Do not clear the reservation until that exact
                // destination transaction has locally committed the player.
                return
            }

            if let reservedUntil = session.playbackReservedUntil,
               reservedUntil > Date(),
               player.hasPendingPlaybackIntent,
               !player.isPlaying {
                // Commit succeeded, but AVPlayer has not actually started yet.
                // Keep the paused reservation instead of publishing a false
                // playing anchor or making the epoch claimable too early.
                return
            }

            let summary = localTrackSummary()
            let positionDiscontinuityRevision =
                player.playbackPositionDiscontinuityRevision
            let positionDidJump = lastPublishedPositionDiscontinuityRevision
                != positionDiscontinuityRevision
            let needsUpdate = session.playbackReservedUntil != nil
                || positionDidJump || presenceNeedsUpdate(
                    from: session.summary,
                    to: summary
                )
            guard needsUpdate else { return }
            let updated = PlaybackHandoffSession(
                sessionID: session.sessionID,
                owner: device,
                ownershipRevision: session.ownershipRevision,
                state: .active,
                request: nil,
                snapshotID: nil,
                summary: summary
            )
            let saved = try await store.saveSession(
                updated,
                condition: .ifUnchanged(version: current.version)
            )
            latestSession = saved
            lastPublishedPositionDiscontinuityRevision =
                positionDiscontinuityRevision
            reconcile(saved)
        } catch {
            await refresh()
        }
    }

    private func performTakeover(
        advertisedIdentity: PlaybackHandoffActivityIdentity?,
        requestID: UUID
    ) async throws {
        try await store.prepare()
        guard var envelope = try await fetchCompatibleSession() else {
            throw PlaybackHandoffError.noRemotePlayback
        }
        latestSession = envelope
        reconcile(envelope)

        if let advertisedIdentity,
           !advertisedIdentity.matches(envelope.session) {
            throw PlaybackHandoffError.staleActivity
        }

        if envelope.session.owner.id == device.id {
            throw PlaybackHandoffError.noRemotePlayback
        }
        if let existing = envelope.session.request {
            if existing.isExpired() {
                envelope = try await cancelExpiredRequest(envelope, request: existing)
            } else {
                throw PlaybackHandoffError.requestInProgress(
                    deviceName: existing.destination.name
                )
            }
        }
        guard envelope.session.hasActivePlayingSummary else {
            throw PlaybackHandoffError.noRemotePlayback
        }

        let source = envelope.session.owner
        activeDestinationRequestID = requestID
        transferPhase = .requesting
        updatePublishedState()

        let requestedAt = Date()
        let request = PlaybackHandoffRequest(
            id: requestID,
            destination: device,
            requestedAt: requestedAt,
            expiresAt: requestedAt.addingTimeInterval(
                timing.requestAcknowledgementTimeout
            )
        )
        let requested = PlaybackHandoffSession(
            sessionID: envelope.session.sessionID,
            owner: source,
            ownershipRevision: envelope.session.ownershipRevision,
            state: .requested,
            request: request,
            snapshotID: nil,
            summary: envelope.session.summary?.paused(at: requestedAt)
        )

        do {
            envelope = try await store.saveSession(
                requested,
                condition: .ifUnchanged(version: envelope.version)
            )
            latestSession = envelope
            reconcile(envelope)
            transferPhase = .waitingForSource
            sendStreamMessage(
                kind: .request,
                requestID: requestID,
                session: envelope.session
            )

            try await receiveAndClaimTransfer(
                requested: envelope,
                requestID: requestID,
                sessionID: requested.sessionID,
                source: source
            )
            activeDestinationRequestID = nil
            transferPhase = .idle
            transferError = nil
            updatePublishedState()
            schedulePresencePublish()
        } catch {
            await rollbackDestinationRequest(
                requestID: requestID,
                source: source,
                sessionID: requested.sessionID,
                sourceOwnershipRevision: requested.ownershipRevision,
                reason: error
            )
            activeDestinationRequestID = nil
            throw error
        }
    }

    private func receiveAndClaimTransfer(
        requested: VersionedPlaybackHandoffSession,
        requestID: UUID,
        sessionID: UUID,
        source: PlaybackHandoffDevice
    ) async throws {
        let deadline = requested.session.request?.expiresAt
            ?? Date().addingTimeInterval(timing.requestAcknowledgementTimeout)

        while Date() < deadline {
            try Task.checkCancellation()
            if let envelope = try await fetchCompatibleSession() {
                latestSession = envelope
                reconcile(envelope)
                let session = envelope.session
                guard session.sessionID == sessionID else {
                    throw PlaybackHandoffError.invalidSession
                }
                guard session.owner.id == source.id else {
                    throw PlaybackHandoffError.ownershipChanged
                }
                guard let request = session.request,
                      request.id == requestID else {
                    throw PlaybackHandoffError.remoteRollback(nil)
                }

                switch session.state {
                case .requested:
                    break
                case .prepared:
                    try await restorePreparedTransferAndClaim(
                        envelope,
                        requestID: requestID,
                        source: source
                    )
                    return
                case .active, .warming, .ready:
                    throw PlaybackHandoffError.remoteRollback(nil)
                }
            }
            try await sleep(seconds: timing.pollInterval)
        }

        throw PlaybackHandoffError.sourceDidNotAcknowledge(deviceName: source.name)
    }

    private func restorePreparedTransferAndClaim(
        _ prepared: VersionedPlaybackHandoffSession,
        requestID: UUID,
        source: PlaybackHandoffDevice
    ) async throws {
        let session = prepared.session
        guard let snapshotID = session.snapshotID,
              session.request?.id == requestID else {
            throw PlaybackHandoffError.invalidSnapshot
        }

        transferPhase = .restoring
        let snapshot = try await fetchValidatedSnapshot(
            id: snapshotID,
            session: session,
            requestID: requestID,
            source: source
        )
        try await player.restoreIncomingTransfer(snapshot)

        transferPhase = .claiming
        let claimedRevision = session.ownershipRevision + 1
        let claimedSession = PlaybackHandoffSession(
            sessionID: session.sessionID,
            owner: device,
            ownershipRevision: claimedRevision,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary(from: snapshot, isPlaying: false),
            // The destination remains paused until this ownership CAS returns.
            // Reserve the new epoch so another device cannot claim it during
            // the post-CAS startup window. Presence clears the reservation with
            // an exact playback anchor after the player starts.
            playbackReservedUntil: Date().addingTimeInterval(
                Self.claimReservationDuration
            )
        )

        do {
            let claimed = try await saveClaimResolvingAmbiguity(
                claimedSession,
                prepared: prepared
            )

            latestSession = claimed
            transferPhase = .completing
            try player.commitIncomingTransfer(transferID: requestID)
            player.setLocalPlaybackOwnership(true, revision: claimedRevision)

            reconcile(claimed)
            sendStreamMessage(
                kind: .committed,
                requestID: requestID,
                session: claimed.session
            )
            try? await store.deleteSnapshot(id: snapshotID)
        } catch {
            if let claimed = latestSession,
               exactClaim(claimedSession, matches: claimed.session) {
                await rollbackCommittedClaim(claimed, source: source, reason: error)
            }
            throw error
        }
    }

    /// Internal state-machine seam used by focused store tests. A conditional
    /// CloudKit save may commit even when its response is lost.
    func saveClaimResolvingAmbiguity(
        _ expected: PlaybackHandoffSession,
        prepared: VersionedPlaybackHandoffSession
    ) async throws -> VersionedPlaybackHandoffSession {
        do {
            return try await store.saveSession(
                expected,
                condition: .ifUnchanged(version: prepared.version)
            )
        } catch {
            return try await resolveAmbiguousClaim(
                expected: expected,
                prepared: prepared,
                originalError: error
            )
        }
    }

    /// CloudKit can commit a conditional save and still lose the response. Do
    /// not roll back the restored player until a fresh authoritative record
    /// says the claim did not land; an exact intended claim is safe to commit.
    private func resolveAmbiguousClaim(
        expected: PlaybackHandoffSession,
        prepared: VersionedPlaybackHandoffSession,
        originalError: Error
    ) async throws -> VersionedPlaybackHandoffSession {
        while true {
            let current: VersionedPlaybackHandoffSession
            do {
                guard let fetched = try await fetchCompatibleSession() else {
                    await delayIgnoringCancellation(
                        seconds: max(timing.pollInterval, 0.01)
                    )
                    continue
                }
                current = fetched
            } catch {
                // The record is still authoritative even if this task was
                // cancelled after submitting the CAS. Preserve the restored
                // player and keep resolving until Cloud can prove the result.
                await delayIgnoringCancellation(
                    seconds: max(timing.pollInterval, 0.01)
                )
                continue
            }

            latestSession = current
            if exactClaim(expected, matches: current.session) {
                return current
            }
            if current.version == prepared.version,
               current.session == prepared.session {
                throw originalError
            }
            throw PlaybackHandoffError.ownershipChanged
        }
    }

    private func exactClaim(
        _ expected: PlaybackHandoffSession,
        matches current: PlaybackHandoffSession
    ) -> Bool {
        current.sessionID == expected.sessionID
            && current.owner.id == device.id
            && current.ownershipRevision == expected.ownershipRevision
            && current.state == .active
            && current.request == nil
            && current.snapshotID == nil
    }

    private func fetchValidatedSnapshot(
        id: UUID,
        session: PlaybackHandoffSession,
        requestID: UUID,
        source: PlaybackHandoffDevice
    ) async throws -> PlaybackTransferSnapshot {
        let data = try await store.fetchSnapshot(id: id)
        let snapshot = try decoder.decode(PlaybackTransferSnapshot.self, from: data)
        try snapshot.validated()
        guard snapshot.sessionID == session.sessionID,
              snapshot.transferID == requestID,
              snapshot.sourceDeviceID == source.id,
              snapshot.ownershipRevision == session.ownershipRevision else {
            throw PlaybackHandoffError.invalidSnapshot
        }
        return snapshot
    }

    private func reconcile(_ envelope: VersionedPlaybackHandoffSession) {
        let session = envelope.session
        let ownsPlayback = session.owner.id == device.id
        let lostOwnedEpoch = lastReconciledSessionID == session.sessionID
            && lastReconciledOwnerID == device.id
            && session.owner.id != device.id
            && session.ownershipRevision
                > (lastReconciledOwnershipRevision ?? Int64.min)
        if lostOwnedEpoch {
            player.stopForHandoffOwnershipLoss(
                revision: session.ownershipRevision
            )
        } else {
            player.setLocalPlaybackOwnership(
                ownsPlayback,
                revision: session.ownershipRevision
            )
        }
        lastReconciledSessionID = session.sessionID
        lastReconciledOwnerID = session.owner.id
        lastReconciledOwnershipRevision = session.ownershipRevision
        isLocalOwner = ownsPlayback
        remoteSummary = ownsPlayback ? nil : session.remoteSummary
        synchronizeRemoteProgress()
        updatePublishedState()

        let localPresenceNeedsRepair = ownsPlayback
            && session.state == .active
            && session.request == nil
            && session.snapshotID == nil
            && (session.summary?.id != player.currentTrack?.id
                || session.summary?.isPlaying != player.isPlaying)
        let canPromoteLocalPlayback = !ownsPlayback
            && player.isPlaying
            && session.canYieldToLocalPlayback
        if localPresenceNeedsRepair || canPromoteLocalPlayback {
            schedulePresencePublish()
        }

        if ownsPlayback,
           session.state != .active,
           let request = session.request,
           request.destination.id != device.id {
            if request.isExpired() {
                Task { [weak self] in
                    await self?.rollbackExpiredSourceRequest(envelope, request: request)
                }
            } else if activeOutgoingRequestID == nil {
                startOutgoingTransfer(envelope, request: request)
            }
        }
    }

    private func startOutgoingTransfer(
        _ requested: VersionedPlaybackHandoffSession,
        request: PlaybackHandoffRequest
    ) {
        guard outgoingTask == nil else { return }
        activeOutgoingRequestID = request.id
        transferPhase = .preparingSource
        transferError = nil
        updatePublishedState()

        // Once the authoritative request has been reconciled, stop the source
        // before yielding back to the run loop. `runOutgoingTransfer` repeats
        // this idempotent capture so any synchronous error still follows the
        // normal rollback path.
        if requested.session.state == .requested {
            _ = try? player.pauseAndCaptureOutgoingTransfer(
                sessionID: requested.session.sessionID,
                transferID: request.id,
                sourceDeviceID: device.id,
                sourceDeviceName: device.name,
                ownershipRevision: requested.session.ownershipRevision
            )
        }
        outgoingTask = Task { [weak self] in
            guard let self else { return }
            let replacement = await runOutgoingTransfer(requested, request: request)
            outgoingTask = nil
            activeOutgoingRequestID = nil

            // Reconciliation was intentionally held back by the old active
            // request ID. Only a freshly fetched, different requested record
            // may be replayed here; reusing latestSession could resurrect the
            // stale request when rollback itself could not refetch CloudKit.
            if let replacement {
                reconcile(replacement)
            }
        }
    }

    private func runOutgoingTransfer(
        _ requested: VersionedPlaybackHandoffSession,
        request: PlaybackHandoffRequest
    ) async -> VersionedPlaybackHandoffSession? {
        transferPhase = .preparingSource
        transferError = nil
        var snapshot: PlaybackTransferSnapshot?
        let snapshotID = requested.session.snapshotID ?? request.id
        var snapshotIDs = Set<UUID>()

        do {
            if requested.session.state == .prepared {
                let preparedSnapshot = try await fetchValidatedSnapshot(
                    id: snapshotID,
                    session: requested.session,
                    requestID: request.id,
                    source: device
                )
                try await waitForOutgoingResolution(
                    requested,
                    request: request,
                    snapshot: preparedSnapshot
                )
                await deleteSnapshots([snapshotID])
                return nil
            }

            guard requested.session.state == .requested else {
                throw PlaybackHandoffError.invalidSession
            }
            let captured = try player.pauseAndCaptureOutgoingTransfer(
                sessionID: requested.session.sessionID,
                transferID: request.id,
                sourceDeviceID: device.id,
                sourceDeviceName: device.name,
                ownershipRevision: requested.session.ownershipRevision
            )
            snapshot = captured
            let data = try encoder.encode(captured)
            try await store.saveSnapshot(data, id: snapshotID)
            snapshotIDs.insert(snapshotID)
            try Task.checkCancellation()

            let extendedRequest = extended(request)
            let preparedSession = PlaybackHandoffSession(
                sessionID: requested.session.sessionID,
                owner: device,
                ownershipRevision: requested.session.ownershipRevision,
                state: .prepared,
                request: extendedRequest,
                snapshotID: snapshotID,
                summary: trackSummary(from: captured, isPlaying: false)
            )
            let prepared = try await store.saveSession(
                preparedSession,
                condition: .ifUnchanged(version: requested.version)
            )
            latestSession = prepared
            reconcile(prepared)
            transferPhase = .completing
            sendStreamMessage(
                kind: .prepared,
                requestID: request.id,
                session: prepared.session,
                snapshotID: snapshotID
            )
            try await waitForOutgoingResolution(
                prepared,
                request: extendedRequest,
                snapshot: captured
            )
            await deleteSnapshots(snapshotIDs)
            return nil
        } catch {
            let replacement = await rollbackOutgoing(
                requestID: request.id,
                fallback: requested,
                snapshot: snapshot,
                snapshotIDs: snapshotIDs,
                reason: error
            )
            setFailure(error)
            return replacement
        }
    }

    private func extended(
        _ request: PlaybackHandoffRequest
    ) -> PlaybackHandoffRequest {
        PlaybackHandoffRequest(
            id: request.id,
            destination: request.destination,
            requestedAt: request.requestedAt,
            expiresAt: Date().addingTimeInterval(timing.preparedCommitTimeout)
        )
    }

    private func deleteSnapshots(_ ids: Set<UUID>) async {
        for id in ids {
            try? await store.deleteSnapshot(id: id)
        }
    }

    private func waitForOutgoingResolution(
        _ prepared: VersionedPlaybackHandoffSession,
        request: PlaybackHandoffRequest,
        snapshot: PlaybackTransferSnapshot
    ) async throws {
        while Date() < request.expiresAt {
            try Task.checkCancellation()
            guard let current = try await fetchCompatibleSession() else {
                throw PlaybackHandoffError.invalidSession
            }
            latestSession = current
            let session = current.session
            guard session.sessionID == prepared.session.sessionID else {
                throw PlaybackHandoffError.invalidSession
            }

            if session.owner.id != device.id {
                guard session.state == .active,
                      session.owner.id == request.destination.id,
                      session.ownershipRevision > snapshot.ownershipRevision else {
                    throw PlaybackHandoffError.ownershipChanged
                }
                player.completeOutgoingHandoff(transferID: request.id)
                player.setLocalPlaybackOwnership(false, revision: session.ownershipRevision)
                latestSession = current
                reconcile(current)
                transferPhase = .idle
                transferError = nil
                return
            }

            if session.state == .active && session.request == nil {
                guard session.ownershipRevision == snapshot.ownershipRevision else {
                    throw PlaybackHandoffError.ownershipChanged
                }
                player.rollbackOutgoingTransfer(transferID: request.id)
                reconcile(current)
                transferPhase = .idle
                return
            }
            guard session.state == .prepared, session.request?.id == request.id else {
                throw PlaybackHandoffError.remoteRollback(nil)
            }
            try await sleep(seconds: timing.pollInterval)
        }
        throw PlaybackHandoffError.requestExpired
    }

    /// Resolve a destination rollback against fresh Cloud state. Conditional
    /// saves can either fail before committing or commit and lose their
    /// response, so a one-shot best-effort save is not sufficient here.
    ///
    /// Internal visibility is intentional: focused store tests exercise the
    /// ambiguous-save recovery without requiring a real CloudKit container.
    func rollbackDestinationRequest(
        requestID: UUID,
        source: PlaybackHandoffDevice,
        sessionID: UUID,
        sourceOwnershipRevision: Int64,
        reason: Error
    ) async {
        transferPhase = .rollingBack

        var snapshotsToDelete = Set<UUID>()
        while true {
            let current: VersionedPlaybackHandoffSession
            do {
                guard let fetched = try await fetchCompatibleSession() else {
                    await delayIgnoringCancellation(
                        seconds: max(timing.pollInterval, 0.01)
                    )
                    continue
                }
                current = fetched
            } catch {
                // Once a request or claim mutation has been submitted, task
                // cancellation and transient reads cannot prove its outcome.
                // Keep the local player rolled back while Cloud is unreadable.
                await delayIgnoringCancellation(
                    seconds: max(timing.pollInterval, 0.01)
                )
                continue
            }

            latestSession = current
            let session = current.session

            // This includes a successful save whose response was lost and a
            // source-side rollback.
            if session.sessionID == sessionID,
               session.owner.id == source.id,
               session.state == .active,
               session.request == nil {
                reconcile(current)
                sendStreamMessage(
                    kind: .rollback,
                    requestID: requestID,
                    session: session,
                    errorMessage: reason.localizedDescription
                )
                await deleteSnapshots(snapshotsToDelete)
                return
            }

            let isMatchingRequest: Bool
            switch session.state {
            case .requested, .warming, .ready, .prepared:
                isMatchingRequest = session.sessionID == sessionID
                    && session.owner.id == source.id
                    && session.ownershipRevision == sourceOwnershipRevision
                    && session.request?.id == requestID
            case .active:
                isMatchingRequest = false
            }

            let isMatchingLocalClaim = session.sessionID == sessionID
                && session.owner.id == device.id
                && session.ownershipRevision == sourceOwnershipRevision + 1
                && session.state == .active
                && session.request == nil
                && session.snapshotID == nil

            guard isMatchingRequest || isMatchingLocalClaim else {
                // A readable different owner/session/request/revision is a
                // definitive outcome. It must not be overwritten by cleanup
                // for this superseded transaction.
                reconcile(current)
                return
            }

            if (isMatchingRequest || isMatchingLocalClaim),
               let snapshotID = session.snapshotID {
                snapshotsToDelete.insert(snapshotID)
            }
            let rollback = PlaybackHandoffSession(
                sessionID: sessionID,
                owner: source,
                ownershipRevision: isMatchingLocalClaim
                    ? session.ownershipRevision + 1
                    : session.ownershipRevision,
                state: .active,
                request: nil,
                snapshotID: nil,
                summary: session.summary?.reportingPlayback(false)
            )

            do {
                let saved = try await store.saveSession(
                    rollback,
                    condition: .ifUnchanged(version: current.version)
                )
                latestSession = saved
                reconcile(saved)
                sendStreamMessage(
                    kind: .rollback,
                    requestID: requestID,
                    session: saved.session,
                    errorMessage: reason.localizedDescription
                )
                await deleteSnapshots(snapshotsToDelete)
                return
            } catch {
                // Refetch before deciding whether the CAS failed or committed
                // and merely lost its response. An unchanged exact envelope
                // is safe to retry; any other readable state is handled above.
                await delayIgnoringCancellation(
                    seconds: max(timing.pollInterval, 0.01)
                )
            }
        }
    }

    private func rollbackOutgoing(
        requestID: UUID,
        fallback: VersionedPlaybackHandoffSession,
        snapshot: PlaybackTransferSnapshot?,
        snapshotIDs: Set<UUID>,
        reason: Error
    ) async -> VersionedPlaybackHandoffSession? {
        transferPhase = .rollingBack
        var assetsToDelete = snapshotIDs

        while !Task.isCancelled {
            guard let current = await fetchReadableSessionForOutgoingRollback() else {
                // Cancellation is the only way out without an authoritative
                // record. Keep PlayerStore's outgoing gate and resume intent;
                // an unknown Cloud outcome must never be treated as a claim.
                return nil
            }
            latestSession = current
            if current.session.request?.id == requestID,
               let snapshotID = current.session.snapshotID {
                assetsToDelete.insert(snapshotID)
            }

            if current.session.sessionID == fallback.session.sessionID,
               current.session.owner.id == device.id,
               current.session.state == .active,
               current.session.request == nil,
               current.session.ownershipRevision
                    == fallback.session.ownershipRevision {
                player.rollbackOutgoingTransfer(transferID: requestID)
                reconcile(current)
                await deleteSnapshots(assetsToDelete)
                return nil
            }

            guard outgoingContextMatches(
                current.session,
                expected: fallback.session
            ) else {
                let expectedDestinationID = fallback.session.request?.destination.id
                let didCommitExpectedHandoff =
                    current.session.sessionID == fallback.session.sessionID
                    && current.session.owner.id == expectedDestinationID
                    && current.session.state == .active
                    && current.session.request == nil
                    && current.session.snapshotID == nil
                    && current.session.ownershipRevision
                        > fallback.session.ownershipRevision
                if didCommitExpectedHandoff {
                    player.completeOutgoingHandoff(transferID: requestID)
                } else {
                    player.finalizeOutgoingTransfer(transferID: requestID)
                }
                reconcile(current)
                let replacementRequest = replacementRequestEnvelope(
                    current,
                    replacing: requestID
                )
                await deleteSnapshots(assetsToDelete)
                return replacementRequest
            }

            if current.session.request?.id == requestID,
               (current.session.state == .requested
                    || current.session.state == .prepared) {
                let rollback = PlaybackHandoffSession(
                    sessionID: current.session.sessionID,
                    owner: device,
                    ownershipRevision: current.session.ownershipRevision,
                    state: .active,
                    request: nil,
                    snapshotID: nil,
                    summary: snapshot.flatMap {
                        trackSummary(from: $0, isPlaying: false)
                    } ?? localTrackSummary()?.reportingPlayback(false)
                )
                do {
                    let saved = try await store.saveSession(
                        rollback,
                        condition: .ifUnchanged(version: current.version)
                    )
                    latestSession = saved
                    player.rollbackOutgoingTransfer(transferID: requestID)
                    reconcile(saved)
                    sendStreamMessage(
                        kind: .rollback,
                        requestID: requestID,
                        session: saved.session,
                        errorMessage: reason.localizedDescription
                    )
                    await deleteSnapshots(assetsToDelete)
                    return nil
                } catch {
                    do {
                        try await sleep(seconds: max(timing.pollInterval, 0.01))
                    } catch {
                        return nil
                    }
                    continue
                }
            } else if let replacementRequest = replacementRequestEnvelope(
                current,
                replacing: requestID
            ) {
                // Keep the source paused while moving its original resume intent
                // directly onto request 2. Resuming between requests would allow
                // a short burst of duplicate audio.
                if let replacementID = replacementRequest.session.request?.id {
                    player.retargetOutgoingTransfer(
                        from: requestID,
                        to: replacementID
                    )
                }
                reconcile(current)
                await deleteSnapshots(assetsToDelete)
                return replacementRequest
            } else {
                // A newer requested/prepared transfer still names this device
                // as owner but is already beyond its safe request, so
                // it does not authorize resuming the superseded snapshot.
                player.finalizeOutgoingTransfer(transferID: requestID)
                reconcile(current)
                await deleteSnapshots(assetsToDelete)
                return nil
            }
        }

        // Preserve the matching transfer on cancellation for the same reason
        // as an unreadable fetch: no authoritative owner has been observed.
        return nil
    }

    private func fetchReadableSessionForOutgoingRollback(
    ) async -> VersionedPlaybackHandoffSession? {
        while !Task.isCancelled {
            do {
                if let current = try await fetchCompatibleSession() {
                    return current
                }
            } catch {
                // A push or later monitor pass is only a hint. Keep polling the
                // singleton until ownership can be resolved authoritatively.
            }

            do {
                try await sleep(seconds: max(timing.pollInterval, 0.01))
            } catch {
                return nil
            }
        }
        return nil
    }

    private func replacementRequestEnvelope(
        _ current: VersionedPlaybackHandoffSession,
        replacing oldRequestID: UUID
    ) -> VersionedPlaybackHandoffSession? {
        guard current.session.owner.id == device.id,
              current.session.state == .requested,
              let request = current.session.request,
              request.id != oldRequestID else {
            return nil
        }
        return current
    }

    /// A source snapshot may resume only while the exact Cloud ownership epoch
    /// that created it is still current. Same-device records with a different
    /// session or revision may represent a later transfer and are not safe.
    private func outgoingContextMatches(
        _ current: PlaybackHandoffSession,
        expected: PlaybackHandoffSession
    ) -> Bool {
        current.sessionID == expected.sessionID
            && current.owner.id == device.id
            && current.ownershipRevision == expected.ownershipRevision
    }

    /// Internal for the recovery regression that verifies the outer
    /// destination rollback can finish a failed one-shot compensation.
    func rollbackCommittedClaim(
        _ claimed: VersionedPlaybackHandoffSession,
        source: PlaybackHandoffDevice,
        reason: Error
    ) async {
        let rollback = PlaybackHandoffSession(
            sessionID: claimed.session.sessionID,
            owner: source,
            ownershipRevision: claimed.session.ownershipRevision + 1,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: claimed.session.summary?.reportingPlayback(false)
        )
        if let saved = try? await store.saveSession(
            rollback,
            condition: .ifUnchanged(version: claimed.version)
        ) {
            latestSession = saved
            player.setLocalPlaybackOwnership(false, revision: saved.session.ownershipRevision)
            reconcile(saved)
            sendStreamMessage(
                kind: .rollback,
                requestID: activeDestinationRequestID ?? UUID(),
                session: saved.session,
                errorMessage: reason.localizedDescription
            )
        }
    }

    private func cancelExpiredRequest(
        _ current: VersionedPlaybackHandoffSession,
        request: PlaybackHandoffRequest
    ) async throws -> VersionedPlaybackHandoffSession {
        let expiredSnapshotID = current.session.snapshotID
        let active = PlaybackHandoffSession(
            sessionID: current.session.sessionID,
            owner: current.session.owner,
            ownershipRevision: current.session.ownershipRevision,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: current.session.owner.id == device.id
                ? localTrackSummary()
                : current.session.summary?.reportingPlayback(false)
        )
        let saved = try await store.saveSession(
            active,
            condition: .ifUnchanged(version: current.version)
        )
        if let expiredSnapshotID {
            try? await store.deleteSnapshot(id: expiredSnapshotID)
        }
        return saved
    }

    private func rollbackExpiredSourceRequest(
        _ current: VersionedPlaybackHandoffSession,
        request: PlaybackHandoffRequest
    ) async {
        guard activeOutgoingRequestID == nil else { return }
        if let saved = try? await cancelExpiredRequest(current, request: request) {
            latestSession = saved
            player.rollbackOutgoingTransfer(transferID: request.id)
            reconcile(saved)
        }
    }

    private func updatePublishedState() {
        shouldAdvertise = Self.shouldAdvertisePlayback(
            session: latestSession?.session,
            deviceID: device.id,
            isLocalOwner: isLocalOwner,
            hasCurrentTrack: player.currentTrack != nil,
            isPlaying: player.isPlaying
        )
        let hasTakeoverCandidate = latestSession.map {
            $0.session.owner.id != device.id
                && $0.session.hasActivePlayingSummary
        } ?? false
        canTakeOver = !isLocalOwner
            && remoteSummary?.track?.isPlaying == true
            && hasTakeoverCandidate
            && !takeoverIntentInProgress
            && !transferPhase.isInProgress
        updateAdvertisedActivity()
    }

    private func synchronizeRemoteProgress() {
        remoteProgressTask?.cancel()
        remoteProgressTask = nil

        guard !isLocalOwner,
              let summary = remoteSummary?.track else {
            remoteProgress.update(elapsed: 0, duration: 0)
            return
        }

        // Takeover freezes the destination's read-only preview before its first
        // network suspension. Polling/reconciliation must not restart that
        // timeline while the source is pausing and the destination is restoring.
        guard frozenRemoteProgressRequestID == nil else { return }

        updateRemoteProgress(from: summary, at: Date())
        guard summary.isPlaying else { return }

        let trackID = summary.id
        let capturedAt = summary.capturedAt
        remoteProgressTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    return
                }

                guard let self,
                      !self.isLocalOwner,
                      let current = self.remoteSummary?.track,
                      current.id == trackID,
                      current.capturedAt == capturedAt else { return }

                self.updateRemoteProgress(from: current, at: Date())
                if current.duration > 0,
                   self.remoteProgress.elapsed >= current.duration {
                    return
                }
            }
        }
    }

    private func freezeRemoteProgress(for requestID: UUID) {
        remoteProgressTask?.cancel()
        remoteProgressTask = nil
        if let summary = remoteSummary?.track {
            updateRemoteProgress(from: summary, at: Date())
        }
        frozenRemoteProgressRequestID = requestID
    }

    private func releaseRemoteProgressFreeze(for requestID: UUID) {
        guard frozenRemoteProgressRequestID == requestID else { return }
        frozenRemoteProgressRequestID = nil
        synchronizeRemoteProgress()
    }

    private func updateRemoteProgress(
        from summary: PlaybackHandoffTrackSummary,
        at date: Date
    ) {
        remoteProgress.update(
            elapsed: summary.estimatedPosition(at: date),
            duration: summary.duration
        )
    }

    static func shouldAdvertisePlayback(
        session: PlaybackHandoffSession?,
        deviceID: String,
        isLocalOwner: Bool,
        hasCurrentTrack: Bool,
        isPlaying: Bool
    ) -> Bool {
        isLocalOwner
            && hasCurrentTrack
            && isPlaying
            && session?.owner.id == deviceID
            && session?.hasActivePlayingSummary == true
    }

    static func shouldClaimPlayback(
        session: PlaybackHandoffSession?,
        deviceID: String,
        hasCurrentTrack: Bool,
        isPlaying: Bool
    ) -> Bool {
        hasCurrentTrack
            && isPlaying
            && session?.owner.id != deviceID
            && session?.canYieldToLocalPlayback == true
    }

    private func localTrackSummary() -> PlaybackHandoffTrackSummary? {
        guard let track = player.currentTrack else { return nil }
        let playback = player.companionPlaybackSnapshot()
        return PlaybackHandoffTrackSummary(
            track: track,
            position: playback.elapsed,
            duration: playback.duration,
            isPlaying: player.isPlaying
        )
    }

    private func trackSummary(
        from snapshot: PlaybackTransferSnapshot,
        isPlaying: Bool? = nil
    ) -> PlaybackHandoffTrackSummary? {
        guard let track = snapshot.currentTrack else { return nil }
        return PlaybackHandoffTrackSummary(
            track: track,
            position: snapshot.position,
            duration: snapshot.duration,
            isPlaying: isPlaying ?? snapshot.shouldResume,
            capturedAt: snapshot.capturedAt
        )
    }

    private func presenceNeedsUpdate(
        from oldValue: PlaybackHandoffTrackSummary?,
        to newValue: PlaybackHandoffTrackSummary?
    ) -> Bool {
        guard let oldValue, let newValue else { return oldValue != newValue }
        return oldValue.id != newValue.id
            || oldValue.isPlaying != newValue.isPlaying
            || abs(oldValue.position - newValue.position) >= timing.presencePublishInterval / 2
            || abs(oldValue.duration - newValue.duration) >= 0.5
    }

    private func setFailure(_ error: Error) {
        transferPhase = .failed
        transferError = error.localizedDescription
        updatePublishedState()
    }

    private func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        let nanoseconds = UInt64(min(seconds, 3_600) * 1_000_000_000)
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    /// Used only after a mutating request has an ambiguous response. Task
    /// cancellation cannot make that remote mutation un-happen, so resolution
    /// continues at a bounded polling rate until Cloud is readable again.
    private func delayIgnoringCancellation(seconds: TimeInterval) async {
        let delay = max(min(seconds, 3_600), 0)
        guard delay > 0 else {
            await Task.yield()
            return
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                continuation.resume()
            }
        }
    }

    private var handoffTitle: String {
        if let title = player.currentTrack?.title, !title.isEmpty {
            return "Continue \(title)"
        }
        return "Continue Playback"
    }

    private func updateAdvertisedActivity() {
        guard let activity = advertisedActivity else { return }
        activity.title = handoffTitle
        activity.isEligibleForHandoff = shouldAdvertise
        update(activity: activity)
        activity.needsSave = true
    }

    private func update(activity: NSUserActivity) {
        guard let session = latestSession?.session,
              session.owner.id == device.id else {
            activity.userInfo = nil
            return
        }
        var info: [String: Any] = [
            PlaybackHandoffActivityKeys.sessionID: session.sessionID.uuidString,
            PlaybackHandoffActivityKeys.ownerDeviceID: device.id,
            PlaybackHandoffActivityKeys.ownerDeviceName: device.name,
            PlaybackHandoffActivityKeys.ownerPlatform: device.platform.rawValue,
            PlaybackHandoffActivityKeys.ownershipRevision: NSNumber(
                value: session.ownershipRevision
            )
        ]
        if let summary = session.summary {
            info[PlaybackHandoffActivityKeys.trackID] = summary.id
            info[PlaybackHandoffActivityKeys.trackTitle] = summary.title
            info[PlaybackHandoffActivityKeys.trackArtist] = summary.artist
        }
        activity.userInfo = info
        activity.targetContentIdentifier = session.sessionID.uuidString
    }

    private func installStream(input: InputStream, output: OutputStream) {
        streamChannel?.close()
        let channel = PlaybackHandoffStreamChannel(input: input, output: output)
        channel.setHandlers(
            onMessage: { [weak self] message in
                Task { @MainActor [weak self] in
                    await self?.handleStreamMessage(message)
                }
            },
            onClose: { [weak self, weak channel] _ in
                Task { @MainActor [weak self, weak channel] in
                    guard let self, self.streamChannel === channel else { return }
                    self.streamChannel = nil
                }
            }
        )
        streamChannel = channel
    }

    private func handleStreamMessage(_ message: PlaybackHandoffStreamMessage) async {
        guard message.sender.id != device.id else { return }
        switch message.kind {
        case .rollback:
            await refresh()
            if activeDestinationRequestID == message.requestID {
                setFailure(PlaybackHandoffError.remoteRollback(message.errorMessage))
            }
        case .request, .warming, .ready, .prepared, .committed, .refresh:
            await refresh()
        }
    }

    private func sendStreamMessage(
        kind: PlaybackHandoffStreamMessage.Kind,
        requestID: UUID,
        session: PlaybackHandoffSession,
        snapshotID: UUID? = nil,
        errorMessage: String? = nil
    ) {
        guard let streamChannel else { return }
        let message = PlaybackHandoffStreamMessage(
            kind: kind,
            requestID: requestID,
            sessionID: session.sessionID,
            sender: device,
            ownershipRevision: session.ownershipRevision,
            snapshotID: snapshotID,
            errorMessage: errorMessage
        )
        Task {
            try? await streamChannel.send(message)
        }
    }
}

extension PlaybackHandoffCoordinator: NSUserActivityDelegate {
    nonisolated func userActivity(
        _ userActivity: NSUserActivity,
        didReceive inputStream: InputStream,
        outputStream: OutputStream
    ) {
        Task { @MainActor [weak self] in
            self?.installStream(input: inputStream, output: outputStream)
        }
    }
}
