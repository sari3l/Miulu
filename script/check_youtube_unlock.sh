#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-youtube-unlock.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT

if [[ $# -gt 1 || ($# -eq 1 && "$1" != "--live") ]]; then
    echo "usage: $0 [--live]" >&2
    exit 2
fi

xcrun swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    "$project_root/Miulu/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/Miulu/Services/Unlock/PyncmdClient.swift" \
    "$project_root/Miulu/Playback/UnblockService.swift" \
    "$project_root/experiments/youtube-unlock/Probe.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe" "$@"
