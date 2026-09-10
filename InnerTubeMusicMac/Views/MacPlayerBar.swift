import SwiftUI

struct MacPlayerBar: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: PlaybackProgressState
    @EnvironmentObject private var playbackHandoff: PlaybackHandoffCoordinator
    @Binding var selection: MacDestination
    @Binding var isInspectorPresented: Bool
    var remoteSummary: RemotePlaybackSummary?
    @State private var isScrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        Group {
            if let remoteTrack = remoteSummary?.track {
                playerBar(
                    track: remoteTrack.lyricsLookupTrack,
                    elapsed: progress.elapsed,
                    duration: progress.duration,
                    isPlaying: remoteTrack.isPlaying,
                    isLoading: false,
                    quality: nil,
                    isRemote: true
                )
            } else if let track = player.currentTrack {
                playerBar(
                    track: track,
                    elapsed: progress.elapsed,
                    duration: progress.duration,
                    isPlaying: player.isPlaying,
                    isLoading: player.isLoading,
                    quality: player.audioQualityLabel,
                    isRemote: false
                )
            }
        }
        .onAppear { scrubValue = progress.elapsed }
        .onChange(of: progress.elapsed) { _, elapsed in
            if remoteSummary == nil, !isScrubbing { scrubValue = elapsed }
        }
        .accessibilityElement(children: .contain)
    }

    private func playerBar(
        track: Track,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        isLoading: Bool,
        quality: String?,
        isRemote: Bool
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            regularLayout(
                track: track,
                elapsed: elapsed,
                duration: duration,
                isPlaying: isPlaying,
                isLoading: isLoading,
                quality: quality,
                isRemote: isRemote
            )
            compactLayout(
                track: track,
                elapsed: elapsed,
                duration: duration,
                isPlaying: isPlaying,
                isLoading: isLoading,
                quality: quality,
                isRemote: isRemote
            )
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: [])
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
        .padding(12)
    }

    private func regularLayout(
        track: Track,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        isLoading: Bool,
        quality: String?,
        isRemote: Bool
    ) -> some View {
        HStack(spacing: 14) {
            trackIdentity(track: track, quality: quality, isRemote: isRemote)
                .frame(minWidth: 150, idealWidth: 240, maxWidth: 320, alignment: .leading)

            Spacer(minLength: 0)

            transport(
                elapsed: elapsed,
                duration: duration,
                isPlaying: isPlaying,
                isLoading: isLoading,
                isRemote: isRemote
            )
                .frame(minWidth: 250, idealWidth: 420, maxWidth: 560)

            Spacer(minLength: 0)

            trailingControls(track: track, isRemote: isRemote)
                .frame(minWidth: 175, idealWidth: 260, maxWidth: 360, alignment: .trailing)
        }
    }

    private func compactLayout(
        track: Track,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        isLoading: Bool,
        quality: String?,
        isRemote: Bool
    ) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                trackIdentity(track: track, quality: quality, isRemote: isRemote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)

                trailingControls(track: track, isRemote: isRemote)
                    .fixedSize(horizontal: true, vertical: false)
            }

            transport(
                elapsed: elapsed,
                duration: duration,
                isPlaying: isPlaying,
                isLoading: isLoading,
                isRemote: isRemote
            )
                .frame(maxWidth: .infinity)
        }
    }

    private func trackIdentity(track: Track, quality: String?, isRemote: Bool) -> some View {
        Button {
            selection = .nowPlaying
        } label: {
            HStack(spacing: 12) {
                ArtworkView(url: track.artwork, cornerRadius: 8)
                    .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isRemote {
                        Text(remotePlaybackLocation)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.innerTubeAccent)
                            .lineLimit(1)
                    } else if let quality {
                        Text(quality)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func transport(
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        isLoading: Bool,
        isRemote: Bool
    ) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 20) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                }
                .buttonStyle(.borderless)
                .disabled(isRemote)

                if isRemote {
                    Button {
                        Task { await playbackHandoff.takeOver() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(.white)
                                .frame(width: 34, height: 34)
                            if playbackHandoff.transferPhase.isInProgress {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color.innerTubeBackground)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Color.innerTubeBackground)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        playbackHandoff.transferPhase.isInProgress
                            || !playbackHandoff.canTakeOver
                    )
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .help(takeoverHelp)
                    .accessibilityLabel("Take Over")
                } else {
                    Button { player.togglePlayback() } label: {
                        ZStack {
                            Circle()
                                .fill(.white)
                                .frame(width: 34, height: 34)
                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color.innerTubeBackground)
                            } else {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Color.innerTubeBackground)
                                    .offset(x: isPlaying ? 0 : 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(isPlaying ? "Pause" : "Play")
                }

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                }
                .buttonStyle(.borderless)
                .disabled(isRemote)
            }

            HStack(spacing: 9) {
                Text(Track.format(time: isRemote ? elapsed : scrubValue))
                    .frame(width: 42, alignment: .trailing)
                Slider(
                    value: Binding(
                        get: { isRemote ? elapsed : scrubValue },
                        set: { if !isRemote { scrubValue = $0 } }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        guard !isRemote else { return }
                        isScrubbing = editing
                        if !editing { player.seek(to: scrubValue) }
                    }
                )
                .tint(.innerTubeAccent)
                .disabled(isRemote)
                Text(duration > 0 ? Track.format(time: duration) : "0:00")
                    .frame(width: 42, alignment: .leading)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func trailingControls(track: Track, isRemote: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                library.toggle(track)
            } label: {
                Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                    .foregroundStyle(library.contains(track) ? Color.innerTubeAccent : .secondary)
            }
            .buttonStyle(.borderless)
            .help(library.contains(track) ? "Remove from Library" : "Add to Library")

            Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { player.volume },
                    set: { player.setVolume($0) }
                ),
                in: 0...1
            )
            .frame(width: 86)
            .disabled(isRemote)

            Button {
                isInspectorPresented.toggle()
            } label: {
                Image(systemName: "list.bullet")
                    .foregroundStyle(isInspectorPresented ? Color.innerTubeAccent : .secondary)
            }
            .buttonStyle(.borderless)
            .disabled(isRemote)
            .help(isInspectorPresented ? "Hide Queue" : "Show Queue")
        }
    }

    private var takeoverHelp: String {
        guard let ownerName = remoteOwnerDisplayName else {
            return "Continue playback on this Mac"
        }
        return "Stop playback on \(ownerName) and continue it on this Mac"
    }

    private var remotePlaybackLocation: String {
        "Playing on \(remoteOwnerDisplayName ?? "another device")"
    }

    private var remoteOwnerDisplayName: String? {
        guard let owner = remoteSummary?.owner else { return nil }
        let name = owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? owner.platform.displayName : name
    }
}
