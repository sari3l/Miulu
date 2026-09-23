import Foundation
import SwiftData

@MainActor
enum LocalLibraryIdentityStore {
    /// Display-only albums still need a persistent favorite without inventing a provider ID.
    static func albumRecord(for group: LibraryAlbumGroup, in context: ModelContext) throws -> LocalAlbumRecord {
        if let record = group.album?.identityRecord { return record }
        let key = "library-group:" + group.id
        let descriptor = FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.matchKey == key })
        if let record = try context.fetch(descriptor).first { return record }
        let record = LocalAlbumRecord(matchKey: key)
        record.title = group.title
        record.artworkURL = group.artworkURL
        context.insert(record)
        if let album = group.album {
            if album.modelContext == nil { album.entityRecord = record }
            else { album.localRecord = record }
        }
        try context.save()
        return record
    }

    /// Upgrade existing identities as well as newly imported provider endpoints.
    static func reconcile(in context: ModelContext) throws {
        try UnifiedRecordingStore.reconcile(in: context)
        let tracks = try context.fetch(FetchDescriptor<Track>()).sorted { $0.addedAt < $1.addedAt }

        // A shared recording is evidence for linking its album and artist mappings.
        // Names alone never merge unrelated artists or different album editions.
        for track in tracks {
            if let record = track.localRecord, record.artworkURL == nil {
                record.artworkURL = track.pictureID ?? track.album?.pictureID
            }
            let siblings = track.localRecord?.variants ?? [track]
            if let album = track.album {
                let key = UnifiedCatalogIdentity.normalized(album.name)
                let matches = siblings.compactMap(\.album).filter {
                    UnifiedCatalogIdentity.normalized($0.name) == key
                        && ($0.yearText.isEmpty || album.yearText.isEmpty || $0.yearText == album.yearText)
                }
                let oldRecords = UnifiedCatalogIdentity.unique(matches.compactMap(\.localRecord), by: \.localID)
                let record = oldRecords
                    .min { $0.localID.uuidString < $1.localID.uuidString }
                    ?? LocalAlbumRecord(matchKey: key)
                if record.modelContext == nil { context.insert(record) }
                if record.artworkURL == nil { record.artworkURL = matches.compactMap(\.pictureID).first }
                record.providerReferencesData = mergedProviderIDs([record.providerReferencesData] + matches.map { $0.localRecord?.providerReferencesData })
                for match in matches {
                    record.isFavorite = record.isFavorite || (match.localRecord?.isFavorite ?? false)
                    let variants = match.localRecord?.variants ?? [match]
                    for variant in variants {
                        variant.localRecord = record
                        if !record.variants.contains(where: { $0.localID == variant.localID }) { record.variants.append(variant) }
                    }
                }
                for obsolete in oldRecords where obsolete !== record && obsolete.variants.isEmpty {
                    context.delete(obsolete)
                }
            }
            for artist in track.artists {
                let key = UnifiedCatalogIdentity.artistCreditKey(artist.name)
                let matches = siblings.flatMap(\.artists).filter { UnifiedCatalogIdentity.artistCreditKey($0.name) == key }
                let oldRecords = UnifiedCatalogIdentity.unique(matches.compactMap(\.localRecord), by: \.localID)
                let record = oldRecords
                    .min { $0.localID.uuidString < $1.localID.uuidString }
                    ?? LocalArtistRecord(matchKey: key)
                if record.modelContext == nil { context.insert(record) }
                record.providerReferencesData = mergedProviderIDs([record.providerReferencesData] + matches.map { $0.localRecord?.providerReferencesData })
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
                for obsolete in oldRecords where obsolete !== record && obsolete.variants.isEmpty {
                    context.delete(obsolete)
                }
            }
        }
        try context.save()
        try LocalEntityStore.migrate(in: context)
    }

    private static func mergedProviderIDs(_ values: [Data?]) -> Data? {
        let ids = values.compactMap { $0 }.flatMap { (try? JSONDecoder().decode([CatalogEntityID].self, from: $0)) ?? [] }
        guard !ids.isEmpty else { return nil }
        let ordered = Set(ids).sorted { lhs, rhs in
            "\(lhs.source.rawValue):\(lhs.kind.rawValue):\(lhs.providerID)" < "\(rhs.source.rawValue):\(rhs.kind.rawValue):\(rhs.providerID)"
        }
        return try? JSONEncoder().encode(ordered)
    }
}
