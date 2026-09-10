#!/bin/sh
set -eu

equalizer_repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
equalizer_build=$(mktemp -d "${TMPDIR:-/tmp}/innertube-equalizer-tap-tests.XXXXXX")
trap 'rm -rf "$equalizer_build"' EXIT HUP INT TERM

xcrun clang++ -std=c++20 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 \
    -c "$equalizer_repo/InnerTubeMusic/Audio/EqualizerDSP.cpp" -o "$equalizer_build/dsp.o"
xcrun clang++ -std=c++20 -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.0 \
    -c "$equalizer_repo/InnerTubeMusic/Audio/EqualizerAudioProcessor.mm" -o "$equalizer_build/tap.o"
xcrun swiftc -parse-as-library \
    -module-cache-path "$equalizer_build/module-cache" \
    -import-objc-header "$equalizer_repo/InnerTubeMusic/Audio/EqualizerAudioProcessor.h" \
    "$equalizer_repo/scripts/test-equalizer-audio-tap.swift" \
    "$equalizer_build/dsp.o" "$equalizer_build/tap.o" -lc++ \
    -framework AVFoundation -framework AudioToolbox -framework MediaToolbox \
    -o "$equalizer_build/test-equalizer-audio-tap"
"$equalizer_build/test-equalizer-audio-tap"
