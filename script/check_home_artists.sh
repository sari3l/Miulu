#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-home-artists.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
compile_browse_probe -swift-version 6 -strict-concurrency=complete -default-isolation MainActor -parse-as-library \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/MusicSourceService.swift" \
    "$project_root/Miulu/Features/Home/Discovery/HomeArtistContent.swift" \
    "$project_root/Miulu/Features/Home/Discovery/HomeArtistProfileSnapshot.swift" \
    "$project_root/script/check_home_artists.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
