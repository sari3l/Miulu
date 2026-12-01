#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/miulu-unlock-failure-playback.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT

xcrun swiftc \
    -parse-as-library \
    "$project_root/Miulu/Playback/UnlockFailurePlaybackPolicy.swift" \
    "$project_root/script/check_unlock_failure_playback.swift" \
    -o "$temporary_directory/check-unlock-failure-playback"

"$temporary_directory/check-unlock-failure-playback"
