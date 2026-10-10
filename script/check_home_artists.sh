#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-home-artists.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
compile_browse_probe -swift-version 6 -strict-concurrency=complete -default-isolation MainActor -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$project_root/elk/Features/Home/Discovery/HomeArtistContent.swift" \
    "$project_root/elk/Features/Home/Discovery/HomeArtistProfileSnapshot.swift" \
    "$project_root/script/check_home_artists.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
