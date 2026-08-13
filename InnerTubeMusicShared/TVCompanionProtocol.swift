import Foundation

enum TVCompanionProtocol {
    static let serviceName = "InnerTubeMusic-Companion"
    static let version = 1
    static let maximumFrameLength = 8 * 1_024 * 1_024
    static let maximumArtworkByteCount = 5 * 1_024 * 1_024
}

struct TVCompanionTrack: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let artworkURL: String?
    let duration: Double

    var artwork: URL? {
        guard let artworkURL, !artworkURL.isEmpty else { return nil }
        return URL(string: artworkURL)
    }
}

struct TVCompanionQueueItem: Codable, Equatable, Identifiable, Sendable {
    let track: TVCompanionTrack
    let isCurrent: Bool
    let isAutomix: Bool
    let canReorder: Bool

    var id: String { track.id }
}

enum TVCompanionPlaybackStatus: String, Codable, Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case failed
}

struct TVCompanionPlayback: Codable, Equatable, Sendable {
    let trackID: String?
    let status: TVCompanionPlaybackStatus
    let elapsed: Double
    let duration: Double
    let outputLatency: Double
}

struct TVCompanionState: Codable, Equatable, Sendable {
    let track: TVCompanionTrack?
    let playback: TVCompanionPlayback
    let queue: [TVCompanionQueueItem]
    let canShuffleQueue: Bool
    let errorMessage: String?
}

struct TVCompanionLyricWord: Codable, Equatable, Sendable {
    let text: String
    let startTime: Double
    let endTime: Double
}

struct TVCompanionLyricLine: Codable, Equatable, Identifiable, Sendable {
    let index: Int
    let text: String
    let startTime: Double
    let endTime: Double
    let words: [TVCompanionLyricWord]

    var id: Int { index }

    func activeWordIndex(at time: Double) -> Int? {
        guard time >= startTime, time < endTime else { return nil }
        return words.firstIndex { time >= $0.startTime && time < $0.endTime }
    }
}

struct TVCompanionLyrics: Codable, Equatable, Sendable {
    let lines: [TVCompanionLyricLine]
    let precision: String
    let source: String
    let language: String?

    func activeLineIndex(at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var lowerBound = lines.startIndex
        var upperBound = lines.endIndex
        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound) / 2
            if lines[midpoint].startTime <= time {
                lowerBound = midpoint + 1
            } else {
                upperBound = midpoint
            }
        }
        guard lowerBound > lines.startIndex else { return nil }
        let candidate = lines.index(before: lowerBound)
        return time < lines[candidate].endTime ? candidate : nil
    }
}

enum TVCompanionLyricsStatus: String, Codable, Equatable, Sendable {
    case loading
    case available
    case unavailable
    case failed
}

struct TVCompanionLyricsPayload: Codable, Equatable, Sendable {
    let trackID: String
    let status: TVCompanionLyricsStatus
    let lyrics: TVCompanionLyrics?
    let message: String?
}

struct TVCompanionArtworkPayload: Codable, Equatable, Sendable {
    let trackID: String
    let mimeType: String
    let data: Data
}

enum TVCompanionCommandKind: String, Codable, Equatable, Sendable {
    case requestSnapshot
    case setPlaying
    case seek
    case next
    case previous
    case playQueueTrack
    case removeQueueTrack
    case reorderQueueTrack
    case shuffleQueue
}

struct TVCompanionCommand: Codable, Equatable, Sendable {
    let id: UUID
    let kind: TVCompanionCommandKind
    let isPlaying: Bool?
    let position: Double?
    let trackID: String?
    let targetTrackID: String?

    init(
        kind: TVCompanionCommandKind,
        isPlaying: Bool? = nil,
        position: Double? = nil,
        trackID: String? = nil,
        targetTrackID: String? = nil
    ) {
        id = UUID()
        self.kind = kind
        self.isPlaying = isPlaying
        self.position = position
        self.trackID = trackID
        self.targetTrackID = targetTrackID
    }
}

enum TVCompanionMessageKind: String, Codable, Equatable, Sendable {
    case state
    case progress
    case lyrics
    case artwork
    case command
}

struct TVCompanionMessage: Codable, Equatable, Sendable {
    let version: Int
    let sequence: UInt64
    let kind: TVCompanionMessageKind
    let state: TVCompanionState?
    let progress: TVCompanionPlayback?
    let lyrics: TVCompanionLyricsPayload?
    let artwork: TVCompanionArtworkPayload?
    let command: TVCompanionCommand?

    static func state(_ value: TVCompanionState, sequence: UInt64) -> Self {
        Self(
            version: TVCompanionProtocol.version,
            sequence: sequence,
            kind: .state,
            state: value,
            progress: nil,
            lyrics: nil,
            artwork: nil,
            command: nil
        )
    }

    static func progress(_ value: TVCompanionPlayback, sequence: UInt64) -> Self {
        Self(
            version: TVCompanionProtocol.version,
            sequence: sequence,
            kind: .progress,
            state: nil,
            progress: value,
            lyrics: nil,
            artwork: nil,
            command: nil
        )
    }

    static func lyrics(_ value: TVCompanionLyricsPayload, sequence: UInt64) -> Self {
        Self(
            version: TVCompanionProtocol.version,
            sequence: sequence,
            kind: .lyrics,
            state: nil,
            progress: nil,
            lyrics: value,
            artwork: nil,
            command: nil
        )
    }

    static func artwork(_ value: TVCompanionArtworkPayload, sequence: UInt64) -> Self {
        Self(
            version: TVCompanionProtocol.version,
            sequence: sequence,
            kind: .artwork,
            state: nil,
            progress: nil,
            lyrics: nil,
            artwork: value,
            command: nil
        )
    }

    static func command(_ value: TVCompanionCommand) -> Self {
        Self(
            version: TVCompanionProtocol.version,
            sequence: 0,
            kind: .command,
            state: nil,
            progress: nil,
            lyrics: nil,
            artwork: nil,
            command: value
        )
    }
}

enum TVCompanionFrameError: Error, Equatable {
    case frameTooLarge(Int)
}

struct TVCompanionFrameDecoder {
    private(set) var bufferedByteCount = 0
    private var buffer = Data()

    mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        bufferedByteCount = buffer.count
        var payloads: [Data] = []

        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(0) { partial, byte in
                (partial << 8) | Int(byte)
            }
            guard length <= TVCompanionProtocol.maximumFrameLength else {
                throw TVCompanionFrameError.frameTooLarge(length)
            }
            guard buffer.count >= 4 + length else { break }
            payloads.append(buffer.subdata(in: 4..<(4 + length)))
            buffer.removeSubrange(0..<(4 + length))
        }

        bufferedByteCount = buffer.count
        return payloads
    }

    static func frame(_ payload: Data) throws -> Data {
        guard payload.count <= TVCompanionProtocol.maximumFrameLength else {
            throw TVCompanionFrameError.frameTooLarge(payload.count)
        }
        var length = UInt32(payload.count).bigEndian
        var result = Data(bytes: &length, count: MemoryLayout<UInt32>.size)
        result.append(payload)
        return result
    }
}
