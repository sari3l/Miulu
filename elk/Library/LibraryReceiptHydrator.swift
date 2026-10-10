import Foundation
import SwiftData

/// Finish a durable private transaction by publishing its independent read graph.
/// Presentation code never receives the writer's models or a stale read context.
@MainActor
enum LibraryReceiptHydrator {
    typealias HandoffError = LibraryReadStore.PublicationError

    static func apply(_ receipt: LibraryWriteReceipt, in context: ModelContext) async throws {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        do {
            try await publish(receipt, in: context)
        } catch {
            // Disk has committed. Keep both the safe previous value graph and
            // this receipt; never restore an obsolete model graph or discard a
            // bypassing caller's pending edits to make publication succeed.
            LibraryPersistence.requireRecovery(in: context) { recoveryContext in
                try await recover(receipt, in: recoveryContext)
            }
            throw error
        }
    }

    private static func publish(_ receipt: LibraryWriteReceipt, in context: ModelContext) async throws {
        LibraryPersistence.preconditionHasWriteAccess(in: context)
        guard !context.hasChanges else { throw HandoffError.pendingChanges }
        guard matchesBaseline(receipt, in: context) else { throw HandoffError.staleReadBaseline }
        // Validate value consistency off-main as well. No cancellation check is
        // allowed to skip this handoff after an irreversible save.
        let validation = Task.detached(priority: .userInitiated) { validate(receipt) }
        guard await validation.value else { throw HandoffError.missingCommittedRecords }
        guard !context.hasChanges else { throw HandoffError.pendingChanges }
        guard matchesBaseline(receipt, in: context) else { throw HandoffError.staleReadBaseline }
        LocalEntityStore.invalidateImportIndexes(in: context)
        LibraryReadStore.publish(receipt.readSnapshot, in: context)
    }

    private static func matchesBaseline(_ receipt: LibraryWriteReceipt, in context: ModelContext) -> Bool {
        guard let revision = receipt.expectedBaseRevision else { return true }
        let store = LibraryReadStore.shared(in: context)
        return store.isLoaded && store.snapshot.revision == revision
    }

    private static func recover(_ receipt: LibraryWriteReceipt, in context: ModelContext) async throws {
        do {
            try await publish(receipt, in: context)
        } catch HandoffError.staleReadBaseline {
            // The command is already durable. Re-read committed values under
            // this lease instead of replaying either the command or a stale
            // incremental snapshot over a newer published revision.
            try await LibraryReadStore.reloadWithExclusiveAccess(in: context)
        } catch HandoffError.missingCommittedRecords {
            try await LibraryReadStore.reloadWithExclusiveAccess(in: context)
        }
    }

    nonisolated private static func validate(_ receipt: LibraryWriteReceipt) -> Bool {
        let snapshot = receipt.readSnapshot
        guard snapshot.revision != LibraryReadSnapshot.empty.revision else { return false }
        let playlists = Set(snapshot.playlistsByID.keys)
        let entries = Set(snapshot.entriesByID.keys)
        let tracks = Set(snapshot.tracksByID.keys)
        let albums = Set(snapshot.albumsByID.keys)
        let artists = Set(snapshot.artistsByID.keys)
        let genres = Set(snapshot.genresByID.keys)
        return receipt.playlistIDs.isSubset(of: playlists)
            && receipt.entryIDs.isSubset(of: entries)
            && receipt.trackIDs.isSubset(of: tracks)
            && receipt.albumIDs.isSubset(of: albums)
            && receipt.artistIDs.isSubset(of: artists)
            && receipt.deletedPlaylistIDs.isDisjoint(with: playlists)
            && receipt.deletedEntryIDs.isDisjoint(with: entries)
            && receipt.deletedTrackIDs.isDisjoint(with: tracks)
            && receipt.deletedAlbumIDs.isDisjoint(with: albums)
            && receipt.deletedArtistIDs.isDisjoint(with: artists)
            && receipt.deletedGenreIDs.isDisjoint(with: genres)
    }
}
