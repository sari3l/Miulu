import SwiftUI
import SwiftData

struct LibraryAlbumDetailView: View {
    let albumID: String
    @Query private var entries: [PlaylistEntry]
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    @State private var favoriteRecord: LocalAlbumRecord?
    @State private var errorMessage: String?

    private var album: LibraryAlbumGroup? {
        collectionStore.snapshotCache.snapshot(entries: entries, context: context).albums.first { $0.id == albumID }
    }

    var body: some View {
        Group {
            if let album {
                LocalAlbumDetailContent(
                    album: album.album, title: album.title, artistName: album.artistName,
                    artworkURL: album.artworkURL, seed: album.id,
                    tracks: album.tracks.filter { libraryTrackMatches($0, query: searchText) },
                    fallbackFavoriteRecord: favoriteRecord,
                    fullAlbums: album.fullAlbums
                )
                .task(id: album.id) {
                    do { favoriteRecord = try LocalLibraryIdentityStore.albumRecord(for: album, in: context) }
                    catch { errorMessage = error.localizedDescription }
                }
            } else {
                ContentUnavailableView("未收藏这张专辑的歌曲", systemImage: "square.stack")
            }
        }
        .librarySearch($searchText, prompt: "在专辑中查找")
        .loadLibraryPlaylists()
        .alert("收藏状态加载失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}

struct LibraryAlbumSection: View {
    let album: LibraryAlbumGroup
    var query = ""
    var showsHero = false
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context

    private var tracks: [Track] { album.tracks.filter { libraryTrackMatches($0, query: query) } }

    var body: some View {
        let tracks = tracks
        let fullAlbums = album.fullAlbums
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 24) {
                ArtworkView(seed: album.id, url: album.artworkURL, cornerRadius: 10, targetSize: 500)
                    .frame(width: showsHero ? 230 : 150, height: showsHero ? 230 : 150)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(MusicDisplayText.simplified(album.title)).font(showsHero ? .largeTitle.bold() : .title2.bold())
                        if !showsHero, let record = album.album?.identityRecord {
                            LibraryFavoriteButton(isFavorite: Binding(get: { record.isFavorite }, set: { record.isFavorite = $0 }), name: album.title)
                        }
                    }
                    Text(MusicDisplayText.simplified(album.artistName)).foregroundStyle(.secondary)
                    if !album.details.isEmpty { Text(MusicDisplayText.simplified(album.details)).font(.subheadline).foregroundStyle(.secondary) }
                    Text("\(album.tracks.count) 首已收藏歌曲").font(.subheadline).foregroundStyle(.secondary)
                    PlayShuffleButtons { play(tracks) } shuffle: { play(tracks.shuffled()) }
                        .disabled(tracks.isEmpty)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.localID) { index, track in
                    HStack(spacing: 16) {
                        Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 24)
                        LibrarySongTitleCell(track: track, queue: tracks, queueTitle: album.title, originAlbum: album.album,
                                             player: player, library: library, context: context)
                        Text(Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 48)
                    }
                    .frame(minHeight: 48)
                    Divider()
                }
            }
            if tracks.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            Text("\(album.tracks.count) 首歌曲 · \(Int(album.tracks.reduce(0) { $0 + $1.duration } / 60)) 分钟")
                .font(.subheadline).foregroundStyle(.secondary)
            FullAlbumLink(albums: fullAlbums)
        }
    }

    private func play(_ tracks: [Track]) {
        guard let first = tracks.first else { return }
        player.play(first, in: tracks, context: context, originAlbum: album.album, originTitle: album.title)
    }
}

struct FullAlbumLink: View {
    let albums: [MusicAlbumSnapshot]

    var body: some View {
            if albums.count > 1 {
                Menu {
                    ForEach(albums) { fullAlbum in
                        NavigationLink(fullAlbum.source.displayName, value: Route.catalogAlbum(fullAlbum))
                    }
                } label: {
                    Label("显示完整专辑", systemImage: "arrow.up.right")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                .menuStyle(.borderlessButton)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            } else if let fullAlbum = albums.first {
                NavigationLink(value: Route.catalogAlbum(fullAlbum)) {
                    HStack {
                        Text("显示完整专辑")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(16)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
    }
}
