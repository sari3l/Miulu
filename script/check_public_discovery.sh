#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-public-discovery.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
xcrun swiftc -parse-as-library \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/MusicSourceService.swift" \
    "$project_root/Miulu/Features/Browse/MusicDiscoveryStore.swift" \
    "$project_root/Miulu/Features/Browse/MusicDiscoveryTheme.swift" \
    "$project_root/Miulu/Features/Home/Discovery/HomeListeningQueue.swift" \
    "$project_root/Miulu/Features/Home/Discovery/HomeEditorialContent.swift" \
    "$project_root/script/check_public_discovery.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
