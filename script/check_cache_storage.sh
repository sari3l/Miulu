#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-cache-storage.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library \
    "$project_root/Miulu/Services/Storage/MiuluCacheStorage.swift" \
    "$project_root/script/check_cache_storage.swift" -o "$probe_dir/check"
"$probe_dir/check"
