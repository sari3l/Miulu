#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-unlock-transport.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library -strict-concurrency=complete \
    "$project_root/elk/Services/Unlock/PyncmdClient.swift" \
    "$project_root/elk/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/elk/Playback/UnblockService.swift" \
    "$project_root/script/check_unlock_transport.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe"
