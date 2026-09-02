import Foundation
import Security

actor KeychainSessionStore {
    static let shared = KeychainSessionStore()

    private let service = "app.eonsen.elk.music-session"
    private var latestMutationRevision: [CatalogSource: UInt64] = [:]

    func load(for source: CatalogSource) throws -> [String: String]? {
        var query = baseQuery(for: source)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw KeychainError(status)
        }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    func save(_ session: [String: String], for source: CatalogSource) throws {
        try saveItem(session, for: source)
    }

    func save(
        _ session: [String: String],
        for source: CatalogSource,
        mutationRevision: UInt64
    ) throws -> Bool {
        guard mutationRevision >= latestMutationRevision[source, default: 0] else {
            return false
        }
        latestMutationRevision[source] = mutationRevision
        try saveItem(session, for: source)
        return true
    }

    private func saveItem(_ session: [String: String], for source: CatalogSource) throws {
        let data = try JSONEncoder().encode(session)
        let query = baseQuery(for: source)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError(updateStatus)
        }

        var newItem = query
        newItem[kSecValueData as String] = data
        newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(newItem as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError(addStatus)
        }
    }

    func delete(for source: CatalogSource) throws {
        try deleteItem(for: source)
    }

    func delete(for source: CatalogSource, mutationRevision: UInt64) throws -> Bool {
        guard mutationRevision >= latestMutationRevision[source, default: 0] else {
            return false
        }
        latestMutationRevision[source] = mutationRevision
        try deleteItem(for: source)
        return true
    }

    private func deleteItem(for source: CatalogSource) throws {
        let status = SecItemDelete(baseQuery(for: source) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status)
        }
    }

    private func baseQuery(for source: CatalogSource) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: source.rawValue,
        ]
    }
}

private struct KeychainError: LocalizedError {
    let status: OSStatus

    init(_ status: OSStatus) {
        self.status = status
    }

    var errorDescription: String? {
        SecCopyErrorMessageString(status, nil) as String?
            ?? "Keychain error \(status)"
    }
}
