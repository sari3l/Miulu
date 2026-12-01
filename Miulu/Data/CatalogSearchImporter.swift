import Foundation
import SwiftData

@MainActor
enum CatalogSearchImporter {
    nonisolated enum ImportError: LocalizedError {
        case mismatchedSource
        var errorDescription: String? { "音乐信息的来源不一致，请重新加载。" }
    }

    /// A display selection captures values only. An existing canonical identity
    /// is strict: a deleted ID must never be re-created from its old metadata.
    nonisolated struct Command: Sendable {
        let snapshot: MusicTrackSnapshot
        let recordingID: UUID?
        let reference: CatalogTrackReference?
    }

    static func command(for track: Track) throws -> Command {
        guard track.modelContext == nil, track.entityRecord == nil else { throw CancellationError() }
        let snapshot: MusicTrackSnapshot
        if let data = track.pendingCatalogSnapshotData {
            snapshot = try JSONDecoder().decode(MusicTrackSnapshot.self, from: data)
        } else if let value = track.displayValue {
            snapshot = value.catalogSnapshot(reference: track.providerReference)
        } else {
            snapshot = MusicTrackSnapshot(source: track.source, catalogID: track.providerID,
                playbackID: track.playbackID, providerType: track.providerType, title: track.name,
                artists: track.artistNames, album: track.albumName, pictureID: track.pictureID,
                lyricID: track.lyricID, duration: track.duration,
                albumSnapshot: track.albumID.map { MusicAlbumSnapshot(source: track.source, providerID: $0, title: track.albumName) })
        }
        return Command(snapshot: snapshot, recordingID: track.displayValue?.localID, reference: track.providerReference)
    }

    /// Confined to the private writer. Nothing returned here crosses executors.
    nonisolated static func materialize(_ command: Command, in context: ModelContext, engine: LocalEntityEngine) throws -> Track {
        if let requestedID = command.recordingID {
            guard let id = try engine.resolve(.track, id: requestedID, in: context),
                  let record = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.localID == id })).first
            else { throw LibraryCollectionStore.CollectionError.missingTrack }
            return record.projection(reference: command.reference)
        }
        return try track(from: command.snapshot, in: context, engine: engine, reference: command.reference)
    }

    nonisolated static func track(from result: MusicTrackSnapshot, in context: ModelContext,
                                  engine: LocalEntityEngine, reference: CatalogTrackReference? = nil) throws -> Track {
        guard result.artistSnapshots.allSatisfy({ $0.source == result.source }),
              result.albumSnapshot.map({ $0.source == result.source }) ?? true else { throw ImportError.mismatchedSource }
        let record = try engine.track(result, in: context)
        return record.projection(reference: reference ?? result.providerReferences.first { $0.searchID == result.id })
    }

    /// Compatibility for migrations/tests already holding a main-context lease.
    /// Application commands use the value overload and private writer above.
    static func track(from result: MusicTrackSnapshot, in context: ModelContext) throws -> Track {
        try track(from: result, in: context, engine: LocalEntityStore.engine(in: context))
    }

    static func materialize(_ track: Track, in context: ModelContext) throws -> Track {
        if let record = track.entityRecord, record.modelContext === context { return track }
        return try materialize(command(for: track), in: context, engine: LocalEntityStore.engine(in: context))
    }

    static func transientTrack(from result: MusicTrackSnapshot) -> Track {
        let track = Track(source: result.source, providerID: result.catalogID, playbackID: result.playbackID,
                          providerType: result.providerType, name: result.title, artistNames: result.artists,
                          albumID: result.albumSnapshot?.providerID, albumName: result.album,
                          pictureID: result.artworkReference, lyricID: result.lyricID,
                          duration: result.duration, isInLibrary: false)
        track.pendingCatalogSnapshotData = try? JSONEncoder().encode(result)
        return track
    }

    /// Save already succeeded. Preserve that distinction for remote
    /// compensation and exactly-once playback history consumers.
    static func publish(_ receipt: LibraryWriteReceipt, in context: ModelContext) async throws {
        do { try await LibraryReceiptHydrator.apply(receipt, in: context) }
        catch { throw LibraryCommittedWriteError(underlying: error) }
    }

    /// Shared high-level boundary. The lease is retained through publication;
    /// after a successful disk save cancellation cannot discard its receipt.
    static func write<Value: Sendable>(in context: ModelContext, ticket: LibraryCommitTicket? = nil,
                                      hooks: LibraryWriteHooks? = nil,
                                      readScope: LibraryReadUpdateScope = .full,
                                      _ body: @escaping @Sendable (ModelContext, LocalEntityEngine) throws -> Value) async throws -> Value {
        let authority = ticket ?? LibraryCommitTicket()
        defer { authority.finish() }
        _ = LibraryReadStore.shared(in: context)
        return try await LibraryPersistence.withExclusiveAccess(in: context) {
            let baseline: LibraryReadSnapshot?
            if case .full = readScope { baseline = nil }
            else { baseline = try await LibraryReadStore.snapshotWithExclusiveAccess(in: context) }
            let result = try await BackgroundLibraryWriter.write(in: context.container, ticket: authority, hooks: hooks,
                baseline: baseline, readScope: readScope, body)
            try await CatalogSearchImporter.publish(result.receipt, in: context)
            return result.value
        }
    }
}
