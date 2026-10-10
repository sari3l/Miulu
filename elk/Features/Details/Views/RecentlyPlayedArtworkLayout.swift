import Foundation

/// Quantizes listening shares into complete square tilings. Using a bounded
/// grid keeps every visible cover legible, without slivers or repeated images.
nonisolated struct RecentlyPlayedArtworkLayout: Equatable {
    struct Artwork: Identifiable, Equatable {
        let id: String
        let title: String
        let url: String
        var playCount: Int
        var lastPlayedAt: Date
    }

    struct Tile: Identifiable, Equatable {
        let artwork: Artwork
        let column: Int
        let row: Int
        let side: Int
        var id: String { artwork.id }
    }

    let gridSize: Int
    let tiles: [Tile]

    static func make(from artwork: [Artwork]) -> Self {
        let ranked = artwork.filter { $0.playCount > 0 && !$0.url.isEmpty }.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.lastPlayedAt != $1.lastPlayedAt { return $0.lastPlayedAt > $1.lastPlayedAt }
            return $0.id < $1.id
        }
        guard !ranked.isEmpty else { return Self(gridSize: 1, tiles: []) }
        let total = ranked.reduce(0.0) { $0 + Double($1.playCount) }
        let candidates = [
            Template(gridSize: 1, squares: [(0, 0, 1)]),
            Template(gridSize: 2, squares: uniformSquares(side: 2)),
            Template(gridSize: 3, squares: [(0, 0, 2), (2, 0, 1), (2, 1, 1), (0, 2, 1), (1, 2, 1), (2, 2, 1)]),
            Template(gridSize: 3, squares: uniformSquares(side: 3)),
        ].filter { $0.squares.count <= ranked.count }
        let best = candidates.min { error($0, ranked: ranked, total: total) < error($1, ranked: ranked, total: total) }!
        let tiles = zip(ranked, best.squares).map { artwork, square in
            Tile(artwork: artwork, column: square.column, row: square.row, side: square.side)
        }
        return Self(gridSize: best.gridSize, tiles: tiles)
    }

    private struct Template {
        let gridSize: Int
        let squares: [(column: Int, row: Int, side: Int)]
    }

    private static func uniformSquares(side: Int) -> [(Int, Int, Int)] {
        (0..<side).flatMap { row in (0..<side).map { column in (column, row, 1) } }
    }

    /// Total absolute area error includes omitted artwork. A very dominant
    /// cover can therefore occupy the whole square instead of inflating tiny ones.
    private static func error(_ template: Template, ranked: [Artwork], total: Double) -> Double {
        ranked.enumerated().reduce(0) { result, item in
            let (index, artwork) = item
            let area = index < template.squares.count
                ? Double(template.squares[index].side * template.squares[index].side) / Double(template.gridSize * template.gridSize)
                : 0
            return result + abs(area - Double(artwork.playCount) / total)
        }
    }
}

extension RecentlyPlayedArtworkLayout {
    @MainActor
    static func make(from entries: [LibraryEntryValue], snapshot: LibraryReadSnapshot) -> Self {
        var artwork: [String: Artwork] = [:]
        var albumKeys: [String: String] = [:]
        // Prefer the most recent cover if one album has several image URLs.
        let recent = entries.sorted { ($0.lastPlayedAt ?? $0.addedAt) > ($1.lastPlayedAt ?? $1.addedAt) }
        for entry in recent {
            guard let track = entry.resolvedTrack(in: snapshot), let url = track.coverURL, !url.isEmpty else { continue }
            let albumKey = LibraryAlbumGroup.key(track)
            let key = albumKeys[albumKey] ?? url
            albumKeys[albumKey] = key
            let count = max(1, entry.recentPlayCount)
            let date = entry.lastPlayedAt ?? entry.addedAt
            if var existing = artwork[key] {
                existing.playCount += count
                existing.lastPlayedAt = max(existing.lastPlayedAt, date)
                artwork[key] = existing
            } else {
                artwork[key] = Artwork(id: key, title: track.albumName.isEmpty ? track.name : track.albumName,
                                       url: url, playCount: count, lastPlayedAt: date)
            }
        }
        return make(from: Array(artwork.values))
    }
}
