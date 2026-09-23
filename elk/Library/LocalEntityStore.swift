import Foundation
import SwiftData

/// Persistence boundary. Browsing uses snapshots; only explicit library/history
/// actions create entities. Provider projections never become persistent rows.
@MainActor
enum LocalEntityStore {
    static func track(_ snapshot: MusicTrackSnapshot, in context: ModelContext) throws -> LocalTrackRecord {
        let key = "recording:" + (UnifiedCatalogIdentity.recordingKey(title: snapshot.title, artists: snapshot.artists) ?? snapshot.id)
        let ids = Set(snapshot.providerReferences.map(\.searchID))
        let candidates = try context.fetch(FetchDescriptor<LocalTrackRecord>()).filter {
            $0.matchKey == key || !ids.isDisjoint(with: $0.providerReferences.map(\.searchID))
        }
        let values = [snapshot] + candidates.map { self.snapshot($0) }
        let group = UnifiedCatalogIdentity.recordingGroups(values).first { $0.contains(0) } ?? [0]
        let matching = group.filter { $0 > 0 }.map { candidates[$0 - 1] }.sorted { $0.addedAt < $1.addedAt }
        let record = matching.first ?? LocalTrackRecord(matchKey: key)
        if record.modelContext == nil { context.insert(record) }
        for other in matching where other !== record { merge(other, into: record, in: context) }

        let preferred = record.title.isEmpty || priority(snapshot.source) >= priority(record.metadataSourceRaw)
        if preferred {
            record.title = snapshot.title
            record.artistNames = snapshot.artists
            record.albumName = snapshot.album
            if snapshot.displayDuration > 0 { record.duration = snapshot.displayDuration }
            record.metadataSourceRaw = snapshot.source.rawValue
        }
        if record.duration <= 0 { record.duration = snapshot.displayDuration }
        if let artwork = snapshot.artworkReference, preferred || record.artworkURL == nil { record.artworkURL = artwork }
        if record.addedAt == .distantPast { record.addedAt = .now }
        record.matchKey = key
        try link(snapshot.providerReferences, to: record)

        var credits: [LocalArtistRecord] = []
        for credit in snapshot.artistSnapshots {
            let evidence = record.artists.first {
                UnifiedCatalogIdentity.artistCreditKey($0.name) == UnifiedCatalogIdentity.artistCreditKey(credit.name)
            }
            credits.append(try artist(credit, evidence: evidence, in: context))
        }
        if preferred || record.artists.isEmpty { record.artists = credits }
        if let album = snapshot.albumSnapshot {
            let evidence = record.album.flatMap {
                guard UnifiedCatalogIdentity.normalized($0.title) == UnifiedCatalogIdentity.normalized(album.title) else { return nil as LocalAlbumRecord? }
                if let savedDate = $0.releaseDate, let incomingDate = album.releaseDate,
                   Calendar.current.component(.year, from: savedDate) != Calendar.current.component(.year, from: incomingDate) { return nil }
                return $0
            }
            let linked = try self.album(album, evidence: evidence, in: context)
            if preferred || record.album == nil { record.album = linked }
        }
        return record
    }

    static func artist(_ snapshot: MusicArtistSnapshot, evidence: LocalArtistRecord? = nil,
                       in context: ModelContext) throws -> LocalArtistRecord {
        let ids = snapshot.providerIDs.filter(MusicArtistSnapshot.isProviderIdentity)
        let records = try context.fetch(FetchDescriptor<LocalArtistRecord>())
        let matches = records.filter { !Set(ids).isDisjoint(with: $0.providerIDs) }
        let record = evidence ?? matches.first ?? LocalArtistRecord(matchKey: UnifiedCatalogIdentity.artistCreditKey(snapshot.name))
        if record.modelContext == nil { context.insert(record) }
        for other in matches where other !== record {
            record.isFavorite = record.isFavorite || other.isFavorite
            if record.name.isEmpty || priority(other.metadataSourceRaw) > priority(record.metadataSourceRaw) {
                record.name = other.name
                record.metadataSourceRaw = other.metadataSourceRaw
                record.artworkURL = other.artworkURL ?? record.artworkURL
            }
            if record.bio.isEmpty { record.bio = other.bio }
            for track in other.tracks {
                track.artists = UnifiedCatalogIdentity.unique(track.artists.map { $0 === other ? record : $0 }, by: \.localID)
            }
            for album in other.albums { album.artist = record }
            for variant in other.variants { variant.localRecord = record }
            record.providerReferencesData = try encodeIDs(record.providerIDs + other.providerIDs)
            context.delete(other)
        }
        if record.name.isEmpty || priority(snapshot.source) >= priority(record.metadataSourceRaw) {
            record.name = snapshot.name
            record.metadataSourceRaw = snapshot.source.rawValue
            if let artwork = snapshot.artworkURL { record.artworkURL = artwork }
        }
        if record.artworkURL == nil { record.artworkURL = snapshot.artworkURL }
        if record.addedAt == .distantPast { record.addedAt = .now }
        record.providerReferencesData = try encodeIDs(record.providerIDs + ids)
        return record
    }

    static func album(_ snapshot: MusicAlbumSnapshot, evidence: LocalAlbumRecord? = nil,
                      in context: ModelContext) throws -> LocalAlbumRecord {
        let ids = snapshot.providerIDs.filter { !$0.providerID.isEmpty && !$0.providerID.hasPrefix("display:") }
        let matches = try context.fetch(FetchDescriptor<LocalAlbumRecord>()).filter { !Set(ids).isDisjoint(with: $0.providerIDs) }
        let record = evidence ?? matches.first ?? LocalAlbumRecord(matchKey: UnifiedCatalogIdentity.normalized(snapshot.title))
        if record.modelContext == nil { context.insert(record) }
        for other in matches where other !== record {
            record.isFavorite = record.isFavorite || other.isFavorite
            if record.title.isEmpty || priority(other.metadataSourceRaw) > priority(record.metadataSourceRaw) {
                record.title = other.title
                record.metadataSourceRaw = other.metadataSourceRaw
                record.artworkURL = other.artworkURL ?? record.artworkURL
                record.releaseDate = other.releaseDate ?? record.releaseDate
            }
            if record.genreName.isEmpty { record.genreName = other.genreName }
            record.artist = record.artist ?? other.artist
            for track in other.tracks { track.album = record }
            for variant in other.variants { variant.localRecord = record }
            record.providerReferencesData = try encodeIDs(record.providerIDs + other.providerIDs)
            context.delete(other)
        }
        if record.title.isEmpty || priority(snapshot.source) >= priority(record.metadataSourceRaw) {
            record.title = snapshot.title
            record.metadataSourceRaw = snapshot.source.rawValue
            if let artwork = snapshot.artworkURL { record.artworkURL = artwork }
            if let date = snapshot.releaseDate { record.releaseDate = date }
        }
        if record.artworkURL == nil { record.artworkURL = snapshot.artworkURL }
        if record.addedAt == .distantPast { record.addedAt = .now }
        if let credit = snapshot.artists.first {
            record.artist = try artist(credit, in: context)
        }
        record.providerReferencesData = try encodeIDs(record.providerIDs + ids)
        return record
    }

    static func snapshot(_ record: LocalTrackRecord) -> MusicTrackSnapshot {
        let track = record.projection()
        var result = MusicTrackSnapshot(source: track.source, catalogID: track.providerID, playbackID: track.playbackID,
                                        providerType: track.providerType, title: record.title, artists: record.artistNames,
                                        album: record.albumName, pictureID: record.artworkURL, lyricID: track.lyricID,
                                        duration: record.duration)
        result.alternateProviders = record.providerReferences
        result.hasPrimaryProvider = !record.providerReferences.isEmpty
        return result
    }

    static func link(_ incoming: [CatalogTrackReference], to record: LocalTrackRecord) throws {
        var references = Dictionary(record.providerReferences.map { ($0.searchID, $0) }, uniquingKeysWith: { first, _ in first })
        for value in incoming where !value.playbackID.isEmpty {
            let old = references[value.searchID]
            references[value.searchID] = CatalogTrackReference(id: value.id, playbackID: value.playbackID,
                providerType: value.providerType ?? old?.providerType, lyricID: value.lyricID ?? old?.lyricID,
                duration: value.duration > 0 ? value.duration : old?.duration ?? 0)
        }
        record.providerReferencesData = try JSONEncoder().encode(references.values.sorted { $0.searchID < $1.searchID })
    }

    /// Called after legacy identity reconciliation, before any legacy row can
    /// be evicted. No network access and no changes to local entity UUIDs.
    static func migrate(in context: ModelContext) throws {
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
               let display = displayAlbums.first(where: { $0.matchKey == "library-group:" + LibraryAlbumGroup.key(track) }) {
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
        try context.save()
    }

    /// Legacy provider rows are a disposable cache. All memberships have already
    /// moved to records, so even clearing every provider row preserves user data.
    static func clearLegacyCache(in context: ModelContext) throws {
        try LocalLibraryIdentityStore.reconcile(in: context)
        for entry in try context.fetch(FetchDescriptor<PlaylistEntry>()) where entry.record != nil { entry.track = nil }
        for track in try context.fetch(FetchDescriptor<Track>()) { context.delete(track) }
        for album in try context.fetch(FetchDescriptor<Album>()) { context.delete(album) }
        for artist in try context.fetch(FetchDescriptor<Artist>()) { context.delete(artist) }
        try context.save()
    }

    private static func merge(_ other: LocalTrackRecord, into record: LocalTrackRecord, in context: ModelContext) {
        record.playCount += other.playCount
        for entry in other.entries { entry.record = record }
        for variant in other.variants { variant.localRecord = record }
        if record.title.isEmpty || priority(other.metadataSourceRaw) > priority(record.metadataSourceRaw) {
            record.title = other.title
            record.artistNames = other.artistNames
            record.albumName = other.albumName
            record.metadataSourceRaw = other.metadataSourceRaw
            record.duration = other.duration > 0 ? other.duration : record.duration
            record.trackNumber = other.trackNumber
            record.discNumber = other.discNumber
            record.genreName = other.genreName
            record.album = other.album ?? record.album
            record.artworkURL = other.artworkURL ?? record.artworkURL
        }
        record.localStreamURL = record.localStreamURL ?? other.localStreamURL
        if record.embeddedLyrics.isEmpty { record.embeddedLyrics = other.embeddedLyrics }
        if record.embeddedTranslation.isEmpty { record.embeddedTranslation = other.embeddedTranslation }
        record.album = record.album ?? other.album
        record.artists = UnifiedCatalogIdentity.unique(record.artists + other.artists, by: \.localID)
        if record.artworkURL == nil { record.artworkURL = other.artworkURL }
        record.providerReferencesData = try? JSONEncoder().encode(UnifiedCatalogIdentity.unique(record.providerReferences + other.providerReferences, by: \.searchID))
        context.delete(other)
    }

    private static func encodeIDs(_ ids: [CatalogEntityID]) throws -> Data {
        try JSONEncoder().encode(Set(ids).sorted { UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1) })
    }
    private static func priority(_ source: CatalogSource) -> Int { CatalogSourcePriority.weight(source) }
    private static func priority(_ raw: String?) -> Int { raw.flatMap(CatalogSource.init(rawValue:)).map(priority) ?? -1 }
}
