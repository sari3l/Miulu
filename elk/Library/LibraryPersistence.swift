import Foundation
import SwiftData

nonisolated private enum LibraryWriteTaskScope {
    struct Owner: Sendable {
        let container: ObjectIdentifier
        let permit: UUID
    }
    @TaskLocal static var owner: Owner?
}

/// One write authority per container. Waiting suspends the caller; it never
/// holds a thread lock across a database operation or a suspension.
@MainActor
enum LibraryPersistence {
    static let didCommitExternally = Notification.Name("app.eonsen.elk.library.external-commit")

    @MainActor private final class ContainerEntry {
        weak var container: ModelContainer?
        let gate = WriteGate()
        var recovery: (@MainActor (ModelContext) async throws -> Void)?
        var publishReadSnapshot: (@MainActor (ModelContext) async throws -> Void)?
        init(_ container: ModelContainer) { self.container = container }
    }
    private static var containers: [ObjectIdentifier: ContainerEntry] = [:]
    @MainActor private final class ContextInvalidation {
        weak var context: ModelContext?
        let invalidate: @MainActor () -> Void
        init(context: ModelContext, invalidate: @escaping @MainActor () -> Void) {
            self.context = context
            self.invalidate = invalidate
        }
    }
    private static var rollbackInvalidations: [ObjectIdentifier: ContextInvalidation] = [:]

    static func registerRollbackInvalidation(in context: ModelContext, _ invalidate: @escaping @MainActor () -> Void) {
        rollbackInvalidations = rollbackInvalidations.filter { $0.value.context != nil }
        rollbackInvalidations[ObjectIdentifier(context)] = .init(context: context, invalidate: invalidate)
    }

    static func configure(_ context: ModelContext) {
        // Persistence is explicit. Autosave must not publish a partially
        // prepared transaction while another context owns the write lease.
        if context.autosaveEnabled { context.autosaveEnabled = false }
    }

    static func registerReadPublication(in context: ModelContext,
        _ publish: @escaping @MainActor (ModelContext) async throws -> Void) {
        _ = gate(in: context)
        containers[ObjectIdentifier(context.container)]?.publishReadSnapshot = publish
    }

    private static func gate(in context: ModelContext) -> WriteGate {
        configure(context)
        containers = containers.filter { $0.value.container != nil }
        let key = ObjectIdentifier(context.container)
        if let entry = containers[key], entry.container === context.container { return entry.gate }
        let entry = ContainerEntry(context.container)
        containers[key] = entry
        return entry.gate
    }

    /// Compatibility boundary for context-confined callers and fixtures.
    /// Production business services use a private BackgroundLibraryWriter under
    /// withExclusiveAccess instead. The body must contain the FIRST mutation;
    /// nested helpers do not acquire another lease.
    @discardableResult
    static func write<Value>(in context: ModelContext, _ operation: @MainActor () throws -> Value) async throws -> Value {
        try await withExclusiveAccess(in: context) {
            let result: Value
            do {
                result = try operation()
                if context.hasChanges { try context.save() }
            } catch {
                context.rollback()
                rollbackInvalidations[ObjectIdentifier(context)]?.invalidate()
                throw error
            }
            // A failed read publication must not roll back a successful disk
            // commit. The publisher retains mandatory recovery on failure.
            try await containers[ObjectIdentifier(context.container)]?.publishReadSnapshot?(context)
            return result
        }
    }

    /// Service entry point for a multi-await transaction or background job and
    /// its read-context handoff. The owner is responsible for rollback/recovery;
    /// cancellation never releases this lease until the body has actually ended.
    @discardableResult
    static func withExclusiveAccess<Value>(in context: ModelContext,
        _ operation: @MainActor () async throws -> Value) async throws -> Value {
        let gate = gate(in: context)
        let permit = try await gate.acquire()
        defer { gate.release(permit) }
        try Task.checkCancellation()
        return try await LibraryWriteTaskScope.$owner.withValue(
            .init(container: ObjectIdentifier(context.container), permit: permit)
        ) {
            // A committed job whose read handoff failed must be recovered
            // BEFORE anyone saves the stale context, including its baseline.
            let entry = containers[ObjectIdentifier(context.container)]!
            if let recovery = entry.recovery {
                try await recovery(context)
                entry.recovery = nil
            }
            try Task.checkCancellation()
            // A baseline failure preserves pending edits; write's rollback
            // starts only after this boundary succeeds.
            if context.hasChanges {
                try context.save()
                // A compatibility edit committed here becomes part of the
                // next command's immutable baseline before it can derive a
                // delta. The publisher installs recovery if this read fails.
                try await entry.publishReadSnapshot?(context)
            }
            try Task.checkCancellation()
            return try await operation()
        }
    }

    static func barrier(in context: ModelContext) async throws {
        try await withExclusiveAccess(in: context) { }
    }

    static func preconditionHasWriteAccess(in context: ModelContext) {
        let owner = LibraryWriteTaskScope.owner
        precondition(owner?.container == ObjectIdentifier(context.container)
            && gate(in: context).owns(owner?.permit),
            "Database mutation requires the current LibraryPersistence write lease")
    }

    /// A successful disk commit cannot be rolled back by a failed UI refresh.
    /// Keep the receipt as a prerequisite to the NEXT writer instead of allowing
    /// an old model graph to overwrite the committed data. A retry failure keeps
    /// this requirement installed and refuses that write without saving anything.
    static func requireRecovery(in context: ModelContext, _ recovery: @escaping @MainActor (ModelContext) async throws -> Void) {
        preconditionHasWriteAccess(in: context)
        containers[ObjectIdentifier(context.container)]?.recovery = recovery
    }

    /// Call only after a committed background transaction's immutable read
    /// snapshot has been published, while the caller still owns its write lease.
    static func publishExternalCommit(in context: ModelContext) {
        preconditionHasWriteAccess(in: context)
        NotificationCenter.default.post(name: didCommitExternally, object: context.container)
    }

    @MainActor private final class WriteGate {
        struct Waiter {
            let id: UUID
            let continuation: CheckedContinuation<UUID, Error>
        }
        private var owner: UUID?
        private var waiters: [Waiter] = []
        func owns(_ permit: UUID?) -> Bool { permit != nil && owner == permit }

        func acquire() async throws -> UUID {
            let id = UUID()
            let permit = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UUID, Error>) in
                    guard !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    waiters.append(Waiter(id: id, continuation: continuation))
                    resumeNext()
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.cancel(id) }
            }
            do { try Task.checkCancellation(); return permit }
            catch { release(permit); throw error }
        }

        func release(_ id: UUID) {
            precondition(owner == id, "Only the current database writer may release its lease")
            owner = nil
            resumeNext()
        }

        private func cancel(_ id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        }

        private func resumeNext() {
            guard owner == nil, !waiters.isEmpty else { return }
            let waiter = waiters.removeFirst()
            owner = waiter.id
            waiter.continuation.resume(returning: waiter.id)
        }
    }
}
