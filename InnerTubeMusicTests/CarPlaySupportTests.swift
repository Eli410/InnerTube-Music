import Intents
import MediaPlayer
import UIKit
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

    func testIntentNowPlayingInfoIncludesRequestedTitleAndArtist() throws {
        let search = INMediaSearch(
            mediaType: .song,
            mediaName: "  Midnight City ",
            artistName: "M83",
            albumName: nil
        )

        let info = try XCTUnwrap(
            MediaIntentQuery.nowPlayingInfo(
                from: INPlayMediaIntent(mediaSearch: search)
            )
        )

        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Midnight City")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "M83")
    }

    func testResolvedTrackNowPlayingInfoUsesCatalogMetadata() {
        let track = Track(
            id: "video-id",
            title: "Nightcall",
            artist: "Kavinsky",
            artworkURL: "",
            duration: 257,
            albumName: "OutRun"
        )

        let info = MediaIntentQuery.nowPlayingInfo(for: track)

        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Nightcall")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Kavinsky")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "OutRun")
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? Double, 257)
    }

    func testResolvedTrackBecomesASiriMediaItemWithTitleAndArtist() {
        let track = Track(
            id: "video-id",
            title: "Nightcall",
            artist: "Kavinsky",
            artworkURL: "",
            duration: 257
        )

        let item = MediaIntentQuery.mediaItem(for: track)

        XCTAssertEqual(item.identifier, "video-id")
        XCTAssertEqual(item.title, "Nightcall")
        XCTAssertEqual(item.artist, "Kavinsky")
        XCTAssertEqual(item.type, .song)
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
        let backgroundModes = try XCTUnwrap(info["UIBackgroundModes"] as? [String])
        XCTAssertTrue(backgroundModes.contains("audio"))
    }

    func testAppDoesNotEmbedTheLegacyMediaIntentExtension() throws {
        let appBundle = Bundle(for: AppDelegate.self)
        let plugInsURL = try XCTUnwrap(appBundle.builtInPlugInsURL)
        let embeddedPlugIns = try FileManager.default.contentsOfDirectory(
            at: plugInsURL,
            includingPropertiesForKeys: nil
        )

        XCTAssertFalse(
            embeddedPlugIns.contains {
                $0.lastPathComponent == "InnerTube Music Intents.appex"
            }
        )
    }

    @MainActor
    func testApplicationProvidesAnInAppPlayMediaHandler() {
        let handler = AppDelegate().application(
            UIApplication.shared,
            handlerFor: INPlayMediaIntent()
        )

        let playMediaHandler = handler as? INPlayMediaIntentHandling
        XCTAssertNotNil(playMediaHandler)
        XCTAssertTrue(
            (playMediaHandler as AnyObject?)?.responds(
                to: #selector(INPlayMediaIntentHandling.resolveMediaItems(for:with:))
            ) == true
        )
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

    @MainActor
    func testOnlyExplicitPlaybackCanRecoverAStaleInterruption() {
        XCTAssertFalse(
            PlayerStore.shouldRecoverAudioSessionForExplicitPlayback(
                isInterrupted: true,
                isExplicitPlaybackRequest: false
            )
        )
        XCTAssertTrue(
            PlayerStore.shouldRecoverAudioSessionForExplicitPlayback(
                isInterrupted: true,
                isExplicitPlaybackRequest: true
            )
        )
        XCTAssertFalse(
            PlayerStore.shouldRecoverAudioSessionForExplicitPlayback(
                isInterrupted: false,
                isExplicitPlaybackRequest: true
            )
        )
    }
}

final class CarPlayHomeSuggestionsTests: XCTestCase {
    func testLearnedHomeMatchesPhoneSuggestionOrder() {
        let familiar = makeTrack(id: "familiar")
        let rotation = makeTrack(id: "rotation")
        let recent = makeTrack(id: "recent")
        let discovery = makeTrack(id: "discovery")

        let sections = CarPlayHomeSuggestions.makeSections(
            rotationTracks: [rotation],
            recentTracks: [recent],
            favorites: [makeTrack(id: "favorite")],
            familiarTracks: [familiar],
            discoveryTracks: [discovery]
        )

        XCTAssertEqual(sections.map(\.kind), [.familiar, .rotation, .recent, .discovery])
        XCTAssertEqual(
            sections.map { $0.kind.preferenceContext },
            [.homeGenerated, .rotation, .homeGenerated, .homeGenerated]
        )
    }

    func testNewListenerGetsFavoritesThenFamiliarSuggestions() {
        let favorite = makeTrack(id: "favorite")
        let familiar = makeTrack(id: "familiar")

        let sections = CarPlayHomeSuggestions.makeSections(
            rotationTracks: [],
            recentTracks: [],
            favorites: [favorite],
            familiarTracks: [familiar],
            discoveryTracks: [makeTrack(id: "discovery")]
        )

        XCTAssertEqual(sections.map(\.kind), [.favorites, .familiar])
        XCTAssertEqual(sections[0].kind.preferenceContext, .intentional)
        XCTAssertEqual(sections[1].kind.preferenceContext, .homeGenerated)
    }

    private func makeTrack(id: String) -> Track {
        Track(
            id: id,
            title: id.capitalized,
            artist: "Artist",
            artworkURL: "",
            duration: 180
        )
    }
}
