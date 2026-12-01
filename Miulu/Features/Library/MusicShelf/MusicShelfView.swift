#if os(iOS)
import SwiftUI
import SwiftData

struct MusicShelfView: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Binding var kind: MusicShelfKind
    @Binding var selections: [MusicShelfKind: String]
    @State private var albums = LibraryBrowsePresentation()
    @State private var songs = LibraryBrowsePresentation()
    @State private var albumItems: [MusicShelfItem] = []
    @State private var songItems: [MusicShelfItem] = []
    @State private var playlistItems: [MusicShelfItem] = []
    @State private var path: [Route] = []
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20
    @ScaledMetric(relativeTo: .footnote) private var subtitleSize: CGFloat = 13

    private var items: [MusicShelfItem] {
        switch kind {
        case .albums: albumItems
        case .playlists: playlistItems
        case .songs: songItems
        }
    }

    private var selection: Binding<String?> {
        let selectedKind = kind
        return Binding(get: { selections[selectedKind] }, set: { selections[selectedKind] = $0 })
    }

    private var selectedItem: MusicShelfItem? {
        items.first { $0.id == selections[kind] } ?? items.first
    }

    var body: some View {
        let isCompactHeight = verticalSizeClass == .compact
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                GeometryReader { geometry in
                    let captionHeight = titleSize * 1.4 + subtitleSize * 1.5 + MusicShelfStyle.captionSpacing
                    let topGap: CGFloat = isCompactHeight ? 2 : 8
                    let captionGap: CGFloat = isCompactHeight ? 4 : 8
                    let bottomGap: CGFloat = isCompactHeight ? 4 : 12
                    let reflectionRatio: CGFloat = isCompactHeight ? 0 : 0.2
                    let fixedReflectionHeight: CGFloat = isCompactHeight ? 8 : 0
                    let controlsHeight = 48 + topGap + captionGap + bottomGap + 4
                    let available = (geometry.size.height - captionHeight - controlsHeight - fixedReflectionHeight)
                        / (1 + reflectionRatio)
                    let coverSize = max(80, min(300, geometry.size.width * 0.6, available))
                    let reflectionHeight = fixedReflectionHeight + coverSize * reflectionRatio
                    VStack(spacing: 0) {
                        header
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                        Spacer(minLength: topGap)
                        if !items.isEmpty {
                            MusicShelfCarousel(
                                items: items, coverSize: coverSize, reflectionHeight: reflectionHeight,
                                width: geometry.size.width,
                                playingItemID: playingItemID, isPlaying: player.isPlaying,
                                selection: selection, onActivate: activate
                            )
                            .id(kind)
                            // Recalculate the scroll geometry after rotation,
                            // while keeping each category's selected item above it.
                            .id(geometry.size)
                            caption
                                .padding(.top, captionGap)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if isLoading {
                            ProgressView("正在载入\(kind.title)…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ContentUnavailableView(
                                "还没有\(kind.title)", systemImage: kind.symbol,
                                description: Text(kind.emptyDescription)
                            )
                        }
                        Spacer(minLength: bottomGap)
                    }
                }
                .background(MusicShelfStyle.background)
                .toolbar(.hidden, for: .navigationBar)
                .withMusicDestinations()
            }
            MusicShelfPlayerBar(isCompactHeight: isCompactHeight)
                .padding(.horizontal, 16)
                .padding(.vertical, isCompactHeight ? 4 : 8)
                .frame(maxWidth: .infinity)
                .background(MusicShelfStyle.background)
        }
        .environment(\.playbackBarBottomClearance, 0)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(MusicShelfStyle.foreground)
        .tint(MusicShelfStyle.foreground)
        .background(MusicShelfStyle.background.ignoresSafeArea())
        .task(id: albums.key(cache: library.browseCache, context: context, request: .init(kind: .albums))) {
            await albums.load(cache: library.browseCache, context: context, request: .init(kind: .albums))
        }
        .task(id: songs.key(cache: library.browseCache, context: context, request: .init(kind: .songs))) {
            await songs.load(cache: library.browseCache, context: context, request: .init(kind: .songs))
        }
        .onChange(of: albums.snapshotID, initial: true) { _, _ in
            albumItems = albums.albums.map { MusicShelfItem(album: $0) }
        }
        .onChange(of: songs.snapshotID, initial: true) { _, _ in
            songItems = songs.tracks.map { MusicShelfItem(track: $0) }
        }
        .onChange(of: libraryRead.revision, initial: true) { _, _ in
            playlistItems = libraryRead.playlistsByName.filter {
                $0.ownership == .account || ($0.ownership == .local && $0.kind == .playlist && $0.isEditable)
            }.map { MusicShelfItem(playlist: $0) }
        }
    }

    private var header: some View {
        Picker("音乐类型", selection: $kind) {
            ForEach(MusicShelfKind.allCases) { kind in Text(kind.title).tag(kind) }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 264)
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityIdentifier("music-shelf-kind")
    }

    private var caption: some View {
        VStack(spacing: MusicShelfStyle.captionSpacing) {
            Text(selectedItem?.title ?? "")
                .font(.system(size: titleSize, weight: .semibold))
                .lineLimit(1)
            Text(selectedItem?.subtitle ?? "")
                .font(.system(size: subtitleSize))
                .foregroundStyle(MusicShelfStyle.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("music-shelf-caption")
    }

    private var isLoading: Bool {
        switch kind {
        case .albums: albums.isLoading
        case .songs: songs.isLoading
        case .playlists: false
        }
    }

    private var playingItemID: String? {
        guard let current = player.currentTrack else { return nil }
        switch kind {
        case .albums: return "album:" + LibraryAlbumGroup.key(current)
        case .playlists: return player.queueOriginPlaylistID.map { "playlist:" + $0.uuidString }
        case .songs: return "song:" + current.libraryIdentity
        }
    }

    private func activate(_ item: MusicShelfItem) {
        switch item.content {
        case .album(let id): path.append(.libraryAlbum(id))
        case .playlist(let id): path.append(.playlist(id))
        case .song(let id):
            guard let track = songs.tracks.first(where: { $0.libraryIdentity == id }) else { return }
            if player.currentTrack?.libraryIdentity == id {
                player.toggle()
            } else {
                player.play(track, in: songs.tracks, context: context, originTitle: "歌曲")
            }
        }
    }
}
#endif
