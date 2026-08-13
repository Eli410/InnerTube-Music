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
    func testListeningRecordUsesPreferenceScoreToIdentifyTasteSignals() {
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
        XCTAssertTrue(reloaded.records.first?.contributesToTasteProfile == true)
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

    func testRotationTimeDecayLetsRecentIntentOutrankAnOldLifetimeHit() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        let oldHit = ListeningRecord(
            track: track("old-hit", title: "Old Hit", artistID: "old-artist"),
            listenCount: 100,
            preferenceScore: 100,
            firstListenedAt: now.addingTimeInterval(-365 * 24 * 60 * 60),
            lastListenedAt: now.addingTimeInterval(-180 * 24 * 60 * 60)
        )
        let recentChoice = ListeningRecord(
            track: track("recent", title: "Recent", artistID: "recent-artist"),
            listenCount: 1,
            preferenceScore: 1,
            firstListenedAt: now.addingTimeInterval(-60),
            lastListenedAt: now.addingTimeInterval(-60)
        )

        let rotation = ListeningHistoryStore.rotationRecords(
            from: [oldHit, recentChoice],
            limit: 2,
            now: now
        )

        XCTAssertEqual(rotation.map(\.track.id), [recentChoice.track.id, oldHit.track.id])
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
