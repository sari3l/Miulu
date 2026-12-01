import Foundation
import Security

// Exercises the real keychain from an ad-hoc signed binary, like the community DMG.
// Uses a throwaway service name, so it never sees or changes real Miulu logins.
nonisolated enum CatalogSource: String, Sendable, CaseIterable { case netease, qq, joox }

@main struct AdHocKeychainCheck {
    static func main() async {
        var failures = 0
        func expect(_ condition: Bool, _ message: String) {
            if condition { print("ok   \(message)") } else { failures += 1; print("FAIL \(message)") }
        }

        let storage = SystemMusicSessionStorage(servicePrefix: "app.eonsen.miulu.adhoc-check.\(UUID().uuidString)")
        defer { for source in CatalogSource.allCases { try? storage.remove(source: source, area: .local) } }

        // The check only means something if this binary lacks the entitlement, as the DMG does,
        // and if detection agrees with what the keychain really allows.
        expect(!SystemMusicSessionStorage.hasDataProtectionKeychain, "entitlement detection reports no keychain entitlement")
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: storage.servicePrefix + ".probe",
            kSecAttrAccount as String: "probe",
            kSecUseDataProtectionKeychain as String: true,
            kSecValueData as String: Data("x".utf8),
        ]
        let probeStatus = SecItemAdd(probe as CFDictionary, nil)
        if probeStatus == errSecSuccess { SecItemDelete(probe as CFDictionary) }
        expect(probeStatus == errSecMissingEntitlement, "data protection keychain refuses writes (status \(probeStatus))")

        let session = ["MUSIC_U": "adhoc-check", "__csrf": "token"]
        let store = KeychainSessionStore(storage: storage)
        do {
            try await store.save(session, for: .netease)
            let saved = try await store.load(for: .netease)
            expect(saved == session, "login is saved without the entitlement")

            try await store.publishLogin(for: .netease)
            expect(true, "completing a QR login does not fail without iCloud Keychain")
            expect(try storage.read(source: .netease, area: .cloud) == nil, "nothing is published to iCloud")

            let relaunched = try await KeychainSessionStore(storage: storage).load(for: .netease)
            expect(relaunched == session, "login survives a relaunch")

            var loginKeychain = storage.query(source: .netease, area: .local) ?? [:]
            loginKeychain[kSecReturnData as String] = true
            expect(loginKeychain[kSecUseDataProtectionKeychain as String] == nil, "local login uses the login keychain")
            expect(SecItemCopyMatching(loginKeychain as CFDictionary, nil) == errSecSuccess,
                   "login is stored in the regular login keychain")

            try await store.signOut(for: .netease, everywhere: false, mutationRevision: 1)
            let afterSignOut = try await store.load(for: .netease)
            expect(afterSignOut == nil, "sign out on this device clears the login")
        } catch {
            expect(false, "keychain operation threw: \(error.localizedDescription)")
        }

        if failures > 0 {
            print("\(failures) ad-hoc keychain check(s) failed.")
            exit(1)
        }
        print("Ad-hoc keychain checks passed (throwaway service, no real logins touched).")
    }
}
