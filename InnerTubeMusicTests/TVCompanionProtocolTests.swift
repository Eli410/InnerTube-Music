import XCTest
@testable import InnerTubeMusic

final class TVCompanionProtocolTests: XCTestCase {
    func testFrameDecoderHandlesSplitAndCoalescedMessages() throws {
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let firstFrame = try TVCompanionFrameDecoder.frame(first)
        let secondFrame = try TVCompanionFrameDecoder.frame(second)
        var decoder = TVCompanionFrameDecoder()

        XCTAssertTrue(try decoder.append(firstFrame.prefix(3)).isEmpty)

        var remainder = Data(firstFrame.dropFirst(3))
        remainder.append(secondFrame)
        XCTAssertEqual(try decoder.append(remainder), [first, second])
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testFrameDecoderRejectsOversizedLengthBeforeAllocatingPayload() {
        var decoder = TVCompanionFrameDecoder()
        let oversizedHeader = Data([0x00, 0x80, 0x00, 0x01])

        XCTAssertThrowsError(try decoder.append(oversizedHeader)) { error in
            XCTAssertEqual(
                error as? TVCompanionFrameError,
                .frameTooLarge(TVCompanionProtocol.maximumFrameLength + 1)
            )
        }
    }

    func testStateMessageRoundTripsThroughJSON() throws {
        let track = TVCompanionTrack(
            id: "song-1",
            title: "A Song",
            artist: "An Artist",
            album: "An Album",
            artworkURL: "https://example.com/cover.jpg",
            duration: 215
        )
        let playback = TVCompanionPlayback(
            trackID: track.id,
            status: .playing,
            elapsed: 42.5,
            duration: track.duration,
            outputLatency: 0.08
        )
        let state = TVCompanionState(
            track: track,
            playback: playback,
            queue: [
                TVCompanionQueueItem(
                    track: track,
                    isCurrent: true,
                    isAutomix: false,
                    canReorder: false
                )
            ],
            canShuffleQueue: false,
            errorMessage: nil
        )
        let message = TVCompanionMessage.state(state, sequence: 12)

        let data = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(TVCompanionMessage.self, from: data)

        XCTAssertEqual(decoded, message)
        XCTAssertEqual(decoded.state?.track?.artwork, URL(string: "https://example.com/cover.jpg"))
    }

    func testTrackWithoutArtworkDecodesFromAnOlderPeer() throws {
        let data = Data(
            #"{"id":"song-1","title":"A Song","artist":"An Artist","album":null,"duration":215}"#.utf8
        )

        let track = try JSONDecoder().decode(TVCompanionTrack.self, from: data)

        XCTAssertNil(track.artworkURL)
        XCTAssertNil(track.artwork)
    }

    func testLyricsSelectActiveLineAndWord() {
        let line = TVCompanionLyricLine(
            index: 0,
            text: "Hello world",
            startTime: 2,
            endTime: 5,
            words: [
                TVCompanionLyricWord(text: "Hello", startTime: 2, endTime: 3.5),
                TVCompanionLyricWord(text: "world", startTime: 3.5, endTime: 5)
            ]
        )
        let lyrics = TVCompanionLyrics(
            lines: [
                line,
                TVCompanionLyricLine(
                    index: 1,
                    text: "Next line",
                    startTime: 7,
                    endTime: 9,
                    words: []
                )
            ],
            precision: "word",
            source: "test",
            language: "en"
        )

        XCTAssertNil(lyrics.activeLineIndex(at: 1.9))
        XCTAssertEqual(lyrics.activeLineIndex(at: 4), 0)
        XCTAssertEqual(line.activeWordIndex(at: 4), 1)
        XCTAssertNil(lyrics.activeLineIndex(at: 6))
        XCTAssertEqual(lyrics.activeLineIndex(at: 7), 1)
        XCTAssertNil(lyrics.activeLineIndex(at: 10))
    }
}
