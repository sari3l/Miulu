import Foundation
import SwiftData

@MainActor
enum CatalogFavoriteStore {
    /// Kept for callers explicitly saving songs. Favoriting an artist/album
    /// never calls this or materializes its entire catalogue.
    static func prepare(tracks: [MusicTrackSnapshot], in context: ModelContext) throws {
        for snapshot in tracks { _ = try LocalEntityStore.track(snapshot, in: context) }
        try context.save()
    }

    static func artist(_ snapshot: MusicArtistSnapshot, in context: ModelContext) throws -> Artist {
        let record = try LocalEntityStore.artist(snapshot, in: context)
        try context.save()
        return record.projection(source: snapshot.source)
    }

    static func album(_ snapshot: MusicAlbumSnapshot, in context: ModelContext) throws -> Album {
        let record = try LocalEntityStore.album(snapshot, in: context)
        try context.save()
        return record.projection(source: snapshot.source)
    }
}
