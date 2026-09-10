import Foundation

enum WatchCompanionProtocol {
    static let version = 1
    static let maximumQueryLength = 200
    static let maximumTracksPerMix = 8

    static let commandKey = "com.eli.innertubemusic.watch.command.v1"
    static let responseKey = "com.eli.innertubemusic.watch.response.v1"
    static let stateKey = "com.eli.innertubemusic.watch.state.v1"
    static let errorKey = "com.eli.innertubemusic.watch.error.v1"

    static func message<T: Encodable>(
        _ value: T,
        key: String,
        encoder: JSONEncoder = JSONEncoder()
    ) throws -> [String: Any] {
        [key: try encoder.encode(value)]
    }

    static func value<T: Decodable>(
        _ type: T.Type,
        from message: [String: Any],
        key: String,
        decoder: JSONDecoder = JSONDecoder()
    ) throws -> T {
        guard let data = message[key] as? Data else {
            throw WatchCompanionMessageError.missingPayload(key)
        }
        return try decoder.decode(type, from: data)
    }

    static func normalizedSearchQuery(_ query: String) -> String? {
        let normalized = query
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        return String(normalized.prefix(maximumQueryLength))
    }
}

enum WatchCompanionMessageError: LocalizedError, Equatable {
    case missingPayload(String)
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case .missingPayload:
            "The companion message is incomplete."
        case .unsupportedVersion:
            "The iPhone and Apple Watch apps need to be updated together."
        }
    }
}

struct WatchCompanionTrack: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let duration: Double
}

enum WatchCompanionPlaybackStatus: String, Codable, Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case failed
}

struct WatchCompanionPlayback: Codable, Equatable, Sendable {
    let trackID: String?
    let status: WatchCompanionPlaybackStatus
    let elapsed: Double
    let duration: Double
    let sampledAt: Date

    func elapsed(at date: Date) -> Double {
        let base = elapsed.isFinite ? max(elapsed, 0) : 0
        let advanced = status == .playing
            ? base + max(date.timeIntervalSince(sampledAt), 0)
            : base
        let maximum = duration.isFinite ? max(duration, 0) : 0
        return min(max(advanced, 0), maximum > 0 ? maximum : advanced)
    }
}

enum WatchCompanionMixKind: String, Codable, CaseIterable, Equatable, Sendable {
    case favorites
    case familiar
    case rotation
    case recent
    case discovery

    var title: String {
        switch self {
        case .favorites: "Favorites Mix"
        case .familiar: "More From Your Artists"
        case .rotation: "Your Rotation"
        case .recent: "Recently Played"
        case .discovery: "Discovery Mix"
        }
    }

    var summary: String {
        switch self {
        case .favorites: "Saved songs ready for another listen"
        case .familiar: "Familiar voices, different songs"
        case .rotation: "Played songs rotate out to make room for others"
        case .recent: "Jump back into your latest listens"
        case .discovery: "Fresh picks for something new"
        }
    }

    var symbolName: String {
        switch self {
        case .favorites: "heart.fill"
        case .familiar: "person.2.fill"
        case .rotation: "arrow.triangle.2.circlepath"
        case .recent: "clock.fill"
        case .discovery: "sparkles"
        }
    }
}

struct WatchCompanionMix: Codable, Equatable, Identifiable, Sendable {
    let kind: WatchCompanionMixKind
    let tracks: [WatchCompanionTrack]
    let totalTrackCount: Int

    var id: WatchCompanionMixKind { kind }
}

/// Keeps the Apple Watch Home ordering aligned with CarPlay without exposing
/// phone-owned Track values to the watch target.
enum WatchCompanionHomePlan {
    static func orderedKinds(
        rotationCount: Int,
        recentCount: Int,
        favoriteCount: Int,
        familiarCount: Int,
        discoveryCount: Int
    ) -> [WatchCompanionMixKind] {
        let counts: [WatchCompanionMixKind: Int] = [
            .favorites: favoriteCount,
            .familiar: familiarCount,
            .rotation: rotationCount,
            .recent: recentCount,
            .discovery: discoveryCount
        ]
        let candidates: [WatchCompanionMixKind] = rotationCount > 0
            ? [.familiar, .rotation, .recent, .discovery]
            : [.favorites, .familiar]
        return candidates.filter { counts[$0, default: 0] > 0 }
    }
}

struct WatchCompanionState: Codable, Equatable, Sendable {
    let version: Int
    let phoneProcessID: UUID
    let phoneProcessGeneration: UInt64
    let sequence: UInt64
    let canControlPlayback: Bool
    let track: WatchCompanionTrack?
    let artworkData: Data?
    let playback: WatchCompanionPlayback
    let mixes: [WatchCompanionMix]
    let errorMessage: String?

    static let empty = WatchCompanionState(
        version: WatchCompanionProtocol.version,
        phoneProcessID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        phoneProcessGeneration: 0,
        sequence: 0,
        canControlPlayback: false,
        track: nil,
        artworkData: nil,
        playback: WatchCompanionPlayback(
            trackID: nil,
            status: .idle,
            elapsed: 0,
            duration: 0,
            sampledAt: .distantPast
        ),
        mixes: [],
        errorMessage: nil
    )
}

enum WatchCompanionCommandKind: String, Codable, Equatable, Sendable {
    case requestSnapshot
    case setPlaying
    case seek
    case next
    case previous
    case playMix
    case playMixTrack
    case searchAndPlay
}

struct WatchCompanionCommand: Codable, Equatable, Sendable {
    let version: Int
    let id: UUID
    let kind: WatchCompanionCommandKind
    let isPlaying: Bool?
    let position: Double?
    let mixKind: WatchCompanionMixKind?
    let trackID: String?
    let query: String?

    init(
        kind: WatchCompanionCommandKind,
        isPlaying: Bool? = nil,
        position: Double? = nil,
        mixKind: WatchCompanionMixKind? = nil,
        trackID: String? = nil,
        query: String? = nil,
        id: UUID = UUID()
    ) {
        version = WatchCompanionProtocol.version
        self.id = id
        self.kind = kind
        self.isPlaying = isPlaying
        self.position = position
        self.mixKind = mixKind
        self.trackID = trackID
        self.query = query
    }
}

struct WatchCompanionResponse: Codable, Equatable, Sendable {
    let version: Int
    let commandID: UUID
    let accepted: Bool
    let message: String?
    let state: WatchCompanionState?

    init(
        commandID: UUID,
        accepted: Bool,
        message: String? = nil,
        state: WatchCompanionState? = nil
    ) {
        version = WatchCompanionProtocol.version
        self.commandID = commandID
        self.accepted = accepted
        self.message = message
        self.state = state
    }
}
