# macOS architecture

The `InnerTubeMusicMac` target is a standalone native SwiftUI player. It owns its own `AVPlayer`, resolves its own YouTube streams, and continues working without an iPhone process.

## Shared unchanged

- `InnerTubeMusic/Models`: tracks, artists, albums, synced lyrics, queues, stream metadata, and Automix ranking
- `InnerTubeMusic/Services`: YouTube/WebKit bridge, lyrics lookup, progressive media resource loading, and the CloudKit/Handoff playback coordinator
- `LibraryStore`, `ListeningHistoryStore`, `HomeRecommendationsStore`, `ArtistMixStore`, and `LyricsStore`
- The generated `youtube-bridge.js` resource
- `ArtworkView` from `TrackRow.swift`

## Shared with platform seams

- `PlayerStore` shares queue ownership, `AVPlayer`, stream verification, retry, prefetch, Automix, progress, and listening-history behavior. `AVAudioSession` and UIKit now-playing artwork remain iOS-only. macOS adds app volume control.
- `AppSettingsStore` is shared. The haptics preference remains meaningful only on iOS; macOS supplies a no-op feedback adapter and does not display that setting.
- `ErrorLogStore` is shared and reports platform diagnostics using `UIDevice` on iOS or `ProcessInfo` on macOS.

## macOS-specific presentation

The Mac target uses a `NavigationSplitView` sidebar, desktop Home/Discover/Library screens, native artist and album layouts, fresh per-artist radio queues, Popular/All Songs artist catalogs, a persistent bottom transport bar, a large Now Playing screen, and a trailing Queue/Lyrics inspector. It intentionally does not reuse the phone tab bar, player sheet, swipe gestures, or queue drawer.

## iOS-only code

- `InnerTubeMusicApp`, `UIApplicationDelegate`, and UIKit haptics
- CarPlay and Siri media intents
- The phone `RootView`, `PlayerView`, and `QueueDrawer` presentation shells
- `TVCompanionServer`, whose current protocol makes the iPhone the playback owner

## Data and feature boundaries

Sharing store implementations does not synchronize their contents. Each bundle uses its own local `UserDefaults`, so favorites, history, settings, and recommendation caches remain separate on iPhone and Mac.

Live playback ownership is synchronized separately through the user's private CloudKit database. Each app advertises the same native Handoff activity and also discovers the current remote owner through CloudKit, allowing an in-app **Take Over** action even when the Apple Handoff icon is not visible. The transfer snapshot is versioned and contains the complete authoritative queue, positional current index (so duplicate track IDs are preserved), playback position, play/pause intent, Automix state, session owner, and ownership revision. Stream URLs are never transferred.

Take Over uses a pause-first ownership transfer. The source pauses, captures the authoritative queue and position, uploads the snapshot, and publishes `prepared`. The destination resolves its own stream, restores and seeks the queue while remaining non-owning, then claims the session with a compare-and-swap update. It starts only after that claim succeeds, and the source remains stopped. A failed or expired transfer restores the original source's playback intent without allowing simultaneous owners.

The Apple TV protocol remains separate: its snapshot is capped to the displayed queue and remotely controls the iPhone instead of moving playback ownership.

## Playback Handoff setup and verification

Both targets must be signed by the same Apple Developer team and provisioned for the `iCloud.com.eli.innertubemusic` CloudKit container plus push notifications. Sign both devices in to the same iCloud account and enable Handoff in system settings. CloudKit notifications are wake-up hints rather than an ordered or guaranteed transport, so the coordinator also uses its continuation stream when available, polls authoritative CloudKit state during a transfer, and refreshes when either app becomes active.

An iOS source handles a request in a bounded background window. A silent notification remains open until the source has durably published the prepared snapshot, reports completion exactly once, and does not cancel the ownership transaction if the system expires the background task. Force-quitting the app or system push throttling can delay the transfer until the app is opened, and the normal timeout restores the recorded owner.

Verify the transfer on physical devices:

1. Start a queue on the iPhone, let the current track advance beyond the beginning, and include a duplicate song occurrence if possible.
2. Open the Mac app and choose **Take Over** from the remote-playback banner (or launch it from Apple's Handoff surface).
3. Confirm the phone pauses while preparing the transfer, the Mac never overlaps it, the Mac resumes at the captured position, and the entire queue—including its exact current occurrence—is preserved.
4. Repeat from Mac to iPhone, once while playing and once while paused. A paused transfer should remain paused.
5. Interrupt iCloud connectivity during preparation and claim, and confirm the destination stays silent while the source rolls back or remains the recorded owner.

The app creates its custom CloudKit zone and records at runtime after the container has been provisioned, but those record types and indexes begin in the development environment. Deploy the schema to production in CloudKit Console before shipping a production-signed build. Native Handoff discovery and push delivery are not reliably testable with simulator-only pairs.

macOS media-key and Control Center integration uses the shared `PlayerStore`, with `NSImage` artwork and explicit `MPNowPlayingInfoCenter.playbackState` updates. Source commands are disabled while a prepared transfer is awaiting its ownership result and whenever the Mac does not own playback.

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
