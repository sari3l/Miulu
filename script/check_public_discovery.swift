import Foundation

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

actor DiscoveryFixture: MusicDiscoveryLoading {
    nonisolated let sources: [CatalogSource] = [.qq, .netease]
    nonisolated let albumSources: [CatalogSource] = [.qq]
    private var calls: [MusicDiscoveryRequest: Int] = [:]
    private var failures: Set<MusicDiscoveryRequest> = []
    private var mismatches: Set<MusicDiscoveryRequest> = []

    func count(_ request: MusicDiscoveryRequest) -> Int { calls[request, default: 0] }
    func fail(_ request: MusicDiscoveryRequest, enabled: Bool) {
        if enabled { failures.insert(request) } else { failures.remove(request) }
    }
    func mismatch(_ request: MusicDiscoveryRequest) { mismatches.insert(request) }

    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed {
        calls[request, default: 0] += 1
        try await Task.sleep(for: .milliseconds(20))
        if failures.contains(request) { throw URLError(.notConnectedToInternet) }
        let source: CatalogSource = mismatches.contains(request) ? .joox : request.source
        switch request.kind {
        case .playlists:
            return MusicDiscoveryFeed(playlists: [MusicPlaylistSnapshot(
                source: source, externalID: request.theme?.rawValue ?? "public",
                title: "\(source.rawValue) \(request.theme?.rawValue ?? "Public playlist")", subtitle: "",
                artworkURL: nil, trackCount: 2, ownerAccountID: "", isEditable: false
            )])
        case .newReleases:
            return MusicDiscoveryFeed(tracks: [MusicTrackSnapshot(
                source: source, catalogID: "song", playbackID: "song", title: "New release",
                artists: ["Artist"], album: "Album", pictureID: nil, lyricID: nil, duration: 180
            )])
        case .newAlbums:
            return MusicDiscoveryFeed(albums: [MusicAlbumSnapshot(
                source: source, providerID: "new-album", title: "New album", artists: [], artworkURL: nil
            )])
        }
    }
}

@main struct DiscoveryProbe {
    @MainActor static func main() async {
        let fixture = DiscoveryFixture()
        let store = MusicDiscoveryStore(service: fixture)
        let qq = MusicDiscoveryRequest(source: .qq, kind: .playlists)
        let netease = MusicDiscoveryRequest(source: .netease, kind: .playlists)
        let releases = MusicDiscoveryRequest(source: .qq, kind: .newReleases)
        let albums = MusicDiscoveryRequest(source: .qq, kind: .newAlbums)
        await store.load(albums)
        precondition(store.state(for: albums).feed.albums.count == 1)
        precondition(!store.state(for: albums).feed.isEmpty, "An album-only feed is not empty")
        let unsupportedAlbums = MusicDiscoveryRequest(source: .netease, kind: .newAlbums)
        await store.load(unsupportedAlbums)
        let unsupportedAlbumCalls = await fixture.count(unsupportedAlbums)
        precondition(unsupportedAlbumCalls == 0, "Only advertised album feeds may be requested")

        async let home: Void = store.load(qq)
        async let browse: Void = store.load(qq)
        _ = await (home, browse)
        let coalescedCount = await fixture.count(qq)
        precondition(coalescedCount == 1, "Home and Discover must share an in-flight fetch")
        precondition(store.state(for: qq).feed.playlists.count == 1)
        await store.load(qq)
        let cachedCount = await fixture.count(qq)
        precondition(cachedCount == 1, "Tab switches must reuse the public cache")

        await fixture.fail(netease, enabled: true)
        async let failedProvider: Void = store.load(netease)
        async let independentFeed: Void = store.load(releases)
        _ = await (failedProvider, independentFeed)
        precondition(store.state(for: netease).errorMessage != nil)
        precondition(store.state(for: releases).feed.tracks.count == 1,
                     "A failed provider must not hide another feed")
        await fixture.fail(netease, enabled: false)
        await store.load(netease, forceRefresh: true)
        precondition(store.state(for: netease).errorMessage == nil)
        precondition(!store.state(for: netease).feed.isEmpty)

        await fixture.fail(qq, enabled: true)
        await store.load(qq, forceRefresh: true)
        precondition(store.state(for: qq).errorMessage != nil)
        precondition(!store.state(for: qq).feed.isEmpty, "Refresh failure must preserve usable cards")

        let cancelledCaller = Task { await store.load(releases, forceRefresh: true) }
        cancelledCaller.cancel()
        await cancelledCaller.value
        precondition(!store.state(for: releases).isLoading)
        precondition(store.state(for: releases).errorMessage == nil,
                     "Leaving a tab must not cancel the shared public fetch")

        await fixture.mismatch(releases)
        await store.load(releases, forceRefresh: true)
        precondition(store.state(for: releases).errorMessage != nil)
        precondition(store.state(for: releases).feed.tracks.first?.source == .qq,
                     "Reject cross-provider identities without replacing valid data")
        await fixture.mismatch(albums)
        await store.load(albums, forceRefresh: true)
        precondition(store.state(for: albums).errorMessage != nil)
        precondition(store.state(for: albums).feed.albums.first?.source == .qq)

        let recent = Track(source: .qq, providerID: "one", playbackID: "one", name: "Recent", duration: 180)
        let duplicate = Track(source: .qq, providerID: "alias", playbackID: "one", name: "Duplicate", duration: 180)
        let saved = Track(source: .netease, providerID: "two", playbackID: "two", name: "Saved", duration: 180)
        let mix = HomeListeningQueue.tracks(recent: [recent], library: [duplicate, saved])
        precondition(mix.map(\.name) == ["Recent", "Saved"], "Personal station keeps history first without duplicate recordings")
        precondition(HomeListeningQueue.tracks(recent: [], library: []).isEmpty,
                     "No fabricated personal mix for a new listener")

        let expiring = MusicDiscoveryStore(service: fixture, cacheLifetime: 0)
        let beforeExpiry = await fixture.count(netease)
        await expiring.load(netease)
        await expiring.load(netease)
        let afterExpiry = await fixture.count(netease)
        precondition(afterExpiry == beforeExpiry + 2)

        let unsupported = MusicDiscoveryRequest(source: .joox, kind: .playlists)
        await store.load(unsupported)
        let unsupportedCalls = await fixture.count(unsupported)
        precondition(unsupportedCalls == 0)

        let themed = MusicDiscoveryRequest(source: .qq, kind: .playlists, theme: .night)
        await store.load(themed)
        precondition(store.state(for: themed).feed.playlists.first?.externalID == "night")
        precondition(store.state(for: qq).feed.playlists.first?.externalID == "public",
                     "Theme caches cannot overwrite general discovery feeds")
        let invalidTheme = MusicDiscoveryRequest(source: .qq, kind: .newAlbums, theme: .night)
        await store.load(invalidTheme)
        let invalidThemeCalls = await fixture.count(invalidTheme)
        precondition(invalidThemeCalls == 0)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 9, day: 23, hour: 8))!
        let plan = HomeEditorialPlan(date: morning, calendar: calendar)
        let sameDay = HomeEditorialPlan(date: morning.addingTimeInterval(3600), calendar: calendar)
        precondition(plan.slots.map(\.id) == sameDay.slots.map(\.id))
        precondition(plan.slots[1].theme == .focus)
        let night = HomeEditorialPlan(date: morning.addingTimeInterval(-7 * 3600), calendar: calendar)
        precondition(night.slots[1].theme == .night)
        precondition(Set(plan.slots.map(\.id)).count == plan.slots.count)

        func playlist(_ source: CatalogSource, _ id: String, _ title: String) -> MusicPlaylistSnapshot {
            MusicPlaylistSnapshot(source: source, externalID: id, title: title, subtitle: "",
                                  artworkURL: nil, trackCount: 1, ownerAccountID: "", isEditable: false)
        }
        let duplicateQQ = playlist(.qq, "same", "Night Mix")
        let duplicateNE = playlist(.netease, "other", "night-mix")
        let qqOnly = playlist(.qq, "qq-only", "Guitars")
        let neOnly = playlist(.netease, "ne-only", "Piano")
        let groups = [[duplicateQQ, duplicateQQ, qqOnly], [duplicateNE, neOnly]]
        let picked = HomeEditorialComposer.select(groups: groups, excluding: [], daySeed: 42, limit: 8)
        precondition(picked.count == 3, "Deduplicate IDs and equivalent titles across providers")
        precondition(Set(picked.map(\.source)).count == 2, "Keep both available providers represented")
        precondition(picked.map(\.id) == HomeEditorialComposer.select(groups: groups, excluding: [], daySeed: 42, limit: 8).map(\.id),
                     "Daily ordering must be deterministic")
        let remaining = HomeEditorialComposer.select(groups: groups, excluding: picked, daySeed: 42, limit: 8)
        precondition(remaining.isEmpty, "A playlist must not reappear in another Home shelf")
        precondition(HomeEditorialComposer.select(groups: groups, excluding: [], daySeed: 42, limit: 0).isEmpty)

        let editorialFixture = DiscoveryFixture()
        let editorialStore = MusicDiscoveryStore(service: editorialFixture)
        let editorial = HomeEditorialContent()
        await editorialFixture.fail(qq, enabled: true)
        await editorial.load(using: editorialStore)
        precondition(!editorial.isUnavailable)
        precondition(editorial.sections.allSatisfy { !$0.playlists.isEmpty }, "One provider failure cannot erase the homepage")
        let previousCards = editorial.sections.flatMap(\.playlists).map(\.id)
        for slot in editorial.plan.slots {
            for source in editorialFixture.sources {
                await editorialFixture.fail(MusicDiscoveryRequest(source: source, kind: .playlists, theme: slot.theme), enabled: true)
            }
        }
        await editorial.load(using: editorialStore, forceRefresh: true)
        precondition(editorial.sections.flatMap(\.playlists).map(\.id) == previousCards,
                     "An offline refresh must preserve previously usable shelves")
        let emptyEditorial = HomeEditorialContent()
        let emptyStore = MusicDiscoveryStore(service: editorialFixture)
        await emptyEditorial.load(using: emptyStore)
        precondition(emptyEditorial.isUnavailable, "A new offline listener gets an actionable whole-page state")
        let sceneRequest = MusicDiscoveryRequest(source: .qq, kind: .playlists, theme: emptyEditorial.plan.slots[1].theme)
        await editorialFixture.fail(sceneRequest, enabled: false)
        await emptyEditorial.load(using: emptyStore, forceRefresh: true)
        precondition(!emptyEditorial.isUnavailable && !emptyEditorial.sections[1].playlists.isEmpty,
                     "Recovered theme content must remain visible even when general recommendations fail")
        print("PASS: public discovery, themed cache isolation, daily composition, cross-shelf deduplication, provider failure and offline refresh")
    }
}
