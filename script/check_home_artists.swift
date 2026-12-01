import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}

@MainActor final class ArtistFixture: HomeArtistContentLoading {
    var responses: [CatalogEntityID: [MusicAlbumSnapshot]] = [:]
    var failures: Set<CatalogEntityID> = []
    var calls = 0
    var delay: Duration = .milliseconds(1)
    func homeArtistSources(for artist: MusicArtistSnapshot) -> [CatalogEntityID] { artist.providerIDs }
    func homeArtistAlbums(for artist: MusicArtistSnapshot) async throws -> [MusicAlbumSnapshot] {
        calls += 1
        try await Task.sleep(for: delay)
        if failures.contains(artist.id) { throw URLError(.notConnectedToInternet) }
        return responses[artist.id] ?? []
    }
}

@main struct HomeArtistProbe {
    @MainActor static func main() async throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let a = MusicArtistSnapshot(source: .qq, providerID: "a", name: "Same name")
        let b = MusicArtistSnapshot(source: .qq, providerID: "b", name: "Same name")
        let recent = HomeArtistInterest(artist: a, playCount: 2, lastPlayedAt: now)
        let favorite = HomeArtistInterest(artist: b, favoriteWeight: 8)
        let ancient = HomeArtistInterest(artist: a, playCount: 100, lastPlayedAt: now.addingTimeInterval(-200 * 86_400))
        precondition(HomeArtistProfile.ranked([ancient], at: now).isEmpty, "Old counts cannot dominate current interests")
        precondition(HomeArtistProfile.ranked([recent, favorite], at: now).map(\.id) == [b.id, a.id], "Favorites matter; equal names don't merge")
        precondition(HomeArtistProfile(interests: [recent]).title == "最近在听的艺人", "Two listens are not frequent listening")
        precondition(HomeArtistProfile(interests: [favorite]).title == "从喜欢的艺人听起")
        let displayOnly = MusicArtistSnapshot(source: .qq, providerID: "display:a", name: "A")
        precondition(HomeArtistProfile.ranked([HomeArtistInterest(artist: displayOnly, favoriteWeight: 8)], at: now).isEmpty)
        var alias = MusicArtistSnapshot(source: .netease, providerID: "alias", name: "Translated name")
        alias.alternateIDs = [a.id]
        let merged = HomeArtistProfile.ranked([recent, HomeArtistInterest(artist: alias, playCount: 1, lastPlayedAt: now)], at: now)
        precondition(merged.count == 1 && merged[0].playCount == 3, "Proven aliases share listening evidence")
        precondition(Set(merged[0].artist.providerIDs) == Set([a.id, alias.id]), "Merged signals retain fallback endpoints")
        precondition(HomeArtistProfile.ranked([ancient, recent], at: now)[0].playCount == 2,
                     "An old recording's lifetime count cannot be revived by a new listen")

        func album(_ id: String, days: Double?, artist: MusicArtistSnapshot = a) -> MusicAlbumSnapshot {
            MusicAlbumSnapshot(source: artist.source, providerID: id, title: id, artists: [artist],
                               releaseDate: days.map { now.addingTimeInterval(-$0 * 86_400) })
        }
        let new = album("new", days: 2)
        let heard = album("heard", days: 1)
        let old = album("old", days: 181)
        let unknown = album("unknown", days: nil)
        let future = album("future", days: -1)
        let work = HomeArtistWorks(interest: recent, albums: [heard, new, new, old, unknown, future])
        let selection = HomeArtistAlbumSelection.compose(works: [work], heard: [heard.id], now: now)
        precondition(selection.releases.map(\.id) == [new.id], "Only dated, released, unheard recent albums are new")
        precondition(selection.works[0].albums.map(\.id) == [old.id, unknown.id], "Older work stays separate and duplicates disappear")
        let overflow = album("shared", days: 200)
        let many = HomeArtistWorks(interest: recent, albums: (0..<6).map { album("old-\($0)", days: 200) } + [overflow])
        let second = HomeArtistWorks(interest: favorite, albums: [overflow])
        let bounded = HomeArtistAlbumSelection.compose(works: [many, second], heard: [], now: now)
        precondition(bounded.works.count == 2 && bounded.works[1].albums[0].id == overflow.id,
                     "Deduplication must not consume albums beyond a visible shelf's limit")

        let container = try ModelContainer(for: Schema(MiuluSchema.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let recentPlaylist = Playlist(source: .mock, providerID: "recent", name: "Recent", kind: .recentlyPlayed)
        context.insert(recentPlaylist)
        let artistRecord = LocalArtistRecord(matchKey: "a")
        artistRecord.name = "Artist A"
        artistRecord.providerReferencesData = try JSONEncoder().encode([a.id])
        let albumRecord = LocalAlbumRecord(matchKey: "heard")
        albumRecord.title = "Heard"
        albumRecord.providerReferencesData = try JSONEncoder().encode([heard.id])
        let record = LocalTrackRecord(matchKey: "track")
        record.title = "Track"
        record.artists = [artistRecord]
        record.album = albumRecord
        let entry = PlaylistEntry(position: 0, playlist: recentPlaylist)
        entry.record = record
        entry.lastPlayedAt = now
        entry.recentPlayCount = 2
        context.insert(artistRecord); context.insert(albumRecord); context.insert(record); context.insert(entry)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let read = LibraryReadStore.shared(in: context).snapshot
        let persisted = HomeArtistProfile.snapshot(recent: read.recentEntries, favoriteArtists: [],
            tracks: [], albums: [], library: read, now: now)
        precondition(persisted.interests.first?.playCount == 2 && persisted.heardAlbumIDs == [heard.id])
        precondition(HomeArtistProfile.snapshot(recent: [], favoriteArtists: [], tracks: read.tracks,
            albums: [], library: read, now: now).interests.isEmpty,
            "Cached or imported tracks alone are not preference evidence")

        let asyncPersisted = try await HomeArtistProfile.snapshotAsync(
            recent: read.recentEntries, favoriteArtists: [], favoriteEntries: [], albums: [], library: read, now: now)
        precondition(asyncPersisted == persisted, "Background ranking preserves recent artist signals")
        let favoritePlaylist = Playlist(source: .mock, providerID: "favorites", name: "Favorites", kind: .favorites)
        let favoriteEntry = PlaylistEntry(position: 0, playlist: favoritePlaylist)
        favoriteEntry.record = record
        artistRecord.isFavorite = true
        context.insert(favoritePlaylist); context.insert(favoriteEntry)
        let unpublished = LibraryReadStore.shared(in: context).snapshot
        precondition(unpublished.revision == read.revision && unpublished.favoriteEntries.isEmpty,
                     "Unsaved favorite edits do not mutate published preference evidence")
        precondition(HomeArtistProfile.snapshot(recent: unpublished.recentEntries,
            favoriteArtists: unpublished.favoriteArtists, tracks: unpublished.tracks,
            albums: unpublished.albums, library: unpublished, now: now) == persisted)
        try context.save()
        try await LibraryReadStore.reload(in: context)
        let favoriteRead = LibraryReadStore.shared(in: context).snapshot
        precondition(favoriteRead.revision != read.revision && favoriteRead.favoriteEntries.count == 1)
        let syncFavorites = HomeArtistProfile.snapshot(recent: favoriteRead.recentEntries,
            favoriteArtists: favoriteRead.favoriteArtists, tracks: favoriteRead.tracks,
            albums: favoriteRead.albums, library: favoriteRead, now: now)
        let duplicateFavorites = favoriteRead.favoriteEntries + favoriteRead.favoriteEntries
        let asyncFavorites = try await HomeArtistProfile.snapshotAsync(
            recent: favoriteRead.recentEntries, favoriteArtists: favoriteRead.favoriteArtists,
            favoriteEntries: duplicateFavorites, albums: favoriteRead.albums, library: favoriteRead, now: now)
        precondition(asyncFavorites == syncFavorites, "Duplicate favorite entries do not double-count a recording")
        let cancelledSnapshot = Task { @MainActor in
            try Task.checkCancellation()
            return try await HomeArtistProfile.snapshotAsync(recent: favoriteRead.recentEntries,
                favoriteArtists: [], favoriteEntries: [], albums: [], library: favoriteRead, now: now)
        }
        cancelledSnapshot.cancel()
        do { _ = try await cancelledSnapshot.value; preconditionFailure("Cancelled snapshots must not publish") }
        catch is CancellationError {} // Leaving Home cancels pending work.

        let service = ArtistFixture()
        service.responses[a.id] = [new, old, heard, album("wrong-artist", days: 1, artist: b)]
        service.responses[b.id] = [album("b-new", days: 3, artist: b)]
        let state = HomeArtistContent()
        let profile = HomeArtistProfile(interests: [recent, favorite], heardAlbumIDs: [heard.id])
        await state.load(profile: profile, using: service, now: now)
        precondition(state.releases.map(\.providerID) == ["new", "b-new"], "Native artist identity must match returned albums")
        precondition(state.works.flatMap(\.albums).map(\.providerID) == ["old"])
        let calls = service.calls
        await state.load(profile: profile, using: service, now: now)
        precondition(service.calls == calls, "Re-entry reuses the snapshot for 15 minutes")
        service.failures = [a.id]
        service.responses[b.id] = [album("b-newer", days: 0, artist: b)]
        await state.load(profile: profile, using: service, forceRefresh: true, now: now)
        precondition(state.hasFailures && state.releases.map(\.providerID) == ["b-newer", "new"], "One failed artist preserves its cache without blocking others")

        service.delay = .milliseconds(80)
        let stale = Task { await state.load(profile: profile, using: service, forceRefresh: true, now: now) }
        try await Task.sleep(for: .milliseconds(5))
        await state.load(profile: HomeArtistProfile(), using: service, forceRefresh: true, now: now)
        await stale.value
        precondition(state.profile.interests.isEmpty && state.releases.isEmpty && state.works.isEmpty && !state.isLoading,
                     "Late responses cannot restore a removed listening profile")
        let cancelled = Task { await state.load(profile: profile, using: service, forceRefresh: true, now: now) }
        try await Task.sleep(for: .milliseconds(5))
        cancelled.cancel()
        await cancelled.value
        precondition(!state.isLoading, "Cancellation cannot leave the spinner running")
        print("Home artist checks passed: identity, ranking, persisted signals, release boundaries, deduplication, cache, partial failure, stale responses and cancellation")
    }
}
