import Foundation
import XCTest
@testable import InnerTubeMusic

final class PlaybackHandoffCoordinatorTests: XCTestCase {
    @MainActor
    func testPlaybackProgressStateSanitizesAndClampsPresentationUpdates() {
        let progress = PlaybackProgressState()

        progress.update(elapsed: 12, duration: 10)
        XCTAssertEqual(progress.elapsed, 10)
        XCTAssertEqual(progress.duration, 10)

        progress.update(elapsed: 4, duration: 0)
        XCTAssertEqual(progress.elapsed, 4)
        XCTAssertEqual(progress.duration, 0)

        progress.update(elapsed: .infinity, duration: -.infinity)
        XCTAssertEqual(progress.elapsed, 0)
        XCTAssertEqual(progress.duration, 0)
    }

    @MainActor
    func testRemoteProgressTicksAndResetsWhenOwnershipBecomesLocal() async {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let sessionID = UUID()
        let summary = PlaybackHandoffTrackSummary(
            track: track(),
            position: 10,
            duration: 180,
            isPlaying: true,
            capturedAt: Date()
        )
        let remoteSession = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: source,
            ownershipRevision: 7,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: summary
        )
        let store = InMemoryPlaybackSessionStore(session: remoteSession)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == sessionID
        }
        XCTAssertTrue(bootstrapped)
        let initialElapsed = coordinator.remoteProgress.elapsed

        let didTick = await eventually(timeout: 1.5) {
            coordinator.remoteProgress.elapsed > initialElapsed + 0.3
        }
        XCTAssertTrue(didTick)

        let localSession = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: destination,
            ownershipRevision: 8,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: summary.reportingPlayback(false)
        )
        await store.forceSession(localSession)
        await coordinator.refresh()

        XCTAssertTrue(coordinator.isLocalOwner)
        XCTAssertNil(coordinator.remoteSummary)
        XCTAssertEqual(coordinator.remoteProgress.elapsed, 0)
        XCTAssertEqual(coordinator.remoteProgress.duration, 0)

        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(coordinator.remoteProgress.elapsed, 0)
        XCTAssertEqual(coordinator.remoteProgress.duration, 0)
    }

    @MainActor
    func testRemotePresentationPersistsWhileAnotherDestinationTransfers() async {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("phone", name: "Destination iPhone", platform: .iOS)
        let observer = device("observer", name: "Observer iPad", platform: .iOS)
        let transferRequest = request(destination: destination)
        let sessionID = UUID()
        let playingSummary = trackSummary(isPlaying: true)
        let requested = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: source,
            ownershipRevision: 9,
            state: .requested,
            request: transferRequest,
            snapshotID: nil,
            summary: playingSummary
        )
        let store = InMemoryPlaybackSessionStore(session: requested)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: observer
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == sessionID
        }
        XCTAssertTrue(bootstrapped)
        XCTAssertFalse(coordinator.canTakeOver)
        XCTAssertFalse(coordinator.shouldShowTakeover)
        XCTAssertTrue(coordinator.shouldPresentRemotePlayback)

        let prepared = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: source,
            ownershipRevision: 9,
            state: .prepared,
            request: transferRequest,
            snapshotID: transferRequest.id,
            summary: playingSummary.reportingPlayback(false)
        )
        await store.forceSession(prepared)
        await coordinator.refresh()

        XCTAssertEqual(coordinator.remoteSummary?.track?.isPlaying, false)
        XCTAssertTrue(coordinator.shouldPresentRemotePlayback)

        let paused = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: source,
            ownershipRevision: 9,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: playingSummary.reportingPlayback(false)
        )
        await store.forceSession(paused)
        await coordinator.refresh()

        XCTAssertFalse(coordinator.shouldPresentRemotePlayback)
    }

    func testRemoteTrackSummaryEstimatesPlayingProgressAndClampsToDuration() {
        let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let playing = PlaybackHandoffTrackSummary(
            track: track(),
            position: 42,
            duration: 45,
            isPlaying: true,
            capturedAt: capturedAt
        )
        let paused = PlaybackHandoffTrackSummary(
            track: track(),
            position: 42,
            duration: 180,
            isPlaying: false,
            capturedAt: capturedAt
        )

        XCTAssertEqual(
            playing.estimatedPosition(at: capturedAt.addingTimeInterval(-5)),
            42,
            accuracy: 0.001
        )
        XCTAssertEqual(
            playing.estimatedPosition(at: capturedAt.addingTimeInterval(2)),
            44,
            accuracy: 0.001
        )
        XCTAssertEqual(
            playing.estimatedPosition(at: capturedAt.addingTimeInterval(20)),
            45,
            accuracy: 0.001
        )
        XCTAssertEqual(
            paused.estimatedPosition(at: capturedAt.addingTimeInterval(20)),
            42,
            accuracy: 0.001
        )

        let frozenAt = capturedAt.addingTimeInterval(2)
        let frozen = playing.paused(at: frozenAt)
        XCTAssertFalse(frozen.isPlaying)
        XCTAssertEqual(frozen.position, 44, accuracy: 0.001)
        XCTAssertEqual(frozen.capturedAt, frozenAt)
        XCTAssertEqual(
            frozen.estimatedPosition(at: frozenAt.addingTimeInterval(20)),
            44,
            accuracy: 0.001
        )
    }

    func testClaimReservationTemporarilyBlocksPausedSessionYield() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let source = device("source", name: "Source Mac", platform: .macOS)
        let session = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 2,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary(isPlaying: false),
            playbackReservedUntil: now.addingTimeInterval(30)
        )

        XCTAssertFalse(session.canYieldToLocalPlayback(at: now))
        XCTAssertTrue(
            session.canYieldToLocalPlayback(at: now.addingTimeInterval(31))
        )
    }

    @MainActor
    func testTakeoverImmediatelyFreezesPreviewAndRequestsPausedPresence() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let capturedAt = Date()
        let playingSummary = PlaybackHandoffTrackSummary(
            track: track(),
            position: 10,
            duration: 180,
            isPlaying: true,
            capturedAt: capturedAt
        )
        let session = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 4,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: playingSummary
        )
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination,
            acknowledgementTimeout: 0.05
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
                && coordinator.remoteProgress.elapsed > 9
        }
        XCTAssertTrue(bootstrapped)
        await store.suspendNextPrepare()

        let takeover = Task { @MainActor in
            await coordinator.takeOver()
        }
        let prepareSuspended = await eventually {
            await store.isPrepareSuspended()
        }
        XCTAssertTrue(prepareSuspended)
        XCTAssertEqual(coordinator.transferPhase, .requesting)
        let frozenElapsed = coordinator.remoteProgress.elapsed

        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(coordinator.remoteProgress.elapsed, frozenElapsed, accuracy: 0.02)

        await store.resumeSuspendedPrepare()
        await takeover.value

        let saves = await store.savedSessions()
        let requested = try XCTUnwrap(saves.first { $0.state == .requested })
        let requestedSummary = try XCTUnwrap(requested.summary)
        let requestedAt = try XCTUnwrap(requested.request?.requestedAt)
        XCTAssertFalse(requestedSummary.isPlaying)
        XCTAssertEqual(
            requestedSummary.position,
            playingSummary.estimatedPosition(at: requestedAt),
            accuracy: 0.001
        )
    }

    func testRemoteTrackSummaryBuildsStableLyricsLookupTrack() {
        let source = Track(
            id: "song",
            title: "Song",
            artist: "Primary & Featured",
            artworkURL: "https://example.com/song.jpg",
            duration: 0,
            artistCredits: [
                TrackArtistCredit(id: "one", name: "Primary", artworkURL: nil),
                TrackArtistCredit(id: "two", name: "Featured", artworkURL: nil)
            ],
            albumName: "Album"
        )
        let summary = PlaybackHandoffTrackSummary(
            track: source,
            position: 12,
            duration: 205,
            isPlaying: true
        )
        let refreshedPosition = PlaybackHandoffTrackSummary(
            track: source,
            position: 80,
            duration: 205,
            isPlaying: true
        )
        let resolvedDuration = PlaybackHandoffTrackSummary(
            track: source,
            position: 80,
            duration: 206,
            isPlaying: true
        )

        XCTAssertEqual(summary.lyricsLookupTrack.id, source.id)
        XCTAssertEqual(summary.lyricsLookupTrack.title, source.title)
        XCTAssertEqual(summary.lyricsLookupTrack.artist, source.artist)
        XCTAssertEqual(summary.lyricsLookupTrack.artworkURL, source.artworkURL)
        XCTAssertEqual(summary.lyricsLookupTrack.duration, 205)
        XCTAssertEqual(
            summary.lyricsLookupTrack.artistCredits?.map(\.name),
            ["Primary", "Featured"]
        )
        XCTAssertEqual(summary.lyricsLookupTrack.albumName, "Album")
        XCTAssertEqual(summary.lyricsLookupTrack, refreshedPosition.lyricsLookupTrack)
        XCTAssertNotEqual(summary.lyricsLookupTrack, resolvedDuration.lyricsLookupTrack)
    }

    func testRemoteTrackSummaryDecodesLegacyPayloadWithoutLyricsMetadata() throws {
        let data = try XCTUnwrap(
            """
            {
              "id": "song",
              "title": "Song",
              "artist": "Artist",
              "artworkURL": "https://example.com/song.jpg",
              "position": 12,
              "duration": 180,
              "isPlaying": true,
              "capturedAt": 0
            }
            """.data(using: .utf8)
        )

        let summary = try JSONDecoder().decode(
            PlaybackHandoffTrackSummary.self,
            from: data
        )

        XCTAssertNil(summary.artistCreditNames)
        XCTAssertNil(summary.albumName)
        XCTAssertEqual(summary.lyricsLookupTrack.duration, 180)
    }

    func testActivityIdentityParsesAndMatchesOnlyExactOwnershipEpoch() throws {
        let sessionID = UUID()
        let owner = device("source", name: "Source Mac", platform: .macOS)
        let info: [AnyHashable: Any] = [
            PlaybackHandoffActivityKeys.sessionID: sessionID.uuidString,
            PlaybackHandoffActivityKeys.ownerDeviceID: owner.id,
            PlaybackHandoffActivityKeys.ownershipRevision: NSNumber(value: 14)
        ]
        let identity = try XCTUnwrap(
            PlaybackHandoffActivityIdentity(userInfo: info)
        )
        let advertisedSession = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: owner,
            ownershipRevision: 14,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary()
        )

        XCTAssertEqual(identity.sessionID, sessionID)
        XCTAssertEqual(identity.ownerDeviceID, owner.id)
        XCTAssertEqual(identity.ownershipRevision, 14)
        XCTAssertTrue(identity.matches(advertisedSession))

        let wrongSession = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: owner,
            ownershipRevision: 14,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: advertisedSession.summary
        )
        let wrongOwner = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: device("other", name: "Other Mac", platform: .macOS),
            ownershipRevision: 14,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: advertisedSession.summary
        )
        let wrongRevision = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: owner,
            ownershipRevision: 15,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: advertisedSession.summary
        )
        XCTAssertFalse(identity.matches(wrongSession))
        XCTAssertFalse(identity.matches(wrongOwner))
        XCTAssertFalse(identity.matches(wrongRevision))
    }

    func testActivityIdentityRejectsMalformedOrIncompleteMetadata() {
        let validSessionID = UUID().uuidString
        XCTAssertNil(PlaybackHandoffActivityIdentity(userInfo: nil))
        XCTAssertNil(PlaybackHandoffActivityIdentity(userInfo: [
            PlaybackHandoffActivityKeys.sessionID: "not-a-uuid",
            PlaybackHandoffActivityKeys.ownerDeviceID: "source",
            PlaybackHandoffActivityKeys.ownershipRevision: 1
        ]))
        XCTAssertNil(PlaybackHandoffActivityIdentity(userInfo: [
            PlaybackHandoffActivityKeys.sessionID: validSessionID,
            PlaybackHandoffActivityKeys.ownerDeviceID: "",
            PlaybackHandoffActivityKeys.ownershipRevision: 1
        ]))
        XCTAssertNil(PlaybackHandoffActivityIdentity(userInfo: [
            PlaybackHandoffActivityKeys.sessionID: validSessionID,
            PlaybackHandoffActivityKeys.ownerDeviceID: "source"
        ]))
        XCTAssertNil(PlaybackHandoffActivityIdentity(userInfo: [
            PlaybackHandoffActivityKeys.sessionID: validSessionID,
            PlaybackHandoffActivityKeys.ownerDeviceID: "source",
            PlaybackHandoffActivityKeys.ownershipRevision: -1
        ]))
    }

    func testSchemaOnePayloadStillDecodesLegacyPrewarmingStates() throws {
        let owner = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let snapshotID = UUID()
        let base = legacySession(
            state: .active,
            owner: owner,
            destination: destination,
            snapshotID: snapshotID
        )
        let encoded = try JSONEncoder().encode(base)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        var requestObject = try XCTUnwrap(object["request"] as? [String: Any])
        requestObject["protocolVersion"] = 2
        object["request"] = requestObject

        for rawState in ["warming", "ready"] {
            object["state"] = rawState
            let data = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONDecoder().decode(
                PlaybackHandoffSession.self,
                from: data
            )

            XCTAssertEqual(decoded.schemaVersion, 1)
            XCTAssertEqual(decoded.state.rawValue, rawState)
            XCTAssertEqual(decoded.snapshotID, snapshotID)
            XCTAssertEqual(decoded.request?.destination, destination)
        }
    }

    func testLegacyPrewarmingStreamMessagesRemainDecodable() throws {
        let message = PlaybackHandoffStreamMessage(
            kind: .refresh,
            requestID: UUID(),
            sessionID: UUID(),
            sender: device("source", name: "Source Mac", platform: .macOS),
            ownershipRevision: 7
        )
        let encoded = try JSONEncoder().encode(message)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )

        for rawKind in ["warming", "ready"] {
            object["kind"] = rawKind
            let data = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONDecoder().decode(
                PlaybackHandoffStreamMessage.self,
                from: data
            )

            XCTAssertEqual(decoded.kind.rawValue, rawKind)
            XCTAssertEqual(decoded.requestID, message.requestID)
            XCTAssertEqual(decoded.sessionID, message.sessionID)
            XCTAssertEqual(decoded.sender, message.sender)
            XCTAssertEqual(
                decoded.ownershipRevision,
                message.ownershipRevision
            )
        }
    }

    @MainActor
    func testLegacyWarmingSessionDoesNotAdvertiseUnconfirmedPlayback() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let snapshotID = UUID()
        let legacy = legacySession(
            state: .warming,
            owner: source,
            destination: destination,
            snapshotID: snapshotID
        )
        let store = InMemoryPlaybackSessionStore(session: legacy)
        try await store.saveSnapshot(Data("preview".utf8), id: snapshotID)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )

        let recovered = await eventually {
            let current = await store.currentSession()?.session
            return current?.state == .active
                && current?.request == nil
                && current?.snapshotID == nil
        }
        XCTAssertTrue(recovered)
        XCTAssertFalse(coordinator.isLocalOwner)
        XCTAssertEqual(coordinator.remoteSummary?.owner, source)
        XCTAssertEqual(coordinator.remoteSummary?.track?.id, track().id)
        XCTAssertEqual(coordinator.remoteSummary?.track?.isPlaying, false)
        XCTAssertFalse(coordinator.shouldAdvertise)
        XCTAssertFalse(coordinator.canTakeOver)
        XCTAssertFalse(coordinator.shouldShowTakeover)
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertTrue(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testPausedRemotePlaybackDoesNotOfferTakeoverOrBlockLocalPlayback() async {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let pausedSession = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 7,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary(isPlaying: false)
        )
        let store = InMemoryPlaybackSessionStore(session: pausedSession)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == pausedSession.sessionID
                && !coordinator.isLocalOwner
        }
        XCTAssertTrue(bootstrapped)
        XCTAssertFalse(coordinator.canTakeOver)
        XCTAssertFalse(coordinator.shouldShowTakeover)

        let savesBeforeTakeover = await store.sessionSaveAttemptCount()
        await coordinator.takeOver()
        let savesAfterTakeover = await store.sessionSaveAttemptCount()
        XCTAssertEqual(savesAfterTakeover, savesBeforeTakeover)
        XCTAssertEqual(coordinator.transferPhase, .failed)

        fixture.player.play(track())
        XCTAssertEqual(fixture.player.currentTrack?.id, track().id)
        XCTAssertFalse(fixture.player.hasLocalPlaybackOwnership)
    }

    @MainActor
    func testNativeAdvertisementRequiresActualLocalPlayback() {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let playingSession = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 7,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary(isPlaying: true)
        )

        XCTAssertTrue(
            PlaybackHandoffCoordinator.shouldAdvertisePlayback(
                session: playingSession,
                deviceID: source.id,
                isLocalOwner: true,
                hasCurrentTrack: true,
                isPlaying: true
            )
        )
        XCTAssertFalse(
            PlaybackHandoffCoordinator.shouldAdvertisePlayback(
                session: playingSession,
                deviceID: source.id,
                isLocalOwner: true,
                hasCurrentTrack: true,
                isPlaying: false
            )
        )

        let pausedSession = PlaybackHandoffSession(
            sessionID: playingSession.sessionID,
            owner: source,
            ownershipRevision: playingSession.ownershipRevision,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary(isPlaying: false)
        )
        XCTAssertFalse(
            PlaybackHandoffCoordinator.shouldAdvertisePlayback(
                session: pausedSession,
                deviceID: source.id,
                isLocalOwner: true,
                hasCurrentTrack: true,
                isPlaying: true
            )
        )

        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        XCTAssertTrue(
            PlaybackHandoffCoordinator.shouldClaimPlayback(
                session: pausedSession,
                deviceID: destination.id,
                hasCurrentTrack: true,
                isPlaying: true
            )
        )
        XCTAssertFalse(
            PlaybackHandoffCoordinator.shouldClaimPlayback(
                session: playingSession,
                deviceID: destination.id,
                hasCurrentTrack: true,
                isPlaying: true
            )
        )
        XCTAssertFalse(
            PlaybackHandoffCoordinator.shouldClaimPlayback(
                session: pausedSession,
                deviceID: destination.id,
                hasCurrentTrack: true,
                isPlaying: false
            )
        )
    }

    @MainActor
    func testPassiveDeviceDoesNotCancelLiveLegacyTransfer() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let observer = device("observer", name: "Observer", platform: .macOS)
        let snapshotID = UUID()
        let legacy = legacySession(
            state: .warming,
            owner: source,
            destination: destination,
            snapshotID: snapshotID
        )
        let store = InMemoryPlaybackSessionStore(session: legacy)
        try await store.saveSnapshot(Data("preview".utf8), id: snapshotID)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: observer
        )

        let observed = await eventually {
            coordinator.remoteSummary?.sessionID == legacy.sessionID
        }
        XCTAssertTrue(observed)
        let currentEnvelope = await store.currentSession()
        XCTAssertEqual(currentEnvelope?.session, legacy)
        XCTAssertFalse(coordinator.shouldAdvertise)
        XCTAssertFalse(coordinator.canTakeOver)
        let storedSnapshot = await store.snapshotData(id: snapshotID)
        XCTAssertEqual(storedSnapshot, Data("preview".utf8))
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertFalse(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testLegacyReadySessionRestoresCompleteNativeActivityMetadata() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let snapshotID = UUID()
        let legacy = legacySession(
            state: .ready,
            owner: source,
            destination: destination,
            snapshotID: snapshotID
        )
        let store = InMemoryPlaybackSessionStore(session: legacy)
        try await store.saveSnapshot(Data("preview".utf8), id: snapshotID)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: source
        )

        let recovered = await eventually {
            let current = await store.currentSession()?.session
            return current?.state == .active
                && current?.request == nil
                && current?.snapshotID == nil
        }
        XCTAssertTrue(recovered)

        let activity = NSUserActivity(
            activityType: PlaybackHandoffActivityKeys.activityType
        )
        coordinator.configure(activity)
        let storedCurrent = await store.currentSession()
        let current = try XCTUnwrap(storedCurrent?.session)
        let identity = try XCTUnwrap(
            PlaybackHandoffActivityIdentity(userInfo: activity.userInfo)
        )
        XCTAssertFalse(activity.isEligibleForHandoff)
        XCTAssertTrue(identity.matches(current))
        XCTAssertEqual(
            activity.userInfo?[PlaybackHandoffActivityKeys.trackID] as? String,
            track().id
        )
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertTrue(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testLegacyRecoveryAcceptsCommittedSaveWithLostResponse() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let snapshotID = UUID()
        let legacy = legacySession(
            state: .ready,
            owner: source,
            destination: destination,
            snapshotID: snapshotID
        )
        let store = InMemoryPlaybackSessionStore(session: legacy)
        try await store.saveSnapshot(Data("preview".utf8), id: snapshotID)
        await store.commitThenFailNextSessionSaves(1)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: source
        )

        let recovered = await eventually {
            let current = await store.currentSession()?.session
            return current?.state == .active
                && current?.request == nil
                && current?.snapshotID == nil
        }
        XCTAssertTrue(recovered)
        XCTAssertFalse(coordinator.shouldAdvertise)
        let currentEnvelope = await store.currentSession()
        let current = try XCTUnwrap(currentEnvelope?.session)
        XCTAssertEqual(current.sessionID, legacy.sessionID)
        XCTAssertEqual(current.owner, legacy.owner)
        XCTAssertEqual(current.ownershipRevision, legacy.ownershipRevision)
        XCTAssertNil(current.request)
        XCTAssertNil(current.snapshotID)
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertTrue(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testLegacyRecoveryNeverOverwritesConcurrentPreparedWinner() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let observer = device("observer", name: "Observer", platform: .macOS)
        let snapshotID = UUID()
        let liveLegacy = legacySession(
            state: .warming,
            owner: source,
            destination: destination,
            snapshotID: snapshotID
        )
        let liveRequest = try XCTUnwrap(liveLegacy.request)
        let expiredRequest = PlaybackHandoffRequest(
            id: liveRequest.id,
            destination: liveRequest.destination,
            requestedAt: liveRequest.requestedAt,
            expiresAt: Date().addingTimeInterval(-1)
        )
        let legacy = PlaybackHandoffSession(
            schemaVersion: liveLegacy.schemaVersion,
            sessionID: liveLegacy.sessionID,
            owner: liveLegacy.owner,
            ownershipRevision: liveLegacy.ownershipRevision,
            state: liveLegacy.state,
            request: expiredRequest,
            snapshotID: liveLegacy.snapshotID,
            summary: liveLegacy.summary
        )
        let concurrentWinner = PlaybackHandoffSession(
            schemaVersion: legacy.schemaVersion,
            sessionID: legacy.sessionID,
            owner: legacy.owner,
            ownershipRevision: legacy.ownershipRevision,
            state: .prepared,
            request: legacy.request,
            snapshotID: legacy.snapshotID,
            summary: legacy.summary
        )
        let store = InMemoryPlaybackSessionStore(session: legacy)
        try await store.saveSnapshot(Data("preview".utf8), id: snapshotID)
        await store.commitThenFailNextSessionSaves(
            1,
            authoritativeSession: concurrentWinner
        )
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: observer
        )

        let observedWinner = await eventually {
            let current = await store.currentSession()?.session
            return current == concurrentWinner && !coordinator.shouldAdvertise
        }
        XCTAssertTrue(observedWinner)
        let currentEnvelope = await store.currentSession()
        let current = try XCTUnwrap(currentEnvelope?.session)
        XCTAssertEqual(current, concurrentWinner)
        XCTAssertFalse(coordinator.shouldShowTakeover)
        let storedSnapshot = await store.snapshotData(id: snapshotID)
        XCTAssertEqual(storedSnapshot, Data("preview".utf8))
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertFalse(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testNativeHandoffRejectsMalformedIdentityBeforeCloudMutation() async {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let session = activeSession(owner: source, revision: 7)
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
        }
        XCTAssertTrue(bootstrapped)

        let activity = NSUserActivity(
            activityType: PlaybackHandoffActivityKeys.activityType
        )
        activity.userInfo = [
            PlaybackHandoffActivityKeys.sessionID: "invalid",
            PlaybackHandoffActivityKeys.ownerDeviceID: source.id,
            PlaybackHandoffActivityKeys.ownershipRevision: NSNumber(value: 7)
        ]
        coordinator.continueUserActivity(activity)

        XCTAssertEqual(coordinator.transferPhase, .failed)
        XCTAssertEqual(
            coordinator.transferError,
            PlaybackHandoffError.staleActivity.localizedDescription
        )
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(saveAttemptCount, 0)
    }

    @MainActor
    func testRemoteNotificationWithUnchangedSessionReturnsNoData() async {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let session = activeSession(owner: source, revision: 3)
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
        }
        XCTAssertTrue(bootstrapped)

        let outcome = await coordinator
            .handleRemoteNotificationAndWaitForOutgoingTransfer(timeout: 0.1)

        XCTAssertEqual(outcome, .noData)
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(saveAttemptCount, 0)
    }

    @MainActor
    func testRemoteNotificationRefreshFailureReturnsFailed() async {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let session = activeSession(owner: source, revision: 3)
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
        }
        XCTAssertTrue(bootstrapped)
        await store.failNextPrepares(1)

        let outcome = await coordinator
            .handleRemoteNotificationAndWaitForOutgoingTransfer(timeout: 0.1)

        XCTAssertEqual(outcome, .failed)
        let current = await store.currentSession()
        XCTAssertEqual(current?.session, session)
    }

    @MainActor
    func testRemoteNotificationWaitsUntilFinalSnapshotIsPrepared() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let active = activeSession(owner: source, revision: 9)
        let store = InMemoryPlaybackSessionStore(session: active)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        fixture.player.play(track(), in: [track()])
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: source,
            preparedTimeout: 2
        )
        let bootstrapped = await eventually {
            let fetchCount = await store.fetchCallCount()
            return fetchCount > 0 && coordinator.isLocalOwner
        }
        XCTAssertTrue(bootstrapped)

        let transferRequest = request(destination: destination)
        await store.forceSession(requestedSession(
            from: active,
            request: transferRequest
        ))
        await store.suspendNextSnapshotSave()
        let notification = Task { @MainActor in
            await coordinator.handleRemoteNotificationAndWaitForOutgoingTransfer(
                timeout: 1
            )
        }

        let snapshotIsSuspended = await eventually {
            await store.isSnapshotSaveSuspended()
        }
        XCTAssertTrue(snapshotIsSuspended)
        XCTAssertEqual(coordinator.transferPhase, .preparingSource)
        let beforeReleaseEnvelope = await store.currentSession()
        let beforeRelease = try XCTUnwrap(beforeReleaseEnvelope)
        XCTAssertEqual(beforeRelease.session.state, .requested)
        XCTAssertEqual(beforeRelease.session.request?.id, transferRequest.id)
        XCTAssertFalse(fixture.player.isPlaying)

        await store.resumeSuspendedSnapshotSave()
        let outcome = await notification.value
        XCTAssertEqual(outcome, .newData)
        let preparedEnvelope = await store.currentSession()
        let prepared = try XCTUnwrap(preparedEnvelope)
        XCTAssertEqual(prepared.session.state, .prepared)
        XCTAssertEqual(prepared.session.request?.id, transferRequest.id)
        XCTAssertEqual(prepared.session.snapshotID, transferRequest.id)
        XCTAssertEqual(prepared.session.summary?.isPlaying, false)
        let storedPreparedSnapshot = await store.snapshotData(
            id: transferRequest.id
        )
        let preparedSnapshotData = try XCTUnwrap(storedPreparedSnapshot)
        let preparedSnapshot = try JSONDecoder().decode(
            PlaybackTransferSnapshot.self,
            from: preparedSnapshotData
        )
        XCTAssertTrue(preparedSnapshot.shouldResume)

        await store.forceSession(active)
        let rolledBack = await eventually {
            coordinator.transferPhase == .idle
                && fixture.player.hasLocalPlaybackOwnership
        }
        XCTAssertTrue(rolledBack)
    }

    @MainActor
    func testRemoteNotificationTimeoutDoesNotCancelOutgoingPreparation() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let active = activeSession(owner: source, revision: 12)
        let store = InMemoryPlaybackSessionStore(session: active)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        fixture.player.play(track(), in: [track()])
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: source,
            preparedTimeout: 2
        )
        let bootstrapped = await eventually {
            let fetchCount = await store.fetchCallCount()
            return fetchCount > 0 && coordinator.isLocalOwner
        }
        XCTAssertTrue(bootstrapped)

        let transferRequest = request(destination: destination)
        await store.forceSession(requestedSession(
            from: active,
            request: transferRequest
        ))
        await store.suspendNextSnapshotSave()
        let notification = Task { @MainActor in
            await coordinator.handleRemoteNotificationAndWaitForOutgoingTransfer(
                timeout: 0.02
            )
        }
        let snapshotIsSuspended = await eventually {
            await store.isSnapshotSaveSuspended()
        }
        XCTAssertTrue(snapshotIsSuspended)

        let outcome = await notification.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(coordinator.transferPhase, .preparingSource)
        let remainsSuspended = await store.isSnapshotSaveSuspended()
        XCTAssertTrue(remainsSuspended)
        XCTAssertThrowsError(try fixture.player.transferSnapshot(
            sessionID: active.sessionID,
            sourceDeviceID: source.id,
            sourceDeviceName: source.name,
            ownershipRevision: active.ownershipRevision
        )) { error in
            XCTAssertEqual(error as? PlaybackTransferError, .transferAlreadyInProgress)
        }

        await store.resumeSuspendedSnapshotSave()
        let reachedPrepared = await eventually(timeout: 1) {
            guard let current = await store.currentSession() else { return false }
            return current.session.state == .prepared
                && current.session.request?.id == transferRequest.id
        }
        XCTAssertTrue(reachedPrepared)

        await store.forceSession(active)
        let rolledBack = await eventually {
            coordinator.transferPhase == .idle
                && fixture.player.hasLocalPlaybackOwnership
        }
        XCTAssertTrue(rolledBack)
        let recaptured = try fixture.player.transferSnapshot(
            sessionID: active.sessionID,
            sourceDeviceID: source.id,
            sourceDeviceName: source.name,
            ownershipRevision: active.ownershipRevision
        )
        XCTAssertTrue(recaptured.shouldResume)
    }

    @MainActor
    func testTakeoverCASConflictLeavesRemoteOwnerAndAllowsRetry() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let session = activeSession(owner: source, revision: 4)
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
                && !fixture.player.hasLocalPlaybackOwnership
        }
        XCTAssertTrue(bootstrapped)

        await store.failNextSessionSaves(1)
        await coordinator.takeOver()

        XCTAssertEqual(coordinator.transferPhase, .failed)
        XCTAssertNotNil(coordinator.transferError)
        XCTAssertFalse(fixture.player.hasLocalPlaybackOwnership)
        var storedEnvelope = await store.currentSession()
        var current = try XCTUnwrap(storedEnvelope)
        XCTAssertEqual(current.session.owner, source)
        XCTAssertEqual(current.session.state, .active)
        XCTAssertNil(current.session.request)
        var saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(saveAttemptCount, 1)

        // A failed request must release the destination's in-flight guard.
        await store.failNextSessionSaves(1)
        await coordinator.takeOver()
        saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(saveAttemptCount, 2)
        storedEnvelope = await store.currentSession()
        current = try XCTUnwrap(storedEnvelope)
        XCTAssertEqual(current.session.owner, source)
        XCTAssertEqual(current.session.state, .active)
    }

    @MainActor
    func testClaimCommitWithLostResponseRecoversExactOwnershipEpoch() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let transferRequest = request(destination: destination)
        let preparedSession = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 12,
            state: .prepared,
            request: transferRequest,
            snapshotID: UUID(),
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: preparedSession)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        let storedPrepared = await store.currentSession()
        let prepared = try XCTUnwrap(storedPrepared)
        let claimedSession = PlaybackHandoffSession(
            sessionID: preparedSession.sessionID,
            owner: destination,
            ownershipRevision: 13,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary()
        )
        let authoritativeClaim = PlaybackHandoffSession(
            sessionID: claimedSession.sessionID,
            owner: device(
                destination.id,
                name: "Renamed iPhone",
                platform: .iOS
            ),
            ownershipRevision: claimedSession.ownershipRevision,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: PlaybackHandoffTrackSummary(
                track: track(),
                position: 44,
                duration: 180,
                isPlaying: false
            )
        )
        await store.commitThenFailNextSessionSaves(
            1,
            authoritativeSession: authoritativeClaim
        )

        let recovered = try await coordinator.saveClaimResolvingAmbiguity(
            claimedSession,
            prepared: prepared
        )

        XCTAssertEqual(recovered.session, authoritativeClaim)
        XCTAssertEqual(recovered.version, "v2")
        let storedClaim = await store.currentSession()
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(storedClaim, recovered)
        XCTAssertEqual(saveAttemptCount, 1)
    }

    @MainActor
    func testRejectedClaimLeavesAuthoritativePreparedSession() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let transferRequest = request(destination: destination)
        let preparedSession = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 22,
            state: .prepared,
            request: transferRequest,
            snapshotID: UUID(),
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: preparedSession)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        let storedPrepared = await store.currentSession()
        let prepared = try XCTUnwrap(storedPrepared)
        let rejectedClaim = PlaybackHandoffSession(
            sessionID: preparedSession.sessionID,
            owner: destination,
            ownershipRevision: 23,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary()
        )
        await store.failNextSessionSaves(1)

        do {
            _ = try await coordinator.saveClaimResolvingAmbiguity(
                rejectedClaim,
                prepared: prepared
            )
            XCTFail("A definitively rejected claim must not be treated as committed")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                InMemoryPlaybackSessionStoreError.conflict.localizedDescription
            )
        }

        let current = await store.currentSession()
        XCTAssertEqual(current, prepared)
        XCTAssertEqual(current?.session.state, .prepared)
    }

    @MainActor
    func testDestinationRollbackRetriesTransientConditionalSaveFailure() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let sourceRevision: Int64 = 30
        let transferRequest = request(destination: destination)
        let snapshotID = UUID()
        let prepared = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: sourceRevision,
            state: .prepared,
            request: transferRequest,
            snapshotID: snapshotID,
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: prepared)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        await store.failNextSessionSaves(1)

        await coordinator.rollbackDestinationRequest(
            requestID: transferRequest.id,
            source: source,
            sessionID: prepared.sessionID,
            sourceOwnershipRevision: sourceRevision,
            reason: PlaybackHandoffError.requestExpired
        )

        let storedCurrent = await store.currentSession()
        let current = try XCTUnwrap(storedCurrent)
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertEqual(current.session.sessionID, prepared.sessionID)
        XCTAssertEqual(current.session.owner.id, source.id)
        XCTAssertEqual(current.session.ownershipRevision, sourceRevision)
        XCTAssertEqual(current.session.state, .active)
        XCTAssertNil(current.session.request)
        XCTAssertNil(current.session.snapshotID)
        XCTAssertEqual(saveAttemptCount, 2)
        XCTAssertTrue(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testDestinationRollbackRecognizesCommitWithLostResponse() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let sourceRevision: Int64 = 40
        let transferRequest = request(destination: destination)
        let snapshotID = UUID()
        let prepared = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: sourceRevision,
            state: .prepared,
            request: transferRequest,
            snapshotID: snapshotID,
            summary: trackSummary()
        )
        let authoritativeRollback = PlaybackHandoffSession(
            sessionID: prepared.sessionID,
            owner: source,
            ownershipRevision: sourceRevision,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: prepared.summary?.reportingPlayback(false)
        )
        let store = InMemoryPlaybackSessionStore(session: prepared)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        await store.commitThenFailNextSessionSaves(
            1,
            authoritativeSession: authoritativeRollback
        )

        await coordinator.rollbackDestinationRequest(
            requestID: transferRequest.id,
            source: source,
            sessionID: prepared.sessionID,
            sourceOwnershipRevision: sourceRevision,
            reason: PlaybackHandoffError.requestExpired
        )

        let storedCurrent = await store.currentSession()
        let current = try XCTUnwrap(storedCurrent)
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertEqual(current.session, authoritativeRollback)
        XCTAssertEqual(current.version, "v2")
        XCTAssertEqual(saveAttemptCount, 1)
        XCTAssertTrue(deletedSnapshotIDs.contains(snapshotID))
    }

    @MainActor
    func testOuterRollbackCompensatesClaimAfterInitialCompensationFails() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device(
            "destination",
            name: "Destination iPhone",
            platform: .iOS
        )
        let sourceRevision: Int64 = 50
        let requestID = UUID()
        let claimedSession = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: destination,
            ownershipRevision: sourceRevision + 1,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: claimedSession)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )
        let storedClaim = await store.currentSession()
        let claimed = try XCTUnwrap(storedClaim)
        await store.failNextSessionSaves(1)

        // This is the one-shot compensation attempted by the local commit
        // failure catch. Its failed CAS must not prevent outer recovery.
        await coordinator.rollbackCommittedClaim(
            claimed,
            source: source,
            reason: PlaybackHandoffError.invalidSnapshot
        )
        let afterFailedCompensation = await store.currentSession()
        XCTAssertEqual(afterFailedCompensation?.session.owner.id, destination.id)

        await coordinator.rollbackDestinationRequest(
            requestID: requestID,
            source: source,
            sessionID: claimedSession.sessionID,
            sourceOwnershipRevision: sourceRevision,
            reason: PlaybackHandoffError.invalidSnapshot
        )

        let storedRecovery = await store.currentSession()
        let recovered = try XCTUnwrap(storedRecovery)
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(recovered.session.owner.id, source.id)
        XCTAssertEqual(recovered.session.ownershipRevision, sourceRevision + 2)
        XCTAssertEqual(recovered.session.state, .active)
        XCTAssertNil(recovered.session.request)
        XCTAssertFalse(fixture.player.hasLocalPlaybackOwnership)
        XCTAssertEqual(saveAttemptCount, 2)
    }

    @MainActor
    func testTakeoverTimeoutRollsCloudRequestBackToActiveSource() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let session = activeSession(owner: source, revision: 8)
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination,
            acknowledgementTimeout: 0.05
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
                && !fixture.player.hasLocalPlaybackOwnership
        }
        XCTAssertTrue(bootstrapped)

        await coordinator.takeOver()

        let storedEnvelope = await store.currentSession()
        let current = try XCTUnwrap(storedEnvelope)
        XCTAssertEqual(current.session.owner, source)
        XCTAssertEqual(current.session.ownershipRevision, 8)
        XCTAssertEqual(current.session.state, .active)
        XCTAssertNil(current.session.request)
        XCTAssertNil(current.session.snapshotID)
        XCTAssertEqual(current.session.summary?.isPlaying, false)
        XCTAssertEqual(coordinator.transferPhase, .failed)
        XCTAssertFalse(fixture.player.hasLocalPlaybackOwnership)

        let saves = await store.savedSessions()
        XCTAssertTrue(saves.contains { $0.state == .requested })
        XCTAssertEqual(saves.last?.state, .active)
        XCTAssertEqual(saves.last?.owner, source)
    }

    @MainActor
    func testExpiredPreparedRequestDeletesItsReferencedSnapshot() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let snapshotID = UUID()
        let expiredRequest = PlaybackHandoffRequest(
            id: UUID(),
            destination: device("old", name: "Old Phone", platform: .iOS),
            requestedAt: Date().addingTimeInterval(-20),
            expiresAt: Date().addingTimeInterval(-1)
        )
        let prepared = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 30,
            state: .prepared,
            request: expiredRequest,
            snapshotID: snapshotID,
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: prepared)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination,
            acknowledgementTimeout: 0.02
        )
        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == prepared.sessionID
        }
        XCTAssertTrue(bootstrapped)

        await coordinator.takeOver()

        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertTrue(deletedSnapshotIDs.contains(snapshotID))
        let current = await store.currentSession()
        XCTAssertEqual(current?.session.owner, source)
        XCTAssertEqual(current?.session.state, .active)
    }

    @MainActor
    func testConcurrentTakeoverTapsStartOnlyOneTransaction() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("destination", name: "Destination iPhone", platform: .iOS)
        let session = activeSession(owner: source, revision: 2)
        let store = InMemoryPlaybackSessionStore(session: session)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: destination
        )

        let bootstrapped = await eventually {
            coordinator.remoteSummary?.sessionID == session.sessionID
        }
        XCTAssertTrue(bootstrapped)
        let baselinePrepareCount = await store.prepareCallCount()
        await store.failNextSessionSaves(1)
        await store.suspendNextPrepare()

        let firstTakeover = Task { @MainActor in
            await coordinator.takeOver()
        }
        let firstIsSuspended = await eventually {
            await store.isPrepareSuspended()
        }
        XCTAssertTrue(firstIsSuspended)

        // The second call returns while the first one is suspended before its
        // fetch. Without an immediate reentrancy guard it enters the store too.
        await coordinator.takeOver()
        let prepareCallCount = await store.prepareCallCount()
        XCTAssertEqual(prepareCallCount, baselinePrepareCount + 1)

        await store.resumeSuspendedPrepare()
        await firstTakeover.value
        let saveAttemptCount = await store.sessionSaveAttemptCount()
        XCTAssertEqual(saveAttemptCount, 1)
        XCTAssertEqual(coordinator.transferPhase, .failed)
    }

    @MainActor
    func testReplacedOutgoingRequestIsClearedAndNextRequestCanPrepare() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let firstDestination = device("phone", name: "Phone", platform: .iOS)
        let secondDestination = device("tablet", name: "Tablet", platform: .iOS)
        let firstRequest = request(destination: firstDestination)
        let sessionID = UUID()
        let requested = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: source,
            ownershipRevision: 11,
            state: .requested,
            request: firstRequest,
            snapshotID: nil,
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: requested)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        fixture.player.play(track(), in: [track()])
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: source,
            acknowledgementTimeout: 0.25,
            preparedTimeout: 0.5
        )

        let firstPrepared = await eventually(timeout: 2) {
            guard let current = await store.currentSession() else { return false }
            return current.session.state == .prepared
                && current.session.request?.id == firstRequest.id
        }
        XCTAssertTrue(firstPrepared)

        let secondRequest = request(destination: secondDestination)
        let replacement = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: source,
            ownershipRevision: 11,
            state: .requested,
            request: secondRequest,
            snapshotID: nil,
            summary: trackSummary()
        )
        await store.forceSession(replacement)

        let secondPrepared = await eventually(timeout: 2) {
            let saves = await store.savedSessions()
            return saves.contains {
                $0.state == .prepared && $0.request?.id == secondRequest.id
            }
        }
        XCTAssertTrue(secondPrepared)
        let storedSecondSnapshot = await store.snapshotData(id: secondRequest.id)
        let secondSnapshotData = try XCTUnwrap(storedSecondSnapshot)
        let secondSnapshot = try JSONDecoder().decode(
            PlaybackTransferSnapshot.self,
            from: secondSnapshotData
        )
        XCTAssertTrue(secondSnapshot.shouldResume)
        let savedReplacementSessions = await store.savedSessions()
        let secondPreparedSession = try XCTUnwrap(
            savedReplacementSessions.last {
                $0.state == .prepared && $0.request?.id == secondRequest.id
            }
        )
        XCTAssertEqual(secondPreparedSession.summary?.isPlaying, false)

        // Resolve the replacement so no prepared transfer remains live.
        let claimed = PlaybackHandoffSession(
            sessionID: sessionID,
            owner: secondDestination,
            ownershipRevision: 12,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary()
        )
        await store.forceSession(claimed)
        let completed = await eventually(timeout: 2) {
            coordinator.transferPhase == .idle
                && !fixture.player.hasLocalPlaybackOwnership
        }
        XCTAssertTrue(completed)
        XCTAssertNil(fixture.player.currentTrack)
        XCTAssertTrue(fixture.player.displayedQueueTracks.isEmpty)
        XCTAssertFalse(fixture.player.isPlaying)
        XCTAssertFalse(fixture.player.isLoading)

        let savedSnapshotIDs = await store.savedSnapshotIDs()
        XCTAssertTrue(savedSnapshotIDs.contains(firstRequest.id))
        XCTAssertTrue(savedSnapshotIDs.contains(secondRequest.id))
        let deletedSnapshotIDs = await store.deletedSnapshotIDs()
        XCTAssertTrue(deletedSnapshotIDs.contains(firstRequest.id))
        XCTAssertTrue(deletedSnapshotIDs.contains(secondRequest.id))
    }

    @MainActor
    func testSourceRollbackRetainsResumeIntentWhileCloudIsUnreadable() async throws {
        let source = device("source", name: "Source Mac", platform: .macOS)
        let destination = device("phone", name: "Phone", platform: .iOS)
        let transferRequest = request(destination: destination)
        let requested = PlaybackHandoffSession(
            sessionID: UUID(),
            owner: source,
            ownershipRevision: 19,
            state: .requested,
            request: transferRequest,
            snapshotID: nil,
            summary: trackSummary()
        )
        let store = InMemoryPlaybackSessionStore(session: requested)
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        fixture.player.play(track(), in: [track()])
        let coordinator = makeCoordinator(
            player: fixture.player,
            store: store,
            device: source,
            preparedTimeout: 1
        )

        let prepared = await eventually(timeout: 2) {
            await store.currentSession()?.session.state == .prepared
        }
        XCTAssertTrue(prepared)
        await store.failNextFetches(80)

        let resolving = await eventually(timeout: 1) {
            coordinator.transferPhase == .rollingBack
        }
        XCTAssertTrue(resolving)
        XCTAssertThrowsError(try fixture.player.transferSnapshot(
            sessionID: requested.sessionID,
            sourceDeviceID: source.id,
            sourceDeviceName: source.name,
            ownershipRevision: requested.ownershipRevision
        )) { error in
            XCTAssertEqual(
                error as? PlaybackTransferError,
                .transferAlreadyInProgress
            )
        }

        let rolledBack = await eventually(timeout: 3) {
            let current = await store.currentSession()?.session
            return current?.state == .active
                && current?.request == nil
                && fixture.player.hasLocalPlaybackOwnership
        }
        XCTAssertTrue(rolledBack)
        let recaptured = try fixture.player.transferSnapshot(
            sessionID: requested.sessionID,
            sourceDeviceID: source.id,
            sourceDeviceName: source.name,
            ownershipRevision: requested.ownershipRevision
        )
        XCTAssertTrue(recaptured.shouldResume)
    }

    @MainActor
    func testPlayerIncomingIntentPausesAndBlocksPlaybackUntilRollback() throws {
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let player = fixture.player
        let transferID = UUID()
        let sessionID = UUID()
        player.play(track(), in: [track()])

        try player.beginIncomingTransfer(transferID: transferID)

        XCTAssertFalse(player.isPlaying)
        XCTAssertThrowsError(try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "destination",
            sourceDeviceName: "Destination",
            ownershipRevision: 0
        )) { error in
            XCTAssertEqual(
                error as? PlaybackTransferError,
                .transferAlreadyInProgress
            )
        }

        player.rollbackIncomingTransfer(transferID: transferID)
        let restored = try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "destination",
            sourceDeviceName: "Destination",
            ownershipRevision: 0
        )
        XCTAssertTrue(restored.shouldResume)
    }

    @MainActor
    func testReplacementOutgoingRequestStaysPausedAndKeepsResumeIntent() throws {
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let player = fixture.player
        let firstTransferID = UUID()
        let secondTransferID = UUID()
        let sessionID = UUID()
        player.play(track(), in: [track()])

        let first = try player.pauseAndCaptureOutgoingTransfer(
            sessionID: sessionID,
            transferID: firstTransferID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 0
        )
        XCTAssertTrue(first.shouldResume)
        XCTAssertFalse(player.isPlaying)

        XCTAssertTrue(player.retargetOutgoingTransfer(
            from: firstTransferID,
            to: secondTransferID
        ))
        let replacement = try player.pauseAndCaptureOutgoingTransfer(
            sessionID: sessionID,
            transferID: secondTransferID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 0
        )

        XCTAssertEqual(replacement.transferID, secondTransferID)
        XCTAssertTrue(replacement.shouldResume)
        XCTAssertFalse(player.isPlaying)
        player.rollbackOutgoingTransfer(transferID: secondTransferID)
    }

    @MainActor
    func testPlayerOutgoingRollbackAndOwnershipRevisionTransitions() throws {
        let fixture = makePlayerFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let player = fixture.player
        let sessionID = UUID()
        let transferID = UUID()
        let previousTrack = Track(
            id: "previous",
            title: "Previous",
            artist: "Artist",
            artworkURL: "https://example.com/previous.jpg",
            duration: 180
        )
        let currentTrack = track()
        let nextTrack = Track(
            id: "next",
            title: "Next",
            artist: "Artist",
            artworkURL: "https://example.com/next.jpg",
            duration: 180
        )
        player.play(
            currentTrack,
            in: [previousTrack, currentTrack, nextTrack]
        )

        let captured = try player.pauseAndCaptureOutgoingTransfer(
            sessionID: sessionID,
            transferID: transferID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 3
        )
        XCTAssertTrue(captured.shouldResume)
        XCTAssertThrowsError(try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 3
        )) { error in
            XCTAssertEqual(error as? PlaybackTransferError, .transferAlreadyInProgress)
        }

        // A stale response cannot clear the prepared source or restore intent.
        player.rollbackOutgoingTransfer(transferID: UUID())
        XCTAssertThrowsError(try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 3
        ))

        player.rollbackOutgoingTransfer(transferID: transferID)
        let afterRollback = try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 3
        )
        XCTAssertTrue(afterRollback.shouldResume)
        XCTAssertEqual(
            afterRollback.tracks.map(\.id),
            [previousTrack.id, currentTrack.id, nextTrack.id]
        )
        XCTAssertEqual(afterRollback.currentIndex, 1)
        XCTAssertEqual(player.currentTrack?.id, currentTrack.id)
        XCTAssertEqual(
            player.displayedQueueTracks.map(\.id),
            [currentTrack.id, nextTrack.id]
        )
        XCTAssertTrue(player.hasLocalPlaybackOwnership)

        player.setLocalPlaybackOwnership(false, revision: 5)
        XCTAssertFalse(player.hasLocalPlaybackOwnership)
        XCTAssertEqual(player.localPlaybackOwnershipRevision, 5)
        player.setLocalPlaybackOwnership(true, revision: 4)
        XCTAssertFalse(player.hasLocalPlaybackOwnership)
        XCTAssertEqual(player.localPlaybackOwnershipRevision, 5)
        player.setLocalPlaybackOwnership(true, revision: 6)
        XCTAssertTrue(player.hasLocalPlaybackOwnership)
        XCTAssertEqual(player.localPlaybackOwnershipRevision, 6)

        let finalTransferID = UUID()
        let finalSnapshot = try player.pauseAndCaptureOutgoingTransfer(
            sessionID: sessionID,
            transferID: finalTransferID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 6
        )
        XCTAssertEqual(finalSnapshot.tracks.count, 3)

        player.completeOutgoingHandoff(transferID: UUID())
        XCTAssertEqual(player.currentTrack?.id, currentTrack.id)
        XCTAssertEqual(player.displayedQueueTracks.count, 2)
        XCTAssertThrowsError(try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 6
        )) { error in
            XCTAssertEqual(error as? PlaybackTransferError, .transferAlreadyInProgress)
        }

        player.completeOutgoingHandoff(transferID: finalTransferID)
        XCTAssertFalse(player.hasLocalPlaybackOwnership)
        XCTAssertNil(player.currentTrack)
        XCTAssertTrue(player.displayedQueueTracks.isEmpty)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isLoading)
        XCTAssertThrowsError(try player.transferSnapshot(
            sessionID: sessionID,
            sourceDeviceID: "source",
            sourceDeviceName: "Source",
            ownershipRevision: 6
        )) { error in
            XCTAssertEqual(error as? PlaybackTransferError, .localOwnershipRequired)
        }
    }

    @MainActor
    private func makeCoordinator(
        player: PlayerStore,
        store: PlaybackSessionStoring,
        device: PlaybackHandoffDevice,
        acknowledgementTimeout: TimeInterval = 0.2,
        preparedTimeout: TimeInterval = 0.3
    ) -> PlaybackHandoffCoordinator {
        PlaybackHandoffCoordinator(
            player: player,
            store: store,
            device: device,
            timing: PlaybackHandoffTiming(
                requestAcknowledgementTimeout: acknowledgementTimeout,
                preparedCommitTimeout: preparedTimeout,
                pollInterval: 0.005,
                ownerRefreshInterval: 3_600,
                presencePublishInterval: 3_600
            )
        )
    }

    @MainActor
    private func makePlayerFixture() -> PlayerFixture {
        let suiteName = "PlaybackHandoffCoordinatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(
            false,
            forKey: "com.eli.innertubemusic.settings.automixEnabled"
        )
        defaults.set(
            false,
            forKey: "com.eli.innertubemusic.settings.hapticsEnabled"
        )
        let player = PlayerStore(
            youtube: YouTubeService(),
            lyrics: LyricsStore(defaults: defaults),
            listeningHistory: ListeningHistoryStore(
                defaults: defaults,
                storageKey: "history"
            ),
            playbackHabits: PlaybackHabitStore(
                defaults: defaults,
                storageKey: "habits"
            ),
            settings: AppSettingsStore(defaults: defaults),
            playbackLog: PlaybackLogStore(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(suiteName)-playback-log.json")
            )
        )
        return PlayerFixture(
            player: player,
            defaults: defaults,
            suiteName: suiteName
        )
    }

    @MainActor
    private func eventually(
        timeout: TimeInterval = 1,
        _ condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        } while Date() < deadline
        return await condition()
    }

    private func activeSession(
        owner: PlaybackHandoffDevice,
        revision: Int64
    ) -> PlaybackHandoffSession {
        PlaybackHandoffSession(
            sessionID: UUID(),
            owner: owner,
            ownershipRevision: revision,
            state: .active,
            request: nil,
            snapshotID: nil,
            summary: trackSummary()
        )
    }

    private func requestedSession(
        from active: PlaybackHandoffSession,
        request: PlaybackHandoffRequest
    ) -> PlaybackHandoffSession {
        PlaybackHandoffSession(
            sessionID: active.sessionID,
            owner: active.owner,
            ownershipRevision: active.ownershipRevision,
            state: .requested,
            request: request,
            snapshotID: nil,
            summary: active.summary
        )
    }

    private func legacySession(
        state: PlaybackHandoffSessionState,
        owner: PlaybackHandoffDevice,
        destination: PlaybackHandoffDevice,
        snapshotID: UUID
    ) -> PlaybackHandoffSession {
        PlaybackHandoffSession(
            schemaVersion: 1,
            sessionID: UUID(),
            owner: owner,
            ownershipRevision: 7,
            state: state,
            request: PlaybackHandoffRequest(
                id: UUID(),
                destination: destination,
                requestedAt: Date().addingTimeInterval(-10),
                expiresAt: Date().addingTimeInterval(60)
            ),
            snapshotID: snapshotID,
            summary: trackSummary()
        )
    }

    private func request(
        destination: PlaybackHandoffDevice
    ) -> PlaybackHandoffRequest {
        PlaybackHandoffRequest(
            id: UUID(),
            destination: destination,
            requestedAt: Date(),
            expiresAt: Date().addingTimeInterval(10)
        )
    }

    private func device(
        _ id: String,
        name: String,
        platform: PlaybackHandoffPlatform
    ) -> PlaybackHandoffDevice {
        PlaybackHandoffDevice(id: id, name: name, platform: platform)
    }

    private func track() -> Track {
        Track(
            id: "track",
            title: "Track",
            artist: "Artist",
            artworkURL: "https://example.com/track.jpg",
            duration: 180
        )
    }

    private func trackSummary(
        isPlaying: Bool = true
    ) -> PlaybackHandoffTrackSummary {
        PlaybackHandoffTrackSummary(
            track: track(),
            position: 42,
            duration: 180,
            isPlaying: isPlaying,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }
}

private struct PlayerFixture {
    let player: PlayerStore
    let defaults: UserDefaults
    let suiteName: String
}

private enum InMemoryPlaybackSessionStoreError: LocalizedError {
    case conflict
    case missingSnapshot

    var errorDescription: String? {
        switch self {
        case .conflict:
            "Playback ownership changed in the test store."
        case .missingSnapshot:
            "The test snapshot is missing."
        }
    }
}

private actor InMemoryPlaybackSessionStore: PlaybackSessionStoring {
    private var envelope: VersionedPlaybackHandoffSession?
    private var versionNumber: Int
    private var snapshots: [UUID: Data] = [:]
    private var saveAttempts: [PlaybackHandoffSession] = []
    private var sessionSaveFailuresRemaining = 0
    private var sessionSaveCommitThenThrowRemaining = 0
    private var committedSessionOverride: PlaybackHandoffSession?
    private var sessionFetchFailuresRemaining = 0
    private var prepareFailuresRemaining = 0
    private var prepareCalls = 0
    private var fetchCalls = 0
    private var shouldSuspendNextPrepare = false
    private var prepareSuspended = false
    private var prepareContinuation: CheckedContinuation<Void, Never>?
    private var shouldSuspendNextSnapshotSave = false
    private var snapshotSaveSuspended = false
    private var snapshotSaveContinuation: CheckedContinuation<Void, Never>?
    private var savedSnapshotIDSet = Set<UUID>()
    private var deletedSnapshotIDSet = Set<UUID>()

    init(session: PlaybackHandoffSession? = nil) {
        versionNumber = session == nil ? 0 : 1
        envelope = session.map {
            VersionedPlaybackHandoffSession(session: $0, version: "v1")
        }
    }

    func prepare() async throws {
        prepareCalls += 1
        if prepareFailuresRemaining > 0 {
            prepareFailuresRemaining -= 1
            throw InMemoryPlaybackSessionStoreError.conflict
        }
        guard shouldSuspendNextPrepare else { return }
        shouldSuspendNextPrepare = false
        prepareSuspended = true
        await withCheckedContinuation { continuation in
            prepareContinuation = continuation
        }
        prepareSuspended = false
    }

    func fetchSession() async throws -> VersionedPlaybackHandoffSession? {
        fetchCalls += 1
        if sessionFetchFailuresRemaining > 0 {
            sessionFetchFailuresRemaining -= 1
            throw InMemoryPlaybackSessionStoreError.conflict
        }
        return envelope
    }

    func saveSession(
        _ session: PlaybackHandoffSession,
        condition: PlaybackHandoffSaveCondition
    ) async throws -> VersionedPlaybackHandoffSession {
        saveAttempts.append(session)
        if sessionSaveFailuresRemaining > 0 {
            sessionSaveFailuresRemaining -= 1
            throw InMemoryPlaybackSessionStoreError.conflict
        }

        switch condition {
        case .createIfMissing:
            guard envelope == nil else {
                throw InMemoryPlaybackSessionStoreError.conflict
            }
        case .ifUnchanged(let expectedVersion):
            guard envelope?.version == expectedVersion else {
                throw InMemoryPlaybackSessionStoreError.conflict
            }
        }

        let shouldCommitThenThrow = sessionSaveCommitThenThrowRemaining > 0
        let storedSession = shouldCommitThenThrow
            ? (committedSessionOverride ?? session)
            : session
        versionNumber += 1
        let saved = VersionedPlaybackHandoffSession(
            session: storedSession,
            version: "v\(versionNumber)"
        )
        envelope = saved
        if shouldCommitThenThrow {
            sessionSaveCommitThenThrowRemaining -= 1
            committedSessionOverride = nil
            throw InMemoryPlaybackSessionStoreError.conflict
        }
        return saved
    }

    func saveSnapshot(_ data: Data, id: UUID) async throws {
        if shouldSuspendNextSnapshotSave {
            shouldSuspendNextSnapshotSave = false
            snapshotSaveSuspended = true
            await withCheckedContinuation { continuation in
                snapshotSaveContinuation = continuation
            }
            snapshotSaveSuspended = false
        }
        if let existing = snapshots[id], existing != data {
            throw InMemoryPlaybackSessionStoreError.conflict
        }
        snapshots[id] = data
        savedSnapshotIDSet.insert(id)
    }

    func fetchSnapshot(id: UUID) async throws -> Data {
        guard let data = snapshots[id] else {
            throw InMemoryPlaybackSessionStoreError.missingSnapshot
        }
        return data
    }

    func deleteSnapshot(id: UUID) async throws {
        snapshots.removeValue(forKey: id)
        deletedSnapshotIDSet.insert(id)
    }

    func currentSession() -> VersionedPlaybackHandoffSession? {
        envelope
    }

    func forceSession(_ session: PlaybackHandoffSession) {
        versionNumber += 1
        envelope = VersionedPlaybackHandoffSession(
            session: session,
            version: "v\(versionNumber)"
        )
    }

    func failNextSessionSaves(_ count: Int) {
        sessionSaveFailuresRemaining = max(count, 0)
    }

    func commitThenFailNextSessionSaves(
        _ count: Int,
        authoritativeSession: PlaybackHandoffSession? = nil
    ) {
        sessionSaveCommitThenThrowRemaining = max(count, 0)
        committedSessionOverride = authoritativeSession
    }

    func failNextFetches(_ count: Int) {
        sessionFetchFailuresRemaining = max(count, 0)
    }

    func failNextPrepares(_ count: Int) {
        prepareFailuresRemaining = max(count, 0)
    }

    func savedSessions() -> [PlaybackHandoffSession] {
        saveAttempts
    }

    func sessionSaveAttemptCount() -> Int {
        saveAttempts.count
    }

    func prepareCallCount() -> Int {
        prepareCalls
    }

    func fetchCallCount() -> Int {
        fetchCalls
    }

    func suspendNextPrepare() {
        shouldSuspendNextPrepare = true
    }

    func isPrepareSuspended() -> Bool {
        prepareSuspended
    }

    func resumeSuspendedPrepare() {
        prepareContinuation?.resume()
        prepareContinuation = nil
    }

    func suspendNextSnapshotSave() {
        shouldSuspendNextSnapshotSave = true
    }

    func isSnapshotSaveSuspended() -> Bool {
        snapshotSaveSuspended
    }

    func resumeSuspendedSnapshotSave() {
        snapshotSaveContinuation?.resume()
        snapshotSaveContinuation = nil
    }

    func savedSnapshotIDs() -> Set<UUID> {
        savedSnapshotIDSet
    }

    func deletedSnapshotIDs() -> Set<UUID> {
        deletedSnapshotIDSet
    }

    func snapshotData(id: UUID) -> Data? {
        snapshots[id]
    }
}
