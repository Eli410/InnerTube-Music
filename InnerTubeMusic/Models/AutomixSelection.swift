import Foundation

/// One recommendation and the YouTube Music radio position that produced it.
///
/// The bridge may return the same track once per seed. The selector deliberately
/// accepts those rows individually so agreement across stable intent anchors is
/// retained as provenance instead of being flattened away.
struct AutomixCandidate: Decodable, Equatable, Hashable {
    let track: Track
    let seedID: String
    /// One-based position in the native YouTube Music radio response.
    let nativeRank: Int
    /// Zero for the first radio page, one for its first continuation, and so on.
    let continuationDepth: Int

    init(
        track: Track,
        seedID: String,
        nativeRank: Int,
        continuationDepth: Int = 0
    ) {
        self.track = track
        self.seedID = seedID
        self.nativeRank = nativeRank
        self.continuationDepth = continuationDepth
    }
}

/// Store-independent preference inputs. Values are expected in `-1...1`; the
/// selector clamps them, so negative evidence lowers a candidate while a
/// missing key remains neutral.
struct AutomixHabitSignals: Equatable {
    var trackAffinity: [String: Double]
    var artistAffinity: [String: Double]
    var albumAffinity: [String: Double]

    init(
        trackAffinity: [String: Double] = [:],
        artistAffinity: [String: Double] = [:],
        albumAffinity: [String: Double] = [:]
    ) {
        self.trackAffinity = trackAffinity
        self.artistAffinity = artistAffinity
        self.albumAffinity = albumAffinity
    }

    static let none = AutomixHabitSignals()
}

enum AutomixRelaxationTier: Int, CaseIterable, Equatable {
    case strict
    case balanced
    case continuity
    case lastResort
}

struct AutomixConstraintPolicy: Equatable {
    /// Number of immediately preceding tracks that may not share the primary artist.
    let artistSeparation: Int
    /// Size of the rolling window after the candidate is appended.
    let artistWindow: Int
    let maximumArtistOccurrences: Int
    /// Number of immediately preceding tracks that may not share the album.
    let albumSeparation: Int

    init(
        artistSeparation: Int,
        artistWindow: Int,
        maximumArtistOccurrences: Int,
        albumSeparation: Int
    ) {
        self.artistSeparation = max(artistSeparation, 0)
        self.artistWindow = max(artistWindow, 1)
        self.maximumArtistOccurrences = max(maximumArtistOccurrences, 1)
        self.albumSeparation = max(albumSeparation, 0)
    }
}

struct AutomixSelectionConfiguration: Equatable {
    var minimumQuality: Double
    /// Diversity may reorder nearby matches, but cannot pull a weak tail item
    /// ahead of a substantially better song just to satisfy artist spacing.
    var minimumDiversityQualityRatio: Double
    var recentHistoryLimit: Int
    var agreementTarget: Int
    var policies: [AutomixRelaxationTier: AutomixConstraintPolicy]

    init(
        minimumQuality: Double = 0.09,
        minimumDiversityQualityRatio: Double = 0.4,
        recentHistoryLimit: Int = 20,
        agreementTarget: Int = 3,
        policies: [AutomixRelaxationTier: AutomixConstraintPolicy] = Self.defaultPolicies
    ) {
        self.minimumQuality = min(max(minimumQuality, 0), 1)
        self.minimumDiversityQualityRatio = min(max(minimumDiversityQualityRatio, 0), 1)
        self.recentHistoryLimit = max(recentHistoryLimit, 10)
        self.agreementTarget = max(agreementTarget, 1)
        self.policies = policies
    }

    static let defaultPolicies: [AutomixRelaxationTier: AutomixConstraintPolicy] = [
        .strict: AutomixConstraintPolicy(
            artistSeparation: 3,
            artistWindow: 10,
            maximumArtistOccurrences: 2,
            albumSeparation: 6
        ),
        .balanced: AutomixConstraintPolicy(
            artistSeparation: 2,
            artistWindow: 10,
            maximumArtistOccurrences: 3,
            albumSeparation: 4
        ),
        .continuity: AutomixConstraintPolicy(
            artistSeparation: 1,
            artistWindow: 6,
            maximumArtistOccurrences: 3,
            albumSeparation: 2
        ),
        .lastResort: AutomixConstraintPolicy(
            artistSeparation: 0,
            artistWindow: 4,
            maximumArtistOccurrences: 3,
            albumSeparation: 0
        )
    ]
}

struct AutomixSelectedCandidate: Equatable {
    let track: Track
    /// All bridge rows that nominated this track, sorted deterministically.
    let provenance: [AutomixCandidate]
    let quality: Double
    let score: Double
    let relaxationTier: AutomixRelaxationTier
    let canonicalSongKey: String
}

enum AutomixCandidateRejectionReason: String, Equatable {
    case invalidTrack
    case alreadySeenTrack
    case alreadySeenSong
    case unanchoredProvenance
    case belowQualityFloor
    case suppressedByOutcome
    case duplicateSongSelected
}

struct AutomixRejectedCandidate: Equatable {
    let candidate: AutomixCandidate
    let reason: AutomixCandidateRejectionReason
}

struct AutomixSelectionResult: Equatable {
    let selected: [AutomixSelectedCandidate]
    /// Rows not consumed or permanently rejected. These can remain in a PlayerStore buffer.
    let retainedCandidates: [AutomixCandidate]
    let rejected: [AutomixRejectedCandidate]

    var tracks: [Track] { selected.map(\.track) }

    /// Exact buffer rows that should be removed after applying this result.
    var consumedCandidates: [AutomixCandidate] {
        selected.flatMap(\.provenance) + rejected.map(\.candidate)
    }
}

enum AutomixSelectionOutcome: Equatable {
    case completed
    case skippedEarly
    case removed
    case playbackFailed
}

/// Canonical keys shared by selection constraints and store-provided affinity maps.
enum AutomixCanonicalIdentity {
    private static let stableLocale = Locale(identifier: "en_US_POSIX")
    private static let missingArtistLabels: Set<String> = [
        "", "unknown artist", "various artists", "youtube music"
    ]
    private static let bracketedVersionPattern =
        #"\s*[\(\[\{][^\)\]\}]*\b(?:remaster(?:ed)?|remix|mix|edit|version|live|acoustic|instrumental|karaoke|demo|mono|stereo|sped\s*up|slowed|nightcore|official\s+(?:audio|video)|lyric\s+video|feat(?:uring)?\.?)[^\)\]\}]*[\)\]\}]\s*$"#
    private static let dashedVersionPattern =
        #"\s*[-–—:]\s*(?:(?:19|20)\d{2}\s+)?(?:remaster(?:ed)?|remix|mix|edit|version|live|acoustic|instrumental|karaoke|demo|mono|stereo|sped\s*up|slowed|nightcore|official\s+(?:audio|video)|lyric\s+video)(?:\s+.*)?$"#

    static func primaryArtistKey(for track: Track) -> String {
        if let credit = track.artistCredits?.first,
           let key = artistKey(id: credit.id, name: credit.name) {
            return key
        }
        if let id = track.artistIDs?.first, !id.isEmpty {
            return "id:\(id)"
        }
        if let key = artistKey(id: nil, name: track.artist) {
            return key
        }
        // Missing metadata must not make unrelated tracks look like one artist.
        return "track:\(track.id)"
    }

    static func sharesPrimaryArtist(_ left: Track, _ right: Track) -> Bool {
        func primaryID(_ track: Track) -> String? {
            // Legacy artistIDs omits missing IDs, so its first entry can be a
            // collaborator. Paired credits, when present, are authoritative.
            let id: String?
            if let credit = track.artistCredits?.first {
                id = credit.id
            } else {
                id = track.artistIDs?.first
            }
            guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            return id
        }
        if let leftID = primaryID(left), let rightID = primaryID(right) {
            return leftID == rightID
        }
        // Search and radio rows can describe the same artist with different
        // amounts of metadata. Fall back to names only when an ID is missing;
        // two distinct artists with the same display name remain distinct.
        let leftName = artistKey(id: nil, name: left.artistCredits?.first?.name ?? left.artist)
        let rightName = artistKey(id: nil, name: right.artistCredits?.first?.name ?? right.artist)
        return leftName != nil && leftName == rightName
    }

    static func artistKeys(for track: Track) -> Set<String> {
        var keys = Set<String>()
        for credit in track.artistCredits ?? [] {
            if let key = artistKey(id: credit.id, name: credit.name) {
                keys.insert(key)
            }
        }
        for id in track.artistIDs ?? [] where !id.isEmpty {
            keys.insert("id:\(id)")
        }
        if let nameKey = artistKey(id: nil, name: track.artist) {
            keys.insert(nameKey)
        }
        if keys.isEmpty { keys.insert(primaryArtistKey(for: track)) }
        return keys
    }

    static func albumKey(for track: Track) -> String? {
        if let albumID = track.albumID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !albumID.isEmpty {
            return "id:\(albumID)"
        }
        guard let albumName = track.albumName,
              !albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let name = normalizedWords(albumName)
        guard !name.isEmpty else { return nil }
        return "\(primaryArtistKey(for: track))|name:\(name)"
    }

    static func songKey(for track: Track) -> String {
        var title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            let stripped = title
                .replacingOccurrences(
                    of: bracketedVersionPattern,
                    with: "",
                    options: [.regularExpression, .caseInsensitive]
                )
                .replacingOccurrences(
                    of: dashedVersionPattern,
                    with: "",
                    options: [.regularExpression, .caseInsensitive]
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard stripped != title else { break }
            title = stripped
        }
        let normalizedTitle = normalizedWords(title)
        let safeTitle = normalizedTitle.isEmpty ? "track:\(track.id)" : normalizedTitle
        return "\(primaryArtistKey(for: track))|title:\(safeTitle)"
    }

    private static func artistKey(id: String?, name: String) -> String? {
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return "id:\(id)"
        }
        let normalized = normalizedWords(name)
        guard !missingArtistLabels.contains(normalized) else { return nil }
        return "name:\(normalized)"
    }

    private static func normalizedWords(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: stableLocale)
            .lowercased(with: stableLocale)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Mutable state for one Automix lifetime.
///
/// Initialize it when explicit playback starts. `select` reserves returned
/// tracks immediately so a subsequent refill cannot repeat or violate spacing.
/// Call `record(_:outcome:)` when playback/removal resolves that reservation.
/// Generated outcomes never alter `intentTracks`. Call `reanchor` only after an
/// explicit user queue change; it replaces anchors and recent sequence while
/// preserving exact seen IDs supplied by PlayerStore.
struct AutomixSelectionSession {
    private(set) var intentTracks: [Track]
    private(set) var historyTracks: [Track]
    private(set) var seenTrackIDs: Set<String>
    let configuration: AutomixSelectionConfiguration

    var intentAnchorIDs: [String] { intentTracks.map(\.id) }

    private var seenSongKeys: Set<String>
    private var suppressedTrackIDs = Set<String>()
    private var artistOutcomePenalties: [String: Double] = [:]
    private var albumOutcomePenalties: [String: Double] = [:]

    init(
        intentTracks: [Track],
        historyTracks: [Track] = [],
        seenTrackIDs: Set<String> = [],
        configuration: AutomixSelectionConfiguration = AutomixSelectionConfiguration()
    ) {
        self.configuration = configuration
        self.intentTracks = Self.uniqueTracks(intentTracks)
        self.historyTracks = Array(historyTracks.suffix(configuration.recentHistoryLimit))
        self.seenTrackIDs = seenTrackIDs
        self.seenTrackIDs.formUnion(intentTracks.map(\.id))
        self.seenTrackIDs.formUnion(historyTracks.map(\.id))
        self.seenSongKeys = Set((intentTracks + historyTracks).map {
            AutomixCanonicalIdentity.songKey(for: $0)
        })
    }

    mutating func select(
        from candidates: [AutomixCandidate],
        limit: Int,
        habitSignals: AutomixHabitSignals = .none
    ) -> AutomixSelectionResult {
        guard limit > 0, !candidates.isEmpty else {
            return AutomixSelectionResult(
                selected: [],
                retainedCandidates: candidates,
                rejected: []
            )
        }

        let anchorIDs = Set(intentAnchorIDs)
        let groups = Self.groupedCandidates(candidates)
        var eligible: [CandidateGroup] = []
        var rejectedGroups: [String: AutomixCandidateRejectionReason] = [:]

        for group in groups {
            let track = group.track
            let songKey = AutomixCanonicalIdentity.songKey(for: track)
            let anchored = group.provenance.filter { anchorIDs.contains($0.seedID) }
            let reason: AutomixCandidateRejectionReason?
            if track.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reason = .invalidTrack
            } else if suppressedTrackIDs.contains(track.id) {
                reason = .suppressedByOutcome
            } else if seenTrackIDs.contains(track.id) {
                reason = .alreadySeenTrack
            } else if seenSongKeys.contains(songKey) {
                reason = .alreadySeenSong
            } else if anchored.isEmpty {
                reason = .unanchoredProvenance
            } else {
                let quality = candidateQuality(anchored)
                reason = quality < configuration.minimumQuality ? .belowQualityFloor : nil
            }

            if let reason {
                rejectedGroups[track.id] = reason
            } else {
                eligible.append(CandidateGroup(
                    track: track,
                    provenance: group.provenance,
                    anchoredProvenance: anchored
                ))
            }
        }

        var selected: [AutomixSelectedCandidate] = []
        var selectedTrackIDs = Set<String>()
        var selectedSongKeys = Set<String>()
        var workingHistory = historyTracks

        while selected.count < limit {
            let remaining = eligible.filter { group in
                !selectedTrackIDs.contains(group.track.id) &&
                    !selectedSongKeys.contains(AutomixCanonicalIdentity.songKey(for: group.track)) &&
                    configuration.policies.values.contains { policy in
                        satisfies(policy, track: group.track, history: workingHistory)
                    }
            }
            // An artist already at every policy's cap cannot be selected and
            // must not keep playable candidates below the relative floor.
            let bestQuality = remaining.map { candidateQuality($0.anchoredProvenance) }.max() ?? 0
            let diversityQualityFloor = bestQuality * configuration.minimumDiversityQualityRatio
            var choice: RankedGroup?
            for tier in AutomixRelaxationTier.allCases {
                guard let policy = configuration.policies[tier] else { continue }
                let ranked = remaining.compactMap { group -> RankedGroup? in
                    let songKey = AutomixCanonicalIdentity.songKey(for: group.track)
                    let quality = candidateQuality(group.anchoredProvenance)
                    guard quality >= diversityQualityFloor,
                          satisfies(policy, track: group.track, history: workingHistory) else {
                        return nil
                    }
                    return RankedGroup(
                        group: group,
                        quality: quality,
                        score: candidateScore(
                            group,
                            quality: quality,
                            habitSignals: habitSignals
                        ),
                        tier: tier,
                        songKey: songKey
                    )
                }.sorted(by: Self.rankedBefore)
                if let first = ranked.first {
                    choice = first
                    break
                }
            }

            guard let choice else { break }
            selected.append(AutomixSelectedCandidate(
                track: choice.group.track,
                provenance: choice.group.provenance,
                quality: choice.quality,
                score: choice.score,
                relaxationTier: choice.tier,
                canonicalSongKey: choice.songKey
            ))
            selectedTrackIDs.insert(choice.group.track.id)
            selectedSongKeys.insert(choice.songKey)
            workingHistory.append(choice.group.track)
        }

        for group in eligible where
            !selectedTrackIDs.contains(group.track.id) &&
            selectedSongKeys.contains(AutomixCanonicalIdentity.songKey(for: group.track)) {
            rejectedGroups[group.track.id] = .duplicateSongSelected
        }

        let rejected = candidates.compactMap { candidate -> AutomixRejectedCandidate? in
            guard let reason = rejectedGroups[candidate.track.id] else { return nil }
            return AutomixRejectedCandidate(candidate: candidate, reason: reason)
        }
        let removedTrackIDs = Set(rejectedGroups.keys).union(selectedTrackIDs)
        let retained = candidates.filter { !removedTrackIDs.contains($0.track.id) }

        for item in selected {
            seenTrackIDs.insert(item.track.id)
            seenSongKeys.insert(item.canonicalSongKey)
            historyTracks.append(item.track)
        }
        if historyTracks.count > configuration.recentHistoryLimit {
            historyTracks.removeFirst(historyTracks.count - configuration.recentHistoryLimit)
        }

        return AutomixSelectionResult(
            selected: selected,
            retainedCandidates: retained,
            rejected: rejected
        )
    }

    /// Records feedback for an already-selected generated track. This never
    /// promotes it into `intentTracks`; explicit intent changes use `reanchor`.
    mutating func record(_ track: Track, outcome: AutomixSelectionOutcome) {
        let artistKey = AutomixCanonicalIdentity.primaryArtistKey(for: track)
        let albumKey = AutomixCanonicalIdentity.albumKey(for: track)
        switch outcome {
        case .completed:
            artistOutcomePenalties[artistKey, default: 0] = max(
                artistOutcomePenalties[artistKey, default: 0] - 0.02,
                0
            )
        case .skippedEarly:
            artistOutcomePenalties[artistKey, default: 0] += 0.08
            if let albumKey { albumOutcomePenalties[albumKey, default: 0] += 0.04 }
        case .removed:
            suppressedTrackIDs.insert(track.id)
            artistOutcomePenalties[artistKey, default: 0] += 0.1
            if let albumKey { albumOutcomePenalties[albumKey, default: 0] += 0.05 }
        case .playbackFailed:
            suppressedTrackIDs.insert(track.id)
        }
    }

    /// Replaces stable intent after an explicit queue change. Passing the
    /// PlayerStore-owned seen set keeps session deduplication authoritative.
    mutating func reanchor(
        intentTracks: [Track],
        historyTracks: [Track],
        seenTrackIDs: Set<String>
    ) {
        self.intentTracks = Self.uniqueTracks(intentTracks)
        self.historyTracks = Array(historyTracks.suffix(configuration.recentHistoryLimit))
        self.seenTrackIDs = seenTrackIDs
        self.seenTrackIDs.formUnion(intentTracks.map(\.id))
        self.seenTrackIDs.formUnion(historyTracks.map(\.id))
        seenSongKeys.formUnion((intentTracks + historyTracks).map {
            AutomixCanonicalIdentity.songKey(for: $0)
        })
        suppressedTrackIDs.removeAll()
        artistOutcomePenalties.removeAll()
        albumOutcomePenalties.removeAll()
    }

    private struct CandidateGroup {
        let track: Track
        /// Every buffer row for this track, including a redundant unanchored row.
        let provenance: [AutomixCandidate]
        /// Only stable-intent provenance participates in quality scoring.
        let anchoredProvenance: [AutomixCandidate]
    }

    private struct RankedGroup {
        let group: CandidateGroup
        let quality: Double
        let score: Double
        let tier: AutomixRelaxationTier
        let songKey: String
    }

    private func candidateQuality(_ provenance: [AutomixCandidate]) -> Double {
        let bestNative = provenance.map { candidate in
            let rank = max(candidate.nativeRank, 1)
            let depth = max(candidate.continuationDepth, 0)
            return (1 / sqrt(Double(rank))) * pow(0.72, Double(depth))
        }.max() ?? 0
        let supportingAnchors = Set(provenance.map(\.seedID)).count
        // The first anchor establishes relevance; only additional independent
        // anchors count as agreement. A single stable radio therefore lives or
        // dies entirely on native rank/depth instead of receiving a permanent
        // consensus bonus that lets its tail bypass the quality floor.
        let bestDepth = provenance.map(\.continuationDepth).min() ?? 0
        let support: Double
        if configuration.agreementTarget > 1 {
            support = min(
                Double(max(supportingAnchors - 1, 0)) /
                    Double(configuration.agreementTarget - 1),
                1
            ) * pow(0.85, Double(max(bestDepth, 0)))
        } else {
            support = 0
        }
        return min(max(bestNative * 0.8 + support * 0.2, 0), 1)
    }

    private func candidateScore(
        _ group: CandidateGroup,
        quality: Double,
        habitSignals: AutomixHabitSignals
    ) -> Double {
        let track = group.track
        let trackAffinity = Self.signedUnit(habitSignals.trackAffinity[track.id] ?? 0)
        let artistAffinity = AutomixCanonicalIdentity.artistKeys(for: track)
            .compactMap { habitSignals.artistAffinity[$0] }
            .map(Self.signedUnit)
            .max() ?? 0
        let albumAffinity = AutomixCanonicalIdentity.albumKey(for: track)
            .map { Self.signedUnit(habitSignals.albumAffinity[$0] ?? 0) } ?? 0
        let affinity = trackAffinity * 0.5 + artistAffinity * 0.35 + albumAffinity * 0.15
        let outcomePenalty = min(
            artistOutcomePenalties[AutomixCanonicalIdentity.primaryArtistKey(for: track), default: 0] +
                (AutomixCanonicalIdentity.albumKey(for: track)
                    .map { albumOutcomePenalties[$0, default: 0] } ?? 0),
            0.25
        )
        // YTM's live native radio order is the freshest ranking signal we have.
        // Lifetime view totals are deliberately excluded: they reward age, not
        // whether a song is currently popular or contextually relevant.
        return quality * 0.85 + affinity * 0.15 - outcomePenalty
    }

    private func satisfies(
        _ policy: AutomixConstraintPolicy,
        track: Track,
        history: [Track]
    ) -> Bool {
        if policy.artistSeparation > 0,
           history.suffix(policy.artistSeparation).contains(where: {
               AutomixCanonicalIdentity.sharesPrimaryArtist($0, track)
           }) {
            return false
        }

        let precedingWindowCount = max(policy.artistWindow - 1, 0)
        let priorOccurrences = history.suffix(precedingWindowCount).count(where: {
            AutomixCanonicalIdentity.sharesPrimaryArtist($0, track)
        })
        guard priorOccurrences < policy.maximumArtistOccurrences else { return false }

        if policy.albumSeparation > 0,
           let albumKey = AutomixCanonicalIdentity.albumKey(for: track),
           history.suffix(policy.albumSeparation).contains(where: {
               AutomixCanonicalIdentity.albumKey(for: $0) == albumKey
           }) {
            return false
        }
        return true
    }

    private static func groupedCandidates(_ candidates: [AutomixCandidate]) -> [CandidateGroup] {
        Dictionary(grouping: candidates, by: { $0.track.id }).map { _, values in
            let provenance = values.sorted(by: provenanceBefore)
            let track = values.map(\.track).sorted(by: richerTrackBefore).first ?? values[0].track
            return CandidateGroup(
                track: track,
                provenance: provenance,
                anchoredProvenance: provenance
            )
        }.sorted { left, right in
            if left.track.id != right.track.id { return left.track.id < right.track.id }
            return trackSignature(left.track) < trackSignature(right.track)
        }
    }

    private static func provenanceBefore(_ left: AutomixCandidate, _ right: AutomixCandidate) -> Bool {
        if left.continuationDepth != right.continuationDepth {
            return left.continuationDepth < right.continuationDepth
        }
        if left.nativeRank != right.nativeRank { return left.nativeRank < right.nativeRank }
        if left.seedID != right.seedID { return left.seedID < right.seedID }
        return trackSignature(left.track) < trackSignature(right.track)
    }

    private static func rankedBefore(_ left: RankedGroup, _ right: RankedGroup) -> Bool {
        if abs(left.score - right.score) > 0.000_000_1 { return left.score > right.score }
        if abs(left.quality - right.quality) > 0.000_000_1 {
            return left.quality > right.quality
        }
        let leftBest = left.group.anchoredProvenance.first
        let rightBest = right.group.anchoredProvenance.first
        if leftBest?.continuationDepth != rightBest?.continuationDepth {
            return (leftBest?.continuationDepth ?? .max) < (rightBest?.continuationDepth ?? .max)
        }
        if leftBest?.nativeRank != rightBest?.nativeRank {
            return (leftBest?.nativeRank ?? .max) < (rightBest?.nativeRank ?? .max)
        }
        return left.group.track.id < right.group.track.id
    }

    private static func richerTrackBefore(_ left: Track, _ right: Track) -> Bool {
        let leftScore = metadataScore(left)
        let rightScore = metadataScore(right)
        if leftScore != rightScore { return leftScore > rightScore }
        return trackSignature(left) < trackSignature(right)
    }

    private static func metadataScore(_ track: Track) -> Int {
        var score = 0
        score += (track.artistIDs?.isEmpty == false) ? 2 : 0
        score += (track.artistCredits?.isEmpty == false) ? 3 : 0
        score += track.albumID == nil ? 0 : 2
        score += track.albumName == nil ? 0 : 1
        score += track.viewCount == nil ? 0 : 1
        score += track.artworkURL.isEmpty ? 0 : 1
        score += track.duration > 0 ? 1 : 0
        return score
    }

    private static func trackSignature(_ track: Track) -> String {
        [
            track.id,
            track.title,
            track.artist,
            track.albumID ?? "",
            track.albumName ?? "",
            track.artistIDs?.joined(separator: ",") ?? ""
        ].joined(separator: "\u{1F}")
    }

    private static func uniqueTracks(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.id).inserted }
    }

    private static func signedUnit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, -1), 1) : 0
    }
}
