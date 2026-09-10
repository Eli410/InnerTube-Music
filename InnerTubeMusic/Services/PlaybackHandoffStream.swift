import Foundation

enum PlaybackHandoffStreamError: LocalizedError {
    case closed
    case invalidFrame
    case messageTooLarge
    case readFailed(Error?)
    case writeFailed(Error?)

    var errorDescription: String? {
        switch self {
        case .closed:
            "The Handoff connection closed."
        case .invalidFrame:
            "The other device sent an invalid Handoff message."
        case .messageTooLarge:
            "The Handoff message is too large."
        case .readFailed(let error):
            error?.localizedDescription ?? "The Handoff connection could not be read."
        case .writeFailed(let error):
            error?.localizedDescription ?? "The Handoff connection could not be written."
        }
    }
}

/// A tiny length-prefixed JSON channel over NSUserActivity continuation
/// streams. Queue data remains in a CKAsset; these bidirectional messages make
/// request/prepare/commit/rollback transitions arrive promptly
/// without relying on coalesced CloudKit notifications.
final class PlaybackHandoffStreamChannel: @unchecked Sendable {
    typealias MessageHandler = @Sendable (PlaybackHandoffStreamMessage) -> Void
    typealias CloseHandler = @Sendable (Error?) -> Void

    private static let maximumMessageSize = 256 * 1024

    private let input: InputStream
    private let output: OutputStream
    private let stateLock = NSLock()
    private let writeLock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var readTask: Task<Void, Never>?
    private var closed = false
    private var messageHandler: MessageHandler?
    private var closeHandler: CloseHandler?

    init(
        input: InputStream,
        output: OutputStream,
        onMessage: MessageHandler? = nil,
        onClose: CloseHandler? = nil
    ) {
        self.input = input
        self.output = output
        messageHandler = onMessage
        closeHandler = onClose
        input.open()
        output.open()
        startReading()
    }

    deinit {
        close()
    }

    func setHandlers(
        onMessage: MessageHandler?,
        onClose: CloseHandler?
    ) {
        stateLock.lock()
        messageHandler = onMessage
        closeHandler = onClose
        stateLock.unlock()
    }

    func send(_ message: PlaybackHandoffStreamMessage) async throws {
        let payload = try encoder.encode(message)
        guard payload.count <= Self.maximumMessageSize else {
            throw PlaybackHandoffStreamError.messageTooLarge
        }

        try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { throw PlaybackHandoffStreamError.closed }
            try self.write(payload)
        }.value
    }

    func close() {
        stateLock.lock()
        guard !closed else {
            stateLock.unlock()
            return
        }
        closed = true
        let task = readTask
        readTask = nil
        stateLock.unlock()

        task?.cancel()
        input.close()
        output.close()
    }

    private func startReading() {
        stateLock.lock()
        guard readTask == nil, !closed else {
            stateLock.unlock()
            return
        }
        readTask = Task.detached(priority: .userInitiated) { [weak self] in
            self?.readLoop()
        }
        stateLock.unlock()
    }

    private func readLoop() {
        var terminalError: Error?
        do {
            while !isClosed {
                let header = try readExactly(4)
                let length = header.reduce(UInt32(0)) { partial, byte in
                    (partial << 8) | UInt32(byte)
                }
                guard length > 0, length <= Self.maximumMessageSize else {
                    throw PlaybackHandoffStreamError.invalidFrame
                }
                let payload = try readExactly(Int(length))
                let message = try decoder.decode(
                    PlaybackHandoffStreamMessage.self,
                    from: payload
                )
                currentMessageHandler?(message)
            }
        } catch {
            if !isClosed {
                terminalError = error
            }
        }

        let handler = currentCloseHandler
        close()
        handler?(terminalError)
    }

    private func readExactly(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var offset = 0

        while offset < count {
            if isClosed || Task.isCancelled {
                throw PlaybackHandoffStreamError.closed
            }

            let readCount = data.withUnsafeMutableBytes { buffer -> Int in
                guard let baseAddress = buffer.baseAddress else { return -1 }
                return input.read(
                    baseAddress.assumingMemoryBound(to: UInt8.self).advanced(by: offset),
                    maxLength: count - offset
                )
            }

            switch readCount {
            case let value where value > 0:
                offset += value
            case 0:
                if input.streamStatus == .atEnd || input.streamStatus == .closed {
                    throw PlaybackHandoffStreamError.closed
                }
                Thread.sleep(forTimeInterval: 0.01)
            default:
                throw PlaybackHandoffStreamError.readFailed(input.streamError)
            }
        }
        return data
    }

    private func write(_ payload: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }

        guard !isClosed else { throw PlaybackHandoffStreamError.closed }
        var length = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)

        var offset = 0
        while offset < frame.count {
            guard !isClosed, !Task.isCancelled else {
                throw PlaybackHandoffStreamError.closed
            }

            let written = frame.withUnsafeBytes { buffer -> Int in
                guard let baseAddress = buffer.baseAddress else { return -1 }
                return output.write(
                    baseAddress.assumingMemoryBound(to: UInt8.self).advanced(by: offset),
                    maxLength: frame.count - offset
                )
            }

            switch written {
            case let value where value > 0:
                offset += value
            case 0:
                if output.streamStatus == .atEnd || output.streamStatus == .closed {
                    throw PlaybackHandoffStreamError.closed
                }
                Thread.sleep(forTimeInterval: 0.01)
            default:
                throw PlaybackHandoffStreamError.writeFailed(output.streamError)
            }
        }
    }

    private var isClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    private var currentMessageHandler: MessageHandler? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return messageHandler
    }

    private var currentCloseHandler: CloseHandler? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closeHandler
    }
}
