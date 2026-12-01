#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$project_root/.build"
probe_dir="$(mktemp -d "$project_root/.build/lyrics-cache.XXXXXX")"
probe_dir="$(cd "$probe_dir" && pwd -P)"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
{
    echo 'import Foundation'
    sed -n '/^nonisolated struct CatalogLyricsRequest:/,/^nonisolated struct MusicPlaylistSnapshot:/p' \
        "$project_root/Miulu/Services/MusicSourceService.swift" | sed '$d'
} > "$probe_dir/Requests.swift"
python3 - "$project_root" "$probe_dir" <<'PY'
from pathlib import Path
import sys
source = (Path(sys.argv[1]) / "Miulu/Services/Storage/MiuluCacheStorage.swift").read_text()
errors = source[source.index("nonisolated enum MiuluCacheStorageError"):source.index("/// Process-wide")]
disk = source[source.index("nonisolated enum MiuluCacheDisk"):]
(Path(sys.argv[2]) / "CacheDisk.swift").write_text("import Darwin\nimport Foundation\n" + errors + disk)
PY
compile_browse_probe -default-isolation MainActor -O -swift-version 6 -strict-concurrency=complete -parse-as-library \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/Requests.swift" "$probe_dir/CacheDisk.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/Miulu/Lyrics/LyricsModels.swift" \
    "$project_root/Miulu/Lyrics/LyricsContentCache.swift" \
    "$project_root/script/check_lyrics_cache.swift" -o "$probe_dir/check"
"$probe_dir/check" "$probe_dir/cache"
