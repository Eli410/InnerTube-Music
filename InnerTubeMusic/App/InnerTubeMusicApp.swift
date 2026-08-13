import SwiftUI

@main
struct InnerTubeMusicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettingsStore
    @StateObject private var errorLog: ErrorLogStore
    @StateObject private var youtube: YouTubeService
    @StateObject private var library: LibraryStore
    @StateObject private var listeningHistory: ListeningHistoryStore
    @StateObject private var searchHistory: SearchHistoryStore
    @StateObject private var homeRecommendations: HomeRecommendationsStore
    @StateObject private var player: PlayerStore
    @StateObject private var lyrics: LyricsStore
    @StateObject private var discordPresence: DiscordPresenceStore

    init() {
        let services = AppServices.shared
        _settings = StateObject(wrappedValue: services.settings)
        _errorLog = StateObject(wrappedValue: services.errorLog)
        _youtube = StateObject(wrappedValue: services.youtube)
        _library = StateObject(wrappedValue: services.library)
        _listeningHistory = StateObject(wrappedValue: services.listeningHistory)
        _searchHistory = StateObject(wrappedValue: services.searchHistory)
        _homeRecommendations = StateObject(wrappedValue: services.homeRecommendations)
        _player = StateObject(wrappedValue: services.player)
        _lyrics = StateObject(wrappedValue: services.lyrics)
        _discordPresence = StateObject(wrappedValue: services.discordPresence)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(errorLog)
                .environmentObject(youtube)
                .environmentObject(library)
                .environmentObject(listeningHistory)
                .environmentObject(searchHistory)
                .environmentObject(homeRecommendations)
                .environmentObject(player)
                .environmentObject(player.progress)
                .environmentObject(lyrics)
                .environmentObject(discordPresence)
                .preferredColorScheme(.dark)
        }
    }
}
