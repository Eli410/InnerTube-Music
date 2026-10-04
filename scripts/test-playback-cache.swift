import AVFoundation
import Foundation

// Keep the production loader and cache in this offline macOS test executable.
enum AppErrorReporter {
    static func record(_ error: Error, source: String, message: String, details: String? = nil) {}
}

actor MediaServer {
    enum Fault { case status, range, truncated, disconnected }
    let bytes: Data
    var counts: [String: Int] = [:]
    var fault: Fault?

    init(bytes: Data, fault: Fault? = nil) { self.bytes = bytes; self.fault = fault }

    func serve(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let header = request.value(forHTTPHeaderField: "Range")!
        counts[header, default: 0] += 1
        try CacheTests.require(request.value(forHTTPHeaderField: "User-Agent") == "CacheTests", "preserves source headers")
        try CacheTests.require(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity", "disables content encoding")
        let bounds = header.dropFirst(6).split(separator: "-").map { Int($0)! }
        var data = bytes.subdata(in: bounds[0]..<(bounds[1] + 1))
        // Suspend so foreground and preload callers overlap on the same range.
        try await Task.sleep(nanoseconds: 5_000_000)
        let currentFault = bounds[0] > 0 ? fault : nil
        if currentFault == .disconnected { throw URLError(.networkConnectionLost) }
        if currentFault == .truncated { data.removeLast() }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: currentFault == .status ? 403 : 206,
            httpVersion: nil,
            headerFields: ["Content-Range": currentFault == .range ? "bytes 0-1/2"
                : "bytes \(bounds[0])-\(bounds[1])/\(bytes.count)"]
        )!
        return (data, response)
    }

    func clearFault() { fault = nil }
}

@main
struct CacheTests {
    enum Failure: Error { case assertion(String) }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.assertion(message) }
    }

    static func metadata(_ id: String, _ count: Int, quality: String = "automatic") -> PlaybackMediaCache.Metadata {
        .init(trackID: id, quality: quality, mimeType: "audio/mp4", audioQualityLabel: "128 kbps",
              loudnessDb: -3.5, bitrate: 128_000, contentLength: Int64(count), duration: 180)
    }

    static func download(_ id: String, bytes: Data, cache: PlaybackMediaCache, server: MediaServer) -> PlaybackMediaDownload {
        PlaybackMediaDownload(sourceURL: URL(string: "https://example.invalid/audio?expire=1")!,
                              headers: ["User-Agent": "CacheTests"], metadata: metadata(id, bytes.count),
                              cache: cache, fetch: { try await server.serve($0) })
    }

    static func main() async {
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlaybackCacheTests-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try persistence(at: root.appendingPathComponent("persistence"))
            try hlsPersistence(at: root.appendingPathComponent("hls"))
            try management(at: root.appendingPathComponent("management"))
            try await removalDuringDownload(at: root.appendingPathComponent("remove-downloading"))
            try await cachingPreference(at: root.appendingPathComponent("preference"))
            try await sharing(at: root.appendingPathComponent("sharing"))
            try await failures(at: root.appendingPathComponent("failures"))
            try await diskFailure(at: root.appendingPathComponent("unwritable"))
            try await nativePlayback(at: root.appendingPathComponent("native"))
            print("Playback cache tests passed: persistence, storage totals, grouped qualities, removal, active leases, stale download protection, caching preference, HLS, shared requests, cancellation, retry, disk failure, native audio decoding.")
        } catch {
            fputs("Playback cache tests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    static func persistence(at directory: URL) throws {
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        var cache: PlaybackMediaCache? = PlaybackMediaCache(directory: directory)
        var first: PlaybackMediaCache.Resource? = try cache!.store(bytes, metadata: metadata("../song", bytes.count))
        let firstURL = first!.file.url
        cache = nil
        try require(FileManager.default.fileExists(atPath: firstURL.path), "cache survives owner destruction")
        let restored = PlaybackMediaCache(directory: directory)
        let hit = restored.resource(trackID: "../song", quality: "automatic")!
        try require(try hit.data() == bytes, "cache restores exact audio after a restart")
        try require(hit.metadata.loudnessDb == -3.5 && hit.metadata.duration == 180, "restores normalization and duration")
        try require(restored.resource(trackID: "../song", quality: "high") == nil, "quality entries are separate")
        let replacement = try restored.store(Data(repeating: 9, count: bytes.count), metadata: metadata("../song", bytes.count))
        try require(replacement.file.url != firstURL && FileManager.default.fileExists(atPath: firstURL.path), "replacement preserves active file lease")
        first = nil
        try require(try hit.data() == bytes, "active reader still has the old bytes")
        restored.remove(trackID: "../song", quality: "automatic")
        try require(restored.resource(trackID: "../song", quality: "automatic") == nil, "removed manifest cannot be reused")
        try require(FileManager.default.fileExists(atPath: replacement.file.url.path), "removal preserves active replacement lease")
        let corrupt = try restored.store(bytes, metadata: metadata("corrupt", bytes.count))
        try Data([0]).write(to: corrupt.file.url)
        try require(restored.resource(trackID: "corrupt", quality: "automatic") == nil, "truncated media is rejected")
        let missing = try restored.store(bytes, metadata: metadata("missing", bytes.count))
        try FileManager.default.removeItem(at: missing.file.url)
        try require(restored.resource(trackID: "missing", quality: "automatic") == nil, "OS-purged media is a miss")
        do {
            _ = try restored.store(Data([1]), metadata: metadata("partial", 100))
            throw Failure.assertion("partial data was published")
        } catch is URLError {}
        try require(restored.resource(trackID: "partial", quality: "automatic") == nil, "incomplete writes never publish")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "json" {
            let text = try String(contentsOf: file, encoding: .utf8)
            try require(!text.contains("expire") && !text.contains("User-Agent"), "no signed URL or headers in metadata")
        }
    }

    static func sharing(at directory: URL) async throws {
        let bytes = Data((0..<1_400_000).map { UInt8($0 % 251) })
        let cache = PlaybackMediaCache(directory: directory)
        let server = MediaServer(bytes: bytes)
        let download = download("shared", bytes: bytes, cache: cache, server: server)
        async let complete = download.complete()
        async let beginning = download.data(in: 0...199_999)
        async let seek = download.data(in: 600_000...800_000)
        let cancelledReader = Task { try await download.data(in: 0...400_000) }
        cancelledReader.cancel()
        _ = try? await cancelledReader.value
        try require(try await beginning == bytes.prefix(200_000), "foreground gets correct prefix during preload")
        try require(try await seek == bytes.subdata(in: 600_000..<800_001), "seek shares overlapping chunks")
        let result = try await complete
        try require(try result.data() == bytes, "cancelled reader does not cancel saving the full song")
        let counts = await server.counts
        try require(counts.count == 4 && counts.values.allSatisfy { $0 == 1 }, "downloads each aligned range once: \(counts)")
        _ = try await download.data(in: 0...10)
        _ = try await download.complete()
        try require(await server.counts == counts, "repeat reads never request the network")
        let restored = PlaybackMediaCache(directory: directory)
        try require(try restored.resource(trackID: "shared", quality: "automatic")!.data() == bytes,
                    "expired source URL does not prevent replay after restart")
    }

    static func hlsPersistence(at root: URL) throws {
        let directory = root.appendingPathComponent("Audio")
        let package = root.appendingPathComponent("Library/song.movpkg")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        var metadata = metadata("hls", 0)
        metadata.delivery = "hls"
        let cache = PlaybackMediaCache(directory: directory, packageRoot: root)
        _ = try cache.storeHLSPackage(at: package, metadata: metadata)
        let restored = PlaybackMediaCache(directory: directory, packageRoot: root)
        let resource = restored.resource(trackID: "hls", quality: "automatic")
        try require(resource?.file.url.path == package.path && resource?.metadata.delivery == "hls", "HLS package restores at the system location")
        let relocatedRoot = root.appendingPathComponent("relocated")
        try FileManager.default.createDirectory(at: relocatedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Library"), to: relocatedRoot.appendingPathComponent("Library"))
        let relocated = PlaybackMediaCache(directory: directory, packageRoot: relocatedRoot)
        try require(relocated.resource(trackID: "hls", quality: "automatic")?.file.url.path == relocatedRoot.appendingPathComponent("Library/song.movpkg").path, "HLS path follows container relocation")
        try FileManager.default.removeItem(at: package)
        try require(restored.resource(trackID: "hls", quality: "automatic") == nil, "missing HLS packages are cache misses")
    }

    static func failures(at directory: URL) async throws {
        for (index, fault) in [MediaServer.Fault.status, .range, .truncated, .disconnected].enumerated() {
            let bytes = Data(repeating: 23, count: 700_000)
            let cache = PlaybackMediaCache(directory: directory.appendingPathComponent(String(index)))
            let server = MediaServer(bytes: bytes, fault: fault)
            let download = download("retry", bytes: bytes, cache: cache, server: server)
            do {
                _ = try await download.complete()
                throw Failure.assertion("invalid server response was cached")
            } catch is URLError {}
            try require(cache.resource(trackID: "retry", quality: "automatic") == nil, "failed download is not a cache hit")
            await server.clearFault()
            let completed = try await download.complete()
            try require(try completed.data() == bytes, "retry completes exact audio")
            try require(await server.counts["bytes=0-65535"] == 1, "retry reuses successfully downloaded prefix")
        }
    }

    static func management(at root: URL) throws {
        let directory = root.appendingPathComponent("Audio")
        let cache = PlaybackMediaCache(directory: directory, packageRoot: root)
        let bytes = Data(repeating: 7, count: 20_000)
        var info = metadata("one", bytes.count)
        info.title = "One Song"
        info.artist = "First Artist"
        var active: PlaybackMediaCache.Resource? = try cache.store(bytes, metadata: info)
        let activeURL = active!.file.url
        _ = try cache.store(bytes, metadata: metadata("one", bytes.count, quality: "high"))
        _ = try cache.store(bytes, metadata: metadata("two", bytes.count))
        let package = root.appendingPathComponent("Library/song.movpkg")
        try FileManager.default.createDirectory(at: package.appendingPathComponent("segments"), withIntermediateDirectories: true)
        try bytes.write(to: package.appendingPathComponent("segments/audio.mp4"))
        try bytes.write(to: package.appendingPathComponent("audio.m3u8"))
        var hls = metadata("hls", 0)
        hls.delivery = "hls"
        _ = try cache.storeHLSPackage(at: package, metadata: hls)

        let snapshot = try cache.snapshot()
        try require(snapshot.songs.count == 3, "list groups multiple qualities as one song")
        let song = snapshot.songs.first { $0.id == "one" }!
        try require(song.title == "One Song" && song.artist == "First Artist" && song.qualityCount == 2, "list restores descriptive metadata and quality count")
        try require(snapshot.totalByteCount == PlaybackMediaCache.diskBytes(at: directory) + PlaybackMediaCache.diskBytes(at: package), "total counts allocated media, manifests and nested HLS files")
        try require(snapshot.totalByteCount == snapshot.songs.reduce(0) { $0 + $1.byteCount }, "per-song sizes reconcile with total disk space")
        let partialPackage = root.appendingPathComponent("Library/partial.movpkg")
        try FileManager.default.createDirectory(at: partialPackage, withIntermediateDirectories: true)
        try bytes.write(to: partialPackage.appendingPathComponent("segment.mp4"))
        cache.trackPackageDownload(partialPackage, taskID: 123)
        let partial = try cache.snapshot()
        try require(partial.downloadingByteCount == PlaybackMediaCache.diskBytes(at: partialPackage), "native downloads in progress count toward disk usage")
        try require(partial.totalByteCount == snapshot.totalByteCount + partial.downloadingByteCount, "total includes pending native download storage")
        cache.trackPackageDownload(package, taskID: 123)
        try require(try cache.snapshot().totalByteCount == snapshot.totalByteCount, "completed native package is not counted twice")
        cache.trackPackageDownload(nil, taskID: 123)
        try FileManager.default.removeItem(at: partialPackage)
        do {
            let restored = PlaybackMediaCache(directory: directory, packageRoot: root)
            try require(try restored.snapshot().songs.count == 3, "management list is reconstructed after restart")
        }

        try cache.removeSongs(trackIDs: ["one"])
        let after = try cache.snapshot()
        try require(after.songs.count == 2 && !after.songs.contains { $0.id == "one" }, "removal deletes every quality of a song")
        try require(cache.resource(trackID: "one", quality: "high") == nil, "removed alternate quality cannot be replayed")
        try require(try active!.data() == bytes, "currently playing song can still read its removed file")
        try require(after.inUseByteCount == PlaybackMediaCache.diskBytes(at: activeURL) && after.inUseByteCount > 0, "removed active storage stays included until its lease releases")
        active = nil
        try require(!FileManager.default.fileExists(atPath: activeURL.path), "last playback lease frees deleted media")

        try cache.removeSongs()
        try require(try cache.snapshot().totalByteCount == 0, "clear all frees all media and metadata when no player holds it")
        try require(!FileManager.default.fileExists(atPath: package.path), "clear all removes native HLS package files")
        do {
            let previousLaunch = PlaybackMediaCache(directory: directory)
            _ = try previousLaunch.store(bytes, metadata: metadata("from-previous-launch", bytes.count))
        }
        let fresh = PlaybackMediaCache(directory: directory)
        try fresh.removeSongs()
        try require(try fresh.snapshot().totalByteCount == 0, "clear all also removes audio recovered after restart")

        let orphanDirectory = root.appendingPathComponent("Orphans")
        try FileManager.default.createDirectory(at: orphanDirectory, withIntermediateDirectories: true)
        try bytes.write(to: orphanDirectory.appendingPathComponent("orphan.m4a"))
        try Data("bad json".utf8).write(to: orphanDirectory.appendingPathComponent("broken.json"))
        let orphans = PlaybackMediaCache(directory: orphanDirectory)
        try require(try orphans.snapshot().totalByteCount > 0, "abandoned files count toward total disk usage")
        try orphans.removeSongs()
        try require(try orphans.snapshot().totalByteCount == 0, "clear all removes orphan and malformed cache files")

        let legacyDirectory = root.appendingPathComponent("Legacy")
        let legacy = PlaybackMediaCache(directory: legacyDirectory)
        _ = try legacy.store(bytes, metadata: metadata("legacy", bytes.count))
        try require(try PlaybackMediaCache(directory: legacyDirectory).snapshot().songs.first?.title == nil, "older metadata without names remains manageable")
    }

    static func removalDuringDownload(at directory: URL) async throws {
        let bytes = Data(repeating: 12, count: 700_000)
        let cache = PlaybackMediaCache(directory: directory)
        let oldPermit = cache.writePermit(for: "removed")!
        let server = MediaServer(bytes: bytes)
        let download = download("removed", bytes: bytes, cache: cache, server: server)
        _ = try await download.data(in: 0...65_535)
        try cache.removeSongs(trackIDs: ["removed"])
        cache.allowSaving(for: "removed") // A future play may save a new copy.
        do {
            _ = try await download.complete()
            throw Failure.assertion("old preload republished a removed song")
        } catch is CancellationError {}
        try require(try await download.data(in: 0...99_999) == bytes.prefix(100_000), "revoking cache writes leaves active streaming usable")
        do {
            _ = try cache.store(bytes, metadata: metadata("removed", bytes.count), permit: oldPermit)
            throw Failure.assertion("stale completion bypassed removal")
        } catch is CancellationError {}
        try require(cache.resource(trackID: "removed", quality: "automatic") == nil, "removed song stays absent after old work resumes")
        let newPermit = cache.writePermit(for: "removed")!
        _ = try cache.store(bytes, metadata: metadata("removed", bytes.count), permit: newPermit)
        try require(cache.resource(trackID: "removed", quality: "automatic") != nil, "a later play can cache the song again")
        let pending = cache.writePermit(for: "not-yet-saved")!
        try cache.removeSongs()
        try require(!cache.canWrite(pending), "clear all revokes downloads that have not created a manifest")
    }

    static func diskFailure(at directory: URL) async throws {
        try Data([1]).write(to: directory) // A regular file prevents creating the cache directory.
        let bytes = Data(repeating: 42, count: 100_000)
        let server = MediaServer(bytes: bytes)
        let cache = PlaybackMediaCache(directory: directory)
        let download = download("disk-full", bytes: bytes, cache: cache, server: server)
        do {
            _ = try await download.complete()
            throw Failure.assertion("unwritable cache accepted a song")
        } catch is CocoaError {}
        try require(try await download.data(in: 0...99_999) == bytes, "cache write failure does not break streaming")
        try require(await server.counts.values.allSatisfy { $0 == 1 }, "disk failure does not redownload buffered audio")
    }

    static func cachingPreference(at root: URL) async throws {
        let directory = root.appendingPathComponent("Audio")
        let cache = PlaybackMediaCache(directory: directory, packageRoot: root)
        let bytes = Data(repeating: 31, count: 700_000)
        let saved = try cache.store(bytes, metadata: metadata("saved", bytes.count))
        let package = root.appendingPathComponent("Library/saved.movpkg")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        var hls = metadata("saved-hls", 0)
        hls.delivery = "hls"
        _ = try cache.storeHLSPackage(at: package, metadata: hls)
        let originalSnapshot = try cache.snapshot()
        let oldPermit = cache.writePermit(for: "streaming")!
        let oldHLSPermit = cache.writePermit(for: "saved-hls")!
        let server = MediaServer(bytes: bytes)
        let active = download("streaming", bytes: bytes, cache: cache, server: server)
        _ = try await active.data(in: 0...65_535)

        cache.setSavingEnabled(false)
        try require(!cache.isSavingEnabled, "runtime preference disables saving")
        try require(cache.writePermit(for: "new") == nil && !cache.canWrite(oldPermit), "disabled cache refuses new and existing write permits")
        try require(cache.isSavingAllowed(for: "streaming"), "global preference does not suppress source or prefix warming")
        cache.allowSaving(for: "streaming")
        try require(cache.writePermit(for: "streaming") == nil, "allowing a track cannot override the disabled preference")
        do {
            _ = try cache.store(bytes, metadata: metadata("direct", bytes.count))
            throw Failure.assertion("disabled cache accepted progressive media without a permit")
        } catch is CancellationError {}
        do {
            _ = try cache.storeHLSPackage(at: package, metadata: hls)
            throw Failure.assertion("disabled cache accepted HLS media without a permit")
        } catch is CancellationError {}
        do {
            _ = try await active.complete()
            throw Failure.assertion("disabled cache finished an old download")
        } catch is CancellationError {}
        try require(try await active.data(in: 500_000...699_999) == bytes.suffix(200_000), "active streaming can fetch and seek while saving is disabled")
        let startedDisabled = download("started-disabled", bytes: bytes, cache: cache, server: server)
        try require(try await startedDisabled.data(in: 0...99_999) == bytes.prefix(100_000), "new playback remains available while saving is disabled")
        let disabledSnapshot = try cache.snapshot()
        try require(disabledSnapshot.songs.count == originalSnapshot.songs.count && disabledSnapshot.totalByteCount == originalSnapshot.totalByteCount, "disabling and streaming preserve existing storage without adding songs")
        try require(try saved.data() == bytes && cache.resource(trackID: "saved", quality: "automatic")?.file.url == saved.file.url, "disabling preserves saved audio and active leases")
        let restored = PlaybackMediaCache(directory: directory, packageRoot: root, savingEnabled: false)
        try require(try restored.resource(trackID: "saved", quality: "automatic")?.data() == bytes, "disabled cache restores existing progressive media")
        try require(restored.resource(trackID: "saved-hls", quality: "automatic")?.file.url.path == package.path, "disabled cache restores existing HLS packages")
        try require(!restored.isSavingEnabled && restored.writePermit(for: "new") == nil, "initial disabled preference applies before the first download")

        cache.setSavingEnabled(true)
        try require(cache.isSavingEnabled && !cache.canWrite(oldPermit) && !cache.canWrite(oldHLSPermit), "reenabling never restores pre-disable permits")
        do {
            _ = try cache.store(bytes, metadata: metadata("streaming", bytes.count), permit: oldPermit)
            throw Failure.assertion("old progressive completion bypassed the preference change")
        } catch is CancellationError {}
        do {
            _ = try cache.storeHLSPackage(at: package, metadata: hls, permit: oldHLSPermit)
            throw Failure.assertion("old HLS completion bypassed the preference change")
        } catch is CancellationError {}
        do {
            _ = try await active.complete()
            throw Failure.assertion("old download resumed saving after reenabling")
        } catch is CancellationError {}
        do {
            _ = try await startedDisabled.complete()
            throw Failure.assertion("download created while disabled gained permission retroactively")
        } catch is CancellationError {}
        let resumed = download("streaming", bytes: bytes, cache: cache, server: server)
        try require(try await resumed.complete().data() == bytes, "new downloads save normally after reenabling")
        let resumedPackage = root.appendingPathComponent("Library/resumed.movpkg")
        try FileManager.default.createDirectory(at: resumedPackage, withIntermediateDirectories: true)
        var resumedHLS = metadata("resumed-hls", 0)
        resumedHLS.delivery = "hls"
        let newHLSPermit = cache.writePermit(for: "resumed-hls")!
        _ = try cache.storeHLSPackage(at: resumedPackage, metadata: resumedHLS, permit: newHLSPermit)
        try require(cache.resource(trackID: "resumed-hls", quality: "automatic") != nil, "new HLS saves resume after reenabling")
    }

    static func nativePlayback(at directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("fixture.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = buffer.frameCapacity
            for frame in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![0][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 44_100)) * 0.25
            }
            try file.write(from: buffer)
        }
        let bytes = try Data(contentsOf: url)
        let server = MediaServer(bytes: bytes)
        let cache = PlaybackMediaCache(directory: directory.appendingPathComponent("cache"))
        let download = download("native", bytes: bytes, cache: cache, server: server)
        let loader = ProgressiveMediaResourceLoader(sourceURL: URL(string: "https://example.invalid/audio")!,
                                                     headers: [:], contentLength: Int64(bytes.count), mediaDownload: download)
        let asset = loader.makeAsset(mimeType: "audio/mp4")
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try require(tracks.count == 1, "AVFoundation loads the shared progressive asset")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output)
        try require(reader.startReading(), "native reader starts")
        try require(output.copyNextSampleBuffer() != nil, "native reader decodes streamed AAC")
        reader.cancelReading()
        loader.invalidate()
        let completed = try await download.complete()
        let offline = try AVAudioFile(forReading: completed.file.url)
        try require(offline.length > 0, "saved song decodes directly from its local file")
    }
}
