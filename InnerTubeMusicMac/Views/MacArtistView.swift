import SwiftUI

struct MacArtistView: View {
    private enum SongCollection: String, CaseIterable, Identifiable {
        case popular = "Popular"
        case allSongs = "All Songs"

        var id: Self { self }
    }

    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore

    let artist: ArtistSummary

    @State private var detail: ArtistDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()
    @State private var selectedSongCollection: SongCollection = .popular

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                hero

                if isLoading {
                    loadingView
                } else if let errorMessage, detail == nil {
                    errorView(errorMessage)
                } else if let detail {
                    songCollectionPicker
                    songList(displayedSongs(from: detail), title: displayedSongListTitle)
                    releases(detail.releaseGroups)

                    if !detail.description.isEmpty {
                        artistDescription(detail.description)
                    }

                    relatedArtists(detail.relatedArtists)
                }
            }
            .frame(maxWidth: 1120)
            .padding(.horizontal, 34)
            .padding(.top, 24)
            .padding(.bottom, 46)
            .frame(maxWidth: .infinity)
        }
        .background(Color.innerTubeBackground)
        .navigationTitle(displayName)
        .task(id: reloadID) {
            await loadArtist()
        }
    }

    private var displayName: String {
        let loadedName = detail?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return loadedName.isEmpty ? artist.name : loadedName
    }

    private var displaySubtitle: String {
        let loadedSubtitle = detail?.subtitle.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return loadedSubtitle.isEmpty ? artist.subtitle : loadedSubtitle
    }

    private var heroArtwork: URL? {
        artist.largeArtwork ?? detail?.largeArtwork
    }

    private var popularTracks: [Track] {
        detail?.popularSongs ?? []
    }

    private var displayedSongListTitle: String {
        selectedSongCollection == .popular ? "Popular Songs" : "All Songs"
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            MacArtistHeroArtwork(url: heroArtwork)

            LinearGradient(
                colors: [
                    Color.innerTubeBackground.opacity(0.12),
                    Color.innerTubeBackground.opacity(0.42),
                    Color.innerTubeBackground.opacity(0.97)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                colors: [Color.innerTubeBackground.opacity(0.92), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )

            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Artist")
                        .font(.caption.weight(.bold))
                        .tracking(1.1)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.innerTubeAccent)

                    Text(displayName)
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .lineLimit(2)
                        .minimumScaleFactor(0.72)

                    if !displaySubtitle.isEmpty {
                        Text(displaySubtitle)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 24)

                if !popularTracks.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            playPopular(shuffled: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            playPopular(shuffled: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.large)
                    .tint(.innerTubeAccent)
                }
            }
            .padding(30)
        }
        .frame(maxWidth: .infinity, minHeight: 300, maxHeight: 300)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 20, y: 10)
    }

    private var loadingView: some View {
        MacPanel {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.innerTubeAccent)
                Text("Loading artist…")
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
                Text("Artist Unavailable")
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

    @ViewBuilder
    private var songCollectionPicker: some View {
        Picker("Artist songs", selection: $selectedSongCollection) {
            ForEach(SongCollection.allCases) { collection in
                Text(collection.rawValue).tag(collection)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 420)
        .accessibilityLabel("Artist song collection")
    }

    private func displayedSongs(from detail: ArtistDetail) -> [Track] {
        switch selectedSongCollection {
        case .popular:
            detail.popularSongs
        case .allSongs:
            detail.allSongs
        }
    }

    @ViewBuilder
    private func songList(_ songs: [Track], title: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                MacSectionHeading(
                    title: title,
                    subtitle: songs.isEmpty ? nil : "Double-click a song to play it"
                )

                if !songs.isEmpty {
                    Button {
                        play(songs, shuffled: true)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)
                    .tint(.innerTubeAccent)

                    Button {
                        play(songs, shuffled: false)
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.innerTubeAccent)
                }
            }

            if songs.isEmpty {
                MacPanel {
                    ContentUnavailableView(
                        title == "All Songs" ? "No Songs" : "No Popular Songs",
                        systemImage: "music.note.list",
                        description: Text("YouTube Music did not return songs for this artist.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else {
                MacPanel(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                            MacTrackRow(
                                track: track,
                                context: songs,
                                showsArtwork: true,
                                index: index
                            )

                            if index < songs.count - 1 {
                                Divider()
                                    .opacity(0.42)
                                    .padding(.leading, 90)
                            }
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }

    @ViewBuilder
    private func releases(_ groups: [ArtistReleaseGroup]) -> some View {
        if groups.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                MacSectionHeading(title: "Releases")
                MacPanel {
                    ContentUnavailableView(
                        "No Releases",
                        systemImage: "square.stack",
                        description: Text("YouTube Music did not return releases for this artist.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 26) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 14) {
                        MacSectionHeading(title: group.title)

                        LazyVGrid(
                            columns: [
                                GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 20)
                            ],
                            alignment: .leading,
                            spacing: 24
                        ) {
                            ForEach(group.releases) { release in
                                NavigationLink {
                                    MacAlbumView(release: release)
                                } label: {
                                    MacArtistReleaseCard(release: release)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func artistDescription(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            MacSectionHeading(title: "About")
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
    private func relatedArtists(_ artists: [ArtistSummary]) -> some View {
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                MacSectionHeading(title: "Fans Also Like")

                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 20) {
                        ForEach(artists) { relatedArtist in
                            NavigationLink {
                                MacArtistView(artist: relatedArtist)
                            } label: {
                                MacRelatedArtistCard(artist: relatedArtist)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func playPopular(shuffled: Bool) {
        play(popularTracks, shuffled: shuffled)
    }

    private func play(_ source: [Track], shuffled: Bool) {
        let songs = shuffled ? source.shuffled() : source
        guard let first = songs.first else { return }
        player.play(first, in: songs)
    }

    private func loadArtist() async {
        isLoading = true
        errorMessage = nil

        do {
            let loaded: ArtistDetail
            do {
                loaded = try await youtube.artistDetails(
                    for: artist.id,
                    fallbackSubtitle: artist.subtitle
                )
            } catch {
                if error is CancellationError { throw error }
                let primaryError = error

                do {
                    loaded = try await loadAlternateArtist()
                } catch {
                    if error is CancellationError { throw error }
                    throw primaryError
                }
            }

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

    private func loadAlternateArtist() async throws -> ArtistDetail {
        let results = try await youtube.search(artist.name)
        try Task.checkCancellation()

        let requestedName = normalizedArtistName(artist.name)
        let alternate = results.artists.first {
            $0.id != artist.id && normalizedArtistName($0.name) == requestedName
        } ?? results.artists.first { $0.id != artist.id }

        guard let alternate else {
            throw YouTubeServiceError.message("No artist page was found for \(artist.name).")
        }

        return try await youtube.artistDetails(
            for: alternate.id,
            fallbackSubtitle: alternate.subtitle
        )
    }

    private func normalizedArtistName(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current
            )
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

private struct MacArtistHeroArtwork: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [.innerTubeAccent.opacity(0.82), .blue.opacity(0.34)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.mic")
                        .font(.system(size: 76, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct MacArtistReleaseCard: View {
    let release: ArtistRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ArtworkView(url: release.largeArtwork, cornerRadius: 14)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(Color.innerTubeBackground)
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.94), in: Circle())
                        .padding(9)
                }
                .shadow(color: .black.opacity(0.2), radius: 10, y: 5)
                .accessibilityHidden(true)

            Text(release.title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if !release.subtitle.isEmpty || release.year != nil {
                Text(release.subtitle.isEmpty ? release.year ?? "" : release.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens release")
    }
}

private struct MacRelatedArtistCard: View {
    let artist: ArtistSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ArtworkView(url: artist.largeArtwork, cornerRadius: 76)
                .frame(width: 152, height: 152)
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
                .accessibilityHidden(true)

            Text(artist.name)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(width: 152, alignment: .leading)

            if !artist.subtitle.isEmpty {
                Text(artist.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(width: 152, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens artist")
    }
}
