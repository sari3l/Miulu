#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-lyrics-follow.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library \
  "$project_root/Miulu/Features/Lyrics/Views/LyricsScrollFollowState.swift" \
  "$project_root/Miulu/Features/Lyrics/Views/LyricsScrollWave.swift" \
  "$project_root/script/check_lyrics_follow.swift" -o "$probe_dir/check"
"$probe_dir/check"
