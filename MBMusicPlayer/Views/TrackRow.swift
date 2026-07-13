import SwiftUI

struct TrackRow: View {
    let track: Track
    let isFavorite: Bool
    let playAction: () -> Void
    let favoriteAction: () -> Void

    var body: some View {
        Button(action: playAction) {
            HStack(spacing: 13) {
                ArtworkView(url: track.artwork, cornerRadius: 10)
                    .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 5) {
                    Text(track.title).font(.body.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(track.artist).lineLimit(1)
                        if !track.formattedDuration.isEmpty {
                            Text("•")
                            Text(track.formattedDuration)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: favoriteAction) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(isFavorite ? Color.mbAccent : .secondary)
                        .contentShape(Rectangle())
                        .padding(8)
                }
                .buttonStyle(.plain)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}

struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 16

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.mbAccent.opacity(0.7), .blue.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}
