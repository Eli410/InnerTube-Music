import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

struct ErrorLogEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let source: String
    let message: String
    let details: String?
    let errorDomain: String?
    let errorCode: Int?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        source: String,
        message: String,
        details: String? = nil,
        errorDomain: String? = nil,
        errorCode: Int? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.message = message
        self.details = details
        self.errorDomain = errorDomain
        self.errorCode = errorCode
    }
}

enum AppErrorReporter {
    typealias Handler = @Sendable (ErrorLogEntry) -> Void

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var pendingEntries: [ErrorLogEntry] = []
    private static let maximumPendingEntryCount = 50

    static func install(_ handler: @escaping Handler) {
        let pending: [ErrorLogEntry] = lock.withLock {
            self.handler = handler
            let pending = pendingEntries
            pendingEntries.removeAll()
            return pending
        }
        pending.forEach(handler)
    }

    static func record(
        _ error: Error,
        source: String,
        message: String? = nil,
        details: String? = nil
    ) {
        guard !isCancellation(error) else { return }
        let nsError = error as NSError
        var detailLines: [String] = []
        if let details, !details.isEmpty {
            detailLines.append(details)
        }
        if let reason = nsError.localizedFailureReason, !reason.isEmpty {
            detailLines.append("Reason: \(reason)")
        }
        if let suggestion = nsError.localizedRecoverySuggestion, !suggestion.isEmpty {
            detailLines.append("Suggestion: \(suggestion)")
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            detailLines.append(
                "Underlying: \(underlying.domain) \(underlying.code) — \(underlying.localizedDescription)"
            )
        }
        submit(ErrorLogEntry(
            source: sanitized(source),
            message: sanitized(message ?? nsError.localizedDescription),
            details: detailLines.isEmpty ? nil : sanitized(detailLines.joined(separator: "\n")),
            errorDomain: sanitized(nsError.domain),
            errorCode: nsError.code
        ))
    }

    static func record(
        message: String,
        source: String,
        details: String? = nil,
        errorDomain: String? = nil,
        errorCode: Int? = nil
    ) {
        submit(ErrorLogEntry(
            source: sanitized(source),
            message: sanitized(message),
            details: details.map(sanitized),
            errorDomain: errorDomain.map(sanitized),
            errorCode: errorCode
        ))
    }

    private static func submit(_ entry: ErrorLogEntry) {
        let installedHandler: Handler? = lock.withLock {
            guard let handler else {
                pendingEntries.append(entry)
                if pendingEntries.count > maximumPendingEntryCount {
                    pendingEntries.removeFirst(
                        pendingEntries.count - maximumPendingEntryCount
                    )
                }
                return nil
            }
            return handler
        }
        installedHandler?(entry)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        return error is CancellationError ||
            (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) ||
            (error as? URLError)?.code == .cancelled
    }

    private static func sanitized(_ value: String) -> String {
        let withoutURLQueries = value.replacingOccurrences(
            of: #"(https?://[^\s?]+)\?[^\s]+"#,
            with: "$1?<redacted>",
            options: .regularExpression
        )
        let withoutSecrets = withoutURLQueries.replacingOccurrences(
            of: #"(?i)(authorization|token|pot|signature|sig|key)=([^\s&,]+)"#,
            with: "$1=<redacted>",
            options: .regularExpression
        )
        return String(withoutSecrets.prefix(4_000))
    }
}

@MainActor
final class ErrorLogStore: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "ErrorLog"
    )

    @Published private(set) var entries: [ErrorLogEntry] = []

    private let fileURL: URL
    private let maximumEntries: Int
    private let fileManager: FileManager

    init(
        fileURL: URL? = nil,
        maximumEntries: Int = 250,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.fileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
        self.maximumEntries = max(maximumEntries, 1)
        load()
    }

    func record(_ entry: ErrorLogEntry) {
        entries.insert(entry, at: 0)
        if entries.count > maximumEntries {
            entries.removeSubrange(maximumEntries...)
        }
        persist()
    }

    func record(
        _ error: Error,
        source: String,
        message: String? = nil,
        timestamp: Date = Date()
    ) {
        let nsError = error as NSError
        record(ErrorLogEntry(
            timestamp: timestamp,
            source: source,
            message: message ?? nsError.localizedDescription,
            errorDomain: nsError.domain,
            errorCode: nsError.code
        ))
    }

    func clear() {
        entries.removeAll()
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            try fileManager.removeItem(at: fileURL)
        } catch {
            Self.logger.error(
                "Unable to clear the persistent error log: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    var exportText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info?["CFBundleVersion"] as? String ?? "Unknown"
#if canImport(UIKit)
        let platformLines = [
            "Device: \(UIDevice.current.model)",
            "System: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        ]
#else
        let platformLines = [
            "Device: Mac",
            "System: \(ProcessInfo.processInfo.operatingSystemVersionString)"
        ]
#endif
        var lines = [
            "InnerTube Music Diagnostics",
            "App: \(version) (\(build))",
        ] + platformLines + ["Entries: \(entries.count)"]
        let formatter = ISO8601DateFormatter()
        for entry in entries {
            lines.append("")
            lines.append("[\(formatter.string(from: entry.timestamp))] \(entry.source)")
            lines.append(entry.message)
            if let errorDomain = entry.errorDomain, let errorCode = entry.errorCode {
                lines.append("Error: \(errorDomain) (\(errorCode))")
            }
            if let details = entry.details, !details.isEmpty {
                lines.append(details)
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func defaultFileURL(fileManager: FileManager) -> URL {
        let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory
        return baseURL
            .appendingPathComponent("InnerTubeMusic", isDirectory: true)
            .appendingPathComponent("error-log.json")
    }

    private func load() {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            entries = Array(
                try JSONDecoder().decode([ErrorLogEntry].self, from: data)
                    .sorted { $0.timestamp > $1.timestamp }
                    .prefix(maximumEntries)
            )
        } catch {
            entries = []
            Self.logger.error(
                "Unable to load the persistent error log: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func persist() {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error(
                "Unable to persist the error log: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}

enum PlaybackLoadOutcome: String, Codable, Equatable, Sendable {
    case playing
    case prepared
    case failed
    case cancelled
    case unconfirmed

    var title: String {
        switch self {
        case .playing:
            "Playing"
        case .prepared:
            "Prepared"
        case .failed:
            "Failed"
        case .cancelled:
            "Cancelled"
        case .unconfirmed:
            "Timing unconfirmed"
        }
    }
}

enum PlaybackPreloadState: String, Codable, Equatable, Sendable {
    case notPreloaded
    case inProgress
    case sourceReady
    case prefixReady
    case mediaReady
    case playerItemPreparing
    case playerItemReady

    var title: String {
        switch self {
        case .notPreloaded:
            "No"
        case .inProgress:
            "In progress"
        case .sourceReady:
            "Source ready"
        case .prefixReady:
            "Source + audio prefix"
        case .mediaReady:
            "Full audio cached"
        case .playerItemPreparing:
            "Player item preparing"
        case .playerItemReady:
            "Player item ready"
        }
    }
}

struct PlaybackPreloadMetrics: Codable, Equatable, Sendable {
    let state: PlaybackPreloadState
    let sessionPreparationMilliseconds: Double?
    let streamLookupMilliseconds: Double?
    let streamValidationMilliseconds: Double?
    let sourceResolutionMilliseconds: Double?
    let prefixFetchMilliseconds: Double?
    let mediaFetchMilliseconds: Double?
    let totalMilliseconds: Double?
    let prefixByteCount: Int
    let mediaByteCount: Int?
    let details: String?
}

struct PlaybackLogStage: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let elapsedMilliseconds: Double
    let durationMilliseconds: Double?
    let details: String?

    init(
        id: UUID = UUID(),
        name: String,
        elapsedMilliseconds: Double,
        durationMilliseconds: Double? = nil,
        details: String? = nil
    ) {
        self.id = id
        self.name = name
        self.elapsedMilliseconds = elapsedMilliseconds
        self.durationMilliseconds = durationMilliseconds
        self.details = details
    }
}

struct PlaybackPlayerFetch: Codable, Equatable, Identifiable, Sendable {
    let requestIndex: Int
    let client: String
    let status: String
    let startOffsetMilliseconds: Double?
    let poTokenMilliseconds: Double?
    let infoStartOffsetMilliseconds: Double?
    let infoDurationMilliseconds: Double?
    let completionOffsetMilliseconds: Double?
    let durationMilliseconds: Double?
    let error: String?

    var id: String { "\(requestIndex):\(client)" }

    init(
        requestIndex: Int,
        client: String,
        status: String,
        startOffsetMilliseconds: Double? = nil,
        poTokenMilliseconds: Double? = nil,
        infoStartOffsetMilliseconds: Double? = nil,
        infoDurationMilliseconds: Double? = nil,
        completionOffsetMilliseconds: Double? = nil,
        durationMilliseconds: Double? = nil,
        error: String? = nil
    ) {
        self.requestIndex = requestIndex
        self.client = client
        self.status = status
        self.startOffsetMilliseconds = startOffsetMilliseconds
        self.poTokenMilliseconds = poTokenMilliseconds
        self.infoStartOffsetMilliseconds = infoStartOffsetMilliseconds
        self.infoDurationMilliseconds = infoDurationMilliseconds
        self.completionOffsetMilliseconds = completionOffsetMilliseconds
        self.durationMilliseconds = durationMilliseconds
        self.error = error
    }
}

struct PlaybackPOEvent: Codable, Equatable, Identifiable, Sendable {
    let stage: String
    let status: String
    let binding: String?
    let client: String?
    let detail: String?
    let startOffsetMilliseconds: Double?
    let durationMilliseconds: Double?

    var id: String {
        [
            stage,
            status,
            binding ?? "none",
            client ?? "none",
            startOffsetMilliseconds.map { String($0) } ?? "none"
        ].joined(separator: ":")
    }
}

struct PlaybackStreamCandidate: Codable, Equatable, Identifiable, Sendable {
    let client: String
    let delivery: String
    let status: String
    let candidateIndex: Int?
    let tokenBinding: String?
    let detail: String?
    let readyOffsetMilliseconds: Double?

    var id: String {
        [
            candidateIndex.map(String.init) ?? "none",
            client,
            delivery,
            status,
            tokenBinding ?? "none"
        ].joined(separator: ":")
    }

    init(
        client: String,
        delivery: String,
        status: String,
        candidateIndex: Int? = nil,
        tokenBinding: String? = nil,
        detail: String? = nil,
        readyOffsetMilliseconds: Double? = nil
    ) {
        self.client = client
        self.delivery = delivery
        self.status = status
        self.candidateIndex = candidateIndex
        self.tokenBinding = tokenBinding
        self.detail = detail
        self.readyOffsetMilliseconds = readyOffsetMilliseconds
    }
}

struct PlaybackLogEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let trackID: String
    let title: String
    let artist: String
    let preload: PlaybackPreloadMetrics
    let delivery: String?
    let bitrate: Int?
    let sourceClient: String?
    let sourceCandidateIndex: Int?
    let streamGeneration: Int?
    let playerFetches: [PlaybackPlayerFetch]?
    let poEvents: [PlaybackPOEvent]?
    let streamCandidates: [PlaybackStreamCandidate]?
    let resolutionContext: String?
    let resolutionAgeMilliseconds: Double?
    let clientPreparationMilliseconds: Double?
    let firstCandidateReadyMilliseconds: Double?
    let allPlayerRequestsSettledMilliseconds: Double?
    let bridgeCompletedMilliseconds: Double?
    let selectedPlayerCompletedMilliseconds: Double?
    let selectedCandidateReadyMilliseconds: Double?
    let blockedAfterSelectedPlayerMilliseconds: Double?
    let blockedAfterSelectedCandidateMilliseconds: Double?
    let initialNetworkPath: String?
    let finalNetworkPath: String?
    let cachedPrefixByteCount: Int
    let outcome: PlaybackLoadOutcome
    let totalMilliseconds: Double
    let observedPlayerStartMilliseconds: Double?
    let firstMediaAdvanceMilliseconds: Double?
    let initialEstimatedAudibleMilliseconds: Double?
    let initialOutputRoute: String?
    let audibleEstimateBaseMilliseconds: Double?
    let routeOutputLatencyMilliseconds: Double?
    let routeIOBufferMilliseconds: Double?
    let estimatedAudibleMilliseconds: Double?
    let outputRoute: String?
    let stages: [PlaybackLogStage]
    let failure: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        trackID: String,
        title: String,
        artist: String,
        preload: PlaybackPreloadMetrics,
        delivery: String? = nil,
        bitrate: Int? = nil,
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
        finalNetworkPath: String? = nil,
        cachedPrefixByteCount: Int = 0,
        outcome: PlaybackLoadOutcome,
        totalMilliseconds: Double,
        observedPlayerStartMilliseconds: Double? = nil,
        firstMediaAdvanceMilliseconds: Double? = nil,
        initialEstimatedAudibleMilliseconds: Double? = nil,
        initialOutputRoute: String? = nil,
        audibleEstimateBaseMilliseconds: Double? = nil,
        routeOutputLatencyMilliseconds: Double? = nil,
        routeIOBufferMilliseconds: Double? = nil,
        estimatedAudibleMilliseconds: Double? = nil,
        outputRoute: String? = nil,
        stages: [PlaybackLogStage],
        failure: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.preload = preload
        self.delivery = delivery
        self.bitrate = bitrate
        self.sourceClient = sourceClient
        self.sourceCandidateIndex = sourceCandidateIndex
        self.streamGeneration = streamGeneration
        self.playerFetches = playerFetches
        self.poEvents = poEvents
        self.streamCandidates = streamCandidates
        self.resolutionContext = resolutionContext
        self.resolutionAgeMilliseconds = resolutionAgeMilliseconds
        self.clientPreparationMilliseconds = clientPreparationMilliseconds
        self.firstCandidateReadyMilliseconds = firstCandidateReadyMilliseconds
        self.allPlayerRequestsSettledMilliseconds = allPlayerRequestsSettledMilliseconds
        self.bridgeCompletedMilliseconds = bridgeCompletedMilliseconds
        self.selectedPlayerCompletedMilliseconds = selectedPlayerCompletedMilliseconds
        self.selectedCandidateReadyMilliseconds = selectedCandidateReadyMilliseconds
        self.blockedAfterSelectedPlayerMilliseconds = blockedAfterSelectedPlayerMilliseconds
        self.blockedAfterSelectedCandidateMilliseconds = blockedAfterSelectedCandidateMilliseconds
        self.initialNetworkPath = initialNetworkPath
        self.finalNetworkPath = finalNetworkPath
        self.cachedPrefixByteCount = cachedPrefixByteCount
        self.outcome = outcome
        self.totalMilliseconds = totalMilliseconds
        self.observedPlayerStartMilliseconds = observedPlayerStartMilliseconds
        self.firstMediaAdvanceMilliseconds = firstMediaAdvanceMilliseconds
        self.initialEstimatedAudibleMilliseconds = initialEstimatedAudibleMilliseconds
        self.initialOutputRoute = initialOutputRoute
        self.audibleEstimateBaseMilliseconds = audibleEstimateBaseMilliseconds
        self.routeOutputLatencyMilliseconds = routeOutputLatencyMilliseconds
        self.routeIOBufferMilliseconds = routeIOBufferMilliseconds
        self.estimatedAudibleMilliseconds = estimatedAudibleMilliseconds
        self.outputRoute = outputRoute
        self.stages = stages
        self.failure = failure
    }
}

/// A persistent, bounded record of per-song startup timing. Entries are only
/// written after an attempt reaches an estimated route-output deadline, fails,
/// or is superseded so persistence does not add I/O to the startup path.
@MainActor
final class PlaybackLogStore: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "PlaybackLog"
    )

    @Published private(set) var entries: [PlaybackLogEntry] = []

    private let fileURL: URL
    private let maximumEntries: Int
    private let fileManager: FileManager

    init(
        fileURL: URL? = nil,
        maximumEntries: Int = 250,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.fileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
        self.maximumEntries = max(maximumEntries, 1)
        load()
    }

    func record(_ entry: PlaybackLogEntry) {
        entries.insert(entry, at: 0)
        if entries.count > maximumEntries {
            entries.removeSubrange(maximumEntries...)
        }
        persist()
    }

    func clear() {
        entries.removeAll()
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            try fileManager.removeItem(at: fileURL)
        } catch {
            Self.logger.error(
                "Unable to clear the persistent playback log: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    var exportText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info?["CFBundleVersion"] as? String ?? "Unknown"
        var lines = [
            "InnerTube Music Playback Log",
            "App: \(version) (\(build))",
            "Entries: \(entries.count)"
        ]
        let formatter = ISO8601DateFormatter()
        for entry in entries {
            lines.append("")
            lines.append(
                "[\(formatter.string(from: entry.timestamp))] \(entry.title) — \(entry.artist)"
            )
            if entry.outcome == .playing,
               let estimatedAudible = entry.estimatedAudibleMilliseconds {
                let estimateChanged = entry.initialEstimatedAudibleMilliseconds.map {
                    abs($0 - estimatedAudible) > 0.1
                } ?? false
                let hasFinalRouteEstimate = estimateChanged ||
                    entry.initialOutputRoute != entry.outputRoute
                let estimateLabel = hasFinalRouteEstimate
                    ? "estimated final-route audible"
                    : "estimated audible"
                lines.append(
                    "Result: \(entry.outcome.title); \(estimateLabel): \(Self.format(estimatedAudible)); observed player start: \(Self.format(entry.observedPlayerStartMilliseconds)); track: \(entry.trackID)"
                )
                lines.append(
                    "Output estimate: first media advance: \(Self.format(entry.firstMediaAdvanceMilliseconds)); initial-route estimate: \(Self.format(entry.initialEstimatedAudibleMilliseconds)); initial route: \(entry.initialOutputRoute ?? "—"); final estimate base: \(Self.format(entry.audibleEstimateBaseMilliseconds)); final route latency: \(Self.format(entry.routeOutputLatencyMilliseconds)); I/O buffer: \(Self.format(entry.routeIOBufferMilliseconds)); final route: \(entry.outputRoute ?? "—")"
                )
            } else {
                lines.append(
                    "Result: \(entry.outcome.title); attempt total: \(Self.format(entry.totalMilliseconds)); track: \(entry.trackID)"
                )
            }
            lines.append(
                "Preloaded: \(entry.preload.state.title); session: \(Self.format(entry.preload.sessionPreparationMilliseconds)); lookup: \(Self.format(entry.preload.streamLookupMilliseconds)); validation: \(Self.format(entry.preload.streamValidationMilliseconds)); source total: \(Self.format(entry.preload.sourceResolutionMilliseconds)); prefix: \(Self.format(entry.preload.prefixFetchMilliseconds)); full media: \(Self.format(entry.preload.mediaFetchMilliseconds)); total: \(Self.format(entry.preload.totalMilliseconds)); prefix bytes: \(entry.preload.prefixByteCount); media bytes: \(entry.preload.mediaByteCount ?? 0)"
            )
            if let details = entry.preload.details, !details.isEmpty {
                lines.append("Preload details: \(details)")
            }
            let sourceDescription = [
                entry.sourceClient.map { "player \($0)" },
                entry.sourceCandidateIndex.map { "candidate #\($0)" },
                entry.delivery,
                entry.bitrate.map { "\($0) bps" },
                entry.cachedPrefixByteCount > 0
                    ? "\(entry.cachedPrefixByteCount) cached bytes"
                    : nil
            ]
                .compactMap { $0 }
                .joined(separator: "; ")
            if !sourceDescription.isEmpty {
                lines.append("Source: \(sourceDescription)")
            }
            if let generation = entry.streamGeneration {
                lines.append("Stream generation: \(generation)")
            }
            let bridgePath = [
                entry.resolutionContext.map { "context \($0)" },
                entry.resolutionAgeMilliseconds.map { "age \(Self.format($0))" },
                entry.clientPreparationMilliseconds.map { "client preparation \(Self.format($0))" },
                entry.firstCandidateReadyMilliseconds.map { "first candidate \(Self.format($0))" },
                entry.selectedCandidateReadyMilliseconds.map { "selected candidate \(Self.format($0))" },
                entry.allPlayerRequestsSettledMilliseconds.map { "players settled \(Self.format($0))" },
                entry.bridgeCompletedMilliseconds.map { "bridge completed \(Self.format($0))" },
                entry.selectedPlayerCompletedMilliseconds.map {
                    "selected player completed \(Self.format($0))"
                },
                entry.blockedAfterSelectedCandidateMilliseconds.map {
                    "blocked after selected candidate \(Self.format($0))"
                },
                entry.blockedAfterSelectedPlayerMilliseconds.map {
                    "blocked after selected player \(Self.format($0))"
                }
            ].compactMap { $0 }.joined(separator: "; ")
            if !bridgePath.isEmpty {
                lines.append("Bridge critical path: \(bridgePath)")
            }
            if let initialNetworkPath = entry.initialNetworkPath {
                lines.append("Network at request: \(initialNetworkPath)")
            }
            if let finalNetworkPath = entry.finalNetworkPath {
                lines.append("Network at completion: \(finalNetworkPath)")
            }
            for player in entry.playerFetches ?? [] {
                let details = [
                    "request #\(player.requestIndex)",
                    player.client,
                    player.status,
                    player.startOffsetMilliseconds.map { "start \(Self.format($0))" },
                    player.poTokenMilliseconds.map { "player PO \(Self.format($0))" },
                    player.infoStartOffsetMilliseconds.map { "info start \(Self.format($0))" },
                    player.infoDurationMilliseconds.map { "info \(Self.format($0))" },
                    player.completionOffsetMilliseconds.map { "completed \(Self.format($0))" },
                    player.durationMilliseconds.map { "\(Self.format($0))" },
                    player.error
                ].compactMap { $0 }.joined(separator: "; ")
                lines.append("Player fetch: \(details)")
            }
            for event in entry.poEvents ?? [] {
                let details = [
                    event.stage,
                    event.binding,
                    event.client,
                    event.status,
                    event.startOffsetMilliseconds.map { "start \(Self.format($0))" },
                    event.durationMilliseconds.map { "\(Self.format($0))" },
                    event.detail
                ].compactMap { $0 }.joined(separator: "; ")
                lines.append("PO event: \(details)")
            }
            for candidate in entry.streamCandidates ?? [] {
                let details = [
                    candidate.candidateIndex.map { "candidate #\($0)" } ?? "no candidate",
                    candidate.client,
                    candidate.delivery,
                    candidate.tokenBinding.map { "binding \($0)" },
                    candidate.status,
                    candidate.readyOffsetMilliseconds.map { "ready \(Self.format($0))" },
                    candidate.detail
                ].compactMap { $0 }.joined(separator: "; ")
                lines.append("Stream candidate: \(details)")
            }
            for stage in entry.stages {
                var stageLine = "+\(Self.format(stage.elapsedMilliseconds)) \(stage.name)"
                if let duration = stage.durationMilliseconds {
                    stageLine += " (took \(Self.format(duration)))"
                }
                if let details = stage.details, !details.isEmpty {
                    stageLine += " — \(details)"
                }
                lines.append(stageLine)
            }
            if let failure = entry.failure, !failure.isEmpty {
                lines.append("Failure: \(failure)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func format(_ milliseconds: Double?) -> String {
        guard let milliseconds else { return "—" }
        return String(format: "%.1f ms", milliseconds)
    }

    private static func defaultFileURL(fileManager: FileManager) -> URL {
        let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory
        return baseURL
            .appendingPathComponent("InnerTubeMusic", isDirectory: true)
            .appendingPathComponent("playback-log.json")
    }

    private func load() {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            entries = Array(
                try JSONDecoder().decode([PlaybackLogEntry].self, from: data)
                    .sorted { $0.timestamp > $1.timestamp }
                    .prefix(maximumEntries)
            )
        } catch {
            entries = []
            Self.logger.error(
                "Unable to load the persistent playback log: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func persist() {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error(
                "Unable to persist the playback log: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
