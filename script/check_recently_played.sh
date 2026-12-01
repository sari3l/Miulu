#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${RECENT_PROBE_COMPILE_ONLY:-0}" == "1" && -z "${RECENT_PROBE_OUTPUT_DIR:-}" ]]; then
    echo "RECENT_PROBE_COMPILE_ONLY requires RECENT_PROBE_OUTPUT_DIR" >&2
    exit 2
fi
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-recently-played.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
requested_manifest="${probe_manifest:-}"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/var recentPlayCount: Int = 0/d' "$project_root/Miulu/Models/MusicModels.swift" > "$probe_dir/LegacyModels.swift"
cat > "$probe_dir/Legacy.swift" <<'SWIFT'
import Foundation
import SwiftData
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}
// Only this legacy binary omits the stored counter. This computed compatibility
// accessor adds no SwiftData property; the unchanged DTO type can still compile.
extension PlaylistEntry {
    var recentPlayCount: Int { 0 }
}
@main struct LegacyFixture {
    @MainActor static func main() throws {
        let config = ModelConfiguration(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [config])
        let context = ModelContext(container)
        let playlist = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        for count in [2, 3] {
            let track = Track(source: .netease, providerID: "rain", playbackID: "rain", name: "雨爱", duration: 260)
            track.playCount = count
            context.insert(PlaylistEntry(position: count, playlist: playlist, track: track))
        }
        try context.save()
    }
}
SWIFT
if [[ -n "$requested_manifest" ]]; then probe_manifest="${requested_manifest%.sha256}.legacy.sha256"; fi
compile_browse_probe -O -parse-as-library -swift-version 6 -strict-concurrency=complete -default-isolation MainActor -module-name RecentPlaybackProbe \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$probe_dir/LegacyModels.swift" "$project_root/Miulu/Models/MusicDisplayText.swift" "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/Legacy.swift" -o "$probe_dir/legacy"
probe_manifest="$requested_manifest"
compile_browse_probe -O -parse-as-library -swift-version 6 -strict-concurrency=complete -default-isolation MainActor -module-name RecentPlaybackProbe \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Library/LibraryBrowseCache.swift" \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "${RECENT_HISTORY_SOURCE:-$project_root/Miulu/Library/RecentPlaybackHistory.swift}" \
    "$project_root/Miulu/Features/Details/Views/RecentlyPlayedArtworkLayout.swift" \
    "$project_root/Miulu/Features/Home/Discovery/HomeRecentlyPlayedAlbumDestination.swift" \
    "$project_root/script/check_recently_played.swift" \
    -o "$probe_dir/probe"
if [[ -n "${RECENT_PROBE_OUTPUT_DIR:-}" ]]; then
    mkdir -p "$RECENT_PROBE_OUTPUT_DIR"
    cp "$probe_dir/legacy" "$probe_dir/probe" "$RECENT_PROBE_OUTPUT_DIR/"
fi
if [[ "${RECENT_PROBE_COMPILE_ONLY:-0}" == "1" ]]; then
    echo "Compiled recent history probes: $RECENT_PROBE_OUTPUT_DIR"
    exit 0
fi
repetitions="${RECENT_PROBE_REPETITIONS:-1}"
if [[ ! "$repetitions" =~ ^[1-9][0-9]*$ ]]; then
    echo "RECENT_PROBE_REPETITIONS must be a positive integer" >&2
    exit 2
fi
for ((iteration = 1; iteration <= repetitions; iteration++)); do
    run_dir="$probe_dir/run-$iteration"
    mkdir -p "$run_dir"
    echo "RECENT_PROBE_RUN $iteration/$repetitions (same compiled binaries, fresh SQLite stores)"
    "$probe_dir/legacy" "$run_dir/legacy.store"
    "$probe_dir/probe" "$run_dir/history.store" "$run_dir/legacy.store"
done
