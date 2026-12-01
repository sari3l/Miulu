import Foundation

/// Internal transaction diagnostics and deterministic fault injection. Hooks
/// receive only values; a ModelContext or model never leaves its owning actor.
/// Normal application calls omit hooks, so the save path has no extra suspension.
nonisolated struct LibraryWriteHooks: Sendable {
    enum Event: String, Hashable, Sendable {
        case entry, identityWork, beforeCommitAdmission, beforeSave, saved, rolledBack
    }

    var event: (@Sendable (Event, Bool) -> Void)?
    var beforeSave: (@Sendable () throws -> Void)?
    var afterSaved: (@Sendable () async -> Void)?

    init(event: (@Sendable (Event, Bool) -> Void)? = nil,
         beforeSave: (@Sendable () throws -> Void)? = nil,
         afterSaved: (@Sendable () async -> Void)? = nil) {
        self.event = event
        self.beforeSave = beforeSave
        self.afterSaved = afterSaved
    }

    func report(_ phase: Event) {
        event?(phase, Thread.isMainThread)
    }
}
