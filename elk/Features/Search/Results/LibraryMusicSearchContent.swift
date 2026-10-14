#if os(iOS)
import SwiftUI
import SwiftData

/// Shared library browsing for the Search tab and the playlist add sheet.
struct LibraryMusicSearchContent: View {
    let query: String
    var session: PlaylistAddSession? = nil
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @State private var songs = LibraryBrowsePresentation()
    @State private var albums = LibraryBrowsePresentation()
    @State private var artists = LibraryBrowsePresentation()
    private enum Result: Identifiable {
        case song(Track), album(LibraryBrowseAlbum), playlist(LibraryPlaylistValue), artist(LibraryArtistGroup)
        var id: String {
            switch self {
            case .song(let track): "song:\(track.localID)"
            case .album(let album): "album:\(album.id)"
            case .playlist(let playlist): "playlist:\(playlist.localID)"
            case .artist(let artist): "artist:\(artist.id)"
            }
        }
    }
    private var songsRequest: LibraryBrowseRequest { .init(kind: .songs, query: query) }
    private var albumsRequest: LibraryBrowseRequest { .init(kind: .albums, query: query) }
    private var artistsRequest: LibraryBrowseRequest { .init(kind: .artists, query: query) }
    private var playlists: [LibraryPlaylistValue] {
        snapshot.playlistsByName.filter {
            $0.localID != session?.playlist.localID && (query.isEmpty || $0.name.localizedStandardContains(query))
        }
    }

    private var isLoading: Bool { songs.isLoading || albums.isLoading || (session == nil && artists.isLoading) }

    // Mix matching content in one list, keeping every kind reachable without
    // making the user choose a result type first.
    private var results: [Result] {
        let matchingPlaylists = playlists
        let matchingArtists = session == nil ? artists.artists : []
        let count = max(songs.tracks.count, albums.albums.count, matchingPlaylists.count, matchingArtists.count)
        var results: [Result] = []
        for index in 0..<count {
            if index < songs.tracks.count { results.append(.song(songs.tracks[index])) }
            if index < albums.albums.count { results.append(.album(albums.albums[index])) }
            if index < matchingPlaylists.count { results.append(.playlist(matchingPlaylists[index])) }
            if index < matchingArtists.count { results.append(.artist(matchingArtists[index])) }
        }
        return results
    }

    var body: some View {
        let results = results
        LazyVStack(alignment: .leading, spacing: 12) {
            if isLoading { ProgressView() }
            ForEach(results) { result in
                resultRow(result)
                Divider()
            }
            if !isLoading && results.isEmpty { emptyState }
        }
        .buttonStyle(.plain)
        .task(id: songs.key(cache: library.browseCache, context: context, request: songsRequest)) {
            await songs.load(cache: library.browseCache, context: context, request: songsRequest)
        }
        .task(id: albums.key(cache: library.browseCache, context: context, request: albumsRequest)) {
            await albums.load(cache: library.browseCache, context: context, request: albumsRequest)
        }
        .task(id: artists.key(cache: library.browseCache, context: context, request: artistsRequest)) {
            guard session == nil else { return }
            await artists.load(cache: library.browseCache, context: context, request: artistsRequest)
        }
    }

    @ViewBuilder private func resultRow(_ result: Result) -> some View {
        switch result {
        case .song(let track):
            if let session { PlaylistAddTrackRow(track: track, session: session) }
            else { TrackRow(track: track, playbackQueue: songs.tracks, presentation: .compact) }
        case .album(let album):
            if let session {
                NavigationLink {
                    PlaylistCollectionPicker(collection: .libraryAlbum(album.id, album.value.title, album.value.artwork), session: session)
                } label: { albumLabel(album) }
            } else {
                NavigationLink(value: Route.libraryAlbum(album.id)) { albumLabel(album) }
            }
        case .playlist(let playlist):
            if let session {
                NavigationLink {
                    PlaylistCollectionPicker(collection: .libraryPlaylist(playlist), session: session)
                } label: { playlistLabel(playlist) }
            } else {
                NavigationLink(value: Route.playlist(playlist.localID)) { playlistLabel(playlist) }
            }
        case .artist(let artist):
            NavigationLink {
                List(artist.tracks) { track in
                    TrackRow(track: track, playbackQueue: artist.tracks, presentation: .compact)
                }
                .listStyle(.plain)
                .navigationTitle(artist.name)
            } label: {
                MusicPickerLabel(title: artist.name, subtitle: "艺人", artwork: artist.sourceArtworkURL,
                                 seed: artist.id, showsDisclosure: true)
            }
        }
    }

    private func albumLabel(_ album: LibraryBrowseAlbum) -> some View {
        MusicPickerLabel(title: album.value.title, subtitle: "专辑 · \(album.value.artist)",
                         artwork: album.value.artwork, seed: album.id, showsDisclosure: true).padding(.vertical, 6)
    }
    private func playlistLabel(_ playlist: LibraryPlaylistValue) -> some View {
        MusicPickerLabel(title: playlist.name, subtitle: "播放列表 · \(max(playlist.count, playlist.remoteTrackCount)) 首",
                         artwork: playlist.resolvedArtworkURL, seed: playlist.coverSeed, showsDisclosure: true).padding(.vertical, 6)
    }
    private var emptyState: some View {
        ContentUnavailableView(query.isEmpty ? "资料库中暂无音乐" : "没有找到相关音乐",
                               systemImage: "magnifyingglass",
                               description: Text(query.isEmpty ? "添加音乐后会显示在这里。" : "试试其他关键词，或切换到渠道搜索。"))
    }
}
#endif
