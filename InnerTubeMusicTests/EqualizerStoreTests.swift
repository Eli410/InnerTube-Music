import XCTest
@testable import InnerTubeMusic

@MainActor
final class EqualizerStoreTests: XCTestCase {
    private let builtIn = AudioOutputDevice(id: "speaker-uid", name: "Built-in Speakers")
    private let headphones = AudioOutputDevice(id: "headphones-uid", name: "Headphones")

    func testNewOutputsAreDisabledAndFlatUntilExplicitSave() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let profile = try XCTUnwrap(fixture.store.effectiveProfile)
        XCTAssertEqual(profile.outputID, builtIn.id)
        XCTAssertFalse(profile.isEnabled)
        XCTAssertEqual(profile.bandGains, Array(repeating: 0, count: 3))
        XCTAssertEqual(profile.preampDB, 0)
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.persistenceKey))
    }

    func testDraftAuditionsImmediatelyAndCancelRestoresSavedProfile() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = fixture.store.effectiveProfile
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) {
            $0.isEnabled = true
            $0.applyPreset(.bassBoost)
        }
        XCTAssertEqual(fixture.store.effectiveProfile?.bandGains[0], 4)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, true)
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.persistenceKey))
        fixture.store.cancelEditing(sessionID: session)
        XCTAssertNil(fixture.store.draft)
        XCTAssertEqual(fixture.store.effectiveProfile, original)
    }

    func testSavePersistsProfileAndReloadRestoresIt() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) {
            $0.isEnabled = true
            $0.applyPreset(.vocal)
        }
        fixture.store.saveEditing(sessionID: session)
        XCTAssertNil(fixture.store.draft)
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(restored.effectiveProfile, fixture.store.effectiveProfile)
        XCTAssertEqual(restored.effectiveProfile?.preset, .vocal)
        XCTAssertEqual(restored.effectiveProfile?.isEnabled, true)
        let data = try XCTUnwrap(fixture.defaults.data(forKey: EqualizerStore.persistenceKey))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 2)
        XCTAssertEqual(restored.effectiveProfile?.bandGains, [0, 3, 0])
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey))
    }

    func testSwitchingOutputsSuspendsDraftAndReconnectionResumesIt() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) {
            $0.isEnabled = true
            $0.applyPreset(.trebleBoost)
        }
        let audition = fixture.store.effectiveProfile
        fixture.provider.select(headphones)
        XCTAssertEqual(fixture.store.activeOutput, headphones)
        XCTAssertEqual(fixture.store.effectiveProfile?.outputID, headphones.id)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, false)
        XCTAssertEqual(fixture.store.draft?.profile, audition)
        fixture.provider.select(nil)
        XCTAssertNil(fixture.store.effectiveProfile)
        XCTAssertEqual(fixture.store.draft?.id, session)
        fixture.provider.select(builtIn)
        XCTAssertEqual(fixture.store.effectiveProfile, audition)
        fixture.store.cancelEditing(sessionID: session)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, false)
    }

    func testSavingWhileDisconnectedTargetsOriginalOutput() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) {
            $0.isEnabled = true
            $0.preampDB = -3.5
        }
        fixture.provider.select(headphones)
        let headphonesSound = fixture.store.effectiveProfile
        fixture.store.saveEditing(sessionID: session)
        XCTAssertEqual(fixture.store.effectiveProfile, headphonesSound)
        XCTAssertNil(fixture.store.draft)
        fixture.provider.select(builtIn)
        XCTAssertEqual(fixture.store.effectiveProfile?.preampDB, -3.5)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, true)
        let secondSession = try XCTUnwrap(fixture.store.beginEditing())
        fixture.provider.select(headphones)
        fixture.store.cancelEditing(sessionID: secondSession)
        XCTAssertEqual(fixture.store.effectiveProfile, headphonesSound)
    }

    func testProfilesUseIdentityDespiteDuplicateOrChangedNames() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) {
            $0.isEnabled = true
            $0.applyPreset(.bassBoost)
        }
        fixture.store.saveEditing(sessionID: session)
        let duplicateName = AudioOutputDevice(id: "different-uid", name: builtIn.name)
        fixture.provider.select(duplicateName)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, false)
        let renamed = AudioOutputDevice(id: builtIn.id, name: "Renamed Speakers")
        fixture.provider.select(renamed)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, true)
        XCTAssertEqual(fixture.store.effectiveProfile?.displayName, renamed.name)
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(nil))
        XCTAssertEqual(restored.savedProfile(for: renamed).preset, .bassBoost)
        let document = try XCTUnwrap(fixture.defaults.data(forKey: EqualizerStore.persistenceKey))
        XCTAssertTrue(String(decoding: document, as: UTF8.self).contains("Renamed Speakers"))
    }

    func testSessionOwnershipProtectsAnotherEditorAndOutputIdentity() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let owner = try XCTUnwrap(fixture.store.beginEditing())
        XCTAssertNil(fixture.store.beginEditing())
        let stranger = UUID()
        fixture.store.updateDraft(sessionID: stranger) { $0.isEnabled = true }
        fixture.store.saveEditing(sessionID: stranger)
        fixture.store.cancelEditing(sessionID: stranger)
        XCTAssertEqual(fixture.store.draft?.id, owner)
        XCTAssertEqual(fixture.store.effectiveProfile?.isEnabled, false)
        fixture.store.updateDraft(sessionID: owner) {
            $0.outputID = "different-output"
            $0.displayName = "different-name"
            $0.isEnabled = true
        }
        XCTAssertEqual(fixture.store.draft?.profile.outputID, builtIn.id)
        XCTAssertEqual(fixture.store.draft?.profile.displayName, builtIn.name)
        fixture.store.cancelEditing(sessionID: owner)
        let newOwner = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.cancelEditing(sessionID: owner)
        XCTAssertEqual(fixture.store.draft?.id, newOwner)
    }

    func testManualAdjustmentMarksCustomAndPresetsResetPreamp() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) { $0.applyPreset(.bassBoost) }
        XCTAssertEqual(fixture.store.draft?.profile.preset, .bassBoost)
        fixture.store.updateDraft(sessionID: session) { $0.midDB = 0.5 }
        XCTAssertEqual(fixture.store.draft?.profile.preset, .custom)
        fixture.store.updateDraft(sessionID: session) { $0.preampDB = -4 }
        fixture.store.updateDraft(sessionID: session) { $0.applyPreset(.vocal) }
        XCTAssertEqual(fixture.store.draft?.profile.preset, .vocal)
        XCTAssertEqual(fixture.store.draft?.profile.bandGains, EqualizerPreset.vocal.bandGains)
        XCTAssertEqual(fixture.store.draft?.profile.preampDB, 0)
        fixture.store.updateDraft(sessionID: session) { $0.applyPreset(.flat) }
        XCTAssertEqual(fixture.store.draft?.profile.bandGains, Array(repeating: 0, count: 3))
    }

    func testValidationClampsFiniteGainsAndDisablesMalformedProfiles() {
        var profile = EqualizerProfile(
            outputID: builtIn.id,
            displayName: builtIn.name,
            isEnabled: true,
            bandGains: [99, -99, 0.5],
            preampDB: 40
        )
        XCTAssertEqual(profile.bandGains.prefix(3), [12, -12, 0.5])
        XCTAssertEqual(profile.preampDB, 12)
        XCTAssertEqual(profile.preset, .custom)
        XCTAssertTrue(profile.isEnabled)
        profile.bandGains[1] = .nan
        let repaired = profile.validated()
        XCTAssertFalse(repaired.isEnabled)
        XCTAssertEqual(repaired.bandGains, EqualizerPreset.flat.bandGains)
        XCTAssertEqual(repaired.preampDB, 0)
        profile.bandGains = [1, 2]
        XCTAssertFalse(profile.validated().isEnabled)
        profile.bandGains = EqualizerPreset.vocal.bandGains
        profile.preampDB = .infinity
        XCTAssertFalse(profile.validated().isEnabled)
    }

    func testCorruptStoredRecordDoesNotDiscardOtherProfiles() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let valid = EqualizerProfile(
            outputID: builtIn.id, displayName: builtIn.name, isEnabled: true,
            bandGains: EqualizerPreset.bassBoost.bandGains, preset: .bassBoost
        )
        let encoded = try JSONEncoder().encode(valid)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let document: [String: Any] = [
            "version": 2,
            "profiles": [record, ["outputID": headphones.id, "bandGains": "damaged"]]
        ]
        fixture.defaults.set(try JSONSerialization.data(withJSONObject: document), forKey: EqualizerStore.persistenceKey)
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(restored.effectiveProfile, valid)
        XCTAssertFalse(restored.savedProfile(for: headphones).isEnabled)
    }

    func testStoredGainsAreValidatedAndUnknownVersionsAreIgnored() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        var record: [String: Any] = [
            "outputID": builtIn.id, "displayName": builtIn.name, "isEnabled": true,
            "bandGains": [99, -99, 0], "preampDB": -99, "preset": "flat"
        ]
        func load(version: Int = 2) throws -> EqualizerProfile? {
            let data = try JSONSerialization.data(withJSONObject: ["version": version, "profiles": [record]])
            fixture.defaults.set(data, forKey: EqualizerStore.persistenceKey)
            return EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn)).effectiveProfile
        }
        XCTAssertEqual(try load()?.bandGains.prefix(2), [12, -12])
        XCTAssertEqual(try load()?.preampDB, -12)
        XCTAssertEqual(try load()?.preset, .custom)
        record["bandGains"] = [1, 2]
        XCTAssertEqual(try load()?.isEnabled, false)
        XCTAssertEqual(try load()?.bandGains, EqualizerPreset.flat.bandGains)
        XCTAssertEqual(try load(version: 99)?.isEnabled, false)
        fixture.defaults.set(Data("not json".utf8), forKey: EqualizerStore.persistenceKey)
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(restored.effectiveProfile?.isEnabled, false)
    }

    func testNoOutputDoesNotInventAProfileOrEditingSession() {
        let fixture = makeFixture(output: nil)
        defer { fixture.cleanUp() }
        XCTAssertNil(fixture.store.activeOutput)
        XCTAssertNil(fixture.store.effectiveProfile)
        XCTAssertNil(fixture.store.beginEditing())
        fixture.provider.select(builtIn)
        XCTAssertEqual(fixture.store.effectiveProfile?.outputID, builtIn.id)
        XCTAssertEqual(fixture.provider.startCount, 1)
    }

    func testRenameDuringPreviewPreservesSoundAndUpdatesDraftName() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let session = try XCTUnwrap(fixture.store.beginEditing())
        fixture.store.updateDraft(sessionID: session) { $0.preampDB = -4 }
        fixture.provider.select(AudioOutputDevice(id: builtIn.id, name: "Living Room"))
        XCTAssertEqual(fixture.store.draft?.id, session)
        XCTAssertEqual(fixture.store.draft?.profile.displayName, "Living Room")
        XCTAssertEqual(fixture.store.effectiveProfile?.preampDB, -4)
        fixture.store.saveEditing(sessionID: session)
        XCTAssertEqual(fixture.store.effectiveProfile?.displayName, "Living Room")
    }

    func testNamedTonePropertiesUseBassMiddleTrebleOrder() {
        var profile = EqualizerProfile(outputID: builtIn.id, displayName: builtIn.name)
        profile.bassDB = 2.5
        profile.midDB = -3
        profile.trebleDB = 1
        XCTAssertEqual(profile.bandGains, [2.5, -3, 1])
        XCTAssertEqual(profile.bassDB, 2.5)
        XCTAssertEqual(profile.midDB, -3)
        XCTAssertEqual(profile.trebleDB, 1)
    }

    func testLegacyMigrationAveragesToneGroupsAndPreservesOutputStateAndPreamp() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = try storeDocument(in: fixture.defaults, version: 1, records: [
            legacyRecord(output: builtIn, gains: [4, 3, 2, 0, -1, -2, -2, 4, 6, 7], preampDB: -3.5),
            legacyRecord(output: headphones, isEnabled: false, gains: Array(repeating: -4, count: 10), preampDB: 2)
        ])
        let provider = FakeOutputProvider(builtIn)
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: provider)
        let speakerProfile = try XCTUnwrap(restored.effectiveProfile)
        XCTAssertEqual(speakerProfile.outputID, builtIn.id)
        XCTAssertEqual(speakerProfile.displayName, builtIn.name)
        XCTAssertTrue(speakerProfile.isEnabled)
        XCTAssertEqual(speakerProfile.bandGains, [2.5, -1.5, 5.5])
        XCTAssertEqual(speakerProfile.preampDB, -3.5)
        XCTAssertEqual(speakerProfile.preset, .custom)
        provider.select(headphones)
        XCTAssertEqual(restored.effectiveProfile?.outputID, headphones.id)
        XCTAssertEqual(restored.effectiveProfile?.displayName, headphones.name)
        XCTAssertEqual(restored.effectiveProfile?.isEnabled, false)
        XCTAssertEqual(restored.effectiveProfile?.bandGains, [-4, -4, -4])
        XCTAssertEqual(restored.effectiveProfile?.preampDB, 2)
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.persistenceKey), original)
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey))
    }

    func testLegacyLoadAndCancelledPreviewDoNotWriteMigration() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = try storeDocument(in: fixture.defaults, version: 1, records: [
            legacyRecord(output: builtIn, gains: [4, 3, 2, 0, 0, 0, 0, 0, 0, 0], preampDB: -2)
        ])
        // Even a new display name discovered while loading must not rewrite the data.
        let renamed = AudioOutputDevice(id: builtIn.id, name: "Living Room")
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(renamed))
        let savedSound = restored.effectiveProfile
        let session = try XCTUnwrap(restored.beginEditing())
        restored.updateDraft(sessionID: session) { $0.bassDB = -3 }
        restored.cancelEditing(sessionID: session)
        XCTAssertEqual(restored.effectiveProfile, savedSound)
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.persistenceKey), original)
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey))
    }

    func testFirstVersionTwoSaveBacksUpExactLegacyDataAndSubsequentSavesPreserveBackup() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = try storeDocument(in: fixture.defaults, version: 1, records: [
            legacyRecord(output: builtIn, gains: Array(repeating: 1, count: 10), preampDB: -4)
        ])
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        let session = try XCTUnwrap(restored.beginEditing())
        restored.updateDraft(sessionID: session) { $0.trebleDB = 6 }
        restored.saveEditing(sessionID: session)
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey), original)
        let data = try XCTUnwrap(fixture.defaults.data(forKey: EqualizerStore.persistenceKey))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 2)
        let reloaded = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(reloaded.effectiveProfile?.bandGains, [1, 1, 6])
        XCTAssertEqual(reloaded.effectiveProfile?.preampDB, -4)
        let nextSession = try XCTUnwrap(reloaded.beginEditing())
        reloaded.updateDraft(sessionID: nextSession) { $0.midDB = -3 }
        reloaded.saveEditing(sessionID: nextSession)
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey), original)
    }

    func testOutputRenameThatPersistsMigrationAlsoBacksUpLegacyData() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = try storeDocument(in: fixture.defaults, version: 1, records: [
            legacyRecord(output: builtIn, gains: Array(repeating: 2, count: 10))
        ])
        let provider = FakeOutputProvider(builtIn)
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: provider)
        provider.select(AudioOutputDevice(id: builtIn.id, name: "New Speaker Name"))
        XCTAssertEqual(restored.effectiveProfile?.bandGains, [2, 2, 2])
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey), original)
        let data = try XCTUnwrap(fixture.defaults.data(forKey: EqualizerStore.persistenceKey))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 2)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("New Speaker Name"))
    }

    func testTenBandVersionTwoRecordIsDisabledRatherThanMigrated() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = try storeDocument(in: fixture.defaults, version: 2, records: [
            legacyRecord(output: builtIn, gains: Array(repeating: 6, count: 10), preampDB: 3)
        ])
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(restored.effectiveProfile?.isEnabled, false)
        XCTAssertEqual(restored.effectiveProfile?.bandGains, [0, 0, 0])
        XCTAssertEqual(restored.effectiveProfile?.preampDB, 0)
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.persistenceKey), original)
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey))
    }

    func testMalformedLegacyRecordIsDisabledAndOtherOutputsStillMigrate() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        try storeDocument(in: fixture.defaults, version: 1, records: [
            legacyRecord(output: builtIn, gains: [2, 3, 4], preampDB: 3),
            legacyRecord(output: headphones, gains: Array(repeating: 3, count: 10))
        ])
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(restored.effectiveProfile?.isEnabled, false)
        XCTAssertEqual(restored.effectiveProfile?.bandGains, [0, 0, 0])
        XCTAssertEqual(restored.savedProfile(for: headphones).bandGains, [3, 3, 3])
        XCTAssertTrue(restored.savedProfile(for: headphones).isEnabled)
    }

    func testFutureVersionIsNotMigratedOrRewrittenOnLoadOrCancel() throws {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let original = try storeDocument(in: fixture.defaults, version: 99, records: [
            legacyRecord(output: builtIn, gains: Array(repeating: 5, count: 10))
        ])
        let restored = EqualizerStore(defaults: fixture.defaults, outputProvider: FakeOutputProvider(builtIn))
        XCTAssertEqual(restored.effectiveProfile?.isEnabled, false)
        let session = try XCTUnwrap(restored.beginEditing())
        restored.updateDraft(sessionID: session) { $0.isEnabled = true }
        restored.cancelEditing(sessionID: session)
        XCTAssertEqual(fixture.defaults.data(forKey: EqualizerStore.persistenceKey), original)
        XCTAssertNil(fixture.defaults.data(forKey: EqualizerStore.legacyBackupKey))
    }

    private func legacyRecord(
        output: AudioOutputDevice, isEnabled: Bool = true, gains: [Double], preampDB: Double = 0
    ) -> [String: Any] {
        [
            "outputID": output.id, "displayName": output.name, "isEnabled": isEnabled,
            "bandGains": gains, "preampDB": preampDB, "preset": "custom"
        ]
    }

    @discardableResult
    private func storeDocument(in defaults: UserDefaults, version: Int, records: [[String: Any]]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: ["version": version, "profiles": records])
        defaults.set(data, forKey: EqualizerStore.persistenceKey)
        return data
    }

    private func makeFixture() -> Fixture { makeFixture(output: builtIn) }

    private func makeFixture(output: AudioOutputDevice?) -> Fixture {
        let suiteName = "EqualizerStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let provider = FakeOutputProvider(output)
        return Fixture(
            suiteName: suiteName, defaults: defaults, provider: provider,
            store: EqualizerStore(defaults: defaults, outputProvider: provider)
        )
    }

    private struct Fixture {
        let suiteName: String
        let defaults: UserDefaults
        let provider: FakeOutputProvider
        let store: EqualizerStore
        func cleanUp() { defaults.removePersistentDomain(forName: suiteName) }
    }

    private final class FakeOutputProvider: AudioOutputDeviceProviding {
        private(set) var currentOutput: AudioOutputDevice?
        var onOutputChanged: (@MainActor (AudioOutputDevice?) -> Void)?
        private(set) var startCount = 0

        init(_ output: AudioOutputDevice?) { currentOutput = output }
        func start() { startCount += 1 }
        func select(_ output: AudioOutputDevice?) {
            currentOutput = output
            onOutputChanged?(output)
        }
    }
}
