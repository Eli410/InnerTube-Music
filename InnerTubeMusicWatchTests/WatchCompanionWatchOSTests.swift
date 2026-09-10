import XCTest
@testable import InnerTubeMusicWatch

final class WatchCompanionWatchOSTests: XCTestCase {
    func testPlaybackAnchorAdvancesLocallyWithoutAProgressNetworkStream() {
        let sampledAt = Date(timeIntervalSinceReferenceDate: 100)
        let playback = WatchCompanionPlayback(
            trackID: "track",
            status: .playing,
            elapsed: 12,
            duration: 30,
            sampledAt: sampledAt
        )

        XCTAssertEqual(playback.elapsed(at: sampledAt.addingTimeInterval(5)), 17)
    }

    func testStatePayloadCarriesPhoneProcessEpochAndControlAvailability() throws {
        let processID = UUID(uuidString: "899861A3-C3FB-46F9-BB7B-F27F1D4F5939")!
        let state = WatchCompanionState(
            version: WatchCompanionProtocol.version,
            phoneProcessID: processID,
            phoneProcessGeneration: 9,
            sequence: 4,
            canControlPlayback: false,
            track: nil,
            artworkData: Data([1, 2, 3]),
            playback: .init(
                trackID: nil,
                status: .idle,
                elapsed: 0,
                duration: 0,
                sampledAt: Date(timeIntervalSinceReferenceDate: 200)
            ),
            mixes: [],
            errorMessage: nil
        )

        let decoded = try JSONDecoder().decode(
            WatchCompanionState.self,
            from: JSONEncoder().encode(state)
        )
        XCTAssertEqual(decoded.phoneProcessID, processID)
        XCTAssertEqual(decoded.phoneProcessGeneration, 9)
        XCTAssertFalse(decoded.canControlPlayback)
        XCTAssertEqual(decoded.artworkData, Data([1, 2, 3]))
    }

    func testResponseTimeoutExplainsHowToRecover() {
        XCTAssertTrue(
            WatchCompanionStoreError.responseTimedOut.localizedDescription
                .contains("iPhone")
        )
    }
}
