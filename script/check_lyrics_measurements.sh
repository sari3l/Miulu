#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-lyrics-measurements.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library \
  "$project_root/elk/Lyrics/LyricsModels.swift" \
  "$project_root/elk/Features/Lyrics/Views/LyricsRowMeasurements.swift" \
  "$project_root/script/check_lyrics_measurements.swift" -o "$probe_dir/check"
"$probe_dir/check"
