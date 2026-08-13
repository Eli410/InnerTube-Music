import SwiftUI

struct MacLibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerStore

    var body: some View {
        Group {
            if library.favorites.isEmpty {
                emptyLibrary
            } else {
                libraryContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.innerTubeBackground)
        .navigationTitle("Library")
        .toolbar {
            if !library.favorites.isEmpty {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        play(shuffled: true)
                    } label: {
                        Label("Shuffle Library", systemImage: "shuffle")
                    }

                    Button {
                        play()
                    } label: {
                        Label("Play Library", systemImage: "play.fill")
                    }
                }
            }
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label("Your Library Is Waiting", systemImage: "heart")
        } description: {
            Text("Use the heart beside a song to keep it here. Your favorites are saved on this Mac.")
        }
    }

    private var libraryContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                libraryHero

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Favorite Songs")
                            .font(.title2.bold())
                        Text(songCountLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    LazyVStack(spacing: 2) {
                        ForEach(Array(library.favorites.enumerated()), id: \.element.id) { index, track in
                            MacTrackRow(
                                track: track,
                                context: library.favorites,
                                index: index
                            )

                            if track.id != library.favorites.last?.id {
                                Divider()
                                    .opacity(0.32)
                                    .padding(.leading, 89)
                            }
                        }
                    }
                    .padding(8)
                    .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(.white.opacity(0.065), lineWidth: 1)
                    }
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 24)
            .padding(.bottom, 44)
            .frame(maxWidth: .infinity)
        }
    }

    private var libraryHero: some View {
        MacPanel(padding: 24) {
            HStack(spacing: 26) {
                MacArtworkMosaic(tracks: library.favorites)
                    .frame(width: 190, height: 190)
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 9)

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("YOUR MUSIC")
                            .font(.caption2.weight(.heavy))
                            .tracking(1.2)
                            .foregroundStyle(Color.innerTubeAccent)
                        Text("Favorite Songs")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                        Text("\(songCountLabel) ready to play whenever you are.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Button {
                            play()
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.innerTubeAccent)
                        .controlSize(.large)

                        Button {
                            play(shuffled: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var songCountLabel: String {
        let count = library.favorites.count
        return count == 1 ? "1 song" : "\(count) songs"
    }

    private func play(shuffled: Bool = false) {
        let tracks = shuffled ? library.favorites.shuffled() : library.favorites
        guard let first = tracks.first else { return }
        player.play(first, in: tracks)
    }
}
