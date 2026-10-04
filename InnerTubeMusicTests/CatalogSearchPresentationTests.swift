import SwiftUI
import UIKit
import XCTest
@testable import InnerTubeMusic

/// Renders the production search view with deterministic catalog responses. These attachments
/// can be inspected without depending on a live provider or accessibility automation server.
@MainActor
final class CatalogSearchPresentationTests: XCTestCase {
    func testSmallPhoneOverviewPresentation() async throws {
        try await capture(
            name: "Search-All-Small-Phone", size: CGSize(width: 320, height: 568),
            sizeClass: .compact, category: .all
        )
    }

    func testIPadOverviewPresentation() async throws {
        try await capture(
            name: "Search-All-iPad", size: CGSize(width: 1024, height: 768),
            sizeClass: .regular, category: .all
        )
    }

    func testAccessibilityTextOverviewPresentation() async throws {
        try await capture(
            name: "Search-All-Accessibility-Text", size: CGSize(width: 390, height: 844),
            sizeClass: .compact, category: .all, dynamicTypeSize: .accessibility3
        )
    }

    func testAlbumCategoryPresentation() async throws {
        try await capture(
            name: "Search-Albums-Phone", size: CGSize(width: 390, height: 844),
            sizeClass: .compact, category: .albums
        )
    }

    private func capture(
        name: String,
        size: CGSize,
        sizeClass: UserInterfaceSizeClass,
        category: CatalogSearchCategory,
        dynamicTypeSize: DynamicTypeSize = .large
    ) async throws {
        let provider = PresentationCatalogService()
        let catalog = CatalogSearchStore()
        catalog.submit("Taylor Swift", using: provider)
        for _ in 0..<100 where catalog.isLoading { await Task.yield() }
        XCTAssertTrue(CatalogSearchCategory.allCases.allSatisfy { catalog.state(for: $0).status == .loaded })
        XCTAssertEqual(provider.requestCount, 5)
        XCTAssertEqual(catalog.bestMatch?.entityID, "fixture-taylor-swift")

        let services = AppServices.shared
        let content = SearchView(isSearchKeyboardVisible: .constant(false), catalog: catalog)
            .environmentObject(services.youtube)
            .environmentObject(services.player)
            .environmentObject(services.library)
            .environmentObject(services.searchHistory)
            .environment(\.horizontalSizeClass, sizeClass)
            .environment(\.verticalSizeClass, .regular)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.locale, Locale(identifier: "en_US"))
            .preferredColorScheme(.dark)
            .frame(width: size.width, height: size.height)
        let controller = UIHostingController(rootView: content)
        // Scene hardware must not introduce a different safe area into each fixture canvas.
        controller.safeAreaRegions = []
        controller.overrideUserInterfaceStyle = .dark

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let canvas = CGRect(origin: .zero, size: size)
        window.frame = canvas
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }

        controller.view.frame = canvas
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        // Apply the category after mounting so the production filter's scroll-to-selection
        // behavior runs, just as it does for a filter or "See all" selection.
        await Task.yield()
        catalog.selectedCategory = category
        // SwiftUI navigation and lazy containers mount over multiple main-run-loop passes.
        try await Task.sleep(for: .milliseconds(500))
        controller.view.frame = canvas
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        XCTAssertEqual(controller.view.bounds.width, size.width, accuracy: 0.5)
        XCTAssertEqual(controller.view.bounds.height, size.height, accuracy: 0.5)
        XCTAssertNotNil(controller.view.window)
        let views = descendants(of: controller.view)
        XCTAssertGreaterThan(views.count, 10, "The production search hierarchy must be mounted.")
        XCTAssertFalse(views.contains { view in
            !view.bounds.origin.x.isFinite || !view.bounds.origin.y.isFinite
                || !view.bounds.width.isFinite || !view.bounds.height.isFinite
                || view.bounds.width < 0 || view.bounds.height < 0
        }, "Search layout must not contain invalid geometry.")
        XCTAssertTrue(views.contains { $0 is UINavigationBar }, "Search navigation should be visible.")
        let searchBar = try XCTUnwrap(views.compactMap { $0 as? UISearchBar }.first)
        XCTAssertEqual(searchBar.text, "Taylor Swift")
        XCTAssertTrue(searchBar.placeholder?.contains("albums") == true)
        XCTAssertTrue(views.contains { view in
            guard let scrollView = view as? UIScrollView else { return false }
            return scrollView.bounds.width > 0 && scrollView.bounds.height > 0
        }, "Search needs a usable, nonzero scrolling viewport.")
        XCTAssertEqual(provider.requestCount, 5, "Rendering and filtering must reuse the completed fixture searches.")

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        var rendered = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            rendered = controller.view.drawHierarchy(in: canvas, afterScreenUpdates: true)
        }
        XCTAssertTrue(rendered, "The hierarchy should be fully rendered before capture.")
        let png = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(png.count, 8_000, "The capture should contain rendered search content.")
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}

@MainActor
private final class PresentationCatalogService: CatalogSearchLoading {
    private(set) var requestCount = 0

    func searchCatalog(query: String, category: CatalogSearchCategory, cursor: String?) async throws -> CatalogSearchPage {
        requestCount += 1
        precondition(cursor == nil, "Presentation fixtures only need the first page.")
        let page = CatalogSearchPage(
            category: .all,
            tracks: [
                Track(id: "fixture-cruel-summer", title: "Cruel Summer", artist: "Taylor Swift", artworkURL: "", duration: 178),
                Track(id: "fixture-cardigan", title: "cardigan", artist: "Taylor Swift", artworkURL: "", duration: 239)
            ],
            artists: [
                ArtistSummary(id: "fixture-taylor-swift", name: "Taylor Swift", artworkURL: "", subtitle: "Artist • 100M monthly listeners"),
                ArtistSummary(id: "fixture-taylor-dayne", name: "Taylor Dayne", artworkURL: "", subtitle: "Artist • 2M monthly listeners")
            ],
            albums: [
                ArtistRelease(id: "fixture-lover", title: "Lover", artworkURL: "", subtitle: "Taylor Swift • 2019", year: "2019", artist: "Taylor Swift"),
                ArtistRelease(id: "fixture-folklore", title: "folklore", artworkURL: "", subtitle: "Taylor Swift • 2020", year: "2020", artist: "Taylor Swift"),
                ArtistRelease(id: "fixture-midnights", title: "Midnights", artworkURL: "", subtitle: "Taylor Swift • 2022", year: "2022", artist: "Taylor Swift"),
                ArtistRelease(id: "fixture-1989", title: "1989 (Taylor’s Version)", artworkURL: "", subtitle: "Taylor Swift • 2023", year: "2023", artist: "Taylor Swift")
            ],
            playlists: [
                PlaylistSummary(id: "fixture-essentials", title: "Taylor Swift Essentials", artworkURL: "", subtitle: "YouTube Music • 50 songs"),
                PlaylistSummary(id: "fixture-acoustic", title: "Acoustic Favorites", artworkURL: "", subtitle: "Music Collection • 24 songs")
            ],
            topResult: CatalogSearchResultReference(category: .artists, id: "fixture-taylor-swift")
        )
        return category == .all ? page : page.filtered(to: category)
    }
}
