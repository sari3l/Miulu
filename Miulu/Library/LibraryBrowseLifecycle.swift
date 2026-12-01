import Foundation
import SwiftData

nonisolated struct LibraryBrowseChanges: Sendable {
    let inserted: Set<PersistentIdentifier>
    let updated: Set<PersistentIdentifier>
    let deleted: Set<PersistentIdentifier>
    let unknown: Bool

    init(_ notification: Notification) {
        let info = notification.userInfo ?? [:]
        var recognized = false
        var invalid = false
        func values(_ key: ModelContext.NotificationKey) -> Set<PersistentIdentifier> {
            guard let payload = info[key] ?? info[key.rawValue] else { return [] }
            recognized = true
            if let values = payload as? Set<PersistentIdentifier> { return values }
            if let values = payload as? [PersistentIdentifier] { return Set(values) }
            invalid = true
            return []
        }
        inserted = values(.insertedIdentifiers)
        updated = values(.updatedIdentifiers)
        deleted = values(.deletedIdentifiers)
        if let value = info[ModelContext.NotificationKey.invalidatedAllIdentifiers]
            ?? info[ModelContext.NotificationKey.invalidatedAllIdentifiers.rawValue] {
            if let values = value as? [PersistentIdentifier] { invalid = invalid || !values.isEmpty }
            else if let values = value as? Set<PersistentIdentifier> { invalid = invalid || !values.isEmpty }
            else if let flag = value as? Bool { invalid = invalid || flag }
            else { invalid = true }
        }
        unknown = !recognized || invalid
    }
}

/// Background writer commits publish the immutable read graph before posting
/// this separate event. It is deliberately not a synthetic SwiftData didSave.
nonisolated final class LibraryExternalCommitObservation {
    private let observation: NSObjectProtocol

    @MainActor init(context: ModelContext, onCommit: @escaping @MainActor @Sendable () -> Void) {
        observation = NotificationCenter.default.addObserver(
            forName: LibraryPersistence.didCommitExternally, object: context.container, queue: .main
        ) { _ in MainActor.assumeIsolated { onCommit() } }
    }

    deinit { NotificationCenter.default.removeObserver(observation) }
}

nonisolated final class LibraryBrowseSaveObservation {
    private let observation: NSObjectProtocol
    private let external: LibraryExternalCommitObservation?

    @MainActor init(context: ModelContext, onExternalCommit: (@MainActor @Sendable () -> Void)? = nil,
                    onSave: @escaping @MainActor @Sendable (LibraryBrowseChanges) -> Void) {
        external = onExternalCommit.map { LibraryExternalCommitObservation(context: context, onCommit: $0) }
        observation = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: .main) { note in
            let changes = LibraryBrowseChanges(note)
            MainActor.assumeIsolated { onSave(changes) }
        }
    }
    deinit { NotificationCenter.default.removeObserver(observation) }
}

nonisolated final class LibraryBrowseInvalidation: @unchecked Sendable {
    private let lock = NSLock()
    private var invalid = false
    var isInvalid: Bool { lock.withLock { invalid } }
    func invalidate() -> Bool {
        lock.withLock {
            guard !invalid else { return false }
            invalid = true
            return true
        }
    }
}

@MainActor struct LibraryBrowseBudget {
    private var deadline = ContinuousClock.now + .milliseconds(4)
    mutating func checkpoint() async throws {
        try Task.checkCancellation()
        if ContinuousClock.now >= deadline {
            try await Task.sleep(for: .milliseconds(1))
            deadline = .now + .milliseconds(4)
        }
    }
}
