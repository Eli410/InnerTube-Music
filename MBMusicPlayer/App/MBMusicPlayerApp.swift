import SwiftUI

@main
struct MBMusicPlayerApp: App {
    @StateObject private var youtube: YouTubeService
    @StateObject private var library: LibraryStore
    @StateObject private var player: PlayerStore

    init() {
        let service = YouTubeService()
        _youtube = StateObject(wrappedValue: service)
        _library = StateObject(wrappedValue: LibraryStore())
        _player = StateObject(wrappedValue: PlayerStore(youtube: service))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(youtube)
                .environmentObject(library)
                .environmentObject(player)
                .preferredColorScheme(.dark)
        }
    }
}
