#!/bin/sh
set -eu

cache_repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cache_build=$(mktemp -d "${TMPDIR:-/tmp}/innertube-cache-tests.XXXXXX")
trap 'rm -rf "$cache_build"' EXIT HUP INT TERM

xcrun swiftc -parse-as-library -swift-version 5 \
    -module-cache-path "$cache_build/module-cache" \
    "$cache_repo/InnerTubeMusic/Services/ProgressiveMediaResourceLoader.swift" \
    "$cache_repo/InnerTubeMusic/Services/PlaybackMediaCache.swift" \
    "$cache_repo/scripts/test-playback-cache.swift" \
    -framework AVFoundation -o "$cache_build/test-playback-cache"
"$cache_build/test-playback-cache"
