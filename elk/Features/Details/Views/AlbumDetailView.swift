import SwiftUI
import SwiftData

struct AlbumDetailView: View {
    let localID: UUID
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Environment(\.modelContext) private var readContext
    private var albums: [LibraryAlbumValue] {
        libraryRead.resolve(.album, id: localID).flatMap { libraryRead.albumsByID[$0] }.map { [$0] } ?? []
    }
    @State private var presentation = LocalLibraryDetailPresentation()

    init(localID: UUID) {
        self.localID = localID
    }

    var body: some View {
        Group {
            if let album = presentation.album, album.localID == albums.first?.localID {
                LocalAlbumDetailContent(
                    album: album, title: album.name, artistName: album.artistName,
                    artworkURL: album.pictureID, seed: albumArtworkSeed(album),
                    tracks: presentation.tracks, snapshotID: presentation.snapshotID,
                    fullAlbums: presentation.fullAlbums
                )
            } else if albums.isEmpty {
                ContentUnavailableView("找不到专辑", systemImage: "square.stack")
            } else {
                ProgressView("正在载入专辑…")
            }
        }
        .task(id: albums.first.map { presentation.key(albumID: $0.localID, context: readContext) }) {
            if let record = albums.first { await presentation.load(albumID: record.localID, context: readContext) }
        }
    }
}

struct LocalAlbumDetailContent: View {
    let album: Album?
    let title: String
    let artistName: String
    let artworkURL: String?
    let seed: String
    let tracks: [Track]
    let snapshotID: UUID
    var fallbackFavoriteRecord: LibraryAlbumValue? = nil
    let fullAlbums: [MusicAlbumSnapshot]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var detailHeaderHeight: CGFloat = 0
    @State private var derived = LocalTrackDerivedPresentation()

    var body: some View {
        let layout = PlaylistTrackLayout(content: .album)
        List {
            AlbumDetailHero(
                title: title, artistName: artistName,
                artworkURL: artworkURL, seed: seed, trackCount: tracks.count,
                details: [album?.genreName ?? "", album?.yearText ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                artistRoute: album?.artist.map { Route.artist($0.localID) },
                play: { play(tracks) }, shuffle: { play(tracks.shuffled()) }
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                guard abs(newHeight - detailHeaderHeight) >= 1 else { return }
                detailHeaderHeight = newHeight
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

#if !os(iOS)
            if !tracks.isEmpty {
                PlaylistTrackColumnHeader(layout: layout)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
#endif

            ForEach(tracks.enumerated(), id: \.element.localID) { index, track in
                TrackRow(
                    track: track,
                    index: index + 1,
                    playbackQueue: tracks,
                    playbackQueueTitle: title,
                    currentAlbum: album,
                    playlistLayout: layout,
                    usesMobileAlbumRow: true
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                    dimensions[.leading]
                        + PlaylistTrackColumnMetrics.separatorLeadingInset
                }
                .alignmentGuide(.listRowSeparatorTrailing) { dimensions in
                    dimensions[.trailing]
                        - PlaylistTrackColumnMetrics.separatorTrailingInset
                }
            }

            if !tracks.isEmpty {
                TrackCollectionSummary(
                    trackCount: tracks.count,
                    totalDuration: derived.isCurrent(snapshotID: snapshotID, context: modelContext) ? derived.totalDuration : 0
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if !fullAlbums.isEmpty {
                FullAlbumLink(albums: fullAlbums)
                    .padding(.horizontal, 20)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            RelatedArtistsSection(
                artists: derived.isCurrent(snapshotID: snapshotID, context: modelContext) ? derived.artists : []
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(RelatedArtistsSection.backgroundColor)
        }
        .task(id: derived.key(snapshotID: snapshotID, context: modelContext)) {
            await derived.load(tracks, snapshotID: snapshotID, context: modelContext)
        }
        .listStyle(.plain)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .overlay {
            if tracks.isEmpty {
                CenteredContentState(topInset: detailHeaderHeight) {
                    ContentUnavailableView(
                        "专辑为空",
                        systemImage: "music.note.list",
                        description: Text("这张专辑暂时没有歌曲。")
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .musicDetailStyle(title: title, artwork: artworkURL)
        .toolbar {
#if os(macOS)
            ToolbarSpacer(.flexible, placement: .principal)
                .hidden()
#endif
            ToolbarSpacer(.flexible, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                if let fallbackFavoriteRecord = fallbackFavoriteRecord ?? album?.displayValue {
                    LibraryFavoriteButton(
                        target: .album(fallbackFavoriteRecord.localID), isFavorite: fallbackFavoriteRecord.isFavorite,
                        name: title, usesToolbarStyle: true
                    )
                } else if let album {
                    CatalogFavoriteButton(target: .album(MusicAlbumSnapshot(source: album.source, providerID: album.providerID, title: album.name, artworkURL: album.pictureID)))
                }
            }
        }
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    private func play(_ tracks: [Track]) {
        guard let first = tracks.first else { return }
        player.play(
            first,
            in: tracks,
            context: modelContext,
            originAlbum: album,
            originTitle: title
        )
    }
}
