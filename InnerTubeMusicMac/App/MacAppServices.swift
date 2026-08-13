import Foundation

/// macOS has no haptic feedback generator. Keeping the same semantic surface
/// lets shared stores and controls express intent without platform checks.
@MainActor
enum AppHaptics {
    static func setEnabled(_ isEnabled: Bool) {}
    static func selection() {}
    static func lightImpact() {}
    static func mediumImpact() {}
    static func dragStarted() {}
    static func success() {}
    static func warning() {}
    static func error() {}
    static func prepareForDrag() {}
}

@MainActor
final class MacAppServices {
    static let shared = MacAppServices()

    let settings: AppSettingsStore
    let errorLog: ErrorLogStore
    let youtube: YouTubeService
    let library: LibraryStore
    let listeningHistory: ListeningHistoryStore
    let playbackHabits: PlaybackHabitStore
    let homeRecommendations: HomeRecommendationsStore
    let player: PlayerStore
    let lyrics: LyricsStore

    private init() {
        let settings = AppSettingsStore()
        let errorLog = ErrorLogStore()
        self.settings = settings
        self.errorLog = errorLog

        AppErrorReporter.install { [weak errorLog] entry in
            Task { @MainActor [weak errorLog] in
                errorLog?.record(entry)
            }
        }

        let youtube = YouTubeService()
        let lyrics = LyricsStore()
        let listeningHistory = ListeningHistoryStore()
        let playbackHabits = PlaybackHabitStore()
        self.youtube = youtube
        self.lyrics = lyrics
        self.library = LibraryStore()
        self.listeningHistory = listeningHistory
        self.playbackHabits = playbackHabits
        self.homeRecommendations = HomeRecommendationsStore(youtube: youtube)
        self.player = PlayerStore(
            youtube: youtube,
            lyrics: lyrics,
            listeningHistory: listeningHistory,
            playbackHabits: playbackHabits,
            settings: settings
        )
    }
}
