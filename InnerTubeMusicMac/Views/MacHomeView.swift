import SwiftUI

struct MacHomeView: View {
    @EnvironmentObject private var history: ListeningHistoryStore
    @EnvironmentObject private var recommendations: HomeRecommendationsStore
    @EnvironmentObject private var artistMixStore: ArtistMixStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerStore
    @State private var launchingArtistIDs = Set<String>()

    let openDiscover: () -> Void

    private var rotationRecords: [ListeningRecord] {
        history.rotationRecords(limit: 12)
    }

    private var rotationTracks: [Track] {
        rotationRecords.map(\.track)
    }

    private var recentRecords: [ListeningRecord] {
        history.recentRecords(limit: 10)
    }

    private var artistProfiles: [ArtistListeningProfile] {
        history.artistProfiles(favorites: library.favorites, limit: 8)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                pageHeading

                if rotationRecords.isEmpty {
                    onboardingSection
                    favoriteStarters
                    recommendationsSection
                    artistMixesSection
                } else {
                    recommendationsSection
                    rotationSection
                    recentlyPlayedSection
                    artistMixesSection
                }
                discoverySection
            }
            .frame(maxWidth: 1180, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 22)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
        .background(Color.innerTubeBackground)
        .task(id: recommendationProfileID) {
            await refreshHome()
        }
    }

    private var pageHeading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(greetingText.uppercased())
                .font(.caption.weight(.bold))
                .tracking(1.25)
                .foregroundStyle(Color.innerTubeAccent)
            Text(rotationRecords.isEmpty ? "Let’s find your sound" : "Made from what you play lately")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text(rotationRecords.isEmpty
                 ? "Start listening on this Mac and Home will learn what belongs in your rotation."
                 : "Your favorites, recent listens, and a fresh mix—ready on the big screen.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var onboardingSection: some View {
        HStack(spacing: 30) {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 70, height: 70)
                    .background(.white.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Listen, and Home learns")
                        .font(.title.bold())
                    Text("Search for a few songs and InnerTube Music will build a changing rotation and familiar recommendations without locking you into a lifetime ranking.")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(action: openDiscover) {
                    Label("Find Music", systemImage: "magnifyingglass")
                        .font(.headline)
                        .padding(.horizontal, 5)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(Color.innerTubeBackground)
                .controlSize(.large)
            }
            .frame(maxWidth: 570, alignment: .leading)

            Spacer(minLength: 0)

            ZStack {
                Circle()
                    .fill(.white.opacity(0.08))
                    .frame(width: 230, height: 230)
                Circle()
                    .stroke(.white.opacity(0.15), lineWidth: 2)
                    .frame(width: 164, height: 164)
                Image(systemName: "music.note.house.fill")
                    .font(.system(size: 62, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: 260)
            .accessibilityHidden(true)
        }
        .padding(30)
        .frame(maxWidth: .infinity, minHeight: 285, alignment: .leading)
        .background {
            LinearGradient(
                colors: [Color.innerTubeAccent, Color.blue.opacity(0.68), Color.innerTubeRaisedBackground],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay {
            RoundedRectangle(cornerRadius: 26)
                .stroke(.white.opacity(0.1), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var favoriteStarters: some View {
        if !library.favorites.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                MacSectionHeading(
                    title: "Start with a favorite",
                    subtitle: "Your saved songs shape familiar recommendations right away."
                )
                trackCarousel(
                    Array(library.favorites.prefix(10)),
                    eyebrow: "IN YOUR LIBRARY"
                )
            }
        }
    }

    private var rotationSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            MacSectionHeading(
                title: "Your Rotation",
                subtitle: "Recent choices meet songs you have not heard lately; played tracks make room for others."
            )

            MacPanel(padding: 24) {
                HStack(spacing: 30) {
                    MacArtworkMosaic(tracks: rotationTracks)
                        .frame(width: 210, height: 210)
                        .shadow(color: .black.opacity(0.26), radius: 18, y: 9)

                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("FRESH ROTATION")
                                .font(.caption2.weight(.heavy))
                                .tracking(1.25)
                                .foregroundStyle(Color.innerTubeAccent)
                            Text("The songs that fit right now")
                                .font(.title2.bold())
                            Text("Every play makes room for another recent pick or rediscovery.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 10) {
                            Button {
                                play(
                                    rotationTracks,
                                    preferenceContext: .rotation
                                )
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.innerTubeAccent)
                            .controlSize(.large)

                            Button {
                                play(
                                    rotationTracks,
                                    shuffled: true,
                                    preferenceContext: .rotation
                                )
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                    .frame(maxWidth: 500, alignment: .leading)

                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(rotationRecords.prefix(4).enumerated()), id: \.element.id) { index, record in
                            Button {
                                play(
                                    rotationTracks,
                                    startingWith: record.track,
                                    preferenceContext: .rotation
                                )
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(index + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 18, alignment: .trailing)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(record.track.title)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(record.track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(minWidth: 220, maxWidth: 300)
                }
            }
        }
    }

    @ViewBuilder
    private var recentlyPlayedSection: some View {
        if !recentRecords.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                MacSectionHeading(
                    title: "Recently Played",
                    subtitle: "Jump back into your latest listens."
                )
                trackCarousel(
                    recentRecords.map(\.track),
                    eyebrow: "RECENTLY PLAYED",
                    preferenceContext: .homeGenerated
                )
            }
        }
    }

    @ViewBuilder
    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom) {
                MacSectionHeading(
                    title: "More from Your Artists",
                    subtitle: rotationRecords.isEmpty
                        ? "Recommendations begin with the music in your library."
                        : "Songs you have not played here yet, only from artists already in your history or library."
                )

                if recommendations.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .help("Refreshing recommendations")
                } else if !rotationRecords.isEmpty || !library.favorites.isEmpty {
                    Button {
                        Task { await refreshHome(force: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }
            }

            if !recommendations.automixTracks.isEmpty {
                familiarRecommendationsFeature
            } else if recommendations.isRefreshing {
                MacPanel {
                    HStack(spacing: 12) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Finding more from your artists")
                                .font(.headline)
                            Text("Looking for familiar voices and different songs…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let message = recommendations.errorMessage,
                      !rotationRecords.isEmpty || !library.favorites.isEmpty {
                MacPanel {
                    HStack(spacing: 14) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.title2)
                            .foregroundStyle(Color.innerTubeAccent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Couldn’t refresh recommendations")
                                .font(.headline)
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Try Again") {
                            Task { await refreshHome(force: true) }
                        }
                    }
                }
            } else {
                MacPanel {
                    HStack(spacing: 15) {
                        Image(systemName: "sparkles")
                            .font(.title)
                            .foregroundStyle(Color.innerTubeAccent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Your mix starts with a song")
                                .font(.headline)
                            Text("Play music or save a favorite, then recommendations will appear here.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open Discover", action: openDiscover)
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var discoverySection: some View {
        if !recommendations.discoveryTracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                MacSectionHeading(
                    title: "Explore New Artists",
                    subtitle: "Optional picks outside your listening history, kept separate from your familiar mix."
                )
                trackCarousel(
                    recommendations.discoveryTracks,
                    eyebrow: "OPTIONAL DISCOVERY",
                    preferenceContext: .homeGenerated
                )
            }
        }
    }

    @ViewBuilder
    private var artistMixesSection: some View {
        if !artistProfiles.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                MacSectionHeading(
                    title: "Your Artist Mixes",
                    subtitle: "Recent artists, saved favorites, and rediscoveries—each with a changing radio queue."
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(artistProfiles) { profile in
                            MacArtistMixCard(
                                profile: profile,
                                catalogSongCount: artistMixStore.catalogSongCount(for: profile),
                                isLoading: artistMixStore.isLoading(profile) ||
                                    launchingArtistIDs.contains(profile.id),
                                didFail: artistMixStore.didFail(profile)
                            ) {
                                startArtistMix(profile)
                            }
                            .frame(width: 178)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var familiarRecommendationsFeature: some View {
        MacPanel(padding: 22) {
            HStack(spacing: 22) {
                MacArtworkMosaic(tracks: recommendations.automixTracks)
                    .frame(width: 142, height: 142)

                VStack(alignment: .leading, spacing: 7) {
                    Text("FAMILIAR PICKS")
                        .font(.caption2.weight(.heavy))
                        .tracking(1.1)
                        .foregroundStyle(Color.innerTubeAccent)
                    Text("Familiar voices, different songs")
                        .font(.title2.bold())
                    Text("\(recommendations.automixTracks.count) picks from artists already in your history or library.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button {
                    play(
                        recommendations.automixTracks,
                        preferenceContext: .homeGenerated
                    )
                } label: {
                    Label("Play Mix", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.innerTubeAccent)
                .controlSize(.large)
            }
        }
    }

    private func trackCarousel(
        _ tracks: [Track],
        eyebrow: String,
        preferenceContext: PlaybackPreferenceContext = .intentional
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 18) {
                ForEach(tracks) { track in
                    MacTrackCard(
                        track: track,
                        eyebrow: eyebrow,
                        context: tracks,
                        preferenceContext: preferenceContext
                    )
                        .frame(width: 178)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var greetingText: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }

    private var recommendationProfileID: String {
        let favoriteIDs = library.favorites.map(\.id).sorted().joined(separator: "|")
        return "\(history.tasteRevision):\(favoriteIDs)"
    }

    private func refreshHome(force: Bool = false) async {
        let profiles = artistProfiles
        async let recommendationRefresh: Void = recommendations.refresh(
            historyRecords: history.records,
            favorites: library.favorites,
            force: force
        )
        async let artistRefresh: Void = artistMixStore.prepare(
            profiles: profiles,
            force: force
        )
        _ = await (recommendationRefresh, artistRefresh)
    }

    private func startArtistMix(_ profile: ArtistListeningProfile) {
        guard launchingArtistIDs.insert(profile.id).inserted else { return }
        Task { @MainActor in
            defer { launchingArtistIDs.remove(profile.id) }
            let queue = await artistMixStore.queue(
                for: profile,
                historyRecords: history.records,
                familiarTracks: recommendations.automixTracks
            )
            guard let first = queue.first else { return }
            player.play(
                first,
                in: queue,
                preferenceContext: .homeGenerated
            )
        }
    }

    private func play(
        _ tracks: [Track],
        startingWith selectedTrack: Track? = nil,
        shuffled: Bool = false,
        preferenceContext: PlaybackPreferenceContext = .intentional
    ) {
        guard !tracks.isEmpty else { return }
        var queue = shuffled ? tracks.shuffled() : tracks
        if let selectedTrack,
           let selectedIndex = queue.firstIndex(where: { $0.id == selectedTrack.id }) {
            queue = Array(queue[selectedIndex...]) + Array(queue[..<selectedIndex])
        }
        guard let first = queue.first else { return }
        player.play(
            first,
            in: queue,
            preferenceContext: preferenceContext,
            intentionalTrackID: selectedTrack?.id
        )
    }
}

private struct MacArtistMixCard: View {
    let profile: ArtistListeningProfile
    let catalogSongCount: Int?
    let isLoading: Bool
    let didFail: Bool
    let playAction: () -> Void

    private var subtitle: String {
        if isLoading, catalogSongCount == nil {
            return "Preparing a fresh mix"
        }
        if let catalogSongCount, catalogSongCount > 0 {
            return "\(catalogSongCount) artist songs • radio continues"
        }
        if didFail || catalogSongCount == 0 {
            return "Starts from your music • radio continues"
        }
        let seedCount = profile.tracks.count
        return "\(seedCount) \(seedCount == 1 ? "song" : "songs") ready • radio continues"
    }

    var body: some View {
        Button(action: playAction) {
            VStack(alignment: .leading, spacing: 11) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(url: profile.artwork, cornerRadius: 16)
                        .frame(width: 178, height: 178)

                    Group {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Color.innerTubeBackground)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.innerTubeBackground)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                    .padding(10)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("\(profile.name) Mix")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.name) mix, \(subtitle)")
        .accessibilityHint(isLoading ? "The artist mix is loading" : "Plays this artist radio mix")
    }
}
