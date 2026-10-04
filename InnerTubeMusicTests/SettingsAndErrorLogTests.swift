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
            duration: 180,
            loudnessDb: nil
        )
    }
}

@MainActor
final class VolumeNormalizationTests: XCTestCase {
    func testNormalizationUsesUnityForUnavailableOrNonPositiveLoudness() {
        XCTAssertEqual(
            PlayerStore.volumeNormalizationGain(loudnessDb: nil, isEnabled: true),
            1
        )
        XCTAssertEqual(
            PlayerStore.volumeNormalizationGain(loudnessDb: 0, isEnabled: true),
            1
        )
        XCTAssertEqual(
            PlayerStore.volumeNormalizationGain(loudnessDb: -4, isEnabled: true),
            1
        )
        XCTAssertEqual(
            PlayerStore.volumeNormalizationGain(loudnessDb: .nan, isEnabled: true),
            1
        )
        XCTAssertEqual(
            PlayerStore.volumeNormalizationGain(
                loudnessDb: .infinity,
                isEnabled: true
            ),
            1
        )
    }

    func testNormalizationAttenuatesPositiveLoudnessWithoutBoosting() {
        let halfGain = PlayerStore.volumeNormalizationGain(
            loudnessDb: 6.0206,
            isEnabled: true
        )

        XCTAssertEqual(halfGain, 0.5, accuracy: 0.000_01)
        XCTAssertLessThanOrEqual(halfGain, 1)
        XCTAssertEqual(
            PlayerStore.volumeNormalizationGain(
                loudnessDb: 12,
                isEnabled: false
            ),
            1
        )
    }

    func testEffectiveVolumeKeepsMasterVolumeSeparateFromNormalization() {
        XCTAssertEqual(
            PlayerStore.effectivePlaybackVolume(
                masterVolume: 0.8,
                loudnessDb: 6.0206,
                normalizationEnabled: true
            ),
            0.4,
            accuracy: 0.000_01
        )
        XCTAssertEqual(
            PlayerStore.effectivePlaybackVolume(
                masterVolume: 0.8,
                loudnessDb: 6.0206,
                normalizationEnabled: false
            ),
            0.8,
            accuracy: 0.000_01
        )
        XCTAssertEqual(
            PlayerStore.effectivePlaybackVolume(
                masterVolume: 2,
                loudnessDb: nil,
                normalizationEnabled: true
            ),
            1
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
        XCTAssertTrue(store.volumeNormalizationEnabled)
        XCTAssertTrue(store.automixEnabled)
        XCTAssertTrue(store.songCachingEnabled)
        XCTAssertTrue(AppSettingsStore.storedSongCachingEnabled(defaults: defaults))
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
        store.volumeNormalizationEnabled = false
        store.automixEnabled = false
        store.songCachingEnabled = false
        store.hapticsEnabled = false
        store.discordPresenceEnabled = true
        store.preferredChineseLyricsScript = .traditional

        XCTAssertFalse(AppSettingsStore.storedSongCachingEnabled(defaults: defaults))
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.audioQuality, .dataSaver)
        XCTAssertFalse(reloaded.volumeNormalizationEnabled)
        XCTAssertFalse(reloaded.automixEnabled)
        XCTAssertFalse(reloaded.songCachingEnabled)
        XCTAssertFalse(reloaded.hapticsEnabled)
        XCTAssertTrue(reloaded.discordPresenceEnabled)
        XCTAssertEqual(reloaded.preferredChineseLyricsScript, .traditional)
    }

    func testSongCachingCanBeEnabledAgainAfterReloading() {
        let suiteName = "AppSettingsStoreTests.songCaching.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = AppSettingsStore(defaults: defaults)
        store.songCachingEnabled = false

        let disabledStore = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(disabledStore.songCachingEnabled)
        disabledStore.songCachingEnabled = true

        XCTAssertTrue(AppSettingsStore.storedSongCachingEnabled(defaults: defaults))
        XCTAssertTrue(AppSettingsStore(defaults: defaults).songCachingEnabled)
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

@MainActor
final class PlaybackLogStoreTests: XCTestCase {
    func testPlaybackEntriesPersistAndReloadNewestFirst() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let older = entry(
            timestamp: Date(timeIntervalSince1970: 100),
            title: "Older",
            totalMilliseconds: 420
        )
        let newer = entry(
            timestamp: Date(timeIntervalSince1970: 200),
            title: "Newer",
            totalMilliseconds: 2_400,
            preloadState: .playerItemReady,
            observedPlayerStartMilliseconds: 100,
            firstMediaAdvanceMilliseconds: 110,
            initialEstimatedAudibleMilliseconds: 120,
            initialOutputRoute: "Speaker(channels=2)",
            audibleEstimateBaseMilliseconds: 1_000,
            routeOutputLatencyMilliseconds: 1_400,
            routeIOBufferMilliseconds: 20,
            estimatedAudibleMilliseconds: 2_400,
            outputRoute: "CarAudio(channels=2)"
        )
        let store = PlaybackLogStore(fileURL: fileURL)

        store.record(older)
        store.record(newer)

        XCTAssertEqual(PlaybackLogStore(fileURL: fileURL).entries, [newer, older])
    }

    func testPlaybackLogExportIncludesPreloadAndStageTimings() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let store = PlaybackLogStore(fileURL: fileURL)
        store.record(entry(
            timestamp: Date(timeIntervalSince1970: 100),
            title: "Measured Song",
            totalMilliseconds: 2_400,
            observedPlayerStartMilliseconds: 100,
            firstMediaAdvanceMilliseconds: 110,
            initialEstimatedAudibleMilliseconds: 120,
            initialOutputRoute: "Speaker(channels=2)",
            audibleEstimateBaseMilliseconds: 1_000,
            routeOutputLatencyMilliseconds: 1_400,
            routeIOBufferMilliseconds: 20,
            estimatedAudibleMilliseconds: 2_400,
            outputRoute: "CarAudio(channels=2)"
        ))

        XCTAssertTrue(store.exportText.contains("Measured Song"))
        XCTAssertTrue(store.exportText.contains("Preloaded: Source + audio prefix"))
        XCTAssertTrue(store.exportText.contains("First media bytes supplied"))
        XCTAssertTrue(store.exportText.contains("estimated final-route audible: 2400.0 ms"))
        XCTAssertTrue(store.exportText.contains("observed player start: 100.0 ms"))
        XCTAssertTrue(store.exportText.contains("first media advance: 110.0 ms"))
        XCTAssertTrue(store.exportText.contains("initial-route estimate: 120.0 ms"))
        XCTAssertTrue(store.exportText.contains("initial route: Speaker(channels=2)"))
        XCTAssertTrue(store.exportText.contains("final estimate base: 1000.0 ms"))
        XCTAssertTrue(store.exportText.contains("final route latency: 1400.0 ms"))
        XCTAssertTrue(store.exportText.contains("I/O buffer: 20.0 ms"))
        XCTAssertTrue(store.exportText.contains("CarAudio(channels=2)"))
    }

    func testPlaybackLogExportIncludesPlayerAndCandidateDiagnostics() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let store = PlaybackLogStore(fileURL: fileURL)
        store.record(entry(
            timestamp: Date(timeIntervalSince1970: 100),
            title: "Candidate Song",
            totalMilliseconds: 1_200,
            sourceClient: "YTMUSIC-VIDEO",
            sourceCandidateIndex: 0,
            streamGeneration: 7,
            playerFetches: [
                PlaybackPlayerFetch(
                    requestIndex: 0,
                    client: "YTMUSIC",
                    status: "succeeded",
                    startOffsetMilliseconds: 50,
                    poTokenMilliseconds: 100,
                    infoStartOffsetMilliseconds: 150,
                    infoDurationMilliseconds: 250,
                    completionOffsetMilliseconds: 400,
                    durationMilliseconds: 420,
                    error: nil
                )
            ],
            poEvents: [
                PlaybackPOEvent(
                    stage: "player",
                    status: "ready",
                    binding: nil,
                    client: "YTMUSIC",
                    detail: nil,
                    startOffsetMilliseconds: 50,
                    durationMilliseconds: 100
                )
            ],
            streamCandidates: [
                PlaybackStreamCandidate(
                    client: "YTMUSIC",
                    delivery: "hls",
                    status: "candidate",
                    candidateIndex: 0,
                    tokenBinding: "VIDEO",
                    detail: nil,
                    readyOffsetMilliseconds: 450
                )
            ],
            resolutionContext: "foreground selection",
            resolutionAgeMilliseconds: 20,
            clientPreparationMilliseconds: 40,
            firstCandidateReadyMilliseconds: 450,
            allPlayerRequestsSettledMilliseconds: 700,
            bridgeCompletedMilliseconds: 800,
            selectedPlayerCompletedMilliseconds: 400,
            selectedCandidateReadyMilliseconds: 450,
            blockedAfterSelectedPlayerMilliseconds: 400,
            blockedAfterSelectedCandidateMilliseconds: 350,
            initialNetworkPath: "status satisfied; interface cellular; expensive true",
            finalNetworkPath: "status satisfied; interface cellular; expensive true"
        ))

        XCTAssertTrue(store.exportText.contains("player YTMUSIC-VIDEO"))
        XCTAssertTrue(store.exportText.contains("candidate #0"))
        XCTAssertTrue(store.exportText.contains("Stream generation: 7"))
        XCTAssertTrue(store.exportText.contains("Bridge critical path: context foreground selection"))
        XCTAssertTrue(store.exportText.contains("blocked after selected player 400.0 ms"))
        XCTAssertTrue(store.exportText.contains("Network at request: status satisfied; interface cellular"))
        XCTAssertTrue(store.exportText.contains("Player fetch: request #0; YTMUSIC; succeeded; start 50.0 ms"))
        XCTAssertTrue(store.exportText.contains("player PO 100.0 ms"))
        XCTAssertTrue(store.exportText.contains("PO event: player; YTMUSIC; ready; start 50.0 ms; 100.0 ms"))
        XCTAssertTrue(store.exportText.contains("Stream candidate: candidate #0; YTMUSIC; hls; binding VIDEO; candidate; ready 450.0 ms"))
    }

    func testPlaybackLogDecodesEntryWithoutNewTimingFields() throws {
        let legacyCompatibleEntry = entry(
            timestamp: Date(timeIntervalSince1970: 100),
            title: "Legacy Song",
            totalMilliseconds: 123.4
        )
        let encoded = try JSONEncoder().encode(legacyCompatibleEntry)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        var preload = try XCTUnwrap(object["preload"] as? [String: Any])
        preload.removeValue(forKey: "mediaFetchMilliseconds")
        preload.removeValue(forKey: "mediaByteCount")
        object["preload"] = preload
        object.removeValue(forKey: "sourceClient")
        object.removeValue(forKey: "sourceCandidateIndex")
        object.removeValue(forKey: "streamGeneration")
        object.removeValue(forKey: "playerFetches")
        object.removeValue(forKey: "poEvents")
        object.removeValue(forKey: "streamCandidates")
        object.removeValue(forKey: "resolutionContext")
        object.removeValue(forKey: "resolutionAgeMilliseconds")
        object.removeValue(forKey: "clientPreparationMilliseconds")
        object.removeValue(forKey: "firstCandidateReadyMilliseconds")
        object.removeValue(forKey: "allPlayerRequestsSettledMilliseconds")
        object.removeValue(forKey: "bridgeCompletedMilliseconds")
        object.removeValue(forKey: "selectedPlayerCompletedMilliseconds")
        object.removeValue(forKey: "selectedCandidateReadyMilliseconds")
        object.removeValue(forKey: "blockedAfterSelectedPlayerMilliseconds")
        object.removeValue(forKey: "blockedAfterSelectedCandidateMilliseconds")
        object.removeValue(forKey: "initialNetworkPath")
        object.removeValue(forKey: "finalNetworkPath")
        let data = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PlaybackLogEntry.self, from: data)

        XCTAssertEqual(decoded.trackID, "track-id")
        XCTAssertEqual(decoded.title, "Legacy Song")
        XCTAssertEqual(decoded.totalMilliseconds, 123.4)
        XCTAssertEqual(decoded.preload.state, .prefixReady)
        XCTAssertNil(decoded.preload.mediaFetchMilliseconds)
        XCTAssertNil(decoded.preload.mediaByteCount)
        XCTAssertEqual(decoded.stages.map(\.name), ["First media bytes supplied"])
        XCTAssertNil(decoded.observedPlayerStartMilliseconds)
        XCTAssertNil(decoded.firstMediaAdvanceMilliseconds)
        XCTAssertNil(decoded.initialEstimatedAudibleMilliseconds)
        XCTAssertNil(decoded.initialOutputRoute)
        XCTAssertNil(decoded.audibleEstimateBaseMilliseconds)
        XCTAssertNil(decoded.routeOutputLatencyMilliseconds)
        XCTAssertNil(decoded.routeIOBufferMilliseconds)
        XCTAssertNil(decoded.estimatedAudibleMilliseconds)
        XCTAssertNil(decoded.outputRoute)
        XCTAssertNil(decoded.sourceClient)
        XCTAssertNil(decoded.sourceCandidateIndex)
        XCTAssertNil(decoded.streamGeneration)
        XCTAssertNil(decoded.playerFetches)
        XCTAssertNil(decoded.poEvents)
        XCTAssertNil(decoded.streamCandidates)
        XCTAssertNil(decoded.resolutionContext)
        XCTAssertNil(decoded.initialNetworkPath)
    }

    func testPlaybackLogClearRemovesPersistentFile() {
        let fileURL = temporaryLogURL()
        defer { removeTemporaryLog(at: fileURL) }
        let store = PlaybackLogStore(fileURL: fileURL)
        store.record(entry(
            timestamp: Date(),
            title: "Clear Me",
            totalMilliseconds: 10
        ))

        store.clear()

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    private func entry(
        timestamp: Date,
        title: String,
        totalMilliseconds: Double,
        preloadState: PlaybackPreloadState = .prefixReady,
        observedPlayerStartMilliseconds: Double? = nil,
        firstMediaAdvanceMilliseconds: Double? = nil,
        initialEstimatedAudibleMilliseconds: Double? = nil,
        initialOutputRoute: String? = nil,
        audibleEstimateBaseMilliseconds: Double? = nil,
        routeOutputLatencyMilliseconds: Double? = nil,
        routeIOBufferMilliseconds: Double? = nil,
        estimatedAudibleMilliseconds: Double? = nil,
        outputRoute: String? = nil,
        sourceClient: String? = nil,
        sourceCandidateIndex: Int? = nil,
        streamGeneration: Int? = nil,
        playerFetches: [PlaybackPlayerFetch]? = nil,
        poEvents: [PlaybackPOEvent]? = nil,
        streamCandidates: [PlaybackStreamCandidate]? = nil,
        resolutionContext: String? = nil,
        resolutionAgeMilliseconds: Double? = nil,
        clientPreparationMilliseconds: Double? = nil,
        firstCandidateReadyMilliseconds: Double? = nil,
        allPlayerRequestsSettledMilliseconds: Double? = nil,
        bridgeCompletedMilliseconds: Double? = nil,
        selectedPlayerCompletedMilliseconds: Double? = nil,
        selectedCandidateReadyMilliseconds: Double? = nil,
        blockedAfterSelectedPlayerMilliseconds: Double? = nil,
        blockedAfterSelectedCandidateMilliseconds: Double? = nil,
        initialNetworkPath: String? = nil,
        finalNetworkPath: String? = nil
    ) -> PlaybackLogEntry {
        PlaybackLogEntry(
            timestamp: timestamp,
            trackID: "track-id",
            title: title,
            artist: "Artist",
            preload: PlaybackPreloadMetrics(
                state: preloadState,
                sessionPreparationMilliseconds: 15,
                streamLookupMilliseconds: 35,
                streamValidationMilliseconds: 30,
                sourceResolutionMilliseconds: 80,
                prefixFetchMilliseconds: 40,
                mediaFetchMilliseconds: 60,
                totalMilliseconds: 120,
                prefixByteCount: 131_072,
                mediaByteCount: 2_621_440,
                details: nil
            ),
            delivery: "progressive",
            bitrate: 128_000,
            sourceClient: sourceClient,
            sourceCandidateIndex: sourceCandidateIndex,
            streamGeneration: streamGeneration,
            playerFetches: playerFetches,
            poEvents: poEvents,
            streamCandidates: streamCandidates,
            resolutionContext: resolutionContext,
            resolutionAgeMilliseconds: resolutionAgeMilliseconds,
            clientPreparationMilliseconds: clientPreparationMilliseconds,
            firstCandidateReadyMilliseconds: firstCandidateReadyMilliseconds,
            allPlayerRequestsSettledMilliseconds: allPlayerRequestsSettledMilliseconds,
            bridgeCompletedMilliseconds: bridgeCompletedMilliseconds,
            selectedPlayerCompletedMilliseconds: selectedPlayerCompletedMilliseconds,
            selectedCandidateReadyMilliseconds: selectedCandidateReadyMilliseconds,
            blockedAfterSelectedPlayerMilliseconds: blockedAfterSelectedPlayerMilliseconds,
            blockedAfterSelectedCandidateMilliseconds: blockedAfterSelectedCandidateMilliseconds,
            initialNetworkPath: initialNetworkPath,
            finalNetworkPath: finalNetworkPath,
            cachedPrefixByteCount: 131_072,
            outcome: .playing,
            totalMilliseconds: totalMilliseconds,
            observedPlayerStartMilliseconds: observedPlayerStartMilliseconds,
            firstMediaAdvanceMilliseconds: firstMediaAdvanceMilliseconds,
            initialEstimatedAudibleMilliseconds: initialEstimatedAudibleMilliseconds,
            initialOutputRoute: initialOutputRoute,
            audibleEstimateBaseMilliseconds: audibleEstimateBaseMilliseconds,
            routeOutputLatencyMilliseconds: routeOutputLatencyMilliseconds,
            routeIOBufferMilliseconds: routeIOBufferMilliseconds,
            estimatedAudibleMilliseconds: estimatedAudibleMilliseconds,
            outputRoute: outputRoute,
            stages: [
                PlaybackLogStage(
                    name: "First media bytes supplied",
                    elapsedMilliseconds: 3.5,
                    details: "65536 bytes from cached prefix"
                )
            ]
        )
    }

    private func temporaryLogURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybackLogStoreTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("playback-log.json")
    }

    private func removeTemporaryLog(at fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }
}
