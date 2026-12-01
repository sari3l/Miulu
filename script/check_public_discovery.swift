import Foundation
import Observation

private nonisolated final class ObservationCount: @unchecked Sendable {
    private let lock = NSLock()
    private var changes = 0
    var value: Int { lock.withLock { changes } }
    func increment() { lock.withLock { changes += 1 } }
}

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
    private var cancellations: Set<MusicDiscoveryRequest> = []

    func count(_ request: MusicDiscoveryRequest) -> Int { calls[request, default: 0] }
    func fail(_ request: MusicDiscoveryRequest, enabled: Bool) {
        if enabled { failures.insert(request) } else { failures.remove(request) }
    }
    func mismatch(_ request: MusicDiscoveryRequest) { mismatches.insert(request) }
    func cancel(_ request: MusicDiscoveryRequest, enabled: Bool) {
        if enabled { cancellations.insert(request) } else { cancellations.remove(request) }
    }

    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed {
        calls[request, default: 0] += 1
        try await Task.sleep(for: .milliseconds(20))
        if cancellations.contains(request) { throw CancellationError() }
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

private nonisolated final class SwitchableDiscoveryFixture: MusicDiscoveryLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    let reads = Reads()
    var sources: [CatalogSource] { lock.withLock { enabled ? [.netease, .qq, .appleMusic] : [.netease, .qq] } }
    var albumSources: [CatalogSource] { sources }
    func setEnabled(_ value: Bool) { lock.withLock { enabled = value } }
    func load(_ request: MusicDiscoveryRequest) async throws -> MusicDiscoveryFeed { await reads.load(request) }
    actor Reads {
        private(set) var count = 0
        private var pending: CheckedContinuation<Void, Never>?
        func isWaiting() -> Bool { pending != nil }
        func release() { pending?.resume(); pending = nil }
        func load(_ request: MusicDiscoveryRequest) async -> MusicDiscoveryFeed {
            count += 1
            let call = count
            if call == 1 { await withCheckedContinuation { pending = $0 } }
            return MusicDiscoveryFeed(playlists: [.init(source: request.source, externalID: "call-\(call)",
                title: "call-\(call)", subtitle: "", artworkURL: nil, trackCount: 1, ownerAccountID: "", isEditable: false)])
        }
    }
}

@main struct DiscoveryProbe {
    @MainActor static func checkSwitchableSources() async {
        let fixture = SwitchableDiscoveryFixture()
        let store = MusicDiscoveryStore(service: fixture)
        let apple = MusicDiscoveryRequest(source: .appleMusic, kind: .playlists)
        precondition(store.sources == [.qq, .netease])
        await store.load(apple)
        let initiallyLoaded = await fixture.reads.count
        precondition(initiallyLoaded == 0, "A disabled Apple Music source must never issue discovery requests")
        fixture.setEnabled(true)
        store.sourceAvailabilityDidChange()
        precondition(store.sources == [.appleMusic, .qq, .netease])
        let old = Task { await store.load(apple) }
        while !(await fixture.reads.isWaiting()) { await Task.yield() }
        fixture.setEnabled(false)
        store.sourceAvailabilityDidChange()
        precondition(!store.sources.contains(.appleMusic) && store.state(for: apple).feed.isEmpty)
        fixture.setEnabled(true)
        store.sourceAvailabilityDidChange()
        await store.load(apple)
        precondition(store.state(for: apple).feed.playlists.first?.title == "call-2")
        await fixture.reads.release()
        await old.value
        precondition(store.state(for: apple).feed.playlists.first?.title == "call-2", "A response from before switch-off must not replace the re-enabled source")
        fixture.setEnabled(false)
        store.sourceAvailabilityDidChange()
        precondition(store.state(for: apple).feed.isEmpty && store.sources == [.qq, .netease])
        print("PASS: discovery defaults off, source-priority ordering, live enable/disable, and stale responses across rapid toggles")
    }

    @MainActor static func main() async {
        await checkSwitchableSources()
        await checkRequestObservation()
        await checkSectionStatus()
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
        var projected = 0
        let largeLibrary = (0..<10_000).lazy.map { index in
            projected += 1
            return Track(source: .qq, providerID: "lazy-\(index)", playbackID: "lazy-\(index)", name: "Song", duration: 180)
        }
        let boundedMix = HomeListeningQueue.tracks(recent: [recent], library: largeLibrary)
        precondition(boundedMix.count == 100 && projected == 99,
                     "Stop projecting library records when the listening queue is full")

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
        let appleOnly = playlist(.appleMusic, "apple-only", "Apple Picks")
        let prioritized = HomeEditorialComposer.select(groups: [[neOnly], [qqOnly], [appleOnly]], excluding: [], daySeed: 42, limit: 3)
        precondition(prioritized.map(\.source) == [.appleMusic, .qq, .netease],
                     "Recommendation priority must not depend on provider completion order")
        let fallback = HomeEditorialComposer.select(groups: [[], [neOnly], [qqOnly]], excluding: [], daySeed: 42, limit: 3)
        precondition(fallback.map(\.source) == [.qq, .netease], "Empty preferred sources must allow lower-priority recommendations")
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
        print("PASS: public discovery, per-request observation and stable state identity, themed cache isolation, daily composition, cross-shelf deduplication, provider failure and offline refresh")
    }

    @MainActor private static func observe(_ store: MusicDiscoveryStore, request: MusicDiscoveryRequest,
                                           changes: ObservationCount) {
        withObservationTracking {
            let state = store.state(for: request)
            _ = state.feed
            _ = state.isLoading
            _ = state.errorMessage
            _ = state.loadedAt
        } onChange: { changes.increment() }
    }

    @MainActor private static func checkSectionStatus() async {
        let fixture = DiscoveryFixture()
        let store = MusicDiscoveryStore(service: fixture)
        let qq = MusicDiscoveryRequest(source: .qq, kind: .playlists)
        let netease = MusicDiscoveryRequest(source: .netease, kind: .playlists)
        precondition(store.sectionStatus(for: .playlists) == .loading)
        await fixture.fail(qq, enabled: true)
        await fixture.fail(netease, enabled: true)
        await store.load(qq)
        precondition(store.sectionStatus(for: .playlists) == .loading,
                     "Do not flash failure while another source has not finished")
        await store.load(netease)
        precondition(store.sectionStatus(for: .playlists) == .unavailable,
                     "A wholly unavailable shelf has one actionable state")
        let changes = ObservationCount()
        withObservationTracking { _ = store.sectionStatus(for: .playlists) }
            onChange: { changes.increment() }
        await fixture.fail(qq, enabled: false)
        await store.load(qq, forceRefresh: true)
        precondition(changes.value > 0, "Aggregate observers must see recovery")
        precondition(store.sectionStatus(for: .playlists) == .content,
                     "A failed peer must not display a warning beside usable content")
        await fixture.fail(qq, enabled: true)
        await store.load(qq, forceRefresh: true)
        precondition(store.sectionStatus(for: .playlists) == .content,
                     "Failed refresh keeps cached content and hides technical errors")

        // A response for a different kind cannot make this shelf look usable.
        let album = MusicDiscoveryRequest(source: .qq, kind: .newAlbums)
        await store.load(album)
        precondition(store.sectionStatus(for: .newAlbums) == .content)
        store.state(for: qq).feed = store.state(for: album).feed
        precondition(store.sectionStatus(for: .playlists) == .unavailable)
        for request in [qq, netease] {
            let state = store.state(for: request)
            state.feed = MusicDiscoveryFeed()
            state.errorMessage = nil
            state.loadedAt = .now
        }
        precondition(store.sectionStatus(for: .playlists) == .empty)
        precondition(store.sectionStatus(for: .newReleases) == .loading,
                     "Different kinds keep independent status")
        print("PASS: aggregate discovery availability, pending peer, all failure, recovery, cached refresh and kind isolation")
    }

    @MainActor private static func checkRequestObservation() async {
        let fixture = DiscoveryFixture()
        let store = MusicDiscoveryStore(service: fixture)
        let qq = MusicDiscoveryRequest(source: .qq, kind: .playlists)
        let netease = MusicDiscoveryRequest(source: .netease, kind: .playlists)
        let themed = MusicDiscoveryRequest(source: .qq, kind: .playlists, theme: .night)
        let releases = MusicDiscoveryRequest(source: .qq, kind: .newReleases)
        let initial = store.state(for: qq)
        precondition(initial === store.state(for: qq), "Empty request states must have stable identity before loading")
        precondition(initial.feed.isEmpty && !initial.isLoading && initial.loadedAt == nil)

        // Register exactly as a view/CarPlay refresh does, through state(for:),
        // before any feed has loaded. This catches dictionary-wide observation.
        let ownChanges = ObservationCount()
        observe(store, request: qq, changes: ownChanges)
        await store.load(netease)
        precondition(ownChanges.value == 0, "Another source must not invalidate the observed QQ feed")
        await store.load(themed)
        precondition(ownChanges.value == 0, "A themed request must not invalidate its source's public feed")
        await store.load(releases)
        precondition(ownChanges.value == 0, "Another feed kind must not invalidate public playlists")

        let firstFeedChanges = ObservationCount()
        withObservationTracking { _ = store.state(for: qq).feed } onChange: { firstFeedChanges.increment() }
        let firstLoadedChanges = ObservationCount()
        withObservationTracking { _ = store.state(for: qq).loadedAt } onChange: { firstLoadedChanges.increment() }
        async let home: Void = store.load(qq)
        async let carPlay: Void = store.load(qq)
        _ = await (home, carPlay)
        precondition(ownChanges.value == 1, "The observed request must invalidate when its first load begins")
        precondition(firstFeedChanges.value == 1 && firstLoadedChanges.value == 1,
                     "First completion must reach observers of the original empty state's feed and date")
        precondition(initial === store.state(for: qq) && !initial.feed.isEmpty && !initial.isLoading)
        let firstCalls = await fixture.count(qq)
        precondition(firstCalls == 1, "Concurrent UI and CarPlay loads must still share one request")

        let refreshChanges = ObservationCount()
        observe(store, request: qq, changes: refreshChanges)
        await store.load(qq)
        precondition(refreshChanges.value == 0, "A cache hit must not invalidate feed consumers")
        let cachedCalls = await fixture.count(qq)
        precondition(cachedCalls == firstCalls)
        let refreshFeedChanges = ObservationCount()
        withObservationTracking { _ = initial.feed } onChange: { refreshFeedChanges.increment() }
        let refreshLoadedChanges = ObservationCount()
        withObservationTracking { _ = initial.loadedAt } onChange: { refreshLoadedChanges.increment() }
        let neteaseChanges = ObservationCount()
        observe(store, request: netease, changes: neteaseChanges)
        await store.load(qq, forceRefresh: true)
        precondition(refreshChanges.value == 1 && refreshFeedChanges.value == 1 && refreshLoadedChanges.value == 1,
                     "Forced refresh must publish into the same observable state")
        precondition(neteaseChanges.value == 0, "QQ refresh must not invalidate Netease consumers")
        precondition(initial === store.state(for: qq))
        let refreshCalls = await fixture.count(qq)
        precondition(refreshCalls == firstCalls + 1)

        let preservedIDs = initial.feed.playlists.map(\.id)
        let preservedDate = initial.loadedAt
        let failedFeedChanges = ObservationCount()
        withObservationTracking { _ = initial.feed } onChange: { failedFeedChanges.increment() }
        await fixture.fail(qq, enabled: true)
        await store.load(qq, forceRefresh: true)
        precondition(initial === store.state(for: qq) && initial.errorMessage != nil && !initial.isLoading)
        precondition(initial.feed.playlists.map(\.id) == preservedIDs && initial.loadedAt == preservedDate)
        precondition(failedFeedChanges.value == 0, "A failed refresh must not replace a usable feed")

        await fixture.fail(qq, enabled: false)
        await fixture.cancel(qq, enabled: true)
        await store.load(qq, forceRefresh: true)
        precondition(initial === store.state(for: qq) && !initial.isLoading && initial.errorMessage == nil)
        precondition(initial.feed.playlists.map(\.id) == preservedIDs && initial.loadedAt == preservedDate,
                     "Service cancellation must preserve the last completed feed without certifying a new cache date")
        precondition(failedFeedChanges.value == 0)
        await fixture.cancel(qq, enabled: false)
        await store.load(qq, forceRefresh: true)
        precondition(failedFeedChanges.value == 1 && initial === store.state(for: qq),
                     "A cancelled request must be retryable and publish through the retained state")
    }
}
