import Foundation

// The production cookie merge/persist methods are compiled into CookieFixture;
// all persistence goes to this in-memory stand-in, never the system Keychain.
nonisolated enum CatalogSource: Sendable { case netease }
nonisolated enum MusicServiceError: Error { case requestFailed(String) }
nonisolated enum ProbeError: Error { case unavailable }
actor KeychainSessionStore {
    static let shared = KeychainSessionStore()
    private(set) var saves = 0
    private(set) var deletes = 0
    private(set) var session: [String: String]?
    private var failNext = false
    func failNextWrite() { failNext = true }
    func save(_ value: [String: String], for source: CatalogSource, mutationRevision: UInt64) throws -> Bool {
        saves += 1
        if failNext { failNext = false; throw ProbeError.unavailable }
        session = value
        return true
    }
    func delete(for source: CatalogSource, mutationRevision: UInt64) throws -> Bool {
        deletes += 1
        if failNext { failNext = false; throw ProbeError.unavailable }
        session = nil
        return true
    }
}
@main struct CookiePersistenceProbe {
    static func expect(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        print("ok: \(message)")
    }
    static func response(_ cookie: String?) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://fixture.invalid/")!, statusCode: 200,
                        httpVersion: nil, headerFields: cookie.map { ["Set-Cookie": $0] } ?? [:])!
    }
    static func main() async throws {
        let store = KeychainSessionStore.shared
        let jar = CookieFixture()
        let url = URL(string: "https://fixture.invalid/")!
        try await jar.absorbSetCookies(from: response("os=pc; Path=/"), responseURL: url)
        expect(await store.saves == 0, "anonymous response cookies are not persisted")
        try await jar.absorbCookieString("MUSIC_U=fixture;;__csrf=first")
        expect(await store.saves == 1, "first authenticated cookie jar is persisted before returning")
        for _ in 0..<100 {
            try await jar.absorbCookieString("MUSIC_U=fixture;;__csrf=first")
            try await jar.absorbSetCookies(from: response("__csrf=first; Path=/"), responseURL: url)
        }
        expect(await store.saves == 1, "200 unchanged cookie responses add no persistence calls")
        await store.failNextWrite()
        do {
            try await jar.absorbSetCookies(from: response("__csrf=second; Path=/"), responseURL: url)
            preconditionFailure("Expected unavailable persistence")
        } catch MusicServiceError.requestFailed { }
        expect(await jar.needsCookiePersistence, "a failed cookie write remains pending")
        try await jar.absorbSetCookies(from: response("__csrf=second; Path=/"), responseURL: url)
        expect(await store.session?["__csrf"] == "second", "an unchanged response retries a failed cookie write")
        expect(await !jar.needsCookiePersistence, "successful retry clears pending cookie persistence")
        let before = await store.saves
        try await jar.absorbSetCookies(from: response("__csrf=second; Path=/"), responseURL: url)
        expect(await store.saves == before, "successful retry restores write deduplication")
        await store.failNextWrite()
        do {
            try await jar.absorbCookieString("__csrf=third")
            preconditionFailure("Expected unavailable persistence")
        } catch MusicServiceError.requestFailed { }
        try await jar.absorbSetCookies(from: response(nil), responseURL: url)
        expect(await store.session?["__csrf"] == "third", "even a cookie-free response retries pending credential persistence")
        try await jar.absorbSetCookies(from: response("MUSIC_U=; Path=/"), responseURL: url)
        expect(await store.deletes == 1, "removing the authenticated cookie deletes persisted credentials")
        try await jar.absorbSetCookies(from: response("MUSIC_U=; Path=/"), responseURL: url)
        expect(await store.deletes == 1, "repeated expiration does not repeat credential deletion")
        print("NetEase cookie persistence checks passed (no real credentials or network).")
    }
}
