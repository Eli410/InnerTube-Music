import CarPlay
import Combine
import Foundation
import OSLog
import UIKit

extension Notification.Name {
    /// Sent after a Siri media intent has installed its requested song in the
    /// player queue. A connected CarPlay scene uses it as a one-shot navigation
    /// request instead of treating every automatic queue change as user intent.
    static let carPlaySiriPlaybackQueued = Notification.Name(
        "com.eli.innertubemusic.carplay.siriPlaybackQueued"
    )
}

struct CarPlayHomeSuggestionSection: Equatable {
    enum Kind: Equatable {
        case favorites
        case familiar
        case rotation
        case recent
        case discovery

        var preferenceContext: PlaybackPreferenceContext {
            switch self {
            case .favorites: .intentional
            case .rotation: .rotation
            case .familiar, .recent, .discovery: .homeGenerated
            }
        }

        var mixTitle: String {
            switch self {
            case .favorites: "Favorites Mix"
            case .familiar: "More From Your Artists"
            case .rotation: "Your Rotation"
            case .recent: "Recently Played"
            case .discovery: "Discovery Mix"
            }
        }

        var mixDescription: String {
            switch self {
            case .favorites: "Saved songs ready for another listen"
            case .familiar: "Familiar voices, different songs"
            case .rotation: "Played songs rotate out to make room for others"
            case .recent: "Jump back into your latest listens"
            case .discovery: "Fresh picks for something new"
            }
        }

        var symbolName: String {
            switch self {
            case .favorites: "heart.fill"
            case .familiar: "person.2.fill"
            case .rotation: "arrow.triangle.2.circlepath"
            case .recent: "clock.fill"
            case .discovery: "sparkles"
            }
        }

        var coverColors: [UIColor] {
            switch self {
            case .favorites: [.systemPink, .systemPurple]
            case .familiar: [.systemOrange, .systemRed]
            case .rotation: [.systemPurple, .systemBlue]
            case .recent: [.systemBlue, .systemTeal]
            case .discovery: [.systemIndigo, .systemMint]
            }
        }
    }

    let kind: Kind
    let tracks: [Track]
}

enum CarPlayHomeSuggestions {
    static func makeSections(
        rotationTracks: [Track],
        recentTracks: [Track],
        favorites: [Track],
        familiarTracks: [Track],
        discoveryTracks: [Track]
    ) -> [CarPlayHomeSuggestionSection] {
        var sections: [CarPlayHomeSuggestionSection] = []

        // Match the phone Home screen: favorites provide a useful starting
        // point while the listening profile is still being learned. Once a
        // rotation exists, lead with personalized suggestions and listening.
        if rotationTracks.isEmpty {
            append(.favorites, tracks: favorites, to: &sections)
            append(.familiar, tracks: familiarTracks, to: &sections)
        } else {
            append(.familiar, tracks: familiarTracks, to: &sections)
            append(.rotation, tracks: rotationTracks, to: &sections)
            append(.recent, tracks: recentTracks, to: &sections)
            append(.discovery, tracks: discoveryTracks, to: &sections)
        }

        return sections
    }

    private static func append(
        _ kind: CarPlayHomeSuggestionSection.Kind,
        tracks: [Track],
        to sections: inout [CarPlayHomeSuggestionSection]
    ) {
        guard !tracks.isEmpty else { return }
        sections.append(CarPlayHomeSuggestionSection(kind: kind, tracks: tracks))
    }
}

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
    private var homeListTemplate: CPListTemplate?
    private var searchListTemplate: CPListTemplate?
    private var queueTemplate: CPListTemplate?
    private var typedSearchTemplate: CPSearchTemplate?
    private var subscriptions = Set<AnyCancellable>()
    private var homeRefreshTask: Task<Void, Never>?
    private var homeArtworkTasks: [URL: Task<Void, Never>] = [:]
    private var homeArtworkCache: [URL: UIImage] = [:]
    private var unavailableHomeArtworkURLs = Set<URL>()
    private var pendingHomeArtworkReloadTask: Task<Void, Never>?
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

        let homeTemplate = makeHomeListTemplate()
        let searchTemplate = makeSearchListTemplate()
        let queueTemplate = makeQueueTemplate()
        let tabBarTemplate = CPTabBarTemplate(
            templates: [homeTemplate, searchTemplate, queueTemplate]
        )

        self.homeListTemplate = homeTemplate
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
        homeRefreshTask?.cancel()
        homeRefreshTask = nil
        homeArtworkTasks.values.forEach { $0.cancel() }
        homeArtworkTasks.removeAll()
        pendingHomeArtworkReloadTask?.cancel()
        pendingHomeArtworkReloadTask = nil
        cancelTypedSearch(returning: [])
        subscriptions.removeAll()

        if observesNowPlaying {
            CPNowPlayingTemplate.shared.remove(self)
            observesNowPlaying = false
        }

        self.interfaceController = nil
        tabBarTemplate = nil
        homeListTemplate = nil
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

    private func makeHomeListTemplate() -> CPListTemplate {
        let template = CPListTemplate(title: "Home", sections: homeListSections())
        template.tabTitle = "Home"
        template.tabImage = UIImage(systemName: "house.fill")
        return template
    }

    private func homeSuggestionSections() -> [CarPlayHomeSuggestionSection] {
        CarPlayHomeSuggestions.makeSections(
            rotationTracks: services.listeningHistory.rotationRecords(limit: 20).map(\.track),
            recentTracks: services.listeningHistory.recentRecords(limit: 12).map(\.track),
            favorites: services.library.favorites,
            familiarTracks: services.homeRecommendations.automixTracks,
            discoveryTracks: services.homeRecommendations.discoveryTracks
        )
    }

    private func homeListSections() -> [CPListSection] {
        let suggestions = homeSuggestionSections()
        guard !suggestions.isEmpty else {
            let item = CPListItem(
                text: "Start Listening",
                detailText: "Find music and Home will build mixes for you",
                image: UIImage(systemName: "waveform.badge.plus"),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            item.handler = { [weak self] _, completion in
                completion()
                self?.selectSearchTab()
            }
            return [
                CPListSection(
                    items: [item],
                    header: "Made For You",
                    sectionIndexTitle: nil
                )
            ]
        }

        suggestions.forEach {
            loadHomeArtworkIfNeeded(at: homeArtworkURLs(for: $0.tracks))
        }

        if #available(iOS 26.0, *) {
            return modernHomeListSections(suggestions)
        }
        return legacyHomeListSections(suggestions)
    }

    @available(iOS 26.0, *)
    private func modernHomeListSections(
        _ suggestions: [CarPlayHomeSuggestionSection]
    ) -> [CPListSection] {
        let quickPlaySuggestions = Array(
            suggestions.prefix(Int(CPMaximumNumberOfGridImages))
        )
        let cardSize = squareCarPlayImageSize(
            CPListImageRowItemCardElement.maximumImageSize,
            fallback: 180
        )
        let cards = quickPlaySuggestions.map { section in
            CPListImageRowItemCardElement(
                image: homeMixCover(for: section, size: cardSize),
                showsImageFullHeight: false,
                title: section.kind.mixTitle,
                subtitle: trackCountText(section.tracks.count),
                tintColor: section.kind.coverColors.first
            )
        }
        let quickPlayRow = CPListImageRowItem(
            text: "Quick Play",
            cardElements: cards,
            allowsMultipleLines: false
        )
        quickPlayRow.listImageRowHandler = { [weak self] _, index, completion in
            completion()
            guard let self, quickPlaySuggestions.indices.contains(index) else { return }
            playHomeMix(quickPlaySuggestions[index])
            showNowPlaying()
        }

        return [
            CPListSection(items: [quickPlayRow]),
            CPListSection(
                items: homeMixListItems(suggestions),
                header: "Your Mixes",
                sectionIndexTitle: nil
            )
        ]
    }

    private func legacyHomeListSections(
        _ suggestions: [CarPlayHomeSuggestionSection]
    ) -> [CPListSection] {
        let quickPlaySuggestions = Array(
            suggestions.prefix(Int(CPMaximumNumberOfGridImages))
        )
        let heroSize = squareCarPlayImageSize(
            CPListImageRowItem.maximumImageSize,
            fallback: 180
        )
        let images = quickPlaySuggestions.map { homeMixCover(for: $0, size: heroSize) }
        let titles = quickPlaySuggestions.map { $0.kind.mixTitle }
        let quickPlayRow: CPListImageRowItem
        if #available(iOS 17.4, *) {
            quickPlayRow = CPListImageRowItem(
                text: "Quick Play",
                images: images,
                imageTitles: titles
            )
        } else {
            quickPlayRow = CPListImageRowItem(text: "Quick Play", images: images)
        }
        quickPlayRow.listImageRowHandler = { [weak self] _, index, completion in
            completion()
            guard let self, quickPlaySuggestions.indices.contains(index) else { return }
            playHomeMix(quickPlaySuggestions[index])
            showNowPlaying()
        }

        return [
            CPListSection(items: [quickPlayRow]),
            CPListSection(
                items: homeMixListItems(suggestions),
                header: "Your Mixes",
                sectionIndexTitle: nil
            )
        ]
    }

    private func homeMixListItems(
        _ suggestions: [CarPlayHomeSuggestionSection]
    ) -> [CPListItem] {
        let rowSize = squareCarPlayImageSize(
            CPListItem.maximumImageSize,
            fallback: 88
        )
        return suggestions.map { section in
            let item = CPListItem(
                text: section.kind.mixTitle,
                detailText: section.kind.mixDescription,
                image: homeMixCover(for: section, size: rowSize),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            item.handler = { [weak self] _, completion in
                completion()
                self?.presentHomeMix(section)
            }
            return item
        }
    }

    private func selectSearchTab() {
        guard let tabBarTemplate, let searchListTemplate else { return }
        tabBarTemplate.select(searchListTemplate)
    }

    private func homeArtworkURLs(for tracks: [Track]) -> [URL] {
        var seenURLs = Set<URL>()
        return tracks.compactMap(\.artwork).filter { url in
            seenURLs.insert(url).inserted
        }.prefix(4).map { $0 }
    }

    private func loadHomeArtworkIfNeeded(at urls: [URL]) {
        for url in urls where homeArtworkCache[url] == nil
            && unavailableHomeArtworkURLs.contains(url) == false
            && homeArtworkTasks[url] == nil {
            homeArtworkTasks[url] = Task { [weak self] in
                do {
                    let (data, response) = try await URLSession.shared.data(from: url)
                    try Task.checkCancellation()
                    guard let response = response as? HTTPURLResponse,
                          (200..<300).contains(response.statusCode),
                          let image = UIImage(data: data) else {
                        self?.unavailableHomeArtworkURLs.insert(url)
                        self?.homeArtworkTasks[url] = nil
                        return
                    }
                    self?.homeArtworkCache[url] = image
                    self?.homeArtworkTasks[url] = nil
                    self?.scheduleHomeArtworkReload()
                } catch is CancellationError {
                    self?.homeArtworkTasks[url] = nil
                } catch {
                    self?.unavailableHomeArtworkURLs.insert(url)
                    self?.homeArtworkTasks[url] = nil
                }
            }
        }
    }

    private func reloadHomeTemplate() {
        homeListTemplate?.updateSections(homeListSections())
    }

    private func scheduleHomeArtworkReload() {
        guard pendingHomeArtworkReloadTask == nil else { return }
        pendingHomeArtworkReloadTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            pendingHomeArtworkReloadTask = nil
            reloadHomeTemplate()
        }
    }

    private func homeMixCover(
        for section: CarPlayHomeSuggestionSection,
        size: CGSize
    ) -> UIImage {
        let artworkURLs = homeArtworkURLs(for: section.tracks)
        return makeHomeMixCover(
            images: artworkURLs.compactMap { homeArtworkCache[$0] },
            colors: section.kind.coverColors,
            symbolName: section.kind.symbolName,
            size: size
        )
    }

    private func squareCarPlayImageSize(
        _ proposedSize: CGSize,
        fallback: CGFloat
    ) -> CGSize {
        let edge = min(proposedSize.width, proposedSize.height)
        guard edge.isFinite, edge > 0 else {
            return CGSize(width: fallback, height: fallback)
        }
        return CGSize(width: edge, height: edge)
    }

    private func makeHomeMixCover(
        images: [UIImage],
        colors: [UIColor],
        symbolName: String,
        size: CGSize
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = interfaceController?.carTraitCollection.displayScale ?? 2
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            let bounds = CGRect(origin: .zero, size: size)
            let coverPath = UIBezierPath(roundedRect: bounds, cornerRadius: size.width * 0.1)
            coverPath.addClip()

            let gradientColors = (colors.isEmpty ? [UIColor.systemRed, .systemBlue] : colors)
                .map(\.cgColor) as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: gradientColors,
                locations: [0, 1]
            ) {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            if images.isEmpty {
                let symbolSize = min(size.width, size.height) * 0.34
                let symbolRect = CGRect(
                    x: (size.width - symbolSize) / 2,
                    y: (size.height - symbolSize) / 2,
                    width: symbolSize,
                    height: symbolSize
                )
                UIImage(systemName: symbolName)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
                    .draw(in: symbolRect)
            } else {
                let gap = max(2, size.width * 0.012)
                let cellWidth = (size.width - gap) / 2
                let cellHeight = (size.height - gap) / 2
                for offset in 0..<4 {
                    let column = CGFloat(offset % 2)
                    let row = CGFloat(offset / 2)
                    let rect = CGRect(
                        x: column * (cellWidth + gap),
                        y: row * (cellHeight + gap),
                        width: cellWidth,
                        height: cellHeight
                    )
                    drawAspectFill(
                        images[offset % images.count],
                        in: rect,
                        context: context.cgContext
                    )
                }
            }

            UIColor.white.withAlphaComponent(0.16).setStroke()
            coverPath.lineWidth = max(1, size.width * 0.008)
            coverPath.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    private func drawAspectFill(_ image: UIImage, in rect: CGRect, context: CGContext) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let drawRect = CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        context.saveGState()
        context.clip(to: rect)
        image.draw(in: drawRect)
        context.restoreGState()
    }

    private func playHomeMix(_ section: CarPlayHomeSuggestionSection) {
        guard let first = section.tracks.first else { return }
        services.player.play(
            first,
            in: section.tracks,
            preferenceContext: section.kind.preferenceContext
        )
    }

    private func presentHomeMix(_ section: CarPlayHomeSuggestionSection) {
        guard let interfaceController else { return }
        let maximumCount = max(Int(CPListTemplate.maximumItemCount), 1)
        let coverSize = squareCarPlayImageSize(CPListItem.maximumImageSize, fallback: 88)
        let playItem = CPListItem(
            text: "Play Mix",
            detailText: "\(trackCountText(section.tracks.count)) · \(section.kind.mixDescription)",
            image: homeMixCover(for: section, size: coverSize),
            accessoryImage: UIImage(systemName: "play.fill"),
            accessoryType: .none
        )
        playItem.handler = { [weak self] _, completion in
            completion()
            guard let self else { return }
            playHomeMix(section)
            showNowPlaying()
        }

        let trackLimit = max(maximumCount - 1, 0)
        let trackItems = section.tracks.prefix(trackLimit).map { track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { [weak self] _, completion in
                completion()
                guard let self else { return }
                services.player.play(
                    track,
                    in: section.tracks,
                    preferenceContext: section.kind.preferenceContext,
                    intentionalTrackID: track.id
                )
                showNowPlaying()
            }
            return item
        }
        let sections = [
            CPListSection(items: [playItem]),
            CPListSection(
                items: Array(trackItems),
                header: "In This Mix",
                sectionIndexTitle: nil
            )
        ]
        let template = CPListTemplate(title: section.kind.mixTitle, sections: sections)
        interfaceController.pushTemplate(template, animated: true) { success, error in
            if !success {
                Self.logger.error(
                    "Unable to show CarPlay mix: \(error?.localizedDescription ?? "unknown error", privacy: .public)"
                )
            }
        }
    }

    private func trackCountText(_ count: Int) -> String {
        "\(count) \(count == 1 ? "song" : "songs")"
    }

    private func refreshHomeRecommendations(
        historyRecords: [ListeningRecord],
        favorites: [Track]
    ) {
        homeRefreshTask?.cancel()
        let recommendations = services.homeRecommendations
        homeRefreshTask = Task { [weak self] in
            await recommendations.refresh(
                historyRecords: historyRecords,
                favorites: favorites
            )
            guard !Task.isCancelled else { return }
            self?.homeRefreshTask = nil
        }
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

        Publishers.CombineLatest(
            services.listeningHistory.$records,
            services.library.$favorites
        )
        .sink { [weak self] records, favorites in
            Task { @MainActor [weak self] in
                guard let self else { return }
                reloadHomeTemplate()
                refreshHomeRecommendations(
                    historyRecords: records,
                    favorites: favorites
                )
            }
        }
        .store(in: &subscriptions)

        Publishers.CombineLatest(
            services.homeRecommendations.$automixTracks,
            services.homeRecommendations.$discoveryTracks
        )
        .sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadHomeTemplate()
            }
        }
        .store(in: &subscriptions)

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

        NotificationCenter.default.publisher(
            for: .carPlaySiriPlaybackQueued,
            object: services.player
        )
        .sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showNowPlaying()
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
