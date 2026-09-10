import SwiftUI

struct ArtistView: View {
    private enum SectionTab: String, CaseIterable, Identifiable {
        case popular = "Popular"
        case allSongs = "All Songs"
        case albums = "Albums"

        var id: Self { self }
    }

    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var detail: ArtistDetail?
    @State private var selectedTab: SectionTab = .popular
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()

    let artist: ArtistSummary

    var body: some View {
        ZStack {
            Color.innerTubeBackground.ignoresSafeArea()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    hero

                    if isLoading {
                        loadingView
                    } else if let errorMessage, detail == nil {
                        errorView(errorMessage)
                    } else if let detail {
                        contentPicker

                        switch selectedTab {
                        case .popular:
                            songList(detail.popularSongs, title: "Popular Songs")
                        case .allSongs:
                            songList(detail.allSongs, title: "All Songs")
                        case .albums:
                            releases(detail.releaseGroups)
                        }

                        relatedArtists(detail.relatedArtists)
                    }
                }
                .frame(maxWidth: 820)
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reloadID) {
            await loadArtist()
        }
    }

    private var displayName: String {
        guard let name = detail?.name, !name.isEmpty else { return artist.name }
        return name
    }

    private var bannerURL: URL? {
        // Keep the poster shown while loading so the hero does not visibly
        // change crop when the artist details and songs arrive.
        artist.largeArtwork ?? detail?.largeArtwork
    }

    private var heroMinimumHeight: CGFloat {
        horizontalSizeClass == .compact || dynamicTypeSize.isAccessibilitySize ? 360 : 280
    }

    private var hero: some View {
        heroCopy
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: heroMinimumHeight, alignment: .bottomLeading)
            .background {
                ZStack {
                    ArtistBannerView(url: bannerURL)
                    LinearGradient(
                        colors: [.clear, Color.innerTubeBackground.opacity(0.35), Color.innerTubeBackground.opacity(0.96)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 30))
            .accessibilityElement(children: .combine)
    }

    private var heroSubtitle: String {
        if let subtitle = detail?.subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
           !subtitle.isEmpty {
            return subtitle
        }
        return artist.subtitle
    }

    private var heroCopy: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(displayName)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)

            if !heroSubtitle.isEmpty {
                Text(heroSubtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var loadingView: some View {
        HStack(spacing: 12) {
            ProgressView().tint(.innerTubeAccent)
            Text("Loading artist…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title)
                .foregroundStyle(.secondary)
            Text("Artist unavailable").font(.headline)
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

    private var contentPicker: some View {
        Picker("Artist content", selection: $selectedTab) {
            ForEach(SectionTab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Artist sections")
        .onChange(of: selectedTab) { _, _ in
            AppHaptics.selection()
        }
    }

    @ViewBuilder
    private func songList(_ songs: [Track], title: String) -> some View {
        if songs.isEmpty {
            ContentUnavailableView(
                title == "All Songs" ? "No songs" : "No popular songs",
                systemImage: "music.note.list",
                description: Text("YouTube Music did not return songs for this artist.")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(.title3.bold())
                    Spacer()
                    Button {
                        let shuffledSongs = songs.shuffled()
                        guard let first = shuffledSongs.first else { return }
                        AppHaptics.mediumImpact()
                        player.play(first, in: shuffledSongs)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .labelStyle(.iconOnly)
                            .font(.subheadline.weight(.bold))
                            .frame(minWidth: 24)
                    }
                    .buttonStyle(.bordered)
                    .tint(.innerTubeAccent)
                    .accessibilityLabel("Shuffle \(title.lowercased()) by \(displayName)")

                    Button {
                        guard let first = songs.first else { return }
                        AppHaptics.mediumImpact()
                        player.play(first, in: songs)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.subheadline.weight(.bold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.innerTubeAccent)
                    .accessibilityLabel("Play \(title.lowercased()) by \(displayName)")
                }

                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                        HStack(spacing: 6) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .trailing)
                                .accessibilityHidden(true)

                            TrackRow(track: track) {
                                player.play(track, in: songs)
                            } queueAction: {
                                player.addToQueue(track)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) {
                            if index < songs.count - 1 {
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

    @ViewBuilder
    private func releases(_ groups: [ArtistReleaseGroup]) -> some View {
        if groups.isEmpty {
            ContentUnavailableView(
                "No albums",
                systemImage: "square.stack",
                description: Text("YouTube Music did not return releases for this artist.")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 14) {
                        Text(group.title).font(.title3.bold())
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 138, maximum: 220), spacing: 16)],
                            alignment: .leading,
                            spacing: 20
                        ) {
                            ForEach(group.releases) { release in
                                NavigationLink {
                                    AlbumView(release: release)
                                } label: {
                                    ArtistReleaseCard(release: release)
                                }
                                .buttonStyle(.plain)
                                .simultaneousGesture(TapGesture().onEnded {
                                    AppHaptics.selection()
                                })
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func relatedArtists(_ artists: [ArtistSummary]) -> some View {
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Fans Also Like").font(.title3.bold())

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(artists) { relatedArtist in
                            NavigationLink {
                                ArtistView(artist: relatedArtist)
                            } label: {
                                RelatedArtistCard(artist: relatedArtist)
                            }
                            .buttonStyle(.plain)
                            .simultaneousGesture(TapGesture().onEnded {
                                AppHaptics.selection()
                            })
                        }
                    }
                }
            }
        }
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
                AppErrorReporter.record(
                    error,
                    source: "ArtistView.primaryLookup",
                    message: "Primary artist lookup failed; trying alternate",
                    details: "Artist ID: \(artist.id)"
                )
                let directLookupError = error

                do {
                    loaded = try await loadAlternateArtist()
                } catch {
                    if error is CancellationError { throw error }
                    AppErrorReporter.record(
                        error,
                        source: "ArtistView.alternateLookup",
                        message: "Alternate artist lookup failed",
                        details: "Original artist ID: \(artist.id)"
                    )
                    throw directLookupError
                }
            }
            try Task.checkCancellation()
            detail = loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            AppErrorReporter.record(
                error,
                source: "ArtistView.load",
                message: "Unable to load artist",
                details: "Artist ID: \(artist.id)"
            )
            detail = nil
            errorMessage = error.localizedDescription
            AppHaptics.error()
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

private struct ArtistBannerView: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [.innerTubeAccent.opacity(0.8), .blue.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.mic")
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.3))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct ArtistReleaseCard: View {
    let release: ArtistRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(url: release.artwork, cornerRadius: 14)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)

            Text(release.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)

            if !release.subtitle.isEmpty || release.year != nil {
                Text(release.subtitle.isEmpty ? release.year ?? "" : release.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RelatedArtistCard: View {
    let artist: ArtistSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(url: artist.largeArtwork, cornerRadius: 62)
                .frame(width: 124, height: 124)
                .clipShape(Circle())
                .accessibilityHidden(true)

            Text(artist.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .frame(width: 124, alignment: .leading)

            if !artist.subtitle.isEmpty {
                Text(artist.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(width: 124, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens artist details")
    }
}
