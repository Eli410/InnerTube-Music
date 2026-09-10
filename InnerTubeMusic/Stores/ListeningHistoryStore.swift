import Foundation

struct ListeningRecord: Identifiable, Codable, Equatable {
    var track: Track
    var listenCount: Int
    var preferenceScore: Double
    let firstListenedAt: Date
    var lastListenedAt: Date
    var lastIntentionalListenedAt: Date?
    var lastRotationListenedAt: Date?

    var id: String { track.id }

    /// Passive continuation is still a listen, but only an explicit choice
    /// establishes taste. Generated plays cannot accumulate into intent.
    var contributesToTasteProfile: Bool { lastIntentionalListenedAt != nil }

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
        lastIntentionalListenedAt = self.preferenceScore >= 0.75
            ? lastListenedAt
            : nil
        lastRotationListenedAt = nil
    }

    init(
        track: Track,
        listenCount: Int,
        preferenceScore: Double,
        firstListenedAt: Date,
        lastListenedAt: Date,
        lastIntentionalListenedAt: Date?,
        lastRotationListenedAt: Date?
    ) {
        self.track = track
        self.listenCount = listenCount
        self.preferenceScore = preferenceScore
        self.firstListenedAt = firstListenedAt
        self.lastListenedAt = lastListenedAt
        self.lastIntentionalListenedAt = lastIntentionalListenedAt
        self.lastRotationListenedAt = lastRotationListenedAt
    }

    private enum CodingKeys: String, CodingKey {
        case track
        case listenCount
        case preferenceScore
        case firstListenedAt
        case lastListenedAt
        case lastIntentionalListenedAt
        case lastRotationListenedAt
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
        if container.contains(.lastIntentionalListenedAt) {
            lastIntentionalListenedAt = try container.decodeIfPresent(
                Date.self,
                forKey: .lastIntentionalListenedAt
            )
        } else {
            lastIntentionalListenedAt = preferenceScore >= 0.75 ? lastListenedAt : nil
        }
        lastRotationListenedAt = try container.decodeIfPresent(
            Date.self,
            forKey: .lastRotationListenedAt
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(track, forKey: .track)
        try container.encode(listenCount, forKey: .listenCount)
        try container.encode(preferenceScore, forKey: .preferenceScore)
        try container.encode(firstListenedAt, forKey: .firstListenedAt)
        try container.encode(lastListenedAt, forKey: .lastListenedAt)
        if let lastIntentionalListenedAt {
            try container.encode(lastIntentionalListenedAt, forKey: .lastIntentionalListenedAt)
        } else {
            try container.encodeNil(forKey: .lastIntentionalListenedAt)
        }
        if let lastRotationListenedAt {
            try container.encode(lastRotationListenedAt, forKey: .lastRotationListenedAt)
        } else {
            try container.encodeNil(forKey: .lastRotationListenedAt)
        }
    }
}

struct ArtistListeningProfile: Identifiable, Equatable {
    let id: String
    let artistID: String?
    let name: String
    let artworkURL: String
    let listenCount: Int
    let affinity: Double
    let lastIntentionalListenedAt: Date?
    let favoriteRank: Int?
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
    nonisolated private static let rotationCooldownCount = 20

    @Published private(set) var records: [ListeningRecord] = []
    @Published private(set) var revision = 0
    @Published private(set) var tasteRevision = 0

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
        preferenceWeight: Double = 1,
        isIntentional: Bool? = nil,
        isRotationPlayback: Bool = false
    ) {
        let normalizedPreferenceWeight = preferenceWeight.isFinite
            ? min(max(preferenceWeight, 0), 1)
            : 0
        let recordsIntent = isIntentional ?? (normalizedPreferenceWeight >= 0.75)
        if let index = records.firstIndex(where: { $0.track.id == track.id }) {
            records[index].track = track
            records[index].listenCount += 1
            records[index].preferenceScore += normalizedPreferenceWeight
            records[index].lastListenedAt = date
            if recordsIntent {
                records[index].lastIntentionalListenedAt = date
            }
            if isRotationPlayback {
                records[index].lastRotationListenedAt = date
            }
        } else {
            records.append(ListeningRecord(
                track: track,
                listenCount: 1,
                preferenceScore: normalizedPreferenceWeight,
                firstListenedAt: date,
                lastListenedAt: date,
                lastIntentionalListenedAt: recordsIntent ? date : nil,
                lastRotationListenedAt: isRotationPlayback ? date : nil
            ))
        }

        records.sort(by: Self.recentSort)
        revision &+= 1
        if recordsIntent {
            tasteRevision &+= 1
        }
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

    /// A consumption-based rotation rather than a lifetime leaderboard. Recent
    /// intentional choices alternate with songs due for rediscovery, while the
    /// last twenty distinct tracks consumed from this mix stay on cooldown.
    func rotationRecords(limit: Int = 20, now: Date = Date()) -> [ListeningRecord] {
        Self.rotationRecords(from: records, limit: limit, now: now)
    }

    nonisolated static func rotationRecords(
        from records: [ListeningRecord],
        limit: Int = 20,
        now: Date = Date()
    ) -> [ListeningRecord] {
        guard limit > 0 else { return [] }
        _ = now
        let eligible = records.filter(\.contributesToTasteProfile)
        guard !eligible.isEmpty else { return [] }

        let cooldownIDs = Set(eligible.compactMap { record -> ListeningRecord? in
            record.lastRotationListenedAt == nil ? nil : record
        }.sorted(by: rotationConsumptionSort).prefix(rotationCooldownCount).map(\.track.id))
        let available = eligible.filter { !cooldownIDs.contains($0.track.id) }
        let cooled = eligible.filter { cooldownIDs.contains($0.track.id) }.sorted {
            let leftDate = $0.lastRotationListenedAt ?? .distantPast
            let rightDate = $1.lastRotationListenedAt ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            return $0.track.id < $1.track.id
        }

        var selected: [ListeningRecord] = []
        var artistCounts: [String: Int] = [:]
        appendDiversified(
            balancedRotationOrder(available),
            limit: limit,
            selected: &selected,
            artistCounts: &artistCounts
        )
        if selected.count < limit {
            appendDiversified(
                cooled,
                limit: limit,
                selected: &selected,
                artistCounts: &artistCounts
            )
        }
        return selected
    }

    func artistProfiles(
        favorites: [Track] = [],
        limit: Int = 8
    ) -> [ArtistListeningProfile] {
        guard limit > 0 else { return [] }

        struct Builder {
            var artistID: String?
            var name: String
            var artworkURL: String
            var listenCount = 0
            var affinity = 0.0
            var lastIntentionalListenedAt: Date?
            var favoriteRank: Int?
            var trackRecords: [ListeningRecord] = []
            var favoriteTracks: [(rank: Int, track: Track)] = []
        }

        let recordIdentities = records.filter(\.contributesToTasteProfile).map { record in
            (record, Self.artistIdentities(for: record.track))
        }
        let favoriteIdentities = favorites.enumerated().map { rank, track in
            (rank, track, Self.artistIdentities(for: track))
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
        for (_, _, identities) in favoriteIdentities {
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
                if record.preferenceScore.isFinite {
                    builder.affinity += max(record.preferenceScore, 0)
                }
                if let intentionalDate = record.lastIntentionalListenedAt,
                   builder.lastIntentionalListenedAt == nil ||
                    intentionalDate > builder.lastIntentionalListenedAt! {
                    builder.lastIntentionalListenedAt = intentionalDate
                }
                builder.trackRecords.append(record)
                if builder.artworkURL.isEmpty {
                    builder.artworkURL = record.track.artworkURL
                }
                builders[key] = builder
            }
        }

        for (favoriteRank, track, identities) in favoriteIdentities {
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
                        ? track.artworkURL
                        : identity.artworkURL
                )
                if builder.favoriteRank == nil || favoriteRank < builder.favoriteRank! {
                    builder.favoriteRank = favoriteRank
                }
                builder.favoriteTracks.append((favoriteRank, track))
                if builder.artworkURL.isEmpty {
                    builder.artworkURL = track.artworkURL
                }
                builders[key] = builder
            }
        }

        let profiles = builders.map { key, builder in
            var seenTrackIDs = Set<String>()
            let orderedTracks = builder.trackRecords
                .sorted(by: Self.topSort)
                .map(\.track) + builder.favoriteTracks
                .sorted { left, right in
                    if left.rank != right.rank { return left.rank < right.rank }
                    return left.track.id < right.track.id
                }
                .map(\.track)
            return ArtistListeningProfile(
                id: key,
                artistID: builder.artistID,
                name: builder.name,
                artworkURL: builder.artworkURL,
                listenCount: builder.listenCount,
                affinity: builder.affinity + (builder.favoriteRank == nil ? 0 : 1),
                lastIntentionalListenedAt: builder.lastIntentionalListenedAt,
                favoriteRank: builder.favoriteRank,
                tracks: orderedTracks.filter { seenTrackIDs.insert($0.id).inserted }
            )
        }

        let recent = profiles.filter { $0.lastIntentionalListenedAt != nil }.sorted {
            if $0.lastIntentionalListenedAt != $1.lastIntentionalListenedAt {
                return ($0.lastIntentionalListenedAt ?? .distantPast) >
                    ($1.lastIntentionalListenedAt ?? .distantPast)
            }
            return Self.artistProfileTieBreak($0, $1)
        }
        let saved = profiles.filter { $0.favoriteRank != nil }.sorted {
            if $0.favoriteRank != $1.favoriteRank {
                return ($0.favoriteRank ?? .max) < ($1.favoriteRank ?? .max)
            }
            return Self.artistProfileTieBreak($0, $1)
        }
        let affinity = profiles.sorted {
            if abs($0.affinity - $1.affinity) > 0.000_000_1 {
                return $0.affinity > $1.affinity
            }
            return Self.artistProfileTieBreak($0, $1)
        }
        let rediscovery = profiles.filter { $0.lastIntentionalListenedAt != nil }.sorted {
            if $0.lastIntentionalListenedAt != $1.lastIntentionalListenedAt {
                return ($0.lastIntentionalListenedAt ?? .distantFuture) <
                    ($1.lastIntentionalListenedAt ?? .distantFuture)
            }
            return Self.artistProfileTieBreak($0, $1)
        }

        var selected: [ArtistListeningProfile] = []
        var seenArtistIDs = Set<String>()
        func appendUnique(
            from candidates: [ArtistListeningProfile],
            count: Int
        ) {
            var appended = 0
            for profile in candidates where selected.count < limit && appended < count {
                guard seenArtistIDs.insert(profile.id).inserted else { continue }
                selected.append(profile)
                appended += 1
            }
        }

        appendUnique(from: recent, count: 3)
        appendUnique(from: saved, count: 2)
        appendUnique(from: affinity, count: 2)
        appendUnique(from: rediscovery, count: 1)
        appendUnique(
            from: recent + saved + affinity + rediscovery + profiles.sorted(by: Self.artistProfileTieBreak),
            count: limit - selected.count
        )
        return selected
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

    nonisolated private static func artistProfileTieBreak(
        _ left: ArtistListeningProfile,
        _ right: ArtistListeningProfile
    ) -> Bool {
        if left.lastIntentionalListenedAt != right.lastIntentionalListenedAt {
            return (left.lastIntentionalListenedAt ?? .distantPast) >
                (right.lastIntentionalListenedAt ?? .distantPast)
        }
        if left.listenCount != right.listenCount {
            return left.listenCount > right.listenCount
        }
        let comparison = left.name.localizedCaseInsensitiveCompare(right.name)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return left.id < right.id
    }

    nonisolated private static func balancedRotationOrder(
        _ records: [ListeningRecord]
    ) -> [ListeningRecord] {
        let recent = records.sorted { left, right in
            let leftDate = left.lastIntentionalListenedAt ?? .distantPast
            let rightDate = right.lastIntentionalListenedAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return left.track.id < right.track.id
        }
        let rediscovery = records.sorted { left, right in
            if left.lastListenedAt != right.lastListenedAt {
                return left.lastListenedAt < right.lastListenedAt
            }
            return left.track.id < right.track.id
        }

        var ordered: [ListeningRecord] = []
        var seenIDs = Set<String>()
        var recentIndex = 0
        var rediscoveryIndex = 0
        while ordered.count < records.count {
            if recent.indices.contains(recentIndex) {
                let record = recent[recentIndex]
                recentIndex += 1
                if seenIDs.insert(record.track.id).inserted {
                    ordered.append(record)
                }
            }
            if rediscovery.indices.contains(rediscoveryIndex) {
                let record = rediscovery[rediscoveryIndex]
                rediscoveryIndex += 1
                if seenIDs.insert(record.track.id).inserted {
                    ordered.append(record)
                }
            }
        }
        return ordered
    }

    nonisolated private static func appendDiversified(
        _ records: [ListeningRecord],
        limit: Int,
        selected: inout [ListeningRecord],
        artistCounts: inout [String: Int]
    ) {
        guard selected.count < limit else { return }
        var deferred: [ListeningRecord] = []
        for record in records where selected.count < limit {
            let artistKey = primaryArtistKey(for: record.track)
            if artistCounts[artistKey, default: 0] < 2 {
                selected.append(record)
                artistCounts[artistKey, default: 0] += 1
            } else {
                deferred.append(record)
            }
        }
        for record in deferred where selected.count < limit {
            let artistKey = primaryArtistKey(for: record.track)
            selected.append(record)
            artistCounts[artistKey, default: 0] += 1
        }
    }

    nonisolated private static func rotationConsumptionSort(
        _ left: ListeningRecord,
        _ right: ListeningRecord
    ) -> Bool {
        let leftDate = left.lastRotationListenedAt ?? .distantPast
        let rightDate = right.lastRotationListenedAt ?? .distantPast
        if leftDate != rightDate { return leftDate > rightDate }
        return left.track.id < right.track.id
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
