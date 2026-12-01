#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-live-lyrics.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
    "$project_root/Shared/LyricsActivityAttributes.swift" \
    "$project_root/Miulu/Lyrics/LyricsModels.swift" \
    "$project_root/Miulu/Lyrics/LiveLyricsSnapshot.swift" \
    "$project_root/script/check_live_lyrics.swift" -o "$probe_dir/check"
"$probe_dir/check"
