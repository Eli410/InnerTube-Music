import AVFoundation
import Foundation

/// Native HLS downloads share their AVURLAsset with the player. The system
/// manages package storage and resumes background jobs across app launches.
@MainActor
final class PlaybackHLSCache: NSObject, AVAssetDownloadDelegate {
    static let shared = PlaybackHLSCache()
    static let sessionIdentifier = "com.eli.innertubemusic.audio-cache.hls"

    private struct Job: Codable {
        let metadata: PlaybackMediaCache.Metadata
        var packageURL: URL?
    }

    private let cache = PlaybackMediaCache.shared
    private let journalURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("InnerTubeMusic/HLSDownloads.json")
    private var jobs: [Int: Job] = [:]
    private var tasks: [String: AVAssetDownloadTask] = [:]
    private var writePermits: [Int: PlaybackMediaCache.WritePermit] = [:]
    private var backgroundCompletion: (() -> Void)?
    private lazy var session: AVAssetDownloadURLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.isDiscretionary = false
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return AVAssetDownloadURLSession(configuration: configuration, assetDownloadDelegate: self, delegateQueue: .main)
    }()

    private override init() {
        super.init()
        // Background-session relaunches can restore downloads before the player
        // exists, so apply the persisted preference before issuing any permits.
        cache.setSavingEnabled(AppSettingsStore.storedSongCachingEnabled())
        if let data = try? Data(contentsOf: journalURL),
           let jobs = try? JSONDecoder().decode([Int: Job].self, from: data) {
            self.jobs = jobs
        }
        for (id, job) in jobs {
            writePermits[id] = cache.writePermit(for: job.metadata.trackID)
            cache.trackPackageDownload(job.packageURL, taskID: id)
        }
        if !cache.isSavingEnabled { cancelDownloads() }
        session.getAllTasks { [weak self] restoredTasks in
            Task { @MainActor in
                guard let self else { return }
                for case let task as AVAssetDownloadTask in restoredTasks {
                    guard let job = self.jobs[task.taskIdentifier],
                          let permit = self.writePermits[task.taskIdentifier],
                          self.cache.canWrite(permit) else {
                        task.cancel()
                        continue
                    }
                    let key = PlaybackMediaCache.key(trackID: job.metadata.trackID, quality: job.metadata.quality)
                    if let existing = self.tasks[key], existing !== task {
                        task.cancel()
                    } else {
                        self.tasks[key] = task
                        task.resume()
                    }
                }
            }
        }
    }

    func asset(
        url: URL, headers: [String: String], title: String,
        metadata: PlaybackMediaCache.Metadata
    ) -> AVURLAsset {
        if let resource = cache.resource(trackID: metadata.trackID, quality: metadata.quality),
           resource.metadata.delivery == "hls" {
            return AVURLAsset(url: resource.file.url)
        }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        guard let permit = cache.writePermit(for: metadata.trackID) else { return asset }
        let key = PlaybackMediaCache.key(trackID: metadata.trackID, quality: metadata.quality)
        if let task = tasks[key] {
            if task.urlAsset.url == url { return task.urlAsset }
            // Resolution may have refreshed an expired or rejected signed URL.
            task.cancel()
            tasks[key] = nil
        }
        let options: [String: Any] = metadata.quality == "dataSaver"
            ? [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: 1] : [:]
        guard let task = session.makeAssetDownloadTask(
            asset: asset, assetTitle: title, assetArtworkData: nil, options: options
        ) else { return asset }
        jobs[task.taskIdentifier] = Job(metadata: metadata)
        do {
            try saveJournal()
        } catch {
            jobs[task.taskIdentifier] = nil
            task.cancel()
            AppErrorReporter.record(error, source: "Playback Cache", message: "Unable to save HLS download state.")
            return asset
        }
        tasks[key] = task
        writePermits[task.taskIdentifier] = permit
        task.resume()
        return task.urlAsset
    }

    func cancelDownloads(trackIDs: Set<String>? = nil) {
        for (key, task) in tasks {
            guard let job = jobs[task.taskIdentifier], trackIDs == nil || trackIDs!.contains(job.metadata.trackID) else { continue }
            writePermits[task.taskIdentifier] = nil
            task.cancel()
            tasks[key] = nil
        }
        // Restored jobs may still be waiting for getAllTasks; revoke them too.
        for id in Array(jobs.keys) {
            guard let job = jobs[id], trackIDs == nil || trackIDs!.contains(job.metadata.trackID) else { continue }
            writePermits[id] = nil
            if let location = job.packageURL { try? FileManager.default.removeItem(at: location) }
            cache.trackPackageDownload(nil, taskID: id)
            jobs[id] = nil
        }
        persistJournal()
    }

    func handleBackgroundEvents(completion: @escaping () -> Void) {
        backgroundCompletion = completion
        _ = session
    }

    nonisolated func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        MainActor.assumeIsolated {
            guard jobs[assetDownloadTask.taskIdentifier] != nil else {
                try? FileManager.default.removeItem(at: location)
                return
            }
            jobs[assetDownloadTask.taskIdentifier]?.packageURL = location
            cache.trackPackageDownload(location, taskID: assetDownloadTask.taskIdentifier)
            persistJournal()
        }
    }

    @available(iOS 18.0, *)
    nonisolated func urlSession(
        _ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL
    ) {
        urlSession(session, assetDownloadTask: assetDownloadTask, didFinishDownloadingTo: location)
    }

    nonisolated func urlSession(
        _ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        NotificationCenter.default.post(name: PlaybackMediaCache.didChange, object: nil)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let job = jobs.removeValue(forKey: task.taskIdentifier) else { return }
            let permit = writePermits.removeValue(forKey: task.taskIdentifier)
            defer { cache.trackPackageDownload(nil, taskID: task.taskIdentifier) }
            let key = PlaybackMediaCache.key(trackID: job.metadata.trackID, quality: job.metadata.quality)
            if tasks[key]?.taskIdentifier == task.taskIdentifier { tasks[key] = nil }
            do {
                if let error { throw error }
                guard let permit, cache.canWrite(permit) else { throw CancellationError() }
                guard let location = job.packageURL else { throw URLError(.fileDoesNotExist) }
                _ = try cache.storeHLSPackage(at: location, metadata: job.metadata, permit: permit)
            } catch {
                if let location = job.packageURL { try? FileManager.default.removeItem(at: location) }
                if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                    AppErrorReporter.record(error, source: "Playback Cache", message: "Unable to finish saving HLS audio.")
                }
            }
            persistJournal()
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }

    private func saveJournal() throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: journalURL, options: .atomic)
    }

    private func persistJournal() {
        do { try saveJournal() } catch {
            AppErrorReporter.record(error, source: "Playback Cache", message: "Unable to update HLS download state.")
        }
    }
}
