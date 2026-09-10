import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var history: ListeningHistoryStore
    @EnvironmentObject private var recommendations: HomeRecommendationsStore
    @EnvironmentObject private var artistMixStore: ArtistMixStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var launchingArtistIDs = Set<String>()

    let openDiscover: () -> Void

    private var rotationRecords: [ListeningRecord] { history.rotationRecords(limit: 20) }
    private var rotationTracks: [Track] { rotationRecords.map(\.track) }
    private var recentRecords: [ListeningRecord] { history.recentRecords(limit: 12) }
    private var artistProfiles: [ArtistListeningProfile] {
        history.artistProfiles(favorites: library.favorites, limit: 8)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.innerTubeBackground.ignoresSafeArea()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        greeting

                        if rotationRecords.isEmpty {
                            learningHero
                            favoriteStarters
                            familiarRecommendations
                            artistMixes
                        } else {
                            familiarRecommendations
                            rotationHero
                            recentlyPlayed
                            artistMixes
                            discovery
                        }
                    }
                    .frame(maxWidth: 920)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 34)
                    .frame(maxWidth: .infinity)
                }
                .refreshable {
                    await refreshHome(force: true)
                }
            }
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task(id: recommendationProfileID) {
            await refreshHome()
        }
    }

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(greetingText.uppercased())
                .font(.caption.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(Color.innerTubeAccent)
            Text(rotationRecords.isEmpty ? "Let’s find your sound" : "Made from what you play lately")
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private var learningHero: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.1))
                    .frame(width: 74, height: 74)
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 30, weight: .semibold))
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text("Listen, and Home learns")
                    .font(.title.bold())
                Text("Play a few songs and Home will build a changing rotation, artist mixes, and familiar recommendations without locking you into a lifetime ranking.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                AppHaptics.mediumImpact()
                openDiscover()
            } label: {
                Label("Find music", systemImage: "magnifyingglass")
                    .font(.headline)
                    .frame(minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(Color.innerTubeBackground)
            .accessibilityHint("Opens Discover search")
        }
        .padding(dynamicTypeSize.isAccessibilitySize ? 22 : 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(
                    colors: [.innerTubeAccent, .blue.opacity(0.72)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .fill(.white.opacity(0.09))
                    .frame(width: 240, height: 240)
                    .offset(x: 130, y: -90)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 30))
    }

    @ViewBuilder
    private var favoriteStarters: some View {
        if !library.favorites.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "Start with a favorite",
                    subtitle: "Your saved songs shape familiar recommendations right away."
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 15) {
                        ForEach(Array(library.favorites.prefix(10))) { track in
                            HomeTrackCard(track: track, eyebrow: "IN YOUR LIBRARY") {
                                playMix(library.favorites, startingWith: track)
                            }
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }
        }
    }

    private var rotationHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            if dynamicTypeSize.isAccessibilitySize {
                HomeSectionHeader(
                    title: "Your rotation",
                    subtitle: "Recent choices meet songs you have not heard lately; played tracks make room for others."
                )
                rotationNavigationLink
            } else {
                HStack(alignment: .bottom) {
                    HomeSectionHeader(
                        title: "Your rotation",
                        subtitle: "Recent choices meet songs you have not heard lately; played tracks make room for others."
                    )
                    Spacer(minLength: 12)
                    rotationNavigationLink
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) {
                    rotationHeroCopy
                    Spacer(minLength: 10)
                    MixArtworkGrid(tracks: rotationTracks, dimension: 190)
                }

                VStack(alignment: .leading, spacing: 22) {
                    MixArtworkGrid(
                        tracks: rotationTracks,
                        dimension: dynamicTypeSize.isAccessibilitySize ? 220 : 180
                    )
                    rotationHeroCopy
                }
            }
            .padding(dynamicTypeSize.isAccessibilitySize ? 20 : 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LinearGradient(
                    colors: [Color.innerTubeAccent.opacity(0.88), Color.blue.opacity(0.52), .black.opacity(0.5)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 30))
            .overlay {
                RoundedRectangle(cornerRadius: 30)
                    .stroke(.white.opacity(0.09), lineWidth: 1)
            }
        }
    }

    private var rotationNavigationLink: some View {
        NavigationLink {
            RotationView(records: rotationRecords)
        } label: {
            Text("See all")
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Color.innerTubeAccent)
        .accessibilityLabel("See your complete rotation")
    }

    private var rotationHeroCopy: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text("FRESH ROTATION")
                    .font(.caption2.weight(.heavy))
                    .tracking(1.4)
                    .foregroundStyle(.white.opacity(0.68))
                Text("The songs that fit right now")
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text("Every play makes room for another recent pick or rediscovery.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.74))
                    .fixedSize(horizontal: false, vertical: true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { rotationButtons }
                VStack(alignment: .leading, spacing: 10) { rotationButtons }
            }
        }
        .frame(maxWidth: 470, alignment: .leading)
    }

    @ViewBuilder
    private var rotationButtons: some View {
        Button {
            playMix(rotationTracks, preferenceContext: .rotation)
        } label: {
            Label("Play rotation", systemImage: "play.fill")
                .font(.subheadline.weight(.bold))
                .frame(minHeight: 24)
        }
        .buttonStyle(.borderedProminent)
        .tint(.white)
        .foregroundStyle(Color.innerTubeBackground)

        Button {
            playMix(
                rotationTracks,
                shuffled: true,
                preferenceContext: .rotation
            )
        } label: {
            Label("Shuffle", systemImage: "shuffle")
                .font(.subheadline.weight(.bold))
                .frame(minHeight: 24)
        }
        .buttonStyle(.bordered)
        .tint(.white)
    }

    @ViewBuilder
    private var familiarRecommendations: some View {
        if !recommendations.automixTracks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "More from your artists",
                    subtitle: rotationRecords.isEmpty
                        ? "A head start based on your library."
                        : "Songs you have not played here yet, only from artists already in your history or library."
                )
                PersonalizedMixCard(
                    tracks: recommendations.automixTracks,
                    title: "Familiar voices, different songs",
                    subtitle: "\(recommendations.automixTracks.count) picks grounded in your favorites and recent intentional listening"
                ) {
                    playMix(
                        recommendations.automixTracks,
                        preferenceContext: .homeGenerated
                    )
                }
            }
        } else if recommendations.isRefreshing {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "More from your artists",
                    subtitle: "Looking for songs by artists already in your rotation."
                )
                HStack(spacing: 13) {
                    ProgressView().tint(.innerTubeAccent)
                    Text("Building your mix…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 22))
            }
        } else if let errorMessage = recommendations.errorMessage,
                  !history.records.isEmpty || !library.favorites.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "More from your artists",
                    subtitle: "Your rotation is ready even when new recommendations are not."
                )
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Couldn’t refresh recommendations")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button("Retry") {
                        Task { await refreshRecommendations(force: true) }
                    }
                    .buttonStyle(.bordered)
                    .tint(.innerTubeAccent)
                    .frame(minWidth: 44, minHeight: 44)
                }
                .padding(18)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 22))
            }
        }
    }

    @ViewBuilder
    private var recentlyPlayed: some View {
        if !recentRecords.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "Recently played",
                    subtitle: "Jump back into your latest listens."
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 15) {
                        ForEach(recentRecords) { record in
                            HomeTrackCard(
                                track: record.track,
                                eyebrow: listenCountLabel(record.listenCount),
                                showsPlayButton: true
                            ) {
                                playMix(
                                    recentRecords.map(\.track),
                                    startingWith: record.track,
                                    preferenceContext: .homeGenerated
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }
        }
    }

    @ViewBuilder
    private var artistMixes: some View {
        if !artistProfiles.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "Your artist mixes",
                    subtitle: "Recent artists, saved favorites, and rediscoveries—each with a changing radio queue."
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 15) {
                        ForEach(artistProfiles) { profile in
                            ArtistMixCard(
                                profile: profile,
                                catalogSongCount: artistMixStore.catalogSongCount(for: profile),
                                isLoading: artistMixStore.isLoading(profile) ||
                                    launchingArtistIDs.contains(profile.id),
                                didFail: artistMixStore.didFail(profile)
                            ) {
                                startArtistMix(profile)
                            }
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }
        }
    }

    @ViewBuilder
    private var discovery: some View {
        if !recommendations.discoveryTracks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HomeSectionHeader(
                    title: "Explore new artists",
                    subtitle: "Optional picks outside your listening history, kept separate from your familiar mix."
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 15) {
                        ForEach(recommendations.discoveryTracks) { track in
                            HomeTrackCard(
                                track: track,
                                eyebrow: "NEW TO YOU",
                                showsPlayButton: true
                            ) {
                                AppHaptics.mediumImpact()
                                player.play(
                                    track,
                                    preferenceContext: .homeGenerated,
                                    intentionalTrackID: track.id
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }
        }
    }

    private var greetingText: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private var recommendationProfileID: String {
        // Every favorite is an exclusion and known-artist signal, even when it
        // is not one of the first recommendation seeds.
        let favoriteIDs = library.favorites.map(\.id).sorted().joined(separator: "|")
        return "\(history.tasteRevision):\(favoriteIDs)"
    }

    private func refreshRecommendations(force: Bool = false) async {
        await recommendations.refresh(
            historyRecords: history.records,
            favorites: library.favorites,
            force: force
        )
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
        AppHaptics.selection()
        Task { @MainActor in
            defer { launchingArtistIDs.remove(profile.id) }
            let queue = await artistMixStore.queue(
                for: profile,
                historyRecords: history.records,
                familiarTracks: recommendations.automixTracks
            )
            guard let first = queue.first else {
                AppHaptics.warning()
                return
            }
            AppHaptics.mediumImpact()
            player.play(
                first,
                in: queue,
                preferenceContext: .homeGenerated
            )
        }
    }

    private func playMix(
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
        AppHaptics.mediumImpact()
        player.play(
            first,
            in: queue,
            preferenceContext: preferenceContext,
            intentionalTrackID: selectedTrack?.id
        )
    }

    private func listenCountLabel(_ count: Int) -> String {
        count == 1 ? "PLAYED ONCE" : "PLAYED \(count) TIMES"
    }
}

private struct HomeSectionHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.bold())
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MixArtworkGrid: View {
    let tracks: [Track]
    let dimension: CGFloat

    private var cellDimension: CGFloat {
        (dimension - 4) / 2
    }

    private var displayedTracks: [Track] {
        guard !tracks.isEmpty else { return [] }
        return (0..<4).map { tracks[$0 % tracks.count] }
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)],
            spacing: 4
        ) {
            ForEach(Array(displayedTracks.enumerated()), id: \.offset) { _, track in
                ArtworkView(url: track.largeArtwork, cornerRadius: 8)
                    .frame(width: cellDimension, height: cellDimension)
                    .clipped()
            }
        }
        .frame(width: dimension, height: dimension)
        .clipped()
        .padding(5)
        .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityHidden(true)
    }
}

private struct PersonalizedMixCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let tracks: [Track]
    let title: String
    let subtitle: String
    let playAction: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                MixArtworkGrid(tracks: tracks, dimension: 132)
                copy
                Spacer(minLength: 4)
                playButton
            }

            VStack(alignment: .leading, spacing: 17) {
                MixArtworkGrid(
                    tracks: tracks,
                    dimension: dynamicTypeSize.isAccessibilitySize ? 210 : 150
                )
                copy
                playButton
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(
                colors: [.white.opacity(0.09), Color.innerTubeAccent.opacity(0.14)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay {
            RoundedRectangle(cornerRadius: 26)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FAMILIAR PICKS")
                .font(.caption2.weight(.heavy))
                .tracking(1.2)
                .foregroundStyle(Color.innerTubeAccent)
            Text(title)
                .font(.title3.bold())
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var playButton: some View {
        Button(action: playAction) {
            Label("Play", systemImage: "play.fill")
                .font(.subheadline.weight(.bold))
                .frame(minWidth: 54, minHeight: 26)
        }
        .buttonStyle(.borderedProminent)
        .tint(.innerTubeAccent)
        .accessibilityLabel("Play recommendations from artists you know")
    }
}

private struct HomeTrackCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let track: Track
    let eyebrow: String
    var showsPlayButton = false
    let playAction: () -> Void

    private var width: CGFloat { dynamicTypeSize.isAccessibilitySize ? 220 : 164 }

    var body: some View {
        Button(action: playAction) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    ArtworkView(url: track.largeArtwork, cornerRadius: 18)
                        .frame(width: width, height: width)

                    if showsPlayButton {
                        Image(systemName: "play.fill")
                            .font(.headline)
                            .foregroundStyle(Color.innerTubeBackground)
                            .frame(width: 46, height: 46)
                            .background(.white, in: Circle())
                            .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                            .padding(10)
                            .accessibilityHidden(true)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(eyebrow)
                        .font(.caption2.weight(.heavy))
                        .tracking(0.7)
                        .foregroundStyle(Color.innerTubeAccent)
                        .lineLimit(1)
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track.title) by \(track.artist), \(eyebrow.lowercased())")
        .accessibilityHint("Plays this song and continues the mix")
    }
}

private struct ArtistMixCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let profile: ArtistListeningProfile
    let catalogSongCount: Int?
    let isLoading: Bool
    let didFail: Bool
    let playAction: () -> Void

    private var width: CGFloat { dynamicTypeSize.isAccessibilitySize ? 226 : 178 }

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
            VStack(alignment: .leading, spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(url: profile.artwork, cornerRadius: 22)
                        .frame(width: width, height: width)
                    Group {
                        if isLoading {
                            ProgressView()
                                .tint(Color.innerTubeBackground)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.headline)
                                .foregroundStyle(Color.innerTubeBackground)
                        }
                    }
                        .frame(width: 46, height: 46)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                        .padding(10)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("\(profile.name) Mix")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.name) mix, \(subtitle)")
        .accessibilityHint(isLoading ? "The artist mix is loading" : "Plays this artist radio mix")
    }
}

private struct RotationView: View {
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore

    let records: [ListeningRecord]

    var body: some View {
        List {
            Section {
                ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 25, alignment: .trailing)
                            .padding(.top, 27)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 0) {
                            TrackRow(track: record.track, isFavorite: library.contains(record.track)) {
                                player.play(
                                    record.track,
                                    in: records.map(\.track),
                                    preferenceContext: .rotation,
                                    intentionalTrackID: record.track.id
                                )
                            } favoriteAction: {
                                library.toggle(record.track)
                            } queueAction: {
                                player.addToQueue(record.track)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Number \(index + 1), \(record.track.title)")
                }
            } header: {
                Text("Plays make room for what’s next")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.innerTubeBackground)
        .navigationTitle("Your Rotation")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    play(shuffled: true)
                } label: {
                    Image(systemName: "shuffle")
                }
                .accessibilityLabel("Shuffle your rotation")

                Button {
                    play()
                } label: {
                    Image(systemName: "play.fill")
                }
                .accessibilityLabel("Play your rotation")
            }
        }
    }

    private func play(shuffled: Bool = false) {
        let tracks = shuffled ? records.map(\.track).shuffled() : records.map(\.track)
        guard let first = tracks.first else { return }
        AppHaptics.mediumImpact()
        player.play(first, in: tracks, preferenceContext: .rotation)
    }
}
