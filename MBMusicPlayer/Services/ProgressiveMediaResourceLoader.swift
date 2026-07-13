import AVFoundation
import Foundation
import OSLog

private enum ProgressiveMediaLoaderError: LocalizedError {
    case invalidRequest
    case invalidResponse
    case httpStatus(Int)
    case invalidContentRange
    case emptyResponse
    case unsupportedContentType

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            "AVPlayer requested an invalid media byte range."
        case .invalidResponse:
            "The media server returned an invalid response."
        case .httpStatus(let status):
            "The media byte-range request failed with HTTP status \(status)."
        case .invalidContentRange:
            "The media server returned an unexpected byte range."
        case .emptyResponse:
            "The media server returned no data for the requested byte range."
        case .unsupportedContentType:
            "AVPlayer did not accept the MP4 audio content type."
        }
    }
}

/// Feeds a progressive MP4 asset to AVPlayer through app-owned URLSession
/// requests. Google Video accepts these small, header-matched byte ranges even
/// when the media process's direct open-ended request is rejected with 403.
final class ProgressiveMediaResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mb.musicplayer",
        category: "MediaResourceLoader"
    )
    private static let chunkSize: Int64 = 512 * 1_024

    private let sourceURL: URL
    private let headers: [String: String]
    private let contentLength: Int64
    private let contentType = AVFileType.m4a.rawValue
    private let delegateQueue = DispatchQueue(label: "com.mb.musicplayer.media-resource-loader")
    private let session: URLSession
    private let taskLock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var invalidated = false

    init(sourceURL: URL, headers: [String: String], contentLength: Int64) {
        self.sourceURL = sourceURL
        self.headers = headers
        self.contentLength = contentLength

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        self.session = URLSession(configuration: configuration)
        super.init()
    }

    func makeAsset(mimeType: String) -> AVURLAsset {
        let assetURL = URL(string: "mbstream://asset/\(UUID().uuidString).m4a")!
        let asset = AVURLAsset(
            url: assetURL,
            options: [AVURLAssetOverrideMIMETypeKey: mimeType]
        )
        asset.resourceLoader.setDelegate(self, queue: delegateQueue)
        return asset
    }

    func invalidate() {
        let activeTasks: [Task<Void, Never>] = taskLock.withLock {
            invalidated = true
            let activeTasks = Array(tasks.values)
            tasks.removeAll()
            return activeTasks
        }
        activeTasks.forEach { $0.cancel() }
        session.invalidateAndCancel()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let identifier = ObjectIdentifier(loadingRequest)
        return taskLock.withLock {
            guard !invalidated else { return false }
            let task = Task { [weak self, loadingRequest] in
                guard let self else {
                    if !loadingRequest.isCancelled && !loadingRequest.isFinished {
                        loadingRequest.finishLoading(with: URLError(.cancelled))
                    }
                    return
                }
                defer {
                    _ = self.taskLock.withLock { self.tasks.removeValue(forKey: identifier) }
                }
                do {
                    try await self.fulfill(loadingRequest)
                } catch is CancellationError {
                    if !loadingRequest.isCancelled && !loadingRequest.isFinished {
                        loadingRequest.finishLoading(with: URLError(.cancelled))
                    }
                } catch {
                    Self.logger.error("Progressive media loading failed: \(error.localizedDescription, privacy: .public)")
                    if !loadingRequest.isCancelled && !loadingRequest.isFinished {
                        loadingRequest.finishLoading(with: error)
                    }
                }
            }
            tasks[identifier] = task
            return true
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let task = taskLock.withLock {
            tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))
        }
        task?.cancel()
    }

    private func fulfill(_ loadingRequest: AVAssetResourceLoadingRequest) async throws {
        try Task.checkCancellation()
        guard !loadingRequest.isCancelled else { throw CancellationError() }

        if let information = loadingRequest.contentInformationRequest {
            if let allowedTypes = information.allowedContentTypes, !allowedTypes.isEmpty,
               !allowedTypes.contains(contentType) {
                Self.logger.error("AVPlayer rejected content type \(self.contentType, privacy: .public); allowed=\(allowedTypes.joined(separator: ","), privacy: .public)")
                throw ProgressiveMediaLoaderError.unsupportedContentType
            }
            information.contentType = contentType
            information.contentLength = contentLength
            information.isByteRangeAccessSupported = true
            information.isEntireLengthAvailableOnDemand = false
        }

        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return
        }

        let start = max(dataRequest.currentOffset, dataRequest.requestedOffset)
        guard start >= 0, start <= contentLength else {
            throw ProgressiveMediaLoaderError.invalidRequest
        }
        if start == contentLength {
            loadingRequest.finishLoading()
            return
        }

        let requestedEnd: Int64
        if dataRequest.requestsAllDataToEndOfResource {
            requestedEnd = contentLength
        } else {
            let (end, overflow) = dataRequest.requestedOffset
                .addingReportingOverflow(Int64(dataRequest.requestedLength))
            requestedEnd = min(overflow ? contentLength : end, contentLength)
        }

        var offset = start
        Self.logger.info("AVPlayer requested bytes \(start, privacy: .public)-\(requestedEnd - 1, privacy: .public)")
        while offset < requestedEnd {
            try Task.checkCancellation()
            guard !loadingRequest.isCancelled else { throw CancellationError() }

            let end = min(offset + Self.chunkSize, requestedEnd) - 1
            let data = try await fetchRange(start: offset, end: end)
            let remaining = Int(requestedEnd - offset)
            let responseData = data.count > remaining ? data.prefix(remaining) : data[...]
            guard !responseData.isEmpty else {
                throw ProgressiveMediaLoaderError.emptyResponse
            }
            dataRequest.respond(with: Data(responseData))
            offset += Int64(responseData.count)
        }

        guard !loadingRequest.isCancelled else { throw CancellationError() }
        loadingRequest.finishLoading()
    }

    private func fetchRange(start: Int64, end: Int64) async throws -> Data {
        var request = URLRequest(url: sourceURL, timeoutInterval: 30)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw ProgressiveMediaLoaderError.invalidResponse
        }
        Self.logger.info("Fetched Google Video bytes \(start, privacy: .public)-\(end, privacy: .public): HTTP \(http.statusCode, privacy: .public), \(data.count, privacy: .public) bytes")
        guard http.statusCode == 206 else {
            throw ProgressiveMediaLoaderError.httpStatus(http.statusCode)
        }
        guard let contentRange = Self.contentRange(http.value(forHTTPHeaderField: "Content-Range")),
              contentRange.start == start,
              contentRange.end == end,
              contentRange.total == contentLength,
              data.count == Int(end - start + 1) else {
            throw ProgressiveMediaLoaderError.invalidContentRange
        }
        return data
    }

    private static func contentRange(_ value: String?) -> (start: Int64, end: Int64, total: Int64)? {
        guard let value, value.hasPrefix("bytes ") else { return nil }
        let rangeAndTotal = value.dropFirst(6).split(separator: "/", maxSplits: 1)
        guard rangeAndTotal.count == 2,
              let total = Int64(rangeAndTotal[1]) else { return nil }
        let bounds = rangeAndTotal[0].split(separator: "-", maxSplits: 1)
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]) else { return nil }
        return (start, end, total)
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
