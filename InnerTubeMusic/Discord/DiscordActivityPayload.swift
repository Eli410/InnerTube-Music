import Foundation

struct DiscordActivityPayload: Equatable {
    struct ContentKey: Equatable {
        let trackID: String
        let details: String
        let state: String
        let artworkText: String
        let artworkURL: String?
        let trackURL: String?
        let durationSeconds: Int
        let isPlaying: Bool
        let lyricLineIndex: Int?
    }

    let trackID: String
    let details: String
    let state: String
    let artworkText: String
    let artworkURL: String?
    let trackURL: String?
    let elapsed: Double
    let duration: Double
    let isPlaying: Bool
    let lyricLineIndex: Int?

    var contentKey: ContentKey {
        ContentKey(
            trackID: trackID,
            details: details,
            state: state,
            artworkText: artworkText,
            artworkURL: artworkURL,
            trackURL: trackURL,
            durationSeconds: Int(duration.rounded()),
            isPlaying: isPlaying,
            lyricLineIndex: lyricLineIndex
        )
    }

    var bridgePayload: ITMDiscordPresencePayload {
        ITMDiscordPresencePayload(
            details: details,
            state: state,
            artworkText: artworkText,
            artworkURL: artworkURL,
            trackURL: trackURL,
            elapsed: elapsed,
            duration: duration,
            playing: isPlaying
        )
    }

    static func make(
        track: Track,
        lyrics: SyncedLyrics?,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool
    ) -> DiscordActivityPayload {
        let safeElapsed = elapsed.isFinite ? max(elapsed, 0) : 0
        let candidateDuration = duration.isFinite && duration > 0
            ? duration
            : track.duration
        let safeDuration = candidateDuration.isFinite
            ? min(max(candidateDuration, 0), 24 * 60 * 60)
            : 0
        let clampedElapsed = safeDuration > 0
            ? min(safeElapsed, safeDuration)
            : safeElapsed

        let lyricLineIndex = lyrics?.activeLineIndex(at: clampedElapsed)
        let lyric = lyricLineIndex.flatMap { index in
            lyrics?.lines.indices.contains(index) == true
                ? lyrics?.lines[index].text
                : nil
        }

        let title = normalized(track.title)
        let artist = normalized(track.artist)
        let details = requiredField(title, fallback: "Listening")
        let state = stateField(
            artist: artist.isEmpty ? "Unknown artist" : artist,
            lyric: lyric
        )
        let artworkText = requiredField(
            [title, artist]
                .filter { !$0.isEmpty }
                .joined(separator: " — "),
            fallback: "InnerTube Music"
        )

        return DiscordActivityPayload(
            trackID: track.id,
            details: details,
            state: state,
            artworkText: artworkText,
            artworkURL: artworkURL(for: track),
            trackURL: trackURL(for: track),
            elapsed: clampedElapsed,
            duration: safeDuration,
            isPlaying: isPlaying,
            lyricLineIndex: lyricLineIndex
        )
    }

    private static func stateField(artist: String, lyric: String?) -> String {
        let artist = normalized(artist)
        guard let lyric = lyric.map(normalized), !lyric.isEmpty else {
            return requiredField(artist, fallback: "Unknown artist")
        }

        let separator = " • "
        let maximumLength = 128
        if artist.count + separator.count + lyric.count <= maximumLength {
            return requiredField(
                artist + separator + lyric,
                fallback: "Unknown artist"
            )
        }

        // Keep both the artist and the live lyric visible. Lyrics receive up
        // to 77 characters; a short lyric gives its unused space back to the
        // artist.
        var artistBudget = min(maximumLength - separator.count - 2, 48)
        var lyricBudget = maximumLength - separator.count - artistBudget
        if lyric.count < lyricBudget {
            lyricBudget = lyric.count
            artistBudget = maximumLength - separator.count - lyricBudget
        }

        return truncated(artist, maximumLength: artistBudget)
            + separator
            + truncated(lyric, maximumLength: lyricBudget)
    }

    private static func requiredField(
        _ value: String,
        fallback: String
    ) -> String {
        var value = normalized(value)
        if value.isEmpty {
            value = normalized(fallback)
        }
        if value.count == 1 {
            value += " ·"
        }
        return truncated(value, maximumLength: 128)
    }

    private static func artworkURL(for track: Track) -> String? {
        for candidate in [track.largeArtwork, track.artwork] {
            guard let candidate,
                  candidate.scheme?.lowercased() == "https",
                  candidate.host != nil,
                  candidate.absoluteString.count <= 300 else { continue }
            return candidate.absoluteString
        }
        return nil
    }

    private static func trackURL(for track: Track) -> String? {
        guard !track.id.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "music.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: track.id)]
        guard let value = components.url?.absoluteString,
              value.count <= 256 else { return nil }
        return value
    }

    private static func normalized(_ value: String) -> String {
        value
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func truncated(
        _ value: String,
        maximumLength: Int
    ) -> String {
        guard maximumLength > 0, value.count > maximumLength else {
            return value
        }
        guard maximumLength > 1 else {
            return String(value.prefix(maximumLength))
        }
        return String(value.prefix(maximumLength - 1)) + "…"
    }
}
