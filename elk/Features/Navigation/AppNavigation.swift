import Foundation
import SwiftUI

extension EnvironmentValues {
    @Entry var recordsCatalogSearchHistory = true
}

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
    indirect case artwork(Route, sourceID: UUID)
    case sharedTrack(MusicTrackSnapshot)
    case album(UUID)
    case playlist(UUID)
    case artist(UUID)
    case artistSongs(UUID)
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
    case catalogArtistSongs(CatalogArtistSongsRoute)
    case catalogAlbums(CatalogQueryRoute)
    case homeRecommendedTracks(HomeTrackQueueRoute)
    case homeRecommendedPlaylist(MusicPlaylistSnapshot)
    case homeEditorialPlaylists(title: String, playlists: [MusicPlaylistSnapshot])

    var destination: Route {
        if case .artwork(let route, _) = self { return route.destination }
        return self
    }

    var artworkSourceID: UUID? {
        if case .artwork(_, let sourceID) = self { return sourceID }
        return nil
    }
}

nonisolated struct CatalogQueryRoute: Hashable, Sendable {
    let query: String
    let source: CatalogSource
}

/// Carry the displayed ranking into its full list. Further pages use the same
/// provider artist ID and page size, never a new keyword search.
nonisolated struct CatalogArtistSongsRoute: Hashable, Sendable {
    let artist: MusicArtistSnapshot
    let tracks: [MusicTrackSnapshot]
    let nextPage: Int
    let pageSize: Int
    let hasMore: Bool

    var queryRoute: CatalogQueryRoute { CatalogQueryRoute(query: artist.name, source: artist.source) }
    var usesNativeDetail: Bool { artist.hasProviderIdentity }
}

struct SearchRequest: Hashable, Sendable {
    let query: String
    let sources: [CatalogSource]
}

struct SearchLoadRequest: Hashable, Sendable {
    let request: SearchRequest
    let revision: Int
}

extension View {
    func withMusicDestinations() -> some View {
        modifier(PlaybackBarContentInset())
            .navigationDestination(for: Route.self) { route in
            Group {
                switch route.destination {
                case .artwork:
                    EmptyView()
                case .sharedTrack(let track):
                    SharedTrackDetailView(track: track)
                case .album(let localID):
                    AlbumDetailView(localID: localID)
                case .playlist(let localID):
                    PlaylistDetailView(localID: localID)
                case .artist(let localID):
                    ArtistDetailView(localID: localID)
                case .artistSongs(let localID):
                    LocalArtistSongsView(localID: localID)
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
                case .catalogArtistSongs(let ranking):
                    CatalogSongResultsView(route: ranking.queryRoute, artistRanking: ranking)
                case .catalogAlbums(let route):
                    CatalogAlbumResultsView(route: route)
                case .homeRecommendedTracks(let route):
                    HomeTrackQueueDetailView(route: route)
                case .homeRecommendedPlaylist(let playlist):
                    HomeRemotePlaylistDetailView(playlist: playlist)
                case .homeEditorialPlaylists(let title, let playlists):
                    HomeEditorialCollectionView(title: title, playlists: playlists)
                }
            }
#if os(iOS)
            .toolbar(.visible, for: .navigationBar)
            .toolbar(removing: nil)
#endif
            .modifier(PlaybackBarContentInset())
            .musicArtworkZoom(sourceID: route.artworkSourceID)
        }
    }
}
