import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var lyricsStore: LyricsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingLyrics = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [.mbAccent.opacity(0.32), .mbBackground, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44) }
                        .accessibilityLabel("Close player")
                    Spacer()
                    Text("NOW PLAYING").font(.caption.bold()).tracking(1.3)
                    Spacer()
                    Button {
                        if reduceMotion {
                            showingLyrics.toggle()
                        } else {
                            withAnimation(.easeInOut(duration: 0.25)) { showingLyrics.toggle() }
                        }
                    } label: {
                        Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(.headline)
                            .foregroundStyle(showingLyrics ? Color.mbAccent : .white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(showingLyrics ? "Show artwork" : "Show lyrics")
                }
                if let track = player.currentTrack {
                    Group {
                        if showingLyrics {
                            LyricsView(track: track)
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        } else {
                            artworkAndMetadata(track)
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }
                    .frame(maxHeight: .infinity)
                    progress
                    controls
                }
                Spacer(minLength: 22)
            }
            .padding(.horizontal, 28)
        }
        .presentationDragIndicator(.hidden)
        .task(id: player.currentTrack?.id) {
            guard let track = player.currentTrack else { return }
            await lyricsStore.load(track)
        }
    }

    private func artworkAndMetadata(_ track: Track) -> some View {
        GeometryReader { geometry in
            if geometry.size.height < 300 {
                HStack(spacing: 20) {
                    ArtworkView(url: track.artwork, cornerRadius: 18)
                        .frame(
                            width: min(geometry.size.height, geometry.size.width * 0.42),
                            height: min(geometry.size.height, geometry.size.width * 0.42)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 20, y: 12)
                    metadata(track)
                }
            } else {
                let artworkSide = min(geometry.size.width, max(geometry.size.height - 150, 100))
                VStack(spacing: 0) {
                    Spacer(minLength: 10)
                    ArtworkView(url: track.artwork, cornerRadius: 24)
                        .frame(width: artworkSide, height: artworkSide)
                        .shadow(color: .black.opacity(0.45), radius: 28, y: 18)
                    Spacer(minLength: 16)
                    metadata(track)
                }
            }
        }
    }

    private func metadata(_ track: Track) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 7) {
                Text(track.title).font(.title2.bold()).lineLimit(2)
                Text(track.artist).font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { library.toggle(track) } label: {
                Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                    .font(.title2).foregroundStyle(library.contains(track) ? Color.mbAccent : .white)
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel(library.contains(track) ? "Remove from library" : "Add to library")
        }
    }

    private var progress: some View {
        VStack(spacing: 5) {
            Slider(value: Binding(get: { player.elapsed }, set: player.seek), in: 0...max(player.duration, 1)).tint(.white)
            HStack {
                Text(Track.format(time: player.elapsed))
                Spacer()
                Text("-" + Track.format(time: max(player.duration - player.elapsed, 0)))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.padding(.top, 26)
    }

    private var controls: some View {
        HStack(spacing: 45) {
            Button(action: player.previous) { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel("Previous track or restart song")
            Button(action: player.togglePlayback) {
                ZStack {
                    Circle().fill(.white).frame(width: 72, height: 72)
                    if player.isLoading { ProgressView().tint(.black) }
                    else { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title).foregroundStyle(.black).offset(x: player.isPlaying ? 0 : 2) }
                }
            }
            .accessibilityLabel(player.isLoading ? "Stop loading" : (player.isPlaying ? "Pause" : "Play"))
            Button(action: player.next) { Image(systemName: "forward.fill").font(.title) }
                .accessibilityLabel("Next track")
        }
        .buttonStyle(.plain)
        .padding(.top, 22)
    }
}
