import Combine
import Foundation

/// A locally persisted playback outcome. Callers should record one selection event
/// and, when available, one terminal outcome for the same `playbackID`.
enum PlaybackHabitOutcome: String, CaseIterable {
    case intentionalSelection
    case qualifiedPlay
    case naturalCompletion
    case earlyManualSkip
    case automixRemoval
    case playFailure
}

/// Bounded, time-decayed evidence for one track, artist identity, or album identity.
struct PlaybackHabitEntitySignal: Equatable {
    static let neutral = PlaybackHabitEntitySignal(
        affinity: 0,
        avoidance: 0,
        failureRisk: 0,
        skipRate: 0,
        completionRate: 0,
        confidence: 0,
        evidenceCount: 0,
        lastEventAt: nil
    )

    /// Positive values favor the entity and negative values discourage it. Range: -1...1.
    let affinity: Double
    /// Explicit rejection evidence independent of positive affinity. Range: 0...1.
    let avoidance: Double
    /// Short-lived playback failure evidence. Range: 0...1.
    let failureRisk: Double
    /// Regularized manual-skip rate. Range: 0...1.
    let skipRate: Double
    /// Regularized natural-completion rate. Range: 0...1.
    let completionRate: Double
    /// Amount of effective evidence after decay. Range: 0...1.
    let confidence: Double
    /// Raw retained event count. Bounded by the store's event cap.
    let evidenceCount: Int
    let lastEventAt: Date?
}

/// Recent behavior within one playback session, suitable for repeat/cooldown rules.
struct PlaybackHabitSessionSignal: Equatable {
    static let empty = PlaybackHabitSessionSignal(
        sessionID: nil,
        recentTrackIDs: [],
        artistOccurrences: [:],
        albumOccurrences: [:],
        rejectedTrackIDs: [],
        failedTrackIDs: [],
        skipRate: 0,
        repeatTolerance: 0.5
    )

    let sessionID: UUID?
    /// Most recent unique tracks, newest first. Capped by the store.
    let recentTrackIDs: [String]
    let artistOccurrences: [String: Int]
    let albumOccurrences: [String: Int]
    let rejectedTrackIDs: Set<String>
    let failedTrackIDs: Set<String>
    let skipRate: Double
    /// Smoothed observed tolerance for nearby track/artist repeats. Range: 0...1.
    let repeatTolerance: Double
}

/// A compact projection of a snapshot for one Automix candidate.
struct PlaybackHabitCandidateSignal: Equatable {
    let trackAffinity: Double
    let artistAffinity: Double
    let albumAffinity: Double
    let avoidance: Double
    let failureRisk: Double
    let skipRate: Double
    let durationAffinity: Double
    let recentArtistOccurrences: Int
    let recentAlbumOccurrences: Int
    let wasPlayedRecently: Bool
    let wasRejectedInSession: Bool

    /// A conservative bounded prior. Sequence diversity should still be enforced separately.
    var selectionAffinity: Double {
        Self.clamp(
            trackAffinity * 0.55 +
                artistAffinity * 0.30 +
                albumAffinity * 0.15 -
                avoidance * 0.65 -
                failureRisk * 0.35,
            lower: -1,
            upper: 1
        )
    }

    private static func clamp(_ value: Double, lower: Double, upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}

/// Immutable selection input derived entirely from local playback outcomes.
struct PlaybackHabitSnapshot: Equatable {
    let generatedAt: Date
    let trackSignals: [String: PlaybackHabitEntitySignal]
    /// Keys are `id:<YouTube artist id>` and/or normalized `name:<artist name>` aliases.
    let artistSignals: [String: PlaybackHabitEntitySignal]
    /// Keys are `id:<album id>` and/or normalized `name:<album>|<primary artist>` aliases.
    let albumSignals: [String: PlaybackHabitEntitySignal]
    let session: PlaybackHabitSessionSignal
    let preferredDuration: Double?
    /// Typical absolute log-duration variation. Range: 0.15...0.80 when available.
    let durationTolerance: Double?
    let skipRate: Double
    let repeatTolerance: Double

    func candidateSignal(for track: Track) -> PlaybackHabitCandidateSignal {
        let artistKeys = PlaybackHabitIdentity.artistKeys(for: track)
        let albumKeys = PlaybackHabitIdentity.albumKeys(for: track)
        let matchingArtistSignals = artistKeys.compactMap { artistSignals[$0] }
        let matchingAlbumSignals = albumKeys.compactMap { albumSignals[$0] }
        let trackSignal = trackSignals[track.id] ?? .neutral
        let artistAffinity = Self.average(matchingArtistSignals.map(\.affinity))
        let albumAffinity = Self.average(matchingAlbumSignals.map(\.affinity))
        let artistAvoidance = matchingArtistSignals.map(\.avoidance).max() ?? 0
        let albumAvoidance = matchingAlbumSignals.map(\.avoidance).max() ?? 0
        let artistSkipRate = matchingArtistSignals.map(\.skipRate).max() ?? 0
        let albumSkipRate = matchingAlbumSignals.map(\.skipRate).max() ?? 0

        return PlaybackHabitCandidateSignal(
            trackAffinity: trackSignal.affinity,
            artistAffinity: artistAffinity,
            albumAffinity: albumAffinity,
            avoidance: max(
                trackSignal.avoidance,
                artistAvoidance * 0.50,
                albumAvoidance * 0.35
            ),
            failureRisk: trackSignal.failureRisk,
            skipRate: max(trackSignal.skipRate, artistSkipRate, albumSkipRate),
            durationAffinity: durationAffinity(for: track.duration),
            recentArtistOccurrences: artistKeys.compactMap {
                session.artistOccurrences[$0]
            }.max() ?? 0,
            recentAlbumOccurrences: albumKeys.compactMap {
                session.albumOccurrences[$0]
            }.max() ?? 0,
            wasPlayedRecently: session.recentTrackIDs.contains(track.id),
            wasRejectedInSession: session.rejectedTrackIDs.contains(track.id)
        )
    }

    /// Returns a neutral 0.5 when duration preference cannot be inferred.
    func durationAffinity(for duration: Double) -> Double {
        guard let preferredDuration,
              let durationTolerance,
              preferredDuration > 0,
              duration.isFinite,
              duration > 0 else { return 0.5 }
        let distance = abs(log(duration / preferredDuration))
        return min(max(exp(-distance / max(durationTolerance, 0.15)), 0), 1)
    }

    private static func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }
}

@MainActor
final class PlaybackHabitStore: ObservableObject {
    @Published private(set) var revision = 0

    nonisolated static let defaultMaximumEventCount = 600
    nonisolated static let defaultRetentionInterval: TimeInterval = 180 * 24 * 60 * 60

    private let defaults: UserDefaults
    private let storageKey: String
    private let maximumEventCount: Int
    private let retentionInterval: TimeInterval
    private var events: [PlaybackHabitEvent] = []

    var eventCount: Int { events.count }

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.eli.innertubemusic.playbackHabits.v1",
        maximumEventCount: Int = defaultMaximumEventCount,
        retentionInterval: TimeInterval = defaultRetentionInterval
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.maximumEventCount = max(maximumEventCount, 1)
        self.retentionInterval = max(retentionInterval, 60)
        load()
        if prune(now: Date()) { persist() }
    }

    /// Records only local identity keys and outcome metadata; titles and artwork are not persisted.
    /// `progress` and `duration` are seconds. Passing the same `playbackID` for selection and
    /// completion lets session/repeat metrics treat them as one play.
    func record(
        track: Track,
        outcome: PlaybackHabitOutcome,
        progress: Double? = nil,
        duration: Double? = nil,
        isAutomix: Bool = false,
        sessionID: UUID? = nil,
        playbackID: UUID? = nil,
        at date: Date = Date()
    ) {
        guard !track.id.isEmpty else { return }
        let resolvedDuration = Self.positiveFinite(duration) ??
            Self.positiveFinite(track.duration)
        let progressFraction: Double?
        if let progress = Self.nonnegativeFinite(progress),
           let resolvedDuration,
           resolvedDuration > 0 {
            progressFraction = Self.clamp(progress / resolvedDuration, lower: 0, upper: 1)
        } else {
            progressFraction = nil
        }

        events.append(PlaybackHabitEvent(
            id: UUID(),
            playbackID: playbackID,
            sessionID: sessionID,
            trackID: track.id,
            artistKeys: PlaybackHabitIdentity.artistKeys(for: track),
            albumKeys: PlaybackHabitIdentity.albumKeys(for: track),
            duration: resolvedDuration,
            kind: PlaybackHabitEvent.Kind(outcome),
            progressFraction: progressFraction,
            isAutomix: isAutomix,
            recordedAt: date
        ))
        _ = prune(now: date)
        revision &+= 1
        persist()
    }

    func snapshot(now: Date = Date(), sessionID: UUID? = nil) -> PlaybackHabitSnapshot {
        if prune(now: now) { persist() }
        let eligibleEvents = events.filter { $0.recordedAt <= now }
        let signalEvents = Self.coalescedOutcomeEvents(eligibleEvents)
        let trackSignals = Self.signals(
            from: signalEvents,
            keys: { [$0.trackID] },
            dimension: .track,
            now: now
        )
        let artistSignals = Self.signals(
            from: signalEvents,
            keys: \.artistKeys,
            dimension: .artist,
            now: now
        )
        let albumSignals = Self.signals(
            from: signalEvents,
            keys: \.albumKeys,
            dimension: .album,
            now: now
        )
        let playbacks = Self.playbackSamples(from: signalEvents)
        let durationProfile = Self.durationProfile(from: playbacks, now: now)

        return PlaybackHabitSnapshot(
            generatedAt: now,
            trackSignals: trackSignals,
            artistSignals: artistSignals,
            albumSignals: albumSignals,
            session: Self.sessionSignal(
                events: signalEvents,
                playbacks: playbacks,
                sessionID: sessionID,
                now: now
            ),
            preferredDuration: durationProfile.preferred,
            durationTolerance: durationProfile.tolerance,
            skipRate: Self.skipRate(from: signalEvents, now: now),
            repeatTolerance: Self.repeatTolerance(from: playbacks, now: now)
        )
    }

    /// A qualified listen is provisional evidence. Once the same playback has a
    /// terminal outcome, use only that final outcome and collapse duplicate
    /// terminal notifications to the most recent one.
    private static func coalescedOutcomeEvents(
        _ events: [PlaybackHabitEvent]
    ) -> [PlaybackHabitEvent] {
        var terminalByPlaybackID: [UUID: PlaybackHabitEvent] = [:]
        for event in events where event.kind.isTerminalOutcome {
            guard let playbackID = event.playbackID else { continue }
            if let existing = terminalByPlaybackID[playbackID],
               existing.recordedAt > event.recordedAt {
                continue
            }
            terminalByPlaybackID[playbackID] = event
        }

        let resolvedPlaybackIDs = Set(terminalByPlaybackID.keys)
        let retainedTerminalEventIDs = Set(terminalByPlaybackID.values.map(\.id))
        return events.filter { event in
            guard let playbackID = event.playbackID else { return true }
            if event.kind == .qualifiedPlay,
               resolvedPlaybackIDs.contains(playbackID) {
                return false
            }
            if event.kind.isTerminalOutcome {
                return retainedTerminalEventIDs.contains(event.id)
            }
            return true
        }
    }

    func removeAll() {
        guard !events.isEmpty || defaults.object(forKey: storageKey) != nil else { return }
        events.removeAll()
        revision &+= 1
        defaults.removeObject(forKey: storageKey)
    }

    private enum SignalDimension {
        case track
        case artist
        case album

        var positiveScale: Double {
            switch self {
            case .track: 1
            case .artist: 0.40
            case .album: 0.28
            }
        }

        var negativeScale: Double {
            switch self {
            case .track: 1
            case .artist: 0.18
            case .album: 0.12
            }
        }

        var carriesFailure: Bool { self == .track }
    }

    private struct Accumulator {
        var positive = 0.0
        var negative = 0.0
        var failure = 0.0
        var skips = 0.0
        var completions = 0.0
        var terminalEvidence = 0.0
        var evidenceCount = 0
        var lastEventAt: Date?

        mutating func add(
            _ contribution: Contribution,
            dimension: SignalDimension,
            date: Date
        ) {
            positive += contribution.positive * dimension.positiveScale
            negative += contribution.negative * dimension.negativeScale
            failure += dimension.carriesFailure ? contribution.failure : 0
            skips += contribution.skips * dimension.negativeScale
            completions += contribution.completions * dimension.positiveScale
            terminalEvidence += contribution.terminalEvidence * max(
                dimension.positiveScale,
                dimension.negativeScale
            )
            evidenceCount += 1
            if lastEventAt == nil || date > lastEventAt! { lastEventAt = date }
        }

        var signal: PlaybackHabitEntitySignal {
            let positiveAffinity = positive / (positive + 1.25)
            // A larger prior on negative evidence prevents one skip from becoming a ban.
            let avoidance = negative / (negative + 3.0)
            return PlaybackHabitEntitySignal(
                affinity: Self.clamp(positiveAffinity - avoidance, lower: -1, upper: 1),
                avoidance: Self.clamp(avoidance, lower: 0, upper: 1),
                failureRisk: Self.clamp(failure / (failure + 1.5), lower: 0, upper: 1),
                skipRate: Self.clamp(skips / (terminalEvidence + 1.5), lower: 0, upper: 1),
                completionRate: Self.clamp(
                    completions / (terminalEvidence + 1.5),
                    lower: 0,
                    upper: 1
                ),
                confidence: Self.clamp(
                    1 - exp(-(positive + negative) * 0.7),
                    lower: 0,
                    upper: 1
                ),
                evidenceCount: evidenceCount,
                lastEventAt: lastEventAt
            )
        }

        private static func clamp(_ value: Double, lower: Double, upper: Double) -> Double {
            min(max(value, lower), upper)
        }
    }

    private struct Contribution {
        var positive = 0.0
        var negative = 0.0
        var failure = 0.0
        var skips = 0.0
        var completions = 0.0
        var terminalEvidence = 0.0
    }

    private struct PlaybackSample {
        let key: UUID
        var sessionID: UUID?
        var trackID: String
        var artistKeys: [String]
        var albumKeys: [String]
        var duration: Double?
        var date: Date
        var isAutomix: Bool
        var wasIntentional = false
        var wasQualified = false
        var wasCompleted = false
        var wasSkipped = false

        var evidenceWeight: Double {
            if wasIntentional { return 1 }
            if isAutomix { return 0.15 }
            if wasCompleted { return 0.75 }
            if wasQualified { return 0.55 }
            return 0.35
        }
    }

    private static func signals(
        from events: [PlaybackHabitEvent],
        keys: (PlaybackHabitEvent) -> [String],
        dimension: SignalDimension,
        now: Date
    ) -> [String: PlaybackHabitEntitySignal] {
        var accumulators: [String: Accumulator] = [:]
        for event in events {
            let contribution = contribution(for: event, now: now)
            guard contribution.positive > 0 || contribution.negative > 0 ||
                    contribution.failure > 0 || contribution.terminalEvidence > 0 else {
                continue
            }
            for key in Set(keys(event)).filter({ !$0.isEmpty }) {
                var accumulator = accumulators[key] ?? Accumulator()
                accumulator.add(contribution, dimension: dimension, date: event.recordedAt)
                accumulators[key] = accumulator
            }
        }
        return accumulators.mapValues(\.signal)
    }

    private static func contribution(for event: PlaybackHabitEvent, now: Date) -> Contribution {
        let age = max(now.timeIntervalSince(event.recordedAt), 0)
        let preferenceDecay = pow(0.5, age / (30 * 24 * 60 * 60))
        let failureDecay = pow(0.5, age / (3 * 24 * 60 * 60))
        var result = Contribution()

        switch event.kind {
        case .intentionalSelection:
            result.positive = 1.0 * preferenceDecay
        case .qualifiedPlay:
            let strength = event.isAutomix ? 0.08 : 0.45
            result.positive = strength * preferenceDecay
            result.terminalEvidence = (event.isAutomix ? 0.20 : 0.60) * preferenceDecay
        case .naturalCompletion:
            let strength = event.isAutomix ? 0.15 : 0.75
            result.positive = strength * preferenceDecay
            result.completions = (event.isAutomix ? 0.20 : 1.0) * preferenceDecay
            result.terminalEvidence = (event.isAutomix ? 0.25 : 1.0) * preferenceDecay
        case .earlyManualSkip:
            let severity: Double
            if let progress = event.progressFraction {
                severity = clamp((0.40 - progress) / 0.40, lower: 0, upper: 1)
            } else {
                // Unknown progress remains weak evidence rather than a ban.
                severity = 0.35
            }
            result.negative = 0.60 * severity * preferenceDecay
            result.skips = severity * preferenceDecay
            result.terminalEvidence = preferenceDecay
        case .automixRemoval:
            result.negative = 0.85 * preferenceDecay
        case .playFailure:
            // Failures affect only the track availability signal, never artist or album taste.
            result.failure = failureDecay
        case .unknown:
            break
        }
        return result
    }

    private static func playbackSamples(from events: [PlaybackHabitEvent]) -> [PlaybackSample] {
        var samples: [UUID: PlaybackSample] = [:]
        for event in events where event.kind.isPlaybackEvidence {
            let key = event.playbackID ?? event.id
            var sample = samples[key] ?? PlaybackSample(
                key: key,
                sessionID: event.sessionID,
                trackID: event.trackID,
                artistKeys: event.artistKeys,
                albumKeys: event.albumKeys,
                duration: event.duration,
                date: event.recordedAt,
                isAutomix: event.isAutomix
            )
            sample.sessionID = sample.sessionID ?? event.sessionID
            sample.trackID = event.trackID
            if !event.artistKeys.isEmpty { sample.artistKeys = event.artistKeys }
            if !event.albumKeys.isEmpty { sample.albumKeys = event.albumKeys }
            sample.duration = event.duration ?? sample.duration
            sample.date = max(sample.date, event.recordedAt)
            sample.isAutomix = sample.isAutomix && event.isAutomix
            sample.wasIntentional = sample.wasIntentional || event.kind == .intentionalSelection
            sample.wasQualified = sample.wasQualified || event.kind == .qualifiedPlay
            sample.wasCompleted = sample.wasCompleted || event.kind == .naturalCompletion
            sample.wasSkipped = sample.wasSkipped || event.kind == .earlyManualSkip
            samples[key] = sample
        }
        return samples.values.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.key.uuidString < $1.key.uuidString
        }
    }

    private static func durationProfile(
        from playbacks: [PlaybackSample],
        now: Date
    ) -> (preferred: Double?, tolerance: Double?) {
        let values: [(value: Double, weight: Double)] = playbacks.compactMap { sample in
            guard !sample.wasSkipped,
                  let duration = sample.duration,
                  duration.isFinite,
                  duration > 0 else { return nil }
            let decay = pow(0.5, max(now.timeIntervalSince(sample.date), 0) /
                (45 * 24 * 60 * 60))
            return (duration, sample.evidenceWeight * decay)
        }
        guard let preferred = weightedMedian(values) else { return (nil, nil) }
        let deviations = values.map {
            (value: abs(log($0.value / preferred)), weight: $0.weight)
        }
        let tolerance = clamp(weightedMedian(deviations) ?? 0.25, lower: 0.15, upper: 0.80)
        return (preferred, tolerance)
    }

    private static func skipRate(from events: [PlaybackHabitEvent], now: Date) -> Double {
        var skips = 0.0
        var accepted = 0.0
        for event in events {
            let value = contribution(for: event, now: now)
            skips += value.skips
            if event.kind == .qualifiedPlay || event.kind == .naturalCompletion {
                accepted += value.terminalEvidence
            }
        }
        return clamp(skips / (skips + accepted + 2), lower: 0, upper: 1)
    }

    private static func repeatTolerance(
        from playbacks: [PlaybackSample],
        now: Date
    ) -> Double {
        repeatToleranceFromOrderedPlaybacks(playbacks, now: now)
    }

    private static func repeatToleranceFromOrderedPlaybacks(
        _ playbacks: [PlaybackSample],
        now: Date
    ) -> Double {
        var recent: [PlaybackSample] = []
        var repeatWeight = 0.0
        var transitionWeight = 0.0
        for sample in playbacks {
            defer {
                recent.append(sample)
                if recent.count > 5 { recent.removeFirst(recent.count - 5) }
            }
            guard !recent.isEmpty else { continue }
            let decay = pow(0.5, max(now.timeIntervalSince(sample.date), 0) /
                (30 * 24 * 60 * 60))
            let weight = sample.evidenceWeight * decay
            transitionWeight += weight
            let priorTrackIDs = Set(recent.map(\.trackID))
            let priorArtistKeys = Set(recent.flatMap(\.artistKeys))
            if priorTrackIDs.contains(sample.trackID) ||
                !priorArtistKeys.isDisjoint(with: sample.artistKeys) {
                repeatWeight += weight
            }
        }
        guard transitionWeight > 0 else { return 0.5 }
        let observed = repeatWeight / transitionWeight
        let confidence = transitionWeight / (transitionWeight + 6)
        return clamp(0.5 * (1 - confidence) + observed * confidence, lower: 0, upper: 1)
    }

    private static func sessionSignal(
        events: [PlaybackHabitEvent],
        playbacks: [PlaybackSample],
        sessionID: UUID?,
        now: Date
    ) -> PlaybackHabitSessionSignal {
        guard let sessionID else { return .empty }
        let sessionPlaybacks = Array(playbacks.filter {
            $0.sessionID == sessionID
        }.suffix(24))
        let sessionEvents = events.filter { $0.sessionID == sessionID }
        var recentTrackIDs: [String] = []
        var seenTrackIDs = Set<String>()
        var artistOccurrences: [String: Int] = [:]
        var albumOccurrences: [String: Int] = [:]
        for sample in sessionPlaybacks.reversed() {
            if seenTrackIDs.insert(sample.trackID).inserted,
               recentTrackIDs.count < 30 {
                recentTrackIDs.append(sample.trackID)
            }
            for key in Set(sample.artistKeys) {
                artistOccurrences[key, default: 0] += 1
            }
            for key in Set(sample.albumKeys) {
                albumOccurrences[key, default: 0] += 1
            }
        }
        let rejected = Set(sessionEvents.compactMap { event -> String? in
            guard event.kind == .automixRemoval ||
                    (event.kind == .earlyManualSkip &&
                        (event.progressFraction ?? 0.14) < 0.40) else { return nil }
            return event.trackID
        })
        let failed = Set(sessionEvents.compactMap {
            $0.kind == .playFailure ? $0.trackID : nil
        })
        return PlaybackHabitSessionSignal(
            sessionID: sessionID,
            recentTrackIDs: recentTrackIDs,
            artistOccurrences: artistOccurrences,
            albumOccurrences: albumOccurrences,
            rejectedTrackIDs: rejected,
            failedTrackIDs: failed,
            skipRate: skipRate(from: sessionEvents, now: now),
            repeatTolerance: repeatToleranceFromOrderedPlaybacks(sessionPlaybacks, now: now)
        )
    }

    private static func weightedMedian(
        _ values: [(value: Double, weight: Double)]
    ) -> Double? {
        let sorted = values.filter {
            $0.value.isFinite && $0.weight.isFinite && $0.weight > 0
        }.sorted { $0.value < $1.value }
        guard !sorted.isEmpty else { return nil }
        let threshold = sorted.reduce(0) { $0 + $1.weight } / 2
        var cumulative = 0.0
        for item in sorted {
            cumulative += item.weight
            if cumulative >= threshold { return item.value }
        }
        return sorted.last?.value
    }

    @discardableResult
    private func prune(now: Date) -> Bool {
        let previousCount = events.count
        let oldestDate = now.addingTimeInterval(-retentionInterval)
        events = events.filter {
            !$0.trackID.isEmpty && $0.recordedAt >= oldestDate
        }.sorted {
            if $0.recordedAt != $1.recordedAt { return $0.recordedAt < $1.recordedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        if events.count > maximumEventCount {
            events.removeFirst(events.count - maximumEventCount)
        }
        return events.count != previousCount
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        let decoder = JSONDecoder()
        if let state = try? decoder.decode(PlaybackHabitPersistedState.self, from: data) {
            events = state.events
        } else if let legacyEvents = try? decoder.decode([PlaybackHabitEvent].self, from: data) {
            // Accept the original array-only shape if a development build persisted it.
            events = legacyEvents
        } else {
            events = []
        }
    }

    private func persist() {
        do {
            defaults.set(
                try JSONEncoder().encode(PlaybackHabitPersistedState(
                    version: PlaybackHabitPersistedState.currentVersion,
                    events: events
                )),
                forKey: storageKey
            )
        } catch {
            // Habit data is advisory; playback must never fail because persistence did.
        }
    }

    private static func positiveFinite(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func nonnegativeFinite(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func clamp(_ value: Double, lower: Double, upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}

private enum PlaybackHabitIdentity {
    static func artistKeys(for track: Track) -> [String] {
        var keys = Set<String>()
        let credits = track.artistCredits ?? []
        for credit in credits {
            if let id = credit.id?.trimmingCharacters(in: .whitespacesAndNewlines),
               !id.isEmpty {
                keys.insert("id:\(id)")
            }
            let name = normalized(credit.name)
            if !name.isEmpty { keys.insert("name:\(name)") }
        }
        for id in track.artistIDs ?? [] {
            let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { keys.insert("id:\(value)") }
        }
        let fallbackName = normalized(track.artist)
        if !fallbackName.isEmpty { keys.insert("name:\(fallbackName)") }
        return keys.sorted()
    }

    static func albumKeys(for track: Track) -> [String] {
        var keys = Set<String>()
        if let albumID = track.albumID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !albumID.isEmpty {
            keys.insert("id:\(albumID)")
        }
        if let albumName = track.albumName {
            let name = normalized(albumName)
            if !name.isEmpty {
                let primaryArtist = artistKeys(for: track).first ?? "unknown"
                keys.insert("name:\(name)|\(primaryArtist)")
            }
        }
        return keys.sorted()
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private struct PlaybackHabitPersistedState: Codable {
    static let currentVersion = 1

    let version: Int
    let events: [PlaybackHabitEvent]

    private enum CodingKeys: String, CodingKey {
        case version
        case events
    }

    init(version: Int, events: [PlaybackHabitEvent]) {
        self.version = version
        self.events = events
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? 0
        events = (try? container.decode([PlaybackHabitEvent].self, forKey: .events)) ?? []
    }
}

private struct PlaybackHabitEvent: Codable {
    enum Kind: String {
        case intentionalSelection
        case qualifiedPlay
        case naturalCompletion
        case earlyManualSkip
        case automixRemoval
        case playFailure
        case unknown

        init(_ outcome: PlaybackHabitOutcome) {
            self = Kind(rawValue: outcome.rawValue) ?? .unknown
        }

        var isPlaybackEvidence: Bool {
            switch self {
            case .intentionalSelection, .qualifiedPlay, .naturalCompletion, .earlyManualSkip:
                true
            case .automixRemoval, .playFailure, .unknown:
                false
            }
        }

        var isTerminalOutcome: Bool {
            switch self {
            case .naturalCompletion, .earlyManualSkip, .automixRemoval, .playFailure:
                true
            case .intentionalSelection, .qualifiedPlay, .unknown:
                false
            }
        }
    }

    let id: UUID
    let playbackID: UUID?
    let sessionID: UUID?
    let trackID: String
    let artistKeys: [String]
    let albumKeys: [String]
    let duration: Double?
    let kind: Kind
    let progressFraction: Double?
    let isAutomix: Bool
    let recordedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case playbackID
        case sessionID
        case trackID
        case artistKeys
        case albumKeys
        case duration
        case kind
        case progressFraction
        case isAutomix
        case recordedAt
    }

    init(
        id: UUID,
        playbackID: UUID?,
        sessionID: UUID?,
        trackID: String,
        artistKeys: [String],
        albumKeys: [String],
        duration: Double?,
        kind: Kind,
        progressFraction: Double?,
        isAutomix: Bool,
        recordedAt: Date
    ) {
        self.id = id
        self.playbackID = playbackID
        self.sessionID = sessionID
        self.trackID = trackID
        self.artistKeys = artistKeys
        self.albumKeys = albumKeys
        self.duration = duration
        self.kind = kind
        self.progressFraction = progressFraction
        self.isAutomix = isAutomix
        self.recordedAt = recordedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        playbackID = try? container.decode(UUID.self, forKey: .playbackID)
        sessionID = try? container.decode(UUID.self, forKey: .sessionID)
        trackID = (try? container.decode(String.self, forKey: .trackID)) ?? ""
        artistKeys = (try? container.decode([String].self, forKey: .artistKeys)) ?? []
        albumKeys = (try? container.decode([String].self, forKey: .albumKeys)) ?? []
        duration = try? container.decode(Double.self, forKey: .duration)
        let rawKind = (try? container.decode(String.self, forKey: .kind)) ?? ""
        kind = Kind(rawValue: rawKind) ?? .unknown
        progressFraction = try? container.decode(Double.self, forKey: .progressFraction)
        isAutomix = (try? container.decode(Bool.self, forKey: .isAutomix)) ?? false
        recordedAt = (try? container.decode(Date.self, forKey: .recordedAt)) ?? .distantPast
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(playbackID, forKey: .playbackID)
        try container.encodeIfPresent(sessionID, forKey: .sessionID)
        try container.encode(trackID, forKey: .trackID)
        try container.encode(artistKeys, forKey: .artistKeys)
        try container.encode(albumKeys, forKey: .albumKeys)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encode(kind.rawValue, forKey: .kind)
        try container.encodeIfPresent(progressFraction, forKey: .progressFraction)
        try container.encode(isAutomix, forKey: .isAutomix)
        try container.encode(recordedAt, forKey: .recordedAt)
    }
}
