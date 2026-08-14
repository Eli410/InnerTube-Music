#if os(iOS)
import XCTest
@testable import InnerTubeMusic

final class VocalMixStemComposerTests: XCTestCase {
    func testVocalMixAvailabilityMatchesMLXPlatformSupport() {
#if targetEnvironment(simulator)
        XCTAssertFalse(VocalMixSupport.isAvailable)
        XCTAssertEqual(VocalMixSupport.inactivePhase, .unavailable)
#else
        XCTAssertTrue(VocalMixSupport.isAvailable)
        XCTAssertEqual(VocalMixSupport.inactivePhase, .idle)
#endif
    }

#if targetEnvironment(simulator)
    @MainActor
    func testRendererRejectsSimulatorBeforeStartingMLX() {
        let renderer = BufferedVocalMixPlayer()
        var receivedEvents: [BufferedVocalMixPlayer.Event] = []
        renderer.eventHandler = { receivedEvents.append($0) }

        renderer.prepare(
            source: VocalMixMediaSource(
                sourceURL: URL(string: "https://example.com/audio.m4a")!,
                mimeType: "audio/mp4",
                headers: [:],
                contentLength: 1,
                duration: 1
            ),
            startTime: 0,
            vocalLevel: 0.15,
            masterVolume: 1,
            shouldPlay: false
        )

        XCTAssertEqual(
            receivedEvents,
            [.failed(message: VocalMixSupport.unavailableReason)]
        )
        XCTAssertFalse(renderer.isPlaying)
    }
#endif

    func testNonVocalStemsFormAccompanimentAndResidualReconstructsOriginal() throws {
        let original = StereoSamples(
            left: [0.8, -0.4, 0.25],
            right: [0.6, -0.2, -0.5]
        )
        let pair = try VocalMixStemComposer.compose(
            original: original,
            drums: [[0.1, 0.1, -0.1], [0.2, 0.0, -0.1]],
            bass: [[0.2, -0.1, 0.05], [0.1, -0.1, -0.15]],
            other: [[0.1, -0.05, 0.1], [0.05, 0.05, -0.05]]
        )

        let expectedLeft: [Float] = [0.4, -0.05, 0.05]
        let expectedRight: [Float] = [0.35, -0.05, -0.3]
        for index in 0..<pair.frameCount {
            XCTAssertEqual(
                pair.accompaniment.left[index],
                expectedLeft[index],
                accuracy: 0.000_001
            )
            XCTAssertEqual(
                pair.accompaniment.right[index],
                expectedRight[index],
                accuracy: 0.000_001
            )
            XCTAssertEqual(
                pair.accompaniment.left[index] + pair.vocals.left[index],
                original.left[index],
                accuracy: 0.000_001
            )
            XCTAssertEqual(
                pair.accompaniment.right[index] + pair.vocals.right[index],
                original.right[index],
                accuracy: 0.000_001
            )
        }
    }

    func testCompositionUsesShortestValidStemAndSanitizesNonFiniteSamples() throws {
        let pair = try VocalMixStemComposer.compose(
            original: StereoSamples(left: [0.5, .nan], right: [0.4, .infinity]),
            drums: [[0.1, .nan], [0.1, 0.2]],
            bass: [[0.1, 0.2], [0.1, -.infinity]],
            other: [[0.1, 0.2, 0.3], [0.1, 0.2, 0.3]]
        )

        XCTAssertEqual(pair.frameCount, 2)
        for channel in [
            pair.accompaniment.left,
            pair.accompaniment.right,
            pair.vocals.left,
            pair.vocals.right
        ] {
            XCTAssertTrue(channel.allSatisfy(\.isFinite))
        }
    }
}
#endif
