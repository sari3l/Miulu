#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-recently-played.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/var recentPlayCount: Int = 0/d' "$project_root/elk/Models/MusicModels.swift" > "$probe_dir/LegacyModels.swift"
cat > "$probe_dir/Legacy.swift" <<'SWIFT'
import Foundation
import SwiftData
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}
@main struct LegacyFixture {
    @MainActor static func main() throws {
        let config = ModelConfiguration(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        let container = try ModelContainer(for: Schema(ElkSchema.models), configurations: [config])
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
xcrun swiftc -parse-as-library -module-name RecentPlaybackProbe \
    "$probe_dir/LegacyModels.swift" "$project_root/elk/Models/MusicDisplayText.swift" "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/Legacy.swift" -o "$probe_dir/legacy"
"$probe_dir/legacy" "$probe_dir/legacy.store"
xcrun swiftc -parse-as-library -module-name RecentPlaybackProbe \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Library/RecentPlaybackHistory.swift" \
    "$project_root/elk/Features/Details/Views/RecentlyPlayedArtworkLayout.swift" \
    "$project_root/script/check_recently_played.swift" \
    -o "$probe_dir/probe"
"$probe_dir/probe" "$probe_dir/history.store" "$probe_dir/legacy.store"
