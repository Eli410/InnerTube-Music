import SwiftUI

@main
struct InnerTubeMusicTVApp: App {
    @StateObject private var companion = TVCompanionStore()

    var body: some Scene {
        WindowGroup {
            TVCompanionRootView()
                .environmentObject(companion)
                .preferredColorScheme(.dark)
        }
    }
}
