import Foundation
import OSLog
import WebKit

enum YouTubeServiceError: LocalizedError {
    case bridgeUnavailable
    case invalidResponse
    case message(String)

    var errorDescription: String? {
        switch self {
        case .bridgeUnavailable: "The on-device YouTube service did not start."
        case .invalidResponse: "YouTube returned an unexpected response."
        case .message(let message): message
        }
    }
}

@MainActor
final class YouTubeService: NSObject, ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var startupError: String?

    private var webView: WKWebView!
    private var callbacks: [String: CheckedContinuation<Any, Error>] = [:]
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []

    override init() {
        super.init()
        configureBridge()
    }

    func search(_ query: String) async throws -> [Track] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let value = try await invoke("search", payload: ["query": query])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode([Track].self, from: data)
    }

    func streams(for videoID: String) async throws -> [AudioStream] {
        let value = try await invoke("streams", payload: ["videoId": videoID])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode([AudioStream].self, from: data)
    }

    private func configureBridge() {
        let controller = WKUserContentController()
        controller.add(WeakScriptHandler { [weak self] message in self?.receiveBridgeMessage(message) }, name: "bridge")
        controller.add(NetworkScriptHandler(), name: "network")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)

        guard let file = Bundle.main.url(forResource: "bridge", withExtension: "html") else {
            failStartup(YouTubeServiceError.bridgeUnavailable.localizedDescription)
            return
        }
        webView.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }

    private func invoke(_ method: String, payload: [String: Any]) async throws -> Any {
        try await waitUntilReady()
        let id = UUID().uuidString
        let methodJSON = try jsonLiteral(method)
        let payloadData = try JSONSerialization.data(withJSONObject: payload)
        guard let payloadJSON = String(data: payloadData, encoding: .utf8) else { throw YouTubeServiceError.invalidResponse }

        return try await withCheckedThrowingContinuation { continuation in
            callbacks[id] = continuation
            do {
                let idJSON = try jsonLiteral(id)
                // The response arrives through the `bridge` script message handler. Return a
                // primitive here so WebKit does not try to serialize the JavaScript Promise.
                webView.evaluateJavaScript("window.__mbInvoke(\(idJSON), \(methodJSON), \(payloadJSON)); true") { [weak self] _, error in
                    guard let error, let callback = self?.callbacks.removeValue(forKey: id) else { return }
                    callback.resume(throwing: error)
                }
            } catch {
                callbacks.removeValue(forKey: id)?.resume(throwing: error)
            }
        }
    }

    private func waitUntilReady() async throws {
        if isReady { return }
        if let startupError { throw YouTubeServiceError.message(startupError) }
        try await withCheckedThrowingContinuation { readyWaiters.append($0) }
    }

    private func jsonLiteral(_ string: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [string])
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }

    private func receiveBridgeMessage(_ body: Any) {
        guard let message = body as? [String: Any] else { return }
        if message["event"] as? String == "ready" {
            isReady = true
            readyWaiters.forEach { $0.resume() }
            readyWaiters.removeAll()
            return
        }
        guard let id = message["id"] as? String, let callback = callbacks.removeValue(forKey: id) else { return }
        if let error = message["error"] as? String {
            callback.resume(throwing: YouTubeServiceError.message(error))
        } else if let value = message["value"] {
            callback.resume(returning: value)
        } else {
            callback.resume(throwing: YouTubeServiceError.invalidResponse)
        }
    }

    private func failStartup(_ message: String) {
        startupError = message
        readyWaiters.forEach { $0.resume(throwing: YouTubeServiceError.message(message)) }
        readyWaiters.removeAll()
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
        subsystem: Bundle.main.bundleIdentifier ?? "com.mb.musicplayer",
        category: "YouTubeNetwork"
    )

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView,
              let input = message.body as? [String: Any],
              let id = input["id"] as? String,
              let urlString = input["url"] as? String,
              let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = input["method"] as? String ?? "GET"
        if let headers = input["headers"] as? [String: Any] {
            headers.forEach { field, value in
                request.setValue(String(describing: value), forHTTPHeaderField: field)
            }
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil,
           let userAgent = input["userAgent"] as? String,
           !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let body = input["body"] as? String { request.httpBody = Data(base64Encoded: body) }

        let method = request.httpMethod ?? "GET"
        let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? "<missing>"
        let bodySize = request.httpBody?.count ?? 0
        Self.logger.info("YouTube → \(method, privacy: .public) \(url.absoluteString, privacy: .public) content-type=\(contentType, privacy: .public) body=\(bodySize, privacy: .public)B")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let result: [String: Any]
            if let error {
                Self.logger.error("YouTube transport failed: \(error.localizedDescription, privacy: .public)")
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
                var headers: [String: String] = [:]
                http?.allHeaderFields.forEach { headers[String(describing: $0.key)] = String(describing: $0.value) }
                result = [
                    "status": http?.statusCode ?? 200,
                    "headers": headers,
                    "body": (data ?? Data()).base64EncodedString()
                ]
            }
            guard let resultData = try? JSONSerialization.data(withJSONObject: result),
                  let resultJSON = String(data: resultData, encoding: .utf8),
                  let idData = try? JSONSerialization.data(withJSONObject: [id]),
                  let idArray = String(data: idData, encoding: .utf8) else { return }
            let idJSON = String(idArray.dropFirst().dropLast())
            DispatchQueue.main.async {
                // Explicitly return a primitive; JavaScript `undefined` is not representable
                // by WKWebView's evaluateJavaScript completion bridge on every iOS release.
                webView.evaluateJavaScript("window.__mbNetworkResponse(\(idJSON), \(resultJSON)); true")
            }
        }.resume()
    }
}
