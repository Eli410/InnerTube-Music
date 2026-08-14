import Foundation

/// The user-visible lifecycle of the buffered vocal-mix renderer.
enum VocalMixPhase: Equatable, Sendable {
    case unavailable
    case idle
    case loadingModel(progress: Double, status: String)
    case buffering(bufferedSeconds: Double, targetSeconds: Double)
    case active
    case failed(message: String)

    var isPreparing: Bool {
        switch self {
        case .loadingModel, .buffering:
            true
        case .unavailable, .idle, .active, .failed:
            false
        }
    }

    var isActive: Bool {
        self == .active
    }
}

enum VocalMixSupport {
    static var isAvailable: Bool {
#if os(iOS) && !targetEnvironment(simulator)
        true
#else
        false
#endif
    }

    static var inactivePhase: VocalMixPhase {
        isAvailable ? .idle : .unavailable
    }

    static let unavailableReason =
        "Vocal Mix is unavailable in the iOS Simulator."
}
