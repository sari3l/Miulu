import Foundation

enum ArtistCollaborationProbe {
    nonisolated static let a = MusicArtistSnapshot(source: .netease, providerID: "a", name: "周杰倫")
    nonisolated static let b = MusicArtistSnapshot(source: .netease, providerID: "b", name: "李玟")
    nonisolated static let c = MusicArtistSnapshot(source: .netease, providerID: "c", name: "温岚")

    nonisolated static func song(_ id: String, title: String = "共同歌曲", artists: [MusicArtistSnapshot]) -> MusicTrackSnapshot {
        .init(source: artists[0].source, catalogID: id, playbackID: id, title: title,
              artists: artists.map(\.name), album: "专辑", pictureID: nil, lyricID: nil,
              duration: 240, artistSnapshots: artists)
    }

    @MainActor static func check() async throws {
        await checkHeroArtwork()
        let duet = song("ab", artists: [a, b])
        var graph = ArtistCollaborationGraph()
        graph.record([duet, duet])
        precondition(graph.recordings.count == 1)
        precondition(graph.collaborators(of: a).map(\.id) == [b.id])
        precondition(graph.collaborators(of: b).map(\.id) == [a.id], "Learning A—B must also expose B—A")
        let otherA = MusicArtistSnapshot(source: .qq, providerID: "qq-a", name: "周杰伦")
        let otherB = MusicArtistSnapshot(source: .qq, providerID: "qq-b", name: "李玟")
        graph.record([song("qq-ab", artists: [otherA, otherB])])
        precondition(graph.recordings.count == 1 && graph.artists.count == 2)
        precondition(graph.collaborators(of: otherB).first?.recordingCount == 1)
        precondition(graph.collaborators(of: otherB).first?.artist.providerIDs.contains(a.id) == true)

        // A third endpoint is learned later; its earlier B—C evidence must join
        // the same node transitively instead of creating a duplicate neighbor.
        let thirdB = MusicArtistSnapshot(source: .joox, providerID: "joox-b", name: "李玟")
        graph.record([song("bc", title: "另外一首", artists: [thirdB, c])])
        var linkedB = otherB
        linkedB.alternateIDs = [thirdB.id]
        graph.record([song("bridge", title: "映射歌曲", artists: [otherA, linkedB])])
        precondition(graph.collaborators(of: b).count == 2)
        precondition(graph.collaborators(of: c).first?.artist.providerIDs.contains(b.id) == true)
        graph.record([song("trio", title: "三人合作", artists: [a, b, c])])
        precondition(graph.collaborators(of: a).count == 2)
        precondition(graph.collaborators(of: c).count == 2, "Every credited pair in a trio is reciprocal")
        let count = graph.recordings.count
        graph.record([song("live", title: "共同歌曲 (Live)", artists: [a, b])])
        precondition(graph.recordings.count == count + 1, "Different versions remain separate evidence")
        let stranger = MusicArtistSnapshot(source: .netease, providerID: "stranger", name: a.name)
        precondition(graph.collaborators(of: stranger).isEmpty, "Names cannot substitute for provider identity")
        graph.record([song("self", artists: [a, a]), song("placeholder", artists: [a,
            .init(source: .netease, providerID: "display:unknown", name: "路人")])])
        precondition(graph.recordings.count == count + 1, "No self edges or fabricated endpoint IDs")
        precondition(graph.collaborators(of: b).contains { $0.artist.displayName == "周杰伦" })

        var enriched = ArtistCollaborationGraph()
        enriched.record([duet])
        enriched.record([song("ab", artists: [a, b, c])])
        precondition(enriched.recordings.count == 1 && enriched.collaborators(of: c).count == 2,
                     "Later complete credits must augment existing recording evidence")

        let directory = URL.temporaryDirectory.appending(path: "miulu-collaborations-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "graph.json")
        let store = ArtistCollaborationStore(fileURL: url)
        await store.record([duet])
        let reopened = ArtistCollaborationStore(fileURL: url)
        let reverse = await reopened.collaborators(of: b)
        precondition(reverse.map(\.id) == [a.id], "Reverse links must survive relaunch")

        let queuedURL = directory.appending(path: "queued.json")
        let queued = ArtistCollaborationStore(fileURL: queuedURL)
        queued.recordInBackground([duet])
        queued.recordInBackground([song("ab", artists: [a, b, c])])
        let queuedEdges = await queued.collaborators(of: c)
        precondition(queuedEdges.count == 2, "Reads must observe all evidence enqueued before them")
        let queuedReopened = ArtistCollaborationStore(fileURL: queuedURL)
        let persistedEdges = await queuedReopened.collaborators(of: c)
        precondition(persistedEdges.count == 2, "Queued updates must retain ordering and persist their final graph")
        for index in 0..<20 {
            queued.recordInBackground([song("pending-\(index)", title: "Pending \(index)", artists: [a, c])])
        }
        try await queued.clear()
        let clearedEdges = await queued.collaborators(of: a)
        precondition(clearedEdges.isEmpty, "A queued old generation must not undo clear")
        let clearedReopened = ArtistCollaborationStore(fileURL: queuedURL)
        let reopenedEdges = await clearedReopened.collaborators(of: a)
        precondition(reopenedEdges.isEmpty, "Cleared queued evidence must not reappear on disk")

        let requestGeneration = queued.recordingGeneration()
        try await queued.clear()
        queued.recordInBackground([duet], ifGeneration: requestGeneration)
        let rejectedLateEdges = await queued.collaborators(of: a)
        precondition(rejectedLateEdges.isEmpty && !FileManager.default.fileExists(atPath: queuedURL.path),
                     "A pre-clear network response cannot enqueue graph work after clear or recreate its file")
        let freshGeneration = queued.recordingGeneration()
        queued.recordInBackground([duet], ifGeneration: freshGeneration)
        let freshEdges = await queued.collaborators(of: a)
        precondition(freshEdges.map(\.id) == [b.id] && FileManager.default.fileExists(atPath: queuedURL.path),
                     "A request started after clear can enqueue and persist fresh graph evidence")
        print("PASS production graph conditional enqueue rejects pre-clear response and accepts post-clear response")

        let memory = ArtistCollaborationStore(fileURL: nil)
        let state = ArtistCollaborationsState(store: memory)
        let pages = Pages()
        await state.prepare(for: a, seeds: [duet], sources: [a.id])
        await state.loadInitialBatch { id, page, size in await pages.fetch(id, page: page, size: size) }
        precondition(state.collaborators.count == 2 && !state.hasMore)
        let requestCount = await pages.requestCount
        precondition(requestCount == 3, "Repeated upstream pages must terminate scanning")
        let pageReverse = await memory.collaborators(of: c)
        precondition(pageReverse.count == 2, "Later-page collaboration evidence must also be reciprocal")

        let cancelledStore = ArtistCollaborationStore(fileURL: nil)
        let cancelledState = ArtistCollaborationsState(store: cancelledStore)
        await cancelledState.prepare(for: a, seeds: [], sources: [a.id])
        let request = Task {
            await cancelledState.loadMore { _, page, size in
                try? await Task.sleep(for: .milliseconds(100))
                return .init(items: [duet], page: page, pageSize: size, totalCount: 1, hasMore: false)
            }
        }
        await Task.yield()
        request.cancel()
        _ = await request.value
        precondition(cancelledState.collaborators.isEmpty && !cancelledState.isLoading)
        let cancelledEdges = await cancelledStore.collaborators(of: a)
        precondition(cancelledEdges.isEmpty, "Cancelled requests must not insert late edges")

        let retryState = ArtistCollaborationsState(store: ArtistCollaborationStore(fileURL: nil))
        let selective = ArtistCollaborationsState(store: ArtistCollaborationStore(fileURL: nil))
        await selective.prepare(for: a, seeds: [], sources: [a.id, otherA.id])
        await selective.loadMore { id, page, size in
            precondition(id == a.id, "A working mapped source must not trigger the other catalogues")
            return .init(items: [duet], page: page, pageSize: size, totalCount: 1, hasMore: false)
        }
        precondition(!selective.hasMore && selective.collaborators.count == 1)
        await retryState.prepare(for: a, seeds: [duet], sources: [a.id])
        await retryState.loadMore { _, _, _ in throw URLError(.notConnectedToInternet) }
        precondition(retryState.collaborators.count == 1 && retryState.hasMore && retryState.errorMessage != nil)
        await retryState.loadMore { _, page, size in
            .init(items: [song("ac", artists: [a, c])], page: page, pageSize: size, totalCount: 1, hasMore: false)
        }
        precondition(retryState.collaborators.count == 2 && retryState.errorMessage == nil)
        let clearRacePassed = try await checkClearDuringFetch()
        precondition(clearRacePassed, "Clearing the graph during a provider fetch must reject the old page and keep retry available")
        print("PASS: persistent bidirectional collaboration graph, cross-source dedup, transitive IDs, multi-artist edges, pagination, cancellation and retry")
    }

    @MainActor static func checkClearDuringFetch() async throws -> Bool {
        let directory = URL.temporaryDirectory.appending(path: "miulu-collaborations-fetch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appending(path: "graph.json")
        let store = ArtistCollaborationStore(fileURL: fileURL)
        let state = ArtistCollaborationsState(store: store)
        await state.prepare(for: a, seeds: [], sources: [a.id])
        let gate = SuspendedPage()
        let request = Task {
            await state.loadInitialBatch { _, page, size in
                await gate.wait()
                return .init(items: [song("late", artists: [a, b])], page: page, pageSize: size, totalCount: 1, hasMore: false)
            }
        }
        for _ in 0..<400 {
            if await gate.started { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let didStart = await gate.started
        precondition(didStart, "Expected the production state to enter its provider request")
        try await store.clear()
        precondition(!FileManager.default.fileExists(atPath: fileURL.path))
        await gate.release()
        await request.value
        let lateEdges = await store.collaborators(of: a)
        let rejected = lateEdges.isEmpty && !FileManager.default.fileExists(atPath: fileURL.path)
            && !state.isLoading && state.hasMore
        // Unbuffered diagnostics survive the intentional precondition failure
        // when this same probe runs against the saved before source.
        FileHandle.standardOutput.write(Data("\(rejected ? "PASS" : "FAIL") production artist state rejects pre-clear fetched page: edges=\(lateEdges.count), fileExists=\(FileManager.default.fileExists(atPath: fileURL.path)), retryPending=\(state.hasMore)\n".utf8))

        let retry = PageRequests()
        await state.loadInitialBatch { _, page, size in
            await retry.record(page)
            return .init(items: [song("fresh", artists: [a, c])], page: page, pageSize: size, totalCount: 1, hasMore: false)
        }
        let freshEdges = await store.collaborators(of: a)
        let pages = await retry.pages
        let recovered = pages == [1] && freshEdges.map(\.id) == [c.id]
            && FileManager.default.fileExists(atPath: fileURL.path) && !state.isLoading
        FileHandle.standardOutput.write(Data("\(recovered ? "PASS" : "FAIL") production artist state retries unconsumed initial page after clear: pages=\(pages), edges=\(freshEdges.map(\.id))\n".utf8))
        return rejected && recovered
    }

    actor SuspendedPage {
        private(set) var started = false
        private var continuation: CheckedContinuation<Void, Never>?
        func wait() async {
            started = true
            await withCheckedContinuation { continuation = $0 }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

    actor PageRequests {
        private(set) var pages: [Int] = []
        func record(_ page: Int) { pages.append(page) }
    }

    static func checkHeroArtwork() async {
        let qq = MusicArtistSnapshot(source: .qq, providerID: "0025NhlN2yWrP4", name: "周杰伦")
        let other = MusicArtistSnapshot(source: .qq, providerID: "00011122233344", name: "李玟")
        let netease = song("ab", artists: [a, b])
        let candidate = song("qq-ab", artists: [qq, other])
        let matching = ArtistHeroArtworkPolicy.qqArtist(for: a, evidence: [netease], candidates: [candidate])
        precondition(matching?.providerIDs.contains(qq.id) == true)
        precondition(ArtistHeroArtworkPolicy.qqArtworkURL(for: matching!)?.contains("T001R800x800") == true)
        precondition(ArtistHeroArtworkPolicy.qqArtist(for: a, evidence: [netease], candidates: [
            song("different", title: "另一首歌", artists: [qq, other])
        ]) == nil, "Equal names alone cannot select another provider's photo")
        let known = await ArtistHeroArtworkResolver().artwork(for: matching!, recordings: []) { _ in
            preconditionFailure("A known QQ ID must not need another search")
        } validate: { _ in }
        precondition(known?.contains(qq.providerID) == true)
        let failed = await ArtistHeroArtworkResolver().artwork(for: matching!, recordings: []) { _ in [] }
            validate: { _ in throw URLError(.badServerResponse) }
        precondition(failed == nil, "A failed QQ image must leave the original banner available")
        let discovered = await ArtistHeroArtworkResolver().artwork(for: a, recordings: [netease]) { _ in [candidate] }
            validate: { _ in }
        precondition(discovered == known)
        precondition(netease.source == .netease && netease.artistSnapshots[0].id == a.id,
                     "Artwork preference must not rebind content IDs")
        print("PASS: QQ 800px artist banner preference, recording-based identity lookup, failure fallback and unchanged routes")
    }

    actor Pages {
        private(set) var requestCount = 0
        func fetch(_ id: CatalogEntityID, page: Int, size: Int) -> MusicCatalogPage<MusicTrackSnapshot> {
            requestCount += 1
            let track = page == 1 ? song("ab", artists: [a, b]) : song("abc", title: "后续合唱", artists: [a, b, c])
            return .init(items: [track], page: page, pageSize: size, totalCount: nil, hasMore: true)
        }
    }
}
