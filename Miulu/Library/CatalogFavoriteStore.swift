import Foundation
import SwiftData

@MainActor
enum CatalogFavoriteStore {
    nonisolated enum LocalTarget: Hashable, Sendable {
        case artist(UUID)
        case album(UUID)
    }

    static func prepare(tracks: [MusicTrackSnapshot], in context: ModelContext) async throws {
        try await CatalogSearchImporter.write(in: context) { context, engine in
            for snapshot in tracks { _ = try CatalogSearchImporter.track(from: snapshot, in: context, engine: engine) }
        }
    }

    static func artist(_ snapshot: MusicArtistSnapshot, in context: ModelContext) async throws -> Artist {
        let id = try await CatalogSearchImporter.write(in: context) { context, engine in
            try engine.artist(snapshot, in: context).localID
        }
        guard let value = LibraryReadStore.shared(in: context).snapshot.displayArtist(id: id, source: snapshot.source) else { throw CancellationError() }
        return value
    }

    static func album(_ snapshot: MusicAlbumSnapshot, in context: ModelContext) async throws -> Album {
        let id = try await CatalogSearchImporter.write(in: context) { context, engine in
            try engine.album(snapshot, in: context).localID
        }
        guard let value = LibraryReadStore.shared(in: context).snapshot.displayAlbum(id: id, source: snapshot.source) else { throw CancellationError() }
        return value
    }

    static func toggleFavorite(_ snapshot: MusicArtistSnapshot, in context: ModelContext) async throws {
        try await CatalogSearchImporter.write(in: context) { context, engine in try engine.artist(snapshot, in: context).isFavorite.toggle() }
    }
    static func toggleFavorite(_ snapshot: MusicAlbumSnapshot, in context: ModelContext) async throws {
        try await CatalogSearchImporter.write(in: context) { context, engine in try engine.album(snapshot, in: context).isFavorite.toggle() }
    }
    static func setFavorite(_ isFavorite: Bool, for snapshot: MusicArtistSnapshot, in context: ModelContext) async throws {
        try await CatalogSearchImporter.write(in: context) { context, engine in try engine.artist(snapshot, in: context).isFavorite = isFavorite }
    }
    static func setFavorite(_ isFavorite: Bool, for snapshot: MusicAlbumSnapshot, in context: ModelContext) async throws {
        try await CatalogSearchImporter.write(in: context) { context, engine in try engine.album(snapshot, in: context).isFavorite = isFavorite }
    }
    static func setFavorite(_ isFavorite: Bool, for target: LocalTarget, in context: ModelContext) async throws {
        try await edit(target, in: context) { _ in isFavorite }
    }
    static func toggleFavorite(_ target: LocalTarget, in context: ModelContext) async throws {
        try await edit(target, in: context) { !$0 }
    }
    private static func edit(_ target: LocalTarget, in context: ModelContext,
                             value: @escaping @Sendable (Bool) -> Bool) async throws {
        let readScope: LibraryReadUpdateScope
        switch target {
        case .artist(let id): readScope = .canonicalFavorite(.artist, id)
        case .album(let id): readScope = .canonicalFavorite(.album, id)
        }
        try await CatalogSearchImporter.write(in: context, readScope: readScope) { context, engine in
            switch target {
            case .artist(let requested):
                guard let id = try engine.resolve(.artist, id: requested, in: context),
                      let record = try context.fetch(FetchDescriptor<LocalArtistRecord>(predicate: #Predicate { $0.localID == id })).first else { throw CancellationError() }
                engine.capture(record)
                record.isFavorite = value(record.isFavorite)
            case .album(let requested):
                guard let id = try engine.resolve(.album, id: requested, in: context),
                      let record = try context.fetch(FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.localID == id })).first else { throw CancellationError() }
                engine.capture(record)
                record.isFavorite = value(record.isFavorite)
            }
        }
    }

    /// Preserve the library's fallback album identity without fabricating a
    /// provider album ID. Deleted selected tracks are never imported again.
    static func prepareAlbum(groupID: String, title: String, artistName: String, artworkURL: String?,
                             trackIDs: [UUID], in context: ModelContext) async throws -> LibraryAlbumValue {
        let id = try await CatalogSearchImporter.write(in: context) { context, engine in
            var records: [LocalTrackRecord] = []
            for requested in trackIDs {
                guard let id = try engine.resolve(.track, id: requested, in: context),
                      let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == id })).first else { throw CancellationError() }
                records.append(record)
            }
            if let album = records.compactMap(\.album).first { return album.localID }
            let key = "library-group:" + groupID
            if let existing = try context.fetch(FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.matchKey == key })).first {
                return existing.localID
            }
            let album = LocalAlbumRecord(matchKey: key)
            album.title = title
            album.artworkURL = artworkURL
            context.insert(album)
            engine.capture(album)
            return album.localID
        }
        guard let album = LibraryReadStore.shared(in: context).snapshot.albumsByID[id] else { throw CancellationError() }
        return album
    }
}
