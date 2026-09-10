#!/bin/sh
set -eu

equalizer_repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
equalizer_build=$(mktemp -d "${TMPDIR:-/tmp}/innertube-equalizer-tests.XXXXXX")
trap 'rm -rf "$equalizer_build"' EXIT HUP INT TERM

"${CXX:-clang++}" -std=c++20 -O2 -Wall -Wextra -Werror -pthread \
    -I "$equalizer_repo/InnerTubeMusic/Audio" \
    "$equalizer_repo/InnerTubeMusic/Audio/EqualizerDSP.cpp" \
    "$equalizer_repo/scripts/test-equalizer-dsp.cpp" \
    -o "$equalizer_build/test-equalizer-dsp"
"$equalizer_build/test-equalizer-dsp"
