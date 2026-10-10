import Foundation
import SwiftData

/// Startup migration uses the same identity and metadata policy as the legacy
/// UI entry points. `saveChanges: false` leaves one private transaction for the
/// startup writer to commit or roll back before any views hold these objects.
nonisolated extension LocalEntityEngine {
    func reconcileLegacyRecordings(in context: ModelContext) throws {
        let tracks = try context.fetch(FetchDescriptor<Track>()).sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt < $1.addedAt }
            return $0.localID.uuidString < $1.localID.uuidString
        }
        try linkLegacyRecordings(tracks, in: context)
    }

    func attachLegacyRecording(_ track: Track, snapshot: MusicTrackSnapshot, in context: ModelContext) throws {
        let key = Self.legacyMatchKey(snapshot)
        var records = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.matchKey == key }))
        if let existing = track.localRecord, !records.contains(where: { $0 === existing }) { records.append(existing) }
        var seen: Set<UUID> = [track.localID]
        let others = records.flatMap(\.variants).filter { seen.insert($0.localID).inserted }
        try linkLegacyRecordings([track] + others, snapshot: snapshot, in: context)
    }

    static func snapshot(_ track: Track) -> MusicTrackSnapshot {
        if let value = track.displayValue {
            return value.catalogSnapshot(reference: track.providerReference,
                                         artists: track.artists.compactMap(\.displayValue), album: track.album?.displayValue)
        }
        if let record = track.entityRecord { return Self.snapshot(record) }
        let credits = track.artistNames.isEmpty ? track.artists.map(\.name) : track.artistNames
        var snapshot = MusicTrackSnapshot(source: track.source, catalogID: track.providerID, playbackID: track.playbackID,
                                         providerType: track.providerType, title: track.name, artists: credits,
                                         album: track.albumName, pictureID: track.pictureID, lyricID: track.lyricID,
                                         duration: track.duration)
        snapshot.alternateProviders = Self.legacyReferences(track.localRecord?.providerReferencesData)
        return snapshot
    }

    private func linkLegacyRecordings(_ tracks: [Track], snapshot incoming: MusicTrackSnapshot? = nil, in context: ModelContext) throws {
        invalidateImportIndexes(in: context)
        let snapshots = tracks.enumerated().map { index, track in
            if index == 0, var incoming {
                incoming.alternateProviders = UnifiedCatalogIdentity.unique(
                    incoming.providerReferences + Self.legacyReferences(track.localRecord?.providerReferencesData), by: \.searchID)
                return incoming
            }
            return Self.snapshot(track)
        }
        var known: [String: String] = [:]
        for (index, track) in tracks.enumerated() {
            guard let record = track.localRecord else { continue }
            for ref in snapshots[index].providerReferences where known[ref.searchID] == nil {
                known[ref.searchID] = record.localID.uuidString
            }
        }
        for indices in UnifiedCatalogIdentity.recordingGroups(snapshots, knownIdentities: known) {
            let members = indices.map { tracks[$0] }
            let records = UnifiedCatalogIdentity.unique(members.compactMap(\.localRecord), by: \.localID)
                .sorted { $0.localID.uuidString < $1.localID.uuidString }
            let key = Self.legacyMatchKey(snapshots[indices[0]])
            let record = records.first ?? LocalTrackRecord(matchKey: key)
            if record.modelContext == nil { context.insert(record) }
            if record.matchKey != key { record.matchKey = key }
            if record.artworkURL == nil {
                record.artworkURL = records.compactMap(\.artworkURL).first
                    ?? members.compactMap { $0.pictureID ?? $0.album?.pictureID }.first
            }
            let refs = Self.legacyMergedReferences(
                records.flatMap { Self.legacyReferences($0.providerReferencesData) }
                    + indices.flatMap { snapshots[$0].providerReferences })
            if let data = try? JSONEncoder().encode(refs), record.providerReferencesData != data {
                record.providerReferencesData = data
            }
            // Move endpoints, not playlist entries: favorites, counts and provider
            // album routes all survive consolidation under the shared identity.
            for member in members where member.localRecord !== record {
                member.localRecord = record
                if !record.variants.contains(where: { $0 === member }) { record.variants.append(member) }
            }
            for obsolete in records where obsolete !== record && obsolete.variants.isEmpty {
                try checkActive()
                capture(obsolete)
                try recordAlias(.track, from: obsolete.localID, to: record.localID, in: context)
                record.playCount += obsolete.playCount
                for entry in obsolete.entries { entry.record = record }
                context.delete(obsolete)
            }
        }
    }

    private static func legacyMatchKey(_ snapshot: MusicTrackSnapshot) -> String {
        "recording:" + (UnifiedCatalogIdentity.recordingKey(title: snapshot.title, artists: snapshot.artists) ?? snapshot.id)
    }

    private static func legacyReferences(_ data: Data?) -> [CatalogTrackReference] {
        data.flatMap { try? JSONDecoder().decode([CatalogTrackReference].self, from: $0) } ?? []
    }

    private static func legacyMergedReferences(_ values: [CatalogTrackReference]) -> [CatalogTrackReference] {
        var result: [String: CatalogTrackReference] = [:]
        for value in values {
            let previous = result[value.searchID]
            result[value.searchID] = CatalogTrackReference(
                id: value.id, playbackID: value.playbackID,
                providerType: value.providerType ?? previous?.providerType,
                lyricID: value.lyricID ?? previous?.lyricID,
                duration: value.duration.isFinite && value.duration > 0 ? value.duration : (previous?.duration ?? 0))
        }
        return result.values.sorted { $0.searchID < $1.searchID }
    }
    /// Upgrade existing identities as well as newly imported provider endpoints.
    func reconcileLegacyIdentities(in context: ModelContext, saveChanges: Bool = true) throws {
        try reconcileLegacyRecordings(in: context)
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
                    try checkActive()
                    capture(obsolete)
                    try recordAlias(.album, from: obsolete.localID, to: record.localID, in: context)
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
                    try checkActive()
                    capture(obsolete)
                    try recordAlias(.artist, from: obsolete.localID, to: record.localID, in: context)
                    context.delete(obsolete)
                }
            }
        }
        if saveChanges { try context.save() }
        try migrateLegacyMetadata(in: context, saveChanges: saveChanges)
    }

    private func mergedProviderIDs(_ values: [Data?]) -> Data? {
        let ids = values.compactMap { $0 }.flatMap { (try? JSONDecoder().decode([CatalogEntityID].self, from: $0)) ?? [] }
        guard !ids.isEmpty else { return nil }
        let ordered = Set(ids).sorted { lhs, rhs in
            "\(lhs.source.rawValue):\(lhs.kind.rawValue):\(lhs.providerID)" < "\(rhs.source.rawValue):\(rhs.kind.rawValue):\(rhs.providerID)"
        }
        return try? JSONEncoder().encode(ordered)
    }
    /// Called after legacy identity reconciliation, before any legacy row can
    /// be evicted. No network access and no changes to local entity UUIDs.
    func migrateLegacyMetadata(in context: ModelContext, saveChanges: Bool = true) throws {
        let tracks = try context.fetch(FetchDescriptor<Track>())
        let displayAlbums = try context.fetch(FetchDescriptor<LocalAlbumRecord>()).filter { $0.matchKey.hasPrefix("library-group:") }
        for artist in CatalogSourcePriority.ordered(try context.fetch(FetchDescriptor<Artist>()), by: \.source) {
            guard let record = artist.localRecord else { continue }
            record.name = record.name.isEmpty ? artist.name : record.name
            record.bio = record.bio.isEmpty ? artist.bio : record.bio
            record.addedAt = record.addedAt == .distantPast ? artist.addedAt : record.addedAt
            record.metadataSourceRaw = record.metadataSourceRaw ?? artist.sourceRaw
            record.providerReferencesData = try encodeIDs(record.providerIDs + [CatalogEntityID(source: artist.source, kind: .artist, providerID: artist.providerID)].filter(MusicArtistSnapshot.isProviderIdentity))
        }
        for album in CatalogSourcePriority.ordered(try context.fetch(FetchDescriptor<Album>()), by: \.source) {
            guard let record = album.localRecord else { continue }
            record.title = record.title.isEmpty ? album.name : record.title
            record.releaseDate = record.releaseDate ?? album.releaseDate
            record.genreName = record.genreName.isEmpty ? album.genreName : record.genreName
            record.artist = record.artist ?? album.artist?.localRecord
            record.addedAt = record.addedAt == .distantPast ? album.addedAt : record.addedAt
            record.metadataSourceRaw = record.metadataSourceRaw ?? album.sourceRaw
            record.providerReferencesData = try encodeIDs(record.providerIDs + [CatalogEntityID(source: album.source, kind: .album, providerID: album.providerID)])
        }
        for track in CatalogSourcePriority.ordered(tracks, by: \.source) {
            guard let record = track.localRecord else { continue }
            if record.title.isEmpty {
                record.title = track.name
                record.artistNames = track.artistNames.isEmpty ? track.artists.map(\.name) : track.artistNames
                record.albumName = track.albumName
                record.duration = track.displayDuration
                record.trackNumber = track.trackNumber
                record.discNumber = track.discNumber
                record.genreName = track.genreName
                record.metadataSourceRaw = track.sourceRaw
                record.addedAt = track.addedAt
                record.album = track.album?.localRecord
                record.artists = track.artists.compactMap(\.localRecord)
            }
            if track.source == .mock {
                record.localStreamURL = track.streamURL
                record.embeddedLyrics = track.lyrics
                record.embeddedTranslation = track.translatedLyrics
            }
            if record.album == nil,
               let display = displayAlbums.first(where: { $0.matchKey == "library-group:" + LibraryIdentityKey.albumGroupKey(track) }) {
                display.title = track.albumName
                display.artist = record.artists.first
                record.album = display
            }
            record.playCount += max(0, track.playCount - track.migratedPlayCount)
            track.migratedPlayCount = track.playCount
            for entry in track.playlistEntries {
                entry.record = record
                if entry.playlist?.ownership == .account {
                    entry.providerReferenceData = try JSONEncoder().encode(track.providerReference)
                }
            }
        }
        if saveChanges { try context.save() }
    }

    /// Legacy provider rows are a disposable cache. All memberships have already
    /// moved to records, so even clearing every provider row preserves user data.
    func clearLegacyCache(in context: ModelContext, identitiesReconciled: Bool = false, saveChanges: Bool = true) throws {
        if !identitiesReconciled { try reconcileLegacyIdentities(in: context, saveChanges: saveChanges) }
        try checkActive()
        for entry in try context.fetch(FetchDescriptor<PlaylistEntry>()) where entry.record != nil { entry.track = nil }
        for track in try context.fetch(FetchDescriptor<Track>()) { context.delete(track) }
        for album in try context.fetch(FetchDescriptor<Album>()) { context.delete(album) }
        for artist in try context.fetch(FetchDescriptor<Artist>()) { context.delete(artist) }
        if saveChanges { try context.save() }
    }


}
