import SwiftUI

struct MacSearchView: View {
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var searchHistory: MacSearchHistoryStore
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var catalog = CatalogSearchStore()
    @State private var query = ""
    @State private var suggestedQueries: [String] = []
    @State private var suggestionRequestID = UUID()
    @State private var suggestionTask: Task<Void, Never>?

    private let featuredSuggestions = [
        "Chill mix",
        "Late night jazz",
        "Indie pop",
        "Focus music",
        "Acoustic covers",
        "New R&B"
    ]

    var body: some View {
        Group {
            if catalog.hasSubmittedQuery {
                searchResults
            } else {
                discoveryLanding
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.innerTubeBackground)
        .searchable(text: $query, prompt: "Songs, artists, albums, and playlists")
        .searchSuggestions {
            ForEach(matchingHistoryQueries, id: \.self) { term in
                searchSuggestionRow(term, systemImage: "clock")
            }
            ForEach(remainingSuggestedQueries, id: \.self) { suggestion in
                searchSuggestionRow(suggestion, systemImage: "magnifyingglass")
            }
        }
        .onSubmit(of: .search, search)
        .onChange(of: query) { _, newValue in
            handleQueryChange(newValue)
        }
        .onDisappear {
            // Opening a detail view must not discard the submitted results or
            // cancel the category requests that are still filling them in.
            cancelSuggestions()
        }
    }

    private var discoveryLanding: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                discoverHero

                VStack(alignment: .leading, spacing: 14) {
                    MacSectionHeading(
                        title: "Try Something",
                        subtitle: "Start with a mood, genre, or activity."
                    )

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 220), spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(Array(featuredSuggestions.enumerated()), id: \.element) { index, suggestion in
                            Button {
                                query = suggestion
                                search()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: suggestionIcon(at: index))
                                        .font(.title3)
                                        .foregroundStyle(Color.innerTubeAccent)
                                        .frame(width: 28)
                                    Text(suggestion)
                                        .font(.body.weight(.semibold))
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .frame(height: 58)
                                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14)
                                        .stroke(.white.opacity(0.07), lineWidth: 1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: 1040, alignment: .leading)
            .padding(30)
            .frame(maxWidth: .infinity)
        }
    }

    private var discoverHero: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 12) {
                Text("SEARCH YOUTUBE MUSIC")
                    .font(.caption.weight(.heavy))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.7))
                Text("Every song.\nOne simple player.")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Find songs, artists, albums, and playlists without leaving the app.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.78))
            }

            Spacer()

            ZStack {
                Circle()
                    .fill(.white.opacity(0.1))
                    .frame(width: 176, height: 176)
                Image(systemName: "music.note.list")
                    .font(.system(size: 58, weight: .medium))
            }
            .frame(width: 210)
            .accessibilityHidden(true)
        }
        .padding(30)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .leading)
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

    private var searchResults: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                categoryFilters
                Divider().opacity(0.45)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        Text("Results for “\(catalog.submittedQuery)”")
                            .font(.title2.weight(.bold))
                            .textSelection(.enabled)
                            .id("search-results-top")

                        correctionNotice

                        if catalog.selectedCategory == .all {
                            overviewResults
                        } else {
                            categoryResults(catalog.selectedCategory, isOverview: false)
                        }
                    }
                    .frame(maxWidth: 1040, alignment: .leading)
                    .padding(30)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: catalog.selectedCategory) { _, _ in
                    scroll.scrollTo("search-results-top", anchor: .top)
                }
                .onChange(of: catalog.submittedQuery) { _, _ in
                    scroll.scrollTo("search-results-top", anchor: .top)
                }
            }
        }
    }

    private var categoryFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CatalogSearchCategory.allCases, id: \.self) { category in
                    Button {
                        catalog.selectedCategory = category
                    } label: {
                        Text(category.title)
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .foregroundStyle(
                                catalog.selectedCategory == category
                                    ? Color.innerTubeBackground : Color.primary
                            )
                            .background(
                                catalog.selectedCategory == category
                                    ? Color.innerTubeAccent : Color.white.opacity(0.075),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(category.title) search results")
                    .accessibilityAddTraits(catalog.selectedCategory == category ? .isSelected : [])
                }
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 13)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search result types")
    }

    @ViewBuilder private var correctionNotice: some View {
        if let correction = catalog.correction {
            HStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                switch correction.kind {
                case .suggested:
                    Text("Did you mean")
                        .foregroundStyle(.secondary)
                    Button(correction.query) {
                        selectSuggestion(correction.query)
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel("Search for \(correction.query)")
                case .automatic:
                    Text("Showing results for “\(correction.query)”")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }

    @ViewBuilder private var overviewResults: some View {
        if catalog.allFailed {
            ContentUnavailableView {
                Label("Search Unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text("The search results could not be loaded. Please try again.")
            } actions: {
                Button("Try Again") {
                    catalog.submit(catalog.submittedQuery, using: youtube)
                }
                .buttonStyle(.borderedProminent)
                .tint(.innerTubeAccent)
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else if catalog.isCompletelyEmpty {
            ContentUnavailableView(
                "No Results",
                systemImage: "magnifyingglass",
                description: Text("Try another song, artist, album, playlist, or spelling.")
            )
            .frame(maxWidth: .infinity, minHeight: 260)
        } else {
            if let match = catalog.bestMatch {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Best Match")
                        .font(.title2.weight(.bold))
                    bestMatchCard(match)
                }
            } else if catalog.state(for: .all).status == .loading {
                ProgressView("Finding the best match…").tint(.innerTubeAccent)
            }
            if catalog.state(for: .all).status == .failed {
                categoryStatus(.all, hasResults: false)
            }

            ForEach(CatalogSearchCategory.contentCategories) { category in
                categoryResults(category, isOverview: true)
            }
        }
    }

    @ViewBuilder
    private func bestMatchCard(_ match: CatalogSearchMatch) -> some View {
        switch match {
        case .song(let track):
            Button {
                player.play(track, in: catalog.results(for: .songs).tracks)
            } label: {
                bestMatchLabel(match)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Plays song")
            .contextMenu {
                Button("Play Now", systemImage: "play.fill") {
                    player.play(track, in: catalog.results(for: .songs).tracks)
                }
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    player.addToQueue(track)
                }
                Button(
                    library.contains(track) ? "Remove from Library" : "Add to Library",
                    systemImage: library.contains(track) ? "heart.slash" : "heart"
                ) {
                    library.toggle(track)
                }
            }
        case .artist(let artist):
            NavigationLink {
                MacArtistView(artist: artist)
            } label: {
                bestMatchLabel(match)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens artist details")
        case .album(let album):
            NavigationLink {
                MacAlbumView(release: album)
            } label: {
                bestMatchLabel(match)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens album details")
        case .playlist(let playlist):
            NavigationLink {
                MacPlaylistView(playlist: playlist)
            } label: {
                bestMatchLabel(match)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens playlist details")
        }
    }

    private func bestMatchLabel(_ match: CatalogSearchMatch) -> some View {
        HStack(spacing: 20) {
            ArtworkView(
                url: match.largeArtwork,
                cornerRadius: match.category == .artists ? 48 : 13
            )
            .frame(width: 96, height: 96)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 7) {
                Text(match.typeTitle.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(1)
                    .foregroundStyle(Color.innerTubeAccent)
                Text(match.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !match.subtitle.isEmpty {
                    Text(match.subtitle)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            Image(systemName: match.category == .songs ? "play.fill" : "chevron.right")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.innerTubeAccent)
                .accessibilityHidden(true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.innerTubeAccent.opacity(0.2), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func categoryResults(_ category: CatalogSearchCategory, isOverview: Bool) -> some View {
        let state = catalog.state(for: category)
        let page = catalog.results(for: category, overview: isOverview)
        let hasResults = resultCount(category, in: page) > 0

        if !isOverview || hasResults || state.status != .loaded {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(category.title)
                        .font(.title2.weight(.bold))
                    Spacer()
                    if isOverview, hasResults {
                        Button("See All") {
                            catalog.selectedCategory = category
                        }
                        .buttonStyle(.link)
                        .accessibilityLabel("See all \(category.title.lowercased())")
                    }
                }

                categoryStatus(category, hasResults: hasResults)

                if hasResults {
                    categoryItems(category, page: page, isOverview: isOverview)
                } else if state.status == .loaded, !isOverview {
                    ContentUnavailableView(
                        "No \(category.title)",
                        systemImage: category.systemImage,
                        description: Text("Try a different search or choose another result type.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 220)
                }

                if !isOverview, state.status != .loading {
                    paginationControls(category)
                }
            }
        }
    }

    @ViewBuilder
    private func categoryStatus(_ category: CatalogSearchCategory, hasResults: Bool) -> some View {
        let state = catalog.state(for: category)
        let categoryName = category == .all ? "top results" : category.title.lowercased()
        switch state.status {
        case .idle, .loading:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Searching \(category.title.lowercased())…")
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 10)
        case .failed:
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Couldn’t load \(categoryName)")
                        .font(.body.weight(.semibold))
                    Text(state.errorMessage ?? "Please try again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if hasResults {
                        Text("Showing available previews.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button("Retry") { catalog.retry(category) }
                    .accessibilityLabel("Retry \(category.title.lowercased()) search")
            }
            .padding(14)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        case .loaded:
            EmptyView()
        }
    }

    @ViewBuilder
    private func categoryItems(
        _ category: CatalogSearchCategory,
        page: CatalogSearchPage,
        isOverview: Bool
    ) -> some View {
        switch category {
        case .artists:
            LazyVStack(spacing: 4) {
                ForEach(Array(page.artists.prefix(isOverview ? 2 : page.artists.count))) { artist in
                    NavigationLink {
                        MacArtistView(artist: artist)
                    } label: {
                        MacArtistSearchRow(artist: artist)
                    }
                    .buttonStyle(.plain)
                }
            }
        case .songs:
            LazyVStack(spacing: 2) {
                ForEach(Array(page.tracks.prefix(isOverview ? 3 : page.tracks.count))) { track in
                    MacTrackRow(track: track, context: page.tracks)
                        .focusable()
                        .onKeyPress(.return) {
                            player.play(track, in: page.tracks)
                            return .handled
                        }
                        .help("Double-click or press Return to play")
                }
            }
        case .albums:
            LazyVGrid(columns: coverColumns, alignment: .leading, spacing: 22) {
                ForEach(Array(page.albums.prefix(isOverview ? 6 : page.albums.count))) { album in
                    NavigationLink {
                        MacAlbumView(release: album)
                    } label: {
                        MacSearchCoverCard(
                            title: album.title,
                            subtitle: album.artist ?? album.subtitle,
                            detail: album.year.map { "Album · \($0)" } ?? "Album",
                            artwork: album.largeArtwork
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens album details")
                }
            }
        case .playlists:
            LazyVGrid(columns: coverColumns, alignment: .leading, spacing: 22) {
                ForEach(Array(page.playlists.prefix(isOverview ? 6 : page.playlists.count))) { playlist in
                    NavigationLink {
                        MacPlaylistView(playlist: playlist)
                    } label: {
                        MacSearchCoverCard(
                            title: playlist.title,
                            subtitle: playlist.subtitle,
                            detail: "Playlist",
                            artwork: playlist.largeArtwork
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens playlist details")
                }
            }
        case .all:
            EmptyView()
        }
    }

    private var coverColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 152, maximum: 220), spacing: 18, alignment: .top)]
    }

    @ViewBuilder
    private func paginationControls(_ category: CatalogSearchCategory) -> some View {
        let state = catalog.state(for: category)
        if state.isLoadingMore {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Loading more \(category.title.lowercased())…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        } else if state.cursorExpired {
            paginationMessage("More results have expired. Refresh this category to continue.") {
                Button("Refresh \(category.title)") { catalog.retry(category) }
            }
        } else if let message = state.paginationError {
            paginationMessage(message) {
                Button("Try Again") { catalog.loadMore(category) }
                    .accessibilityLabel("Try loading more \(category.title.lowercased()) again")
            }
        } else if state.page?.hasMore == true {
            Button("Load More") { catalog.loadMore(category) }
                .buttonStyle(.bordered)
                .accessibilityLabel("Load more \(category.title.lowercased())")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }

    private func paginationMessage<Actions: View>(
        _ message: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            actions()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private func resultCount(_ category: CatalogSearchCategory, in page: CatalogSearchPage) -> Int {
        switch category {
        case .all: page.tracks.count + page.artists.count + page.albums.count + page.playlists.count
        case .songs: page.tracks.count
        case .artists: page.artists.count
        case .albums: page.albums.count
        case .playlists: page.playlists.count
        }
    }

    private func suggestionIcon(at index: Int) -> String {
        let icons = ["moon.stars.fill", "sparkles", "guitars.fill", "brain.head.profile", "music.note", "waveform"]
        return icons[index % icons.count]
    }

    private func search() {
        performSearch(query)
    }

    private func performSearch(_ rawQuery: String) {
        let term = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            clearSearch()
            return
        }

        cancelSuggestions()
        searchHistory.record(term)
        catalog.submit(term, using: youtube)
    }

    private func handleQueryChange(_ newValue: String) {
        invalidateResultsIfNeeded(for: newValue)
        requestSuggestions(for: newValue)
    }

    private func selectSuggestion(_ suggestion: String) {
        let term = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }

        query = term
        performSearch(term)
    }

    private var matchingHistoryQueries: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.isEmpty || term != catalog.submittedQuery else { return [] }
        return searchHistory.matchingEntries(for: term)
    }

    private var remainingSuggestedQueries: [String] {
        let historyMatches = matchingHistoryQueries
        return suggestedQueries.filter { suggestion in
            !historyMatches.contains { historyTerm in
                historyTerm.compare(
                    suggestion,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: Locale.current
                ) == .orderedSame
            }
        }
    }

    private func searchSuggestionRow(_ term: String, systemImage: String) -> some View {
        Button {
            selectSuggestion(term)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(term)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search for \(term)")
        .accessibilityHint("Runs this search")
    }

    private func requestSuggestions(for value: String) {
        cancelSuggestions()
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2, term != catalog.submittedQuery else { return }

        let currentRequestID = UUID()
        suggestionRequestID = currentRequestID
        suggestionTask = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
                let matches = try await youtube.searchSuggestions(term)
                try Task.checkCancellation()
                guard suggestionRequestID == currentRequestID,
                      query.trimmingCharacters(in: .whitespacesAndNewlines) == term,
                      catalog.submittedQuery != term else { return }
                suggestedQueries = matches
            } catch is CancellationError {
            } catch {
                // Suggestions should disappear quietly when the lightweight
                // endpoint is unavailable; submitted searches still report errors.
            }

            guard suggestionRequestID == currentRequestID else { return }
            suggestionTask = nil
        }
    }

    private func cancelSuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestionRequestID = UUID()
        suggestedQueries = []
    }

    private func invalidateResultsIfNeeded(for newValue: String) {
        let term = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term != catalog.submittedQuery else { return }
        catalog.clear()
    }

    private func clearSearch() {
        cancelSuggestions()
        catalog.clear()
    }
}

private struct MacArtistSearchRow: View {
    let artist: ArtistSummary

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: artist.largeArtwork, cornerRadius: 31)
                .frame(width: 62, height: 62)
                .clipShape(Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(artist.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(artist.subtitle.isEmpty ? "Artist" : artist.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens artist details")
    }
}

private struct MacSearchCoverCard: View {
    let title: String
    let subtitle: String
    let detail: String
    let artwork: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(url: artwork, cornerRadius: 13)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
