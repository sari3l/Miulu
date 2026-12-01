#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="${MIULU_DELETION_PROBE_DIR:-$project_root/.build/database-deletion-layer/core-validation}"
mkdir -p "$probe_dir/source"
python3 - "$project_root" "$probe_dir" <<'PY'
from pathlib import Path
import sys,shutil,json,hashlib
root,out=map(Path,sys.argv[1:]); dest=out/'source'
files=['Miulu/Models/'+p for p in ['MusicModels.swift','LocalLibraryRecords.swift','LibraryIdentityAlias.swift','MusicDisplayText.swift']]
files+=['Miulu/Library/'+p for p in ['LocalEntityEngine.swift','LocalEntityEngine+Legacy.swift','LocalEntityEngine+Aliases.swift','LocalEntityStore.swift','LocalLibraryIdentityStore.swift','UnifiedRecordingStore.swift','RecentPlaybackHistory.swift','LibraryReadSnapshot.swift','LibraryWriteReceipt.swift','LibraryWriteHooks.swift','LibraryCommitTicket.swift','BackgroundLibraryWriter.swift','BackgroundLibraryWriteError.swift','BackgroundLibraryStartup.swift','LibraryReadStore.swift','LibraryReceiptHydrator.swift','LibraryPersistence.swift','AccountPlaylistImporter.swift']]
files+=['Miulu/Services/UnifiedCatalogIdentity.swift','Miulu/Data/LegacyMockCatalogCleanup.swift','Miulu/Data/CatalogSearchImporter.swift','script/check_library_deletion.swift']
for p in dest.glob('*.swift'):p.unlink()
for p in files:shutil.copyfile(root/p,dest/Path(p).name)
(dest/'Snapshots.swift').write_text((root/'Miulu/Services/MusicCatalogService.swift').read_text().split('nonisolated struct MusicCatalogService:')[0])
(out/'source-sha256.json').write_text(json.dumps({p:hashlib.sha256((root/p).read_bytes()).hexdigest() for p in files},indent=2))
PY
if [[ -n "${MIULU_DELETION_ADDITIONAL_MAIN_SOURCE:-}" ]]; then
    python3 - "$probe_dir" "$MIULU_DELETION_ADDITIONAL_MAIN_SOURCE" <<'PY_EXTRA'
from pathlib import Path
import sys, shutil, json, hashlib
out, source=map(Path,sys.argv[1:])
p=out/'source/check_library_deletion.swift'
p.write_text(p.read_text().replace('@main struct LibraryDeletionChecks','struct LibraryDeletionChecks'))
shutil.copyfile(source,out/'source'/source.name)
manifest=json.loads((out/'source-sha256.json').read_text())
manifest[str(source)]=hashlib.sha256(source.read_bytes()).hexdigest()
(out/'source-sha256.json').write_text(json.dumps(manifest,indent=2))
(out/'source-transforms.txt').write_text('Removed only @main from shared LibraryDeletionChecks; additional main invokes real production core.\n')
PY_EXTRA
fi
xcrun swiftc -O -whole-module-optimization -g -parse-as-library -swift-version 5 -strict-concurrency=complete \
 -default-isolation MainActor -warnings-as-errors \
 -enable-upcoming-feature DisableOutwardActorInference \
 -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
 -enable-upcoming-feature InferIsolatedConformances \
 -enable-upcoming-feature InferSendableFromCaptures \
 -enable-upcoming-feature NonisolatedNonsendingByDefault \
 -enable-upcoming-feature MemberImportVisibility \
 "$probe_dir/source/"*.swift -o "$probe_dir/probe"
if [[ "${MIULU_DELETION_BUILD_ONLY:-0}" != "1" ]]; then "$probe_dir/probe" "$@"; fi
