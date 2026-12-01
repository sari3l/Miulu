#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${MIULU_ENGINE_VALIDATION_DIR:-}" ]]; then
    probe_dir="$MIULU_ENGINE_VALIDATION_DIR/entity_persistence"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-entity_persistence.XXXXXX")"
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
fixture_database_dir="$(mktemp -d "$probe_dir/database.XXXXXX")"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
xcrun swiftc -parse-as-library -module-name EntityProbe \
    "$project_root/script/fixtures/library-v2/MusicModels.swift" \
    "$project_root/script/fixtures/library-v2/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" "$probe_dir/Snapshots.swift" \
    "$project_root/script/fixtures/library-v2/CreateStore.swift" -o "$probe_dir/legacy"
"$probe_dir/legacy" "$fixture_database_dir/library.store"
xcrun swiftc -parse-as-library -module-name EntityProbe \
    -swift-version 5 -strict-concurrency=complete -default-isolation MainActor -warnings-as-errors \
    -enable-upcoming-feature DisableOutwardActorInference \
    -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
    -enable-upcoming-feature InferIsolatedConformances \
    -enable-upcoming-feature InferSendableFromCaptures \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature MemberImportVisibility \
    "$project_root/Miulu/Models/MusicModels.swift" "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Services/Storage/CatalogResponseCache.swift" \
    "$project_root/Miulu/Data/CatalogSearchImporter.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/Miulu/Library/RecentPlaybackHistory.swift" \
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryBrowseCache.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/Miulu/Library/LibraryCommitTicket.swift" \
    "$project_root/Miulu/Library/LibraryWriteHooks.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriter.swift" \
    "$project_root/Miulu/Library/LibraryReceiptHydrator.swift" \
    "$project_root/Miulu/Library/AccountPlaylistImporter.swift" \
    "$project_root/script/check_entity_persistence.swift" -o "$probe_dir/probe"
"$probe_dir/probe" "$fixture_database_dir/library.store"
"$probe_dir/probe" "$fixture_database_dir/library.store" --reopen
