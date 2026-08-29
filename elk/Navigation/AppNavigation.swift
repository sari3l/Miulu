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
    case playlist(String)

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
        case .playlist(let key): "playlist-\(key)"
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
    case album(String)
    case playlist(String)
    case artist(String)
    case genre(String)
    case libraryPlaylists
    case libraryArtists
    case libraryAlbums
    case librarySongs
    case recentlyAdded
}

struct SearchRequest: Hashable, Sendable {
    let query: String
    let source: CatalogSource?
}

@Observable
@MainActor
final class SearchState {
    var text = ""
    var selectedSource: CatalogSource?
    private(set) var loggedInSources: [CatalogSource]
    private(set) var remoteResults: [SourceSearchResult] = []
    private(set) var isLoading = false

    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let searchableSources: Set<CatalogSource>
    @ObservationIgnored private var lastLoadedRequest: SearchRequest?

    init(
        catalog: MusicCatalogService = MusicCatalogService(),
        loggedInSources: Set<CatalogSource> = [.netease]
    ) {
        self.catalog = catalog
        self.searchableSources = catalog.availableSources
        let sources = Self.orderedRemoteSources(
            loggedInSources.intersection(catalog.availableSources)
        )
        self.loggedInSources = sources
        self.selectedSource = sources.first
    }

    var activeSource: CatalogSource? {
        guard let selectedSource, loggedInSources.contains(selectedSource) else {
            return loggedInSources.first
        }
        return selectedSource
    }

    var showsSourceSwitcher: Bool {
        loggedInSources.count > 1
    }

    var request: SearchRequest {
        SearchRequest(
            query: text.trimmingCharacters(in: .whitespacesAndNewlines),
            source: activeSource
        )
    }

    /// Synchronize this after the account manager completes a login or logout.
    func updateLoggedInSources(_ sources: Set<CatalogSource>) {
        let orderedSources = Self.orderedRemoteSources(
            sources.intersection(searchableSources)
        )
        guard orderedSources != loggedInSources else { return }

        loggedInSources = orderedSources
        if let selectedSource, orderedSources.contains(selectedSource) {
            return
        }
        selectedSource = orderedSources.first
        clearRemoteResults()
    }

    func refreshRemoteResults() async {
        let requested = request
        guard !requested.query.isEmpty, let source = requested.source else {
            clearRemoteResults()
            return
        }
        guard requested != lastLoadedRequest else { return }

        lastLoadedRequest = nil
        isLoading = true
        remoteResults = []
        do {
            try await Task.sleep(for: .milliseconds(350))
        } catch {
            if request == requested { isLoading = false }
            return
        }
        guard !Task.isCancelled, request == requested else {
            if request == requested { isLoading = false }
            return
        }
        let results = await catalog.search(
            requested.query,
            sources: [source]
        )
        guard !Task.isCancelled, request == requested else {
            if request == requested { isLoading = false }
            return
        }
        remoteResults = results
        lastLoadedRequest = results.allSatisfy { $0.errorMessage == nil }
            ? requested
            : nil
        isLoading = false
    }

    func clearRemoteResults() {
        remoteResults = []
        isLoading = false
        lastLoadedRequest = nil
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
            case .album(let key):
                AlbumDetailView(sourceKey: key)
            case .playlist(let key):
                PlaylistDetailView(sourceKey: key)
            case .artist(let key):
                ArtistDetailView(sourceKey: key)
            case .genre(let key):
                GenreDetailView(sourceKey: key)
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
            }
        }
    }
}
