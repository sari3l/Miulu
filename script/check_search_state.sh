#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-search-state.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^struct BestSearchResultCard/,$d' "$project_root/elk/Features/Search/Results/SearchBestResult.swift" > "$probe_dir/BestResult.swift"
sed -n '/struct CatalogQueryRoute:/,/^extension View/ p' "$project_root/elk/Features/Navigation/AppNavigation.swift" | sed '$d' > "$probe_dir/Requests.swift"
xcrun swiftc -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/BestResult.swift" "$probe_dir/Requests.swift" \
    "$project_root/elk/Features/Search/Results/SearchTextRelevance.swift" \
    "$project_root/elk/Features/Search/SearchState.swift" \
    "$project_root/script/check_search_state.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
