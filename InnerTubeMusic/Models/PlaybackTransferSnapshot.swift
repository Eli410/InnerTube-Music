import Foundation

/// A destination-independent description of playback that can be moved to
/// another signed-in device. Stream URLs and AVFoundation objects are
/// deliberately absent: the receiving device resolves its own media source.
struct PlaybackTransferSnapshot: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let sessionID: UUID
    let transferID: UUID
    let sourceDeviceID: String
    let sourceDeviceName: String
    let ownershipRevision: Int64
    let capturedAt: Date
    let tracks: [Track]
    let currentIndex: Int
    let position: Double
    let duration: Double
    let shouldResume: Bool
    let automixTrackIDs: Set<String>
    let homeGeneratedTrackIDs: Set<String>
    let rotationTrackIDs: Set<String>
    let seenTrackIDs: Set<String>
    let preferredAutomixSeedID: String?

    var currentTrack: Track? {
        tracks.indices.contains(currentIndex) ? tracks[currentIndex] : nil
    }

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        sessionID: UUID,
        transferID: UUID,
        sourceDeviceID: String,
        sourceDeviceName: String,
        ownershipRevision: Int64,
        capturedAt: Date = Date(),
        tracks: [Track],
        currentIndex: Int,
        position: Double,
        duration: Double,
        shouldResume: Bool,
        automixTrackIDs: Set<String>,
        homeGeneratedTrackIDs: Set<String>,
        rotationTrackIDs: Set<String> = [],
        seenTrackIDs: Set<String>,
        preferredAutomixSeedID: String?
    ) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.transferID = transferID
        self.sourceDeviceID = sourceDeviceID
        self.sourceDeviceName = sourceDeviceName
        self.ownershipRevision = ownershipRevision
        self.capturedAt = capturedAt
        self.tracks = tracks
        self.currentIndex = currentIndex
        self.position = position
        self.duration = duration
        self.shouldResume = shouldResume
        self.automixTrackIDs = automixTrackIDs
        self.homeGeneratedTrackIDs = homeGeneratedTrackIDs
        self.rotationTrackIDs = rotationTrackIDs
        self.seenTrackIDs = seenTrackIDs
        self.preferredAutomixSeedID = preferredAutomixSeedID
    }

    @discardableResult
    func validated() throws -> Self {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ValidationError.unsupportedSchemaVersion(schemaVersion)
        }
        guard !sourceDeviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.missingSourceDeviceID
        }
        guard !sourceDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.missingSourceDeviceName
        }
        guard ownershipRevision >= 0 else {
            throw ValidationError.invalidOwnershipRevision
        }
        guard capturedAt.timeIntervalSinceReferenceDate.isFinite else {
            throw ValidationError.invalidCaptureDate
        }
        guard !tracks.isEmpty else {
            throw ValidationError.emptyQueue
        }
        guard tracks.indices.contains(currentIndex) else {
            throw ValidationError.invalidCurrentIndex
        }
        guard position.isFinite, position >= 0 else {
            throw ValidationError.invalidPosition
        }
        guard duration.isFinite, duration >= 0 else {
            throw ValidationError.invalidDuration
        }
        guard duration == 0 || position <= duration + 0.5 else {
            throw ValidationError.positionExceedsDuration
        }
        return self
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sessionID
        case transferID
        case sourceDeviceID
        case sourceDeviceName
        case ownershipRevision
        case capturedAt
        case tracks
        case currentIndex
        case position
        case duration
        case shouldResume
        case automixTrackIDs
        case homeGeneratedTrackIDs
        case rotationTrackIDs
        case seenTrackIDs
        case preferredAutomixSeedID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        sessionID = try container.decode(UUID.self, forKey: .sessionID)
        transferID = try container.decode(UUID.self, forKey: .transferID)
        sourceDeviceID = try container.decode(String.self, forKey: .sourceDeviceID)
        sourceDeviceName = try container.decode(String.self, forKey: .sourceDeviceName)
        ownershipRevision = try container.decode(Int64.self, forKey: .ownershipRevision)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        tracks = try container.decode([Track].self, forKey: .tracks)
        currentIndex = try container.decode(Int.self, forKey: .currentIndex)
        position = try container.decode(Double.self, forKey: .position)
        duration = try container.decode(Double.self, forKey: .duration)
        shouldResume = try container.decode(Bool.self, forKey: .shouldResume)
        automixTrackIDs = try container.decode(Set<String>.self, forKey: .automixTrackIDs)
        homeGeneratedTrackIDs = try container.decode(
            Set<String>.self,
            forKey: .homeGeneratedTrackIDs
        )
        rotationTrackIDs = try container.decodeIfPresent(
            Set<String>.self,
            forKey: .rotationTrackIDs
        ) ?? []
        seenTrackIDs = try container.decode(Set<String>.self, forKey: .seenTrackIDs)
        preferredAutomixSeedID = try container.decodeIfPresent(
            String.self,
            forKey: .preferredAutomixSeedID
        )
        try validated()
    }
}

extension PlaybackTransferSnapshot {
    enum ValidationError: LocalizedError, Equatable {
        case unsupportedSchemaVersion(Int)
        case missingSourceDeviceID
        case missingSourceDeviceName
        case invalidOwnershipRevision
        case invalidCaptureDate
        case emptyQueue
        case invalidCurrentIndex
        case invalidPosition
        case invalidDuration
        case positionExceedsDuration

        var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                "Playback transfer version \(version) is not supported."
            case .missingSourceDeviceID:
                "The playback transfer does not identify its source device."
            case .missingSourceDeviceName:
                "The playback transfer does not name its source device."
            case .invalidOwnershipRevision:
                "The playback transfer has an invalid ownership revision."
            case .invalidCaptureDate:
                "The playback transfer has an invalid capture date."
            case .emptyQueue:
                "The playback transfer queue is empty."
            case .invalidCurrentIndex:
                "The playback transfer's current queue position is invalid."
            case .invalidPosition:
                "The playback transfer's play position is invalid."
            case .invalidDuration:
                "The playback transfer's duration is invalid."
            case .positionExceedsDuration:
                "The playback transfer's play position is past the end of the track."
            }
        }
    }
}
