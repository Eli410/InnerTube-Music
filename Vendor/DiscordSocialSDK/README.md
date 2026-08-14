# Discord Social SDK

Discord distributes this proprietary dependency through each application's
Developer Portal. It is intentionally not committed to this repository.

To enable Discord integration, copy these items from the iOS SDK archive here:

```text
Vendor/DiscordSocialSDK/
├── License-Notices.txt
└── discord_partner_sdk.xcframework/
    ├── Info.plist
    └── ...device and simulator slices...
```

Then run `ENABLE_DISCORD_SDK=1 npm run generate:xcode`. The generation script
validates that both arm64 iOS device and simulator slices contain a framework
binary and `discordpp.h`, and that the license notice is nonempty. Opt-in
generation fails with setup guidance when validation fails. Plain
`npm run generate:xcode` deterministically generates the portable build with
Discord disabled.
