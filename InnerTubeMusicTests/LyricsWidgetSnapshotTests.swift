import XCTest
@testable import InnerTubeMusic

final class LyricsWidgetSnapshotTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testWidgetCuesUsePreferredChineseLyricsScript() {
        let lyrics = SyncedLyrics(
            lines: [
                SyncedLyricLine(
                    text: "后台音乐与梦想",
                    startTime: 1,
                    endTime: 4,
                    words: []
                )
            ],
            precision: .line,
            source: "test",
            language: "zh-Hans"
        )

        let cues = makeLyricsWidgetCues(
            from: lyrics,
            preferredScript: .traditional
        )

        XCTAssertEqual(cues.map(\.text), ["後台音樂與夢想"])
        XCTAssertEqual(cues.first?.startTime, 1)
        XCTAssertEqual(cues.first?.endTime, 4)
    }

    func testNowPlayingDeepLinkRecognizesTheWidgetDestination() {
        XCTAssertTrue(NowPlayingDeepLink.matches(NowPlayingDeepLink.url))
    }

    func testNowPlayingDeepLinkRejectsOtherAppDestinations() throws {
        let candidates = try [
            "innertubemusic://library",
            "innertubemusic://now-playing?source=other",
            "innertubemusic://now-playing:123",
            "innertubemusic://user@now-playing",
            "discord-1530786376583479448://authorize",
            "https://example.com/now-playing"
        ].map { try XCTUnwrap(URL(string: $0)) }

        XCTAssertTrue(candidates.allSatisfy { !NowPlayingDeepLink.matches($0) })
    }

    func testPresentationUsesActiveCueAsCurrentAndFollowingCueAsNext() {
        let snapshot = makeSnapshot(
            cues: [
                cue("First line", start: 1, end: 4),
                cue("Second line", start: 5, end: 8),
                cue("Third line", start: 9, end: 12),
                cue("Fourth line", start: 13, end: 16)
            ]
        )

        let presentation = snapshot.presentation(
            at: anchorDate.addingTimeInterval(2)
        )

        XCTAssertEqual(presentation.phase, .available)
        XCTAssertEqual(presentation.currentLine, "First line")
        XCTAssertEqual(presentation.nextLine, "Second line")
        XCTAssertEqual(
            presentation.upcomingCues.map(\.text),
            ["Second line", "Third line"]
        )
        XCTAssertEqual(
            presentation.visibleCues.map(\.text),
            ["First line", "Second line"]
        )
        XCTAssertEqual(
            presentation.visibleCueSlots.map { $0?.text },
            [nil, "First line", "Second line"]
        )
    }

    func testPresentationKeepsCurrentCueActiveDuringTimingGap() {
        let snapshot = makeSnapshot(
            cues: [
                cue("First line", start: 1, end: 3),
                cue("Second line", start: 5, end: 8),
                cue("Third line", start: 9, end: 12),
                cue("Fourth line", start: 13, end: 16)
            ]
        )

        let presentation = snapshot.presentation(
            at: anchorDate.addingTimeInterval(4)
        )
        let beforeGap = snapshot.presentation(
            at: anchorDate.addingTimeInterval(2.9)
        )

        XCTAssertEqual(presentation.currentLine, "First line")
        XCTAssertEqual(presentation.nextLine, "Second line")
        XCTAssertEqual(
            presentation.upcomingCues.map(\.text),
            ["Second line", "Third line"]
        )
        XCTAssertEqual(
            presentation.visibleCueSlots.map { $0?.text },
            [nil, "First line", "Second line"]
        )
        XCTAssertEqual(
            beforeGap.currentCue?.id,
            presentation.currentCue?.id
        )
        XCTAssertEqual(
            beforeGap.upcomingCues.first?.id,
            presentation.upcomingCues.first?.id
        )
    }

    func testPresentationPromotesCueAtExactBoundary() {
        let snapshot = makeSnapshot(
            cues: [
                cue("First line", start: 1, end: 5),
                cue("Second line", start: 5, end: 8),
                cue("Third line", start: 9, end: 12),
                cue("Fourth line", start: 13, end: 16)
            ]
        )

        let beforeBoundary = snapshot.presentation(
            at: anchorDate.addingTimeInterval(4.9)
        )
        let atBoundary = snapshot.presentation(
            at: anchorDate.addingTimeInterval(5)
        )

        XCTAssertEqual(atBoundary.currentLine, "Second line")
        XCTAssertEqual(
            atBoundary.upcomingCues.map(\.text),
            ["Third line", "Fourth line"]
        )
        XCTAssertEqual(
            beforeBoundary.upcomingCues.first?.id,
            atBoundary.currentCue?.id
        )
        XCTAssertEqual(
            beforeBoundary.visibleCues.map(\.id),
            atBoundary.visibleCues.prefix(2).map(\.id)
        )
    }

    func testRepeatedLyricsHaveDistinctStableCueIDs() throws {
        let snapshot = makeSnapshot(
            cues: [
                cue("Again", start: 1, end: 2),
                cue("Again", start: 2, end: 3),
                cue("Again", start: 3, end: 4),
                cue("Again", start: 4, end: 5)
            ]
        )

        let beforeFirst = snapshot.presentation(
            at: anchorDate.addingTimeInterval(0.5)
        )
        let firstActive = snapshot.presentation(
            at: anchorDate.addingTimeInterval(1.5)
        )
        let secondActive = snapshot.presentation(
            at: anchorDate.addingTimeInterval(2.5)
        )

        XCTAssertEqual(
            Set(beforeFirst.visibleCues.map(\.id)).count,
            beforeFirst.visibleCues.count
        )
        let firstUpcoming = try XCTUnwrap(beforeFirst.upcomingCues.first)
        let secondUpcoming = try XCTUnwrap(firstActive.upcomingCues.first)
        XCTAssertEqual(firstUpcoming.id, firstActive.currentCue?.id)
        XCTAssertEqual(secondUpcoming.id, secondActive.currentCue?.id)
    }

    func testCueIDsAreScopedToTrack() {
        let cues = [cue("Same line", start: 1, end: 4)]
        let firstTrack = makeSnapshot(trackID: "track-1", cues: cues)
        let secondTrack = makeSnapshot(trackID: "track-2", cues: cues)
        let date = anchorDate.addingTimeInterval(2)

        XCTAssertNotEqual(
            firstTrack.presentation(at: date).currentCue?.id,
            secondTrack.presentation(at: date).currentCue?.id
        )
    }

    func testPresentationReducesWindowNearFinalCue() {
        let snapshot = makeSnapshot(
            cues: [
                cue("First line", start: 1, end: 4),
                cue("Second line", start: 5, end: 8),
                cue("Final line", start: 9, end: 12)
            ]
        )

        let penultimate = snapshot.presentation(
            at: anchorDate.addingTimeInterval(6)
        )
        let final = snapshot.presentation(
            at: anchorDate.addingTimeInterval(10)
        )

        XCTAssertEqual(penultimate.currentLine, "Second line")
        XCTAssertEqual(penultimate.upcomingCues.map(\.text), ["Final line"])
        XCTAssertEqual(
            penultimate.visibleCueSlots.map { $0?.text },
            ["First line", "Second line", "Final line"]
        )
        XCTAssertEqual(final.currentLine, "Final line")
        XCTAssertTrue(final.upcomingCues.isEmpty)
        XCTAssertEqual(
            final.visibleCueSlots.map { $0?.text },
            ["Second line", "Final line", nil]
        )
    }

    func testPresentationBeforeFirstAndAfterLastCueEnd() {
        let snapshot = makeSnapshot(
            cues: [
                cue("First line", start: 1, end: 3),
                cue("Last line", start: 5, end: 8)
            ]
        )

        let beforeFirst = snapshot.presentation(at: anchorDate)
        let afterLast = snapshot.presentation(
            at: anchorDate.addingTimeInterval(10)
        )

        XCTAssertNil(beforeFirst.currentLine)
        XCTAssertEqual(beforeFirst.nextLine, "First line")
        XCTAssertEqual(
            beforeFirst.visibleCueSlots.map { $0?.text },
            [nil, nil, "First line"]
        )
        XCTAssertEqual(afterLast.currentLine, "Last line")
        XCTAssertNil(afterLast.nextLine)
        XCTAssertEqual(
            afterLast.visibleCueSlots.map { $0?.text },
            ["First line", "Last line", nil]
        )
    }

    func testElapsedAdvancesOnlyWhilePlaying() {
        let playing = makeSnapshot(
            isPlaying: true,
            anchorElapsed: 2,
            duration: 10
        )
        let paused = makeSnapshot(
            isPlaying: false,
            anchorElapsed: 2,
            duration: 10
        )
        let threeSecondsLater = anchorDate.addingTimeInterval(3)

        XCTAssertEqual(playing.elapsed(at: threeSecondsLater), 5)
        XCTAssertEqual(paused.elapsed(at: threeSecondsLater), 2)
        XCTAssertEqual(
            playing.elapsed(at: anchorDate.addingTimeInterval(-3)),
            2
        )
        XCTAssertEqual(
            playing.elapsed(at: anchorDate.addingTimeInterval(30)),
            10
        )
    }

    func testFutureChangeDatesIncludeCueStartsOnly() {
        let snapshot = makeSnapshot(
            anchorElapsed: 2,
            cues: [
                cue("First line", start: 1, end: 3),
                cue("Second line", start: 5, end: 7),
                cue("Third line", start: 8, end: 10)
            ]
        )

        XCTAssertEqual(
            snapshot.futureChangeDates(after: anchorDate),
            [3, 6].map { anchorDate.addingTimeInterval($0) }
        )
        XCTAssertEqual(
            snapshot.futureChangeDates(after: anchorDate, limit: 1),
            [3].map { anchorDate.addingTimeInterval($0) }
        )
    }

    func testFutureChangeDatesAreEmptyWhilePaused() {
        let snapshot = makeSnapshot(
            isPlaying: false,
            cues: [cue("First line", start: 1, end: 3)]
        )

        XCTAssertTrue(snapshot.futureChangeDates(after: anchorDate).isEmpty)
    }

    func testExpiredSnapshotDoesNotPresentPersistedLyrics() {
        let snapshot = makeSnapshot(
            isPlaying: false,
            cues: [cue("Old line", start: 1, end: 20)]
        )
        let staleDate = anchorDate.addingTimeInterval(
            LyricsWidgetSnapshot.freshnessLifetime + 1
        )

        let presentation = snapshot.presentation(at: staleDate)

        XCTAssertEqual(presentation.phase, .idle)
        XCTAssertNil(presentation.currentLine)
        XCTAssertNil(presentation.nextLine)
    }

    func testPlayingSnapshotRemainsFreshUntilExpectedTrackEnd() {
        let snapshot = makeSnapshot(
            duration: 600,
            cues: [cue("Long-track line", start: 300, end: 305)]
        )

        let presentation = snapshot.presentation(
            at: anchorDate.addingTimeInterval(301)
        )

        XCTAssertEqual(presentation.currentLine, "Long-track line")
    }

    func testPresentationClearsLyricsAtPlaybackEnd() {
        let snapshot = makeSnapshot(
            isPlaying: false,
            anchorElapsed: 10,
            duration: 10,
            cues: [cue("Final line", start: 8, end: 12)]
        )

        let presentation = snapshot.presentation(at: anchorDate)

        XCTAssertEqual(presentation.phase, .available)
        XCTAssertNil(presentation.currentLine)
        XCTAssertNil(presentation.nextLine)
    }

    func testPresentationCarriesTrackMetadataAcrossLyricsStates() {
        let track = LyricsWidgetSnapshot.TrackMetadata(
            title: "Widget Song",
            artist: "First Artist, Second Artist",
            artworkURL: "https://example.com/cover.jpg"
        )

        for phase in [
            LyricsWidgetSnapshot.Phase.loading,
            .available,
            .unavailable,
            .failed
        ] {
            let snapshot = LyricsWidgetSnapshot(
                phase: phase,
                trackID: "track-1",
                track: track,
                isPlaying: true,
                isLoading: false,
                anchorDate: anchorDate,
                anchorElapsed: 0,
                duration: 180,
                cues: []
            )

            XCTAssertEqual(snapshot.presentation(at: anchorDate).track, track)
        }
    }

    func testSnapshotRoundTripsThroughSharedJSONEncoding() throws {
        let track = LyricsWidgetSnapshot.TrackMetadata(
            title: "Widget Song",
            artist: "First Artist, Second Artist",
            artworkURL: "https://example.com/cover.jpg"
        )
        let snapshot = LyricsWidgetSnapshot(
            phase: .available,
            trackID: "track-1",
            track: track,
            isPlaying: true,
            isLoading: false,
            anchorDate: anchorDate.addingTimeInterval(0.125),
            anchorElapsed: 42.5,
            duration: 180,
            cues: [
                cue("First line", start: 40, end: 45),
                cue("Second line", start: 46, end: 50)
            ]
        )

        let encoded = try LyricsWidgetSnapshotStore.encoded(snapshot)
        let decoded = try LyricsWidgetSnapshotStore.decoded(encoded)

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.track, track)
        XCTAssertEqual(
            decoded.presentation(at: anchorDate).visibleCues,
            snapshot.presentation(at: anchorDate).visibleCues
        )
        XCTAssertLessThan(encoded.count, 4_096)
    }

    func testSnapshotDecodesLegacyVersionWithoutTrackMetadata() throws {
        let legacyJSON = """
        {
          "anchorDate": 1700000000000,
          "anchorElapsed": 0,
          "cues": [
            {"endTime": 4, "startTime": 1, "text": "Legacy line"}
          ],
          "duration": 20,
          "isLoading": false,
          "isPlaying": true,
          "phase": "available",
          "trackID": "track-1",
          "updatedAt": 1700000000000,
          "version": 2
        }
        """
        let decoded = try LyricsWidgetSnapshotStore.decoded(
            XCTUnwrap(legacyJSON.data(using: .utf8))
        )

        XCTAssertNil(decoded.track)
        XCTAssertEqual(decoded.trackID, "track-1")
        XCTAssertEqual(decoded.cues.map(\.text), ["Legacy line"])
    }

    private func makeSnapshot(
        trackID: String = "track-1",
        isPlaying: Bool = true,
        anchorElapsed: Double = 0,
        duration: Double = 20,
        cues: [LyricsWidgetSnapshot.Cue] = []
    ) -> LyricsWidgetSnapshot {
        LyricsWidgetSnapshot(
            phase: .available,
            trackID: trackID,
            isPlaying: isPlaying,
            isLoading: false,
            anchorDate: anchorDate,
            anchorElapsed: anchorElapsed,
            duration: duration,
            cues: cues
        )
    }

    private func cue(
        _ text: String,
        start: Double,
        end: Double
    ) -> LyricsWidgetSnapshot.Cue {
        LyricsWidgetSnapshot.Cue(
            text: text,
            startTime: start,
            endTime: end
        )!
    }
}
