# MB Music Player

A native SwiftUI music player that searches YouTube Music and resolves audio streams entirely on the device with [YouTube.js](https://github.com/LuanRT/YouTube.js). No application backend or API key is required.

## What is included

- YouTube Music song search
- Native `AVPlayer` audio playback
- Queue navigation, seeking, mini player, and full now-playing screen
- Background audio and lock-screen/Control Center controls
- Local favorites stored with `UserDefaults`
- On-device JavaScript bridge using a hidden `WKWebView`
- Native `URLSession` transport for YouTube.js requests

## Open and run

Requirements: Xcode 26+, Node.js, npm, and XcodeGen.

```sh
npm install
npm run build:bridge
xcodegen generate
open MBMusicPlayer.xcodeproj
```

Select your signing team in the MBMusicPlayer target, choose an iOS 17+ device or simulator, and run.

If `WebBridge/index.js` or the YouTube.js version changes, run `npm run build:bridge` again. The generated `MBMusicPlayer/Resources/youtube-bridge.js` is committed so Xcode users do not need Node for an ordinary build.

## Architecture

The SwiftUI interface calls `YouTubeService`, which invokes a bundled YouTube.js module inside `WKWebView`. Because WebKit page requests are restricted by browser CORS rules, the bridge forwards fetch requests to native `URLSession` through script messages. The selected MP4/AAC stream is downloaded with native `URLSession`, validated, stored in a short-lived temporary file, and then played locally by `AVPlayer`. This avoids AVFoundation's unreliable direct handling of signed, extensionless media URLs. All processing stays on the phone.

## Important limitations

YouTube.js accesses YouTube's unofficial InnerTube API. YouTube can change the API or playback requirements without notice, which may require updating YouTube.js or the bridge. You are responsible for complying with YouTube's Terms of Service, content-owner rights, and Apple's App Review Guidelines. An app that enables background audio from YouTube may not be accepted by the App Store.

Playback begins after the audio file has downloaded. The temporary file is removed when the track changes or the app exits; it is not an offline media cache.

## Verification

Run a live search through the same request reconstruction used by the app bridge:

```sh
npm run test:search
```

This command requires internet access and fails if the InnerTube search request loses its JSON body or content-type header.

Test audio stream resolution across supported playback clients:

```sh
npm run test:stream -- VIDEO_ID
```

Compile the native app without signing using:

```sh
xcodebuild -project MBMusicPlayer.xcodeproj \
  -scheme MBMusicPlayer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ./DerivedData \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```
