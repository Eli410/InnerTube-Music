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
    @StateObject private var catalog = CatalogSearchStore()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var suggestedQueries: [String] = []
    @State private var suggestionRequestID = UUID()
    @State private var suggestionTask: Task<Void, Never>?
    @State private var isSearchPresented = false
    @Binding var isSearchKeyboardVisible: Bool

    @MainActor
    init(isSearchKeyboardVisible: Binding<Bool>, catalog: CatalogSearchStore? = nil) {
        let initialCatalog = catalog ?? CatalogSearchStore()
        _catalog = StateObject(wrappedValue: initialCatalog)
        _query = State(initialValue: initialCatalog.submittedQuery)
        _isSearchKeyboardVisible = isSearchKeyboardVisible
    }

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
                prompt: "Songs, artists, albums, and playlists"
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
            cancelSuggestions()
        }
    }

    @ViewBuilder private var content: some View {
        if catalog.hasSubmittedQuery {
            searchResults
        } else {
            searchHistoryContent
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
            categoryFilters
            Divider().opacity(0.35)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    correctionNotice
                    if catalog.selectedCategory == .all {
                        overview
                    } else {
                        categorySection(catalog.selectedCategory, preview: false)
                    }
                }
                .frame(maxWidth: 1040, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var categoryFilters: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CatalogSearchCategory.allCases) { category in
                        Button {
                            AppHaptics.selection()
                            catalog.selectedCategory = category
                        } label: {
                            Text(category.title)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 17)
                                .padding(.vertical, 10)
                                .frame(minHeight: 44)
                                .foregroundStyle(catalog.selectedCategory == category ? Color.innerTubeBackground : .primary)
                                .background(
                                    catalog.selectedCategory == category ? Color.innerTubeAccent : Color.white.opacity(0.07),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(category.title) search results")
                        .accessibilityAddTraits(catalog.selectedCategory == category ? .isSelected : [])
                        .id(category)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .onChange(of: catalog.selectedCategory) { _, category in
                withAnimation { proxy.scrollTo(category, anchor: .center) }
            }
        }
    }

    @ViewBuilder private var correctionNotice: some View {
        if let correction = catalog.correction {
            if correction.kind == .suggested {
                Button {
                    selectSuggestion(correction.query)
                } label: {
                    Text("Did you mean **\(correction.query)**?")
                        .font(.subheadline)
                        .frame(minHeight: 44, alignment: .leading)
                }
                .tint(.innerTubeAccent)
            } else {
                Text("Showing results for **\(correction.query)**")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var overview: some View {
        if catalog.allFailed {
            ContentUnavailableView {
                Label("Search unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Couldn't load results. Please try again.")
            } actions: {
                Button("Try Again") { performSearch(catalog.submittedQuery) }
                    .buttonStyle(.borderedProminent)
                    .tint(.innerTubeAccent)
            }
        } else if catalog.isCompletelyEmpty {
            ContentUnavailableView(
                "No results", systemImage: "magnifyingglass",
                description: Text("Try another song, artist, album, playlist, or spelling.")
            )
        } else {
            if let match = catalog.bestMatch {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Best Match").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    bestMatchCard(match)
                }
            } else if catalog.state(for: .all).status == .loading {
                ProgressView("Finding the best match…").tint(.innerTubeAccent)
            }
            if let message = catalog.state(for: .all).errorMessage {
                retryNotice(message, category: .all)
            }
            ForEach(CatalogSearchCategory.contentCategories) { category in
                categorySection(category, preview: true)
            }
        }
    }

    private func resultCount(_ category: CatalogSearchCategory, page: CatalogSearchPage) -> Int {
        switch category {
        case .all: page.tracks.count + page.artists.count + page.albums.count + page.playlists.count
        case .songs: page.tracks.count
        case .artists: page.artists.count
        case .albums: page.albums.count
        case .playlists: page.playlists.count
        }
    }

    @ViewBuilder private func categorySection(_ category: CatalogSearchCategory, preview: Bool) -> some View {
        let page = catalog.results(for: category, overview: preview)
        let state = catalog.state(for: category)
        let count = resultCount(category, page: page)
        if !preview || count > 0 || state.status != .loaded {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(category.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if state.status == .loading {
                        ProgressView().tint(.innerTubeAccent)
                            .accessibilityLabel("Loading \(category.title.lowercased())")
                    }
                    if preview, count > 0 {
                        Button("See all") { catalog.selectedCategory = category }
                            .font(.subheadline.weight(.semibold))
                            .tint(.innerTubeAccent)
                            .frame(minHeight: 44)
                            .accessibilityLabel("See all \(category.title.lowercased())")
                    }
                }
                categoryItems(category, page: page, preview: preview)
                if let message = state.errorMessage {
                    retryNotice(message, category: category)
                } else if count == 0, state.status == .loaded, !preview {
                    ContentUnavailableView(
                        "No \(category.title.lowercased())", systemImage: category.systemImage,
                        description: Text("Try another search or choose another result type.")
                    )
                } else if count == 0, state.status == .loading {
                    Text("Searching \(category.title.lowercased())…")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                }
                if !preview { paginationControls(category) }
            }
        }
    }

    @ViewBuilder private func categoryItems(_ category: CatalogSearchCategory, page: CatalogSearchPage, preview: Bool) -> some View {
        switch category {
        case .artists:
            LazyVStack(spacing: 10) {
                ForEach(Array(page.artists.prefix(preview ? 2 : page.artists.count))) { artist in
                    NavigationLink { ArtistView(artist: artist) } label: {
                        ArtistSearchRow(artist: artist)
                    }
                    .buttonStyle(.plain)
                }
            }
        case .songs:
            LazyVStack(spacing: 8) {
                ForEach(Array(page.tracks.prefix(preview ? 3 : page.tracks.count))) { track in
                    songRow(track)
                }
            }
        case .albums:
            coverCollection(Array(page.albums.prefix(preview ? 6 : page.albums.count)), preview: preview) { album in
                NavigationLink { AlbumView(release: album) } label: {
                    SearchCoverCard(
                        title: album.title, subtitle: albumSubtitle(album),
                        artworkURL: album.largeArtwork, type: "Album"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens album details")
            }
        case .playlists:
            coverCollection(Array(page.playlists.prefix(preview ? 6 : page.playlists.count)), preview: preview) { playlist in
                NavigationLink { PlaylistView(playlist: playlist) } label: {
                    SearchCoverCard(
                        title: playlist.title, subtitle: playlist.subtitle,
                        artworkURL: playlist.largeArtwork, type: "Playlist"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens playlist details")
            }
        case .all: EmptyView()
        }
    }

    @ViewBuilder private func coverCollection<Item: Identifiable, Card: View>(
        _ items: [Item], preview: Bool, @ViewBuilder card: @escaping (Item) -> Card
    ) -> some View {
        if preview, horizontalSizeClass == .compact, !dynamicTypeSize.isAccessibilitySize {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in card(item).frame(width: 156) }
                }
            }
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 260 : 150), spacing: 16)],
                alignment: .leading, spacing: 20
            ) {
                ForEach(items) { item in card(item) }
            }
        }
    }

    private func songRow(_ track: Track) -> some View {
        TrackRow(track: track) {
            player.play(track)
        } queueAction: {
            player.addToQueue(track)
        }
    }

    private func albumSubtitle(_ album: ArtistRelease) -> String {
        var parts = [album.artist ?? album.subtitle].filter { !$0.isEmpty }
        if let year = album.year, !parts.contains(where: { $0.contains(year) }) { parts.append(year) }
        return parts.joined(separator: " • ")
    }

    @ViewBuilder private func bestMatchCard(_ match: CatalogSearchMatch) -> some View {
        Group {
            switch match {
            case .artist(let artist):
                NavigationLink { ArtistView(artist: artist) } label: {
                    bestMatchLabel(artist.name, subtitle: artist.subtitle, type: "Artist", artwork: artist.largeArtwork, circular: true)
                }
                .accessibilityHint("Opens artist details")
            case .album(let album):
                NavigationLink { AlbumView(release: album) } label: {
                    bestMatchLabel(album.title, subtitle: albumSubtitle(album), type: "Album", artwork: album.largeArtwork)
                }
                .accessibilityHint("Opens album details")
            case .playlist(let playlist):
                NavigationLink { PlaylistView(playlist: playlist) } label: {
                    bestMatchLabel(playlist.title, subtitle: playlist.subtitle, type: "Playlist", artwork: playlist.largeArtwork)
                }
                .accessibilityHint("Opens playlist details")
            case .song(let track):
                VStack(alignment: .leading, spacing: 6) {
                    Text("Song").font(.caption.weight(.semibold)).foregroundStyle(Color.innerTubeAccent)
                    songRow(track)
                }
                .padding(16)
            }
        }
        .buttonStyle(.plain)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
    }

    private func bestMatchLabel(
        _ title: String, subtitle: String, type: String, artwork: URL?, circular: Bool = false
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    ArtworkView(url: artwork, cornerRadius: circular ? 44 : 12)
                        .frame(width: 88, height: 88).accessibilityHidden(true)
                    bestMatchCopy(title, subtitle: subtitle, type: type)
                }
            } else {
                HStack(spacing: 14) {
                    ArtworkView(url: artwork, cornerRadius: circular ? 36 : 12)
                        .frame(width: 72, height: 72).accessibilityHidden(true)
                    bestMatchCopy(title, subtitle: subtitle, type: type)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func bestMatchCopy(_ title: String, subtitle: String, type: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(type).font(.caption.weight(.semibold)).foregroundStyle(Color.innerTubeAccent)
            Text(title).font(.title3.bold()).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            if !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func retryNotice(_ message: String, category: CatalogSearchCategory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Button("Retry \(category == .all ? "top results" : category.title.lowercased())") {
                catalog.retry(category)
            }
            .buttonStyle(.bordered)
            .tint(.innerTubeAccent)
        }
    }

    @ViewBuilder private func paginationControls(_ category: CatalogSearchCategory) -> some View {
        let state = catalog.state(for: category)
        if state.status == .loading {
            EmptyView()
        } else if state.isLoadingMore {
            ProgressView("Loading more…").tint(.innerTubeAccent).padding(.vertical, 12)
        } else if state.cursorExpired {
            VStack(alignment: .leading, spacing: 8) {
                Text("Search results need to be refreshed to load more.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Refresh results") { catalog.retry(category) }.buttonStyle(.bordered)
            }
        } else if let error = state.paginationError {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).font(.subheadline).foregroundStyle(.secondary)
                Button("Retry loading more") { catalog.loadMore(category) }.buttonStyle(.bordered)
            }
        } else if state.page?.nextCursor != nil {
            Button("Load more") { catalog.loadMore(category) }
                .buttonStyle(.bordered).tint(.innerTubeAccent)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .accessibilityLabel("Load more \(category.title.lowercased())")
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
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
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
        guard term.count >= 2, term != catalog.submittedQuery else { return }

        let requestID = UUID()
        suggestionRequestID = requestID
        suggestionTask = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
                let matches = try await youtube.searchSuggestions(term)
                try Task.checkCancellation()
                guard suggestionRequestID == requestID,
                      query.trimmingCharacters(in: .whitespacesAndNewlines) == term,
                      catalog.submittedQuery != term else { return }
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
        guard term != catalog.submittedQuery else { return }
        catalog.clear()
    }

    private func clearSearch() {
        cancelSuggestions()
        catalog.clear()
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

private struct SearchCoverCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let subtitle: String
    let artworkURL: URL?
    let type: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: artworkURL, cornerRadius: 14)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2).fixedSize(horizontal: false, vertical: true)
            Text(subtitle.isEmpty ? type : subtitle)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(type), \(title)\(subtitle.isEmpty ? "" : ", \(subtitle)")")
    }
}
