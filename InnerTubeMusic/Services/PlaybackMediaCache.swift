import CryptoKit
import Foundation

/// Only complete media is published. Signed URLs and request credentials are
/// deliberately absent from the durable metadata.
final class PlaybackMediaCache: @unchecked Sendable {
    struct Metadata: Codable, Sendable {
        let trackID: String
        let quality: String
        let mimeType: String
        let audioQualityLabel: String?
        let loudnessDb: Double?
        let bitrate: Int
        let contentLength: Int64
        let duration: Double
        var delivery = "progressive"
        var title: String? = nil
        var artist: String? = nil
    }

    struct Song: Identifiable, Sendable {
        let id: String
        let title: String?
        let artist: String?
        let byteCount: Int64
        let qualityCount: Int
    }

    struct Snapshot: Sendable {
        var songs: [Song] = []
        var totalByteCount: Int64 = 0
        var inUseByteCount: Int64 = 0
        var downloadingByteCount: Int64 = 0
    }

    struct WritePermit: Sendable {
        fileprivate let trackID: String
        fileprivate let generation: Int
        fileprivate let revision: Int
    }

    private final class RetiredFile {
        weak var file: PlaybackCachedMediaFile?
        let url: URL
        init(_ file: PlaybackCachedMediaFile) { self.file = file; self.url = file.url }
    }

    static let didChange = Notification.Name("PlaybackMediaCache.didChange")

    struct Resource: Sendable {
        let metadata: Metadata
        let file: PlaybackCachedMediaFile

        func data() throws -> Data {
            try Data(contentsOf: file.url, options: .mappedIfSafe)
        }
    }

    private struct Manifest: Codable {
        let version: Int
        let filename: String
        let metadata: Metadata
        var packagePath: String? = nil
    }

    static let shared = PlaybackMediaCache(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("InnerTubeMusic/Audio", isDirectory: true))

    private let directory: URL
    private let packageRoot: URL
    private let lock = NSLock()
    private var resources: [String: Resource] = [:]
    private var retiredFiles: [RetiredFile] = []
    private var generation = 0
    private var savingEnabled: Bool
    private var revisions: [String: Int] = [:]
    private var suppressedTrackIDs = Set<String>()
    private var pendingPackages: [Int: URL] = [:]

    init(directory: URL, packageRoot: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
         savingEnabled: Bool = true) {
        self.directory = directory
        self.packageRoot = packageRoot
        self.savingEnabled = savingEnabled
    }

    static func key(trackID: String, quality: String) -> String {
        SHA256.hash(data: Data("\(quality)\u{0}\(trackID)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func resource(trackID: String, quality: String) -> Resource? {
        lock.lock()
        defer { lock.unlock() }
        return resourceLocked(trackID: trackID, quality: quality)
    }

    private func resourceLocked(trackID: String, quality: String) -> Resource? {
        let key = Self.key(trackID: trackID, quality: quality)
        if let resource = resources[key], isValid(resource) { return resource }
        guard let data = try? Data(contentsOf: manifestURL(key)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == 1,
              manifest.metadata.trackID == trackID,
              manifest.metadata.quality == quality,
              let byteCount = Int(exactly: manifest.metadata.contentLength), byteCount >= 0 else {
            return nil
        }
        let url: URL
        if manifest.metadata.delivery == "hls", let path = manifest.packagePath,
           !path.hasPrefix("/"), !path.split(separator: "/").contains("..") {
            url = packageRoot.appendingPathComponent(path)
        } else if manifest.metadata.delivery == "progressive", byteCount > 0,
                  manifest.filename == (manifest.filename as NSString).lastPathComponent,
                  manifest.filename.hasSuffix(".m4a") {
            url = directory.appendingPathComponent(manifest.filename)
        } else {
            return nil
        }
        let resource = Resource(metadata: manifest.metadata, file: PlaybackCachedMediaFile(
            url: url,
            byteCount: byteCount,
            removesOnDeinit: false
        ))
        guard isValid(resource) else {
            try? FileManager.default.removeItem(at: manifestURL(key))
            resource.file.removeWhenUnused()
            resources.removeValue(forKey: key)?.file.removeWhenUnused()
            return nil
        }
        resources[key] = resource
        return resource
    }

    /// A uniquely named media file is committed before its atomic manifest.
    /// Failed writes can never become hits, and existing player leases stay valid.
    func store(_ data: Data, metadata: Metadata, permit: WritePermit? = nil) throws -> Resource {
        guard metadata.delivery == "progressive", Int64(data.count) == metadata.contentLength, !data.isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }
        lock.lock()
        defer {
            lock.unlock()
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        try validateWriteLocked(trackID: metadata.trackID, permit: permit)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = Self.key(trackID: metadata.trackID, quality: metadata.quality)
        let filename = UUID().uuidString + ".m4a"
        let url = directory.appendingPathComponent(filename)
        let file = PlaybackCachedMediaFile(url: url, byteCount: data.count, removesOnDeinit: false)
        do {
            try data.write(to: url, options: .atomic)
            let manifest = Manifest(version: 1, filename: filename, metadata: metadata)
            try JSONEncoder().encode(manifest).write(to: manifestURL(key), options: .atomic)
        } catch {
            file.removeWhenUnused()
            throw error
        }
        let resource = Resource(metadata: metadata, file: file)
        if let previous = resources.updateValue(resource, forKey: key) { retireLocked(previous.file) }
        return resource
    }

    /// AVFoundation owns the location of HLS packages; Apple requires keeping
    /// them there. Save a container-relative path so app updates can relocate it.
    func storeHLSPackage(at url: URL, metadata: Metadata, permit: WritePermit? = nil) throws -> Resource {
        let home = packageRoot.path + "/"
        guard url.path.hasPrefix(home), metadata.delivery == "hls" else { throw URLError(.badURL) }
        lock.lock()
        defer {
            lock.unlock()
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        try validateWriteLocked(trackID: metadata.trackID, permit: permit)
        let resource = Resource(metadata: metadata, file: PlaybackCachedMediaFile(
            url: url, byteCount: 0, removesOnDeinit: false
        ))
        guard isValid(resource) else { throw URLError(.fileDoesNotExist) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = Self.key(trackID: metadata.trackID, quality: metadata.quality)
        let manifest = Manifest(version: 1, filename: "", metadata: metadata,
                                packagePath: String(url.path.dropFirst(home.count)))
        try JSONEncoder().encode(manifest).write(to: manifestURL(key), options: .atomic)
        if let previous = resources.updateValue(resource, forKey: key) { retireLocked(previous.file) }
        return resource
    }

    func remove(trackID: String, quality: String) {
        // Load the existing lease before deleting its manifest, including after
        // a restart. Its media stays alive until all player references release it.
        lock.lock()
        defer {
            lock.unlock()
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        let resource = resourceLocked(trackID: trackID, quality: quality)
        let key = Self.key(trackID: trackID, quality: quality)
        try? FileManager.default.removeItem(at: manifestURL(key))
        resources.removeValue(forKey: key)
        if let resource { retireLocked(resource.file) }
    }

    func writePermit(for trackID: String) -> WritePermit? {
        lock.lock()
        defer { lock.unlock() }
        guard savingEnabled, !suppressedTrackIDs.contains(trackID) else { return nil }
        return WritePermit(trackID: trackID, generation: generation, revision: revisions[trackID, default: 0])
    }

    var isSavingEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return savingEnabled
    }

    /// Existing media and active readers stay available. Revoking permits also
    /// prevents work started before disabling from saving after a rapid reenable.
    func setSavingEnabled(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard savingEnabled != enabled else { return }
        savingEnabled = enabled
        if !enabled { generation += 1 }
    }

    func canWrite(_ permit: WritePermit) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (try? validateWriteLocked(trackID: permit.trackID, permit: permit)) != nil
    }

    func suppressSaving(for trackIDs: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        suppressedTrackIDs.formUnion(trackIDs)
        for id in trackIDs { revisions[id, default: 0] += 1 }
    }

    func allowSaving(for trackID: String) {
        lock.lock()
        defer { lock.unlock() }
        suppressedTrackIDs.remove(trackID)
    }

    func isSavingAllowed(for trackID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !suppressedTrackIDs.contains(trackID)
    }

    func trackPackageDownload(_ url: URL?, taskID: Int) {
        lock.lock()
        pendingPackages[taskID] = url
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Scans files on the calling queue. The UI runs this on a utility task.
    /// Allocated bytes include every quality, HLS segment, and cache manifest.
    func snapshot() throws -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        var grouped: [String: [(Metadata, Int64)]] = [:]
        var packages: [URL: Int64] = [:]
        for (manifest, url) in try manifestsLocked() {
            guard let resource = resourceLocked(trackID: manifest.metadata.trackID, quality: manifest.metadata.quality) else { continue }
            let size = Self.diskBytes(at: resource.file.url)
            if manifest.metadata.delivery == "hls" { packages[resource.file.url] = size }
            grouped[manifest.metadata.trackID, default: []].append((manifest.metadata, size + Self.diskBytes(at: url)))
        }
        retiredFiles.removeAll { $0.file == nil && !FileManager.default.fileExists(atPath: $0.url.path) }
        let retired = Dictionary(retiredFiles.map { ($0.url, Self.diskBytes(at: $0.url)) }, uniquingKeysWith: max)
        for (url, size) in retired where !url.path.hasPrefix(directory.path + "/") { packages[url] = size }
        let downloading = Dictionary(pendingPackages.values.filter { packages[$0] == nil }
            .map { ($0, Self.diskBytes(at: $0)) }, uniquingKeysWith: max)
        packages.merge(downloading, uniquingKeysWith: max)
        let inUse = Dictionary(retiredFiles.filter { $0.file != nil }.map { ($0.url, Self.diskBytes(at: $0.url)) }, uniquingKeysWith: max)
        let songs = grouped.map { id, entries in
            Song(id: id, title: entries.compactMap { $0.0.title }.first,
                 artist: entries.compactMap { $0.0.artist }.first,
                 byteCount: entries.reduce(0) { $0 + $1.1 }, qualityCount: entries.count)
        }.sorted { ($0.title ?? $0.id).localizedStandardCompare($1.title ?? $1.id) == .orderedAscending }
        return Snapshot(songs: songs, totalByteCount: Self.diskBytes(at: directory) + packages.values.reduce(0, +),
                        inUseByteCount: inUse.values.reduce(0, +), downloadingByteCount: downloading.values.reduce(0, +))
    }

    /// Removes every quality of selected songs, or the entire managed cache.
    /// Revokes older download permits before any files are removed.
    func removeSongs(trackIDs: Set<String>? = nil) throws {
        lock.lock()
        defer {
            lock.unlock()
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        let manifests = try manifestsLocked()
        let removedIDs = trackIDs ?? Set(manifests.map { $0.0.metadata.trackID })
        suppressedTrackIDs.formUnion(removedIDs)
        for id in removedIDs { revisions[id, default: 0] += 1 }
        if trackIDs == nil { generation += 1 }
        var firstError: Error?
        for (manifest, url) in manifests where trackIDs == nil || removedIDs.contains(manifest.metadata.trackID) {
            let metadata = manifest.metadata
            let resource = resourceLocked(trackID: metadata.trackID, quality: metadata.quality)
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                resources.removeValue(forKey: Self.key(trackID: metadata.trackID, quality: metadata.quality))
                if let resource { retireLocked(resource.file) }
            } catch { firstError = firstError ?? error }
        }
        if trackIDs == nil {
            // Clear abandoned media and malformed manifests as well. Keep live
            // leases until AVFoundation releases them, and report that space.
            let protectedPaths = Set(retiredFiles.compactMap { $0.file?.url.path })
                .union(resources.values.map { $0.file.url.path })
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for url in files where !protectedPaths.contains(url.path) {
                do { try FileManager.default.removeItem(at: url) } catch { firstError = firstError ?? error }
            }
            for retired in retiredFiles where retired.file == nil && FileManager.default.fileExists(atPath: retired.url.path) {
                do { try FileManager.default.removeItem(at: retired.url) } catch { firstError = firstError ?? error }
            }
        }
        if let firstError { throw firstError }
    }

    private func validateWriteLocked(trackID: String, permit: WritePermit?) throws {
        guard savingEnabled, !suppressedTrackIDs.contains(trackID) else { throw CancellationError() }
        if let permit {
            guard permit.trackID == trackID, permit.generation == generation,
                  permit.revision == revisions[trackID, default: 0] else { throw CancellationError() }
        }
    }

    private func retireLocked(_ file: PlaybackCachedMediaFile) {
        file.removeWhenUnused()
        retiredFiles.append(RetiredFile(file))
    }

    private func manifestsLocked() throws -> [(Manifest, URL)] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
                      manifest.version == 1,
                      url.lastPathComponent == manifestURL(Self.key(trackID: manifest.metadata.trackID, quality: manifest.metadata.quality)).lastPathComponent else { return nil }
                return (manifest, url)
            }
    }

    static func diskBytes(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                       .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return 0 }
        if values.isDirectory == true {
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
            var total: Int64 = 0
            for case let file as URL in files {
                guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                      info.isSymbolicLink != true else { continue }
                total += Int64(info.totalFileAllocatedSize ?? info.fileAllocatedSize ?? info.fileSize ?? 0)
            }
            return total
        }
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }

    private func manifestURL(_ key: String) -> URL {
        directory.appendingPathComponent(key).appendingPathExtension("json")
    }

    private func isValid(_ resource: Resource) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: resource.file.url.path)
        if resource.metadata.delivery == "hls" {
            return attributes?[.type] as? FileAttributeType == .typeDirectory
        }
        return (attributes?[.size] as? NSNumber)?.int64Value == resource.metadata.contentLength
    }
}

/// Playback, seeking, and speculative preloading share aligned byte requests.
/// Cancellation of an AVPlayer request or queue preload does not cancel the
/// song download, so a selection during preload never starts it over.
actor PlaybackMediaDownload {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    nonisolated let sourceURL: URL
    nonisolated let trackID: String
    private let headers: [String: String]
    private let metadata: PlaybackMediaCache.Metadata
    private let cache: PlaybackMediaCache
    private let fetch: Fetch
    private let writePermit: PlaybackMediaCache.WritePermit?
    private var chunks: [Int64: Data] = [:]
    private var requests: [Int64: Task<Data, Error>] = [:]
    private var completed: PlaybackMediaCache.Resource?
    private var completionTask: Task<PlaybackMediaCache.Resource, Error>?

    init(
        sourceURL: URL,
        headers: [String: String],
        metadata: PlaybackMediaCache.Metadata,
        cache: PlaybackMediaCache,
        cachedResource: PlaybackMediaCache.Resource? = nil,
        fetch: @escaping Fetch = { try await PlaybackMediaDownload.fetch($0) }
    ) {
        self.sourceURL = sourceURL
        self.trackID = metadata.trackID
        self.headers = headers
        self.metadata = metadata
        self.cache = cache
        self.fetch = fetch
        self.writePermit = cache.writePermit(for: metadata.trackID)
        if cachedResource?.metadata.delivery == "progressive",
           cachedResource?.metadata.contentLength == metadata.contentLength {
            self.completed = cachedResource
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        return URLSession(configuration: configuration)
    }()

    static func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    func data(in range: ClosedRange<Int64>) async throws -> Data {
        guard range.lowerBound >= 0, range.upperBound < metadata.contentLength else {
            throw URLError(.badURL)
        }
        if let completed {
            let data = try completed.data()
            return data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound + 1))
        }
        var result = Data()
        var offset = range.lowerBound
        while offset <= range.upperBound {
            try Task.checkCancellation()
            let bounds = chunkRange(containing: offset)
            let chunk = try await chunk(in: bounds)
            let end = min(bounds.upperBound, range.upperBound)
            result.append(chunk.subdata(in: Int(offset - bounds.lowerBound)..<Int(end - bounds.lowerBound + 1)))
            offset = end + 1
        }
        return result
    }

    func complete() async throws -> PlaybackMediaCache.Resource {
        if let completed { return completed }
        if let completionTask { return try await completionTask.value }
        let task = Task { try await self.downloadRemainingMedia() }
        completionTask = task
        do {
            let resource = try await task.value
            completionTask = nil
            return resource
        } catch {
            completionTask = nil
            throw error
        }
    }

    private func downloadRemainingMedia() async throws -> PlaybackMediaCache.Resource {
        guard let writePermit, cache.canWrite(writePermit) else { throw CancellationError() }
        guard metadata.contentLength > 0, Int(exactly: metadata.contentLength) != nil else {
            throw URLError(.cannotDecodeContentData)
        }
        var offset: Int64 = 0
        while offset < metadata.contentLength {
            try Task.checkCancellation()
            guard cache.canWrite(writePermit) else { throw CancellationError() }
            let range = chunkRange(containing: offset)
            _ = try await chunk(in: range)
            offset = range.upperBound + 1
        }
        var media = Data()
        for offset in chunks.keys.sorted() { media.append(chunks[offset]!) }
        let resource = try cache.store(media, metadata: metadata, permit: writePermit)
        completed = resource
        chunks.removeAll()
        return resource
    }

    private func chunkRange(containing offset: Int64) -> ClosedRange<Int64> {
        let firstSize: Int64 = 64 * 1_024
        let chunkSize: Int64 = 512 * 1_024
        let start = offset < firstSize ? 0 : firstSize + (offset - firstSize) / chunkSize * chunkSize
        let size = start == 0 ? firstSize : chunkSize
        return start...min(start + size - 1, metadata.contentLength - 1)
    }

    private func chunk(in range: ClosedRange<Int64>) async throws -> Data {
        if let completed {
            return try completed.data().subdata(in: Int(range.lowerBound)..<Int(range.upperBound + 1))
        }
        if let data = chunks[range.lowerBound] { return data }
        if let request = requests[range.lowerBound] {
            let data = try await request.value
            if completed == nil { chunks[range.lowerBound] = data }
            return data
        }
        var request = URLRequest(url: sourceURL, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let length = metadata.contentLength
        let fetch = self.fetch
        let task = Task {
            let (data, response) = try await fetch(request)
            guard let response = response as? HTTPURLResponse,
                  response.statusCode == 206,
                  response.value(forHTTPHeaderField: "Content-Range") == "bytes \(range.lowerBound)-\(range.upperBound)/\(length)",
                  Int64(data.count) == range.upperBound - range.lowerBound + 1 else {
                throw URLError(.badServerResponse)
            }
            return data
        }
        requests[range.lowerBound] = task
        do {
            let data = try await task.value
            if completed == nil { chunks[range.lowerBound] = data }
            requests[range.lowerBound] = nil
            return data
        } catch {
            requests[range.lowerBound] = nil
            throw error
        }
    }
}
