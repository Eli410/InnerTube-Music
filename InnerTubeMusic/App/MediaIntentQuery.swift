import Intents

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

    private static func append(_ value: String?, to components: inout [String]) {
        guard let value else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !components.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        components.append(trimmed)
    }
}
