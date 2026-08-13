import SwiftUI

struct MacSettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var errorLog: ErrorLogStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                MacSectionHeading(
                    title: "Settings",
                    subtitle: "Playback preferences for this Mac"
                )

                MacPanel {
                    VStack(alignment: .leading, spacing: 18) {
                        settingHeading("Playback", systemImage: "speaker.wave.2.fill")

                        LabeledContent("Audio quality") {
                            Picker("Audio quality", selection: $settings.audioQuality) {
                                ForEach(AudioQualityPreference.allCases) { quality in
                                    Text(quality.title).tag(quality)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                        }

                        Text(settings.audioQuality.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Divider().opacity(0.5)

                        Toggle(isOn: $settings.automixEnabled) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Automix")
                                Text("Keep playback moving with related songs when the queue ends.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                    }
                }

                MacPanel {
                    VStack(alignment: .leading, spacing: 16) {
                        settingHeading("Library and history", systemImage: "externaldrive.fill")
                        Text("Favorites, listening history, and recommendations are stored locally for the Mac app. They do not yet synchronize with the iPhone app.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                MacPanel {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            settingHeading("Diagnostics", systemImage: "stethoscope")
                            Spacer()
                            if !errorLog.entries.isEmpty {
                                Button("Clear", role: .destructive) {
                                    errorLog.clear()
                                }
                            }
                        }

                        if errorLog.entries.isEmpty {
                            Text("No errors have been recorded.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(errorLog.entries.count) recorded \(errorLog.entries.count == 1 ? "error" : "errors")")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            ForEach(errorLog.entries.prefix(3)) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.source)
                                        .font(.caption.weight(.semibold))
                                    Text(entry.message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Image("InnerTubeLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .accessibilityHidden(true)
                    Text("InnerTube Music for Mac")
                        .font(.subheadline.weight(.medium))
                    Text("Version \(versionText)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: 720)
            .padding(30)
            .frame(maxWidth: .infinity)
        }
        .background(Color.innerTubeBackground)
        .navigationTitle("Settings")
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    private func settingHeading(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .foregroundStyle(.primary)
    }
}
