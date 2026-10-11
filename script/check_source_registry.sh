#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-registry.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
xcrun swiftc -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$project_root/elk/Services/MusicExperimentStore.swift" \
    "$project_root/script/check_source_registry.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
