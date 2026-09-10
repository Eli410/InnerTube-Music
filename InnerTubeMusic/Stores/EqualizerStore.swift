import Combine
import Foundation

@MainActor
final class EqualizerStore: ObservableObject {
    static let persistenceKey = "com.eli.innertubemusic.equalizer.profiles"
    static let legacyBackupKey = "com.eli.innertubemusic.equalizer.profiles.legacyV1Backup"
    private static let persistenceVersion = 2

    @Published private(set) var activeOutput: AudioOutputDevice?
    @Published private(set) var effectiveProfile: EqualizerProfile?
    @Published private(set) var draft: EqualizerDraft?

    private let defaults: UserDefaults
    private let outputProvider: any AudioOutputDeviceProviding
    private var profiles: [String: EqualizerProfile]
    private var pendingLegacyBackup: Data?

    init(
        defaults: UserDefaults = .standard,
        outputProvider: (any AudioOutputDeviceProviding)? = nil
    ) {
        self.defaults = defaults
        let provider = outputProvider ?? AudioOutputDeviceProvider()
        self.outputProvider = provider
        let loaded = Self.loadProfiles(defaults: defaults)
        profiles = loaded.profiles
        pendingLegacyBackup = loaded.legacyData
        activeOutput = provider.currentOutput
        effectiveProfile = nil
        provider.onOutputChanged = { [weak self] output in self?.handleOutputChange(output) }
        handleOutputChange(provider.currentOutput, persistRename: false)
        provider.start()
    }

    func savedProfile(for output: AudioOutputDevice) -> EqualizerProfile {
        var profile = profiles[output.id] ?? EqualizerProfile(outputID: output.id, displayName: output.name)
        profile.displayName = output.name
        return profile
    }

    /// The owner token prevents a second settings window or a stale dismissal from
    /// committing or cancelling another editor's audition.
    @discardableResult
    func beginEditing() -> UUID? {
        guard draft == nil, let output = activeOutput else { return nil }
        let editing = EqualizerDraft(id: UUID(), profile: savedProfile(for: output))
        draft = editing
        refreshEffectiveProfile()
        return editing.id
    }

    func updateDraft(sessionID: UUID, _ update: (inout EqualizerProfile) -> Void) {
        guard var editing = draft, editing.id == sessionID else { return }
        let original = editing.profile
        update(&editing.profile)
        // The editor can change sound properties, never the output it was opened for.
        editing.profile.outputID = original.outputID
        editing.profile.displayName = original.displayName
        if editing.profile.preset == original.preset,
           editing.profile.bandGains != original.bandGains || editing.profile.preampDB != original.preampDB {
            editing.profile.preset = .custom
        }
        editing.profile = editing.profile.validated()
        guard editing != draft else { return }
        draft = editing
        refreshEffectiveProfile()
    }

    func saveEditing(sessionID: UUID) {
        guard let editing = draft, editing.id == sessionID else { return }
        profiles[editing.profile.outputID] = editing.profile.validated()
        persist()
        draft = nil
        refreshEffectiveProfile()
    }

    func cancelEditing(sessionID: UUID) {
        guard draft?.id == sessionID else { return }
        draft = nil
        refreshEffectiveProfile()
    }

    private func handleOutputChange(_ output: AudioOutputDevice?, persistRename: Bool = true) {
        activeOutput = output
        if let output {
            if var saved = profiles[output.id], saved.displayName != output.name {
                saved.displayName = output.name
                profiles[output.id] = saved
                if persistRename { persist() }
            }
            if var editing = draft, editing.profile.outputID == output.id,
               editing.profile.displayName != output.name {
                editing.profile.displayName = output.name
                draft = editing
            }
        }
        refreshEffectiveProfile()
    }

    private func refreshEffectiveProfile() {
        let next: EqualizerProfile?
        if let output = activeOutput {
            if let editing = draft, editing.profile.outputID == output.id {
                next = editing.profile
            } else {
                next = savedProfile(for: output)
            }
        } else {
            next = nil
        }
        if next != effectiveProfile { effectiveProfile = next }
    }

    private struct PersistedProfiles: Encodable {
        let version: Int
        let profiles: [EqualizerProfile]
    }

    private func persist() {
        let document = PersistedProfiles(
            version: Self.persistenceVersion,
            profiles: profiles.values.sorted { $0.outputID < $1.outputID }
        )
        guard let data = try? JSONEncoder().encode(document) else { return }
        // Reading or cancelling an editor never rewrites a v1 document. Preserve
        // its exact bytes immediately before the first actual v2 write instead.
        if let pendingLegacyBackup, defaults.data(forKey: Self.legacyBackupKey) == nil {
            defaults.set(pendingLegacyBackup, forKey: Self.legacyBackupKey)
        }
        defaults.set(data, forKey: Self.persistenceKey)
        pendingLegacyBackup = nil
    }

    private struct LoadedProfiles {
        var profiles: [String: EqualizerProfile] = [:]
        var legacyData: Data?
    }

    /// Decode the ten-band schema only for an explicitly versioned v1 document.
    /// A malformed v2 record must not accidentally be interpreted as legacy data.
    private struct LegacyProfile: Decodable {
        let outputID: String
        let displayName: String
        let isEnabled: Bool
        let bandGains: [Double]
        let preampDB: Double

        func migrated() -> EqualizerProfile {
            guard bandGains.count == 10, bandGains.allSatisfy(\.isFinite), preampDB.isFinite else {
                return EqualizerProfile(outputID: outputID, displayName: displayName)
            }
            let validatedGains = bandGains.map { min(12, max(-12, $0)) }
            let groups = [validatedGains[0..<4], validatedGains[4..<7], validatedGains[7..<10]]
            let tones = groups.map { group in
                let average = group.reduce(0, +) / Double(group.count)
                return (average * 2).rounded() / 2
            }
            return EqualizerProfile(
                outputID: outputID, displayName: displayName, isEnabled: isEnabled,
                bandGains: tones, preampDB: preampDB,
                preset: tones == EqualizerPreset.flat.bandGains && preampDB == 0 ? .flat : .custom
            )
        }
    }

    private static func loadProfiles(defaults: UserDefaults) -> LoadedProfiles {
        guard let data = defaults.data(forKey: persistenceKey),
              let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = document["version"] as? Int,
              version == 1 || version == persistenceVersion,
              let records = document["profiles"] as? [[String: Any]] else { return LoadedProfiles() }
        var result = LoadedProfiles(legacyData: version == 1 ? data : nil)
        // Decode separately so one damaged device record does not erase other outputs.
        for record in records {
            guard let recordData = try? JSONSerialization.data(withJSONObject: record) else { continue }
            let decoded: EqualizerProfile?
            if version == 1 {
                decoded = (try? JSONDecoder().decode(LegacyProfile.self, from: recordData))?.migrated()
            } else {
                decoded = try? JSONDecoder().decode(EqualizerProfile.self, from: recordData)
            }
            guard let profile = decoded,
                  !profile.outputID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            result.profiles[profile.outputID] = profile
        }
        return result
    }
}
