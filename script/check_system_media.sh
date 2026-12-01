#!/usr/bin/env bash
set -euo pipefail
if [ "$#" -ne 1 ]; then
  echo 'Usage: bash script/check_system_media.sh <booted simulator UUID>' >&2
  exit 2
fi
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-system-media.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sdk_path="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 \
  -default-isolation MainActor -D MIULU_SYSTEM_MEDIA_TEST \
  -target "$(uname -m)-apple-ios26.5-simulator" -sdk "$sdk_path" \
  "$project_root/Miulu/Playback/SystemMediaControls.swift" \
  "$project_root/Miulu/Playback/NowPlayingArtworkLoader.swift" \
  "$project_root/Miulu/Playback/SystemMediaSuggestions.swift" \
  "$project_root/script/check_system_media.swift" -o "$probe_dir/check"
xcrun simctl spawn "$1" "$probe_dir/check"
