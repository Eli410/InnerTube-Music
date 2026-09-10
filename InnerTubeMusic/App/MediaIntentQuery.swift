import Intents
import MediaPlayer

enum MediaIntentQuery {
    static func searchText(from intent: INPlayMediaIntent) -> String? {
        var components: [String] = []

        if let search = intent.mediaSearch {
            append(search.mediaName, to: &components)
            append(search.artistName, to: &components)
            append(search.albumName, to: &components)
            search.genreNames?.forEach { append($0, to: &components) }
            search.moodNames?.forEach { append($0, to: &components) }
            if components.isEmpty {
                append(search.mediaIdentifier, to: &components)
            }
        }

        if components.isEmpty, let item = intent.mediaItems?.first {
            append(item.title, to: &components)
            append(item.artist, to: &components)
            if components.isEmpty {
                append(item.identifier, to: &components)
            }
        }

        if components.isEmpty, let container = intent.mediaContainer {
            append(container.title, to: &components)
            append(container.artist, to: &components)
            if components.isEmpty {
                append(container.identifier, to: &components)
            }
        }

        return components.isEmpty ? nil : components.joined(separator: " ")
    }

    /// Siri uses the response's now-playing dictionary to describe what the
    /// app is about to play. This intent-derived version is available before a
    /// network catalog lookup completes.
    static func nowPlayingInfo(from intent: INPlayMediaIntent) -> [String: Any]? {
        let mediaItem = intent.mediaItems?.first
        let title = firstNonempty(
            mediaItem?.title,
            intent.mediaSearch?.mediaName,
            intent.mediaContainer?.title
        )
        let artist = firstNonempty(
            mediaItem?.artist,
            intent.mediaSearch?.artistName,
            intent.mediaContainer?.artist
        )
        guard title != nil || artist != nil else { return nil }

        var info: [String: Any] = [
            MPMediaItemPropertyMediaType: MPMediaType.music.rawValue
        ]
        if let title { info[MPMediaItemPropertyTitle] = title }
        if let artist { info[MPMediaItemPropertyArtist] = artist }
        return info
    }

    /// Uses the resolved catalog result for the final Siri response, ensuring
    /// the spoken title and artist match the track that PlayerStore received.
    static func nowPlayingInfo(for track: Track) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyMediaType: MPMediaType.music.rawValue
        ]
        if track.duration.isFinite, track.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = track.duration
        }
        if let album = firstNonempty(track.albumName) {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        return info
    }

    /// Resolving the request to a concrete media item gives Siri the title and
    /// artist before it builds its spoken acknowledgement.
    static func mediaItem(for track: Track) -> INMediaItem {
        INMediaItem(
            identifier: track.id,
            title: track.title,
            type: .song,
            artwork: nil,
            artist: track.artist
        )
    }

    private static func append(_ value: String?, to components: inout [String]) {
        guard let value else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !components.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        components.append(trimmed)
    }

    private static func firstNonempty(_ values: String?...) -> String? {
        values.lazy.compactMap { value in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }.first
    }
}
