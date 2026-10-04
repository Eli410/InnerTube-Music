import XCTest
@testable import InnerTubeMusic

final class ShazamImportTests: XCTestCase {
    func testAcceptsCurrentLegacyAndLocalizedSongLinks() throws {
        for link in [
            "https://www.shazam.com/song/1499378607/blinding-lights",
            "https://www.shazam.com/track/504748369/blinding-lights?referrer=share",
            "https://www.shazam.com/en-us/song/1499378607/blinding-lights",
            "https://shz.am/t504748369"
        ] {
            let request = try ShazamRequest(input: link)
            XCTAssertEqual(request.url?.absoluteString, link)
        }
    }

    func testFindsLinkInsideLocalizedShareText() throws {
        let request = try ShazamRequest(input: "J’ai découvert ce titre avec Shazam : https://www.shazam.com/track/123/nightcall")
        XCTAssertEqual(request.url?.host, "www.shazam.com")
    }

    func testRejectsUnrelatedAndMisleadingLinks() {
        for link in [
            "https://shazam.com.example.org/song/123/song",
            "https://example.org/shazam.com/song/123/song",
            "https://shazam.com@evil.example/song/123/song",
            "https://www.shazam.com/artist/123/someone",
            "https://www.shazam.com/song/not-an-id",
            "file:///tmp/song.txt"
        ] {
            XCTAssertThrowsError(try ShazamRequest(input: link), link)
        }
    }

    func testAcceptsTitleAndArtistFromRecognizeMusic() throws {
        let request = try ShazamRequest(input: "  Nightcall \n", artist: " Kavinsky ")
        XCTAssertEqual(request.input, "Nightcall")
        XCTAssertEqual(request.artist, "Kavinsky")
        XCTAssertNil(request.url)
        XCTAssertThrowsError(try ShazamRequest(input: "  \n"))
        XCTAssertThrowsError(try ShazamRequest(input: String(repeating: "a", count: 2_049)))
    }

    func testReadsCurrentShazamPageTitle() throws {
        let song = try IdentifiedSong.fromShazamPageTitle("Blinding Lights - The Weeknd: Song Lyrics, Music Videos & Concerts")
        XCTAssertEqual(song, IdentifiedSong(title: "Blinding Lights", artist: "The Weeknd"))
        XCTAssertEqual(song.query, "Blinding Lights The Weeknd")
    }

    func testReadsLegacyTitlesAndKeepsVersionNames() throws {
        XCTAssertEqual(
            try IdentifiedSong.fromShazamPageTitle("Nightcall - Kavinsky - Shazam"),
            IdentifiedSong(title: "Nightcall", artist: "Kavinsky")
        )
        XCTAssertEqual(
            try IdentifiedSong.fromShazamPageTitle("Nightcall - Live - Kavinsky | Shazam"),
            IdentifiedSong(title: "Nightcall - Live", artist: "Kavinsky")
        )
        XCTAssertThrowsError(try IdentifiedSong.fromShazamPageTitle("Shazam"))
        XCTAssertThrowsError(try IdentifiedSong.fromShazamPageTitle("Just a title"))
    }

    func testAutoplayRequiresMatchingTitleAndArtist() {
        let song = IdentifiedSong(title: "Nightcall", artist: "Kavinsky")
        let cover = track("cover", title: "Nightcall", artist: "Another Artist")
        let remix = track("remix", title: "Nightcall (Remix)", artist: "Kavinsky")
        let original = track("original", title: "NIGHTCALL", artist: "Kavinsky")
        XCTAssertEqual(song.exactMatch(in: [cover, remix, original])?.id, "original")
        XCTAssertNil(song.exactMatch(in: [cover, remix]))
        XCTAssertNil(IdentifiedSong(title: "Nightcall", artist: nil).exactMatch(in: [original]))
    }

    func testInboxPreservesMultipleSharesUntilAcknowledged() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = ShazamInbox(directory: directory)
        XCTAssertNil(try inbox.next())
        let first = try ShazamRequest(input: "Nightcall", artist: "Kavinsky")
        let second = try ShazamRequest(input: "Midnight City", artist: "M83")
        try inbox.save(first)
        try inbox.save(second)
        let pending = try XCTUnwrap(inbox.next())
        XCTAssertEqual(try inbox.next(), pending, "Reading must not consume a share before the user sees it")
        try inbox.remove(pending.id)
        let remaining = try XCTUnwrap(inbox.next())
        XCTAssertNotEqual(pending.id, remaining.id)
        XCTAssertEqual(Set([pending, remaining].map(\.id)), Set([first, second].map(\.id)))
        try inbox.remove(remaining.id)
        XCTAssertNil(try inbox.next())
    }

    func testCorruptInboxEntryDoesNotBlockValidSong() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = ShazamInbox(directory: directory)
        let song = try ShazamRequest(input: "Nightcall")
        try inbox.save(song)
        try Data("broken".utf8).write(to: directory.appendingPathComponent("bad.json"))
        XCTAssertEqual(try inbox.next(), song)
    }

    private func track(_ id: String, title: String, artist: String) -> Track {
        Track(id: id, title: title, artist: artist, artworkURL: "", duration: 200)
    }
}
