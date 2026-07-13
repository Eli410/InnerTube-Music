import Foundation

enum LyricsPrecision: String, Codable {
    case word
    case mixed
    case line

    var label: String {
        switch self {
        case .word: "WORD SYNC"
        case .mixed: "WORD + LINE"
        case .line: "LINE SYNC"
        }
    }
}

struct SyncedLyricWord: Codable, Hashable {
    let text: String
    let startTime: Double
    let endTime: Double
}

struct SyncedLyricLine: Codable, Hashable {
    let text: String
    let startTime: Double
    let endTime: Double
    let words: [SyncedLyricWord]

    func activeWordIndex(at time: Double) -> Int? {
        guard !words.isEmpty, time >= startTime, time < endTime else { return nil }
        return words.firstIndex(where: { time >= $0.startTime && time < $0.endTime })
    }
}

struct SyncedLyrics: Codable, Hashable {
    let lines: [SyncedLyricLine]
    let precision: LyricsPrecision
    let source: String
    let language: String?

    func activeLineIndex(at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        return lines.indices.reversed().first(where: {
            time >= lines[$0].startTime && time < lines[$0].endTime
        })
    }
}
