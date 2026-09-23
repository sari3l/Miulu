#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-now-playing-artwork.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library \
    "$project_root/elk/Playback/NowPlayingArtworkLoader.swift" \
    "$project_root/script/check_now_playing_artwork.swift" \
    -o "$probe_dir/check-artwork"
"$probe_dir/check-artwork"
