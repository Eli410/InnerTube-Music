import XCTest
@testable import InnerTubeMusic

final class AudioQualityPreferenceTests: XCTestCase {
    func testAutomaticPreservesOriginalStreamOrder() {
        let streams = [
            stream("medium", bitrate: 128_000),
            stream("unknown", bitrate: 0),
            stream("high", bitrate: 256_000),
            stream("low", bitrate: 64_000)
        ]

        let ordered = AudioQualityPreference.automatic.ordered(streams)

        XCTAssertEqual(ordered.map(\.url), streams.map(\.url))
    }

    func testHighQualityOrdersKnownBitratesDescendingAndKeepsUnknownLast() {
        let streams = [
            stream("unknown", bitrate: 0),
            stream("high-first", bitrate: 256_000),
            stream("low", bitrate: 64_000),
            stream("invalid", bitrate: -1),
            stream("high-second", bitrate: 256_000),
            stream("medium", bitrate: 128_000)
        ]

        let ordered = AudioQualityPreference.high.ordered(streams)

        XCTAssertEqual(
            ordered.map(\.url),
            ["high-first", "high-second", "medium", "low", "unknown", "invalid"]
        )
    }

    func testDataSaverOrdersKnownBitratesAscendingAndKeepsUnknownLast() {
        let streams = [
            stream("unknown", bitrate: 0),
            stream("high", bitrate: 256_000),
            stream("low-first", bitrate: 64_000),
            stream("invalid", bitrate: -1),
            stream("medium", bitrate: 128_000),
            stream("low-second", bitrate: 64_000)
        ]

        let ordered = AudioQualityPreference.dataSaver.ordered(streams)

        XCTAssertEqual(
            ordered.map(\.url),
            ["low-first", "low-second", "medium", "high", "unknown", "invalid"]
        )
    }

    private func stream(_ name: String, bitrate: Int) -> AudioStream {
        AudioStream(
            url: name,
            mimeType: "audio/mp4",
            bitrate: bitrate,
            delivery: .progressive,
            client: "Tests",
            userAgent: "Tests",
            duration: 180
        )
    }
}

@MainActor
final class AppSettingsStoreTests: XCTestCase {
    func testFreshStoreUsesExpectedDefaults() {
        let suiteName = "AppSettingsStoreTests.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.audioQuality, .automatic)
        XCTAssertTrue(store.automixEnabled)
        XCTAssertTrue(store.hapticsEnabled)
        XCTAssertFalse(store.discordPresenceEnabled)
        XCTAssertNil(store.preferredChineseLyricsScript)
    }

    func testSettingsPersistAcrossStoreInstances() {
        let suiteName = "AppSettingsStoreTests.persistence.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            AppHaptics.setEnabled(true)
        }
        let store = AppSettingsStore(defaults: defaults)

        store.audioQuality = .dataSaver
        store.automixEnabled = false
        store.hapticsEnabled = false
        store.discordPresenceEnabled = true
        store.preferredChineseLyricsScript = .traditional

        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.audioQuality, .dataSaver)
        XCTAssertFalse(reloaded.automixEnabled)
        XCTAssertFalse(reloaded.hapticsEnabled)
        XCTAssertTrue(reloaded.discordPresenceEnabled)
        XCTAssertEqual(reloaded.preferredChineseLyricsScript, .traditional)
    }
}

@MainActor
final class ErrorLogStoreTests: XCTestCase {
    func testEntriesPersistWithAllFieldsAndReloadNewestFirst() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let older = ErrorLogEntry(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 100),
            source: "Search",
            message: "Older failure",
            details: "Request details",
            errorDomain: "com.eli.innertubemusic.search",
            errorCode: 11
        )
        let newer = ErrorLogEntry(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 200),
            source: "Playback",
            message: "Newer failure",
            details: "Stream details",
            errorDomain: "com.eli.innertubemusic.playback",
            errorCode: 22
        )
        let store = ErrorLogStore(fileURL: fileURL)

        store.record(older)
        store.record(newer)

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let reloaded = ErrorLogStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.entries, [newer, older])
    }

    func testMaximumEntryCountKeepsNewestRecordedEntries() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let store = ErrorLogStore(fileURL: fileURL, maximumEntries: 3)

        for index in 1...5 {
            store.record(ErrorLogEntry(
                timestamp: Date(timeIntervalSince1970: Double(index)),
                source: "Test",
                message: "Error \(index)"
            ))
        }

        XCTAssertEqual(store.entries.map(\.message), ["Error 5", "Error 4", "Error 3"])
        let reloaded = ErrorLogStore(fileURL: fileURL, maximumEntries: 3)
        XCTAssertEqual(reloaded.entries.map(\.message), ["Error 5", "Error 4", "Error 3"])
    }

    func testClearRemovesEntriesAndPersistentFile() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let store = ErrorLogStore(fileURL: fileURL)
        store.record(ErrorLogEntry(source: "Test", message: "Failure"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        store.clear()

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(ErrorLogStore(fileURL: fileURL).entries.isEmpty)
    }

    func testCorruptFileLoadsAsEmptyAndCanBeReplacedByAValidLog() throws {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not valid JSON".utf8).write(to: fileURL)

        let store = ErrorLogStore(fileURL: fileURL)
        XCTAssertTrue(store.entries.isEmpty)

        let recoveredEntry = ErrorLogEntry(source: "Recovery", message: "Valid entry")
        store.record(recoveredEntry)

        XCTAssertEqual(ErrorLogStore(fileURL: fileURL).entries, [recoveredEntry])
    }

    func testRecordingNSErrorPreservesDomainCodeDescriptionAndTimestamp() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let store = ErrorLogStore(fileURL: fileURL)
        let timestamp = Date(timeIntervalSince1970: 1_234)
        let error = NSError(
            domain: "com.eli.innertubemusic.tests.network",
            code: 503,
            userInfo: [NSLocalizedDescriptionKey: "Service unavailable"]
        )

        store.record(error, source: "YouTubeService", timestamp: timestamp)

        let entry = try? XCTUnwrap(store.entries.first)
        XCTAssertEqual(entry?.timestamp, timestamp)
        XCTAssertEqual(entry?.source, "YouTubeService")
        XCTAssertEqual(entry?.message, "Service unavailable")
        XCTAssertEqual(entry?.errorDomain, "com.eli.innertubemusic.tests.network")
        XCTAssertEqual(entry?.errorCode, 503)
    }

    private func temporaryLogURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ErrorLogStoreTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("error-log.json")
    }

    private func removeTemporaryLog(at fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }
}
