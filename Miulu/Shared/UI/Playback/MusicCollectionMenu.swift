import SwiftUI
import SwiftData

struct MusicCollectionMenu: View {
    let title: String
    let tracks: [Track]
    var album: MusicAlbumSnapshot?
    var localAlbumID: UUID?
    var playlist: LibraryPlaylistValue?
    var remotePlaylist: MusicPlaylistSnapshot?
    var isReady = true
    var extras: () -> [MusicMenuItem] = { [] }
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @State private var selection: MusicPlaylistSelection?
    @State private var share: MusicShareItem?
    @State private var error: String?
    @State private var working = false

    private var savedPlaylist: LibraryPlaylistValue? {
        if let playlist { return snapshot.playlistsByID[playlist.localID] }
        guard let remotePlaylist else { return nil }
        return snapshot.playlists.first { $0.ownership == .local && $0.providerID == "miulu-catalog:\(remotePlaylist.id)" }
    }
    private var favorite: Bool {
        if let savedPlaylist { return savedPlaylist.isFavorite }
        if let localAlbumID { return snapshot.albumsByID[localAlbumID]?.isFavorite == true }
        guard let album else { return false }
        return snapshot.albums.contains { $0.isFavorite && !$0.providerIDs.filter(album.providerIDs.contains).isEmpty }
    }
    private var allSaved: Bool { !tracks.isEmpty && tracks.allSatisfy { snapshot.matchingTrack($0)?.isInLibrary == true } }
    var body: some View {
        MusicMenuButton(title: "更多\(playlist != nil || remotePlaylist != nil ? "播放列表" : "专辑")操作", usesToolbarStyle: true, items: items)
            .sheet(item: $selection) { MusicPlaylistPicker(selection: $0) }
            .musicShareSheet(item: $share)
            .alert("操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
    }
    private func items() -> [MusicMenuItem] {
        let isPlaylist = playlist != nil || remotePlaylist != nil
        let added = isPlaylist ? savedPlaylist != nil : allSaved
        let first: MusicMenuItem
        if isPlaylist && added {
            first = .button("下载", "arrow.down.circle", disabled: true) {}
        } else {
            first = .button(added ? "已添加" : "添加", added ? "checkmark" : "plus.circle.fill", disabled: added || !isReady || tracks.isEmpty || working) {
                perform {
                    if let remotePlaylist { _ = try await library.saveCatalogPlaylist(remotePlaylist, tracks: tracks, favorite: false, in: context) }
                    else { try await library.saveToLibrary(tracks, in: context) }
                }
            }
        }
        var result: [MusicMenuItem] = [
            .group("quick", quick: true, [first,
                .button(favorite ? "取消收藏" : "收藏", favorite ? "star.fill" : "star", disabled: working || (remotePlaylist != nil && !isReady)) {
                    perform {
                        if let savedPlaylist { try await library.toggleFavorite(savedPlaylist, in: context) }
                        else if let remotePlaylist { _ = try await library.saveCatalogPlaylist(remotePlaylist, tracks: tracks, favorite: true, in: context) }
                        else if let localAlbumID { try await CatalogFavoriteStore.toggleFavorite(.album(localAlbumID), in: context) }
                        else if let album { try await CatalogFavoriteStore.toggleFavorite(album, in: context) }
                    }
                },
                .button("分享", "square.and.arrow.up", action: shareContent)
            ]),
            .group("collection", [.button("添加到播放列表", "text.badge.plus", disabled: !isReady || tracks.isEmpty) {
                selection = MusicPlaylistSelection(title: title, tracks: tracks, excludingPlaylistID: playlist?.localID)
            }]),
            .group("queue", [
                .button("播放", "play.fill", disabled: !isReady || tracks.isEmpty) { playCollection(shuffled: false) },
                .button("随机播放", "shuffle", disabled: !isReady || tracks.isEmpty) { playCollection(shuffled: true) },
                .button("插播", "text.line.first.and.arrowtriangle.forward", disabled: !isReady || tracks.isEmpty) { player.enqueue(tracks, next: true, context: context) },
                .button("随后播放", "text.line.last.and.arrowtriangle.forward", disabled: !isReady || tracks.isEmpty) { player.enqueue(tracks, next: false, context: context) }
            ])
        ]
        let extra = extras()
        if !extra.isEmpty { result.append(.group("details", extra)) }
        return result
    }
    private func playCollection(shuffled: Bool) {
        let queue = shuffled ? tracks.shuffled() : tracks
        guard let first = queue.first else { return }
        player.play(first, in: queue, context: context, originPlaylist: playlist,
                    originRemotePlaylistID: remotePlaylist?.id, originAlbum: localAlbumID == nil ? nil : first.album,
                    originCatalogAlbumID: album?.id, originTitle: title)
    }
    private func shareContent() {
        if let playlist { share = .playlist(playlist, tracks: tracks) }
        else if let remotePlaylist {
            share = MusicShareItem(title: title, text: title, url: MusicContentLink(kind: .playlist, source: remotePlaylist.source.rawValue,
                identifier: remotePlaylist.externalID, title: title, subtitle: remotePlaylist.subtitle).url)
        } else {
            share = MusicShareItem(title: title, text: title, url: album.flatMap { MusicContentLink.album($0) }?.url)
        }
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }; working = true
        Task { @MainActor in
            defer { working = false }
            do { try await action() } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
