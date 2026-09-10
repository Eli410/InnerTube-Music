import Foundation
import SwiftUI
import UIKit

@MainActor
final class SearchHistoryStore: ObservableObject {
    @Published private(set) var entries: [String] = []

    private let defaults: UserDefaults
    private let storageKey: String
    private let maximumCount: Int

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.eli.innertubemusic.searchHistory.v1",
        maximumCount: Int = 20
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.maximumCount = max(1, maximumCount)
        load()
    }

    func record(_ query: String) {
        let term = Self.trimmed(query)
        guard !term.isEmpty else { return }

        entries.removeAll { Self.matches($0, term) }
        entries.insert(term, at: 0)
        if entries.count > maximumCount {
            entries.removeLast(entries.count - maximumCount)
        }
        persist()
    }

    func remove(at offsets: IndexSet) {
        var removedEntry = false
        for index in offsets.sorted(by: >) where entries.indices.contains(index) {
            entries.remove(at: index)
            removedEntry = true
        }
        if removedEntry {
            persist()
        }
    }

    func clear() {
        guard !entries.isEmpty else { return }
        entries = []
        persist()
    }

    func matchingEntries(for query: String) -> [String] {
        let term = Self.trimmed(query)
        guard !term.isEmpty else { return entries }

        return entries.filter { entry in
            entry.range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale.current
            ) != nil
        }
    }

    private func load() {
        let savedEntries = defaults.stringArray(forKey: storageKey) ?? []
        var restoredEntries: [String] = []

        for savedEntry in savedEntries {
            let term = Self.trimmed(savedEntry)
            guard !term.isEmpty,
                  !restoredEntries.contains(where: { Self.matches($0, term) }) else { continue }
            restoredEntries.append(term)
            if restoredEntries.count == maximumCount { break }
        }

        entries = restoredEntries
    }

    private func persist() {
        defaults.set(entries, forKey: storageKey)
    }

    private static func trimmed(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ left: String, _ right: String) -> Bool {
        left.compare(
            right,
            options: [.caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        ) == .orderedSame
    }
}

struct SearchView: View {
    @EnvironmentObject private var youtube: YouTubeService
    @EnvironmentObject private var player: PlayerStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var searchHistory: SearchHistoryStore
    @State private var query = ""
    @State private var results = MusicSearchResults.empty
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var submittedQuery = ""
    @State private var searchRequestID = UUID()
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedCategory: SearchResultCategory = .songs
    @State private var suggestedQueries: [String] = []
    @State private var suggestionRequestID = UUID()
    @State private var suggestionTask: Task<Void, Never>?
    @State private var isSearchPresented = false
    @Binding var isSearchKeyboardVisible: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                Color.innerTubeBackground.ignoresSafeArea()
                content
            }
            .navigationTitle("Discover")
            .searchable(
                text: $query,
                isPresented: $isSearchPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Songs, artists, and playlists"
            )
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
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isSearchKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isSearchKeyboardVisible = false
        }
        .onDisappear {
            isSearchKeyboardVisible = false
            searchTask?.cancel()
            searchTask = nil
            cancelSuggestions()
        }
    }

    @ViewBuilder private var content: some View {
        if isSearching {
            VStack(spacing: 14) {
                ProgressView().tint(.innerTubeAccent).scaleEffect(1.15)
                Text("Searching YouTube Music…").foregroundStyle(.secondary)
            }
        } else if let errorMessage {
            ContentUnavailableView("Search unavailable", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
        } else if results.isEmpty, !submittedQuery.isEmpty {
            ContentUnavailableView(
                "No results",
                systemImage: "magnifyingglass",
                description: Text("Try another song, artist, playlist, or spelling.")
            )
        } else if results.isEmpty {
            searchHistoryContent
        } else {
            searchResults
        }
    }

    @ViewBuilder private var searchHistoryContent: some View {
        if searchHistory.entries.isEmpty {
            ContentUnavailableView(
                "No search history",
                systemImage: "clock.arrow.circlepath",
                description: Text("Your recent searches will appear here.")
            )
        } else {
            List {
                Section {
                    ForEach(searchHistory.entries, id: \.self) { term in
                        Button {
                            selectSuggestion(term)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "clock")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                    .accessibilityHidden(true)
                                Text(term)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.left")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Search for \(term)")
                        .accessibilityHint("Runs this search")
                    }
                    .onDelete(perform: searchHistory.remove)
                } header: {
                    HStack {
                        Text("Search history")
                        Spacer()
                        Button("Clear") {
                            AppHaptics.lightImpact()
                            searchHistory.clear()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.innerTubeAccent)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search history")
                    }
                    .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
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
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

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
                        Section {
                            ForEach(results.artists) { artist in
                                NavigationLink {
                                    ArtistView(artist: artist)
                                        .onAppear {
                                            AppHaptics.selection()
                                        }
                                } label: {
                                    ArtistSearchRow(artist: artist)
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            }
                        } header: {
                            resultSectionHeader("Artists")
                        }
                    }

                    if selectedCategory.includesPlaylists, !results.playlists.isEmpty {
                        Section {
                            ForEach(results.playlists) { playlist in
                                NavigationLink {
                                    PlaylistView(playlist: playlist)
                                        .onAppear {
                                            AppHaptics.selection()
                                        }
                                } label: {
                                    PlaylistSearchRow(playlist: playlist)
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            }
                        } header: {
                            resultSectionHeader("Playlists")
                        }
                    }

                    if selectedCategory.includesSongs, !results.tracks.isEmpty {
                        Section {
                            ForEach(results.tracks) { track in
                                TrackRow(track: track, isFavorite: library.contains(track)) {
                                    player.play(track)
                                } favoriteAction: {
                                    library.toggle(track)
                                } queueAction: {
                                    player.addToQueue(track)
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func resultSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .textCase(nil)
    }

    private var emptyCategoryTitle: String {
        switch selectedCategory {
        case .songs: "No songs"
        case .artists: "No artists"
        case .playlists: "No playlists"
        }
    }

    private var emptyCategoryIcon: String {
        switch selectedCategory {
        case .songs: "music.note"
        case .artists: "person.2"
        case .playlists: "music.note.list"
        }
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
        AppHaptics.mediumImpact()
        searchTask?.cancel()
        let requestID = UUID()
        searchRequestID = requestID
        submittedQuery = term
        searchHistory.record(term)
        isSearching = true
        errorMessage = nil
        results = .empty
        searchTask = Task {
            do {
                let matches = try await youtube.search(term)
                try Task.checkCancellation()
                guard searchRequestID == requestID,
                      query.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
                results = matches
                if matches.isEmpty {
                    AppHaptics.warning()
                } else {
                    AppHaptics.lightImpact()
                }
            } catch is CancellationError {
            } catch {
                guard searchRequestID == requestID else { return }
                AppErrorReporter.record(
                    error,
                    source: "SearchView.search",
                    message: "Music search failed",
                    details: "Query length: \(term.count)"
                )
                errorMessage = error.localizedDescription
                results = .empty
                AppHaptics.error()
            }
            guard searchRequestID == requestID else { return }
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
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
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
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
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
            .frame(minHeight: 44)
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

        let requestID = UUID()
        suggestionRequestID = requestID
        suggestionTask = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
                let matches = try await youtube.searchSuggestions(term)
                try Task.checkCancellation()
                guard suggestionRequestID == requestID,
                      query.trimmingCharacters(in: .whitespacesAndNewlines) == term,
                      submittedQuery != term else { return }
                suggestedQueries = matches
            } catch is CancellationError {
            } catch {
                // Suggestions are an enhancement; keep the search screen usable
                // and let a submitted search surface actionable errors instead.
            }

            guard suggestionRequestID == requestID else { return }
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
        searchRequestID = UUID()
        submittedQuery = ""
        results = .empty
        errorMessage = nil
        isSearching = false
    }

    private func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        cancelSuggestions()
        searchRequestID = UUID()
        submittedQuery = ""
        results = .empty
        errorMessage = nil
        isSearching = false
    }
}

private struct ArtistSearchRow: View {
    let artist: ArtistSummary

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: artist.largeArtwork, cornerRadius: 30)
                .frame(width: 60, height: 60)
                .clipShape(Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(artist.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(artist.subtitle.isEmpty ? "Artist" : artist.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens artist details")
    }
}

private struct PlaylistSearchRow: View {
    let playlist: PlaylistSummary

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(
                url: playlist.largeArtwork,
                cornerRadius: 10
            )
                .frame(width: 60, height: 60, alignment: .center)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(playlist.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                Text(playlist.subtitle.isEmpty ? "Playlist" : playlist.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens playlist details")
    }
}
