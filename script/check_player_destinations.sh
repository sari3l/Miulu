#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-player-destinations.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
# Compile the exact production snapshot methods without pulling account/import
# services or navigation UI into this offline, model-only regression.
python3 - "$project_root" "$probe_dir/SnapshotMethods.swift" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
def method(path, signature):
    lines = (root / path).read_text().splitlines()
    start = next(i for i, line in enumerate(lines) if line.startswith(signature))
    end = next(i for i in range(start + 1, len(lines)) if lines[i] == '    }')
    return '\n'.join(lines[start:end + 1])
groups = {
    'UnifiedRecordingStore': [
        ('Miulu/Library/LocalEntityEngine.swift', '    static func snapshot('),
        ('Miulu/Library/LocalEntityEngine+Legacy.swift', '    static func snapshot('),
        ('Miulu/Library/LocalEntityEngine+Legacy.swift', '    private static func legacyReferences(')],
    'LocalEntityStore': [('Miulu/Library/LocalEntityEngine.swift', '    static func snapshot(')],
    'RelatedArtistItem': [
        ('Miulu/Features/Catalog/RelatedArtistItem.swift', '    static func snapshot('),
        ('Miulu/Features/Catalog/RelatedArtistItem.swift', '    private static func fallback(')]
}
body = ['import Foundation']
for name, methods in groups.items():
    body += ['@MainActor enum ' + name + ' {', *(method(*item) for item in methods), '}']
pathlib.Path(sys.argv[2]).write_text('\n'.join(body) + '\n')
PY
optimization=(-O)
if [[ "${MIULU_PLAYER_DESTINATIONS_DEBUG:-0}" == "1" ]]; then
    optimization=(-Onone -g)
fi
xcrun swiftc "${optimization[@]}" -swift-version 6 -strict-concurrency=complete -parse-as-library \
    -D MIULU_PLAYER_DESTINATION_TEST \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$probe_dir/Snapshots.swift" "$probe_dir/SnapshotMethods.swift" \
    "$project_root/Miulu/Features/Player/NowPlaying/IOSPlayerTrackDestinations.swift" \
    "$project_root/script/check_player_destinations.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
