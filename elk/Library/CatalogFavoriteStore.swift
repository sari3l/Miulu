import Foundation
import SwiftData

/// Materializes catalogue identities without adding any songs to a playlist.
@MainActor
enum CatalogFavoriteStore {
    static func prepare(tracks: [MusicTrackSnapshot], in context: ModelContext) throws {
        guard !tracks.isEmpty else { return }
        let existing = try context.fetch(FetchDescriptor<Track>())
        let prepared = Set(existing.filter { $0.localRecord != nil }.map(\.sourceIdentity))
        let missing = tracks.filter { !prepared.contains("\($0.source.rawValue):\($0.playbackID)") }
        guard !missing.isEmpty else { return }
        for track in missing { _ = try CatalogSearchImporter.track(from: track, in: context) }
        try LocalLibraryIdentityStore.reconcile(in: context)
    }

    static func artist(_ snapshot: MusicArtistSnapshot, in context: ModelContext) throws -> Artist {
        let source = snapshot.source.rawValue
        let id = snapshot.providerID
        let matches = try context.fetch(FetchDescriptor<Artist>(predicate: #Predicate { $0.sourceRaw == source && $0.providerID == id }))
        if let artist = matches.first, let record = artist.localRecord {
            let data = try mergedIDs(snapshot.providerIDs, existing: record.providerReferencesData)
            if record.providerReferencesData != data { record.providerReferencesData = data }
            return artist
        }
        let artist = matches.first ?? Artist(source: snapshot.source, providerID: id, name: snapshot.name,
                                            pictureID: snapshot.artworkURL, isInLibrary: false)
        if artist.modelContext == nil { context.insert(artist) }
        if artist.localRecord == nil {
            let mappings = Set(snapshot.providerIDs)
            let records = try context.fetch(FetchDescriptor<LocalArtistRecord>())
            let record = records.first { record in
                let saved = (record.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? [])
                    + record.variants.map { CatalogEntityID(source: $0.source, kind: .artist, providerID: $0.providerID) }
                return !mappings.isDisjoint(with: saved)
            } ?? LocalArtistRecord(matchKey: LibraryIdentityKey.normalized(snapshot.name))
            if record.modelContext == nil { context.insert(record) }
            record.artworkURL = snapshot.artworkURL
            let data = try mergedIDs(snapshot.providerIDs, existing: record.providerReferencesData)
            if record.providerReferencesData != data { record.providerReferencesData = data }
            artist.localRecord = record
            if !record.variants.contains(where: { $0.localID == artist.localID }) { record.variants.append(artist) }
        }
        try context.save()
        return artist
    }

    static func album(_ snapshot: MusicAlbumSnapshot, in context: ModelContext) throws -> Album {
        let source = snapshot.source.rawValue
        let id = snapshot.providerID
        let matches = try context.fetch(FetchDescriptor<Album>(predicate: #Predicate { $0.sourceRaw == source && $0.providerID == id }))
        if let album = matches.first, let record = album.localRecord {
            let data = try mergedIDs(snapshot.providerIDs, existing: record.providerReferencesData)
            if record.providerReferencesData != data { record.providerReferencesData = data }
            return album
        }
        let album = matches.first ?? Album(source: snapshot.source, providerID: id, name: snapshot.title,
                                          pictureID: snapshot.artworkURL, isInLibrary: false)
        if album.modelContext == nil { context.insert(album) }
        if album.artist == nil, let credit = snapshot.artists.first {
            album.artist = try artist(credit, in: context)
        }
        if album.localRecord == nil {
            let mappings = Set(snapshot.providerIDs)
            let records = try context.fetch(FetchDescriptor<LocalAlbumRecord>())
            let record = records.first { record in
                let saved = (record.providerReferencesData.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? [])
                    + record.variants.map { CatalogEntityID(source: $0.source, kind: .album, providerID: $0.providerID) }
                return !mappings.isDisjoint(with: saved)
            } ?? LocalAlbumRecord(matchKey: LibraryIdentityKey.joined([snapshot.title]))
            if record.modelContext == nil { context.insert(record) }
            record.artworkURL = snapshot.artworkURL
            let data = try mergedIDs(snapshot.providerIDs, existing: record.providerReferencesData)
            if record.providerReferencesData != data { record.providerReferencesData = data }
            album.localRecord = record
            if !record.variants.contains(where: { $0.localID == album.localID }) { record.variants.append(album) }
        }
        try context.save()
        return album
    }
    private static func mergedIDs(_ ids: [CatalogEntityID], existing: Data?) throws -> Data {
        let previous = existing.flatMap { try? JSONDecoder().decode([CatalogEntityID].self, from: $0) } ?? []
        let combined = Array(Set(previous + ids)).sorted { UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1) }
        return try JSONEncoder().encode(combined)
    }

}
