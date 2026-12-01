#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-lyrics-measurements.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library \
  "$project_root/Miulu/Lyrics/LyricsModels.swift" \
  "$project_root/Miulu/Features/Lyrics/Views/LyricsRowMeasurements.swift" \
  "$project_root/script/check_lyrics_measurements.swift" -o "$probe_dir/check"
"$probe_dir/check"
