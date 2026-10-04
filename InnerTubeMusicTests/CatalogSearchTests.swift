import XCTest
@testable import InnerTubeMusic

@MainActor
final class CatalogSearchTests: XCTestCase {
    func testCatalogDecodesAlbumArtistCorrectionsAndTopCard() throws {
        let data = Data(#"""
        {
          "category": "all",
          "albums": [{
            "id": "album", "title": "Debut", "artist": "Björk",
            "artworkURL": "", "subtitle": "Björk • 1993", "year": "1993"
          }],
          "topResult": { "category": "albums", "id": "album" },
          "correction": { "kind": "automatic", "query": "Björk", "originalQuery": "Bjorkk" }
        }
        """#.utf8)
        let page = try JSONDecoder().decode(CatalogSearchPage.self, from: data)
        XCTAssertEqual(page.albums.first?.artist, "Björk")
        XCTAssertEqual(page.albums.first?.year, "1993")
        XCTAssertNil(page.albums.first?.artwork)
        XCTAssertEqual(page.providerTopMatch?.category, .albums)
        XCTAssertEqual(page.correction?.kind, .automatic)
        XCTAssertEqual(page.correction?.query, "Björk")
        XCTAssertTrue(page.tracks.isEmpty)
        XCTAssertFalse(page.hasMore)
    }

    func testLegacyAlbumWithoutArtistStillDecodes() throws {
        let data = Data(#"{"id":"album","title":"Debut","artworkURL":"","subtitle":"Album • 1993","year":"1993"}"#.utf8)
        let release = try JSONDecoder().decode(ArtistRelease.self, from: data)
        XCTAssertNil(release.artist)
        XCTAssertEqual(release.subtitle, "Album • 1993")
    }

    func testArtistsPreserveProviderOrderAndDistinctSameNameIdentities() {
        let page = CatalogSearchPage(artists: [
            artist("first", "Taylor Swift"), artist("second", "Taylor Swift"),
            artist("third", "Taylor Dayne"), artist("first", "Changed duplicate")
        ])
        XCTAssertEqual(page.artists.map(\.id), ["first", "second", "third"])
        XCTAssertEqual(page.artists.first?.name, "Taylor Swift")
        XCTAssertNil(best("Taylor", in: page))
        XCTAssertNil(best("Taylor Swift", in: page))
    }

    func testUniqueArtistPromotesWithUnicodeCaseWhitespaceAndDiacriticFolding() {
        let target = artist("bjork", "Bjo\u{308}rk")
        let song = track("song", "An unrelated title")
        let page = CatalogSearchPage(tracks: [song], artists: [target])
        XCTAssertEqual(best("  BJÖRK\n", in: page, provider: .song(song)), .artist(target))
        let chinese = artist("artist-cn", "周杰倫")
        XCTAssertEqual(best("周杰倫", in: CatalogSearchPage(artists: [chinese])), .artist(chinese))
        XCTAssertNil(best("The Beatles", in: CatalogSearchPage(artists: [artist("beatles", "Beatles")])))
    }

    func testMonthlyAudienceParsesCountsWithoutUsingSubscribersOrViews() {
        let fixtures: [(String, Double?)] = [
            ("327M monthly audience", 327_000_000),
            ("Artist • 3.54M monthly audience", 3_540_000),
            (" 82.5K monthly listeners ", 82_500),
            ("1.2b MONTHLY AUDIENCE", 1_200_000_000),
            ("1,234,567 monthly audience", 1_234_567),
            ("23M\u{00a0}monthly audience", 23_000_000),
            ("0 monthly audience", 0),
            ("82K subscribers", nil),
            ("900M views", nil),
            ("Artist", nil),
            ("monthly audience unavailable", nil),
            ("-2M monthly audience", nil),
            ("12,34 monthly audience", nil)
        ]
        for (subtitle, expected) in fixtures {
            XCTAssertEqual(audienceArtist("fixture", subtitle).monthlyAudience, expected, subtitle)
        }
    }

    func testArtistAudienceRankingKeepsTiesAndMissingCountsInProviderOrder() {
        let artists = [
            audienceArtist("subscribers", "900M subscribers"),
            audienceArtist("tini", "23M monthly audience"),
            audienceArtist("coldplay", "327M monthly audience"),
            audienceArtist("tie", "23M monthly audience"),
            audienceArtist("unknown", "Artist"),
            audienceArtist("zero", "0 monthly audience"),
            audienceArtist("small", "82K monthly audience")
        ]
        XCTAssertEqual(CatalogSearchRanking.artistsByMonthlyAudience(artists).map(\.id),
            ["coldplay", "tini", "tie", "small", "zero", "subscribers", "unknown"])
    }

    func testArtistAudienceOrderAppliesToOverviewTypedResultsAndPagination() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("We pray", using: service)
        await drain()
        let tini = audienceArtist("tini", "23M monthly audience")
        let coldplay = audienceArtist("coldplay", "327M monthly audience")
        let subscribers = audienceArtist("subscribers", "82K subscribers")
        service.succeed(.all, page: CatalogSearchPage(artists: [tini, subscribers, coldplay]))
        await drain()
        XCTAssertEqual(store.results(for: .all).artists.map(\.id), ["coldplay", "tini"])
        XCTAssertEqual(store.results(for: .artists).artists.map(\.id), ["coldplay", "tini", "subscribers"])

        service.succeed(.artists, page: CatalogSearchPage(category: .artists,
            artists: [subscribers, tini], nextCursor: "more-artists"))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists.map(\.id), ["tini", "subscribers"])
        store.loadMore(.artists)
        await drain()
        service.succeed(.artists, cursor: "more-artists", page: CatalogSearchPage(category: .artists,
            artists: [tini, coldplay]))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists.map(\.id), ["coldplay", "tini", "subscribers"])
        XCTAssertEqual(store.results(for: .all).artists.map(\.id), ["coldplay", "tini"])
        XCTAssertFalse(store.results(for: .artists).hasMore)
    }

    func testProviderTopCardHandlesAliasesAndTitleCollisionsWithoutFilteringArtists() {
        let artist = artist("puff", "Diddy")
        let page = CatalogSearchPage(artists: [artist])
        XCTAssertEqual(best("Puff Daddy", in: page, provider: .artist(artist)), .artist(artist))
        XCTAssertNil(best("Puff Daddy", in: page))

        let sameArtist = self.artist("artist", "Home")
        let sameSong = track("song", "Home")
        let collision = CatalogSearchPage(tracks: [sameSong], artists: [sameArtist])
        XCTAssertEqual(best("Home", in: collision, provider: .song(sameSong)), .song(sameSong))
        XCTAssertEqual(best("Home", in: collision), .song(sameSong))
        XCTAssertEqual(collision.artists, [sameArtist])
    }

    func testOverviewHidesArtistsWithoutMonthlyCountsButArtistsTabRetainsThem() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Artist", using: service)
        await drain()
        let missing = audienceArtist("missing", "")
        let subscribers = audienceArtist("subscribers", "82K subscribers")
        let listeners = audienceArtist("listeners", "12M monthly listeners")
        let zero = audienceArtist("zero", "0 monthly audience")
        let page = CatalogSearchPage(artists: [missing, subscribers, listeners, zero])
        service.succeed(.all, page: page)
        await drain()
        XCTAssertEqual(store.results(for: .artists, overview: true).artists.map(\.id), ["listeners", "zero"])
        XCTAssertEqual(store.results(for: .all).artists.map(\.id), ["listeners", "zero"])
        XCTAssertEqual(store.results(for: .artists).artists.map(\.id), ["listeners", "zero", "missing", "subscribers"])
        service.succeed(.artists, page: page.filtered(to: .artists))
        await drain()
        store.selectedCategory = .artists
        XCTAssertEqual(store.results(for: .artists).artists.map(\.id), ["listeners", "zero", "missing", "subscribers"])
        XCTAssertEqual(store.results(for: .artists, overview: true).artists.map(\.id), ["listeners", "zero"])
    }

    func testArtistWithoutMonthlyCountCannotReappearAsOverviewBestMatch() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Unknown Artist", using: service)
        await drain()
        let hidden = ArtistSummary(id: "unknown", name: "Unknown Artist", artworkURL: "", subtitle: "82K subscribers")
        service.succeed(.all, page: CatalogSearchPage(artists: [hidden],
            topResult: CatalogSearchResultReference(category: .artists, id: hidden.id)))
        service.succeed(.artists, page: CatalogSearchPage(category: .artists, artists: [hidden]))
        service.finishAll()
        await drain()
        XCTAssertNil(store.bestMatch)
        XCTAssertTrue(store.results(for: .all).artists.isEmpty)
        XCTAssertEqual(store.results(for: .artists).artists, [hidden])
        XCTAssertFalse(store.isCompletelyEmpty, "Hidden overview artists remain valid results in the Artists tab.")
    }

    func testExactSongTitleWinsOverFeaturedArtistAlbumAndPlaylist() {
        let sparks = artist("sparks-band", "Sparks")
        let song = Track(id: "coldplay-sparks", title: "Sparks", artist: "Coldplay",
            artworkURL: "", duration: 227)
        let album = release("sparks-album", "Sparks")
        let playlist = PlaylistSummary(id: "sparks-playlist", title: "Sparks", artworkURL: "", subtitle: "")
        let page = CatalogSearchPage(tracks: [song], artists: [sparks], albums: [album], playlists: [playlist])
        for featured: CatalogSearchMatch in [.artist(sparks), .album(album), .playlist(playlist)] {
            XCTAssertEqual(best("  SPARKS\n", in: page, provider: featured), .song(song))
        }
        XCTAssertEqual(best("Sparks", in: page), .song(song))
        XCTAssertEqual(page.artists, [sparks])
    }

    func testSongPriorityUsesExactTitlesAndProviderSongOrder() {
        let sparks = artist("sparks-band", "Sparks")
        let partial = track("partial", "Sparks Fly")
        let first = Track(id: "coldplay", title: "Sparks", artist: "Coldplay",
            artworkURL: "", duration: 227)
        let second = Track(id: "other", title: "Sparks", artist: "Other Artist",
            artworkURL: "", duration: 200, viewCount: 1_000_000)
        let page = CatalogSearchPage(tracks: [partial, first, second], artists: [sparks])
        XCTAssertEqual(best("Sparks", in: page, provider: .artist(sparks)), .song(first))
        XCTAssertEqual(best("Sparks", in: page), .song(first))
        XCTAssertEqual(best("Sparks", in: page, provider: .song(second)), .song(second))
        XCTAssertEqual(best("Sparks", in: CatalogSearchPage(tracks: [partial], artists: [sparks]),
            provider: .artist(sparks)), .artist(sparks))
    }

    func testArtistSearchDoesNotPromoteUnrelatedSongs() {
        let coldplay = artist("coldplay", "Coldplay")
        let sparks = Track(id: "sparks", title: "Sparks", artist: "Coldplay", artworkURL: "", duration: 227)
        let page = CatalogSearchPage(tracks: [sparks], artists: [coldplay])
        XCTAssertEqual(best("Coldplay", in: page, provider: .artist(coldplay)), .artist(coldplay))
        XCTAssertEqual(best("Coldplay", in: page, provider: .song(sparks)), .artist(coldplay))
    }

    func testExactSongReplacesFeaturedArtistWhenSongResultsArrive() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Sparks", using: service)
        await drain()
        let sparks = artist("sparks-band", "Sparks")
        service.succeed(.all, page: CatalogSearchPage(artists: [sparks],
            topResult: CatalogSearchResultReference(category: .artists, id: sparks.id)))
        await drain()
        XCTAssertEqual(store.bestMatch, .artist(sparks))
        let song = Track(id: "coldplay-sparks", title: "Sparks", artist: "Coldplay",
            artworkURL: "", duration: 227)
        service.succeed(.songs, page: CatalogSearchPage(category: .songs, tracks: [song]))
        await drain()
        XCTAssertEqual(store.bestMatch, .song(song))
        XCTAssertEqual(store.results(for: .artists).artists, [sparks])
    }

    func testUniqueExactAlbumIsBestMatchAndAlbumCollisionPreventsArtistPromotion() {
        let album = release("album", "1989")
        let page = CatalogSearchPage(albums: [album])
        XCTAssertEqual(best("1989", in: page), .album(album))
        let collision = CatalogSearchPage(artists: [artist("band", "1989")], albums: [album])
        XCTAssertEqual(best("1989", in: collision, provider: .album(album)), .album(album))
        XCTAssertNil(best("1989", in: collision))
    }

    func testRequestsPublishIndependentlyAndCategorySwitchesReuseWork() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit(" Taylor ", using: service)
        await drain()
        XCTAssertEqual(store.submittedQuery, "Taylor")
        XCTAssertEqual(store.selectedCategory, .all)
        XCTAssertEqual(Set(service.requests.map(\.category)), Set(CatalogSearchCategory.allCases))
        let artist = artist("taylor", "Taylor Swift")
        service.succeed(.artists, page: CatalogSearchPage(category: .artists, artists: [artist]))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [artist])
        XCTAssertEqual(store.state(for: .songs).status, .loading)
        service.fail(.songs)
        await drain()
        XCTAssertEqual(store.state(for: .songs).status, .failed)
        XCTAssertNotNil(store.state(for: .songs).errorMessage)
        XCTAssertFalse(store.allFailed)
        XCTAssertFalse(store.isCompletelyEmpty)
        store.selectedCategory = .artists
        store.selectedCategory = .albums
        store.selectedCategory = .artists
        await drain()
        XCTAssertEqual(service.requests.count, 5)
        XCTAssertEqual(store.results(for: .artists).artists, [artist])
    }

    func testPlainTitlePrefersSameArtistOriginalOverMorePopularVersion() {
        let original = Track(id: "original", title: "WE PRAY", artist: "Coldplay",
            artworkURL: "", duration: 234, viewCount: 10)
        let otherArtist = Track(id: "other", title: "We Pray", artist: "CeCe Winans",
            artworkURL: "", duration: 363, viewCount: 100)
        for title in ["WE PRAY (TINI Version)", "WE PRAY [Remix]", "WE PRAY - Live at Wembley"] {
            let alternate = Track(id: "alternate", title: title, artist: "COLDPLAY",
                artworkURL: "", duration: 221, viewCount: 1_000)
            let page = CatalogSearchPage(tracks: [alternate, otherArtist, original])
            XCTAssertEqual(best("  We\npray ", in: page, provider: .song(alternate)), .song(original))
            XCTAssertEqual(best(title, in: page, provider: .song(alternate)), .song(alternate))
        }
    }

    func testOriginalPreferenceRequiresRelatedTitleAndSameArtist() {
        let original = track("original", "Home")
        for title in ["Homecoming (Live)", "Home (Part Two)", "A Different Song (Remix)"] {
            let featured = track("featured", title)
            XCTAssertEqual(best("Home", in: CatalogSearchPage(tracks: [original]),
                provider: .song(featured)), .song(featured))
        }
        let featured = Track(id: "featured", title: "Home (Live)", artist: "Another Artist",
            artworkURL: "", duration: 180)
        XCTAssertEqual(best("Home", in: CatalogSearchPage(tracks: [original]),
            provider: .song(featured)), .song(featured))
        XCTAssertEqual(best("Home", in: CatalogSearchPage(), provider: .song(featured)), .song(featured))
    }

    func testOriginalPreferenceUsesPrimaryArtistIdentityAndProviderOrder() {
        let featured = Track(id: "featured", title: "WE PRAY (TINI Version)", artist: "Coldplay",
            artworkURL: "", duration: 221, artistIDs: ["coldplay", "tini"])
        let wrongArtist = Track(id: "wrong", title: "WE PRAY", artist: "Coldplay",
            artworkURL: "", duration: 234, artistIDs: ["unrelated"])
        let original = Track(id: "original", title: "WE PRAY", artist: "Coldplay, Little Simz",
            artworkURL: "", duration: 234, artistIDs: ["coldplay", "simz"])
        let duplicateRelease = Track(id: "album", title: "WE PRAY", artist: "Coldplay",
            artworkURL: "", duration: 234, artistIDs: ["coldplay"])
        XCTAssertEqual(best("We pray", in: CatalogSearchPage(tracks: [wrongArtist]),
            provider: .song(featured)), .song(featured))
        XCTAssertEqual(best("We pray", in: CatalogSearchPage(tracks: [wrongArtist, original, duplicateRelease]),
            provider: .song(featured)), .song(original))
    }

    func testOriginalReplacesFeaturedVersionWhenSongsCategoryArrives() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("We pray", using: service)
        await drain()
        let featured = track("featured", "WE PRAY (TINI Version)")
        service.succeed(.all, page: CatalogSearchPage(tracks: [featured],
            topResult: CatalogSearchResultReference(category: .songs, id: featured.id)))
        await drain()
        XCTAssertEqual(store.bestMatch, .song(featured))
        let original = track("original", "WE PRAY")
        service.succeed(.songs, page: CatalogSearchPage(category: .songs, tracks: [original]))
        await drain()
        XCTAssertEqual(store.bestMatch, .song(original))
    }

    func testCatalogRecordingReplacesOfficialVideoAndIgnoresQueryPunctuation() {
        let recording = mediaTrack("audio", "Mr. Blue Sky", .song)
        let rerecording = mediaTrack("2012", "Mr. Blue Sky (2012 Version)", .song)
        for title in ["Mr. Blue Sky (Official Video)", "Mr. Blue Sky [Official Music Video] (HD)",
                      "Mr. Blue Sky - Official Video", "Mr. Blue Sky"] {
            let video = mediaTrack("video", title, .video)
            XCTAssertEqual(best("mr blue sky", in: CatalogSearchPage(tracks: [video, rerecording, recording]),
                provider: .song(video)), .song(recording))
            // Matching the featured recording also supports artist-qualified queries.
            XCTAssertEqual(best("mr blue sky electric light orchestra", in: CatalogSearchPage(tracks: [recording]),
                provider: .song(video)), .song(recording))
        }
    }

    func testVideoFallbackRequiresMatchingRecordingAndArtist() {
        let video = mediaTrack("video", "Mr. Blue Sky (Official Video)", .video)
        let cover = Track(id: "cover", title: "Mr. Blue Sky", artist: "Cover Artist",
            artworkURL: "", duration: 240, mediaType: .song)
        let alternate = mediaTrack("alternate", "Mr. Blue Sky (2012 Version)", .song)
        let unknown = mediaTrack("unknown", "Mr. Blue Sky", nil)
        for tracks in [[], [cover], [alternate], [unknown], [video]] {
            XCTAssertEqual(best("mr blue sky", in: CatalogSearchPage(tracks: tracks),
                provider: .song(video)), .song(video))
        }
        let liveVideo = mediaTrack("live-video", "Mr. Blue Sky (Live) (Official Video)", .video)
        let studio = mediaTrack("studio", "Mr. Blue Sky", .song)
        XCTAssertEqual(best("mr blue sky live", in: CatalogSearchPage(tracks: [studio]),
            provider: .song(liveVideo)), .song(liveVideo))
    }

    func testLegacyTracksDecodeAndVideoTitleFallbackPrefersKnownCatalogSong() throws {
        let data = Data(#"{"id":"legacy","title":"Mr. Blue Sky (Official Video)","artist":"Electric Light Orchestra","artworkURL":"","duration":295}"#.utf8)
        let legacy = try JSONDecoder().decode(Track.self, from: data)
        XCTAssertNil(legacy.mediaType)
        let audio = mediaTrack("audio", "Mr. Blue Sky", .song)
        XCTAssertEqual(best("mr blue sky", in: CatalogSearchPage(tracks: [audio]), provider: .song(legacy)), .song(audio))
        let encoded = try JSONEncoder().encode(audio)
        XCTAssertEqual(try JSONDecoder().decode(Track.self, from: encoded).mediaType, .song)
        XCTAssertEqual(best("mr blue sky", in: CatalogSearchPage(tracks: [legacy, audio])), .song(audio))
    }

    func testCatalogSongReplacesVideoWhenTypedSongsArrive() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("mr blue sky", using: service)
        await drain()
        let video = mediaTrack("video", "Mr. Blue Sky (Official Video)", .video)
        service.succeed(.all, page: CatalogSearchPage(tracks: [video],
            topResult: CatalogSearchResultReference(category: .songs, id: video.id)))
        await drain()
        XCTAssertEqual(store.bestMatch, .song(video))
        let audio = mediaTrack("audio", "Mr. Blue Sky", .song)
        service.succeed(.songs, page: CatalogSearchPage(category: .songs, tracks: [audio]))
        await drain()
        XCTAssertEqual(store.bestMatch, .song(audio))
    }

    func testOverviewPreviewsSurviveFailureButTypedEmptySuccessIsAuthoritative() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Artist", using: service)
        await drain()
        let preview = artist("preview", "Artist")
        service.succeed(.all, page: CatalogSearchPage(artists: [preview]))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [preview])
        service.fail(.artists)
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [preview])
        XCTAssertEqual(store.state(for: .artists).status, .failed)
        store.retry(.artists)
        store.retry(.artists)
        await drain()
        XCTAssertEqual(service.requests.filter { $0.category == .artists }.count, 2)
        service.succeed(.artists, page: CatalogSearchPage(category: .artists))
        await drain()
        XCTAssertTrue(store.results(for: .artists).artists.isEmpty)
        XCTAssertEqual(store.state(for: .artists).status, .loaded)
        XCTAssertNil(store.state(for: .artists).errorMessage)
    }

    func testNewSubmissionAndClearRejectLateResponses() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Old", using: service)
        await drain()
        store.selectedCategory = .songs
        store.submit("New", using: service)
        await drain()
        XCTAssertEqual(store.selectedCategory, .all)
        let current = artist("new", "New")
        service.succeed(.artists, query: "New", page: CatalogSearchPage(category: .artists, artists: [current]))
        service.succeed(.artists, query: "Old", page: CatalogSearchPage(category: .artists, artists: [artist("old", "Old")]))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [current])
        store.clear()
        service.succeed(.all, query: "New", page: CatalogSearchPage(tracks: [track("late", "New")]))
        await drain()
        XCTAssertFalse(store.hasSubmittedQuery)
        XCTAssertTrue(store.results(for: .all).isEmpty)
        XCTAssertEqual(store.state(for: .all).status, .idle)
    }

    func testSuccessfulEmptyCategoryStaysAuthoritativeWhileRefreshFails() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Artist", using: service)
        await drain()
        service.succeed(.all, page: CatalogSearchPage(artists: [artist("overview", "Artist")]))
        service.succeed(.artists, page: CatalogSearchPage(category: .artists))
        await drain()
        store.retry(.artists)
        await drain()
        XCTAssertTrue(store.results(for: .artists).artists.isEmpty)
        service.fail(.artists)
        await drain()
        XCTAssertEqual(store.state(for: .artists).status, .failed)
        XCTAssertTrue(store.results(for: .artists).artists.isEmpty)
        XCTAssertNotNil(store.state(for: .artists).errorMessage)
    }

    func testImmediatelySupersededSubmissionDoesNotStartRequests() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Old", using: service)
        store.submit("New", using: service)
        await drain()
        XCTAssertEqual(service.requests.count, 5)
        XCTAssertTrue(service.requests.allSatisfy { $0.query == "New" })
    }

    func testEmptyAndFailureStatesAreDistinct() async {
        let emptyService = ControlledCatalogService()
        let empty = CatalogSearchStore()
        empty.submit("No results", using: emptyService)
        await drain()
        XCTAssertFalse(empty.isCompletelyEmpty)
        emptyService.finishAll()
        await drain()
        XCTAssertTrue(empty.isCompletelyEmpty)
        XCTAssertFalse(empty.allFailed)

        let failedService = ControlledCatalogService()
        let failed = CatalogSearchStore()
        failed.submit("Offline", using: failedService)
        await drain()
        for category in CatalogSearchCategory.allCases { failedService.fail(category) }
        await drain()
        XCTAssertTrue(failed.allFailed)
        XCTAssertFalse(failed.isCompletelyEmpty)
    }

    func testEmptyStateWaitsForOverviewAndDoesNotHideProviderTopCard() async {
        let service = ControlledCatalogService()
        let store = CatalogSearchStore()
        store.submit("Artist", using: service)
        await drain()
        for category in CatalogSearchCategory.contentCategories {
            service.succeed(category, page: CatalogSearchPage(category: category))
        }
        await drain()
        XCTAssertTrue(store.results(for: .all).isEmpty)
        XCTAssertFalse(store.isCompletelyEmpty)
        let topArtist = artist("top-only", "Artist")
        service.succeed(.all, page: CatalogSearchPage(artists: [topArtist],
            topResult: CatalogSearchResultReference(category: .artists, id: topArtist.id)))
        await drain()
        XCTAssertTrue(store.results(for: .artists).isEmpty)
        XCTAssertEqual(store.bestMatch, .artist(topArtist))
        XCTAssertFalse(store.isCompletelyEmpty)
    }

    func testOverviewFailureKeepsRetryAvailableWhenTypedCategoriesAreEmpty() async {
        let service = ControlledCatalogService()
        let store = CatalogSearchStore()
        store.submit("Query", using: service)
        await drain()
        for category in CatalogSearchCategory.contentCategories {
            service.succeed(category, page: CatalogSearchPage(category: category))
        }
        service.fail(.all)
        await drain()
        XCTAssertFalse(store.isCompletelyEmpty)
        XCTAssertEqual(store.state(for: .all).status, .failed)
        store.retry(.all)
        await drain()
        service.succeed(.all, page: CatalogSearchPage())
        await drain()
        XCTAssertTrue(store.isCompletelyEmpty)
    }

    func testPaginationCoalescesRequestsRetriesSameCursorAndDeduplicatesByID() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Taylor", using: service)
        await drain()
        let first = artist("first", "Taylor")
        let second = artist("second", "Taylor")
        service.succeed(.artists, page: CatalogSearchPage(category: .artists, artists: [first], nextCursor: "page-2"))
        await drain()
        store.loadMore(.artists)
        store.loadMore(.artists)
        await drain()
        XCTAssertEqual(service.requests.filter { $0.cursor == "page-2" }.count, 1)
        XCTAssertTrue(store.state(for: .artists).isLoadingMore)
        service.fail(.artists, cursor: "page-2")
        await drain()
        XCTAssertNotNil(store.state(for: .artists).paginationError)
        XCTAssertFalse(store.state(for: .artists).isLoadingMore)
        XCTAssertEqual(store.results(for: .artists).artists, [first])
        store.loadMore(.artists)
        await drain()
        XCTAssertEqual(service.requests.filter { $0.cursor == "page-2" }.count, 2)
        service.succeed(.artists, cursor: "page-2", page: CatalogSearchPage(category: .artists, artists: [first, second]))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [first, second])
        XCTAssertNil(store.state(for: .artists).paginationError)
        XCTAssertFalse(store.results(for: .artists).hasMore)
    }

    func testExpiredBridgeCursorRetainsResultsUntilFirstPageRefreshReplacesThem() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Artist", using: service)
        await drain()
        let old = artist("old", "Artist")
        service.succeed(.artists, page: CatalogSearchPage(category: .artists, artists: [old], nextCursor: "old-session"))
        await drain()
        store.loadMore(.artists)
        await drain()
        service.fail(.artists, cursor: "old-session", error: YouTubeServiceError.searchCursorExpired)
        await drain()
        XCTAssertTrue(store.state(for: .artists).cursorExpired)
        XCTAssertEqual(store.results(for: .artists).artists, [old])
        store.loadMore(.artists)
        await drain()
        XCTAssertEqual(service.requests.filter { $0.cursor == "old-session" }.count, 1)
        store.retry(.artists)
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [old])
        let fresh = artist("fresh", "Artist")
        service.succeed(.artists, page: CatalogSearchPage(category: .artists, artists: [fresh], nextCursor: "new-session"))
        await drain()
        XCTAssertEqual(store.results(for: .artists).artists, [fresh])
        XCTAssertFalse(store.state(for: .artists).cursorExpired)
        XCTAssertEqual(store.results(for: .artists).nextCursor, "new-session")
    }

    func testOverviewCorrectionTakesPrecedenceAndCorrectedQueryRanksExactMatch() async {
        let service = ControlledCatalogService()
        defer { service.finishAll() }
        let store = CatalogSearchStore()
        store.submit("Bjorkk", using: service)
        await drain()
        service.succeed(.songs, page: CatalogSearchPage(category: .songs,
            correction: CatalogSearchCorrection(kind: .suggested, query: "Bjork song")))
        service.succeed(.all, page: CatalogSearchPage(artists: [artist("bjork", "Björk")],
            correction: CatalogSearchCorrection(kind: .automatic, query: "Björk", originalQuery: "Bjorkk")))
        await drain()
        XCTAssertEqual(store.correction?.query, "Björk")
        XCTAssertEqual(store.bestMatch?.entityID, "bjork")
    }

    private func artist(_ id: String, _ name: String) -> ArtistSummary {
        ArtistSummary(id: id, name: name, artworkURL: "", subtitle: "12M monthly audience")
    }

    private func audienceArtist(_ id: String, _ subtitle: String) -> ArtistSummary {
        ArtistSummary(id: id, name: id, artworkURL: "", subtitle: subtitle)
    }

    private func track(_ id: String, _ title: String) -> Track {
        Track(id: id, title: title, artist: "Different Artist", artworkURL: "", duration: 180)
    }

    private func mediaTrack(_ id: String, _ title: String, _ type: Track.MediaType?) -> Track {
        Track(id: id, title: title, artist: "Electric Light Orchestra", artworkURL: "", duration: 303, mediaType: type)
    }

    private func release(_ id: String, _ title: String) -> ArtistRelease {
        ArtistRelease(id: id, title: title, artworkURL: "", subtitle: "Example Artist", year: "2024")
    }

    private func best(_ query: String, in page: CatalogSearchPage, provider: CatalogSearchMatch? = nil) -> CatalogSearchMatch? {
        CatalogSearchRanking.bestMatch(query: query, results: page, providerTopMatch: provider)
    }

    private func drain() async {
        for _ in 0..<30 { await Task.yield() }
    }
}

@MainActor
private final class ControlledCatalogService: CatalogSearchLoading {
    struct Request {
        let query: String
        let category: CatalogSearchCategory
        let cursor: String?
    }

    private(set) var requests: [Request] = []
    private var pending: [(Request, CheckedContinuation<CatalogSearchPage, Error>)] = []

    func searchCatalog(query: String, category: CatalogSearchCategory, cursor: String?) async throws -> CatalogSearchPage {
        let request = Request(query: query, category: category, cursor: cursor)
        requests.append(request)
        // Deliberately ignores cancellation so stale-response tests cover services that finish late.
        return try await withCheckedThrowingContinuation { pending.append((request, $0)) }
    }

    func succeed(_ category: CatalogSearchCategory, query: String? = nil, cursor: String? = nil, page: CatalogSearchPage) {
        complete(category, query: query, cursor: cursor, result: .success(page))
    }

    func fail(_ category: CatalogSearchCategory, cursor: String? = nil, error: Error = YouTubeServiceError.message("Offline")) {
        complete(category, query: nil, cursor: cursor, result: .failure(error))
    }

    func finishAll() {
        let remaining = pending
        pending.removeAll()
        remaining.forEach { $0.1.resume(returning: CatalogSearchPage(category: $0.0.category)) }
    }

    private func complete(_ category: CatalogSearchCategory, query: String?, cursor: String?, result: Result<CatalogSearchPage, Error>) {
        guard let index = pending.firstIndex(where: {
            $0.0.category == category && $0.0.cursor == cursor && (query == nil || $0.0.query == query)
        }) else {
            XCTFail("No pending \(category.rawValue) request for cursor \(cursor ?? "first page")")
            return
        }
        pending.remove(at: index).1.resume(with: result)
    }
}
