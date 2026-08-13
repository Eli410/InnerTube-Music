import SwiftUI

struct PlaylistView: View {
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let playlist: PlaylistSummary

    @State private var detail: PlaylistDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()

    var body: some View {
        ZStack {
            Color.innerTubeBackground.ignoresSafeArea()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    hero

                    if isLoading {
                        loadingView
                    } else if let errorMessage, detail == nil {
                        errorView(errorMessage)
                    } else if let detail {
                        controls(for: detail.tracks)

                        if !detail.description.isEmpty {
                            Text(detail.description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        trackList(detail.tracks)
                    }
                }
                .frame(maxWidth: 820)
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reloadID) {
            await loadPlaylist()
        }
    }

    private var displayTitle: String {
        let loadedTitle = detail?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return loadedTitle.isEmpty ? playlist.title : loadedTitle
    }

    private var displaySubtitle: String {
        let loadedSubtitle = detail?.subtitle.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return loadedSubtitle.isEmpty ? playlist.subtitle : loadedSubtitle
    }

    private var artworkURL: URL? {
        detail?.largeArtwork ?? playlist.largeArtwork
    }

    private var hero: some View {
        Group {
            if horizontalSizeClass == .regular {
                HStack(alignment: .bottom, spacing: 28) {
                    cover
                        .frame(width: 280, height: 280)
                    heroCopy
                    Spacer(minLength: 0)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    cover
                        .frame(maxWidth: 360)
                    heroCopy
                }
            }
        }
        .padding(.top, 12)
    }

    private var cover: some View {
        ArtworkView(url: artworkURL, cornerRadius: 24)
            .aspectRatio(1, contentMode: .fit)
            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            .accessibilityHidden(true)
    }

    private var heroCopy: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Playlist")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.innerTubeAccent)
                .textCase(.uppercase)

            Text(displayTitle)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)

            if !displaySubtitle.isEmpty {
                Text(displaySubtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var loadingView: some View {
        HStack(spacing: 12) {
            ProgressView().tint(.innerTubeAccent)
            Text("Loading playlist…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title)
                .foregroundStyle(.secondary)
            Text("Playlist unavailable").font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try Again") {
                AppHaptics.mediumImpact()
                reloadID = UUID()
            }
            .buttonStyle(.borderedProminent)
            .tint(.innerTubeAccent)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder
    private func controls(for tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            HStack(spacing: 12) {
                Button {
                    let shuffledTracks = tracks.shuffled()
                    guard let first = shuffledTracks.first else { return }
                    AppHaptics.mediumImpact()
                    player.play(first, in: shuffledTracks)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.subheadline.weight(.bold))
                }
                .buttonStyle(.bordered)
                .tint(.innerTubeAccent)

                Button {
                    guard let first = tracks.first else { return }
                    AppHaptics.mediumImpact()
                    player.play(first, in: tracks)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.innerTubeAccent)
            }
        }
    }

    @ViewBuilder
    private func trackList(_ tracks: [Track]) -> some View {
        if tracks.isEmpty {
            ContentUnavailableView(
                "No songs",
                systemImage: "music.note.list",
                description: Text("YouTube Music did not return songs for this playlist.")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Text("Songs").font(.title3.bold())

                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                        HStack(spacing: 6) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .trailing)
                                .accessibilityHidden(true)

                            TrackRow(track: track, isFavorite: library.contains(track)) {
                                player.play(track, in: tracks)
                            } favoriteAction: {
                                library.toggle(track)
                            } queueAction: {
                                player.addToQueue(track)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) {
                            if index < tracks.count - 1 {
                                Rectangle()
                                    .fill(.white.opacity(0.12))
                                    .frame(height: 1)
                                    .padding(.leading, 106)
                            }
                        }
                    }
                }
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22))
                .clipShape(RoundedRectangle(cornerRadius: 22))
            }
        }
    }

    private func loadPlaylist() async {
        isLoading = true
        errorMessage = nil

        do {
            let loaded = try await youtube.playlistDetails(for: playlist)
            try Task.checkCancellation()
            detail = loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            AppErrorReporter.record(
                error,
                source: "PlaylistView.load",
                message: "Unable to load playlist",
                details: "Playlist ID: \(playlist.id)"
            )
            detail = nil
            errorMessage = error.localizedDescription
            AppHaptics.error()
        }

        guard !Task.isCancelled else { return }
        isLoading = false
    }
}
