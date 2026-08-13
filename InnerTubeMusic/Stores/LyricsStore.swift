import Foundation

enum LyricsPhase {
    case idle
    case loading
    case available(SyncedLyrics)
    case unavailable
    case failed(String)
}

enum LyricsCandidateSearchPhase {
    case idle
    case searching
    case results([LyricsSearchCandidate])
    case empty
    case failed(String)
}

@MainActor
final class LyricsStore: ObservableObject {
    @Published private(set) var phase: LyricsPhase = .idle
    @Published private(set) var candidateSearchPhase: LyricsCandidateSearchPhase = .idle

    private enum CachedResult {
        case available(SyncedLyrics)
        case unavailable
    }

    private struct LookupFingerprint: Equatable {
        let title: String
        let artist: String
        let artistCredits: [String]
        let albumName: String?
        let durationMilliseconds: Int

        init(track: Track) {
            title = track.title
            artist = track.artist
            artistCredits = (track.artistCredits ?? []).map(\.name)
            albumName = track.albumName
            durationMilliseconds = track.duration.isFinite
                ? Int((track.duration * 1_000).rounded())
                : -1
        }
    }

    private struct CacheEntry {
        let fingerprint: LookupFingerprint
        let result: CachedResult
    }

    private struct ChoiceFingerprint: Codable, Equatable {
        let title: String
        let artist: String
        let artistCredits: [String]
        let albumName: String

        init(track: Track) {
            title = LyricsStore.normalizedChoiceField(track.title)
            artist = LyricsStore.normalizedChoiceField(track.artist)
            artistCredits = (track.artistCredits ?? []).map {
                LyricsStore.normalizedChoiceField($0.name)
            }
            albumName = LyricsStore.normalizedChoiceField(track.albumName ?? "")
        }
    }

    private struct RememberedChoice: Codable {
        let fingerprint: ChoiceFingerprint
        let recordID: Int
        let selectedAt: Date
    }

    private enum LookupPurpose: Equatable {
        case foreground
        case prefetch
    }

    private struct PendingLookup {
        let id: UUID
        let purpose: LookupPurpose
        let fingerprint: LookupFingerprint
        let task: Task<LookupTaskResult, Error>
    }

    private enum LookupTaskResult {
        case result(CachedResult)
        case invalidRememberedChoice(recordID: Int)
    }

    private let service: LyricsService
    private let prefetchFailureBackoff: TimeInterval
    private let defaults: UserDefaults
    private let choiceStorageKey: String
    private let maximumRememberedChoiceCount = 500
    private var cache: [String: CacheEntry] = [:]
    private var pendingLookups: [String: PendingLookup] = [:]
    private var rememberedChoices: [String: RememberedChoice] = [:]
    private var resolvedPlaybackDurations: [String: Double] = [:]
    private var prefetchTracks: [Track] = []
    private var prefetchTask: Task<Void, Never>?
    private var prefetchTaskID = UUID()
    private var prefetchTrackID: String?
    private var prefetchAttemptedTrackIDs: Set<String> = []
    private var prefetchBackoffUntil: TimeInterval?
    private var prefetchBackoffTask: Task<Void, Never>?
    private var requestID = UUID()
    private var candidateSearchRequestID = UUID()
    private(set) var currentTrackID: String?

    init(
        service: LyricsService = LyricsService(),
        prefetchFailureBackoff: TimeInterval = 30,
        defaults: UserDefaults = .standard,
        choiceStorageKey: String = "com.eli.innertubemusic.lyricsChoices.v1"
    ) {
        self.service = service
        self.prefetchFailureBackoff = max(prefetchFailureBackoff, 0)
        self.defaults = defaults
        self.choiceStorageKey = choiceStorageKey
        loadRememberedChoices()
    }

    func load(_ track: Track, force: Bool = false) async {
        await load(
            track,
            bypassCache: force,
            searchMode: force ? .retry : .basic
        )
    }

    private func load(
        _ track: Track,
        bypassCache: Bool,
        searchMode: LyricsSearchMode
    ) async {
        if currentTrackID != track.id {
            candidateSearchRequestID = UUID()
            candidateSearchPhase = .idle
        }
        if let previousTrackID = currentTrackID,
           previousTrackID != track.id,
           pendingLookups[previousTrackID]?.purpose == .foreground {
            pendingLookups.removeValue(forKey: previousTrackID)?.task.cancel()
        }
        currentTrackID = track.id
        let lookupTrack = trackForLookup(track)

        guard Self.hasUsableDuration(lookupTrack.duration) else {
            requestID = UUID()
            phase = .loading
            return
        }
        let fingerprint = LookupFingerprint(track: lookupTrack)

        if !bypassCache,
           pendingLookups[track.id]?.purpose != .foreground,
           let cached = cache[track.id],
           cached.fingerprint == fingerprint {
            apply(cached.result)
            return
        }

        requestID = UUID()
        let activeRequest = requestID
        phase = .loading
        do {
            let result = try await cachedResult(
                for: lookupTrack,
                bypassCache: bypassCache,
                purpose: .foreground,
                searchMode: searchMode
            )
            try Task.checkCancellation()
            guard requestID == activeRequest, currentTrackID == track.id else { return }
            apply(result)
        } catch is CancellationError {
        } catch {
            guard requestID == activeRequest, currentTrackID == track.id else { return }
            phase = .failed(Self.errorMessage(for: error))
            AppErrorReporter.record(
                error,
                source: "Lyrics",
                message: "Unable to load lyrics.",
                details: "Track ID: \(track.id)"
            )
        }
    }

    func searchBroader(_ track: Track) async {
        guard currentTrackID == track.id else { return }
        let lookupTrack = trackForLookup(track)
        guard Self.hasUsableDuration(lookupTrack.duration) else {
            candidateSearchPhase = .failed("Playback duration is still loading. Please try again shortly.")
            return
        }

        let activeRequest = UUID()
        candidateSearchRequestID = activeRequest
        candidateSearchPhase = .searching
        do {
            let candidates = try await service.broaderLyricsCandidates(
                for: lookupTrack,
                timeoutInterval: 30,
                maximumResults: 4
            )
            try Task.checkCancellation()
            guard candidateSearchRequestID == activeRequest,
                  currentTrackID == track.id else { return }
            candidateSearchPhase = candidates.isEmpty ? .empty : .results(candidates)
        } catch is CancellationError {
            guard candidateSearchRequestID == activeRequest else { return }
            candidateSearchPhase = .idle
        } catch {
            guard candidateSearchRequestID == activeRequest,
                  currentTrackID == track.id else { return }
            candidateSearchPhase = .failed(Self.errorMessage(for: error))
            AppErrorReporter.record(
                error,
                source: "Lyrics Search",
                message: "Unable to search for alternate lyrics.",
                details: "Track ID: \(track.id)"
            )
        }
    }

    func dismissBroaderSearch() {
        candidateSearchRequestID = UUID()
        candidateSearchPhase = .idle
    }

    func select(_ candidate: LyricsSearchCandidate, for track: Track) {
        guard currentTrackID == track.id else { return }

        candidateSearchRequestID = UUID()
        pendingLookups.removeValue(forKey: track.id)?.task.cancel()
        requestID = UUID()
        let lookupTrack = trackForLookup(track)
        let result = CachedResult.available(candidate.lyrics)
        cache[track.id] = CacheEntry(
            fingerprint: LookupFingerprint(track: lookupTrack),
            result: result
        )
        rememberedChoices[track.id] = RememberedChoice(
            fingerprint: ChoiceFingerprint(track: track),
            recordID: candidate.id,
            selectedAt: Date()
        )
        trimRememberedChoicesIfNeeded()
        persistRememberedChoices()
        candidateSearchPhase = .idle
        apply(result)
        clearPrefetchBackoff()
    }

    func rememberedCandidateID(for track: Track) -> Int? {
        guard let choice = rememberedChoices[track.id],
              choice.fingerprint == ChoiceFingerprint(track: track) else { return nil }
        return choice.recordID
    }

    func updateResolvedPlaybackDuration(
        _ duration: Double,
        for track: Track
    ) async {
        guard Self.hasUsableDuration(duration) else { return }

        let previousDuration = trackForLookup(track).duration
        resolvedPlaybackDurations[track.id] = duration
        guard currentTrackID == track.id,
              !Self.hasUsableDuration(previousDuration) ||
                abs(previousDuration - duration) > 1 else { return }

        if case .available = phase {
            return
        }
        await load(track, bypassCache: false, searchMode: .basic)
    }

    func prefetch(_ track: Track) async {
        let lookupTrack = trackForLookup(track)
        guard Self.hasUsableDuration(lookupTrack.duration),
              cachedEntry(for: lookupTrack) == nil,
              !isPrefetchBackoffActive() else { return }
        do {
            _ = try await cachedResult(
                for: lookupTrack,
                purpose: .prefetch,
                searchMode: .basic
            )
        } catch {
            AppErrorReporter.record(
                error,
                source: "Lyrics Prefetch",
                message: "Unable to prefetch lyrics.",
                details: "Track ID: \(track.id)"
            )
            if LyricsService.isTransientFailure(error) {
                activatePrefetchBackoff()
            }
            // Queue lyrics warming is best-effort and must never affect playback.
        }
    }

    func synchronizePrefetch(_ tracks: [Track]) {
        var seenIDs = Set<String>()
        prefetchTracks = tracks
            .filter { seenIDs.insert($0.id).inserted }
        let retainedTrackIDs = Set(prefetchTracks.map(\.id))
        prefetchAttemptedTrackIDs.formIntersection(retainedTrackIDs)

        let staleLookupIDs = pendingLookups.compactMap { trackID, lookup in
            lookup.purpose == .prefetch && !retainedTrackIDs.contains(trackID)
                ? trackID
                : nil
        }
        for trackID in staleLookupIDs {
            pendingLookups.removeValue(forKey: trackID)?.task.cancel()
        }

        if let prefetchTrackID, !retainedTrackIDs.contains(prefetchTrackID) {
            prefetchTask?.cancel()
            prefetchTask = nil
            self.prefetchTrackID = nil
            prefetchTaskID = UUID()
        }
        startNextPrefetchIfNeeded()
    }

    private func startNextPrefetchIfNeeded() {
        guard prefetchTask == nil,
              let track = prefetchTracks.first(where: {
                  cachedEntry(for: trackForLookup($0)) == nil &&
                      !prefetchAttemptedTrackIDs.contains($0.id)
              }) else { return }
        if isPrefetchBackoffActive() {
            schedulePrefetchResume()
            return
        }

        prefetchAttemptedTrackIDs.insert(track.id)
        prefetchTrackID = track.id
        let taskID = UUID()
        prefetchTaskID = taskID
        prefetchTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await prefetch(track)
            guard prefetchTaskID == taskID else { return }
            prefetchTask = nil
            prefetchTrackID = nil
            startNextPrefetchIfNeeded()
        }
    }

    private func isPrefetchBackoffActive() -> Bool {
        guard let prefetchBackoffUntil else { return false }
        if ProcessInfo.processInfo.systemUptime < prefetchBackoffUntil {
            return true
        }
        self.prefetchBackoffUntil = nil
        return false
    }

    private func activatePrefetchBackoff() {
        guard prefetchFailureBackoff > 0 else { return }
        prefetchBackoffUntil = ProcessInfo.processInfo.systemUptime + prefetchFailureBackoff
        prefetchBackoffTask?.cancel()
        prefetchBackoffTask = nil
        schedulePrefetchResume()
    }

    private func schedulePrefetchResume() {
        guard prefetchBackoffTask == nil,
              let prefetchBackoffUntil else { return }
        let delay = max(
            prefetchBackoffUntil - ProcessInfo.processInfo.systemUptime,
            0
        )
        prefetchBackoffTask = Task { [weak self] in
            let nanoseconds = UInt64((delay * 1_000_000_000).rounded(.up))
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            prefetchBackoffTask = nil
            startNextPrefetchIfNeeded()
        }
    }

    private func clearPrefetchBackoff() {
        prefetchBackoffUntil = nil
        prefetchBackoffTask?.cancel()
        prefetchBackoffTask = nil
        startNextPrefetchIfNeeded()
    }

    private func cachedResult(
        for track: Track,
        bypassCache: Bool = false,
        purpose: LookupPurpose,
        searchMode: LyricsSearchMode
    ) async throws -> CachedResult {
        let fingerprint = LookupFingerprint(track: track)
        let pending = pendingLookups[track.id]
        let shouldReplacePending = bypassCache ||
            (pending.map { $0.fingerprint != fingerprint } == true) ||
            (purpose == .foreground && pending?.purpose == .prefetch)
        if shouldReplacePending {
            pendingLookups.removeValue(forKey: track.id)?.task.cancel()
        } else if pending == nil,
                  let cached = cache[track.id],
                  cached.fingerprint == fingerprint {
            return cached.result
        }

        let lookup: PendingLookup
        if !shouldReplacePending, let pending = pendingLookups[track.id] {
            lookup = pending
        } else {
            let service = service
            let lookupID = UUID()
            let rememberedRecordID = rememberedChoice(for: track)?.recordID
            let task = Task { () throws -> LookupTaskResult in
                let timeoutInterval: TimeInterval = bypassCache
                    ? 30
                    : (purpose == .foreground ? 20 : 15)
                if let rememberedRecordID {
                    do {
                        if let lyrics = try await service.lyrics(
                            recordID: rememberedRecordID,
                            for: track,
                            timeoutInterval: timeoutInterval
                        ) {
                            return .result(.available(lyrics))
                        }
                        return .invalidRememberedChoice(recordID: rememberedRecordID)
                    } catch LyricsServiceError.requestFailed(404) {
                        return .invalidRememberedChoice(recordID: rememberedRecordID)
                    } catch is DecodingError {
                        return .invalidRememberedChoice(recordID: rememberedRecordID)
                    }
                }
                if let lyrics = try await service.lyrics(
                    for: track,
                    timeoutInterval: timeoutInterval,
                    searchMode: searchMode
                ) {
                    return .result(.available(lyrics))
                }
                return .result(.unavailable)
            }
            lookup = PendingLookup(
                id: lookupID,
                purpose: purpose,
                fingerprint: fingerprint,
                task: task
            )
            pendingLookups[track.id] = lookup
        }

        do {
            let taskResult = try await lookup.task.value
            let ownsLookup = pendingLookups[track.id]?.id == lookup.id
            if ownsLookup {
                pendingLookups.removeValue(forKey: track.id)
            }

            if case .invalidRememberedChoice(let recordID) = taskResult {
                guard ownsLookup else { throw CancellationError() }
                forgetRememberedChoice(for: track.id, ifMatching: recordID)
                cache.removeValue(forKey: track.id)
                return try await cachedResult(
                    for: track,
                    bypassCache: bypassCache,
                    purpose: purpose,
                    searchMode: searchMode
                )
            }

            guard case .result(let result) = taskResult else {
                throw CancellationError()
            }
            if ownsLookup {
                // A speculative miss must not suppress a later foreground
                // lookup, but successful prefetches remain reusable.
                switch (lookup.purpose, result) {
                case (.prefetch, .unavailable):
                    break
                default:
                    cache[track.id] = CacheEntry(
                        fingerprint: lookup.fingerprint,
                        result: result
                    )
                }
            }
            if purpose == .foreground {
                clearPrefetchBackoff()
            }
            return result
        } catch {
            if pendingLookups[track.id]?.id == lookup.id {
                pendingLookups.removeValue(forKey: track.id)
            }
            throw error
        }
    }

    private func apply(_ result: CachedResult) {
        switch result {
        case .available(let lyrics): phase = .available(lyrics)
        case .unavailable: phase = .unavailable
        }
    }

    private func cachedEntry(for track: Track) -> CacheEntry? {
        guard let entry = cache[track.id],
              entry.fingerprint == LookupFingerprint(track: track) else { return nil }
        return entry
    }

    private func trackForLookup(_ track: Track) -> Track {
        guard let duration = resolvedPlaybackDurations[track.id],
              Self.hasUsableDuration(duration),
              duration != track.duration else { return track }
        return Track(
            id: track.id,
            title: track.title,
            artist: track.artist,
            artworkURL: track.artworkURL,
            duration: duration,
            artistIDs: track.artistIDs,
            artistCredits: track.artistCredits,
            albumID: track.albumID,
            albumName: track.albumName,
            viewCount: track.viewCount
        )
    }

    private static func hasUsableDuration(_ duration: Double) -> Bool {
        duration.isFinite && duration >= 1
    }

    private func rememberedChoice(for track: Track) -> RememberedChoice? {
        guard let choice = rememberedChoices[track.id] else { return nil }
        guard choice.fingerprint == ChoiceFingerprint(track: track) else {
            rememberedChoices.removeValue(forKey: track.id)
            persistRememberedChoices()
            return nil
        }
        return choice
    }

    private func forgetRememberedChoice(for trackID: String, ifMatching recordID: Int) {
        guard rememberedChoices[trackID]?.recordID == recordID else { return }
        rememberedChoices.removeValue(forKey: trackID)
        persistRememberedChoices()
    }

    private func loadRememberedChoices() {
        guard let data = defaults.data(forKey: choiceStorageKey) else { return }
        do {
            rememberedChoices = try JSONDecoder().decode(
                [String: RememberedChoice].self,
                from: data
            ).filter { !$0.key.isEmpty && $0.value.recordID > 0 }
            trimRememberedChoicesIfNeeded()
        } catch {
            AppErrorReporter.record(
                error,
                source: "Lyrics Choices",
                message: "Unable to load remembered lyrics choices."
            )
        }
    }

    private func persistRememberedChoices() {
        do {
            defaults.set(
                try JSONEncoder().encode(rememberedChoices),
                forKey: choiceStorageKey
            )
        } catch {
            AppErrorReporter.record(
                error,
                source: "Lyrics Choices",
                message: "Unable to save a lyrics choice."
            )
        }
    }

    private func trimRememberedChoicesIfNeeded() {
        guard rememberedChoices.count > maximumRememberedChoiceCount else { return }
        let excessCount = rememberedChoices.count - maximumRememberedChoiceCount
        for trackID in rememberedChoices
            .sorted(by: { $0.value.selectedAt < $1.value.selectedAt })
            .prefix(excessCount)
            .map(\.key) {
            rememberedChoices.removeValue(forKey: trackID)
        }
    }

    nonisolated private static func normalizedChoiceField(_ value: String) -> String {
        value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func errorMessage(for error: Error) -> String {
        guard let urlError = error as? URLError else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .timedOut:
            return "The lyrics service took too long to respond. Please try again."
        case .notConnectedToInternet, .networkConnectionLost:
            return "Connect to the internet and try loading the lyrics again."
        default:
            return error.localizedDescription
        }
    }
}
