import AVFoundation
import Foundation
import OSLog

final class PlaybackURLSessionMetricsCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var collectedMetrics: URLSessionTaskMetrics?

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        lock.withLock { collectedMetrics = metrics }
    }

    func summary() -> String? {
        lock.withLock {
            guard let transaction = collectedMetrics?.transactionMetrics.last else { return nil }
            let parts: [String?] = [
                transaction.networkProtocolName.map { "protocol \($0)" },
                "reused \(transaction.isReusedConnection)",
                Self.duration(
                    name: "DNS",
                    start: transaction.domainLookupStartDate,
                    end: transaction.domainLookupEndDate
                ),
                Self.duration(
                    name: "connect",
                    start: transaction.connectStartDate,
                    end: transaction.connectEndDate
                ),
                Self.duration(
                    name: "TLS",
                    start: transaction.secureConnectionStartDate,
                    end: transaction.secureConnectionEndDate
                ),
                Self.duration(
                    name: "TTFB",
                    start: transaction.requestStartDate,
                    end: transaction.responseStartDate
                ),
                Self.duration(
                    name: "transfer",
                    start: transaction.responseStartDate,
                    end: transaction.responseEndDate
                )
            ]
            return parts.compactMap { $0 }.joined(separator: "; ")
        }
    }

    private static func duration(name: String, start: Date?, end: Date?) -> String? {
        guard let start, let end else { return nil }
        return "\(name) \(max(end.timeIntervalSince(start) * 1_000, 0).formatted(.number.precision(.fractionLength(1)))) ms"
    }
}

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

/// Keeps a cache file alive while AVFoundation may still open or read it.
/// PlaybackPrefixCache owns one reference while the entry is cached, and a
/// prepared or active player item owns another. Evicting the cache therefore
/// cannot unlink media that is still in use.
final class PlaybackCachedMediaFile: @unchecked Sendable {
    let url: URL
    let byteCount: Int
    private let lifetimeLock = NSLock()
    private var removesOnDeinit: Bool

    init(url: URL, byteCount: Int, removesOnDeinit: Bool = true) {
        self.url = url
        self.byteCount = byteCount
        self.removesOnDeinit = removesOnDeinit
    }

    func removeWhenUnused() {
        lifetimeLock.withLock { removesOnDeinit = true }
    }

    deinit {
        guard removesOnDeinit else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: PlaybackMediaCache.didChange, object: nil)
            }
        } catch {
            AppErrorReporter.record(
                error,
                source: "Playback Cache",
                message: "Unable to remove cached playback media."
            )
        }
    }
}

/// Feeds a progressive MP4 asset to AVPlayer through app-owned URLSession
/// requests. Google Video accepts these small, header-matched byte ranges even
/// when the media process's direct open-ended request is rejected with 403.
final class ProgressiveMediaResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    enum FirstByteOrigin: String, Sendable {
        case cachedPrefix = "cached prefix"
        case network = "network"
    }

    struct LoadingRequestInfo: Sendable {
        let id: UUID
        let requestedOffset: Int64
        let currentOffset: Int64
        let requestedLength: Int
        let requestsAllDataToEndOfResource: Bool
        let resolvedEnd: Int64
        let contentLength: Int64
        let cachedPrefixByteCount: Int
    }

    struct LoadingChunkInfo: Sendable {
        let requestID: UUID
        let origin: FirstByteOrigin
        let startOffset: Int64
        let endOffset: Int64
        let byteCount: Int
        let durationMilliseconds: Double
        let networkMetrics: String?
    }

    enum LoadingRequestEvent: Sendable {
        case started(LoadingRequestInfo)
        case chunk(LoadingChunkInfo)
        case finished(
            LoadingRequestInfo,
            completed: Bool,
            cachedByteCount: Int,
            networkByteCount: Int,
            networkFetchCount: Int,
            elapsedMilliseconds: Double
        )
    }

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
    private let onFirstBytes: (@Sendable (FirstByteOrigin, Int) -> Void)?
    private let onLoadingRequestEvent: (@Sendable (LoadingRequestEvent) -> Void)?
    private let reportsFailures: Bool
    private let mediaDownload: PlaybackMediaDownload?
    private let contentType = AVFileType.m4a.rawValue
    private let delegateQueue = DispatchQueue(label: "com.eli.innertubemusic.media-resource-loader")
    private let session: URLSession
    private let taskLock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var invalidated = false
    private var didReportFirstBytes = false
    private var didReportInitialLoadingRequest = false
    private var didReportAllDataLoadingRequest = false

    init(
        sourceURL: URL,
        headers: [String: String],
        contentLength: Int64,
        cachedPrefix: Data? = nil,
        mediaDownload: PlaybackMediaDownload? = nil,
        onFirstBytes: (@Sendable (FirstByteOrigin, Int) -> Void)? = nil,
        onLoadingRequestEvent: (@Sendable (LoadingRequestEvent) -> Void)? = nil,
        reportsFailures: Bool = true
    ) {
        self.sourceURL = sourceURL
        self.headers = headers
        self.contentLength = contentLength
        self.cachedPrefix = cachedPrefix ?? Data()
        self.mediaDownload = mediaDownload
        self.onFirstBytes = onFirstBytes
        self.onLoadingRequestEvent = onLoadingRequestEvent
        self.reportsFailures = reportsFailures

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
            options: [
                AVURLAssetOverrideMIMETypeKey: mimeType,
                AVURLAssetPreferPreciseDurationAndTimingKey: false
            ]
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
                    if Task.isCancelled ||
                        loadingRequest.isCancelled ||
                        (error as? URLError)?.code == .cancelled {
                        if !loadingRequest.isCancelled && !loadingRequest.isFinished {
                            loadingRequest.finishLoading(with: URLError(.cancelled))
                        }
                        return
                    }
                    Self.logger.error("Progressive media loading failed: \(error.localizedDescription, privacy: .public)")
                    if reportsFailures {
                        AppErrorReporter.record(
                            error,
                            source: "Media Loader",
                            message: "Progressive audio loading failed."
                        )
                    }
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
            information.isEntireLengthAvailableOnDemand = Self.hasCompleteCachedResource(
                cachedByteCount: cachedPrefix.count,
                contentLength: contentLength
            )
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

        guard let requestedEnd = Self.resolvedRequestEnd(
            requestedOffset: dataRequest.requestedOffset,
            requestedLength: dataRequest.requestedLength,
            requestsAllDataToEndOfResource: dataRequest.requestsAllDataToEndOfResource,
            contentLength: contentLength
        ) else {
            throw ProgressiveMediaLoaderError.invalidRequest
        }
        guard requestedEnd >= start else {
            throw ProgressiveMediaLoaderError.invalidRequest
        }
        if requestedEnd == start {
            loadingRequest.finishLoading()
            return
        }

        let requestInfo = LoadingRequestInfo(
            id: UUID(),
            requestedOffset: dataRequest.requestedOffset,
            currentOffset: dataRequest.currentOffset,
            requestedLength: dataRequest.requestedLength,
            requestsAllDataToEndOfResource: dataRequest.requestsAllDataToEndOfResource,
            resolvedEnd: requestedEnd,
            contentLength: contentLength,
            cachedPrefixByteCount: cachedPrefix.count
        )
        let reportsRequest = reportLoadingRequestStartIfNeeded(requestInfo)
        let requestStartedAt = ProcessInfo.processInfo.systemUptime
        var requestCompleted = false
        var cachedByteCount = 0
        var networkByteCount = 0
        var networkFetchCount = 0
        defer {
            if reportsRequest {
                onLoadingRequestEvent?(.finished(
                    requestInfo,
                    completed: requestCompleted,
                    cachedByteCount: cachedByteCount,
                    networkByteCount: networkByteCount,
                    networkFetchCount: networkFetchCount,
                    elapsedMilliseconds: max(
                        (ProcessInfo.processInfo.systemUptime - requestStartedAt) * 1_000,
                        0
                    )
                ))
            }
        }

        var offset = start
        var hasRespondedData = false
        Self.logger.info("AVPlayer requested bytes \(start, privacy: .public)-\(requestedEnd - 1, privacy: .public); requestedLength=\(dataRequest.requestedLength, privacy: .public); allToEnd=\(dataRequest.requestsAllDataToEndOfResource, privacy: .public); cachedPrefix=\(self.cachedPrefix.count, privacy: .public)")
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
            let chunkStartedAt = ProcessInfo.processInfo.systemUptime
            let data: Data
            let origin: FirstByteOrigin
            let networkMetrics: String?
            switch plan {
            case .cached(let range):
                data = Data(cachedPrefix[Int(range.lowerBound)...Int(range.upperBound)])
                origin = .cachedPrefix
                networkMetrics = nil
            case .network(let range):
                let result = try await fetchNetworkRange(
                    start: range.lowerBound,
                    end: range.upperBound
                )
                data = result.data
                origin = .network
                networkMetrics = result.metrics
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
                cachedByteCount += responseData.count
                Self.logger.info("Responding immediately with cached Google Video bytes \(offset, privacy: .public)-\(responseEnd, privacy: .public)")
            } else {
                networkByteCount += responseData.count
                networkFetchCount += 1
            }
            reportFirstBytesIfNeeded(
                origin: {
                    if case .cached = plan { return .cachedPrefix }
                    return .network
                }(),
                byteCount: responseData.count
            )
            dataRequest.respond(with: Data(responseData))
            onLoadingRequestEvent?(.chunk(LoadingChunkInfo(
                requestID: requestInfo.id,
                origin: origin,
                startOffset: offset,
                endOffset: responseEnd,
                byteCount: responseData.count,
                durationMilliseconds: max(
                    (ProcessInfo.processInfo.systemUptime - chunkStartedAt) * 1_000,
                    0
                ),
                networkMetrics: networkMetrics
            )))
            offset += Int64(responseData.count)
            hasRespondedData = true
        }

        guard !loadingRequest.isCancelled else { throw CancellationError() }
        loadingRequest.finishLoading()
        requestCompleted = true
    }

    private func reportLoadingRequestStartIfNeeded(
        _ requestInfo: LoadingRequestInfo
    ) -> Bool {
        let shouldReport = taskLock.withLock {
            if requestInfo.requestsAllDataToEndOfResource {
                guard !didReportAllDataLoadingRequest else { return false }
                didReportAllDataLoadingRequest = true
                didReportInitialLoadingRequest = true
                return true
            }
            guard !didReportInitialLoadingRequest else { return false }
            didReportInitialLoadingRequest = true
            return true
        }
        guard shouldReport else { return false }
        onLoadingRequestEvent?(.started(requestInfo))
        return true
    }

    private func reportFirstBytesIfNeeded(
        origin: FirstByteOrigin,
        byteCount: Int
    ) {
        let shouldReport = taskLock.withLock {
            guard !didReportFirstBytes else { return false }
            didReportFirstBytes = true
            return true
        }
        guard shouldReport else { return }
        onFirstBytes?(origin, byteCount)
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

    static func resolvedRequestEnd(
        requestedOffset: Int64,
        requestedLength: Int,
        requestsAllDataToEndOfResource: Bool,
        contentLength: Int64
    ) -> Int64? {
        guard requestedOffset >= 0, contentLength >= 0 else { return nil }
        if requestsAllDataToEndOfResource {
            return contentLength
        }
        guard requestedLength >= 0,
              let length = Int64(exactly: requestedLength) else { return nil }
        let (end, overflow) = requestedOffset.addingReportingOverflow(length)
        return min(overflow ? contentLength : end, contentLength)
    }

    static func hasCompleteCachedResource(
        cachedByteCount: Int,
        contentLength: Int64
    ) -> Bool {
        guard cachedByteCount >= 0,
              contentLength > 0,
              let expectedByteCount = Int(exactly: contentLength) else {
            return false
        }
        return cachedByteCount >= expectedByteCount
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

    private func fetchNetworkRange(
        start: Int64,
        end: Int64
    ) async throws -> (data: Data, metrics: String?) {
        if let mediaDownload {
            return (try await mediaDownload.data(in: start...end), "shared song cache")
        }
        var request = URLRequest(url: sourceURL, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

        let metricsCollector = PlaybackURLSessionMetricsCollector()
        let (data, response) = try await session.data(
            for: request,
            delegate: metricsCollector
        )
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
        return (data, metricsCollector.summary())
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
    struct Resource: Sendable {
        let data: Data
        let file: PlaybackCachedMediaFile
    }

    private struct Entry {
        let sourceURL: URL
        let file: PlaybackCachedMediaFile
    }

    private let directory: URL
    private var entries: [String: Entry] = [:]
    private var retentionRevision = 0

    init(directory: URL) {
        self.directory = directory
    }

    @discardableResult
    func store(
        _ data: Data,
        for trackID: String,
        sourceURL: URL,
        fileExtension: String = "prefix"
    ) throws -> PlaybackCachedMediaFile {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let fileURL = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(fileExtension)
        try data.write(to: fileURL, options: .atomic)
        let file = PlaybackCachedMediaFile(url: fileURL, byteCount: data.count)
        _ = entries.updateValue(
            Entry(sourceURL: sourceURL, file: file),
            forKey: trackID
        )
        return file
    }

    func prefix(for trackID: String, sourceURL: URL) -> Data? {
        guard let entry = entries[trackID], entry.sourceURL == sourceURL else { return nil }
        do {
            return try Data(contentsOf: entry.file.url, options: .mappedIfSafe)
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

    func resource(for trackID: String, sourceURL: URL) -> Resource? {
        guard let entry = entries[trackID], entry.sourceURL == sourceURL else { return nil }
        do {
            return Resource(
                data: try Data(contentsOf: entry.file.url, options: .mappedIfSafe),
                file: entry.file
            )
        } catch {
            AppErrorReporter.record(
                error,
                source: "Playback Cache",
                message: "Unable to read cached playback media.",
                details: "Track ID: \(trackID)"
            )
            return nil
        }
    }

    func remove(_ trackID: String) {
        entries.removeValue(forKey: trackID)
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
