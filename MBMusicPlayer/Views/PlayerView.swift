import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            LinearGradient(colors: [.mbAccent.opacity(0.32), .mbBackground, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44) }
                    Spacer()
                    Text("NOW PLAYING").font(.caption.bold()).tracking(1.3)
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                Spacer(minLength: 18)
                if let track = player.currentTrack {
                    ArtworkView(url: track.artwork, cornerRadius: 24)
                        .aspectRatio(1, contentMode: .fit)
                        .shadow(color: .black.opacity(0.45), radius: 28, y: 18)
                    Spacer(minLength: 35)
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
                    }
                    progress
                    controls
                }
                Spacer(minLength: 22)
            }
            .padding(.horizontal, 28)
        }
        .presentationDragIndicator(.hidden)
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
            Button(action: player.togglePlayback) {
                ZStack {
                    Circle().fill(.white).frame(width: 72, height: 72)
                    if player.isLoading { ProgressView().tint(.black) }
                    else { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title).foregroundStyle(.black).offset(x: player.isPlaying ? 0 : 2) }
                }
            }
            Button(action: player.next) { Image(systemName: "forward.fill").font(.title) }
        }
        .buttonStyle(.plain)
        .padding(.top, 22)
    }
}
