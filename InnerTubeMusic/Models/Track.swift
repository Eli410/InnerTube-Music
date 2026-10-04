import Foundation

struct TrackArtistCredit: Codable, Hashable {
    let id: String?
    let name: String
    let artworkURL: String?

    var artwork: URL? {
        guard let artworkURL, !artworkURL.isEmpty else { return nil }
        return URL(string: artworkURL)
    }
}

struct Track: Identifiable, Codable, Hashable {
    enum MediaType: String, Codable { case song, video }

    let id: String
    let title: String
    let artist: String
    let artworkURL: String
    let duration: Double
    let artistIDs: [String]?
    let artistCredits: [TrackArtistCredit]?
    let albumID: String?
    let albumName: String?
    let viewCount: Int64?
    let mediaType: MediaType?

    init(
        id: String,
        title: String,
        artist: String,
        artworkURL: String,
        duration: Double,
        artistIDs: [String]? = nil,
        artistCredits: [TrackArtistCredit]? = nil,
        albumID: String? = nil,
        albumName: String? = nil,
        viewCount: Int64? = nil,
        mediaType: MediaType? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.duration = duration
        self.artistIDs = artistIDs
        self.artistCredits = artistCredits
        self.albumID = albumID
        self.albumName = albumName
        self.viewCount = viewCount
        self.mediaType = mediaType
    }

    var artwork: URL? { URL(string: artworkURL) }

    var largeArtwork: URL? {
        guard let artwork else { return nil }
        var value = artwork.absoluteString.replacingOccurrences(
            of: #"w\d+-h\d+"#,
            with: "w1200-h1200",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"/(default|mqdefault|sddefault)\.jpg"#,
            with: "/hqdefault.jpg",
            options: .regularExpression
        )
        return URL(string: value)
    }

    var formattedDuration: String {
        guard duration.isFinite, duration > 0 else { return "" }
        return Self.format(time: duration)
    }

    static func format(time: Double) -> String {
        guard time.isFinite, time >= 0 else { return "0:00" }
        let total = Int(time)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    func playbackDuration(resolvedDuration: Double = 0, mediaDuration: Double) -> Double {
        if resolvedDuration.isFinite, resolvedDuration > 0 { return resolvedDuration }
        if duration.isFinite, duration > 0 { return duration }
        return mediaDuration.isFinite && mediaDuration > 0 ? mediaDuration : 0
    }
}

struct PlaybackQueue {
    private(set) var tracks: [Track] = []
    private(set) var currentIndex: Int?

    init() {}

    /// Reconstructs a queue by position instead of looking up the current
    /// track by ID. A playlist may contain the same video more than once, so
    /// an ID-based restore can select the wrong occurrence.
    init(restoring tracks: [Track], currentIndex: Int) throws {
        try restore(tracks: tracks, currentIndex: currentIndex)
    }

    mutating func restore(tracks: [Track], currentIndex: Int) throws {
        guard !tracks.isEmpty else {
            throw PlaybackQueueRestoreError.emptyQueue
        }
        guard tracks.indices.contains(currentIndex) else {
            throw PlaybackQueueRestoreError.invalidCurrentIndex
        }
        self.tracks = tracks
        self.currentIndex = currentIndex
    }

    var currentAndUpcomingTracks: [Track] {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return [] }
        return Array(tracks[currentIndex...])
    }

    func displayWindow(lookbackLimit: Int) -> PlaybackQueueWindow {
        guard let currentIndex, tracks.indices.contains(currentIndex) else {
            return PlaybackQueueWindow(tracks: [], currentOffset: nil, startIndex: 0)
        }

        let startIndex = max(tracks.startIndex, currentIndex - max(lookbackLimit, 0))
        return PlaybackQueueWindow(
            tracks: Array(tracks[startIndex...]),
            currentOffset: currentIndex - startIndex,
            startIndex: startIndex
        )
    }

    var upcomingTrackCount: Int {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return 0 }
        return tracks.count - currentIndex - 1
    }

    var lastTrack: Track? { tracks.last }

    func contains(_ track: Track) -> Bool {
        tracks.contains(where: { $0.id == track.id })
    }

    @discardableResult
    mutating func enqueue(_ track: Track, beforeTrackIDs: Set<String>) -> Bool {
        guard let currentIndex,
              tracks.indices.contains(currentIndex),
              !tracks.contains(where: { $0.id == track.id }) else {
            return false
        }

        let futureStart = currentIndex + 1
        let insertionIndex = tracks[futureStart...].firstIndex {
            beforeTrackIDs.contains($0.id)
        } ?? tracks.endIndex

        tracks.insert(track, at: insertionIndex)
        return true
    }

    mutating func select(_ track: Track, from requestedTracks: [Track]?) {
        let candidates = requestedTracks ?? [track]
        guard let selectedIndex = candidates.firstIndex(where: { $0.id == track.id }) else {
            tracks = [track]
            currentIndex = 0
            return
        }
        tracks = candidates
        currentIndex = selectedIndex
    }

    mutating func synchronize(to track: Track) -> Int? {
        if let currentIndex,
           tracks.indices.contains(currentIndex),
           tracks[currentIndex].id == track.id {
            return currentIndex
        }
        let resolved = tracks.firstIndex(where: { $0.id == track.id })
        currentIndex = resolved
        return resolved
    }

    mutating func selectTrack(at index: Int) -> Track? {
        guard tracks.indices.contains(index) else { return nil }
        currentIndex = index
        return tracks[index]
    }

    mutating func takeNext(after track: Track) -> Track? {
        guard let index = synchronize(to: track), tracks.indices.contains(index + 1) else {
            return nil
        }
        currentIndex = index + 1
        return tracks[index + 1]
    }

    mutating func takePrevious(before track: Track) -> Track? {
        guard let index = synchronize(to: track), index > tracks.startIndex else { return nil }
        let destination = index - 1
        currentIndex = destination
        return tracks[destination]
    }

    mutating func appendRecommendations(_ recommendations: [Track], after track: Track) -> Track? {
        _ = synchronize(to: track)
        let insertionIndex = tracks.count
        let novelTracks = appendRecommendationsToTail(recommendations, limit: recommendations.count)
        guard let nextTrack = novelTracks.first else { return nil }
        currentIndex = insertionIndex
        return nextTrack
    }

    @discardableResult
    mutating func appendRecommendationsToTail(
        _ recommendations: [Track],
        limit: Int
    ) -> [Track] {
        guard limit > 0 else { return [] }
        var knownIDs = Set(tracks.map(\.id))
        var appended: [Track] = []

        for recommendation in recommendations
        where appended.count < limit && knownIDs.insert(recommendation.id).inserted {
            appended.append(recommendation)
        }

        tracks.append(contentsOf: appended)
        return appended
    }

    @discardableResult
    mutating func removeCurrentAndUpcoming(at offsets: IndexSet) -> QueueRemovalResult {
        guard let currentIndex, tracks.indices.contains(currentIndex) else {
            return QueueRemovalResult(
                removedTracks: [],
                removedCurrent: false,
                currentTrack: nil
            )
        }

        let visibleCount = tracks.count - currentIndex
        let visibleOffsets = offsets.filter { $0 >= 0 && $0 < visibleCount }
        let absoluteIndices = IndexSet(visibleOffsets.map { currentIndex + $0 })
        return removeTracks(at: absoluteIndices)
    }

    @discardableResult
    mutating func removeTracks(at indices: IndexSet) -> QueueRemovalResult {
        guard let currentIndex, tracks.indices.contains(currentIndex) else {
            return QueueRemovalResult(
                removedTracks: [],
                removedCurrent: false,
                currentTrack: nil
            )
        }

        let absoluteIndices = indices.filter { tracks.indices.contains($0) }
        guard !absoluteIndices.isEmpty else {
            return QueueRemovalResult(
                removedTracks: [],
                removedCurrent: false,
                currentTrack: tracks[currentIndex]
            )
        }

        let removedIndexSet = Set(absoluteIndices)
        let removedTracks = absoluteIndices.map { tracks[$0] }
        let removedCurrent = removedIndexSet.contains(currentIndex)
        let nextCurrentOriginalIndex: Int?

        if removedCurrent {
            nextCurrentOriginalIndex = tracks.indices.first {
                $0 > currentIndex && !removedIndexSet.contains($0)
            }
        } else {
            nextCurrentOriginalIndex = currentIndex
        }

        for index in absoluteIndices.reversed() {
            tracks.remove(at: index)
        }

        if let nextCurrentOriginalIndex {
            let removedBeforeCurrent = absoluteIndices.count { $0 < nextCurrentOriginalIndex }
            self.currentIndex = nextCurrentOriginalIndex - removedBeforeCurrent
        } else {
            self.currentIndex = nil
        }

        return QueueRemovalResult(
            removedTracks: removedTracks,
            removedCurrent: removedCurrent,
            currentTrack: self.currentIndex.map { tracks[$0] }
        )
    }

    mutating func moveCurrentAndUpcoming(from source: IndexSet, to destination: Int) {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return }

        let visibleRecords = tracks[currentIndex...].enumerated().map { offset, track in
            QueueRecord(originalOffset: offset, track: track)
        }
        let validSource = source.filter { visibleRecords.indices.contains($0) }
        guard !validSource.isEmpty else { return }

        let sourceSet = Set(validSource)
        let movingRecords = validSource.map { visibleRecords[$0] }
        var remainingRecords = visibleRecords.enumerated().compactMap { offset, record in
            sourceSet.contains(offset) ? nil : record
        }
        let boundedDestination = min(max(destination, 0), visibleRecords.count)
        let removedBeforeDestination = validSource.count { $0 < boundedDestination }
        let insertionIndex = min(
            max(boundedDestination - removedBeforeDestination, 0),
            remainingRecords.count
        )
        remainingRecords.insert(contentsOf: movingRecords, at: insertionIndex)

        tracks.replaceSubrange(currentIndex..., with: remainingRecords.map(\.track))
        guard let newCurrentOffset = remainingRecords.firstIndex(where: { $0.originalOffset == 0 }) else {
            return
        }
        self.currentIndex = currentIndex + newCurrentOffset
    }

    @discardableResult
    mutating func shuffleUpcoming(excludingTrackIDs excludedTrackIDs: Set<String>) -> Bool {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return false }

        let shuffledIndices = tracks.indices.filter { index in
            index > currentIndex && !excludedTrackIDs.contains(tracks[index].id)
        }
        guard shuffledIndices.count > 1 else { return false }

        let originalTracks = shuffledIndices.map { tracks[$0] }
        var shuffledTracks = originalTracks.shuffled()
        if shuffledTracks == originalTracks {
            let firstTrack = shuffledTracks.removeFirst()
            shuffledTracks.append(firstTrack)
        }

        for (index, track) in zip(shuffledIndices, shuffledTracks) {
            tracks[index] = track
        }
        return true
    }

    private struct QueueRecord {
        let originalOffset: Int
        let track: Track
    }
}

enum PlaybackQueueRestoreError: LocalizedError, Equatable {
    case emptyQueue
    case invalidCurrentIndex

    var errorDescription: String? {
        switch self {
        case .emptyQueue:
            "A playback queue cannot be restored without any tracks."
        case .invalidCurrentIndex:
            "The playback queue's current position is outside its track list."
        }
    }
}

struct PlaybackQueueWindow {
    let tracks: [Track]
    let currentOffset: Int?
    let startIndex: Int
}

struct QueueRemovalResult {
    let removedTracks: [Track]
    let removedCurrent: Bool
    let currentTrack: Track?
}

struct AutomixRecommendationBatch: Decodable {
    let seedID: String
    let tracks: [Track]
}

struct AutomixRecommendationMixer {
    static let maximumSeedCount = 12

    static func representativeSeeds(
        from tracks: [Track],
        maximumCount: Int = maximumSeedCount
    ) -> [Track] {
        var seenIDs = Set<String>()
        let uniqueTracks = tracks.filter { seenIDs.insert($0.id).inserted }
        guard maximumCount > 0, uniqueTracks.count > maximumCount else {
            return maximumCount > 0 ? uniqueTracks : []
        }
        guard maximumCount > 1 else { return [uniqueTracks[uniqueTracks.count / 2]] }

        return (0..<maximumCount).map { offset in
            let position = Double(offset) * Double(uniqueTracks.count - 1) /
                Double(maximumCount - 1)
            return uniqueTracks[Int(position.rounded())]
        }
    }

    static func rankedTracks(
        profileTracks: [Track],
        batches: [AutomixRecommendationBatch],
        excludingIDs: Set<String>
    ) -> [Track] {
        guard !profileTracks.isEmpty, !batches.isEmpty else { return [] }

        let artistFrequency = frequency(
            profileTracks.flatMap { artistKeys(for: $0) }
        )
        let albumFrequency = frequency(profileTracks.compactMap(\.albumID))
        let typicalDuration = median(
            profileTracks.map(\.duration).filter { $0.isFinite && $0 > 0 }
        )
        var candidates: [String: Candidate] = [:]
        var firstSeen = 0

        for (batchIndex, batch) in batches.enumerated() {
            for (rank, track) in batch.tracks.enumerated()
            where !excludingIDs.contains(track.id) {
                var candidate = candidates[track.id] ?? Candidate(
                    track: track,
                    seedIndexes: [],
                    rankScore: 0,
                    firstSeen: firstSeen
                )
                if candidates[track.id] == nil { firstSeen += 1 }
                candidate.seedIndexes.insert(batchIndex)
                candidate.rankScore += 1 / sqrt(Double(rank + 1))
                if candidate.track.viewCount == nil, track.viewCount != nil {
                    candidate.track = track
                }
                candidates[track.id] = candidate
            }
        }

        return candidates.values.sorted { left, right in
            let leftScore = score(
                left,
                artistFrequency: artistFrequency,
                albumFrequency: albumFrequency,
                typicalDuration: typicalDuration
            )
            let rightScore = score(
                right,
                artistFrequency: artistFrequency,
                albumFrequency: albumFrequency,
                typicalDuration: typicalDuration
            )
            if leftScore != rightScore { return leftScore > rightScore }
            return left.firstSeen < right.firstSeen
        }.map(\.track)
    }

    private struct Candidate {
        var track: Track
        var seedIndexes: Set<Int>
        var rankScore: Double
        let firstSeen: Int
    }

    private static func score(
        _ candidate: Candidate,
        artistFrequency: [String: Int],
        albumFrequency: [String: Int],
        typicalDuration: Double?
    ) -> Double {
        let artistAffinity = artistKeys(for: candidate.track)
            .compactMap { artistFrequency[$0] }
            .max() ?? 0
        let albumAffinity = candidate.track.albumID
            .flatMap { albumFrequency[$0] } ?? 0
        let popularity = candidate.track.viewCount.map {
            log10(Double(max($0, 1))) * 2
        } ?? 0
        let durationAffinity: Double
        if let typicalDuration,
           candidate.track.duration.isFinite,
           candidate.track.duration > 0 {
            let ratio = candidate.track.duration / typicalDuration
            durationAffinity = max(0, 10 - abs(log(ratio)) * 10)
        } else {
            durationAffinity = 0
        }

        // Agreement across independent Up Next lists is the strongest signal.
        // Playlist identity and popularity only break ties within that relevance.
        return Double(candidate.seedIndexes.count) * 1_000 +
            candidate.rankScore * 100 +
            Double(artistAffinity) * 30 +
            Double(albumAffinity) * 10 +
            popularity +
            durationAffinity
    }

    private static func artistKeys(for track: Track) -> Set<String> {
        var keys = Set((track.artistIDs ?? [])
            .filter { !$0.isEmpty }
            .map { "id:\($0)" })
        let names = track.artistCredits?.map(\.name).filter { !$0.isEmpty } ?? []
        let fallbackNames = names.isEmpty ? [track.artist] : names
        keys.formUnion(fallbackNames.compactMap { name in
            let normalized = name
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return normalized.isEmpty ? nil : "name:\(normalized)"
        })
        return keys
    }

    private static func frequency(_ values: [String]) -> [String: Int] {
        values.reduce(into: [:]) { counts, value in counts[value, default: 0] += 1 }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}

struct AudioStream: Decodable {
    enum Delivery: String, Decodable {
        case hls
        case progressive
    }

    let url: String
    let mimeType: String
    let bitrate: Int
    let delivery: Delivery
    let client: String
    let userAgent: String
    let duration: Double?
    let loudnessDb: Double?

    var audioQualityLabel: String? {
        guard bitrate > 0 else { return nil }
        let kilobitsPerSecond = max(1, Int((Double(bitrate) / 1_000).rounded()))
        return "\(kilobitsPerSecond) kbps"
    }
}

struct StreamResolution: Decodable {
    let streams: [AudioStream]
    let diagnostics: StreamDiagnostics?
    let resolvedVideoID: String?
}

struct StreamDiagnostics: Decodable {
    struct PlayerFetch: Decodable {
        let requestIndex: Int
        let client: String
        let status: String
        let startOffsetMilliseconds: Double?
        let poTokenMilliseconds: Double?
        let infoStartOffsetMilliseconds: Double?
        let infoDurationMilliseconds: Double?
        let completionOffsetMilliseconds: Double?
        let durationMilliseconds: Double?
        let error: String?
    }

    struct POEvent: Decodable {
        let stage: String
        let status: String
        let binding: String?
        let client: String?
        let error: String?
        let reason: String?
        let startOffsetMilliseconds: Double?
        let durationMilliseconds: Double?
    }

    struct Attempt: Decodable {
        let client: String
        let delivery: String
        let status: String
        let candidateIndex: Int?
        let tokenBinding: String?
        let error: String?
        let reason: String?
        let readyOffsetMilliseconds: Double?
    }

    let generation: Int
    let po: [POEvent]
    let players: [PlayerFetch]?
    let attempts: [Attempt]
    let clientPreparationMilliseconds: Double?
    let firstCandidateReadyMilliseconds: Double?
    let allPlayerRequestsSettledMilliseconds: Double?
    let completedMilliseconds: Double?

    var logMessages: [String] {
        let poMessages = po.map { event in
            let scope = [event.binding, event.client].compactMap { $0 }.joined(separator: "/")
            let detail = event.error ?? event.reason
            return [
                "generation=\(generation)",
                "po=\(event.stage)",
                scope.isEmpty ? nil : "scope=\(scope)",
                "status=\(event.status)",
                detail.map { "detail=\($0)" }
            ].compactMap { $0 }.joined(separator: " ")
        }
        let playerMessages = (players ?? []).map { player in
            [
                "generation=\(generation)",
                "player=\(player.client)",
                "request=\(player.requestIndex)",
                "status=\(player.status)",
                player.startOffsetMilliseconds.map { "startMs=\($0)" },
                player.poTokenMilliseconds.map { "poMs=\($0)" },
                player.infoDurationMilliseconds.map { "infoMs=\($0)" },
                player.completionOffsetMilliseconds.map { "completedMs=\($0)" },
                player.durationMilliseconds.map { "durationMs=\($0)" },
                player.error.map { "detail=\($0)" }
            ].compactMap { $0 }.joined(separator: " ")
        }
        let attemptMessages = attempts.map { attempt in
            let detail = attempt.error ?? attempt.reason
            return [
                "generation=\(generation)",
                "client=\(attempt.client)",
                "delivery=\(attempt.delivery)",
                attempt.tokenBinding.map { "binding=\($0)" },
                attempt.candidateIndex.map { "candidate=\($0)" },
                attempt.readyOffsetMilliseconds.map { "readyMs=\($0)" },
                "status=\(attempt.status)",
                detail.map { "detail=\($0)" }
            ].compactMap { $0 }.joined(separator: " ")
        }
        return poMessages + playerMessages + attemptMessages
    }
}
