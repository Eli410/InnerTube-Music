import Intents
import XCTest
@testable import InnerTubeMusic

final class MediaIntentQueryTests: XCTestCase {
    func testSearchTextCombinesSongArtistAndAlbum() {
        let search = INMediaSearch(
            mediaType: .song,
            mediaName: "  Midnight City ",
            artistName: "M83",
            albumName: "Hurry Up, We're Dreaming"
        )
        let intent = INPlayMediaIntent(mediaSearch: search)

        XCTAssertEqual(
            MediaIntentQuery.searchText(from: intent),
            "Midnight City M83 Hurry Up, We're Dreaming"
        )
    }

    func testSearchTextFallsBackToResolvedMediaItem() {
        let item = INMediaItem(
            identifier: "video-id",
            title: "Nightcall",
            type: .song,
            artwork: nil,
            artist: "Kavinsky"
        )
        let intent = INPlayMediaIntent(mediaItems: [item])

        XCTAssertEqual(MediaIntentQuery.searchText(from: intent), "Nightcall Kavinsky")
    }

    func testSearchTextReturnsNilForAnEmptyIntent() {
        XCTAssertNil(MediaIntentQuery.searchText(from: INPlayMediaIntent()))
    }
}

final class CarPlayConfigurationTests: XCTestCase {
    func testApplicationDeclaresCarPlaySceneAndPlayMediaIntent() throws {
        let info = try XCTUnwrap(Bundle(for: AppDelegate.self).infoDictionary)
        let manifest = try XCTUnwrap(info["UIApplicationSceneManifest"] as? [String: Any])
        let configurations = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: Any])
        let carPlayScenes = try XCTUnwrap(
            configurations["CPTemplateApplicationSceneSessionRoleApplication"] as? [[String: Any]]
        )

        XCTAssertEqual(carPlayScenes.first?["UISceneClassName"] as? String, "CPTemplateApplicationScene")
        XCTAssertEqual(
            carPlayScenes.first?["UISceneDelegateClassName"] as? String,
            "InnerTubeMusic.CarPlaySceneDelegate"
        )
        XCTAssertEqual(info["INIntentsSupported"] as? [String], ["INPlayMediaIntent"])
        XCTAssertEqual(info["UIBackgroundModes"] as? [String], ["audio"])
    }
}

final class CarPlayAudioSessionRecoveryTests: XCTestCase {
    @MainActor
    func testAudioSessionActivationRetriesArePromptAndBounded() {
        XCTAssertEqual(
            PlayerStore.audioSessionActivationRetryDelayNanoseconds(forAttempt: 1),
            250_000_000
        )
        XCTAssertEqual(
            PlayerStore.audioSessionActivationRetryDelayNanoseconds(forAttempt: 6),
            8_000_000_000
        )
        XCTAssertNil(PlayerStore.audioSessionActivationRetryDelayNanoseconds(forAttempt: 0))
        XCTAssertNil(PlayerStore.audioSessionActivationRetryDelayNanoseconds(forAttempt: 7))
    }
}
