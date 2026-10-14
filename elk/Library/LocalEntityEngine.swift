import Foundation
import SwiftData

/// One identity implementation, owned by one ModelContext and its executor.
/// This type is intentionally not Sendable. Neither models nor indexes cross actors.
nonisolated final class LocalEntityEngine {
    private weak var owningContext: ModelContext?
    private let tracksChanges: Bool
    private let requireActive: (@Sendable () throws -> Void)?
    private(set) var receipt = LibraryWriteReceipt()
    private var retainedModels: [any PersistentModel] = []

    /// Keep realized cascade participants alive until save/rollback finishes.
    func retainForTransaction(_ models: [any PersistentModel]) {
        // Compatibility facade engines live as long as their main context.
        // Only receipt-producing private transactions own this retention scope.
        guard tracksChanges else { return }
        retainedModels.append(contentsOf: models)
    }

    init(context: ModelContext, tracksChanges: Bool = false,
         requireActive: (@Sendable () throws -> Void)? = nil) {
        owningContext = context
        self.tracksChanges = tracksChanges
        self.requireActive = requireActive
    }

    /// Revocation is checked only during preparation, never after commit admission.
    func checkActive() throws { try requireActive?() }

    /// A batch owns this index only while importing. Single-song actions also
    /// update live indexes, so yielding to the UI cannot create duplicate rows.
    nonisolated final class ImportIndex {
        fileprivate weak var context: ModelContext?
        fileprivate var ready = false
        fileprivate var invalidated = false
        fileprivate let tracks = RecordIndex<LocalTrackRecord>()
        fileprivate let artists = RecordIndex<LocalArtistRecord>()
        fileprivate let albums = RecordIndex<LocalAlbumRecord>()
        var isValid: Bool { ready }

        fileprivate init(context: ModelContext) { self.context = context }
        func record(for reference: CatalogTrackReference) -> LocalTrackRecord? {
            guard ready else { return nil }
            return tracks.matching(["id:" + reference.searchID]).first { !$0.isDeleted && $0.modelContext === context }
        }
        fileprivate func update(_ record: LocalTrackRecord) {
            tracks.update(record, id: record.localID,
                          keys: [record.matchKey, LocalEntityEngine.canonicalMatchKey(record)]
                            .compactMap { $0 }.map { "name:" + $0 }
                            + record.providerReferences.map { "id:" + $0.searchID })
        }
        fileprivate func update(_ record: LocalArtistRecord) {
            artists.update(record, id: record.localID, keys: record.providerIDs.map(UnifiedCatalogIdentity.key))
        }
        fileprivate func update(_ record: LocalAlbumRecord) {
            albums.update(record, id: record.localID, keys: record.providerIDs.map(UnifiedCatalogIdentity.key))
        }
    }

    nonisolated fileprivate final class RecordIndex<Record> {
        private var records: [UUID: Record] = [:]
        private var keysByID: [UUID: Set<String>] = [:]
        private var idsByKey: [String: Set<UUID>] = [:]
        private var order: [UUID: Int] = [:]
        private var nextOrder = 0
        private var removed: Set<UUID> = []

        func update(_ record: Record, id: UUID, keys: [String]) {
            // A model captured when loading the index may have been merged
            // away by another action during a cooperative yield.
            guard !removed.contains(id) else { return }
            let keys = Set(keys)
            let old = keysByID[id] ?? []
            for key in old.subtracting(keys) { idsByKey[key]?.remove(id) }
            for key in keys.subtracting(old) { idsByKey[key, default: []].insert(id) }
            keysByID[id] = keys
            records[id] = record
            if order[id] == nil { order[id] = nextOrder; nextOrder += 1 }
        }

        func remove(_ id: UUID) {
            for key in keysByID.removeValue(forKey: id) ?? [] { idsByKey[key]?.remove(id) }
            records[id] = nil
            removed.insert(id)
        }

        func matching(_ keys: [String]) -> [Record] {
            Set(keys.flatMap { idsByKey[$0] ?? [] })
                .sorted { order[$0, default: 0] < order[$1, default: 0] }
                .compactMap { records[$0] }
        }
    }

    nonisolated private final class WeakIndex {
        weak var value: ImportIndex?
        init(_ value: ImportIndex) { self.value = value }
    }
    private var importIndexes: [WeakIndex] = []

    func invalidateImportIndexes(in context: ModelContext) {
        for index in indexes(in: context) { index.ready = false; index.invalidated = true }
    }

    func importIndex(in context: ModelContext, isolation: isolated (any Actor)? = #isolation) async throws -> ImportIndex {
        try requireActive?()
        if let existing = indexes(in: context).first(where: \.ready) { return existing }
        let index = ImportIndex(context: context)
        importIndexes.append(WeakIndex(index))
        var budget = LibraryWorkBudget()
        for record in try context.fetch(FetchDescriptor<LocalTrackRecord>()) {
            try requireActive?()
            index.update(record)
            try await budget.checkpoint(isolation: isolation)
        }
        for record in try context.fetch(FetchDescriptor<LocalArtistRecord>()) {
            try requireActive?()
            index.update(record)
            try await budget.checkpoint(isolation: isolation)
        }
        for record in try context.fetch(FetchDescriptor<LocalAlbumRecord>()) {
            try requireActive?()
            index.update(record)
            try await budget.checkpoint(isolation: isolation)
        }
        if index.invalidated { return try await importIndex(in: context, isolation: isolation) }
        index.ready = true
        return index
    }

    private func indexes(in context: ModelContext) -> [ImportIndex] {
        precondition(context === owningContext, "Identity engine used by a different context")
        importIndexes.removeAll { $0.value == nil }
        return importIndexes.compactMap(\.value).filter { $0.context === context }
    }

    func track(_ snapshot: MusicTrackSnapshot, in context: ModelContext) throws -> LocalTrackRecord {
        try requireActive?()
        let key = "recording:" + (UnifiedCatalogIdentity.recordingKey(title: snapshot.title, artists: snapshot.artists) ?? snapshot.id)
        let ids = Set(snapshot.providerReferences.map(\.searchID))
        let indexes = indexes(in: context)
        let candidates = try indexes.first(where: \.ready)?.tracks.matching(["name:" + key] + ids.map { "id:" + $0 })
            .filter { !$0.isDeleted && $0.modelContext === context }
            ?? context.fetch(FetchDescriptor<LocalTrackRecord>()).filter {
            $0.matchKey == key || !ids.isDisjoint(with: $0.providerReferences.map(\.searchID))
                || Self.canonicalMatchKey($0) == key
        }
        let matching: [LocalTrackRecord]
        if candidates.isEmpty { matching = [] }
        else {
            let values = [snapshot] + candidates.map { Self.snapshot($0) }
            let group = UnifiedCatalogIdentity.recordingGroups(values).first { $0.contains(0) } ?? [0]
            matching = group.filter { $0 > 0 }.map { candidates[$0 - 1] }.sorted { $0.addedAt < $1.addedAt }
        }
        let record = matching.first ?? LocalTrackRecord(matchKey: key)
        if record.modelContext == nil { context.insert(record) }
        capture(record)
        for other in matching where other !== record {
            try checkActive()
            capture(other)
            for index in indexes { index.tracks.remove(other.localID) }
            try merge(other, into: record, in: context)
        }

        let preferred = record.title.isEmpty || priority(snapshot.source) >= priority(record.metadataSourceRaw)
        if preferred {
            if record.title != snapshot.title { record.title = snapshot.title }
            if record.artistNames != snapshot.artists { record.artistNames = snapshot.artists }
            if record.albumName != snapshot.album { record.albumName = snapshot.album }
            if snapshot.displayDuration > 0, record.duration != snapshot.displayDuration { record.duration = snapshot.displayDuration }
            if record.metadataSourceRaw != snapshot.source.rawValue { record.metadataSourceRaw = snapshot.source.rawValue }
        }
        if record.duration <= 0, record.duration != snapshot.displayDuration { record.duration = snapshot.displayDuration }
        if let artwork = snapshot.artworkReference, (preferred || record.artworkURL == nil), record.artworkURL != artwork { record.artworkURL = artwork }
        if record.addedAt == .distantPast { record.addedAt = .now }
        // The key must describe the metadata we retained, not a lower-priority
        // provider's latest spelling. Existing drifted rows are also found via
        // their canonical metadata above, then repaired as they are touched.
        let retainedKey = Self.canonicalMatchKey(record) ?? key
        if record.matchKey != retainedKey { record.matchKey = retainedKey }
        try link(snapshot.providerReferences, to: record)

        var credits: [LocalArtistRecord] = []
        for credit in snapshot.artistSnapshots {
            let evidence = record.artists.first {
                UnifiedCatalogIdentity.artistCreditKey($0.name) == UnifiedCatalogIdentity.artistCreditKey(credit.name)
            }
            credits.append(try artist(credit, evidence: evidence, in: context))
        }
        if (preferred || record.artists.isEmpty), record.artists.map(\.localID) != credits.map(\.localID) { record.artists = credits }
        if let album = snapshot.albumSnapshot {
            let evidence = record.album.flatMap {
                guard UnifiedCatalogIdentity.normalized($0.title) == UnifiedCatalogIdentity.normalized(album.title) else { return nil as LocalAlbumRecord? }
                if let savedDate = $0.releaseDate, let incomingDate = album.releaseDate,
                   Calendar.current.component(.year, from: savedDate) != Calendar.current.component(.year, from: incomingDate) { return nil }
                return $0
            }
            let linked = try self.album(album, evidence: evidence, in: context)
            if (preferred || record.album == nil), record.album !== linked { record.album = linked }
        }
        capture(record)
        for index in indexes { index.update(record) }
        return record
    }

    private static func canonicalMatchKey(_ record: LocalTrackRecord) -> String? {
        UnifiedCatalogIdentity.recordingKey(title: record.title, artists: record.artistNames)
            .map { "recording:" + $0 }
    }

    func artist(_ snapshot: MusicArtistSnapshot, evidence: LocalArtistRecord? = nil,
                       in context: ModelContext) throws -> LocalArtistRecord {
        try requireActive?()
        let ids = snapshot.providerIDs.filter(MusicArtistSnapshot.isProviderIdentity)
        let indexes = indexes(in: context)
        let matches = try indexes.first(where: \.ready)?.artists.matching(ids.map(UnifiedCatalogIdentity.key))
            .filter { !$0.isDeleted && $0.modelContext === context }
            ?? context.fetch(FetchDescriptor<LocalArtistRecord>()).filter { !Set(ids).isDisjoint(with: $0.providerIDs) }
        let record = evidence ?? matches.first ?? LocalArtistRecord(matchKey: UnifiedCatalogIdentity.artistCreditKey(snapshot.name))
        if record.modelContext == nil { context.insert(record) }
        capture(record)
        for other in matches where other !== record {
            try checkActive()
            capture(other)
            for track in other.tracks { capture(track) }
            for album in other.albums { capture(album) }
            if tracksChanges { retainForTransaction([other] + other.tracks.map { $0 as any PersistentModel } + other.albums.map { $0 as any PersistentModel }) }
            try recordAlias(.artist, from: other.localID, to: record.localID, in: context)
            for index in indexes { index.artists.remove(other.localID) }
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
            if record.name != snapshot.name { record.name = snapshot.name }
            if record.metadataSourceRaw != snapshot.source.rawValue { record.metadataSourceRaw = snapshot.source.rawValue }
            if let artwork = snapshot.artworkURL, record.artworkURL != artwork { record.artworkURL = artwork }
        }
        if record.artworkURL == nil, let artwork = snapshot.artworkURL { record.artworkURL = artwork }
        if record.addedAt == .distantPast { record.addedAt = .now }
        let savedIDs = record.providerIDs
        if !Set(ids).isSubset(of: Set(savedIDs)) { record.providerReferencesData = try encodeIDs(savedIDs + ids) }
        capture(record)
        for index in indexes { index.update(record) }
        return record
    }

    func album(_ snapshot: MusicAlbumSnapshot, evidence: LocalAlbumRecord? = nil,
                      in context: ModelContext) throws -> LocalAlbumRecord {
        try requireActive?()
        let ids = snapshot.providerIDs.filter { !$0.providerID.isEmpty && !$0.providerID.hasPrefix("display:") }
        let indexes = indexes(in: context)
        let matches = try indexes.first(where: \.ready)?.albums.matching(ids.map(UnifiedCatalogIdentity.key))
            .filter { !$0.isDeleted && $0.modelContext === context }
            ?? context.fetch(FetchDescriptor<LocalAlbumRecord>()).filter { !Set(ids).isDisjoint(with: $0.providerIDs) }
        let record = evidence ?? matches.first ?? LocalAlbumRecord(matchKey: UnifiedCatalogIdentity.normalized(snapshot.title))
        if record.modelContext == nil { context.insert(record) }
        capture(record)
        for other in matches where other !== record {
            try checkActive()
            capture(other)
            for track in other.tracks { capture(track) }
            if tracksChanges { retainForTransaction([other] + other.tracks.map { $0 as any PersistentModel }) }
            try recordAlias(.album, from: other.localID, to: record.localID, in: context)
            for index in indexes { index.albums.remove(other.localID) }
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
            if record.title != snapshot.title { record.title = snapshot.title }
            if record.metadataSourceRaw != snapshot.source.rawValue { record.metadataSourceRaw = snapshot.source.rawValue }
            if let artwork = snapshot.artworkURL, record.artworkURL != artwork { record.artworkURL = artwork }
            if let date = snapshot.releaseDate, record.releaseDate != date { record.releaseDate = date }
        }
        if record.artworkURL == nil, let artwork = snapshot.artworkURL { record.artworkURL = artwork }
        if record.addedAt == .distantPast { record.addedAt = .now }
        if let credit = snapshot.artists.first {
            let linked = try artist(credit, in: context)
            if record.artist !== linked { record.artist = linked }
        }
        let savedIDs = record.providerIDs
        if !Set(ids).isSubset(of: Set(savedIDs)) { record.providerReferencesData = try encodeIDs(savedIDs + ids) }
        capture(record)
        for index in indexes { index.update(record) }
        return record
    }

    static func snapshot(_ record: LocalTrackRecord) -> MusicTrackSnapshot {
        let references = record.providerReferences
        let primary = references.first
        var result = MusicTrackSnapshot(source: primary?.id.source ?? .mock,
                                        catalogID: primary?.id.providerID ?? "", playbackID: primary?.playbackID ?? "",
                                        providerType: primary?.providerType, title: record.title, artists: record.artistNames,
                                        album: record.albumName, pictureID: record.artworkURL, lyricID: primary?.lyricID,
                                        duration: record.duration)
        result.alternateProviders = references
        result.hasPrimaryProvider = !references.isEmpty
        return result
    }

    func link(_ incoming: [CatalogTrackReference], to record: LocalTrackRecord) throws {
        capture(record)
        try Self.linkValues(incoming, to: record)
        if let context = record.modelContext {
            for index in indexes(in: context) { index.update(record) }
        }
    }

    static func linkValues(_ incoming: [CatalogTrackReference], to record: LocalTrackRecord) throws {
        let saved = record.providerReferences
        var references = Dictionary(saved.map { ($0.searchID, $0) }, uniquingKeysWith: { first, _ in first })
        for value in incoming where !value.playbackID.isEmpty {
            let old = references[value.searchID]
            references[value.searchID] = CatalogTrackReference(id: value.id, playbackID: value.playbackID,
                providerType: value.providerType ?? old?.providerType, lyricID: value.lyricID ?? old?.lyricID,
                duration: value.duration > 0 ? value.duration : old?.duration ?? 0)
        }
        if Set(saved) != Set(references.values) {
            record.providerReferencesData = try JSONEncoder().encode(references.values.sorted { $0.searchID < $1.searchID })
        }
    }

    func captureRedirect(_ kind: LibraryIdentityKind, retiredID: UUID, survivorID: UUID) {
        switch kind {
        case .track:
            for (id, target) in receipt.trackRedirects where target == retiredID { receipt.trackRedirects[id] = survivorID }
            receipt.trackRedirects[retiredID] = survivorID
        case .album:
            for (id, target) in receipt.albumRedirects where target == retiredID { receipt.albumRedirects[id] = survivorID }
            receipt.albumRedirects[retiredID] = survivorID
        case .artist:
            for (id, target) in receipt.artistRedirects where target == retiredID { receipt.artistRedirects[id] = survivorID }
            receipt.artistRedirects[retiredID] = survivorID
        default: break
        }
    }

    /// Capture the old roots before mutation and the new roots afterwards. In
    /// particular, an album/artist relationship change must refresh both inverses.
    func capture(_ record: LocalTrackRecord) {
        guard tracksChanges else { return }
        receipt.trackIDs.insert(record.localID)
        if let album = record.album { receipt.albumIDs.insert(album.localID) }
        for artist in record.artists { receipt.artistIDs.insert(artist.localID) }
        for entry in record.entries {
            receipt.entryIDs.insert(entry.localID)
            if let playlist = entry.playlist { receipt.playlistIDs.insert(playlist.localID) }
        }
    }

    func capture(_ record: LocalAlbumRecord) {
        guard tracksChanges else { return }
        receipt.albumIDs.insert(record.localID)
        if let artist = record.artist { receipt.artistIDs.insert(artist.localID) }
    }

    func capture(_ record: LocalArtistRecord) {
        guard tracksChanges else { return }
        receipt.artistIDs.insert(record.localID)
    }

    func capture(_ entry: PlaylistEntry) {
        guard tracksChanges else { return }
        receipt.entryIDs.insert(entry.localID)
        if let record = entry.record { capture(record) }
        if let playlist = entry.playlist { receipt.playlistIDs.insert(playlist.localID) }
    }

    /// Header-only commands do not affect the membership graph.
    func captureHeader(_ playlist: Playlist) {
        guard tracksChanges else { return }
        receipt.playlistIDs.insert(playlist.localID)
    }

    func capture(_ playlist: Playlist) {
        guard tracksChanges else { return }
        receipt.playlistIDs.insert(playlist.localID)
        for entry in playlist.entries { capture(entry) }
    }

    /// Include SwiftData's inserted/updated objects as well as explicitly
    /// captured roots. The receipt is frozen before the irreversible save.
    func capturePendingChanges(in context: ModelContext, shallowValues: Bool = false) -> LibraryWriteReceipt {
        precondition(context === owningContext)
        for model in context.insertedModelsArray + context.changedModelsArray where !model.isDeleted {
            if shallowValues {
                // A successful explicit incremental capture has already closed
                // over the old/new collection graph using immutable values.
                // Reordered entries need their own IDs here, not another walk
                // through every recording's memberships and artist relations.
                switch model {
                case let value as LocalTrackRecord: receipt.trackIDs.insert(value.localID)
                case let value as LocalAlbumRecord: receipt.albumIDs.insert(value.localID)
                case let value as LocalArtistRecord: receipt.artistIDs.insert(value.localID)
                case let value as PlaylistEntry: receipt.entryIDs.insert(value.localID)
                case let value as Playlist: receipt.playlistIDs.insert(value.localID)
                default: break
                }
            } else {
                switch model {
                case let value as LocalTrackRecord: capture(value)
                case let value as LocalAlbumRecord: capture(value)
                case let value as LocalArtistRecord: capture(value)
                case let value as PlaylistEntry: capture(value)
                case let value as Playlist: capture(value)
                default: break
                }
            }
        }
        return receipt
    }

    private func merge(_ other: LocalTrackRecord, into record: LocalTrackRecord, in context: ModelContext) throws {
        try checkActive()
        capture(other)
        if tracksChanges { retainForTransaction([other] + other.entries.map { $0 as any PersistentModel }) }
        try recordAlias(.track, from: other.localID, to: record.localID, in: context)
        record.playCount += other.playCount
        record.isExplicitlySaved = record.isExplicitlySaved || other.isExplicitlySaved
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

    func encodeIDs(_ ids: [CatalogEntityID]) throws -> Data {
        try JSONEncoder().encode(Set(ids).sorted { UnifiedCatalogIdentity.key($0) < UnifiedCatalogIdentity.key($1) })
    }
    private func priority(_ source: CatalogSource) -> Int { CatalogSourcePriority.weight(source) }
    private func priority(_ raw: String?) -> Int { raw.flatMap(CatalogSource.init(rawValue:)).map(priority) ?? -1 }
}
