#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/miulu-netease-unlock.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT

xcrun swiftc \
    -parse-as-library \
    "$project_root/Miulu/Services/Netease/NeteasePlaybackAvailabilityPolicy.swift" \
    "$project_root/Miulu/Services/Netease/NeteasePlaybackResponse.swift" \
    "$project_root/script/check_netease_unlock_fallback.swift" \
    -o "$temporary_directory/check-netease-unlock"

"$temporary_directory/check-netease-unlock"
