import Foundation

struct MusicSearchResults: Decodable, Equatable {
    let tracks: [Track]
    let artists: [ArtistSummary]
    let playlists: [PlaylistSummary]

    static let empty = MusicSearchResults(tracks: [], artists: [], playlists: [])

    var isEmpty: Bool { tracks.isEmpty && artists.isEmpty && playlists.isEmpty }

    init(tracks: [Track], artists: [ArtistSummary], playlists: [PlaylistSummary]) {
        self.tracks = tracks
        self.artists = artists
        self.playlists = playlists
    }

    private enum CodingKeys: String, CodingKey {
        case tracks
        case artists
        case playlists
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try container.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        artists = try container.decodeIfPresent([ArtistSummary].self, forKey: .artists) ?? []
        playlists = try container.decodeIfPresent([PlaylistSummary].self, forKey: .playlists) ?? []
    }
}

enum SearchResultCategory: String, CaseIterable, Identifiable {
    case songs = "Songs"
    case artists = "Artists"
    case playlists = "Playlists"

    var id: String { rawValue }

    var includesSongs: Bool { self == .songs }
    var includesArtists: Bool { self == .artists }
    var includesPlaylists: Bool { self == .playlists }

    func isEmpty(in results: MusicSearchResults) -> Bool {
        switch self {
        case .songs:
            results.tracks.isEmpty
        case .artists:
            results.artists.isEmpty
        case .playlists:
            results.playlists.isEmpty
        }
    }
}

struct ArtistSummary: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let artworkURL: String
    let subtitle: String

    var artwork: URL? { URL(string: artworkURL) }
    var largeArtwork: URL? { squareArtworkURL(artworkURL) }

    /// Only monthly audience/listeners count toward audience ranking. Subscriber
    /// counts describe a different metric and must not be compared with them.
    var monthlyAudience: Double? {
        let text = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = Self.monthlyAudiencePattern.firstMatch(in: text, range: range),
              let numberRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let number = Double(text[numberRange].replacingOccurrences(of: ",", with: "")) else {
            return nil
        }
        let multiplier: Double
        switch text[unitRange].uppercased() {
        case "K": multiplier = 1_000
        case "M": multiplier = 1_000_000
        case "B": multiplier = 1_000_000_000
        default: multiplier = 1
        }
        let count = number * multiplier
        return count.isFinite ? count : nil
    }

    private static let monthlyAudiencePattern = try! NSRegularExpression(
        pattern: #"(?:^|[•·|]\s*)([0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?)\s*([KMB]?)\s+monthly\s+(?:audience|listeners)\b"#,
        options: .caseInsensitive
    )
}

struct ArtistDetail: Decodable, Equatable {
    let id: String
    let name: String
    let artworkURL: String
    let subtitle: String
    let description: String
    let popularSongs: [Track]
    let allSongs: [Track]
    let releaseGroups: [ArtistReleaseGroup]
    let relatedArtists: [ArtistSummary]

    var artwork: URL? { URL(string: artworkURL) }
    var largeArtwork: URL? { artwork }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case artworkURL
        case subtitle
        case description
        case popularSongs
        case allSongs
        case releaseGroups
        case relatedArtists
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        artworkURL = try container.decode(String.self, forKey: .artworkURL)
        subtitle = try container.decode(String.self, forKey: .subtitle)
        description = try container.decode(String.self, forKey: .description)
        popularSongs = try container.decodeIfPresent([Track].self, forKey: .popularSongs) ?? []
        allSongs = try container.decodeIfPresent([Track].self, forKey: .allSongs) ?? popularSongs
        releaseGroups = try container.decodeIfPresent(
            [ArtistReleaseGroup].self,
            forKey: .releaseGroups
        ) ?? []
        relatedArtists = try container.decodeIfPresent(
            [ArtistSummary].self,
            forKey: .relatedArtists
        ) ?? []
    }
}

struct ArtistReleaseGroup: Identifiable, Codable, Hashable {
    let title: String
    let releases: [ArtistRelease]

    var id: String { title }
}

struct ArtistRelease: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let artworkURL: String
    let subtitle: String
    let year: String?
    let artist: String?

    init(
        id: String,
        title: String,
        artworkURL: String,
        subtitle: String,
        year: String?,
        artist: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artworkURL = artworkURL
        self.subtitle = subtitle
        self.year = year
        self.artist = artist
    }

    var artwork: URL? { URL(string: artworkURL) }

    var largeArtwork: URL? { squareArtworkURL(artworkURL) }
}

struct AlbumDetail: Decodable, Equatable {
    let id: String
    let title: String
    let artworkURL: String
    let subtitle: String
    let year: String?
    let description: String
    let artist: ArtistSummary?
    let tracks: [Track]

    var artwork: URL? { URL(string: artworkURL) }
    var largeArtwork: URL? { squareArtworkURL(artworkURL) }
}

struct PlaylistSummary: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let artworkURL: String
    let subtitle: String

    var artwork: URL? { URL(string: artworkURL) }
    var largeArtwork: URL? { squareArtworkURL(artworkURL) }
}

struct PlaylistDetail: Decodable, Equatable {
    let id: String
    let title: String
    let artworkURL: String
    let subtitle: String
    let description: String
    let tracks: [Track]

    var artwork: URL? { URL(string: artworkURL) }
    var largeArtwork: URL? { squareArtworkURL(artworkURL) }
}

private func squareArtworkURL(_ value: String) -> URL? {
    guard !value.isEmpty else { return nil }
    let updated = value.replacingOccurrences(
        of: #"w\d+-h\d+"#,
        with: "w720-h720",
        options: .regularExpression
    )
    return URL(string: updated)
}
