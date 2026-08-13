import SwiftUI

struct MacPlayerBar: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: PlaybackProgressState
    @Binding var selection: MacDestination
    @Binding var isInspectorPresented: Bool
    @State private var isScrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        HStack(spacing: 18) {
            trackIdentity
                .frame(minWidth: 210, idealWidth: 260, maxWidth: 320, alignment: .leading)

            Spacer(minLength: 0)

            transport
                .frame(minWidth: 320, idealWidth: 460, maxWidth: 560)

            Spacer(minLength: 0)

            trailingControls
                .frame(minWidth: 210, idealWidth: 260, maxWidth: 320, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.1))
                .frame(height: 1)
        }
        .onAppear { scrubValue = progress.elapsed }
        .onChange(of: progress.elapsed) { _, elapsed in
            if !isScrubbing { scrubValue = elapsed }
        }
        .accessibilityElement(children: .contain)
    }

    private var trackIdentity: some View {
        Button {
            selection = .nowPlaying
        } label: {
            HStack(spacing: 12) {
                ArtworkView(url: player.currentTrack?.artwork, cornerRadius: 8)
                    .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.title ?? "Not Playing")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text(player.currentTrack?.artist ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let quality = player.audioQualityLabel {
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

    private var transport: some View {
        VStack(spacing: 6) {
            HStack(spacing: 20) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                }
                .buttonStyle(.borderless)

                Button { player.togglePlayback() } label: {
                    ZStack {
                        Circle()
                            .fill(.white)
                            .frame(width: 34, height: 34)
                        if player.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Color.innerTubeBackground)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.innerTubeBackground)
                                .offset(x: player.isPlaying ? 0 : 1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(player.isPlaying ? "Pause" : "Play")

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: 9) {
                Text(Track.format(time: scrubValue))
                    .frame(width: 42, alignment: .trailing)
                Slider(
                    value: $scrubValue,
                    in: 0...max(progress.duration, 1),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing { player.seek(to: scrubValue) }
                    }
                )
                .tint(.innerTubeAccent)
                Text(progress.duration > 0 ? Track.format(time: progress.duration) : "0:00")
                    .frame(width: 42, alignment: .leading)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var trailingControls: some View {
        HStack(spacing: 12) {
            if let track = player.currentTrack {
                Button {
                    library.toggle(track)
                } label: {
                    Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                        .foregroundStyle(library.contains(track) ? Color.innerTubeAccent : .secondary)
                }
                .buttonStyle(.borderless)
                .help(library.contains(track) ? "Remove from Library" : "Add to Library")
            }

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

            Button {
                isInspectorPresented.toggle()
            } label: {
                Image(systemName: "list.bullet")
                    .foregroundStyle(isInspectorPresented ? Color.innerTubeAccent : .secondary)
            }
            .buttonStyle(.borderless)
            .help(isInspectorPresented ? "Hide Queue and Lyrics" : "Show Queue and Lyrics")
        }
    }
}
