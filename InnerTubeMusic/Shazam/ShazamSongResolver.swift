import Foundation
import LinkPresentation

struct IdentifiedSong: Equatable {
    let title: String
    let artist: String?

    var query: String { [title, artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }

    static func fromShazamPageTitle(_ value: String) throws -> Self {
        var title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [": Song Lyrics, Music Videos & Concerts", " - Shazam", " | Shazam"] {
            if title.hasSuffix(suffix) { title.removeLast(suffix.count) }
        }
        guard let separator = title.range(of: " - ", options: .backwards) else {
            throw ShazamImportError.missingMetadata
        }
        let song = String(title[..<separator.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = String(title[separator.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !song.isEmpty, !artist.isEmpty else { throw ShazamImportError.missingMetadata }
        return Self(title: song, artist: artist)
    }

    /// Only auto-play an exact title/artist match. Other versions stay available
    /// for explicit selection, rather than silently playing a cover or remix.
    func exactMatch(in tracks: [Track]) -> Track? {
        guard let artist, !artist.isEmpty else { return nil }
        return tracks.first {
            Self.normalized($0.title) == Self.normalized(title)
                && (Self.normalized($0.artist) == Self.normalized(artist)
                    || $0.artistCredits?.contains { Self.normalized($0.name) == Self.normalized(artist) } == true)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

@MainActor
enum ShazamSongResolver {
    static func search(_ song: IdentifiedSong, youtube: YouTubeService) async throws -> MusicSearchResults {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        let task = Task { try await youtube.search(song.query) }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            task.cancel()
        }
        defer { timeout.cancel() }
        do {
            return try await withTaskCancellationHandler {
                let results = try await task.value
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw ShazamImportError.searchTimedOut }
                return results
            } onCancel: {
                task.cancel()
            }
        } catch {
            if !Task.isCancelled, ContinuousClock.now >= deadline { throw ShazamImportError.searchTimedOut }
            throw error
        }
    }

    static func resolve(_ request: ShazamRequest) async throws -> IdentifiedSong {
        guard let url = request.url else {
            return IdentifiedSong(title: request.input, artist: request.artist)
        }
        let provider = LPMetadataProvider()
        provider.shouldFetchSubresources = false
        provider.timeout = 15
        let metadata = try await withTaskCancellationHandler {
            try await provider.startFetchingMetadata(for: url)
        } onCancel: {
            provider.cancel()
        }
        try Task.checkCancellation()
        guard let title = metadata.title else { throw ShazamImportError.missingMetadata }
        return try IdentifiedSong.fromShazamPageTitle(title)
    }
}
