#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${ELK_PLAYLIST_PROBE_DIR:-}" ]]; then
    probe_dir="$ELK_PLAYLIST_PROBE_DIR"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-account-playlists.XXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
fi
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^struct BestSearchResultCard: View/,$d' "$project_root/elk/Features/Search/Results/SearchBestResult.swift" > "$probe_dir/BestResult.swift"
source_files=(
    "$project_root/elk/Models/MusicModels.swift"
    "$project_root/elk/Library/LibraryReadSnapshot.swift"
    "$project_root/elk/Models/LibraryIdentityAlias.swift"
    "$project_root/elk/Models/MusicDisplayText.swift"
    "$project_root/elk/Models/LocalLibraryRecords.swift"
    "$project_root/elk/Services/MusicSourceService.swift"
    "$project_root/elk/Services/AppleMusic/AppleMusicLibraryTransport.swift"
    "$project_root/elk/Services/AppleMusic/AppleMusicLibraryClient.swift"
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift"
    "$project_root/elk/Library/UnifiedRecordingStore.swift"
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift"
    "$project_root/elk/Library/LocalEntityStore.swift"
    "$project_root/elk/Library/LocalEntityEngine.swift"
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift"
    "$project_root/elk/Library/LibraryWriteReceipt.swift"
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift"
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift"
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift"
    "$project_root/elk/Features/Catalog/RelatedArtistDerivation.swift"
    "$project_root/elk/Library/LibraryReadStore.swift"
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift"
    "$project_root/elk/Library/LibraryBrowseIndex.swift"
    "$project_root/elk/Library/LibraryBrowseCache.swift"
    "$project_root/elk/Library/RecentPlaybackHistory.swift"
    "$project_root/elk/Data/CatalogSearchImporter.swift"
    "$project_root/elk/Library/AccountPlaylistImporter.swift"
    "$project_root/elk/Library/LibraryPersistence.swift"
    "$project_root/elk/Library/LibraryCollectionStore.swift"
    "$project_root/elk/Library/LibraryCommitTicket.swift"
    "$project_root/elk/Library/LibraryWriteHooks.swift"
    "$project_root/elk/Library/BackgroundLibraryWriter.swift"
    "$project_root/elk/Library/LibraryReceiptHydrator.swift"
    "$project_root/elk/Library/PlaylistCardPresentation.swift"
    "$project_root/elk/Features/Search/Results/PlaylistSearchSnapshot.swift"
    "$project_root/elk/Features/Search/Results/CatalogLibraryMetadata.swift"
    "$project_root/elk/Features/Search/Results/CatalogLibraryMetadataPresentation.swift"
    "$project_root/elk/Features/Search/Results/SearchTextRelevance.swift"
    "$project_root/script/check_account_playlists.swift"
    "$project_root/script/check_local_playlist_creation.swift"
    "$project_root/script/check_apple_music_library.swift"
)
for source_file in "${source_files[@]}"; do
    cp "$source_file" "$probe_dir/$(basename "$source_file")"
done
if [[ -n "${ELK_PLAYLIST_EXTRA_SOURCE:-}" ]]; then
    cp "$ELK_PLAYLIST_EXTRA_SOURCE" "$probe_dir/$(basename "$ELK_PLAYLIST_EXTRA_SOURCE")"
fi
if [[ -n "${ELK_PLAYLIST_MAIN_SOURCE:-}" ]]; then
    cp "$ELK_PLAYLIST_MAIN_SOURCE" "$probe_dir/check_account_playlists.swift"
fi
python3 - "$probe_dir" <<'PY_MANIFEST'
from pathlib import Path
import sys,json,hashlib
root=Path(sys.argv[1])
(root/'source-sha256.json').write_text(json.dumps({p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in root.glob('*.swift')},indent=2))
PY_MANIFEST
swift_options=(-O -whole-module-optimization -parse-as-library -swift-version 6 -strict-concurrency=complete)
if [[ "${ELK_PLAYLIST_APP_FLAGS:-0}" == "1" ]]; then
    swift_options=(-O -whole-module-optimization -g -parse-as-library -swift-version 5 -strict-concurrency=complete
        -default-isolation MainActor -warnings-as-errors
        -enable-upcoming-feature DisableOutwardActorInference
        -enable-upcoming-feature GlobalActorIsolatedTypesUsability
        -enable-upcoming-feature InferIsolatedConformances
        -enable-upcoming-feature InferSendableFromCaptures
        -enable-upcoming-feature NonisolatedNonsendingByDefault
        -enable-upcoming-feature MemberImportVisibility)
fi
xcrun swiftc "${swift_options[@]}" "$probe_dir/"*.swift -o "$probe_dir/probe"
if [[ "${ELK_PLAYLIST_BUILD_ONLY:-0}" != "1" ]]; then
    "$probe_dir/probe" "$@"
fi
