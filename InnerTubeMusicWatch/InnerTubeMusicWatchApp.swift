import SwiftUI

@main
struct InnerTubeMusicWatchApp: App {
    @StateObject private var companion = WatchCompanionStore()

    var body: some Scene {
        WindowGroup {
            WatchMainView()
                .environmentObject(companion)
        }
    }
}
