import SwiftUI

@main
struct InnerTubeMusicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettingsStore
    @StateObject private var errorLog: ErrorLogStore
    @StateObject private var playbackLog: PlaybackLogStore
    @StateObject private var youtube: YouTubeService
    @StateObject private var library: LibraryStore
    @StateObject private var listeningHistory: ListeningHistoryStore
    @StateObject private var searchHistory: SearchHistoryStore
    @StateObject private var homeRecommendations: HomeRecommendationsStore
    @StateObject private var artistMixes: ArtistMixStore
    @StateObject private var player: PlayerStore
    @StateObject private var lyrics: LyricsStore
    @StateObject private var discordPresence: DiscordPresenceStore
    @StateObject private var playbackHandoff: PlaybackHandoffCoordinator

    init() {
        let services = AppServices.shared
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
        _discordPresence = StateObject(wrappedValue: services.discordPresence)
        _playbackHandoff = StateObject(wrappedValue: services.playbackHandoff)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(AppServices.shared.equalizer)
                .environmentObject(settings)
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
                .environmentObject(discordPresence)
                .environmentObject(playbackHandoff)
                .preferredColorScheme(.dark)
        }
    }
}
