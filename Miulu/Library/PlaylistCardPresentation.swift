import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class PlaylistCardPresentation {
    struct Request: Equatable {
        let playlistID: UUID
        let context: ObjectIdentifier
        let sourceRevision: Int?
        let revision: UInt64
    }
    private(set) var artworkURL: String?
    private(set) var entryCount = 0
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var loadedRequest: Request?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cancelWork: (() -> Void)?
    @ObservationIgnored private(set) var buildCount = 0

    func request(playlistID: UUID, in context: ModelContext) -> Request {
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        return Request(playlistID: playlistID, context: ObjectIdentifier(context),
            sourceRevision: snapshot.resolve(.playlist, id: playlistID).flatMap { snapshot.playlistCardSignatures[$0] }, revision: revision)
    }

    func load(playlistID: UUID, in context: ModelContext) async {
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        let key = request(playlistID: playlistID, in: context)
        guard !Task.isCancelled else { return }
        cancelWork?(); cancelWork = nil
        let token = UUID(); generation = token
        guard key != loadedRequest else { return }
        let work = Task.detached(priority: .userInitiated) { () throws -> (String?, Int) in
            try Task.checkCancellation()
            guard let id = snapshot.resolve(.playlist, id: playlistID), let playlist = snapshot.playlistsByID[id] else { return (nil, 0) }
            let entries = playlist.orderedEntries(in: snapshot)
            var artwork = playlist.pictureID
            if artwork == nil {
                for (index, entry) in entries.enumerated() {
                    if index.isMultiple(of: 64) { try Task.checkCancellation() }
                    if let value = entry.resolvedArtworkURL(in: snapshot) { artwork = value; break }
                }
            }
            return (artwork, entries.count)
        }
        cancelWork = { work.cancel() }
        defer { if generation == token { cancelWork = nil } }
        do {
            let (artwork, count) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, generation == token, request(playlistID: playlistID, in: context) == key else { return }
            artworkURL = artwork; entryCount = count; loadedRequest = key; buildCount += 1
        } catch { }
    }

    func invalidateAfterExternalCommit() {
        generation = UUID(); cancelWork?(); cancelWork = nil; loadedRequest = nil; revision &+= 1
    }
}
