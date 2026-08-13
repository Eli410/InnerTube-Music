import SwiftUI

@main
struct InnerTubeMusicMacApp: App {
    @StateObject private var settings: AppSettingsStore
    @StateObject private var errorLog: ErrorLogStore
    @StateObject private var youtube: YouTubeService
    @StateObject private var library: LibraryStore
    @StateObject private var listeningHistory: ListeningHistoryStore
    @StateObject private var homeRecommendations: HomeRecommendationsStore
    @StateObject private var player: PlayerStore
    @StateObject private var lyrics: LyricsStore

    init() {
        let services = MacAppServices.shared
        _settings = StateObject(wrappedValue: services.settings)
        _errorLog = StateObject(wrappedValue: services.errorLog)
        _youtube = StateObject(wrappedValue: services.youtube)
        _library = StateObject(wrappedValue: services.library)
        _listeningHistory = StateObject(wrappedValue: services.listeningHistory)
        _homeRecommendations = StateObject(wrappedValue: services.homeRecommendations)
        _player = StateObject(wrappedValue: services.player)
        _lyrics = StateObject(wrappedValue: services.lyrics)
    }

    var body: some Scene {
        WindowGroup {
            MacRootView()
                .musicPlayerEnvironment(
                    settings: settings,
                    errorLog: errorLog,
                    youtube: youtube,
                    library: library,
                    listeningHistory: listeningHistory,
                    homeRecommendations: homeRecommendations,
                    player: player,
                    lyrics: lyrics
                )
                .preferredColorScheme(.dark)
                .frame(minWidth: 940, minHeight: 640)
        }
        .defaultSize(width: 1240, height: 790)
        .windowToolbarStyle(.unified)
        .commands {
            MacPlaybackCommands(player: player)
        }

        Settings {
            MacSettingsView()
                .environmentObject(settings)
                .environmentObject(errorLog)
                .preferredColorScheme(.dark)
                .frame(width: 560, height: 430)
        }
    }
}

private extension View {
    func musicPlayerEnvironment(
        settings: AppSettingsStore,
        errorLog: ErrorLogStore,
        youtube: YouTubeService,
        library: LibraryStore,
        listeningHistory: ListeningHistoryStore,
        homeRecommendations: HomeRecommendationsStore,
        player: PlayerStore,
        lyrics: LyricsStore
    ) -> some View {
        environmentObject(settings)
            .environmentObject(errorLog)
            .environmentObject(youtube)
            .environmentObject(library)
            .environmentObject(listeningHistory)
            .environmentObject(homeRecommendations)
            .environmentObject(player)
            .environmentObject(player.progress)
            .environmentObject(lyrics)
    }
}

private struct MacPlaybackCommands: Commands {
    @ObservedObject var player: PlayerStore

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play") {
                player.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(player.currentTrack == nil)

            Divider()

            Button("Previous") {
                player.previous()
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command])
            .disabled(player.currentTrack == nil)

            Button("Next") {
                player.next()
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command])
            .disabled(player.currentTrack == nil)
        }
    }
}
