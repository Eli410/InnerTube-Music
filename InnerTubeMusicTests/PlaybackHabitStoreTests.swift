import XCTest
@testable import InnerTubeMusic

@MainActor
final class PlaybackHabitStoreTests: XCTestCase {
    func testIntentionalSelectionOutweighsPassiveAutomixCompletion() {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let now = Date()
        let intentional = track("intentional", artistID: "artist-intentional")
        let passive = track("passive", artistID: "artist-passive")

        fixture.store.record(
            track: intentional,
            outcome: .intentionalSelection,
            isAutomix: false,
            at: now
        )
        fixture.store.record(
            track: passive,
            outcome: .naturalCompletion,
            progress: 180,
            duration: 180,
            isAutomix: true,
            at: now
        )

        let snapshot = fixture.store.snapshot(now: now)
        let intentionalSignal = snapshot.trackSignals[intentional.id] ?? .neutral
        let passiveSignal = snapshot.trackSignals[passive.id] ?? .neutral

        XCTAssertGreaterThan(intentionalSignal.affinity, passiveSignal.affinity)
        XCTAssertGreaterThan(intentionalSignal.confidence, passiveSignal.confidence)
        XCTAssertGreaterThan(passiveSignal.affinity, 0)
    }

    func testOneEarlySkipIsWeakButRepeatedSkipsAccumulateAndDecay() {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let song = track("skipped", artistID: "skip-artist")
        let now = Date()

        fixture.store.record(
            track: song,
            outcome: .earlyManualSkip,
            progress: 5,
            duration: 200,
            isAutomix: true,
            at: now
        )
        let oneSkip = fixture.store.snapshot(now: now).trackSignals[song.id] ?? .neutral

        XCTAssertGreaterThan(oneSkip.avoidance, 0)
        XCTAssertLessThan(oneSkip.avoidance, 0.20)
        XCTAssertGreaterThan(oneSkip.affinity, -0.20)

        for offset in 1...4 {
            fixture.store.record(
                track: song,
                outcome: .earlyManualSkip,
                progress: 5,
                duration: 200,
                isAutomix: true,
                at: now.addingTimeInterval(Double(offset))
            )
        }
        let repeated = fixture.store.snapshot(
            now: now.addingTimeInterval(5)
        ).trackSignals[song.id] ?? .neutral
        let decayed = fixture.store.snapshot(
            now: now.addingTimeInterval(60 * 24 * 60 * 60)
        ).trackSignals[song.id] ?? .neutral

        XCTAssertGreaterThan(repeated.avoidance, oneSkip.avoidance)
        XCTAssertLessThan(decayed.avoidance, repeated.avoidance)
    }

    func testQualifiedEvidenceIsSupersededByTerminalOutcomeForSamePlayback() {
        let combined = makeFixture()
        let terminalOnly = makeFixture()
        defer {
            combined.defaults.removePersistentDomain(forName: combined.suiteName)
            terminalOnly.defaults.removePersistentDomain(forName: terminalOnly.suiteName)
        }
        let song = track("completed", artistID: "completed-artist")
        let playbackID = UUID()
        let now = Date()

        combined.store.record(
            track: song,
            outcome: .qualifiedPlay,
            progress: 90,
            duration: 180,
            isAutomix: true,
            playbackID: playbackID,
            at: now.addingTimeInterval(-1)
        )
        combined.store.record(
            track: song,
            outcome: .naturalCompletion,
            progress: 180,
            duration: 180,
            isAutomix: true,
            playbackID: playbackID,
            at: now
        )
        terminalOnly.store.record(
            track: song,
            outcome: .naturalCompletion,
            progress: 180,
            duration: 180,
            isAutomix: true,
            playbackID: UUID(),
            at: now
        )

        let combinedSnapshot = combined.store.snapshot(now: now)
        let terminalSnapshot = terminalOnly.store.snapshot(now: now)

        XCTAssertEqual(
            combinedSnapshot.trackSignals[song.id],
            terminalSnapshot.trackSignals[song.id]
        )
        XCTAssertEqual(combinedSnapshot.skipRate, terminalSnapshot.skipRate, accuracy: 0.0001)
        XCTAssertEqual(
            combinedSnapshot.preferredDuration ?? 0,
            terminalSnapshot.preferredDuration ?? 0,
            accuracy: 0.0001
        )
    }

    func testAutomixRemovalPenalizesTrackMoreThanArtistOrAlbum() {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let song = track(
            "removed",
            artistID: "removed-artist",
            albumID: "removed-album"
        )
        let now = Date()

        fixture.store.record(
            track: song,
            outcome: .automixRemoval,
            isAutomix: true,
            at: now
        )
        let snapshot = fixture.store.snapshot(now: now)
        let trackAvoidance = snapshot.trackSignals[song.id]?.avoidance ?? 0
        let artistAvoidance = snapshot.artistSignals["id:removed-artist"]?.avoidance ?? 0
        let albumAvoidance = snapshot.albumSignals["id:removed-album"]?.avoidance ?? 0

        XCTAssertGreaterThan(trackAvoidance, artistAvoidance)
        XCTAssertGreaterThan(artistAvoidance, albumAvoidance)
        XCTAssertTrue(snapshot.artistSignals.keys.contains("name:artist removed artist"))
    }

    func testPlaybackFailureIsShortLivedAndDoesNotPunishArtistTaste() {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let song = track("failed", artistID: "failure-artist", albumID: "failure-album")
        let now = Date()

        fixture.store.record(
            track: song,
            outcome: .playFailure,
            isAutomix: true,
            at: now
        )
        let immediate = fixture.store.snapshot(now: now)
        let later = fixture.store.snapshot(
            now: now.addingTimeInterval(12 * 24 * 60 * 60)
        )

        XCTAssertGreaterThan(immediate.trackSignals[song.id]?.failureRisk ?? 0, 0)
        XCTAssertEqual(
            immediate.artistSignals["id:failure-artist"]?.failureRisk ?? 0,
            0,
            accuracy: 0.0001
        )
        XCTAssertLessThan(
            later.trackSignals[song.id]?.failureRisk ?? 0,
            immediate.trackSignals[song.id]?.failureRisk ?? 0
        )
    }

    func testSessionSnapshotDeduplicatesPlaybackEventsAndExposesCooldownInputs() {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let sessionID = UUID()
        let firstPlaybackID = UUID()
        let secondPlaybackID = UUID()
        let first = track("first", artistID: "shared-artist", albumID: "first-album")
        let second = track("second", artistID: "shared-artist", albumID: "second-album")
        let rejected = track("rejected", artistID: "other-artist")
        let now = Date()

        fixture.store.record(
            track: first,
            outcome: .intentionalSelection,
            isAutomix: false,
            sessionID: sessionID,
            playbackID: firstPlaybackID,
            at: now
        )
        fixture.store.record(
            track: first,
            outcome: .naturalCompletion,
            progress: 180,
            duration: 180,
            isAutomix: false,
            sessionID: sessionID,
            playbackID: firstPlaybackID,
            at: now.addingTimeInterval(180)
        )
        fixture.store.record(
            track: second,
            outcome: .naturalCompletion,
            progress: 180,
            duration: 180,
            isAutomix: false,
            sessionID: sessionID,
            playbackID: secondPlaybackID,
            at: now.addingTimeInterval(360)
        )
        fixture.store.record(
            track: rejected,
            outcome: .automixRemoval,
            isAutomix: true,
            sessionID: sessionID,
            at: now.addingTimeInterval(361)
        )

        let snapshot = fixture.store.snapshot(
            now: now.addingTimeInterval(362),
            sessionID: sessionID
        )
        let secondSignal = snapshot.candidateSignal(for: second)

        XCTAssertEqual(snapshot.session.recentTrackIDs, [second.id, first.id])
        XCTAssertEqual(snapshot.session.artistOccurrences["id:shared-artist"], 2)
        XCTAssertEqual(secondSignal.recentArtistOccurrences, 2)
        XCTAssertTrue(secondSignal.wasPlayedRecently)
        XCTAssertTrue(snapshot.session.rejectedTrackIDs.contains(rejected.id))
        XCTAssertGreaterThan(snapshot.session.repeatTolerance, 0.5)
    }

    func testPreferredDurationUsesStrongIntentAndPassiveAutomixCannotMoveMedian() {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let now = Date()
        let durations = [180.0, 200.0, 220.0]

        for (index, duration) in durations.enumerated() {
            fixture.store.record(
                track: track("regular-\(index)", artistID: "artist-\(index)", duration: duration),
                outcome: .naturalCompletion,
                progress: duration,
                duration: duration,
                isAutomix: false,
                playbackID: UUID(),
                at: now.addingTimeInterval(Double(index))
            )
        }
        fixture.store.record(
            track: track("long-passive", artistID: "passive", duration: 600),
            outcome: .naturalCompletion,
            progress: 600,
            duration: 600,
            isAutomix: true,
            playbackID: UUID(),
            at: now.addingTimeInterval(4)
        )

        let snapshot = fixture.store.snapshot(now: now.addingTimeInterval(5))

        XCTAssertEqual(snapshot.preferredDuration ?? 0, 200, accuracy: 0.001)
        XCTAssertGreaterThan(
            snapshot.durationAffinity(for: 200),
            snapshot.durationAffinity(for: 600)
        )
    }

    func testPersistenceRoundTripAndMigrationSafeDefaults() throws {
        let fixture = makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let now = Date()
        let song = track("persisted", artistID: "persisted-artist")

        fixture.store.record(
            track: song,
            outcome: .intentionalSelection,
            isAutomix: false,
            at: now
        )
        let reloaded = PlaybackHabitStore(
            defaults: fixture.defaults,
            storageKey: fixture.storageKey
        )
        XCTAssertGreaterThan(
            reloaded.snapshot(now: now).trackSignals[song.id]?.affinity ?? 0,
            0
        )

        let legacyKey = "legacy-habits"
        let legacyState: [String: Any] = [
            "events": [[
                "trackID": "legacy",
                "artistKeys": ["id:legacy-artist"],
                "albumKeys": ["id:legacy-album"],
                "duration": 210.0,
                "kind": "naturalCompletion",
                "recordedAt": now.timeIntervalSinceReferenceDate
            ]]
        ]
        fixture.defaults.set(
            try JSONSerialization.data(withJSONObject: legacyState),
            forKey: legacyKey
        )
        let migrated = PlaybackHabitStore(
            defaults: fixture.defaults,
            storageKey: legacyKey
        )
        let migratedSnapshot = migrated.snapshot(now: now)

        XCTAssertEqual(migrated.eventCount, 1)
        XCTAssertGreaterThan(migratedSnapshot.trackSignals["legacy"]?.affinity ?? 0, 0)
        XCTAssertGreaterThan(
            migratedSnapshot.artistSignals["id:legacy-artist"]?.affinity ?? 0,
            0
        )
    }

    func testStorageIsCappedAndDropsOldestEvents() {
        let fixture = makeFixture(maximumEventCount: 3)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let now = Date()

        for index in 0..<5 {
            fixture.store.record(
                track: track("song-\(index)", artistID: "artist-\(index)"),
                outcome: .intentionalSelection,
                isAutomix: false,
                at: now.addingTimeInterval(Double(index))
            )
        }
        let snapshot = fixture.store.snapshot(now: now.addingTimeInterval(5))

        XCTAssertEqual(fixture.store.eventCount, 3)
        XCTAssertNil(snapshot.trackSignals["song-0"])
        XCTAssertNil(snapshot.trackSignals["song-1"])
        XCTAssertNotNil(snapshot.trackSignals["song-4"])
    }

    private func makeFixture(
        maximumEventCount: Int = PlaybackHabitStore.defaultMaximumEventCount
    ) -> (
        store: PlaybackHabitStore,
        defaults: UserDefaults,
        suiteName: String,
        storageKey: String
    ) {
        let suiteName = "PlaybackHabitStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let storageKey = "habits"
        return (
            PlaybackHabitStore(
                defaults: defaults,
                storageKey: storageKey,
                maximumEventCount: maximumEventCount
            ),
            defaults,
            suiteName,
            storageKey
        )
    }

    private func track(
        _ id: String,
        artistID: String,
        albumID: String? = nil,
        duration: Double = 180
    ) -> Track {
        Track(
            id: id,
            title: id,
            artist: "Artist \(artistID)",
            artworkURL: "",
            duration: duration,
            artistIDs: [artistID],
            artistCredits: [
                TrackArtistCredit(id: artistID, name: "Artist \(artistID)", artworkURL: nil)
            ],
            albumID: albumID,
            albumName: albumID.map { "Album \($0)" }
        )
    }
}
