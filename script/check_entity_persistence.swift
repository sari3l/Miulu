import Foundation
import SwiftData
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
nonisolated enum LibraryCollectionStore { enum CollectionError: Error { case missingTrack } }
@main struct EntityProbe {
    static func require(_ condition: Bool) { precondition(condition) }
    static let legacyID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    static func song(_ source: CatalogSource) -> MusicTrackSnapshot {
        let artist = MusicArtistSnapshot(source: source, providerID: "new-artist-\(source.rawValue)", name: "歌手")
        return MusicTrackSnapshot(source: source, catalogID: "new-\(source.rawValue)", playbackID: "new-play-\(source.rawValue)",
                                  title: "新歌", artists: ["歌手"], album: "新专辑", pictureID: nil, lyricID: nil, duration: 200,
                                  artistSnapshots: [artist], albumSnapshot: MusicAlbumSnapshot(source: source, providerID: "new-album-\(source.rawValue)", title: "新专辑", artists: [artist]))
    }
    @MainActor static func main() async throws {
        let container = try ModelContainer(for: Schema(MiuluSchema.models), configurations: [ModelConfiguration(url: URL(fileURLWithPath: CommandLine.arguments[1]))])
        let context = ModelContext(container)
        if CommandLine.arguments.contains("--reopen") {
            let records = try context.fetch(FetchDescriptor<LocalTrackRecord>())
            let legacy = records.first { $0.localID == legacyID }!
            precondition(legacy.title == "夜曲" && legacy.playCount == 5 && legacy.isFavorite)
            precondition(legacy.album?.isFavorite == true && legacy.artists.first?.isFavorite == true)
            let local = records.first { $0.title == "本地录音" }!
            precondition(local.album?.isFavorite == true && local.localStreamURL == "file:///fixture/local.m4a")
            precondition(local.embeddedLyrics == "[00:00]本地歌词" && local.isFavorite)
            require(try context.fetchCount(FetchDescriptor<Track>()) == 0)
            try await LibraryReadStore.reload(in: context)
            let read = LibraryReadStore.shared(in: context).snapshot
            let display = read.displayTrack(id: legacyID)!
            precondition(display.entityRecord == nil && display.localRecord == nil && display.canonicalID == legacyID)
            precondition(display.isFavorite && display.libraryPlayCount == 5 && display.album?.displayValue?.isFavorite == true)
            print("PASS: reopened migrated entity store without provider rows")
            return
        }
        try LocalLibraryIdentityStore.reconcile(in: context)
        let records = try context.fetch(FetchDescriptor<LocalTrackRecord>())
        let legacy = records.first { $0.localID == legacyID }!
        precondition(legacy.title == "夜曲" && legacy.playCount == 5)
        let recent = try context.fetch(FetchDescriptor<Playlist>()).first { $0.kind == .recentlyPlayed }!
        RecentPlaybackHistory.normalize(recent, in: context)
        precondition(recent.entries.count == 1 && recent.entries[0].recentPlayCount == 5)
        try LocalEntityStore.clearLegacyCache(in: context)
        try LocalLibraryIdentityStore.reconcile(in: context)
        precondition(legacy.playCount == 5 && legacy.isFavorite && legacy.providerReferences.count == 2)
        precondition(legacy.album?.isFavorite == true && legacy.artists.first?.isFavorite == true)
        let local = records.first { $0.title == "本地录音" }!
        precondition(local.album?.isFavorite == true && local.album?.providerIDs.isEmpty == true)
        precondition(local.projection().streamURL == "file:///fixture/local.m4a" && local.isFavorite)
        let remote = try context.fetch(FetchDescriptor<Playlist>()).first { $0.ownership == .account }!
        precondition(remote.entries[0].record === legacy && remote.entries[0].track == nil)
        precondition(remote.entries[0].resolvedTrack?.providerID == "song-netease", "Remote mutations keep the original ID even when QQ wins playback priority")
        let first = try CatalogSearchImporter.track(from: song(.netease), in: context)
        let second = try CatalogSearchImporter.track(from: song(.qq), in: context)
        let record = first.identityRecord!
        precondition(second.identityRecord === record && record.providerReferences.count == 2)
        let favorites = try context.fetch(FetchDescriptor<Playlist>()).first { $0.kind == .favorites }!
        let entry = PlaylistEntry(position: 2, playlist: favorites, track: first)
        context.insert(entry)
        RecentPlaybackHistory.record(second, in: recent, context: context, playedAt: .now)
        precondition(record.playCount == 1 && first.isFavorite && second.isFavorite)
        precondition(entry.track == nil && entry.record === record)
        require(try context.fetchCount(FetchDescriptor<Track>()) == 0)
        require(try context.fetchCount(FetchDescriptor<Album>()) == 0)
        require(try context.fetchCount(FetchDescriptor<Artist>()) == 0)
        let id = record.localID
        record.providerReferencesData = nil
        try context.save()
        precondition(entry.resolvedTrack?.name == "新歌" && record.localID == id && record.isFavorite && record.playCount == 1)
        precondition(LocalEntityStore.snapshot(record).providerReferences.isEmpty, "Zero mappings do not invent a local or provider endpoint")
        let future = CatalogSource(rawValue: "future-service")!
        try LocalEntityStore.link(song(future).providerReferences, to: record)
        try context.save()
        precondition(record.providerReferences[0].id.source.rawValue == "future-service")
        let cache = CatalogResponseCache(maximumBytes: 64, maximumEntries: 2)
        await cache.insert("one", for: "one")
        await cache.insert("two", for: "two")
        let one = await cache.value(for: "one", as: String.self)
        precondition(one == "one")
        await cache.insert("three", for: "three")
        let two = await cache.value(for: "two", as: String.self)
        precondition(two == nil)
        await cache.insert(String(repeating: "x", count: 1000), for: "large")
        let bytes = await cache.byteCount
        precondition(bytes <= 64)
        await cache.clear()
        precondition(record.isFavorite && record.playCount == 1 && entry.record === record)
        await cache.insert("expired", for: "expired", lifetime: -1)
        let expired = await cache.value(for: "expired", as: String.self)
        precondition(expired == nil)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let read = LibraryReadStore.shared(in: context).snapshot
        let display = read.displayTrack(id: id)!
        precondition(display.entityRecord == nil && display.localRecord == nil && display.modelContext == nil)
        precondition(display.isFavorite && display.libraryPlayCount == 1)
        precondition(display.displayValue?.providerReferences.first?.id.source.rawValue == "future-service")
        let localDisplay = read.displayTrack(id: local.localID)!
        precondition(localDisplay.streamURL == "file:///fixture/local.m4a" && localDisplay.lyrics == "[00:00]本地歌词")
        print("PASS: v2 migration, stable UUIDs, entity-owned membership/counts/favorites, no provider rows, source-less entities, future sources, bounded cache and safe eviction")
    }
}
