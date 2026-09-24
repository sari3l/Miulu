#if os(iOS)
import Foundation
import SwiftData
import WidgetKit
import OSLog

@MainActor
final class ElkWidgetPublisher {
    static let shared = ElkWidgetPublisher()
    private let store: ElkWidgetSnapshotStore
    private var snapshot: ElkWidgetSnapshot
    private var artworkTasks: [String: Task<Void, Never>] = [:]
    private var revisions: [String: UUID] = [:]
    private var reloadTask: Task<Void, Never>?
    private var pendingKinds: Set<String> = []
    private var lyricsReloadTask: Task<Void, Never>?
    private var lastLyricsReload = Date.distantPast
    private var lyricsArtworkReference: String?

    init(store: ElkWidgetSnapshotStore = ElkWidgetSnapshotStore()) {
        self.store = store
        self.snapshot = store.read()
        // A cold launch never restores audio. Keep the last useful lyrics, but
        // don't leave a cached frame marked as actively playing.
        stopLyricsPlayback()
    }

    func publishRecent(in context: ModelContext, library: LibraryCollectionStore) {
        do {
            let playlist = try library.recentPlaylist(in: context)
            publishRecent(playlist.orderedEntries.compactMap(\.resolvedTrack))
        } catch {
            // A transient library error must not erase the last complete snapshot.
            Logger(subsystem: "app.eonsen.elk", category: "Widgets")
                .error("Unable to publish recent history: \(error.localizedDescription, privacy: .private)")
        }
    }

    func publishRecent(_ tracks: [Track]) {
        var seen = Set<String>()
        let candidates = tracks.compactMap { track -> Candidate? in
            let candidate = Self.candidate(track)
            return seen.insert(candidate.item.id).inserted ? candidate : nil
        }
        publish(Array(candidates.prefix(8)), kind: ElkWidgetKind.recent)
    }

    func publishRecommendations(_ items: [HomeFeaturedRecommendation], editorial: [MusicPlaylistSnapshot] = []) {
        var candidates = items.compactMap(Self.candidate)
        candidates += editorial.map(Self.candidate)
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.item.id).inserted }
        publish(Array(candidates.prefix(8)), kind: ElkWidgetKind.recommendations)
    }

    /// Called on lyric boundaries and transport changes, never for each 50ms
    /// player tick. An active audio session is exempt from WidgetKit's daily
    /// refresh budget; the system still owns when the update is displayed.
    func publishLyrics(track: Track, document: LyricsDocument?, time: TimeInterval,
                       isPlaying: Bool, isPreparing: Bool, isLoading: Bool) {
        let candidate = prepared(Self.candidate(track))
        let frame = ElkWidgetLyricPlayback.frame(document: document, time: time,
            isPlaying: isPlaying, isPreparing: isPreparing, isLoading: isLoading,
            trackTitle: track.name, artistName: track.artistName)
        let lyrics = ElkWidgetLyrics(track: candidate.item,
            lines: [frame.current, frame.next].filter { !$0.isEmpty }, frame: frame)
        guard snapshot.lyrics != lyrics else { return }
        let loadCover = snapshot.lyrics?.track.id != candidate.item.id
            || lyricsArtworkReference != candidate.artworkReference
        lyricsArtworkReference = candidate.artworkReference
        snapshot.lyrics = lyrics
        saveAndReload(kind: ElkWidgetKind.lyrics)
        // A slow cover request must survive intervening lyric updates.
        if loadCover { loadArtwork([candidate], kind: ElkWidgetKind.lyrics) }
    }

    func stopLyricsPlayback() {
        guard let lyrics = snapshot.lyrics, let frame = lyrics.frame,
              frame.isPlaying || frame.isPreparing else { return }
        let stopped = ElkWidgetLyricsFrame(lineID: frame.lineID, nextLineID: frame.nextLineID, current: frame.current,
            next: frame.next, isPlaying: false, isPreparing: false)
        snapshot.lyrics = ElkWidgetLyrics(track: lyrics.track, lines: lyrics.lines, frame: stopped)
        saveAndReload(kind: ElkWidgetKind.lyrics)
    }

    /// Resolves only IDs already present in the widget snapshot. Caller must
    /// invoke this only for ElkWidgetRoute.play, then explicitly player.play.
    func tracksForPlayback(itemID: String, library: LibraryCollectionStore,
                           catalog: MusicCatalogService, registry: MusicSourceRegistry,
                           in context: ModelContext) async throws -> [Track] {
        guard let item = snapshot.item(id: itemID) ?? store.read().item(id: itemID) else {
            throw WidgetPlaybackError.itemNoLongerAvailable
        }
        let tracks: [Track]
        switch item.playback {
        case .tracks(let data, let localIDs):
            let values = try JSONDecoder().decode([MusicTrackSnapshot].self, from: data)
            tracks = try values.enumerated().map { index, value in
                if localIDs.indices.contains(index),
                   let existing = try Self.localTrack(id: localIDs[index], in: context) {
                    return existing
                }
                guard value.source != .mock, !value.playbackID.isEmpty else {
                    throw WidgetPlaybackError.itemNoLongerAvailable
                }
                return CatalogSearchImporter.transientTrack(from: value)
            }
        case .localPlaylist(let id):
            var descriptor = FetchDescriptor<Playlist>(predicate: #Predicate { $0.localID == id })
            descriptor.fetchLimit = 1
            guard let playlist = try context.fetch(descriptor).first else {
                throw WidgetPlaybackError.itemNoLongerAvailable
            }
            if playlist.ownership == .account, playlist.orderedTracks.isEmpty || playlist.lastSyncedAt == nil {
                try await library.refreshAccountPlaylist(playlist, context: context, forceRefresh: true)
            }
            tracks = playlist.orderedTracks
        case .localAlbum(let id):
            var descriptor = FetchDescriptor<LocalAlbumRecord>(predicate: #Predicate { $0.localID == id })
            descriptor.fetchLimit = 1
            if let album = try context.fetch(descriptor).first {
                tracks = album.projection(includeTracks: true).orderedTracks
            } else {
                var legacy = FetchDescriptor<Album>(predicate: #Predicate { $0.localID == id })
                legacy.fetchLimit = 1
                tracks = try context.fetch(legacy).first?.orderedTracks ?? []
            }
        case .remotePlaylist(let sourceID, let providerID):
            guard let source = CatalogSource(rawValue: sourceID),
                  let service = registry.accountPlaylistService(for: source) else {
                throw MusicServiceError.sourceUnavailable
            }
            let values = try await service.playlistTracks(id: providerID)
            guard values.allSatisfy({ $0.source == source }) else { throw MusicServiceError.invalidResponse }
            tracks = values.map(CatalogSearchImporter.transientTrack)
        case .remoteAlbum(let sourceID, let providerID):
            guard let source = CatalogSource(rawValue: sourceID) else { throw MusicServiceError.sourceUnavailable }
            let page = try await catalog.albumTracks(for: CatalogEntityID(source: source, kind: .album, providerID: providerID))
            tracks = page.items.map(CatalogSearchImporter.transientTrack)
        }
        try Task.checkCancellation()
        guard !tracks.isEmpty else { throw WidgetPlaybackError.itemNoLongerAvailable }
        return tracks
    }

    private func publish(_ candidates: [Candidate], kind: String) {
        let candidates = candidates.map(prepared)
        let items = candidates.map(\.item)
        if kind == ElkWidgetKind.recent {
            guard snapshot.recent != items else { return }
            snapshot.recent = items
        } else {
            guard snapshot.recommendations != items else { return }
            snapshot.recommendations = items
        }
        saveAndReload(kind: kind)
        loadArtwork(candidates, kind: kind)
    }

    private func prepared(_ candidate: Candidate) -> Candidate {
        var candidate = candidate
        if let reference = candidate.artworkReference {
            candidate.item.artworkFileName = ElkWidgetArtworkCache.cachedFileName(reference: reference, store: store)
        }
        return candidate
    }

    private func loadArtwork(_ candidates: [Candidate], kind: String) {
        artworkTasks[kind]?.cancel()
        let revision = UUID()
        revisions[kind] = revision
        let store = store
        artworkTasks[kind] = Task { [weak self] in
            var changed = false
            for candidate in candidates where candidate.item.artworkFileName == nil {
                guard !Task.isCancelled else { return }
                guard let reference = candidate.artworkReference,
                      let name = await ElkWidgetArtworkCache.prepare(reference: reference, store: store) else { continue }
                guard !Task.isCancelled, let self, self.revisions[kind] == revision else { return }
                if kind == ElkWidgetKind.recent,
                   let index = self.snapshot.recent.firstIndex(where: { $0.id == candidate.item.id }) {
                    self.snapshot.recent[index].artworkFileName = name
                    changed = true
                } else if kind == ElkWidgetKind.recommendations,
                          let index = self.snapshot.recommendations.firstIndex(where: { $0.id == candidate.item.id }) {
                    self.snapshot.recommendations[index].artworkFileName = name
                    changed = true
                } else if kind == ElkWidgetKind.lyrics, let lyrics = self.snapshot.lyrics,
                          lyrics.track.id == candidate.item.id {
                    var track = lyrics.track
                    track.artworkFileName = name
                    self.snapshot.lyrics = ElkWidgetLyrics(track: track, lines: lyrics.lines, frame: lyrics.frame)
                    changed = true
                }
            }
            guard let self, self.revisions[kind] == revision, !Task.isCancelled else { return }
            if changed { self.saveAndReload(kind: kind) }
            self.artworkTasks[kind] = nil
            ElkWidgetArtworkCache.prune(store: store, keeping: Set(self.snapshot.allItems.compactMap(\.artworkFileName)))
        }
    }

    private func saveAndReload(kind: String) {
        snapshot.updatedAt = .now
        do { try store.write(snapshot) } catch {
            Logger(subsystem: "app.eonsen.elk", category: "Widgets")
                .error("Unable to save widget snapshot: \(error.localizedDescription, privacy: .private)")
            return
        }
        if kind == ElkWidgetKind.lyrics {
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
        let delay = max(0.08, ElkWidgetLyricMotion.minimumReloadInterval - Date.now.timeIntervalSince(lastLyricsReload))
        lyricsReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: ElkWidgetKind.lyrics)
            self.lastLyricsReload = .now
            self.lyricsReloadTask = nil
        }
    }

    private struct Candidate {
        var item: ElkWidgetItem
        let artworkReference: String?
    }

    private static func candidate(_ track: Track) -> Candidate {
        let snapshot = trackSnapshot(track)
        let id = "track:\(track.localID.uuidString)"
        return Candidate(item: ElkWidgetItem(id: id, title: MusicDisplayText.simplified(track.name),
            subtitle: MusicDisplayText.simplified(track.artistName),
            playback: .tracks((try? JSONEncoder().encode([snapshot])) ?? Data(), localIDs: [track.localID])),
            artworkReference: track.coverURL)
    }

    private static func candidate(_ item: HomeFeaturedRecommendation) -> Candidate? {
        let playback: ElkWidgetPlayback
        switch item.content {
        case .track(let track): return candidate(track)
        case .playlist(let playlist): playback = .localPlaylist(playlist.localID)
        case .album(let album):
            if album.orderedTracks.isEmpty, !album.providerID.isEmpty {
                playback = .remoteAlbum(source: album.source.rawValue, providerID: album.providerID)
            } else { playback = .localAlbum(album.localID) }
        case .remotePlaylist(let playlist): return candidate(playlist)
        case .trackQueue(_, let tracks):
            let tracks = Array(tracks.prefix(24))
            guard !tracks.isEmpty, let data = try? JSONEncoder().encode(tracks.map(trackSnapshot)) else { return nil }
            playback = .tracks(data, localIDs: tracks.map(\.localID))
        }
        return Candidate(item: ElkWidgetItem(id: item.id, title: MusicDisplayText.simplified(item.title),
            subtitle: MusicDisplayText.simplified(item.subtitle), playback: playback), artworkReference: item.artworkURL)
    }

    private static func candidate(_ playlist: MusicPlaylistSnapshot) -> Candidate {
        Candidate(item: ElkWidgetItem(id: playlist.id, title: MusicDisplayText.simplified(playlist.title),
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
        value.alternateProviders = track.identityRecord?.providerReferences
        return value
    }

    private static func localTrack(id: UUID, in context: ModelContext) throws -> Track? {
        var descriptor = FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == id })
        descriptor.fetchLimit = 1
        if let record = try context.fetch(descriptor).first { return record.projection() }
        var legacy = FetchDescriptor<Track>(predicate: #Predicate { $0.localID == id })
        legacy.fetchLimit = 1
        return try context.fetch(legacy).first
    }
}

private enum WidgetPlaybackError: LocalizedError {
    case itemNoLongerAvailable
    var errorDescription: String? { "这条小组件内容已更新，请在 Elk 中重新选择音乐。" }
}
#endif
