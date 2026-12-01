import Foundation
import Observation
import SwiftData

nonisolated enum PlaylistTrackSortField: String, CaseIterable, Identifiable, Sendable {
    case playlistOrder, title, genre, year, artist, album, duration
    var id: Self { self }
}

nonisolated struct PlaylistTrackOrderRequest: Hashable, Sendable {
    struct Row: Hashable, Sendable {
        let id: UUID
        let position: Int
        let title: String
        let artist: String
        let album: String
        let genre: String
        let source: String
        let year: Date
        let duration: Double
        let favorite: Bool
    }
    let rows: [Row]
    let query: String
    let favoritesOnly: Bool
    let field: PlaylistTrackSortField
    let descending: Bool

    var usesPlaylistOrder: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !favoritesOnly && field == .playlistOrder
    }

    func orderedIDs() throws -> [UUID] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var filtered: [Row] = []
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            guard !favoritesOnly || row.favorite else { continue }
            if !query.isEmpty, ![row.title, row.artist, row.album, row.genre, row.source].contains(where: {
                $0.localizedCaseInsensitiveContains(query)
            }) { continue }
            filtered.append(row)
        }
        let sorted = filtered.sorted { lhs, rhs in
            let result: ComparisonResult
            switch field {
            case .playlistOrder: result = Self.compare(lhs.position, rhs.position)
            case .title: result = Self.compareText(lhs.title, rhs.title)
            case .genre: result = Self.compareText(lhs.genre, rhs.genre)
            case .year: result = Self.compare(lhs.year, rhs.year)
            case .artist: result = Self.compareText(lhs.artist, rhs.artist)
            case .album: result = Self.compareText(lhs.album, rhs.album)
            case .duration: result = Self.compare(lhs.duration, rhs.duration)
            }
            if result == .orderedSame { return lhs.position < rhs.position }
            return descending ? result == .orderedDescending : result == .orderedAscending
        }
        try Task.checkCancellation()
        return sorted.map(\.id)
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : (lhs > rhs ? .orderedDescending : .orderedSame)
    }
    private static func compareText(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

nonisolated struct PlaylistTrackOrderKey: Hashable, Sendable {
    let snapshotID: UUID
    let favoriteRevision: UInt64
    let query: String
    let favoritesOnly: Bool
    let field: PlaylistTrackSortField
    let descending: Bool
}

/// One immutable read revision supplies ordering metadata and display projections.
@MainActor @Observable
final class PlaylistTrackPresentation {
    struct Row: Identifiable {
        let entry: LibraryEntryValue
        let track: Track
        let position: Int
        let addedAt: Date
        var id: UUID { entry.localID }
    }
    struct VisibleRow: Identifiable {
        let row: Row
        let number: Int
        var id: UUID { row.id }
        var entry: LibraryEntryValue { row.entry }
        var track: Track { row.track }
    }
    struct SourceKey: Hashable {
        let context: ObjectIdentifier
        let id: UUID
        let sourceRevision: UUID
        let revision: UInt64
    }
    private(set) var rows: [Row] = []
    private(set) var tracks: [Track] = []
    private(set) var visibleRows: [VisibleRow] = []
    private(set) var visibleTracks: [Track] = []
    private(set) var relatedArtists: [RelatedArtistItem] = []
    private(set) var totalDuration: Double = 0
    private(set) var loadedPlaylistID: UUID?
    private(set) var revision: UInt64 = 0
    private(set) var snapshotID = UUID()
    private(set) var favoriteRevision: UInt64 = 0
    @ObservationIgnored private var loadedSource: SourceKey?
    @ObservationIgnored private var sourceSnapshot: LibraryReadSnapshot?
    @ObservationIgnored private var appliedOrder: PlaylistTrackOrderKey?
    @ObservationIgnored private var orderValues: [PlaylistTrackOrderRequest.Row] = []
    @ObservationIgnored private var rowsByID: [UUID: Row] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var orderGeneration = UUID()
    @ObservationIgnored private var cancelLoadWork: (() -> Void)?
    @ObservationIgnored private var cancelOrderWork: (() -> Void)?
    @ObservationIgnored private(set) var buildCount = 0
    @ObservationIgnored private(set) var orderBuildCount = 0

    func sourceKey(playlistID: UUID, context: ModelContext) -> SourceKey {
        .init(context: ObjectIdentifier(context), id: playlistID,
            sourceRevision: LibraryReadStore.shared(in: context).snapshot.revision, revision: revision)
    }
    func isCurrentSource(playlistID: UUID, context: ModelContext) -> Bool {
        loadedSource == sourceKey(playlistID: playlistID, context: context)
    }
    func orderKey(query: String, favoritesOnly: Bool, field: PlaylistTrackSortField, descending: Bool) -> PlaylistTrackOrderKey {
        .init(snapshotID: snapshotID, favoriteRevision: favoritesOnly ? favoriteRevision : 0,
            query: query, favoritesOnly: favoritesOnly, field: field, descending: descending)
    }

    func load(playlistID: UUID, context: ModelContext) async {
        let key = sourceKey(playlistID: playlistID, context: context)
        guard !Task.isCancelled else { return }
        cancelLoadWork?(); cancelLoadWork = nil
        generation = UUID()
        guard loadedSource != key else { return }
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        cancelLoadWork?(); cancelOrderWork?(); orderGeneration = UUID()
        let token = UUID(); generation = token
        let worker = Task.detached(priority: .userInitiated) {
            let entries = snapshot.resolve(.playlist, id: playlistID).flatMap { snapshot.playlistsByID[$0] }?.orderedEntries(in: snapshot) ?? []
            var values: [PlaylistTrackOrderRequest.Row] = [], validEntries: [LibraryEntryValue] = [], recordingIDs: [UUID] = []
            var duration: Double = 0
            for (index, entry) in entries.enumerated() {
                if index.isMultiple(of: 64) { try Task.checkCancellation() }
                guard let rawID = entry.recordingID, let id = snapshot.resolve(.track, id: rawID), let track = snapshot.tracksByID[id] else { continue }
                let value = LibraryReadDerivation.browseValue(track, reference: entry.providerReference, addedAt: entry.addedAt, in: snapshot)
                validEntries.append(entry); recordingIDs.append(id); duration += max(0, value.duration)
                values.append(.init(id: entry.localID, position: entry.position, title: value.title, artist: value.artist,
                    album: value.albumName, genre: value.genre, source: (entry.providerReference ?? track.providerReferences.first)?.id.source.displayName ?? CatalogSource.mock.displayName,
                    year: value.album.releaseDate, duration: value.duration, favorite: value.favorite))
            }
            return (validEntries, values, LibraryReadDerivation.relatedArtists(recordingIDs, in: snapshot), duration)
        }
        cancelLoadWork = { worker.cancel() }
        defer { if generation == token { cancelLoadWork = nil } }
        do {
            let (entries, values, artists, duration) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            var rows: [Row] = [], tracks: [Track] = [], visible: [VisibleRow] = [], byID: [UUID: Row] = [:]
            var budget = LibraryBrowseBudget()
            for entry in entries {
                guard generation == token, !Task.isCancelled, store.snapshot.revision == snapshot.revision else { return }
                if let track = entry.resolvedTrack(in: snapshot) {
                    let row = Row(entry: entry, track: track, position: entry.position, addedAt: entry.addedAt)
                    rows.append(row); tracks.append(track); byID[row.id] = row
                    visible.append(.init(row: row, number: visible.count + 1))
                }
                try await budget.checkpoint()
            }
            guard generation == token, !Task.isCancelled, store.snapshot.revision == snapshot.revision else { return }
            self.rows = rows; self.tracks = tracks; visibleRows = visible; visibleTracks = tracks
            rowsByID = byID; orderValues = values; relatedArtists = artists.map(RelatedArtistItem.init); totalDuration = duration
            loadedSource = key; sourceSnapshot = snapshot
            loadedPlaylistID = snapshot.resolve(.playlist, id: playlistID)
            snapshotID = UUID(); favoriteRevision &+= 1; appliedOrder = nil; buildCount += 1
        } catch { }
    }

    func order(_ key: PlaylistTrackOrderKey) async {
        guard !Task.isCancelled, key.snapshotID == snapshotID else { return }
        cancelOrderWork?(); cancelOrderWork = nil
        let token = UUID(); orderGeneration = token
        guard appliedOrder != key else { return }
        let values = orderValues
        let work = Task.detached(priority: .userInitiated) {
            let request = PlaylistTrackOrderRequest(rows: values, query: key.query, favoritesOnly: key.favoritesOnly,
                field: key.field, descending: key.descending)
            if request.usesPlaylistOrder {
                try Task.checkCancellation()
                let ids = values.map(\.id)
                return key.descending ? Array(ids.reversed()) : ids
            }
            return try request.orderedIDs()
        }
        cancelOrderWork = { work.cancel() }
        defer { if orderGeneration == token { cancelOrderWork = nil } }
        do {
            let ids = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            var visible: [VisibleRow] = [], tracks: [Track] = [], budget = LibraryBrowseBudget()
            for id in ids {
                guard orderGeneration == token, key.snapshotID == snapshotID else { return }
                if let row = rowsByID[id] { visible.append(.init(row: row, number: visible.count + 1)); tracks.append(row.track) }
                try await budget.checkpoint()
            }
            guard !Task.isCancelled, orderGeneration == token, key.snapshotID == snapshotID else { return }
            visibleRows = visible; visibleTracks = tracks; appliedOrder = key; orderBuildCount += 1
        } catch { }
    }

    func invalidateAfterExternalCommit() {
        generation = UUID(); orderGeneration = UUID()
        cancelLoadWork?(); cancelOrderWork?(); cancelLoadWork = nil; cancelOrderWork = nil
        loadedSource = nil; sourceSnapshot = nil; appliedOrder = nil
        revision &+= 1
    }
}
