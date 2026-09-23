#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-unified-catalog.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed -n '/^nonisolated struct MusicCatalogPage</,/^nonisolated struct MusicArtistContent:/p' "$project_root/elk/Services/MusicSourceService.swift" | sed '$d' > "$probe_dir/Pages.swift"
xcrun swiftc -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Library/RecentPlaybackHistory.swift" \
    "$project_root/elk/Library/ArtistCollaborationGraph.swift" \
    "$project_root/elk/Library/ArtistCollaborationStore.swift" \
    "$project_root/elk/Features/Catalog/ArtistCollaborationsState.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/Pages.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Services/Artwork/ArtistHeroArtworkResolver.swift" \
    "$project_root/elk/Data/CatalogSearchImporter.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistItem.swift" \
    "$project_root/script/check_artist_collaborations.swift" \
    "$project_root/script/check_unified_catalog.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
