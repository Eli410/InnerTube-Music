import Combine
import Foundation

@MainActor
protocol CatalogSearchLoading: AnyObject {
    func searchCatalog(
        query: String,
        category: CatalogSearchCategory,
        cursor: String?
    ) async throws -> CatalogSearchPage
}

struct CatalogSearchCategoryState: Equatable {
    enum Status: Equatable { case idle, loading, loaded, failed }

    var status: Status = .idle
    /// A successful typed page remains authoritative during retries, including an empty page.
    var page: CatalogSearchPage?
    var errorMessage: String?
    var isLoadingMore = false
    var paginationError: String?
    var cursorExpired = false
}

@MainActor
final class CatalogSearchStore: ObservableObject {
    @Published private(set) var submittedQuery = ""
    @Published var selectedCategory: CatalogSearchCategory = .all
    @Published private var states: [CatalogSearchCategory: CatalogSearchCategoryState] = [:]

    private var service: (any CatalogSearchLoading)?
    private var generation = UUID()
    private var requestIDs: [CatalogSearchCategory: UUID] = [:]
    private var tasks: [CatalogSearchCategory: Task<Void, Never>] = [:]

    deinit { tasks.values.forEach { $0.cancel() } }

    var hasSubmittedQuery: Bool { !submittedQuery.isEmpty }
    var isLoading: Bool { states.values.contains { $0.status == .loading } }

    var isCompletelyEmpty: Bool {
        hasSubmittedQuery && CatalogSearchCategory.allCases.allSatisfy {
            state(for: $0).status == .loaded
        } && CatalogSearchCategory.contentCategories.allSatisfy {
            results(for: $0).isEmpty
        } && bestMatch == nil
    }

    var allFailed: Bool {
        hasSubmittedQuery && CatalogSearchCategory.allCases.allSatisfy {
            state(for: $0).status == .failed
        }
    }

    var correction: CatalogSearchCorrection? {
        CatalogSearchCategory.allCases.compactMap { state(for: $0).page?.correction }.first
    }

    var bestMatch: CatalogSearchMatch? {
        let rankingQuery: String
        if let correction, correction.kind == .automatic {
            rankingQuery = correction.query
        } else {
            rankingQuery = submittedQuery
        }
        var providerTopMatch = state(for: .all).page?.providerTopMatch
        if case .artist(let artist) = providerTopMatch, artist.monthlyAudience == nil {
            providerTopMatch = nil
        }
        return CatalogSearchRanking.bestMatch(
            query: rankingQuery,
            results: results(for: .all),
            providerTopMatch: providerTopMatch
        )
    }

    func state(for category: CatalogSearchCategory) -> CatalogSearchCategoryState {
        states[category] ?? CatalogSearchCategoryState()
    }

    func results(for category: CatalogSearchCategory, overview: Bool = false) -> CatalogSearchPage {
        if category == .all {
            return CatalogSearchPage(
                tracks: results(for: .songs).tracks,
                artists: results(for: .artists, overview: true).artists,
                albums: results(for: .albums).albums,
                playlists: results(for: .playlists).playlists,
                correction: correction
            )
        }
        var page = (state(for: category).page ?? state(for: .all).page)?.filtered(to: category)
            ?? CatalogSearchPage(category: category)
        if category == .artists {
            page.artists = CatalogSearchRanking.artistsByMonthlyAudience(page.artists)
            if overview { page.artists.removeAll { $0.monthlyAudience == nil } }
        }
        return page
    }

    func submit(_ query: String, using service: any CatalogSearchLoading) {
        clear()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        self.service = service
        submittedQuery = term
        selectedCategory = .all
        for category in CatalogSearchCategory.allCases { request(category, cursor: nil) }
    }

    /// Retries the first page. After cursor expiry this replaces, rather than appends to, old results.
    func retry(_ category: CatalogSearchCategory) {
        guard hasSubmittedQuery, tasks[category] == nil else { return }
        request(category, cursor: nil)
    }

    func loadMore(_ category: CatalogSearchCategory) {
        let state = state(for: category)
        guard category != .all, tasks[category] == nil, !state.cursorExpired,
              let cursor = state.page?.nextCursor, !cursor.isEmpty else { return }
        request(category, cursor: cursor)
    }

    func clear() {
        generation = UUID()
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        requestIDs.removeAll()
        states.removeAll()
        service = nil
        submittedQuery = ""
        selectedCategory = .all
    }

    private func request(_ category: CatalogSearchCategory, cursor: String?) {
        guard let service else { return }
        let query = submittedQuery
        let generation = generation
        let requestID = UUID()
        requestIDs[category] = requestID
        var state = state(for: category)
        if cursor == nil {
            state.status = .loading
            state.errorMessage = nil
        } else {
            state.isLoadingMore = true
            state.paginationError = nil
        }
        states[category] = state

        tasks[category] = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let page = try await service.searchCatalog(query: query, category: category, cursor: cursor)
                try Task.checkCancellation()
                guard page.category == category else { throw YouTubeServiceError.invalidResponse }
                guard let self, self.generation == generation, self.requestIDs[category] == requestID else { return }
                var updated = self.state(for: category)
                updated.page = cursor == nil ? page : (updated.page?.appending(page) ?? page)
                updated.status = .loaded
                updated.errorMessage = nil
                updated.isLoadingMore = false
                updated.paginationError = nil
                updated.cursorExpired = false
                self.states[category] = updated
                self.tasks[category] = nil
                self.requestIDs[category] = nil
            } catch {
                guard !Task.isCancelled, let self, self.generation == generation,
                      self.requestIDs[category] == requestID else { return }
                var updated = self.state(for: category)
                if cursor == nil {
                    updated.status = .failed
                    updated.errorMessage = error.localizedDescription
                } else {
                    updated.isLoadingMore = false
                    updated.paginationError = error.localizedDescription
                    if case YouTubeServiceError.searchCursorExpired = error {
                        updated.cursorExpired = true
                    }
                }
                self.states[category] = updated
                self.tasks[category] = nil
                self.requestIDs[category] = nil
            }
        }
    }
}
