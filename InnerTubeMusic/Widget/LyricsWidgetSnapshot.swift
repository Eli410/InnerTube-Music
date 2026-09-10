import Foundation

enum NowPlayingDeepLink {
    private static let scheme = "innertubemusic"
    private static let host = "now-playing"

    static let url = URL(string: "\(scheme)://\(host)")!

    static func matches(_ candidate: URL) -> Bool {
        guard let components = URLComponents(
            url: candidate,
            resolvingAgainstBaseURL: false
        ) else { return false }

        return components.scheme?.lowercased() == scheme &&
            components.host?.lowercased() == host &&
            components.user == nil &&
            components.password == nil &&
            components.port == nil &&
            (components.path.isEmpty || components.path == "/") &&
            components.query == nil &&
            components.fragment == nil
    }
}

struct LyricsWidgetSnapshot: Codable, Equatable {
    static let schemaVersion = 2
    static let appGroupIdentifier = "group.com.eli.innertubemusic"
    static let widgetKind = "InnerTubeMusicLyricsWidget"
    static let freshnessLifetime: TimeInterval = 5 * 60
    static let maximumPlayingLifetime: TimeInterval = 2 * 60 * 60

    enum Phase: String, Codable {
        case idle
        case loading
        case available
        case unavailable
        case failed
    }

    struct TrackMetadata: Codable, Equatable {
        let title: String
        let artist: String
        let artworkURL: String?
    }

    struct Cue: Codable, Equatable {
        let text: String
        let startTime: Double
        let endTime: Double

        init?(text: String, startTime: Double, endTime: Double) {
            guard let text = Self.normalized(text),
                  startTime.isFinite,
                  endTime.isFinite else { return nil }
            let clampedStart = max(startTime, 0)
            let clampedEnd = max(endTime, 0)
            guard clampedEnd > clampedStart else { return nil }
            self.text = text
            self.startTime = clampedStart
            self.endTime = clampedEnd
        }

        private static func normalized(_ value: String) -> String? {
            let collapsed = value
                .split(whereSeparator: \Character.isWhitespace)
                .joined(separator: " ")
            guard !collapsed.isEmpty else { return nil }
            return String(collapsed.prefix(280))
        }
    }

    let version: Int
    let phase: Phase
    let trackID: String?
    let track: TrackMetadata?
    let isPlaying: Bool
    let isLoading: Bool
    let updatedAt: Date
    let anchorDate: Date
    let anchorElapsed: Double
    let duration: Double
    let cues: [Cue]

    init(
        phase: Phase,
        trackID: String?,
        track: TrackMetadata? = nil,
        isPlaying: Bool,
        isLoading: Bool,
        updatedAt: Date? = nil,
        anchorDate: Date,
        anchorElapsed: Double,
        duration: Double,
        cues: [Cue]
    ) {
        version = Self.schemaVersion
        self.phase = phase
        self.trackID = trackID
        self.track = track
        self.isPlaying = isPlaying
        self.isLoading = isLoading
        self.updatedAt = updatedAt ?? anchorDate
        self.anchorDate = anchorDate
        self.anchorElapsed = anchorElapsed.isFinite ? max(anchorElapsed, 0) : 0
        self.duration = duration.isFinite ? max(duration, 0) : 0
        self.cues = cues.sorted { lhs, rhs in
            if lhs.startTime == rhs.startTime {
                return lhs.endTime < rhs.endTime
            }
            return lhs.startTime < rhs.startTime
        }
    }

    static func idle(at date: Date = Date()) -> LyricsWidgetSnapshot {
        LyricsWidgetSnapshot(
            phase: .idle,
            trackID: nil,
            track: nil,
            isPlaying: false,
            isLoading: false,
            updatedAt: date,
            anchorDate: date,
            anchorElapsed: 0,
            duration: 0,
            cues: []
        )
    }

    func elapsed(at date: Date) -> Double {
        let advanced = isPlaying
            ? anchorElapsed + max(date.timeIntervalSince(anchorDate), 0)
            : anchorElapsed
        guard duration > 0 else { return max(advanced, 0) }
        return min(max(advanced, 0), duration)
    }

    func presentation(at date: Date) -> LyricsWidgetPresentation {
        guard version == Self.schemaVersion, isFresh(at: date) else {
            return LyricsWidgetPresentation(phase: .idle)
        }

        guard phase == .available, !cues.isEmpty else {
            return LyricsWidgetPresentation(phase: phase, track: track)
        }

        let elapsed = elapsed(at: date)
        if duration > 0, elapsed >= max(duration - 0.05, 0) {
            return LyricsWidgetPresentation(phase: .available, track: track)
        }

        let nextIndex = firstCueIndex(startingAfter: elapsed)
        let latestIndex: Int?
        if nextIndex > cues.startIndex {
            latestIndex = cues.index(before: nextIndex)
        } else {
            latestIndex = nil
        }

        let activeIndex = latestIndex.flatMap { index in
            elapsed < cues[index].endTime ? index : nil
        }

        let upcomingIndex: Int?
        if let activeIndex {
            let candidate = cues.index(after: activeIndex)
            upcomingIndex = candidate < cues.endIndex ? candidate : nil
        } else {
            upcomingIndex = nextIndex < cues.endIndex ? nextIndex : nil
        }

        let previousIndex: Int?
        if let activeIndex {
            previousIndex = activeIndex > cues.startIndex
                ? cues.index(before: activeIndex)
                : nil
        } else {
            previousIndex = latestIndex
        }

        let previousCue = previousIndex.map(presentedCue(at:))
        let currentCue = activeIndex.map(presentedCue(at:))
        let upcomingLimit = currentCue == nil ? 3 : 2
        let upcomingCues: [LyricsWidgetPresentedCue]
        if let upcomingIndex {
            let endIndex = min(upcomingIndex + upcomingLimit, cues.endIndex)
            upcomingCues = (upcomingIndex..<endIndex).map(presentedCue(at:))
        } else {
            upcomingCues = []
        }

        return LyricsWidgetPresentation(
            phase: .available,
            track: track,
            previousCue: previousCue,
            currentCue: currentCue,
            upcomingCues: upcomingCues
        )
    }

    func futureChangeDates(after date: Date, limit: Int = 120) -> [Date] {
        guard phase == .available,
              isPlaying,
              isFresh(at: date),
              !cues.isEmpty,
              limit > 0 else { return [] }

        let elapsed = elapsed(at: date)
        var elapsedBoundaries: [Double] = []
        elapsedBoundaries.reserveCapacity(min(cues.count * 2, limit * 2))

        for cue in cues {
            if cue.startTime > elapsed {
                elapsedBoundaries.append(cue.startTime)
            }
            if cue.endTime > elapsed {
                elapsedBoundaries.append(cue.endTime)
            }
        }
        elapsedBoundaries.sort()

        var dates: [Date] = []
        dates.reserveCapacity(min(elapsedBoundaries.count, limit))
        var lastDate: Date?
        for boundary in elapsedBoundaries {
            if dates.count >= limit { break }
            let boundaryDate = anchorDate.addingTimeInterval(boundary - anchorElapsed)
            guard boundaryDate.timeIntervalSince(date) > 0.05 else { continue }
            if let lastDate, boundaryDate.timeIntervalSince(lastDate) < 0.05 {
                continue
            }
            dates.append(boundaryDate)
            lastDate = boundaryDate
        }
        return dates
    }

    func isFresh(at date: Date) -> Bool {
        guard version == Self.schemaVersion else { return false }
        return date <= expirationDate && date >= updatedAt.addingTimeInterval(-60)
    }

    var expirationDate: Date {
        if isPlaying, duration > 0 {
            let remaining = max(duration - anchorElapsed, 0)
            let expectedPlaybackEnd = anchorDate.addingTimeInterval(remaining + 5)
            let maximumEnd = updatedAt.addingTimeInterval(Self.maximumPlayingLifetime)
            return min(expectedPlaybackEnd, maximumEnd)
        }
        return updatedAt.addingTimeInterval(Self.freshnessLifetime)
    }

    private func firstCueIndex(startingAfter time: Double) -> Int {
        var lowerBound = cues.startIndex
        var upperBound = cues.endIndex
        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound) / 2
            if cues[midpoint].startTime <= time {
                lowerBound = midpoint + 1
            } else {
                upperBound = midpoint
            }
        }
        return lowerBound
    }

    private func presentedCue(at index: Int) -> LyricsWidgetPresentedCue {
        let cue = cues[index]
        return LyricsWidgetPresentedCue(
            id: LyricsWidgetPresentedCue.ID(
                trackID: trackID,
                ordinal: index,
                startTime: cue.startTime
            ),
            text: cue.text
        )
    }
}

struct LyricsWidgetPresentedCue: Equatable, Identifiable {
    struct ID: Hashable {
        let trackID: String?
        let ordinal: Int
        let startTime: Double
    }

    let id: ID
    let text: String
}

struct LyricsWidgetPresentation: Equatable {
    static let visibleSlotCount = 3

    let phase: LyricsWidgetSnapshot.Phase
    let track: LyricsWidgetSnapshot.TrackMetadata?
    let previousCue: LyricsWidgetPresentedCue?
    let currentCue: LyricsWidgetPresentedCue?
    let upcomingCues: [LyricsWidgetPresentedCue]

    init(
        phase: LyricsWidgetSnapshot.Phase,
        track: LyricsWidgetSnapshot.TrackMetadata? = nil,
        previousCue: LyricsWidgetPresentedCue? = nil,
        currentCue: LyricsWidgetPresentedCue? = nil,
        upcomingCues: [LyricsWidgetPresentedCue] = []
    ) {
        self.phase = phase
        self.track = track
        self.previousCue = previousCue
        self.currentCue = currentCue
        self.upcomingCues = upcomingCues
    }

    var visibleCues: [LyricsWidgetPresentedCue] {
        visibleCueSlots.compactMap { $0 }
    }

    var visibleCueSlots: [LyricsWidgetPresentedCue?] {
        [previousCue, currentCue, upcomingCues.first]
    }

    var currentLine: String? {
        currentCue?.text
    }

    var nextLine: String? {
        upcomingCues.first?.text
    }
}

enum LyricsWidgetSnapshotStore {
    private static let filename = "lyrics-widget-snapshot-v2.json"

    static func load() -> LyricsWidgetSnapshot? {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(LyricsWidgetSnapshot.self, from: data)
    }

    static func save(_ snapshot: LyricsWidgetSnapshot) throws {
        guard let fileURL else { throw StoreError.sharedContainerUnavailable }
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    static func encoded(_ snapshot: LyricsWidgetSnapshot) throws -> Data {
        try encoder.encode(snapshot)
    }

    static func decoded(_ data: Data) throws -> LyricsWidgetSnapshot {
        try decoder.decode(LyricsWidgetSnapshot.self, from: data)
    }

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(
                forSecurityApplicationGroupIdentifier: LyricsWidgetSnapshot.appGroupIdentifier
            )?
            .appendingPathComponent(filename, isDirectory: false)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    enum StoreError: Error {
        case sharedContainerUnavailable
    }
}
