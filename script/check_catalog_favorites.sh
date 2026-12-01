#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${MIULU_FAVORITE_PROBE_DIR:-}" ]]; then
    probe_dir="$MIULU_FAVORITE_PROBE_DIR"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-catalog-favorites.XXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
fi
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^struct BestSearchResultCard: View/,$d' "$project_root/Miulu/Features/Search/Results/SearchBestResult.swift" > "$probe_dir/BestResult.swift"
source_files=(
    "$project_root/Miulu/Models/MusicModels.swift"
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift"
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift"
    "$project_root/Miulu/Models/MusicDisplayText.swift"
    "$project_root/Miulu/Models/LocalLibraryRecords.swift"
    "$project_root/Miulu/Services/MusicSourceService.swift"
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift"
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift"
    "$project_root/Miulu/Library/LocalLibraryIdentityStore.swift"
    "$project_root/Miulu/Library/LocalEntityStore.swift"
    "$project_root/Miulu/Library/LocalEntityEngine.swift"
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift"
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift"
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift"
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift"
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift"
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift"
    "$project_root/Miulu/Library/LibraryReadStore.swift"
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift"
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift"
    "$project_root/Miulu/Library/LibraryBrowseCache.swift"
    "$project_root/Miulu/Library/RecentPlaybackHistory.swift"
    "$project_root/Miulu/Data/CatalogSearchImporter.swift"
    "$project_root/Miulu/Library/AccountPlaylistImporter.swift"
    "$project_root/Miulu/Library/LibraryPersistence.swift"
    "$project_root/Miulu/Library/LibraryCollectionStore.swift"
    "$project_root/Miulu/Library/CatalogFavoriteStore.swift"
    "$project_root/Miulu/Library/LibraryCommitTicket.swift"
    "$project_root/Miulu/Library/LibraryWriteHooks.swift"
    "$project_root/Miulu/Library/BackgroundLibraryWriter.swift"
    "$project_root/Miulu/Library/LibraryReceiptHydrator.swift"
    "$project_root/Miulu/Library/PlaylistCardPresentation.swift"
    "$project_root/Miulu/Features/Search/Results/PlaylistSearchSnapshot.swift"
    "$project_root/Miulu/Features/Search/Results/CatalogLibraryMetadata.swift"
    "$project_root/Miulu/Features/Search/Results/CatalogLibraryMetadataPresentation.swift"
    "$project_root/Miulu/Features/Search/Results/SearchTextRelevance.swift"
    "$project_root/script/check_catalog_favorites.swift"
)
for source_file in "${source_files[@]}"; do
    cp "$source_file" "$probe_dir/$(basename "$source_file")"
done
if [[ -n "${MIULU_FAVORITE_MAIN_SOURCE:-}" ]]; then
    cp "$MIULU_FAVORITE_MAIN_SOURCE" "$probe_dir/check_catalog_favorites.swift"
fi
python3 - "$probe_dir" <<'PY_MANIFEST'
from pathlib import Path
import sys,json,hashlib
root=Path(sys.argv[1])
(root/'source-sha256.json').write_text(json.dumps({p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in root.glob('*.swift')},indent=2))
PY_MANIFEST
xcrun swiftc -O -whole-module-optimization -parse-as-library -swift-version 6 -strict-concurrency=complete \
    "$probe_dir/"*.swift -o "$probe_dir/probe"
if [[ "${MIULU_FAVORITE_BUILD_ONLY:-0}" != "1" ]]; then
    "$probe_dir/probe" "$@"
fi
