#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-playlist-card.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
probe_manifest="$project_root/.build/database-deletion-layer/cache-validation/browse/playlist-card.inputs.sha256"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
# Normal mode compiles the production implementation unchanged. Controlled
# mode injects only an actor scheduling checkpoint inside its detached task.
python3 - "$project_root/Miulu/Library/PlaylistCardPresentation.swift" "$probe_dir/ControlledPlaylistCard.swift" <<'PYCONTROL'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
needle = '{ () throws -> (String?, Int) in'
assert source.count(needle) == 1, "Update scheduling-only instrumentation for the changed production closure"
source = source.replace(needle, '{ () async throws -> (String?, Int) in\n            await CardDTOCheckpoint.shared.suspendIfArmed()')
Path(sys.argv[2]).write_text(source)
PYCONTROL
for mode in normal controlled; do
  card_source="$project_root/Miulu/Library/PlaylistCardPresentation.swift"
  flags=(-D NORMAL_CARD_SCHEDULING)
  if [[ "$mode" == controlled ]]; then
    card_source="$probe_dir/ControlledPlaylistCard.swift"
    flags=(-D CONTROLLED_CARD_SCHEDULING)
  fi
  probe_manifest="$project_root/.build/database-deletion-layer/cache-validation/browse/playlist-card-$mode.inputs.sha256"
  echo "MODE: $mode"
compile_browse_probe "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LibraryReceiptHydrator.swift" \
    "${flags[@]}" -default-isolation MainActor "$project_root/script/support/BrowseDTOFixture.swift" \
    "$project_root/Miulu/Library/LibraryBrowsePresentation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseCache.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    -O -parse-as-library -swift-version 6 -strict-concurrency=complete \
  "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
  "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
  "$project_root/Miulu/Models/MusicDisplayText.swift" \
  "$probe_dir/Snapshots.swift" \
  "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
  "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
  "$project_root/Miulu/Features/Catalog/RelatedArtistItem.swift" \
  "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
  "$project_root/Miulu/Library/PlaylistTrackPresentation.swift" \
  "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
  "$card_source" \
  "$project_root/Miulu/Library/LibraryPlaylistPlayback.swift" \
  "$project_root/script/check_playlist_card.swift" -o "$probe_dir/check"
"$probe_dir/check"
done
