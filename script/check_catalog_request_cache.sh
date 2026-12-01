#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/miulu-catalog-cache.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT
python3 - "$project_root" "$probe_dir" "${MIULU_CATALOG_SERVICE_SOURCE:-$project_root/Miulu/Services/MusicCatalogService.swift}" <<'PY'
import sys
from pathlib import Path
root, out, catalog_source = map(Path, sys.argv[1:])
s = (root / 'Miulu/Services/Netease/NeteaseMusicService.swift').read_text()
methods = s[s.index('    func artistContent('):s.index('    func artistTracks(')]
methods += s[s.index('    func albumTracks('):s.index('    func clearArtworkCache()')]
fixture = '''import Foundation
actor NeteaseFixture: CatalogFixtureService, CatalogSnapshotContextProviding {
    var sessionRevision = 0
    var cookieJar: [String: String] = [:]
    var detailSnapshotCredential: String?
    var detailSnapshotSession = UUID()
    func replaceCredential(_ value: String) { cookieJar["MUSIC_U"] = value }
    let endpoint = FixtureEndpoint()
    let detailSnapshots = CatalogSnapshotLoader<String, [MusicTrackSnapshot]>(maximumCost: 10_000, cost: { $0.count })
    func changeSession() { sessionRevision += 1 }
    func positiveInt64(_ text: String) -> Int64? { Int64(text).flatMap { $0 > 0 ? $0 : nil } }
    func weapi(path: String, payload: [String: Any]) async throws -> Data {
        try await endpoint.request(path, offset: payload["offset"] as? Int ?? 0, limit: payload["limit"] as? Int ?? 50)
    }
    func decodeBusinessResponse<T: Decodable & Sendable>(_ data: Data, authenticatedRequest: Bool) async throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }
    func catalogTrack(from song: FixtureSong) -> MusicTrackSnapshot? { .init(id: String(song.id), source: .netease) }
    func catalogAlbum(from song: FixtureSong) -> MusicAlbumSnapshot? { .init(id: String(song.id)) }
'''
(out / 'NeteaseFixture.swift').write_text(fixture + methods + '\n}\n')
catalog = catalog_source.read_text()
a = catalog.index('    func albumTracks(\n        for albumID:')
b = catalog.index('    func artistContent(', a)
facade = catalog[a:b]
a = catalog.index('    func artistContent(\n        for artistID:')
b = catalog.index('    func artistTrackSources(', a)
facade += catalog[a:b]
(out / 'CatalogFacade.swift').write_text('import Foundation\nnonisolated struct CatalogFacade {\n    let registry: FixtureRegistry\n' + facade + '\n}\n')
PY
xcrun swiftc -O -parse-as-library -swift-version 6 -strict-concurrency=complete \
    -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
    "$project_root/Miulu/Services/Storage/CatalogSnapshotLoader.swift" \
    "$project_root/Miulu/Services/Storage/CatalogPlaylistSnapshots.swift" \
    "${MIULU_RESPONSE_CACHE_SOURCE:-$project_root/Miulu/Services/Storage/CatalogResponseCache.swift}" \
    "$probe_dir/NeteaseFixture.swift" "$probe_dir/CatalogFacade.swift" \
    "$project_root/script/check_catalog_request_cache.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
