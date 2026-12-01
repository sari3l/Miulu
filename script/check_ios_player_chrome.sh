#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-ios-player-chrome.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library \
  "$project_root/Miulu/Features/Player/Controls/IOSPlaybackChromeState.swift" \
  "$project_root/Miulu/Features/Player/Controls/IOSPlayerDismissalPolicy.swift" \
  "$project_root/script/check_ios_player_chrome.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
