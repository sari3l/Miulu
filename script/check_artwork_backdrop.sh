#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-artwork-backdrop.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated enum PyncmdArtworkCacheError/,$d' \
    "$project_root/Miulu/Services/Unlock/PyncmdArtworkCache.swift" > "$probe_dir/ArtworkRequest.swift"
xcrun swiftc -parse-as-library -strict-concurrency=complete -swift-version 6 \
    "$probe_dir/ArtworkRequest.swift" \
    "$project_root/Miulu/Services/Artwork/ArtworkRequestGate.swift" \
    "$project_root/Miulu/Services/Artwork/ArtworkImagePipeline.swift" \
    "$project_root/Miulu/Services/Artwork/ArtworkBackdropPalette.swift" \
    "$project_root/Miulu/Features/Player/Artwork/ArtworkKeyLightBackdrop.swift" \
    "$project_root/script/check_artwork_backdrop.swift" \
    -o "$probe_dir/check"
"$probe_dir/check"
