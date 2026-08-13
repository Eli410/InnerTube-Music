import XCTest
@testable import InnerTubeMusic

final class DiscordActivityPayloadTests: XCTestCase {
    func testApplicationDeclaresMatchingDiscordIDAndCallbackScheme() throws {
        let info = try XCTUnwrap(Bundle(for: AppDelegate.self).infoDictionary)
        XCTAssertEqual(
            info["DiscordApplicationID"] as? String,
            "1530786376583479448"
        )

        let URLTypes = try XCTUnwrap(
            info["CFBundleURLTypes"] as? [[String: Any]]
        )
        let schemes = URLTypes.flatMap {
            $0["CFBundleURLSchemes"] as? [String] ?? []
        }
        XCTAssertTrue(
            schemes.contains("discord-1530786376583479448")
        )
        XCTAssertTrue(schemes.contains("innertubemusic"))
        XCTAssertTrue(
            (info["LSApplicationQueriesSchemes"] as? [String] ?? [])
                .contains("discord")
        )
    }

    func testSongArtistArtworkAndLinkAreMappedToSupportedFields() {
        let track = makeTrack(
            id: "video id",
            title: "Example Song",
            artist: "First Artist & Second Artist",
            artworkURL: "https://i.ytimg.com/vi/example/mqdefault.jpg"
        )

        let payload = DiscordActivityPayload.make(
            track: track,
            lyrics: nil,
            elapsed: 12,
            duration: 180,
            isPlaying: true
        )

        XCTAssertEqual(payload.details, "Example Song")
        XCTAssertEqual(payload.state, "First Artist & Second Artist")
        XCTAssertEqual(
            payload.artworkURL,
            "https://i.ytimg.com/vi/example/hqdefault.jpg"
        )
        XCTAssertEqual(
            payload.trackURL,
            "https://music.youtube.com/watch?v=video%20id"
        )
        XCTAssertEqual(payload.elapsed, 12)
        XCTAssertEqual(payload.duration, 180)
        XCTAssertTrue(payload.isPlaying)
    }

    func testOnlyTheCurrentlyActiveLyricLineIsPublished() {
        let track = makeTrack()
        let lyrics = SyncedLyrics(
            lines: [
                SyncedLyricLine(
                    text: "The active lyric",
                    startTime: 1,
                    endTime: 4,
                    words: []
                ),
                SyncedLyricLine(
                    text: "The next lyric",
                    startTime: 6,
                    endTime: 9,
                    words: []
                )
            ],
            precision: .line,
            source: "Tests",
            language: "en"
        )

        let active = DiscordActivityPayload.make(
            track: track,
            lyrics: lyrics,
            elapsed: 2,
            duration: 180,
            isPlaying: true
        )
        let gap = DiscordActivityPayload.make(
            track: track,
            lyrics: lyrics,
            elapsed: 5,
            duration: 180,
            isPlaying: true
        )

        XCTAssertEqual(active.state, "Example Artist • The active lyric")
        XCTAssertEqual(active.lyricLineIndex, 0)
        XCTAssertEqual(gap.state, "Example Artist")
        XCTAssertNil(gap.lyricLineIndex)
        XCTAssertFalse(gap.state.contains("The next lyric"))
    }

    func testDiscordFieldsAreWhitespaceNormalizedAndCharacterSafelyLimited() {
        let track = makeTrack(
            title: String(repeating: "🎵", count: 160),
            artist: String(repeating: "Artist ", count: 30)
        )
        let lyrics = SyncedLyrics(
            lines: [
                SyncedLyricLine(
                    text: String(repeating: "lyric ", count: 40),
                    startTime: 0,
                    endTime: 200,
                    words: []
                )
            ],
            precision: .line,
            source: "Tests",
            language: nil
        )

        let payload = DiscordActivityPayload.make(
            track: track,
            lyrics: lyrics,
            elapsed: 10,
            duration: 180,
            isPlaying: true
        )

        XCTAssertEqual(payload.details.count, 128)
        XCTAssertTrue(payload.details.hasSuffix("…"))
        XCTAssertLessThanOrEqual(payload.state.count, 128)
        XCTAssertTrue(payload.state.contains(" • "))
        XCTAssertFalse(payload.state.contains("\n"))
        XCTAssertGreaterThanOrEqual(payload.artworkText.count, 2)
        XCTAssertLessThanOrEqual(payload.artworkText.count, 128)
    }

    func testInsecureArtworkURLIsNotPublished() {
        let track = makeTrack(
            artworkURL: "http://example.com/cover.jpg"
        )

        let payload = DiscordActivityPayload.make(
            track: track,
            lyrics: nil,
            elapsed: .nan,
            duration: .infinity,
            isPlaying: false
        )

        XCTAssertNil(payload.artworkURL)
        XCTAssertEqual(payload.elapsed, 0)
        XCTAssertEqual(payload.duration, track.duration)
    }

    private func makeTrack(
        id: String = "video-id",
        title: String = "Example Song",
        artist: String = "Example Artist",
        artworkURL: String = "https://example.com/cover.jpg"
    ) -> Track {
        Track(
            id: id,
            title: title,
            artist: artist,
            artworkURL: artworkURL,
            duration: 180
        )
    }
}
