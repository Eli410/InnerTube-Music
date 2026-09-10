import XCTest
@testable import InnerTubeMusic

final class WatchCompanionProtocolTests: XCTestCase {
    func testCommandMessageRoundTripPreservesTheRequest() throws {
        let command = WatchCompanionCommand(
            kind: .playMixTrack,
            mixKind: .rotation,
            trackID: "track-42",
            id: UUID(uuidString: "26B1C003-F011-42F0-92A6-1F3117EF9D67")!
        )

        let message = try WatchCompanionProtocol.message(
            command,
            key: WatchCompanionProtocol.commandKey
        )
        let decoded = try WatchCompanionProtocol.value(
            WatchCompanionCommand.self,
            from: message,
            key: WatchCompanionProtocol.commandKey
        )

        XCTAssertEqual(decoded, command)
    }

    func testStateMessageRoundTripContainsNoRemoteArtworkLocation() throws {
        let state = WatchCompanionState(
            version: WatchCompanionProtocol.version,
            phoneProcessID: UUID(uuidString: "3A16E641-C652-4DCB-A4AA-4FC821D40F4C")!,
            phoneProcessGeneration: 11,
            sequence: 7,
            canControlPlayback: true,
            track: WatchCompanionTrack(
                id: "nightcall",
                title: "Nightcall",
                artist: "Kavinsky",
                album: "OutRun",
                duration: 257
            ),
            artworkData: Data([0xFF, 0xD8, 0xFF]),
            playback: WatchCompanionPlayback(
                trackID: "nightcall",
                status: .playing,
                elapsed: 12,
                duration: 257,
                sampledAt: Date(timeIntervalSinceReferenceDate: 1_000)
            ),
            mixes: [],
            errorMessage: nil
        )

        let data = try JSONEncoder().encode(state)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("artworkURL"))
        XCTAssertFalse(text.contains("http://"))
        XCTAssertFalse(text.contains("https://"))
        let decoded = try JSONDecoder().decode(WatchCompanionState.self, from: data)
        XCTAssertEqual(decoded.artworkData, state.artworkData)
        XCTAssertEqual(decoded, state)
    }

    func testSearchQueryIsNormalizedAndBoundedBeforePhoneDelivery() {
        XCTAssertEqual(
            WatchCompanionProtocol.normalizedSearchQuery("  Nightcall\n  Kavinsky  "),
            "Nightcall Kavinsky"
        )
        XCTAssertNil(WatchCompanionProtocol.normalizedSearchQuery(" \n\t "))
        XCTAssertEqual(
            WatchCompanionProtocol.normalizedSearchQuery(String(repeating: "a", count: 250))?.count,
            WatchCompanionProtocol.maximumQueryLength
        )
    }

    func testHomePlanMatchesCarPlayOrdering() {
        XCTAssertEqual(
            WatchCompanionHomePlan.orderedKinds(
                rotationCount: 0,
                recentCount: 4,
                favoriteCount: 3,
                familiarCount: 2,
                discoveryCount: 1
            ),
            [.favorites, .familiar]
        )
        XCTAssertEqual(
            WatchCompanionHomePlan.orderedKinds(
                rotationCount: 5,
                recentCount: 4,
                favoriteCount: 3,
                familiarCount: 2,
                discoveryCount: 1
            ),
            [.familiar, .rotation, .recent, .discovery]
        )
    }

    func testMixPlaybackContextsPreserveRotationOrigin() {
        XCTAssertEqual(
            WatchCompanionController.preferenceContext(for: .rotation),
            .rotation
        )
        XCTAssertEqual(
            WatchCompanionController.preferenceContext(for: .familiar),
            .homeGenerated
        )
        XCTAssertEqual(
            WatchCompanionController.preferenceContext(for: .favorites),
            .intentional
        )
    }

    func testPlaybackAnchorAdvancesOnlyWhilePlayingAndClampsToDuration() {
        let sampledAt = Date(timeIntervalSinceReferenceDate: 500)
        let playing = WatchCompanionPlayback(
            trackID: "track",
            status: .playing,
            elapsed: 8,
            duration: 10,
            sampledAt: sampledAt
        )
        let paused = WatchCompanionPlayback(
            trackID: "track",
            status: .paused,
            elapsed: 8,
            duration: 10,
            sampledAt: sampledAt
        )

        XCTAssertEqual(playing.elapsed(at: sampledAt.addingTimeInterval(1)), 9)
        XCTAssertEqual(playing.elapsed(at: sampledAt.addingTimeInterval(20)), 10)
        XCTAssertEqual(paused.elapsed(at: sampledAt.addingTimeInterval(20)), 8)
    }

    func testEmbeddedWatchAppIsARequiredCompanion() throws {
        let watchInfoURL = Bundle.main.bundleURL
            .appendingPathComponent("Watch", isDirectory: true)
            .appendingPathComponent("InnerTube Music.app", isDirectory: true)
            .appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: watchInfoURL)
        let propertyList = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertEqual(
            propertyList["WKCompanionAppBundleIdentifier"] as? String,
            "com.eli.innertubemusic"
        )
        XCTAssertEqual(propertyList["WKRunsIndependentlyOfCompanionApp"] as? Bool, false)
    }
}
