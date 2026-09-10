import XCTest
@testable import InnerTubeMusic

@MainActor
final class EqualizerPlaybackTests: XCTestCase {
    func testAutomaticPrioritizesCompatibleStreamsWithoutChangingClientPriority() {
        let streams = [
            stream("hls-preferred", .hls, 256_000),
            stream("progressive-preferred", .progressive, 128_000),
            stream("hls-backup", .hls, 64_000),
            stream("progressive-backup", .progressive, 256_000)
        ]

        XCTAssertEqual(
            orderedIDs(streams, quality: .automatic),
            ["progressive-preferred", "progressive-backup", "hls-preferred", "hls-backup"]
        )
    }

    func testHighQualityRanksBitrateWithinCompatibleAndFallbackStreams() {
        let streams = [
            stream("hls-medium", .hls, 192_000),
            stream("progressive-low", .progressive, 64_000),
            stream("hls-high", .hls, 320_000),
            stream("progressive-high", .progressive, 256_000),
            stream("progressive-medium", .progressive, 128_000)
        ]

        XCTAssertEqual(
            orderedIDs(streams, quality: .high),
            ["progressive-high", "progressive-medium", "progressive-low", "hls-high", "hls-medium"]
        )
    }

    func testDataSaverRetainsLowestBitratePreferenceWhenEqualizerIsEnabled() {
        let streams = [
            stream("hls-low", .hls, 32_000),
            stream("progressive-high", .progressive, 256_000),
            stream("hls-high", .hls, 192_000),
            stream("progressive-low", .progressive, 64_000),
            stream("progressive-medium", .progressive, 128_000)
        ]

        XCTAssertEqual(
            orderedIDs(streams, quality: .dataSaver),
            ["progressive-low", "progressive-medium", "progressive-high", "hls-low", "hls-high"]
        )
    }

    func testDisabledEqualizerRetainsGlobalQualityPreferenceAcrossDeliveryTypes() {
        let streams = [
            stream("hls-high", .hls, 256_000),
            stream("progressive-low", .progressive, 64_000),
            stream("hls-low", .hls, 32_000),
            stream("progressive-high", .progressive, 128_000)
        ]

        XCTAssertEqual(
            orderedIDs(streams, quality: .automatic, enabled: false),
            ["hls-high", "progressive-low", "hls-low", "progressive-high"]
        )
        XCTAssertEqual(
            orderedIDs(streams, quality: .high, enabled: false),
            ["hls-high", "progressive-high", "progressive-low", "hls-low"]
        )
        XCTAssertEqual(
            orderedIDs(streams, quality: .dataSaver, enabled: false),
            ["hls-low", "progressive-low", "progressive-high", "hls-high"]
        )
    }

    func testHLSOnlySongRetainsPlaybackFallbackAtEveryQuality() {
        let streams = [
            stream("hls-medium", .hls, 128_000),
            stream("hls-high", .hls, 256_000),
            stream("hls-low", .hls, 64_000)
        ]

        XCTAssertEqual(orderedIDs(streams, quality: .automatic), ["hls-medium", "hls-high", "hls-low"])
        XCTAssertEqual(orderedIDs(streams, quality: .high), ["hls-high", "hls-medium", "hls-low"])
        XCTAssertEqual(orderedIDs(streams, quality: .dataSaver), ["hls-low", "hls-medium", "hls-high"])
    }

    func testUnknownBitratesRemainBehindKnownPeersAndTiesPreserveClientPriority() {
        let streams = [
            stream("hls-unknown", .hls, 0),
            stream("progressive-unknown", .progressive, 0),
            stream("hls-known", .hls, 320_000),
            stream("progressive-first", .progressive, 128_000),
            stream("progressive-invalid", .progressive, -1),
            stream("progressive-second", .progressive, 128_000)
        ]
        let expected = [
            "progressive-first", "progressive-second", "progressive-unknown", "progressive-invalid",
            "hls-known", "hls-unknown"
        ]

        XCTAssertEqual(orderedIDs(streams, quality: .high), expected)
        XCTAssertEqual(orderedIDs(streams, quality: .dataSaver), expected)
    }

    func testEmptyResolutionDoesNotInventCandidates() {
        for quality in AudioQualityPreference.allCases {
            XCTAssertTrue(orderedIDs([], quality: quality).isEmpty)
            XCTAssertTrue(orderedIDs([], quality: quality, enabled: false).isEmpty)
        }
    }

    private func orderedIDs(
        _ streams: [AudioStream],
        quality: AudioQualityPreference,
        enabled: Bool = true
    ) -> [String] {
        PlayerStore.equalizerOrderedStreams(streams, quality: quality, equalizerEnabled: enabled).map(\.url)
    }

    private func stream(_ name: String, _ delivery: AudioStream.Delivery, _ bitrate: Int) -> AudioStream {
        AudioStream(
            url: name,
            mimeType: delivery == .progressive ? "audio/mp4" : "application/x-mpegURL",
            bitrate: bitrate,
            delivery: delivery,
            client: "Tests",
            userAgent: "Tests",
            duration: 180,
            loudnessDb: nil
        )
    }
}
