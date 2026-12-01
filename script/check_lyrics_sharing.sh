#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-lyrics-share.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 \
  "$project_root/Miulu/Lyrics/LyricsModels.swift" \
  "$project_root/Miulu/Sharing/LyricsShareSelection.swift" \
  "$project_root/Miulu/Sharing/MusicContentLink.swift" \
  "$project_root/script/check_lyrics_sharing.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
