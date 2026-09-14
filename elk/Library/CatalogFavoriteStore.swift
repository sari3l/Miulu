import Foundation
import SwiftData

/// Materializes catalogue identities without adding any songs to a playlist.
@MainActor
enum CatalogFavoriteStore {
    static func prepare(tracks: [MusicTrackSnapshot], in context: ModelContext) throws {
        for track in tracks { _ = try CatalogSearchImporter.track(from: track, in: context) }
        if !tracks.isEmpty { try LocalLibraryIdentityStore.reconcile(in: context) }
    }

    static func artist(_ snapshot: MusicArtistSnapshot, in context: ModelContext) throws -> Artist {
        let source = snapshot.source.rawValue
        let id = snapshot.providerID
        let matches = try context.fetch(FetchDescriptor<Artist>(predicate: #Predicate { $0.sourceRaw == source && $0.providerID == id }))
        let artist = matches.first ?? Artist(source: snapshot.source, providerID: id, name: snapshot.name,
                                            pictureID: snapshot.artworkURL, isInLibrary: false)
        if artist.modelContext == nil { context.insert(artist) }
        if artist.localRecord == nil {
            let record = LocalArtistRecord(matchKey: LibraryIdentityKey.normalized(snapshot.name))
            context.insert(record)
            record.artworkURL = snapshot.artworkURL
            artist.localRecord = record
            record.variants = [artist]
        }
        try context.save()
        return artist
    }

    static func album(_ snapshot: MusicAlbumSnapshot, in context: ModelContext) throws -> Album {
        let source = snapshot.source.rawValue
        let id = snapshot.providerID
        let matches = try context.fetch(FetchDescriptor<Album>(predicate: #Predicate { $0.sourceRaw == source && $0.providerID == id }))
        let album = matches.first ?? Album(source: snapshot.source, providerID: id, name: snapshot.title,
                                          pictureID: snapshot.artworkURL, isInLibrary: false)
        if album.modelContext == nil { context.insert(album) }
        if album.artist == nil, let credit = snapshot.artists.first {
            album.artist = try artist(credit, in: context)
        }
        if album.localRecord == nil {
            let record = LocalAlbumRecord(matchKey: LibraryIdentityKey.joined([snapshot.title]))
            context.insert(record)
            record.artworkURL = snapshot.artworkURL
            album.localRecord = record
            record.variants = [album]
        }
        try context.save()
        return album
    }
}
