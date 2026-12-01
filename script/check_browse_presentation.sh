#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-browse-presentation.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
probe_manifest="$project_root/.build/database-deletion-layer/cache-validation/browse/browse-presentation.inputs.sha256"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^protocol MusicPublicPlaylistSourceService/,$d' "$project_root/Miulu/Services/SearchBrowseService.swift" > "$probe_dir/SearchBrowseService.swift"
compile_browse_probe "$project_root/Miulu/Library/LibraryReceiptHydrator.swift" \
    -default-isolation MainActor "$project_root/script/support/BrowseDTOFixture.swift" \
    "$project_root/Miulu/Library/LibraryBrowsePresentation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseCache.swift" \
    -parse-as-library \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/MusicSourceService.swift" \
    "$probe_dir/SearchBrowseService.swift" \
    "$project_root/Miulu/Services/Artwork/ArtworkRequestGate.swift" \
    "$project_root/Miulu/Services/SearchBrowseDirectory.swift" \
    "$project_root/Miulu/Features/Radio/RadioContentStore.swift" \
    "$project_root/script/check_browse_presentation.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
