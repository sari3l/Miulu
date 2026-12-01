#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-playback-resolution.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed -n '/^nonisolated struct CatalogPlaybackRequest:/,/^nonisolated struct CatalogLyricsRequest:/p' "$project_root/Miulu/Services/MusicSourceService.swift" | sed '$d' > "$probe_dir/RequestBody.swift"
{ echo 'import Foundation'; cat "$probe_dir/RequestBody.swift"; } > "$probe_dir/Requests.swift"
xcrun swiftc -parse-as-library \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/Requests.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Services/Unlock/PyncmdClient.swift" \
    "$project_root/Miulu/Services/Unlock/YouTubeUnlockProvider.swift" \
    "$project_root/Miulu/Playback/UnblockService.swift" \
    "$project_root/Miulu/Playback/PlaybackResolutionPlan.swift" \
    "$project_root/script/check_playback_resolution.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe"
