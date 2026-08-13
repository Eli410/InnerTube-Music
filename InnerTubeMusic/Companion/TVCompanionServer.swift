import Combine
import Foundation
import Network

@MainActor
final class TVCompanionServer {
    private struct ArtworkEntry {
        let mimeType: String
        let data: Data
    }

    private let player: PlayerStore
    private let lyricsStore: LyricsStore
    private let listenerQueue = DispatchQueue(label: "com.eli.innertubemusic.companion-listener")
    private let artworkSession: URLSession
    private var listener: NWListener?
    private var connections: [UUID: TVCompanionWireConnection] = [:]
    private var observers: Set<AnyCancellable> = []
    private var processedCommandIDs: Set<UUID> = []
    private var processedCommandOrder: [UUID] = []
    private var sequence: UInt64 = 0
    private var lyricsTrackID: String?
    private var artworkTask: Task<Void, Never>?
    private var queueArtworkTasks: [String: Task<Void, Never>] = [:]
    private var announcedQueueArtworkIDs: Set<String> = []
    private var trackChangeTask: Task<Void, Never>?
    private var stateSendTask: Task<Void, Never>?
    private var artworkCache: [String: ArtworkEntry] = [:]

    init(player: PlayerStore, lyrics: LyricsStore) {
        self.player = player
        lyricsStore = lyrics

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.urlCache = URLCache(
            memoryCapacity: 8 * 1_024 * 1_024,
            diskCapacity: 0
        )
        configuration.timeoutIntervalForRequest = 30
        artworkSession = URLSession(configuration: configuration)

        observePlayback()
        startListener()
    }

    deinit {
        artworkTask?.cancel()
        queueArtworkTasks.values.forEach { $0.cancel() }
        trackChangeTask?.cancel()
        stateSendTask?.cancel()
        artworkSession.invalidateAndCancel()
        listener?.cancel()
        connections.values.forEach { $0.cancel() }
    }

    private func startListener() {
        do {
            let listener = try NWListener(
                applicationService: TVCompanionProtocol.serviceName,
                using: .applicationService
            )
            listener.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async { [weak self] in
                    self?.accept(connection)
                }
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .failed(let error):
                    DispatchQueue.main.async {
                        AppErrorReporter.record(
                            error,
                            source: "TV Companion",
                            message: "The Apple TV companion listener stopped."
                        )
                    }
                default:
                    break
                }
            }
            listener.start(queue: listenerQueue)
            self.listener = listener
        } catch {
            AppErrorReporter.record(
                error,
                source: "TV Companion",
                message: "Unable to start the Apple TV companion listener."
            )
        }
    }

    private func observePlayback() {
        player.$currentTrack
            .sink { [weak self] track in
                guard let self else { return }
                lyricsTrackID = nil
                artworkTask?.cancel()
                trackChangeTask?.cancel()
                trackChangeTask = Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self,
                          !Task.isCancelled,
                          player.currentTrack?.id == track?.id else { return }
                    trackChangeTask = nil
                    sendState()
                    if let track {
                        if lyricsTrackID == track.id {
                            sendLyrics()
                        } else {
                            sendLyricsLoading(for: track.id)
                        }
                        ensureArtwork(for: track)
                    }
                }
            }
            .store(in: &observers)

        Publishers.CombineLatest4(
            player.$isPlaying,
            player.$isLoading,
            player.$displayedQueueTracks,
            player.$automixTrackIDs
        )
        .sink { [weak self] _, _, _, _ in
            self?.scheduleStateSend()
        }
        .store(in: &observers)

        player.$errorMessage
            .sink { [weak self] _ in self?.scheduleStateSend() }
            .store(in: &observers)

        lyricsStore.$phase
            .sink { [weak self] phase in
                guard let self, let trackID = player.currentTrack?.id else { return }
                lyricsTrackID = trackID
                sendLyrics(phase)
            }
            .store(in: &observers)

        Timer.publish(every: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.sendProgress() }
            .store(in: &observers)
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let wire = TVCompanionWireConnection(
            connection: connection,
            label: "iphone-\(id.uuidString)"
        )
        wire.onMessage = { [weak self] message in
            DispatchQueue.main.async { [weak self] in
                self?.receive(message, from: id)
            }
        }
        wire.onStateChange = { [weak self] state in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    sendFullSnapshot(to: id)
                case .failed, .cancelled:
                    connections.removeValue(forKey: id)
                default:
                    break
                }
            }
        }
        connections[id] = wire
        wire.start()
    }

    private func receive(_ message: TVCompanionMessage, from connectionID: UUID) {
        guard connections[connectionID] != nil,
              message.kind == .command,
              let command = message.command,
              processedCommandIDs.insert(command.id).inserted else { return }
        processedCommandOrder.append(command.id)
        if processedCommandOrder.count > 100 {
            let expired = processedCommandOrder.removeFirst()
            processedCommandIDs.remove(expired)
        }

        switch command.kind {
        case .requestSnapshot:
            sendFullSnapshot(to: connectionID)
        case .setPlaying:
            guard let isPlaying = command.isPlaying else { return }
            player.setPlaybackActive(isPlaying)
        case .seek:
            guard let position = command.position else { return }
            player.seek(to: position)
        case .next:
            player.next()
        case .previous:
            player.previous()
        case .playQueueTrack:
            guard let index = displayedQueueIndex(for: command.trackID) else { return }
            player.playDisplayedQueueTrack(at: index)
        case .removeQueueTrack:
            guard let index = displayedQueueIndex(for: command.trackID) else { return }
            player.removeDisplayedQueueTracks(at: IndexSet(integer: index))
        case .reorderQueueTrack:
            guard let trackID = command.trackID,
                  let targetTrackID = command.targetTrackID else { return }
            _ = player.reorderDisplayedQueueTrack(trackID, over: targetTrackID)
        case .shuffleQueue:
            player.shuffleUpcomingQueueTracks()
        }
        scheduleStateSend()
    }

    private func displayedQueueIndex(for trackID: String?) -> Int? {
        guard let trackID else { return nil }
        return player.displayedQueueTracks.firstIndex { $0.id == trackID }
    }

    private func sendFullSnapshot(to connectionID: UUID) {
        guard let connection = connections[connectionID] else { return }
        connection.send(.state(makeState(), sequence: nextSequence()))
        connection.send(.progress(makePlayback(), sequence: nextSequence()))
        if let payload = makeLyricsPayload() {
            connection.send(.lyrics(payload, sequence: nextSequence()))
        }
        if let track = player.currentTrack {
            if let artwork = artworkCache[track.id] {
                connection.send(.artwork(
                    TVCompanionArtworkPayload(
                        trackID: track.id,
                        mimeType: artwork.mimeType,
                        data: artwork.data
                    ),
                    sequence: nextSequence()
                ))
            } else {
                ensureArtwork(for: track)
            }
        }
        sendCachedAutomixArtwork(to: connection)
        ensureAutomixArtwork()
    }

    private func sendState() {
        guard !connections.isEmpty else { return }
        broadcast(.state(makeState(), sequence: nextSequence()))
        ensureAutomixArtwork()
    }

    private func scheduleStateSend() {
        guard stateSendTask == nil else { return }
        stateSendTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            stateSendTask = nil
            sendState()
        }
    }

    private func sendProgress() {
        guard !connections.isEmpty else { return }
        broadcast(.progress(makePlayback(), sequence: nextSequence()))
    }

    private func sendLyricsLoading(for trackID: String) {
        guard !connections.isEmpty else { return }
        let payload = TVCompanionLyricsPayload(
            trackID: trackID,
            status: .loading,
            lyrics: nil,
            message: nil
        )
        broadcast(.lyrics(payload, sequence: nextSequence()))
    }

    private func sendLyrics(_ phase: LyricsPhase? = nil) {
        guard !connections.isEmpty,
              let payload = makeLyricsPayload(phase: phase) else { return }
        broadcast(.lyrics(payload, sequence: nextSequence()))
    }

    private func broadcast(_ message: TVCompanionMessage) {
        connections.values.forEach { $0.send(message) }
    }

    private func makeState() -> TVCompanionState {
        let currentID = player.currentTrack?.id
        let queue = player.displayedQueueTracks.enumerated().map { index, track in
            TVCompanionQueueItem(
                track: companionTrack(track),
                isCurrent: track.id == currentID,
                isAutomix: player.automixTrackIDs.contains(track.id),
                canReorder: player.canReorderDisplayedQueueTrack(at: index)
            )
        }
        return TVCompanionState(
            track: player.currentTrack.map(companionTrack),
            playback: makePlayback(),
            queue: queue,
            canShuffleQueue: player.canShuffleUpcomingQueueTracks,
            errorMessage: player.errorMessage
        )
    }

    private func makePlayback() -> TVCompanionPlayback {
        let snapshot = player.companionPlaybackSnapshot()
        let status: TVCompanionPlaybackStatus
        if player.currentTrack == nil {
            status = .idle
        } else if player.errorMessage != nil {
            status = .failed
        } else if player.isLoading {
            status = .loading
        } else if player.isPlaying {
            status = .playing
        } else {
            status = .paused
        }
        return TVCompanionPlayback(
            trackID: player.currentTrack?.id,
            status: status,
            elapsed: snapshot.elapsed,
            duration: snapshot.duration,
            // AVPlayer's current time is the same route-synchronized clock
            // used by the iPhone lyrics UI. Applying AVAudioSession latency
            // again makes the TV lyrics late during AirPlay.
            outputLatency: 0
        )
    }

    private func companionTrack(_ track: Track) -> TVCompanionTrack {
        TVCompanionTrack(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.albumName,
            artworkURL: artworkURLs(for: track).first?.absoluteString,
            duration: track.duration
        )
    }

    private func makeLyricsPayload(phase: LyricsPhase? = nil) -> TVCompanionLyricsPayload? {
        guard let trackID = player.currentTrack?.id else { return nil }
        guard lyricsTrackID == trackID else {
            return TVCompanionLyricsPayload(
                trackID: trackID,
                status: .loading,
                lyrics: nil,
                message: nil
            )
        }

        switch phase ?? lyricsStore.phase {
        case .idle, .loading:
            return TVCompanionLyricsPayload(
                trackID: trackID,
                status: .loading,
                lyrics: nil,
                message: nil
            )
        case .available(let lyrics):
            let lines = lyrics.lines.enumerated().map { index, line in
                TVCompanionLyricLine(
                    index: index,
                    text: line.text,
                    startTime: line.startTime,
                    endTime: line.endTime,
                    words: line.words.map {
                        TVCompanionLyricWord(
                            text: $0.text,
                            startTime: $0.startTime,
                            endTime: $0.endTime
                        )
                    }
                )
            }
            return TVCompanionLyricsPayload(
                trackID: trackID,
                status: .available,
                lyrics: TVCompanionLyrics(
                    lines: lines,
                    precision: lyrics.precision.rawValue,
                    source: lyrics.source,
                    language: lyrics.language
                ),
                message: nil
            )
        case .unavailable:
            return TVCompanionLyricsPayload(
                trackID: trackID,
                status: .unavailable,
                lyrics: nil,
                message: nil
            )
        case .failed(let message):
            return TVCompanionLyricsPayload(
                trackID: trackID,
                status: .failed,
                lyrics: nil,
                message: message
            )
        }
    }

    private func ensureArtwork(for track: Track) {
        guard !connections.isEmpty else { return }
        if let artwork = artworkCache[track.id] {
            broadcast(.artwork(
                TVCompanionArtworkPayload(
                    trackID: track.id,
                    mimeType: artwork.mimeType,
                    data: artwork.data
                ),
                sequence: nextSequence()
            ))
            return
        }
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let self else { return }
            let urls = artworkURLs(for: track)
            for url in urls {
                do {
                    let (data, response) = try await artworkSession.data(from: url)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          !data.isEmpty,
                          data.count <= TVCompanionProtocol.maximumArtworkByteCount,
                          player.currentTrack?.id == track.id else { continue }
                    let entry = ArtworkEntry(
                        mimeType: http.mimeType ?? "image/jpeg",
                        data: data
                    )
                    artworkCache[track.id] = entry
                    if artworkCache.count > 8,
                       let staleID = artworkCache.keys.first(where: { $0 != track.id }) {
                        artworkCache.removeValue(forKey: staleID)
                    }
                    artworkTask = nil
                    broadcast(.artwork(
                        TVCompanionArtworkPayload(
                            trackID: track.id,
                            mimeType: entry.mimeType,
                            data: entry.data
                        ),
                        sequence: nextSequence()
                    ))
                    return
                } catch is CancellationError {
                    return
                } catch {
                    continue
                }
            }
            artworkTask = nil
        }
    }

    private func sendCachedAutomixArtwork(to connection: TVCompanionWireConnection) {
        let currentID = player.currentTrack?.id
        for track in player.displayedQueueTracks where
            track.id != currentID && player.automixTrackIDs.contains(track.id) {
            guard let entry = artworkCache[track.id] else { continue }
            announcedQueueArtworkIDs.insert(track.id)
            connection.send(.artwork(
                TVCompanionArtworkPayload(
                    trackID: track.id,
                    mimeType: entry.mimeType,
                    data: entry.data
                ),
                sequence: nextSequence()
            ))
        }
    }

    private func ensureAutomixArtwork() {
        guard !connections.isEmpty else { return }
        let currentID = player.currentTrack?.id
        let tracks = player.displayedQueueTracks.filter {
            $0.id != currentID && player.automixTrackIDs.contains($0.id)
        }
        let desiredTrackIDs = Set(tracks.map(\.id))
        announcedQueueArtworkIDs.formIntersection(desiredTrackIDs)

        let staleTaskIDs = queueArtworkTasks.keys.filter { !desiredTrackIDs.contains($0) }
        for trackID in staleTaskIDs {
            queueArtworkTasks.removeValue(forKey: trackID)?.cancel()
        }

        for track in tracks {
            if let entry = artworkCache[track.id] {
                if announcedQueueArtworkIDs.insert(track.id).inserted {
                    broadcastArtwork(entry, for: track.id)
                }
            } else if queueArtworkTasks[track.id] == nil {
                announcedQueueArtworkIDs.remove(track.id)
                fetchAutomixArtwork(for: track)
            }
        }
    }

    private func fetchAutomixArtwork(for track: Track) {
        queueArtworkTasks[track.id] = Task { [weak self] in
            guard let self else { return }
            for url in artworkURLs(for: track) {
                do {
                    let (data, response) = try await artworkSession.data(from: url)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          !data.isEmpty,
                          data.count <= TVCompanionProtocol.maximumArtworkByteCount,
                          player.displayedQueueTracks.contains(where: { $0.id == track.id }),
                          player.automixTrackIDs.contains(track.id) else { continue }
                    let entry = ArtworkEntry(
                        mimeType: http.mimeType ?? "image/jpeg",
                        data: data
                    )
                    cacheArtwork(entry, for: track.id)
                    queueArtworkTasks[track.id] = nil
                    announcedQueueArtworkIDs.insert(track.id)
                    broadcastArtwork(entry, for: track.id)
                    return
                } catch is CancellationError {
                    return
                } catch {
                    continue
                }
            }
            queueArtworkTasks[track.id] = nil
        }
    }

    private func artworkURLs(for track: Track) -> [URL] {
        let suppliedURLs = [track.largeArtwork, track.artwork].compactMap { $0 }
        let fallbackURL = URL(string: "https://i.ytimg.com/vi/\(track.id)/hqdefault.jpg")
        var seen = Set<String>()
        return (suppliedURLs + [fallbackURL].compactMap { $0 }).filter {
            seen.insert($0.absoluteString).inserted
        }
    }

    private func cacheArtwork(_ entry: ArtworkEntry, for trackID: String) {
        artworkCache[trackID] = entry
        while artworkCache.count > 8,
              let staleID = artworkCache.keys.first(where: { $0 != trackID }) {
            artworkCache.removeValue(forKey: staleID)
        }
    }

    private func broadcastArtwork(_ entry: ArtworkEntry, for trackID: String) {
        broadcast(.artwork(
            TVCompanionArtworkPayload(
                trackID: trackID,
                mimeType: entry.mimeType,
                data: entry.data
            ),
            sequence: nextSequence()
        ))
    }

    private func nextSequence() -> UInt64 {
        sequence &+= 1
        return sequence
    }
}
