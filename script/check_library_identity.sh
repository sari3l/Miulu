#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${ELK_ENGINE_VALIDATION_DIR:-}" ]]; then
    temporary_directory="$ELK_ENGINE_VALIDATION_DIR/library_identity"
    mkdir -p "$temporary_directory"
else
    temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/elk-library_identity.XXXXXX")"
    trap 'rm -rf "$temporary_directory"' EXIT
fi
# Freeze only the declared source dependencies so concurrent UI work cannot
# invalidate compiler inputs. The hash manifest identifies the exact revision.
python3 - "$project_root" "$temporary_directory" "$0" <<'PYFREEZE'
from pathlib import Path
import re,sys,shutil,hashlib,json
root,out,script=map(Path,sys.argv[1:])
paths=set(re.findall(r'\$project_root/([^"}\n]+\.swift)',script.read_text()))
for name in paths:
    source=root/name; target=out/'source'/name
    target.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(source,target)
(out/'source-sha256.json').write_text(json.dumps({name:hashlib.sha256((root/name).read_bytes()).hexdigest() for name in sorted(paths)},indent=2))
PYFREEZE
project_root="$temporary_directory/source"
fixture_database_dir="$(mktemp -d "$temporary_directory/database.XXXXXX")"
# Compile the production catalog identity types without the service protocols.
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$temporary_directory/CatalogIdentities.swift"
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
    "${ELK_IDENTITY_STORE_SOURCE:-$project_root/elk/Library/LocalEntityStore.swift}" \
    "$project_root/elk/Library/LocalEntityEngine.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/elk/Library/LibraryWriteReceipt.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift" \
    "$temporary_directory/CatalogIdentities.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/elk/Library/LibraryBrowseIndex.swift" \
    "$project_root/elk/Library/LibraryBrowseCache.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Library/LibraryReceiptHydrator.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$project_root/script/check_library_identity.swift" \
    -o "$temporary_directory/check-library"
"$temporary_directory/check-library" "$fixture_database_dir/library.store"
