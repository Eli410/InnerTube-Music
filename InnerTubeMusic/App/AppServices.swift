import Foundation
import UIKit

/// A small semantic wrapper around UIKit feedback generators. Keeping these
/// generators warm avoids creating a new haptic engine for every tap while
/// still allowing iOS to honor the user's system haptics preference.
@MainActor
enum AppHaptics {
    private static var isEnabled = true
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func setEnabled(_ isEnabled: Bool) {
        self.isEnabled = isEnabled
        guard isEnabled else { return }
        selectionGenerator.prepare()
        lightGenerator.prepare()
        notificationGenerator.prepare()
    }

    static func selection() {
        guard isEnabled else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    static func lightImpact() {
        guard isEnabled else { return }
        lightGenerator.impactOccurred(intensity: 0.65)
        lightGenerator.prepare()
    }

    static func mediumImpact() {
        guard isEnabled else { return }
        mediumGenerator.impactOccurred(intensity: 0.8)
        mediumGenerator.prepare()
    }

    static func dragStarted() {
        guard isEnabled else { return }
        rigidGenerator.impactOccurred(intensity: 0.9)
        rigidGenerator.prepare()
        selectionGenerator.prepare()
    }

    static func success() {
        guard isEnabled else { return }
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    static func warning() {
        guard isEnabled else { return }
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }

    static func error() {
        guard isEnabled else { return }
        notificationGenerator.notificationOccurred(.error)
        notificationGenerator.prepare()
    }

    static func prepareForDrag() {
        guard isEnabled else { return }
        rigidGenerator.prepare()
        selectionGenerator.prepare()
    }
}

@MainActor
final class AppServices {
    static let shared = AppServices()

    let settings: AppSettingsStore
    let equalizer: EqualizerStore
    let errorLog: ErrorLogStore
    let playbackLog: PlaybackLogStore
    let youtube: YouTubeService
    let library: LibraryStore
    let listeningHistory: ListeningHistoryStore
    let searchHistory: SearchHistoryStore
    let playbackHabits: PlaybackHabitStore
    let homeRecommendations: HomeRecommendationsStore
    let artistMixes: ArtistMixStore
    let player: PlayerStore
    let lyrics: LyricsStore
    let lyricsWidget: LyricsWidgetStatePublisher
    let discordPresence: DiscordPresenceStore
    let tvCompanion: TVCompanionServer
    let watchCompanion: WatchCompanionController
    let playbackHandoff: PlaybackHandoffCoordinator

    private init() {
        let settings = AppSettingsStore()
        let equalizer = EqualizerStore()
        self.equalizer = equalizer
        let errorLog = ErrorLogStore()
        let playbackLog = PlaybackLogStore()
        self.settings = settings
        self.errorLog = errorLog
        self.playbackLog = playbackLog
        AppErrorReporter.install { [weak errorLog] entry in
            Task { @MainActor [weak errorLog] in
                errorLog?.record(entry)
            }
        }

        let youtube = YouTubeService()
        let lyrics = LyricsStore()
        self.youtube = youtube
        self.lyrics = lyrics
        library = LibraryStore()
        let listeningHistory = ListeningHistoryStore()
        searchHistory = SearchHistoryStore()
        let playbackHabits = PlaybackHabitStore()
        self.listeningHistory = listeningHistory
        self.playbackHabits = playbackHabits
        homeRecommendations = HomeRecommendationsStore(youtube: youtube)
        artistMixes = ArtistMixStore(youtube: youtube)
        let player = PlayerStore(
            youtube: youtube,
            lyrics: lyrics,
            listeningHistory: listeningHistory,
            playbackHabits: playbackHabits,
            settings: settings,
            playbackLog: playbackLog,
            equalizer: equalizer
        )
        self.player = player
        playbackHandoff = PlaybackHandoffCoordinator(player: player)
        lyricsWidget = LyricsWidgetStatePublisher(
            player: player,
            lyrics: lyrics,
            settings: settings
        )
        discordPresence = DiscordPresenceStore(
            settings: settings,
            player: player,
            lyrics: lyrics
        )
        tvCompanion = TVCompanionServer(player: player, lyrics: lyrics)
        watchCompanion = WatchCompanionController(
            player: player,
            youtube: youtube,
            library: library,
            listeningHistory: listeningHistory,
            searchHistory: searchHistory,
            homeRecommendations: homeRecommendations
        )
    }
}
