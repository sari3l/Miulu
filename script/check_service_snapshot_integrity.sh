#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-service-snapshots.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
probe_manifest="$project_root/.build/database-deletion-layer/read-consumers-validation/browse/service-snapshot-integrity.inputs.sha256"
# Optional source overrides preserve executable before/after evidence without
# editing the worktree back to an older service implementation.
qq_source="${ELK_QQ_SERVICE_SOURCE:-$project_root/elk/Services/QQMusic/QQMusicService.swift}"
netease_source="${ELK_NETEASE_SERVICE_SOURCE:-$project_root/elk/Services/Netease/NeteaseMusicService.swift}"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
compile_browse_probe -parse-as-library -swift-version 6 -strict-concurrency=complete \
    -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/MusicSourceService.swift" \
    "$project_root/elk/Services/SearchBrowseService.swift" \
    "$project_root/elk/Services/CatalogResponseDiagnostics.swift" \
    "$project_root/elk/Services/Storage/CatalogSnapshotLoader.swift" \
    "$project_root/elk/Services/Netease/NeteaseCrypto.swift" \
    "$project_root/elk/Services/Netease/NeteasePlaybackResponse.swift" \
    "$project_root/elk/Services/Netease/NeteasePlaybackAvailabilityPolicy.swift" \
    "$project_root/elk/Playback/QQPlaybackFallbackPolicy.swift" \
    "$qq_source" "$netease_source" \
    "$project_root/script/check_service_snapshot_integrity.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
