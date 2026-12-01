import Foundation
import Security

// Deliberately isolated from real Keychain, iCloud, accounts, and network.
nonisolated enum CatalogSource: String, Sendable { case netease, qq, joox }

enum ProbeError: Error { case unavailable }

final class MemoryItems: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var writes = 0
    var inaccessible = false
    var writeCount: Int { lock.withLock { writes } }
    func read(_ key: String) throws -> Data? {
        try lock.withLock {
            if inaccessible { throw ProbeError.unavailable }
            return items[key]
        }
    }
    func write(_ data: Data?, key: String) throws {
        try lock.withLock {
            if inaccessible { throw ProbeError.unavailable }
            writes += 1
            items[key] = data
        }
    }
}

struct MemoryStorage: MusicSessionStorage {
    let local = MemoryItems()
    let cloud: MemoryItems
    func read(source: CatalogSource, area: MusicSessionStorageArea) throws -> Data? {
        try (area == .cloud ? cloud : local).read(area.rawValue + source.rawValue)
    }
    func write(_ data: Data, source: CatalogSource, area: MusicSessionStorageArea) throws {
        try (area == .cloud ? cloud : local).write(data, key: area.rawValue + source.rawValue)
    }
    func remove(source: CatalogSource, area: MusicSessionStorageArea) throws {
        try (area == .cloud ? cloud : local).write(nil, key: area.rawValue + source.rawValue)
    }
}

// A slow system Keychain call is synchronous inside its storage actor. Keep
// this fixture gated instead of relying on a host-dependent latency threshold.
final class CloudReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var armed = false
    private var entered = false
    private var finished = false
    private var usedMainThread = false

    func arm() { lock.withLock { armed = true } }
    var state: (entered: Bool, finished: Bool, usedMainThread: Bool) {
        lock.withLock { (entered, finished, usedMainThread) }
    }
    func release() { semaphore.signal() }
    func blockIfArmed() {
        let shouldWait = lock.withLock {
            guard armed else { return false }
            armed = false
            entered = true
            usedMainThread = Thread.isMainThread
            return true
        }
        guard shouldWait else { return }
        // A regression must fail, not deadlock the entire test process.
        _ = semaphore.wait(timeout: .now() + 2)
        lock.withLock { finished = true }
    }
}

struct GatedCloudStorage: MusicSessionStorage {
    let base: MemoryStorage
    let gate: CloudReadGate
    func read(source: CatalogSource, area: MusicSessionStorageArea) throws -> Data? {
        if area == .cloud { gate.blockIfArmed() }
        return try base.read(source: source, area: area)
    }
    func write(_ data: Data, source: CatalogSource, area: MusicSessionStorageArea) throws {
        try base.write(data, source: source, area: area)
    }
    func remove(source: CatalogSource, area: MusicSessionStorageArea) throws {
        try base.remove(source: source, area: area)
    }
}

@main struct AccountSyncProbe {
    static func expect(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        print("ok: \(message)")
    }

    @MainActor
    static func verifyCloudReadDoesNotBlockUI() async throws {
        let gate = CloudReadGate()
        let storage = GatedCloudStorage(base: MemoryStorage(cloud: MemoryItems()), gate: gate)
        let store = KeychainSessionStore(storage: storage)
        let session = ["MUSIC_U": "fixture-gated-cloud"]
        try await store.save(session, for: .netease)
        gate.arm()
        let read = Task { @MainActor in try await store.load(for: .netease) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !gate.state.entered, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        let state = gate.state
        gate.release()
        let restored = try await read.value
        expect(state.entered && !state.finished && !state.usedMainThread,
               "MainActor remains responsive while the real session actor waits for cloud storage")
        expect(restored == session, "slow cloud read preserves the usable local account")
    }

    static func main() async throws {
        try await verifyCloudReadDoesNotBlockUI()
        let cloud = MemoryItems()
        let macStorage = MemoryStorage(cloud: cloud)
        let phoneStorage = MemoryStorage(cloud: cloud)
        let mac = KeychainSessionStore(storage: macStorage)
        let phone = KeychainSessionStore(storage: phoneStorage)
        let first = ["MUSIC_U": "fixture-first", "__csrf": "fixture-csrf"]
        let second = ["MUSIC_U": "fixture-second", "__csrf": "fixture-csrf-2"]
        let qq = ["musicid": "fixture-id", "musickey": "fixture-key", "loginType": "2"]

        expect(try await phone.load(for: .netease) == nil, "fresh device can wait for a later cloud login")
        expect(try await !phone.needsReconciliation(for: .netease, currentSession: nil), "unchanged empty account does not interrupt provider requests")
        try macStorage.write(JSONEncoder().encode(first.merging(["anonymous-cookie": "discard"]) { a, _ in a }), source: .netease, area: .legacy)
        expect(try await mac.load(for: .netease) == first, "legacy migration retains only NetEase credential fields")
        expect(try macStorage.read(source: .netease, area: .legacy) == nil, "legacy removed only after local migration is persisted")
        expect(try await phone.needsReconciliation(for: .netease, currentSession: nil), "late cloud login is detected before loading")
        expect(try await phone.load(for: .netease) == first, "Mac login arrives on a device that already started")
        expect(try await !phone.needsReconciliation(for: .netease, currentSession: first), "unchanged cloud login does not interrupt provider requests")
        expect(try await phone.load(for: .qq) == nil, "provider records remain isolated")

        let refreshed = first.merging(["__csrf": "local-refresh"]) { _, b in b }
        try await phone.save(refreshed, for: .netease)
        expect(try await mac.load(for: .netease) == first, "routine cookie updates do not publish to cloud")
        expect(try await phone.load(for: .netease) == refreshed, "local cookie updates survive reconciliation of unchanged cloud record")

        try await phone.signOut(for: .netease, everywhere: false, mutationRevision: 4)
        expect(try await phone.load(for: .netease) == nil, "local logout suppresses automatic import")
        expect(try await mac.load(for: .netease) == first, "local logout preserves another device")
        try await mac.save(second, for: .netease)
        try await mac.publishLogin(for: .netease)
        expect(try await phone.load(for: .netease) == nil, "new remote login does not undo explicit local logout")
        expect(try await !phone.needsReconciliation(for: .netease, currentSession: nil), "local logout suppresses background reconciliation")
        let restartedPhone = KeychainSessionStore(storage: phoneStorage)
        expect(try await restartedPhone.load(for: .netease) == nil, "local logout survives process restart")
        try await restartedPhone.resumeSynchronization(for: .netease)
        expect(try await restartedPhone.load(for: .netease) == second, "explicit cloud restore re-enables import")

        try await restartedPhone.delete(for: .netease)
        expect(try await restartedPhone.load(for: .netease) == nil, "expired cloud generation is not imported repeatedly")
        expect(try await mac.load(for: .netease) == second, "expiration does not delete another device's login")
        try await mac.publishLogin(for: .netease)
        expect(try await restartedPhone.load(for: .netease) == second, "a newly confirmed login can recover an expired device")

        try await mac.signOut(for: .netease, everywhere: true, mutationRevision: 10)
        expect(try await restartedPhone.needsReconciliation(for: .netease, currentSession: second), "remote logout is detected while a device is running")
        expect(try await restartedPhone.load(for: .netease) == nil, "global logout tombstone clears a previously cached login")
        let staleStorage = MemoryStorage(cloud: cloud)
        try staleStorage.write(JSONEncoder().encode(first), source: .netease, area: .legacy)
        let staleMac = KeychainSessionStore(storage: staleStorage)
        expect(try await staleMac.load(for: .netease) == nil, "global logout wins over a legacy credential on an offline device")
        expect(try await !mac.save(first, for: .netease, mutationRevision: 9), "stale persistence cannot overwrite logout")

        let beforeStaleRestore = macStorage.local.writeCount
        do {
            try await mac.resumeSynchronization(for: .netease, expectedMutationRevision: 9)
            preconditionFailure("A stale restore must not undo logout")
        } catch is CancellationError { print("ok: stale cloud restore cannot undo logout") }
        do {
            try await mac.publishLogin(for: .netease, expectedMutationRevision: 9)
            preconditionFailure("A stale login publication must not follow logout")
        } catch is CancellationError { print("ok: stale login publication cannot follow logout") }
        expect(macStorage.local.writeCount == beforeStaleRestore, "rejected session operations perform no local writes")

        try await mac.save(qq.merging(["qrsig": "discard", "p_skey": "discard"]) { a, _ in a }, for: .qq)
        let writesBeforeSameSession = macStorage.local.writeCount
        for _ in 0..<100 {
            try await mac.save(qq.merging(["qrsig": "discard", "p_skey": "discard"]) { a, _ in a }, for: .qq)
        }
        expect(macStorage.local.writeCount == writesBeforeSameSession, "identical credential responses do not rewrite Keychain")
        expect(try await phone.load(for: .qq) == nil, "saving locally is not an authorization to sync")
        try await mac.publishLogin(for: .qq)
        expect(try await phone.load(for: .qq) == qq, "QQ handoff excludes intermediate QR and OAuth cookies")
        cloud.inaccessible = true
        expect(try await phone.load(for: .qq) == qq, "cloud unavailability preserves the existing local login")
        do {
            _ = try await phone.load(for: .qq, mutationRevision: 12)
            preconditionFailure("Explicit refresh must report cloud unavailability")
        } catch ProbeError.unavailable { print("ok: explicit refresh reports cloud unavailability") }
        try await phone.save(second, for: .netease)
        do {
            try await phone.publishLogin(for: .netease)
            preconditionFailure("Expected unavailable cloud write")
        } catch ProbeError.unavailable { print("ok: unavailable cloud upload reported") }
        expect(try await phone.load(for: .netease) == second, "QR login remains usable without iCloud")
        cloud.inaccessible = false
        expect(try await phone.load(for: .netease) == second, "pending explicit login uploads when cloud returns")
        expect(try await mac.load(for: .netease) == second, "recovered upload is available on the other device")

        let isolatedCloud = MemoryItems()
        let isolatedStorage = MemoryStorage(cloud: isolatedCloud)
        let isolated = KeychainSessionStore(storage: isolatedStorage)
        try await isolated.save(first, for: .netease)
        try await isolated.resumeSynchronization(for: .netease)
        expect(try await isolated.load(for: .netease) == first, "manual restore with empty cloud retains a usable local session")
        isolatedCloud.inaccessible = true
        try await isolated.resumeSynchronization(for: .netease)
        expect(try await isolated.load(for: .netease) == first, "manual restore with unavailable cloud retains a usable local session")
        let offlineLegacyStorage = MemoryStorage(cloud: isolatedCloud)
        try offlineLegacyStorage.write(JSONEncoder().encode(first), source: .netease, area: .legacy)
        let offlineLegacy = KeychainSessionStore(storage: offlineLegacyStorage)
        expect(try await offlineLegacy.load(for: .netease) == first, "legacy migration preserves login when cloud is unavailable")
        isolatedCloud.inaccessible = false
        expect(try await offlineLegacy.load(for: .netease) == first, "legacy migration retries upload when cloud returns")
        expect(try await KeychainSessionStore(storage: MemoryStorage(cloud: isolatedCloud)).load(for: .netease) == first, "recovered legacy migration reaches a new device")

        let signed = SystemMusicSessionStorage(usesDataProtectionKeychain: true)
        let cloudQuery = signed.query(source: .qq, area: .cloud) ?? [:]
        let localQuery = signed.query(source: .qq, area: .local) ?? [:]
        let legacyQuery = signed.query(source: .qq, area: .legacy) ?? [:]
        expect(cloudQuery[kSecAttrSynchronizable as String] as? Bool == true, "cloud query explicitly opts into iCloud Keychain")
        expect(localQuery[kSecAttrSynchronizable as String] as? Bool == false, "device state is never synchronized")
        expect(cloudQuery[kSecUseDataProtectionKeychain as String] as? Bool == true, "macOS cloud keychain uses data protection")
        expect(localQuery[kSecUseDataProtectionKeychain as String] as? Bool == true, "signed builds keep the login in data protection")
        expect(legacyQuery[kSecUseDataProtectionKeychain as String] == nil, "migration can read the old macOS keychain")

        // Ad-hoc builds (community DMG) have no keychain entitlement.
        let adHoc = SystemMusicSessionStorage(usesDataProtectionKeychain: false)
        let adHocLocal = adHoc.query(source: .qq, area: .local) ?? [:]
        expect(adHoc.query(source: .qq, area: .cloud) == nil, "builds without the entitlement keep no iCloud copy")
        expect(adHocLocal[kSecUseDataProtectionKeychain as String] == nil, "builds without the entitlement use the login keychain")
        expect(adHocLocal[kSecAttrService as String] as? String != legacyQuery[kSecAttrService as String] as? String,
               "the login keychain fallback never reuses the legacy migration item")
        print("Account sync storage checks passed (no real credentials or cloud used).")
    }
}
