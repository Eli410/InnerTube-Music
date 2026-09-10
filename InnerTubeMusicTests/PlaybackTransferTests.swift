import Foundation
import XCTest
@testable import InnerTubeMusic

final class PlaybackTransferSnapshotTests: XCTestCase {
    func testSnapshotRoundTripPreservesCompleteQueueAndTransferState() throws {
        var tracks = (0..<45).map { track("track-\($0)") }
        tracks[37] = track("duplicate", title: "Current occurrence")
        tracks[5] = track("duplicate", title: "Earlier occurrence")
        let snapshot = PlaybackTransferSnapshot(
            sessionID: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            transferID: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            sourceDeviceID: "phone-id",
            sourceDeviceName: "Eric's iPhone",
            ownershipRevision: 42,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            tracks: tracks,
            currentIndex: 37,
            position: 91.25,
            duration: 180,
            shouldResume: true,
            automixTrackIDs: ["track-43", "track-44"],
            homeGeneratedTrackIDs: ["track-0", "duplicate"],
            rotationTrackIDs: ["track-0", "duplicate"],
            seenTrackIDs: Set(tracks.map(\.id)).union(["already-heard"]),
            preferredAutomixSeedID: "duplicate"
        )

        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(
            PlaybackTransferSnapshot.self,
            from: encoded
        )

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.tracks.count, 45)
        XCTAssertEqual(decoded.currentIndex, 37)
        XCTAssertEqual(decoded.currentTrack?.title, "Current occurrence")
        XCTAssertTrue(decoded.shouldResume)
        XCTAssertEqual(decoded.rotationTrackIDs, ["track-0", "duplicate"])
        let payload = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(payload.contains("streamURL"))
        XCTAssertFalse(payload.contains("mimeType"))
        XCTAssertFalse(payload.contains("googlevideo.com"))
    }

    func testExactQueueRestorePreservesDuplicateIDsAndCurrentOccurrence() throws {
        let tracks = [
            track("duplicate", title: "First"),
            track("middle"),
            track("duplicate", title: "Second")
        ]

        let queue = try PlaybackQueue(restoring: tracks, currentIndex: 2)

        XCTAssertEqual(queue.tracks, tracks)
        XCTAssertEqual(queue.currentIndex, 2)
        XCTAssertEqual(queue.currentAndUpcomingTracks.first?.title, "Second")
    }

    func testQueueRestoreRejectsEmptyAndOutOfBoundsSnapshots() {
        XCTAssertThrowsError(
            try PlaybackQueue(restoring: [], currentIndex: 0)
        ) { error in
            XCTAssertEqual(error as? PlaybackQueueRestoreError, .emptyQueue)
        }
        XCTAssertThrowsError(
            try PlaybackQueue(restoring: [track("one")], currentIndex: 1)
        ) { error in
            XCTAssertEqual(error as? PlaybackQueueRestoreError, .invalidCurrentIndex)
        }
    }

    func testSnapshotValidationRejectsUnsupportedAndMalformedState() {
        assertValidationError(
            snapshot(schemaVersion: 999),
            equals: .unsupportedSchemaVersion(999)
        )
        assertValidationError(
            snapshot(tracks: [], currentIndex: 0),
            equals: .emptyQueue
        )
        assertValidationError(
            snapshot(currentIndex: 2),
            equals: .invalidCurrentIndex
        )
        assertValidationError(
            snapshot(position: .nan),
            equals: .invalidPosition
        )
        assertValidationError(
            snapshot(position: 181, duration: 180),
            equals: .positionExceedsDuration
        )
    }

    func testPausedAndPlayingIntentRemainDistinct() throws {
        let paused = snapshot(shouldResume: false)
        let playing = snapshot(shouldResume: true)

        XCTAssertFalse(try roundTrip(paused).shouldResume)
        XCTAssertTrue(try roundTrip(playing).shouldResume)
    }

    func testOlderSnapshotWithoutRotationProvenanceDecodesWithEmptySet() throws {
        let encoded = try JSONEncoder().encode(snapshot())
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "rotationTrackIDs")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(
            PlaybackTransferSnapshot.self,
            from: legacyData
        )

        XCTAssertTrue(decoded.rotationTrackIDs.isEmpty)
    }

    @MainActor
    func testOnlyActiveTransferDisablesLocalPlaybackCommands() {
        XCTAssertTrue(PlayerStore.allowsLocalPlaybackCommands(
            hasLocalOwnership: true,
            hasOutgoingTransfer: false,
            hasIncomingTransfer: false
        ))
        XCTAssertFalse(PlayerStore.allowsLocalPlaybackCommands(
            hasLocalOwnership: true,
            hasOutgoingTransfer: true,
            hasIncomingTransfer: false
        ))
        XCTAssertFalse(PlayerStore.allowsLocalPlaybackCommands(
            hasLocalOwnership: true,
            hasOutgoingTransfer: false,
            hasIncomingTransfer: true
        ))
        XCTAssertTrue(PlayerStore.allowsLocalPlaybackCommands(
            hasLocalOwnership: false,
            hasOutgoingTransfer: false,
            hasIncomingTransfer: false
        ))
    }

    private func snapshot(
        schemaVersion: Int = PlaybackTransferSnapshot.currentSchemaVersion,
        tracks: [Track]? = nil,
        currentIndex: Int = 0,
        position: Double = 30,
        duration: Double = 180,
        shouldResume: Bool = true
    ) -> PlaybackTransferSnapshot {
        PlaybackTransferSnapshot(
            schemaVersion: schemaVersion,
            sessionID: UUID(),
            transferID: UUID(),
            sourceDeviceID: "device-id",
            sourceDeviceName: "Device",
            ownershipRevision: 1,
            tracks: tracks ?? [track("one")],
            currentIndex: currentIndex,
            position: position,
            duration: duration,
            shouldResume: shouldResume,
            automixTrackIDs: [],
            homeGeneratedTrackIDs: [],
            seenTrackIDs: ["one"],
            preferredAutomixSeedID: "one"
        )
    }

    private func assertValidationError(
        _ snapshot: PlaybackTransferSnapshot,
        equals expected: PlaybackTransferSnapshot.ValidationError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try snapshot.validated(), file: file, line: line) { error in
            XCTAssertEqual(
                error as? PlaybackTransferSnapshot.ValidationError,
                expected,
                file: file,
                line: line
            )
        }
    }

    private func roundTrip(
        _ snapshot: PlaybackTransferSnapshot
    ) throws -> PlaybackTransferSnapshot {
        try JSONDecoder().decode(
            PlaybackTransferSnapshot.self,
            from: JSONEncoder().encode(snapshot)
        )
    }

    private func track(_ id: String, title: String? = nil) -> Track {
        Track(
            id: id,
            title: title ?? id,
            artist: "Artist",
            artworkURL: "https://example.com/\(id).jpg",
            duration: 180
        )
    }
}
