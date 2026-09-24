#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/elk-qq-unlock.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT

xcrun swiftc \
    -parse-as-library \
    "$project_root/elk/Services/Unlock/PyncmdClient.swift" \
    "$project_root/elk/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/elk/Playback/UnblockService.swift" \
    "$project_root/elk/Playback/QQPlaybackFallbackPolicy.swift" \
    "$project_root/script/check_qq_unlock_fallback.swift" \
    -o "$temporary_directory/check-qq-unlock"

"$temporary_directory/check-qq-unlock" "$@"
