import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class CatalogLibraryMetadataPresentation {
    struct Key: Hashable {
        let context: ObjectIdentifier
        let sourceRevision: UUID
        let revision: UInt64
    }
    private(set) var value = CatalogLibraryMetadata()
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var loadedKey: Key?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cancelWork: (() -> Void)?
    @ObservationIgnored private(set) var buildCount = 0

    func key(in context: ModelContext) -> Key {
        .init(context: ObjectIdentifier(context), sourceRevision: LibraryReadStore.shared(in: context).snapshot.revision, revision: revision)
    }

    func load(in context: ModelContext) async {
        let key = key(in: context)
        guard !Task.isCancelled else { return }
        cancelWork?(); cancelWork = nil
        generation = UUID()
        guard key != loadedKey else { return }
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        cancelWork?()
        let token = UUID(); generation = token
        let worker = Task.detached(priority: .userInitiated) { try Self.derive(snapshot) }
        cancelWork = { worker.cancel() }
        defer { if generation == token { cancelWork = nil } }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, generation == token, store.snapshot.revision == snapshot.revision else { return }
            value = result; loadedKey = key; buildCount += 1
        } catch { }
    }

    nonisolated private static func derive(_ snapshot: LibraryReadSnapshot) throws -> CatalogLibraryMetadata {
        var value = CatalogLibraryMetadata()
        for artist in snapshot.artists {
            try Task.checkCancellation()
            for id in artist.providerIDs {
                let key = CatalogLibraryMetadata.key(id)
                value.identities[key] = artist.localID.uuidString
                if artist.isFavorite { value.favorites.insert(key) }
            }
        }
        for album in snapshot.albums {
            try Task.checkCancellation()
            for id in album.providerIDs {
                let key = CatalogLibraryMetadata.key(id)
                value.identities[key] = album.localID.uuidString
                if album.isFavorite { value.favorites.insert(key) }
            }
        }
        for track in snapshot.tracks {
            try Task.checkCancellation()
            for reference in track.providerReferences {
                value.identities[reference.searchID] = track.localID.uuidString
                if track.isFavorite { value.favorites.insert(reference.searchID) }
            }
        }
        var texts: [UUID: [PlaylistSearchSnapshot.TrackText]] = [:]
        for entry in snapshot.entries {
            try Task.checkCancellation()
            guard let playlistID = entry.playlistID, let playlist = snapshot.playlistsByID[playlistID],
                  playlist.kind == .playlist || playlist.kind == .favorites,
                  let rawID = entry.recordingID, let id = snapshot.resolve(.track, id: rawID), let track = snapshot.tracksByID[id] else { continue }
            value.memberships[playlistID, default: .init()].recordingIDs.insert(id.uuidString)
            let reference = entry.providerReference ?? track.providerReferences.first
            let sourceIdentity = "\((reference?.id.source ?? .mock).rawValue):\(reference?.playbackID ?? "")"
            value.memberships[playlistID, default: .init()].accountSourceIdentities.insert(sourceIdentity)
            if playlist.kind == .playlist {
                texts[playlistID, default: []].append(.init(title: track.title,
                    artist: LibraryReadDerivation.artistName(track, in: snapshot), album: track.albumName))
            }
        }
        value.playlists = snapshot.playlists.filter { $0.kind == .playlist }.map {
            .init(id: $0.localID, name: $0.name, description: $0.descriptionText, tracks: texts[$0.localID] ?? [])
        }
        return value
    }

    func invalidateAfterExternalCommit() {
        generation = UUID(); cancelWork?(); cancelWork = nil; loadedKey = nil; revision &+= 1
    }
}
