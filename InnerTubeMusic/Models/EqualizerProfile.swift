import Foundation

struct AudioOutputDevice: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
}

enum EqualizerPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case flat
    case bassBoost
    case vocal
    case trebleBoost
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flat: "Flat"
        case .bassBoost: "Bass Boost"
        case .vocal: "Vocal"
        case .trebleBoost: "Treble Boost"
        case .custom: "Custom"
        }
    }

    var bandGains: [Double] {
        switch self {
        case .flat, .custom: [0, 0, 0]
        case .bassBoost: [4, 0, 0]
        case .vocal: [0, 3, 0]
        case .trebleBoost: [0, 0, 3]
        }
    }
}

struct EqualizerProfile: Codable, Equatable, Sendable {
    /// Low shelf, broad midrange peak, and high shelf, in processing order.
    static let frequencies: [Double] = [200, 1_000, 4_000]
    static let gainRange: ClosedRange<Double> = -12...12

    var outputID: String
    var displayName: String
    var isEnabled: Bool
    var bandGains: [Double]
    var preampDB: Double
    var preset: EqualizerPreset

    var bassDB: Double {
        get { bandGains[0] }
        set { bandGains[0] = newValue }
    }

    var midDB: Double {
        get { bandGains[1] }
        set { bandGains[1] = newValue }
    }

    var trebleDB: Double {
        get { bandGains[2] }
        set { bandGains[2] = newValue }
    }

    init(
        outputID: String,
        displayName: String,
        isEnabled: Bool = false,
        bandGains: [Double] = Array(repeating: 0, count: 3),
        preampDB: Double = 0,
        preset: EqualizerPreset = .flat
    ) {
        self.outputID = outputID
        self.displayName = displayName
        self.isEnabled = isEnabled
        self.bandGains = bandGains
        self.preampDB = preampDB
        self.preset = preset
        self = validated()
    }

    mutating func applyPreset(_ preset: EqualizerPreset) {
        guard preset != .custom else { return }
        self.preset = preset
        bandGains = preset.bandGains
        preampDB = 0
    }

    /// Defensive validation also covers profiles supplied programmatically by an editor.
    func validated() -> EqualizerProfile {
        var profile = self
        guard bandGains.count == Self.frequencies.count,
              bandGains.allSatisfy(\.isFinite), preampDB.isFinite else {
            profile.isEnabled = false
            profile.bandGains = EqualizerPreset.flat.bandGains
            profile.preampDB = 0
            profile.preset = .flat
            return profile
        }
        profile.bandGains = bandGains.map(Self.clampedGain)
        profile.preampDB = Self.clampedGain(preampDB)
        if profile.preset != .custom,
           profile.bandGains != profile.preset.bandGains || profile.preampDB != 0 {
            profile.preset = .custom
        }
        return profile
    }

    private static func clampedGain(_ gain: Double) -> Double {
        min(gainRange.upperBound, max(gainRange.lowerBound, gain))
    }

    private enum CodingKeys: String, CodingKey {
        case outputID, displayName, isEnabled, bandGains, preampDB, preset
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        outputID = try values.decode(String.self, forKey: .outputID)
        displayName = try values.decode(String.self, forKey: .displayName)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        bandGains = try values.decode([Double].self, forKey: .bandGains)
        preampDB = try values.decode(Double.self, forKey: .preampDB)
        preset = (try? values.decode(EqualizerPreset.self, forKey: .preset)) ?? .custom
        self = validated()
    }
}

struct EqualizerDraft: Equatable, Identifiable {
    let id: UUID
    var profile: EqualizerProfile
}
