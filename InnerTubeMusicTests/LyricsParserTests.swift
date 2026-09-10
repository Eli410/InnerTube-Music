import XCTest
@testable import InnerTubeMusic

final class LyricsParserTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.handler = nil
        URLProtocolStub.delay = nil
        super.tearDown()
    }

    func testChineseLyricsConversionPreservesSyncTiming() {
        let lyrics = SyncedLyrics(
            lines: [
                SyncedLyricLine(
                    text: "後臺音樂與夢想",
                    startTime: 1,
                    endTime: 4,
                    words: [
                        SyncedLyricWord(text: "後臺音樂", startTime: 1, endTime: 2.5),
                        SyncedLyricWord(text: "與夢想", startTime: 2.5, endTime: 4)
                    ]
                )
            ],
            precision: .word,
            source: "test",
            language: "zh-Hant"
        )

        let converted = lyrics.converted(to: .simplified)

        XCTAssertTrue(lyrics.containsChineseText)
        XCTAssertEqual(lyrics.inferredChineseScript, .traditional)
        XCTAssertEqual(converted.lines[0].text, "后台音乐与梦想")
        XCTAssertEqual(converted.lines[0].words.map(\.text), ["后台音乐", "与梦想"])
        XCTAssertEqual(converted.lines[0].startTime, 1)
        XCTAssertEqual(converted.lines[0].endTime, 4)
        XCTAssertEqual(converted.lines[0].words[1].startTime, 2.5)
    }

    func testChineseLyricsDetectionDoesNotTreatJapaneseAsChinese() {
        let lyrics = SyncedLyrics(
            lines: [
                SyncedLyricLine(
                    text: "音楽を聴いている",
                    startTime: 0,
                    endTime: 2,
                    words: []
                )
            ],
            precision: .line,
            source: "test",
            language: nil
        )

        XCTAssertFalse(lyrics.containsChineseText)
        XCTAssertEqual(lyrics.converted(to: .traditional), lyrics)
    }

    func testLyricsfilePrefersWordTiming() throws {
        let value = #"""
        version: "1.0"
        metadata:
          title: "Test Song"
          artist: "Test Artist"
          duration_ms: 120000
          offset_ms: 0
          language: "en"
        lines:
          - text: "Hello world"
            start_ms: 10000
            end_ms: 12000
            words:
              - text: "Hello "
                start_ms: 10000
                end_ms: 10800
              - text: "world"
                start_ms: 10800
                end_ms: 12000
          - text: "Next line"
            start_ms: 12500
            end_ms: 14000
        plain: |
          This must never be displayed.
        """#

        let lyrics = try XCTUnwrap(LyricsfileParser.parse(value, trackDuration: 120))
        XCTAssertEqual(lyrics.precision, .mixed)
        XCTAssertEqual(lyrics.language, "en")
        XCTAssertEqual(lyrics.lines.count, 2)
        XCTAssertEqual(lyrics.lines[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(lyrics.lines[0].words[1].startTime, 10.8, accuracy: 0.001)
        XCTAssertTrue(lyrics.lines[1].words.isEmpty)
    }

    func testLyricsfileWithoutTimedLinesRejectsStaticLyrics() {
        let value = #"""
        version: "1.0"
        metadata:
          title: "Static only"
          artist: "Someone"
        lines: []
        plain: |
          These are plain lyrics.
        """#

        XCTAssertNil(LyricsfileParser.parse(value, trackDuration: 180))
    }

    func testInvalidWordTimingFallsBackToLineTiming() throws {
        let value = #"""
        version: "1.0"
        metadata:
          title: "Test"
          artist: "Artist"
        lines:
          - text: "Expected words"
            start_ms: 1000
            end_ms: 3000
            words:
              - text: "Wrong "
                start_ms: 1000
              - text: "content"
                start_ms: 2000
        """#

        let lyrics = try XCTUnwrap(LyricsfileParser.parse(value, trackDuration: 20))
        XCTAssertEqual(lyrics.precision, .line)
        XCTAssertTrue(lyrics.lines[0].words.isEmpty)
    }

    func testReorderedLyricsfileFieldsAndSingleWordTiming() throws {
        let value = #"""
        version: "1.0"
        metadata:
          title: "Test"
          artist: "Artist"
        lines:
          - start_ms: 1000
            end_ms: 2000
            text: "Hello"
            words:
              - start_ms: 1000
                end_ms: 2000
                text: "Hello"
        """#

        let lyrics = try XCTUnwrap(LyricsfileParser.parse(value, trackDuration: 10))
        XCTAssertEqual(lyrics.precision, .word)
        XCTAssertEqual(lyrics.lines[0].words.map(\.text), ["Hello"])
    }

    func testPlainBlockCannotMasqueradeAsTimedLyrics() {
        let value = #"""
        version: "1.0"
        metadata:
          title: "Static"
          artist: "Artist"
        plain: |
          lines:
            - text: "This is still static"
              start_ms: 1000
              end_ms: 2000
        """#

        XCTAssertNil(LyricsfileParser.parse(value, trackDuration: 10))
    }

    func testLineSyncedLRCUsesNextLineAsEnd() throws {
        let value = """
        [00:01.00] First line
        [00:03.50] Second line
        """

        let lyrics = try XCTUnwrap(LRCParser.parse(value, trackDuration: 10))
        XCTAssertEqual(lyrics.precision, .line)
        XCTAssertEqual(lyrics.lines[0].startTime, 1, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines[0].endTime, 3.5, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines[1].endTime, 10, accuracy: 0.001)
    }

    func testEnhancedLRCProvidesWordTiming() throws {
        let value = """
        [00:01.00]<00:01.00>Hello <00:01.70>world
        [00:03.00]Next line
        """

        let lyrics = try XCTUnwrap(LRCParser.parse(value, trackDuration: 10))
        XCTAssertEqual(lyrics.precision, .mixed)
        XCTAssertEqual(lyrics.lines[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(lyrics.lines[0].words[0].endTime, 1.7, accuracy: 0.001)
    }

    func testSingleWordEnhancedLRCProvidesWordTiming() throws {
        let lyrics = try XCTUnwrap(LRCParser.parse(
            "[00:01.00]<00:01.00>Hello\n[00:03.00]Next",
            trackDuration: 5
        ))

        XCTAssertEqual(lyrics.precision, .mixed)
        XCTAssertEqual(lyrics.lines[0].words.map(\.text), ["Hello"])
        XCTAssertEqual(lyrics.lines[0].words[0].endTime, 3, accuracy: 0.001)
    }

    func testBlankCueEndsPreviousLine() throws {
        let lyrics = try XCTUnwrap(LRCParser.parse(
            "[00:01.00] First\n[00:03.00]\n[00:05.00] Second",
            trackDuration: 8
        ))

        XCTAssertEqual(lyrics.lines[0].endTime, 3, accuracy: 0.001)
        XCTAssertNil(lyrics.activeLineIndex(at: 4))
        XCTAssertEqual(lyrics.activeLineIndex(at: 5), 1)
    }

    func testLRCOffsetMovesLineAndWordTiming() throws {
        let lyrics = try XCTUnwrap(LRCParser.parse(
            "[offset:+500]\n[00:01.00]<00:01.00>Hello",
            trackDuration: 4
        ))

        XCTAssertEqual(lyrics.lines[0].startTime, 1.5, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines[0].words[0].startTime, 1.5, accuracy: 0.001)
    }

    func testEnhancedTimingOutsideLineFallsBackToLineSync() throws {
        let lyrics = try XCTUnwrap(LRCParser.parse(
            "[00:02.00]<00:01.00>Too <00:02.50>early\n[00:04.00]Next",
            trackDuration: 6
        ))

        XCTAssertTrue(lyrics.lines[0].words.isEmpty)
        XCTAssertEqual(lyrics.precision, .line)
    }

    func testActiveTimingBoundaries() throws {
        let lyrics = try XCTUnwrap(LRCParser.parse(
            "[00:01.00] First\n[00:03.00] Second",
            trackDuration: 5
        ))

        XCTAssertNil(lyrics.activeLineIndex(at: 0.99))
        XCTAssertEqual(lyrics.activeLineIndex(at: 1), 0)
        XCTAssertEqual(lyrics.activeLineIndex(at: 3), 1)
        XCTAssertNil(lyrics.activeLineIndex(at: 5))
    }

    func testActiveTimingAndPreviewAcrossExplicitGap() {
        let lyrics = SyncedLyrics(
            lines: [
                SyncedLyricLine(
                    text: "First",
                    startTime: 1,
                    endTime: 2,
                    words: []
                ),
                SyncedLyricLine(
                    text: "Second",
                    startTime: 4,
                    endTime: 5,
                    words: []
                )
            ],
            precision: .line,
            source: "Test",
            language: nil
        )

        XCTAssertNil(lyrics.activeLineIndex(at: 3))
        XCTAssertEqual(lyrics.previewLine(at: 3)?.text, "Second")
    }

    func testPlayerLyricsSwipeRequiresDominantUpwardMotion() {
        XCTAssertTrue(PlayerView.isUpwardLyricsSwipe(CGSize(width: 12, height: -72)))
        XCTAssertFalse(PlayerView.isUpwardLyricsSwipe(CGSize(width: 12, height: -59)))
        XCTAssertFalse(PlayerView.isUpwardLyricsSwipe(CGSize(width: 72, height: -60)))
        XCTAssertFalse(PlayerView.isUpwardLyricsSwipe(CGSize(width: 0, height: 72)))
    }

    @MainActor
    func testQueueCachePolicyDoesNotRequireAnActivePresentation() {
        XCTAssertTrue(PlayerStore.allowsQueuePrefetch(
            playbackIsReady: true,
            playbackIsPlaying: true
        ))
        XCTAssertFalse(PlayerStore.allowsQueuePrefetch(
            playbackIsReady: false,
            playbackIsPlaying: true
        ))
        XCTAssertFalse(PlayerStore.allowsQueuePrefetch(
            playbackIsReady: true,
            playbackIsPlaying: false
        ))
        XCTAssertFalse(PlayerStore.allowsQueuePrefetch(
            playbackIsReady: false,
            playbackIsPlaying: false
        ))
    }

    @MainActor
    func testNowPlayingPersistentIDIsStableAndContentSpecific() {
        XCTAssertEqual(
            PlayerStore.nowPlayingPersistentID(for: "video-id"),
            4_703_335_890_172_325_150
        )
        XCTAssertNotEqual(
            PlayerStore.nowPlayingPersistentID(for: "video-id"),
            PlayerStore.nowPlayingPersistentID(for: "next-video-id")
        )
    }

    @MainActor
    func testRepeatedSelectionCoalescesOnlyDuringTheSameActiveStartup() {
        XCTAssertTrue(PlayerStore.shouldCoalescePlaybackSelection(
            requestedTrackID: "same",
            currentTrackID: "same",
            wantsPlayback: true,
            isPlaying: false,
            activeLoadTrackID: "same"
        ))
        XCTAssertFalse(PlayerStore.shouldCoalescePlaybackSelection(
            requestedTrackID: "new",
            currentTrackID: "same",
            wantsPlayback: true,
            isPlaying: false,
            activeLoadTrackID: "same"
        ))
        XCTAssertFalse(PlayerStore.shouldCoalescePlaybackSelection(
            requestedTrackID: "same",
            currentTrackID: "same",
            wantsPlayback: false,
            isPlaying: false,
            activeLoadTrackID: "same"
        ))
        XCTAssertFalse(PlayerStore.shouldCoalescePlaybackSelection(
            requestedTrackID: "same",
            currentTrackID: "same",
            wantsPlayback: true,
            isPlaying: true,
            activeLoadTrackID: nil
        ))
    }

    @MainActor
    func testPreparedSuccessorPromotionRequiresExactQueueAndCacheIdentity() {
        let matches = PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        )
        XCTAssertTrue(matches)

        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2,
            itemHasFailed: true
        ))

        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "other",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "other-current",
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: nil,
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: 3,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: nil,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "wrong-predecessor",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 8,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 2,
            preparedPlaybackCacheGeneration: 2
        ))
        XCTAssertFalse(PlayerStore.canPromotePreparedSuccessor(
            requestedTrackID: "next",
            preparedTrackID: "next",
            currentTrackID: "current",
            predecessorTrackID: "current",
            currentQueueIndex: 4,
            targetQueueIndex: 4,
            queueStructureRevision: 7,
            preparedQueueStructureRevision: 7,
            playbackCacheGeneration: 3,
            preparedPlaybackCacheGeneration: 2
        ))
    }

    @MainActor
    func testAudibleEstimateAddsRouteLatencyToMediaAdvance() {
        XCTAssertEqual(
            PlayerStore.estimatedAudibleOutputMilliseconds(
                firstMediaAdvanceMilliseconds: 100,
                routeOutputLatencySeconds: 1.4
            ),
            1_500,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PlayerStore.estimatedAudibleOutputMilliseconds(
                firstMediaAdvanceMilliseconds: 100,
                routeOutputLatencySeconds: -1
            ),
            100,
            accuracy: 0.001
        )
    }

    @MainActor
    func testImmediatePlaybackReadinessRequiresReadyItemAndBufferedAudio() {
        XCTAssertFalse(PlayerStore.hasImmediatePlaybackReadiness(
            isReadyToPlay: false,
            bufferedSecondsFromStart: 2
        ))
        XCTAssertFalse(PlayerStore.hasImmediatePlaybackReadiness(
            isReadyToPlay: true,
            bufferedSecondsFromStart: 0
        ))
        XCTAssertFalse(PlayerStore.hasImmediatePlaybackReadiness(
            isReadyToPlay: true,
            bufferedSecondsFromStart: 0.49
        ))
        XCTAssertTrue(PlayerStore.hasImmediatePlaybackReadiness(
            isReadyToPlay: true,
            bufferedSecondsFromStart: 0.5
        ))
        XCTAssertFalse(PlayerStore.hasImmediatePlaybackReadiness(
            isReadyToPlay: true,
            bufferedSecondsFromStart: .nan
        ))
    }

    @MainActor
    func testPlaybackOutputConfirmationRequiresDeadlineItemAndActiveTransport() {
        let confirms: (Double, Bool, Bool, Bool) -> Bool = {
            elapsed, observedMedia, itemMatches, transportActive in
            PlayerStore.confirmsPlaybackOutputDeadline(
                firstMediaAdvanceWasObserved: observedMedia,
                elapsedMilliseconds: elapsed,
                estimatedAudibleMilliseconds: 2_100,
                routeIOBufferMilliseconds: 20,
                currentItemMatches: itemMatches,
                transportIsActive: transportActive
            )
        }

        XCTAssertFalse(confirms(500, true, true, true))
        XCTAssertTrue(confirms(2_120, true, true, true))
        XCTAssertFalse(confirms(2_120, false, true, true))
        XCTAssertFalse(confirms(2_120, true, false, true))
        XCTAssertFalse(confirms(2_120, true, true, false))
    }

    @MainActor
    func testUnavailableCatalogVideoIsTerminalForStreamRetries() {
        XCTAssertTrue(PlayerStore.isTerminalPlaybackResolutionError(
            YouTubeServiceError.videoUnavailable("This video is unavailable")
        ))
        XCTAssertFalse(PlayerStore.isTerminalPlaybackResolutionError(
            YouTubeServiceError.message("Streaming data not available")
        ))
        XCTAssertFalse(PlayerStore.isTerminalPlaybackResolutionError(
            URLError(.timedOut)
        ))
    }

    func testProgressiveLoaderRespondsWithCachedSliceBeforeNetworkRemainder() throws {
        let cachedByteCount = 250 * 1_024
        let requestedEnd = Int64(512 * 1_024)
        let cachedPlan = try XCTUnwrap(
            ProgressiveMediaResourceLoader.nextResponsePlan(
                offset: 0,
                requestedEnd: requestedEnd,
                cachedPrefixByteCount: cachedByteCount,
                hasRespondedData: false
            )
        )
        XCTAssertEqual(
            cachedPlan,
            .cached(0...Int64(cachedByteCount - 1))
        )

        let networkPlan = try XCTUnwrap(
            ProgressiveMediaResourceLoader.nextResponsePlan(
                offset: Int64(cachedByteCount),
                requestedEnd: requestedEnd,
                cachedPrefixByteCount: cachedByteCount,
                hasRespondedData: true
            )
        )
        XCTAssertEqual(
            networkPlan,
            .network(Int64(cachedByteCount)...(requestedEnd - 1))
        )
    }

    func testProgressiveLoaderBoundsFirstUncachedResponseWithoutOverflow() throws {
        let nonzeroStart: Int64 = 1_000_000
        let coldPlan = try XCTUnwrap(
            ProgressiveMediaResourceLoader.nextResponsePlan(
                offset: nonzeroStart,
                requestedEnd: nonzeroStart + 512 * 1_024,
                cachedPrefixByteCount: 0,
                hasRespondedData: false
            )
        )
        XCTAssertEqual(
            coldPlan,
            .network(nonzeroStart...(nonzeroStart + 64 * 1_024 - 1))
        )

        let nearMaximum = Int64.max - 100
        XCTAssertEqual(
            ProgressiveMediaResourceLoader.nextResponsePlan(
                offset: nearMaximum,
                requestedEnd: Int64.max,
                cachedPrefixByteCount: 0,
                hasRespondedData: false
            ),
            .network(nearMaximum...(Int64.max - 1))
        )
    }

    @MainActor
    func testInFlightPrefetchIsRetainedWhenNextTrackBecomesCurrent() {
        XCTAssertTrue(PlayerStore.retainsPrefetchedSource(
            trackID: "next",
            currentTrackID: "next",
            upcomingTrackIDs: []
        ))
        XCTAssertTrue(PlayerStore.retainsPrefetchedSource(
            trackID: "next",
            currentTrackID: "current",
            upcomingTrackIDs: ["next"]
        ))
        XCTAssertFalse(PlayerStore.retainsPrefetchedSource(
            trackID: "removed",
            currentTrackID: "current",
            upcomingTrackIDs: ["next"]
        ))
    }

    @MainActor
    func testQueuePrefetchIncludesEveryUniqueUpcomingTrack() {
        let current = Track(
            id: "current",
            title: "Current",
            artist: "Artist",
            artworkURL: "",
            duration: 180
        )
        let first = Track(
            id: "first",
            title: "First",
            artist: "Artist",
            artworkURL: "",
            duration: 180
        )
        let second = Track(
            id: "second",
            title: "Second",
            artist: "Artist",
            artworkURL: "",
            duration: 180
        )
        let third = Track(
            id: "third",
            title: "Third",
            artist: "Artist",
            artworkURL: "",
            duration: 180
        )

        let candidates = PlayerStore.queuePrefetchCandidates(
            from: [current, first, second, first, third]
        )

        XCTAssertEqual(candidates.map(\.id), ["first", "second", "third"])
    }

    @MainActor
    func testQueuePrefetchIncludesFiveUniqueAutomixTracks() {
        func track(_ id: String) -> Track {
            Track(
                id: id,
                title: id,
                artist: "Artist",
                artworkURL: "",
                duration: 180
            )
        }

        let automixIDs = Set((1...6).map { "automix-\($0)" })
        let candidates = PlayerStore.queuePrefetchCandidates(
            from: [
                track("current"),
                track("regular"),
                track("automix-1"),
                track("automix-2"),
                track("automix-2"),
                track("automix-3"),
                track("automix-4"),
                track("automix-5"),
                track("automix-6")
            ],
            automixTrackIDs: automixIDs,
            maximumAutomixCount: 5
        )

        XCTAssertEqual(
            candidates.map(\.id),
            [
                "regular",
                "automix-1",
                "automix-2",
                "automix-3",
                "automix-4",
                "automix-5"
            ]
        )
    }

    @MainActor
    func testProgressivePrefetchIsFullyWarmOnlyAfterTheWholeResourceIsCached() {
        XCTAssertFalse(PlayerStore.isQueuePlaybackFullyWarmed(
            delivery: .progressive,
            cachedByteCount: 0,
            contentLength: 1_000_000
        ))
        XCTAssertFalse(PlayerStore.isQueuePlaybackFullyWarmed(
            delivery: .progressive,
            cachedByteCount: 250_000,
            contentLength: 1_000_000
        ))
        XCTAssertTrue(PlayerStore.isQueuePlaybackFullyWarmed(
            delivery: .progressive,
            cachedByteCount: 1_000_000,
            contentLength: 1_000_000
        ))
        XCTAssertTrue(PlayerStore.isQueuePlaybackFullyWarmed(
            delivery: .hls,
            cachedByteCount: 0,
            contentLength: 0
        ))
    }

    @MainActor
    func testProgressiveSuccessorWaitsForCompleteMediaUnlessUsingFallback() {
        XCTAssertFalse(PlayerStore.canPrepareQueueSuccessor(
            delivery: .progressive,
            hasCompleteCachedMedia: false,
            allowsSourceOnlyProgressive: false
        ))
        XCTAssertTrue(PlayerStore.canPrepareQueueSuccessor(
            delivery: .progressive,
            hasCompleteCachedMedia: true,
            allowsSourceOnlyProgressive: false
        ))
        XCTAssertTrue(PlayerStore.canPrepareQueueSuccessor(
            delivery: .progressive,
            hasCompleteCachedMedia: false,
            allowsSourceOnlyProgressive: true
        ))
        XCTAssertTrue(PlayerStore.canPrepareQueueSuccessor(
            delivery: .hls,
            hasCompleteCachedMedia: false,
            allowsSourceOnlyProgressive: false
        ))
    }

    func testProgressiveLoaderResolvesAllToEndAndBoundedRequests() {
        XCTAssertEqual(
            ProgressiveMediaResourceLoader.resolvedRequestEnd(
                requestedOffset: 128,
                requestedLength: 2,
                requestsAllDataToEndOfResource: true,
                contentLength: 1_000_000
            ),
            1_000_000
        )
        XCTAssertEqual(
            ProgressiveMediaResourceLoader.resolvedRequestEnd(
                requestedOffset: 128,
                requestedLength: 512,
                requestsAllDataToEndOfResource: false,
                contentLength: 1_000_000
            ),
            640
        )
        XCTAssertEqual(
            ProgressiveMediaResourceLoader.resolvedRequestEnd(
                requestedOffset: Int64.max - 10,
                requestedLength: 100,
                requestsAllDataToEndOfResource: false,
                contentLength: Int64.max
            ),
            Int64.max
        )
        XCTAssertNil(ProgressiveMediaResourceLoader.resolvedRequestEnd(
            requestedOffset: -1,
            requestedLength: 100,
            requestsAllDataToEndOfResource: false,
            contentLength: 1_000_000
        ))
    }

    func testEntireLengthIsOnDemandOnlyForACompleteCache() {
        XCTAssertFalse(ProgressiveMediaResourceLoader.hasCompleteCachedResource(
            cachedByteCount: 250_000,
            contentLength: 1_000_000
        ))
        XCTAssertTrue(ProgressiveMediaResourceLoader.hasCompleteCachedResource(
            cachedByteCount: 1_000_000,
            contentLength: 1_000_000
        ))
        XCTAssertTrue(ProgressiveMediaResourceLoader.hasCompleteCachedResource(
            cachedByteCount: 1_000_001,
            contentLength: 1_000_000
        ))
        XCTAssertFalse(ProgressiveMediaResourceLoader.hasCompleteCachedResource(
            cachedByteCount: 0,
            contentLength: 0
        ))
    }

    @MainActor
    func testProgressivePlaybackDoesNotWaitForAutomaticDurationLoading() {
        XCTAssertEqual(
            PlayerStore.automaticallyLoadedAssetKeys(for: .progressive),
            []
        )
        XCTAssertNil(PlayerStore.automaticallyLoadedAssetKeys(for: .hls))
    }

    @MainActor
    func testDirectLocalPlaybackRequiresAnExactCompleteProgressiveFile() {
        XCTAssertTrue(PlayerStore.shouldUseLocalCachedMediaFile(
            delivery: .progressive,
            cachedFileByteCount: 1_000_000,
            contentLength: 1_000_000,
            fileExists: true
        ))
        XCTAssertFalse(PlayerStore.shouldUseLocalCachedMediaFile(
            delivery: .progressive,
            cachedFileByteCount: 999_999,
            contentLength: 1_000_000,
            fileExists: true
        ))
        XCTAssertFalse(PlayerStore.shouldUseLocalCachedMediaFile(
            delivery: .progressive,
            cachedFileByteCount: 1_000_001,
            contentLength: 1_000_000,
            fileExists: true
        ))
        XCTAssertFalse(PlayerStore.shouldUseLocalCachedMediaFile(
            delivery: .hls,
            cachedFileByteCount: 1_000_000,
            contentLength: 1_000_000,
            fileExists: true
        ))
        XCTAssertFalse(PlayerStore.shouldUseLocalCachedMediaFile(
            delivery: .progressive,
            cachedFileByteCount: 1_000_000,
            contentLength: 1_000_000,
            fileExists: false
        ))
    }

    func testCachedPlaybackFileLeaseSurvivesCacheEviction() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "PlaybackPrefixCacheTests-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PlaybackPrefixCache(directory: directory)
        let sourceURL = try XCTUnwrap(URL(string: "https://example.com/audio"))
        let data = Data(repeating: 0x5A, count: 1_024)

        try await cache.store(
            data,
            for: "track",
            sourceURL: sourceURL,
            fileExtension: "m4a"
        )
        var resource = await cache.resource(
            for: "track",
            sourceURL: sourceURL
        )
        XCTAssertNotNil(resource)
        let fileURL = try XCTUnwrap(resource?.file.url)
        weak var weakFile: PlaybackCachedMediaFile?
        weakFile = resource?.file

        XCTAssertEqual(resource?.data, data)
        XCTAssertEqual(fileURL.pathExtension, "m4a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        await cache.remove("track")
        XCTAssertNotNil(weakFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        resource = nil
        XCTAssertNil(weakFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @MainActor
    func testPlaybackNetworkRetryPolicyRecognizesTransientFailures() {
        XCTAssertTrue(PlayerStore.isRecoverablePlaybackNetworkError(URLError(.timedOut)))
        XCTAssertTrue(PlayerStore.isRecoverablePlaybackNetworkError(URLError(.networkConnectionLost)))
        XCTAssertTrue(PlayerStore.isRecoverablePlaybackNetworkError(URLError(.notConnectedToInternet)))
        XCTAssertTrue(PlayerStore.isRecoverablePlaybackNetworkError(URLError(.secureConnectionFailed)))
        XCTAssertTrue(PlayerStore.isRecoverablePlaybackNetworkError(NSError(
            domain: "AVFoundationErrorDomain",
            code: -1,
            userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)]
        )))
        XCTAssertTrue(PlayerStore.isRecoverablePlaybackNetworkError(
            YouTubeServiceError.message("The Internet connection appears to be offline.")
        ))
        XCTAssertFalse(PlayerStore.isRecoverablePlaybackNetworkError(URLError(.badURL)))
        XCTAssertFalse(PlayerStore.isRecoverablePlaybackNetworkError(URLError(.cancelled)))
    }

    @MainActor
    func testPlaybackNetworkRetryPolicyUsesBoundedBackoff() {
        XCTAssertEqual(PlayerStore.automaticPlaybackRetryDelayNanoseconds(forAttempt: 1), 1_000_000_000)
        XCTAssertEqual(PlayerStore.automaticPlaybackRetryDelayNanoseconds(forAttempt: 2), 2_000_000_000)
        XCTAssertEqual(PlayerStore.automaticPlaybackRetryDelayNanoseconds(forAttempt: 3), 4_000_000_000)
        XCTAssertNil(PlayerStore.automaticPlaybackRetryDelayNanoseconds(forAttempt: 4))
    }

    func testLyricPreviewUsesActiveThenUpcomingThenFinalLine() throws {
        let emptyLyrics = SyncedLyrics(
            lines: [],
            precision: .line,
            source: "Test",
            language: nil
        )
        let lyrics = try XCTUnwrap(LRCParser.parse(
            "[00:01.00] First\n[00:03.00]\n[00:05.00] Second",
            trackDuration: 8
        ))

        XCTAssertNil(emptyLyrics.previewLine(at: 0))
        XCTAssertEqual(lyrics.previewLine(at: 0)?.text, "First")
        XCTAssertEqual(lyrics.previewLine(at: 2)?.text, "First")
        XCTAssertEqual(lyrics.previewLine(at: 4)?.text, "Second")
        XCTAssertEqual(lyrics.previewLine(at: 8)?.text, "Second")
    }

    func testServicePrefersWordTimingAcrossSearchCandidates() async throws {
        let lineRecord: [String: Any] = [
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "duration": 10.0,
            "instrumental": false,
            "syncedLyrics": "[00:01.00] Hello world"
        ]
        let wordRecord: [String: Any] = [
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "duration": 10.0,
            "instrumental": false,
            "lyricsfile": #"""
            version: "1.0"
            metadata:
              title: "Test Song"
              artist: "Test Artist"
            lines:
              - text: "Hello world"
                start_ms: 1000
                end_ms: 3000
                words:
                  - text: "Hello "
                    start_ms: 1000
                  - text: "world"
                    start_ms: 2000
                    end_ms: 3000
            """#
        ]
        var requestCount = 0
        URLProtocolStub.handler = { request in
            requestCount += 1
            XCTAssertTrue(request.url?.path.hasSuffix("/search") == true)
            XCTAssertEqual(request.timeoutInterval, 15, accuracy: 0.01)
            return (200, try JSONSerialization.data(withJSONObject: [lineRecord, wordRecord]))
        }

        let lyrics = try await makeService().lyrics(for: testTrack)
        XCTAssertEqual(lyrics?.precision, .word)
        XCTAssertEqual(lyrics?.lines[0].words.count, 2)
        XCTAssertEqual(requestCount, 1)
    }

    func testServiceRejectsStaticOnlySearchResult() async throws {
        let staticRecord: [String: Any] = [
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "duration": 10.0,
            "instrumental": false,
            "plainLyrics": "These lyrics are not timed."
        ]
        URLProtocolStub.handler = { _ in
            return (200, try JSONSerialization.data(withJSONObject: [staticRecord]))
        }

        let lyrics = try await makeService().lyrics(for: testTrack)
        XCTAssertNil(lyrics)
    }

    func testServiceRetriesProgressivelyWithoutVersionAndVideoLabels() async throws {
        let track = Track(
            id: "live-video",
            title: "Test Song (Live Version) [Official Music Video]",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            requestedTitles.append(title ?? "")
            let records = title == "Test Song"
                ? [self.lineRecord(title: "Test Song", artist: "Test Artist")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requestedTitles, [
            "Test Song (Live Version) [Official Music Video]",
            "Test Song (Live Version)",
            "Test Song",
            "Test Song"
        ])
    }

    func testServiceKeepsAValidMatchWhenLaterFallbacksFail() async throws {
        let track = Track(
            id: "fallback-error",
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            requestCount += 1
            guard requestCount == 1 else { throw URLError(.timedOut) }
            let record = self.lineRecord(title: "Test Song", artist: "Test Artist")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertEqual(lyrics?.lines.first?.text, "Matched lyrics")
        XCTAssertGreaterThan(requestCount, 1)
    }

    func testServiceStillPropagatesCancellationAfterAValidCandidate() async {
        let track = Track(
            id: "fallback-cancellation",
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            requestCount += 1
            guard requestCount == 1 else { throw URLError(.cancelled) }
            let record = self.lineRecord(title: "Test Song", artist: "Test Artist")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        do {
            _ = try await makeService().lyrics(for: track)
            XCTFail("Expected cancellation to propagate")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        } catch {
            XCTFail("Expected URLError.cancelled, got \(error)")
        }
    }

    func testServiceRetriesWithoutLiveAtVenueLabel() async throws {
        let track = Track(
            id: "live-venue",
            title: "Test Song (Live at Wembley)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            requestedTitles.append(title ?? "")
            let records = title == "Test Song"
                ? [self.lineRecord(title: "Test Song", artist: "Test Artist")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requestedTitles.first, "Test Song (Live at Wembley)")
        XCTAssertTrue(requestedTitles.contains("Test Song"))
    }

    func testServiceRetriesWithoutDashRemasterSuffix() async throws {
        let track = Track(
            id: "remaster",
            title: "Test Song - Remastered 2011",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            requestedTitles.append(title ?? "")
            let records = title == "Test Song"
                ? [self.lineRecord(title: "Test Song", artist: "Test Artist")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requestedTitles.first, "Test Song - Remastered 2011")
        XCTAssertTrue(requestedTitles.contains("Test Song"))
    }

    func testServiceCanonicalizesArtistPrefixedVideoTitle() async throws {
        let track = Track(
            id: "artist-prefixed-video",
            title: "Popular Artist - Popular Song (Official Video)",
            artist: "Popular Artist",
            artworkURL: "",
            duration: 180
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request) ?? ""
            requestedTitles.append(title)
            let records = title == "Popular Song"
                ? [self.lineRecord(
                    title: "Popular Song",
                    artist: track.artist,
                    duration: track.duration
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requestedTitles.contains("Popular Song"))
    }

    func testServiceCanonicalizesArtistSuffixedLyricsVideoTitle() async throws {
        let track = Track(
            id: "artist-suffixed-video",
            title: "Close With Desires - Teo Glacier (Lyrics Video)",
            artist: "Teo Glacier",
            artworkURL: "",
            duration: 180
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request) ?? ""
            requestedTitles.append(title)
            let records = title == "Close With Desires"
                ? [self.lineRecord(
                    title: "Close With Desires",
                    artist: track.artist,
                    duration: track.duration
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requestedTitles.contains("Close With Desires"))
    }

    func testServiceCanonicalizesQuotedArtistTitleWithBareLyricsLabel() async throws {
        let track = Track(
            id: "quoted-artist-title",
            title: "Jung Kook 'Still With You' Lyrics",
            artist: "Jung Kook",
            artworkURL: "",
            duration: 180
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request) ?? ""
            requestedTitles.append(title)
            let records = title == "Still With You"
                ? [self.lineRecord(
                    title: "Still With You",
                    artist: track.artist,
                    duration: track.duration
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requestedTitles.contains("Still With You"))
    }

    func testServiceInfersArtistFromRawVideoTitleWhenMetadataIsUnknown() async throws {
        let track = Track(
            id: "unknown-video-artist",
            title: "Fourth Artist - Fourth Playlist Track (Lyrics)",
            artist: "Unknown Artist",
            artworkURL: "",
            duration: 220
        )
        var requests: [(title: String?, artist: String?)] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            let artist = Self.queryValue("artist_name", in: request)
            requests.append((title, artist))
            let records = title == "Fourth Playlist Track" && artist == "Fourth Artist"
                ? [self.lineRecord(
                    title: "Fourth Playlist Track",
                    artist: "Fourth Artist",
                    duration: track.duration
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requests.contains {
            $0.title == "Fourth Playlist Track" && $0.artist == "Fourth Artist"
        })
    }

    func testServiceRemovesYouTubeChannelSuffixFromArtist() async throws {
        let cases = ["Popular Artist - Topic", "PopularArtistVEVO"]

        for (index, decoratedArtist) in cases.enumerated() {
            let expectedArtist = index == 0 ? "Popular Artist" : "PopularArtist"
            let track = Track(
                id: "channel-artist-\(index)",
                title: "Popular Song",
                artist: decoratedArtist,
                artworkURL: "",
                duration: 180
            )
            var requestedArtists: [String] = []
            URLProtocolStub.handler = { request in
                let artist = Self.queryValue("artist_name", in: request) ?? ""
                requestedArtists.append(artist)
                let records = artist == expectedArtist
                    ? [self.lineRecord(
                        title: track.title,
                        artist: expectedArtist,
                        duration: track.duration
                    )]
                    : []
                return (200, try JSONSerialization.data(withJSONObject: records))
            }

            let lyrics = try await makeService().lyrics(for: track)

            XCTAssertNotNil(lyrics, decoratedArtist)
            XCTAssertTrue(requestedArtists.contains(expectedArtist), decoratedArtist)
        }
    }

    func testServiceUsesUniqueTightTitleMatchForUnknownArtist() async throws {
        let track = Track(
            id: "unknown-title-only",
            title: "Popular Song",
            artist: "Unknown Artist",
            artworkURL: "",
            duration: 180
        )
        URLProtocolStub.handler = { request in
            let isTitleOnly = Self.queryValue("artist_name", in: request) == nil &&
                Self.queryValue("album_name", in: request) == nil
            let records = isTitleOnly
                ? [self.lineRecord(
                    title: track.title,
                    artist: "Actual Popular Artist",
                    duration: 180.4
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
    }

    func testServiceDoesNotStripAnUnrelatedDashTitle() async throws {
        let track = Track(
            id: "semantic-dash",
            title: "Love - Hate",
            artist: "Other Artist",
            artworkURL: "",
            duration: 180
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            let record = self.lineRecord(
                title: "Love",
                artist: track.artist,
                duration: track.duration
            )
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
        XCTAssertEqual(Set(requestedTitles), [track.title])
    }

    func testServiceAllowsModestDurationDriftForExactMetadata() async throws {
        let track = Track(
            id: "exact-duration-drift",
            title: "Popular Song",
            artist: "Popular Artist",
            artworkURL: "",
            duration: 180
        )
        URLProtocolStub.handler = { _ in
            let record = self.lineRecord(
                title: track.title,
                artist: track.artist,
                duration: 187
            )
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
    }

    func testServiceMatchesLocalizedVersionLabelsAndFullWidthArtistText() async throws {
        let track = Track(
            id: "localized-live",
            title: "光年之外（现场版）",
            artist: "Ｇ．Ｅ．Ｍ．",
            artworkURL: "",
            duration: 10
        )
        var requests: [(title: String?, artist: String?)] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            let artist = Self.queryValue("artist_name", in: request)
            requests.append((title, artist))
            let records = title == "光年之外"
                ? [self.lineRecord(title: "光年之外", artist: "G.E.M.")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requests.first?.title, "光年之外（现场版）")
        XCTAssertEqual(requests.first?.artist, "Ｇ．Ｅ．Ｍ．")
        XCTAssertEqual(requests.last?.title, "光年之外")
    }

    func testServiceMatchesCompoundJapanesePresentationLabel() async throws {
        let track = Track(
            id: "japanese-live",
            title: "曲名（ライブ映像）",
            artist: "歌手",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            requestedTitles.append(title ?? "")
            let records = title == "曲名"
                ? [self.lineRecord(title: "曲名", artist: "歌手")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requestedTitles.first, "曲名（ライブ映像）")
        XCTAssertTrue(requestedTitles.contains("曲名"))
    }

    func testServiceMatchesExactLocalizedLiveAndRemasterLabels() async throws {
        let cases = [
            (decorated: "Canción (Versión en vivo)", base: "Canción"),
            (decorated: "Canção (Versão ao vivo)", base: "Canção"),
            (decorated: "曲名（ライブ バージョン）", base: "曲名"),
            (decorated: "노래 (리마스터 버전)", base: "노래"),
            (decorated: "गीत (लाइव संस्करण)", base: "गीत")
        ]

        for (index, item) in cases.enumerated() {
            let track = Track(
                id: "localized-label-\(index)",
                title: item.decorated,
                artist: "Test Artist",
                artworkURL: "",
                duration: 10
            )
            var requestedTitles: [String] = []
            URLProtocolStub.handler = { request in
                let title = Self.queryValue("track_name", in: request)
                requestedTitles.append(title ?? "")
                let records = title == item.base
                    ? [self.lineRecord(title: item.base, artist: "Test Artist")]
                    : []
                return (200, try JSONSerialization.data(withJSONObject: records))
            }

            let lyrics = try await makeService().lyrics(for: track)

            XCTAssertNotNil(lyrics, item.decorated)
            XCTAssertEqual(requestedTitles.first, item.decorated)
            XCTAssertTrue(requestedTitles.contains(item.base), item.decorated)
        }
    }

    func testServiceUsesCautiousCyrillicRomanizedFallback() async throws {
        let track = Track(
            id: "cyrillic",
            title: "Привет",
            artist: "Кино",
            artworkURL: "",
            duration: 10
        )
        var requests: [(title: String?, artist: String?)] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            let artist = Self.queryValue("artist_name", in: request)
            requests.append((title, artist))
            let records = title == "Privet" && artist == "Kino"
                ? [self.lineRecord(title: "Privet", artist: "Kino")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requests.first?.title, "Привет")
        XCTAssertEqual(requests.first?.artist, "Кино")
        XCTAssertTrue(requests.contains { $0.title == "Privet" && $0.artist == "Kino" })
    }

    func testServiceRemovesCyrillicHardSignMarkersFromRomanizedFallback() async throws {
        let track = Track(
            id: "cyrillic-hard-sign",
            title: "Объект",
            artist: "Кино",
            artworkURL: "",
            duration: 10
        )
        var requests: [(title: String?, artist: String?)] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            let artist = Self.queryValue("artist_name", in: request)
            requests.append((title, artist))
            let records = title == "Obekt" && artist == "Kino"
                ? [self.lineRecord(title: "Obekt", artist: "Kino")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requests.contains { $0.title == "Obekt" && $0.artist == "Kino" })
    }

    func testServiceComposesFeaturedCreditsWithCyrillicTransliteration() async throws {
        let track = Track(
            id: "cyrillic-feature",
            title: "Test Song",
            artist: "Кино ft. Гость",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { _ in
            let record = self.lineRecord(
                title: "Test Song",
                artist: "Kino feat. Gost"
            )
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
    }

    func testServiceSearchesChineseArtistNameAsCompactPinyin() async throws {
        let track = Track(
            id: "chinese-pinyin",
            title: "晴天",
            artist: "周杰倫",
            artworkURL: "",
            duration: 10
        )
        var requestedArtists: [String?] = []
        URLProtocolStub.handler = { request in
            let artist = Self.queryValue("artist_name", in: request)
            requestedArtists.append(artist)
            let compactArtist = artist?
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter(\.isLetter)
            let records = compactArtist == "zhoujielun"
                ? [self.lineRecord(title: "晴天", artist: "Zhou Jielun")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requestedArtists.contains { artist in
            artist?
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter(\.isLetter) == "zhoujielun"
        })
    }

    func testServiceMatchesUniqueCrossScriptArtistAliasFromTitleOnlySearch() async throws {
        let track = Track(
            id: "chinese-english-alias",
            title: "晴天",
            artist: "周杰倫",
            artworkURL: "",
            duration: 10
        )
        var madeTitleOnlyRequest = false
        URLProtocolStub.handler = { request in
            let artist = Self.queryValue("artist_name", in: request)
            let album = Self.queryValue("album_name", in: request)
            let isTitleOnly = artist == nil && album == nil
            madeTitleOnlyRequest = madeTitleOnlyRequest || isTitleOnly
            let records = isTitleOnly
                ? [self.lineRecord(
                    id: 1,
                    title: "晴天",
                    artist: "Jay Chou",
                    duration: 10.4
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(madeTitleOnlyRequest)
    }

    func testServiceMatchesCrossScriptArtistAliasInTheReverseDirection() async throws {
        let track = Track(
            id: "english-chinese-alias",
            title: "晴天",
            artist: "Jay Chou",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { request in
            let records = Self.queryValue("artist_name", in: request) == nil
                ? [self.lineRecord(title: "晴天", artist: "周杰倫")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
    }

    func testServiceTreatsDuplicateAliasRecordsAsOneArtistIdentity() async throws {
        let track = Track(
            id: "duplicate-alias-records",
            title: "晴天",
            artist: "周杰倫",
            artworkURL: "",
            duration: 10
        )
        let wordRecord: [String: Any] = [
            "id": 2,
            "trackName": "晴天",
            "artistName": "Jay Chou",
            "duration": 10.2,
            "instrumental": false,
            "lyricsfile": #"""
            version: "1.0"
            metadata:
              title: "晴天"
              artist: "Jay Chou"
            lines:
              - text: "Word-timed alias"
                start_ms: 1000
                end_ms: 3000
                words:
                  - text: "Word-timed "
                    start_ms: 1000
                  - text: "alias"
                    start_ms: 2000
                    end_ms: 3000
            """#
        ]
        URLProtocolStub.handler = { request in
            let records: [[String: Any]]
            if Self.queryValue("artist_name", in: request) == nil {
                records = [
                    self.lineRecord(
                        id: 1,
                        title: "晴天",
                        artist: "Jay Chou",
                        lyrics: "[00:01.00] Line-timed alias"
                    ),
                    wordRecord
                ]
            } else {
                records = []
            }
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertEqual(lyrics?.precision, .word)
        XCTAssertEqual(lyrics?.lines.first?.text, "Word-timed alias")
    }

    func testServicePrefersDirectArtistMatchOverWordTimedAlias() async throws {
        let track = Track(
            id: "direct-before-alias",
            title: "晴天",
            artist: "周杰倫",
            artworkURL: "",
            duration: 10
        )
        let aliasWordRecord: [String: Any] = [
            "id": 2,
            "trackName": "晴天",
            "artistName": "Jay Chou",
            "duration": 10.0,
            "instrumental": false,
            "lyricsfile": #"""
            version: "1.0"
            metadata:
              title: "晴天"
              artist: "Jay Chou"
            lines:
              - text: "Alias lyrics"
                start_ms: 1000
                end_ms: 3000
                words:
                  - text: "Alias "
                    start_ms: 1000
                  - text: "lyrics"
                    start_ms: 2000
                    end_ms: 3000
            """#
        ]
        URLProtocolStub.handler = { request in
            let artist = Self.queryValue("artist_name", in: request)
            let records: [[String: Any]]
            if artist == "周杰倫" {
                records = [self.lineRecord(
                    id: 1,
                    title: "晴天",
                    artist: "周杰倫",
                    lyrics: "[00:01.00] Direct lyrics"
                )]
            } else if artist == nil {
                records = [aliasWordRecord]
            } else {
                records = []
            }
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertEqual(lyrics?.precision, .line)
        XCTAssertEqual(lyrics?.lines.first?.text, "Direct lyrics")
    }

    func testServiceUsesAlbumToResolveSameScriptArtistAlias() async throws {
        let track = Track(
            id: "album-backed-alias",
            title: "Sunny Day",
            artist: "Zhou Jielun",
            artworkURL: "",
            duration: 10,
            albumName: "Fantasy"
        )
        var requestedAlbums: [String?] = []
        URLProtocolStub.handler = { request in
            let artist = Self.queryValue("artist_name", in: request)
            let album = Self.queryValue("album_name", in: request)
            requestedAlbums.append(album)
            let records: [[String: Any]]
            if artist == nil {
                records = [
                    self.lineRecord(
                        id: 1,
                        title: "Sunny Day",
                        artist: "Jay Chou",
                        albumName: "Fantasy",
                        lyrics: "[00:01.00] Album-backed match"
                    ),
                    self.lineRecord(
                        id: 2,
                        title: "Sunny Day",
                        artist: "Other Artist",
                        albumName: "Other Album",
                        lyrics: "[00:01.00] Wrong artist"
                    )
                ]
            } else {
                records = []
            }
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertEqual(lyrics?.lines.first?.text, "Album-backed match")
        XCTAssertTrue(requestedAlbums.contains("Fantasy"))
    }

    func testServiceRejectsAmbiguousCrossScriptArtistAliases() async throws {
        let track = Track(
            id: "ambiguous-alias",
            title: "晴天",
            artist: "周杰倫",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { request in
            let isTitleOnly = Self.queryValue("artist_name", in: request) == nil &&
                Self.queryValue("album_name", in: request) == nil
            let records = isTitleOnly
                ? [
                    self.lineRecord(id: 1, title: "晴天", artist: "Jay Chou"),
                    self.lineRecord(id: 2, title: "晴天", artist: "Other Artist")
                ]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
    }

    @MainActor
    func testLyricsStorePrefetchWarmsCacheWithoutChangingVisiblePhase() async throws {
        let track = Track(
            id: "prefetched-lyrics",
            title: "Test Song",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestCount = 0
        URLProtocolStub.handler = { request in
            requestCount += 1
            XCTAssertEqual(request.timeoutInterval, 15, accuracy: 0.01)
            let records = [self.lineRecord(
                title: "Test Song",
                artist: "Test Artist",
                lyrics: "[00:01.00] Cached lyrics"
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.prefetch(track)

        guard case .idle = store.phase else {
            return XCTFail("Background prefetch changed the visible lyrics phase.")
        }
        let prefetchedRequestCount = requestCount
        XCTAssertGreaterThan(prefetchedRequestCount, 0)

        await store.load(track)

        XCTAssertEqual(requestCount, prefetchedRequestCount)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("Prefetched lyrics were not loaded from memory.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Cached lyrics")
    }

    @MainActor
    func testLyricsStoreDoesNotTreatAPrefetchMissAsFinal() async throws {
        let track = Track(
            id: "prefetch-miss",
            title: "Later Available Song",
            artist: "Test Artist",
            artworkURL: "",
            duration: 180
        )
        var requestCount = 0
        var lyricsAreAvailable = false
        URLProtocolStub.handler = { _ in
            requestCount += 1
            let records = lyricsAreAvailable
                ? [self.lineRecord(
                    title: track.title,
                    artist: track.artist,
                    duration: track.duration
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.prefetch(track)
        XCTAssertEqual(requestCount, 1)
        guard case .idle = store.phase else {
            return XCTFail("A prefetch miss changed the visible phase.")
        }

        lyricsAreAvailable = true
        await store.load(track)

        XCTAssertEqual(requestCount, 2)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("The speculative prefetch miss suppressed foreground lookup.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Matched lyrics")
    }

    @MainActor
    func testLyricsStoreWarmsQueueAndLoadsCurrentTrackWithoutPresentationLifecycle() async throws {
        let queuedTrack = Track(
            id: "background-queue-lyrics",
            title: "Queued Background Song",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        let currentTrack = Track(
            id: "background-current-lyrics",
            title: "Current Background Song",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        let prefetchStarted = expectation(description: "Background lyrics prefetch started")
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request) ?? ""
            requestedTitles.append(title)
            if title == queuedTrack.title { prefetchStarted.fulfill() }
            let records = [self.lineRecord(
                title: title,
                artist: currentTrack.artist,
                lyrics: "[00:01.00] \(title) lyrics"
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        store.synchronizePrefetch([queuedTrack])
        await fulfillment(of: [prefetchStarted], timeout: 1)
        guard case .idle = store.phase else {
            return XCTFail("Background queue warming changed the visible lyrics phase.")
        }

        await store.load(currentTrack)

        XCTAssertTrue(requestedTitles.contains(queuedTrack.title))
        XCTAssertTrue(requestedTitles.contains(currentTrack.title))
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("Current-track lyrics did not load without an active presentation.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "\(currentTrack.title) lyrics")
    }

    func testServiceSearchesDirectlyInsteadOfWaitingForExactCachePreflight() async throws {
        let track = Track(
            id: "direct-search",
            title: "Exact Song",
            artist: "Exact Artist",
            artworkURL: "",
            duration: 10,
            albumName: "Exact Album"
        )
        var requestPaths: [String] = []
        URLProtocolStub.handler = { request in
            requestPaths.append(request.url?.path ?? "")
            XCTAssertEqual(Self.queryValue("track_name", in: request), track.title)
            XCTAssertEqual(Self.queryValue("artist_name", in: request), track.artist)
            XCTAssertNil(Self.queryValue("album_name", in: request))
            XCTAssertNil(Self.queryValue("duration", in: request))
            let record = self.lineRecord(
                title: track.title,
                artist: track.artist,
                albumName: track.albumName,
                lyrics: "[00:01.00] Direct search lyrics"
            )
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertEqual(requestPaths, ["/api/search"])
        XCTAssertEqual(lyrics?.lines.first?.text, "Direct search lyrics")
    }

    func testBasicServiceSearchOnlyUsesOriginalTitleAndArtist() async throws {
        let track = Track(
            id: "basic-search",
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10,
            albumName: "Test Album"
        )
        var requests: [(title: String?, artist: String?, album: String?)] = []
        URLProtocolStub.handler = { request in
            requests.append((
                Self.queryValue("track_name", in: request),
                Self.queryValue("artist_name", in: request),
                Self.queryValue("album_name", in: request)
            ))
            return (200, try JSONSerialization.data(withJSONObject: []))
        }

        let lyrics = try await makeService().lyrics(
            for: track,
            searchMode: .basic
        )

        XCTAssertNil(lyrics)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.title, track.title)
        XCTAssertEqual(requests.first?.artist, track.artist)
        XCTAssertNil(requests.first?.album)
    }

    @MainActor
    func testLyricsStoreBroaderSearchReturnsAChoiceBeforeApplyingLyrics() async throws {
        let suiteName = "LyricsCandidateChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let track = Track(
            id: "expanded-retry",
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request) ?? ""
            requestedTitles.append(title)
            let records = title == "Test Song"
                ? [
                    self.lineRecord(
                        id: 41,
                        title: "Test Song",
                        artist: track.artist,
                        lyrics: "[00:01.00] First choice"
                    ),
                    self.lineRecord(
                        id: 42,
                        title: "Test Song",
                        artist: track.artist,
                        lyrics: "[00:01.00] Second choice"
                    )
                ]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: "choices"
        )

        await store.load(track)

        XCTAssertEqual(requestedTitles, [track.title])
        guard case .unavailable = store.phase else {
            return XCTFail("The basic lookup should stop after its direct search.")
        }

        await store.searchBroader(track)

        XCTAssertTrue(requestedTitles.dropFirst().contains("Test Song"))
        XCTAssertFalse(requestedTitles.dropFirst().contains(track.title))
        guard case .results(let candidates) = store.candidateSearchPhase else {
            return XCTFail("Try Broader Search did not return choices.")
        }
        XCTAssertEqual(candidates.map(\.id), [41, 42])
        XCTAssertEqual(candidates.first?.title, "Test Song")
        XCTAssertEqual(candidates.first?.artist, track.artist)
        XCTAssertEqual(candidates.first?.lyrics.lines.first?.text, "First choice")
        guard case .unavailable = store.phase else {
            return XCTFail("A candidate was applied before the user chose it.")
        }

        store.select(try XCTUnwrap(candidates.last), for: track)

        guard case .available(let lyrics) = store.phase else {
            return XCTFail("The selected candidate was not applied.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Second choice")
        XCTAssertEqual(store.rememberedCandidateID(for: track), 42)
    }

    func testBroaderLyricsSearchReturnsAtMostFourSyncedCandidates() async throws {
        let track = Track(
            id: "four-candidates",
            title: "Candidate Song",
            artist: "Candidate Artist",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { _ in
            let records = (1...6).map { id in
                self.lineRecord(
                    id: id,
                    title: track.title,
                    artist: track.artist,
                    lyrics: "[00:01.00] Preview \(id)"
                )
            }
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let candidates = try await makeService().broaderLyricsCandidates(for: track)

        XCTAssertEqual(candidates.map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(candidates.count, 4)
        XCTAssertEqual(candidates.first?.title, track.title)
        XCTAssertEqual(candidates.first?.artist, track.artist)
        XCTAssertEqual(candidates.first?.lyrics.previewLine(at: 1.5)?.text, "Preview 1")
    }

    @MainActor
    func testRememberedLyricsChoiceWarmsQueueAndSurvivesStoreRecreation() async throws {
        let suiteName = "LyricsChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let storageKey = "remembered-choice"
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let track = Track(
            id: "remembered-video",
            title: "Remembered Song",
            artist: "Remembered Artist",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { _ in
            (200, try JSONSerialization.data(withJSONObject: []))
        }
        let firstStore = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: storageKey
        )
        await firstStore.load(track)
        let chosenLyrics = try XCTUnwrap(LRCParser.parse(
            "[00:01.00] Remembered choice",
            trackDuration: track.duration
        ))
        firstStore.select(
            LyricsSearchCandidate(
                id: 202,
                title: track.title,
                artist: track.artist,
                lyrics: chosenLyrics
            ),
            for: track
        )

        var requestedPaths: [String] = []
        URLProtocolStub.handler = { request in
            requestedPaths.append(request.url?.path ?? "")
            return (
                200,
                try JSONSerialization.data(withJSONObject: self.lineRecord(
                    id: 202,
                    title: track.title,
                    artist: track.artist,
                    lyrics: "[00:01.00] Remembered choice"
                ))
            )
        }
        let restoredStore = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: storageKey
        )

        await restoredStore.prefetch(track)

        guard case .idle = restoredStore.phase else {
            return XCTFail("Remembered queue warming changed the visible phase.")
        }
        XCTAssertEqual(requestedPaths, ["/api/get/202"])

        await restoredStore.load(track)

        XCTAssertEqual(requestedPaths, ["/api/get/202"])
        XCTAssertEqual(restoredStore.rememberedCandidateID(for: track), 202)
        guard case .available(let lyrics) = restoredStore.phase else {
            return XCTFail("The remembered queue lyrics were not reused.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Remembered choice")
    }

    @MainActor
    func testMissingRememberedLyricsChoiceFallsBackAndIsForgotten() async throws {
        let suiteName = "MissingLyricsChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let storageKey = "missing-choice"
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let track = Track(
            id: "missing-remembered-video",
            title: "Fallback Song",
            artist: "Fallback Artist",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { _ in
            (200, try JSONSerialization.data(withJSONObject: []))
        }
        let firstStore = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: storageKey
        )
        await firstStore.load(track)
        let chosenLyrics = try XCTUnwrap(LRCParser.parse(
            "[00:01.00] Missing choice",
            trackDuration: track.duration
        ))
        firstStore.select(
            LyricsSearchCandidate(
                id: 303,
                title: track.title,
                artist: track.artist,
                lyrics: chosenLyrics
            ),
            for: track
        )

        var requestedPaths: [String] = []
        URLProtocolStub.handler = { request in
            requestedPaths.append(request.url?.path ?? "")
            if request.url?.path == "/api/get/303" {
                return (404, Data())
            }
            let records = [self.lineRecord(
                title: track.title,
                artist: track.artist,
                lyrics: "[00:01.00] Automatic fallback"
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let restoredStore = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: storageKey
        )

        await restoredStore.load(track)

        XCTAssertEqual(requestedPaths.first, "/api/get/303")
        XCTAssertEqual(requestedPaths.count, 2)
        XCTAssertNil(restoredStore.rememberedCandidateID(for: track))
        guard case .available(let lyrics) = restoredStore.phase else {
            return XCTFail("The missing remembered record did not fall back to automatic matching.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Automatic fallback")
    }

    @MainActor
    func testLyricsStoreWaitsForResolvedDurationBeforeSearching() async throws {
        let track = Track(
            id: "missing-duration",
            title: "Popular Song",
            artist: "Popular Artist",
            artworkURL: "",
            duration: 0
        )
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            requestCount += 1
            let records = [self.lineRecord(
                title: track.title,
                artist: track.artist,
                duration: 215
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.load(track)

        XCTAssertEqual(requestCount, 0)
        guard case .loading = store.phase else {
            return XCTFail("A missing catalog duration should wait for playback metadata.")
        }

        await store.updateResolvedPlaybackDuration(215, for: track)

        XCTAssertEqual(requestCount, 1)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("Resolved playback duration did not restart lyrics lookup.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Matched lyrics")
    }

    @MainActor
    func testLyricsStoreCorrectsAStaleCatalogDurationAfterPlaybackResolves() async throws {
        let track = Track(
            id: "stale-duration",
            title: "Popular Song",
            artist: "Popular Artist",
            artworkURL: "",
            duration: 300
        )
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            requestCount += 1
            let records = [self.lineRecord(
                title: track.title,
                artist: track.artist,
                duration: 180
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.load(track)

        XCTAssertEqual(requestCount, 1)
        guard case .unavailable = store.phase else {
            return XCTFail("The stale catalog duration should reject the first result.")
        }

        await store.updateResolvedPlaybackDuration(180, for: track)

        XCTAssertEqual(requestCount, 2)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("The authoritative playback duration did not replace the stale miss.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Matched lyrics")
    }

    @MainActor
    func testLyricsStoreBroaderSearchAfterFailureReturnsAChoice() async throws {
        let suiteName = "LyricsFailureChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let track = Track(
            id: "failed-button-retry",
            title: "Exact Popular Song",
            artist: "Popular Artist",
            artworkURL: "",
            duration: 180
        )
        var requestCount = 0
        var requestedArtists: [String?] = []
        URLProtocolStub.handler = { request in
            requestCount += 1
            let artist = Self.queryValue("artist_name", in: request)
            requestedArtists.append(artist)
            if requestCount <= 2 {
                throw URLError(.timedOut)
            }
            let records = artist == nil
                ? [self.lineRecord(
                    id: 73,
                    title: track.title,
                    artist: track.artist,
                    duration: track.duration
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: "choices"
        )

        await store.load(track)

        guard case .failed = store.phase else {
            return XCTFail("The initial transport failure should be visible.")
        }

        await store.searchBroader(track)

        XCTAssertEqual(requestCount, 3)
        XCTAssertEqual(requestedArtists, [track.artist, track.artist, nil])
        guard case .results(let candidates) = store.candidateSearchPhase,
              let candidate = candidates.first else {
            return XCTFail("The broader search did not return a choice.")
        }
        guard case .failed = store.phase else {
            return XCTFail("The failed lyrics were replaced before the user chose a result.")
        }

        store.select(candidate, for: track)

        guard case .available(let lyrics) = store.phase else {
            return XCTFail("The chosen alternate lyrics were not used.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Matched lyrics")
    }

    @MainActor
    func testOrdinaryLoadDoesNotMaskAnActiveCandidateSearch() async throws {
        let track = Track(
            id: "pending-broader-retry",
            title: "Delayed Popular Song",
            artist: "Popular Artist",
            artworkURL: "",
            duration: 180
        )
        let broaderRequestStarted = expectation(description: "Broader retry request started")
        URLProtocolStub.delay = { request in
            guard Self.queryValue("q", in: request) != nil else { return 0 }
            broaderRequestStarted.fulfill()
            return 0.25
        }
        URLProtocolStub.handler = { request in
            let records = Self.queryValue("q", in: request) == nil
                ? []
                : [self.lineRecord(
                    id: 88,
                    title: track.title,
                    artist: track.artist,
                    duration: track.duration
                )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.load(track)
        guard case .unavailable = store.phase else {
            return XCTFail("The direct lookup should be empty before retry.")
        }

        let retryTask = Task { await store.searchBroader(track) }
        await fulfillment(of: [broaderRequestStarted], timeout: 1)
        let ordinaryLoadTask = Task { await store.load(track) }
        try await Task.sleep(nanoseconds: 50_000_000)

        guard case .searching = store.candidateSearchPhase else {
            retryTask.cancel()
            ordinaryLoadTask.cancel()
            return XCTFail("An ordinary load hid the candidate search while it was still running.")
        }

        await retryTask.value
        await ordinaryLoadTask.value
        guard case .results(let candidates) = store.candidateSearchPhase else {
            return XCTFail("The candidate search did not publish its results.")
        }
        XCTAssertEqual(candidates.map(\.id), [88])
        guard case .unavailable = store.phase else {
            return XCTFail("The candidate was applied without a user selection.")
        }
    }

    @MainActor
    func testLyricsStoreBroaderSearchUsesLRCLIBFreeTextSearch() async throws {
        let suiteName = "LyricsFreeTextChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let track = Track(
            id: "free-text-retry",
            title: "Hard to Find Song",
            artist: "Primary Artist",
            artworkURL: "",
            duration: 10,
            artistCredits: [
                TrackArtistCredit(id: "artist", name: "Primary Artist", artworkURL: nil),
                TrackArtistCredit(id: "guest", name: "Guest Artist", artworkURL: nil)
            ],
            albumName: "Rare Album"
        )
        var requests: [(title: String?, artist: String?, freeText: String?)] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            let artist = Self.queryValue("artist_name", in: request)
            let freeText = Self.queryValue("q", in: request)
            requests.append((title, artist, freeText))
            let records = freeText == "Hard to Find Song Guest Artist"
                ? [self.lineRecord(id: 99, title: track.title, artist: track.artist)]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(
            service: makeService(),
            defaults: defaults,
            choiceStorageKey: "choices"
        )

        await store.load(track)
        await store.searchBroader(track)

        XCTAssertEqual(requests.first?.title, track.title)
        XCTAssertEqual(requests.first?.artist, track.artist)
        XCTAssertNil(requests.first?.freeText)
        XCTAssertEqual(
            requests.filter { $0.title == track.title && $0.artist == track.artist }.count,
            1,
            "Broader search should not repeat the known basic request."
        )
        XCTAssertTrue(requests.contains { $0.freeText == "Hard to Find Song Guest Artist" })
        guard case .results(let candidates) = store.candidateSearchPhase,
              let candidate = candidates.first else {
            return XCTFail("The broader free-text search did not return a choice.")
        }
        store.select(candidate, for: track)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("The broader free-text choice did not return lyrics.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Matched lyrics")
    }

    @MainActor
    func testLyricsStoreCacheIsScopedToTheExactTrackID() async throws {
        let cachedTrack = Track(
            id: "cached-track",
            title: "Same Metadata",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        let differentTrack = Track(
            id: "different-track",
            title: cachedTrack.title,
            artist: cachedTrack.artist,
            artworkURL: "",
            duration: cachedTrack.duration
        )
        var requestCount = 0
        URLProtocolStub.handler = { _ in
            requestCount += 1
            let records = [self.lineRecord(
                title: cachedTrack.title,
                artist: cachedTrack.artist,
                lyrics: "[00:01.00] Exact cached lyrics"
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.prefetch(cachedTrack)
        let cachedRequestCount = requestCount
        XCTAssertEqual(cachedRequestCount, 1)

        await store.load(cachedTrack)
        XCTAssertEqual(requestCount, cachedRequestCount)

        await store.load(differentTrack)
        XCTAssertEqual(requestCount, cachedRequestCount + 1)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("The different track ID did not perform its own lookup.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Exact cached lyrics")
    }

    @MainActor
    func testLyricsStoreRetriesATransientTimeoutInsteadOfCachingTheFailure() async throws {
        let track = Track(
            id: "transient-timeout",
            title: "Transient Song",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestCount = 0
        var remainingTimeouts = 2
        URLProtocolStub.handler = { _ in
            requestCount += 1
            if remainingTimeouts > 0 {
                remainingTimeouts -= 1
                throw URLError(.timedOut)
            }
            let records = [self.lineRecord(
                title: track.title,
                artist: track.artist,
                lyrics: "[00:01.00] Recovered lyrics"
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(service: makeService())

        await store.load(track)

        XCTAssertEqual(requestCount, 2)
        guard case .failed(let message) = store.phase else {
            return XCTFail("The first lookup should expose the transient timeout.")
        }
        XCTAssertEqual(
            message,
            "The lyrics service took too long to respond. Please try again."
        )

        await store.load(track)

        XCTAssertEqual(requestCount, 3)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("A transient timeout was incorrectly cached.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Recovered lyrics")
    }

    func testServiceRetriesExactQueryOnceWithoutBroadeningAfterTransportFailure() async {
        let track = Track(
            id: "bounded-fallbacks",
            title: "Test Song (Live Version) [Official Music Video]",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var querySignatures: [String] = []
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request) ?? ""
            let artist = Self.queryValue("artist_name", in: request) ?? "<none>"
            querySignatures.append("\(title)|\(artist)")
            throw URLError(.timedOut)
        }

        do {
            _ = try await makeService().lyrics(for: track)
            XCTFail("Expected every bounded fallback to time out.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        } catch {
            XCTFail("Expected URLError.timedOut, got \(error)")
        }

        let exactQuery = "Test Song (Live Version) [Official Music Video]|Test Artist"
        XCTAssertEqual(querySignatures, [exactQuery, exactQuery])
    }

    func testServiceEnforcesWallClockAttemptDeadlineBeforeRetryingExactQuery() async throws {
        let track = Track(
            id: "wall-clock-retry",
            title: "Hotel California (2013 Remaster)",
            artist: "Eagles",
            artworkURL: "",
            duration: 391
        )
        var requestedTitles: [String] = []
        var requestOrdinal = 0
        URLProtocolStub.delay = { request in
            requestOrdinal += 1
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            return requestOrdinal == 1 ? 0.5 : 0
        }
        URLProtocolStub.handler = { _ in
            let records = [self.lineRecord(
                title: track.title,
                artist: track.artist,
                duration: track.duration
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        let lyrics = try await makeService(maximumAttemptTimeout: 0.05).lyrics(for: track)
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requestedTitles, [track.title, track.title])
        XCTAssertLessThan(elapsed, 0.4)
    }

    @MainActor
    func testLyricsStorePrefetchCircuitBreakerStopsQueueButForegroundBypassesBackoff() async {
        let failedTrack = Track(
            id: "failed-prefetch",
            title: "Circuit Breaker Song",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        let sentinelTrack = Track(
            id: "prefetch-sentinel",
            title: "Prefetch Sentinel",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        let prefetchAttempts = expectation(description: "The exact prefetch is attempted twice")
        prefetchAttempts.expectedFulfillmentCount = 2
        let unexpectedSentinel = expectation(description: "Prefetch advances during outage backoff")
        unexpectedSentinel.isInverted = true
        var failedRequestCount = 0
        var foregroundMaySucceed = false
        URLProtocolStub.handler = { request in
            let title = Self.queryValue("track_name", in: request)
            if title == failedTrack.title {
                failedRequestCount += 1
                if foregroundMaySucceed {
                    let records = [self.lineRecord(
                        title: failedTrack.title,
                        artist: failedTrack.artist,
                        lyrics: "[00:01.00] Foreground lyrics"
                    )]
                    return (200, try JSONSerialization.data(withJSONObject: records))
                }
                if failedRequestCount <= 2 { prefetchAttempts.fulfill() }
                throw URLError(.timedOut)
            }

            unexpectedSentinel.fulfill()
            let records = [self.lineRecord(
                title: sentinelTrack.title,
                artist: sentinelTrack.artist,
                lyrics: "[00:01.00] Sentinel lyrics"
            )]
            return (200, try JSONSerialization.data(withJSONObject: records))
        }
        let store = LyricsStore(
            service: makeService(),
            prefetchFailureBackoff: 60
        )

        store.synchronizePrefetch([failedTrack, sentinelTrack])
        // A fresh simulator can spend a few hundred milliseconds bringing up
        // URLSession/WebKit infrastructure before the stub receives a request.
        await fulfillment(of: [prefetchAttempts, unexpectedSentinel], timeout: 1)
        XCTAssertEqual(failedRequestCount, 2)

        // A transport outage pauses queue warming, but an explicit foreground
        // request for the same song must not inherit that background backoff.
        store.synchronizePrefetch([failedTrack])
        foregroundMaySucceed = true
        await store.load(failedTrack)

        XCTAssertEqual(failedRequestCount, 3)
        guard case .available(let lyrics) = store.phase else {
            return XCTFail("Foreground lyrics did not bypass prefetch backoff.")
        }
        XCTAssertEqual(lyrics.lines.first?.text, "Foreground lyrics")
    }

    func testServiceRejectsUniqueSameScriptArtistMismatchWithoutAlbum() async throws {
        let track = Track(
            id: "same-script-mismatch",
            title: "Test Song",
            artist: "Taylor Swift",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { request in
            let records = Self.queryValue("artist_name", in: request) == nil
                ? [self.lineRecord(title: "Test Song", artist: "Other Artist")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
    }

    func testServiceSearchesEachSideOfBilingualArtistCredit() async throws {
        let track = Track(
            id: "bilingual-credit",
            title: "晴天",
            artist: "周杰倫 (Jay Chou)",
            artworkURL: "",
            duration: 10
        )
        var requestedArtists: [String?] = []
        URLProtocolStub.handler = { request in
            let artist = Self.queryValue("artist_name", in: request)
            requestedArtists.append(artist)
            let records = artist == "Jay Chou"
                ? [self.lineRecord(title: "晴天", artist: "Jay Chou")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertTrue(requestedArtists.contains("周杰倫"))
        XCTAssertTrue(requestedArtists.contains("Jay Chou"))
    }

    func testServiceRejectsConflictingSameScriptAlbumsAcrossArtistAliases() async throws {
        let track = Track(
            id: "conflicting-albums",
            title: "晴天",
            artist: "周杰倫",
            artworkURL: "",
            duration: 10,
            albumName: "Fantasy"
        )
        URLProtocolStub.handler = { request in
            let isTitleOnly = Self.queryValue("artist_name", in: request) == nil &&
                Self.queryValue("album_name", in: request) == nil
            let records = isTitleOnly
                ? [self.lineRecord(
                    title: "晴天",
                    artist: "Jay Chou",
                    albumName: "November's Chopin"
                )]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
    }

    func testServiceFallsBackToTitleOnlyForPrimaryArtistCredit() async throws {
        let track = Track(
            id: "featured",
            title: "Test Song",
            artist: "Test Artist feat. Guest Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedArtists: [String?] = []
        URLProtocolStub.handler = { request in
            let artist = Self.queryValue("artist_name", in: request)
            requestedArtists.append(artist)
            let records = artist == nil
                ? [self.lineRecord(title: "Test Song", artist: "Test Artist")]
                : []
            return (200, try JSONSerialization.data(withJSONObject: records))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNotNil(lyrics)
        XCTAssertEqual(requestedArtists.count, 2)
        XCTAssertEqual(requestedArtists[0], "Test Artist feat. Guest Artist")
        XCTAssertNil(requestedArtists[1])
    }

    func testServiceDoesNotStripMeaningfulParentheticalTitle() async throws {
        let track = Track(
            id: "parenthetical",
            title: "Sweet Dreams (Are Made of This)",
            artist: "Eurythmics",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            let record = self.lineRecord(title: "Sweet Dreams", artist: "Eurythmics")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
        XCTAssertEqual(Set(requestedTitles), ["Sweet Dreams (Are Made of This)"])
    }

    func testServiceDoesNotStripSemanticWordsThatResembleLabels() async throws {
        let track = Track(
            id: "live-forever",
            title: "Song (Live Forever)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            let record = self.lineRecord(title: "Song", artist: "Test Artist")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
        XCTAssertEqual(Set(requestedTitles), ["Song (Live Forever)"])
    }

    func testServiceDoesNotStripSemanticLiveInParenthetical() async throws {
        let track = Track(
            id: "live-in-the-moment",
            title: "Song (Live in the Moment)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            let record = self.lineRecord(title: "Song", artist: "Test Artist")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
        XCTAssertEqual(Set(requestedTitles), ["Song (Live in the Moment)"])
    }

    func testServiceDoesNotStripLanguageVersionParenthetical() async throws {
        let track = Track(
            id: "english-version",
            title: "Song (English Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            let record = self.lineRecord(title: "Song", artist: "Test Artist")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
        XCTAssertEqual(Set(requestedTitles), ["Song (English Version)"])
    }

    func testServiceDoesNotTreatInstrumentalVersionAsTheVocalBaseTitle() async throws {
        let track = Track(
            id: "instrumental-version",
            title: "Song (Instrumental Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )
        var requestedTitles: [String] = []
        URLProtocolStub.handler = { request in
            requestedTitles.append(Self.queryValue("track_name", in: request) ?? "")
            let record = self.lineRecord(title: "Song", artist: "Test Artist")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
        XCTAssertEqual(Set(requestedTitles), ["Song (Instrumental Version)"])
    }

    func testServiceRejectsPartialCreditForCollaborativeArtist() async throws {
        let track = Track(
            id: "duo",
            title: "Test Song",
            artist: "Simon & Garfunkel",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { _ in
            let record = self.lineRecord(title: "Test Song", artist: "Simon")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
    }

    func testServicePreservesEveryPrimaryCollaboratorBeforeFeaturedArtists() async throws {
        let track = Track(
            id: "featured-duo",
            title: "Test Song",
            artist: "Simon & Garfunkel feat. Guest",
            artworkURL: "",
            duration: 10
        )
        URLProtocolStub.handler = { _ in
            let record = self.lineRecord(title: "Test Song", artist: "Simon")
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
    }

    func testServiceKeepsDurationGateForStrippedVersionMatches() async throws {
        let track = Track(
            id: "long-live",
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 40
        )
        URLProtocolStub.handler = { _ in
            let record = self.lineRecord(
                title: "Test Song",
                artist: "Test Artist",
                duration: 10
            )
            return (200, try JSONSerialization.data(withJSONObject: [record]))
        }

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertNil(lyrics)
    }

    func testExactMetadataConfidenceWinsBeforeTimingPrecision() async throws {
        let exactLine = lineRecord(
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            lyrics: "[00:01.00] Exact live lyrics"
        )
        let baseWord: [String: Any] = [
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "duration": 10.0,
            "instrumental": false,
            "lyricsfile": #"""
            version: "1.0"
            metadata:
              title: "Test Song"
              artist: "Test Artist"
            lines:
              - text: "Less certain lyrics"
                start_ms: 1000
                end_ms: 3000
                words:
                  - text: "Less "
                    start_ms: 1000
                  - text: "certain lyrics"
                    start_ms: 2000
                    end_ms: 3000
            """#
        ]
        URLProtocolStub.handler = { _ in
            return (200, try JSONSerialization.data(withJSONObject: [baseWord, exactLine]))
        }
        let track = Track(
            id: "exact-live",
            title: "Test Song (Live Version)",
            artist: "Test Artist",
            artworkURL: "",
            duration: 10
        )

        let lyrics = try await makeService().lyrics(for: track)

        XCTAssertEqual(lyrics?.precision, .line)
        XCTAssertEqual(lyrics?.lines.first?.text, "Exact live lyrics")
    }

    private var testTrack: Track {
        Track(id: "video", title: "Test Song", artist: "Test Artist", artworkURL: "", duration: 10)
    }

    private func lineRecord(
        id: Int? = nil,
        title: String,
        artist: String,
        albumName: String? = nil,
        duration: Double = 10,
        lyrics: String = "[00:01.00] Matched lyrics"
    ) -> [String: Any] {
        var record: [String: Any] = [
            "trackName": title,
            "artistName": artist,
            "duration": duration,
            "instrumental": false,
            "syncedLyrics": lyrics
        ]
        if let id { record["id"] = id }
        if let albumName { record["albumName"] = albumName }
        return record
    }

    private static func queryValue(_ name: String, in request: URLRequest) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }

    private func makeService(maximumAttemptTimeout: TimeInterval = 15) -> LyricsService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return LyricsService(
            session: URLSession(configuration: configuration),
            maximumAttemptTimeout: maximumAttemptTimeout
        )
    }
}

final class TrackTests: XCTestCase {
    func testLegacyTrackJSONDecodesWithoutNewIdentityMetadata() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": "video",
            "title": "Song",
            "artist": "Artist",
            "artworkURL": "",
            "duration": 180
        ])

        let track = try JSONDecoder().decode(Track.self, from: data)

        XCTAssertNil(track.artistIDs)
        XCTAssertNil(track.artistCredits)
        XCTAssertNil(track.albumID)
        XCTAssertNil(track.albumName)
    }

    func testTrackJSONPreservesArtistAndAlbumIdentityMetadata() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": "video",
            "title": "Song",
            "artist": "First Artist, Middle Artist, Third Artist",
            "artworkURL": "",
            "duration": 180,
            "artistIDs": ["UC-first", "UC-third"],
            "artistCredits": [
                [
                    "id": "UC-first",
                    "name": "First Artist",
                    "artworkURL": "https://example.com/first.jpg"
                ],
                [
                    "name": "Middle Artist"
                ],
                [
                    "id": "UC-third",
                    "name": "Third Artist"
                ]
            ],
            "albumID": "MPR-album",
            "albumName": "Album"
        ])

        let track = try JSONDecoder().decode(Track.self, from: data)

        XCTAssertEqual(track.artistIDs, ["UC-first", "UC-third"])
        XCTAssertEqual(track.artistCredits, [
            TrackArtistCredit(
                id: "UC-first",
                name: "First Artist",
                artworkURL: "https://example.com/first.jpg"
            ),
            TrackArtistCredit(id: nil, name: "Middle Artist", artworkURL: nil),
            TrackArtistCredit(id: "UC-third", name: "Third Artist", artworkURL: nil)
        ])
        XCTAssertEqual(track.albumID, "MPR-album")
        XCTAssertEqual(track.albumName, "Album")
    }

    func testLargeArtworkRequestsAFullSizeYouTubeMusicImage() {
        let track = Track(
            id: "video",
            title: "Song",
            artist: "Artist",
            artworkURL: "https://lh3.googleusercontent.com/example=w120-h120-l90-rj",
            duration: 180
        )

        XCTAssertEqual(
            track.largeArtwork?.absoluteString,
            "https://lh3.googleusercontent.com/example=w1200-h1200-l90-rj"
        )
    }

    func testAdvertisedTrackDurationWinsOverLongerMediaDuration() {
        let track = Track(
            id: "video",
            title: "Song",
            artist: "Artist",
            artworkURL: "",
            duration: 180
        )

        XCTAssertEqual(track.playbackDuration(mediaDuration: 360), 180)
    }

    func testMediaDurationIsUsedWhenSearchHasNoDuration() {
        let track = Track(
            id: "video",
            title: "Song",
            artist: "Artist",
            artworkURL: "",
            duration: 0
        )

        XCTAssertEqual(track.playbackDuration(mediaDuration: 215), 215)
    }

    func testResolvedPlaybackDurationWinsOverCatalogAndAssetDurations() {
        let track = Track(
            id: "video",
            title: "Song",
            artist: "Artist",
            artworkURL: "",
            duration: 360
        )

        XCTAssertEqual(
            track.playbackDuration(resolvedDuration: 180, mediaDuration: 360),
            180
        )
    }
}

final class AutomixRecommendationMixerTests: XCTestCase {
    func testRepresentativeSeedsCoverTheWholePlaylist() {
        let tracks = (0..<30).map { track("track-\($0)") }

        let seeds = AutomixRecommendationMixer.representativeSeeds(
            from: tracks,
            maximumCount: 5
        )

        XCTAssertEqual(
            seeds.map(\.id),
            ["track-0", "track-7", "track-15", "track-22", "track-29"]
        )
    }

    func testCrossSeedAgreementOutranksOnePopularButNarrowRecommendation() {
        let profile = [
            track("seed-one", artistID: "artist-one"),
            track("seed-two", artistID: "artist-two")
        ]
        let consensus = track("consensus", artistID: "related")
        let popularOutlier = Track(
            id: "popular-outlier",
            title: "popular-outlier",
            artist: "Outlier",
            artworkURL: "",
            duration: 180,
            artistIDs: ["unrelated"],
            viewCount: 5_000_000_000
        )
        let batches = [
            AutomixRecommendationBatch(
                seedID: "seed-one",
                tracks: [popularOutlier, consensus]
            ),
            AutomixRecommendationBatch(
                seedID: "seed-two",
                tracks: [consensus]
            )
        ]

        let ranked = AutomixRecommendationMixer.rankedTracks(
            profileTracks: profile,
            batches: batches,
            excludingIDs: Set(profile.map(\.id))
        )

        XCTAssertEqual(ranked.map(\.id), ["consensus", "popular-outlier"])
    }

    func testPlaylistArtistAffinityBreaksEqualCoverageTies() {
        let profile = [
            track("seed-one", artistID: "playlist-artist"),
            track("seed-two", artistID: "playlist-artist")
        ]
        let unrelated = track("unrelated", artistID: "other-artist")
        let related = track("related", artistID: "playlist-artist")
        let batches = [
            AutomixRecommendationBatch(
                seedID: "seed-one",
                tracks: [unrelated, related]
            )
        ]

        let ranked = AutomixRecommendationMixer.rankedTracks(
            profileTracks: profile,
            batches: batches,
            excludingIDs: []
        )

        XCTAssertEqual(ranked.first?.id, "related")
    }

    private func track(_ id: String, artistID: String = "artist") -> Track {
        Track(
            id: id,
            title: id,
            artist: artistID,
            artworkURL: "",
            duration: 180,
            artistIDs: [artistID]
        )
    }
}

final class PlaybackQueueTests: XCTestCase {
    func testSelectionWithoutACollectionCreatesASingleTrackQueue() {
        let selected = track("selected")
        var queue = PlaybackQueue()

        queue.select(selected, from: nil)

        XCTAssertEqual(queue.tracks.map(\.id), ["selected"])
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertNil(queue.takeNext(after: selected))
    }

    func testPlaylistAdvancesInOrderAndThenReachesItsBoundary() {
        let tracks = [track("one"), track("two"), track("three")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        XCTAssertEqual(queue.takeNext(after: tracks[1])?.id, "three")
        XCTAssertNil(queue.takeNext(after: tracks[2]))
    }

    func testPreviousDoesNotWrapFromTheFirstSongIntoTheAutomixTail() {
        let tracks = [track("one"), track("two"), track("automix")]
        var queue = PlaybackQueue()
        queue.select(tracks[0], from: tracks)

        XCTAssertNil(queue.takePrevious(before: tracks[0]))
        XCTAssertEqual(queue.currentIndex, 0)
    }

    func testAutomixAppendsOnlyNovelTracksInRecommendationOrder() {
        let one = track("one")
        let two = track("two")
        let three = track("three")
        let four = track("four")
        var queue = PlaybackQueue()
        queue.select(two, from: [one, two])

        let next = queue.appendRecommendations(
            [two, one, three, three, four],
            after: two
        )

        XCTAssertEqual(next?.id, "three")
        XCTAssertEqual(queue.tracks.map(\.id), ["one", "two", "three", "four"])
        XCTAssertEqual(queue.currentIndex, 2)
        XCTAssertEqual(queue.takeNext(after: three)?.id, "four")
    }

    func testCurrentAndUpcomingTracksExposeOnlyThePlayableTail() {
        let tracks = [track("one"), track("two"), track("three")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        XCTAssertEqual(queue.currentAndUpcomingTracks.map(\.id), ["two", "three"])
        XCTAssertEqual(queue.upcomingTrackCount, 1)
        XCTAssertEqual(queue.lastTrack?.id, "three")
        XCTAssertTrue(queue.contains(tracks[0]))
        XCTAssertFalse(queue.contains(track("missing")))
    }

    func testDisplayWindowKeepsTenTracksBeforeTheCurrentSong() {
        let tracks = (0..<15).map { track("track-\($0)") }
        var queue = PlaybackQueue()
        queue.select(tracks[12], from: tracks)

        let window = queue.displayWindow(lookbackLimit: 10)

        XCTAssertEqual(window.startIndex, 2)
        XCTAssertEqual(window.currentOffset, 10)
        XCTAssertEqual(window.tracks.map(\.id), (2..<15).map { "track-\($0)" })
    }

    func testSelectingATrackFromTheDisplayWindowUpdatesTheQueuePosition() {
        let tracks = [track("one"), track("two"), track("three")]
        var queue = PlaybackQueue()
        queue.select(tracks[2], from: tracks)

        let selected = queue.selectTrack(at: 1)

        XCTAssertEqual(selected?.id, "two")
        XCTAssertEqual(queue.currentIndex, 1)
    }

    func testPrefetchedRecommendationsAppendWithALimitWithoutChangingCurrentTrack() {
        let one = track("one")
        let two = track("two")
        var queue = PlaybackQueue()
        queue.select(one, from: [one, two])

        let appended = queue.appendRecommendationsToTail(
            [two, track("three"), track("three"), track("four"), track("five")],
            limit: 2
        )

        XCTAssertEqual(appended.map(\.id), ["three", "four"])
        XCTAssertEqual(queue.tracks.map(\.id), ["one", "two", "three", "four"])
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.currentAndUpcomingTracks.map(\.id), ["one", "two", "three", "four"])
    }

    func testEnqueueInsertsBeforeTheFirstFutureAutomixTrack() {
        let tracks = [
            track("past"),
            track("current"),
            track("playlist-tail"),
            track("automix-one"),
            track("automix-two")
        ]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let inserted = queue.enqueue(
            track("added"),
            beforeTrackIDs: ["automix-one", "automix-two"]
        )

        XCTAssertTrue(inserted)
        XCTAssertEqual(
            queue.tracks.map(\.id),
            ["past", "current", "playlist-tail", "added", "automix-one", "automix-two"]
        )
    }

    func testEnqueueAppendsAtTheTailWhenThereIsNoAutomixTrack() {
        let tracks = [track("current"), track("playlist-tail")]
        var queue = PlaybackQueue()
        queue.select(tracks[0], from: tracks)

        let inserted = queue.enqueue(track("added"), beforeTrackIDs: ["unrelated"])

        XCTAssertTrue(inserted)
        XCTAssertEqual(queue.tracks.map(\.id), ["current", "playlist-tail", "added"])
    }

    func testEnqueueRejectsDuplicateIDsAnywhereInTheQueue() {
        let tracks = [track("past"), track("current"), track("automix")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let inserted = queue.enqueue(track("past"), beforeTrackIDs: ["automix"])

        XCTAssertFalse(inserted)
        XCTAssertEqual(queue.tracks.map(\.id), ["past", "current", "automix"])
    }

    func testEnqueuePreservesTheCurrentTrackAndIndex() {
        let tracks = [track("past"), track("current"), track("automix")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let inserted = queue.enqueue(track("added"), beforeTrackIDs: ["automix"])

        XCTAssertTrue(inserted)
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.currentAndUpcomingTracks.first?.id, "current")
    }

    func testShuffleUpcomingPreservesHistoryCurrentTrackAndAutomixTail() {
        let tracks = [
            track("past"),
            track("current"),
            track("one"),
            track("two"),
            track("three"),
            track("automix-one"),
            track("automix-two")
        ]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let shuffled = queue.shuffleUpcoming(
            excludingTrackIDs: ["automix-one", "automix-two"]
        )

        XCTAssertTrue(shuffled)
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.tracks.prefix(2).map(\.id), ["past", "current"])
        XCTAssertEqual(Set(queue.tracks[2..<5].map(\.id)), ["one", "two", "three"])
        XCTAssertNotEqual(queue.tracks[2..<5].map(\.id), ["one", "two", "three"])
        XCTAssertEqual(queue.tracks.suffix(2).map(\.id), ["automix-one", "automix-two"])
    }

    func testShuffleUpcomingRequiresAtLeastTwoNonAutomixTracks() {
        let tracks = [track("current"), track("only"), track("automix")]
        var queue = PlaybackQueue()
        queue.select(tracks[0], from: tracks)

        let shuffled = queue.shuffleUpcoming(excludingTrackIDs: ["automix"])

        XCTAssertFalse(shuffled)
        XCTAssertEqual(queue.tracks.map(\.id), ["current", "only", "automix"])
    }

    func testRemovingUpcomingTracksPreservesTheCurrentTrack() {
        let tracks = [track("one"), track("two"), track("three"), track("four")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let result = queue.removeCurrentAndUpcoming(at: IndexSet([1, 2]))

        XCTAssertEqual(result.removedTracks.map(\.id), ["three", "four"])
        XCTAssertFalse(result.removedCurrent)
        XCTAssertEqual(result.currentTrack?.id, "two")
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.currentAndUpcomingTracks.map(\.id), ["two"])
    }

    func testRemovingAHistoryTrackKeepsTheCurrentSongSelected() {
        let tracks = [track("one"), track("two"), track("three"), track("four")]
        var queue = PlaybackQueue()
        queue.select(tracks[2], from: tracks)

        let result = queue.removeTracks(at: IndexSet(integer: 0))

        XCTAssertEqual(result.removedTracks.map(\.id), ["one"])
        XCTAssertFalse(result.removedCurrent)
        XCTAssertEqual(result.currentTrack?.id, "three")
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.tracks.map(\.id), ["two", "three", "four"])
    }

    func testRemovingCurrentTrackSelectsTheNextRemainingTrack() {
        let tracks = [track("one"), track("two"), track("three"), track("four")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let result = queue.removeCurrentAndUpcoming(at: IndexSet([0, 1]))

        XCTAssertEqual(result.removedTracks.map(\.id), ["two", "three"])
        XCTAssertTrue(result.removedCurrent)
        XCTAssertEqual(result.currentTrack?.id, "four")
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.currentAndUpcomingTracks.map(\.id), ["four"])
    }

    func testRemovingCurrentTrackAtTheEndLeavesNoCurrentTrack() {
        let tracks = [track("one"), track("two")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        let result = queue.removeCurrentAndUpcoming(at: IndexSet(integer: 0))

        XCTAssertTrue(result.removedCurrent)
        XCTAssertNil(result.currentTrack)
        XCTAssertNil(queue.currentIndex)
        XCTAssertTrue(queue.currentAndUpcomingTracks.isEmpty)
    }

    func testReorderingUpcomingTracksUsesVisibleOffsetsAndPreservesCurrentIdentity() {
        let tracks = [track("one"), track("two"), track("three"), track("four")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        queue.moveCurrentAndUpcoming(from: IndexSet(integer: 2), to: 1)

        XCTAssertEqual(queue.tracks.map(\.id), ["one", "two", "four", "three"])
        XCTAssertEqual(queue.currentIndex, 1)
        XCTAssertEqual(queue.currentAndUpcomingTracks.map(\.id), ["two", "four", "three"])
    }

    func testReorderingCurrentTrackUpdatesItsIndexWithoutChangingItsIdentity() {
        let tracks = [track("one"), track("two"), track("three"), track("four")]
        var queue = PlaybackQueue()
        queue.select(tracks[1], from: tracks)

        queue.moveCurrentAndUpcoming(from: IndexSet(integer: 0), to: 3)

        XCTAssertEqual(queue.tracks.map(\.id), ["one", "three", "four", "two"])
        XCTAssertEqual(queue.currentIndex, 3)
        XCTAssertEqual(queue.currentAndUpcomingTracks.map(\.id), ["two"])
    }

    private func track(_ id: String) -> Track {
        Track(id: id, title: id, artist: "Artist", artworkURL: "", duration: 180)
    }
}

private final class URLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (status: Int, data: Data))?
    static var delay: ((URLRequest) -> TimeInterval)?

    private let stateLock = NSLock()
    private var stopped = false
    private var workItem: DispatchWorkItem?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let delay = max(Self.delay?(request) ?? 0, 0)
        guard delay > 0 else {
            completeLoading()
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            self?.completeLoading()
        }
        stateLock.lock()
        guard !stopped else {
            stateLock.unlock()
            return
        }
        self.workItem = workItem
        stateLock.unlock()
        DispatchQueue.global().asyncAfter(
            deadline: .now() + delay,
            execute: workItem
        )
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        let workItem = workItem
        self.workItem = nil
        stateLock.unlock()
        workItem?.cancel()
    }

    private func completeLoading() {
        guard !isStopped else { return }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let result = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: result.status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }
}
