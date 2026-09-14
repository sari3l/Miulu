import Foundation
import SwiftData

@MainActor
enum LocalLibraryIdentityStore {
    /// Display-only albums still need a persistent favorite without inventing a provider ID.
    static func albumRecord(for group: LibraryAlbumGroup, in context: ModelContext) throws -> LocalAlbumRecord {
        if let record = group.album?.localRecord { return record }
        let key = "library-group:" + group.id
        let descriptor = FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.matchKey == key })
        if let record = try context.fetch(descriptor).first { return record }
        let record = LocalAlbumRecord(matchKey: key)
        record.artworkURL = group.artworkURL
        context.insert(record)
        if let album = group.album { album.localRecord = record }
        try context.save()
        return record
    }

    /// Only cross-source recordings with matching title, full artist credits,
    /// album and near-equal duration are linked automatically. Ambiguity stays separate.
    static func reconcile(in context: ModelContext) throws {
        let tracks = try context.fetch(FetchDescriptor<Track>()).sorted { $0.addedAt < $1.addedAt }
        let records = try context.fetch(FetchDescriptor<LocalTrackRecord>())
        var recordsByKey = Dictionary(grouping: records, by: { $0.matchKey })
        for track in tracks where track.localRecord == nil {
            let credits = track.artistNames.isEmpty ? track.artists.map(\.name) : track.artistNames
            let key = LibraryIdentityKey.joined([track.name, track.albumName] + credits.map(LibraryIdentityKey.normalized).sorted())
            let candidates = (recordsByKey[key] ?? []).filter { record in
                record.matchKey == key && !track.name.isEmpty && !track.albumName.isEmpty && !credits.isEmpty
                    && !record.variants.isEmpty
                    && record.variants.allSatisfy { $0.source != track.source && $0.duration > 0 && track.duration > 0 && abs($0.duration - track.duration) <= 2 }
                    && !record.variants.contains { $0.source == track.source }
            }
            let record: LocalTrackRecord
            if candidates.count == 1 {
                record = candidates[0]
            } else {
                record = LocalTrackRecord(matchKey: key)
                context.insert(record)
                recordsByKey[key, default: []].append(record)
            }
            if record.artworkURL == nil { record.artworkURL = track.pictureID ?? track.album?.pictureID }
            track.localRecord = record
            if !record.variants.contains(where: { $0.localID == track.localID }) { record.variants.append(track) }
        }

        // A shared recording is evidence for linking its album and artist mappings.
        // Names alone never merge unrelated artists or different album editions.
        for track in tracks {
            if let record = track.localRecord, record.artworkURL == nil {
                record.artworkURL = track.pictureID ?? track.album?.pictureID
            }
            let siblings = track.localRecord?.variants ?? [track]
            if let album = track.album {
                let key = LibraryIdentityKey.joined([album.name])
                let matches = siblings.compactMap(\.album).filter {
                    LibraryIdentityKey.joined([$0.name]) == key
                        && ($0.yearText.isEmpty || album.yearText.isEmpty || $0.yearText == album.yearText)
                }
                let record = matches.compactMap(\.localRecord)
                    .min { $0.localID.uuidString < $1.localID.uuidString }
                    ?? LocalAlbumRecord(matchKey: key)
                if record.modelContext == nil { context.insert(record) }
                if record.artworkURL == nil { record.artworkURL = matches.compactMap(\.pictureID).first }
                for match in matches {
                    record.isFavorite = record.isFavorite || (match.localRecord?.isFavorite ?? false)
                    let variants = match.localRecord?.variants ?? [match]
                    for variant in variants {
                        variant.localRecord = record
                        if !record.variants.contains(where: { $0.localID == variant.localID }) { record.variants.append(variant) }
                    }
                }
            }
            for artist in track.artists {
                let key = LibraryIdentityKey.normalized(artist.name)
                let matches = siblings.flatMap(\.artists).filter { LibraryIdentityKey.normalized($0.name) == key }
                let record = matches.compactMap(\.localRecord)
                    .min { $0.localID.uuidString < $1.localID.uuidString }
                    ?? LocalArtistRecord(matchKey: key)
                if record.modelContext == nil { context.insert(record) }
                if record.artworkURL == nil, let source = matches.first(where: { $0.artworkURL != nil }) {
                    record.artworkURL = source.artworkURL
                    record.artworkSourceRaw = source.sourceRaw
                    record.artworkProviderID = source.providerID
                }
                for match in matches {
                    record.isFavorite = record.isFavorite || (match.localRecord?.isFavorite ?? false)
                    let variants = match.localRecord?.variants ?? [match]
                    for variant in variants {
                        variant.localRecord = record
                        if !record.variants.contains(where: { $0.localID == variant.localID }) { record.variants.append(variant) }
                    }
                }
            }
        }
        try context.save()
    }
}
