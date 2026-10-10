#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$project_root/.build"
probe_dir="$(mktemp -d "$project_root/.build/artwork-lifecycle.XXXXXX")"
probe_dir="$(cd "$probe_dir" && pwd -P)"
trap 'rm -rf "$probe_dir"' EXIT
python3 - "$project_root" "$probe_dir" <<'PY'
from pathlib import Path
import sys
source = (Path(sys.argv[1]) / "elk/Services/Storage/ElkCacheStorage.swift").read_text()
errors = source[source.index("nonisolated enum ElkCacheStorageError"):source.index("/// Process-wide")]
disk = source[source.index("nonisolated enum ElkCacheDisk"):]
(Path(sys.argv[2]) / "ElkCacheDisk.swift").write_text("import Darwin\nimport Foundation\n" + errors + disk)
PY
xcrun swiftc -O -parse-as-library -strict-concurrency=complete -default-isolation MainActor \
    "$probe_dir/ElkCacheDisk.swift" \
    "$project_root/elk/Services/Artwork/ArtworkRequestGate.swift" \
    "$project_root/elk/Services/Artwork/ArtworkDataLoader.swift" \
    "$project_root/elk/Services/Artwork/ArtworkDiskStore.swift" \
    "$project_root/elk/Services/Artwork/RemoteArtworkCache.swift" \
    "$project_root/elk/Services/Unlock/PyncmdArtworkCache.swift" \
    "$project_root/script/check_artwork_request_lifecycle.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe" "$probe_dir/cache"
