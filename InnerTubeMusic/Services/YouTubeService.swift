import Foundation
import OSLog
import WebKit

enum YouTubeServiceError: LocalizedError {
    case bridgeUnavailable
    case invalidResponse
    case searchCursorExpired
    case videoUnavailable(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .bridgeUnavailable: "The on-device YouTube service did not start."
        case .invalidResponse: "YouTube returned an unexpected response."
        case .searchCursorExpired: "These search results have expired. Refresh this category to load more."
        case .videoUnavailable(let message): message
        case .message(let message): message
        }
    }
}

struct AutomixSessionPage: Decodable {
    let sessionID: String
    let candidates: [AutomixCandidate]
    let hasContinuation: Bool
    let didRestart: Bool
}

@MainActor
final class YouTubeService: NSObject, ObservableObject, WKNavigationDelegate, CatalogSearchLoading {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "YouTubeBridge"
    )

    private struct PendingCallback {
        let continuation: CheckedContinuation<Any, Error>
        var timeoutTask: Task<Void, Never>?
    }

    private struct BridgeRestartedError: LocalizedError {
        var errorDescription: String? {
            "The on-device YouTube service restarted. Please try again."
        }
    }

    @Published private(set) var isReady = false
    @Published private(set) var isPlaybackPrepared = false
    @Published private(set) var startupError: String?

    private var webView: WKWebView?
    private var callbacks: [String: PendingCallback] = [:]
    private var readyWaiters: [String: CheckedContinuation<Void, Error>] = [:]
    private var startupTimeoutTask: Task<Void, Never>?
    private var playbackPreparationTask: Task<Void, Never>?
    private var didStartPlaybackPreparation = false
    private var networkScriptHandler: NetworkScriptHandler?
    private var bridgeGeneration = 0

    override init() {
        super.init()
        configureBridge()
    }

    deinit {
        startupTimeoutTask?.cancel()
        playbackPreparationTask?.cancel()
        callbacks.values.forEach {
            $0.timeoutTask?.cancel()
            $0.continuation.resume(throwing: CancellationError())
        }
        readyWaiters.values.forEach { $0.resume(throwing: CancellationError()) }
    }

    func search(_ query: String) async throws -> MusicSearchResults {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        let value = try await invoke("search", payload: ["query": query])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(MusicSearchResults.self, from: data)
    }

    func searchSuggestions(_ query: String) async throws -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return [] }
        let value = try await invoke("searchSuggestions", payload: ["query": term])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode([String].self, from: data)
    }

    func searchCatalog(
        query: String,
        category: CatalogSearchCategory,
        cursor: String? = nil
    ) async throws -> CatalogSearchPage {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return CatalogSearchPage(category: category) }
        var payload: [String: Any] = ["query": term, "category": category.rawValue]
        if let cursor { payload["cursor"] = cursor }
        do {
            let value = try await invoke("searchCatalog", payload: payload)
            let data = try JSONSerialization.data(withJSONObject: value)
            return try JSONDecoder().decode(CatalogSearchPage.self, from: data)
        } catch is BridgeRestartedError where cursor != nil {
            // Continuations belong to their bridge session and cannot survive a restart.
            throw YouTubeServiceError.searchCursorExpired
        }
    }

    func artistDetails(for artistID: String, fallbackSubtitle: String = "") async throws -> ArtistDetail {
        let value = try await invoke("artistDetails", payload: [
            "artistId": artistID,
            "fallbackSubtitle": fallbackSubtitle
        ])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(ArtistDetail.self, from: data)
    }

    func albumDetails(for release: ArtistRelease) async throws -> AlbumDetail {
        var fallback: [String: Any] = [
            "title": release.title,
            "artworkURL": release.artworkURL,
            "subtitle": release.subtitle
        ]
        if let year = release.year { fallback["year"] = year }

        let value = try await invoke("albumDetails", payload: [
            "albumId": release.id,
            "fallback": fallback
        ])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(AlbumDetail.self, from: data)
    }

    func playlistDetails(for playlist: PlaylistSummary) async throws -> PlaylistDetail {
        let value = try await invoke("playlistDetails", payload: [
            "playlistId": playlist.id,
            "fallback": [
                "title": playlist.title,
                "artworkURL": playlist.artworkURL,
                "subtitle": playlist.subtitle
            ]
        ])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(PlaylistDetail.self, from: data)
    }

    func artistPreview(
        for artistID: String,
        fallbackName: String = "",
        fallbackArtworkURL: String = ""
    ) async throws -> ArtistSummary {
        let value = try await invoke("artistPreview", payload: [
            "artistId": artistID,
            "fallbackName": fallbackName,
            "fallbackArtworkURL": fallbackArtworkURL
        ])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(ArtistSummary.self, from: data)
    }

    func trackArtists(for track: Track, fallbackNames: [String]) async throws -> [ArtistSummary] {
        var credits = track.artistCredits ?? []
        if credits.isEmpty {
            let legacyIDs = track.artistIDs ?? []
            if legacyIDs.count == fallbackNames.count {
                credits = zip(fallbackNames, legacyIDs).map { name, id in
                    TrackArtistCredit(id: id, name: name, artworkURL: nil)
                }
            }
        }
        let fallbackCredits: [[String: Any]] = credits.map { credit in
            var value: [String: Any] = ["name": credit.name]
            if let id = credit.id { value["id"] = id }
            if let artworkURL = credit.artworkURL { value["artworkURL"] = artworkURL }
            return value
        }
        var payload: [String: Any] = [
            "videoId": track.id,
            "title": track.title,
            "fallbackNames": fallbackNames,
            "fallbackCredits": fallbackCredits
        ]
        if let albumID = track.albumID { payload["albumId"] = albumID }

        let value = try await invoke("trackArtists", payload: payload)
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode([ArtistSummary].self, from: data)
    }

    func recommendations(for videoID: String) async throws -> [Track] {
        let value = try await invoke("recommendations", payload: ["videoId": videoID])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode([Track].self, from: data)
    }

    func recommendationBatches(for videoIDs: [String]) async throws -> [AutomixRecommendationBatch] {
        var seenIDs = Set<String>()
        let uniqueIDs = videoIDs.filter { seenIDs.insert($0).inserted }
        guard !uniqueIDs.isEmpty else { return [] }
        let value = try await invoke(
            "playlistRecommendations",
            payload: ["videoIds": uniqueIDs]
        )
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode([AutomixRecommendationBatch].self, from: data)
    }

    func startAutomixSession(
        seedIDs: [String],
        excludingIDs: Set<String> = [],
        limit: Int = 20
    ) async throws -> AutomixSessionPage {
        var seenIDs = Set<String>()
        let uniqueSeedIDs = seedIDs.filter {
            !$0.isEmpty && seenIDs.insert($0).inserted
        }
        guard !uniqueSeedIDs.isEmpty else {
            throw YouTubeServiceError.message("Automix needs at least one seed song.")
        }
        let value = try await invoke(
            "startAutomixSession",
            payload: [
                "seedIDs": uniqueSeedIDs,
                "excludingIDs": excludingIDs.sorted(),
                "limit": max(limit, 1)
            ]
        )
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(AutomixSessionPage.self, from: data)
    }

    func continueAutomixSession(
        sessionID: String,
        excludingIDs: Set<String> = [],
        limit: Int = 20
    ) async throws -> AutomixSessionPage {
        guard !sessionID.isEmpty else {
            throw YouTubeServiceError.message("Automix session is unavailable.")
        }
        let value = try await invoke(
            "continueAutomixSession",
            payload: [
                "sessionID": sessionID,
                "excludingIDs": excludingIDs.sorted(),
                "limit": max(limit, 1)
            ]
        )
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(AutomixSessionPage.self, from: data)
    }

    func endAutomixSession(sessionID: String) async throws {
        guard !sessionID.isEmpty else { return }
        _ = try await invoke(
            "endAutomixSession",
            payload: ["sessionID": sessionID]
        )
    }

    func streams(for videoID: String, forceRefresh: Bool = false) async throws -> StreamResolution {
        try await streams(payload: [
            "videoId": videoID,
            "forceRefresh": forceRefresh
        ])
    }

    func streams(
        for track: Track,
        forceRefresh: Bool = false,
        excludingPlaybackVideoIDs: Set<String> = []
    ) async throws -> StreamResolution {
        var fallback: [String: Any] = [
            "id": track.id,
            "title": track.title,
            "artist": track.artist,
            "duration": track.duration
        ]
        if let artistIDs = track.artistIDs, !artistIDs.isEmpty {
            fallback["artistIDs"] = artistIDs
        }
        if let artistCredits = track.artistCredits, !artistCredits.isEmpty {
            fallback["artistCredits"] = artistCredits.map { credit in
                var value: [String: Any] = ["name": credit.name]
                if let id = credit.id { value["id"] = id }
                return value
            }
        }
        if let albumID = track.albumID { fallback["albumID"] = albumID }
        if let albumName = track.albumName { fallback["albumName"] = albumName }
        if !excludingPlaybackVideoIDs.isEmpty {
            fallback["excludedVideoIDs"] = excludingPlaybackVideoIDs.sorted()
        }

        return try await streams(payload: [
            "videoId": track.id,
            "forceRefresh": forceRefresh,
            "fallback": fallback
        ])
    }

    func confirmPlaybackAlias(
        originalVideoID: String,
        resolvedVideoID: String
    ) async throws {
        guard !originalVideoID.isEmpty,
              !resolvedVideoID.isEmpty,
              originalVideoID != resolvedVideoID else { return }
        _ = try await invoke(
            "confirmPlaybackAlias",
            payload: [
                "videoId": originalVideoID,
                "resolvedVideoId": resolvedVideoID
            ]
        )
    }

    private func streams(payload: [String: Any]) async throws -> StreamResolution {
        let value = try await invoke("streams", payload: payload)
        let data = try JSONSerialization.data(withJSONObject: value)
        if let resolution = try? JSONDecoder().decode(StreamResolution.self, from: data) {
            return resolution
        }
        // Accept the previous array-only bridge response while developers move
        // between an older installed build and the newly bundled bridge.
        let streams = try JSONDecoder().decode([AudioStream].self, from: data)
        return StreamResolution(streams: streams, diagnostics: nil, resolvedVideoID: nil)
    }

    func prepareForPlayback() async {
        startPlaybackPreparationIfNeeded()
        await playbackPreparationTask?.value
    }

    private func configureBridge() {
        bridgeGeneration += 1
        let generation = bridgeGeneration
        let controller = WKUserContentController()
        controller.add(WeakScriptHandler { [weak self] message in
            self?.receiveBridgeMessage(message, generation: generation)
        }, name: "bridge")
        let networkScriptHandler = NetworkScriptHandler { [weak self] error in
            Task { @MainActor [weak self] in
                self?.recoverBridge(
                    after: error.localizedDescription,
                    generation: generation
                )
            }
        }
        self.networkScriptHandler = networkScriptHandler
        controller.add(networkScriptHandler, name: "network")

        guard let scriptURL = Bundle.main.url(
            forResource: "youtube-bridge",
            withExtension: "js"
        ) else {
            failStartup(YouTubeServiceError.bridgeUnavailable.localizedDescription)
            return
        }
        let scriptSource: String
        do {
            scriptSource = try String(contentsOf: scriptURL, encoding: .utf8)
        } catch {
            AppErrorReporter.record(
                error,
                source: "YouTube Bridge",
                message: "Unable to read the bundled YouTube bridge."
            )
            failStartup(YouTubeServiceError.bridgeUnavailable.localizedDescription)
            return
        }
        controller.addUserScript(WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView

        guard let documentURL = URL(string: "https://www.youtube.com/") else {
            failStartup(YouTubeServiceError.bridgeUnavailable.localizedDescription)
            return
        }
        var request = URLRequest(url: documentURL)
        request.setValue(documentURL.absoluteString, forHTTPHeaderField: "Referer")
        webView.loadSimulatedRequest(
            request,
            responseHTML: "<!doctype html><html><head><meta charset=\"utf-8\"></head><body></body></html>"
        )
        startupTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                return
            }
            guard let self, !isReady else { return }
            failStartup("The on-device YouTube service did not become ready in time.")
        }
    }

    private func invoke(_ method: String, payload: [String: Any]) async throws -> Any {
        var didRetryAfterBridgeRestart = false
        while true {
            do {
                return try await invokeOnce(method, payload: payload)
            } catch is BridgeRestartedError where !didRetryAfterBridgeRestart {
                didRetryAfterBridgeRestart = true
                try Task.checkCancellation()
                Self.logger.info(
                    "Retrying \(method, privacy: .public) after rebuilding the YouTube bridge"
                )
            }
        }
    }

    private func invokeOnce(_ method: String, payload: [String: Any]) async throws -> Any {
        try await waitUntilReady()
        guard let webView else { throw YouTubeServiceError.bridgeUnavailable }
        let id = UUID().uuidString
        let generation = bridgeGeneration
        let timeoutNanoseconds: UInt64 = method == "searchSuggestions"
            ? 15_000_000_000
            : 180_000_000_000

        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                callbacks[id] = PendingCallback(continuation: continuation)
                let timeoutTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: timeoutNanoseconds)
                    } catch {
                        return
                    }
                    self?.cancelInvocation(
                        id,
                        throwing: YouTubeServiceError.message("YouTube did not respond in time.")
                    )
                }
                callbacks[id]?.timeoutTask = timeoutTask

                let isCancelled = withUnsafeCurrentTask { $0?.isCancelled ?? false }
                guard !isCancelled else {
                    finishCallback(id, with: .failure(CancellationError()))
                    return
                }

                // The response arrives through the `bridge` script message handler. Passing
                // arguments separately avoids reparsing large JSON strings, and returning null
                // guarantees WebKit never has to convert the JavaScript Promise itself.
                webView.callAsyncJavaScript(
                    "window.__innerTubeMusicInvoke(id, method, payload); return null;",
                    arguments: ["id": id, "method": method, "payload": payload],
                    in: nil,
                    in: .page
                ) { [weak self] result in
                    guard case .failure(let error) = result else { return }
                    self?.recoverBridge(
                        after: error.localizedDescription,
                        generation: generation
                    )
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.cancelInvocation(id, throwing: CancellationError())
            }
        })
    }

    private func waitUntilReady() async throws {
        if isReady { return }
        if let startupError { throw YouTubeServiceError.message(startupError) }
        try Task.checkCancellation()
        let id = UUID().uuidString
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                if isReady {
                    continuation.resume()
                } else if let startupError {
                    continuation.resume(throwing: YouTubeServiceError.message(startupError))
                } else {
                    readyWaiters[id] = continuation
                    let isCancelled = withUnsafeCurrentTask { $0?.isCancelled ?? false }
                    if isCancelled { finishReadyWaiter(id, with: .failure(CancellationError())) }
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishReadyWaiter(id, with: .failure(CancellationError()))
            }
        })
    }

    private func receiveBridgeMessage(_ body: Any, generation: Int) {
        guard generation == bridgeGeneration else { return }
        guard let message = body as? [String: Any] else { return }
        if message["event"] as? String == "ready" {
            let origin = message["origin"] as? String ?? "<unreported>"
            let referrerOrigin = message["referrerOrigin"] as? String ?? "<none>"
            let secureContext = message["secureContext"] as? Bool ?? false
            Self.logger.info(
                "YouTube bridge ready origin=\(origin, privacy: .public) referrer-origin=\(referrerOrigin, privacy: .public) secure=\(secureContext, privacy: .public)"
            )
            startupTimeoutTask?.cancel()
            startupTimeoutTask = nil
            isReady = true
            readyWaiters.values.forEach { $0.resume() }
            readyWaiters.removeAll()
            startPlaybackPreparationIfNeeded()
            return
        }
        guard let id = message["id"] as? String, callbacks[id] != nil else { return }
        if let error = message["error"] as? String {
            AppErrorReporter.record(message: error, source: "YouTube Bridge")
            let serviceError: YouTubeServiceError
            switch message["errorCode"] as? String {
            case "video_unavailable": serviceError = .videoUnavailable(error)
            case "search_cursor_expired": serviceError = .searchCursorExpired
            default: serviceError = .message(error)
            }
            finishCallback(id, with: .failure(serviceError))
        } else if let value = message["value"] {
            finishCallback(id, with: .success(value))
        } else {
            AppErrorReporter.record(
                message: "The YouTube bridge returned an invalid response.",
                source: "YouTube Bridge"
            )
            finishCallback(id, with: .failure(YouTubeServiceError.invalidResponse))
        }
    }

    private func failStartup(_ message: String) {
        startupTimeoutTask?.cancel()
        startupTimeoutTask = nil
        startupError = message
        AppErrorReporter.record(message: message, source: "YouTube Bridge Startup")
        readyWaiters.values.forEach { $0.resume(throwing: YouTubeServiceError.message(message)) }
        readyWaiters.removeAll()
    }

    private func startPlaybackPreparationIfNeeded() {
        guard !isPlaybackPrepared,
              !didStartPlaybackPreparation,
              playbackPreparationTask == nil else { return }
        didStartPlaybackPreparation = true
        playbackPreparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { playbackPreparationTask = nil }

            for attempt in 0..<2 {
                do {
                    _ = try await invoke("preparePlayback", payload: [:])
                    try Task.checkCancellation()
                    isPlaybackPrepared = true
                    Self.logger.info("YouTube playback session is prepared")
                    return
                } catch is CancellationError {
                    return
                } catch {
                    if attempt == 0 {
                        Self.logger.error("YouTube playback preparation failed; retrying once: \(error.localizedDescription, privacy: .public)")
                        AppErrorReporter.record(
                            error,
                            source: "YouTube Playback Session",
                            message: "Playback preparation failed; retrying."
                        )
                        do {
                            try await Task.sleep(nanoseconds: 750_000_000)
                        } catch {
                            return
                        }
                    } else {
                        // Preparation is opportunistic. streams() still performs
                        // the same initialization when the user selects a track.
                        Self.logger.error("YouTube playback preparation did not complete: \(error.localizedDescription, privacy: .public)")
                        AppErrorReporter.record(
                            error,
                            source: "YouTube Playback Session",
                            message: "Playback preparation did not complete."
                        )
                    }
                }
            }
            // A transient startup failure must not permanently disable warm
            // playback preparation for the rest of the process. The next
            // explicit playback or queue-prefetch request may try again.
            didStartPlaybackPreparation = false
        }
    }

    private func finishReadyWaiter(_ id: String, with result: Result<Void, Error>) {
        guard let continuation = readyWaiters.removeValue(forKey: id) else { return }
        switch result {
        case .success:
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func finishCallback(_ id: String, with result: Result<Any, Error>) {
        guard let callback = callbacks.removeValue(forKey: id) else { return }
        callback.timeoutTask?.cancel()
        switch result {
        case .success(let value):
            callback.continuation.resume(returning: value)
        case .failure(let error):
            callback.continuation.resume(throwing: error)
        }
    }

    private func cancelInvocation(_ id: String, throwing error: Error) {
        guard callbacks[id] != nil else { return }
        webView?.callAsyncJavaScript(
            "window.__innerTubeMusicCancel?.(id); return null;",
            arguments: ["id": id],
            in: nil,
            in: .page
        )
        finishCallback(id, with: .failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        recoverBridge(
            after: "The Web Content process terminated.",
            generation: bridgeGeneration
        )
    }

    private func recoverBridge(after reason: String, generation: Int) {
        guard generation == bridgeGeneration else { return }
        Self.logger.error(
            "Rebuilding the YouTube bridge after a WebKit failure: \(reason, privacy: .public)"
        )
        AppErrorReporter.record(
            message: "Rebuilding the YouTube bridge after a WebKit failure.",
            source: "YouTube Bridge",
            details: reason
        )

        startupTimeoutTask?.cancel()
        startupTimeoutTask = nil
        playbackPreparationTask?.cancel()
        playbackPreparationTask = nil
        didStartPlaybackPreparation = false
        isPlaybackPrepared = false
        isReady = false
        startupError = nil

        let pendingCallbacks = callbacks
        callbacks.removeAll()
        pendingCallbacks.values.forEach {
            $0.timeoutTask?.cancel()
            $0.continuation.resume(throwing: BridgeRestartedError())
        }

        networkScriptHandler?.invalidate()
        networkScriptHandler = nil

        if let oldWebView = self.webView {
            oldWebView.navigationDelegate = nil
            oldWebView.stopLoading()
            let controller = oldWebView.configuration.userContentController
            controller.removeScriptMessageHandler(forName: "bridge")
            controller.removeScriptMessageHandler(forName: "network")
        }
        self.webView = nil
        configureBridge()
    }
}

private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    private let action: @MainActor (Any) -> Void
    init(action: @escaping @MainActor (Any) -> Void) { self.action = action }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor in action(message.body) }
    }
}

private final class NetworkScriptHandler: NSObject, WKScriptMessageHandler {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "YouTubeNetwork"
    )

    private let session: URLSession
    private let evaluationFailureHandler: (Error) -> Void
    private let taskLock = NSLock()
    private var tasks: [String: URLSessionDataTask] = [:]
    private var isInvalidated = false

    init(evaluationFailureHandler: @escaping (Error) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration)
        self.evaluationFailureHandler = evaluationFailureHandler
        super.init()
    }

    deinit {
        invalidate()
    }

    func invalidate() {
        taskLock.lock()
        guard !isInvalidated else {
            taskLock.unlock()
            return
        }
        isInvalidated = true
        let activeTasks = Array(tasks.values)
        tasks.removeAll()
        taskLock.unlock()

        activeTasks.forEach { $0.cancel() }
        session.invalidateAndCancel()
    }

    /// Retaining tasks by bridge request ID makes native cancellation possible once the
    /// JavaScript bridge starts forwarding cancellation messages.
    func cancelRequest(id: String) {
        taskLock.lock()
        let task = tasks[id]
        taskLock.unlock()
        task?.cancel()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView,
              let input = message.body as? [String: Any],
              let id = input["id"] as? String else {
            AppErrorReporter.record(
                message: "The YouTube bridge sent a malformed network request.",
                source: "YouTube Transport"
            )
            return
        }
        guard let urlString = input["url"] as? String,
              let url = URL(string: urlString) else {
            AppErrorReporter.record(
                message: "The JavaScript bridge supplied an invalid network URL.",
                source: "YouTube Transport"
            )
            Self.send(
                ["error": "The JavaScript bridge supplied an invalid network URL."],
                id: id,
                to: webView,
                evaluationFailureHandler: evaluationFailureHandler
            )
            return
        }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        request.httpShouldHandleCookies = false
        request.httpMethod = input["method"] as? String ?? "GET"
        if let headers = input["headers"] as? [String: Any] {
            headers.forEach { field, value in
                request.setValue(String(describing: value), forHTTPHeaderField: field)
            }
        }
        if let userAgent = input["userAgent"] as? String,
           !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let body = input["body"] as? String {
            guard let data = Data(base64Encoded: body) else {
                AppErrorReporter.record(
                    message: "The JavaScript bridge supplied an invalid request body.",
                    source: "YouTube Transport"
                )
                Self.send(
                    ["error": "The JavaScript bridge supplied an invalid request body."],
                    id: id,
                    to: webView,
                    evaluationFailureHandler: evaluationFailureHandler
                )
                return
            }
            request.httpBody = data
        }

        let method = request.httpMethod ?? "GET"
        let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? "<missing>"
        let bodySize = request.httpBody?.count ?? 0
        Self.logger.info("YouTube → \(method, privacy: .public) \(url.absoluteString, privacy: .public) content-type=\(contentType, privacy: .public) body=\(bodySize, privacy: .public)B")

        let task = session.dataTask(with: request) { [weak self, weak webView] data, response, error in
            guard let self, completeRequest(id: id), let webView else { return }
            let result: [String: Any]
            if let error {
                Self.logger.error("YouTube transport failed: \(error.localizedDescription, privacy: .public)")
                AppErrorReporter.record(
                    error,
                    source: "YouTube Transport",
                    message: "A YouTube network request failed."
                )
                result = ["error": error.localizedDescription]
            } else {
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                Self.logger.info("YouTube ← \(status, privacy: .public) \(url.absoluteString, privacy: .public) response=\((data ?? Data()).count, privacy: .public)B")
                if !(200...299).contains(status),
                   let data,
                   let responseText = String(data: data.prefix(4_096), encoding: .utf8) {
                    Self.logger.error("YouTube error body: \(responseText, privacy: .public)")
                }
                if !(200...299).contains(status) {
                    AppErrorReporter.record(
                        message: "A YouTube network request returned HTTP \(status).",
                        source: "YouTube Transport",
                        details: "Response body omitted from the persistent log."
                    )
                }
                var headers: [String: String] = [:]
                http?.allHeaderFields.forEach { headers[String(describing: $0.key)] = String(describing: $0.value) }
                result = [
                    "status": http?.statusCode ?? 200,
                    "headers": headers,
                    "body": (data ?? Data()).base64EncodedString()
                ]
            }
            Self.send(
                result,
                id: id,
                to: webView,
                evaluationFailureHandler: evaluationFailureHandler
            )
        }

        taskLock.lock()
        let shouldStart = !isInvalidated && tasks[id] == nil
        if shouldStart { tasks[id] = task }
        taskLock.unlock()

        guard shouldStart else {
            task.cancel()
            let message = isInvalidated ?
                "The YouTube network transport is unavailable." :
                "The JavaScript bridge reused an active network request ID."
            AppErrorReporter.record(message: message, source: "YouTube Transport")
            Self.send(
                ["error": message],
                id: id,
                to: webView,
                evaluationFailureHandler: evaluationFailureHandler
            )
            return
        }
        task.resume()
    }

    private func completeRequest(id: String) -> Bool {
        taskLock.lock()
        let existed = tasks.removeValue(forKey: id) != nil
        taskLock.unlock()
        return existed
    }

    private static func send(
        _ result: [String: Any],
        id: String,
        to webView: WKWebView,
        evaluationFailureHandler: @escaping (Error) -> Void
    ) {
        DispatchQueue.main.async { [weak webView] in
            guard let webView else { return }
            webView.callAsyncJavaScript(
                "window.__innerTubeMusicNetworkResponse(id, result); return null;",
                arguments: ["id": id, "result": result],
                in: nil,
                in: .page
            ) { deliveryResult in
                if case .failure(let error) = deliveryResult {
                    logger.error("Unable to deliver a YouTube network bridge response: \(error.localizedDescription, privacy: .public)")
                    AppErrorReporter.record(
                        error,
                        source: "YouTube Bridge",
                        message: "Unable to deliver a network response to the YouTube bridge."
                    )
                    evaluationFailureHandler(error)
                }
            }
        }
    }
}
