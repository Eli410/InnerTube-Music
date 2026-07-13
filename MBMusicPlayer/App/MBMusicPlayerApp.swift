import SwiftUI

@main
struct MBMusicPlayerApp: App {
    @StateObject private var youtube: YouTubeService
    @StateObject private var library: LibraryStore
    @StateObject private var player: PlayerStore
    @StateObject private var lyrics: LyricsStore

    init() {
        let service = YouTubeService()
        _youtube = StateObject(wrappedValue: service)
        _library = StateObject(wrappedValue: LibraryStore())
        _player = StateObject(wrappedValue: PlayerStore(youtube: service))
        _lyrics = StateObject(wrappedValue: LyricsStore())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(youtube)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(lyrics)
                .preferredColorScheme(.dark)
        }
    }
}
