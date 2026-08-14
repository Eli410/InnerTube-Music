#!/bin/sh

set -eu

# Discord ships this release XCFramework without a dSYM. Generate a
# UUID-matching bundle from its exported symbols until a vendor dSYM is available.
if [ "${CONFIGURATION:-}" != "Release" ]; then
  exit 0
fi

discord_binary="${SRCROOT}/Vendor/DiscordSocialSDK/discord_partner_sdk.xcframework/ios-arm64/discord_partner_sdk.framework/discord_partner_sdk"
discord_dsym="${DWARF_DSYM_FOLDER_PATH}/discord_partner_sdk.framework.dSYM"

if [ ! -f "${discord_binary}" ]; then
  echo "error: Discord release framework binary not found at ${discord_binary}" >&2
  exit 1
fi

mkdir -p "${DWARF_DSYM_FOLDER_PATH}"
xcrun dsymutil "${discord_binary}" -o "${discord_dsym}"

binary_uuid="$(dwarfdump --uuid "${discord_binary}" | awk 'NR == 1 { print $2 }')"
dsym_uuid="$(dwarfdump --uuid "${discord_dsym}" | awk 'NR == 1 { print $2 }')"

if [ -z "${binary_uuid}" ] || [ "${binary_uuid}" != "${dsym_uuid}" ]; then
  echo "error: Generated Discord dSYM UUID does not match the embedded framework" >&2
  exit 1
fi
