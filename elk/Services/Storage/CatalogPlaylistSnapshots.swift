import Foundation

nonisolated enum CatalogPlaylistSnapshots {
    struct Key: Hashable, Sendable {
        let namespace: UUID
        let source: CatalogSource
        let playlistID: String
        let contextID: String
        let isPublic: Bool
    }

    private static let cache = CatalogSnapshotLoader<Key, [MusicTrackSnapshot]>(
        maximumCost: 10_000, cost: { $0.count }
    )

    static func value(for key: Key, forceRefresh: Bool = false,
                      load: @escaping @Sendable () async throws -> [MusicTrackSnapshot]) async throws -> [MusicTrackSnapshot] {
        try await cache.value(for: key, forceRefresh: forceRefresh) {
            try await validated(source: key.source, load: load)
        }
    }

    @concurrent
    static func validated(source: CatalogSource,
                          load: @escaping @Sendable () async throws -> [MusicTrackSnapshot]) async throws -> [MusicTrackSnapshot] {
        let tracks = try await load()
        try Task.checkCancellation()
        var seen = Set<String>()
        var unique: [MusicTrackSnapshot] = []
        unique.reserveCapacity(tracks.count)
        for (index, track) in tracks.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard track.source == source else { throw MusicServiceError.invalidResponse }
            if seen.insert(track.id).inserted { unique.append(track) }
        }
        return unique
    }

    static func clear() async { await cache.clear() }
}
