# macOS architecture

The `InnerTubeMusicMac` target is a standalone native SwiftUI player. It owns its own `AVPlayer`, resolves its own YouTube streams, and continues working without an iPhone process.

## Shared unchanged

- `InnerTubeMusic/Models`: tracks, artists, albums, synced lyrics, queues, stream metadata, and Automix ranking
- `InnerTubeMusic/Services`: YouTube/WebKit bridge, lyrics lookup, and progressive media resource loading
- `LibraryStore`, `ListeningHistoryStore`, `HomeRecommendationsStore`, and `LyricsStore`
- The generated `youtube-bridge.js` resource
- `ArtworkView` from `TrackRow.swift`

## Shared with platform seams

- `PlayerStore` shares queue ownership, `AVPlayer`, stream verification, retry, prefetch, Automix, progress, and listening-history behavior. `AVAudioSession` and UIKit now-playing artwork remain iOS-only. macOS adds app volume control.
- `AppSettingsStore` is shared. The haptics preference remains meaningful only on iOS; macOS supplies a no-op feedback adapter and does not display that setting.
- `ErrorLogStore` is shared and reports platform diagnostics using `UIDevice` on iOS or `ProcessInfo` on macOS.

## macOS-specific presentation

The Mac target uses a `NavigationSplitView` sidebar, desktop Home/Discover/Library screens, native artist and album layouts, a persistent bottom transport bar, a large Now Playing screen, and a trailing Queue/Lyrics inspector. It intentionally does not reuse the phone tab bar, player sheet, swipe gestures, or queue drawer.

## iOS-only code

- `InnerTubeMusicApp`, `UIApplicationDelegate`, and UIKit haptics
- CarPlay and Siri media intents
- The phone `RootView`, `PlayerView`, and `QueueDrawer` presentation shells
- `TVCompanionServer`, whose current protocol makes the iPhone the playback owner

## Data and feature boundaries

Sharing store implementations does not synchronize their contents. Each bundle uses its own local `UserDefaults`, so favorites, history, settings, and recommendation caches are currently separate on iPhone and Mac. Cross-device data requires CloudKit or another explicit sync layer.

Handoff and live device takeover are not part of this first Mac target. They need a versioned transfer snapshot containing the complete authoritative queue, current index, playback position, session owner, and ownership revision. The existing TV snapshot is capped to the displayed queue and is a remote-control protocol rather than a playback-ownership protocol.

macOS media-key and Control Center integration is also deferred. The shared `PlayerStore` currently gates its `MediaPlayer` integration to iOS; a Mac implementation should use `NSImage` artwork and explicitly update `MPNowPlayingInfoCenter.playbackState`.

## Build

```sh
xcodegen generate
xcodebuild -project InnerTubeMusic.xcodeproj \
  -scheme InnerTubeMusicMac \
  -destination 'generic/platform=macOS' \
  -derivedDataPath /tmp/innertube-music-mac-derived \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

The target requires macOS 14 or later and the App Sandbox outgoing-network entitlement.
