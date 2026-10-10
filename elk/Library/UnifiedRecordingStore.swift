import Foundation
import SwiftData

/// Compatibility entry points. Canonical matching is owned by the same engine
/// used by private startup and account-import contexts.
@MainActor
enum UnifiedRecordingStore {
    static func reconcile(in context: ModelContext) throws {
        try LocalEntityStore.engine(in: context).reconcileLegacyRecordings(in: context)
    }
    static func attach(_ track: Track, snapshot: MusicTrackSnapshot, in context: ModelContext) throws {
        try LocalEntityStore.engine(in: context).attachLegacyRecording(track, snapshot: snapshot, in: context)
    }
    static func snapshot(_ track: Track) -> MusicTrackSnapshot { LocalEntityEngine.snapshot(track) }
}
