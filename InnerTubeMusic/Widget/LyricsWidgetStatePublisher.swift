import Combine
import Foundation
import WidgetKit

@MainActor
final class LyricsWidgetStatePublisher {
    private struct ContentKey: Equatable {
        let phase: LyricsWidgetSnapshot.Phase
        let trackID: String?
        let track: LyricsWidgetSnapshot.TrackMetadata?
        let isPlaying: Bool
        let isLoading: Bool
        let durationQuarterSeconds: Int
        let cues: [LyricsWidgetSnapshot.Cue]

        init(snapshot: LyricsWidgetSnapshot) {
            phase = snapshot.phase
            trackID = snapshot.trackID
            track = snapshot.track
            isPlaying = snapshot.isPlaying
            isLoading = snapshot.isLoading
            durationQuarterSeconds = Int((snapshot.duration * 4).rounded())
            cues = snapshot.cues
        }
    }

    private struct TimelineKey: Equatable {
        let phase: LyricsWidgetSnapshot.Phase
        let trackID: String?
        let track: LyricsWidgetSnapshot.TrackMetadata?
        let isPlaying: Bool
        let hasKnownDuration: Bool
        let cues: [LyricsWidgetSnapshot.Cue]

        init(snapshot: LyricsWidgetSnapshot) {
            phase = snapshot.phase
            trackID = snapshot.trackID
            track = snapshot.track
            isPlaying = snapshot.isPlaying
            hasKnownDuration = snapshot.duration > 0
            cues = snapshot.cues
        }
    }

    private let player: PlayerStore
    private let lyrics: LyricsStore
    private let settings: AppSettingsStore
    private var observers = Set<AnyCancellable>()
    private var publishedSnapshot: LyricsWidgetSnapshot?
    private var publishedContentKey: ContentKey?
    private var publishedTimelineKey: TimelineKey?
    private var lastPresentation: LyricsWidgetPresentation?
    private var pendingEvaluationTask: Task<Void, Never>?
    private var lastWriteAttemptUptime: TimeInterval?
    private var lastReloadUptime: TimeInterval?
    private var pendingReloadTask: Task<Void, Never>?
    private var didReportStorageFailure = false

    init(
        player: PlayerStore,
        lyrics: LyricsStore,
        settings: AppSettingsStore
    ) {
        self.player = player
        self.lyrics = lyrics
        self.settings = settings
        observePlayback()
        evaluate(forceWrite: true)
    }

    func shutdown() {
        observers.removeAll()
        pendingEvaluationTask?.cancel()
        pendingEvaluationTask = nil
        pendingReloadTask?.cancel()
        pendingReloadTask = nil
        let idle = LyricsWidgetSnapshot.idle()
        do {
            try LyricsWidgetSnapshotStore.save(idle)
            WidgetCenter.shared.reloadTimelines(ofKind: LyricsWidgetSnapshot.widgetKind)
        } catch {
            reportStorageFailure(error)
        }
    }

    private func observePlayback() {
        Publishers.CombineLatest3(
            player.$currentTrack,
            player.$isPlaying,
            player.$isLoading
        )
        .sink { [weak self] _, _, isLoading in
            if isLoading {
                self?.cancelPendingReload()
            }
            self?.scheduleEvaluation()
        }
        .store(in: &observers)

        lyrics.$phase
            .sink { [weak self] _ in
                self?.scheduleEvaluation()
            }
            .store(in: &observers)

        settings.$preferredChineseLyricsScript
            .sink { [weak self] _ in
                self?.scheduleEvaluation()
            }
            .store(in: &observers)

        Timer.publish(every: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.evaluate()
            }
            .store(in: &observers)
    }

    private func evaluate(forceWrite: Bool = false) {
        // PlayerStore publishes the selected track before its AVPlayer item is
        // ready. Keep the existing widget timeline in place during that gap;
        // the isLoading observer schedules a fresh evaluation once playback is
        // ready.
        guard !player.isLoading else {
            cancelPendingReload()
            return
        }

        let date = Date()
        let candidate = makeSnapshot(at: date)
        let contentKey = ContentKey(snapshot: candidate)
        let timelineKey = TimelineKey(snapshot: candidate)
        let hasDiscontinuity = playbackDiscontinuity(
            candidate: candidate,
            at: date
        )
        let needsWrite = forceWrite ||
            contentKey != publishedContentKey ||
            hasDiscontinuity ||
            needsHeartbeat()

        if needsWrite {
            lastWriteAttemptUptime = ProcessInfo.processInfo.systemUptime
            do {
                try LyricsWidgetSnapshotStore.save(candidate)
                didReportStorageFailure = false
            } catch {
                reportStorageFailure(error)
            }
            publishedSnapshot = candidate
            publishedContentKey = contentKey
        }

        let presentation = candidate.presentation(at: date)
        let needsReload = forceWrite ||
            timelineKey != publishedTimelineKey ||
            presentation != lastPresentation ||
            hasDiscontinuity
        if needsReload {
            requestReload()
        }
        publishedTimelineKey = timelineKey
        lastPresentation = presentation
    }

    private func scheduleEvaluation() {
        guard pendingEvaluationTask == nil else { return }
        pendingEvaluationTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            pendingEvaluationTask = nil
            evaluate()
        }
    }

    private func needsHeartbeat() -> Bool {
        guard let publishedSnapshot,
              publishedSnapshot.phase != .idle else { return false }
        if publishedSnapshot.isPlaying, publishedSnapshot.duration > 0 {
            return false
        }
        guard let lastWriteAttemptUptime else { return true }
        return ProcessInfo.processInfo.systemUptime - lastWriteAttemptUptime >= 60
    }

    private func makeSnapshot(at date: Date) -> LyricsWidgetSnapshot {
        guard let track = player.currentTrack else {
            return .idle(at: date)
        }

        let playback = player.companionPlaybackSnapshot()
        let isAdvancing = player.isPlaying && !player.isLoading
        let phase: LyricsWidgetSnapshot.Phase
        let cues: [LyricsWidgetSnapshot.Cue]

        if lyrics.currentTrackID != track.id {
            phase = .loading
            cues = []
        } else {
            switch lyrics.phase {
            case .idle, .loading:
                phase = .loading
                cues = []
            case .available(let syncedLyrics):
                let validCues = makeLyricsWidgetCues(
                    from: syncedLyrics,
                    preferredScript: settings.preferredChineseLyricsScript
                )
                phase = validCues.isEmpty ? .unavailable : .available
                cues = validCues
            case .unavailable:
                phase = .unavailable
                cues = []
            case .failed:
                phase = .failed
                cues = []
            }
        }

        return LyricsWidgetSnapshot(
            phase: phase,
            trackID: track.id,
            track: LyricsWidgetSnapshot.TrackMetadata(
                title: track.title,
                artist: track.artist,
                artworkURL: track.artworkURL.isEmpty ? nil : track.artworkURL
            ),
            isPlaying: isAdvancing,
            isLoading: player.isLoading,
            updatedAt: date,
            anchorDate: date,
            anchorElapsed: playback.elapsed,
            duration: playback.duration,
            cues: cues
        )
    }

    private func playbackDiscontinuity(
        candidate: LyricsWidgetSnapshot,
        at date: Date
    ) -> Bool {
        guard let publishedSnapshot,
              publishedSnapshot.trackID == candidate.trackID,
              publishedSnapshot.phase == candidate.phase,
              publishedSnapshot.isPlaying == candidate.isPlaying,
              publishedSnapshot.isLoading == candidate.isLoading else {
            return true
        }

        let expectedElapsed = publishedSnapshot.elapsed(at: date)
        let tolerance = candidate.isPlaying ? 1.25 : 0.35
        return abs(expectedElapsed - candidate.anchorElapsed) > tolerance
    }

    private func requestReload() {
        let now = ProcessInfo.processInfo.systemUptime
        let minimumInterval: TimeInterval = 1
        let elapsedSinceReload = lastReloadUptime.map { now - $0 } ?? .infinity

        guard elapsedSinceReload < minimumInterval else {
            performReload(at: now)
            return
        }
        guard pendingReloadTask == nil else { return }

        let delay = minimumInterval - elapsedSinceReload
        pendingReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            pendingReloadTask = nil
            performReload(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    private func performReload(at uptime: TimeInterval) {
        cancelPendingReload()
        lastReloadUptime = uptime
        WidgetCenter.shared.reloadTimelines(ofKind: LyricsWidgetSnapshot.widgetKind)
    }

    private func cancelPendingReload() {
        pendingReloadTask?.cancel()
        pendingReloadTask = nil
    }

    private func reportStorageFailure(_ error: Error) {
        guard !didReportStorageFailure else { return }
        didReportStorageFailure = true
        AppErrorReporter.record(
            error,
            source: "LyricsWidget.sharedState",
            message: "Unable to update the lyrics widget."
        )
    }
}

func makeLyricsWidgetCues(
    from lyrics: SyncedLyrics,
    preferredScript: ChineseLyricsScript?
) -> [LyricsWidgetSnapshot.Cue] {
    let displayedLyrics = preferredScript.map { lyrics.converted(to: $0) } ?? lyrics
    return displayedLyrics.lines.compactMap { line in
        LyricsWidgetSnapshot.Cue(
            text: line.text,
            startTime: line.startTime,
            endTime: line.endTime
        )
    }
}
