import Foundation

/// Disposable provider responses. The byte budget also bounds unusually large
/// pages; canonical entities, memberships and counters never enter this cache.
actor CatalogResponseCache {
    static let shared = CatalogResponseCache()
    private struct Entry {
        let data: Data
        let expiresAt: Date
        var access: UInt64
    }
    private var values: [String: Entry] = [:]
    private var clock: UInt64 = 0
    private(set) var byteCount = 0
    private let maximumBytes: Int
    private let maximumEntries: Int

    init(maximumBytes: Int = 16 * 1024 * 1024, maximumEntries: Int = 128) {
        self.maximumBytes = max(0, maximumBytes)
        self.maximumEntries = max(0, maximumEntries)
    }

    func value<Value: Codable & Sendable>(for key: String, as type: Value.Type) -> Value? {
        guard var entry = values[key] else { return nil }
        guard entry.expiresAt > .now, let value = try? JSONDecoder().decode(type, from: entry.data) else {
            remove(key)
            return nil
        }
        clock &+= 1
        entry.access = clock
        values[key] = entry
        return value
    }

    func insert<Value: Codable & Sendable>(_ value: Value, for key: String, lifetime: TimeInterval = 900) {
        remove(key)
        guard maximumEntries > 0, let data = try? JSONEncoder().encode(value), data.count <= maximumBytes else { return }
        for key in values.keys.filter({ values[$0]!.expiresAt <= .now }) { remove(key) }
        while values.count >= maximumEntries || byteCount + data.count > maximumBytes {
            guard let oldest = values.min(by: { $0.value.access < $1.value.access })?.key else { break }
            remove(oldest)
        }
        clock &+= 1
        values[key] = Entry(data: data, expiresAt: .now.addingTimeInterval(lifetime), access: clock)
        byteCount += data.count
    }

    func clear() { values.removeAll(); byteCount = 0 }
    private func remove(_ key: String) { if let old = values.removeValue(forKey: key) { byteCount -= old.data.count } }
    nonisolated static func key(_ parts: [String]) -> String {
        parts.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }
}
