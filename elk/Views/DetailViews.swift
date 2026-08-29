import SwiftUI
import SwiftData

struct AlbumDetailView: View {
    let sourceKey: String
    @Query private var albums: [Album]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(sourceKey: String) {
        self.sourceKey = sourceKey
        let key = sourceKey
        _albums = Query(filter: #Predicate<Album> { $0.sourceKey == key })
    }

    var body: some View {
        if let album = albums.first {
            List {
                header(album)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                PlayShuffleButtons {
                    if let first = album.orderedTracks.first {
                        player.play(first, in: album.orderedTracks, context: modelContext)
                    }
                } shuffle: {
                    let shuffled = album.orderedTracks.shuffled()
                    if let first = shuffled.first {
                        player.play(first, in: shuffled, context: modelContext)
                    }
                }
                .listRowSeparator(.hidden)

                ForEach(Array(album.orderedTracks.enumerated()), id: \.element.sourceKey) { index, track in
                    TrackRow(track: track, index: index + 1, showsArtist: false)
                }
            }
            .listStyle(.plain)
            .navigationTitle(album.title)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到专辑", systemImage: "square.stack")
        }
    }

    private func header(_ album: Album) -> some View {
        VStack(spacing: 16) {
            ArtworkView(seed: album.artworkSeed, url: album.artworkURL, cornerRadius: 10)
                .frame(width: 240, height: 240)
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                .padding(.top, 16)
            Text(album.title)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
            NavigationLink(value: Route.artist(album.artist?.sourceKey ?? "")) {
                Text(album.artistName)
                    .font(.title3)
                    .foregroundStyle(.pink)
            }
            .disabled(album.artist == nil)
            Text([album.genreName, album.yearText].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
    }
}

struct PlaylistDetailView: View {
    let sourceKey: String
    @Query private var playlists: [Playlist]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(sourceKey: String) {
        self.sourceKey = sourceKey
        let key = sourceKey
        _playlists = Query(filter: #Predicate<Playlist> { $0.sourceKey == key })
    }

    var body: some View {
        if let playlist = playlists.first {
            let tracks = playlist.orderedTracks
            List {
                VStack(spacing: 16) {
                    ArtworkView(seed: playlist.artworkSeed, url: playlist.artworkURL, cornerRadius: 10)
                        .frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                        .padding(.top, 16)
                    Text(playlist.title)
                        .font(.title.weight(.bold))
                    if !playlist.subtitle.isEmpty {
                        Text(playlist.subtitle)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(tracks.count) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)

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
                .listRowSeparator(.hidden)

                ForEach(tracks) { track in
                    TrackRow(track: track)
                }
            }
            .listStyle(.plain)
            .navigationTitle(playlist.title)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到播放列表", systemImage: "music.note.list")
        }
    }
}

struct ArtistDetailView: View {
    let sourceKey: String
    @Query private var artists: [Artist]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(sourceKey: String) {
        self.sourceKey = sourceKey
        let key = sourceKey
        _artists = Query(filter: #Predicate<Artist> { $0.sourceKey == key })
    }

    var body: some View {
        if let artist = artists.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 20) {
                        ArtworkView(seed: artist.artworkSeed, url: artist.artworkURL, cornerRadius: 64, showsNote: false)
                            .frame(width: 128, height: 128)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(artist.name)
                                .font(.largeTitle.weight(.bold))
                            if !artist.bio.isEmpty {
                                Text(artist.bio)
                                    .foregroundStyle(.secondary)
                            }
                            Button("播放") {
                                if let first = artist.tracks.first {
                                    player.play(first, in: artist.tracks, context: modelContext)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.pink)
                        }
                    }
                    .padding(.horizontal, 20)

                    Shelf(title: "专辑", items: artist.albums.sorted { $0.title < $1.title }) { album in
                        NavigationLink(value: Route.album(album.sourceKey)) {
                            MediaCard(
                                title: album.title,
                                subtitle: album.yearText,
                                seed: album.artworkSeed,
                                url: album.artworkURL
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("歌曲")
                            .font(.title2.weight(.bold))
                            .padding(.horizontal, 20)
                        ForEach(artist.tracks.sorted { $0.title < $1.title }) { track in
                            TrackRow(track: track)
                                .padding(.horizontal, 20)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle(artist.name)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
        } else {
            ContentUnavailableView("找不到艺人", systemImage: "music.mic")
        }
    }
}

struct GenreDetailView: View {
    let sourceKey: String
    @Query private var genres: [Genre]
    @Query private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    init(sourceKey: String) {
        self.sourceKey = sourceKey
        let key = sourceKey
        _genres = Query(filter: #Predicate<Genre> { $0.sourceKey == key })
        _tracks = Query(
            filter: #Predicate<Track> { $0.isInLibrary == true },
            sort: \Track.title
        )
    }

    var body: some View {
        if let genre = genres.first {
            let matchedTracks = tracks.filter { $0.genreName == genre.name || $0.title.contains(genre.name) || ($0.album?.title.contains(genre.name) ?? false) }
            let fallback = matchedTracks.isEmpty ? tracks : matchedTracks
            List {
                ArtworkView(seed: genre.artworkSeed, hexColors: genre.colors, cornerRadius: 14, showsNote: false)
                    .frame(height: 160)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)

                PlayShuffleButtons {
                    if let first = fallback.first {
                        player.play(first, in: fallback, context: modelContext)
                    }
                } shuffle: {
                    let shuffled = fallback.shuffled()
                    if let first = shuffled.first {
                        player.play(first, in: shuffled, context: modelContext)
                    }
                }
                .listRowSeparator(.hidden)

                ForEach(fallback.prefix(30)) { track in
                    TrackRow(track: track)
                }
            }
            .listStyle(.plain)
            .navigationTitle(genre.name)
        } else {
            ContentUnavailableView("找不到分类", systemImage: "square.grid.2x2")
        }
    }
}
