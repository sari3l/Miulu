import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main struct RecentlyPlayedProbe {
    @MainActor static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        try checkHistory(url: url)
        try checkReload(url: url)
        if CommandLine.arguments.count > 2 {
            try checkMigration(url: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        try checkLimit()
        checkLayout()
        print("PASS: recent recording identity, legacy duplicate cleanup, counts, newest order, persistence, 200-song limit, album aggregation and square layouts")
    }

    @MainActor static func container(url: URL? = nil) throws -> ModelContainer {
        let configuration = url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: Schema(ElkSchema.models), configurations: [configuration])
    }

    @MainActor static func track(_ id: String, source: CatalogSource = .netease,
                                title: String = "雨爱", duration: Double = 260) -> Track {
        Track(source: source, providerID: id, playbackID: id, name: title, artistNames: ["杨丞琳"],
              albumID: "rain", albumName: "雨爱", pictureID: "https://example.com/rain.jpg", duration: duration)
    }

    @MainActor static func checkHistory(url: URL) throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        let playlist = Playlist(source: .mock, providerID: "recent", name: "最近播放", kind: .recentlyPlayed)
        let first = track("rain"), duplicate = track("rain"), otherSource = track("rain-qq", source: .qq)
        let live = track("live", title: "雨爱 (Live)")
        let otherDuration = track("different-recording", duration: 300)
        first.playCount = 3
        duplicate.playCount = 2
        otherSource.playCount = 4
        let old = Date(timeIntervalSince1970: 100)
        let newest = Date(timeIntervalSince1970: 500)
        for (offset, song) in [first, first, live, duplicate, otherDuration, otherSource].enumerated() {
            let date = song === otherSource ? newest : old.addingTimeInterval(Double(offset))
            context.insert(PlaylistEntry(position: offset, addedAt: date, lastPlayedAt: date, playlist: playlist, track: song))
        }
        RecentPlaybackHistory.normalize(playlist, in: context)
        try context.save()
        precondition(playlist.entries.count == 3, "Same provider duplicates and cross-source copies collapse; Live and differing recordings stay separate")
        precondition(playlist.orderedTracks.first === otherSource, "Newest playback keeps its provider and cover")
        precondition(playlist.orderedEntries.first?.recentPlayCount == 9, "Counters sum unique tracks, not duplicate rows")
        precondition(first.playCount == 3 && duplicate.playCount == 2 && otherSource.playCount == 4)
        let trackCount = try context.fetchCount(FetchDescriptor<Track>())
        precondition(trackCount == 5, "Cleanup only removes history membership")
        RecentPlaybackHistory.normalize(playlist, in: context)
        precondition(!context.hasChanges, "Repeated cleanup should not rewrite or recount history")

        RecentPlaybackHistory.record(first, in: playlist, context: context, playedAt: newest.addingTimeInterval(10))
        precondition(playlist.entries.count == 3 && playlist.orderedTracks.first === first)
        precondition(playlist.orderedEntries.first?.recentPlayCount == 10 && first.playCount == 4)
        RecentPlaybackHistory.record(live, in: playlist, context: context, playedAt: newest.addingTimeInterval(20))
        precondition(playlist.orderedTracks.first === live && playlist.orderedEntries.first?.recentPlayCount == 2)

        let linked = track("known-alias", source: .qq, title: "A different display title", duration: 0)
        let identity = LocalTrackRecord(matchKey: "explicit-mapping")
        context.insert(identity)
        first.localRecord = identity
        linked.localRecord = identity
        context.insert(linked)
        RecentPlaybackHistory.record(linked, in: playlist, context: context, playedAt: newest.addingTimeInterval(30))
        precondition(playlist.entries.count == 3 && playlist.orderedTracks.first === linked)
        precondition(playlist.orderedEntries.first?.recentPlayCount == 11, "Known identities override display metadata")
        let layout = RecentlyPlayedArtworkLayout.make(from: playlist.entries)
        precondition(layout.tiles.count == 1 && layout.tiles[0].artwork.playCount == 14,
                     "Several recordings from one album contribute to one cover")
        try context.save()
    }

    @MainActor static func checkReload(url: URL) throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        precondition(playlist.orderedEntries.map(\.recentPlayCount) == [11, 2, 1])
        RecentPlaybackHistory.normalize(playlist, in: context)
        precondition(playlist.entries.count == 3 && !context.hasChanges)
    }

    @MainActor static func checkMigration(url: URL) throws {
        let store = try container(url: url)
        let context = ModelContext(store)
        let playlist = try context.fetch(FetchDescriptor<Playlist>()).first!
        precondition(playlist.entries.count == 2 && playlist.entries.allSatisfy { $0.recentPlayCount == 0 })
        RecentPlaybackHistory.normalize(playlist, in: context)
        try context.save()
        precondition(playlist.entries.count == 1 && playlist.entries[0].recentPlayCount == 5,
                     "An actual pre-counter store must migrate without dropping listens")
        print("PASS: automatic migration from the old SwiftData schema")
    }

    @MainActor static func checkLimit() throws {
        let store = try container()
        let context = ModelContext(store)
        let playlist = Playlist(source: .mock, providerID: "limit", name: "最近播放", kind: .recentlyPlayed)
        for index in 0..<205 {
            let song = track("\(index)", title: "Song \(index)")
            let entry = PlaylistEntry(position: index, addedAt: Date(timeIntervalSince1970: Double(index)), playlist: playlist, track: song)
            entry.recentPlayCount = 1
            context.insert(entry)
        }
        RecentPlaybackHistory.normalize(playlist, in: context)
        precondition(playlist.entries.count == 200)
        precondition(playlist.orderedTracks.first?.name == "Song 204" && playlist.orderedTracks.last?.name == "Song 5")
        precondition(playlist.orderedEntries.map(\.position) == Array(0..<200))
    }

    static func checkLayout() {
        typealias Layout = RecentlyPlayedArtworkLayout
        func make(_ counts: [Int]) -> Layout {
            Layout.make(from: counts.enumerated().map { index, count in
                Layout.Artwork(id: "\(index)", title: "Album \(index)", url: "https://example.com/\(index).jpg",
                               playCount: count, lastPlayedAt: Date(timeIntervalSince1970: Double(-index)))
            })
        }
        precondition(make([]).tiles.isEmpty)
        precondition(make([10]).gridSize == 1)
        precondition(make([100, 1, 1, 1, 1, 1]).tiles.count == 1, "Tiny shares are omitted")
        precondition(make([1, 1, 1, 1]).gridSize == 2)
        let weighted = make([4, 1, 1, 1, 1, 1])
        precondition(weighted.gridSize == 3 && weighted.tiles.map(\.side) == [2, 1, 1, 1, 1, 1])
        precondition(make(Array(repeating: 1, count: 9)).tiles.count == 9)
        for counts in [[1, 1], [1, 1, 1], [8, 4, 2, 1, 1], [7, 3, 3, 2, 2, 1], Array(repeating: 1, count: 200)] {
            let layout = make(counts)
            var cells = Set<Int>()
            for tile in layout.tiles {
                precondition(tile.side > 0 && tile.column + tile.side <= layout.gridSize && tile.row + tile.side <= layout.gridSize)
                for row in tile.row..<(tile.row + tile.side) {
                    for column in tile.column..<(tile.column + tile.side) {
                        precondition(cells.insert(row * layout.gridSize + column).inserted, "Tiles must not overlap")
                    }
                }
            }
            precondition(cells.count == layout.gridSize * layout.gridSize, "No holes in the cover")
            precondition(Set(layout.tiles.map(\.id)).count == layout.tiles.count && layout.tiles.count <= 9)
            precondition(make(counts) == layout, "Layout is deterministic")
        }
    }
}
