#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-home-recent-presentation.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
{
    printf 'import Foundation\nimport Observation\nimport SwiftData\n'
    # Compile the real presentation and grouping implementation, without its SwiftUI shell.
    awk '/^\/\/\/ Opening the player/{copy=1} /^struct HomeMusicServiceSection/{copy=0} copy' \
        "$project_root/Miulu/Features/Home/Sections/HomeSections.swift" |
        sed -E 's/^private (final class|struct|nonisolated final class) /\1 /'
} > "$probe_dir/HomeRecentlyPlayedPresentation.swift"
compile_browse_probe -default-isolation MainActor -O -swift-version 6 -strict-concurrency=complete -parse-as-library \
    "$project_root/Miulu/Library/LibraryReceiptHydrator.swift" \
    "$project_root/Miulu/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Library/LibraryBrowseCache.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$probe_dir/HomeRecentlyPlayedPresentation.swift" \
    "$project_root/script/check_home_recent_presentation.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
