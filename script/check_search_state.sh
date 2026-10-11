#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/elk-search-state.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/elk/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
sed '/^struct BestSearchResultCard/,$d' "$project_root/elk/Features/Search/Results/SearchBestResult.swift" > "$probe_dir/BestResult.swift"
sed -n '/struct CatalogQueryRoute:/,/^extension View/ p' "$project_root/elk/Features/Navigation/AppNavigation.swift" | sed '$d' > "$probe_dir/Requests.swift"
# Metadata needs only this pure helper; retain its exact production method body
# without pulling browse UI/caches into the offline search-state probe.
python3 - "$project_root" "$probe_dir/ReadDerivation.swift" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
lines = (root / 'elk/Library/PlaylistLibrarySnapshot.swift').read_text().splitlines()
start = next(i for i, line in enumerate(lines) if line.startswith('    static func artistName('))
end = next(i for i in range(start + 1, len(lines)) if lines[i] == '    }')
pathlib.Path(sys.argv[2]).write_text('import Foundation\nnonisolated enum LibraryReadDerivation {\n'
    + '\n'.join(lines[start:end + 1]) + '\n}\n')
PY
xcrun swiftc -parse-as-library \
    "$project_root/elk/Models/MusicModels.swift" \
    "$project_root/elk/Library/LibraryReadSnapshot.swift" \
    "$project_root/elk/Library/LibraryReadStore.swift" \
    "$project_root/elk/Models/LibraryIdentityAlias.swift" \
    "$project_root/elk/Models/MusicDisplayText.swift" \
    "$project_root/elk/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/BestResult.swift" "$probe_dir/Requests.swift" "$probe_dir/ReadDerivation.swift" \
    "$project_root/elk/Features/Search/Results/SearchTextRelevance.swift" \
    "$project_root/elk/Features/Search/Results/SearchResultsPresentation.swift" \
    "$project_root/elk/Features/Search/Results/PlaylistSearchSnapshot.swift" \
    "$project_root/elk/Features/Search/Results/CatalogLibraryMetadata.swift" \
    "$project_root/elk/Features/Search/Results/CatalogLibraryMetadataPresentation.swift" \
    "$project_root/elk/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/elk/Library/LibraryPersistence.swift" \
    "$project_root/elk/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/elk/Services/Storage/CatalogSnapshotLoader.swift" \
    "$project_root/elk/Services/Storage/CatalogPlaylistSnapshots.swift" \
    "$project_root/elk/Features/Search/SearchState.swift" \
    "$project_root/elk/Services/MusicExperimentStore.swift" \
    "$project_root/script/check_search_state.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
