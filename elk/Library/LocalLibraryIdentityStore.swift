import Foundation
import SwiftData

@MainActor
enum LocalLibraryIdentityStore {
    /// Display-only albums still need a persistent favorite without inventing a provider ID.
    static func albumRecord(for group: LibraryAlbumGroup, in context: ModelContext) throws -> LocalAlbumRecord {
        if let canonicalID = group.album?.canonicalID,
           let id = try LocalEntityStore.engine(in: context).resolve(.album, id: canonicalID, in: context),
           let record = try context.fetch(FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.localID == id })).first {
            return record
        }
        if let record = group.album?.identityRecord { return record }
        let key = "library-group:" + group.id
        let descriptor = FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.matchKey == key })
        if let record = try context.fetch(descriptor).first { return record }
        let record = LocalAlbumRecord(matchKey: key)
        record.title = group.title
        record.artworkURL = group.artworkURL
        context.insert(record)
        if let album = group.album, album.displayValue == nil {
            if album.modelContext == nil { album.entityRecord = record }
            else { album.localRecord = record }
        }
        try context.save()
        return record
    }

    static func reconcile(in context: ModelContext) throws {
        try LocalEntityStore.engine(in: context).reconcileLegacyIdentities(in: context)
    }

}
