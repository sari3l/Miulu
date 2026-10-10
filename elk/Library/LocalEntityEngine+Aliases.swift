import Foundation
import SwiftData

nonisolated extension LocalEntityEngine {
    /// Resolve queued/persisted command IDs against the current transaction,
    /// including redirects created by earlier commits. The terminal must exist.
    func resolve(_ kind: LibraryIdentityKind, id: UUID, in context: ModelContext) throws -> UUID? {
        var current = id
        var visited = Set<UUID>()
        if kind == .track || kind == .album || kind == .artist {
            while true {
                guard visited.insert(current).inserted else { throw BackgroundLibraryWriteError.invalidIdentityAlias }
                let key = LibraryIdentityAlias.key(kind: kind, id: current)
                var fetch = FetchDescriptor<LibraryIdentityAlias>(predicate: #Predicate { $0.key == key })
                fetch.fetchLimit = 1
                guard let alias = try context.fetch(fetch).first, !alias.isDeleted else { break }
                current = alias.survivorID
            }
        }
        let target = current
        switch kind {
        case .track: return try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == target })).first(where: { !$0.isDeleted })?.localID
        case .album: return try context.fetch(FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.localID == target })).first(where: { !$0.isDeleted })?.localID
        case .artist: return try context.fetch(FetchDescriptor<LocalArtistRecord>(predicate: #Predicate { $0.localID == target })).first(where: { !$0.isDeleted })?.localID
        case .playlist: return try context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == target })).first(where: { !$0.isDeleted })?.localID
        case .entry: return try context.fetch(FetchDescriptor<PlaylistEntry>(predicate: #Predicate { $0.localID == target })).first(where: { !$0.isDeleted })?.localID
        case .genre: return try context.fetch(FetchDescriptor<Genre>(predicate: #Predicate { $0.localID == target })).first(where: { !$0.isDeleted })?.localID
        }
    }

    func recordAlias(_ kind: LibraryIdentityKind, from retiredID: UUID, to survivorID: UUID, in context: ModelContext) throws {
        guard retiredID != survivorID else { return }
        let raw = kind.rawValue
        let key = LibraryIdentityAlias.key(kind: kind, id: retiredID)
        var fetch = FetchDescriptor<LibraryIdentityAlias>(predicate: #Predicate { $0.key == key })
        fetch.fetchLimit = 1
        if let existing = try context.fetch(fetch).first { existing.survivorID = survivorID }
        else { context.insert(LibraryIdentityAlias(kind: kind, retiredID: retiredID, survivorID: survivorID)) }
        // Compress predecessor chains in the same transaction, not at read time.
        let ancestors = try context.fetch(FetchDescriptor<LibraryIdentityAlias>(predicate: #Predicate {
            $0.kindRaw == raw && $0.survivorID == retiredID
        }))
        for alias in ancestors { alias.survivorID = survivorID }
        captureRedirect(kind, retiredID: retiredID, survivorID: survivorID)
    }

    /// Freeze values before the only durable save. A successful commit can
    /// always return this snapshot even if the waiting screen gets cancelled.
    func commitReceipt(in context: ModelContext, baseline: LibraryReadSnapshot? = nil,
                       readScope: LibraryReadUpdateScope = .full) throws -> LibraryWriteReceipt {
        let incremental = try LibraryReadSnapshot.captureIncrementally(in: context, baseline: baseline, scope: readScope)
        var result = capturePendingChanges(in: context, shallowValues: incremental != nil)
        if let incremental {
            result.usedIncrementalSnapshot = true
            result.expectedBaseRevision = baseline?.revision
            result.playlistIDs.formUnion(incremental.playlistIDs)
            result.entryIDs.formUnion(incremental.entryIDs)
            result.deletedEntryIDs.formUnion(incremental.deletedEntryIDs)
            result.trackIDs.formUnion(incremental.trackIDs)
            result.albumIDs.formUnion(incremental.albumIDs)
            result.artistIDs.formUnion(incremental.artistIDs)
        }
        for model in context.deletedModelsArray {
            switch model {
            case let value as LocalTrackRecord: result.deletedTrackIDs.insert(value.localID)
            case let value as LocalAlbumRecord: result.deletedAlbumIDs.insert(value.localID)
            case let value as LocalArtistRecord: result.deletedArtistIDs.insert(value.localID)
            case let value as PlaylistEntry: result.deletedEntryIDs.insert(value.localID)
            case let value as Playlist: result.deletedPlaylistIDs.insert(value.localID)
            case let value as Genre: result.deletedGenreIDs.insert(value.localID)
            default: break
            }
        }
        let snapshot = try incremental?.snapshot ?? LibraryReadSnapshot.capture(in: context)
        // Cascade participants may not appear in deletedModelsArray until save.
        // Captured roots absent from the final read graph are retired as well.
        result.deletedTrackIDs.formUnion(result.trackIDs.subtracting(snapshot.tracksByID.keys))
        result.deletedAlbumIDs.formUnion(result.albumIDs.subtracting(snapshot.albumsByID.keys))
        result.deletedArtistIDs.formUnion(result.artistIDs.subtracting(snapshot.artistsByID.keys))
        result.deletedEntryIDs.formUnion(result.entryIDs.subtracting(snapshot.entriesByID.keys))
        result.deletedPlaylistIDs.formUnion(result.playlistIDs.subtracting(snapshot.playlistsByID.keys))
        result.trackIDs.subtract(result.deletedTrackIDs)
        result.albumIDs.subtract(result.deletedAlbumIDs)
        result.artistIDs.subtract(result.deletedArtistIDs)
        result.entryIDs.subtract(result.deletedEntryIDs)
        result.playlistIDs.subtract(result.deletedPlaylistIDs)
        result.readSnapshot = snapshot
        return result
    }
}
