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
        _ = now
        let intentionalRecords = historyRecords.filter(\.contributesToTasteProfile)
        let recentTracks = intentionalRecords.sorted { left, right in
            let leftDate = left.lastIntentionalListenedAt ?? .distantPast
            let rightDate = right.lastIntentionalListenedAt ?? .distantPast
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            return left.track.id < right.track.id
        }.map(\.track)
        let sources = [unique(favorites), recentTracks]

        // Recommendation seeds come only from explicit signals. Rotation
        // consumption changes its cohort without retraining this profile.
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

enum ArtistMixQueueBuilder {
    static let directTrackLimit = 4

    static func makeQueue(
        profile: ArtistListeningProfile,
        catalogTracks: [Track],
        familiarTracks: [Track],
        historyRecords: [ListeningRecord],
        recentExposureIDs: [String],
        limit: Int = directTrackLimit
    ) -> [Track] {
        guard limit > 0 else { return [] }

        let profileArtistKeys = Set([profile.id]).union(
            profile.tracks.flatMap { ListeningHistoryStore.artistKeys(for: $0) }
        )
        func belongsToArtist(_ track: Track) -> Bool {
            let keys = ListeningHistoryStore.artistKeys(for: track)
            return !keys.isEmpty && !keys.isDisjoint(with: profileArtistKeys)
        }

        let directCandidates = catalogTracks.filter(belongsToArtist)
            + familiarTracks.filter(belongsToArtist)
            + profile.tracks
        var uniqueTracks: [Track] = []
        var seenTrackIDs = Set<String>()
        var seenSongKeys = Set<String>()
        for track in directCandidates {
            let trackID = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trackID.isEmpty, !title.isEmpty else { continue }
            let songKey = AutomixCanonicalIdentity.songKey(for: track)
            guard seenTrackIDs.insert(trackID).inserted,
                  seenSongKeys.insert(songKey).inserted else { continue }
            uniqueTracks.append(track)
        }

        var exposureRanks: [String: Int] = [:]
        for (offset, trackID) in recentExposureIDs.enumerated() {
            exposureRanks[trackID] = offset
        }
        var lastListenedBySongKey: [String: Date] = [:]
        var lastListenedByTrackID: [String: Date] = [:]
        for record in historyRecords {
            lastListenedByTrackID[record.track.id] = max(
                lastListenedByTrackID[record.track.id] ?? .distantPast,
                record.lastListenedAt
            )
            let songKey = AutomixCanonicalIdentity.songKey(for: record.track)
            lastListenedBySongKey[songKey] = max(
                lastListenedBySongKey[songKey] ?? .distantPast,
                record.lastListenedAt
            )
        }
        let sourceRanks = Dictionary(
            uniqueKeysWithValues: uniqueTracks.enumerated().map { ($0.element.id, $0.offset) }
        )

        return Array(uniqueTracks.sorted { left, right in
            let leftExposure = exposureRanks[left.id]
            let rightExposure = exposureRanks[right.id]
            if (leftExposure == nil) != (rightExposure == nil) {
                return leftExposure == nil
            }
            if let leftExposure, let rightExposure, leftExposure != rightExposure {
                return leftExposure < rightExposure
            }

            let leftListened = lastListenedByTrackID[left.id]
                ?? lastListenedBySongKey[AutomixCanonicalIdentity.songKey(for: left)]
            let rightListened = lastListenedByTrackID[right.id]
                ?? lastListenedBySongKey[AutomixCanonicalIdentity.songKey(for: right)]
            if (leftListened == nil) != (rightListened == nil) {
                return leftListened == nil
            }
            if let leftListened, let rightListened, leftListened != rightListened {
                return leftListened < rightListened
            }

            let leftSourceRank = sourceRanks[left.id] ?? .max
            let rightSourceRank = sourceRanks[right.id] ?? .max
            if leftSourceRank != rightSourceRank { return leftSourceRank < rightSourceRank }
            return left.id < right.id
        }.prefix(limit))
    }

    static func recordingExposure(
        _ queue: [Track],
        in recentExposureIDs: [String],
        limit: Int = 12
    ) -> [String] {
        guard limit > 0, !queue.isEmpty else {
            return Array(recentExposureIDs.suffix(max(limit, 0)))
        }

        // Record the lead last so, once every candidate has been exposed, the
        // next launch starts with the following song instead of repeating it.
        let exposureOrder = Array(queue.dropFirst()) + [queue[0]]
        var updated = recentExposureIDs
        for track in exposureOrder {
            updated.removeAll { $0 == track.id }
            updated.append(track.id)
        }
        return Array(updated.suffix(limit))
    }
}

@MainActor
final class ArtistMixStore: ObservableObject {
    @Published private(set) var loadingProfileIDs = Set<String>()
    @Published private(set) var failedProfileIDs = Set<String>()

    private struct CatalogSnapshot: Codable, Equatable {
        let artistID: String
        var fetchedAt: Date
        var lastAccessedAt: Date
        var tracks: [Track]
    }

    private struct PersistedState: Codable {
        var catalogs: [String: CatalogSnapshot]
        var recentExposureIDs: [String: [String]]
    }

    private static let catalogTTL: TimeInterval = 24 * 60 * 60
    private static let catalogTrackLimit = 40
    private static let catalogCountLimit = 24
    private static let exposureLimit = 12
    private static let preloadConcurrency = 3

    private let defaults: UserDefaults
    private let storageKey: String
    private let now: () -> Date
    private let artistDetailLoader: @MainActor (String, String) async throws -> ArtistDetail
    private var catalogs: [String: CatalogSnapshot] = [:]
    private var recentExposureIDs: [String: [String]] = [:]
    private var activeCatalogTasks: [String: Task<[Track], Error>] = [:]

    convenience init(
        youtube: YouTubeService,
        defaults: UserDefaults = .standard,
        storageKey: String = "com.eli.innertubemusic.artistMixes.v1"
    ) {
        self.init(
            defaults: defaults,
            storageKey: storageKey,
            artistDetailLoader: { artistID, fallbackName in
                try await youtube.artistDetails(
                    for: artistID,
                    fallbackSubtitle: fallbackName
                )
            }
        )
    }

    init(
        defaults: UserDefaults,
        storageKey: String,
        now: @escaping () -> Date = Date.init,
        artistDetailLoader: @escaping @MainActor (String, String) async throws -> ArtistDetail
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.now = now
        self.artistDetailLoader = artistDetailLoader
        loadState()
    }

    func prepare(
        profiles: [ArtistListeningProfile],
        force: Bool = false
    ) async {
        let loadableProfiles = profiles.filter { profile in
            guard profile.artistID != nil else { return false }
            return force || catalogNeedsRefresh(for: profile)
        }
        guard !loadableProfiles.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            let initialCount = min(Self.preloadConcurrency, loadableProfiles.count)
            for _ in 0..<initialCount {
                let profile = loadableProfiles[nextIndex]
                nextIndex += 1
                group.addTask { [weak self] in
                    await self?.refreshCatalog(for: profile, force: force)
                }
            }

            while await group.next() != nil {
                guard loadableProfiles.indices.contains(nextIndex) else { continue }
                let profile = loadableProfiles[nextIndex]
                nextIndex += 1
                group.addTask { [weak self] in
                    await self?.refreshCatalog(for: profile, force: force)
                }
            }
        }
    }

    func queue(
        for profile: ArtistListeningProfile,
        historyRecords: [ListeningRecord],
        familiarTracks: [Track]
    ) async -> [Track] {
        if catalogs[profile.id] == nil {
            await refreshCatalog(for: profile, force: false)
        } else if catalogNeedsRefresh(for: profile) {
            Task { [weak self] in
                await self?.refreshCatalog(for: profile, force: true)
            }
        }

        let queue = ArtistMixQueueBuilder.makeQueue(
            profile: profile,
            catalogTracks: catalogs[profile.id]?.tracks ?? [],
            familiarTracks: familiarTracks,
            historyRecords: historyRecords,
            recentExposureIDs: recentExposureIDs[profile.id] ?? []
        )
        guard !queue.isEmpty else { return [] }

        recentExposureIDs[profile.id] = ArtistMixQueueBuilder.recordingExposure(
            queue,
            in: recentExposureIDs[profile.id] ?? [],
            limit: Self.exposureLimit
        )
        if var catalog = catalogs[profile.id] {
            catalog.lastAccessedAt = now()
            catalogs[profile.id] = catalog
        }
        persistState()
        return queue
    }

    func isLoading(_ profile: ArtistListeningProfile) -> Bool {
        loadingProfileIDs.contains(profile.id)
    }

    func didFail(_ profile: ArtistListeningProfile) -> Bool {
        failedProfileIDs.contains(profile.id)
    }

    func catalogSongCount(for profile: ArtistListeningProfile) -> Int? {
        catalogs[profile.id]?.tracks.count
    }

    private func catalogNeedsRefresh(for profile: ArtistListeningProfile) -> Bool {
        guard let catalog = catalogs[profile.id],
              catalog.artistID == profile.artistID else { return true }
        return now().timeIntervalSince(catalog.fetchedAt) >= Self.catalogTTL
    }

    private func refreshCatalog(
        for profile: ArtistListeningProfile,
        force: Bool
    ) async {
        guard let artistID = profile.artistID, !artistID.isEmpty else { return }
        if !force, !catalogNeedsRefresh(for: profile) { return }

        if let activeTask = activeCatalogTasks[profile.id] {
            _ = try? await activeTask.value
            return
        }

        loadingProfileIDs.insert(profile.id)
        failedProfileIDs.remove(profile.id)
        let loader = artistDetailLoader
        let task = Task { @MainActor in
            let detail = try await loader(artistID, profile.name)
            let source = detail.allSongs.isEmpty ? detail.popularSongs : detail.allSongs
            var seenIDs = Set<String>()
            return Array(source.filter { track in
                !track.id.isEmpty && seenIDs.insert(track.id).inserted
            }.prefix(Self.catalogTrackLimit))
        }
        activeCatalogTasks[profile.id] = task

        defer {
            activeCatalogTasks[profile.id] = nil
            loadingProfileIDs.remove(profile.id)
        }

        do {
            let tracks = try await task.value
            let timestamp = now()
            catalogs[profile.id] = CatalogSnapshot(
                artistID: artistID,
                fetchedAt: timestamp,
                lastAccessedAt: timestamp,
                tracks: tracks
            )
            failedProfileIDs.remove(profile.id)
            pruneCatalogs()
            persistState()
        } catch is CancellationError {
        } catch {
            if catalogs[profile.id] == nil {
                failedProfileIDs.insert(profile.id)
            }
            AppErrorReporter.record(
                error,
                source: "Artist Mixes",
                message: "Unable to refresh \(profile.name) Mix."
            )
        }
    }

    private func pruneCatalogs() {
        guard catalogs.count > Self.catalogCountLimit else { return }
        let retainedKeys = Set(catalogs.sorted { left, right in
            if left.value.lastAccessedAt != right.value.lastAccessedAt {
                return left.value.lastAccessedAt > right.value.lastAccessedAt
            }
            return left.key < right.key
        }.prefix(Self.catalogCountLimit).map(\.key))
        catalogs = catalogs.filter { retainedKeys.contains($0.key) }
    }

    private func loadState() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        do {
            let state = try JSONDecoder().decode(PersistedState.self, from: data)
            catalogs = state.catalogs.mapValues { catalog in
                var trimmed = catalog
                trimmed.tracks = Array(catalog.tracks.prefix(Self.catalogTrackLimit))
                return trimmed
            }
            recentExposureIDs = state.recentExposureIDs.mapValues {
                Array($0.suffix(Self.exposureLimit))
            }
            pruneCatalogs()
        } catch {
            AppErrorReporter.record(
                error,
                source: "Artist Mixes",
                message: "Unable to load saved artist mixes."
            )
        }
    }

    private func persistState() {
        do {
            defaults.set(
                try JSONEncoder().encode(PersistedState(
                    catalogs: catalogs,
                    recentExposureIDs: recentExposureIDs
                )),
                forKey: storageKey
            )
        } catch {
            AppErrorReporter.record(
                error,
                source: "Artist Mixes",
                message: "Unable to save artist mixes."
            )
        }
    }
}
