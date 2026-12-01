#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-feature-load.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
source "$project_root/script/support/BrowseProbeCompiler.sh"
probe_manifest="$project_root/.build/database-deletion-layer/read-consumers-validation/browse/feature-load-lifecycle.inputs.sha256"
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed -n '/^enum HomeRecommendationLoadPhase:/,/^private extension PlaylistKind/ p' "$project_root/Miulu/Features/Home/Discovery/HomeDiscoveryModels.swift" | sed '$d' > "$probe_dir/HomeStates.swift"
sed '/^\/\/\/ Public provider catalogues/,$d' "$project_root/Miulu/Services/SearchBrowseService.swift" > "$probe_dir/Category.swift"
compile_browse_probe -parse-as-library -swift-version 6 -strict-concurrency=complete \
    -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/HomeStates.swift" "$probe_dir/Category.swift" \
    "$project_root/Miulu/Services/MusicSourceService.swift" \
    "$project_root/Miulu/Features/Home/Discovery/HomeRecommendationContent.swift" \
    "$project_root/Miulu/Features/Search/Screen/SearchLandingPresentation.swift" \
    "$project_root/Miulu/Features/Catalog/CatalogCollectionPagination.swift" \
    "$project_root/script/check_feature_load_lifecycle.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
