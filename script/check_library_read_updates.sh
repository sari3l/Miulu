#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="${ELK_READ_UPDATE_PROBE_DIR:-$project_root/.build/database-deletion-layer/read-updates}"
mkdir -p "$probe_dir"
python3 - "$project_root" "$probe_dir" <<'PY'
from pathlib import Path
import sys
root,out=map(Path,sys.argv[1:])
boundaries=(root/'script/check_account_playlists.swift').read_text().split('@main struct AccountPlaylistLifecycleProbe')[0]
(out/'ReadUpdatesMain.input').write_text(boundaries+'\n'+(root/'script/check_library_read_updates.swift').read_text())
(out/'fixture-source-contract.txt').write_text('Only existing HTTP/artwork/fixture boundary declarations are reused from account suite; real LibraryCollectionStore, Models, engine, Writer, gate, ReadStore and Hydrator run unchanged. No existing account assertions were removed.\n')
PY
ELK_PLAYLIST_PROBE_DIR="$probe_dir" ELK_PLAYLIST_MAIN_SOURCE="$probe_dir/ReadUpdatesMain.input" \
 ELK_PLAYLIST_EXTRA_SOURCE="$project_root/elk/Library/CatalogFavoriteStore.swift" \
 ELK_PLAYLIST_APP_FLAGS=1 ELK_PLAYLIST_BUILD_ONLY=1 bash "$project_root/script/check_account_playlists.sh"
# The generated main was copied by the common builder; compile only one copy.
if [[ "${ELK_READ_UPDATE_BUILD_ONLY:-0}" != "1" ]]; then "$probe_dir/probe" "$@"; fi
