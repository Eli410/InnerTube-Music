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

enum LyricsSearchMode {
    case basic
    case expanded
    case retry
}

struct LyricsService {
    private static let endpoint = URL(string: "https://lrclib.net/api")!
    private static let userAgent = "InnerTubeMusic/1.0 (+https://github.com/Eli410/InnerTube-Music)"
    private static let matchingLocale = Locale(identifier: "en_US_POSIX")
    private static let defaultMaximumAttemptTimeout: TimeInterval = 15

    private enum SearchScope: Hashable {
        case metadata
        case transliteratedMetadata
        case album
        case titleOnly
        case freeText
    }

    private struct SearchQueryKey: Hashable {
        let freeText: String?
        let trackName: String?
        let artistName: String?
        let albumName: String?
    }

    private struct SearchQuery {
        let key: SearchQueryKey
        let scope: SearchScope

        var freeText: String? { key.freeText }
        var trackName: String? { key.trackName }
        var artistName: String? { key.artistName }
        var albumName: String? { key.albumName }
    }

    private enum RecordKey: Hashable {
        case id(Int)
        case metadata(
            trackName: String,
            artistName: String,
            albumName: String,
            durationMilliseconds: Int,
            syncedLyrics: String,
            lyricsfile: String
        )
    }

    private struct SearchCandidate {
        let record: LRCLIBRecord
        var scopes: Set<SearchScope>
    }

    private struct ArtistCredit {
        let primaryArtists: Set<String>
        let featuredArtists: Set<String>
        let hasFeaturedArtists: Bool

        var allArtists: Set<String> {
            primaryArtists.union(featuredArtists)
        }
    }

    private struct MatchedRecord {
        let record: LRCLIBRecord
        let titleQuality: Int
        let artistQuality: Int
        let albumQuality: Int
        let durationDifference: Double

        var durationQuality: Int {
            if durationDifference <= 1 { return 2 }
            if durationDifference <= 2 { return 1 }
            return 0
        }

        func hasSameConfidence(as other: MatchedRecord) -> Bool {
            titleQuality == other.titleQuality &&
                artistQuality == other.artistQuality &&
                albumQuality == other.albumQuality &&
                durationQuality == other.durationQuality
        }
    }

    private struct AliasMatchedRecord {
        let match: MatchedRecord
        let artistIdentity: String
    }

    private struct SelectableCandidate {
        let match: MatchedRecord
        let candidate: LyricsSearchCandidate
    }

    private struct MatchedLyrics {
        let lyrics: SyncedLyrics
    }

    private struct DataResponse: @unchecked Sendable {
        let data: Data
        let response: URLResponse
    }

    private let session: URLSession
    private let maximumAttemptTimeout: TimeInterval

    init(
        session: URLSession = .shared,
        maximumAttemptTimeout: TimeInterval = Self.defaultMaximumAttemptTimeout
    ) {
        self.session = session
        self.maximumAttemptTimeout = max(maximumAttemptTimeout, 0.05)
    }

    func lyrics(
        for track: Track,
        timeoutInterval: TimeInterval = 20,
        searchMode: LyricsSearchMode = .expanded
    ) async throws -> SyncedLyrics? {
        guard track.duration.isFinite, track.duration >= 1 else { return nil }

        let deadline = ProcessInfo.processInfo.systemUptime + max(timeoutInterval, 1)
        var candidatesByKey: [RecordKey: SearchCandidate] = [:]
        var candidateOrder: [RecordKey] = []
        var firstSearchError: Error?

        func collect(_ records: [LRCLIBRecord], scope: SearchScope) {
            for record in records {
                let key = Self.recordKey(for: record)
                if var candidate = candidatesByKey[key] {
                    candidate.scopes.insert(scope)
                    candidatesByKey[key] = candidate
                } else {
                    candidatesByKey[key] = SearchCandidate(record: record, scopes: [scope])
                    candidateOrder.append(key)
                }
            }
        }

        for query in Self.searchQueries(for: track, mode: searchMode) {
            try Task.checkCancellation()
            let remainingTime = deadline - ProcessInfo.processInfo.systemUptime
            guard remainingTime > 0 else {
                if firstSearchError == nil { firstSearchError = URLError(.timedOut) }
                break
            }

            let searchResults: [LRCLIBRecord]
            do {
                searchResults = try await retryingTransientFailures(deadline: deadline) {
                    try await search(query, timeoutInterval: $0)
                }
            } catch {
                if Self.isCancellation(error) { throw error }
                if Self.isTransientFailure(error) {
                    firstSearchError = error
                    break
                }
                if firstSearchError == nil { firstSearchError = error }
                continue
            }
            collect(searchResults, scope: query.scope)

            if let lyrics = definitiveLyrics(in: searchResults, for: track) {
                return lyrics
            }
        }
        let candidates = candidateOrder.compactMap { candidatesByKey[$0] }
        if let match = bestLyrics(in: candidates.map(\.record), for: track) {
            return match.lyrics
        }
        if let lyrics = bestArtistAliasLyrics(in: candidates, for: track) {
            return lyrics
        }
        if let firstSearchError { throw firstSearchError }
        return nil
    }

    func broaderLyricsCandidates(
        for track: Track,
        timeoutInterval: TimeInterval = 30,
        maximumResults: Int = 4
    ) async throws -> [LyricsSearchCandidate] {
        guard track.duration.isFinite, track.duration >= 1 else { return [] }
        let resultLimit = min(max(maximumResults, 0), 4)
        guard resultLimit > 0 else { return [] }

        let deadline = ProcessInfo.processInfo.systemUptime + max(timeoutInterval, 1)
        var candidatesByKey: [RecordKey: SearchCandidate] = [:]
        var candidateOrder: [RecordKey] = []
        var firstSearchError: Error?

        func collect(_ records: [LRCLIBRecord], scope: SearchScope) {
            for record in records {
                let key = Self.recordKey(for: record)
                if var candidate = candidatesByKey[key] {
                    candidate.scopes.insert(scope)
                    candidatesByKey[key] = candidate
                } else {
                    candidatesByKey[key] = SearchCandidate(record: record, scopes: [scope])
                    candidateOrder.append(key)
                }
            }
        }

        for query in Self.searchQueries(for: track, mode: .retry) {
            try Task.checkCancellation()
            let remainingTime = deadline - ProcessInfo.processInfo.systemUptime
            guard remainingTime > 0 else {
                if firstSearchError == nil { firstSearchError = URLError(.timedOut) }
                break
            }

            do {
                let records = try await retryingTransientFailures(deadline: deadline) {
                    try await search(query, timeoutInterval: $0)
                }
                collect(records, scope: query.scope)
                let collected = candidateOrder.compactMap { candidatesByKey[$0] }
                let selectable = selectableLyricsCandidates(
                    in: collected,
                    for: track,
                    limit: resultLimit
                )
                if selectable.count == resultLimit {
                    return selectable
                }
            } catch {
                if Self.isCancellation(error) { throw error }
                if Self.isTransientFailure(error) {
                    firstSearchError = error
                    break
                }
                if firstSearchError == nil { firstSearchError = error }
            }
        }

        let collected = candidateOrder.compactMap { candidatesByKey[$0] }
        let selectable = selectableLyricsCandidates(
            in: collected,
            for: track,
            limit: resultLimit
        )
        if !selectable.isEmpty { return selectable }
        if let firstSearchError { throw firstSearchError }
        return []
    }

    func lyrics(
        recordID: Int,
        for track: Track,
        timeoutInterval: TimeInterval = 20
    ) async throws -> SyncedLyrics? {
        guard track.duration.isFinite, track.duration >= 1 else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + max(timeoutInterval, 1)
        let selectedRecord = try await retryingTransientFailures(deadline: deadline) {
            try await fetchRecord(id: recordID, timeoutInterval: $0)
        }
        return parsedLyrics(from: selectedRecord, track: track).first
    }

    private func retryingTransientFailures<T>(
        deadline: TimeInterval,
        operation: (TimeInterval) async throws -> T
    ) async throws -> T {
        var retryCount = 0
        while true {
            try Task.checkCancellation()
            let remainingTime = deadline - ProcessInfo.processInfo.systemUptime
            guard remainingTime > 0 else { throw URLError(.timedOut) }

            do {
                return try await operation(min(maximumAttemptTimeout, remainingTime))
            } catch {
                if Self.isCancellation(error) { throw error }
                guard retryCount == 0, Self.isTransientFailure(error) else { throw error }
                retryCount += 1
            }
        }
    }

    private func search(
        _ query: SearchQuery,
        timeoutInterval: TimeInterval
    ) async throws -> [LRCLIBRecord] {
        var components = URLComponents(
            url: Self.endpoint.appendingPathComponent("search"),
            resolvingAgainstBaseURL: false
        )!
        if let freeText = query.freeText {
            components.queryItems = [URLQueryItem(name: "q", value: freeText)]
        } else if let trackName = query.trackName {
            components.queryItems = [URLQueryItem(name: "track_name", value: trackName)]
            if let artistName = query.artistName {
                components.queryItems?.append(URLQueryItem(name: "artist_name", value: artistName))
            }
            if let albumName = query.albumName {
                components.queryItems?.append(URLQueryItem(name: "album_name", value: albumName))
            }
        }

        let (data, response) = try await request(
            components.url!,
            timeoutInterval: timeoutInterval
        )
        guard (200...299).contains(response.statusCode) else {
            throw LyricsServiceError.requestFailed(response.statusCode)
        }
        return try JSONDecoder().decode([LRCLIBRecord].self, from: data)
    }

    private func fetchRecord(
        id: Int,
        timeoutInterval: TimeInterval
    ) async throws -> LRCLIBRecord {
        let url = Self.endpoint
            .appendingPathComponent("get")
            .appendingPathComponent(String(id))
        let (data, response) = try await request(url, timeoutInterval: timeoutInterval)
        guard (200...299).contains(response.statusCode) else {
            throw LyricsServiceError.requestFailed(response.statusCode)
        }
        return try JSONDecoder().decode(LRCLIBRecord.self, from: data)
    }

    private func request(
        _ url: URL,
        timeoutInterval: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        let boundedTimeout = max(timeoutInterval, 0.01)
        var request = URLRequest(
            url: url,
            timeoutInterval: boundedTimeout
        )
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let session = session
        let result = try await withThrowingTaskGroup(of: DataResponse.self) { group in
            group.addTask {
                let (data, response) = try await session.data(for: request)
                return DataResponse(data: data, response: response)
            }
            group.addTask {
                let nanoseconds = UInt64((boundedTimeout * 1_000_000_000).rounded(.up))
                try await Task.sleep(nanoseconds: max(nanoseconds, 1))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw URLError(.unknown)
            }
            return result
        }
        try Task.checkCancellation()
        guard let http = result.response as? HTTPURLResponse else {
            throw LyricsServiceError.invalidResponse
        }
        return (result.data, http)
    }

    static func isTransientFailure(_ error: Error) -> Bool {
        if isCancellation(error) { return false }
        if case LyricsServiceError.requestFailed(let status) = error {
            return status == 408 || status == 425 || status == 429 || (500...599).contains(status)
        }
        guard let code = (error as? URLError)?.code else { return false }
        return [
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
            .notConnectedToInternet,
            .resourceUnavailable,
            .backgroundSessionWasDisconnected
        ].contains(code)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError ||
            Task.isCancelled ||
            (error as? URLError)?.code == .cancelled
    }

    private func bestLyrics(in records: [LRCLIBRecord], for track: Track) -> MatchedLyrics? {
        let matches = rankedMatches(records, for: track)
        return bestLyrics(in: matches, for: track)
    }

    private func definitiveLyrics(
        in records: [LRCLIBRecord],
        for track: Track
    ) -> SyncedLyrics? {
        let trackHasAlbum = track.albumName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
        let matches = rankedMatches(records, for: track).filter { match in
            match.titleQuality == 3 &&
                match.artistQuality == 3 &&
                match.durationDifference <= 1 &&
                (!trackHasAlbum || match.albumQuality > 0)
        }
        return bestLyrics(in: matches, for: track)?.lyrics
    }

    private func bestLyrics(in matches: [MatchedRecord], for track: Track) -> MatchedLyrics? {
        var index = matches.startIndex

        while index < matches.endIndex {
            let confidence = matches[index]
            var results: [SyncedLyrics] = []
            while index < matches.endIndex, matches[index].hasSameConfidence(as: confidence) {
                results.append(contentsOf: parsedLyrics(from: matches[index].record, track: track))
                index += 1
            }

            if let word = results.first(where: { $0.precision == .word }) {
                return MatchedLyrics(lyrics: word)
            }
            if let mixed = results.first(where: { $0.precision == .mixed }) {
                return MatchedLyrics(lyrics: mixed)
            }
            if let line = results.first(where: { $0.precision == .line }) {
                return MatchedLyrics(lyrics: line)
            }
        }
        return nil
    }

    private func rankedMatches(_ records: [LRCLIBRecord], for track: Track) -> [MatchedRecord] {
        records
            .compactMap { record -> MatchedRecord? in
                guard !record.instrumental,
                      record.hasSyncedLyrics,
                      let duration = record.duration else { return nil }
                let durationDifference = abs(duration - track.duration)
                let titleQuality = Self.titleMatchQuality(
                    record.trackName ?? record.name ?? "",
                    track: track
                )
                let recordArtist = record.artistName ?? ""
                let artistQuality = Self.artistMatchQuality(recordArtist, track: track)
                let albumQuality = Self.albumMatchQuality(record.albumName, track.albumName)
                let maximumDurationDifference: Double = titleQuality == 3 && artistQuality == 3
                    ? 8
                    : 3
                let usesHanTransliteration = artistQuality == 1 &&
                    (Self.containsHanScript(recordArtist) || Self.containsHanScript(track.artist))
                guard durationDifference <= maximumDurationDifference,
                      titleQuality > 0,
                      artistQuality > 0,
                      !usesHanTransliteration ||
                        (titleQuality >= 2 && durationDifference <= 1) else { return nil }
                return MatchedRecord(
                    record: record,
                    titleQuality: titleQuality,
                    artistQuality: artistQuality,
                    albumQuality: albumQuality,
                    durationDifference: durationDifference
                )
            }
            .sorted(by: Self.matchSort)
    }

    private func selectableLyricsCandidates(
        in candidates: [SearchCandidate],
        for track: Track,
        limit: Int
    ) -> [LyricsSearchCandidate] {
        candidates
            .compactMap { candidate -> SelectableCandidate? in
                let record = candidate.record
                guard let id = record.id,
                      !record.instrumental,
                      record.hasSyncedLyrics,
                      let duration = record.duration else { return nil }

                let recordTitle = record.trackName ?? record.name ?? ""
                let recordArtist = record.artistName ?? ""
                let titleQuality = Self.titleMatchQuality(recordTitle, track: track)
                let artistQuality = Self.artistMatchQuality(recordArtist, track: track)
                let albumQuality = Self.albumMatchQuality(record.albumName, track.albumName)
                let durationDifference = abs(duration - track.duration)

                if artistQuality > 0 {
                    let maximumDurationDifference: Double = titleQuality == 3 && artistQuality == 3
                        ? 8
                        : 3
                    let usesHanTransliteration = artistQuality == 1 &&
                        (Self.containsHanScript(recordArtist) || Self.containsHanScript(track.artist))
                    guard titleQuality > 0,
                          durationDifference <= maximumDurationDifference,
                          !usesHanTransliteration ||
                            (titleQuality >= 2 && durationDifference <= 1) else { return nil }
                } else {
                    let cameFromBroadQuery = candidate.scopes.contains(.album) ||
                        candidate.scopes.contains(.titleOnly) ||
                        candidate.scopes.contains(.freeText) ||
                        candidate.scopes.contains(.transliteratedMetadata)
                    guard cameFromBroadQuery,
                          titleQuality >= 2,
                          durationDifference <= 2,
                          !Self.albumsClearlyConflict(record.albumName, track.albumName) else {
                        return nil
                    }
                }

                guard let lyrics = parsedLyrics(from: record, track: track).first else {
                    return nil
                }
                let title = recordTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let artist = recordArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                return SelectableCandidate(
                    match: MatchedRecord(
                        record: record,
                        titleQuality: titleQuality,
                        artistQuality: artistQuality,
                        albumQuality: albumQuality,
                        durationDifference: durationDifference
                    ),
                    candidate: LyricsSearchCandidate(
                        id: id,
                        title: title.isEmpty ? track.title : title,
                        artist: artist.isEmpty ? "Unknown Artist" : artist,
                        lyrics: lyrics
                    )
                )
            }
            .sorted { lhs, rhs in
                if Self.matchSort(lhs.match, rhs.match) { return true }
                if Self.matchSort(rhs.match, lhs.match) { return false }
                let lhsPrecision = Self.precisionRank(lhs.candidate.lyrics.precision)
                let rhsPrecision = Self.precisionRank(rhs.candidate.lyrics.precision)
                if lhsPrecision != rhsPrecision { return lhsPrecision < rhsPrecision }
                return lhs.candidate.id < rhs.candidate.id
            }
            .prefix(limit)
            .map(\.candidate)
    }

    private static func matchSort(_ lhs: MatchedRecord, _ rhs: MatchedRecord) -> Bool {
        if lhs.titleQuality != rhs.titleQuality { return lhs.titleQuality > rhs.titleQuality }
        if lhs.artistQuality != rhs.artistQuality { return lhs.artistQuality > rhs.artistQuality }
        if lhs.albumQuality != rhs.albumQuality { return lhs.albumQuality > rhs.albumQuality }
        if lhs.durationQuality != rhs.durationQuality { return lhs.durationQuality > rhs.durationQuality }
        return lhs.durationDifference < rhs.durationDifference
    }

    private func bestArtistAliasLyrics(
        in candidates: [SearchCandidate],
        for track: Track
    ) -> SyncedLyrics? {
        let matches = candidates.compactMap { candidate -> AliasMatchedRecord? in
            guard candidate.scopes.contains(.album) ||
                    candidate.scopes.contains(.titleOnly) ||
                    candidate.scopes.contains(.freeText) else {
                return nil
            }
            let record = candidate.record
            guard !record.instrumental,
                  record.hasSyncedLyrics,
                  let duration = record.duration else { return nil }

            let recordTitle = record.trackName ?? record.name ?? ""
            let recordArtist = record.artistName ?? ""
            let durationDifference = abs(duration - track.duration)
            let titleQuality = Self.titleMatchQuality(recordTitle, track: track)
            guard titleQuality >= 2,
                  durationDifference <= 1,
                  Self.artistMatchQuality(recordArtist, track: track) == 0,
                  !Self.albumsClearlyConflict(record.albumName, track.albumName) else {
                return nil
            }

            let albumQuality = Self.albumMatchQuality(record.albumName, track.albumName)
            guard albumQuality > 0 ||
                    Self.usesDifferentScriptFamilies(recordArtist, track.artist) ||
                    Self.isPlaceholderArtist(track.artist) else {
                return nil
            }
            let artistIdentity = Self.artistIdentityKey(recordArtist)
            guard !artistIdentity.isEmpty else { return nil }
            return AliasMatchedRecord(
                match: MatchedRecord(
                    record: record,
                    titleQuality: titleQuality,
                    artistQuality: 1,
                    albumQuality: albumQuality,
                    durationDifference: durationDifference
                ),
                artistIdentity: artistIdentity
            )
        }

        let groups = Dictionary(grouping: matches, by: \.artistIdentity)
        guard !groups.isEmpty else { return nil }
        let albumBackedGroups = Set(
            matches
                .filter { $0.match.albumQuality > 0 }
                .map(\.artistIdentity)
        )

        let selectedIdentity: String
        if albumBackedGroups.count == 1, let identity = albumBackedGroups.first {
            selectedIdentity = identity
        } else if albumBackedGroups.count > 1 {
            return nil
        } else if groups.count == 1, let identity = groups.keys.first {
            selectedIdentity = identity
        } else {
            return nil
        }

        guard let selected = groups[selectedIdentity] else { return nil }
        return bestLyrics(
            in: selected.map(\.match).sorted(by: Self.matchSort),
            for: track
        )?.lyrics
    }

    private func parsedLyrics(from record: LRCLIBRecord, track: Track) -> [SyncedLyrics] {
        guard !record.instrumental,
              record.hasSyncedLyrics else {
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

    private static func searchQueries(
        for track: Track,
        mode: LyricsSearchMode
    ) -> [SearchQuery] {
        let titles = trackTitleVariants(for: track)
        guard let rawTitle = titles.first else { return [] }
        let artists = artistSearchVariants(for: track)
        guard let rawArtist = artists.first else { return [] }

        var queries: [SearchQuery] = []
        var seen: Set<SearchQueryKey> = []
        func append(
            _ title: String,
            artist: String?,
            album: String? = nil,
            scope: SearchScope
        ) {
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { return }
            let key = SearchQueryKey(
                freeText: nil,
                trackName: cleanTitle,
                artistName: cleanArtist?.isEmpty == false ? cleanArtist : nil,
                albumName: cleanAlbum?.isEmpty == false ? cleanAlbum : nil
            )
            if seen.insert(key).inserted {
                queries.append(SearchQuery(key: key, scope: scope))
            }
        }

        func appendFreeText(_ values: [String]) {
            let value = values
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !value.isEmpty else { return }
            let key = SearchQueryKey(
                freeText: value,
                trackName: nil,
                artistName: nil,
                albumName: nil
            )
            if seen.insert(key).inserted {
                queries.append(SearchQuery(key: key, scope: .freeText))
            }
        }

        append(rawTitle, artist: rawArtist, scope: .metadata)
        if case .basic = mode { return queries }

        if let firstFallback = titles.dropFirst().first {
            append(firstFallback, artist: rawArtist, scope: .metadata)
        }
        if let baseTitle = titles.last {
            append(baseTitle, artist: rawArtist, scope: .metadata)

            for artist in artists.dropFirst() {
                append(baseTitle, artist: artist, scope: .metadata)
            }

            let latinTitle = transliteratedSearchValue(baseTitle) ?? baseTitle
            for artist in artists {
                let latinArtist = transliteratedArtistSearchValue(artist) ?? artist
                if latinTitle != baseTitle || latinArtist != artist {
                    append(
                        latinTitle,
                        artist: latinArtist,
                        scope: .transliteratedMetadata
                    )
                }
            }
            if let albumName = track.albumName,
               !albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                append(baseTitle, artist: nil, album: albumName, scope: .album)
            }
            if case .retry = mode {
                if let albumName = track.albumName {
                    appendFreeText([baseTitle, albumName, rawArtist])
                }
                for artist in artists.prefix(3) {
                    appendFreeText([baseTitle, artist])
                }
            }
            append(baseTitle, artist: nil, scope: .titleOnly)
            if latinTitle != baseTitle {
                append(latinTitle, artist: nil, scope: .titleOnly)
            }
        }
        guard mode == .retry else { return queries }
        let basicQuery = SearchQueryKey(
            freeText: nil,
            trackName: rawTitle,
            artistName: rawArtist,
            albumName: nil
        )
        return queries.filter { $0.key != basicQuery }
    }

    private static func artistSearchVariants(for track: Track) -> [String] {
        var variants: [String] = []
        func append(_ value: String) {
            for candidate in artistNameVariants(value) where !variants.contains(candidate) {
                variants.append(candidate)
            }
        }

        append(track.artist)
        for credit in track.artistCredits ?? [] {
            append(credit.name)
        }
        if isPlaceholderArtist(track.artist) {
            for inferredArtist in inferredArtistNames(from: track.title) {
                append(inferredArtist)
            }
        }
        return variants
    }

    private static func inferredArtistNames(from rawTitle: String) -> [String] {
        var values: [String] = []
        func append(_ value: String) {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty,
                  !isPlaceholderArtist(clean),
                  !values.contains(clean) else { return }
            values.append(clean)
        }

        for title in titleVariants(rawTitle) {
            let fullRange = NSRange(title.startIndex..<title.endIndex, in: title)
            if let separator = artistTitleSeparatorExpression.firstMatch(in: title, range: fullRange),
               let separatorRange = Range(separator.range, in: title) {
                append(String(title[..<separatorRange.lowerBound]))
            }
            if let match = quotedArtistTitleExpression.firstMatch(in: title, range: fullRange),
               let artistRange = Range(match.range(at: 1), in: title) {
                append(String(title[artistRange]))
            }
        }
        return values
    }

    private static func trackTitleVariants(for track: Track) -> [String] {
        var variants: [String] = []
        func appendTitleVariants(_ value: String) {
            for candidate in titleVariants(value) where !variants.contains(candidate) {
                variants.append(candidate)
            }
        }

        appendTitleVariants(track.title)
        let decoratedVariants = variants
        let artists = artistSearchVariants(for: track)
        for value in decoratedVariants {
            if let stripped = strippingArtistCredit(from: value, artists: artists) {
                appendTitleVariants(stripped)
            }
            if let stripped = strippingQuotedArtistPrefix(from: value, artists: artists) {
                appendTitleVariants(stripped)
            }
        }
        return variants
    }

    private static func titleMatchQuality(_ lhs: String, track: Track) -> Int {
        var best = titleMatchQuality(lhs, track.title)
        guard best < 3 else { return best }

        for variant in trackTitleVariants(for: track).dropFirst() {
            let variantQuality = titleMatchQuality(lhs, variant)
            if variantQuality == 3 {
                // A title made exact by safely removing presentation or artist
                // text remains slightly less certain than untouched metadata.
                best = max(best, 2)
            } else {
                best = max(best, variantQuality)
            }
        }
        return best
    }

    private static func titleMatchQuality(_ lhs: String, _ rhs: String) -> Int {
        let left = normalizedWords(lhs)
        let right = normalizedWords(rhs)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 3 }

        let leftAliases = Set(titleVariants(lhs).map(normalizedWords).filter { !$0.isEmpty })
        let rightAliases = Set(titleVariants(rhs).map(normalizedWords).filter { !$0.isEmpty })
        if !leftAliases.isDisjoint(with: rightAliases) { return 2 }

        guard containsSupportedTransliterationScript(lhs) ||
                containsSupportedTransliterationScript(rhs) else { return 0 }
        let leftLatinAliases = Set(titleVariants(lhs).map(transliteratedNormalizedWords).filter { !$0.isEmpty })
        let rightLatinAliases = Set(titleVariants(rhs).map(transliteratedNormalizedWords).filter { !$0.isEmpty })
        return leftLatinAliases.isDisjoint(with: rightLatinAliases) ? 0 : 1
    }

    private static func artistMatchQuality(_ lhs: String, _ rhs: String) -> Int {
        artistNameVariants(lhs).reduce(0) { best, leftVariant in
            artistNameVariants(rhs).reduce(best) { current, rightVariant in
                max(current, singleArtistMatchQuality(leftVariant, rightVariant))
            }
        }
    }

    private static func artistMatchQuality(_ lhs: String, track: Track) -> Int {
        var best = artistMatchQuality(lhs, track.artist)
        for artist in artistSearchVariants(for: track).dropFirst() {
            let quality = artistMatchQuality(lhs, artist)
            best = max(best, quality == 3 ? 2 : quality)
        }
        return best
    }

    private static func isPlaceholderArtist(_ value: String) -> Bool {
        let normalized = normalizedWords(value)
        return normalized == "unknown artist" || normalized == "unknown"
    }

    private static func singleArtistMatchQuality(_ lhs: String, _ rhs: String) -> Int {
        let left = normalizedWords(lhs)
        let right = normalizedWords(rhs)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 3 }

        let leftCredit = artistCredit(lhs)
        let rightCredit = artistCredit(rhs)
        guard !leftCredit.primaryArtists.isEmpty,
              !rightCredit.primaryArtists.isEmpty else { return 0 }
        if leftCredit.allArtists == rightCredit.allArtists { return 3 }
        if featuredArtistCreditsMatch(leftCredit, rightCredit) { return 2 }

        guard containsSupportedTransliterationScript(lhs) ||
                containsSupportedTransliterationScript(rhs) ||
                containsHanScript(lhs) ||
                containsHanScript(rhs) else { return 0 }
        let transliteratedLeftCredit = artistCredit(lhs, transliterating: true)
        let transliteratedRightCredit = artistCredit(rhs, transliterating: true)
        if transliteratedLeftCredit.allArtists == transliteratedRightCredit.allArtists { return 1 }
        if featuredArtistCreditsMatch(transliteratedLeftCredit, transliteratedRightCredit) { return 1 }
        let compactedLeftCredit = compactedArtistCredit(transliteratedLeftCredit)
        let compactedRightCredit = compactedArtistCredit(transliteratedRightCredit)
        if compactedLeftCredit.allArtists == compactedRightCredit.allArtists { return 1 }
        if featuredArtistCreditsMatch(compactedLeftCredit, compactedRightCredit) { return 1 }
        return 0
    }

    private static func compactedArtistCredit(_ credit: ArtistCredit) -> ArtistCredit {
        ArtistCredit(
            primaryArtists: Set(credit.primaryArtists.map(compactedWords).filter { !$0.isEmpty }),
            featuredArtists: Set(credit.featuredArtists.map(compactedWords).filter { !$0.isEmpty }),
            hasFeaturedArtists: credit.hasFeaturedArtists
        )
    }

    private static func compactedWords(_ value: String) -> String {
        normalizedWords(value).replacingOccurrences(of: " ", with: "")
    }

    private static let bilingualArtistExpression = try! NSRegularExpression(
        pattern: #"^\s*(.+?)\s*[\(（]([^\)）]+)[\)）]\s*$"#
    )
    private static let bilingualArtistSlashExpression = try! NSRegularExpression(
        pattern: #"\s*(?:/|／)\s*"#
    )
    private static let topicChannelArtistExpression = try! NSRegularExpression(
        pattern: #"\s*[-–—]\s*topic\s*$"#,
        options: .caseInsensitive
    )
    private static let vevoChannelArtistExpression = try! NSRegularExpression(
        pattern: #"\s*vevo\s*$"#,
        options: .caseInsensitive
    )

    private static func artistNameVariants(_ value: String) -> [String] {
        let original = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return [] }
        var variants = [original]

        func append(_ candidate: String) {
            let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !variants.contains(clean) else { return }
            variants.append(clean)
        }

        let fullRange = NSRange(original.startIndex..<original.endIndex, in: original)
        if let match = bilingualArtistExpression.firstMatch(in: original, range: fullRange),
           let baseRange = Range(match.range(at: 1), in: original),
           let aliasRange = Range(match.range(at: 2), in: original) {
            let base = String(original[baseRange])
            let alias = String(original[aliasRange])
            if usesDifferentScriptFamilies(base, alias) {
                append(base)
                append(alias)
            }
        }

        let slashParts = original.components(separatedBy: bilingualArtistSlashExpression)
        if slashParts.count == 2,
           usesDifferentScriptFamilies(slashParts[0], slashParts[1]) {
            append(slashParts[0])
            append(slashParts[1])
        }

        for expression in [topicChannelArtistExpression, vevoChannelArtistExpression] {
            let range = NSRange(original.startIndex..<original.endIndex, in: original)
            if let match = expression.firstMatch(in: original, range: range),
               let matchRange = Range(match.range, in: original) {
                append(String(original[..<matchRange.lowerBound]))
            }
        }
        return variants
    }

    private static func featuredArtistCreditsMatch(
        _ lhs: ArtistCredit,
        _ rhs: ArtistCredit
    ) -> Bool {
        guard lhs.hasFeaturedArtists || rhs.hasFeaturedArtists,
              lhs.primaryArtists == rhs.primaryArtists else { return false }
        if !lhs.hasFeaturedArtists || !rhs.hasFeaturedArtists { return true }
        return lhs.featuredArtists.isSubset(of: rhs.featuredArtists) ||
            rhs.featuredArtists.isSubset(of: lhs.featuredArtists)
    }

    private static let featuredArtistExpression = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])(?:feat\.?|ft\.?|featuring|with)(?![\p{L}\p{N}])"#,
        options: .caseInsensitive
    )

    private static func artistCredit(
        _ value: String,
        transliterating: Bool = false
    ) -> ArtistCredit {
        let compatible = value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: matchingLocale
        )
        let fullRange = NSRange(compatible.startIndex..<compatible.endIndex, in: compatible)
        guard let match = featuredArtistExpression.firstMatch(in: compatible, range: fullRange),
              let syntaxRange = Range(match.range, in: compatible) else {
            return ArtistCredit(
                primaryArtists: Set(artistParts(compatible, transliterating: transliterating)),
                featuredArtists: [],
                hasFeaturedArtists: false
            )
        }

        let primary = String(compatible[..<syntaxRange.lowerBound])
        let featured = String(compatible[syntaxRange.upperBound...])
        let primaryArtists = Set(artistParts(primary, transliterating: transliterating))
        let featuredArtists = Set(artistParts(featured, transliterating: transliterating))
        guard !primaryArtists.isEmpty, !featuredArtists.isEmpty else {
            return ArtistCredit(
                primaryArtists: Set(artistParts(compatible, transliterating: transliterating)),
                featuredArtists: [],
                hasFeaturedArtists: false
            )
        }
        return ArtistCredit(
            primaryArtists: primaryArtists,
            featuredArtists: featuredArtists,
            hasFeaturedArtists: true
        )
    }

    private static func titleVariants(_ value: String) -> [String] {
        var variants: [String] = []
        var current = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return [] }

        func appendCurrent() {
            guard !current.isEmpty, variants.last != current else { return }
            variants.append(current)
        }

        appendCurrent()
        while let stripped = strippingTrailingDecoration(from: current), stripped != current {
            current = stripped
            appendCurrent()
        }
        return variants
    }

    private static let trailingBracketExpression = try! NSRegularExpression(
        pattern: #"\s*[\(\[\{（［【]([^\)\]\}）］】]+)[\)\]\}）］】]\s*$"#
    )
    private static let trailingSuffixExpression = try! NSRegularExpression(
        pattern: #"\s+(?:-|–|—|\|)\s*(.+?)\s*$"#
    )
    private static let trailingBarePresentationExpression = try! NSRegularExpression(
        pattern: #"\s+((?:(?:official|music)\s+)*(?:audio|video|lyric(?:s)?(?:\s+video)?|visuali[sz]er|mv)(?:\s+(?:hd|4k))?)\s*$"#,
        options: .caseInsensitive
    )
    private static let artistTitleSeparatorExpression = try! NSRegularExpression(
        pattern: #"\s+(?:-|–|—|\|)\s+"#
    )
    private static let quotedArtistTitleExpression = try! NSRegularExpression(
        pattern: #"^\s*(.+?)\s+(?:'([^']+)'|\"([^\"]+)\"|“([^”]+)”|‘([^’]+)’)\s*$"#
    )

    private static func strippingTrailingDecoration(from value: String) -> String? {
        let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
        if let match = trailingBracketExpression.firstMatch(in: value, range: fullRange),
           let matchRange = Range(match.range(at: 0), in: value),
           let contentRange = Range(match.range(at: 1), in: value),
           isTitleDecoration(String(value[contentRange])) {
            let stripped = String(value[..<matchRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped.isEmpty ? nil : stripped
        }

        if let match = trailingSuffixExpression.firstMatch(in: value, range: fullRange),
           let matchRange = Range(match.range(at: 0), in: value),
           let contentRange = Range(match.range(at: 1), in: value),
           isTitleDecoration(String(value[contentRange])) {
            let stripped = String(value[..<matchRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped.isEmpty ? nil : stripped
        }

        if let match = trailingBarePresentationExpression.firstMatch(in: value, range: fullRange),
           let matchRange = Range(match.range(at: 0), in: value),
           let contentRange = Range(match.range(at: 1), in: value),
           isTitleDecoration(String(value[contentRange])) {
            let stripped = String(value[..<matchRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped.isEmpty ? nil : stripped
        }
        return nil
    }

    private static func strippingArtistCredit(
        from value: String,
        artists: [String]
    ) -> String? {
        let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
        let matches = artistTitleSeparatorExpression.matches(in: value, range: fullRange)

        for match in matches {
            guard let separator = Range(match.range, in: value) else { continue }
            let left = String(value[..<separator.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(value[separator.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if artistValue(left, matchesAnyOf: artists), !right.isEmpty {
                return right
            }
        }

        for match in matches.reversed() {
            guard let separator = Range(match.range, in: value) else { continue }
            let left = String(value[..<separator.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(value[separator.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if artistValue(right, matchesAnyOf: artists), !left.isEmpty {
                return left
            }
        }
        return nil
    }

    private static func strippingQuotedArtistPrefix(
        from value: String,
        artists: [String]
    ) -> String? {
        let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = quotedArtistTitleExpression.firstMatch(in: value, range: fullRange),
              let artistRange = Range(match.range(at: 1), in: value),
              artistValue(String(value[artistRange]), matchesAnyOf: artists) else { return nil }

        for index in 2..<match.numberOfRanges {
            guard match.range(at: index).location != NSNotFound,
                  let titleRange = Range(match.range(at: index), in: value) else { continue }
            let title = String(value[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? nil : title
        }
        return nil
    }

    private static func artistValue(_ value: String, matchesAnyOf artists: [String]) -> Bool {
        artists.contains { artistMatchQuality(value, $0) > 0 }
    }

    private static let titleDecorationExpressions: [NSRegularExpression] = [
        #"^official$"#,
        #"^(?:(?:official|music)\s+)*(?:audio|video|lyric(?:s)?(?:\s+video)?|visuali[sz]er)(?:\s+(?:hd|4k))?$"#,
        #"^live$"#,
        #"^live\s+(?:version|session|performance|recording)$"#,
        #"^live\s+at\s+.+$"#,
        #"^live\s+(?:from|in|on)\s+.*(?:\b(?:19|20)\d{2}\b|\b(?:stadium|arena|theatre|theater|hall|festival|concert|studio|session|radio|bbc|kexp)\b).*$"#,
        #"^(?:(?:19|20)\d{2}\s+)?remaster(?:ed)?(?:\s+(?:19|20)\d{2})?$"#,
        #"^(?:acoustic|demo|mono|stereo|stripped|unplugged)(?:\s+version)?$"#,
        #"^(?:(?:radio|album|single|extended|original)\s+)?(?:edit|mix|remix|version)$"#,
        #"^(?:sped\s+up|slowed(?:\s+(?:and|with)\s+reverb)?|nightcore)$"#,
        #"^(?:deluxe|bonus)(?:\s+(?:edition|track))?$"#,
        #"^(?:(?:from|original)\s+.+\s+)?(?:soundtrack|ost)(?:\s+version)?$"#,
        #"^(?:feat|ft|featuring)\b.+$"#,
        #"^(?:(?:version\s+)?en|(?:versao\s+)?ao)\s+vivo(?:\s+version)?$"#,
        #"^en\s+direct$"#,
        #"^(?:version\s+)?(?:acustic[oa]|direct[oa])(?:\s+version)?$"#,
        #"^(?:version\s+)?remasterizad[oa](?:\s+(?:19|20)\d{2})?$"#,
        #"^(?:version live|video oficial|clip officiel|paroles|acoustique|remasterise|remasterisee)$"#,
        #"^(?:ライブ|ライヴ)(?:\s*(?:版|映像|音源|バージョン))?$"#,
        #"^(?:公式)?(?:ミュージック)?(?:ビデオ|動画|映像|音源|歌詞|mv)(?:版)?$"#,
        #"^リマスター(?:版)?$"#,
        #"^라이브(?:\s*(?:버전|영상|음원))?$"#,
        #"^(?:공식)?(?:뮤직)?(?:비디오|영상|음원|가사|mv)$"#,
        #"^리마스터(?:\s*버전)?$"#,
        #"^(?:现场|現場)(?:版|视频|視頻|音频|音頻|录像|錄像)?$"#,
        #"^(?:官方)?(?:音乐|音樂)?(?:视频|視頻|音频|音頻|歌词|歌詞|mv)$"#,
        #"^(?:重制|重製)(?:版)?$"#,
        #"^(?:живая|живое)\s+(?:версия|исполнение)$"#,
        #"^концерт(?:ная\s+запись)?$"#,
        #"^ремастер(?:\s+\d{4})?$"#,
        #"^(?:официальное|официальный)\s+(?:видео|аудио|клип|текст)$"#,
        #"^(?:نسخة حية|مباشر|فيديو رسمي|كلمات)$"#,
        #"^(?:लाइव(?:\s*संस्करण)?|आधिकारिक वीडियो)$"#
    ].map { try! NSRegularExpression(pattern: $0) }

    private static func isTitleDecoration(_ value: String) -> Bool {
        let normalized = normalizedWords(value)
        guard !normalized.isEmpty else { return false }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        return titleDecorationExpressions.contains { expression in
            expression.firstMatch(in: normalized, range: range) != nil
        }
    }

    private static let artistSeparatorExpression = try! NSRegularExpression(
        pattern: #"(?:\s*(?:,|&|＆|、|×)\s*|\s+\b(?:and|x|vs\.?)\b\s+)"#
    )

    private static func artistParts(
        _ value: String,
        transliterating: Bool = false
    ) -> [String] {
        let compatible = value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: matchingLocale
        )
        return compatible
            .components(separatedBy: artistSeparatorExpression)
            .map {
                transliterating
                    ? transliteratedNormalizedWords($0)
                    : normalizedWords($0)
            }
            .filter { !$0.isEmpty }
    }

    private static func transliteratedSearchValue(_ value: String) -> String? {
        guard containsSupportedTransliterationScript(value) else { return nil }
        return latinSearchValue(value)
    }

    private static func transliteratedArtistSearchValue(_ value: String) -> String? {
        guard containsSupportedTransliterationScript(value) || containsHanScript(value) else {
            return nil
        }
        return latinSearchValue(value)
    }

    private static func latinSearchValue(_ value: String) -> String? {
        guard let latin = value.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripCombiningMarks, reverse: false) else { return nil }
        let trimmed = removingTransliterationSignMarkers(from: latin)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, normalizedWords(trimmed) != normalizedWords(value) else { return nil }
        return trimmed
    }

    private static func transliteratedNormalizedWords(_ value: String) -> String {
        let latin = value.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripCombiningMarks, reverse: false) ?? value
        return normalizedWords(removingTransliterationSignMarkers(from: latin))
    }

    private static func removingTransliterationSignMarkers(from value: String) -> String {
        value
            .replacingOccurrences(of: "ʹ", with: "")
            .replacingOccurrences(of: "ʺ", with: "")
            .replacingOccurrences(of: "′", with: "")
            .replacingOccurrences(of: "″", with: "")
    }

    private static func containsSupportedTransliterationScript(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0370...0x052F, 0x1F00...0x1FFF, 0x2DE0...0x2DFF, 0xA640...0xA69F:
                return true
            default:
                return false
            }
        }
    }

    private static func containsHanScript(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2EBEF:
                return true
            default:
                return false
            }
        }
    }

    private enum ScriptFamily: Hashable {
        case latin
        case greek
        case cyrillic
        case han
        case kana
        case hangul
        case arabic
        case hebrew
        case devanagari
        case other
    }

    private static func scriptFamilies(in value: String) -> Set<ScriptFamily> {
        var families: Set<ScriptFamily> = []
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F, 0x1E00...0x1EFF:
                families.insert(.latin)
            case 0x0370...0x03FF, 0x1F00...0x1FFF:
                families.insert(.greek)
            case 0x0400...0x052F, 0x2DE0...0x2DFF, 0xA640...0xA69F:
                families.insert(.cyrillic)
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2EBEF:
                families.insert(.han)
            case 0x3040...0x30FF, 0x31F0...0x31FF:
                families.insert(.kana)
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF:
                families.insert(.hangul)
            case 0x0590...0x05FF:
                families.insert(.hebrew)
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF:
                families.insert(.arabic)
            case 0x0900...0x097F:
                families.insert(.devanagari)
            default:
                if CharacterSet.letters.contains(scalar) { families.insert(.other) }
            }
        }
        return families
    }

    private static func usesDifferentScriptFamilies(_ lhs: String, _ rhs: String) -> Bool {
        let left = scriptFamilies(in: lhs)
        let right = scriptFamilies(in: rhs)
        return !left.isEmpty && !right.isEmpty && left.isDisjoint(with: right)
    }

    private static func albumMatchQuality(_ lhs: String?, _ rhs: String?) -> Int {
        guard let lhs, let rhs else { return 0 }
        let left = normalizedWords(lhs)
        let right = normalizedWords(rhs)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 2 }
        if containsHanScript(lhs) || containsHanScript(rhs),
           compactedWords(transliteratedNormalizedWords(lhs)) ==
            compactedWords(transliteratedNormalizedWords(rhs)) {
            return 1
        }
        return 0
    }

    private static func albumsClearlyConflict(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs,
              !normalizedWords(lhs).isEmpty,
              !normalizedWords(rhs).isEmpty,
              albumMatchQuality(lhs, rhs) == 0 else { return false }
        return !usesDifferentScriptFamilies(lhs, rhs)
    }

    private static func artistIdentityKey(_ value: String) -> String {
        artistNameVariants(value)
            .map(compactedWords)
            .filter { !$0.isEmpty }
            .sorted()
            .joined(separator: "|")
    }

    private static func recordKey(for record: LRCLIBRecord) -> RecordKey {
        if let id = record.id { return .id(id) }
        let durationMilliseconds: Int
        if let duration = record.duration, duration.isFinite {
            durationMilliseconds = Int((duration * 1_000).rounded())
        } else {
            durationMilliseconds = -1
        }
        return .metadata(
            trackName: normalizedWords(record.trackName ?? record.name ?? ""),
            artistName: normalizedWords(record.artistName ?? ""),
            albumName: normalizedWords(record.albumName ?? ""),
            durationMilliseconds: durationMilliseconds,
            syncedLyrics: record.syncedLyrics ?? "",
            lyricsfile: record.lyricsfile ?? ""
        )
    }

    private static func normalizedWords(_ value: String) -> String {
        value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: matchingLocale
            )
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "ʼ", with: "")
            .replacingOccurrences(of: "ʹ", with: "")
            .replacingOccurrences(of: "ʺ", with: "")
            .replacingOccurrences(of: "′", with: "")
            .replacingOccurrences(of: "″", with: "")
            .replacingOccurrences(of: "＇", with: "")
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "＆", with: " and ")
            .lowercased(with: matchingLocale)
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

private struct LRCLIBRecord: Decodable {
    let id: Int?
    let name: String?
    let trackName: String?
    let artistName: String?
    let albumName: String?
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
