#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${ELK_ENGINE_VALIDATION_DIR:-}" ]]; then
    probe_dir="$ELK_ENGINE_VALIDATION_DIR/unified_catalog"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-unified_catalog.XXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
fi
# Freeze only the declared source dependencies so concurrent UI work cannot
# invalidate compiler inputs. The hash manifest identifies the exact revision.
python3 - "$project_root" "$probe_dir" "$0" <<'PYFREEZE'
from pathlib import Path
import re,sys,shutil,hashlib,json
root,out,script=map(Path,sys.argv[1:])
paths=set(re.findall(r'\$project_root/([^"}\n]+\.swift)',script.read_text()))
for name in paths:
    source=root/name; target=out/'source'/name
    target.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(source,target)
(out/'source-sha256.json').write_text(json.dumps({name:hashlib.sha256((root/name).read_bytes()).hexdigest() for name in sorted(paths)},indent=2))
PYFREEZE
project_root="$probe_dir/source"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed -n '/^nonisolated struct MusicCatalogPage</,/^nonisolated struct MusicArtistContent:/p' "$project_root/elk/Services/MusicSourceService.swift" | sed '$d' > "$probe_dir/Pages.swift"
xcrun swiftc -parse-as-library -swift-version 5 -strict-concurrency=complete -default-isolation MainActor -warnings-as-errors \
    -enable-upcoming-feature DisableOutwardActorInference \
    -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
    -enable-upcoming-feature InferIsolatedConformances \
    -enable-upcoming-feature InferSendableFromCaptures \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature MemberImportVisibility \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/LocalEntityEngine.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/elk/Library/LibraryWriteReceipt.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Library/LibraryBrowseIndex.swift" \
    "$project_root/elk/Library/LibraryBrowseCache.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$project_root/elk/Library/LibraryCommitTicket.swift" \
    "$project_root/elk/Library/LibraryWriteHooks.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriter.swift" \
    "$project_root/elk/Library/LibraryReceiptHydrator.swift" \
    "$project_root/elk/Library/AccountPlaylistImporter.swift" \
    "$project_root/elk/Library/RecentPlaybackHistory.swift" \
    "$project_root/elk/Library/ArtistCollaborationGraph.swift" \
    "${ELK_GRAPH_STORE_SOURCE:-$project_root/elk/Library/ArtistCollaborationStore.swift}" \
    "${ELK_COLLABORATIONS_STATE_SOURCE:-$project_root/elk/Features/Catalog/ArtistCollaborationsState.swift}" \
    "$probe_dir/Snapshots.swift" "$probe_dir/Pages.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Services/Artwork/ArtistHeroArtworkResolver.swift" \
    "$project_root/elk/Data/CatalogSearchImporter.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistItem.swift" \
    "$project_root/script/check_artist_collaborations.swift" \
    "$project_root/script/check_unified_catalog.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
