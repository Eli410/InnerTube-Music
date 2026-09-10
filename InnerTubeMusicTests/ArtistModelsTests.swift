import XCTest
@testable import InnerTubeMusic

final class ArtistModelsTests: XCTestCase {
    func testAudioStreamQualityLabelUsesBitrateWhenPresent() {
        let stream = AudioStream(
            url: "https://example.com/audio.m4a",
            mimeType: "audio/mp4",
            bitrate: 129_843,
            delivery: .progressive,
            client: "IOS",
            userAgent: "Tests",
            duration: 180,
            loudnessDb: nil
        )

        XCTAssertEqual(stream.audioQualityLabel, "130 kbps")
    }

    func testAudioStreamQualityLabelIsAbsentWithoutBitrate() {
        let stream = AudioStream(
            url: "https://example.com/audio.m3u8",
            mimeType: "application/vnd.apple.mpegurl",
            bitrate: 0,
            delivery: .hls,
            client: "IOS",
            userAgent: "Tests",
            duration: 180,
            loudnessDb: nil
        )

        XCTAssertNil(stream.audioQualityLabel)
    }

    func testAudioStreamDecodesOptionalLoudnessMetadata() throws {
        let withLoudness = Data(#"""
        {
          "url": "https://example.com/audio.m4a",
          "mimeType": "audio/mp4",
          "bitrate": 128000,
          "delivery": "progressive",
          "client": "IOS",
          "userAgent": "Tests",
          "duration": 180,
          "loudnessDb": 5.75
        }
        """#.utf8)
        let withoutLoudness = Data(#"""
        {
          "url": "https://example.com/audio.m3u8",
          "mimeType": "application/vnd.apple.mpegurl",
          "bitrate": 0,
          "delivery": "hls",
          "client": "IOS",
          "userAgent": "Tests",
          "duration": 180
        }
        """#.utf8)

        let decodedWithLoudness = try JSONDecoder().decode(
            AudioStream.self,
            from: withLoudness
        )
        let decodedWithoutLoudness = try JSONDecoder().decode(
            AudioStream.self,
            from: withoutLoudness
        )

        XCTAssertEqual(decodedWithLoudness.loudnessDb, 5.75)
        XCTAssertNil(decodedWithoutLoudness.loudnessDb)
    }

    func testStreamDiagnosticsDecodePerPlayerTimingAndCandidates() throws {
        let data = Data(#"""
        {
          "generation": 4,
          "clientPreparationMilliseconds": 40,
          "firstCandidateReadyMilliseconds": 720,
          "allPlayerRequestsSettledMilliseconds": 900,
          "completedMilliseconds": 940,
          "po": [],
          "players": [{
            "requestIndex": 0,
            "client": "YTMUSIC",
            "status": "succeeded",
            "startOffsetMilliseconds": 100,
            "poTokenMilliseconds": 120,
            "infoStartOffsetMilliseconds": 220,
            "infoDurationMilliseconds": 500,
            "completionOffsetMilliseconds": 720,
            "durationMilliseconds": 825
          }],
          "attempts": [{
            "client": "YTMUSIC",
            "delivery": "hls",
            "status": "candidate",
            "candidateIndex": 0,
            "tokenBinding": "VIDEO",
            "readyOffsetMilliseconds": 725
          }]
        }
        """#.utf8)

        let diagnostics = try JSONDecoder().decode(StreamDiagnostics.self, from: data)

        XCTAssertEqual(diagnostics.players?.first?.client, "YTMUSIC")
        XCTAssertEqual(diagnostics.players?.first?.durationMilliseconds, 825)
        XCTAssertEqual(diagnostics.players?.first?.poTokenMilliseconds, 120)
        XCTAssertEqual(diagnostics.players?.first?.completionOffsetMilliseconds, 720)
        XCTAssertEqual(diagnostics.attempts.first?.candidateIndex, 0)
        XCTAssertEqual(diagnostics.attempts.first?.readyOffsetMilliseconds, 725)
        XCTAssertEqual(diagnostics.completedMilliseconds, 940)
        XCTAssertTrue(diagnostics.logMessages.contains {
            $0.contains("player=YTMUSIC") && $0.contains("durationMs=825.0")
        })
    }

    func testMixedSearchResponseDecodesArtistAudienceAndTracks() throws {
        let data = Data(#"""
        {
          "tracks": [{
            "id": "song-id",
            "title": "Song",
            "artist": "Example Artist",
            "artworkURL": "https://example.com/song.jpg",
            "duration": 203
          }],
          "artists": [{
            "id": "UC-artist",
            "name": "Example Artist",
            "artworkURL": "https://example.com/w120-h120/avatar.jpg",
            "subtitle": "12M monthly audience"
          }],
          "playlists": [{
            "id": "VLPL-playlist",
            "title": "Example Playlist",
            "artworkURL": "https://example.com/w120-h120/playlist.jpg",
            "subtitle": "Example Curator • 25 songs"
          }]
        }
        """#.utf8)

        let response = try JSONDecoder().decode(MusicSearchResults.self, from: data)

        XCTAssertEqual(response.tracks.map(\.id), ["song-id"])
        XCTAssertEqual(response.artists.map(\.id), ["UC-artist"])
        XCTAssertEqual(response.playlists.map(\.id), ["VLPL-playlist"])
        XCTAssertEqual(response.artists[0].subtitle, "12M monthly audience")
        XCTAssertEqual(
            response.artists[0].largeArtwork?.absoluteString,
            "https://example.com/w720-h720/avatar.jpg"
        )
        XCTAssertEqual(response.playlists[0].subtitle, "Example Curator • 25 songs")
        XCTAssertEqual(
            response.playlists[0].largeArtwork?.absoluteString,
            "https://example.com/w720-h720/playlist.jpg"
        )
    }

    func testPlaylistDetailDecodesMetadataAndTracks() throws {
        let data = Data(#"""
        {
          "id": "VLPL-playlist",
          "title": "Example Playlist",
          "artworkURL": "https://example.com/w120-h120/playlist.jpg",
          "subtitle": "Example Curator • 2 songs",
          "description": "A useful playlist description.",
          "tracks": [{
            "id": "playlist-song",
            "title": "Playlist Song",
            "artist": "Example Artist",
            "artworkURL": "https://example.com/song.jpg",
            "duration": 203
          }]
        }
        """#.utf8)

        let playlist = try JSONDecoder().decode(PlaylistDetail.self, from: data)

        XCTAssertEqual(playlist.id, "VLPL-playlist")
        XCTAssertEqual(playlist.title, "Example Playlist")
        XCTAssertEqual(playlist.subtitle, "Example Curator • 2 songs")
        XCTAssertEqual(playlist.description, "A useful playlist description.")
        XCTAssertEqual(playlist.tracks.map(\.id), ["playlist-song"])
        XCTAssertEqual(
            playlist.largeArtwork?.absoluteString,
            "https://example.com/w720-h720/playlist.jpg"
        )
    }

    func testArtistDetailPreservesAudienceWideCoverAndReleaseGroups() throws {
        let data = Data(#"""
        {
          "id": "UC-artist",
          "name": "Example Artist",
          "artworkURL": "https://example.com/w2880-h1200/banner.jpg",
          "subtitle": "12M monthly audience",
          "description": "An API-provided biography.",
          "popularSongs": [],
          "releaseGroups": [{
            "title": "Albums",
            "releases": [{
              "id": "MPR-album",
              "title": "Example Album",
              "artworkURL": "https://example.com/album.jpg",
              "subtitle": "Album • 2024",
              "year": "2024"
            }]
          }],
          "relatedArtists": []
        }
        """#.utf8)

        let detail = try JSONDecoder().decode(ArtistDetail.self, from: data)

        XCTAssertEqual(detail.largeArtwork?.absoluteString, "https://example.com/w2880-h1200/banner.jpg")
        XCTAssertEqual(detail.subtitle, "12M monthly audience")
        XCTAssertEqual(detail.allSongs, detail.popularSongs)
        XCTAssertEqual(detail.releaseGroups.map(\.title), ["Albums"])
        XCTAssertEqual(detail.releaseGroups[0].releases[0].year, "2024")
    }

    func testEmptyArtistResponseProducesEmptyStates() throws {
        let data = Data(#"""
        {
          "id": "UC-empty",
          "name": "Empty Artist",
          "artworkURL": "",
          "subtitle": "",
          "description": "",
          "popularSongs": [],
          "releaseGroups": [],
          "relatedArtists": []
        }
        """#.utf8)

        let detail = try JSONDecoder().decode(ArtistDetail.self, from: data)

        XCTAssertNil(detail.artwork)
        XCTAssertTrue(detail.popularSongs.isEmpty)
        XCTAssertTrue(detail.allSongs.isEmpty)
        XCTAssertTrue(detail.releaseGroups.isEmpty)
        XCTAssertTrue(detail.relatedArtists.isEmpty)
    }

    func testAlbumDetailDecodesArtistAndTracks() throws {
        let data = Data(#"""
        {
          "id": "MPR-album",
          "title": "Example Album",
          "artworkURL": "https://example.com/w120-h120/album.jpg",
          "subtitle": "Album • Example Artist • 2024 • 1 song",
          "year": "2024",
          "description": "Album notes.",
          "artist": {
            "id": "UC-artist",
            "name": "Example Artist",
            "artworkURL": "",
            "subtitle": ""
          },
          "tracks": [{
            "id": "album-song",
            "title": "Album Song",
            "artist": "Example Artist",
            "artworkURL": "https://example.com/song.jpg",
            "duration": 203,
            "albumID": "MPR-album",
            "albumName": "Example Album"
          }]
        }
        """#.utf8)

        let album = try JSONDecoder().decode(AlbumDetail.self, from: data)

        XCTAssertEqual(album.artist?.id, "UC-artist")
        XCTAssertEqual(album.tracks.map(\.id), ["album-song"])
        XCTAssertEqual(album.tracks[0].albumID, "MPR-album")
        XCTAssertEqual(
            album.largeArtwork?.absoluteString,
            "https://example.com/w720-h720/album.jpg"
        )
    }

    func testLegacyTrackWithoutPairedArtistCreditsStillDecodes() throws {
        let data = Data(#"""
        {
          "id": "legacy-song",
          "title": "Legacy Song",
          "artist": "First Artist, & Second Artist",
          "artworkURL": "",
          "duration": 180,
          "artistIDs": ["UC-first", "UC-second"]
        }
        """#.utf8)

        let track = try JSONDecoder().decode(Track.self, from: data)

        XCTAssertNil(track.artistCredits)
        XCTAssertEqual(track.artistIDs, ["UC-first", "UC-second"])
    }

    func testTrackDecodesOrderedPairedArtistCredits() throws {
        let data = Data(#"""
        {
          "id": "on-my-way",
          "title": "On My Way",
          "artist": "Sabrina Carpenter, Farruko, Alan Walker",
          "artworkURL": "",
          "duration": 193,
          "artistCredits": [
            { "id": "UC-sabrina", "name": "Sabrina Carpenter", "artworkURL": null },
            { "id": "UC-farruko", "name": "Farruko", "artworkURL": null },
            { "id": "UC-alan", "name": "Alan Walker", "artworkURL": "https://example.com/alan.jpg" }
          ]
        }
        """#.utf8)

        let track = try JSONDecoder().decode(Track.self, from: data)

        XCTAssertEqual(track.artistCredits?.map(\.name), [
            "Sabrina Carpenter", "Farruko", "Alan Walker"
        ])
        XCTAssertEqual(track.artistCredits?.map(\.id), [
            "UC-sabrina", "UC-farruko", "UC-alan"
        ])
        XCTAssertEqual(
            track.artistCredits?.last?.artwork?.absoluteString,
            "https://example.com/alan.jpg"
        )
    }

    func testMaximizedPlayerCleansLeadingCollaborationConnector() {
        XCTAssertEqual(
            PlayerView.creditedArtistNames(
                from: "Sabrina Carpenter, Farruko, & Alan Walker",
                expectedCount: 3
            ),
            ["Sabrina Carpenter", "Farruko", "Alan Walker"]
        )
        XCTAssertEqual(PlayerView.cleanedArtistName("& Alan Walker"), "Alan Walker")
    }

    func testSingleArtistCreditPreservesInternalCommaAndAmpersand() {
        XCTAssertEqual(
            PlayerView.creditedArtistNames(
                from: "Earth, Wind & Fire",
                expectedCount: 1
            ),
            ["Earth, Wind & Fire"]
        )
    }

    func testLocalizedCollaborationNamesSplitWithoutSpacesAfterFeaturing() {
        XCTAssertEqual(
            PlayerView.creditedArtistNames(
                from: "光良 (feat.劉若英 & 五月天)",
                expectedCount: 3
            ),
            ["光良", "劉若英", "五月天"]
        )
    }

    func testExactDuplicateArtistMatchPrefersTheLargerAudience() {
        let smallChannel = ArtistSummary(
            id: "UC-small",
            name: "Alan Walker",
            artworkURL: "",
            subtitle: "800 subscribers"
        )
        let officialChannel = ArtistSummary(
            id: "UC-official",
            name: "Alan Walker",
            artworkURL: "",
            subtitle: "46.2M subscribers"
        )

        XCTAssertEqual(
            PlayerView.bestExactArtistMatch(
                in: [smallChannel, officialChannel],
                named: "Alan Walker"
            )?.id,
            "UC-official"
        )
    }

    func testAmbiguousExactArtistMatchFailsClosed() {
        let first = ArtistSummary(
            id: "UC-first",
            name: "Same Name",
            artworkURL: "",
            subtitle: ""
        )
        let second = ArtistSummary(
            id: "UC-second",
            name: "Same Name",
            artworkURL: "",
            subtitle: ""
        )

        XCTAssertNil(
            PlayerView.bestExactArtistMatch(
                in: [first, second],
                named: "Same Name"
            )
        )
    }
}
