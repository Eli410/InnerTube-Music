import Foundation

enum ChineseLyricsScript: String, CaseIterable, Identifiable {
    case simplified
    case traditional

    var id: Self { self }

    var shortLabel: String {
        switch self {
        case .simplified: "简体"
        case .traditional: "繁體"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .simplified: "Simplified Chinese"
        case .traditional: "Traditional Chinese"
        }
    }

    private var transform: StringTransform {
        switch self {
        case .simplified: StringTransform("Traditional-Simplified")
        case .traditional: StringTransform("Simplified-Traditional")
        }
    }

    func convert(_ text: String) -> String {
        text.applyingTransform(transform, reverse: false) ?? text
    }
}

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

    var containsChineseText: Bool {
        let languageCode = normalizedLanguageCode
        if ["zh", "cmn", "yue"].contains(languageCode) {
            return true
        }
        if ["ja", "ko"].contains(languageCode) {
            return false
        }

        let scalars = lines.lazy.flatMap { $0.text.unicodeScalars }
        var containsHan = false
        for scalar in scalars {
            if scalar.isKana {
                return false
            }
            if scalar.isHan {
                containsHan = true
            }
        }
        return containsHan
    }

    var inferredChineseScript: ChineseLyricsScript {
        let normalizedLanguage = language?
            .replacingOccurrences(of: "_", with: "-")
            .lowercased() ?? ""
        if normalizedLanguage.contains("hant")
            || normalizedLanguage.contains("-tw")
            || normalizedLanguage.contains("-hk")
            || normalizedLanguage.contains("-mo") {
            return .traditional
        }
        if normalizedLanguage.contains("hans")
            || normalizedLanguage.contains("-cn")
            || normalizedLanguage.contains("-sg") {
            return .simplified
        }

        let text = lines.map(\.text).joined(separator: "\n")
        let simplified = ChineseLyricsScript.simplified.convert(text)
        let traditional = ChineseLyricsScript.traditional.convert(text)
        if text == traditional, text != simplified {
            return .traditional
        }
        return .simplified
    }

    func converted(to script: ChineseLyricsScript) -> SyncedLyrics {
        guard containsChineseText else { return self }
        return SyncedLyrics(
            lines: lines.map { line in
                SyncedLyricLine(
                    text: script.convert(line.text),
                    startTime: line.startTime,
                    endTime: line.endTime,
                    words: line.words.map { word in
                        SyncedLyricWord(
                            text: script.convert(word.text),
                            startTime: word.startTime,
                            endTime: word.endTime
                        )
                    }
                )
            },
            precision: precision,
            source: source,
            language: language
        )
    }

    func activeLineIndex(at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        let nextIndex = firstLineIndex(startingAfter: time)
        guard nextIndex > lines.startIndex else { return nil }
        let candidate = lines.index(before: nextIndex)
        return time < lines[candidate].endTime ? candidate : nil
    }

    func previewLine(at time: Double) -> SyncedLyricLine? {
        if let activeIndex = activeLineIndex(at: time) {
            return lines[activeIndex]
        }
        let nextIndex = firstLineIndex(startingAfter: time)
        return nextIndex < lines.endIndex ? lines[nextIndex] : lines.last
    }

    /// Lyrics are normalized in timestamp order. A binary search avoids
    /// reverse-scanning the entire song on every word-highlight tick.
    private func firstLineIndex(startingAfter time: Double) -> Int {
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
        return lowerBound
    }

    private var normalizedLanguageCode: String {
        language?
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first?
            .lowercased() ?? ""
    }
}

struct LyricsSearchCandidate: Identifiable, Hashable {
    let id: Int
    let title: String
    let artist: String
    let lyrics: SyncedLyrics
}

private extension Unicode.Scalar {
    var isHan: Bool {
        switch value {
        case 0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0x20000...0x2FA1F,
             0x30000...0x323AF:
            true
        default:
            false
        }
    }

    var isKana: Bool {
        switch value {
        case 0x3040...0x30FF,
             0x31F0...0x31FF,
             0xFF66...0xFF9D,
             0x1B000...0x1B16F:
            true
        default:
            false
        }
    }
}
