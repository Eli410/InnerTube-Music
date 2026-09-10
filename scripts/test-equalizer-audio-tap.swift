import AVFoundation
import Foundation

@main
struct EqualizerAudioTapTests {
    enum Failure: Error { case assertion(String) }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.assertion(message) }
    }

    static func main() async {
        do {
            try await run()
        } catch {
            fputs("Equalizer audio tap tests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("InnerTubeEqualizerTap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")
        try writeTone(to: url, frequency: 1_000)
        let processor = EqualizerAudioProcessor()
        let flat = Array(repeating: NSNumber(value: 0), count: 3)
        var boosted = flat
        boosted[1] = 6
        processor.update(enabled: true, bandGains: boosted, preamp: 0)
        let gain = try await render(url: url, processor: processor, expectedBypass: false)
        try require(abs(gain - 6) < 0.05, "audio tap applies the requested 1 kHz gain: \(gain)")
        processor.update(enabled: false, bandGains: boosted, preamp: 12)
        let bypassGain = try await render(url: url, processor: processor, expectedBypass: true)
        try require(abs(bypassGain) < 0.0001, "disabled tap returns unchanged source samples")
        processor.update(enabled: true, bandGains: boosted, preamp: 0)
        let liveGain = try await render(url: url, processor: processor, expectedBypass: false,
            liveParameters: (boosted, -6))
        try require(abs(liveGain) < 0.05, "a live gain update reaches an already attached tap: \(liveGain)")

        // Keep the middle control fixed while changing each shelf on the active
        // tap; no new audio mix or player item should be needed for tone edits.
        for (band, frequency) in [(0, 40.0), (2, 16_000.0)] {
            let shelfURL = directory.appendingPathComponent("shelf-\(band).wav")
            try writeTone(to: shelfURL, frequency: frequency)
            var shelf = flat
            shelf[band] = 6
            processor.update(enabled: true, bandGains: shelf, preamp: 0)
            let shelfGain = try await render(url: shelfURL, processor: processor, expectedBypass: false,
                frequency: frequency)
            try require(abs(shelfGain - 6) < 0.05, "shelf \(band) boosts its tone range: \(shelfGain)")
            shelf[band] = -6
            let editedGain = try await render(url: shelfURL, processor: processor, expectedBypass: false,
                frequency: frequency, liveParameters: (shelf, 0))
            try require(abs(editedGain + 6) < 0.05,
                "live shelf \(band) edit applies while middle stays unchanged: \(editedGain)")
        }
        let replacementURL = directory.appendingPathComponent("replacement.wav")
        try FileManager.default.copyItem(at: url, to: replacementURL)
        try await testPausedItemReplacement(originalURL: url, replacementURL: replacementURL)
        print("Equalizer audio tap tests passed: real AVAssetReader processing, bass/middle/treble gain, live shelf edits, stereo balance, exact disabled bypass, and paused AVQueuePlayer replacement/restore/seek primitives.")
    }

    static func writeTone(to url: URL, frequency: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        // Long enough that the offline reader cannot pre-render the entire file
        // before the test updates an already active tap.
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000)!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            let sample = Float(0.01 * sin(2 * Double.pi * frequency * Double(frame) / 48_000))
            buffer.floatChannelData![0][frame] = sample
            buffer.floatChannelData![1][frame] = sample * 0.25
        }
        // Finish the file before AVAsset reads it; no audio output device is used.
        do {
            var fileSettings = format.settings
            fileSettings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: fileSettings)
            try file.write(from: buffer)
        }
    }

    static func render(url: URL, processor: EqualizerAudioProcessor, expectedBypass: Bool,
                       frequency: Double = 1_000,
                       liveParameters: (bands: [NSNumber], preamp: Double)? = nil) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try require(tracks.count == 1, "test file contains one audio track")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        output.audioMix = processor.makeAudioMix(for: tracks[0])
        try require(output.audioMix != nil, "a tap mix was created")
        reader.add(output)
        try require(reader.startReading(), "offline reader starts: \(String(describing: reader.error))")
        var framesRead = 0
        var inputEnergy = 0.0
        var outputEnergy = 0.0
        var sawPreparedTap = false
        var appliedUpdate = false
        while let sampleBuffer = output.copyNextSampleBuffer() {
            if let liveParameters, !appliedUpdate, framesRead > 0 {
                processor.update(enabled: true, bandGains: liveParameters.bands, preamp: liveParameters.preamp)
                appliedUpdate = true
            }
            sawPreparedTap = sawPreparedTap || processor.hasPreparedAudio
            try require(!processor.hasUnsupportedAudioFormat, "native PCM format is supported")
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                throw Failure.assertion("reader returns interleaved PCM block")
            }
            var pointer: UnsafeMutablePointer<Int8>?
            var length = 0
            let status = CMBlockBufferGetDataPointer(block, atOffset: 0,
                lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
            try require(status == noErr && pointer != nil, "PCM block is readable")
            let count = CMSampleBufferGetNumSamples(sampleBuffer)
            try require(length >= count * MemoryLayout<Float>.size * 2, "PCM block has all frames")
            let samples = UnsafeRawPointer(pointer!).assumingMemoryBound(to: Float.self)
            for index in 0..<count {
                let frame = framesRead + index
                let input = Float(0.01 * sin(2 * Double.pi * frequency * Double(frame) / 48_000))
                let left = samples[index * 2]
                let right = samples[index * 2 + 1]
                if expectedBypass {
                    try require(left.bitPattern == input.bitPattern, "disabled bypass preserves Float32 bits")
                }
                try require(abs(right - left * 0.25) < 1e-7, "tap preserves stereo balance")
                if frame >= (liveParameters != nil ? 360_000 : 24_000) {
                    inputEnergy += Double(input) * Double(input)
                    outputEnergy += Double(left) * Double(left)
                }
            }
            framesRead += count
        }
        try require(reader.status == .completed, "offline render finishes: \(String(describing: reader.error))")
        try require(framesRead == 480_000, "tap returns every source frame")
        try require(liveParameters == nil || appliedUpdate, "live update occurred after rendering began")
        try require(sawPreparedTap, "MediaToolbox invoked the tap")
        return 10 * log10(outputEnergy / inputEnergy)
    }

    /// Exercises AVFoundation's native primitives, not PlayerStore transaction or
    /// HLS/network races. The player is muted, volume zero, and never told to play.
    @MainActor
    static func testPausedItemReplacement(originalURL: URL, replacementURL: URL) async throws {
        let originalAsset = AVURLAsset(url: originalURL)
        let replacementAsset = AVURLAsset(url: replacementURL)
        let replacementTracks = try await replacementAsset.loadTracks(withMediaType: .audio)
        try require(replacementTracks.count == 1, "replacement fixture contains one audio track")
        let original = AVPlayerItem(asset: originalAsset)
        let replacement = AVPlayerItem(asset: replacementAsset)
        let processor = EqualizerAudioProcessor()
        var bands = Array(repeating: NSNumber(value: 0), count: 3)
        bands[1] = 6
        processor.update(enabled: true, bandGains: bands, preamp: 0)
        replacement.audioMix = processor.makeAudioMix(for: replacementTracks[0])
        try require(replacement.audioMix != nil, "replacement has a native tap attached")

        let player = AVQueuePlayer()
        player.isMuted = true
        player.volume = 0
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        player.pause()
        defer {
            player.pause()
            player.removeAllItems()
        }
        try installOnlyItem(original, in: player)
        try await waitUntilReady(original)
        let initialSeek = NativeSeek(player: player, position: 2.5)
        try require(try await initialSeek.value(), "original exact seek completes")
        try requirePaused(player, at: 2.5, message: "original exact seek")
        let latestPosition = player.currentTime().seconds

        // Retaining the original makes rollback possible after replacement.
        // Exercise the app's actual commit/rollback primitive on AVQueuePlayer.
        let retainedOriginal = player.currentItem!
        player.replaceCurrentItem(with: replacement)
        try await waitUntilReady(replacement)
        let replacementSeek = NativeSeek(player: player, position: latestPosition)
        try require(try await replacementSeek.value(), "replacement exact seek completes")
        try require(player.currentItem === replacement, "replacement owns the queue")
        try requirePaused(player, at: latestPosition, message: "replacement preserves paused position")

        player.replaceCurrentItem(with: retainedOriginal)
        try await waitUntilReady(retainedOriginal)
        let restoredSeek = NativeSeek(player: player, position: latestPosition)
        try require(try await restoredSeek.value(), "retained original can seek after reinsertion")
        try require(player.currentItem === original, "restored original owns the queue")
        try requirePaused(player, at: latestPosition, message: "restoration preserves paused position")

        // Submit both seeks synchronously before yielding. AVFoundation may
        // finish the first before the second is submitted; only the latest seek
        // must finish successfully and determine the final position.
        let earlierSeek = NativeSeek(player: player, position: 1.25)
        let latestSeek = NativeSeek(player: player, position: 4.75)
        _ = try await earlierSeek.value()
        try require(try await latestSeek.value(), "latest superseding seek completes")
        try requirePaused(player, at: 4.75, message: "latest seek determines final native position")
        try require(player.items().count == 1, "replacement and restore leave exactly one queue item")
    }

    @MainActor
    static func installOnlyItem(_ item: AVPlayerItem, in player: AVQueuePlayer) throws {
        player.removeAllItems()
        try require(player.canInsert(item, after: nil), "AVQueuePlayer accepts the retained/prepared item")
        player.insert(item, after: nil)
    }

    @MainActor
    static func requirePaused(_ player: AVQueuePlayer, at position: Double, message: String) throws {
        try require(player.rate == 0 && player.timeControlStatus == .paused, "\(message): playback stays paused")
        try require(player.isMuted && player.volume == 0, "\(message): output stays muted")
        let actual = player.currentTime().seconds
        try require(actual.isFinite && abs(actual - position) < 0.01,
            "\(message): expected \(position), received \(actual)")
    }

    @MainActor
    static func waitUntilReady(_ item: AVPlayerItem) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while item.status == .unknown && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try require(item.status == .readyToPlay,
            "local item becomes ready within five seconds: \(String(describing: item.error))")
    }

    @MainActor
    final class NativeSeek {
        private var result: Result<Bool, Error>?
        private var continuation: CheckedContinuation<Bool, Error>?
        private var timeout: Task<Void, Never>?

        init(player: AVQueuePlayer, position: Double) {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                Task { @MainActor [weak self] in
                    self?.finish(.success(finished))
                }
            }
            timeout = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } catch { return }
                self?.finish(.failure(Failure.assertion("timed out waiting five seconds for native seek callback")))
            }
        }

        func value() async throws -> Bool {
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
        }

        private func finish(_ result: Result<Bool, Error>) {
            guard self.result == nil else { return }
            self.result = result
            timeout?.cancel()
            timeout = nil
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
