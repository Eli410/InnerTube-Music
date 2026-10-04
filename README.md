# InnerTube Music

[![Bridge checks](https://github.com/Eli410/InnerTube-Music/actions/workflows/ci.yml/badge.svg)](https://github.com/Eli410/InnerTube-Music/actions/workflows/ci.yml)

<img src="InnerTubeMusic/Assets.xcassets/InnerTubeLogo.imageset/InnerTubeLogo.png" alt="InnerTube Music logo" width="160">

A native SwiftUI music player that searches YouTube Music and resolves audio streams entirely on the device with [YouTube.js](https://github.com/LuanRT/YouTube.js). No application backend or API key is required.

## What is included

- YouTube Music song and artist search
- Import songs identified by Shazam through the iOS share sheet, plus a Play Shazam Song action for Shortcuts, Siri, and Shortcuts widgets
- Artist pages with cover art, audience details, popular and full song catalogs, albums, singles, biographies, and related artists
- Personalized Home with durable listen counts, a consumption-based rotation that makes room after each play, recent songs, and artist mixes
- Multi-seed familiar-artist recommendations built from favorites and intentional listening, with new artists kept in a separate discovery row
- Passive Home, Rotation, and Automix continuation stays in listening history without teaching the taste profile
- Stateful Automix continuation from the original user-chosen song, with recent-history deduplication, artist/album spacing, alternate-version suppression, live native-radio ordering, and a cutoff for deep recommendation drift
- Private on-device play-habit learning from intentional picks, qualified plays, completions, skips, queue removals, and playback failures; the bounded store keeps identity keys and outcome metadata rather than titles or artwork
- Native `AVPlayer` audio playback
- Persistent on-device song caching during playback and immediately during autoplay preloading, with shared progressive downloads and native HLS package caching
- Bass, Mid, and Treble sound controls with live preview and saved profiles for each audio output on iOS and Mac
- A standalone native macOS player with its own stream resolution and playback engine
- iPhone/iPad-to-Mac playback Handoff with an in-app Take Over action that moves the complete queue at the current position and stops playback on the source device
- Queue navigation, seeking, mini player, and full now-playing screen
- Synced lyrics in the full player, with word timing when available and line timing otherwise
- Opt-in Discord activity with song, artists, cover art, playback time, and the active synced lyric
- Background audio and lock-screen/Control Center controls
- CarPlay playback with a dedicated queue tab, Siri media search on iOS 17+, and typed search on iOS 27+
- A dependent Apple Watch companion with Now Playing controls, personalized Home mixes, iPhone-routed search, and Siri media playback
- A lyrics-first Apple TV companion for Now Playing, transport controls, and queue management
- Local favorites stored with `UserDefaults`
- On-device JavaScript bridge using a hidden `WKWebView`
- Native `URLSession` transport for YouTube.js requests

## Open and run

### Equalizer

Open **Settings → Equalizer**, enable it, and adjust **Bass**, **Mid**, and **Treble** while listening. Zero is neutral; **Reset** returns all three controls to neutral. **Save** keeps the profile for that output; **Cancel** or dismissing the editor restores the saved sound. Profiles are local to each app installation and do not transfer through Handoff. Older ten-band profiles are converted to these three tone controls, with the original settings backed up before the new format is saved.

If the output changes while editing, the draft stays attached to the original output and its preview pauses. The new output uses its own saved profile. Reconnecting the original output resumes preview; Save still targets the original output. Device identity comes from the operating system: grouped outputs share a profile, and accessories that expose the same port identity cannot be distinguished.

EQ processes progressive audio. Enabling it during an HLS song attempts a compatible stream at the current position, which can briefly rebuffer. If none is available, the song continues with EQ bypassed and the editor explains that preview is unavailable. Native audio taps apply the EQ before the existing output routing; master volume and volume normalization remain separate.

### Build

Requirements: Xcode 26+, Node.js 18+, npm, and XcodeGen.

```sh
npm ci
npm run build:bridge
xcodegen generate
open InnerTubeMusic.xcodeproj
```

The generated Xcode project is committed for convenience. Regenerate it after changing `project.yml`, adding source files, or installing the Discord framework described below. Select your own signing team in each target you build; no developer team or provisioning profile is stored in the repository.

The rebranded targets use `com.eli.innertubemusic` for iOS and tvOS, with `.mac`, `.intents`, and `.tests` variants. Create or refresh the matching App IDs and provisioning profiles before installing signed builds.

### Discord activity setup

Discord integration uses the native Discord Social SDK and is off until the user links an account from Settings. The downloaded SDK archive is intentionally not committed. From the archive, copy the release framework to:

```text
Vendor/DiscordSocialSDK/discord_partner_sdk.xcframework
```

Keep Discord's `License-Notices.txt` with the local framework, then run `xcodegen generate`. The release framework supports arm64 iOS devices and arm64 iOS simulators; the project therefore excludes the x86_64 simulator architecture.

The Discord developer application must be a **Public Client** and must register this exact OAuth redirect:

```text
discord-1530786376583479448:/authorize/callback
```

The same application ID is stored as `DiscordApplicationID` in `InnerTubeMusic/Info.plist`. If the Discord application changes, update both the application ID and the registered `discord-<application-id>` URL scheme. Linked access and refresh tokens are stored in the iOS Keychain. Selecting Disconnect Discord removes them locally and asks Discord to revoke the account session.

### macOS app

Select the `InnerTubeMusicMac` scheme to run the standalone macOS 14+ app. It shares the iOS models, YouTube and lyrics services, queue/playback engine, Automix logic, and local stores, while using a Mac-specific sidebar, content layouts, persistent transport bar, Now Playing screen, and Queue/Lyrics inspector.

The two apps keep separate local favorites, history, settings, and recommendation caches, but share live playback ownership through the user's private iCloud database. When another device owns playback, the app offers **Take Over**. The source pauses and uploads the complete queue, current occurrence, position, and play/pause intent; the destination restores that state, atomically claims ownership, and then resumes if the source had been playing. The source stays stopped after the claim commits. Native Apple Handoff surfaces can launch the same transfer flow when both devices are nearby.

Playback Handoff requires both builds to use the same signing team and `iCloud.com.eli.innertubemusic` CloudKit container, with iCloud and push-notification capabilities present in their provisioning profiles. Both devices must be signed in to the same iCloud account and online. Native Handoff additionally needs Handoff enabled in system settings. On iOS, a bounded silent-notification window lets a background source publish the prepared transfer; foreground refresh and polling remain fallbacks because silent notifications are wake-up hints rather than a delivery guarantee. Create the container in the Apple Developer portal before the first signed device run, then deploy the CloudKit development schema to production before distributing the app. See [MACOS.md](MACOS.md) for the shared-code boundary and a physical-device test checklist.

### Apple Watch companion

The `InnerTubeMusicWatch` target is a required iPhone companion for watchOS 10 and later. It shows Now Playing, transport controls, and the same personalized Home ordering used by CarPlay. Search text or Watch dictation is sent to the paired iPhone, which performs the lookup and starts playback; the Watch target contains no YouTube, web, artwork-download, or media-player client.

Install the iOS app and its embedded Watch app on a paired device. The controls and in-app search require the iPhone to be reachable. For hands-free search, say a native media request such as **“Play Nightcall on InnerTube Music.”** Siri on Apple Watch routes that request to the existing iPhone media-intent handler, so resolution and playback remain on the phone. Watch Connectivity and Siri background delivery must be verified on a physical pair; the simulators only validate the interface, protocol, and embedding.

### Songs identified by Shazam

After identifying a song in Shazam, its widget, Control Center, or Siri, open the song's result and choose **Share → InnerTube Music → Find Song in InnerTube Music**. Open InnerTube Music to see YouTube Music matches and tap **Play in InnerTube Music** on the version you want. Enable InnerTube Music under **More** if it is hidden in the share sheet. Shared songs survive app restarts and are presented one at a time.

For direct playback, create a shortcut containing **Recognize Music → Play Shazam Song**. In the InnerTube action, set **Song or Shazam Link** to the recognized music's **Title**, and **Artist** to its **Artist**. Run the shortcut by name through Siri or from a Shortcuts widget. Alternatively, create a share-sheet shortcut with **Play Shazam Song**, use **Shortcut Input** for its song parameter, and enable **Show in Share Sheet** for URLs and Text. This accepts Shazam song links and opens InnerTube directly. Exact title-and-artist matches start playback; other results require a selection.

The native share extension saves a song for the next app activation; it cannot launch its containing app through supported iOS APIs. InnerTube cannot add a custom button to Siri's built-in recognition card or Shazam's own widget. Use the result's share sheet or the shortcut described above. Setup instructions are also available in **Settings → Play songs from Shazam**. No microphone permission or ShazamKit capability is needed because identification stays in Shazam.

The new `InnerTubeMusicShare` extension must be signed with the same team and `group.com.eli.innertubemusic` App Group as the iOS app. Current `/song/` and legacy `/track/` Shazam links are resolved using Apple's Link Presentation metadata. If metadata is unavailable, the app offers editable title-and-artist search.

### Apple TV companion

The `InnerTubeMusicTV` target is a companion rather than a second player. The iPhone continues to resolve streams and own `AVPlayer`; Apple TV receives only current-track state, artwork bytes, synced lyrics, and queue data over Apple's encrypted application-service connection. Commands selected on Apple TV are sent back to the iPhone.

Install the iOS and tvOS targets with the same signing team, start InnerTube Music on the iPhone, then launch the Apple TV app and choose the iPhone. Device pairing must be tested on physical devices because the tvOS Simulator does not discover nearby iPhones. To hear the phone-rendered audio through the television, select the Apple TV as the iPhone's AirPlay audio route as well.

The TV app opens directly to Now Playing. It intentionally has no Home or Search surface; the queue is available from the list button below the artwork.

### CarPlay setup

Apple must approve the [CarPlay Audio App entitlement](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements) for the app's bundle identifier before CarPlay works in a signed device build. After approval, enable CarPlay Audio App and Siri for the App ID, regenerate the provisioning profile, and select it for the app target.

The CarPlay interface has Search and Queue tabs and uses explicit buttons instead of swipe gestures. On iOS 27 and later, Search includes the typed `CPSearchTemplate`; on iOS 17–26, Apple's audio-app template rules require search and playback requests to use the Siri media assistant. The app resolves and handles those `INPlayMediaIntent` requests directly so Siri receives the matched song title and artist before playback starts.

To try the interface in Simulator, run the app and add a CarPlay display from **I/O > External Displays > CarPlay**. Siri media requests and real playback behavior should also be verified on a provisioned device.

If `WebBridge/index.js` or the YouTube.js version changes, run `npm run build:bridge` again. The generated `InnerTubeMusic/Resources/youtube-bridge.js` is committed so Xcode users do not need Node for an ordinary build.

## Architecture

The SwiftUI interface calls `YouTubeService`, which invokes a bundled YouTube.js module inside `WKWebView`. Because WebKit page requests are restricted by browser CORS rules, the bridge forwards fetch requests through an isolated, cookie-free native `URLSession`. The bridge uses [BgUtils](https://github.com/LuanRT/BgUtils) to maintain a generation-scoped BotGuard minter, creates a fresh content-bound player PO token for each protected web player request, and tests both video-bound and session-bound GVS PO tokens. MWEB and YouTube Music web candidates are skipped if no GVS token minted; other anonymous InnerTube client contexts remain as compatibility fallbacks. HLS sources are validated with a normal manifest request plus later timeline media, while progressive MP4/AAC sources are checked at both the beginning and end before bounded-range streaming through an `AVAssetResourceLoader`. All processing stays on the phone.

When playback selects a song, the app requests timed lyrics from [LRCLIB](https://lrclib.net) in the background so they are ready before the lyrics view opens. Current-track lookup and queue lyrics warming continue while background audio is active, alongside persistent song caching. The automatic lookup uses one focused query with the song title and artist. If catalog metadata has no duration, lookup waits for the authoritative playback duration instead of caching an immediate miss; a materially corrected playback duration also replaces an earlier negative result. Queue-prefetch misses remain provisional and cannot suppress the foreground lookup. If the focused request completes without a match or fails, the lyrics view offers Try Broader Search. That user-initiated search skips the focused request and expands to bounded fallbacks for presentation/version labels, safe `Artist - Song` and `Song - Artist` video titles, quoted artist/title forms, individual artist credits, bilingual or romanized artist names, album metadata, LRCLIB free-text keywords, and title-only results. It presents at most four synced candidates with LRCLIB's title and artist plus one lyric line that follows playback; no candidate is used until the listener chooses it. The chosen LRCLIB record is remembered on device for that YouTube track, reused by queue warming, and can be replaced with Change Lyrics. Each network attempt has a hard wall-clock timeout sized for LRCLIB's normal response latency; transient failures retry the same query once, and background queue warming pauses briefly during an outage while foreground search remains available. An artist-alias fallback requires an exact or safely stripped title, a near-exact duration, and either a matching album or one unambiguous cross-script artist result; direct artist matches always win. Exact title-and-artist results permit modest catalog-duration drift, while stripped-title and alias matches keep tighter duration gates. The app prefers Lyricsfile word timing, falls back to line-synced LRC, fingerprints cached results by lookup metadata, and never displays plain/static lyrics.

Automix explicitly requests YouTube Music's song radio (`RDAMVM` plus the chosen song ID), so an album's Up Next queue cannot silently substitute for related songs. It keeps the opaque radio continuation inside the on-device bridge and exposes only an anonymous session ID to Swift. Queue refills always return to the stable explicit seed if the bridge restarts instead of using the last generated song as a new seed. A local selector combines the live native radio rank with recent listening history, sequence constraints, and time-decayed play habits. Artist variety applies within a relevance-qualified pool: spacing cannot pull a weak tail recommendation ahead of a much closer match, and artist names bridge missing IDs when checking repetitions. The same quality cutoff is used in production and selector tests, with confidence decreasing across continuations. Lifetime view totals are not treated as current popularity. One skip remains weak evidence; repeated skips or removals accumulate, failures decay quickly, and passive generated plays have deliberately low influence.

This follows documented principles from [Pandora's song-seeded stations](https://help.pandora.com/s/article/Create-a-Station-1519949296261?language=en_US) and [Spotify's relevance-aware diversification research](https://research.atspotify.com/2021/3/shifting-consumption-towards-diverse-content-via-reinforcement-learning). The native song-radio request follows [ytmusicapi's documented radio behavior](https://ytmusicapi.readthedocs.io/en/stable/faq.html#how-can-i-get-the-radio-playlist-for-a-song-video-playlist-or-album). The app relies on YouTube's track-level recommendations for musical similarity; artist identity alone is not a genre signal, and the local selector does not have audio embeddings or genre labels. Local thresholds are heuristics, not a reproduction of another service's proprietary model.

## Important limitations

YouTube.js accesses YouTube's unofficial InnerTube API. YouTube can change the API or playback requirements without notice, which may require updating YouTube.js or the bridge. You are responsible for complying with YouTube's Terms of Service, content-owner rights, and Apple's App Review Guidelines. An app that enables background audio from YouTube may not be accepted by the App Store.

Lyrics availability depends on LRCLIB's community database and service. Track metadata is sent to LRCLIB for matching. LRCLIB's software license does not grant rights to the lyric text itself; review lyric licensing before distributing the app commercially.

With **Settings → Storage → Cache Songs** enabled (the default), songs begin caching when played or preloaded by autoplay. Turning it off stops saving new audio, including pending downloads, while playback and short startup buffering continue. The preference is saved on this device. Previously cached songs remain available for playback and can be removed from Cached Songs. Completed audio and playback metadata survive queue changes, app restarts, and signed stream URL expiry; repeat playback uses local media before contacting YouTube. Progressive playback and preloading share byte requests, while HLS fallbacks use native background downloads. Entries are kept separately for each audio-quality setting. Unfinished or failed downloads are not offered as complete cached songs. The operating system may reclaim cached media when storage is low; uncached songs, search, recommendations, and lyrics still require network access. Proof-of-Origin enforcement and supported playback clients can change without notice.

The Apple TV companion depends on the iPhone app's process. Active background audio keeps the connection service available, but iOS may suspend the app after playback has been paused in the background for a while. If that happens—or if the iPhone app was force-quit—reopen it before reconnecting from Apple TV.

### Manage cached songs

Open **Settings → Storage → Cached Songs** on iPhone/iPad, or **Settings → Storage → Manage…** on Mac. The screen shows total disk space used and a searchable song list with each song's storage size. Sort by largest first or title, remove a song (including all its saved qualities), or clear all cached songs. On iOS, swipe a song to remove it; on Mac, use its trash button.

Storage totals include allocated audio files, song metadata, HLS packages, and HLS downloads in progress when the system reports their locations. Removing a song that is still in use keeps its file until playback releases it; that space remains in the total and is labeled. Removing songs prevents older preloads from immediately saving them again. A later play can cache them again. Older cache entries use titles from the local queue, favorites, or listening history where available, with song IDs as a fallback.

## Verification

Run the offline persistent-cache and shared-download tests on macOS (including native AAC decoding, without a Simulator or audio output):

```sh
sh scripts/test-playback-cache.sh
```

Run the standalone DSP checks and, on macOS, the offline native audio-tap integration test (neither plays audio):

```sh
sh scripts/test-equalizer-dsp.sh
sh scripts/test-equalizer-audio-tap.sh
```

The native XCTest suite includes output-profile persistence, transactional preview, route changes, and compatible-stream ordering. Physical Bluetooth, USB/wired, and AirPlay outputs should also be checked for audible adjustment, reconnection, background playback, and track transitions.

Run the deterministic bridge unit checks used by GitHub Actions:

```sh
npm test
```

Run the mocked stateful-radio tests, including native continuation, raw fallback, stable-seed restart, expiry, exclusions, and rank/depth tracking:

```sh
npm run test:automix
```

Run the native Automix selection regressions on macOS, without launching a Simulator:

```sh
sh scripts/test-automix-selection.sh
```

Run a live song-and-artist search through the same request reconstruction used by the app bridge:

```sh
npm run test:search
```

This command requires internet access and fails if the InnerTube search request loses its JSON body or content-type header.

Test the production attestation flow and audio resolution across supported playback clients, including later HLS media and exact beginning/end progressive ranges:

```sh
npm run test:stream -- VIDEO_ID
```

The harness reports `playback-passed-po-unverified` when fallback playback succeeds but Node cannot reproduce the production `WKWebView` BotGuard signals. Set `INNERTUBE_MUSIC_REQUIRE_PO=1` when a run must fail unless PO minting itself is verified; the definitive PO check remains an on-device run.

Compile the native app without signing using:

```sh
xcodebuild -project InnerTubeMusic.xcodeproj \
  -scheme InnerTubeMusic \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ./DerivedData \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

Compile the Apple TV companion with:

```sh
xcodebuild -project InnerTubeMusic.xcodeproj \
  -scheme InnerTubeMusicTV \
  -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath ./DerivedData-tvOS \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

Compile the standalone Mac app with:

```sh
xcodebuild -project InnerTubeMusic.xcodeproj \
  -scheme InnerTubeMusicMac \
  -destination 'generic/platform=macOS' \
  -derivedDataPath /tmp/innertube-music-mac-derived \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

Run the synced-lyrics parser and fallback tests on an installed simulator using:

```sh
xcodebuild -project InnerTubeMusic.xcodeproj \
  -scheme InnerTubeMusic \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro' test
```
