#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${MIULU_IMPORT_PROBE_DIR:-}" ]]; then
    probe_dir="$MIULU_IMPORT_PROBE_DIR"
    mkdir -p "$probe_dir"
else
    probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-import-performance.XXXXXX")"
    trap 'rm -rf "$probe_dir"' EXIT
fi
sed '/^nonisolated struct MusicCatalogService/,$d' "$project_root/Miulu/Services/MusicCatalogService.swift" > "$probe_dir/Snapshots.swift"
python3 - "${MIULU_ACCOUNT_IMPORTER_SOURCE:-$project_root/Miulu/Library/AccountPlaylistImporter.swift}" "$probe_dir/AccountPlaylistImporter.swift" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
membership = ('        let originalMembershipValues = try membershipValues(of: playlist, in: context)'
              if 'let originalMembershipValues' in source else '        let originalMembership = membershipVersion(of: playlist)')
core = 'nonisolated enum AccountPlaylistImportJob' in source
markers = [
    (membership, 'membership/validation'),
    (('        var index = try await engine.importIndex(in: context, isolation: isolation)' if core else '        var index = try await LocalEntityStore.importIndex(in: context)'), 'entity import'),
    ('        var reusable:', 'reuse references'),
    ('        var prepared:', 'stage entries'),
    (('        if !index.isValid { index = try await engine.importIndex(in: context, isolation: isolation) }\n        try checkActive(playlist, in: context)' if core else '        if !index.isValid { index = try await LocalEntityStore.importIndex(in: context) }\n        try checkActive(playlist, in: context)'), 'commit preparation'),
    (('        for (position, value) in prepared.enumerated()' if core else '        do {\n            for (position, value) in prepared.enumerated()'), 'commit mutations'),
    (('        try commitSave(context)' if core else '            try commitSave(context)'), 'commit callback/save'),
]
for needle, phase in markers:
    assert source.count(needle) == 1, (needle, source.count(needle))
    source = source.replace(needle, '        MainActor.assumeIsolated { ImportPhaseMetrics.mark("' + phase + '") }\n' + needle)
needle = 'playlist.entries = newEntries'
assert source.count(needle) == 1
source = source.replace(needle, 'MainActor.assumeIsolated { ImportPhaseMetrics.assignRelationship { playlist.entries = newEntries } }')
needle = 'if entry.providerReferenceData != data { entry.providerReferenceData = data }'
assert source.count(needle) == 1
source = source.replace(needle, 'if entry.providerReferenceData != data { MainActor.assumeIsolated { ImportPhaseMetrics.referenceWrites += 1 }; entry.providerReferenceData = data }')
# This probe intentionally exercises the MainActor facade, not the background
# writer. assumeIsolated preserves synchronous instrumentation with no actor hop.
# Access only: verify the actual new scalar capture with pending model changes.
# Older baseline sources use their original relationship-based capture.
if 'private static func membershipValues' in source:
    source = source.replace('private static func membershipValues', 'static func membershipValues')
    if core:
        source += '''\nextension AccountPlaylistImporter {
    static func membershipValues(of playlist: Playlist, in context: ModelContext) throws -> [(UUID, Int)] {
        try AccountPlaylistImportJob.membershipValues(of: playlist, in: context)
    }
}\n'''
else:
    source += '''\nextension AccountPlaylistImporter {
    static func membershipValues(of playlist: Playlist, in context: ModelContext) throws -> [(UUID, Int)] {
        membershipVersion(of: playlist).map { ($0.key, $0.value) }
    }
}\n'''
Path(sys.argv[2]).write_text(source)
PY
xcrun swiftc -O -parse-as-library -swift-version 6 -strict-concurrency=complete \
    "$project_root/Miulu/Models/MusicModels.swift" \
    "$project_root/Miulu/Library/LibraryReadSnapshot.swift" \
    "$project_root/Miulu/Models/LibraryIdentityAlias.swift" \
    "$project_root/Miulu/Models/MusicDisplayText.swift" \
    "$project_root/Miulu/Models/LocalLibraryRecords.swift" \
    "$probe_dir/Snapshots.swift" \
    "$project_root/Miulu/Services/UnifiedCatalogIdentity.swift" \
    "$project_root/Miulu/Library/UnifiedRecordingStore.swift" \
    "$project_root/Miulu/Library/LocalLibraryIdentityStore.swift" \
    "$project_root/Miulu/Library/LocalEntityStore.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Aliases.swift" \
    "$project_root/Miulu/Library/LibraryWriteReceipt.swift" \
    "$project_root/Miulu/Library/LocalEntityEngine+Legacy.swift" \
    "$project_root/Miulu/Library/BackgroundLibraryWriteError.swift" \
    "$project_root/Miulu/Library/PlaylistLibrarySnapshot.swift" \
    "$project_root/Miulu/Features/Catalog/RelatedArtistDerivation.swift" \
    "$project_root/Miulu/Library/LibraryBrowseIndex.swift" \
    "$project_root/Miulu/Library/LibraryReadStore.swift" \
    "$project_root/Miulu/Library/LibraryBrowseLifecycle.swift" \
    "$project_root/Miulu/Data/CatalogSearchImporter.swift" \
    "$probe_dir/AccountPlaylistImporter.swift" \
    "$project_root/Miulu/Library/LibraryPersistence.swift" \
    "$project_root/script/check_account_import_performance.swift" \
    -o "$probe_dir/probe"
if [[ "${MIULU_IMPORT_BUILD_ONLY:-0}" != "1" ]]; then
    "$probe_dir/probe" "$probe_dir/stores" "${MIULU_IMPORT_SIZES:-1000,5000}"
fi
