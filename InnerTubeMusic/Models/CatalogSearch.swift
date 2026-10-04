import Foundation

enum CatalogSearchCategory: String, CaseIterable, Codable, Identifiable {
    case all, songs, artists, albums, playlists

    static let contentCategories: [Self] = [.songs, .artists, .albums, .playlists]

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var systemImage: String {
        switch self {
        case .all: "magnifyingglass"
        case .songs: "music.note"
        case .artists: "person.fill"
        case .albums: "square.stack.fill"
        case .playlists: "music.note.list"
        }
    }
}

struct CatalogSearchCorrection: Codable, Equatable {
    enum Kind: String, Codable { case suggested, automatic }

    let kind: Kind
    let query: String
    let originalQuery: String?

    init(kind: Kind, query: String, originalQuery: String? = nil) {
        self.kind = kind
        self.query = query
        self.originalQuery = originalQuery
    }
}

struct CatalogSearchResultReference: Codable, Equatable {
    let category: CatalogSearchCategory
    let id: String
}

enum CatalogSearchMatch: Equatable, Identifiable {
    case song(Track)
    case artist(ArtistSummary)
    case album(ArtistRelease)
    case playlist(PlaylistSummary)

    var category: CatalogSearchCategory {
        switch self {
        case .song: .songs
        case .artist: .artists
        case .album: .albums
        case .playlist: .playlists
        }
    }

    var entityID: String {
        switch self {
        case .song(let value): value.id
        case .artist(let value): value.id
        case .album(let value): value.id
        case .playlist(let value): value.id
        }
    }

    var id: String { "\(category.rawValue):\(entityID)" }

    var title: String {
        switch self {
        case .song(let value): value.title
        case .artist(let value): value.name
        case .album(let value): value.title
        case .playlist(let value): value.title
        }
    }

    var typeTitle: String {
        switch self {
        case .song: "Song"
        case .artist: "Artist"
        case .album: "Album"
        case .playlist: "Playlist"
        }
    }

    var subtitle: String {
        switch self {
        case .song(let value): value.artist
        case .artist(let value): value.subtitle
        case .album(let value): value.artist ?? value.subtitle
        case .playlist(let value): value.subtitle
        }
    }

    var artwork: URL? {
        switch self {
        case .song(let value): value.artwork
        case .artist(let value): value.artwork
        case .album(let value): value.artwork
        case .playlist(let value): value.artwork
        }
    }

    var largeArtwork: URL? {
        switch self {
        case .song(let value): value.largeArtwork
        case .artist(let value): value.largeArtwork
        case .album(let value): value.largeArtwork
        case .playlist(let value): value.largeArtwork
        }
    }
}

struct CatalogSearchPage: Decodable, Equatable {
    let category: CatalogSearchCategory
    var tracks: [Track]
    var artists: [ArtistSummary]
    var albums: [ArtistRelease]
    var playlists: [PlaylistSummary]
    var topResult: CatalogSearchResultReference?
    var correction: CatalogSearchCorrection?
    var nextCursor: String?

    init(
        category: CatalogSearchCategory = .all,
        tracks: [Track] = [],
        artists: [ArtistSummary] = [],
        albums: [ArtistRelease] = [],
        playlists: [PlaylistSummary] = [],
        topResult: CatalogSearchResultReference? = nil,
        correction: CatalogSearchCorrection? = nil,
        nextCursor: String? = nil
    ) {
        self.category = category
        self.tracks = Self.unique(tracks)
        self.artists = Self.unique(artists)
        self.albums = Self.unique(albums)
        self.playlists = Self.unique(playlists)
        self.topResult = topResult
        self.correction = correction
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey {
        case category, tracks, artists, albums, playlists, topResult, correction, nextCursor
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            category: try values.decode(CatalogSearchCategory.self, forKey: .category),
            tracks: try values.decodeIfPresent([Track].self, forKey: .tracks) ?? [],
            artists: try values.decodeIfPresent([ArtistSummary].self, forKey: .artists) ?? [],
            albums: try values.decodeIfPresent([ArtistRelease].self, forKey: .albums) ?? [],
            playlists: try values.decodeIfPresent([PlaylistSummary].self, forKey: .playlists) ?? [],
            topResult: try values.decodeIfPresent(CatalogSearchResultReference.self, forKey: .topResult),
            correction: try values.decodeIfPresent(CatalogSearchCorrection.self, forKey: .correction),
            nextCursor: try values.decodeIfPresent(String.self, forKey: .nextCursor)
        )
    }

    var isEmpty: Bool { tracks.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty }
    var hasMore: Bool { nextCursor?.isEmpty == false }

    var matches: [CatalogSearchMatch] {
        artists.map(CatalogSearchMatch.artist) + tracks.map(CatalogSearchMatch.song)
            + albums.map(CatalogSearchMatch.album) + playlists.map(CatalogSearchMatch.playlist)
    }

    var providerTopMatch: CatalogSearchMatch? {
        guard let topResult else { return nil }
        return matches.first { $0.category == topResult.category && $0.entityID == topResult.id }
    }

    func filtered(to category: CatalogSearchCategory) -> Self {
        guard category != .all else { return self }
        return Self(
            category: category,
            tracks: category == .songs ? tracks : [],
            artists: category == .artists ? artists : [],
            albums: category == .albums ? albums : [],
            playlists: category == .playlists ? playlists : [],
            correction: correction,
            nextCursor: self.category == category ? nextCursor : nil
        )
    }

    func appending(_ page: Self) -> Self {
        Self(
            category: category,
            tracks: tracks + page.tracks,
            artists: artists + page.artists,
            albums: albums + page.albums,
            playlists: playlists + page.playlists,
            topResult: topResult ?? page.topResult,
            correction: correction ?? page.correction,
            nextCursor: page.nextCursor
        )
    }

    private static func unique<Value: Identifiable>(_ values: [Value]) -> [Value] {
        var ids = Set<Value.ID>()
        return values.filter { ids.insert($0.id).inserted }
    }
}

enum CatalogSearchRanking {
    static func artistsByMonthlyAudience(_ artists: [ArtistSummary]) -> [ArtistSummary] {
        artists.enumerated().map { index, artist in
            (index: index, artist: artist, audience: artist.monthlyAudience ?? -1)
        }.sorted {
            if $0.audience != $1.audience { return $0.audience > $1.audience }
            return $0.index < $1.index
        }.map(\.artist)
    }

    static func normalizedName(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func bestMatch(
        query: String,
        results: CatalogSearchPage,
        providerTopMatch: CatalogSearchMatch?
    ) -> CatalogSearchMatch? {
        let name = normalizedName(query)
        guard !name.isEmpty else { return nil }
        let songName = normalizedSongTitle(query)
        let exact = results.matches.filter {
            $0.category == .songs ? normalizedSongTitle($0.title) == songName : normalizedName($0.title) == name
        }
        let artists = exact.filter { $0.category == .artists }
        let hasTitleCollision = exact.contains { $0.category == .songs || $0.category == .albums }
        if artists.count == 1, !hasTitleCollision { return artists[0] }
        // Keep the provider's artist disambiguation, but prefer the plain title
        // over an alternate recording when the query doesn't request that version.
        if case .song(let featured) = providerTopMatch,
           isAlternateTitle(normalizedName(featured.title), of: name),
           let original = results.tracks.first(where: {
               $0.mediaType != .video && normalizedSongTitle($0.title) == songName && samePrimaryArtist($0, featured)
           }) {
            return .song(original)
        }
        // The featured card may be a music video even when the songs search
        // contains the catalog recording. Match title AND artist so covers and
        // unrelated songs never replace it. Keep the video when no track exists.
        if case .song(let featured) = providerTopMatch,
           isVideo(featured),
           let recording = results.tracks.first(where: {
               $0.mediaType == .song && samePrimaryArtist($0, featured)
                   && normalizedSongTitle($0.title) == normalizedSongTitle(featured.title)
           }) {
            return .song(recording)
        }
        // An exact song title wins a cross-category collision (e.g. the song
        // "Sparks" versus the artist Sparks). Use the provider's song order to
        // disambiguate recordings; audience and view counts aren't comparable.
        // A featured song retains the provider's choice within the song category.
        if providerTopMatch?.category != .songs,
           let song = results.tracks.first(where: { $0.mediaType == .song && normalizedSongTitle($0.title) == songName })
                ?? results.tracks.first(where: { normalizedSongTitle($0.title) == songName }) {
            return .song(song)
        }
        if let providerTopMatch { return providerTopMatch }
        return exact.count == 1 ? exact[0] : nil
    }

    private static func isVideo(_ track: Track) -> Bool {
        if let mediaType = track.mediaType { return mediaType == .video }
        return normalizedName(track.title).range(
            of: #"\b(?:official (?:music )?video|music video)\b"#, options: .regularExpression
        ) != nil
    }

    private static func normalizedSongTitle(_ title: String) -> String {
        // Strip upload labels, but retain recording qualifiers such as live,
        // remix and 2012 version. Punctuation should not make "Mr." miss "mr".
        let presentation = #"\s*(?:\((?:official (?:music )?video|music video|official audio|official lyric video|lyric video|lyrics|hd|4k)\)|\[(?:official (?:music )?video|music video|official audio|official lyric video|lyric video|lyrics|hd|4k)\]|[-–—]\s*(?:official (?:music )?video|music video|official audio|official lyric video|lyric video|lyrics))\s*$"#
        var value = normalizedName(title)
        while let range = value.range(of: presentation, options: .regularExpression) {
            value.removeSubrange(range)
        }
        return value.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func isAlternateTitle(_ title: String, of name: String) -> Bool {
        guard title.hasPrefix(name) else { return false }
        let suffix = String(title.dropFirst(name.count)).trimmingCharacters(in: .whitespaces)
        let qualifier = #"^(?:\([^)]*\)|\[[^\]]*\]|[-–—]\s+.+)$"#
        let version = #"\b(?:version|remix|mix|live|acoustic|instrumental|remaster(?:ed)?|edit|sped up|slowed)\b"#
        return suffix.range(of: qualifier, options: .regularExpression) != nil
            && suffix.range(of: version, options: .regularExpression) != nil
    }

    private static func samePrimaryArtist(_ lhs: Track, _ rhs: Track) -> Bool {
        if let leftID = lhs.artistIDs?.first, !leftID.isEmpty,
           let rightID = rhs.artistIDs?.first, !rightID.isEmpty {
            return leftID == rightID
        }
        let artist = normalizedName(lhs.artist)
        return !artist.isEmpty && artist == normalizedName(rhs.artist)
    }
}
