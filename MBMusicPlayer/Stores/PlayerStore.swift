import AVFoundation
import Combine
import MediaPlayer
import OSLog

private enum PlaybackPreparationError: LocalizedError {
    case invalidStream
    case httpStatus(client: String, status: Int)
    case emptyResponse(client: String)

    var errorDescription: String? {
        switch self {
        case .invalidStream:
            "YouTube did not return a playable HLS or MP4 audio stream."
        case .httpStatus(let client, let status):
            "YouTube \(client) streaming was rejected with HTTP status \(status)."
        case .emptyResponse(let client):
            "YouTube \(client) returned an empty media response."
        }
    }

}

private struct PlaybackSource {
    let url: URL
    let mimeType: String
    let headers: [String: String]
    let delivery: AudioStream.Delivery
    let contentLength: Int64
}

@MainActor
final class PlayerStore: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mb.musicplayer",
        category: "Playback"
    )

    @Published private(set) var currentTrack: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var errorMessage: String?

    private let youtube: YouTubeService
    private let mediaSession = URLSession.shared
    private let player = AVPlayer()
    private var queue: [Track] = []
    private var timeObserver: Any?
    private var playerObservers: Set<AnyCancellable> = []
    private var itemObservers: Set<AnyCancellable> = []
    private var notificationObservers: [NSObjectProtocol] = []
    private var preparationTask: Task<Void, Never>?
    private var activeResourceLoader: ProgressiveMediaResourceLoader?
    private var playbackRequestID = UUID()
    private var wantsPlayback = false
    private var lastNowPlayingElapsedUpdate = -Double.infinity

    init(youtube: YouTubeService) {
        self.youtube = youtube
        clearOrphanedPlaybackFiles()
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
    }

    deinit {
        preparationTask?.cancel()
        activeResourceLoader?.invalidate()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func play(_ track: Track, in tracks: [Track]? = nil) {
        preparationTask?.cancel()
        playbackRequestID = UUID()
        let requestID = playbackRequestID

        player.pause()
        player.replaceCurrentItem(with: nil)
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil
        itemObservers.removeAll()

        if let tracks { queue = tracks }
        currentTrack = track
        elapsed = 0
        duration = track.duration
        isLoading = true
        isPlaying = false
        wantsPlayback = true
        errorMessage = nil
        updateNowPlaying()

        preparationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let source = try await resolveStream(for: track.id)
                try Task.checkCancellation()

                guard playbackRequestID == requestID else { return }

                let asset: AVURLAsset
                if source.delivery == .progressive {
                    let resourceLoader = ProgressiveMediaResourceLoader(
                        sourceURL: source.url,
                        headers: source.headers,
                        contentLength: source.contentLength
                    )
                    asset = resourceLoader.makeAsset(mimeType: source.mimeType)
                    activeResourceLoader = resourceLoader
                    player.automaticallyWaitsToMinimizeStalling = false
                } else {
                    asset = AVURLAsset(
                        url: source.url,
                        options: [
                            AVURLAssetOverrideMIMETypeKey: source.mimeType,
                            "AVURLAssetHTTPHeaderFieldsKey": source.headers
                        ]
                    )
                    player.automaticallyWaitsToMinimizeStalling = true
                }
                let item = AVPlayerItem(asset: asset)
                observe(item)
                player.replaceCurrentItem(with: item)
                self.preparationTask = nil
                if wantsPlayback { player.play() }
            } catch is CancellationError {
            } catch {
                guard playbackRequestID == requestID else { return }
                preparationTask = nil
                isLoading = false
                isPlaying = false
                wantsPlayback = false
                errorMessage = error.localizedDescription
                updateNowPlaying()
            }
        }
    }

    func togglePlayback() {
        guard let currentTrack else { return }
        if wantsPlayback {
            wantsPlayback = false
            player.pause()
            isLoading = false
        } else if player.currentItem == nil {
            play(currentTrack)
        } else {
            wantsPlayback = true
            player.play()
        }
        updateNowPlaying()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    func next() { move(by: 1) }
    func previous() {
        if elapsed > 4 { seek(to: 0) } else { move(by: -1) }
    }

    private func move(by offset: Int) {
        guard let currentTrack, let index = queue.firstIndex(of: currentTrack), !queue.isEmpty else { return }
        let destination = (index + offset + queue.count) % queue.count
        play(queue[destination])
    }

    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func resolveStream(for videoID: String) async throws -> PlaybackSource {
        Self.logger.info("Resolving YouTube playback with HLS preference")
        let streams = try await youtube.streams(for: videoID)
        var lastError: Error = PlaybackPreparationError.invalidStream

        for stream in streams {
            try Task.checkCancellation()
            guard let url = URL(string: stream.url),
                  stream.delivery == .hls || stream.mimeType.lowercased().hasPrefix("audio/mp4") else {
                continue
            }
            let headers = [
                "User-Agent": stream.userAgent,
                "Origin": "https://www.youtube.com",
                "Referer": "https://www.youtube.com/",
                "Accept-Encoding": "identity"
            ]
            do {
                let contentLength = try await probe(url: url, stream: stream, headers: headers)
                let isTokenized = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .contains(where: { $0.name == "pot" }) == true
                Self.logger.info("Using YouTube \(stream.client, privacy: .public) \(stream.delivery.rawValue, privacy: .public) streaming; PO token=\(isTokenized, privacy: .public)")
                let mimeType = stream.mimeType
                    .split(separator: ";", maxSplits: 1)
                    .first
                    .map(String.init) ?? stream.mimeType
                guard stream.delivery == .hls || contentLength > 0 else {
                    throw PlaybackPreparationError.invalidStream
                }
                return PlaybackSource(
                    url: url,
                    mimeType: mimeType,
                    headers: headers,
                    delivery: stream.delivery,
                    contentLength: contentLength
                )
            } catch {
                Self.logger.error("YouTube \(stream.client, privacy: .public) media probe failed: \(error.localizedDescription, privacy: .public)")
                lastError = error
            }
        }
        throw lastError
    }

    private func probe(url: URL, stream: AudioStream, headers: [String: String]) async throws -> Int64 {
        let (data, http) = try await probeRange(url: url, headers: headers, start: 0, end: 1_023)
        Self.logger.info("YouTube \(stream.client, privacy: .public) \(stream.delivery.rawValue, privacy: .public) probe returned HTTP \(http.statusCode, privacy: .public)")
        guard (200...299).contains(http.statusCode) else {
            throw PlaybackPreparationError.httpStatus(client: stream.client, status: http.statusCode)
        }
        guard !data.isEmpty else {
            throw PlaybackPreparationError.emptyResponse(client: stream.client)
        }
        let contentLength = Self.contentLength(from: http, url: url)

        // A Google Video URL without the required GVS PO token can serve only
        // the opening media window and then switch to HTTP 403. Validate a
        // distant range before handing a progressive URL to AVPlayer.
        if stream.delivery == .progressive, contentLength > 1_048_576 {
            let end = contentLength - 1
            let start = max(1_048_576, end - 1_023)
            let (coverageData, coverageHTTP) = try await probeRange(
                url: url,
                headers: headers,
                start: start,
                end: end
            )
            Self.logger.info("YouTube \(stream.client, privacy: .public) progressive coverage probe returned HTTP \(coverageHTTP.statusCode, privacy: .public)")
            guard coverageHTTP.statusCode == 206 else {
                throw PlaybackPreparationError.httpStatus(
                    client: stream.client,
                    status: coverageHTTP.statusCode
                )
            }
            guard !coverageData.isEmpty else {
                throw PlaybackPreparationError.emptyResponse(client: stream.client)
            }
            let expectedContentRange = "bytes \(start)-\(end)/\(contentLength)"
            guard coverageHTTP.value(forHTTPHeaderField: "Content-Range") == expectedContentRange,
                  coverageData.count == Int(end - start + 1) else {
                throw PlaybackPreparationError.invalidStream
            }
        }

        return contentLength
    }

    private func probeRange(
        url: URL,
        headers: [String: String],
        start: Int64,
        end: Int64
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

        let (data, response) = try await mediaSession.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw PlaybackPreparationError.invalidStream
        }
        return (data, http)
    }

    private static func contentLength(from response: HTTPURLResponse, url: URL) -> Int64 {
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let total = contentRange.split(separator: "/", maxSplits: 1).last,
           let value = Int64(total) {
            return value
        }
        if let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init) {
            return value
        }
        return response.statusCode == 200 ? response.expectedContentLength : 0
    }

    private static var playbackDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MBPlayback", isDirectory: true)
    }

    private func clearOrphanedPlaybackFiles() {
        try? FileManager.default.removeItem(at: Self.playbackDirectory)
    }

    private func observePlayer() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                Task { @MainActor in self?.handleTimeControlStatus(status) }
            }
            .store(in: &playerObservers)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                self.elapsed = time.seconds.isFinite ? time.seconds : 0
                let itemDuration = self.player.currentItem?.duration.seconds ?? 0
                self.duration = itemDuration.isFinite ? itemDuration : (self.currentTrack?.duration ?? 0)
                if abs(self.elapsed - self.lastNowPlayingElapsedUpdate) >= 0.5 {
                    self.lastNowPlayingElapsedUpdate = self.elapsed
                    self.updateNowPlaying()
                }
            }
        }
        let endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? AVPlayerItem === self?.player.currentItem else { return }
            Task { @MainActor in self?.next() }
        }
        let stalledObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? AVPlayerItem === self?.player.currentItem else { return }
            Task { @MainActor in self?.isLoading = self?.wantsPlayback == true }
        }
        let failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? AVPlayerItem === self?.player.currentItem else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in self?.handlePlaybackFailure(error: error) }
        }
        notificationObservers = [endObserver, stalledObserver, failedObserver]
    }

    private func observe(_ item: AVPlayerItem) {
        itemObservers.removeAll()
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                Task { @MainActor in
                    guard let self, item === self.player.currentItem else { return }
                    switch status {
                    case .unknown:
                        self.isLoading = self.wantsPlayback
                    case .readyToPlay:
                        if self.wantsPlayback { self.player.play() }
                    case .failed:
                        self.handlePlaybackFailure(error: item?.error)
                    @unknown default:
                        self.handlePlaybackFailure(fallback: "The audio player entered an unknown state.")
                    }
                }
            }
            .store(in: &itemObservers)
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing:
            isPlaying = true
            isLoading = false
        case .waitingToPlayAtSpecifiedRate:
            isPlaying = false
            isLoading = wantsPlayback
        case .paused:
            isPlaying = false
            if player.currentItem?.status != .unknown { isLoading = false }
        @unknown default:
            isPlaying = false
        }
        updateNowPlaying()
    }

    private func handlePlaybackFailure(error: Error? = nil, fallback: String = "Unable to play this audio stream.") {
        wantsPlayback = false
        isPlaying = false
        isLoading = false
        player.pause()
        activeResourceLoader?.invalidate()
        activeResourceLoader = nil

        if let error {
            let nsError = error as NSError
            Self.logger.error("AVPlayer failed: domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .public)")
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
                Self.logger.error("AVPlayer underlying error: domain=\(underlying.domain, privacy: .public) code=\(underlying.code, privacy: .public) description=\(underlying.localizedDescription, privacy: .public)")
            }
            if let event = player.currentItem?.errorLog()?.events.last {
                let detail = event.errorComment?.isEmpty == false ? event.errorComment! : fallback
                Self.logger.error("AVPlayer error log: domain=\(event.errorDomain, privacy: .public) code=\(event.errorStatusCode, privacy: .public) detail=\(detail, privacy: .public)")
            }
            errorMessage = error.localizedDescription
        } else if let event = player.currentItem?.errorLog()?.events.last {
            let detail = event.errorComment?.isEmpty == false ? event.errorComment! : fallback
            Self.logger.error("AVPlayer error log: domain=\(event.errorDomain, privacy: .public) code=\(event.errorStatusCode, privacy: .public) detail=\(detail, privacy: .public)")
            errorMessage = "\(detail) (\(event.errorDomain), \(event.errorStatusCode))"
        } else {
            Self.logger.error("AVPlayer failed without an NSError or error-log event")
            errorMessage = fallback
        }
        updateNowPlaying()
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.player.currentItem == nil, let currentTrack = self.currentTrack {
                self.play(currentTrack)
            } else {
                self.wantsPlayback = true
                self.player.play()
            }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            self?.wantsPlayback = false
            self?.player.pause()
            self?.isLoading = false
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        commands.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1 : 0
        ]
    }
}
