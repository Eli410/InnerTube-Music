import SwiftUI

struct MacSearchView: View {
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var searchHistory: MacSearchHistoryStore
    @State private var query = ""
    @State private var results = MusicSearchResults.empty
    @State private var submittedQuery = ""
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var requestID = UUID()
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedCategory: SearchResultCategory = .songs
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
            if isSearching {
                searchingState
            } else if let errorMessage {
                errorState(errorMessage)
            } else if results.isEmpty, !submittedQuery.isEmpty {
                ContentUnavailableView(
                    "No Results",
                    systemImage: "magnifyingglass",
                    description: Text("Try another song, artist, playlist, or spelling.")
                )
            } else if results.isEmpty {
                discoveryLanding
            } else {
                searchResults
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.innerTubeBackground)
        .searchable(text: $query, prompt: "Songs, artists, and playlists")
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
            searchTask?.cancel()
            searchTask = nil
            cancelSuggestions()
            if isSearching {
                requestID = UUID()
                isSearching = false
            }
        }
    }

    private var searchingState: some View {
        VStack(spacing: 13) {
            ProgressView()
                .controlSize(.large)
                .tint(.innerTubeAccent)
            Text("Searching YouTube Music…")
                .foregroundStyle(.secondary)
        }
    }

    private func errorState(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Search Unavailable", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again", action: search)
                .buttonStyle(.borderedProminent)
                .tint(.innerTubeAccent)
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
                Text("Find artists and tracks, then play them without leaving the app.")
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
        VStack(spacing: 0) {
            Picker("Search result type", selection: $selectedCategory) {
                ForEach(SearchResultCategory.allCases) { category in
                    Text(category.rawValue).tag(category)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)

            if selectedCategory.isEmpty(in: results) {
                Divider().opacity(0.45)
                ContentUnavailableView(
                    emptyCategoryTitle,
                    systemImage: emptyCategoryIcon,
                    description: Text("Try a different search or choose another result type.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if selectedCategory.includesArtists, !results.artists.isEmpty {
                        Section("Artists") {
                            ForEach(results.artists) { artist in
                                NavigationLink {
                                    MacArtistView(artist: artist)
                                } label: {
                                    MacArtistSearchRow(artist: artist)
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                    }

                    if selectedCategory.includesPlaylists, !results.playlists.isEmpty {
                        Section("Playlists") {
                            ForEach(results.playlists) { playlist in
                                NavigationLink {
                                    MacPlaylistView(playlist: playlist)
                                } label: {
                                    MacPlaylistSearchRow(playlist: playlist)
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                    }

                    if selectedCategory.includesSongs, !results.tracks.isEmpty {
                        Section("Songs") {
                            ForEach(results.tracks) { track in
                                MacTrackRow(track: track)
                                    .listRowBackground(Color.clear)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contentMargins(.horizontal, 22, for: .scrollContent)
                .contentMargins(.bottom, 28, for: .scrollContent)
            }
        }
    }

    private var emptyCategoryTitle: String {
        switch selectedCategory {
        case .songs: "No Songs"
        case .artists: "No Artists"
        case .playlists: "No Playlists"
        }
    }

    private var emptyCategoryIcon: String {
        switch selectedCategory {
        case .songs: "music.note"
        case .artists: "person.2"
        case .playlists: "music.note.list"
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
        searchTask?.cancel()
        let currentRequestID = UUID()
        requestID = currentRequestID
        submittedQuery = term
        searchHistory.record(term)
        isSearching = true
        errorMessage = nil
        results = .empty

        searchTask = Task {
            do {
                let matches = try await youtube.search(term)
                try Task.checkCancellation()
                guard requestID == currentRequestID,
                      query.trimmingCharacters(in: .whitespacesAndNewlines) == term else {
                    return
                }
                results = matches
            } catch is CancellationError {
                guard requestID == currentRequestID else { return }
                isSearching = false
                searchTask = nil
                return
            } catch {
                guard requestID == currentRequestID else { return }
                AppErrorReporter.record(
                    error,
                    source: "MacSearchView.search",
                    message: "Music search failed",
                    details: "Query length: \(term.count)"
                )
                errorMessage = error.localizedDescription
                results = .empty
            }

            guard requestID == currentRequestID else { return }
            isSearching = false
            searchTask = nil
        }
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
        guard term.isEmpty || term != submittedQuery else { return [] }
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
        guard term.count >= 2, term != submittedQuery else { return }

        let currentRequestID = UUID()
        suggestionRequestID = currentRequestID
        suggestionTask = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
                let matches = try await youtube.searchSuggestions(term)
                try Task.checkCancellation()
                guard suggestionRequestID == currentRequestID,
                      query.trimmingCharacters(in: .whitespacesAndNewlines) == term,
                      submittedQuery != term else { return }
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
        guard term != submittedQuery else { return }
        searchTask?.cancel()
        searchTask = nil
        requestID = UUID()
        submittedQuery = ""
        results = .empty
        errorMessage = nil
        isSearching = false
    }

    private func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        cancelSuggestions()
        requestID = UUID()
        submittedQuery = ""
        results = .empty
        errorMessage = nil
        isSearching = false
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

private struct MacPlaylistSearchRow: View {
    let playlist: PlaylistSummary

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(
                url: playlist.largeArtwork,
                cornerRadius: 10
            )
                .frame(width: 62, height: 62, alignment: .center)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                Text(playlist.subtitle.isEmpty ? "Playlist" : playlist.subtitle)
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
        .accessibilityHint("Opens playlist details")
    }
}
