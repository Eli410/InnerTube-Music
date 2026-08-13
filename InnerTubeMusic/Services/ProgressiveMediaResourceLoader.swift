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
    enum ResponsePlan: Equatable {
        case cached(ClosedRange<Int64>)
        case network(ClosedRange<Int64>)

        var range: ClosedRange<Int64> {
            switch self {
            case .cached(let range), .network(let range):
                range
            }
        }
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "MediaResourceLoader"
    )
    private static let chunkSize: Int64 = 512 * 1_024
    private static let coldStartChunkSize: Int64 = 64 * 1_024

    private let sourceURL: URL
    private let headers: [String: String]
    private let contentLength: Int64
    private let cachedPrefix: Data
    private let contentType = AVFileType.m4a.rawValue
    private let delegateQueue = DispatchQueue(label: "com.eli.innertubemusic.media-resource-loader")
    private let session: URLSession
    private let taskLock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var invalidated = false

    init(
        sourceURL: URL,
        headers: [String: String],
        contentLength: Int64,
        cachedPrefix: Data? = nil
    ) {
        self.sourceURL = sourceURL
        self.headers = headers
        self.contentLength = contentLength
        self.cachedPrefix = cachedPrefix ?? Data()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        self.session = URLSession(configuration: configuration)
        super.init()
    }

    func makeAsset(mimeType: String) -> AVURLAsset {
        let assetURL = URL(string: "innertubemusic-stream://asset/\(UUID().uuidString).m4a")!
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
                    AppErrorReporter.record(
                        error,
                        source: "Media Loader",
                        message: "Progressive audio loading failed."
                    )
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

        guard dataRequest.requestedOffset >= 0,
              dataRequest.currentOffset >= 0,
              dataRequest.requestsAllDataToEndOfResource ||
                dataRequest.requestedLength >= 0 else {
            throw ProgressiveMediaLoaderError.invalidRequest
        }
        let start = max(dataRequest.currentOffset, dataRequest.requestedOffset)
        guard start <= contentLength else {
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
        guard requestedEnd >= start else {
            throw ProgressiveMediaLoaderError.invalidRequest
        }
        if requestedEnd == start {
            loadingRequest.finishLoading()
            return
        }

        var offset = start
        var hasRespondedData = false
        Self.logger.info("AVPlayer requested bytes \(start, privacy: .public)-\(requestedEnd - 1, privacy: .public)")
        while offset < requestedEnd {
            try Task.checkCancellation()
            guard !loadingRequest.isCancelled else { throw CancellationError() }

            guard let plan = Self.nextResponsePlan(
                offset: offset,
                requestedEnd: requestedEnd,
                cachedPrefixByteCount: cachedPrefix.count,
                hasRespondedData: hasRespondedData
            ) else {
                throw ProgressiveMediaLoaderError.invalidRequest
            }
            let data: Data
            switch plan {
            case .cached(let range):
                data = Data(cachedPrefix[Int(range.lowerBound)...Int(range.upperBound)])
            case .network(let range):
                data = try await fetchNetworkRange(
                    start: range.lowerBound,
                    end: range.upperBound
                )
            }
            try Task.checkCancellation()
            guard !loadingRequest.isCancelled else { throw CancellationError() }
            let remaining = Int(requestedEnd - offset)
            let responseData = data.count > remaining ? data.prefix(remaining) : data[...]
            guard !responseData.isEmpty else {
                throw ProgressiveMediaLoaderError.emptyResponse
            }
            let responseEnd = offset + Int64(responseData.count) - 1
            if case .cached = plan {
                Self.logger.info("Responding immediately with cached Google Video bytes \(offset, privacy: .public)-\(responseEnd, privacy: .public)")
            }
            dataRequest.respond(with: Data(responseData))
            offset += Int64(responseData.count)
            hasRespondedData = true
        }

        guard !loadingRequest.isCancelled else { throw CancellationError() }
        loadingRequest.finishLoading()
    }

    static func nextResponsePlan(
        offset: Int64,
        requestedEnd: Int64,
        cachedPrefixByteCount: Int,
        hasRespondedData: Bool
    ) -> ResponsePlan? {
        guard offset >= 0, requestedEnd > offset else { return nil }
        if let cachedRange = cachedResponseRange(
            start: offset,
            end: requestedEnd - 1,
            cachedPrefixByteCount: cachedPrefixByteCount
        ) {
            return .cached(cachedRange)
        }

        // Keep the first uncached response small so a cold start does not wait
        // for a full 512 KiB request before AVPlayer sees any bytes. After any
        // cached or network response, larger ranges reduce request overhead.
        let maximumByteCount = hasRespondedData ? chunkSize : coldStartChunkSize
        let byteCount = min(maximumByteCount, requestedEnd - offset)
        guard byteCount > 0 else { return nil }
        return .network(offset...(offset + byteCount - 1))
    }

    static func cachedResponseRange(
        start: Int64,
        end: Int64,
        cachedPrefixByteCount: Int
    ) -> ClosedRange<Int64>? {
        guard start >= 0,
              end >= start,
              cachedPrefixByteCount > 0,
              start < Int64(cachedPrefixByteCount) else {
            return nil
        }
        return start...min(end, Int64(cachedPrefixByteCount - 1))
    }

    private func fetchNetworkRange(start: Int64, end: Int64) async throws -> Data {
        var request = URLRequest(url: sourceURL, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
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

actor PlaybackPrefixCache {
    private struct Entry {
        let sourceURL: URL
        let fileURL: URL
    }

    private let directory: URL
    private var entries: [String: Entry] = [:]
    private var retentionRevision = 0

    init(directory: URL) {
        self.directory = directory
    }

    func store(_ data: Data, for trackID: String, sourceURL: URL) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let fileURL = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("prefix")
        try data.write(to: fileURL, options: .atomic)
        if let oldEntry = entries.updateValue(
            Entry(sourceURL: sourceURL, fileURL: fileURL),
            forKey: trackID
        ) {
            do {
                try FileManager.default.removeItem(at: oldEntry.fileURL)
            } catch {
                AppErrorReporter.record(
                    error,
                    source: "Playback Cache",
                    message: "Unable to replace an old prefetched audio file.",
                    details: "Track ID: \(trackID)"
                )
            }
        }
    }

    func prefix(for trackID: String, sourceURL: URL) -> Data? {
        guard let entry = entries[trackID], entry.sourceURL == sourceURL else { return nil }
        do {
            return try Data(contentsOf: entry.fileURL, options: .mappedIfSafe)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Playback Cache",
                message: "Unable to read prefetched audio.",
                details: "Track ID: \(trackID)"
            )
            return nil
        }
    }

    func remove(_ trackID: String) {
        guard let entry = entries.removeValue(forKey: trackID) else { return }
        do {
            try FileManager.default.removeItem(at: entry.fileURL)
        } catch {
            AppErrorReporter.record(
                error,
                source: "Playback Cache",
                message: "Unable to remove prefetched audio.",
                details: "Track ID: \(trackID)"
            )
        }
    }

    func retain(trackIDs: Set<String>, revision: Int) {
        guard revision >= retentionRevision else { return }
        retentionRevision = revision
        let staleTrackIDs = entries.keys.filter { !trackIDs.contains($0) }
        for trackID in staleTrackIDs {
            remove(trackID)
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
