import Foundation
import WatchConnectivity

enum WatchCompanionStoreError: LocalizedError {
    case phoneUnavailable
    case activationFailed(String)
    case invalidResponse
    case responseTimedOut
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .phoneUnavailable:
            "Your iPhone is unavailable. Unlock it and open InnerTube Music."
        case .activationFailed(let message):
            message
        case .invalidResponse:
            "The iPhone sent an unreadable response. Update both apps and try again."
        case .responseTimedOut:
            "The iPhone took too long to respond. Open InnerTube Music and try again."
        case .rejected(let message):
            message
        }
    }
}

@MainActor
final class WatchCompanionStore: NSObject, ObservableObject {
    private static let responseDeadlineNanoseconds: UInt64 = 22_000_000_000
    enum ConnectionPhase: Equatable {
        case connecting
        case connected
        case phoneUnavailable
        case failed(String)

        var canSendCommands: Bool { self == .connected }
    }

    @Published private(set) var phase: ConnectionPhase = .connecting
    @Published private(set) var state: WatchCompanionState = .empty
    @Published var notice: String?

    private let session: WCSession?
    private var pendingReplies: [
        UUID: CheckedContinuation<WatchCompanionResponse, Error>
    ] = [:]
    private var replyTimeoutTasks: [UUID: Task<Void, Never>] = [:]

    override init() {
        session = WCSession.isSupported() ? .default : nil
        super.init()

        guard let session else {
            phase = .failed("Apple Watch connection is unavailable.")
            return
        }
        session.delegate = self
        applyState(from: session.receivedApplicationContext)
        session.activate()
    }

    var canSendCommands: Bool {
        phase.canSendCommands && state.canControlPlayback
    }

    func refresh() async {
        do {
            _ = try await send(WatchCompanionCommand(kind: .requestSnapshot))
        } catch {
            updateConnectionPhase()
        }
    }

    @discardableResult
    func setPlaying(_ isPlaying: Bool) async throws -> WatchCompanionResponse {
        try await send(WatchCompanionCommand(
            kind: .setPlaying,
            isPlaying: isPlaying
        ))
    }

    @discardableResult
    func seek(to position: Double) async throws -> WatchCompanionResponse {
        try await send(WatchCompanionCommand(kind: .seek, position: position))
    }

    @discardableResult
    func next() async throws -> WatchCompanionResponse {
        try await send(WatchCompanionCommand(kind: .next))
    }

    @discardableResult
    func previous() async throws -> WatchCompanionResponse {
        try await send(WatchCompanionCommand(kind: .previous))
    }

    @discardableResult
    func play(_ mix: WatchCompanionMix) async throws -> WatchCompanionResponse {
        try await send(WatchCompanionCommand(
            kind: .playMix,
            mixKind: mix.kind
        ))
    }

    @discardableResult
    func play(
        _ track: WatchCompanionTrack,
        from mix: WatchCompanionMix
    ) async throws -> WatchCompanionResponse {
        try await send(WatchCompanionCommand(
            kind: .playMixTrack,
            mixKind: mix.kind,
            trackID: track.id
        ))
    }

    @discardableResult
    func searchAndPlay(_ rawQuery: String) async throws -> WatchCompanionResponse {
        guard let query = WatchCompanionProtocol.normalizedSearchQuery(rawQuery) else {
            throw WatchCompanionStoreError.rejected(
                "Enter a song, artist, album, genre, or mood."
            )
        }
        return try await send(WatchCompanionCommand(
            kind: .searchAndPlay,
            query: query
        ))
    }

    private func send(_ command: WatchCompanionCommand) async throws -> WatchCompanionResponse {
        let session = try await readySession()
        let message: [String: Any]
        do {
            message = try WatchCompanionProtocol.message(
                command,
                key: WatchCompanionProtocol.commandKey
            )
        } catch {
            throw WatchCompanionStoreError.invalidResponse
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingReplies[command.id] = continuation
                replyTimeoutTasks[command.id] = Task { @MainActor in
                    do {
                        try await Task.sleep(
                            nanoseconds: Self.responseDeadlineNanoseconds
                        )
                    } catch {
                        return
                    }
                    finishReply(
                        command.id,
                        with: .failure(WatchCompanionStoreError.responseTimedOut)
                    )
                }

                session.sendMessage(message) { [weak self] reply in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            let response = try decodeResponse(reply, for: command.id)
                            if let incomingState = response.state {
                                apply(incomingState)
                            }
                            if response.accepted {
                                finishReply(command.id, with: .success(response))
                            } else {
                                finishReply(
                                    command.id,
                                    with: .failure(WatchCompanionStoreError.rejected(
                                        response.message ?? "The iPhone could not complete that request."
                                    ))
                                )
                            }
                        } catch {
                            finishReply(command.id, with: .failure(error))
                        }
                    }
                } errorHandler: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.updateConnectionPhase()
                        self?.finishReply(
                            command.id,
                            with: .failure(WatchCompanionStoreError.activationFailed(
                                error.localizedDescription
                            ))
                        )
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishReply(command.id, with: .failure(CancellationError()))
            }
        }
    }

    private func finishReply(
        _ commandID: UUID,
        with result: Result<WatchCompanionResponse, Error>
    ) {
        guard let continuation = pendingReplies.removeValue(forKey: commandID) else {
            return
        }
        replyTimeoutTasks.removeValue(forKey: commandID)?.cancel()
        continuation.resume(with: result)
    }

    private func readySession() async throws -> WCSession {
        guard let session else { throw WatchCompanionStoreError.phoneUnavailable }
        if session.activationState == .notActivated {
            session.activate()
        }

        for _ in 0..<20 where session.activationState != .activated {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard session.activationState == .activated, session.isReachable else {
            updateConnectionPhase()
            throw WatchCompanionStoreError.phoneUnavailable
        }
        return session
    }

    private func decodeResponse(
        _ message: [String: Any],
        for commandID: UUID
    ) throws -> WatchCompanionResponse {
        if let message = message[WatchCompanionProtocol.errorKey] as? String {
            throw WatchCompanionStoreError.rejected(message)
        }
        let response = try WatchCompanionProtocol.value(
            WatchCompanionResponse.self,
            from: message,
            key: WatchCompanionProtocol.responseKey
        )
        guard response.version == WatchCompanionProtocol.version,
              response.commandID == commandID else {
            throw WatchCompanionStoreError.invalidResponse
        }
        return response
    }

    private func applyState(from message: [String: Any]) {
        guard let incoming = try? WatchCompanionProtocol.value(
            WatchCompanionState.self,
            from: message,
            key: WatchCompanionProtocol.stateKey
        ) else { return }
        apply(incoming)
    }

    private func apply(_ incoming: WatchCompanionState) {
        guard incoming.version == WatchCompanionProtocol.version else { return }
        guard incoming.phoneProcessGeneration >= state.phoneProcessGeneration else { return }
        if incoming.phoneProcessGeneration == state.phoneProcessGeneration {
            guard incoming.phoneProcessID == state.phoneProcessID,
                  incoming.sequence > state.sequence else { return }
        }
        state = incoming
    }

    private func updateConnectionPhase() {
        guard let session else {
            phase = .failed("Apple Watch connection is unavailable.")
            return
        }
        switch session.activationState {
        case .notActivated, .inactive:
            phase = .connecting
        case .activated:
            phase = session.isReachable ? .connected : .phoneUnavailable
        @unknown default:
            phase = .phoneUnavailable
        }
    }
}

extension WatchCompanionStore: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                phase = .failed(error.localizedDescription)
                return
            }
            applyState(from: session.receivedApplicationContext)
            updateConnectionPhase()
            if activationState == .activated, session.isReachable {
                await refresh()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            updateConnectionPhase()
            if session.isReachable {
                await refresh()
            }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        Task { @MainActor [weak self] in
            self?.applyState(from: applicationContext)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        Task { @MainActor [weak self] in
            self?.applyState(from: message)
        }
    }
}
