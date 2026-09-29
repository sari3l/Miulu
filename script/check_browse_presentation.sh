#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-browse-presentation.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^protocol MusicPublicPlaylistSourceService/,$d' "$project_root/elk/Services/SearchBrowseService.swift" > "$probe_dir/SearchBrowseService.swift"
xcrun swiftc -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$probe_dir/SearchBrowseService.swift" \
    "$project_root/elk/Services/SearchBrowseDirectory.swift" \
    "$project_root/elk/Features/Radio/RadioContentStore.swift" \
    "$project_root/script/check_browse_presentation.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
