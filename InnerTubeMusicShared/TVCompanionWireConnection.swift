import Foundation
import Network

enum TVCompanionWireState: Equatable, Sendable {
    case setup
    case ready
    case waiting(String)
    case failed(String)
    case cancelled
}

final class TVCompanionWireConnection: @unchecked Sendable {
    var onMessage: (@Sendable (TVCompanionMessage) -> Void)?
    var onStateChange: (@Sendable (TVCompanionWireState) -> Void)?

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var frameDecoder = TVCompanionFrameDecoder()
    private var didStart = false

    init(connection: NWConnection, label: String = UUID().uuidString) {
        self.connection = connection
        queue = DispatchQueue(label: "com.eli.innertubemusic.companion.\(label)")
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !didStart else { return }
            didStart = true
            connection.stateUpdateHandler = { [weak self] state in
                self?.handle(state)
            }
            connection.start(queue: queue)
            receiveNextChunk()
        }
    }

    func send(_ message: TVCompanionMessage) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let payload = try encoder.encode(message)
                let frame = try TVCompanionFrameDecoder.frame(payload)
                connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                    if let error {
                        self?.onStateChange?(.failed(error.localizedDescription))
                    }
                })
            } catch {
                onStateChange?(.failed(error.localizedDescription))
            }
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.connection.cancel()
        }
    }

    private func receiveNextChunk() {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 64 * 1_024
        ) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            do {
                if let content, !content.isEmpty {
                    for payload in try frameDecoder.append(content) {
                        let message = try decoder.decode(TVCompanionMessage.self, from: payload)
                        guard message.version == TVCompanionProtocol.version else {
                            onStateChange?(.failed(
                                "This companion app version is not compatible with the iPhone app."
                            ))
                            connection.cancel()
                            return
                        }
                        onMessage?(message)
                    }
                }
            } catch {
                onStateChange?(.failed(error.localizedDescription))
                connection.cancel()
                return
            }

            if let error {
                onStateChange?(.failed(error.localizedDescription))
                return
            }
            if isComplete {
                onStateChange?(.cancelled)
                return
            }
            receiveNextChunk()
        }
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .setup:
            onStateChange?(.setup)
        case .waiting(let error):
            onStateChange?(.waiting(error.localizedDescription))
        case .ready:
            onStateChange?(.ready)
        case .failed(let error):
            onStateChange?(.failed(error.localizedDescription))
        case .cancelled:
            onStateChange?(.cancelled)
        case .preparing:
            break
        @unknown default:
            break
        }
    }
}
