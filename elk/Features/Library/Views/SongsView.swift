import SwiftUI
import SwiftData

struct SongsView: View {
    @Query private var entries: [PlaylistEntry]
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    @State private var sort = LibrarySongSort.title
    @State private var sortDirection = LibrarySortDirection.ascending
    @State private var favoritesOnly = false

    private var tracks: [Track] {
        let snapshot = library.snapshotCache.snapshot(entries: entries, context: context)
        let candidates = snapshot.tracks.filter {
            (!favoritesOnly || $0.isFavorite) && libraryTrackMatches($0, query: searchText)
        }
        // Read model properties once rather than in the sorting comparator.
        let rows = candidates.map { track in
            (track: track, name: track.name, id: track.localID.uuidString,
             artist: sort == .artist ? track.artistName : "",
             album: sort == .album ? track.albumName : "",
             duration: sort == .duration ? track.displayDuration : 0,
             plays: sort == .plays ? track.libraryPlayCount : 0,
             added: sort == .added ? snapshot.addedDates[track.libraryIdentity] ?? track.addedAt : .distantPast,
             favorite: sort == .favorite && track.isFavorite ? 1 : 0)
        }
        return rows.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sort {
            case .title: comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .artist: comparison = lhs.artist.localizedStandardCompare(rhs.artist)
            case .album: comparison = lhs.album.localizedStandardCompare(rhs.album)
            case .duration: comparison = libraryCompare(lhs.duration, rhs.duration)
            case .plays: comparison = libraryCompare(lhs.plays, rhs.plays)
            case .added: comparison = libraryCompare(lhs.added, rhs.added)
            case .favorite: comparison = libraryCompare(lhs.favorite, rhs.favorite)
            }
            if comparison != .orderedSame { return sortDirection.includes(comparison) }
            let titleOrder = lhs.name.localizedStandardCompare(rhs.name)
            return titleOrder == .orderedSame ? lhs.id < rhs.id : titleOrder == .orderedAscending
        }.map(\.track)
    }

    var body: some View {
        let tracks = tracks
        Group {
#if os(macOS)
            Table(tracks) {
                TableColumn("标题") { track in
                    LibrarySongTitleCell(track: track, queue: tracks, player: player, library: library, context: context, showsFavoriteIndicator: false)
                }.width(min: 160, ideal: 230, max: 340)
                TableColumn("时长") { track in
                    Text(Duration.seconds(track.displayDuration).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit()
                }.width(48)
                TableColumn("艺人") { track in Text(MusicDisplayText.simplified(track.artistName)).lineLimit(1) }
                    .width(min: 85, ideal: 130, max: 180)
                TableColumn("专辑") { track in
                    NavigationLink(value: Route.libraryAlbum(LibraryAlbumGroup.key(track))) {
                        Text(MusicDisplayText.simplified(track.albumName.isEmpty ? "未知专辑" : track.albumName)).lineLimit(1)
                    }.buttonStyle(.plain)
                }.width(min: 100, ideal: 150, max: 210)
                TableColumn("收藏") { track in LibrarySongFavoriteCell(track: track, library: library, context: context) }.width(40)
                TableColumn("播放次数") { track in
                    Text(track.libraryPlayCount.formatted()).monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.width(65)
            }
#else
            List(tracks) { track in
                HStack {
                    LibrarySongTitleCell(track: track, queue: tracks, player: player, library: library, context: context)
                    Text("\(track.libraryPlayCount) 次").foregroundStyle(.secondary)
                }
            }
#endif
        }
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView("没有匹配的歌曲", systemImage: "music.note",
                                       description: Text("添加到歌单中的歌曲会显示在这里。"))
            }
        }
        .navigationTitle("歌曲")
        .librarySearch($searchText, prompt: "在歌曲中查找")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                LibraryFilterSortMenu(allTitle: "所有歌曲", favoritesOnly: $favoritesOnly,
                                      field: $sort, direction: $sortDirection)
            }
        }
        .loadLibraryPlaylists()
    }
}

private enum LibrarySongSort: LibrarySortOption {
    case title, plays, duration, added, favorite, artist, album

    var title: String {
        switch self {
        case .title: "标题"
        case .plays: "播放次数"
        case .duration: "时长"
        case .added: "添加日期"
        case .favorite: "喜爱"
        case .artist: "艺人"
        case .album: "专辑"
        }
    }
}

struct LibrarySongTitleCell: View {
    let track: Track
    let queue: [Track]
    var queueTitle = "歌曲"
    var originAlbum: Album? = nil
    let player: PlayerController
    let library: LibraryCollectionStore
    let context: ModelContext
    var showsFavoriteIndicator = true
    @State private var isHovering = false
    @FocusState private var isActionsFocused: Bool
    @State private var errorMessage: String?

    var body: some View {
        HStack(spacing: 8) {
            if showsFavoriteIndicator {
                Image(systemName: "star.fill")
                    .foregroundStyle(.tint).opacity(track.isFavorite ? 1 : 0)
                    .frame(width: 16)
                    .accessibilityHidden(!track.isFavorite)
                    .accessibilityLabel("已收藏")
            }
            Button { play(track) } label: {
                HStack(spacing: 6) {
                    if player.currentTrack?.libraryIdentity == track.libraryIdentity {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint)
                    }
                    Text(MusicDisplayText.simplified(track.name)).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(track.name)的更多操作")
                .focused($isActionsFocused)
#if os(macOS)
                .opacity(isHovering || isActionsFocused ? 1 : 0)
                .allowsHitTesting(isHovering || isActionsFocused)
#endif
        }
        .onHover { isHovering = $0 }
        .unhighlightedContextMenu { actions }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    @ViewBuilder private var actions: some View {
        Button("播放", systemImage: "play.fill") { play(track) }
        Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") {
            let sourceContext: PlaybackSourceContext = originAlbum.map { .collection($0.source) } ?? .automatic
            player.playNext(track, context: context, preferredSource: sourceContext.preferredSource(for: track.source))
        }
        if track.playbackVariants.count > 1 {
            Menu("使用来源播放") {
                ForEach(track.playbackVariants, id: \.sourceIdentity) { variant in
                    Button(variant.source.displayName) { play(variant, preferredSource: variant.source) }
                }
            }
        }
        Button(track.isFavorite ? "取消喜欢" : "喜欢", systemImage: "star") {
            do { try library.toggleFavorite(track, in: context) }
            catch { context.rollback(); errorMessage = error.localizedDescription }
        }
    }

    private func play(_ variant: Track, preferredSource: CatalogSource? = nil) {
        let resolvedQueue = queue.map { $0.libraryIdentity == track.libraryIdentity ? variant : $0 }
        player.play(variant, in: resolvedQueue, context: context, originAlbum: originAlbum, originTitle: queueTitle,
                    preferredSource: preferredSource)
    }
}

private struct LibrarySongFavoriteCell: View {
    let track: Track
    let library: LibraryCollectionStore
    let context: ModelContext
    @State private var isHovering = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            do { try library.toggleFavorite(track, in: context) }
            catch { errorMessage = error.localizedDescription }
        } label: {
            Image(systemName: track.isFavorite ? "star.fill" : "star")
                .foregroundStyle(.tint)
                .opacity(track.isFavorite || isHovering || isFocused ? 1 : 0)
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .onHover { isHovering = $0 }
        .accessibilityLabel("\(track.isFavorite ? "取消收藏" : "收藏")\(track.name)")
        .help(track.isFavorite ? "取消收藏" : "收藏")
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}
