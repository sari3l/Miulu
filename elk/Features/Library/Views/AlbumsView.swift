import SwiftUI
import SwiftData

struct AlbumsView: View {
    @State private var presentation = LibraryBrowsePresentation()
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var sort = LibraryAlbumSort.title
    @State private var sortDirection = LibrarySortDirection.ascending
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var context

    private var request: LibraryBrowseRequest {
        LibraryBrowseRequest(kind: .albums, query: searchText, favoritesOnly: favoritesOnly,
            field: sort.rawValue, descending: sortDirection == .descending)
    }

    var body: some View {
        let albums = presentation.albums
        ScrollView {
            ResponsiveMediaGrid(items: albums) { album in
                PlayableMediaCard(
                    title: album.value.title, subtitle: album.value.artist, seed: album.id,
                    url: album.value.artwork,
                    favorite: album.record.map { record in
                        (target: .album(record.localID), value: record.isFavorite)
                    }, navigationValue: Route.libraryAlbum(album.id),
                    playbackState: isCurrent(album) ? (player.isPlaying ? .playing : .paused) : .idle,
                    playbackAction: {
                        if isCurrent(album) {
                            player.toggle()
                            return
                        }
                        guard let first = album.group.tracks.first else { return }
                        player.play(first, in: album.group.tracks, context: context,
                                    originAlbum: album.group.album, originTitle: album.value.title)
                    }, navigationAccessibilityLabel: "查看已收藏专辑\(album.value.title)"
                )
                .task(id: AlbumFavoriteRequestKey(albumID: album.id, context: ObjectIdentifier(context), snapshotID: presentation.snapshotID)) {
                    guard album.record == nil else { return }
                    do {
                        _ = try await CatalogFavoriteStore.prepareAlbum(
                            groupID: album.id, title: album.value.title, artistName: album.value.artist,
                            artworkURL: album.value.artwork, trackIDs: album.group.tracks.compactMap(\.canonicalID),
                            in: context
                        )
                    } catch is CancellationError { return }
                    catch { errorMessage = error.localizedDescription }
                }

            }
            .padding(20)
        }
        .overlay {
            if presentation.isLoading && albums.isEmpty { ProgressView() }
            else if albums.isEmpty {
                ContentUnavailableView("没有匹配的专辑", systemImage: "square.stack",
                                       description: Text("歌单中歌曲所属的专辑会显示在这里。"))
            }
        }
        .navigationTitle("专辑")
        .task(id: presentation.key(cache: collectionStore.browseCache, context: context, request: request)) {
            await presentation.load(cache: collectionStore.browseCache, context: context, request: request)
        }
        .librarySearch($searchText, prompt: "在专辑中查找")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                LibraryFilterSortMenu(allTitle: "所有专辑", favoritesOnly: $favoritesOnly,
                                      field: $sort, direction: $sortDirection)
            }
        }
        .loadLibraryPlaylists()
        .alert("收藏状态加载失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
    private func isCurrent(_ album: LibraryBrowseAlbum) -> Bool {
        guard let current = player.currentTrack, let origin = player.queueOriginAlbumLocalID else { return false }
        return album.trackIDs.contains(current.libraryIdentity) && album.originIDs.contains(origin)
    }

}

private enum LibraryAlbumSort: String, LibrarySortOption {
    case title, artist, releaseDate
    var title: String {
        switch self {
        case .title: "标题"
        case .artist: "艺人"
        case .releaseDate: "发行日期"
        }
    }
}
