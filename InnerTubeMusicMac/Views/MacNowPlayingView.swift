import SwiftUI

struct MacNowPlayingView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: PlaybackProgressState
    @State private var isScrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        Group {
            if let track = player.currentTrack {
                GeometryReader { proxy in
                    if proxy.size.width >= 820 {
                        HStack(alignment: .center, spacing: 38) {
                            nowPlayingColumn(track)
                                .frame(minWidth: 300, maxWidth: 390)
                            MacPanel(padding: 0) {
                                MacLyricsView()
                            }
                            .frame(maxWidth: .infinity, maxHeight: 610)
                        }
                        .padding(38)
                    } else {
                        ScrollView {
                            VStack(spacing: 32) {
                                nowPlayingColumn(track)
                                    .frame(maxWidth: 430)
                                MacPanel(padding: 0) {
                                    MacLyricsView()
                                        .frame(minHeight: 430)
                                }
                            }
                            .padding(28)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "Nothing playing",
                    systemImage: "music.note",
                    description: Text("Choose a song from Home, Discover, or your Library.")
                )
            }
        }
        .background(nowPlayingBackground)
        .navigationTitle("Now Playing")
        .onAppear { scrubValue = progress.elapsed }
        .onChange(of: progress.elapsed) { _, elapsed in
            if !isScrubbing { scrubValue = elapsed }
        }
    }

    private func nowPlayingColumn(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ArtworkView(url: track.largeArtwork, cornerRadius: 22)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.42), radius: 28, y: 16)

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(track.title)
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(track.artist)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                    if let album = track.albumName, !album.isEmpty {
                        Text(album)
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    library.toggle(track)
                } label: {
                    Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(library.contains(track) ? Color.innerTubeAccent : .secondary)
                }
                .buttonStyle(.borderless)
                .help(library.contains(track) ? "Remove from Library" : "Add to Library")
            }

            VStack(spacing: 12) {
                Slider(
                    value: $scrubValue,
                    in: 0...max(progress.duration, 1),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing { player.seek(to: scrubValue) }
                    }
                )
                .tint(.innerTubeAccent)

                HStack {
                    Text(Track.format(time: scrubValue))
                    Spacer()
                    if let quality = player.audioQualityLabel {
                        Text(quality)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(progress.duration > 0 ? Track.format(time: progress.duration) : "0:00")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 28) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                }
                .buttonStyle(.borderless)

                Button { player.togglePlayback() } label: {
                    ZStack {
                        Circle()
                            .fill(.white)
                            .frame(width: 54, height: 54)
                        if player.isLoading {
                            ProgressView()
                                .tint(Color.innerTubeBackground)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3.bold())
                                .foregroundStyle(Color.innerTubeBackground)
                                .offset(x: player.isPlaying ? 0 : 2)
                        }
                    }
                }
                .buttonStyle(.plain)

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                }
                .buttonStyle(.borderless)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var nowPlayingBackground: some View {
        ZStack {
            Color.innerTubeBackground
            RadialGradient(
                colors: [Color.innerTubeAccent.opacity(0.24), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 760
            )
            LinearGradient(
                colors: [.clear, Color.innerTubeBackground.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}
