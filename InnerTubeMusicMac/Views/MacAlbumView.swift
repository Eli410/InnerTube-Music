import SwiftUI

struct MacAlbumView: View {
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore

    let release: ArtistRelease

    @State private var detail: AlbumDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                hero

                if isLoading {
                    loadingView
                } else if let errorMessage, detail == nil {
                    errorView(errorMessage)
                } else if let detail {
                    if !detail.description.isEmpty {
                        descriptionPanel(detail.description)
                    }

                    trackList(detail.tracks)
                }
            }
            .frame(maxWidth: 1040)
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 46)
            .frame(maxWidth: .infinity)
        }
        .background(Color.innerTubeBackground)
        .navigationTitle(displayTitle)
        .task(id: reloadID) {
            await loadAlbum()
        }
    }

    private var displayTitle: String {
        let loadedTitle = detail?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return loadedTitle.isEmpty ? release.title : loadedTitle
    }

    private var displaySubtitle: String {
        let loadedSubtitle = detail?.subtitle.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return loadedSubtitle.isEmpty ? release.subtitle : loadedSubtitle
    }

    private var displayYear: String? {
        let value = detail?.year ?? release.year
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private var artworkURL: URL? {
        detail?.largeArtwork ?? release.largeArtwork
    }

    private var albumTracks: [Track] {
        detail?.tracks ?? []
    }

    private var hero: some View {
        MacPanel(padding: 28) {
            HStack(alignment: .bottom, spacing: 30) {
                ArtworkView(url: artworkURL, cornerRadius: 20)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(width: 260, height: 260)
                    .shadow(color: .black.opacity(0.34), radius: 20, y: 10)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 11) {
                    Text("Album")
                        .font(.caption.weight(.bold))
                        .tracking(1.1)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.innerTubeAccent)

                    Text(displayTitle)
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .lineLimit(3)
                        .minimumScaleFactor(0.72)

                    if !displaySubtitle.isEmpty || displayYear != nil {
                        HStack(spacing: 7) {
                            if !displaySubtitle.isEmpty {
                                Text(displaySubtitle)
                            }
                            if !displaySubtitle.isEmpty, displayYear != nil {
                                Text("•")
                            }
                            if let displayYear {
                                Text(displayYear)
                            }
                        }
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                    }

                    if let artist = detail?.artist {
                        NavigationLink {
                            MacArtistView(artist: artist)
                        } label: {
                            Label("View \(artist.name)", systemImage: "person.crop.circle")
                        }
                        .buttonStyle(.link)
                        .tint(.innerTubeAccent)
                    }

                    Spacer(minLength: 12)

                    if !albumTracks.isEmpty {
                        HStack(spacing: 10) {
                            Button {
                                playAlbum(shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                playAlbum(shuffled: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .frame(minWidth: 82)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .controlSize(.large)
                        .tint(.innerTubeAccent)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 260, alignment: .bottomLeading)
            }
        }
    }

    private var loadingView: some View {
        MacPanel {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.innerTubeAccent)
                Text("Loading album…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    private func errorView(_ message: String) -> some View {
        MacPanel {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.innerTubeAccent)
                Text("Album Unavailable")
                    .font(.title3.bold())
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
                Button("Try Again") {
                    reloadID = UUID()
                }
                .buttonStyle(.borderedProminent)
                .tint(.innerTubeAccent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        }
    }

    private func descriptionPanel(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            MacSectionHeading(title: "About This Album")
            MacPanel {
                Text(description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func trackList(_ tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                MacSectionHeading(
                    title: "Songs",
                    subtitle: tracks.isEmpty ? nil : songCountLabel(tracks.count)
                )

                if !tracks.isEmpty {
                    Button {
                        playAlbum(shuffled: true)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)
                    .tint(.innerTubeAccent)

                    Button {
                        playAlbum(shuffled: false)
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.innerTubeAccent)
                }
            }

            if tracks.isEmpty {
                MacPanel {
                    ContentUnavailableView(
                        "No Songs",
                        systemImage: "music.note.list",
                        description: Text("YouTube Music did not return songs for this album.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else {
                MacPanel(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            MacTrackRow(
                                track: track,
                                context: tracks,
                                showsArtwork: false,
                                index: index
                            )

                            if index < tracks.count - 1 {
                                Divider()
                                    .opacity(0.42)
                                    .padding(.leading, 48)
                            }
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }

    private func playAlbum(shuffled: Bool) {
        let tracks = shuffled ? albumTracks.shuffled() : albumTracks
        guard let first = tracks.first else { return }
        player.play(first, in: tracks)
    }

    private func songCountLabel(_ count: Int) -> String {
        "\(count) \(count == 1 ? "song" : "songs") · Double-click to play"
    }

    private func loadAlbum() async {
        isLoading = true
        errorMessage = nil

        do {
            let loaded = try await youtube.albumDetails(for: release)
            try Task.checkCancellation()
            detail = loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            detail = nil
            errorMessage = error.localizedDescription
        }

        guard !Task.isCancelled else { return }
        isLoading = false
    }
}
