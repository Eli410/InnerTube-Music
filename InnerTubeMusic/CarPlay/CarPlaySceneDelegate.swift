import CarPlay
import Combine
import OSLog
import UIKit

@MainActor
final class CarPlaySceneDelegate: UIResponder,
    @MainActor CPTemplateApplicationSceneDelegate,
    CPSearchTemplateDelegate,
    @MainActor CPNowPlayingTemplateObserver {

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.eli.innertubemusic",
        category: "CarPlay"
    )

    private let services = AppServices.shared
    private let maximumSearchHistoryItemCount = 4

    private var interfaceController: CPInterfaceController?
    private var tabBarTemplate: CPTabBarTemplate?
    private var searchListTemplate: CPListTemplate?
    private var queueTemplate: CPListTemplate?
    private var typedSearchTemplate: CPSearchTemplate?
    private var subscriptions = Set<AnyCancellable>()
    private var historySearchTask: Task<Void, Never>?
    private var typedSearchTask: Task<Void, Never>?
    private var typedSearchRequestID = UUID()
    private var pendingTypedSearchCompletion: (([CPListItem]) -> Void)?
    private var typedTracksByID: [String: Track] = [:]
    private var typedResultTracks: [Track] = []
    private var typedSearchQuery = ""
    private var displayedTypedSearchQuery = ""
    private var searchContentSections: [CPListSection] = []
    private var includesSearchLanding = true
    private var observesNowPlaying = false

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        interfaceController.prefersDarkUserInterfaceStyle = true

        let searchTemplate = makeSearchListTemplate()
        let queueTemplate = makeQueueTemplate()
        let tabBarTemplate = CPTabBarTemplate(templates: [searchTemplate, queueTemplate])

        self.searchListTemplate = searchTemplate
        self.queueTemplate = queueTemplate
        self.tabBarTemplate = tabBarTemplate

        configureNowPlayingTemplate()
        observeStores()
        reloadQueueTemplate()

        interfaceController.setRootTemplate(tabBarTemplate, animated: false) { success, error in
            if !success {
                Self.logger.error(
                    "Unable to install CarPlay root template: \(error?.localizedDescription ?? "unknown error", privacy: .public)"
                )
                if let error {
                    AppErrorReporter.record(
                        error,
                        source: "CarPlay.rootTemplate",
                        message: "Unable to install CarPlay root template"
                    )
                } else {
                    AppErrorReporter.record(
                        message: "Unable to install CarPlay root template",
                        source: "CarPlay.rootTemplate",
                        details: "CarPlay returned success=false without an error"
                    )
                }
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        historySearchTask?.cancel()
        historySearchTask = nil
        cancelTypedSearch(returning: [])
        subscriptions.removeAll()

        if observesNowPlaying {
            CPNowPlayingTemplate.shared.remove(self)
            observesNowPlaying = false
        }

        self.interfaceController = nil
        tabBarTemplate = nil
        searchListTemplate = nil
        queueTemplate = nil
        typedSearchTemplate = nil
        typedTracksByID.removeAll()
        typedResultTracks.removeAll()
        typedSearchQuery = ""
        displayedTypedSearchQuery = ""
        searchContentSections = []
        includesSearchLanding = true
    }

    private func makeSearchListTemplate() -> CPListTemplate {
        let assistant = CPAssistantCellConfiguration(
            position: .top,
            visibility: .always,
            assistantAction: .playMedia
        )
        let template = CPListTemplate(
            title: "Search",
            sections: searchLandingSections(),
            assistantCellConfiguration: assistant
        )
        template.tabTitle = "Search"
        template.tabImage = UIImage(systemName: "magnifyingglass")
        return template
    }

    private func searchLandingSections() -> [CPListSection] {
        var sections: [CPListSection] = []

        if #available(iOS 27.0, *) {
            let typedSearch = CPListItem(
                text: "Type a Search",
                detailText: "Find a song or artist",
                image: UIImage(systemName: "keyboard")
            )
            typedSearch.handler = { [weak self] _, completion in
                completion()
                self?.presentTypedSearch()
            }
            sections.append(CPListSection(
                items: [typedSearch],
                header: "Find Music",
                sectionIndexTitle: nil
            ))
        }

        let historyItems = recentSearches.map { query in
            let item = CPListItem(text: query, detailText: nil)
            item.handler = { [weak self] _, completion in
                completion()
                self?.performHistorySearch(query)
            }
            return item
        }
        if !historyItems.isEmpty {
            sections.append(CPListSection(
                items: historyItems,
                header: "Search History",
                sectionIndexTitle: nil
            ))
        }

        return sections
    }

    private var recentSearches: [String] {
        Array(services.searchHistory.entries.prefix(maximumSearchHistoryItemCount))
    }

    private var maximumSearchLandingItemCount: Int {
        let typedSearchItemCount: Int
        if #available(iOS 27.0, *) {
            typedSearchItemCount = 1
        } else {
            typedSearchItemCount = 0
        }
        return typedSearchItemCount + maximumSearchHistoryItemCount
    }

    private func performHistorySearch(_ query: String) {
        guard searchListTemplate != nil else { return }
        historySearchTask?.cancel()
        includesSearchLanding = false
        services.searchHistory.record(query)

        let loadingItem = CPListItem(text: "Searching…", detailText: query)
        loadingItem.isEnabled = false
        searchContentSections = [CPListSection(items: [loadingItem])]
        updateSearchListTemplate()

        historySearchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let results = try await services.youtube.search(query)
                try Task.checkCancellation()
                historySearchTask = nil
                showHistorySearchResults(results.tracks, query: query)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                AppErrorReporter.record(
                    error,
                    source: "CarPlay.historySearch",
                    message: "History search failed",
                    details: "Query length: \(query.count)"
                )
                historySearchTask = nil
                showHistorySearchError(error, query: query)
            }
        }
    }

    private func showHistorySearchResults(_ tracks: [Track], query: String) {
        guard searchListTemplate != nil else { return }
        let resultLimit = max(
            Int(CPListTemplate.maximumItemCount) - maximumSearchLandingItemCount,
            1
        )
        let visibleTracks = Array(tracks.prefix(resultLimit))

        let resultItems = visibleTracks.map { track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { [weak self] _, completion in
                guard let self else {
                    completion()
                    return
                }
                services.player.play(track)
                completion()
                showNowPlaying()
            }
            return item
        }

        if resultItems.isEmpty {
            let emptyItem = CPListItem(text: "No songs found", detailText: "Try another search")
            emptyItem.isEnabled = false
            searchContentSections = [
                CPListSection(items: [emptyItem], header: query, sectionIndexTitle: nil)
            ]
        } else {
            searchContentSections = [
                CPListSection(items: resultItems, header: query, sectionIndexTitle: nil)
            ]
        }
        includesSearchLanding = true
        updateSearchListTemplate()
    }

    private func showHistorySearchError(_ error: Error, query: String) {
        let item = CPListItem(text: "Search unavailable", detailText: error.localizedDescription)
        item.isEnabled = false
        searchContentSections = [
            CPListSection(items: [item], header: query, sectionIndexTitle: nil)
        ]
        includesSearchLanding = true
        updateSearchListTemplate()
    }

    private func updateSearchListTemplate() {
        guard let searchListTemplate else { return }
        var sections = searchContentSections
        if includesSearchLanding {
            sections.append(contentsOf: searchLandingSections())
        }
        searchListTemplate.updateSections(sections)
    }

    @available(iOS 27.0, *)
    private func presentTypedSearch() {
        guard let interfaceController else { return }
        cancelTypedSearch(returning: [])
        typedTracksByID.removeAll()
        typedResultTracks.removeAll()
        typedSearchQuery = ""
        displayedTypedSearchQuery = ""
        let template = CPSearchTemplate()
        template.delegate = self
        typedSearchTemplate = template
        interfaceController.pushTemplate(template, animated: true) { success, error in
            if !success {
                Self.logger.error(
                    "Unable to show CarPlay search: \(error?.localizedDescription ?? "unknown error", privacy: .public)"
                )
                if let error {
                    AppErrorReporter.record(
                        error,
                        source: "CarPlay.searchTemplate",
                        message: "Unable to show CarPlay search"
                    )
                } else {
                    AppErrorReporter.record(
                        message: "Unable to show CarPlay search",
                        source: "CarPlay.searchTemplate",
                        details: "CarPlay returned success=false without an error"
                    )
                }
            }
        }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        cancelTypedSearch(returning: [])
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            typedTracksByID.removeAll()
            typedResultTracks.removeAll()
            typedSearchQuery = ""
            displayedTypedSearchQuery = ""
            completionHandler([])
            return
        }

        typedSearchQuery = query
        let requestID = UUID()
        typedSearchRequestID = requestID
        pendingTypedSearchCompletion = completionHandler
        typedSearchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                let results = try await services.youtube.search(query)
                try Task.checkCancellation()
                guard typedSearchRequestID == requestID else { return }

                let limit = Int(CPListTemplate.maximumItemCount)
                typedResultTracks = Array(results.tracks.prefix(limit))
                typedTracksByID = typedResultTracks.reduce(into: [:]) { tracksByID, track in
                    tracksByID[track.id] = track
                }
                displayedTypedSearchQuery = query
                let items = typedResultTracks.map { track in
                    let item = CPListItem(text: track.title, detailText: track.artist)
                    item.userInfo = track.id
                    return item
                }
                finishTypedSearch(with: items)
            } catch is CancellationError {
            } catch {
                guard typedSearchRequestID == requestID else { return }
                Self.logger.error("CarPlay typed search failed: \(error.localizedDescription, privacy: .public)")
                AppErrorReporter.record(
                    error,
                    source: "CarPlay.typedSearch",
                    message: "Typed search failed",
                    details: "Query length: \(query.count)"
                )
                typedTracksByID.removeAll()
                typedResultTracks.removeAll()
                displayedTypedSearchQuery = ""
                finishTypedSearch(with: [])
            }
        }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        guard let trackID = item.userInfo as? String,
              let track = typedTracksByID[trackID] else { return }
        services.searchHistory.record(displayedTypedSearchQuery)
        searchContentSections = []
        includesSearchLanding = true
        updateSearchListTemplate()
        services.player.play(track)
        showNowPlaying()
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        let query = typedSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        services.searchHistory.record(query)
        searchContentSections = []
        includesSearchLanding = true
        updateSearchListTemplate()
    }

    private func cancelTypedSearch(returning items: [CPListItem]) {
        typedSearchRequestID = UUID()
        typedSearchTask?.cancel()
        typedSearchTask = nil
        finishTypedSearch(with: items)
    }

    private func finishTypedSearch(with items: [CPListItem]) {
        let completion = pendingTypedSearchCompletion
        pendingTypedSearchCompletion = nil
        typedSearchTask = nil
        completion?(items)
    }

    private func makeQueueTemplate() -> CPListTemplate {
        let template = CPListTemplate(title: "Queue", sections: [])
        template.tabTitle = "Queue"
        template.tabImage = UIImage(systemName: "text.line.first.and.arrowtriangle.forward")
        template.emptyViewTitleVariants = ["Queue is empty", "No songs queued"]
        template.emptyViewSubtitleVariants = ["Choose a song from Search to begin playback."]
        return template
    }

    private func observeStores() {
        subscriptions.removeAll()
        Publishers.CombineLatest3(
            services.player.$displayedQueueTracks,
            services.player.$isPlaying,
            services.player.$isLoading
        )
        .sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadQueueTemplate()
            }
        }
        .store(in: &subscriptions)

        services.searchHistory.$entries
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, includesSearchLanding else { return }
                    updateSearchListTemplate()
                }
            }
            .store(in: &subscriptions)
    }

    private func reloadQueueTemplate() {
        guard let queueTemplate else { return }
        let player = services.player
        let tracks = Array(player.displayedQueueTracks.prefix(Int(CPListTemplate.maximumItemCount)))
        let currentTrackID = player.currentTrack?.id

        let items = tracks.map { track in
            var detail = track.artist
            if track.id == currentTrackID {
                detail += player.isPlaying ? " · Now Playing" : (player.isLoading ? " · Loading" : " · Paused")
            } else if player.automixTrackIDs.contains(track.id) {
                detail += " · Automix"
            }

            let item = CPListItem(text: track.title, detailText: detail)
            item.isPlaying = track.id == currentTrackID && player.isPlaying
            item.handler = { [weak self] _, completion in
                guard let self else {
                    completion()
                    return
                }
                if track.id != services.player.currentTrack?.id {
                    guard let currentIndex = services.player.displayedQueueTracks.firstIndex(
                        where: { $0.id == track.id }
                    ) else {
                        completion()
                        return
                    }
                    services.player.playDisplayedQueueTrack(at: currentIndex)
                }
                completion()
                showNowPlaying()
            }
            return item
        }

        queueTemplate.updateSections(items.isEmpty ? [] : [CPListSection(items: items)])
    }

    private func configureNowPlayingTemplate() {
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = true
        template.upNextTitle = "Queue"
        if !observesNowPlaying {
            template.add(self)
            observesNowPlaying = true
        }
    }

    private func showNowPlaying() {
        guard let interfaceController else { return }
        let template = CPNowPlayingTemplate.shared
        guard interfaceController.topTemplate !== template else { return }
        interfaceController.pushTemplate(template, animated: true) { success, error in
            if !success {
                Self.logger.error(
                    "Unable to show CarPlay Now Playing: \(error?.localizedDescription ?? "unknown error", privacy: .public)"
                )
                if let error {
                    AppErrorReporter.record(
                        error,
                        source: "CarPlay.nowPlaying",
                        message: "Unable to show CarPlay Now Playing"
                    )
                } else {
                    AppErrorReporter.record(
                        message: "Unable to show CarPlay Now Playing",
                        source: "CarPlay.nowPlaying",
                        details: "CarPlay returned success=false without an error"
                    )
                }
            }
        }
    }

    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let tabBarTemplate, let queueTemplate, let interfaceController else { return }
        tabBarTemplate.select(queueTemplate)
        interfaceController.popToRootTemplate(animated: true) { success, error in
            if !success, let error {
                Self.logger.error(
                    "Unable to return to the CarPlay queue: \(error.localizedDescription, privacy: .public)"
                )
                AppErrorReporter.record(
                    error,
                    source: "CarPlay.queueNavigation",
                    message: "Unable to return to the CarPlay queue"
                )
            }
        }
    }
}
