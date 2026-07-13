import SwiftUI

struct MiniPlayerView: View {
    @EnvironmentObject private var player: PlayerStore
    @Binding var showingPlayer: Bool

    var body: some View {
        Button { showingPlayer = true } label: {
            HStack(spacing: 11) {
                if let track = player.currentTrack {
                    ArtworkView(url: track.artwork, cornerRadius: 9).frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if player.isLoading {
                    ProgressView().tint(.white).frame(width: 42, height: 42)
                } else {
                    Button(action: player.togglePlayback) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3).frame(width: 42, height: 42)
                    }.buttonStyle(.plain)
                }
                Button(action: player.next) {
                    Image(systemName: "forward.fill").frame(width: 36, height: 42)
                }.buttonStyle(.plain)
            }
            .padding(7)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}
