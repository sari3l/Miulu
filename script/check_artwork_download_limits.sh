#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$project_root/.build"
probe_dir="$(mktemp -d "$project_root/.build/artwork-limits.XXXXXX")"
probe_dir="$(cd "$probe_dir" && pwd -P)"
trap 'rm -rf "$probe_dir"' EXIT
python3 - "$project_root" "$probe_dir" <<'PY'
from pathlib import Path
import sys
source = (Path(sys.argv[1]) / 'Miulu/Services/Storage/MiuluCacheStorage.swift').read_text()
errors = source[source.index('nonisolated enum MiuluCacheStorageError'):source.index('/// Process-wide')]
disk = source[source.index('nonisolated enum MiuluCacheDisk'):]
(Path(sys.argv[2]) / 'MiuluCacheDisk.swift').write_text('import Darwin\nimport Foundation\n' + errors + disk)
# Expose the otherwise-private production receiver only to this executable, so
# response disposition can be checked without adding a product test hook.
loader = (Path(sys.argv[1]) / 'Miulu/Services/Artwork/ArtworkDataLoader.swift').read_text()
loader = loader.replace('private nonisolated final class ArtworkDataReceiver',
                        'nonisolated final class ArtworkDataReceiver')
(Path(sys.argv[2]) / 'ArtworkDataLoader.swift').write_text(loader)
PY
xcrun swiftc -O -parse-as-library -strict-concurrency=complete -default-isolation MainActor \
    "$probe_dir/MiuluCacheDisk.swift" \
    "$project_root/Miulu/Services/Artwork/ArtworkRequestGate.swift" \
    "$project_root/Miulu/Services/Artwork/ArtworkDiskStore.swift" \
    "$probe_dir/ArtworkDataLoader.swift" \
    "${MIULU_REMOTE_ARTWORK_SOURCE:-$project_root/Miulu/Services/Artwork/RemoteArtworkCache.swift}" \
    "${MIULU_PYNCMD_ARTWORK_SOURCE:-$project_root/Miulu/Services/Unlock/PyncmdArtworkCache.swift}" \
    "$project_root/script/check_artwork_download_limits.swift" -o "$probe_dir/probe"
"$probe_dir/probe" "$probe_dir/cache"
