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

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
