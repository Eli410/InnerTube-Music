import XCTest
@testable import InnerTubeMusic

final class AutomixSelectionTests: XCTestCase {
    func testSongRadioStartChoosesRelevantDifferentArtistBeforeSameArtist() {
        let seed = track("seed", artistID: "seed-artist")
        let sameArtist = candidate(track("same", artistID: "seed-artist"), seed: seed, rank: 2)
        let relatedArtist = candidate(track("related", artistID: "other-artist"), seed: seed, rank: 4)
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [seed],
            configuration: AutomixSelectionConfiguration(agreementTarget: 1)
        )

        let result = session.select(from: [sameArtist, relatedArtist], limit: 1)

        XCTAssertEqual(result.tracks.map(\.id), ["related"])
        XCTAssertEqual(result.retainedCandidates, [sameArtist])
    }

    func testDiversityDoesNotPromoteWeakRadioTailAheadOfCloseMatch() {
        let seed = track("seed", artistID: "seed-artist")
        let closeMatch = candidate(track("close", artistID: "seed-artist"), seed: seed, rank: 2)
        let weakMatch = candidate(track("weak", artistID: "other-artist"), seed: seed, rank: 30)
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [seed],
            configuration: AutomixSelectionConfiguration(agreementTarget: 1)
        )

        let result = session.select(
            from: [weakMatch, closeMatch],
            limit: 1,
            habitSignals: AutomixHabitSignals(trackAffinity: ["weak": 1])
        )

        XCTAssertEqual(result.tracks.map(\.id), ["close"])
        XCTAssertEqual(result.selected.first?.relaxationTier, .lastResort)
        XCTAssertEqual(result.retainedCandidates, [weakMatch])
    }

    func testNameOnlySeedStillSpacesSameArtistWithRadioID() {
        let seed = track("seed", artistName: "Beyoncé")
        let sameArtist = candidate(
            track("same", artistID: "UC-artist", artistName: "BEYONCE"), seed: seed, rank: 2
        )
        let alternative = candidate(track("alternative", artistID: "other"), seed: seed, rank: 4)
        var session = AutomixSelectionSession(intentTracks: [seed], historyTracks: [seed])

        XCTAssertEqual(
            session.select(from: [sameArtist, alternative], limit: 1).tracks.map(\.id),
            ["alternative"]
        )
        XCTAssertTrue(AutomixCanonicalIdentity.sharesPrimaryArtist(seed, sameArtist.track))
        XCTAssertTrue(AutomixCanonicalIdentity.sharesPrimaryArtist(sameArtist.track, seed))
    }

    func testUnselectableArtistCannotBlockOtherQualifiedCandidates() {
        let seed = track("seed", artistID: "seed-artist")
        let history = (1...3).map { track("past-\($0)", artistID: "capped-artist") }
        let capped = candidate(track("capped", artistID: "capped-artist"), seed: seed, rank: 2)
        let alternative = candidate(track("alternative", artistID: "other"), seed: seed, rank: 20)
        var session = AutomixSelectionSession(intentTracks: [seed], historyTracks: history)

        let result = session.select(from: [capped, alternative], limit: 1)

        XCTAssertEqual(result.tracks.map(\.id), ["alternative"])
        XCTAssertEqual(result.retainedCandidates, [capped])
    }

    func testDistinctArtistIDsWithSameDisplayNameRemainDistinct() {
        let first = track("first", artistID: "artist-1", artistName: "Echo")
        let second = track("second", artistID: "artist-2", artistName: "Echo")

        XCTAssertFalse(AutomixCanonicalIdentity.sharesPrimaryArtist(first, second))
        XCTAssertFalse(AutomixCanonicalIdentity.sharesPrimaryArtist(
            track("unknown-1", artistName: "Unknown Artist"),
            track("unknown-2", artistName: "Unknown Artist")
        ))
    }

    func testMissingPrimaryCreditIDDoesNotBorrowCollaboratorID() {
        let collaboration = Track(
            id: "collaboration", title: "Song", artist: "Primary & Guest",
            artworkURL: "", duration: 180,
            artistIDs: ["guest-id"],
            artistCredits: [
                TrackArtistCredit(id: nil, name: "Primary", artworkURL: nil),
                TrackArtistCredit(id: "guest-id", name: "Guest", artworkURL: nil)
            ]
        )

        XCTAssertTrue(AutomixCanonicalIdentity.sharesPrimaryArtist(
            collaboration, track("primary", artistID: "primary-id", artistName: "Primary")
        ))
        XCTAssertFalse(AutomixCanonicalIdentity.sharesPrimaryArtist(
            collaboration, track("guest", artistID: "guest-id", artistName: "Guest")
        ))
    }

    func testProductionPolicyRejectsWeakTailDespiteFamiliarArtistAndPositiveHabits() {
        let seed = track("seed", artistID: "seed-artist")
        let weakMatch = candidate(track("weak", artistID: "seed-artist"), seed: seed, rank: 100)
        let driftedContinuation = candidate(
            track("drifted", artistID: "other"), seed: seed, rank: 60, depth: 1
        )
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [seed],
            configuration: AutomixSelectionConfiguration(agreementTarget: 1)
        )

        let result = session.select(
            from: [weakMatch, driftedContinuation],
            limit: 2,
            habitSignals: AutomixHabitSignals(trackAffinity: ["weak": 1, "drifted": 1])
        )

        XCTAssertTrue(result.tracks.isEmpty)
        XCTAssertEqual(result.rejected.map(\.reason), [.belowQualityFloor, .belowQualityFloor])
    }

    func testArtistSpacingPersistsAcrossQueueRefills() {
        let seed = track("seed", artistID: "seed-artist")
        let candidates = (1...8).map { index in
            candidate(track("song-\(index)", artistID: "artist-\(index % 4)"), seed: seed, rank: index)
        }
        var session = AutomixSelectionSession(intentTracks: [seed], historyTracks: [seed])

        let first = session.select(from: candidates, limit: 3)
        let second = session.select(from: first.retainedCandidates, limit: 3)
        let combined = [seed] + first.tracks + second.tracks

        XCTAssertEqual(combined.count, 7)
        XCTAssertEqual(Set(combined.map(\.id)).count, combined.count)
        for (left, right) in zip(combined, combined.dropFirst()) {
            XCTAssertFalse(AutomixCanonicalIdentity.sharesPrimaryArtist(left, right))
        }
    }

    func testProductionPolicyCanContinueAfterFullInitialRadioPage() {
        let seed = track("seed", artistID: "seed-artist")
        var session = AutomixSelectionSession(
            intentTracks: [seed], historyTracks: [seed],
            configuration: AutomixSelectionConfiguration(agreementTarget: 1)
        )
        let firstPage = (1...25).map { index in
            candidate(track("song-\(index)", artistID: "artist-\(index)"), seed: seed, rank: index)
        }
        let continuation = (26...30).map { index in
            candidate(
                track("song-\(index)", artistID: "artist-\(index)"), seed: seed, rank: index, depth: 1
            )
        }

        XCTAssertEqual(session.select(from: firstPage, limit: 25).tracks.count, 25)
        XCTAssertEqual(session.select(from: continuation, limit: 5).tracks.count, 5)
        XCTAssertEqual(session.intentAnchorIDs, [seed.id])
    }

    func testStrictSelectionSpacesPrimaryArtistsWhenAnAlternativeExists() {
        let seed = track("seed", artistID: "seed-artist")
        let previous = track("previous", artistID: "artist-a")
        let repeated = candidate(
            track("repeat", artistID: "artist-a"),
            seed: seed,
            rank: 1
        )
        let alternative = candidate(
            track("alternative", artistID: "artist-b"),
            seed: seed,
            rank: 5
        )
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [previous]
        )

        let result = session.select(from: [repeated, alternative], limit: 1)

        XCTAssertEqual(result.tracks.map(\.id), ["alternative"])
        XCTAssertEqual(result.selected.first?.relaxationTier, .strict)
        XCTAssertEqual(result.retainedCandidates.map(\.track.id), ["repeat"])
    }

    func testStrictSelectionHonorsTwoPerTenRollingArtistCap() {
        let seed = track("seed", artistID: "seed-artist")
        let history = [
            track("a-1", artistID: "artist-a"),
            track("b-1", artistID: "artist-b"),
            track("c-1", artistID: "artist-c"),
            track("d-1", artistID: "artist-d"),
            track("a-2", artistID: "artist-a"),
            track("b-2", artistID: "artist-b"),
            track("c-2", artistID: "artist-c"),
            track("d-2", artistID: "artist-d"),
            track("e-1", artistID: "artist-e")
        ]
        let cappedArtist = candidate(
            track("a-3", artistID: "artist-a"),
            seed: seed,
            rank: 1
        )
        let diverseArtist = candidate(
            track("f-1", artistID: "artist-f"),
            seed: seed,
            rank: 3
        )
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: history
        )

        let result = session.select(from: [cappedArtist, diverseArtist], limit: 1)

        XCTAssertEqual(result.tracks.map(\.id), ["f-1"])
        XCTAssertEqual(result.selected.first?.relaxationTier, .strict)
    }

    func testStrictSelectionSpacesAlbumsEvenAcrossCompilationArtists() {
        let seed = track("seed", artistID: "seed-artist")
        let previous = track("previous", artistID: "artist-a", albumID: "shared-album")
        let sameAlbum = candidate(
            track("same-album", artistID: "artist-b", albumID: "shared-album"),
            seed: seed,
            rank: 1
        )
        let otherAlbum = candidate(
            track("other-album", artistID: "artist-c", albumID: "other-album"),
            seed: seed,
            rank: 4
        )
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [previous]
        )

        let result = session.select(from: [sameAlbum, otherAlbum], limit: 1)

        XCTAssertEqual(result.tracks.map(\.id), ["other-album"])
        XCTAssertEqual(result.selected.first?.relaxationTier, .strict)
    }

    func testAlternateVersionOfSeenSongIsRejected() {
        let seed = track("seed", artistID: "seed-artist")
        let original = track(
            "original",
            title: "Midnight Drive",
            artistID: "artist-a"
        )
        let remaster = candidate(
            track(
                "remaster",
                title: "Midnight Drive (2024 Remastered Version)",
                artistID: "artist-a"
            ),
            seed: seed,
            rank: 1
        )
        var session = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [original]
        )

        let result = session.select(from: [remaster], limit: 1)

        XCTAssertTrue(result.selected.isEmpty)
        XCTAssertEqual(result.rejected.map(\.reason), [.alreadySeenSong])
        XCTAssertEqual(
            AutomixCanonicalIdentity.songKey(for: original),
            AutomixCanonicalIdentity.songKey(for: remaster.track)
        )
    }

    func testMissingArtistAndAlbumMetadataDoNotCollapseUnrelatedTracks() {
        let seed = track("seed", artistID: "seed-artist")
        let first = candidate(
            track("unknown-1", title: "First", artistID: nil, artistName: ""),
            seed: seed,
            rank: 1
        )
        let second = candidate(
            track("unknown-2", title: "Second", artistID: nil, artistName: "Unknown Artist"),
            seed: seed,
            rank: 2
        )
        var session = AutomixSelectionSession(intentTracks: [seed])

        let result = session.select(from: [first, second], limit: 2)

        XCTAssertEqual(Set(result.tracks.map(\.id)), ["unknown-1", "unknown-2"])
        XCTAssertTrue(result.selected.allSatisfy { $0.relaxationTier == .strict })
        XCTAssertNotEqual(
            AutomixCanonicalIdentity.primaryArtistKey(for: first.track),
            AutomixCanonicalIdentity.primaryArtistKey(for: second.track)
        )
    }

    func testRelaxationIsDeterministicWhenOnlyRepeatedArtistIsAvailable() {
        let seed = track("seed", artistID: "seed-artist")
        let previous = track("previous", artistID: "artist-a")
        let alpha = candidate(track("alpha", artistID: "artist-a"), seed: seed, rank: 1)
        let beta = candidate(track("beta", artistID: "artist-a"), seed: seed, rank: 1)
        var forward = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [previous]
        )
        var reversed = AutomixSelectionSession(
            intentTracks: [seed],
            historyTracks: [previous]
        )

        let forwardResult = forward.select(from: [alpha, beta], limit: 1)
        let reversedResult = reversed.select(from: [beta, alpha], limit: 1)

        XCTAssertEqual(forwardResult.tracks.map(\.id), ["alpha"])
        XCTAssertEqual(reversedResult.tracks.map(\.id), ["alpha"])
        XCTAssertEqual(forwardResult.selected.first?.relaxationTier, .lastResort)
        XCTAssertEqual(reversedResult.selected.first?.relaxationTier, .lastResort)
    }

    func testGeneratedTracksNeverBecomeIntentAnchors() {
        let seed = track("seed", artistID: "seed-artist")
        let generatedTrack = track("generated", artistID: "artist-a")
        let generated = candidate(generatedTrack, seed: seed, rank: 1)
        var session = AutomixSelectionSession(intentTracks: [seed])

        let first = session.select(from: [generated], limit: 1)
        session.record(generatedTrack, outcome: .completed)
        let drifted = candidate(
            track("drifted", artistID: "artist-b"),
            seed: generatedTrack,
            rank: 1
        )
        let second = session.select(from: [drifted], limit: 1)

        XCTAssertEqual(first.tracks.map(\.id), ["generated"])
        XCTAssertEqual(session.intentAnchorIDs, ["seed"])
        XCTAssertTrue(second.selected.isEmpty)
        XCTAssertEqual(second.rejected.map(\.reason), [.unanchoredProvenance])
    }

    func testQualityFloorRejectsDeepSingleSeedTail() {
        let seed = track("seed", artistID: "seed-artist")
        let deepTail = candidate(
            track("deep-tail", artistID: "artist-a"),
            seed: seed,
            rank: 400
        )
        var session = AutomixSelectionSession(intentTracks: [seed])

        let result = session.select(from: [deepTail], limit: 1)

        XCTAssertTrue(result.selected.isEmpty)
        XCTAssertTrue(result.retainedCandidates.isEmpty)
        XCTAssertEqual(result.rejected.map(\.reason), [.belowQualityFloor])
        XCTAssertEqual(result.consumedCandidates, [deepTail])
    }

    func testQualityFloorDecaysSingleRadioSupportAcrossContinuations() {
        let seed = track("seed", artistID: "seed-artist")
        let configuration = AutomixSelectionConfiguration(agreementTarget: 1)
        let nearby = candidate(
            track("nearby", artistID: "artist-a"),
            seed: seed,
            rank: 1,
            depth: 2
        )
        let deep = candidate(
            track("deep", artistID: "artist-b"),
            seed: seed,
            rank: 1,
            depth: 8
        )
        var nearbySession = AutomixSelectionSession(
            intentTracks: [seed],
            configuration: configuration
        )
        var deepSession = AutomixSelectionSession(
            intentTracks: [seed],
            configuration: configuration
        )

        let nearbyResult = nearbySession.select(from: [nearby], limit: 1)
        let deepResult = deepSession.select(from: [deep], limit: 1)

        XCTAssertEqual(nearbyResult.tracks.map(\.id), ["nearby"])
        XCTAssertTrue(deepResult.selected.isEmpty)
        XCTAssertEqual(deepResult.rejected.map(\.reason), [.belowQualityFloor])
    }

    func testSingleSeedQualityCannotPassOnAgreementBonusAlone() {
        let seed = track("seed", artistID: "seed-artist")
        let configuration = AutomixSelectionConfiguration(
            agreementTarget: 1
        )
        let nearbyContinuation = candidate(
            track("nearby-continuation", artistID: "artist-a"),
            seed: seed,
            rank: 40,
            depth: 1
        )
        let distantRestart = candidate(
            track("distant-restart", artistID: "artist-b"),
            seed: seed,
            rank: 100,
            depth: 0
        )
        var nearbySession = AutomixSelectionSession(
            intentTracks: [seed],
            configuration: configuration
        )
        var distantSession = AutomixSelectionSession(
            intentTracks: [seed],
            configuration: configuration
        )

        XCTAssertEqual(
            nearbySession.select(from: [nearbyContinuation], limit: 1).tracks.map(\.id),
            ["nearby-continuation"]
        )
        XCTAssertEqual(
            distantSession.select(from: [distantRestart], limit: 1).rejected.map(\.reason),
            [.belowQualityFloor]
        )
    }

    func testHabitAffinityBreaksOtherwiseEqualCandidateTie() {
        let seed = track("seed", artistID: "seed-artist")
        let alpha = candidate(track("alpha", artistID: "artist-a"), seed: seed, rank: 1)
        let beta = candidate(track("beta", artistID: "artist-b"), seed: seed, rank: 1)
        var session = AutomixSelectionSession(intentTracks: [seed])

        let result = session.select(
            from: [alpha, beta],
            limit: 1,
            habitSignals: AutomixHabitSignals(trackAffinity: ["beta": 1])
        )

        XCTAssertEqual(result.tracks.map(\.id), ["beta"])
        XCTAssertEqual(result.retainedCandidates, [alpha])
    }

    func testNegativeHabitAffinityLowersCandidateBelowUnknownNeutral() {
        let seed = track("seed", artistID: "seed-artist")
        let alpha = candidate(track("alpha", artistID: "artist-a"), seed: seed, rank: 1)
        let beta = candidate(track("beta", artistID: "artist-b"), seed: seed, rank: 1)
        var session = AutomixSelectionSession(intentTracks: [seed])

        let result = session.select(
            from: [alpha, beta],
            limit: 1,
            habitSignals: AutomixHabitSignals(trackAffinity: ["alpha": -1])
        )

        XCTAssertEqual(result.tracks.map(\.id), ["beta"])
        XCTAssertEqual(result.retainedCandidates, [alpha])
    }

    func testDuplicateProvenanceRowsAreConsumedTogether() {
        let firstSeed = track("seed-1", artistID: "seed-artist-1")
        let secondSeed = track("seed-2", artistID: "seed-artist-2")
        let nonAnchor = track("not-an-anchor", artistID: "other-seed-artist")
        let recommendation = track("recommendation", artistID: "artist-a")
        let first = candidate(recommendation, seed: firstSeed, rank: 3)
        let second = candidate(recommendation, seed: secondSeed, rank: 1)
        let redundant = candidate(recommendation, seed: nonAnchor, rank: 1)
        var session = AutomixSelectionSession(intentTracks: [firstSeed, secondSeed])

        let result = session.select(from: [first, redundant, second], limit: 1)

        XCTAssertEqual(result.tracks.map(\.id), ["recommendation"])
        XCTAssertEqual(Set(result.selected[0].provenance), [first, second, redundant])
        XCTAssertEqual(Set(result.consumedCandidates), [first, second, redundant])
        XCTAssertTrue(result.retainedCandidates.isEmpty)
    }

    private func candidate(
        _ track: Track,
        seed: Track,
        rank: Int,
        depth: Int = 0
    ) -> AutomixCandidate {
        AutomixCandidate(
            track: track,
            seedID: seed.id,
            nativeRank: rank,
            continuationDepth: depth
        )
    }

    private func track(
        _ id: String,
        title: String? = nil,
        artistID: String? = nil,
        artistName: String? = nil,
        albumID: String? = nil
    ) -> Track {
        let resolvedArtistID = artistID
        let resolvedArtistName = artistName ?? artistID ?? "Artist \(id)"
        return Track(
            id: id,
            title: title ?? "Song \(id)",
            artist: resolvedArtistName,
            artworkURL: "",
            duration: 180,
            artistIDs: resolvedArtistID.map { [$0] },
            artistCredits: resolvedArtistID.map {
                [TrackArtistCredit(id: $0, name: resolvedArtistName, artworkURL: nil)]
            },
            albumID: albumID,
            albumName: albumID.map { "Album \($0)" }
        )
    }
}
