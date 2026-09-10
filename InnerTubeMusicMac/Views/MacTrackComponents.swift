import SwiftUI

struct MacTrackRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerStore

    let track: Track
    var context: [Track]?
    var showsArtwork = true
    var index: Int?

    var body: some View {
        let isCurrent = player.currentTrack?.id == track.id

        HStack(spacing: 12) {
            if let index {
                Text("\(index + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .trailing)
            }

            if showsArtwork {
                ZStack {
                    ArtworkView(url: track.artwork, cornerRadius: 7)
                        .frame(width: 44, height: 44)

                    if isCurrent {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(.black.opacity(0.42))
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.white)
                            .symbolEffect(
                                .variableColor.iterative.reversing,
                                options: .repeating.speed(0.8),
                                isActive: player.isPlaying && !reduceMotion
                            )
                    }
                }
                .frame(width: 44, height: 44)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? Color.innerTubeAccent : .primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if !track.formattedDuration.isEmpty {
                Text(track.formattedDuration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Button {
                library.toggle(track)
            } label: {
                Image(systemName: library.contains(track) ? "heart.fill" : "heart")
                    .foregroundStyle(library.contains(track) ? Color.innerTubeAccent : .secondary)
            }
            .buttonStyle(.borderless)
            .help(library.contains(track) ? "Remove from Library" : "Add to Library")

            Menu {
                Button("Play Now", systemImage: "play.fill") {
                    player.play(track, in: context)
                }
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    player.addToQueue(track)
                }
                Divider()
                Button(
                    library.contains(track) ? "Remove from Library" : "Add to Library",
                    systemImage: library.contains(track) ? "heart.slash" : "heart"
                ) {
                    library.toggle(track)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 20)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isCurrent ? Color.innerTubeAccent.opacity(0.12) : .clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    isCurrent ? Color.innerTubeAccent.opacity(0.3) : .clear,
                    lineWidth: 1
                )
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            player.play(track, in: context)
        }
        .contextMenu {
            Button("Play Now") { player.play(track, in: context) }
            Button("Add to Queue") { player.addToQueue(track) }
            Button(library.contains(track) ? "Remove from Library" : "Add to Library") {
                library.toggle(track)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(track.macAccessibilityDescription)
        .accessibilityValue(
            isCurrent ? (player.isPlaying ? "Now playing" : "Paused") : ""
        )
        .accessibilityAction(named: "Play") {
            player.play(track, in: context)
        }
        .animation(.easeInOut(duration: 0.2), value: isCurrent)
    }
}

struct MacTrackCard: View {
    @EnvironmentObject private var player: PlayerStore
    let track: Track
    var eyebrow: String?
    var context: [Track]?
    var preferenceContext: PlaybackPreferenceContext = .intentional

    var body: some View {
        Button {
            play()
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                ArtworkView(url: track.largeArtwork, cornerRadius: 14)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "play.fill")
                            .font(.headline)
                            .foregroundStyle(Color.innerTubeBackground)
                            .frame(width: 38, height: 38)
                            .background(.white, in: Circle())
                            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                            .padding(10)
                    }

                if let eyebrow {
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .tracking(0.7)
                        .foregroundStyle(Color.innerTubeAccent)
                }

                Text(track.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Play Now") { play() }
            Button("Add to Queue") { player.addToQueue(track) }
        }
    }

    private func play() {
        player.play(
            track,
            in: context,
            preferenceContext: preferenceContext,
            intentionalTrackID: track.id
        )
    }
}

struct MacArtworkMosaic: View {
    let tracks: [Track]

    var body: some View {
        let artworkTracks = Array(tracks.prefix(4))
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
            ForEach(0..<4, id: \.self) { index in
                ArtworkView(
                    url: artworkTracks.indices.contains(index) ? artworkTracks[index].largeArtwork : nil,
                    cornerRadius: 8
                )
                .aspectRatio(1, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}
