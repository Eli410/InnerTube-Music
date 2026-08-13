import Foundation

struct ListeningRecord: Identifiable, Codable, Equatable {
    var track: Track
    var listenCount: Int
    var preferenceScore: Double
    let firstListenedAt: Date
    var lastListenedAt: Date

    var id: String { track.id }

    /// Passive continuation is still a listen, but it should not carry the
    /// same taste signal as a song the listener deliberately chose.
    var contributesToTasteProfile: Bool { preferenceScore >= 0.75 }

    init(
        track: Track,
        listenCount: Int,
        preferenceScore: Double? = nil,
        firstListenedAt: Date,
        lastListenedAt: Date
    ) {
        self.track = track
        self.listenCount = listenCount
        self.preferenceScore = preferenceScore ?? Double(listenCount)
        self.firstListenedAt = firstListenedAt
        self.lastListenedAt = lastListenedAt
    }

    private enum CodingKeys: String, CodingKey {
        case track
        case listenCount
        case preferenceScore
        case firstListenedAt
        case lastListenedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        track = try container.decode(Track.self, forKey: .track)
        listenCount = try container.decode(Int.self, forKey: .listenCount)
        preferenceScore = try container.decodeIfPresent(
            Double.self,
            forKey: .preferenceScore
        ) ?? Double(listenCount)
        firstListenedAt = try container.decode(Date.self, forKey: .firstListenedAt)
        lastListenedAt = try container.decode(Date.self, forKey: .lastListenedAt)
    }
}

struct ArtistListeningProfile: Identifiable, Equatable {
    let id: String
    let artistID: String?
    let name: String
    let artworkURL: String
    let listenCount: Int
    let tracks: [Track]

    var artwork: URL? {
        guard !artworkURL.isEmpty else { return nil }
        return URL(string: artworkURL)
    }
}

/// Tracks enough media-time progress to qualify one listen without allowing a
/// seek near the end of a song to count as playback.
struct ListeningSessionTracker {
    private(set) var trackID: String?
    private(set) var activePlaybackSeconds = 0.0
    private(set) var didQualify = false
    private var lastElapsed: Double?
    private var isSeeking = false

    mutating func begin(trackID: String) {
        self.trackID = trackID
        activePlaybackSeconds = 0
        didQualify = false
        lastElapsed = nil
        isSeeking = false
    }

    mutating func reset() {
        trackID = nil
        activePlaybackSeconds = 0
        didQualify = false
        lastElapsed = nil
        isSeeking = false
    }

    mutating func beginSeek() {
        isSeeking = true
        lastElapsed = nil
    }

    mutating func endSeek(at elapsed: Double) {
        isSeeking = false
        lastElapsed = elapsed.isFinite && elapsed >= 0 ? elapsed : nil
    }

    mutating func rebaseline() {
        isSeeking = false
        lastElapsed = nil
    }

    mutating func update(elapsed: Double, duration: Double, isPlaying: Bool) -> Bool {
        guard trackID != nil, elapsed.isFinite, elapsed >= 0 else { return false }
        defer { lastElapsed = elapsed }

        guard !didQualify, !isSeeking, isPlaying, let lastElapsed else { return false }
        let delta = elapsed - lastElapsed

        // All app-initiated seeks explicitly suspend sampling. Accept delayed
        // callbacks here so background playback and a busy main queue still
        // earn the time that actually advanced on the media timeline.
        guard delta > 0 else { return false }
        activePlaybackSeconds += delta

        guard activePlaybackSeconds >= Self.qualificationThreshold(duration: duration) else {
            return false
        }
        didQualify = true
        return true
    }

    mutating func finish(duration: Double) -> Bool {
        guard trackID != nil, !didQualify else { return false }
        let threshold = Self.qualificationThreshold(duration: duration)
        guard activePlaybackSeconds + 0.75 >= threshold else { return false }
        didQualify = true
        return true
    }

    static func qualificationThreshold(duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 30 }
        let normalThreshold = min(30, max(5, duration * 0.5))
        return min(normalThreshold, max(1, duration * 0.9))
    }
}

@MainActor
final class ListeningHistoryStore: ObservableObject {
    @Published private(set) var records: [ListeningRecord] = []
    @Published private(set) var revision = 0

    private let defaults: UserDefaults
    private let storageKey: String

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.eli.innertubemusic.listeningHistory.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        load()
    }

    var totalListenCount: Int {
        records.reduce(0) { $0 + $1.listenCount }
    }

    func recordListen(
        to track: Track,
        at date: Date = Date(),
        preferenceWeight: Double = 1
    ) {
        let normalizedPreferenceWeight = preferenceWeight.isFinite
            ? min(max(preferenceWeight, 0), 1)
            : 0
        if let index = records.firstIndex(where: { $0.track.id == track.id }) {
            records[index].track = track
            records[index].listenCount += 1
            records[index].preferenceScore += normalizedPreferenceWeight
            records[index].lastListenedAt = date
        } else {
            records.append(ListeningRecord(
                track: track,
                listenCount: 1,
                preferenceScore: normalizedPreferenceWeight,
                firstListenedAt: date,
                lastListenedAt: date
            ))
        }

        records.sort(by: Self.recentSort)
        revision &+= 1
        persist()
    }

    func topRecords(limit: Int = 20) -> [ListeningRecord] {
        guard limit > 0 else { return [] }
        return Array(records.sorted(by: Self.topSort).prefix(limit))
    }

    func recentRecords(limit: Int = 12) -> [ListeningRecord] {
        guard limit > 0 else { return [] }
        return Array(records.sorted(by: Self.recentSort).prefix(limit))
    }

    /// A changing rotation rather than a lifetime leaderboard. Recent intent
    /// is the strongest signal, while repeated listening is logarithmic and
    /// fades with time so an old hit cannot permanently lock the list.
    func rotationRecords(limit: Int = 20, now: Date = Date()) -> [ListeningRecord] {
        Self.rotationRecords(from: records, limit: limit, now: now)
    }

    nonisolated static func rotationRecords(
        from records: [ListeningRecord],
        limit: Int = 20,
        now: Date = Date()
    ) -> [ListeningRecord] {
        guard limit > 0 else { return [] }
        let eligible = records.filter {
            $0.contributesToTasteProfile && $0.preferenceScore.isFinite
        }
        guard !eligible.isEmpty else { return [] }

        let maximumPreferenceScore = eligible.map(\.preferenceScore).max() ?? 1
        let frequencyDenominator = log1p(max(maximumPreferenceScore, 1))
        let ranked = eligible.sorted { left, right in
            let leftScore = rotationScore(
                for: left,
                now: now,
                frequencyDenominator: frequencyDenominator
            )
            let rightScore = rotationScore(
                for: right,
                now: now,
                frequencyDenominator: frequencyDenominator
            )
            if leftScore != rightScore { return leftScore > rightScore }
            if left.lastListenedAt != right.lastListenedAt {
                return left.lastListenedAt > right.lastListenedAt
            }
            return left.track.id < right.track.id
        }

        var selected: [ListeningRecord] = []
        var deferred: [ListeningRecord] = []
        var artistCounts: [String: Int] = [:]
        for record in ranked {
            let artistKey = primaryArtistKey(for: record.track)
            if artistCounts[artistKey, default: 0] < 2 {
                selected.append(record)
                artistCounts[artistKey, default: 0] += 1
            } else {
                deferred.append(record)
            }
            if selected.count == limit { return selected }
        }

        selected.append(contentsOf: deferred.prefix(limit - selected.count))
        return selected
    }

    func artistProfiles(limit: Int = 8) -> [ArtistListeningProfile] {
        guard limit > 0 else { return [] }

        struct Builder {
            var artistID: String?
            var name: String
            var artworkURL: String
            var listenCount = 0
            var trackRecords: [ListeningRecord] = []
        }

        let recordIdentities = records.filter(\.contributesToTasteProfile).map { record in
            (record, Self.artistIdentities(for: record.track))
        }
        var stableArtistIDsByNameKey: [String: Set<String>] = [:]
        for (_, identities) in recordIdentities {
            for identity in identities {
                guard let artistID = identity.artistID else { continue }
                let nameKey = Self.normalizedArtistKey(identity.name)
                guard !nameKey.isEmpty else { continue }
                stableArtistIDsByNameKey[nameKey, default: []].insert(artistID)
            }
        }

        var builders: [String: Builder] = [:]
        for (record, identities) in recordIdentities {
            var seenArtistKeys = Set<String>()
            for identity in identities {
                let nameKey = Self.normalizedArtistKey(identity.name)
                let inferredArtistID: String?
                if identity.artistID == nil,
                   let matchingIDs = stableArtistIDsByNameKey[nameKey],
                   matchingIDs.count == 1 {
                    inferredArtistID = matchingIDs.first
                } else {
                    inferredArtistID = nil
                }
                let artistID = identity.artistID ?? inferredArtistID
                let key = artistID.map { "id:\($0)" } ?? identity.key
                guard seenArtistKeys.insert(key).inserted else { continue }

                var builder = builders[key] ?? Builder(
                    artistID: artistID,
                    name: identity.name,
                    artworkURL: identity.artworkURL.isEmpty
                        ? record.track.artworkURL
                        : identity.artworkURL
                )
                builder.listenCount += record.listenCount
                builder.trackRecords.append(record)
                if builder.artworkURL.isEmpty {
                    builder.artworkURL = record.track.artworkURL
                }
                builders[key] = builder
            }
        }

        let profiles = builders.map { key, builder in
            ArtistListeningProfile(
                id: key,
                artistID: builder.artistID,
                name: builder.name,
                artworkURL: builder.artworkURL,
                listenCount: builder.listenCount,
                tracks: builder.trackRecords
                    .sorted(by: Self.topSort)
                    .map(\.track)
            )
        }
        return Array(profiles.sorted { left, right in
            if left.listenCount != right.listenCount {
                return left.listenCount > right.listenCount
            }
            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }.prefix(limit))
    }

    func weightedProfileTracks(maximumRecordCount: Int = 20) -> [Track] {
        rotationRecords(limit: maximumRecordCount).map(\.track)
    }

    nonisolated static func artistKeys(for track: Track) -> Set<String> {
        var keys = Set<String>()
        for identity in artistIdentities(for: track) {
            keys.insert(identity.key)
            let nameKey = normalizedArtistKey(identity.name)
            if !nameKey.isEmpty { keys.insert(nameKey) }
        }
        return keys
    }

    private struct ArtistIdentity {
        let key: String
        let artistID: String?
        let name: String
        let artworkURL: String
    }

    nonisolated private static func artistIdentities(for track: Track) -> [ArtistIdentity] {
        let credits = (track.artistCredits ?? []).filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !credits.isEmpty {
            var seen = Set<String>()
            return credits.compactMap { credit in
                let name = credit.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = credit.id.flatMap { $0.isEmpty ? nil : "id:\($0)" }
                    ?? normalizedArtistKey(name)
                guard !key.isEmpty, seen.insert(key).inserted else { return nil }
                return ArtistIdentity(
                    key: key,
                    artistID: credit.id.flatMap { $0.isEmpty ? nil : $0 },
                    name: name,
                    artworkURL: credit.artworkURL ?? ""
                )
            }
        }

        let name = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        let artistID = track.artistIDs?.first.flatMap { $0.isEmpty ? nil : $0 }
        let key = artistID.map { "id:\($0)" } ?? normalizedArtistKey(name)
        return [ArtistIdentity(
            key: key,
            artistID: artistID,
            name: name,
            artworkURL: track.artworkURL
        )]
    }

    nonisolated private static func normalizedArtistKey(_ name: String) -> String {
        let normalized = name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return normalized.isEmpty ? "" : "name:\(normalized)"
    }

    nonisolated private static func primaryArtistKey(for track: Track) -> String {
        guard let identity = artistIdentities(for: track).first else {
            return "track:\(track.id)"
        }
        let nameKey = normalizedArtistKey(identity.name)
        return nameKey.isEmpty ? identity.key : nameKey
    }

    nonisolated private static func rotationScore(
        for record: ListeningRecord,
        now: Date,
        frequencyDenominator: Double
    ) -> Double {
        let age = max(now.timeIntervalSince(record.lastListenedAt), 0)
        let ageInDays = age / (24 * 60 * 60)
        let recency = pow(0.5, ageInDays / 30)
        let frequency = frequencyDenominator > 0
            ? log1p(max(record.preferenceScore, 0)) / frequencyDenominator
            : 0
        return recency * 0.72 + frequency * 0.28
    }

    private static func topSort(_ left: ListeningRecord, _ right: ListeningRecord) -> Bool {
        if left.listenCount != right.listenCount {
            return left.listenCount > right.listenCount
        }
        if left.lastListenedAt != right.lastListenedAt {
            return left.lastListenedAt > right.lastListenedAt
        }
        return left.track.id < right.track.id
    }

    private static func recentSort(_ left: ListeningRecord, _ right: ListeningRecord) -> Bool {
        if left.lastListenedAt != right.lastListenedAt {
            return left.lastListenedAt > right.lastListenedAt
        }
        return left.track.id < right.track.id
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        let decoded: [ListeningRecord]
        do {
            decoded = try JSONDecoder().decode([ListeningRecord].self, from: data)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Listening History",
                message: "Unable to load listening history."
            )
            return
        }
        records = decoded
            .filter { $0.listenCount > 0 && !$0.track.id.isEmpty }
            .sorted(by: Self.recentSort)
    }

    private func persist() {
        do {
            defaults.set(try JSONEncoder().encode(records), forKey: storageKey)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Listening History",
                message: "Unable to save listening history."
            )
        }
    }
}
