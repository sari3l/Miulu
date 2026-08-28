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

@Observable
final class SearchState {
    var text = ""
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
