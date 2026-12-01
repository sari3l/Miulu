import Foundation
import SwiftData

/// Main-context compatibility facade. Both UI writes and the background writer
/// use LocalEntityEngine; canonical identity policy has one implementation.
@MainActor
enum LocalEntityStore {
    typealias ImportIndex = LocalEntityEngine.ImportIndex
    private struct ContextEngine {
        weak var context: ModelContext?
        let engine: LocalEntityEngine
    }
    private static var engines: [ContextEngine] = []

    static func engine(in context: ModelContext) -> LocalEntityEngine {
        engines.removeAll { $0.context == nil }
        if let item = engines.first(where: { $0.context === context }) { return item.engine }
        let engine = LocalEntityEngine(context: context)
        engines.append(ContextEngine(context: context, engine: engine))
        LibraryPersistence.registerRollbackInvalidation(in: context) { [weak context, weak engine] in
            guard let context, let engine else { return }
            engine.invalidateImportIndexes(in: context)
        }
        return engine
    }

    static func invalidateImportIndexes(in context: ModelContext) {
        engine(in: context).invalidateImportIndexes(in: context)
    }
    static func importIndex(in context: ModelContext) async throws -> ImportIndex {
        try await engine(in: context).importIndex(in: context, isolation: MainActor.shared)
    }
    static func track(_ snapshot: MusicTrackSnapshot, in context: ModelContext) throws -> LocalTrackRecord {
        try engine(in: context).track(snapshot, in: context)
    }
    static func artist(_ snapshot: MusicArtistSnapshot, evidence: LocalArtistRecord? = nil,
                       in context: ModelContext) throws -> LocalArtistRecord {
        try engine(in: context).artist(snapshot, evidence: evidence, in: context)
    }
    static func album(_ snapshot: MusicAlbumSnapshot, evidence: LocalAlbumRecord? = nil,
                      in context: ModelContext) throws -> LocalAlbumRecord {
        try engine(in: context).album(snapshot, evidence: evidence, in: context)
    }
    static func snapshot(_ record: LocalTrackRecord) -> MusicTrackSnapshot {
        LocalEntityEngine.snapshot(record)
    }
    static func link(_ incoming: [CatalogTrackReference], to record: LocalTrackRecord) throws {
        if let context = record.modelContext { try engine(in: context).link(incoming, to: record) }
        else { try LocalEntityEngine.linkValues(incoming, to: record) }
    }

    static func migrate(in context: ModelContext) throws {
        try engine(in: context).migrateLegacyMetadata(in: context)
    }

    static func clearLegacyCache(in context: ModelContext, identitiesReconciled: Bool = false) throws {
        try engine(in: context).clearLegacyCache(in: context, identitiesReconciled: identitiesReconciled)
    }

}

/// Cooperative budget for model reads on the caller's owning executor.
/// Explicit actor inheritance also supports private background ModelContexts.
nonisolated struct LibraryWorkBudget {
    private var deadline = ContinuousClock.now + .milliseconds(4)

    mutating func checkpoint(isolation: isolated (any Actor)? = #isolation) async throws {
        try Task.checkCancellation()
        guard ContinuousClock.now >= deadline else { return }
        try await Task.sleep(for: .milliseconds(1))
        deadline = .now + .milliseconds(4)
    }
}
