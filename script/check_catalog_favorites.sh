#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-catalog-favorites.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/CatalogSnapshots.swift"
xcrun swiftc -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$probe_dir/CatalogSnapshots.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Data/CatalogSearchImporter.swift" \
    "$project_root/elk/Library/CatalogFavoriteStore.swift" \
    "$project_root/script/check_catalog_favorites.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe"
