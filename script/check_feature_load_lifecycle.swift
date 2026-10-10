import Foundation

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

/// Continuations deliberately ignore cancellation, matching a shared provider
/// request that may finish after the page's waiter has gone away.
@MainActor final class ResponseGate<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Error>?
    var isWaiting: Bool { continuation != nil }
    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish(_ value: Value) { continuation?.resume(returning: value); continuation = nil }
    func fail(_ error: Error) { continuation?.resume(throwing: error); continuation = nil }
}

@main struct FeatureLoadLifecycleProbe {
    @MainActor static func ready(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        preconditionFailure("The controlled production load did not reach its suspension point")
    }

    @MainActor static func homeValue(_ name: String) -> MusicHomeRecommendations {
        MusicHomeRecommendations(playlists: [.init(source: .qq, externalID: name, title: name,
            subtitle: "", artworkURL: nil, trackCount: 1, ownerAccountID: "one", isEditable: false)], tracks: [])
    }

    @MainActor static func main() async throws {
        try await home()
        try await landing()
        try await pagination()
        print("PASS: production feature load owners recover cancellation, retain snapshots, reject stale responses/errors, and isolate account/source changes")
    }

    @MainActor static func home() async throws {
        let content = HomeRecommendationContent()
        func state(_ id: String = "one", _ version: UInt64 = 1) -> HomeSourceRecommendationState {
            content.state(for: .qq, accountID: id, sessionVersion: version)
        }
        let firstGate = ResponseGate<MusicHomeRecommendations>()
        let first = Task { await content.load(for: .qq, accountID: "one", sessionVersion: 1,
            isCurrentContext: { true }, fetch: { try await firstGate.wait() }) }
        try await ready { firstGate.isWaiting }
        precondition(state().phase == .loading)
        first.cancel()
        firstGate.finish(homeValue("cancelled"))
        await first.value
        precondition(state().phase == .idle, "Cancelled initial load must remain retryable")
        await content.load(for: .qq, accountID: "one", sessionVersion: 1, isCurrentContext: { true }, fetch: { homeValue("loaded") })
        precondition(state().phase == .loaded && state().playlists.first?.snapshot.title == "loaded")

        let refreshGate = ResponseGate<MusicHomeRecommendations>()
        let refresh = Task { await content.load(for: .qq, accountID: "one", sessionVersion: 1,
            isCurrentContext: { true }, fetch: { try await refreshGate.wait() }) }
        try await ready { refreshGate.isWaiting }
        refresh.cancel()
        refreshGate.finish(homeValue("discarded"))
        await refresh.value
        precondition(state().phase == .loaded && state().playlists.first?.snapshot.title == "loaded",
                     "Cancelling refresh restores the loaded snapshot")

        let staleGate = ResponseGate<MusicHomeRecommendations>()
        let currentGate = ResponseGate<MusicHomeRecommendations>()
        let stale = Task { await content.load(for: .qq, accountID: "one", sessionVersion: 1,
            isCurrentContext: { true }, fetch: { try await staleGate.wait() }) }
        try await ready { staleGate.isWaiting }
        let current = Task { await content.load(for: .qq, accountID: "two", sessionVersion: 2,
            isCurrentContext: { true }, fetch: { try await currentGate.wait() }) }
        try await ready { currentGate.isWaiting }
        stale.cancel()
        staleGate.fail(URLError(.notConnectedToInternet))
        await stale.value
        precondition(state("two", 2).phase == .loading, "Old cancellation/error cannot clear a newer account load")
        currentGate.finish(homeValue("new account"))
        await current.value
        precondition(state("two", 2).playlists.first?.snapshot.title == "new account")
        precondition(state().playlists.isEmpty, "A different account never exposes old account content")

        await content.load(for: .qq, accountID: "two", sessionVersion: 2, isCurrentContext: { true }, fetch: { throw URLError(.notConnectedToInternet) })
        guard case .failed = state("two", 2).phase else { preconditionFailure("A real provider error must remain visible") }
        precondition(state("two", 2).playlists.first?.snapshot.title == "new account")
        await content.load(for: .qq, accountID: "two", sessionVersion: 2, isCurrentContext: { true }, fetch: { .init(playlists: [], tracks: []) })
        precondition(state("two", 2).phase == .empty)

        let changedContextGate = ResponseGate<MusicHomeRecommendations>()
        var contextIsCurrent = true
        let changedContext = Task { await content.load(for: .qq, accountID: "two", sessionVersion: 2,
            isCurrentContext: { contextIsCurrent }, fetch: { try await changedContextGate.wait() }) }
        try await ready { changedContextGate.isWaiting }
        contextIsCurrent = false
        changedContextGate.finish(homeValue("invalid context"))
        await changedContext.value
        precondition(state("two", 2).phase == .empty && state("two", 2).playlists.isEmpty,
                     "A changed external context rejects completion even before the replacement page task begins")

        let olderGate = ResponseGate<MusicHomeRecommendations>()
        let latestGate = ResponseGate<MusicHomeRecommendations>()
        let older = Task { await content.load(for: .qq, accountID: "two", sessionVersion: 2,
            isCurrentContext: { true }, fetch: { try await olderGate.wait() }) }
        try await ready { olderGate.isWaiting }
        let latest = Task { await content.load(for: .qq, accountID: "two", sessionVersion: 2,
            isCurrentContext: { true }, fetch: { try await latestGate.wait() }) }
        try await ready { latestGate.isWaiting }
        olderGate.finish(homeValue("older"))
        await older.value
        precondition(state("two", 2).phase == .loading && state("two", 2).playlists.isEmpty,
                     "Uncancelled same-context completion cannot overwrite the latest request")
        latestGate.finish(homeValue("latest"))
        await latest.value
        precondition(state("two", 2).playlists.first?.snapshot.title == "latest")

        let signedOutGate = ResponseGate<MusicHomeRecommendations>()
        let signedOut = Task { await content.load(for: .qq, accountID: "two", sessionVersion: 2,
            isCurrentContext: { true }, fetch: { try await signedOutGate.wait() }) }
        try await ready { signedOutGate.isWaiting }
        await content.load(for: .qq, accountID: nil, sessionVersion: 3, isCurrentContext: { true }, fetch: { preconditionFailure("Signed-out load must not fetch") })
        signedOutGate.finish(homeValue("old user"))
        await signedOut.value
        precondition(content.state(for: .qq, accountID: nil, sessionVersion: 3).playlists.isEmpty)
        print("PASS: Home cancel→retry, refresh preservation, old account completion, real error, empty result and sign-out")
    }

    @MainActor static func landing() async throws {
        let state = SearchLandingPresentation()
        let a = SearchBrowseCategory(source: .qq, providerID: "a", title: "A", group: "Fixture")
        let b = SearchBrowseCategory(source: .netease, providerID: "b", title: "B", group: "Fixture")
        await state.load(source: .qq, fetch: { _ in [a] })
        let gate = ResponseGate<[SearchBrowseCategory]>()
        let cancelledB = Task { await state.load(source: .netease, fetch: { _ in try await gate.wait() }) }
        try await ready { gate.isWaiting }
        await state.load(source: .qq, fetch: { _ in [a] })
        cancelledB.cancel()
        gate.finish([b])
        await cancelledB.value
        precondition(state.categories == [a] && !state.isLoading && state.errorMessage == nil,
                     "A→B pending→A restores A, rather than retaining an empty loading screen")

        await state.load(source: .netease, fetch: { _ in throw URLError(.notConnectedToInternet) })
        precondition(state.errorMessage != nil && !state.isLoading)
        let lateGate = ResponseGate<[SearchBrowseCategory]>()
        let retryB = Task { await state.load(source: .netease, fetch: { _ in try await lateGate.wait() }) }
        try await ready { lateGate.isWaiting }
        await state.load(source: .qq, fetch: { _ in [a] })
        lateGate.finish([b])
        await retryB.value
        precondition(state.categories == [a] && !state.isLoading && state.errorMessage == nil,
                     "A late retry cannot replace the newly selected source even if its task ignores cancellation")

        let oldErrorGate = ResponseGate<[SearchBrowseCategory]>()
        let newGate = ResponseGate<[SearchBrowseCategory]>()
        let oldError = Task { await state.load(source: .netease, fetch: { _ in try await oldErrorGate.wait() }) }
        try await ready { oldErrorGate.isWaiting }
        let newer = Task { await state.load(source: .qq, fetch: { _ in try await newGate.wait() }) }
        try await ready { newGate.isWaiting }
        oldErrorGate.fail(URLError(.badServerResponse))
        await oldError.value
        precondition(state.isLoading && state.errorMessage == nil, "Old error/defer cannot disturb the active source")
        newGate.finish([a])
        await newer.value
        precondition(state.categories == [a] && !state.isLoading)
        await state.load(source: .qq, fetch: { _ in preconditionFailure("Reappearance must reuse the retained source content") })
        print("PASS: Search A→B→A, late retry, old error while new loading and retained-content reappearance")
    }
    @MainActor static func pagination() async throws {
        let state = CatalogCollectionPagination<String, MusicAlbumSnapshot>()
        func album(_ id: String) -> MusicAlbumSnapshot { .init(source: .qq, providerID: id, title: id) }
        let first = album("first"), second = album("second"), third = album("third")
        state.prepare("A", seed: [first], nextPage: 2, hasMore: true)
        await state.loadNext(for: "A", fetch: { page in
            precondition(page == 2)
            return .init(items: [second], hasMore: true)
        }, merge: { $0 + $1 })
        state.cancelLoading()
        precondition(!state.prepare("A", seed: [], nextPage: 1, hasMore: true), "A committed page does not load another merely on reappearance")
        precondition(state.items == [first, second] && state.nextPage == 3 && state.hasMore,
                     "Returning to the same route must retain all committed pages and its cursor")

        let cancelledGate = ResponseGate<CatalogCollectionPage<MusicAlbumSnapshot>>()
        let cancelled = Task { await state.loadNext(for: "A", fetch: { page in
            precondition(page == 3)
            return try await cancelledGate.wait()
        }, merge: { $0 + $1 }) }
        try await ready { cancelledGate.isWaiting }
        cancelled.cancel()
        state.cancelLoading()
        await state.loadNext(for: "A", fetch: { _ in preconditionFailure("Disappeared pagination must reject queued callbacks") }, merge: { $0 + $1 })
        precondition(state.prepare("A"), "Reappearance explicitly resumes a cancelled nonempty page, independent of a lazy sentinel onAppear order")
        let resumedGate = ResponseGate<CatalogCollectionPage<MusicAlbumSnapshot>>()
        let resumed = Task { await state.loadNext(for: "A", fetch: { page in
            precondition(page == 3, "Cancelling a page does not advance its cursor")
            return try await resumedGate.wait()
        }, merge: { $0 + $1 }) }
        try await ready { resumedGate.isWaiting }
        cancelledGate.finish(.init(items: [album("stale")], hasMore: false))
        await cancelled.value
        precondition(state.isLoading && state.items == [first, second], "Old cancellation cannot finish a resumed page")
        resumedGate.finish(.init(items: [third], hasMore: true))
        await resumed.value
        precondition(state.items == [first, second, third] && state.nextPage == 4)

        let urlCancelGate = ResponseGate<CatalogCollectionPage<MusicAlbumSnapshot>>()
        let urlCancelled = Task { await state.loadNext(for: "A", fetch: { _ in try await urlCancelGate.wait() }, merge: { $0 + $1 }) }
        try await ready { urlCancelGate.isWaiting }
        urlCancelled.cancel()
        urlCancelGate.fail(URLError(.cancelled))
        await urlCancelled.value
        state.cancelLoading()
        precondition(state.prepare("A"), "URLSession cancellation before onDisappear also preserves the interrupted page")

        let staleGate = ResponseGate<CatalogCollectionPage<MusicAlbumSnapshot>>()
        let stale = Task { await state.loadNext(for: "A", fetch: { _ in try await staleGate.wait() }, merge: { $0 + $1 }) }
        try await ready { staleGate.isWaiting }
        state.prepare("B")
        precondition(state.items.isEmpty && state.nextPage == 1 && state.hasMore && !state.isLoading)
        await state.loadNext(for: "B", fetch: { _ in .init(items: [album("B")], hasMore: true) }, merge: { $0 + $1 })
        staleGate.finish(.init(items: [album("late A")], hasMore: false))
        await stale.value
        precondition(state.items.map(\.title) == ["B"] && state.nextPage == 2 && state.hasMore,
                     "An old route response cannot replace the new route's collection")
        await state.loadNext(for: "B", fetch: { _ in throw URLError(.notConnectedToInternet) }, merge: { $0 + $1 })
        precondition(state.errorMessage != nil && state.nextPage == 2 && state.items.map(\.title) == ["B"])
        await state.loadNext(for: "B", fetch: { page in
            precondition(page == 2, "Explicit retry repeats the failed page")
            return .init(items: [album("B2")], hasMore: false)
        }, merge: { $0 + $1 })
        precondition(state.errorMessage == nil && !state.hasMore && state.nextPage == 3)
        state.cancelLoading()
        precondition(!state.prepare("B"))
        await state.loadNext(for: "B", fetch: { _ in preconditionFailure("Completed route remains complete after return") }, merge: { $0 + $1 })
        precondition(state.items.map(\.title) == ["B", "B2"])
        state.prepare("merge-old")
        let mergeGate = ResponseGate<[MusicAlbumSnapshot]>()
        let merging = Task { await state.loadNext(for: "merge-old", fetch: { _ in .init(items: [first], hasMore: true) },
            merge: { _, _ in try! await mergeGate.wait() }) }
        try await ready { mergeGate.isWaiting }
        state.cancelLoading()
        state.prepare("merge-new")
        await state.loadNext(for: "merge-new", fetch: { _ in .init(items: [second], hasMore: false) }, merge: { $0 + $1 })
        mergeGate.finish([first])
        await merging.value
        precondition(state.items == [second] && !state.hasMore && state.nextPage == 2,
                     "Old asynchronous merge cannot publish after navigation changes its owner")
        print("PASS: production collection pagination preserves pages/cursor, resumes cancellation, rejects stale routes and retries failed pages")
    }

}
