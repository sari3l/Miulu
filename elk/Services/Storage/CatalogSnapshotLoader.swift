import Foundation

nonisolated protocol CatalogSnapshotContextProviding: Sendable {
    func catalogSnapshotContextID() async -> String
}

/// In-memory provider snapshots. Callers include the account/session revision in
/// their key; obsolete completions cannot replace a newer load or a cleared cache.
actor CatalogSnapshotLoader<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let value: Value
        let cost: Int
        let expires: Date
        var access: UInt64
    }
    private struct Load {
        let id: UUID
        let task: Task<Value, Error>
        var consumers: Set<UUID>
    }
    private let maximumCost: Int
    private let maximumEntries: Int
    private let lifetime: TimeInterval
    private let cost: @Sendable (Value) -> Int
    private var entries: [Key: Entry] = [:]
    private var loads: [Key: Load] = [:]
    private var totalCost = 0
    private var clock: UInt64 = 0

    init(maximumCost: Int, maximumEntries: Int = 16, lifetime: TimeInterval = 300,
         cost: @escaping @Sendable (Value) -> Int) {
        self.maximumCost = max(0, maximumCost)
        self.maximumEntries = max(0, maximumEntries)
        self.lifetime = lifetime
        self.cost = cost
    }

    func value(for key: Key, forceRefresh: Bool = false,
               load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        if forceRefresh {
            remove(key)
            loads.removeValue(forKey: key)?.task.cancel()
        } else if var entry = entries[key] {
            if entry.expires > .now {
                clock &+= 1
                entry.access = clock
                entries[key] = entry
                return entry.value
            }
            remove(key)
        }
        let consumer = UUID()
        let current: Load
        if var existing = loads[key] {
            existing.consumers.insert(consumer)
            loads[key] = existing
            current = existing
        } else {
            current = Load(id: UUID(), task: Task {
                let value = try await load()
                try Task.checkCancellation()
                return value
            }, consumers: [consumer])
            loads[key] = current
        }
        return try await withTaskCancellationHandler {
            do {
                let value = try await current.task.value
                try Task.checkCancellation()
                guard !current.task.isCancelled else { throw CancellationError() }
                if loads[key]?.id == current.id {
                    loads[key] = nil
                    insert(value, for: key)
                }
                return value
            } catch {
                release(consumer, for: key, loadID: current.id)
                throw error
            }
        } onCancel: {
            Task { await self.release(consumer, for: key, loadID: current.id) }
        }
    }

    func clear() {
        let pending = loads.values.map(\.task)
        loads.removeAll()
        entries.removeAll()
        totalCost = 0
        pending.forEach { $0.cancel() }
    }

    private func release(_ consumer: UUID, for key: Key, loadID: UUID) {
        guard var current = loads[key], current.id == loadID else { return }
        current.consumers.remove(consumer)
        if current.consumers.isEmpty {
            loads[key] = nil
            current.task.cancel()
        } else {
            loads[key] = current
        }
    }

    private func insert(_ value: Value, for key: Key) {
        remove(key)
        let valueCost = max(1, cost(value))
        guard maximumEntries > 0, valueCost <= maximumCost, lifetime > 0 else { return }
        for expired in entries.keys.filter({ entries[$0]!.expires <= .now }) { remove(expired) }
        while entries.count >= maximumEntries || totalCost + valueCost > maximumCost {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access })?.key else { break }
            remove(oldest)
        }
        clock &+= 1
        entries[key] = Entry(value: value, cost: valueCost, expires: .now.addingTimeInterval(lifetime), access: clock)
        totalCost += valueCost
    }

    private func remove(_ key: Key) {
        if let previous = entries.removeValue(forKey: key) { totalCost -= previous.cost }
    }
}
