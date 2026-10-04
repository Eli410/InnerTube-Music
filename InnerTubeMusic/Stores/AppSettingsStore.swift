import Foundation

enum AudioQualityPreference: String, CaseIterable, Identifiable, Hashable {
    case automatic
    case high
    case dataSaver

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic:
            "Automatic"
        case .high:
            "High Quality"
        case .dataSaver:
            "Data Saver"
        }
    }

    var description: String {
        switch self {
        case .automatic:
            "Uses YouTube's preferred compatible stream."
        case .high:
            "Tries the highest-bitrate compatible stream first."
        case .dataSaver:
            "Tries the lowest-bitrate compatible stream first."
        }
    }

    func ordered(_ streams: [AudioStream]) -> [AudioStream] {
        guard self != .automatic else { return streams }

        return streams.enumerated().sorted { left, right in
            let leftBitrate = left.element.bitrate > 0 ? left.element.bitrate : nil
            let rightBitrate = right.element.bitrate > 0 ? right.element.bitrate : nil

            switch (leftBitrate, rightBitrate) {
            case let (left?, right?) where left != right:
                return self == .high ? left > right : left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return left.offset < right.offset
            }
        }.map(\.element)
    }
}

@MainActor
final class AppSettingsStore: ObservableObject {
    private enum Key {
        static let audioQuality = "com.eli.innertubemusic.settings.audioQuality"
        static let volumeNormalizationEnabled =
            "com.eli.innertubemusic.settings.volumeNormalizationEnabled"
        static let automixEnabled = "com.eli.innertubemusic.settings.automixEnabled"
        static let songCachingEnabled = "com.eli.innertubemusic.settings.songCachingEnabled"
        static let hapticsEnabled = "com.eli.innertubemusic.settings.hapticsEnabled"
        static let discordPresenceEnabled = "com.eli.innertubemusic.settings.discordPresenceEnabled"
        static let preferredChineseLyricsScript =
            "com.eli.innertubemusic.settings.preferredChineseLyricsScript"
    }

    @Published var audioQuality: AudioQualityPreference {
        didSet {
            guard audioQuality != oldValue else { return }
            defaults.set(audioQuality.rawValue, forKey: Key.audioQuality)
        }
    }

    @Published var volumeNormalizationEnabled: Bool {
        didSet {
            guard volumeNormalizationEnabled != oldValue else { return }
            defaults.set(
                volumeNormalizationEnabled,
                forKey: Key.volumeNormalizationEnabled
            )
        }
    }

    @Published var automixEnabled: Bool {
        didSet {
            guard automixEnabled != oldValue else { return }
            defaults.set(automixEnabled, forKey: Key.automixEnabled)
        }
    }

    @Published var songCachingEnabled: Bool {
        didSet {
            guard songCachingEnabled != oldValue else { return }
            defaults.set(songCachingEnabled, forKey: Key.songCachingEnabled)
        }
    }

    @Published var hapticsEnabled: Bool {
        didSet {
            guard hapticsEnabled != oldValue else { return }
            defaults.set(hapticsEnabled, forKey: Key.hapticsEnabled)
            AppHaptics.setEnabled(hapticsEnabled)
        }
    }

    @Published var discordPresenceEnabled: Bool {
        didSet {
            guard discordPresenceEnabled != oldValue else { return }
            defaults.set(discordPresenceEnabled, forKey: Key.discordPresenceEnabled)
        }
    }

    @Published var preferredChineseLyricsScript: ChineseLyricsScript? {
        didSet {
            guard preferredChineseLyricsScript != oldValue else { return }
            if let preferredChineseLyricsScript {
                defaults.set(
                    preferredChineseLyricsScript.rawValue,
                    forKey: Key.preferredChineseLyricsScript
                )
            } else {
                defaults.removeObject(forKey: Key.preferredChineseLyricsScript)
            }
        }
    }

    private let defaults: UserDefaults

    nonisolated static func storedSongCachingEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: Key.songCachingEnabled) as? Bool ?? true
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        audioQuality = defaults.string(forKey: Key.audioQuality)
            .flatMap(AudioQualityPreference.init(rawValue:)) ?? .automatic
        volumeNormalizationEnabled = defaults
            .object(forKey: Key.volumeNormalizationEnabled) as? Bool ?? true
        automixEnabled = defaults.object(forKey: Key.automixEnabled) as? Bool ?? true
        songCachingEnabled = Self.storedSongCachingEnabled(defaults: defaults)
        hapticsEnabled = defaults.object(forKey: Key.hapticsEnabled) as? Bool ?? true
        discordPresenceEnabled =
            defaults.object(forKey: Key.discordPresenceEnabled) as? Bool ?? false
        preferredChineseLyricsScript = defaults
            .string(forKey: Key.preferredChineseLyricsScript)
            .flatMap(ChineseLyricsScript.init(rawValue:))
        AppHaptics.setEnabled(hapticsEnabled)
    }
}
