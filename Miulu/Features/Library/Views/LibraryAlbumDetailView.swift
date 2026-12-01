import SwiftUI
import SwiftData

struct LibraryAlbumDetailView: View {
    let albumID: String
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var resolvedAlbumID: String {
        guard let id = UUID(uuidString: albumID) else { return albumID }
        return libraryRead.resolve(.album, id: id)?.uuidString ?? albumID
    }
    @State private var presentation = LibraryBrowsePresentation()
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    @State private var favoriteRecord: LibraryAlbumValue?
    @State private var favoriteRecordKey: AlbumFavoriteRequestKey?
    @State private var errorMessage: String?

    private var request: LibraryBrowseRequest {
        LibraryBrowseRequest(kind: .album, query: searchText, selectedAlbumID: resolvedAlbumID)
    }

    var body: some View {
        Group {
            if let album = presentation.albums.first, album.id == resolvedAlbumID {
                LocalAlbumDetailContent(
                    album: album.group.album, title: album.value.title, artistName: album.value.artist,
                    artworkURL: album.value.artwork, seed: album.id,
                    tracks: presentation.tracks, snapshotID: presentation.snapshotID,
                    fallbackFavoriteRecord: album.record ?? (favoriteRecordKey == AlbumFavoriteRequestKey(albumID: album.id, context: ObjectIdentifier(context), snapshotID: presentation.snapshotID) ? favoriteRecord : nil),
                    fullAlbums: album.fullAlbums
                )
                .task(id: AlbumFavoriteRequestKey(albumID: album.id, context: ObjectIdentifier(context), snapshotID: presentation.snapshotID)) {
                    favoriteRecord = nil
                    favoriteRecordKey = nil
                    let key = AlbumFavoriteRequestKey(albumID: album.id, context: ObjectIdentifier(context), snapshotID: presentation.snapshotID)
                    if let record = album.record { favoriteRecord = record; favoriteRecordKey = key; return }
                    do {
                        let record = try await CatalogFavoriteStore.prepareAlbum(
                            groupID: album.id, title: album.value.title, artistName: album.value.artist,
                            artworkURL: album.value.artwork, trackIDs: album.group.tracks.compactMap(\.canonicalID),
                            in: context
                        )
                        try Task.checkCancellation()
                        favoriteRecord = record
                        favoriteRecordKey = key
                    } catch is CancellationError { return }
                    catch { errorMessage = error.localizedDescription }
                }
            } else if presentation.isLoading {
                ProgressView()
            } else {
                ContentUnavailableView("未收藏这张专辑的歌曲", systemImage: "square.stack")
            }
        }
        .task(id: presentation.key(cache: collectionStore.browseCache, context: context, request: request)) {
            await presentation.load(cache: collectionStore.browseCache, context: context, request: request)
        }
        .librarySearch($searchText, prompt: "在专辑中查找")
        .loadLibraryPlaylists()
        .alert("收藏状态加载失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}

struct LibraryAlbumSection: View {
    let album: LibraryBrowseAlbum
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @State private var hasWideHeader = false

    // Section children are direct lazy-stack rows. A 50/500-song album must
    // not create every song/menu merely to measure one visible album block.
    var body: some View {
        Section {
            ForEach(album.rows) { row in
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        Text("\(row.number)").foregroundStyle(.secondary).frame(width: 24)
                        LibrarySongTitleCell(track: row.track, queue: album.group.tracks,
                            queueTitle: album.value.title, originAlbum: album.group.album,
                            player: player, library: library, context: context)
                        Text(Duration.seconds(row.track.duration).formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 48)
                    }
                    .frame(minHeight: 48)
                    Divider()
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 24) {
                    ArtworkView(seed: album.id, url: album.value.artwork, cornerRadius: 10, targetSize: 500)
                        .frame(width: 150, height: 150)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(MusicDisplayText.simplified(album.value.title)).font(.title2.bold())
                            if let record = album.record {
                                LibraryFavoriteButton(target: .album(record.localID), isFavorite: record.isFavorite, name: album.value.title)
                            }
                        }
                        Text(MusicDisplayText.simplified(album.value.artist)).foregroundStyle(.secondary)
                        if !album.value.details.isEmpty { Text(MusicDisplayText.simplified(album.value.details)).font(.subheadline).foregroundStyle(.secondary) }
                        Text("\(album.rows.count) 首已收藏歌曲").font(.subheadline).foregroundStyle(.secondary)
                        if hasWideHeader { playbackControls }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !hasWideHeader { playbackControls }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 20)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.width >= 500
            } action: { wide in
                if hasWideHeader != wide { hasWideHeader = wide }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(album.rows.count) 首歌曲 · \(Int(album.totalDuration / 60)) 分钟")
                    .font(.subheadline).foregroundStyle(.secondary)
                FullAlbumLink(albums: album.fullAlbums)
            }
            .padding(.top, 20)
            .padding(.bottom, 36)
        }
    }

    private var playbackControls: some View {
        PlayShuffleButtons { play(album.group.tracks) } shuffle: { play(album.group.tracks.shuffled()) }
            .disabled(album.rows.isEmpty)
    }

    private func play(_ tracks: [Track]) {
        guard let first = tracks.first else { return }
        player.play(first, in: tracks, context: context, originAlbum: album.group.album, originTitle: album.value.title)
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
                .navigationLinkIndicatorVisibility(.hidden)
                .foregroundStyle(.tint)
            }
    }
}
