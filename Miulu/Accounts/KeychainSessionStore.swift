import Foundation
import Security

/// Only completed logins and migration publish to iCloud. Routine cookie updates
/// and expiration are local, so stale requests cannot overwrite another device.
actor KeychainSessionStore {
    static let shared = KeychainSessionStore()
    private let storage: any MusicSessionStorage
    private var latestMutationRevision: [CatalogSource: UInt64] = [:]

    init(storage: any MusicSessionStorage = SystemMusicSessionStorage()) {
        self.storage = storage
    }

    func needsReconciliation(for source: CatalogSource, currentSession: [String: String]?) throws -> Bool {
        let local = try localRecord(for: source)
        if local.isSignedOut { return currentSession != nil }
        let cloud = try readCloud(for: source)
        return local.session != currentSession || local.needsUpload
            || (cloud != nil && cloud?.id != local.cloudID)
    }

    func load(for source: CatalogSource) throws -> [String: String]? {
        let local = try localRecord(for: source)
        guard !local.isSignedOut else { return nil }
        // A temporarily locked/unavailable cloud keychain must not break a local login.
        do {
            return try reconcile(local, for: source)
        } catch {
            return local.session
        }
    }

    func load(for source: CatalogSource, mutationRevision: UInt64) throws -> [String: String]? {
        guard accept(mutationRevision, for: source) else { throw CancellationError() }
        let local = try localRecord(for: source)
        guard !local.isSignedOut else { return nil }
        return try reconcile(local, for: source)
    }

    private func reconcile(_ original: LocalMusicSession, for source: CatalogSource) throws -> [String: String]? {
        var local = original
        let cloud = try readCloud(for: source)
        if let cloud, cloud.id != local.cloudID {
            local.session = cloud.session
            local.cloudID = cloud.id
            local.needsUpload = false
            try writeLocal(local, for: source)
        } else if local.needsUpload {
            try publish(&local, for: source)
        }
        return local.session
    }

    func save(_ session: [String: String], for source: CatalogSource) throws {
        var local = try localRecord(for: source)
        guard local.session != session else { return }
        local.session = session
        try writeLocal(local, for: source)
    }

    func save(_ session: [String: String], for source: CatalogSource, mutationRevision: UInt64) throws -> Bool {
        guard accept(mutationRevision, for: source) else { return false }
        try save(session, for: source)
        return true
    }

    /// Called after the provider verified the account for a completed QR login.
    func currentMutationRevision(for source: CatalogSource) -> UInt64 {
        latestMutationRevision[source, default: 0]
    }

    func publishLogin(for source: CatalogSource, expectedMutationRevision: UInt64? = nil) throws {
        try Task.checkCancellation()
        try validateMutationRevision(expectedMutationRevision, for: source)
        var local = try localRecord(for: source)
        guard let session = local.session, Self.syncValues(session, for: source) != nil else {
            throw MusicSessionStorageError.noSession
        }
        local.isSignedOut = false
        local.needsUpload = true
        try writeLocal(local, for: source)
        // An explicit login may replace the current cloud account.
        try publish(&local, for: source)
    }

    /// Expiration rejects only this cloud generation on this device. Retaining
    /// cloudID prevents re-importing the same rejected credential on every refresh.
    func delete(for source: CatalogSource) throws {
        var local = try localRecord(for: source)
        local.session = nil
        local.needsUpload = false
        try writeLocal(local, for: source)
    }

    func delete(for source: CatalogSource, mutationRevision: UInt64) throws -> Bool {
        guard accept(mutationRevision, for: source) else { return false }
        try delete(for: source)
        return true
    }

    func signOut(for source: CatalogSource, everywhere: Bool, mutationRevision: UInt64) throws {
        guard accept(mutationRevision, for: source) else { throw CancellationError() }
        var local = try localRecord(for: source)
        if everywhere {
            // A tombstone prevents old legacy items from resurrecting a removed login.
            let tombstone = SyncedMusicSession(session: nil)
            try storage.write(JSONEncoder().encode(tombstone), source: source, area: .cloud)
            local.cloudID = tombstone.id
        }
        local.session = nil
        local.needsUpload = false
        local.isSignedOut = !everywhere
        try writeLocal(local, for: source)
    }

    func resumeSynchronization(for source: CatalogSource, expectedMutationRevision: UInt64? = nil) throws {
        try Task.checkCancellation()
        try validateMutationRevision(expectedMutationRevision, for: source)
        var local = try localRecord(for: source)
        local.isSignedOut = false
        local.cloudID = nil
        // Reconsider a previously rejected cloud generation without discarding
        // a usable local login when iCloud is empty or temporarily unavailable.
        try writeLocal(local, for: source)
    }

    private func accept(_ revision: UInt64, for source: CatalogSource) -> Bool {
        guard revision >= latestMutationRevision[source, default: 0] else { return false }
        latestMutationRevision[source] = revision
        return true
    }

    private func validateMutationRevision(_ expected: UInt64?, for source: CatalogSource) throws {
        if let expected, expected != currentMutationRevision(for: source) { throw CancellationError() }
    }

    private func localRecord(for source: CatalogSource) throws -> LocalMusicSession {
        if let data = try storage.read(source: source, area: .local) {
            return try JSONDecoder().decode(LocalMusicSession.self, from: data)
        }
        var local = LocalMusicSession()
        // Preserve the old login if cloud storage is temporarily unavailable.
        if let cloud = try? readCloud(for: source) {
            local.session = cloud.session
            local.cloudID = cloud.id
        } else if let legacy = try storage.read(source: source, area: .legacy),
                  let values = Self.syncValues(
                    try JSONDecoder().decode([String: String].self, from: legacy), for: source
                  ) {
            local.session = values
            local.needsUpload = true
        }
        // Commit migration before removing the old item. Never read legacy again
        // once this marker exists, including after a cloud logout.
        try writeLocal(local, for: source)
        try? storage.remove(source: source, area: .legacy)
        return local
    }

    private func publish(_ local: inout LocalMusicSession, for source: CatalogSource) throws {
        guard let session = local.session, let values = Self.syncValues(session, for: source) else { return }
        let cloud = SyncedMusicSession(session: values)
        try storage.write(JSONEncoder().encode(cloud), source: source, area: .cloud)
        local.cloudID = cloud.id
        local.needsUpload = false
        try writeLocal(local, for: source)
    }

    private func readCloud(for source: CatalogSource) throws -> SyncedMusicSession? {
        guard let data = try storage.read(source: source, area: .cloud) else { return nil }
        let record = try JSONDecoder().decode(SyncedMusicSession.self, from: data)
        guard record.version == 1 else { throw MusicSessionStorageError.unsupportedVersion }
        if let session = record.session, Self.syncValues(session, for: source) == nil {
            throw MusicSessionStorageError.invalidSession
        }
        return record
    }

    private func writeLocal(_ record: LocalMusicSession, for source: CatalogSource) throws {
        try storage.write(JSONEncoder().encode(record), source: source, area: .local)
    }

    nonisolated static func syncValues(_ values: [String: String], for source: CatalogSource) -> [String: String]? {
        switch source {
        case .netease:
            guard values["MUSIC_U"]?.isEmpty == false else { return nil }
            return values.filter { ["MUSIC_U", "__csrf", "MUSIC_A", "NMTID"].contains($0.key) }
        case .qq:
            guard (values["musicid"] ?? values["str_musicid"])?.isEmpty == false,
                  values["musickey"]?.isEmpty == false else { return nil }
            let keys: Set<String> = [
                "openid", "refresh_token", "access_token", "expired_at", "musicid", "musickey",
                "unionid", "str_musicid", "refresh_key", "musickeyCreateTime", "keyExpiresIn",
                "first_login", "bindAccountType", "needRefreshKeyIn", "encryptUin", "loginType",
                "qm_keyst", "wxopenid", "wxrefresh_token", "wxunionid", "login_type", "wxuin",
                "lqm_keyst", "lwxuin", "psrf_qqaccess_token", "psrf_qqopenid",
                "psrf_qqrefresh_token", "psrf_qqunionid",
            ]
            return values.filter { keys.contains($0.key) }
        default:
            return nil
        }
    }
}

nonisolated private struct SyncedMusicSession: Codable {
    var version = 1
    var id = UUID()
    let session: [String: String]?
}

nonisolated private struct LocalMusicSession: Codable {
    var session: [String: String]?
    var cloudID: UUID?
    var isSignedOut = false
    var needsUpload = false
}

nonisolated enum MusicSessionStorageArea: String, Sendable {
    case legacy, local, cloud
}

nonisolated protocol MusicSessionStorage: Sendable {
    func read(source: CatalogSource, area: MusicSessionStorageArea) throws -> Data?
    func write(_ data: Data, source: CatalogSource, area: MusicSessionStorageArea) throws
    func remove(source: CatalogSource, area: MusicSessionStorageArea) throws
}

/// Signed builds keep logins in the data protection keychain, with an iCloud copy.
/// Builds without a keychain entitlement, such as the ad-hoc community DMG, cannot use
/// it (writes fail with errSecMissingEntitlement, reads just find nothing), so they keep
/// the local login in the regular login keychain and have no iCloud copy. The fallback
/// item uses the `.local.v2` service name, so it never collides with the legacy item.
nonisolated struct SystemMusicSessionStorage: MusicSessionStorage {
    /// Overridable only so checks can exercise the real keychain without touching logins.
    var servicePrefix = "app.eonsen.elk.music-session"
    /// Decided once from the process's own entitlements; checks may fix it explicitly.
    var usesDataProtectionKeychain = Self.hasDataProtectionKeychain

#if os(macOS)
    /// macOS offers the data protection keychain only to processes with a keychain
    /// access group or application identifier entitlement.
    static let hasDataProtectionKeychain: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return true }
        return ["keychain-access-groups", "com.apple.application-identifier"].contains {
            SecTaskCopyValueForEntitlement(task, $0 as CFString, nil) != nil
        }
    }()
#else
    static let hasDataProtectionKeychain = true
#endif

    func read(source: CatalogSource, area: MusicSessionStorageArea) throws -> Data? {
        guard var query = query(source: source, area: area) else { return nil }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status) }
        return data
    }

    func write(_ data: Data, source: CatalogSource, area: MusicSessionStorageArea) throws {
        // Without iCloud Keychain there is nowhere to publish; the local login still works.
        guard let query = query(source: source, area: area) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: area == .cloud
                ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status) }
        let item = query.merging(attributes) { _, new in new }
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let retry = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard retry == errSecSuccess else { throw KeychainError(retry) }
        } else if addStatus != errSecSuccess {
            throw KeychainError(addStatus)
        }
    }

    func remove(source: CatalogSource, area: MusicSessionStorageArea) throws {
        guard let query = query(source: source, area: area) else { return }
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    /// nil means the area does not exist in this build (iCloud copy without the entitlement).
    func query(source: CatalogSource, area: MusicSessionStorageArea) -> [String: Any]? {
        let suffix: String
        switch area {
        case .legacy: suffix = ""
        case .local: suffix = ".local.v2"
        case .cloud: suffix = ".sync.v1"
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix + suffix,
            kSecAttrAccount as String: source.rawValue,
            kSecAttrSynchronizable as String: area == .cloud,
        ]
        switch area {
        case .legacy:
            return query
        case .local, .cloud:
            guard usesDataProtectionKeychain else { return area == .local ? query : nil }
            query[kSecUseDataProtectionKeychain as String] = true
            return query
        }
    }
}

nonisolated private enum MusicSessionStorageError: LocalizedError {
    case noSession, unsupportedVersion, invalidSession
    var errorDescription: String? {
        switch self {
        case .noSession: "没有可同步的登录信息，请先扫码登录。"
        case .unsupportedVersion: "请更新 Miulu 后再恢复 iCloud 登录信息。"
        case .invalidSession: "iCloud 登录信息无效，请重新扫码登录。"
        }
    }
}

nonisolated private struct KeychainError: LocalizedError {
    let status: OSStatus
    init(_ status: OSStatus) { self.status = status }
    var errorDescription: String? {
        SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
    }
}
