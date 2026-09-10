import SwiftUI

struct TrackRow: View {
    let track: Track
    let isFavorite: Bool
    let playAction: () -> Void
    let favoriteAction: (() -> Void)?
    let queueAction: () -> Void

    init(
        track: Track,
        isFavorite: Bool = false,
        playAction: @escaping () -> Void,
        favoriteAction: (() -> Void)? = nil,
        queueAction: @escaping () -> Void
    ) {
        self.track = track
        self.isFavorite = isFavorite
        self.playAction = playAction
        self.favoriteAction = favoriteAction
        self.queueAction = queueAction
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                AppHaptics.mediumImpact()
                playAction()
            } label: {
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
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(track.title) by \(track.artist)")

            Button {
                AppHaptics.mediumImpact()
                queueAction()
            } label: {
                Image(systemName: "text.badge.plus")
                    .foregroundStyle(Color.innerTubeAccent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add \(track.title) to queue")

            if let favoriteAction {
                Button {
                    AppHaptics.selection()
                    favoriteAction()
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(isFavorite ? Color.innerTubeAccent : .secondary)
                        .contentShape(Rectangle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "Remove \(track.title) from library" : "Add \(track.title) to library")
            }
        }
        .padding(.vertical, 4)
    }
}

struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 16

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(colors: [.innerTubeAccent.opacity(0.7), .blue.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: "music.note").foregroundStyle(.white.opacity(0.8))
                        }
                    }
                }
            }
            // The square canvas owns layout; the loaded image can only render
            // inside it and therefore cannot expand a grid or row.
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}
