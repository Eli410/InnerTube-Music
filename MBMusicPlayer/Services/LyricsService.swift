import Foundation

enum LyricsServiceError: LocalizedError {
    case invalidResponse
    case requestFailed(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The lyrics service returned an unexpected response."
        case .requestFailed(let status):
            status == 429
                ? "The lyrics service is busy. Please try again shortly."
                : "The lyrics request failed with HTTP status \(status)."
        }
    }
}

struct LyricsService {
    private static let endpoint = URL(string: "https://lrclib.net/api")!
    private static let userAgent = "MBMusicPlayer/1.0 (+https://github.com/Eli410/MB-MusicPlayer)"

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func lyrics(for track: Track) async throws -> SyncedLyrics? {
        guard track.duration.isFinite, track.duration >= 1 else { return nil }

        var fallbacks: [SyncedLyrics] = []
        let candidates = try await search(for: track)
        for candidate in rankedMatches(candidates, for: track) {
            let results = parsedLyrics(from: candidate, track: track)
            if let wordSynced = results.first(where: { $0.precision == .word }) {
                return wordSynced
            }
            fallbacks.append(contentsOf: results)
        }

        if let mixed = fallbacks.first(where: { $0.precision == .mixed }) { return mixed }
        if let line = fallbacks.first(where: { $0.precision == .line }) { return line }
        return nil
    }

    private func search(for track: Track) async throws -> [LRCLIBRecord] {
        var components = URLComponents(
            url: Self.endpoint.appendingPathComponent("search"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]

        let (data, response) = try await request(components.url!)
        guard (200...299).contains(response.statusCode) else {
            throw LyricsServiceError.requestFailed(response.statusCode)
        }
        return try JSONDecoder().decode([LRCLIBRecord].self, from: data)
    }

    private func request(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw LyricsServiceError.invalidResponse
        }
        return (data, http)
    }

    private func rankedMatches(_ records: [LRCLIBRecord], for track: Track) -> [LRCLIBRecord] {
        records
            .filter { record in
                guard !record.instrumental,
                      record.hasSyncedLyrics,
                      Self.normalizedTitle(record.trackName ?? record.name ?? "") == Self.normalizedTitle(track.title),
                      Self.artistMatches(record.artistName ?? "", track.artist),
                      let duration = record.duration else { return false }
                return abs(duration - track.duration) <= 3
            }
            .sorted {
                abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration)
            }
    }

    private func parsedLyrics(from record: LRCLIBRecord, track: Track) -> [SyncedLyrics] {
        guard !record.instrumental,
              record.hasSyncedLyrics,
              Self.normalizedTitle(record.trackName ?? record.name ?? "") == Self.normalizedTitle(track.title),
              Self.artistMatches(record.artistName ?? "", track.artist),
              record.duration.map({ abs($0 - track.duration) <= 3 }) ?? false else {
            return []
        }

        var results: [SyncedLyrics] = []
        if let lyricsfile = record.lyricsfile,
           let parsed = LyricsfileParser.parse(lyricsfile, trackDuration: track.duration) {
            results.append(parsed)
        }
        if let synced = record.syncedLyrics,
           let parsed = LRCParser.parse(synced, trackDuration: track.duration) {
            results.append(parsed)
        }
        return results.sorted { Self.precisionRank($0.precision) < Self.precisionRank($1.precision) }
    }

    private static func precisionRank(_ precision: LyricsPrecision) -> Int {
        switch precision {
        case .word: 0
        case .mixed: 1
        case .line: 2
        }
    }

    private static func normalizedTitle(_ value: String) -> String {
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let withoutYouTubeLabels = folded.replacingOccurrences(
            of: #"\s*[\(\[]\s*(official\s+)?(music\s+)?(audio|video|lyric\s+video|lyrics)\s*[\)\]]\s*$"#,
            with: "",
            options: .regularExpression
        )
        return normalizedWords(withoutYouTubeLabels)
    }

    private static func artistMatches(_ lhs: String, _ rhs: String) -> Bool {
        let left = artistParts(lhs)
        let right = artistParts(rhs)
        return !left.isEmpty && left == right
    }

    private static func artistParts(_ value: String) -> Set<String> {
        let separators = #"\s*(?:,|&|\band\b|\bfeat\.?\b|\bfeaturing\b|\bwith\b|\bx\b)\s*"#
        return Set(value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: try! NSRegularExpression(pattern: separators))
            .map(normalizedWords)
            .filter { !$0.isEmpty })
    }

    private static func normalizedWords(_ value: String) -> String {
        value.lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

private struct LRCLIBRecord: Decodable {
    let name: String?
    let trackName: String?
    let artistName: String?
    let duration: Double?
    let instrumental: Bool
    let syncedLyrics: String?
    let lyricsfile: String?

    var hasSyncedLyrics: Bool {
        lyricsfile?.contains("lines:") == true || !(syncedLyrics?.isEmpty ?? true)
    }
}

enum LyricsfileParser {
    private struct WordBuilder {
        var text: String?
        var start: Double?
        var end: Double?
    }

    private struct LineBuilder {
        var text: String?
        var start: Double?
        var end: Double?
        var words: [WordBuilder] = []
    }

    static func parse(_ value: String, trackDuration: Double) -> SyncedLyrics? {
        var builders: [LineBuilder] = []
        var currentLine: LineBuilder?
        var currentWord: WordBuilder?
        var inLines = false
        var inWords = false
        var lineIndent: Int?
        var wordIndent: Int?
        var offset = 0.0
        var language: String?

        func commitWord() {
            guard let word = currentWord else { return }
            currentLine?.words.append(word)
            currentWord = nil
        }

        func commitLine() {
            commitWord()
            guard let line = currentLine else { return }
            builders.append(line)
            currentLine = nil
            inWords = false
            wordIndent = nil
        }

        func applyLineField(_ field: String) {
            if field.hasPrefix("text:") {
                currentLine?.text = scalarValue(after: "text:", in: field)
            } else if field.hasPrefix("start_ms:") {
                currentLine?.start = numericValue(after: "start_ms:", in: field).map { $0 / 1_000 + offset }
            } else if field.hasPrefix("end_ms:") {
                currentLine?.end = numericValue(after: "end_ms:", in: field).map { $0 / 1_000 + offset }
            }
        }

        func applyWordField(_ field: String) {
            if field.hasPrefix("text:") {
                currentWord?.text = scalarValue(after: "text:", in: field)
            } else if field.hasPrefix("start_ms:") {
                currentWord?.start = numericValue(after: "start_ms:", in: field).map { $0 / 1_000 + offset }
            } else if field.hasPrefix("end_ms:") {
                currentWord?.end = numericValue(after: "end_ms:", in: field).map { $0 / 1_000 + offset }
            }
        }

        for rawLine in value.components(separatedBy: .newlines) {
            let indent = rawLine.prefix(while: { $0 == " " }).count
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if !inLines {
                if indent == 0, trimmed == "lines:" {
                    inLines = true
                } else if trimmed.hasPrefix("offset_ms:") {
                    offset = (numericValue(after: "offset_ms:", in: trimmed) ?? 0) / 1_000
                } else if trimmed.hasPrefix("language:") {
                    language = scalarValue(after: "language:", in: trimmed)
                }
                continue
            }

            if !trimmed.isEmpty, indent == 0 {
                commitLine()
                break
            }

            if trimmed == "-" || trimmed.hasPrefix("- ") {
                let field = trimmed == "-" ? "" : String(trimmed.dropFirst(2))
                if let existingLineIndent = lineIndent, indent <= existingLineIndent {
                    commitLine()
                    lineIndent = indent
                    currentLine = LineBuilder()
                    applyLineField(field)
                } else if lineIndent == nil {
                    lineIndent = indent
                    currentLine = LineBuilder()
                    applyLineField(field)
                } else if inWords {
                    commitWord()
                    wordIndent = indent
                    currentWord = WordBuilder()
                    applyWordField(field)
                }
                continue
            }

            guard currentLine != nil else { continue }
            if trimmed == "words:" {
                commitWord()
                inWords = true
                continue
            }

            if inWords, let expectedIndent = wordIndent, indent >= expectedIndent {
                applyWordField(trimmed)
            } else {
                applyLineField(trimmed)
            }
        }
        commitLine()

        let validBuilders = builders
            .filter { $0.start != nil && !($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
            .sorted { ($0.start ?? 0) < ($1.start ?? 0) }
        guard !validBuilders.isEmpty else { return nil }

        var lines: [SyncedLyricLine] = []
        for (index, builder) in validBuilders.enumerated() {
            guard let text = builder.text, let start = builder.start, start.isFinite, start >= 0 else { continue }
            let followingStart = index + 1 < validBuilders.count ? validBuilders[index + 1].start : nil
            let fallbackEnd = followingStart ?? (trackDuration > start ? trackDuration : start + 4)
            let explicitEnd = builder.end.flatMap { $0 > start ? $0 : nil }
            let end = max(explicitEnd ?? fallbackEnd, start + 0.05)
            let words = parsedWords(builder.words, lineText: text, lineStart: start, lineEnd: end)
            lines.append(SyncedLyricLine(text: text, startTime: start, endTime: end, words: words))
        }
        guard !lines.isEmpty else { return nil }
        let precision = precision(for: lines)
        return SyncedLyrics(lines: lines, precision: precision, source: "LRCLIB", language: language)
    }

    private static func parsedWords(
        _ builders: [WordBuilder],
        lineText: String,
        lineStart: Double,
        lineEnd: Double
    ) -> [SyncedLyricWord] {
        guard !builders.isEmpty,
              builders.allSatisfy({ $0.text != nil && $0.start != nil }) else { return [] }
        let valid = builders
        let combined = valid.compactMap(\.text).joined()
        guard comparableText(combined) == comparableText(lineText) else { return [] }

        var words: [SyncedLyricWord] = []
        for (index, builder) in valid.enumerated() {
            guard let text = builder.text, let start = builder.start,
                  start.isFinite, start >= lineStart - 0.1, start < lineEnd else { return [] }
            let followingStart = index + 1 < valid.count ? valid[index + 1].start : nil
            if let followingStart, followingStart <= start { return [] }
            let end = builder.end ?? followingStart ?? lineEnd
            guard end.isFinite, end > start, end <= lineEnd + 0.1,
                  followingStart.map({ end <= $0 + 0.1 }) ?? true else { return [] }
            words.append(SyncedLyricWord(text: text, startTime: start, endTime: end))
        }
        return words
    }

    private static func comparableText(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func precision(for lines: [SyncedLyricLine]) -> LyricsPrecision {
        let wordTimedCount = lines.filter { !$0.words.isEmpty }.count
        if wordTimedCount == 0 { return .line }
        return wordTimedCount == lines.count ? .word : .mixed
    }

    private static func numericValue(after key: String, in line: String) -> Double? {
        let raw = line.dropFirst(key.count)
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespaces)
        return Double(raw)
    }

    private static func scalarValue(after key: String, in line: String) -> String {
        let raw = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        guard raw.count >= 2 else { return raw }
        if raw.first == "\"", raw.last == "\"",
           let data = "[\(raw)]".data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            return decoded[0]
        }
        if raw.first == "'", raw.last == "'" {
            return String(raw.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return raw
    }
}

enum LRCParser {
    private static let lineTimeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:\.\d{1,3})?)\]"#)
    private static let wordTimeRegex = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:\.\d{1,3})?)>"#)
    private static let offsetRegex = try! NSRegularExpression(pattern: #"^\[offset:([+-]?\d+)\]\s*$"#, options: .caseInsensitive)

    private struct ParsedCue {
        let start: Double
        let text: String
        let timedFragments: [(start: Double, text: String)]
    }

    static func parse(_ value: String, trackDuration: Double) -> SyncedLyrics? {
        var parsed: [ParsedCue] = []
        var offset = 0.0
        for rawLine in value.components(separatedBy: .newlines) {
            let range = NSRange(rawLine.startIndex..., in: rawLine)
            if let match = offsetRegex.firstMatch(in: rawLine, range: range),
               let offsetRange = Range(match.range(at: 1), in: rawLine),
               let milliseconds = Double(rawLine[offsetRange]) {
                offset = milliseconds / 1_000
                continue
            }
            let timeMatches = lineTimeRegex.matches(in: rawLine, range: range)
            guard !timeMatches.isEmpty else { continue }
            let body = lineTimeRegex.stringByReplacingMatches(in: rawLine, range: range, withTemplate: "")
            let fragments = timedFragments(in: body)
            let text = wordTimeRegex.stringByReplacingMatches(
                in: body,
                range: NSRange(body.startIndex..., in: body),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            for match in timeMatches {
                if let start = timestamp(from: match, in: rawLine) {
                    parsed.append(ParsedCue(start: start, text: text, timedFragments: fragments))
                }
            }
        }

        parsed.sort { $0.start < $1.start }
        guard !parsed.isEmpty else { return nil }
        var lines: [SyncedLyricLine] = []
        for (index, cue) in parsed.enumerated() {
            let start = max(cue.start + offset, 0)
            let unboundedEnd = index + 1 < parsed.count
                ? parsed[index + 1].start + offset
                : (trackDuration > start ? trackDuration : start + 4)
            let end = max(unboundedEnd, start + 0.05)
            guard !cue.text.isEmpty else { continue }

            let fragments = cue.timedFragments.map { (start: $0.start + offset, text: $0.text) }
            let words = parsedWords(fragments, lineText: cue.text, lineStart: start, lineEnd: end)
            lines.append(SyncedLyricLine(text: cue.text, startTime: start, endTime: end, words: words))
        }

        guard !lines.isEmpty else { return nil }
        let wordTimedCount = lines.filter { !$0.words.isEmpty }.count
        let precision: LyricsPrecision = wordTimedCount == 0
            ? .line
            : (wordTimedCount == lines.count ? .word : .mixed)
        return SyncedLyrics(lines: lines, precision: precision, source: "LRCLIB", language: nil)
    }

    private static func parsedWords(
        _ fragments: [(start: Double, text: String)],
        lineText: String,
        lineStart: Double,
        lineEnd: Double
    ) -> [SyncedLyricWord] {
        guard !fragments.isEmpty,
              comparableText(fragments.map(\.text).joined()) == comparableText(lineText) else { return [] }

        var words: [SyncedLyricWord] = []
        for (index, fragment) in fragments.enumerated() {
            guard fragment.start.isFinite,
                  fragment.start >= lineStart - 0.1,
                  fragment.start < lineEnd else { return [] }
            let end = index + 1 < fragments.count ? fragments[index + 1].start : lineEnd
            guard end.isFinite, end > fragment.start, end <= lineEnd + 0.1 else { return [] }
            words.append(SyncedLyricWord(text: fragment.text, startTime: fragment.start, endTime: end))
        }
        return words
    }

    private static func comparableText(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func timedFragments(in body: String) -> [(start: Double, text: String)] {
        let range = NSRange(body.startIndex..., in: body)
        let matches = wordTimeRegex.matches(in: body, range: range)
        guard !matches.isEmpty else { return [] }
        return matches.enumerated().compactMap { index, match in
            guard let start = timestamp(from: match, in: body),
                  let matchRange = Range(match.range, in: body) else { return nil }
            let contentStart = matchRange.upperBound
            let contentEnd: String.Index
            if index + 1 < matches.count, let nextRange = Range(matches[index + 1].range, in: body) {
                contentEnd = nextRange.lowerBound
            } else {
                contentEnd = body.endIndex
            }
            let text = String(body[contentStart..<contentEnd])
            return text.isEmpty ? nil : (start, text)
        }
    }

    private static func timestamp(from match: NSTextCheckingResult, in value: String) -> Double? {
        guard match.numberOfRanges >= 3,
              let minuteRange = Range(match.range(at: 1), in: value),
              let secondRange = Range(match.range(at: 2), in: value),
              let minutes = Double(value[minuteRange]),
              let seconds = Double(value[secondRange]) else { return nil }
        return minutes * 60 + seconds
    }
}

private extension String {
    func components(separatedBy regex: NSRegularExpression) -> [String] {
        let matches = regex.matches(in: self, range: NSRange(startIndex..., in: self))
        var pieces: [String] = []
        var start = startIndex
        for match in matches {
            guard let range = Range(match.range, in: self) else { continue }
            pieces.append(String(self[start..<range.lowerBound]))
            start = range.upperBound
        }
        pieces.append(String(self[start...]))
        return pieces
    }
}
