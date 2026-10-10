import Foundation
import Observation
import SwiftData

/// Inputs are strict display projections; only their canonical IDs are used to
/// select immutable metadata from the currently published read revision.
@MainActor @Observable
final class LocalTrackDerivedPresentation {
    struct Key: Hashable {
        let context: ObjectIdentifier
        let snapshotID: UUID
        let sourceRevision: UUID
        let revision: UInt64
    }
    private(set) var artists: [RelatedArtistItem] = []
    private(set) var seeds: [MusicTrackSnapshot] = []
    private(set) var totalDuration: Double = 0
    private(set) var revision: UInt64 = 0
    private(set) var loadedSnapshotID: UUID?
    @ObservationIgnored private var appliedKey: Key?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cancelWork: (() -> Void)?
    @ObservationIgnored private(set) var buildCount = 0

    func key(snapshotID: UUID, context: ModelContext) -> Key {
        .init(context: ObjectIdentifier(context), snapshotID: snapshotID,
            sourceRevision: LibraryReadStore.shared(in: context).snapshot.revision, revision: revision)
    }
    func isCurrent(snapshotID: UUID, context: ModelContext) -> Bool { appliedKey == key(snapshotID: snapshotID, context: context) }

    func load(_ tracks: [Track], snapshotID: UUID, context: ModelContext,
              includesSeeds: Bool = false, excluding artist: MusicArtistSnapshot? = nil) async {
        let key = key(snapshotID: snapshotID, context: context)
        guard !Task.isCancelled else { return }
        cancelWork?(); cancelWork = nil
        generation = UUID()
        guard appliedKey != key else { return }
        let store = LibraryReadStore.shared(in: context)
        let snapshot = store.snapshot
        // No identityRecord access: these UUIDs belong to immutable display values.
        let ids = tracks.compactMap { $0.displayValue?.localID }
        let token = UUID(); generation = token; cancelWork?()
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            var related = LibraryReadDerivation.relatedArtists(ids, in: snapshot)
            if let artist { related.removeAll { $0.artist.matches(artist) } }
            var seeds: [MusicTrackSnapshot] = [], duration: Double = 0
            for id in ids {
                try Task.checkCancellation()
                guard let resolved = snapshot.resolve(.track, id: id), let value = snapshot.tracksByID[resolved] else { continue }
                duration += max(0, LibraryReadDerivation.duration(value))
                if includesSeeds { seeds.append(LibraryReadDerivation.musicTrack(value, in: snapshot)) }
            }
            return (related, seeds, duration)
        }
        cancelWork = { work.cancel() }
        defer { if generation == token { cancelWork = nil } }
        do {
            let (artists, seeds, duration) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, generation == token, store.snapshot.revision == snapshot.revision else { return }
            self.artists = artists.map(RelatedArtistItem.init); self.seeds = seeds; totalDuration = duration
            loadedSnapshotID = snapshotID; appliedKey = key; buildCount += 1
        } catch { }
    }

    func invalidateAfterExternalCommit() {
        generation = UUID(); cancelWork?(); cancelWork = nil; appliedKey = nil; revision &+= 1
    }
}
