import Combine
import Foundation

@MainActor
final class ShazamRouter: ObservableObject {
    static let shared = ShazamRouter()
    @Published var request: ShazamRequest?
    private var presentedInboxID: UUID?

    func receiveSharedSong() {
        guard request == nil else { return }
        do {
            guard let pending = try ShazamInbox.shared().next() else { return }
            presentedInboxID = pending.id
            request = pending
        } catch {
            AppErrorReporter.record(error, source: "ShazamInbox", message: "Unable to read shared song")
        }
    }

    func didDismiss() {
        if let presentedInboxID {
            try? ShazamInbox.shared().remove(presentedInboxID)
            self.presentedInboxID = nil
        }
        receiveSharedSong()
    }

    func show(_ request: ShazamRequest) {
        // Leave an older inbox entry intact if a shortcut replaces its sheet.
        presentedInboxID = nil
        self.request = request
    }
}
