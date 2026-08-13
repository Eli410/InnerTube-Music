import Foundation

struct PersonalizedRecommendationResult: Equatable {
    let automix: [Track]
    let discovery: [Track]
}

enum HomeRecommendationProfileBuilder {
    static func makeTracks(
        historyRecords: [ListeningRecord],
        favorites: [Track],
        now: Date = Date(),
        limit: Int = 20
    ) -> [Track] {
        guard limit > 0 else { return [] }
        let intentionalRecords = historyRecords.filter(\.contributesToTasteProfile)
        let recentTracks = intentionalRecords.sorted { left, right in
            if left.lastListenedAt != right.lastListenedAt {
                return left.lastListenedAt > right.lastListenedAt
            }
            return left.track.id < right.track.id
        }.map(\.track)
        let rotationTracks = ListeningHistoryStore.rotationRecords(
            from: intentionalRecords,
            limit: limit,
            now: now
        ).map(\.track)
        let sources = [unique(favorites), recentTracks, rotationTracks]

        // Interleave explicit favorites, current listening, and enduring taste.
        // That keeps every kind of signal represented across the 12 seeds that
        // are sampled later instead of letting lifetime play count own the list.
        var ordered: [Track] = []
        var seenIDs = Set<String>()
        let maximumSourceCount = sources.map(\.count).max() ?? 0
        for offset in 0..<maximumSourceCount {
            for source in sources where source.indices.contains(offset) {
                let track = source[offset]
                if seenIDs.insert(track.id).inserted { ordered.append(track) }
            }
        }

        return diversified(ordered, limit: limit)
    }

    private static func unique(_ tracks: [Track]) -> [Track] {
        var seenIDs = Set<String>()
        return tracks.filter { seenIDs.insert($0.id).inserted }
    }

    private static func diversified(_ tracks: [Track], limit: Int) -> [Track] {
        var selected: [Track] = []
        var deferred: [Track] = []
        var artistCounts: [String: Int] = [:]
        for track in tracks {
            let key = primaryArtistKey(for: track)
            if artistCounts[key, default: 0] < 2 {
                selected.append(track)
                artistCounts[key, default: 0] += 1
            } else {
                deferred.append(track)
            }
            if selected.count == limit { return selected }
        }
        selected.append(contentsOf: deferred.prefix(limit - selected.count))
        return selected
    }

    private static func primaryArtistKey(for track: Track) -> String {
        let keys = ListeningHistoryStore.artistKeys(for: track)
        return keys.filter { $0.hasPrefix("name:") }.sorted().first
            ?? keys.sorted().first
            ?? "track:\(track.id)"
    }
}

enum HomeRecommendationPersonalizer {
    static func makeResult(
        profileTracks: [Track],
        batches: [AutomixRecommendationBatch],
        excludingIDs: Set<String>,
        knownArtistKeys: Set<String>? = nil,
        automixLimit: Int = 20,
        discoveryLimit: Int = 8
    ) -> PersonalizedRecommendationResult {
        let ranked = AutomixRecommendationMixer.rankedTracks(
            profileTracks: profileTracks,
            batches: batches,
            excludingIDs: excludingIDs
        )
        let knownArtistKeys = knownArtistKeys ?? Set(profileTracks.flatMap {
            ListeningHistoryStore.artistKeys(for: $0)
        })
        let familiarArtistTracks = ranked.filter {
            let keys = ListeningHistoryStore.artistKeys(for: $0)
            return !keys.isEmpty && !keys.isDisjoint(with: knownArtistKeys)
        }
        let newArtistTracks = ranked.filter {
            let keys = ListeningHistoryStore.artistKeys(for: $0)
            return !keys.isEmpty && keys.isDisjoint(with: knownArtistKeys)
        }

        return PersonalizedRecommendationResult(
            automix: diversified(familiarArtistTracks, limit: automixLimit),
            discovery: diversified(newArtistTracks, limit: discoveryLimit)
        )
    }

    private static func diversified(_ tracks: [Track], limit: Int) -> [Track] {
        guard limit > 0 else { return [] }
        var selected: [Track] = []
        var deferred: [Track] = []
        var artistCounts: [String: Int] = [:]

        for track in tracks {
            let keys = ListeningHistoryStore.artistKeys(for: track)
            let key = keys.filter { $0.hasPrefix("name:") }.sorted().first
                ?? keys.sorted().first
                ?? "track:\(track.id)"
            if artistCounts[key, default: 0] < 2 {
                selected.append(track)
                artistCounts[key, default: 0] += 1
            } else {
                deferred.append(track)
            }
            if selected.count == limit { return selected }
        }

        selected.append(contentsOf: deferred.prefix(limit - selected.count))
        return selected
    }
}

@MainActor
final class HomeRecommendationsStore: ObservableObject {
    @Published private(set) var automixTracks: [Track] = []
    @Published private(set) var discoveryTracks: [Track] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errorMessage: String?

    private struct Snapshot: Codable {
        let profileKey: String
        let fetchedAt: Date
        let automixTracks: [Track]
        let discoveryTracks: [Track]
    }

    private let youtube: YouTubeService
    private let defaults: UserDefaults
    private let storageKey: String
    private var cachedProfileKey = ""
    private var activeRequestID: UUID?
    private var activeProfileKey = ""

    init(
        youtube: YouTubeService,
        defaults: UserDefaults = .standard,
        storageKey: String = "com.eli.innertubemusic.homeRecommendations.v2"
    ) {
        self.youtube = youtube
        self.defaults = defaults
        self.storageKey = storageKey
        loadSnapshot()
    }

    func refresh(
        historyRecords: [ListeningRecord],
        favorites: [Track],
        force: Bool = false
    ) async {
        let refreshStartedAt = Date()
        let profileTracks = HomeRecommendationProfileBuilder.makeTracks(
            historyRecords: historyRecords,
            favorites: favorites,
            now: refreshStartedAt
        )

        guard !profileTracks.isEmpty else {
            activeRequestID = nil
            activeProfileKey = ""
            isRefreshing = false
            automixTracks = []
            discoveryTracks = []
            lastUpdated = nil
            errorMessage = nil
            cachedProfileKey = ""
            defaults.removeObject(forKey: storageKey)
            return
        }

        let excludedIDs = Set(historyRecords.map(\.track.id))
            .union(favorites.map(\.id))
        let knownArtistKeys = Set(
            (historyRecords.filter(\.contributesToTasteProfile).map(\.track) + favorites).flatMap {
                ListeningHistoryStore.artistKeys(for: $0)
            }
        )
        let profileKey = Self.profileKey(
            profileTracks: profileTracks,
            favorites: favorites,
            knownArtistKeys: knownArtistKeys
        )
        sanitizeCachedRecommendations(
            excludingIDs: excludedIDs,
            knownArtistKeys: knownArtistKeys
        )
        if !force,
           !automixTracks.isEmpty,
           profileKey == cachedProfileKey,
           let lastUpdated,
           refreshStartedAt.timeIntervalSince(lastUpdated) < 6 * 60 * 60 {
            if activeProfileKey != profileKey {
                activeRequestID = nil
                activeProfileKey = ""
                isRefreshing = false
            }
            return
        }
        let requestID = UUID()
        activeRequestID = requestID
        activeProfileKey = profileKey
        isRefreshing = true
        errorMessage = nil
        defer {
            if activeRequestID == requestID {
                activeRequestID = nil
                activeProfileKey = ""
                isRefreshing = false
            }
        }

        do {
            let seeds = AutomixRecommendationMixer.representativeSeeds(from: profileTracks)
            let batches = try await youtube.recommendationBatches(for: seeds.map(\.id))
            try Task.checkCancellation()
            guard activeRequestID == requestID else { return }

            let result = HomeRecommendationPersonalizer.makeResult(
                profileTracks: profileTracks,
                batches: batches,
                excludingIDs: excludedIDs,
                knownArtistKeys: knownArtistKeys
            )
            guard !result.automix.isEmpty else {
                errorMessage = "No new songs from artists you know were available yet."
                return
            }

            let now = Date()
            automixTracks = result.automix
            discoveryTracks = result.discovery
            lastUpdated = now
            cachedProfileKey = profileKey
            persist(Snapshot(
                profileKey: profileKey,
                fetchedAt: now,
                automixTracks: result.automix,
                discoveryTracks: result.discovery
            ))
        } catch is CancellationError {
        } catch {
            guard activeRequestID == requestID else { return }
            errorMessage = error.localizedDescription
            AppErrorReporter.record(
                error,
                source: "Home Recommendations",
                message: "Unable to refresh personalized recommendations."
            )
        }
    }

    private static func profileKey(
        profileTracks: [Track],
        favorites: [Track],
        knownArtistKeys: Set<String>
    ) -> String {
        let profileKey = profileTracks.map(\.id).joined(separator: "|")
        let favoriteKey = favorites.map(\.id).sorted().joined(separator: "|")
        let artistKey = knownArtistKeys.sorted().joined(separator: "|")
        return "profile:\(profileKey)#favorites:\(favoriteKey)#artists:\(artistKey)"
    }

    private func loadSnapshot() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        let snapshot: Snapshot
        do {
            snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Home Recommendations",
                message: "Unable to load saved recommendations."
            )
            return
        }
        cachedProfileKey = snapshot.profileKey
        lastUpdated = snapshot.fetchedAt
        automixTracks = snapshot.automixTracks
        discoveryTracks = snapshot.discoveryTracks
    }

    @discardableResult
    private func sanitizeCachedRecommendations(
        excludingIDs: Set<String>,
        knownArtistKeys: Set<String>
    ) -> Bool {
        let sanitizedAutomix = automixTracks.filter { track in
            !excludingIDs.contains(track.id)
                && !ListeningHistoryStore.artistKeys(for: track)
                    .isDisjoint(with: knownArtistKeys)
        }
        let sanitizedDiscovery = discoveryTracks.filter { track in
            let keys = ListeningHistoryStore.artistKeys(for: track)
            return !excludingIDs.contains(track.id)
                && !keys.isEmpty
                && keys.isDisjoint(with: knownArtistKeys)
        }
        guard sanitizedAutomix != automixTracks || sanitizedDiscovery != discoveryTracks else {
            return false
        }

        automixTracks = sanitizedAutomix
        discoveryTracks = sanitizedDiscovery
        if let lastUpdated {
            persist(Snapshot(
                profileKey: cachedProfileKey,
                fetchedAt: lastUpdated,
                automixTracks: sanitizedAutomix,
                discoveryTracks: sanitizedDiscovery
            ))
        }
        return true
    }

    private func persist(_ snapshot: Snapshot) {
        do {
            defaults.set(try JSONEncoder().encode(snapshot), forKey: storageKey)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Home Recommendations",
                message: "Unable to save recommendations."
            )
        }
    }
}
