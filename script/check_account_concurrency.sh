#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="${MIULU_ACCOUNT_CONCURRENCY_PROBE_DIR:-$project_root/.build/database-deletion-layer/account-concurrency}"
mkdir -p "$probe_dir/source"
python3 - "$project_root" "$probe_dir" <<'PY_FREEZE'
from pathlib import Path
import sys, shutil, json, hashlib
root, out = map(Path, sys.argv[1:]); dest = out/'source'
files = ['Miulu/Services/MusicExperimentStore.swift', 'Miulu/Models/MusicModels.swift', 'Miulu/Models/LocalLibraryRecords.swift', 'Miulu/Models/LibraryIdentityAlias.swift', 'Miulu/Models/MusicDisplayText.swift', 'Miulu/Library/LibraryReadSnapshot.swift', 'Miulu/Library/LibraryCommitTicket.swift', 'Miulu/Services/MusicSourceService.swift', 'Miulu/Accounts/MusicAccountStore.swift', 'Miulu/Accounts/MusicQRCodeLoginFlow.swift', 'script/check_account_concurrency.swift']
for p in dest.glob('*.swift'): p.unlink()
for p in files: shutil.copyfile(root/p, dest/Path(p).name)
# Compile-only value declarations are sliced verbatim from production. The
# tested persistence/account implementation is copied in full without rewrites.
extracts = {
 'Snapshots.swift': ('Miulu/Services/MusicCatalogService.swift', lambda s:s.split('nonisolated struct MusicCatalogService:')[0]),
 'PyncmdSource.swift': ('Miulu/Services/Unlock/PyncmdClient.swift', lambda s:s.split('nonisolated struct PyncmdSearchItem:')[0]),
 'PyncmdArtworkRequest.swift': ('Miulu/Services/Unlock/PyncmdArtworkCache.swift', lambda s:s.split('nonisolated enum PyncmdArtworkCacheError:')[0]),
}
for name, (path, extract) in extracts.items(): (dest/name).write_text(extract((root/path).read_text()))
inputs = files + [value[0] for value in extracts.values()] + ['script/check_account_concurrency.sh']
(out/'source-sha256.json').write_text(json.dumps({p:hashlib.sha256((root/p).read_bytes()).hexdigest() for p in inputs},indent=2)+'\n')
(out/'frozen-source-sha256.json').write_text(json.dumps({p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(dest.glob('*.swift'))},indent=2)+'\n')
(out/'compile-contract.json').write_text(json.dumps({'production_files':[p for p in files if p.startswith('Miulu/')], 'test_file':'script/check_account_concurrency.swift', 'type_only_extractions':{key:value[0] for key,value in extracts.items()}, 'behavior_stubs':['FixtureAccountSource (account/network boundary)', 'KeychainSessionStore (system Keychain/iCloud boundary)'], 'flags':'App default MainActor, Swift 5, strict concurrency complete, warnings as errors, optimized WMO'},indent=2)+'\n')
PY_FREEZE
xcrun swiftc -O -g -whole-module-optimization -parse-as-library -swift-version 5 -strict-concurrency=complete \
 -default-isolation MainActor -warnings-as-errors \
 -enable-upcoming-feature DisableOutwardActorInference \
 -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
 -enable-upcoming-feature InferIsolatedConformances \
 -enable-upcoming-feature InferSendableFromCaptures \
 -enable-upcoming-feature NonisolatedNonsendingByDefault \
 -enable-upcoming-feature MemberImportVisibility \
 "$probe_dir/source/"*.swift -o "$probe_dir/probe"
if [[ "${MIULU_ACCOUNT_CONCURRENCY_BUILD_ONLY:-0}" != "1" ]]; then "$probe_dir/probe" "$@"; fi
