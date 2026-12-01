#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-widget-playback.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
# Freeze the complete compilation inputs before invoking Swift. Other chats may
# be editing this shared checkout while the compiler or executable is running.
sources=(
  Miulu/Models/MusicModels.swift Miulu/Models/LocalLibraryRecords.swift Miulu/Models/LibraryIdentityAlias.swift
  Miulu/Models/MusicDisplayText.swift Miulu/Services/MusicCatalogService.swift Miulu/Services/MusicSourceService.swift
  Miulu/Services/UnifiedCatalogIdentity.swift Miulu/Library/LibraryReadSnapshot.swift Miulu/Library/LibraryReadStore.swift
  Miulu/Library/LibraryPersistence.swift Miulu/Library/LibraryBrowseLifecycle.swift Miulu/Library/LibraryCommitTicket.swift
  Miulu/Library/LibraryWriteHooks.swift Miulu/Library/LibraryWriteReceipt.swift Miulu/Library/LibraryReceiptHydrator.swift
  Miulu/Library/BackgroundLibraryWriter.swift Miulu/Library/BackgroundLibraryWriteError.swift Miulu/Library/AccountPlaylistImporter.swift
  Miulu/Library/LocalEntityStore.swift Miulu/Library/LocalEntityEngine.swift Miulu/Library/LocalEntityEngine+Legacy.swift
  Miulu/Library/LocalEntityEngine+Aliases.swift Miulu/Library/RecentPlaybackHistory.swift Miulu/Data/CatalogSearchImporter.swift
  Shared/MiuluWidgetSnapshot.swift Miulu/Widgets/MiuluWidgetPublisher.swift Miulu/Widgets/MiuluWidgetSnapshotWriter.swift
  Miulu/Widgets/MiuluWidgetLyricPlayback.swift Miulu/Widgets/MiuluWidgetLyricExcerpt.swift Miulu/Lyrics/LyricsModels.swift
  script/check_widget_playback.swift
)
for source in "${sources[@]}"; do
  cp "$repo_root/$source" "$probe_dir/$(basename "$source")"
done
python3 - "$probe_dir" <<'PY'
from pathlib import Path
import hashlib,sys
root=Path(sys.argv[1])
inputs=sorted(root.glob('*.swift'))
(root/'source.sha256').write_text(''.join(hashlib.sha256(p.read_bytes()).hexdigest()+'  '+p.name+'\n' for p in inputs))
publisher=(root/'MiuluWidgetPublisher.swift').read_text()
assert publisher.startswith('#if os(iOS)\n') and publisher.endswith('#endif\n')
# Full implementation: remove only the platform guard and WidgetKit import.
(root/'Publisher.swift').write_text(publisher.removeprefix('#if os(iOS)\n').removesuffix('#endif\n').replace('import WidgetKit\n',''))
(root/'Snapshots.swift').write_text((root/'MusicCatalogService.swift').read_text().split('nonisolated struct MusicCatalogService:')[0])
source=(root/'MusicSourceService.swift').read_text()
parts=[]
for start,end in [('nonisolated struct MusicPlaylistSnapshot:', 'nonisolated struct MusicHomeRecommendations:'),
                  ('nonisolated enum MusicServiceError:', 'actor MusicSessionEventBus'),
                  ('nonisolated struct MusicCatalogPage<', 'nonisolated struct MusicArtistContent:')]:
    parts.append(source[source.index(start):source.index(end)])
(root/'SourceValues.swift').write_text('import Foundation\n'+'\n'.join(parts))
PY
if [[ -n "${WIDGET_PLAYBACK_ARTIFACT_DIR:-}" ]]; then
  mkdir -p "$WIDGET_PLAYBACK_ARTIFACT_DIR/source"
  cp "$probe_dir"/*.swift "$probe_dir/source.sha256" "$WIDGET_PLAYBACK_ARTIFACT_DIR/source/"
fi
compile_sources=()
for source in "$probe_dir"/*.swift; do
  case "$(basename "$source")" in
    MiuluWidgetPublisher.swift|MusicCatalogService.swift|MusicSourceService.swift) continue ;;
  esac
  compile_sources+=("$source")
done
xcrun swiftc -O -swift-version 6 -strict-concurrency=complete -default-isolation MainActor -parse-as-library \
  "${compile_sources[@]}" -o "$probe_dir/probe"
"$probe_dir/probe"
