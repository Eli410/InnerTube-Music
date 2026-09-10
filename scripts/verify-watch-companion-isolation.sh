#!/bin/sh

set -eu

watch_source="$SRCROOT/InnerTubeMusicWatch"
protocol_source="$SRCROOT/InnerTubeMusicShared/WatchCompanionProtocol.swift"
forbidden='URLSession|URLRequest|AsyncImage[[:space:]]*\(|WKWebView|import[[:space:]]+(Network|WebKit|CloudKit)|YouTubeService|https?://'

if /usr/bin/grep -R -n -E --include='*.swift' "$forbidden" \
    "$watch_source" "$protocol_source"; then
    echo "error: The Apple Watch target must remain a phone-only remote with no external network client."
    exit 1
fi
