import SwiftUI

/// The store owns the draft so output changes can suspend and resume its
/// preview. This view's token prevents a dismissed window from cancelling a
/// newer editing session.
struct EqualizerView: View {
    @EnvironmentObject private var equalizer: EqualizerStore
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var sessionID: UUID?

    private var profile: EqualizerProfile? {
        guard let sessionID, equalizer.draft?.id == sessionID else { return nil }
        return equalizer.draft?.profile
    }

    private var isLocalPlayback: Bool {
        !playbackHandoff.shouldPresentRemotePlayback
    }

    private var previewIsConnected: Bool {
        guard let profile else { return false }
        return equalizer.activeOutput?.id == profile.outputID
    }

    var body: some View {
        NavigationStack {
            Group {
                if let profile {
                    editor(profile)
                } else {
                    ContentUnavailableView(
                        equalizer.draft == nil ? "No Audio Output" : "Equalizer Is Already Open",
                        systemImage: "slider.horizontal.3",
                        description: Text(
                            equalizer.draft == nil
                                ? "Connect an audio output to adjust and save its equalizer profile."
                                : "Finish editing in the other window, then reopen the equalizer here."
                        )
                    )
                }
            }
            .background(Color.innerTubeBackground)
            .navigationTitle("Equalizer")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        cancelEditing()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let sessionID {
                            equalizer.saveEditing(sessionID: sessionID)
                            self.sessionID = nil
                        }
                        dismiss()
                    }
                    .disabled(profile == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 560, idealHeight: 680)
        #endif
        .onAppear {
            beginEditingIfNeeded()
        }
        .onChange(of: equalizer.activeOutput?.id) { _, _ in
            // If the editor opened without an output, a newly connected one
            // becomes its target. An existing draft never changes target.
            beginEditingIfNeeded()
        }
        .onDisappear {
            cancelEditing()
        }
    }

    private func editor(_ profile: EqualizerProfile) -> some View {
        Form {
            Section {
                LabeledContent("Output", value: profile.displayName)

                if !previewIsConnected {
                    Label {
                        Text("Preview paused. Connect \(profile.displayName) to hear these changes.")
                    } icon: {
                        Image(systemName: "speaker.slash")
                    }
                    .font(.callout)
                    .foregroundStyle(.orange)

                    if let output = equalizer.activeOutput {
                        LabeledContent("Current output", value: output.name)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Enable Equalizer", isOn: profileBinding(\.isEnabled, default: false))
            } header: {
                Text("Output Profile")
            } footer: {
                Text("Save applies this profile to \(profile.displayName) whenever it connects. Profiles stay on this device.")
            }

            Section("Live Preview") {
                if isLocalPlayback, let track = player.currentTrack {
                    HStack(spacing: 12) {
                        ArtworkView(url: track.artwork, cornerRadius: 8)
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text(track.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Button {
                            player.togglePlayback()
                        } label: {
                            Image(systemName: playbackIsActive ? "pause.fill" : "play.fill")
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(playbackIsActive ? "Pause current song" : "Play current song")
                    }
                }

                Text(previewStatus(profile))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                EqualizerGainControl(
                    title: "Bass",
                    detail: "Low tones and punch",
                    value: profileBinding(\.bassDB, default: 0)
                )
                EqualizerGainControl(
                    title: "Mid",
                    detail: "Vocals and instruments",
                    value: profileBinding(\.midDB, default: 0)
                )
                EqualizerGainControl(
                    title: "Treble",
                    detail: "High tones and detail",
                    value: profileBinding(\.trebleDB, default: 0)
                )

                Button("Reset") {
                    updateDraft { $0.applyPreset(.flat) }
                }
            } header: {
                Text("Sound")
            } footer: {
                Text("Zero is neutral. Adjust while listening, then Save to remember this sound for your output.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var playbackIsActive: Bool {
        player.isPlaying || (player.isLoading && player.hasPendingPlaybackIntent)
    }

    private func previewStatus(_ profile: EqualizerProfile) -> String {
        if !isLocalPlayback {
            return "Playback is on another device. Play a song here to preview; you can still edit and save this output’s profile."
        }
        if !previewIsConnected {
            return "You can keep editing and save for \(profile.displayName). The current output uses its own saved profile."
        }
        guard player.currentTrack != nil else {
            return "Play a song on this device to preview your changes. You can still edit and save this profile."
        }
        if !profile.isEnabled {
            return "Equalizer is off. Enable it to hear your changes; you can still adjust and save the profile."
        }
        return player.equalizerStatusText
    }

    private func profileBinding<Value>(
        _ keyPath: WritableKeyPath<EqualizerProfile, Value>,
        default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { profile?[keyPath: keyPath] ?? fallback },
            set: { value in updateDraft { $0[keyPath: keyPath] = value } }
        )
    }

    private func updateDraft(_ update: (inout EqualizerProfile) -> Void) {
        guard let sessionID else { return }
        equalizer.updateDraft(sessionID: sessionID, update)
    }

    private func beginEditingIfNeeded() {
        guard sessionID == nil else { return }
        sessionID = equalizer.beginEditing()
    }

    private func cancelEditing() {
        guard let sessionID else { return }
        equalizer.cancelEditing(sessionID: sessionID)
        self.sessionID = nil
    }

}

private struct EqualizerGainControl: View {
    let title: String
    let detail: String
    @Binding var value: Double

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(value, format: .number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(1)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("dB")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .accessibilityHidden(true)

            Slider(value: $value, in: EqualizerProfile.gainRange, step: 0.5) {
                Text(title)
            }
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue("\(value, specifier: "%.1f") decibels")
            .accessibilityHint(detail)

            HStack {
                Text("Less")
                Spacer()
                Text("0")
                Spacer()
                Text("More")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
    }
}
