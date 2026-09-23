import Foundation
import Observation

/// A snapshot of listening and explicit favorites, never a provider recommendation.
nonisolated struct HomeArtistInterest: Identifiable, Equatable, Sendable {
    var artist: MusicArtistSnapshot
    var playCount = 0
    var lastPlayedAt: Date?
    var favoriteWeight = 0
    var id: CatalogEntityID { artist.id }

    var reason: String {
        if playCount >= 3 { return "最近常听" }
        if playCount > 0 { return "最近播放" }
        return "来自你的收藏"
    }

    func score(at date: Date) -> Double {
        let age = lastPlayedAt.map { max(0, date.timeIntervalSince($0) / 86_400) } ?? .infinity
        let recency = age <= 7 ? 1.0 : age <= 30 ? 0.6 : age <= 180 ? 0.2 : 0
        return Double(min(12, max(0, playCount))) * recency + Double(min(12, favoriteWeight))
    }
}

nonisolated struct HomeArtistProfile: Equatable, Sendable {
    var interests: [HomeArtistInterest] = []
    var heardAlbumIDs: Set<CatalogEntityID> = []

    var title: String {
        if interests.contains(where: { $0.playCount >= 3 }) { return "你常听的艺人" }
        if interests.contains(where: { $0.playCount > 0 }) { return "最近在听的艺人" }
        return "从喜欢的艺人听起"
    }

    /// Only proven provider aliases merge. A matching name is not identity evidence.
    static func ranked(_ candidates: [HomeArtistInterest], at date: Date) -> [HomeArtistInterest] {
        var merged: [HomeArtistInterest] = []
        for candidate in candidates where candidate.artist.hasProviderIdentity && candidate.score(at: date) > 0 {
            let aliases = Set(candidate.artist.providerIDs)
            let matches = merged.indices.filter { !aliases.isDisjoint(with: merged[$0].artist.providerIDs) }
            var combined = matches.first.map { merged[$0] } ?? candidate
            if !matches.isEmpty {
                let signals = [candidate] + matches.dropFirst().map { merged[$0] }
                for signal in signals {
                    combined.playCount += signal.playCount
                    combined.favoriteWeight += signal.favoriteWeight
                    combined.lastPlayedAt = [combined.lastPlayedAt, signal.lastPlayedAt].compactMap { $0 }.max()
                    combined.artist.alternateIDs = Array(Set(combined.artist.providerIDs + signal.artist.providerIDs).subtracting([combined.id]))
                }
                for index in matches.reversed() { merged.remove(at: index) }
            }
            merged.append(combined)
        }
        return Array(merged.filter { $0.score(at: date) > 0 }.sorted {
            if $0.score(at: date) != $1.score(at: date) { return $0.score(at: date) > $1.score(at: date) }
            if $0.lastPlayedAt != $1.lastPlayedAt { return ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
            return "\($0.id.source.rawValue):\($0.id.providerID)" < "\($1.id.source.rawValue):\($1.id.providerID)"
        }.prefix(4))
    }
}

nonisolated struct HomeArtistWorks: Identifiable, Sendable {
    let interest: HomeArtistInterest
    var albums: [MusicAlbumSnapshot]
    var id: CatalogEntityID { interest.id }
}

nonisolated enum HomeArtistAlbumSelection {
    static func compose(works: [HomeArtistWorks], heard: Set<CatalogEntityID>, now: Date)
        -> (releases: [MusicAlbumSnapshot], works: [HomeArtistWorks]) {
        var seen = heard
        let cutoff = now.addingTimeInterval(-180 * 86_400)
        let candidates = works.flatMap(\.albums).sorted {
            if $0.releaseDate != $1.releaseDate { return ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
            return "\($0.source.rawValue):\($0.providerID)" < "\($1.source.rawValue):\($1.providerID)"
        }
        var releases: [MusicAlbumSnapshot] = []
        for album in candidates {
            guard let date = album.releaseDate, date >= cutoff, date <= now,
                  seen.isDisjoint(with: album.providerIDs), releases.count < 8 else { continue }
            releases.append(album)
            seen.formUnion(album.providerIDs)
        }
        var remaining: [HomeArtistWorks] = []
        for work in works where remaining.count < 2 {
            var albums: [MusicAlbumSnapshot] = []
            for album in work.albums where albums.count < 6 {
                guard album.releaseDate.map({ $0 <= now }) ?? true,
                      seen.isDisjoint(with: album.providerIDs) else { continue }
                seen.formUnion(album.providerIDs)
                albums.append(album)
            }
            if !albums.isEmpty { remaining.append(HomeArtistWorks(interest: work.interest, albums: albums)) }
        }
        return (releases, remaining)
    }
}

@MainActor protocol HomeArtistContentLoading {
    func homeArtistSources(for artist: MusicArtistSnapshot) -> [CatalogEntityID]
    func homeArtistAlbums(for artist: MusicArtistSnapshot) async throws -> [MusicAlbumSnapshot]
}

@Observable @MainActor final class HomeArtistContent {
    private(set) var profile = HomeArtistProfile()
    private(set) var releases: [MusicAlbumSnapshot] = []
    private(set) var works: [HomeArtistWorks] = []
    private(set) var isLoading = false
    private(set) var hasFailures = false
    private var cachedWorks: [HomeArtistWorks] = []
    private var loadedAt: Date?
    private var generation = UUID()

    func load(profile next: HomeArtistProfile, using service: any HomeArtistContentLoading,
              forceRefresh: Bool = false, now: Date = Date()) async {
        guard !Task.isCancelled else { return }
        var next = next
        next.interests.removeAll { service.homeArtistSources(for: $0.artist).isEmpty }
        if !forceRefresh, next == profile, let loadedAt, now.timeIntervalSince(loadedAt) < 900 { return }
        let token = UUID()
        generation = token
        isLoading = true
        defer { if generation == token { isLoading = false } }
        // Show the initial artist links immediately; refresh commits as one snapshot.
        if profile.interests.isEmpty { profile = next }
        var fetched: [HomeArtistWorks] = []
        var failed = false
        for interest in next.interests {
            var albums: [MusicAlbumSnapshot]?
            for endpoint in service.homeArtistSources(for: interest.artist) {
                guard !Task.isCancelled, generation == token else { return }
                let artist = MusicArtistSnapshot(source: endpoint.source, providerID: endpoint.providerID,
                                                name: interest.artist.name, artworkURL: interest.artist.artworkURL)
                do {
                    let response = try await service.homeArtistAlbums(for: artist)
                    // The artist endpoint establishes authorship when a provider omits artists.
                    let valid = response.filter {
                        $0.source == endpoint.source && !$0.providerID.isEmpty && !$0.providerID.hasPrefix("display:")
                            && ($0.artists.isEmpty || $0.artists.contains { $0.matches(artist) })
                    }.map { album in
                        guard album.artists.isEmpty else { return album }
                        var value = MusicAlbumSnapshot(source: album.source, providerID: album.providerID,
                            title: album.title, artists: [artist], artworkURL: album.artworkURL, releaseDate: album.releaseDate)
                        value.alternateIDs = album.alternateIDs
                        return value
                    }
                    if !valid.isEmpty { albums = valid; break }
                    if response.isEmpty { albums = [] }
                } catch is CancellationError { return }
                catch { continue }
            }
            guard !Task.isCancelled, generation == token else { return }
            if albums == nil {
                failed = true
                albums = cachedWorks.first { $0.id == interest.id }?.albums ?? []
            }
            fetched.append(HomeArtistWorks(interest: interest, albums: albums ?? []))
        }
        guard !Task.isCancelled, generation == token else { return }
        let selection = HomeArtistAlbumSelection.compose(works: fetched, heard: next.heardAlbumIDs, now: now)
        profile = next
        cachedWorks = fetched
        releases = selection.releases
        works = selection.works
        hasFailures = failed
        loadedAt = failed ? nil : now
    }
}
