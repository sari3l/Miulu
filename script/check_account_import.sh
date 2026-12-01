#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="${MIULU_IMPORT_PROBE_DIR:-$project_root/.build/database-deletion-layer/account-import}"
mkdir -p "$probe_dir/source"
python3 - "$project_root" "$probe_dir" <<'PY'
from pathlib import Path
import sys, shutil, json, hashlib
root, out = map(Path, sys.argv[1:]); dest=out/'source'
files=['Miulu/Models/'+p for p in ['MusicModels.swift','LocalLibraryRecords.swift','LibraryIdentityAlias.swift','MusicDisplayText.swift']]
files+=['Miulu/Library/'+p for p in ['LibraryReadSnapshot.swift','LibraryReadStore.swift','LibraryPersistence.swift','LibraryReceiptHydrator.swift','LibraryWriteReceipt.swift','LibraryWriteHooks.swift','LibraryCommitTicket.swift','BackgroundLibraryWriter.swift','BackgroundLibraryWriteError.swift','LocalEntityStore.swift','LocalEntityEngine.swift','LocalEntityEngine+Aliases.swift','LocalEntityEngine+Legacy.swift','LocalLibraryIdentityStore.swift','UnifiedRecordingStore.swift','RecentPlaybackHistory.swift','PlaylistLibrarySnapshot.swift','LibraryBrowseIndex.swift','LibraryBrowseCache.swift','LibraryBrowseLifecycle.swift','AccountPlaylistImporter.swift']]
files+=['Miulu/Data/CatalogSearchImporter.swift','Miulu/Services/UnifiedCatalogIdentity.swift','Miulu/Features/Catalog/RelatedArtistDerivation.swift','script/check_account_import.swift']
for p in dest.glob('*.swift'): p.unlink()
for p in files: shutil.copyfile(root/p,dest/Path(p).name)
# Compile-only type declarations are sliced verbatim from production; no import,
# identity, persistence, recovery or read-publication behavior is stubbed.
extracts={
 'Snapshots.swift':('Miulu/Services/MusicCatalogService.swift',lambda s:s.split('nonisolated struct MusicCatalogService:')[0]),
 'PyncmdSource.swift':('Miulu/Services/Unlock/PyncmdClient.swift',lambda s:s.split('nonisolated struct PyncmdSearchItem:')[0]),
 'PyncmdArtworkRequest.swift':('Miulu/Services/Unlock/PyncmdArtworkCache.swift',lambda s:s.split('nonisolated enum PyncmdArtworkCacheError:')[0]),
 'CollectionErrors.swift':('Miulu/Library/LibraryCollectionStore.swift',lambda s:'import Foundation\nnonisolated enum LibraryCollectionStore {\n'+s[s.index('    nonisolated struct AccountSession:'):s.index('    @ObservationIgnored let snapshotCache')]+ '}\n')
}
for filename,(path,extract) in extracts.items(): (dest/filename).write_text(extract((root/path).read_text()))
hashes={p:hashlib.sha256((root/p).read_bytes()).hexdigest() for p in files+list(v[0] for v in extracts.values())}
hashes['script/check_account_import.sh']=hashlib.sha256((root/'script/check_account_import.sh').read_bytes()).hexdigest()
(out/'source-sha256.json').write_text(json.dumps(hashes,indent=2)+'\n')
(out/'frozen-source-sha256.json').write_text(json.dumps({p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(dest.glob('*.swift'))},indent=2)+'\n')
(out/'compile-contract.json').write_text(json.dumps({'production_files':files,'type_only_extractions':{k:v[0] for k,v in extracts.items()},'behavior_stubs':[]},indent=2)+'\n')
PY
xcrun swiftc -O -g -whole-module-optimization -parse-as-library -swift-version 5 -strict-concurrency=complete \
 -default-isolation MainActor -warnings-as-errors \
 -enable-upcoming-feature DisableOutwardActorInference \
 -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
 -enable-upcoming-feature InferIsolatedConformances \
 -enable-upcoming-feature InferSendableFromCaptures \
 -enable-upcoming-feature NonisolatedNonsendingByDefault \
 -enable-upcoming-feature MemberImportVisibility \
 "$probe_dir/source/"*.swift -o "$probe_dir/probe"
if [[ "${MIULU_IMPORT_BUILD_ONLY:-0}" != "1" ]]; then "$probe_dir/probe" "$@"; fi
