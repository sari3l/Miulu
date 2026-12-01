import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

private actor FakeLyricsSource {
    var calls = 0
    private var pending: [Int: CheckedContinuation<SourceLyrics, Error>] = [:]
    func fetch(_ request: CatalogLyricsRequest) async throws -> SourceLyrics {
        calls += 1
        let index = calls
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }
    func complete(_ index: Int, _ text: String) {
        pending.removeValue(forKey: index)?.resume(returning:
            SourceLyrics(original: "[00:01]" + text, translated: "[00:01]翻译", provenance: .official))
    }
    func fail(_ index: Int) { pending.removeValue(forKey: index)?.resume(throwing: URLError(.timedOut)) }
}

@main struct LyricsCacheProbe {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            if !value { FileHandle.standardError.write(Data("FAIL after \(checks) checks: \(message)\n".utf8)) }
            precondition(value, message)
            checks += 1
        }
        func waitForCalls(_ count: Int, _ source: FakeLyricsSource) async throws {
            for _ in 0..<200 {
                if await source.calls >= count { return }
                try await Task.sleep(for: .milliseconds(2))
            }
            preconditionFailure("Missing fake request \(count)")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = Date.now
        let cache = LyricsContentCache(directory: directory, memoryLimit: 2, now: { base })
        let source = FakeLyricsSource()
        let a = CatalogLyricsRequest(source: .qq, lyricID: "123", playbackID: "play-123")
        let otherSource = CatalogLyricsRequest(source: .netease, lyricID: "123", playbackID: "play-123")
        let otherVersion = CatalogLyricsRequest(source: .qq, lyricID: "456", playbackID: "play-123")
        let otherPlayback = CatalogLyricsRequest(source: .qq, lyricID: "123", playbackID: "play-456")
        let appleTrack = Track(source: .appleMusic, providerID: "apple-id", playbackID: "apple-id",
            name: "Nocturne", artistNames: ["Jay Chou"], albumName: "November's Chopin", duration: 229)
        let appleRequest = CatalogLyricsRequest(appleTrack)
        check(appleRequest.source == .appleMusic && appleRequest.title == "Nocturne"
              && appleRequest.artists == ["Jay Chou"] && appleRequest.album == "November's Chopin"
              && appleRequest.duration == 229, "Lyric requests snapshot recording metadata for cross-catalog matching")
        func load(_ request: CatalogLyricsRequest, force: Bool = false) -> Task<CachedLyricsContent?, Error> {
            Task { try await cache.load(for: request, forceRefresh: force) { try await source.fetch($0) } }
        }

        // Reproduce the old path against the actual model: a provider Track is
        // an uninserted projection, so context.save cannot cache its lyrics.
        let container = try ModelContainer(for: Schema(MiuluSchema.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let record = LocalTrackRecord(matchKey: "lyric-projection")
        record.title = "Song"
        context.insert(record)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let read = LibraryReadStore.shared(in: context).snapshot
        let projection = read.displayTrack(id: record.localID)!
        check(projection.modelContext == nil && projection.identityRecord == nil,
              "Published lyric consumers are detached DTO projections")
        projection.lyrics = "[00:01]Downloaded"
        projection.lyricsFetchedAt = base
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let reloaded = LibraryReadStore.shared(in: context).snapshot.displayTrack(id: record.localID)!
        check(reloaded.lyrics.isEmpty && reloaded.lyricsFetchedAt == nil,
              "Saving the writer context cannot persist downloaded lyrics on a detached DTO projection")

        let first = load(a)
        try await waitForCalls(1, source)
        let joined = load(a)
        try await Task.sleep(for: .milliseconds(10))
        check(await source.calls == 1, "Identical concurrent requests share one fetch")
        await source.complete(1, "Original")
        let firstValue = try await first.value
        check(try await joined.value?.document == firstValue?.document, "Shared waiters receive the same parsed result")
        check(firstValue?.fetchedAt == base && firstValue?.document.lines.first?.translated == "翻译", "Timestamp and translation persist")
        check(try await load(a).value?.lyrics.original == "[00:01]Original", "Fresh cache must avoid network")
        let callsAfterCached = await source.calls, parsesAfterCached = await cache.parseCount
        check(callsAfterCached == 1 && parsesAfterCached == 1, "Repeated playback reuses both network and parse work")
        let restored = LyricsContentCache(directory: directory, now: { base })
        check(try await restored.cached(for: a)?.lyrics.original == "[00:01]Original", "New cache instance restores disk content")
        check(try await restored.cached(for: otherSource) == nil, "Provider keys cannot bleed across sources")
        check(try await restored.cached(for: otherVersion) == nil, "Different lyric versions cannot share data")
        check(try await restored.cached(for: otherPlayback) == nil, "Different playback endpoints remain isolated")

        let expired = LyricsContentCache(directory: directory, now: { base.addingTimeInterval(LyricsContentCache.lifetime + 1) })
        let stale = try await expired.cached(for: a)
        check(stale?.isFresh(at: base.addingTimeInterval(LyricsContentCache.lifetime + 1)) == false,
              "Disk timestamps retain the original 30-day expiry")
        let refresh = Task { try await expired.load(for: a) { try await source.fetch($0) } }
        try await waitForCalls(2, source)
        await source.complete(2, "Refreshed")
        check(try await refresh.value?.lyrics.original == "[00:01]Refreshed", "Expired lyrics refresh")

        let forced = load(a, force: true)
        try await waitForCalls(3, source)
        await source.complete(3, "Forced")
        check(try await forced.value?.lyrics.original == "[00:01]Forced", "Forced fetch bypasses fresh memory")
        await cache.invalidate(a)
        check(try await cache.cached(for: a) == nil, "Explicit invalidation removes memory and disk")

        let cancelling = load(a)
        try await waitForCalls(4, source)
        let survivor = load(a)
        try await Task.sleep(for: .milliseconds(10))
        cancelling.cancel()
        do { _ = try await cancelling.value; preconditionFailure("Cancelled waiter returned a value") }
        catch is CancellationError { checks += 1 }
        await source.complete(4, "Survivor")
        check(try await survivor.value?.lyrics.original == "[00:01]Survivor", "One cancelled listener must not cancel another")

        let obsolete = load(a, force: true)
        try await waitForCalls(5, source)
        obsolete.cancel()
        do { _ = try await obsolete.value; preconditionFailure("Cancelled request returned a value") }
        catch is CancellationError { checks += 1 }
        let replacement = load(a, force: true)
        try await waitForCalls(6, source)
        await source.complete(6, "Latest")
        _ = try await replacement.value
        await source.complete(5, "Late old result")
        try await Task.sleep(for: .milliseconds(10))
        check(try await cache.cached(for: a)?.lyrics.original == "[00:01]Latest", "Late cancelled results cannot overwrite replacement")

        let fail = load(otherVersion)
        try await waitForCalls(7, source)
        await source.fail(7)
        do { _ = try await fail.value; preconditionFailure("Failed request returned a value") }
        catch { checks += 1 }
        let retry = load(otherVersion)
        try await waitForCalls(8, source)
        await source.complete(8, "Retry")
        check(try await retry.value?.lyrics.original == "[00:01]Retry", "Failure does not poison future retries")
        let empty = try await cache.load(for: otherPlayback) { _ in
            SourceLyrics(original: " \n", translated: nil, provenance: .official)
        }
        let cachedEmpty = try await cache.cached(for: otherPlayback)
        check(empty == nil && cachedEmpty == nil, "Empty responses are not negative cached")

        // Stress only the pure parser, with a main-actor heartbeat to expose
        // whether parsing accidentally inherits the caller's actor.
        let large = (0..<12_000).map { "[\($0 / 60):\(String(format: "%02d", $0 % 60))]第\($0)行歌词" }.joined(separator: "\n")
        var beats = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                beats += 1
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        let parsedLarge = try await cache.cached(for: otherPlayback,
            fallback: SourceLyrics(original: large, translated: nil, provenance: .official))
        check(parsedLarge?.document.lines.count == 12_000, "Background parsing retains the complete lyric document")
        heartbeat.cancel()
        check(beats > 1, "Main actor must advance while the cache parses a large document")
        let parses = await cache.parseCount
        _ = try await cache.cached(for: otherPlayback)
        check(await cache.parseCount == parses, "Parsed documents are reused for identical input")
        let diskBytes: Int64
        do { diskBytes = try await cache.diskUsage() }
        catch {
            FileHandle.standardError.write(Data("Cache location: \(directory.path); contents: \((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])\n".utf8))
            throw error
        }
        check(diskBytes > 0, "Downloaded lyrics are included in cache storage accounting")
        let duringClear = load(a, force: true)
        try await waitForCalls(9, source)
        try await cache.clear()
        do { _ = try await duringClear.value; preconditionFailure("Clear left its consumer waiting") }
        catch is CancellationError { checks += 1 }
        await source.complete(9, "Late after clear")
        try await Task.sleep(for: .milliseconds(10))
        check(try await cache.diskUsage() == 0, "Clear removes all disk content")
        check(try await cache.cached(for: a) == nil, "Late response cannot recreate cleared memory/disk content")
        let afterClear = load(a)
        try await waitForCalls(10, source)
        await source.complete(10, "After clear")
        check(try await afterClear.value?.lyrics.original == "[00:01]After clear", "A new request works after cache clear")
        print("PASS: \(checks) lyric cache checks (projection regression, disk, endpoint isolation, TTL, force, cancellation, retry, background parse)")
    }
}
