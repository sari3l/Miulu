import SwiftUI
import SwiftData

struct LibraryHomeView: View {
    @Query(sort: \Album.addedAt, order: .reverse) private var albums: [Album]

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.libraryPlaylists) {
                    LibraryLinkRow(title: "播放列表", systemImage: "music.note.list")
                }
                NavigationLink(value: Route.libraryArtists) {
                    LibraryLinkRow(title: "艺人", systemImage: "music.mic")
                }
                NavigationLink(value: Route.libraryAlbums) {
                    LibraryLinkRow(title: "专辑", systemImage: "square.stack")
                }
                NavigationLink(value: Route.librarySongs) {
                    LibraryLinkRow(title: "歌曲", systemImage: "music.note")
                }
            }

            Section("最近添加") {
                ForEach(Array(albums.prefix(8))) { album in
                    NavigationLink(value: Route.album(album.sourceKey)) {
                        HStack(spacing: 12) {
                            ArtworkView(seed: album.artworkSeed, url: album.artworkURL, cornerRadius: 6)
                                .frame(width: 50, height: 50)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title)
                                Text(album.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("资料库")
    }
}

struct RecentlyAddedView: View {
    @Query(sort: \Album.addedAt, order: .reverse) private var albums: [Album]

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 160), spacing: 16)],
                spacing: 20
            ) {
                ForEach(albums) { album in
                    NavigationLink(value: Route.album(album.sourceKey)) {
                        MediaCard(
                            title: album.title,
                            subtitle: album.artistName,
                            seed: album.artworkSeed,
                            url: album.artworkURL,
                            size: 160
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .navigationTitle("最近添加")
    }
}

struct ArtistsView: View {
    @Query(filter: #Predicate<Artist> { $0.isInLibrary == true }, sort: \Artist.name)
    private var artists: [Artist]

    var body: some View {
        List(artists) { artist in
            NavigationLink(value: Route.artist(artist.sourceKey)) {
                HStack(spacing: 12) {
                    ArtworkView(seed: artist.artworkSeed, url: artist.artworkURL, cornerRadius: 22, showsNote: false)
                        .frame(width: 44, height: 44)
                    Text(artist.name)
                }
            }
        }
        .navigationTitle("艺人")
    }
}

struct AlbumsView: View {
    @Query(filter: #Predicate<Album> { $0.isInLibrary == true }, sort: \Album.title)
    private var albums: [Album]

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 160), spacing: 16)],
                spacing: 20
            ) {
                ForEach(albums) { album in
                    NavigationLink(value: Route.album(album.sourceKey)) {
                        MediaCard(
                            title: album.title,
                            subtitle: album.artistName,
                            seed: album.artworkSeed,
                            url: album.artworkURL
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .navigationTitle("专辑")
    }
}

struct SongsView: View {
    @Query(filter: #Predicate<Track> { $0.isInLibrary == true }, sort: \Track.title)
    private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        List {
            PlayShuffleButtons {
                if let first = tracks.first {
                    player.play(first, in: tracks, context: modelContext)
                }
            } shuffle: {
                let shuffled = tracks.shuffled()
                if let first = shuffled.first {
                    player.play(first, in: shuffled, context: modelContext)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)

            ForEach(tracks) { track in
                TrackRow(track: track)
            }
        }
        .listStyle(.plain)
        .navigationTitle("歌曲")
    }
}

struct PlaylistsView: View {
    @Query(sort: \Playlist.title) private var playlists: [Playlist]

    private var items: [Playlist] {
        playlists.filter { $0.kind != .radio }
    }

    var body: some View {
        List(items) { playlist in
            NavigationLink(value: Route.playlist(playlist.sourceKey)) {
                HStack(spacing: 12) {
                    ArtworkView(seed: playlist.artworkSeed, url: playlist.artworkURL, cornerRadius: 6)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.title)
                        Text("\(playlist.entries.count) 首")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("播放列表")
    }
}
