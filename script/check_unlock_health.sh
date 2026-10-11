#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-unlock-health.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    "$project_root/elk/Services/Unlock/PyncmdClient.swift" \
    "$project_root/elk/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/elk/Playback/UnblockService.swift" \
    "$project_root/elk/Services/Unlock/UnlockChannelHealth.swift" \
    "$project_root/elk/Services/Unlock/UnlockChannelStore.swift" \
    "$project_root/elk/Services/MusicExperimentStore.swift" \
    "$project_root/script/check_unlock_health.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
