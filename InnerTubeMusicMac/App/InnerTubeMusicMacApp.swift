import SwiftUI

@main
struct InnerTubeMusicMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettingsStore
    @StateObject private var errorLog: ErrorLogStore
    @StateObject private var playbackLog: PlaybackLogStore
    @StateObject private var youtube: YouTubeService
    @StateObject private var library: LibraryStore
    @StateObject private var listeningHistory: ListeningHistoryStore
    @StateObject private var searchHistory: MacSearchHistoryStore
    @StateObject private var homeRecommendations: HomeRecommendationsStore
    @StateObject private var artistMixes: ArtistMixStore
    @StateObject private var player: PlayerStore
    @StateObject private var lyrics: LyricsStore
    @StateObject private var playbackHandoff: PlaybackHandoffCoordinator

    init() {
        let services = MacAppServices.shared
        _settings = StateObject(wrappedValue: services.settings)
        _errorLog = StateObject(wrappedValue: services.errorLog)
        _playbackLog = StateObject(wrappedValue: services.playbackLog)
        _youtube = StateObject(wrappedValue: services.youtube)
        _library = StateObject(wrappedValue: services.library)
        _listeningHistory = StateObject(wrappedValue: services.listeningHistory)
        _searchHistory = StateObject(wrappedValue: services.searchHistory)
        _homeRecommendations = StateObject(wrappedValue: services.homeRecommendations)
        _artistMixes = StateObject(wrappedValue: services.artistMixes)
        _player = StateObject(wrappedValue: services.player)
        _lyrics = StateObject(wrappedValue: services.lyrics)
        _playbackHandoff = StateObject(wrappedValue: services.playbackHandoff)
    }

    var body: some Scene {
        WindowGroup {
            MacRootView()
                .environmentObject(MacAppServices.shared.equalizer)
                .musicPlayerEnvironment(
                    settings: settings,
                    errorLog: errorLog,
                    playbackLog: playbackLog,
                    youtube: youtube,
                    library: library,
                    listeningHistory: listeningHistory,
                    searchHistory: searchHistory,
                    homeRecommendations: homeRecommendations,
                    artistMixes: artistMixes,
                    player: player,
                    lyrics: lyrics,
                    playbackHandoff: playbackHandoff
                )
                .preferredColorScheme(.dark)
                .frame(minWidth: 940, minHeight: 640)
        }
        .defaultSize(width: 1240, height: 790)
        .windowToolbarStyle(.unified)
        .commands {
            MacPlaybackCommands(
                player: player,
                playbackHandoff: playbackHandoff
            )
        }

        Settings {
            MacSettingsView()
                .environmentObject(MacAppServices.shared.library)
                .environmentObject(MacAppServices.shared.equalizer)
                .environmentObject(player)
                .environmentObject(playbackHandoff)
                .environmentObject(settings)
                .environmentObject(errorLog)
                .environmentObject(playbackLog)
                .preferredColorScheme(.dark)
                .frame(width: 560, height: 430)
        }
    }
}

private extension View {
    func musicPlayerEnvironment(
        settings: AppSettingsStore,
        errorLog: ErrorLogStore,
        playbackLog: PlaybackLogStore,
        youtube: YouTubeService,
        library: LibraryStore,
        listeningHistory: ListeningHistoryStore,
        searchHistory: MacSearchHistoryStore,
        homeRecommendations: HomeRecommendationsStore,
        artistMixes: ArtistMixStore,
        player: PlayerStore,
        lyrics: LyricsStore,
        playbackHandoff: PlaybackHandoffCoordinator
    ) -> some View {
        environmentObject(settings)
            .environmentObject(errorLog)
            .environmentObject(playbackLog)
            .environmentObject(youtube)
            .environmentObject(library)
            .environmentObject(listeningHistory)
            .environmentObject(searchHistory)
            .environmentObject(homeRecommendations)
            .environmentObject(artistMixes)
            .environmentObject(player)
            .environmentObject(player.progress)
            .environmentObject(lyrics)
            .environmentObject(playbackHandoff)
    }
}

private struct MacPlaybackCommands: Commands {
    @ObservedObject var player: PlayerStore
    @ObservedObject var playbackHandoff: PlaybackHandoffCoordinator

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play") {
                player.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(player.currentTrack == nil || playbackHandoff.shouldPresentRemotePlayback)

            Divider()

            Button("Previous") {
                player.previous()
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command])
            .disabled(player.currentTrack == nil || playbackHandoff.shouldPresentRemotePlayback)

            Button("Next") {
                player.next()
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command])
            .disabled(player.currentTrack == nil || playbackHandoff.shouldPresentRemotePlayback)
        }
    }
}
