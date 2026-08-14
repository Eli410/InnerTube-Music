import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var errorLog: ErrorLogStore
    @EnvironmentObject private var discordPresence: DiscordPresenceStore

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Audio Quality", selection: $settings.audioQuality) {
                        ForEach(AudioQualityPreference.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }

                    Toggle("Automix", isOn: $settings.automixEnabled)
                } header: {
                    Text("Playback")
                } footer: {
                    Text(
                        "\(settings.audioQuality.description) Quality changes apply to the next song. Automix adds related songs when your queue ends."
                    )
                }

                Section {
                    Toggle("Haptic Feedback", isOn: $settings.hapticsEnabled)
                } header: {
                    Text("Experience")
                } footer: {
                    Text("Controls taps and playback success or error feedback.")
                }

                Section {
                    LabeledContent("Status", value: discordPresence.statusText)

                    if !discordPresence.isAvailable {
                        Label(
                            "Install the Discord Social SDK to enable this integration",
                            systemImage: "shippingbox"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    } else if discordPresence.isLinked {
                        Toggle(
                            "Share Listening Activity",
                            isOn: $settings.discordPresenceEnabled
                        )

                        if discordPresence.isReady {
                            Button {
                                discordPresence.openConnectedGamesSettings()
                            } label: {
                                Label(
                                    "Discord Social Experience",
                                    systemImage: "arrow.up.right.square"
                                )
                            }
                        }

                        Button("Disconnect Discord", role: .destructive) {
                            discordPresence.disconnect()
                        }
                        .disabled(discordPresence.isBusy)
                    } else {
                        Button {
                            discordPresence.connect()
                        } label: {
                            if discordPresence.isBusy {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text(
                                        discordPresence.phase == .disconnecting
                                            ? "Disconnecting…"
                                            : "Connecting…"
                                    )
                                }
                            } else {
                                Label("Connect Discord", systemImage: "link")
                            }
                        }
                        .disabled(discordPresence.isBusy)
                    }

                    if let errorMessage = discordPresence.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Discord")
                } footer: {
                    Text(
                        discordPresence.isAvailable
                            ? "When enabled, your current song, artists, cover art, playback time, and active synced lyric line are shared publicly through Discord activity."
                            : "Discord is optional and requires its separately downloaded Social SDK."
                    )
                }

                Section {
                    NavigationLink {
                        ErrorLogView()
                    } label: {
                        HStack {
                            Label("Error Log", systemImage: "exclamationmark.triangle")
                            Spacer()
                            if !errorLog.entries.isEmpty {
                                Text(errorLog.entries.count, format: .number)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text(
                        "Handled app errors are stored only on this device. URL query values and common tokens are redacted."
                    )
                }

                Section("About") {
                    HStack(spacing: 12) {
                        Image("InnerTubeLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("InnerTube Music")
                                .font(.headline)
                            Text("Version \(versionText)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.innerTubeBackground)
            .navigationTitle("Settings")
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }
}

private struct ErrorLogView: View {
    @EnvironmentObject private var errorLog: ErrorLogStore
    @State private var showingClearConfirmation = false

    var body: some View {
        Group {
            if errorLog.entries.isEmpty {
                ContentUnavailableView(
                    "No Errors Logged",
                    systemImage: "checkmark.circle",
                    description: Text("Handled errors will appear here for future debugging.")
                )
            } else {
                List(errorLog.entries) { entry in
                    NavigationLink {
                        ErrorLogDetailView(entry: entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(entry.source)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(entry.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.message)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.innerTubeBackground)
        .navigationTitle("Error Log")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = errorLog.exportText
                        AppHaptics.success()
                    } label: {
                        Label("Copy Diagnostics", systemImage: "doc.on.doc")
                    }

                    ShareLink(item: errorLog.exportText) {
                        Label("Share Diagnostics", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Button(role: .destructive) {
                        showingClearConfirmation = true
                    } label: {
                        Label("Clear Log", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(errorLog.entries.isEmpty)
            }
        }
        .confirmationDialog(
            "Clear the error log?",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Log", role: .destructive) {
                errorLog.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved diagnostic entries from this device.")
        }
    }
}

private struct ErrorLogDetailView: View {
    let entry: ErrorLogEntry

    var body: some View {
        List {
            Section("Summary") {
                LabeledContent("Source", value: entry.source)
                LabeledContent {
                    Text(entry.timestamp, format: .dateTime.year().month().day().hour().minute().second())
                } label: {
                    Text("Time")
                }
            }

            Section("Message") {
                Text(entry.message)
                    .textSelection(.enabled)
            }

            if let errorDomain = entry.errorDomain, let errorCode = entry.errorCode {
                Section("Error") {
                    LabeledContent("Domain", value: errorDomain)
                    LabeledContent("Code", value: String(errorCode))
                }
            }

            if let details = entry.details, !details.isEmpty {
                Section("Details") {
                    Text(details)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.innerTubeBackground)
        .navigationTitle("Error Details")
        .navigationBarTitleDisplayMode(.inline)
    }
}
