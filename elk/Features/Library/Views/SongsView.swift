import SwiftUI
import SwiftData

struct SongsView: View {
    @Query private var entries: [PlaylistEntry]
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    @State private var sort = LibrarySongSort.title

    private var tracks: [Track] {
        let candidates = library.snapshotCache.snapshot(entries: entries, context: context).tracks
            .filter { libraryTrackMatches($0, query: searchText) }
        // The shared snapshot already has title order.
        guard sort != .title else { return candidates }
        let rows = candidates.map { track in
            (track: track, name: track.name,
             artist: sort == .artist ? track.artistName : "",
             plays: sort == .plays ? track.libraryPlayCount : 0)
        }
        return rows.sorted { lhs, rhs in
            if sort == .plays, lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
            if sort == .artist {
                let order = lhs.artist.localizedStandardCompare(rhs.artist)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.map(\.track)
    }

    var body: some View {
        let tracks = tracks
        Group {
#if os(macOS)
            Table(tracks) {
                TableColumn("标题") { track in
                    LibrarySongTitleCell(track: track, queue: tracks, player: player, library: library, context: context)
                }.width(min: 160, ideal: 230, max: 340)
                TableColumn("时长") { track in
                    Text(Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit()
                }.width(48)
                TableColumn("艺人") { track in Text(track.artistName).lineLimit(1) }
                    .width(min: 85, ideal: 130, max: 180)
                TableColumn("专辑") { track in
                    NavigationLink(value: Route.libraryAlbum(LibraryAlbumGroup.key(track))) {
                        Text(track.albumName.isEmpty ? "未知专辑" : track.albumName).lineLimit(1)
                    }.buttonStyle(.plain)
                }.width(min: 100, ideal: 150, max: 210)
                TableColumn("类型") { track in Text(track.genreName).lineLimit(1) }.width(60)
                TableColumn("来源") { track in
                    Text(track.playbackVariants.map { $0.source.displayName }.joined(separator: " / "))
                        .font(.caption).lineLimit(1)
                }.width(75)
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
                Menu("排序", systemImage: "line.3.horizontal.decrease") {
                    Picker("排序", selection: $sort) {
                        Text("标题").tag(LibrarySongSort.title)
                        Text("艺人").tag(LibrarySongSort.artist)
                        Text("播放次数").tag(LibrarySongSort.plays)
                    }
                }
            }
        }
        .loadLibraryPlaylists()
    }
}

private enum LibrarySongSort { case title, artist, plays }

struct LibrarySongTitleCell: View {
    let track: Track
    let queue: [Track]
    var queueTitle = "歌曲"
    let player: PlayerController
    let library: LibraryCollectionStore
    let context: ModelContext
    @State private var errorMessage: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "star.fill")
                .foregroundStyle(.tint).opacity(track.isFavorite ? 1 : 0)
                .frame(width: 16)
                .accessibilityHidden(!track.isFavorite)
                .accessibilityLabel("已收藏")
            Button { play(track) } label: {
                HStack(spacing: 6) {
                    if player.currentTrack?.libraryIdentity == track.libraryIdentity {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint)
                    }
                    Text(track.name).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(track.name)的更多操作")
        }
        .unhighlightedContextMenu { actions }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    @ViewBuilder private var actions: some View {
        Button("播放", systemImage: "play.fill") { play(track) }
        Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") {
            player.playNext(track, context: context)
        }
        if track.playbackVariants.count > 1 {
            Menu("使用来源播放") {
                ForEach(track.playbackVariants) { variant in
                    Button(variant.source.displayName) { play(variant) }
                }
            }
        }
        Button(track.isFavorite ? "取消喜欢" : "喜欢", systemImage: "star") {
            do { try library.toggleFavorite(track, in: context) }
            catch { context.rollback(); errorMessage = error.localizedDescription }
        }
    }

    private func play(_ variant: Track) {
        let resolvedQueue = queue.map { $0.libraryIdentity == track.libraryIdentity ? variant : $0 }
        player.play(variant, in: resolvedQueue, context: context, originTitle: queueTitle)
    }
}
