#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/miulu-qq-unlock.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT

xcrun swiftc \
    -parse-as-library \
    "$project_root/Miulu/Services/Unlock/PyncmdClient.swift" \
    "$project_root/Miulu/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/Miulu/Playback/UnblockService.swift" \
    "$project_root/Miulu/Playback/QQPlaybackFallbackPolicy.swift" \
    "$project_root/script/check_qq_unlock_fallback.swift" \
    -o "$temporary_directory/check-qq-unlock"

"$temporary_directory/check-qq-unlock" "$@"
