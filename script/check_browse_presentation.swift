import Foundation

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

// Native MusicKit is a boundary of this directory/cache probe. It is exercised
// by platform builds; this fixture never prompts for real device permissions.
nonisolated enum AppleMusicCatalog {
    static func categories() async throws -> [SearchBrowseCategory] { throw MusicServiceError.sourceUnavailable }
    static func playlists(category: SearchBrowseCategory?, page: Int, limit: Int) async throws -> [MusicPlaylistSnapshot] { throw MusicServiceError.sourceUnavailable }
}

actor CategoryFixture {
    let artworkDelay: Duration
    private(set) var categoriesCalls: [CatalogSource: Int] = [:]
    private(set) var artworkCalls: [String: Int] = [:]
    private(set) var peak = 0
    private var active = 0

    init(artworkDelay: Duration = .milliseconds(20)) { self.artworkDelay = artworkDelay }

    func categories(_ source: CatalogSource) async throws -> [SearchBrowseCategory] {
        categoriesCalls[source, default: 0] += 1
        try await Task.sleep(for: .milliseconds(20))
        return [SearchBrowseCategory(source: source, providerID: "1", title: "流行", group: "流派")]
    }

    func artwork(_ category: SearchBrowseCategory) async throws -> String? {
        artworkCalls[category.id, default: 0] += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: artworkDelay)
        if category.providerID == "missing" { throw URLError(.notConnectedToInternet) }
        return "https://example.com/\(category.id).jpg"
    }
}

@MainActor final class RadioFixture {
    var calls: [String: Int] = [:]
    var held: Set<String> = []
    var failures: Set<String> = []
    var empty: Set<String> = []
    var continuations: [String: CheckedContinuation<Void, Never>] = [:]

    func fetch(_ label: String, source: CatalogSource = .qq) async throws -> [MusicRadioSectionSnapshot] {
        calls[label, default: 0] += 1
        if held.contains(label) {
            await withCheckedContinuation { continuations[label] = $0 }
        }
        if failures.contains(label) { throw URLError(.notConnectedToInternet) }
        if empty.contains(label) { return [] }
        return [MusicRadioSectionSnapshot(source: source, externalID: label, title: label, radios: [])]
    }

    func release(_ label: String) { continuations.removeValue(forKey: label)?.resume() }
    func waitUntilHeld(_ label: String) async {
        while continuations[label] == nil { await Task.yield() }
    }
}

@main struct BrowsePresentationProbe {
    @MainActor static func main() async throws {
        let fixture = CategoryFixture()
        let directory = SearchBrowseDirectory(fetchCategories: { try await fixture.categories($0) },
                                              fetchArtwork: { try await fixture.artwork($0) })
        async let first = directory.categories(source: .qq)
        async let second = directory.categories(source: .qq)
        let (categories, same) = try await (first, second)
        precondition(categories == same)
        _ = try await directory.categories(source: .qq)
        let categoryCalls = await fixture.categoriesCalls
        precondition(categoryCalls[.qq] == 1, "Landing revisits share directory requests and cache")
        let qq = categories[0]
        let netease = SearchBrowseCategory(source: .netease, providerID: qq.providerID, title: qq.title, group: qq.group)
        async let cover1 = directory.artwork(for: qq)
        async let cover2 = directory.artwork(for: qq)
        let (url1, url2) = await (cover1, cover2)
        precondition(url1 == url2 && url1 != nil)
        let otherURL = await directory.artwork(for: netease)
        precondition(otherURL != url1, "Equal category IDs across providers must not share artwork")
        _ = await directory.artwork(for: qq)
        let coverCalls = await fixture.artworkCalls
        precondition(coverCalls[qq.id] == 1)
        let missing = SearchBrowseCategory(source: .qq, providerID: "missing", title: "Missing", group: "")
        let missingURL = await directory.artwork(for: missing)
        precondition(missingURL == nil)
        _ = await directory.artwork(for: missing)
        let missingCalls = await fixture.artworkCalls
        precondition(missingCalls[missing.id] == 1, "Failures must not repeatedly refetch on view updates")
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let category = SearchBrowseCategory(source: .qq, providerID: "parallel-\(index)", title: "", group: "")
                    _ = await directory.artwork(for: category)
                }
            }
        }
        let peak = await fixture.peak
        precondition(peak <= 4, "A category grid must bound parallel requests")

        let sharedCategory = SearchBrowseCategory(source: .qq, providerID: "shared-cancel", title: "", group: "")
        let departing = Task { await directory.artwork(for: sharedCategory) }
        let remaining = Task { await directory.artwork(for: sharedCategory) }
        try await Task.sleep(for: .milliseconds(5))
        departing.cancel()
        let cancelledResult = await departing.value
        let retainedResult = await remaining.value
        precondition(cancelledResult == nil && retainedResult != nil)
        let sharedCalls = await fixture.artworkCalls
        precondition(sharedCalls[sharedCategory.id] == 1, "One departing row must not cancel another row's shared request")

        let scrollingFixture = CategoryFixture(artworkDelay: .milliseconds(80))
        let scrollingDirectory = SearchBrowseDirectory(fetchCategories: { _ in [] }, fetchArtwork: { try await scrollingFixture.artwork($0) })
        let obsolete = (0..<32).map { index in
            Task {
                await scrollingDirectory.artwork(for: SearchBrowseCategory(source: .qq, providerID: "obsolete-\(index)", title: "", group: ""))
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        obsolete.forEach { $0.cancel() }
        let visible = await scrollingDirectory.artwork(for: SearchBrowseCategory(source: .qq, providerID: "visible", title: "", group: ""))
        for task in obsolete { _ = await task.value }
        let scrollingCalls = await scrollingFixture.artworkCalls.values.reduce(0, +)
        precondition(visible != nil && scrollingCalls <= 8, "Offscreen rows must release queued artwork lookups")

        let radio = RadioContentStore()
        let radioFixture = RadioFixture()
        await radio.load(source: .qq, contextID: "guest") { try await radioFixture.fetch("guest") }
        await radio.load(source: .qq, contextID: "guest") { try await radioFixture.fetch("guest") }
        precondition(radioFixture.calls["guest"] == 1, "Tab re-entry must not trigger a refresh")
        radioFixture.held.insert("refresh")
        let refresh = Task { await radio.load(source: .qq, contextID: "guest", forceRefresh: true) { try await radioFixture.fetch("refresh") } }
        await radioFixture.waitUntilHeld("refresh")
        precondition(radio.state(for: .qq, contextID: "guest").phase == .loading)
        precondition(radio.state(for: .qq, contextID: "guest").sections.first?.externalID == "guest",
                     "Refresh retains existing cards, so no skeleton replaces usable content")
        let duplicate = Task { await radio.load(source: .qq, contextID: "guest") { try await radioFixture.fetch("duplicate") } }
        await Task.yield()
        refresh.cancel() // The departing view doesn't own the shared fetch.
        radioFixture.release("refresh")
        await refresh.value
        await duplicate.value
        precondition(radioFixture.calls["duplicate"] == nil)
        precondition(radio.state(for: .qq, contextID: "guest").phase == .loaded)
        precondition(radio.state(for: .qq, contextID: "guest").sections.first?.externalID == "refresh")

        radioFixture.failures.insert("offline")
        await radio.load(source: .qq, contextID: "guest", forceRefresh: true) { try await radioFixture.fetch("offline") }
        precondition(radio.state(for: .qq, contextID: "guest").sections.first?.externalID == "refresh")
        radioFixture.held.insert("old-account")
        let old = Task { await radio.load(source: .qq, contextID: "old-account") { try await radioFixture.fetch("old-account") } }
        await radioFixture.waitUntilHeld("old-account")
        precondition(radio.state(for: .qq, contextID: "new-account").sections.isEmpty)
        await radio.load(source: .qq, contextID: "new-account") { try await radioFixture.fetch("new-account") }
        radioFixture.release("old-account")
        await old.value
        precondition(radio.state(for: .qq, contextID: "new-account").sections.first?.externalID == "new-account",
                     "A stale account response must never overwrite the active session")
        radioFixture.empty.insert("empty")
        await radio.load(source: .netease, contextID: "guest") { try await radioFixture.fetch("empty", source: .netease) }
        await radio.load(source: .netease, contextID: "guest") { try await radioFixture.fetch("empty", source: .netease) }
        precondition(radioFixture.calls["empty"] == 1)
        precondition(radio.state(for: .netease, contextID: "guest").phase == .empty)
        let cold = RadioContentStore()
        await cold.load(source: .qq, contextID: "guest") { try await radioFixture.fetch("offline") }
        precondition(cold.state(for: .qq, contextID: "guest").sections.isEmpty)
        await cold.load(source: .qq, contextID: "guest", forceRefresh: true) { try await radioFixture.fetch("recovered") }
        precondition(cold.state(for: .qq, contextID: "guest").phase == .loaded)
        print("PASS: category coalescing/cache/source isolation/request bounds/shared consumer cancellation/offscreen queue cancellation; radio cache, refresh retention, cancellation, session replacement, empty/error recovery")
    }
}
