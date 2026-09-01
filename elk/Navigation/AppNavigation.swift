import Foundation
import Observation
import SwiftUI

enum SidebarItem: Hashable, Identifiable {
    case search
    case home
    case radio
    case recentlyAdded
    case artists
    case albums
    case songs
    case playlists
    case playlist(UUID)

    var id: String {
        switch self {
        case .search: "search"
        case .home: "home"
        case .radio: "radio"
        case .recentlyAdded: "recentlyAdded"
        case .artists: "artists"
        case .albums: "albums"
        case .songs: "songs"
        case .playlists: "playlists"
        case .playlist(let localID): "playlist-\(localID.uuidString)"
        }
    }
}

enum AppTab: Hashable {
    case home
    case browse
    case radio
    case library
    case search
}

enum Route: Hashable {
    case album(UUID)
    case playlist(UUID)
    case artist(UUID)
    case genre(UUID)
    case libraryPlaylists
    case libraryArtists
    case libraryAlbums
    case librarySongs
    case recentlyAdded
    case catalogArtist(MusicArtistSnapshot)
    case catalogAlbum(MusicAlbumSnapshot)
    case catalogSongs(CatalogQueryRoute)
    case catalogAlbums(CatalogQueryRoute)
}

nonisolated struct CatalogQueryRoute: Hashable, Sendable {
    let query: String
    let source: CatalogSource
}

struct SearchRequest: Hashable, Sendable {
    let query: String
    let source: CatalogSource?
}

struct SearchLoadRequest: Hashable, Sendable {
    let request: SearchRequest
    let revision: Int
}

private struct CatalogPageRequest: Hashable, Sendable {
    let route: CatalogQueryRoute
    let number: Int
    let limit: Int
}

@Observable
@MainActor
final class SearchState {
    var text = ""
    var selectedSource: CatalogSource?
    private(set) var remoteResults: [SourceSearchResult] = []
    private(set) var isLoading = false
    private(set) var refreshRevision = 0

    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let searchableSources: Set<CatalogSource>
    @ObservationIgnored private var lastLoadedRequest: SearchRequest?
    @ObservationIgnored private var loadingRequest: SearchRequest?
    @ObservationIgnored private var loadingID: UUID?
    @ObservationIgnored private var forcedReloadRequests: Set<SearchRequest> = []
    @ObservationIgnored private var remoteResultCache: [
        SearchRequest: [SourceSearchResult]
    ] = [:]
    @ObservationIgnored private var catalogPageCache: [
        CatalogPageRequest: SourceSearchResult
    ] = [:]

    init(catalog: MusicCatalogService) {
        self.catalog = catalog
        self.searchableSources = catalog.availableSources
        self.selectedSource = Self.orderedRemoteSources(catalog.availableSources).first
    }

    var activeSource: CatalogSource? {
        guard let selectedSource, searchableSources.contains(selectedSource) else { return nil }
        return selectedSource
    }

    var showsSourceSwitcher: Bool {
        availableSources.count > 1
    }

    var availableSources: [CatalogSource] {
        Self.orderedRemoteSources(searchableSources)
    }

    var request: SearchRequest {
        SearchRequest(
            query: text.trimmingCharacters(in: .whitespacesAndNewlines),
            source: activeSource
        )
    }

    var loadRequest: SearchLoadRequest {
        SearchLoadRequest(request: request, revision: refreshRevision)
    }

    func retryRemoteResults() {
        guard !isLoading else { return }
        let requested = request
        if !requested.query.isEmpty, requested.source != nil {
            forcedReloadRequests.insert(requested)
        }
        refreshRevision &+= 1
    }

    func refreshRemoteResults() async {
        let requested = request
        guard !requested.query.isEmpty, let source = requested.source else {
            clearRemoteResults()
            return
        }
        let forceReload = forcedReloadRequests.remove(requested) != nil
        if !forceReload, let cached = remoteResultCache[requested] {
            remoteResults = cached
            isLoading = false
            lastLoadedRequest = requested
            return
        }
        guard forceReload || requested != lastLoadedRequest else { return }

        let loadID = UUID()
        lastLoadedRequest = nil
        loadingRequest = requested
        loadingID = loadID
        isLoading = true
        remoteResults = []
        do {
            try await Task.sleep(for: .milliseconds(350))
        } catch {
            finishLoading(requested, id: loadID)
            return
        }
        guard !Task.isCancelled,
              request == requested,
              loadingRequest == requested,
              loadingID == loadID else {
            finishLoading(requested, id: loadID)
            return
        }
        let results = await catalog.search(
            requested.query,
            sources: [source],
            page: 1,
            limit: source == .joox ? 20 : 24
        )
        guard !Task.isCancelled,
              request == requested,
              loadingRequest == requested,
              loadingID == loadID else {
            finishLoading(requested, id: loadID)
            return
        }
        remoteResults = results
        remoteResultCache[requested] = results
        lastLoadedRequest = requested
        loadingRequest = nil
        loadingID = nil
        isLoading = false
    }

    /// Fetches an isolated page for a pushed search collection without
    /// mutating the debounced results shown by `SearchView`.
    func page(
        for route: CatalogQueryRoute,
        number: Int,
        limit: Int
    ) async -> SourceSearchResult? {
        guard !route.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              number > 0,
              limit > 0,
              searchableSources.contains(route.source)
        else {
            return nil
        }

        let pageRequest = CatalogPageRequest(
            route: route,
            number: number,
            limit: limit
        )
        if let cached = catalogPageCache[pageRequest] {
            return cached
        }

        let results = await catalog.search(
            route.query,
            sources: [route.source],
            page: number,
            limit: limit
        )
        guard !Task.isCancelled else { return nil }
        let result = results.first { $0.source == route.source }
        if let result, result.errorMessage == nil {
            catalogPageCache[pageRequest] = result
        }
        return result
    }

    /// Loads a provider-native album page without changing the active search.
    func albumTracks(
        for album: MusicAlbumSnapshot,
        page: Int,
        limit: Int
    ) async throws -> MusicCatalogPage<MusicTrackSnapshot> {
        guard searchableSources.contains(album.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await catalog.albumTracks(
            for: album,
            page: page,
            limit: limit
        )
    }

    /// Loads provider-native artist tracks and albums without changing search.
    func artistContent(
        for artist: MusicArtistSnapshot,
        page: Int,
        limit: Int
    ) async throws -> MusicArtistContent {
        guard searchableSources.contains(artist.source) else {
            throw MusicServiceError.sourceUnavailable
        }
        return try await catalog.artistContent(
            for: artist,
            page: page,
            limit: limit
        )
    }

    func clearRemoteResults() {
        remoteResults = []
        isLoading = false
        lastLoadedRequest = nil
        loadingRequest = nil
        loadingID = nil
    }

    private func finishLoading(_ requested: SearchRequest, id: UUID) {
        guard loadingRequest == requested, loadingID == id else { return }
        loadingRequest = nil
        loadingID = nil
        if request == requested { isLoading = false }
    }

    private static func orderedRemoteSources(
        _ sources: Set<CatalogSource>
    ) -> [CatalogSource] {
        CatalogSource.remoteSources.filter(sources.contains)
    }
}

extension View {
    func withMusicDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .album(let localID):
                AlbumDetailView(localID: localID)
            case .playlist(let localID):
                PlaylistDetailView(localID: localID)
            case .artist(let localID):
                ArtistDetailView(localID: localID)
            case .genre(let localID):
                GenreDetailView(localID: localID)
            case .libraryPlaylists:
                PlaylistsView()
            case .libraryArtists:
                ArtistsView()
            case .libraryAlbums:
                AlbumsView()
            case .librarySongs:
                SongsView()
            case .recentlyAdded:
                RecentlyAddedView()
            case .catalogArtist(let artist):
                CatalogArtistDetailView(artist: artist)
            case .catalogAlbum(let album):
                CatalogAlbumDetailView(album: album)
            case .catalogSongs(let route):
                CatalogSongResultsView(route: route)
            case .catalogAlbums(let route):
                CatalogAlbumResultsView(route: route)
            }
        }
    }
}
