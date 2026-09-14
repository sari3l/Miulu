import Foundation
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
    case libraryAlbum(String)
    case librarySongs
    case recentlyAdded
    case searchPlaylist(MusicPlaylistSnapshot)
    case searchCategory(SearchBrowseCategory)
    case catalogArtist(MusicArtistSnapshot)
    case catalogAlbum(MusicAlbumSnapshot)
    case catalogSongs(CatalogQueryRoute)
    case catalogAlbums(CatalogQueryRoute)
    case homeRecommendedTracks(HomeTrackQueueRoute)
    case homeRecommendedPlaylist(MusicPlaylistSnapshot)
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
            case .libraryAlbum(let id):
                LibraryAlbumDetailView(albumID: id)
            case .libraryAlbums:
                AlbumsView()
            case .librarySongs:
                SongsView()
            case .recentlyAdded:
                RecentlyAddedView()
            case .searchPlaylist(let playlist):
                HomeRemotePlaylistDetailView(playlist: playlist, isPublicCatalog: true)
            case .searchCategory(let category):
                SearchCategoryView(category: category)
            case .catalogArtist(let artist):
                CatalogArtistDetailView(artist: artist)
            case .catalogAlbum(let album):
                CatalogAlbumDetailView(album: album)
            case .catalogSongs(let route):
                CatalogSongResultsView(route: route)
            case .catalogAlbums(let route):
                CatalogAlbumResultsView(route: route)
            case .homeRecommendedTracks(let route):
                HomeTrackQueueDetailView(route: route)
            case .homeRecommendedPlaylist(let playlist):
                HomeRemotePlaylistDetailView(playlist: playlist)
            }
        }
    }
}
