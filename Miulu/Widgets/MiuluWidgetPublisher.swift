#if os(iOS)
import Foundation
import SwiftData
import WidgetKit
import OSLog

@MainActor
final class MiuluWidgetPublisher {
    static let shared = MiuluWidgetPublisher()
    private let writer: MiuluWidgetSnapshotWriter
    private let session: MiuluWidgetSnapshotSession
    private var artworkFileNames: [String: String] = [:]
    private var snapshot: MiuluWidgetSnapshot { session.snapshot }
    private var artworkTasks: [String: Task<Void, Never>] = [:]
    private var revisions: [String: UUID] = [:]
    private var reloadTask: Task<Void, Never>?
    private var pendingKinds: Set<String> = []
    private var lyricsReloadTask: Task<Void, Never>?
    private var lastLyricsReload = Date.distantPast
    private var lyricsArtworkReference: String?
    private let lyricPublication = MiuluWidgetLyricPublication()
    private var lyricsCandidateKey: LyricsCandidateKey?
    private var lyricsCandidate: Candidate?
    private var recentLoadRevision = UUID()

    init(store: MiuluWidgetSnapshotStore? = nil) {
        let writer = MiuluWidgetSnapshotWriter(store: store)
        self.writer = writer
        self.session = MiuluWidgetSnapshotSession(writer: writer)
        session.onSaved = { [weak self] kinds in
            for kind in kinds { self?.scheduleReload(kind: kind) }
        }
        lyricPublication.onFrame = { [weak self] request, frame in
            self?.publishRenderedLyrics(request, frame: frame)
        }
        session.onError = { error in
            Logger(subsystem: "app.eonsen.elk", category: "Widgets")
                .error("Unable to save widget snapshot: \(error.localizedDescription, privacy: .private)")
        }
    }

    func publishRecent(in context: ModelContext, library: LibraryCollectionStore) async {
        let revision = UUID()
        recentLoadRevision = revision
        do {
            let playlist = try await library.recentPlaylist(in: context)
            guard !Task.isCancelled, recentLoadRevision == revision else { return }
            let snapshot = LibraryReadStore.shared(in: context).snapshot
            publishRecent(playlist.orderedEntries(in: snapshot).prefix(8).compactMap { $0.resolvedTrack(in: snapshot) })
        } catch is CancellationError {
            return
        } catch {
            // A transient library error must not erase the last complete snapshot.
            Logger(subsystem: "app.eonsen.elk", category: "Widgets")
                .error("Unable to publish recent history: \(error.localizedDescription, privacy: .private)")
        }
    }

    func publishRecent(_ tracks: [Track]) {
        recentLoadRevision = UUID()
        var seen = Set<String>()
        var candidates: [Candidate] = []
        for track in tracks {
            let candidate = Self.candidate(track)
            if seen.insert(candidate.item.id).inserted { candidates.append(candidate) }
            if candidates.count == 8 { break }
        }
        publish(candidates, kind: MiuluWidgetKind.recent)
    }

    func publishRecommendations(_ items: [HomeFeaturedRecommendation], editorial: [MusicPlaylistSnapshot] = []) {
        var candidates: [Candidate] = []
        var seen = Set<String>()
        for item in items {
            if let candidate = Self.candidate(item), seen.insert(candidate.item.id).inserted {
                candidates.append(candidate)
            }
            if candidates.count == 8 { break }
        }
        if candidates.count < 8 {
            for item in editorial {
                let candidate = Self.candidate(item)
                if seen.insert(candidate.item.id).inserted { candidates.append(candidate) }
                if candidates.count == 8 { break }
            }
        }
        publish(candidates, kind: MiuluWidgetKind.recommendations)
    }

    /// Called on lyric boundaries and transport changes, never for each 50ms
    /// player tick. An active audio session is exempt from WidgetKit's daily
    /// refresh budget; the system still owns when the update is displayed.
    func publishLyrics(track: Track, document: LyricsDocument?, documentRevision: UInt64,
                       time: TimeInterval, isPlaying: Bool, isPreparing: Bool, isLoading: Bool) {
        let key = LyricsCandidateKey(trackID: track.localID, canonicalID: track.displayValue?.localID, sourceID: track.sourceIdentity,
            title: track.name, artist: track.artistName, album: track.albumName,
            artwork: track.coverURL, documentRevision: documentRevision)
        if lyricsCandidateKey != key {
            lyricsCandidate = Self.candidate(track)
            lyricsCandidateKey = key
        }
        guard let cached = lyricsCandidate else { return }
        let candidate = prepared(cached)
        session.supersedeRecovery(for: MiuluWidgetKind.lyrics)
        lyricPublication.submit(MiuluWidgetLyricRequest(track: candidate.item,
            artworkReference: candidate.artworkReference, documentRevision: documentRevision,
            document: document, trackTitle: track.name, artistName: track.artistName, time: time,
            isPlaying: isPlaying, isPreparing: isPreparing, isLoading: isLoading))
    }

    private func publishRenderedLyrics(_ request: MiuluWidgetLyricRequest, frame: MiuluWidgetLyricsFrame) {
        let lyrics = MiuluWidgetLyrics(track: request.track,
            lines: [frame.current, frame.next].filter { !$0.isEmpty }, frame: frame)
        let loadCover = snapshot.lyrics?.track.id != request.track.id
            || lyricsArtworkReference != request.artworkReference
        guard session.update(kind: MiuluWidgetKind.lyrics, { value in
            guard value.lyrics != lyrics else { return false }
            value.lyrics = lyrics
            return true
        }) else { return }
        lyricsArtworkReference = request.artworkReference
        if loadCover { loadArtwork([Candidate(item: request.track, artworkReference: request.artworkReference)], kind: MiuluWidgetKind.lyrics) }
    }

    func stopLyricsPlayback() {
        lyricPublication.stop()
        session.stopLyricsPlayback()
    }

    private struct LyricsCandidateKey: Equatable {
        let trackID: UUID
        let canonicalID: UUID?
        let sourceID: String
        let title: String
        let artist: String
        let album: String
        let artwork: String?
        let documentRevision: UInt64
    }

    /// Resolves only IDs already present in the widget snapshot. Caller must
    /// invoke this only for MiuluWidgetRoute.play, then explicitly player.play.
    func tracksForPlayback(itemID: String, library: LibraryCollectionStore,
                           catalog: MusicCatalogService, registry: MusicSourceRegistry,
                           in context: ModelContext) async throws -> [Track] {
        guard let item = try await session.item(id: itemID) else {
            throw WidgetPlaybackError.itemNoLongerAvailable
        }
        let tracks: [Track]
        switch item.playback {
        case .tracks(let data, let localIDs, let durableIDs):
            let values = try await session.decode([MusicTrackSnapshot].self, from: data)
            guard values.count <= 24, localIDs.count == values.count else {
                throw WidgetPlaybackError.itemNoLongerAvailable
            }
            let prepared = try await Self.prepareTracks(values)
            if let durableIDs, durableIDs.count != values.count { throw WidgetPlaybackError.itemNoLongerAvailable }
            var completed: [Track]?
            for _ in 0..<3 {
                let read = LibraryReadStore.shared(in: context).snapshot
                var resolved: [Track] = []
                var budget = LibraryWorkBudget()
                for (index, value) in prepared.enumerated() {
                    let durableID: UUID?
                    if let durableIDs { durableID = durableIDs[index] }
                    else { durableID = localIDs.indices.contains(index) ? localIDs[index] : nil }
                    if let durableID {
                        guard let existing = read.displayTrack(id: durableID,
                            reference: value.snapshot.providerReferences.first { $0.searchID == value.snapshot.id }) else {
                            throw WidgetPlaybackError.itemNoLongerAvailable
                        }
                        resolved.append(existing)
                    } else {
                        // Old unknown UUIDs cannot distinguish a deleted local
                        // item from a never-imported recommendation. Refresh
                        // those snapshots instead of silently resurrecting one.
                        guard durableIDs != nil, value.snapshot.source != .mock,
                              !value.snapshot.playbackID.isEmpty else { throw WidgetPlaybackError.itemNoLongerAvailable }
                        resolved.append(Self.transientTrack(value))
                    }
                    try await budget.checkpoint()
                }
                if LibraryReadStore.shared(in: context).snapshot.revision == read.revision {
                    completed = resolved
                    break
                }
            }
            guard let completed else { throw WidgetPlaybackError.itemNoLongerAvailable }
            tracks = completed
        case .localPlaylist(let id):
            let read = LibraryReadStore.shared(in: context).snapshot
            guard let resolvedID = read.resolve(.playlist, id: id), let playlist = read.playlistsByID[resolvedID] else {
                throw WidgetPlaybackError.itemNoLongerAvailable
            }
            let needsInitialRefresh = playlist.ownership == .account && playlist.lastSyncedAt == nil
            if needsInitialRefresh {
                try await library.refreshAccountPlaylist(playlist, context: context, forceRefresh: true)
            }
            var resolved = try await Self.playlistTracks(id: id, in: context)
            if playlist.ownership == .account, !needsInitialRefresh, resolved.isEmpty {
                // Dangling memberships still count as an empty playable queue.
                try await library.refreshAccountPlaylist(playlist, context: context, forceRefresh: true)
                resolved = try await Self.playlistTracks(id: id, in: context)
            }
            tracks = resolved
        case .localAlbum(let id):
            tracks = try await Self.albumTracks(id: id, in: context)
        case .remotePlaylist(let sourceID, let providerID):
            guard let source = CatalogSource(rawValue: sourceID),
                  let service = registry.accountPlaylistService(for: source) else {
                throw MusicServiceError.sourceUnavailable
            }
            let values = try await service.playlistTracks(id: providerID)
            tracks = try await Self.materializeQueue(values, source: source)
        case .remoteAlbum(let sourceID, let providerID):
            guard let source = CatalogSource(rawValue: sourceID) else { throw MusicServiceError.sourceUnavailable }
            let page = try await catalog.albumTracks(for: CatalogEntityID(source: source, kind: .album, providerID: providerID))
            tracks = try await Self.materializeQueue(page.items, source: source)
        }
        try Task.checkCancellation()
        guard !tracks.isEmpty else { throw WidgetPlaybackError.itemNoLongerAvailable }
        return tracks
    }

    private nonisolated struct PreparedTrack: Sendable {
        let snapshot: MusicTrackSnapshot
        let encoded: Data
        let artwork: String?
    }

    private static func prepareTracks(_ values: [MusicTrackSnapshot], source: CatalogSource? = nil) async throws -> [PreparedTrack] {
        let work = Task.detached(priority: .userInitiated) {
            var result: [PreparedTrack] = []
            for value in values {
                try Task.checkCancellation()
                if let source, value.source != source { throw MusicServiceError.invalidResponse }
                result.append(PreparedTrack(snapshot: value, encoded: try JSONEncoder().encode(value), artwork: value.artworkReference))
            }
            return result
        }
        let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        return result
    }

    private static func transientTrack(_ value: PreparedTrack) -> Track {
        let result = value.snapshot
        let track = Track(source: result.source, providerID: result.catalogID, playbackID: result.playbackID,
            providerType: result.providerType, name: result.title, artistNames: result.artists,
            albumID: result.albumSnapshot?.providerID, albumName: result.album, pictureID: value.artwork,
            lyricID: result.lyricID, duration: result.duration, isInLibrary: false)
        track.pendingCatalogSnapshotData = value.encoded
        return track
    }

    private static func materializeQueue(_ values: [MusicTrackSnapshot], source: CatalogSource) async throws -> [Track] {
        let prepared = try await prepareTracks(values, source: source)
        var tracks: [Track] = []
        var budget = LibraryWorkBudget()
        for value in prepared {
            tracks.append(transientTrack(value))
            try await budget.checkpoint()
        }
        return tracks
    }

    private static func playlistTracks(id: UUID, in context: ModelContext) async throws -> [Track] {
        for _ in 0..<3 {
            let snapshot = LibraryReadStore.shared(in: context).snapshot
            guard let resolvedID = snapshot.resolve(.playlist, id: id),
                  let playlist = snapshot.playlistsByID[resolvedID] else { throw WidgetPlaybackError.itemNoLongerAvailable }
            var tracks: [Track] = []
            var budget = LibraryWorkBudget()
            for entryID in playlist.entryIDs {
                if let track = snapshot.entriesByID[entryID]?.resolvedTrack(in: snapshot) { tracks.append(track) }
                try await budget.checkpoint()
            }
            if LibraryReadStore.shared(in: context).snapshot.revision == snapshot.revision { return tracks }
        }
        throw WidgetPlaybackError.itemNoLongerAvailable
    }

    private static func albumTracks(id: UUID, in context: ModelContext) async throws -> [Track] {
        for _ in 0..<3 {
            let snapshot = LibraryReadStore.shared(in: context).snapshot
            guard let resolvedID = snapshot.resolve(.album, id: id), let album = snapshot.albumsByID[resolvedID] else {
                throw WidgetPlaybackError.itemNoLongerAvailable
            }
            let ordering = Task.detached(priority: .userInitiated) {
                album.trackIDs.compactMap { snapshot.tracksByID[$0] }.sorted {
                    if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                    if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                    return $0.localID.uuidString < $1.localID.uuidString
                }.map(\.localID)
            }
            let ids = await ordering.value
            try Task.checkCancellation()
            var tracks: [Track] = []
            var budget = LibraryWorkBudget()
            for id in ids {
                if let track = snapshot.displayTrack(id: id) { tracks.append(track) }
                try await budget.checkpoint()
            }
            if LibraryReadStore.shared(in: context).snapshot.revision == snapshot.revision { return tracks }
        }
        throw WidgetPlaybackError.itemNoLongerAvailable
    }

    private func publish(_ candidates: [Candidate], kind: String) {
        let candidates = candidates.map(prepared)
        let items = candidates.map(\.item)
        let changed = session.update(kind: kind) { value in
            if kind == MiuluWidgetKind.recent {
                guard value.recent != items else { return false }
                value.recent = items
            } else {
                guard value.recommendations != items else { return false }
                value.recommendations = items
            }
            return true
        }
        if changed { loadArtwork(candidates, kind: kind) }
    }

    private func prepared(_ candidate: Candidate) -> Candidate {
        var candidate = candidate
        if let reference = candidate.artworkReference {
            candidate.item.artworkFileName = artworkFileNames[reference]
        }
        return candidate
    }

    private func loadArtwork(_ candidates: [Candidate], kind: String) {
        artworkTasks[kind]?.cancel()
        let revision = UUID()
        revisions[kind] = revision
        let writer = writer
        artworkTasks[kind] = Task { [weak self] in
            let store = await writer.storage()
            for candidate in candidates where candidate.item.artworkFileName == nil {
                guard !Task.isCancelled else { return }
                guard let reference = candidate.artworkReference,
                      let name = await MiuluWidgetArtworkCache.prepare(reference: reference, store: store) else { continue }
                guard !Task.isCancelled, let self, self.revisions[kind] == revision else { return }
                self.artworkFileNames[reference] = name
                self.session.update(kind: kind) { value in
                    if kind == MiuluWidgetKind.recent,
                       let index = value.recent.firstIndex(where: { $0.id == candidate.item.id }) {
                        value.recent[index].artworkFileName = name
                        return true
                    } else if kind == MiuluWidgetKind.recommendations,
                              let index = value.recommendations.firstIndex(where: { $0.id == candidate.item.id }) {
                        value.recommendations[index].artworkFileName = name
                        return true
                    } else if kind == MiuluWidgetKind.lyrics, let lyrics = value.lyrics,
                              lyrics.track.id == candidate.item.id {
                        var track = lyrics.track
                        track.artworkFileName = name
                        value.lyrics = MiuluWidgetLyrics(track: track, lines: lyrics.lines, frame: lyrics.frame)
                        return true
                    }
                    return false
                }
            }
            guard let self, self.revisions[kind] == revision, !Task.isCancelled else { return }
            await self.session.waitUntilRestored()
            guard self.revisions[kind] == revision, !Task.isCancelled else { return }
            self.artworkTasks[kind] = nil
            let names = Set(self.snapshot.allItems.compactMap(\.artworkFileName))
            self.artworkFileNames = self.artworkFileNames.filter { names.contains($0.value) }
            await MiuluWidgetArtworkCache.prune(store: store, keeping: names)
        }
    }

    private func scheduleReload(kind: String) {
        if kind == MiuluWidgetKind.lyrics {
            scheduleLyricsReload()
            return
        }
        pendingKinds.insert(kind)
        guard reloadTask == nil else { return }
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            for kind in self.pendingKinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
            self.pendingKinds.removeAll()
            self.reloadTask = nil
        }
    }

    private func scheduleLyricsReload() {
        guard lyricsReloadTask == nil else { return }
        // Leave room between requests for the scroll and subsequent reveal.
        // WidgetKit owns actual rendering time, so this is not an animation
        // completion callback. Coalescing always reads the newest frame; fast
        // lyrics/seeks cannot build a queue that drifts behind playback.
        let delay = max(0.08, MiuluWidgetLyricMotion.minimumReloadInterval - Date.now.timeIntervalSince(lastLyricsReload))
        lyricsReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: MiuluWidgetKind.lyrics)
            self.lastLyricsReload = .now
            self.lyricsReloadTask = nil
        }
    }

    private struct Candidate {
        var item: MiuluWidgetItem
        let artworkReference: String?
    }

    private static func candidate(_ track: Track) -> Candidate {
        let snapshot = trackSnapshot(track)
        let id = "track:\(track.localID.uuidString)"
        return Candidate(item: MiuluWidgetItem(id: id, title: MusicDisplayText.simplified(track.name),
            subtitle: MusicDisplayText.simplified(track.artistName),
            playback: .tracks((try? JSONEncoder().encode([snapshot])) ?? Data(), localIDs: [track.localID],
                              durableIDs: [track.displayValue?.localID])),
            artworkReference: track.coverURL)
    }

    private static func candidate(_ item: HomeFeaturedRecommendation) -> Candidate? {
        let playback: MiuluWidgetPlayback
        switch item.content {
        case .track(let track): return candidate(track)
        case .playlist(let playlist): playback = .localPlaylist(playlist.localID)
        case .album(let album):
            if let id = album.displayValue?.localID {
                playback = .localAlbum(id)
            } else if !album.providerID.isEmpty {
                playback = .remoteAlbum(source: album.source.rawValue, providerID: album.providerID)
            } else { playback = .localAlbum(album.localID) }
        case .remotePlaylist(let playlist): return candidate(playlist)
        case .trackQueue(_, let tracks):
            let tracks = Array(tracks.prefix(24))
            guard !tracks.isEmpty, let data = try? JSONEncoder().encode(tracks.map(trackSnapshot)) else { return nil }
            playback = .tracks(data, localIDs: tracks.map(\.localID), durableIDs: tracks.map { $0.displayValue?.localID })
        }
        return Candidate(item: MiuluWidgetItem(id: item.id, title: MusicDisplayText.simplified(item.title),
            subtitle: MusicDisplayText.simplified(item.subtitle), playback: playback), artworkReference: item.artworkURL)
    }

    private static func candidate(_ playlist: MusicPlaylistSnapshot) -> Candidate {
        Candidate(item: MiuluWidgetItem(id: playlist.id, title: MusicDisplayText.simplified(playlist.title),
            subtitle: MusicDisplayText.simplified(playlist.subtitle.isEmpty ? "精选歌单" : playlist.subtitle),
            playback: .remotePlaylist(source: playlist.source.rawValue, providerID: playlist.externalID)),
            artworkReference: playlist.artworkURL)
    }

    private static func trackSnapshot(_ track: Track) -> MusicTrackSnapshot {
        if let pending = track.pendingCatalogSnapshotData,
           let value = try? JSONDecoder().decode(MusicTrackSnapshot.self, from: pending) { return value }
        var value = MusicTrackSnapshot(source: track.source, catalogID: track.providerID,
            playbackID: track.playbackID, providerType: track.providerType, title: track.name,
            artists: track.artistNames.isEmpty ? [track.artistName] : track.artistNames,
            album: track.albumName, pictureID: track.coverURL, lyricID: track.lyricID,
            duration: track.duration.isFinite ? max(0, track.duration) : 0)
        value.alternateProviders = track.displayValue?.providerReferences
        return value
    }

}

private enum WidgetPlaybackError: LocalizedError {
    case itemNoLongerAvailable
    var errorDescription: String? { "这条小组件内容已更新，请在 Miulu 中重新选择音乐。" }
}
#endif
