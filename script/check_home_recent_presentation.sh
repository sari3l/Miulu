#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-home-recent-presentation.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
{
    printf 'import Foundation\nimport Observation\nimport SwiftData\n'
    # Compile the real presentation and grouping implementation, without its SwiftUI shell.
    awk '/^\/\/\/ Opening the player/{copy=1} /^struct HomeMusicServiceSection/{copy=0} copy' \
        "$project_root/elk/Features/Home/Sections/HomeSections.swift" |
        sed -E 's/^private (final class|struct|nonisolated final class) /\1 /'
} > "$probe_dir/HomeRecentlyPlayedPresentation.swift"
compile_browse_probe -default-isolation MainActor -O -swift-version 6 -strict-concurrency=complete -parse-as-library \
    "$project_root/elk/Library/LibraryReceiptHydrator.swift" \
    "$project_root/elk/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/elk/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/elk/Library/LibraryWriteReceipt.swift" \
    "$project_root/elk/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/elk/Library/LocalEntityEngine.swift" \
    "$project_root/elk/Library/LocalEntityStore.swift" \
    "$project_root/elk/Library/UnifiedRecordingStore.swift" \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Library/LibraryBrowseCache.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/elk/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/elk/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/elk/Library/LibraryBrowseIndex.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$probe_dir/HomeRecentlyPlayedPresentation.swift" \
    "$project_root/script/check_home_recent_presentation.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
