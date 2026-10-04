#!/bin/sh
set -eu

automix_repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
automix_build=$(mktemp -d "${TMPDIR:-/tmp}/innertube-automix-tests.XXXXXX")
trap 'rm -rf "$automix_build"' EXIT HUP INT TERM

# Exercise the app's real selector and XCTest suite on macOS without an app
# host, signing, or an iOS Simulator. Keep the package and its caches temporary.
mkdir -p "$automix_build/Sources/InnerTubeMusic" "$automix_build/Tests/InnerTubeMusicTests"
cp "$automix_repo/InnerTubeMusic/Models/Track.swift" \
    "$automix_repo/InnerTubeMusic/Models/AutomixSelection.swift" \
    "$automix_build/Sources/InnerTubeMusic/"
cp "$automix_repo/InnerTubeMusicTests/AutomixSelectionTests.swift" \
    "$automix_build/Tests/InnerTubeMusicTests/"

cat > "$automix_build/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AutomixSelectionTests",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "InnerTubeMusic"),
        .testTarget(name: "InnerTubeMusicTests", dependencies: ["InnerTubeMusic"])
    ]
)
SWIFT

CLANG_MODULE_CACHE_PATH="$automix_build/module-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$automix_build/module-cache" \
xcrun swift test \
    --package-path "$automix_build" \
    --cache-path "$automix_build/cache" \
    --config-path "$automix_build/config" \
    --security-path "$automix_build/security" \
    --scratch-path "$automix_build/build" \
    "$@"
