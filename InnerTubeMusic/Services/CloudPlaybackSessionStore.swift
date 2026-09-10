import CloudKit
import Foundation
import Security

enum CloudPlaybackSessionStoreError: LocalizedError {
    case missingEntitlement
    case accountUnavailable(CKAccountStatus)
    case recordConflict
    case missingRecordVersion
    case corruptSession
    case missingSnapshot
    case immutableSnapshotConflict
    case malformedCloudResponse

    var errorDescription: String? {
        switch self {
        case .missingEntitlement:
            "Playback Handoff is unavailable in this build."
        case .accountUnavailable(let status):
            switch status {
            case .noAccount:
                "Sign in to iCloud to use playback Handoff."
            case .restricted:
                "This iCloud account is restricted and cannot use playback Handoff."
            case .couldNotDetermine, .temporarilyUnavailable:
                "iCloud is temporarily unavailable. Try again in a moment."
            case .available:
                "iCloud is unavailable."
            @unknown default:
                "iCloud is unavailable."
            }
        case .recordConflict:
            "Playback ownership changed on another device."
        case .missingRecordVersion:
            "CloudKit did not return a playback record version."
        case .corruptSession:
            "The iCloud playback session is damaged or from an unsupported version."
        case .missingSnapshot:
            "The transferred playback queue is no longer available."
        case .immutableSnapshotConflict:
            "A different playback queue already exists for this transfer."
        case .malformedCloudResponse:
            "CloudKit returned an incomplete playback response."
        }
    }
}

/// Production private-CloudKit implementation. The coordinator depends only on
/// `PlaybackSessionStoring`, so tests can use a deterministic in-memory store.
///
/// One small record is updated with compare-and-swap semantics. Complete queue
/// snapshots live in separate immutable CKAsset records so large queues are not
/// constrained by CloudKit's inline `Bytes` field size.
actor CloudPlaybackSessionStore: PlaybackSessionStoring {
    static let containerIdentifier = "iCloud.com.eli.innertubemusic"
    static let zoneName = "PlaybackHandoff"
    static let sessionRecordName = "CurrentPlaybackSession"
    static let sessionRecordType = "PlaybackHandoffSession"
    static let snapshotRecordType = "PlaybackHandoffSnapshot"
    static let subscriptionID = "PlaybackHandoffZoneChanges-v1"

    private enum Field {
        static let payload = "payload"
        static let schemaVersion = "schemaVersion"
        static let state = "state"
        static let ownerDeviceID = "ownerDeviceID"
        static let pendingDeviceID = "pendingDeviceID"
        static let updatedAt = "updatedAt"
        static let snapshotAsset = "snapshotAsset"
        static let snapshotID = "snapshotID"
    }

    private let containerIdentifier: String
    private let injectedContainer: CKContainer?
    private var resolvedContainer: CKContainer?
    private var resolvedDatabase: CKDatabase?
    private let zoneID: CKRecordZone.ID
    private let sessionRecordID: CKRecord.ID
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var isPrepared = false

    init(
        containerIdentifier: String = CloudPlaybackSessionStore.containerIdentifier,
        zoneName: String = CloudPlaybackSessionStore.zoneName
    ) {
        self.containerIdentifier = containerIdentifier
        injectedContainer = nil
        zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        sessionRecordID = CKRecord.ID(
            recordName: CloudPlaybackSessionStore.sessionRecordName,
            zoneID: zoneID
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        decoder = JSONDecoder()
    }

    /// Explicit injection remains available for integration tests and alternate
    /// containers. The default initializer intentionally stores only an
    /// identifier so an entitlement-free test host never constructs CloudKit.
    init(
        container: CKContainer,
        zoneName: String = CloudPlaybackSessionStore.zoneName
    ) {
        containerIdentifier = CloudPlaybackSessionStore.containerIdentifier
        injectedContainer = container
        resolvedContainer = container
        resolvedDatabase = container.privateCloudDatabase
        zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        sessionRecordID = CKRecord.ID(
            recordName: CloudPlaybackSessionStore.sessionRecordName,
            zoneID: zoneID
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        decoder = JSONDecoder()
    }

    func prepare() async throws {
        guard !isPrepared else { return }

        let (container, database) = try resolveCloudResources()

        let status = try await container.accountStatus()
        guard status == .available else {
            throw CloudPlaybackSessionStoreError.accountUnavailable(status)
        }

        let zone = CKRecordZone(zoneID: zoneID)
        let zoneResults = try await database.modifyRecordZones(
            saving: [zone],
            deleting: []
        )
        guard let zoneResult = zoneResults.saveResults[zoneID] else {
            throw CloudPlaybackSessionStoreError.malformedCloudResponse
        }
        _ = try zoneResult.get()

        try await installSubscriptionIfNeeded()
        isPrepared = true
    }

    func fetchSession() async throws -> VersionedPlaybackHandoffSession? {
        try await prepare()
        guard let record = try await fetchRecordIfPresent(id: sessionRecordID) else {
            return nil
        }
        return try versionedSession(from: record)
    }

    func saveSession(
        _ session: PlaybackHandoffSession,
        condition: PlaybackHandoffSaveCondition
    ) async throws -> VersionedPlaybackHandoffSession {
        try await prepare()
        let database = try requiredDatabase()

        let record: CKRecord
        switch condition {
        case .createIfMissing:
            record = CKRecord(
                recordType: Self.sessionRecordType,
                recordID: sessionRecordID
            )
        case .ifUnchanged(let expectedVersion):
            guard let current = try await fetchRecordIfPresent(id: sessionRecordID) else {
                throw CloudPlaybackSessionStoreError.recordConflict
            }
            guard current.recordChangeTag == expectedVersion else {
                throw CloudPlaybackSessionStoreError.recordConflict
            }
            record = current
        }

        try apply(session, to: record)

        do {
            let results = try await database.modifyRecords(
                saving: [record],
                deleting: [],
                savePolicy: .ifServerRecordUnchanged,
                atomically: true
            )
            guard let result = results.saveResults[sessionRecordID] else {
                throw CloudPlaybackSessionStoreError.malformedCloudResponse
            }
            return try versionedSession(from: result.get())
        } catch {
            throw translated(error)
        }
    }

    func saveSnapshot(_ data: Data, id: UUID) async throws {
        try await prepare()
        let database = try requiredDatabase()
        let recordID = snapshotRecordID(id)
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-handoff-\(id.uuidString)")
            .appendingPathExtension("json")
        try data.write(to: temporaryURL, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        let record = CKRecord(recordType: Self.snapshotRecordType, recordID: recordID)
        record[Field.snapshotAsset] = CKAsset(fileURL: temporaryURL)
        record[Field.snapshotID] = id.uuidString as CKRecordValue

        do {
            let results = try await database.modifyRecords(
                saving: [record],
                deleting: [],
                savePolicy: .ifServerRecordUnchanged,
                atomically: true
            )
            guard let result = results.saveResults[recordID] else {
                throw CloudPlaybackSessionStoreError.malformedCloudResponse
            }
            _ = try result.get()
        } catch {
            let resolved = translated(error)
            guard let storeError = resolved as? CloudPlaybackSessionStoreError,
                  case .recordConflict = storeError else {
                throw resolved
            }

            // A source can repeat the immutable write after losing a session CAS.
            // Treat an identical existing asset as success; never overwrite it.
            let existing = try await fetchSnapshot(id: id)
            guard existing == data else {
                throw CloudPlaybackSessionStoreError.immutableSnapshotConflict
            }
        }
    }

    func fetchSnapshot(id: UUID) async throws -> Data {
        try await prepare()
        guard let record = try await fetchRecordIfPresent(id: snapshotRecordID(id)),
              let asset = record[Field.snapshotAsset] as? CKAsset,
              let fileURL = asset.fileURL else {
            throw CloudPlaybackSessionStoreError.missingSnapshot
        }
        return try Data(contentsOf: fileURL, options: [.mappedIfSafe])
    }

    func deleteSnapshot(id: UUID) async throws {
        try await prepare()
        let database = try requiredDatabase()
        let recordID = snapshotRecordID(id)
        do {
            let results = try await database.modifyRecords(
                saving: [],
                deleting: [recordID],
                savePolicy: .ifServerRecordUnchanged,
                atomically: true
            )
            guard let result = results.deleteResults[recordID] else {
                throw CloudPlaybackSessionStoreError.malformedCloudResponse
            }
            _ = try result.get()
        } catch let error as CKError where error.code == .unknownItem {
            return
        } catch {
            throw error
        }
    }

    private func installSubscriptionIfNeeded() async throws {
        let database = try requiredDatabase()
        let existing = try await database.subscriptions(for: [Self.subscriptionID])
        if let result = existing[Self.subscriptionID] {
            do {
                _ = try result.get()
                return
            } catch let error as CKError where error.code == .unknownItem {
                // Install below.
            }
        }

        let subscription = CKRecordZoneSubscription(
            zoneID: zoneID,
            subscriptionID: Self.subscriptionID
        )
        let notification = CKSubscription.NotificationInfo()
        notification.shouldSendContentAvailable = true
        subscription.notificationInfo = notification

        let results = try await database.modifySubscriptions(
            saving: [subscription],
            deleting: []
        )
        guard let result = results.saveResults[Self.subscriptionID] else {
            throw CloudPlaybackSessionStoreError.malformedCloudResponse
        }
        _ = try result.get()
    }

    private func fetchRecordIfPresent(id: CKRecord.ID) async throws -> CKRecord? {
        let database = try requiredDatabase()
        do {
            let results = try await database.records(for: [id])
            guard let result = results[id] else {
                throw CloudPlaybackSessionStoreError.malformedCloudResponse
            }
            return try result.get()
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    private func apply(_ session: PlaybackHandoffSession, to record: CKRecord) throws {
        record[Field.payload] = try encoder.encode(session) as CKRecordValue
        record[Field.schemaVersion] = NSNumber(value: session.schemaVersion)
        record[Field.state] = session.state.rawValue as CKRecordValue
        record[Field.ownerDeviceID] = session.owner.id as CKRecordValue
        if let pendingDeviceID = session.request?.destination.id {
            record[Field.pendingDeviceID] = pendingDeviceID as CKRecordValue
        } else {
            record[Field.pendingDeviceID] = nil
        }
        record[Field.updatedAt] = session.updatedAt as CKRecordValue
    }

    private func versionedSession(from record: CKRecord) throws -> VersionedPlaybackHandoffSession {
        guard let data = record[Field.payload] as? Data,
              let version = record.recordChangeTag else {
            throw CloudPlaybackSessionStoreError.missingRecordVersion
        }
        let session: PlaybackHandoffSession
        do {
            session = try decoder.decode(PlaybackHandoffSession.self, from: data)
        } catch {
            throw CloudPlaybackSessionStoreError.corruptSession
        }
        guard session.schemaVersion == PlaybackHandoffSession.currentSchemaVersion else {
            throw CloudPlaybackSessionStoreError.corruptSession
        }
        return VersionedPlaybackHandoffSession(session: session, version: version)
    }

    private func snapshotRecordID(_ id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "Snapshot-\(id.uuidString)", zoneID: zoneID)
    }

    private func translated(_ error: Error) -> Error {
        guard let cloudError = error as? CKError else { return error }
        switch cloudError.code {
        case .serverRecordChanged, .batchRequestFailed, .constraintViolation:
            return CloudPlaybackSessionStoreError.recordConflict
        default:
            return cloudError
        }
    }

    private func resolveCloudResources() throws -> (CKContainer, CKDatabase) {
        if let resolvedContainer, let resolvedDatabase {
            return (resolvedContainer, resolvedDatabase)
        }

        guard Self.processHasCloudKitEntitlement(
            containerIdentifier: containerIdentifier
        ) else {
            throw CloudPlaybackSessionStoreError.missingEntitlement
        }

        // CKContainer raises an Objective-C exception (rather than a catchable
        // Swift error) when the process lacks CloudKit entitlements. Construct
        // it only after the capability preflight above succeeds.
        let container = injectedContainer ?? CKContainer(identifier: containerIdentifier)
        let database = container.privateCloudDatabase
        resolvedContainer = container
        resolvedDatabase = database
        return (container, database)
    }

    private func requiredDatabase() throws -> CKDatabase {
        guard let resolvedDatabase else {
            throw CloudPlaybackSessionStoreError.missingEntitlement
        }
        return resolvedDatabase
    }

    nonisolated static func processHasCloudKitEntitlement(
        containerIdentifier: String = CloudPlaybackSessionStore.containerIdentifier
    ) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil,
              environment["XCInjectBundleInto"] == nil,
              NSClassFromString("XCTestCase") == nil else {
            return false
        }

#if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let containerValue = SecTaskCopyValueForEntitlement(
                  task,
                  "com.apple.developer.icloud-container-identifiers" as CFString,
                  nil
              ),
              let serviceValue = SecTaskCopyValueForEntitlement(
                  task,
                  "com.apple.developer.icloud-services" as CFString,
                  nil
              ),
              let containers = containerValue as? [String],
              let services = serviceValue as? [String] else {
            return false
        }

        return containers.contains(containerIdentifier) && services.contains("CloudKit")
#elseif targetEnvironment(simulator)
        // The public iOS Security SDK does not expose SecTask entitlement
        // inspection. An unsigned simulator product has no CodeResources and
        // must not call CKContainer, which otherwise raises an exception.
        let signature = Bundle.main.bundleURL
            .appendingPathComponent("_CodeSignature", isDirectory: true)
            .appendingPathComponent("CodeResources", isDirectory: false)
        return FileManager.default.fileExists(atPath: signature.path)
#else
        // Installed device applications are always signed. The production
        // target declares this container and the CloudKit service entitlement.
        return true
#endif
    }
}
