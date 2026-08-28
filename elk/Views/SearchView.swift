import SwiftUI
import SwiftData

struct SearchView: View {
    @Environment(SearchState.self) private var search
    @Query(sort: \Genre.sortIndex) private var genres: [Genre]
    @Query(sort: \Track.title) private var tracks: [Track]
    @Query(sort: \Album.title) private var albums: [Album]
    @Query(sort: \Artist.name) private var artists: [Artist]
    @Query(sort: \Playlist.title) private var playlists: [Playlist]

    var body: some View {
        ScrollView {
            if query.isEmpty {
                categoryGrid
            } else {
                resultList
            }
        }
        .navigationTitle(query.isEmpty ? "类别浏览" : "搜索")
    }

    private var query: String {
        search.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var categoryGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 220), spacing: 16)],
            spacing: 16
        ) {
            ForEach(genres) { genre in
                NavigationLink(value: Route.genre(genre.sourceKey)) {
                    CategoryCard(genre: genre)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
    }

    private var resultList: some View {
        LazyVStack(alignment: .leading, spacing: 24) {
            resultSection("艺人", items: artists.filter { $0.name.localizedStandardContains(query) }) { artist in
                NavigationLink(value: Route.artist(artist.sourceKey)) {
                    HStack(spacing: 12) {
                        ArtworkView(seed: artist.artworkSeed, url: artist.artworkURL, cornerRadius: 22, showsNote: false)
                            .frame(width: 44, height: 44)
                        Text(artist.name)
                        Spacer()
                    }
                }
            }
            resultSection("专辑", items: albums.filter { $0.title.localizedStandardContains(query) || $0.artistName.localizedStandardContains(query) }) { album in
                NavigationLink(value: Route.album(album.sourceKey)) {
                    HStack(spacing: 12) {
                        ArtworkView(seed: album.artworkSeed, url: album.artworkURL, cornerRadius: 6)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading) {
                            Text(album.title)
                            Text(album.artistName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }
            resultSection("歌曲", items: tracks.filter { $0.title.localizedStandardContains(query) || $0.artistName.localizedStandardContains(query) }) { track in
                TrackRow(track: track)
            }
            resultSection("播放列表", items: playlists.filter { $0.kind != .radio && $0.title.localizedStandardContains(query) }) { playlist in
                NavigationLink(value: Route.playlist(playlist.sourceKey)) {
                    HStack(spacing: 12) {
                        ArtworkView(seed: playlist.artworkSeed, url: playlist.artworkURL, cornerRadius: 6)
                            .frame(width: 44, height: 44)
                        Text(playlist.title)
                        Spacer()
                    }
                }
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private func resultSection<Item: Identifiable, Content: View>(
        _ title: String,
        items: [Item],
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.weight(.bold))
                ForEach(items) { item in
                    content(item)
                }
            }
        }
    }
}
