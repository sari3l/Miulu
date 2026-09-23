#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-entities.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
xcrun swiftc -parse-as-library -module-name EntityProbe \
    "$project_root/script/fixtures/library-v2/MusicModels.swift" \
    "$project_root/script/fixtures/library-v2/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" "$probe_dir/Snapshots.swift" \
    "$project_root/script/fixtures/library-v2/CreateStore.swift" -o "$probe_dir/legacy"
"$probe_dir/legacy" "$probe_dir/library.store"
xcrun swiftc -parse-as-library -module-name EntityProbe \
    "$project_root/elk/Models/MusicModels.swift" "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Services/Storage/CatalogResponseCache.swift" \
    "$project_root/elk/Data/CatalogSearchImporter.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/RecentPlaybackHistory.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/script/check_entity_persistence.swift" -o "$probe_dir/probe"
"$probe_dir/probe" "$probe_dir/library.store"
"$probe_dir/probe" "$probe_dir/library.store" --reopen
