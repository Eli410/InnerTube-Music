import Foundation

struct ShazamRequest: Codable, Identifiable, Equatable {
    let id: UUID
    let input: String
    let artist: String?

    init(input: String, artist: String? = nil, id: UUID = UUID()) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.count <= 2_048 else { throw ShazamImportError.missingSong }
        self.id = id
        self.input = input
        self.artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never turn an unrelated shared URL into a music search.
        if let url = Self.firstURL(in: input), !Self.isShazamURL(url) {
            throw ShazamImportError.unsupportedLink
        }
    }

    var url: URL? { Self.firstURL(in: input) }

    static func isShazamURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 || url.port == 80,
              let host = url.host?.lowercased() else { return false }
        if host == "shz.am" || host == "www.shz.am" { return url.path.count > 1 }
        guard host == "shazam.com" || host == "www.shazam.com" else { return false }
        let parts = url.pathComponents
        return parts.indices.contains { index in
            ["song", "track"].contains(parts[index]) && index + 1 < parts.count
                && !parts[index + 1].isEmpty && parts[index + 1].allSatisfy(\.isNumber)
        }
    }

    private static func firstURL(in text: String) -> URL? {
        // NSDataDetector can interpret a URL containing user info as an email
        // address, so validate explicit URLs before using its share-text parser.
        if !text.contains(where: \.isWhitespace), text.contains("://"), let url = URL(string: text) {
            return url
        }
        guard text.contains("://") || text.localizedCaseInsensitiveContains("www.") else { return nil }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }
}

enum ShazamImportError: LocalizedError {
    case missingSong, unsupportedLink, missingMetadata, unavailableContainer, noResults, playbackUnavailable, searchTimedOut

    var errorDescription: String? {
        switch self {
        case .missingSong: "Enter a song title or share a Shazam song link."
        case .unsupportedLink: "Share a song link from Shazam, or enter the song title and artist."
        case .missingMetadata: "Couldn't read this Shazam song. Enter its title and artist to search instead."
        case .unavailableContainer: "Couldn't save the shared song. Check the app's App Group signing configuration."
        case .noResults: "No songs found on YouTube Music. Try editing the title and artist."
        case .playbackUnavailable: "Playback is moving between devices. Try again in a moment."
        case .searchTimedOut: "YouTube Music took too long to respond. Try again."
        }
    }
}

/// One atomic file per share avoids overwriting a song that hasn't been opened yet.
struct ShazamInbox {
    let directory: URL

    static func shared() throws -> Self {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.eli.innertubemusic"
        ) else { throw ShazamImportError.unavailableContainer }
        return Self(directory: container.appendingPathComponent("ShazamInbox", isDirectory: true))
    }

    func save(_ request: ShazamRequest) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(request).write(to: location(for: request.id), options: .atomic)
    }

    func next() throws -> ShazamRequest? {
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.creationDateKey]
        ).filter { $0.pathExtension == "json" }.sorted {
            let left = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return left == right ? $0.lastPathComponent < $1.lastPathComponent : left < right
        }
        for file in files {
            if let request = try? JSONDecoder().decode(ShazamRequest.self, from: Data(contentsOf: file)),
               (try? ShazamRequest(input: request.input, artist: request.artist)) != nil {
                return request
            }
            // A damaged share must not prevent later shares from being delivered.
            try? FileManager.default.removeItem(at: file)
        }
        return nil
    }

    func remove(_ id: UUID) throws {
        let file = location(for: id)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func location(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }
}
