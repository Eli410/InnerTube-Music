import Foundation
#if os(iOS)
import UIKit
#endif

enum PlaybackHandoffPlatform: String, Codable, Sendable {
    case iOS
    case macOS
    case unknown

    static var current: PlaybackHandoffPlatform {
#if os(iOS)
        .iOS
#elseif os(macOS)
        .macOS
#else
        .unknown
#endif
    }

    var displayName: String {
        switch self {
        case .iOS:
            "iPhone or iPad"
        case .macOS:
            "Mac"
        case .unknown:
            "device"
        }
    }
}

struct PlaybackHandoffDevice: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let platform: PlaybackHandoffPlatform

    @MainActor
    static func persistent(
        defaults: UserDefaults = .standard,
        idKey: String = "PlaybackHandoff.DeviceID"
    ) -> PlaybackHandoffDevice {
        let id: String
        if let storedID = defaults.string(forKey: idKey), !storedID.isEmpty {
            id = storedID
        } else {
            id = UUID().uuidString
            defaults.set(id, forKey: idKey)
        }

#if os(iOS)
        let proposedName = UIDevice.current.name
#elseif os(macOS)
        let proposedName = Host.current().localizedName ?? "This Mac"
#else
        let proposedName = "This Device"
#endif
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return PlaybackHandoffDevice(
            id: id,
            name: name.isEmpty ? PlaybackHandoffPlatform.current.displayName : name,
            platform: .current
        )
    }
}

struct PlaybackHandoffTrackSummary: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: String
    let artistCreditNames: [String]?
    let albumName: String?
    let position: Double
    let duration: Double
    let isPlaying: Bool
    let capturedAt: Date

    init(
        track: Track,
        position: Double,
        duration: Double,
        isPlaying: Bool,
        capturedAt: Date = Date()
    ) {
        self.id = track.id
        self.title = track.title
        self.artist = track.artist
        self.artworkURL = track.artworkURL
        artistCreditNames = track.artistCredits?.map(\.name)
        albumName = track.albumName
        self.position = position.isFinite ? max(position, 0) : 0
        self.duration = duration.isFinite ? max(duration, 0) : 0
        self.isPlaying = isPlaying
        self.capturedAt = capturedAt
    }

    func estimatedPosition(at date: Date = Date()) -> Double {
        let estimate = isPlaying
            ? position + max(date.timeIntervalSince(capturedAt), 0)
            : position
        return duration > 0 ? min(estimate, duration) : estimate
    }

    func reportingPlayback(
        _ isPlaying: Bool,
        capturedAt: Date = Date()
    ) -> PlaybackHandoffTrackSummary {
        PlaybackHandoffTrackSummary(
            track: lyricsLookupTrack,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            capturedAt: capturedAt
        )
    }

    /// Freezes a playing presence at the position it has reached at `date`.
    /// This is used when a takeover request starts so every device stops
    /// advancing its preview without losing the source's separately captured
    /// resume intent.
    func paused(at date: Date = Date()) -> PlaybackHandoffTrackSummary {
        PlaybackHandoffTrackSummary(
            track: lyricsLookupTrack,
            position: estimatedPosition(at: date),
            duration: duration,
            isPlaying: false,
            capturedAt: date
        )
    }

    /// Lyrics are resolved independently on the viewing device. Keeping this
    /// lookup track separate from the local player avoids replacing the lyrics
    /// retained for that device's paused queue after ownership moves away.
    var lyricsLookupTrack: Track {
        Track(
            id: id,
            title: title,
            artist: artist,
            artworkURL: artworkURL,
            duration: duration,
            artistCredits: artistCreditNames?.map {
                TrackArtistCredit(id: nil, name: $0, artworkURL: nil)
            },
            albumName: albumName
        )
    }
}

struct RemotePlaybackSummary: Codable, Equatable, Sendable {
    let sessionID: UUID
    let owner: PlaybackHandoffDevice
    let ownershipRevision: Int64
    let track: PlaybackHandoffTrackSummary?
    let updatedAt: Date
}

enum PlaybackHandoffSessionState: String, Codable, Sendable {
    case active
    case requested
    // Schema-1 builds briefly emitted these prewarming states. Current builds
    // never create them, but must keep decoding them long enough to roll an
    // interrupted legacy transfer back to its active owner.
    case warming
    case ready
    case prepared

    var requiresLegacyRecovery: Bool {
        switch self {
        case .warming, .ready:
            true
        case .active, .requested, .prepared:
            false
        }
    }
}

struct PlaybackHandoffRequest: Codable, Equatable, Sendable {
    let id: UUID
    let destination: PlaybackHandoffDevice
    let requestedAt: Date
    let expiresAt: Date

    func isExpired(at date: Date = Date()) -> Bool {
        expiresAt <= date
    }
}

/// The small, mutable CloudKit record used as the ownership lock. The full queue
/// is stored separately as an immutable asset and referenced by `snapshotID`.
struct PlaybackHandoffSession: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let sessionID: UUID
    let owner: PlaybackHandoffDevice
    let ownershipRevision: Int64
    let state: PlaybackHandoffSessionState
    let request: PlaybackHandoffRequest?
    let snapshotID: UUID?
    let summary: PlaybackHandoffTrackSummary?
    /// Briefly blocks another device from treating a just-claimed, still-paused
    /// destination as abandoned playback. Missing values decode as `nil`, so
    /// existing schema-1 records remain compatible.
    let playbackReservedUntil: Date?
    let updatedAt: Date

    init(
        schemaVersion: Int = PlaybackHandoffSession.currentSchemaVersion,
        sessionID: UUID,
        owner: PlaybackHandoffDevice,
        ownershipRevision: Int64,
        state: PlaybackHandoffSessionState,
        request: PlaybackHandoffRequest?,
        snapshotID: UUID?,
        summary: PlaybackHandoffTrackSummary?,
        playbackReservedUntil: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.owner = owner
        self.ownershipRevision = ownershipRevision
        self.state = state
        self.request = request
        self.snapshotID = snapshotID
        self.summary = summary
        self.playbackReservedUntil = playbackReservedUntil
        self.updatedAt = updatedAt
    }

    var remoteSummary: RemotePlaybackSummary {
        RemotePlaybackSummary(
            sessionID: sessionID,
            owner: owner,
            ownershipRevision: ownershipRevision,
            track: summary,
            updatedAt: updatedAt
        )
    }

    var hasActivePlayingSummary: Bool {
        state == .active
            && request == nil
            && snapshotID == nil
            && summary?.isPlaying == true
    }

    var canYieldToLocalPlayback: Bool {
        canYieldToLocalPlayback(at: Date())
    }

    func canYieldToLocalPlayback(at date: Date) -> Bool {
        let reservationHasExpired = playbackReservedUntil.map { $0 <= date } ?? true
        return state == .active
            && request == nil
            && snapshotID == nil
            && summary?.isPlaying != true
            && reservationHasExpired
    }
}

struct VersionedPlaybackHandoffSession: Equatable, Sendable {
    let session: PlaybackHandoffSession
    /// An opaque CloudKit record change tag. Callers must pass this back for a
    /// compare-and-swap update and must not interpret it.
    let version: String
}

enum PlaybackHandoffSaveCondition: Equatable, Sendable {
    case createIfMissing
    case ifUnchanged(version: String)
}

protocol PlaybackSessionStoring: AnyObject {
    func prepare() async throws
    func fetchSession() async throws -> VersionedPlaybackHandoffSession?
    func saveSession(
        _ session: PlaybackHandoffSession,
        condition: PlaybackHandoffSaveCondition
    ) async throws -> VersionedPlaybackHandoffSession
    func saveSnapshot(_ data: Data, id: UUID) async throws
    func fetchSnapshot(id: UUID) async throws -> Data
    func deleteSnapshot(id: UUID) async throws
}

enum PlaybackHandoffTransferPhase: String, Equatable, Sendable {
    case idle
    case requesting
    case waitingForSource
    case preparingSource
    case restoring
    case claiming
    case completing
    case rollingBack
    case failed

    var isInProgress: Bool {
        switch self {
        case .idle, .failed:
            false
        case .requesting, .waitingForSource, .preparingSource,
             .restoring, .claiming, .completing, .rollingBack:
            true
        }
    }
}

enum PlaybackHandoffRemoteNotificationOutcome: Equatable, Sendable {
    case newData
    case noData
    case failed
}

enum PlaybackHandoffError: LocalizedError, Equatable {
    case unavailable
    case noRemotePlayback
    case staleActivity
    case requestInProgress(deviceName: String)
    case requestExpired
    case sourceDidNotAcknowledge(deviceName: String)
    case invalidSession
    case invalidSnapshot
    case ownershipChanged
    case streamUnavailable
    case remoteRollback(String?)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Playback Handoff is unavailable. Check that iCloud Drive is enabled and try again."
        case .noRemotePlayback:
            "There is no playback on another device to take over."
        case .staleActivity:
            "This Handoff activity is out of date. Open the app to use the current playback."
        case .requestInProgress(let deviceName):
            "Playback is already being moved to \(deviceName)."
        case .requestExpired:
            "The playback transfer expired. Try again."
        case .sourceDidNotAcknowledge(let deviceName):
            "Couldn't stop playback on \(deviceName)."
        case .invalidSession:
            "The remote playback session is no longer valid."
        case .invalidSnapshot:
            "The remote playback queue could not be restored."
        case .ownershipChanged:
            "Another device changed playback while the transfer was in progress."
        case .streamUnavailable:
            "The nearby Handoff connection could not be opened."
        case .remoteRollback(let message):
            message ?? "The other device canceled the playback transfer."
        }
    }
}

enum PlaybackHandoffActivityKeys {
    static let activityType = "com.eli.innertubemusic.playback-continuation"
    static let sessionID = "playbackSessionID"
    static let ownerDeviceID = "ownerDeviceID"
    static let ownerDeviceName = "ownerDeviceName"
    static let ownerPlatform = "ownerPlatform"
    static let ownershipRevision = "ownershipRevision"
    static let trackID = "trackID"
    static let trackTitle = "trackTitle"
    static let trackArtist = "trackArtist"
}

/// The ownership identity embedded in an advertised `NSUserActivity`. Native
/// Handoff is only a discovery hint; the coordinator must match all three
/// values against a freshly fetched CloudKit record before requesting transfer.
struct PlaybackHandoffActivityIdentity: Equatable, Sendable {
    let sessionID: UUID
    let ownerDeviceID: String
    let ownershipRevision: Int64

    init?(userInfo: [AnyHashable: Any]?) {
        guard let userInfo,
              let sessionIDValue = userInfo[PlaybackHandoffActivityKeys.sessionID] as? String,
              let sessionID = UUID(uuidString: sessionIDValue),
              let ownerDeviceID = userInfo[
                  PlaybackHandoffActivityKeys.ownerDeviceID
              ] as? String,
              !ownerDeviceID.isEmpty else {
            return nil
        }

        let revisionValue = userInfo[PlaybackHandoffActivityKeys.ownershipRevision]
        let ownershipRevision: Int64
        if let number = revisionValue as? NSNumber {
            ownershipRevision = number.int64Value
        } else if let string = revisionValue as? String,
                  let revision = Int64(string) {
            ownershipRevision = revision
        } else {
            return nil
        }
        guard ownershipRevision >= 0 else { return nil }

        self.sessionID = sessionID
        self.ownerDeviceID = ownerDeviceID
        self.ownershipRevision = ownershipRevision
    }

    func matches(_ session: PlaybackHandoffSession) -> Bool {
        session.sessionID == sessionID
            && session.owner.id == ownerDeviceID
            && session.ownershipRevision == ownershipRevision
    }
}

struct PlaybackHandoffStreamMessage: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case request
        // Older schema-1 peers can still send these while one device is being
        // updated. Current builds only decode them and refresh CloudKit.
        case warming
        case ready
        case prepared
        case committed
        case rollback
        case refresh
    }

    let kind: Kind
    let requestID: UUID
    let sessionID: UUID
    let sender: PlaybackHandoffDevice
    let ownershipRevision: Int64
    let snapshotID: UUID?
    let errorMessage: String?

    init(
        kind: Kind,
        requestID: UUID,
        sessionID: UUID,
        sender: PlaybackHandoffDevice,
        ownershipRevision: Int64,
        snapshotID: UUID? = nil,
        errorMessage: String? = nil
    ) {
        self.kind = kind
        self.requestID = requestID
        self.sessionID = sessionID
        self.sender = sender
        self.ownershipRevision = ownershipRevision
        self.snapshotID = snapshotID
        self.errorMessage = errorMessage
    }
}
