import XCTest
@testable import InnerTubeMusic

final class ListeningSessionTrackerTests: XCTestCase {
    func testQualifiedListenCountsOnceAfterActualPlaybackThreshold() {
        var tracker = ListeningSessionTracker()
        tracker.begin(trackID: "song")

        XCTAssertFalse(tracker.update(elapsed: 0, duration: 120, isPlaying: true))
        for second in 1..<30 {
            XCTAssertFalse(tracker.update(
                elapsed: Double(second),
                duration: 120,
                isPlaying: true
            ))
        }
        XCTAssertTrue(tracker.update(elapsed: 30, duration: 120, isPlaying: true))
        XCTAssertFalse(tracker.update(elapsed: 31, duration: 120, isPlaying: true))
        XCTAssertTrue(tracker.didQualify)
    }

    func testPausedTimeAndSeekJumpsDoNotBuildListenCredit() {
        var tracker = ListeningSessionTracker()
        tracker.begin(trackID: "song")

        XCTAssertFalse(tracker.update(elapsed: 0, duration: 60, isPlaying: true))
        XCTAssertFalse(tracker.update(elapsed: 1, duration: 60, isPlaying: true))
        XCTAssertFalse(tracker.update(elapsed: 8, duration: 60, isPlaying: false))
        XCTAssertFalse(tracker.update(elapsed: 9, duration: 60, isPlaying: false))

        tracker.beginSeek()
        XCTAssertFalse(tracker.update(elapsed: 55, duration: 60, isPlaying: true))
        tracker.endSeek(at: 55)

        XCTAssertEqual(tracker.activePlaybackSeconds, 1, accuracy: 0.001)
        XCTAssertFalse(tracker.didQualify)
    }

    func testSeveralSmallSeeksDoNotAccumulateListenCredit() {
        var tracker = ListeningSessionTracker()
        tracker.begin(trackID: "song")
        _ = tracker.update(elapsed: 0, duration: 120, isPlaying: true)
        _ = tracker.update(elapsed: 2, duration: 120, isPlaying: true)

        for target in stride(from: 6.0, through: 26.0, by: 4.0) {
            tracker.beginSeek()
            XCTAssertFalse(tracker.update(
                elapsed: target,
                duration: 120,
                isPlaying: true
            ))
            tracker.endSeek(at: target)
        }

        XCTAssertEqual(tracker.activePlaybackSeconds, 2, accuracy: 0.001)
        XCTAssertFalse(tracker.didQualify)
    }

    func testDelayedPlaybackSamplesStillEarnActualMediaTime() {
        var tracker = ListeningSessionTracker()
        tracker.begin(trackID: "song")

        XCTAssertFalse(tracker.update(elapsed: 0, duration: 120, isPlaying: true))
        XCTAssertFalse(tracker.update(elapsed: 18, duration: 120, isPlaying: true))
        XCTAssertTrue(tracker.update(elapsed: 31, duration: 120, isPlaying: true))

        XCTAssertEqual(tracker.activePlaybackSeconds, 31, accuracy: 0.001)
        XCTAssertTrue(tracker.didQualify)
    }

    func testBeginningAnotherSessionAllowsAnotherQualifiedListen() {
        var tracker = ListeningSessionTracker()
        tracker.begin(trackID: "song")
        _ = tracker.update(elapsed: 0, duration: 10, isPlaying: true)
        for second in 1...5 {
            _ = tracker.update(elapsed: Double(second), duration: 10, isPlaying: true)
        }
        XCTAssertTrue(tracker.didQualify)

        tracker.begin(trackID: "song")
        XCTAssertFalse(tracker.didQualify)
        XCTAssertEqual(tracker.activePlaybackSeconds, 0)
    }

    func testNearlyCompletedShortTrackQualifiesAtEnd() {
        var tracker = ListeningSessionTracker()
        tracker.begin(trackID: "short")
        _ = tracker.update(elapsed: 0, duration: 4, isPlaying: true)
        _ = tracker.update(elapsed: 1, duration: 4, isPlaying: true)
        _ = tracker.update(elapsed: 2, duration: 4, isPlaying: true)
        _ = tracker.update(elapsed: 3, duration: 4, isPlaying: true)

        XCTAssertTrue(tracker.finish(duration: 4))
    }
}

@MainActor
final class ListeningHistoryStoreTests: XCTestCase {
    func testListeningRecordMigratesExistingPreferenceIntoExplicitTasteSignal() {
        let date = Date(timeIntervalSince1970: 1_000)
        let passive = ListeningRecord(
            track: track("passive", title: "Passive", artistID: "artist"),
            listenCount: 4,
            preferenceScore: 0.74,
            firstListenedAt: date,
            lastListenedAt: date
        )
        let intentional = ListeningRecord(
            track: track("intentional", title: "Intentional", artistID: "artist"),
            listenCount: 1,
            preferenceScore: 0.75,
            firstListenedAt: date,
            lastListenedAt: date
        )
        let legacyDefault = ListeningRecord(
            track: track("legacy", title: "Legacy", artistID: "artist"),
            listenCount: 3,
            firstListenedAt: date,
            lastListenedAt: date
        )

        XCTAssertFalse(passive.contributesToTasteProfile)
        XCTAssertTrue(intentional.contributesToTasteProfile)
        XCTAssertNil(passive.lastIntentionalListenedAt)
        XCTAssertEqual(intentional.lastIntentionalListenedAt, date)
        XCTAssertEqual(legacyDefault.preferenceScore, 3)
        XCTAssertTrue(legacyDefault.contributesToTasteProfile)
    }

    func testHistoryPersistsCountsAndRefreshesTrackMetadata() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "history"
        let original = track("song", title: "Original", artistID: "artist")
        let refreshed = track("song", title: "Updated", artistID: "artist")
        let store = ListeningHistoryStore(defaults: defaults, storageKey: key)

        store.recordListen(to: original, at: Date(timeIntervalSince1970: 100))
        store.recordListen(to: refreshed, at: Date(timeIntervalSince1970: 200))

        let reloaded = ListeningHistoryStore(defaults: defaults, storageKey: key)
        XCTAssertEqual(reloaded.records.count, 1)
        XCTAssertEqual(reloaded.records[0].listenCount, 2)
        XCTAssertEqual(reloaded.records[0].track.title, "Updated")
        XCTAssertEqual(reloaded.totalListenCount, 2)
    }

    func testHistoryPersistsWeightedPreferenceSeparatelyFromListenCount() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "history"
        let song = track("song", title: "Song", artistID: "artist")
        let store = ListeningHistoryStore(defaults: defaults, storageKey: key)

        store.recordListen(
            to: song,
            at: Date(timeIntervalSince1970: 100),
            preferenceWeight: 1
        )
        store.recordListen(
            to: song,
            at: Date(timeIntervalSince1970: 200),
            preferenceWeight: 0.2
        )

        let reloaded = ListeningHistoryStore(defaults: defaults, storageKey: key)
        XCTAssertEqual(reloaded.records.first?.listenCount, 2)
        XCTAssertEqual(reloaded.records.first?.preferenceScore ?? 0, 1.2, accuracy: 0.001)
        XCTAssertEqual(
            reloaded.records.first?.lastIntentionalListenedAt,
            Date(timeIntervalSince1970: 100)
        )
        XCTAssertTrue(reloaded.records.first?.contributesToTasteProfile == true)
    }

    func testRepeatedPassivePlaysNeverEstablishTaste() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        let song = track("passive", title: "Passive", artistID: "artist")

        for offset in 0..<10 {
            store.recordListen(
                to: song,
                at: Date(timeIntervalSince1970: Double(offset)),
                preferenceWeight: 0.2,
                isIntentional: false
            )
        }

        XCTAssertEqual(store.records.first?.listenCount, 10)
        XCTAssertEqual(store.records.first?.preferenceScore ?? 0, 2, accuracy: 0.001)
        XCTAssertNil(store.records.first?.lastIntentionalListenedAt)
        XCTAssertFalse(store.records.first?.contributesToTasteProfile == true)
        XCTAssertTrue(store.rotationRecords().isEmpty)
        XCTAssertEqual(store.tasteRevision, 0)

        let reloaded = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        XCTAssertNil(reloaded.records.first?.lastIntentionalListenedAt)
        XCTAssertFalse(reloaded.records.first?.contributesToTasteProfile == true)
        XCTAssertTrue(reloaded.rotationRecords().isEmpty)
    }

    func testLegacyHistoryWithoutPreferenceScoreMigratesFromListenCount() throws {
        struct LegacyListeningRecord: Encodable {
            let track: Track
            let listenCount: Int
            let firstListenedAt: Date
            let lastListenedAt: Date
        }

        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "history"
        let legacy = LegacyListeningRecord(
            track: track("legacy", title: "Legacy", artistID: "artist"),
            listenCount: 7,
            firstListenedAt: Date(timeIntervalSince1970: 100),
            lastListenedAt: Date(timeIntervalSince1970: 200)
        )
        defaults.set(try JSONEncoder().encode([legacy]), forKey: key)

        let store = ListeningHistoryStore(defaults: defaults, storageKey: key)

        XCTAssertEqual(store.records.first?.listenCount, 7)
        XCTAssertEqual(store.records.first?.preferenceScore, 7)
        XCTAssertEqual(store.records.first?.lastIntentionalListenedAt, legacy.lastListenedAt)
        XCTAssertNil(store.records.first?.lastRotationListenedAt)
        XCTAssertTrue(store.records.first?.contributesToTasteProfile == true)
    }

    func testTopSongsAreDeterministicAndCappedAtTwenty() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")

        for index in 0..<25 {
            let song = track("song-\(index)", title: "Song \(index)", artistID: "artist")
            store.recordListen(to: song, at: Date(timeIntervalSince1970: Double(index)))
            if index == 3 {
                store.recordListen(to: song, at: Date(timeIntervalSince1970: 100))
            }
        }

        let top = store.topRecords()
        XCTAssertEqual(top.count, 20)
        XCTAssertEqual(top.first?.track.id, "song-3")
        XCTAssertEqual(top.dropFirst().first?.track.id, "song-24")
    }

    func testRotationAlternatesRecentIntentWithLongestUnheardWithoutUsingPlayCount() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let records = [
            rotationRecord("recent-new", order: 4, listenCount: 1, now: now),
            rotationRecord("recent-next", order: 3, listenCount: 2, now: now),
            rotationRecord("rediscovery-next", order: 2, listenCount: 500, now: now),
            rotationRecord("rediscovery-old", order: 1, listenCount: 10_000, now: now)
        ]

        let rotation = ListeningHistoryStore.rotationRecords(
            from: records,
            limit: 4,
            now: now
        )

        XCTAssertEqual(
            rotation.map(\.track.id),
            ["recent-new", "rediscovery-old", "recent-next", "rediscovery-next"]
        )
    }

    func testQualifiedRotationPlayReplacesTrackWhenAnAlternativeExists() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        for index in 0..<21 {
            store.recordListen(
                to: track("song-\(index)", title: "Song \(index)", artistID: "artist-\(index)"),
                at: Date(timeIntervalSince1970: Double(index))
            )
        }
        let initial = store.rotationRecords(limit: 20)
        let consumed = initial[0].track

        store.recordListen(
            to: consumed,
            at: Date(timeIntervalSince1970: 100),
            preferenceWeight: 0,
            isIntentional: false,
            isRotationPlayback: true
        )
        let replacement = store.rotationRecords(limit: 20)

        XCTAssertEqual(replacement.count, 20)
        XCTAssertFalse(replacement.contains { $0.track.id == consumed.id })
        XCTAssertEqual(Set(replacement.map(\.track.id)).count, 20)
    }

    func testTwentyConsumedTracksProduceDisjointNextCohortWhenHistoryAllows() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        var records = (0..<40).map {
            rotationRecord("song-\($0)", order: $0, now: now)
        }
        let initial = ListeningHistoryStore.rotationRecords(from: records, limit: 20, now: now)
        let initialIDs = Set(initial.map(\.track.id))
        for (offset, initialRecord) in initial.enumerated() {
            let index = records.firstIndex { $0.track.id == initialRecord.track.id }!
            records[index].lastRotationListenedAt = now.addingTimeInterval(Double(offset))
            records[index].lastListenedAt = now.addingTimeInterval(Double(offset))
        }

        let next = ListeningHistoryStore.rotationRecords(from: records, limit: 20, now: now)

        XCTAssertEqual(next.count, 20)
        XCTAssertTrue(initialIDs.isDisjoint(with: Set(next.map(\.track.id))))
    }

    func testSmallHistoryUsesMaximumPossibleTurnoverThenOldestCooldownFallback() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        var records = (0..<25).map {
            rotationRecord("song-\($0)", order: $0, now: now)
        }
        let initial = ListeningHistoryStore.rotationRecords(from: records, limit: 20, now: now)
        let initialIDs = Set(initial.map(\.track.id))
        for (offset, initialRecord) in initial.enumerated() {
            let index = records.firstIndex { $0.track.id == initialRecord.track.id }!
            records[index].lastRotationListenedAt = now.addingTimeInterval(Double(offset))
        }

        let next = ListeningHistoryStore.rotationRecords(from: records, limit: 20, now: now)
        let replacementIDs = Set(next.map(\.track.id)).subtracting(initialIDs)

        XCTAssertEqual(next.count, 20)
        XCTAssertEqual(replacementIDs.count, 5)
        XCTAssertEqual(Set(next.map(\.track.id)).count, 20)
    }

    func testTwentyFirstDistinctConsumptionReleasesOldestCooledTrack() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let records = (0..<30).map { index -> ListeningRecord in
            var record = rotationRecord("song-\(index)", order: index, now: now)
            if index < 21 {
                record.lastRotationListenedAt = now.addingTimeInterval(Double(index))
            }
            return record
        }

        let rotation = ListeningHistoryStore.rotationRecords(from: records, limit: 10, now: now)
        let rotationIDs = Set(rotation.map(\.track.id))

        XCTAssertTrue(rotationIDs.contains("song-0"))
        XCTAssertTrue(Set((1...20).map { "song-\($0)" }).isDisjoint(with: rotationIDs))
    }

    func testDirectRotationSelectionRecordsIntentAndConsumptionTogether() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        let date = Date(timeIntervalSince1970: 500)

        store.recordListen(
            to: track("selected", title: "Selected", artistID: "artist"),
            at: date,
            preferenceWeight: 1,
            isIntentional: true,
            isRotationPlayback: true
        )

        XCTAssertEqual(store.records.first?.lastIntentionalListenedAt, date)
        XCTAssertEqual(store.records.first?.lastRotationListenedAt, date)
        XCTAssertTrue(store.records.first?.contributesToTasteProfile == true)
        XCTAssertEqual(store.tasteRevision, 1)
    }

    func testRotationLimitsAnArtistToTwoTracksWhenDiverseChoicesExist() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let repeatedArtist = (0..<4).map { index in
            ListeningRecord(
                track: track(
                    "repeat-\(index)",
                    title: "Repeat \(index)",
                    artistID: "repeat-artist",
                    artistName: "Repeat Artist"
                ),
                listenCount: 10 - index,
                preferenceScore: Double(10 - index),
                firstListenedAt: now.addingTimeInterval(-10_000),
                lastListenedAt: now.addingTimeInterval(-Double(index))
            )
        }
        let diverseArtists = (0..<3).map { index in
            ListeningRecord(
                track: track(
                    "diverse-\(index)",
                    title: "Diverse \(index)",
                    artistID: "diverse-artist-\(index)",
                    artistName: "Diverse Artist \(index)"
                ),
                listenCount: 1,
                preferenceScore: 1,
                firstListenedAt: now.addingTimeInterval(-2 * 24 * 60 * 60),
                lastListenedAt: now.addingTimeInterval(-24 * 60 * 60)
            )
        }

        let rotation = ListeningHistoryStore.rotationRecords(
            from: repeatedArtist + diverseArtists,
            limit: 5,
            now: now
        )

        XCTAssertEqual(rotation.count, 5)
        XCTAssertEqual(
            rotation.filter { $0.track.artistIDs?.contains("repeat-artist") == true }.count,
            2
        )
        XCTAssertEqual(Set(rotation.map(\.track.id)).count, rotation.count)
    }

    func testArtistProfilesUseStableCreditsAndAggregateCollaborations() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        let collaboration = Track(
            id: "collaboration",
            title: "Together",
            artist: "One, Two",
            artworkURL: "https://example.com/song.jpg",
            duration: 180,
            artistCredits: [
                TrackArtistCredit(id: "UC-one", name: "One", artworkURL: nil),
                TrackArtistCredit(id: "UC-two", name: "Two", artworkURL: nil)
            ]
        )
        let solo = track("solo", title: "Solo", artistID: "UC-one", artistName: "One")

        store.recordListen(to: collaboration)
        store.recordListen(to: collaboration)
        store.recordListen(to: solo)

        let profiles = store.artistProfiles()
        XCTAssertEqual(profiles.first?.id, "id:UC-one")
        XCTAssertEqual(profiles.first?.listenCount, 3)
        XCTAssertEqual(profiles.first?.tracks.map(\.id), ["collaboration", "solo"])
        XCTAssertEqual(profiles.first { $0.id == "id:UC-two" }?.listenCount, 2)
    }

    private func rotationRecord(
        _ id: String,
        order: Int,
        listenCount: Int = 1,
        now: Date
    ) -> ListeningRecord {
        let date = now.addingTimeInterval(Double(order - 100) * 60)
        return ListeningRecord(
            track: track(id, title: id, artistID: "artist-\(id)"),
            listenCount: listenCount,
            preferenceScore: Double(listenCount),
            firstListenedAt: date,
            lastListenedAt: date,
            lastIntentionalListenedAt: date,
            lastRotationListenedAt: nil
        )
    }

    func testArtistProfilesMergeLegacyNameOnlyTracksIntoOneStableArtistID() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        let legacy = Track(
            id: "legacy",
            title: "Earlier Song",
            artist: "The Artist",
            artworkURL: "",
            duration: 180
        )
        let identified = track(
            "identified",
            title: "Newer Song",
            artistID: "UC-artist",
            artistName: "The Artist"
        )

        store.recordListen(to: legacy)
        store.recordListen(to: identified)

        let profiles = store.artistProfiles()
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles[0].id, "id:UC-artist")
        XCTAssertEqual(profiles[0].artistID, "UC-artist")
        XCTAssertEqual(profiles[0].listenCount, 2)
        XCTAssertEqual(Set(profiles[0].tracks.map(\.id)), [legacy.id, identified.id])
    }

    func testArtistProfilesDoNotGuessWhenOneDisplayNameHasMultipleIDs() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        let legacy = Track(
            id: "legacy",
            title: "Unknown Credit",
            artist: "Shared Name",
            artworkURL: "",
            duration: 180
        )

        store.recordListen(to: legacy)
        store.recordListen(to: track(
            "first-id",
            title: "First",
            artistID: "UC-first",
            artistName: "Shared Name"
        ))
        store.recordListen(to: track(
            "second-id",
            title: "Second",
            artistID: "UC-second",
            artistName: "Shared Name"
        ))

        XCTAssertEqual(
            Set(store.artistProfiles().map(\.id)),
            ["name:shared name", "id:UC-first", "id:UC-second"]
        )
    }

    func testArtistProfilesUseBalancedRecentSavedAffinityAndRediscoverySlots() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")

        for index in 0..<10 {
            store.recordListen(
                to: track(
                    "song-\(index)",
                    title: "Song \(index)",
                    artistID: "artist-\(index)",
                    artistName: "Artist \(index)"
                ),
                at: Date(timeIntervalSince1970: Double(200 + index))
            )
        }
        for repeatIndex in 0..<20 {
            store.recordListen(
                to: track(
                    "song-0",
                    title: "Song 0",
                    artistID: "artist-0",
                    artistName: "Artist 0"
                ),
                at: Date(timeIntervalSince1970: Double(300 + repeatIndex))
            )
        }
        // Restore Artist 0 as an old but high-affinity signal.
        store.recordListen(
            to: track(
                "song-0",
                title: "Song 0",
                artistID: "artist-0",
                artistName: "Artist 0"
            ),
            at: Date(timeIntervalSince1970: 100)
        )
        let favorites = [
            track("saved-a", title: "Saved A", artistID: "saved-a", artistName: "Saved A"),
            track("saved-b", title: "Saved B", artistID: "saved-b", artistName: "Saved B")
        ]

        XCTAssertEqual(
            store.artistProfiles(favorites: favorites).map(\.id),
            [
                "id:artist-9", "id:artist-8", "id:artist-7",
                "id:saved-a", "id:saved-b",
                "id:artist-0", "id:artist-6", "id:artist-1"
            ]
        )
    }

    func testNewIntentionalArtistEntersShelfDespiteLifetimeLeaders() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")

        for artistIndex in 0..<9 {
            for playIndex in 0..<5 {
                store.recordListen(
                    to: track(
                        "old-\(artistIndex)",
                        title: "Old \(artistIndex)",
                        artistID: "old-\(artistIndex)"
                    ),
                    at: Date(timeIntervalSince1970: Double(artistIndex * 10 + playIndex))
                )
            }
        }
        store.recordListen(
            to: track("new", title: "New", artistID: "new-artist"),
            at: Date(timeIntervalSince1970: 10_000)
        )

        let profiles = store.artistProfiles()
        XCTAssertEqual(profiles.first?.id, "id:new-artist")
        XCTAssertTrue(profiles.contains { $0.id == "id:new-artist" })
        XCTAssertEqual(profiles.count, 8)
    }

    func testSavedArtistCanEnterShelfWithoutListeningHistory() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        let favorite = track(
            "favorite",
            title: "Favorite",
            artistID: "saved-artist",
            artistName: "Saved Artist"
        )

        let profile = try! XCTUnwrap(store.artistProfiles(favorites: [favorite]).first)
        XCTAssertEqual(profile.id, "id:saved-artist")
        XCTAssertEqual(profile.favoriteRank, 0)
        XCTAssertEqual(profile.listenCount, 0)
        XCTAssertEqual(profile.tracks, [favorite])
    }

    func testPassiveArtistDoesNotEnterArtistMixShelf() {
        let suiteName = "ListeningHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ListeningHistoryStore(defaults: defaults, storageKey: "history")
        store.recordListen(
            to: track("passive", title: "Passive", artistID: "passive-artist"),
            preferenceWeight: 0,
            isIntentional: false
        )

        XCTAssertTrue(store.artistProfiles().isEmpty)
    }

    private func track(
        _ id: String,
        title: String,
        artistID: String,
        artistName: String = "Artist"
    ) -> Track {
        Track(
            id: id,
            title: title,
            artist: artistName,
            artworkURL: "",
            duration: 180,
            artistIDs: [artistID],
            artistCredits: [TrackArtistCredit(id: artistID, name: artistName, artworkURL: nil)]
        )
    }
}

@MainActor
final class ArtistMixStoreTests: XCTestCase {
    func testQueuePrioritizesUnplayedThenLeastRecentlyPlayedSongs() {
        let tracks = (0..<4).map { track("song-\($0)") }
        let profile = profile(seed: tracks[0])
        let history = [
            record(tracks[0], lastListenedAt: Date(timeIntervalSince1970: 200)),
            record(tracks[1], lastListenedAt: Date(timeIntervalSince1970: 100))
        ]

        let queue = ArtistMixQueueBuilder.makeQueue(
            profile: profile,
            catalogTracks: tracks,
            familiarTracks: [],
            historyRecords: history,
            recentExposureIDs: []
        )

        XCTAssertEqual(queue.map(\.id), ["song-2", "song-3", "song-1", "song-0"])
    }

    func testConsecutiveLaunchesRotateTheOpeningCohort() {
        let tracks = (0..<8).map { track("song-\($0)") }
        let profile = profile(seed: tracks[0])
        let first = ArtistMixQueueBuilder.makeQueue(
            profile: profile,
            catalogTracks: tracks,
            familiarTracks: [],
            historyRecords: [],
            recentExposureIDs: []
        )
        let exposure = ArtistMixQueueBuilder.recordingExposure(first, in: [])
        let second = ArtistMixQueueBuilder.makeQueue(
            profile: profile,
            catalogTracks: tracks,
            familiarTracks: [],
            historyRecords: [],
            recentExposureIDs: exposure
        )

        XCTAssertEqual(first.map(\.id), ["song-0", "song-1", "song-2", "song-3"])
        XCTAssertEqual(second.map(\.id), ["song-4", "song-5", "song-6", "song-7"])
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: Set(second.map(\.id))))
    }

    func testEquivalentSongsAndUnrelatedFamiliarTracksAreRemoved() {
        let duplicateA = track("duplicate-a", title: "The Song")
        let duplicateB = track("duplicate-b", title: "The Song")
        let related = track("related")
        let unrelated = track("unrelated", artistID: "another-artist")
        let profile = profile(seed: duplicateA)

        let queue = ArtistMixQueueBuilder.makeQueue(
            profile: profile,
            catalogTracks: [duplicateA, duplicateB],
            familiarTracks: [unrelated, related],
            historyRecords: [],
            recentExposureIDs: []
        )

        XCTAssertEqual(queue.map(\.id), [duplicateA.id, related.id])
    }

    func testCatalogAndExposurePersistAcrossStoreReloads() async {
        let suiteName = "ArtistMixStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tracks = (0..<8).map { track("song-\($0)") }
        let profile = profile(seed: tracks[0])
        var loaderCalls = 0
        let loader: @MainActor (String, String) async throws -> ArtistDetail = { _, _ in
            loaderCalls += 1
            return self.artistDetail(tracks: tracks)
        }
        let firstStore = ArtistMixStore(
            defaults: defaults,
            storageKey: "artist-mixes",
            artistDetailLoader: loader
        )

        let first = await firstStore.queue(
            for: profile,
            historyRecords: [],
            familiarTracks: []
        )
        let reloaded = ArtistMixStore(
            defaults: defaults,
            storageKey: "artist-mixes",
            artistDetailLoader: loader
        )
        let second = await reloaded.queue(
            for: profile,
            historyRecords: [],
            familiarTracks: []
        )

        XCTAssertEqual(loaderCalls, 1)
        XCTAssertNotEqual(first.first?.id, second.first?.id)
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: Set(second.map(\.id))))
    }

    func testFreshCacheSkipsFetchAndStaleCatalogSurvivesRefreshFailure() async {
        enum TestError: Error { case unavailable }
        let suiteName = "ArtistMixStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tracks = (0..<6).map { track("song-\($0)") }
        let profile = profile(seed: tracks[0])
        var currentDate = Date(timeIntervalSince1970: 1_000)
        var loaderCalls = 0
        var shouldFail = false
        let store = ArtistMixStore(
            defaults: defaults,
            storageKey: "artist-mixes",
            now: { currentDate },
            artistDetailLoader: { _, _ in
                loaderCalls += 1
                if shouldFail { throw TestError.unavailable }
                return self.artistDetail(tracks: tracks)
            }
        )

        await store.prepare(profiles: [profile])
        await store.prepare(profiles: [profile])
        XCTAssertEqual(loaderCalls, 1)

        currentDate.addTimeInterval(25 * 60 * 60)
        shouldFail = true
        await store.prepare(profiles: [profile], force: true)

        XCTAssertEqual(loaderCalls, 2)
        XCTAssertEqual(store.catalogSongCount(for: profile), tracks.count)
        XCTAssertFalse(store.didFail(profile))
    }

    func testCatalogPreloadingNeverExceedsThreeConcurrentRequests() async {
        let suiteName = "ArtistMixStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let profiles = (0..<8).map { index in
            let seed = track("seed-\(index)", artistID: "artist-\(index)")
            return profile(seed: seed)
        }
        var activeRequests = 0
        var maximumActiveRequests = 0
        let store = ArtistMixStore(
            defaults: defaults,
            storageKey: "artist-mixes",
            artistDetailLoader: { artistID, _ in
                activeRequests += 1
                maximumActiveRequests = max(maximumActiveRequests, activeRequests)
                defer { activeRequests -= 1 }
                try await Task.sleep(nanoseconds: 5_000_000)
                return self.artistDetail(tracks: [
                    self.track("catalog-\(artistID)", artistID: artistID)
                ])
            }
        )

        await store.prepare(profiles: profiles)

        XCTAssertEqual(maximumActiveRequests, 3)
        XCTAssertTrue(profiles.allSatisfy { store.catalogSongCount(for: $0) == 1 })
    }

    private func profile(seed: Track) -> ArtistListeningProfile {
        ArtistListeningProfile(
            id: "id:\(seed.artistIDs!.first!)",
            artistID: seed.artistIDs!.first!,
            name: seed.artist,
            artworkURL: seed.artworkURL,
            listenCount: 1,
            affinity: 1,
            lastIntentionalListenedAt: Date(timeIntervalSince1970: 100),
            favoriteRank: nil,
            tracks: [seed]
        )
    }

    private func track(
        _ id: String,
        title: String? = nil,
        artistID: String = "artist"
    ) -> Track {
        Track(
            id: id,
            title: title ?? id,
            artist: artistID,
            artworkURL: "",
            duration: 180,
            artistIDs: [artistID],
            artistCredits: [TrackArtistCredit(id: artistID, name: artistID, artworkURL: nil)]
        )
    }

    private func record(_ track: Track, lastListenedAt: Date) -> ListeningRecord {
        ListeningRecord(
            track: track,
            listenCount: 1,
            preferenceScore: 1,
            firstListenedAt: lastListenedAt,
            lastListenedAt: lastListenedAt,
            lastIntentionalListenedAt: lastListenedAt,
            lastRotationListenedAt: nil
        )
    }

    private func artistDetail(tracks: [Track]) -> ArtistDetail {
        let encodedTracks = try! JSONEncoder().encode(tracks)
        let trackObjects = try! JSONSerialization.jsonObject(with: encodedTracks)
        let payload: [String: Any] = [
            "id": "artist",
            "name": "artist",
            "artworkURL": "",
            "subtitle": "",
            "description": "",
            "popularSongs": trackObjects,
            "allSongs": trackObjects,
            "releaseGroups": [],
            "relatedArtists": []
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return try! JSONDecoder().decode(ArtistDetail.self, from: data)
    }
}

final class HomeRecommendationProfileBuilderTests: XCTestCase {
    func testFavoritesRemainInProfileWhenListeningHistoryIsNotEmpty() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let listened = track("listened", artistID: "history-artist")
        let favorite = track("favorite", artistID: "favorite-artist")
        let record = ListeningRecord(
            track: listened,
            listenCount: 4,
            preferenceScore: 4,
            firstListenedAt: now.addingTimeInterval(-10_000),
            lastListenedAt: now.addingTimeInterval(-100)
        )

        let profile = HomeRecommendationProfileBuilder.makeTracks(
            historyRecords: [record],
            favorites: [favorite],
            now: now
        )

        XCTAssertEqual(Set(profile.map(\.id)), [favorite.id, listened.id])
        XCTAssertEqual(profile.first?.id, favorite.id)
    }

    func testProfileIgnoresRecordsCreatedOnlyByPassiveContinuation() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let passive = ListeningRecord(
            track: track("passive", artistID: "passive-artist"),
            listenCount: 5,
            preferenceScore: 0.5,
            firstListenedAt: now.addingTimeInterval(-1_000),
            lastListenedAt: now
        )
        let intentional = ListeningRecord(
            track: track("intentional", artistID: "intentional-artist"),
            listenCount: 1,
            preferenceScore: 0.75,
            firstListenedAt: now.addingTimeInterval(-2_000),
            lastListenedAt: now.addingTimeInterval(-500)
        )

        let profile = HomeRecommendationProfileBuilder.makeTracks(
            historyRecords: [passive, intentional],
            favorites: [],
            now: now
        )

        XCTAssertEqual(profile.map(\.id), [intentional.track.id])
    }

    func testRotationConsumptionDoesNotReorderRecommendationProfile() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let newerIntent = ListeningRecord(
            track: track("newer", artistID: "newer-artist"),
            listenCount: 2,
            preferenceScore: 1,
            firstListenedAt: now.addingTimeInterval(-2_000),
            lastListenedAt: now,
            lastIntentionalListenedAt: now.addingTimeInterval(-100),
            lastRotationListenedAt: now
        )
        let olderIntentConsumedLater = ListeningRecord(
            track: track("older", artistID: "older-artist"),
            listenCount: 20,
            preferenceScore: 10,
            firstListenedAt: now.addingTimeInterval(-10_000),
            lastListenedAt: now.addingTimeInterval(100),
            lastIntentionalListenedAt: now.addingTimeInterval(-500),
            lastRotationListenedAt: now.addingTimeInterval(100)
        )

        let profile = HomeRecommendationProfileBuilder.makeTracks(
            historyRecords: [olderIntentConsumedLater, newerIntent],
            favorites: [],
            now: now
        )

        XCTAssertEqual(profile.map(\.id), [newerIntent.track.id, olderIntentConsumedLater.track.id])
    }

    func testProfileDeduplicatesTracksAndLimitsAnArtistWhenAlternativesExist() {
        let repeatedArtist = (0..<4).map {
            track("repeat-\($0)", artistID: "repeat-artist", artistName: "Repeat Artist")
        }
        let duplicate = Track(
            id: repeatedArtist[0].id,
            title: "Duplicate metadata",
            artist: "Repeat Artist",
            artworkURL: "",
            duration: 180,
            artistIDs: ["repeat-artist"],
            artistCredits: [
                TrackArtistCredit(id: "repeat-artist", name: "Repeat Artist", artworkURL: nil)
            ]
        )
        let diverseArtists = (0..<3).map {
            track(
                "diverse-\($0)",
                artistID: "diverse-artist-\($0)",
                artistName: "Diverse Artist \($0)"
            )
        }

        let profile = HomeRecommendationProfileBuilder.makeTracks(
            historyRecords: [],
            favorites: repeatedArtist + [duplicate] + diverseArtists,
            limit: 5
        )

        XCTAssertEqual(profile.count, 5)
        XCTAssertEqual(Set(profile.map(\.id)).count, profile.count)
        XCTAssertEqual(
            profile.filter { $0.artistIDs?.contains("repeat-artist") == true }.count,
            2
        )
    }

    private func track(
        _ id: String,
        artistID: String,
        artistName: String? = nil
    ) -> Track {
        let name = artistName ?? artistID
        return Track(
            id: id,
            title: id,
            artist: name,
            artworkURL: "",
            duration: 180,
            artistIDs: [artistID],
            artistCredits: [TrackArtistCredit(id: artistID, name: name, artworkURL: nil)]
        )
    }
}

final class HomeRecommendationPersonalizerTests: XCTestCase {
    func testAutomixContainsOnlyKnownArtistsAndDiscoveryOnlyUnknownArtists() {
        let seed = track("seed", artistID: "known")
        let familiar = track("familiar", artistID: "known")
        let discovery = track("discovery", artistID: "new")
        let excluded = track("heard", artistID: "newer")
        let result = HomeRecommendationPersonalizer.makeResult(
            profileTracks: [seed],
            batches: [AutomixRecommendationBatch(
                seedID: seed.id,
                tracks: [excluded, familiar, discovery]
            )],
            excludingIDs: [seed.id, excluded.id]
        )

        XCTAssertEqual(result.automix.map(\.id), [familiar.id])
        XCTAssertEqual(result.discovery.map(\.id), [discovery.id])
        XCTAssertFalse(result.automix.contains { track in
            ListeningHistoryStore.artistKeys(for: track).isDisjoint(
                with: ListeningHistoryStore.artistKeys(for: seed)
            )
        })
        XCTAssertTrue(result.discovery.allSatisfy { track in
            ListeningHistoryStore.artistKeys(for: track).isDisjoint(
                with: ListeningHistoryStore.artistKeys(for: seed)
            )
        })
        XCTAssertFalse((result.automix + result.discovery).contains { $0.id == excluded.id })
    }

    func testDiscoveryExcludesArtistsKnownOutsideTheTwentySongProfile() {
        let seed = track("seed", artistID: "profile-artist")
        let familiarOutsideProfile = track("familiar", artistID: "older-known-artist")
        let genuinelyNew = track("new", artistID: "new-artist")
        let result = HomeRecommendationPersonalizer.makeResult(
            profileTracks: [seed],
            batches: [AutomixRecommendationBatch(
                seedID: seed.id,
                tracks: [familiarOutsideProfile, genuinelyNew]
            )],
            excludingIDs: [seed.id],
            knownArtistKeys: [
                "id:profile-artist",
                "id:older-known-artist"
            ]
        )

        XCTAssertEqual(result.automix.map(\.id), [familiarOutsideProfile.id])
        XCTAssertEqual(result.discovery.map(\.id), [genuinelyNew.id])
    }

    private func track(_ id: String, artistID: String) -> Track {
        Track(
            id: id,
            title: id,
            artist: artistID,
            artworkURL: "",
            duration: 180,
            artistIDs: [artistID],
            artistCredits: [TrackArtistCredit(id: artistID, name: artistID, artworkURL: nil)]
        )
    }
}

@MainActor
final class SearchHistoryStoreTests: XCTestCase {
    func testRecordTrimsAndKeepsNewestSearchFirst() {
        withStore { store in
            store.record("  Indie pop  ")
            store.record("Late night jazz")

            XCTAssertEqual(store.entries, ["Late night jazz", "Indie pop"])
        }
    }

    func testRecordIgnoresEmptySearches() {
        withStore { store in
            store.record("  \n ")

            XCTAssertTrue(store.entries.isEmpty)
        }
    }

    func testDuplicateMovesToFrontAndUsesLatestSpelling() {
        withStore { store in
            store.record("Indie Pop")
            store.record("Focus music")
            store.record("indie pop")

            XCTAssertEqual(store.entries, ["indie pop", "Focus music"])
        }
    }

    func testHistoryEvictsOldestEntryAtCapacity() {
        withStore(maximumCount: 3) { store in
            store.record("One")
            store.record("Two")
            store.record("Three")
            store.record("Four")

            XCTAssertEqual(store.entries, ["Four", "Three", "Two"])
        }
    }

    func testMatchingEntriesFiltersHistoryAndPreservesRecencyOrder() {
        withStore { store in
            store.record("Taylor Swift")
            store.record("Late night jazz")
            store.record("Swift Current")

            XCTAssertEqual(
                store.matchingEntries(for: "  SWIFT  "),
                ["Swift Current", "Taylor Swift"]
            )
            XCTAssertEqual(store.matchingEntries(for: "jazz"), ["Late night jazz"])
        }
    }

    func testEmptyHistoryFilterReturnsAllEntries() {
        withStore { store in
            store.record("Focus music")
            store.record("Indie pop")

            XCTAssertEqual(
                store.matchingEntries(for: "  \n "),
                ["Indie pop", "Focus music"]
            )
        }
    }

    func testRemoveAndClearPersistAcrossStoreInstances() {
        let suiteName = "SearchHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let storageKey = "history"
        let store = SearchHistoryStore(defaults: defaults, storageKey: storageKey)
        store.record("One")
        store.record("Two")
        store.record("Three")

        store.remove(at: IndexSet(integer: 1))

        var reloaded = SearchHistoryStore(defaults: defaults, storageKey: storageKey)
        XCTAssertEqual(reloaded.entries, ["Three", "One"])

        reloaded.clear()
        reloaded = SearchHistoryStore(defaults: defaults, storageKey: storageKey)
        XCTAssertTrue(reloaded.entries.isEmpty)
    }

    private func withStore(
        maximumCount: Int = 20,
        perform: (SearchHistoryStore) -> Void
    ) {
        let suiteName = "SearchHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        perform(SearchHistoryStore(
            defaults: defaults,
            storageKey: "history",
            maximumCount: maximumCount
        ))
    }
}
