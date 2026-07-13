import XCTest
@testable import MB_Music_Player

final class LyricsParserTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.handler = nil
        super.tearDown()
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
        URLProtocolStub.handler = { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/search") == true)
            return (200, try JSONSerialization.data(withJSONObject: [lineRecord, wordRecord]))
        }

        let lyrics = try await makeService().lyrics(for: testTrack)
        XCTAssertEqual(lyrics?.precision, .word)
        XCTAssertEqual(lyrics?.lines[0].words.count, 2)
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

    private var testTrack: Track {
        Track(id: "video", title: "Test Song", artist: "Test Artist", artworkURL: "", duration: 10)
    }

    private func makeService() -> LyricsService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return LyricsService(session: URLSession(configuration: configuration))
    }
}

private final class URLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (status: Int, data: Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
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

    override func stopLoading() {}
}
