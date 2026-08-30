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
    private(set) var remoteResults: [SourceSearchResult] = []
    private(set) var isLoading = false

    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let searchableSources: Set<CatalogSource>
    @ObservationIgnored private var lastLoadedRequest: SearchRequest?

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
            }
        }
    }
}
