import Combine
import Foundation
import ImageIO
import Network
import UIKit

@MainActor
final class TVCompanionStore: ObservableObject {
    enum ConnectionPhase: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)

        var isConnected: Bool {
            self == .connected
        }
    }

    @Published private(set) var connectionPhase: ConnectionPhase = .disconnected {
        didSet { updateIdleTimer() }
    }
    @Published private(set) var state: TVCompanionState?
    @Published private(set) var lyrics: TVCompanionLyricsPayload?
    @Published private(set) var artwork: UIImage?
    @Published private(set) var queueArtwork: [String: UIImage] = [:]
    @Published private(set) var elapsed: Double = 0

    private var wire: TVCompanionWireConnection?
    private var lastEndpoint: NWEndpoint?
    private var lastSequence: UInt64 = 0
    private var playbackAnchor: TVCompanionPlayback? {
        didSet { updateIdleTimer() }
    }
    private var anchorUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var clock: AnyCancellable?
    private var explicitlyDisconnected = false

    init() {
        clock = Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.updateElapsedClock() }
    }

    deinit {
        wire?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    var track: TVCompanionTrack? { state?.track }
    var queue: [TVCompanionQueueItem] { state?.queue ?? [] }
    var canReconnect: Bool { lastEndpoint != nil }

    var playbackStatus: TVCompanionPlaybackStatus {
        playbackAnchor?.status ?? state?.playback.status ?? .idle
    }

    var isPlaybackActive: Bool {
        playbackStatus == .playing || playbackStatus == .loading
    }

    var duration: Double {
        let value = playbackAnchor?.duration ?? state?.playback.duration ?? track?.duration ?? 0
        return value.isFinite ? max(value, 0) : 0
    }

    func connect(to endpoint: NWEndpoint) {
        explicitlyDisconnected = false
        lastEndpoint = endpoint
        lastSequence = 0
        connectionPhase = .connecting
        state = nil
        lyrics = nil
        artwork = nil
        queueArtwork = [:]
        playbackAnchor = nil
        elapsed = 0
        wire?.cancel()

        let connection = NWConnection(to: endpoint, using: .applicationService)
        let wire = TVCompanionWireConnection(connection: connection, label: "apple-tv")
        wire.onMessage = { [weak self] message in
            DispatchQueue.main.async { [weak self] in
                self?.receive(message)
            }
        }
        wire.onStateChange = { [weak self, weak wire] phase in
            DispatchQueue.main.async { [weak self, weak wire] in
                guard let self, self.wire === wire else { return }
                self.handle(phase)
            }
        }
        self.wire = wire
        wire.start()
    }

    func reconnect() {
        guard let lastEndpoint else { return }
        connect(to: lastEndpoint)
    }

    func disconnect() {
        explicitlyDisconnected = true
        wire?.cancel()
        wire = nil
        connectionPhase = .disconnected
    }

    func togglePlayback() {
        send(TVCompanionCommand(kind: .setPlaying, isPlaying: !isPlaybackActive))
    }

    func seek(to position: Double) {
        guard position.isFinite else { return }
        let clamped = min(max(position, 0), duration)
        send(TVCompanionCommand(kind: .seek, position: clamped))
        if let anchor = playbackAnchor {
            applyPlayback(TVCompanionPlayback(
                trackID: anchor.trackID,
                status: anchor.status,
                elapsed: clamped,
                duration: anchor.duration,
                outputLatency: anchor.outputLatency
            ))
        }
    }

    func seekBy(_ offset: Double) {
        seek(to: elapsed + offset)
    }

    func previous() {
        send(TVCompanionCommand(kind: .previous))
    }

    func next() {
        send(TVCompanionCommand(kind: .next))
    }

    func play(_ item: TVCompanionQueueItem) {
        send(TVCompanionCommand(kind: .playQueueTrack, trackID: item.track.id))
    }

    func remove(_ item: TVCompanionQueueItem) {
        send(TVCompanionCommand(kind: .removeQueueTrack, trackID: item.track.id))
    }

    func move(_ item: TVCompanionQueueItem, over target: TVCompanionQueueItem) {
        guard item.track.id != target.track.id else { return }
        send(TVCompanionCommand(
            kind: .reorderQueueTrack,
            trackID: item.track.id,
            targetTrackID: target.track.id
        ))
    }

    func moveEarlier(_ item: TVCompanionQueueItem) {
        guard let index = queue.firstIndex(where: { $0.id == item.id }), index > 0 else { return }
        move(item, over: queue[index - 1])
    }

    func moveLater(_ item: TVCompanionQueueItem) {
        guard let index = queue.firstIndex(where: { $0.id == item.id }),
              queue.indices.contains(index + 1) else { return }
        move(item, over: queue[index + 1])
    }

    func shuffleQueue() {
        send(TVCompanionCommand(kind: .shuffleQueue))
    }

    func artwork(for item: TVCompanionQueueItem) -> UIImage? {
        if item.isCurrent, let artwork {
            return artwork
        }
        return queueArtwork[item.track.id]
    }

    private func send(_ command: TVCompanionCommand) {
        guard connectionPhase.isConnected else { return }
        wire?.send(.command(command))
    }

    private func handle(_ phase: TVCompanionWireState) {
        switch phase {
        case .setup:
            connectionPhase = .connecting
        case .ready:
            connectionPhase = .connected
            send(TVCompanionCommand(kind: .requestSnapshot))
        case .waiting(let message):
            connectionPhase = .failed(message)
        case .failed(let message):
            connectionPhase = .failed(message)
        case .cancelled:
            if !explicitlyDisconnected, case .failed = connectionPhase {
                break
            } else if !explicitlyDisconnected {
                connectionPhase = .failed("The iPhone connection ended.")
            }
        }
    }

    private func receive(_ message: TVCompanionMessage) {
        guard message.sequence > lastSequence else { return }
        lastSequence = message.sequence

        switch message.kind {
        case .state:
            guard let incoming = message.state else { return }
            let previousTrackID = state?.track?.id
            state = incoming
            let queueTrackIDs = Set(incoming.queue.map(\.track.id))
            queueArtwork = queueArtwork.filter { queueTrackIDs.contains($0.key) }
            applyPlayback(incoming.playback)
            if previousTrackID != incoming.track?.id {
                lyrics = nil
                artwork = incoming.track.flatMap { queueArtwork[$0.id] }
            }
        case .progress:
            guard let progress = message.progress,
                  progress.trackID == state?.track?.id else { return }
            applyPlayback(progress)
        case .lyrics:
            guard let payload = message.lyrics,
                  payload.trackID == state?.track?.id else { return }
            lyrics = payload
        case .artwork:
            guard let payload = message.artwork,
                  let image = decodeArtwork(payload.data) else { return }
            queueArtwork[payload.trackID] = image
            trimQueueArtworkCache(preserving: payload.trackID)
            if payload.trackID == state?.track?.id {
                artwork = image
            }
        case .command:
            break
        }
    }

    private func applyPlayback(_ playback: TVCompanionPlayback) {
        playbackAnchor = playback
        anchorUptime = ProcessInfo.processInfo.systemUptime
        elapsed = audibleElapsed(for: playback, at: anchorUptime)
    }

    private func updateElapsedClock() {
        guard let playbackAnchor else { return }
        elapsed = audibleElapsed(
            for: playbackAnchor,
            at: ProcessInfo.processInfo.systemUptime
        )
    }

    private func updateIdleTimer() {
        let shouldPreventScreenSaver = connectionPhase.isConnected
            && playbackStatus == .playing
        guard UIApplication.shared.isIdleTimerDisabled != shouldPreventScreenSaver else { return }
        UIApplication.shared.isIdleTimerDisabled = shouldPreventScreenSaver
    }

    private func audibleElapsed(
        for playback: TVCompanionPlayback,
        at uptime: TimeInterval
    ) -> Double {
        var value = playback.elapsed
        if playback.status == .playing {
            value += max(uptime - anchorUptime, 0)
        }
        let maximum = playback.duration.isFinite ? max(playback.duration, 0) : 0
        return min(max(value, 0), maximum > 0 ? maximum : value)
    }

    private func decodeArtwork(_ data: Data) -> UIImage? {
        guard !data.isEmpty,
              data.count <= TVCompanionProtocol.maximumArtworkByteCount,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0,
              height > 0,
              width <= 12_000,
              height <= 12_000,
              width * height <= 80_000_000 else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_400,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else { return nil }
        return UIImage(cgImage: image)
    }

    private func trimQueueArtworkCache(preserving trackID: String) {
        let maximumEntryCount = 10
        guard queueArtwork.count > maximumEntryCount else { return }
        let visibleTrackIDs = Set(queue.map(\.track.id))
        if let staleID = queueArtwork.keys.first(where: {
            $0 != trackID && !visibleTrackIDs.contains($0)
        }) ?? queueArtwork.keys.first(where: { $0 != trackID }) {
            queueArtwork.removeValue(forKey: staleID)
        }
    }
}
