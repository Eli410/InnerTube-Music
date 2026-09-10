import Foundation
import Combine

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
final class MacSearchHistoryStore: ObservableObject {
    @Published private(set) var entries: [String] = []

    private let defaults: UserDefaults
    private let storageKey: String
    private let maximumCount: Int

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.eli.innertubemusic.searchHistory.v1",
        maximumCount: Int = 20
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.maximumCount = max(1, maximumCount)
        load()
    }

    func record(_ query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }

        entries.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        entries.insert(term, at: 0)
        if entries.count > maximumCount {
            entries.removeLast(entries.count - maximumCount)
        }
        defaults.set(entries, forKey: storageKey)
    }

    func matchingEntries(for query: String) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return entries }

        return entries.filter { entry in
            entry.range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale.current
            ) != nil
        }
    }

    private func load() {
        let savedEntries = defaults.stringArray(forKey: storageKey) ?? []
        var restoredEntries: [String] = []

        for savedEntry in savedEntries {
            let term = savedEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty,
                  !restoredEntries.contains(where: {
                      $0.caseInsensitiveCompare(term) == .orderedSame
                  }) else { continue }
            restoredEntries.append(term)
            if restoredEntries.count == maximumCount { break }
        }

        entries = restoredEntries
    }
}

@MainActor
final class MacAppServices {
    static let shared = MacAppServices()

    let settings: AppSettingsStore
    let equalizer: EqualizerStore
    let errorLog: ErrorLogStore
    let playbackLog: PlaybackLogStore
    let youtube: YouTubeService
    let library: LibraryStore
    let listeningHistory: ListeningHistoryStore
    let searchHistory: MacSearchHistoryStore
    let playbackHabits: PlaybackHabitStore
    let homeRecommendations: HomeRecommendationsStore
    let artistMixes: ArtistMixStore
    let player: PlayerStore
    let lyrics: LyricsStore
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
        let listeningHistory = ListeningHistoryStore()
        let playbackHabits = PlaybackHabitStore()
        self.youtube = youtube
        self.lyrics = lyrics
        self.library = LibraryStore()
        self.listeningHistory = listeningHistory
        self.searchHistory = MacSearchHistoryStore()
        self.playbackHabits = playbackHabits
        self.homeRecommendations = HomeRecommendationsStore(youtube: youtube)
        self.artistMixes = ArtistMixStore(youtube: youtube)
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
        self.playbackHandoff = PlaybackHandoffCoordinator(player: player)
    }
}
