#if os(iOS)
import AVFoundation
import CoreMedia
import Darwin
import Foundation
import OSLog
import SourceSeparation

struct VocalMixMediaSource: Sendable {
    let sourceURL: URL
    let mimeType: String
    let headers: [String: String]
    let contentLength: Int64
    let duration: TimeInterval
    let cachedPrefix: Data?

    init(
        sourceURL: URL,
        mimeType: String,
        headers: [String: String],
        contentLength: Int64,
        duration: TimeInterval,
        cachedPrefix: Data? = nil
    ) {
        self.sourceURL = sourceURL
        self.mimeType = mimeType
        self.headers = headers
        self.contentLength = contentLength
        self.duration = duration
        self.cachedPrefix = cachedPrefix
    }
}

@MainActor
final class BufferedVocalMixPlayer {
    enum Event: Equatable, Sendable {
        case loadingModel(progress: Double, status: String)
        case buffering(bufferedSeconds: Double, targetSeconds: Double)
        case ready
        case finished
        case failed(message: String)
    }

    var eventHandler: ((Event) -> Void)?

    var currentTime: TimeInterval {
        let elapsed = Double(currentRenderedFrameCount()) / Self.sampleRate
        let time = playbackStartTime + elapsed
        guard sourceDuration > 0 else { return max(0, time) }
        return min(max(0, time), sourceDuration)
    }

    private(set) var isPlaying = false

    private static let sampleRate = 44_100.0
    private static let channelCount: AVAudioChannelCount = 2
    private static let chunkFrameCount = 12 * 44_100
    private static let overlapFrameCount = 2 * 44_100
    private static let stepFrameCount = chunkFrameCount - overlapFrameCount
    private static let targetLeadFrameCount = 20 * 44_100
    private static let maximumLeadFrameCount = 30 * 44_100

    private let audioEngine = AVAudioEngine()
    private let accompanimentNode = AVAudioPlayerNode()
    private let vocalNode = AVAudioPlayerNode()
    private let separator = VocalSeparationWorker()
    private let audioFormat: AVAudioFormat

    private var pipelineTask: Task<Void, Never>?
    private var activeDecoder: ProgressivePCMDecoder?
    private var generation: UInt64 = 0
    private var wantsPlayback = false
    private var reportsModelProgress = false
    private var hasBecomeReady = false
    private var pipelineFinished = false
    private var didReportFinished = false
    private var outstandingFrameCount = 0
    private var totalScheduledFrameCount: AVAudioFramePosition = 0
    private var renderedFrameOffset: AVAudioFramePosition = 0
    private var playbackNodeSampleTimeAnchor: AVAudioFramePosition = 0
    private var playbackStartTime: TimeInterval = 0
    private var sourceDuration: TimeInterval = 0

    init() {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: Self.channelCount,
            interleaved: false
        ) else {
            preconditionFailure("Unable to create the vocal-mix audio format.")
        }
        audioFormat = format

        audioEngine.attach(accompanimentNode)
        audioEngine.attach(vocalNode)
        audioEngine.connect(accompanimentNode, to: audioEngine.mainMixerNode, format: format)
        audioEngine.connect(vocalNode, to: audioEngine.mainMixerNode, format: format)
    }

    func prepare(
        source: VocalMixMediaSource,
        startTime: TimeInterval,
        vocalLevel: Float,
        masterVolume: Float,
        shouldPlay: Bool
    ) {
        stopInternal()

        guard VocalMixSupport.isAvailable else {
            eventHandler?(.failed(message: VocalMixSupport.unavailableReason))
            return
        }

        let preparationGeneration = generation
        playbackStartTime = Self.clampStartTime(startTime, duration: source.duration)
        sourceDuration = source.duration
        wantsPlayback = shouldPlay
        reportsModelProgress = true
        vocalNode.volume = Self.clampLevel(vocalLevel)
        audioEngine.mainMixerNode.outputVolume = Self.clampLevel(masterVolume)
        audioEngine.prepare()

        eventHandler?(.loadingModel(progress: 0, status: "Preparing vocal model…"))
        pipelineTask = Task { [weak self] in
            guard let self else { return }
            await self.runPipeline(
                source: source,
                generation: preparationGeneration
            )
        }
    }

    func play() {
        wantsPlayback = true
        guard hasBecomeReady, !isPlaying, !didReportFinished else { return }
        do {
            try startSynchronizedPlayback()
        } catch {
            fail(
                message: "Vocal-mix playback could not start: \(error.localizedDescription)",
                generation: generation
            )
        }
    }

    func pause() {
        wantsPlayback = false
        guard isPlaying else { return }
        let renderedFrameCount = currentRenderedFrameCount()
        accompanimentNode.pause()
        vocalNode.pause()
        renderedFrameOffset = renderedFrameCount
        playbackNodeSampleTimeAnchor = currentPlaybackNodeSampleTime() ?? 0
        isPlaying = false
    }

    func stop() {
        stopInternal()
    }

    func setVocalLevel(_ level: Float) {
        vocalNode.volume = Self.clampLevel(level)
    }

    func setVolume(_ volume: Float) {
        audioEngine.mainMixerNode.outputVolume = Self.clampLevel(volume)
    }

    private func runPipeline(
        source: VocalMixMediaSource,
        generation preparationGeneration: UInt64
    ) async {
        do {
            try await separator.loadModel { [weak self] progress, status in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.generation == preparationGeneration,
                          self.reportsModelProgress,
                          !Task.isCancelled else { return }
                    self.eventHandler?(.loadingModel(
                        progress: min(max(progress, 0), 1),
                        status: status
                    ))
                }
            }
            try Task.checkCancellation()
            guard generation == preparationGeneration else { return }
            reportsModelProgress = false

            let decoder = try await ProgressivePCMDecoder(
                source: source,
                startTime: playbackStartTime,
                outputSampleRate: Self.sampleRate
            )
            activeDecoder = decoder
            defer {
                Task { await decoder.cancel() }
                if generation == preparationGeneration {
                    activeDecoder = nil
                }
            }

            var originalTail: StereoSamples?
            var separatedTail: SeparatedStereoPair?
            var requestedFrameCount = Self.chunkFrameCount

            while true {
                try Task.checkCancellation()
                guard generation == preparationGeneration else { return }

                try await waitForBufferCapacity(
                    additionalFrameCount: requestedFrameCount == Self.chunkFrameCount
                        ? Self.stepFrameCount
                        : requestedFrameCount,
                    generation: preparationGeneration
                )

                let read = try await decoder.read(upTo: requestedFrameCount)
                try Task.checkCancellation()
                guard generation == preparationGeneration else { return }

                if read.samples.isEmpty {
                    if let separatedTail, !separatedTail.isEmpty {
                        try await waitForBufferCapacity(
                            additionalFrameCount: separatedTail.frameCount,
                            generation: preparationGeneration
                        )
                        try enqueue(separatedTail, generation: preparationGeneration)
                    }
                    finishBuffering(generation: preparationGeneration)
                    return
                }

                let rendered = try await separator.renderChunk(
                    originalPrefix: originalTail,
                    freshSamples: read.samples,
                    previousSeparatedTail: separatedTail,
                    isFinal: read.reachedEnd,
                    chunkFrameCount: Self.chunkFrameCount,
                    stepFrameCount: Self.stepFrameCount,
                    overlapFrameCount: Self.overlapFrameCount
                )
                try Task.checkCancellation()
                guard generation == preparationGeneration else { return }

                if !rendered.emission.isEmpty {
                    try await waitForBufferCapacity(
                        additionalFrameCount: rendered.emission.frameCount,
                        generation: preparationGeneration
                    )
                    try enqueue(rendered.emission, generation: preparationGeneration)
                }

                if read.reachedEnd {
                    finishBuffering(generation: preparationGeneration)
                    return
                }

                originalTail = rendered.originalTail
                separatedTail = rendered.separatedTail
                requestedFrameCount = Self.stepFrameCount
            }
        } catch is CancellationError {
            return
        } catch {
            fail(
                message: "Vocal separation failed: \(error.localizedDescription)",
                generation: preparationGeneration
            )
        }
    }

    private func waitForBufferCapacity(
        additionalFrameCount: Int,
        generation preparationGeneration: UInt64
    ) async throws {
        while outstandingFrameCount + additionalFrameCount > Self.maximumLeadFrameCount {
            try Task.checkCancellation()
            guard generation == preparationGeneration else { throw CancellationError() }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func enqueue(
        _ pair: SeparatedStereoPair,
        generation preparationGeneration: UInt64
    ) throws {
        guard generation == preparationGeneration else { throw CancellationError() }
        guard pair.frameCount > 0,
              pair.vocals.frameCount == pair.accompaniment.frameCount else {
            throw BufferedVocalMixError.invalidSeparatedAudio
        }

        let vocalBuffer = try makePCMBuffer(from: pair.vocals)
        let accompanimentBuffer = try makePCMBuffer(from: pair.accompaniment)
        let frameCount = pair.frameCount

        outstandingFrameCount += frameCount
        totalScheduledFrameCount += AVAudioFramePosition(frameCount)

        vocalNode.scheduleBuffer(vocalBuffer)
        accompanimentNode.scheduleBuffer(
            accompanimentBuffer,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduledBufferDidFinish(
                    frameCount: frameCount,
                    generation: preparationGeneration
                )
            }
        }

        if !hasBecomeReady {
            let bufferedSeconds = Double(outstandingFrameCount) / Self.sampleRate
            let targetSeconds = Double(Self.targetLeadFrameCount) / Self.sampleRate
            eventHandler?(.buffering(
                bufferedSeconds: min(bufferedSeconds, targetSeconds),
                targetSeconds: targetSeconds
            ))
            if outstandingFrameCount >= Self.targetLeadFrameCount {
                becomeReady(generation: preparationGeneration)
            }
        }
    }

    private func makePCMBuffer(from samples: StereoSamples) throws -> AVAudioPCMBuffer {
        guard samples.left.count == samples.right.count,
              samples.frameCount <= Int(AVAudioFrameCount.max),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: audioFormat,
                  frameCapacity: AVAudioFrameCount(samples.frameCount)
              ),
              let channels = buffer.floatChannelData else {
            throw BufferedVocalMixError.invalidSeparatedAudio
        }

        buffer.frameLength = AVAudioFrameCount(samples.frameCount)
        samples.left.withUnsafeBufferPointer { source in
            if let baseAddress = source.baseAddress {
                channels[0].update(from: baseAddress, count: source.count)
            }
        }
        samples.right.withUnsafeBufferPointer { source in
            if let baseAddress = source.baseAddress {
                channels[1].update(from: baseAddress, count: source.count)
            }
        }
        return buffer
    }

    private func finishBuffering(generation preparationGeneration: UInt64) {
        guard generation == preparationGeneration else { return }
        pipelineFinished = true
        if totalScheduledFrameCount == 0 {
            fail(message: "No audio was available to separate.", generation: preparationGeneration)
            return
        }
        if !hasBecomeReady {
            becomeReady(generation: preparationGeneration)
        }
    }

    private func becomeReady(generation preparationGeneration: UInt64) {
        guard generation == preparationGeneration, !hasBecomeReady else { return }
        hasBecomeReady = true
        if wantsPlayback {
            do {
                try startSynchronizedPlayback()
            } catch {
                fail(
                    message: "Vocal-mix playback could not start: \(error.localizedDescription)",
                    generation: preparationGeneration
                )
                return
            }
        }
        eventHandler?(.ready)
    }

    private func startSynchronizedPlayback() throws {
        guard outstandingFrameCount > 0 else {
            throw BufferedVocalMixError.noBufferedAudio
        }
        if !audioEngine.isRunning {
            try audioEngine.start()
        }

        let sharedStartTime = AVAudioTime(
            hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05)
        )
        playbackNodeSampleTimeAnchor = currentPlaybackNodeSampleTime() ?? 0
        accompanimentNode.play(at: sharedStartTime)
        vocalNode.play(at: sharedStartTime)
        isPlaying = true
    }

    private func scheduledBufferDidFinish(frameCount: Int, generation callbackGeneration: UInt64) {
        guard generation == callbackGeneration, !didReportFinished else { return }
        outstandingFrameCount = max(0, outstandingFrameCount - frameCount)

        guard outstandingFrameCount == 0, isPlaying else { return }
        if pipelineFinished {
            didReportFinished = true
            isPlaying = false
            renderedFrameOffset = totalScheduledFrameCount
            eventHandler?(.finished)
        } else {
            fail(
                message: "Vocal separation could not stay ahead of playback.",
                generation: callbackGeneration
            )
        }
    }

    private func currentRenderedFrameCount() -> AVAudioFramePosition {
        guard let nodeSampleTime = currentPlaybackNodeSampleTime() else {
            return renderedFrameOffset
        }
        if nodeSampleTime < playbackNodeSampleTimeAnchor {
            // Some routes restart the player-node timeline after play(at:).
            playbackNodeSampleTimeAnchor = 0
        }
        return min(
            totalScheduledFrameCount,
            renderedFrameOffset + max(nodeSampleTime - playbackNodeSampleTimeAnchor, 0)
        )
    }

    private func currentPlaybackNodeSampleTime() -> AVAudioFramePosition? {
        guard let renderTime = accompanimentNode.lastRenderTime,
              let playerTime = accompanimentNode.playerTime(forNodeTime: renderTime) else {
            return nil
        }
        return max(playerTime.sampleTime, 0)
    }

    private func fail(message: String, generation failureGeneration: UInt64) {
        guard generation == failureGeneration else { return }
        pipelineTask?.cancel()
        if let decoder = activeDecoder {
            decoder.requestCancellation()
            Task { await decoder.cancel() }
        }
        reportsModelProgress = false
        renderedFrameOffset = currentRenderedFrameCount()
        accompanimentNode.stop()
        vocalNode.stop()
        audioEngine.stop()
        isPlaying = false
        wantsPlayback = false
        eventHandler?(.failed(message: message))
    }

    private func stopInternal() {
        generation &+= 1
        pipelineTask?.cancel()
        pipelineTask = nil
        if let decoder = activeDecoder {
            decoder.requestCancellation()
            Task { await decoder.cancel() }
        }
        activeDecoder = nil

        accompanimentNode.stop()
        vocalNode.stop()
        audioEngine.stop()
        audioEngine.reset()

        wantsPlayback = false
        reportsModelProgress = false
        hasBecomeReady = false
        pipelineFinished = false
        didReportFinished = false
        isPlaying = false
        outstandingFrameCount = 0
        totalScheduledFrameCount = 0
        renderedFrameOffset = 0
        playbackNodeSampleTimeAnchor = 0
        playbackStartTime = 0
        sourceDuration = 0
    }

    private static func clampStartTime(_ startTime: TimeInterval, duration: TimeInterval) -> TimeInterval {
        guard startTime.isFinite else { return 0 }
        let nonnegativeStart = max(0, startTime)
        guard duration.isFinite, duration > 0 else { return nonnegativeStart }
        return min(nonnegativeStart, max(0, duration - 0.01))
    }

    private static func clampLevel(_ level: Float) -> Float {
        min(max(level.isFinite ? level : 1, 0), 1)
    }
}

private enum BufferedVocalMixError: LocalizedError {
    case invalidSource
    case noAudioTrack
    case cannotReadAudio
    case decoderFailed(String)
    case unsupportedPCMFormat
    case invalidSeparatedAudio
    case missingRequiredStems
    case noBufferedAudio

    var errorDescription: String? {
        switch self {
        case .invalidSource:
            "The progressive audio source is invalid."
        case .noAudioTrack:
            "The source does not contain an audio track."
        case .cannotReadAudio:
            "The audio decoder could not be configured."
        case .decoderFailed(let reason):
            "The audio decoder failed: \(reason)"
        case .unsupportedPCMFormat:
            "The decoder returned an unsupported PCM format."
        case .invalidSeparatedAudio:
            "The separated audio was malformed."
        case .missingRequiredStems:
            "The separation model did not return all required stems."
        case .noBufferedAudio:
            "No separated audio is buffered."
        }
    }
}

struct StereoSamples: Sendable {
    var left: [Float]
    var right: [Float]

    var frameCount: Int { min(left.count, right.count) }
    var isEmpty: Bool { frameCount == 0 }

    static let empty = StereoSamples(left: [], right: [])

    func prefix(_ count: Int) -> StereoSamples {
        let end = min(max(0, count), frameCount)
        return StereoSamples(
            left: Array(left[..<end]),
            right: Array(right[..<end])
        )
    }

    func slice(_ range: Range<Int>) -> StereoSamples {
        let lower = min(max(0, range.lowerBound), frameCount)
        let upper = min(max(lower, range.upperBound), frameCount)
        return StereoSamples(
            left: Array(left[lower..<upper]),
            right: Array(right[lower..<upper])
        )
    }
}

struct SeparatedStereoPair: Sendable {
    var vocals: StereoSamples
    var accompaniment: StereoSamples

    var frameCount: Int { min(vocals.frameCount, accompaniment.frameCount) }
    var isEmpty: Bool { frameCount == 0 }
}

private struct PCMRead: Sendable {
    let samples: StereoSamples
    let reachedEnd: Bool
}

private struct RenderedSeparationChunk: Sendable {
    let emission: SeparatedStereoPair
    let originalTail: StereoSamples?
    let separatedTail: SeparatedStereoPair?
}

private actor VocalSeparationWorker {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "InnerTubeMusic",
        category: "VocalMix"
    )

    private var separator: SourceSeparator?
    private var isLoadingModel = false

    func loadModel(progress: @escaping @Sendable (Double, String) -> Void) async throws {
        if separator != nil {
            progress(1, "Ready")
            return
        }

        while isLoadingModel {
            progress(0, "Waiting for vocal model…")
            try await Task.sleep(nanoseconds: 100_000_000)
            if separator != nil {
                progress(1, "Ready")
                return
            }
        }

        isLoadingModel = true
        do {
            let loadedSeparator = try await SourceSeparator.fromPretrained { value, status in
                progress(value, status)
            }
            separator = loadedSeparator
            isLoadingModel = false
        } catch {
            isLoadingModel = false
            throw error
        }
    }

    func renderChunk(
        originalPrefix: StereoSamples?,
        freshSamples: StereoSamples,
        previousSeparatedTail: SeparatedStereoPair?,
        isFinal: Bool,
        chunkFrameCount: Int,
        stepFrameCount: Int,
        overlapFrameCount: Int
    ) throws -> RenderedSeparationChunk {
        guard let separator else {
            throw BufferedVocalMixError.missingRequiredStems
        }

        var original = Self.join(originalPrefix, freshSamples)
        let validFrameCount = original.frameCount
        guard validFrameCount > 0 else {
            return RenderedSeparationChunk(
                emission: SeparatedStereoPair(vocals: .empty, accompaniment: .empty),
                originalTail: nil,
                separatedTail: nil
            )
        }

        if original.frameCount < chunkFrameCount {
            let paddingCount = chunkFrameCount - original.frameCount
            original.left.append(contentsOf: repeatElement(0, count: paddingCount))
            original.right.append(contentsOf: repeatElement(0, count: paddingCount))
        } else if original.frameCount > chunkFrameCount {
            original = original.prefix(chunkFrameCount)
        }

        let inferenceStartedAt = ProcessInfo.processInfo.systemUptime
        let stems = separator.separate(
            audio: [original.left, original.right],
            sampleRate: 44_100,
            targets: SeparationTarget.allCases,
            wiener: true
        )
        let inferenceDuration = ProcessInfo.processInfo.systemUptime - inferenceStartedAt

        guard stems[.vocals] != nil,
              let rawDrums = stems[.drums],
              let rawBass = stems[.bass],
              let rawOther = stems[.other] else {
            throw BufferedVocalMixError.missingRequiredStems
        }

        var completePair = try VocalMixStemComposer.compose(
            original: original.prefix(validFrameCount),
            drums: rawDrums,
            bass: rawBass,
            other: rawOther
        )
        let outputFrameCount = completePair.frameCount
        let trimmedOriginal = original.prefix(outputFrameCount)
        let emittedFrameCount = isFinal || outputFrameCount <= stepFrameCount
            ? outputFrameCount
            : stepFrameCount
        let analyzedDuration = Double(validFrameCount) / 44_100
        let emittedDuration = Double(emittedFrameCount) / 44_100
        let pipelineRealTimeFactor = inferenceDuration / max(emittedDuration, 0.001)
        Self.logger.info(
            "Four-stem vocal separation completed: analyzed=\(analyzedDuration, format: .fixed(precision: 2))s emitted=\(emittedDuration, format: .fixed(precision: 2))s processing=\(inferenceDuration, format: .fixed(precision: 2))s pipeline_rtf=\(pipelineRealTimeFactor, format: .fixed(precision: 3))"
        )

        if let previousSeparatedTail {
            Self.crossfade(
                previous: previousSeparatedTail,
                currentVocals: &completePair.vocals,
                currentAccompaniment: &completePair.accompaniment,
                maximumFrameCount: overlapFrameCount
            )
        }

        if isFinal || outputFrameCount <= stepFrameCount {
            return RenderedSeparationChunk(
                emission: completePair,
                originalTail: nil,
                separatedTail: nil
            )
        }

        let emissionEnd = min(stepFrameCount, outputFrameCount)
        return RenderedSeparationChunk(
            emission: SeparatedStereoPair(
                vocals: completePair.vocals.prefix(emissionEnd),
                accompaniment: completePair.accompaniment.prefix(emissionEnd)
            ),
            originalTail: trimmedOriginal.slice(emissionEnd..<outputFrameCount),
            separatedTail: SeparatedStereoPair(
                vocals: completePair.vocals.slice(emissionEnd..<outputFrameCount),
                accompaniment: completePair.accompaniment.slice(emissionEnd..<outputFrameCount)
            )
        )
    }

    private static func join(_ prefix: StereoSamples?, _ suffix: StereoSamples) -> StereoSamples {
        guard let prefix, !prefix.isEmpty else { return suffix }
        var left = prefix.left
        var right = prefix.right
        left.append(contentsOf: suffix.left)
        right.append(contentsOf: suffix.right)
        return StereoSamples(left: left, right: right)
    }

    private static func crossfade(
        previous: SeparatedStereoPair,
        currentVocals: inout StereoSamples,
        currentAccompaniment: inout StereoSamples,
        maximumFrameCount: Int
    ) {
        let count = min(
            maximumFrameCount,
            min(previous.frameCount, min(currentVocals.frameCount, currentAccompaniment.frameCount))
        )
        guard count > 0 else { return }

        for index in 0..<count {
            let position = count == 1 ? 1 : Double(index) / Double(count - 1)
            let incomingWeight = Float(0.5 - 0.5 * cos(.pi * position))
            let outgoingWeight = 1 - incomingWeight

            currentVocals.left[index] =
                previous.vocals.left[index] * outgoingWeight
                + currentVocals.left[index] * incomingWeight
            currentVocals.right[index] =
                previous.vocals.right[index] * outgoingWeight
                + currentVocals.right[index] * incomingWeight
            currentAccompaniment.left[index] =
                previous.accompaniment.left[index] * outgoingWeight
                + currentAccompaniment.left[index] * incomingWeight
            currentAccompaniment.right[index] =
                previous.accompaniment.right[index] * outgoingWeight
                + currentAccompaniment.right[index] * incomingWeight
        }
    }
}

enum VocalMixStemComposer {
    /// Builds the always-on backing track from the three non-vocal estimates.
    /// The adjustable path is the exact residual from the original mix, so
    /// accompaniment + residual always reconstructs the input at level 1.
    static func compose(
        original: StereoSamples,
        drums: [[Float]],
        bass: [[Float]],
        other: [[Float]]
    ) throws -> SeparatedStereoPair {
        guard drums.count >= 2, bass.count >= 2, other.count >= 2 else {
            throw BufferedVocalMixError.missingRequiredStems
        }

        let frameCount = [
            original.frameCount,
            drums[0].count,
            drums[1].count,
            bass[0].count,
            bass[1].count,
            other[0].count,
            other[1].count
        ].min() ?? 0
        guard frameCount > 0 else {
            throw BufferedVocalMixError.invalidSeparatedAudio
        }

        var residual = StereoSamples(
            left: [Float](repeating: 0, count: frameCount),
            right: [Float](repeating: 0, count: frameCount)
        )
        var accompaniment = StereoSamples(
            left: [Float](repeating: 0, count: frameCount),
            right: [Float](repeating: 0, count: frameCount)
        )

        for index in 0..<frameCount {
            let originalLeft = finiteSample(original.left[index])
            let originalRight = finiteSample(original.right[index])
            let accompanimentLeft = finiteSample(drums[0][index])
                + finiteSample(bass[0][index])
                + finiteSample(other[0][index])
            let accompanimentRight = finiteSample(drums[1][index])
                + finiteSample(bass[1][index])
                + finiteSample(other[1][index])

            accompaniment.left[index] = accompanimentLeft
            accompaniment.right[index] = accompanimentRight
            residual.left[index] = originalLeft - accompanimentLeft
            residual.right[index] = originalRight - accompanimentRight
        }

        return SeparatedStereoPair(
            vocals: residual,
            accompaniment: accompaniment
        )
    }

    private static func finiteSample(_ sample: Float) -> Float {
        sample.isFinite ? sample : 0
    }
}

private actor ProgressivePCMDecoder {
    private let resourceLoader: ProgressiveMediaResourceLoader
    private let asset: AVURLAsset
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let outputSampleRate: Double

    private var pendingLeft: [Float] = []
    private var pendingRight: [Float] = []
    private var pendingOffset = 0
    private var reachedEnd = false

    init(
        source: VocalMixMediaSource,
        startTime: TimeInterval,
        outputSampleRate: Double
    ) async throws {
        guard source.contentLength > 0 else {
            throw BufferedVocalMixError.invalidSource
        }

        let resourceLoader = ProgressiveMediaResourceLoader(
            sourceURL: source.sourceURL,
            headers: source.headers,
            contentLength: source.contentLength,
            cachedPrefix: source.cachedPrefix
        )
        let asset = resourceLoader.makeAsset(mimeType: source.mimeType)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = tracks.first else {
            resourceLoader.invalidate()
            throw BufferedVocalMixError.noAudioTrack
        }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: outputSampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            resourceLoader.invalidate()
            throw BufferedVocalMixError.cannotReadAudio
        }
        reader.add(output)

        let start = CMTime(seconds: max(0, startTime), preferredTimescale: 44_100)
        let duration = try await asset.load(.duration)
        if duration.isNumeric, duration > start {
            reader.timeRange = CMTimeRange(start: start, end: duration)
        } else if startTime > 0 {
            resourceLoader.invalidate()
            throw BufferedVocalMixError.invalidSource
        }

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "unknown error"
            resourceLoader.invalidate()
            throw BufferedVocalMixError.decoderFailed(reason)
        }

        self.resourceLoader = resourceLoader
        self.asset = asset
        self.reader = reader
        self.output = output
        self.outputSampleRate = outputSampleRate
    }

    func read(upTo requestedFrameCount: Int) throws -> PCMRead {
        guard requestedFrameCount > 0 else {
            return PCMRead(samples: .empty, reachedEnd: reachedEnd)
        }

        var left: [Float] = []
        var right: [Float] = []
        left.reserveCapacity(requestedFrameCount)
        right.reserveCapacity(requestedFrameCount)

        while left.count < requestedFrameCount {
            try Task.checkCancellation()

            if pendingOffset < pendingLeft.count, pendingOffset < pendingRight.count {
                let available = min(pendingLeft.count, pendingRight.count) - pendingOffset
                let count = min(available, requestedFrameCount - left.count)
                let end = pendingOffset + count
                left.append(contentsOf: pendingLeft[pendingOffset..<end])
                right.append(contentsOf: pendingRight[pendingOffset..<end])
                pendingOffset = end
                if pendingOffset >= min(pendingLeft.count, pendingRight.count) {
                    pendingLeft.removeAll(keepingCapacity: true)
                    pendingRight.removeAll(keepingCapacity: true)
                    pendingOffset = 0
                }
                continue
            }

            guard try loadNextSampleBuffer() else { break }
        }

        return PCMRead(
            samples: StereoSamples(left: left, right: right),
            reachedEnd: reachedEnd && pendingLeft.isEmpty && pendingRight.isEmpty
        )
    }

    func cancel() {
        reader.cancelReading()
        resourceLoader.invalidate()
        pendingLeft.removeAll(keepingCapacity: false)
        pendingRight.removeAll(keepingCapacity: false)
        pendingOffset = 0
        reachedEnd = true
    }

    nonisolated func requestCancellation() {
        // Invalidate the byte-range tasks without waiting to enter the actor. This
        // unblocks a synchronous copyNextSampleBuffer() that is waiting on I/O;
        // cancel() then clears the reader-owned state on the actor executor.
        resourceLoader.invalidate()
    }

    private func loadNextSampleBuffer() throws -> Bool {
        guard !reachedEnd else { return false }
        guard let sampleBuffer = output.copyNextSampleBuffer() else {
            reachedEnd = true
            switch reader.status {
            case .failed:
                throw BufferedVocalMixError.decoderFailed(
                    reader.error?.localizedDescription ?? "unknown error"
                )
            case .cancelled:
                throw CancellationError()
            case .unknown, .reading, .completed:
                return false
            @unknown default:
                return false
            }
        }

        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(
                  formatDescription
              )?.pointee,
              streamDescription.mFormatID == kAudioFormatLinearPCM,
              streamDescription.mChannelsPerFrame > 0,
              abs(streamDescription.mSampleRate - outputSampleRate) < 1,
              streamDescription.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              streamDescription.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw BufferedVocalMixError.unsupportedPCMFormat
        }

        let channelCount = Int(streamDescription.mChannelsPerFrame)
        let byteCount = CMBlockBufferGetDataLength(blockBuffer)
        let floatCount = byteCount / MemoryLayout<Float>.size
        let frameCount = min(
            CMSampleBufferGetNumSamples(sampleBuffer),
            floatCount / channelCount
        )
        guard frameCount > 0 else { return true }

        var interleaved = [Float](repeating: 0, count: frameCount * channelCount)
        let copyStatus = interleaved.withUnsafeMutableBytes { destination in
            guard let baseAddress = destination.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: destination.count,
                destination: baseAddress
            )
        }
        guard copyStatus == noErr else {
            throw BufferedVocalMixError.decoderFailed("PCM copy failed (\(copyStatus))")
        }

        pendingLeft.reserveCapacity(frameCount)
        pendingRight.reserveCapacity(frameCount)
        if channelCount == 1 {
            pendingLeft.append(contentsOf: interleaved)
            pendingRight.append(contentsOf: interleaved)
        } else {
            for frame in 0..<frameCount {
                let offset = frame * channelCount
                pendingLeft.append(interleaved[offset])
                pendingRight.append(interleaved[offset + 1])
            }
        }
        return true
    }
}
#endif
