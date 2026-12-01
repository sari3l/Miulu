#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-unlock-transport.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library -strict-concurrency=complete \
    "$project_root/Miulu/Services/Unlock/PyncmdClient.swift" \
    "$project_root/Miulu/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/Miulu/Playback/UnblockService.swift" \
    "$project_root/script/check_unlock_transport.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe"
