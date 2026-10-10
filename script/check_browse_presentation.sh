#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-browse-presentation.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
probe_manifest="$project_root/.build/database-deletion-layer/cache-validation/browse/browse-presentation.inputs.sha256"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^protocol MusicPublicPlaylistSourceService/,$d' "$project_root/elk/Services/SearchBrowseService.swift" > "$probe_dir/SearchBrowseService.swift"
compile_browse_probe "$project_root/elk/Library/LibraryReceiptHydrator.swift" \
    -default-isolation MainActor "$project_root/script/support/BrowseDTOFixture.swift" \
    "$project_root/elk/Library/LibraryBrowsePresentation.swift" \
    "$project_root/elk/Library/LibraryBrowseCache.swift" \
    -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/LocalEntityEngine.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/elk/Library/LibraryWriteReceipt.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/elk/Library/LibraryBrowseIndex.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$probe_dir/SearchBrowseService.swift" \
    "$project_root/elk/Services/Artwork/ArtworkRequestGate.swift" \
    "$project_root/elk/Services/SearchBrowseDirectory.swift" \
    "$project_root/elk/Features/Radio/RadioContentStore.swift" \
    "$project_root/script/check_browse_presentation.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
