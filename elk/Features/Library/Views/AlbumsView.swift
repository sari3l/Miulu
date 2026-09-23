import SwiftUI
import SwiftData

struct AlbumsView: View {
    @Query private var entries: [PlaylistEntry]
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @Query private var albumRecords: [LocalAlbumRecord]
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var sort = LibraryAlbumSort.title
    @State private var sortDirection = LibrarySortDirection.ascending
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var context

    private var records: [String: LocalAlbumRecord] {
        Dictionary(albumRecords.map { ($0.matchKey, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var albums: [LibraryAlbumGroup] {
        let records = records
        let candidates = collectionStore.snapshotCache.snapshot(entries: entries, context: context).albums.filter {
            let record = $0.album?.identityRecord ?? records["library-group:" + $0.id]
            return (!favoritesOnly || record?.isFavorite == true) && (
                searchText.isEmpty || MusicDisplayText.matches($0.title, query: searchText)
                    || MusicDisplayText.matches($0.artistName, query: searchText)
            )
        }
        let rows = candidates.map {
            (album: $0, title: $0.title, artist: $0.artistName, date: $0.album?.releaseDate ?? .distantPast)
        }
        return rows.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sort {
            case .title: comparison = lhs.title.localizedStandardCompare(rhs.title)
            case .artist: comparison = lhs.artist.localizedStandardCompare(rhs.artist)
            case .releaseDate: comparison = libraryCompare(lhs.date, rhs.date)
            }
            return comparison == .orderedSame ? lhs.album.id < rhs.album.id : sortDirection.includes(comparison)
        }.map(\.album)
    }

    var body: some View {
        let albums = albums
        let records = records
        ScrollView {
            ResponsiveMediaGrid(items: albums) { album in
                PlayableMediaCard(
                    title: album.title, subtitle: album.artistName, seed: album.id,
                    url: album.artworkURL,
                    favorite: (album.album?.identityRecord ?? records["library-group:" + album.id]).map { record in
                        Binding(get: { record.isFavorite }, set: { record.isFavorite = $0 })
                    }, navigationValue: Route.libraryAlbum(album.id),
                    playbackState: isCurrent(album) ? (player.isPlaying ? .playing : .paused) : .idle,
                    playbackAction: {
                        if isCurrent(album) {
                            player.toggle()
                            return
                        }
                        guard let first = album.tracks.first else { return }
                        player.play(first, in: album.tracks, context: context,
                                    originAlbum: album.album, originTitle: album.title)
                    }, navigationAccessibilityLabel: "查看已收藏专辑\(album.title)"
                )

            }
            .padding(20)
        }
        .overlay {
            if albums.isEmpty {
                ContentUnavailableView("没有匹配的专辑", systemImage: "square.stack",
                                       description: Text("歌单中歌曲所属的专辑会显示在这里。"))
            }
        }
        .navigationTitle("专辑")
        .librarySearch($searchText, prompt: "在专辑中查找")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                LibraryFilterSortMenu(allTitle: "所有专辑", favoritesOnly: $favoritesOnly,
                                      field: $sort, direction: $sortDirection)
            }
        }
        .loadLibraryPlaylists()
        .task(id: albums.map(\.id)) {
            do {
                for album in albums where album.album?.identityRecord == nil {
                    _ = try LocalLibraryIdentityStore.albumRecord(for: album, in: context)
                }
            } catch { errorMessage = error.localizedDescription }
        }
        .alert("收藏状态加载失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
    private func isCurrent(_ album: LibraryAlbumGroup) -> Bool {
        guard let current = player.currentTrack,
              album.tracks.contains(where: { $0.libraryIdentity == current.libraryIdentity }),
              let origin = player.queueOriginAlbumLocalID else { return false }
        return album.tracks.contains { ($0.album?.identityRecord?.variants ?? [$0.album].compactMap { $0 }).contains { $0.localID == origin } }
    }

}

private enum LibraryAlbumSort: LibrarySortOption {
    case title, artist, releaseDate
    var title: String {
        switch self {
        case .title: "标题"
        case .artist: "艺人"
        case .releaseDate: "发行日期"
        }
    }
}
