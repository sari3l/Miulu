import SwiftUI
import SwiftData

struct SidebarView: View {
    @Binding var selection: SidebarItem?
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }
    @State private var arePlaylistsExpanded = true
    @State private var isPlaylistHeaderHovering = false
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        List(selection: $selection) {
            Label("搜索", systemImage: "magnifyingglass")
                .tag(SidebarItem.search)
            Label("主页", systemImage: "house")
                .tag(SidebarItem.home)
            Label("电台", systemImage: "dot.radiowaves.left.and.right")
                .tag(SidebarItem.radio)

            Section("资料库") {
                if let recentlyPlayedPlaylist {
                    Label(recentlyPlayedPlaylist.name, systemImage: "clock.arrow.circlepath")
                        .tag(SidebarItem.playlist(recentlyPlayedPlaylist.localID))
                }
                Label("最近添加", systemImage: "clock")
                    .tag(SidebarItem.recentlyAdded)
                Label("艺人", systemImage: "music.mic")
                    .tag(SidebarItem.artists)
                Label("专辑", systemImage: "square.stack")
                    .tag(SidebarItem.albums)
                Label("歌曲", systemImage: "music.note")
                    .tag(SidebarItem.songs)
            }

            Section {
                if arePlaylistsExpanded {
                    Label("所有播放列表", systemImage: "square.grid.2x2")
                        .tag(SidebarItem.playlists)
                        .transition(SidebarDisclosureMotion.itemTransition)

                    if let favoritesPlaylist {
                        Label(favoritesPlaylist.name, systemImage: "star.fill")
                            .tag(SidebarItem.playlist(favoritesPlaylist.localID))
                            .transition(SidebarDisclosureMotion.itemTransition)
                    }

                    ForEach(localPlaylists) { playlist in
                        Label(playlist.name, systemImage: "music.note.list")
                            .unhighlightedContextMenu {
                                if canDelete(playlist) {
                                    Button("删除播放列表", systemImage: "trash", role: .destructive) {
                                        delete(playlist)
                                    }
                                }
                            }
                            .tag(SidebarItem.playlist(playlist.localID))
                            .transition(SidebarDisclosureMotion.itemTransition)
                    }
                }
            } header: {
                Button {
                    withAnimation(SidebarDisclosureMotion.animation) {
                        arePlaylistsExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("播放列表")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(
                                .degrees(arePlaylistsExpanded ? 90 : 0)
                            )
                            .opacity(isPlaylistHeaderHovering ? 1 : 0)
                            .scaleEffect(isPlaylistHeaderHovering ? 1 : 0.88)
                            .accessibilityHidden(true)
                            .padding(.trailing, 10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .onHover { hovering in
                    isPlaylistHeaderHovering = hovering
                }
                .animation(
                    .easeInOut(duration: 0.18),
                    value: isPlaylistHeaderHovering
                )
                .accessibilityLabel("播放列表")
                .accessibilityValue(arePlaylistsExpanded ? "已展开" : "已折叠")
            }

            ForEach(accountSources, id: \.self) { source in
                AccountPlaylistSidebarSection(
                    source: source,
                    playlists: accountPlaylists(for: source)
                )
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter()
        }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var recentlyPlayedPlaylist: LibraryPlaylistValue? {
        systemPlaylist(kind: .recentlyPlayed)
    }

    private var favoritesPlaylist: LibraryPlaylistValue? {
        systemPlaylist(kind: .favorites)
    }

    private var localPlaylists: [LibraryPlaylistValue] {
        playlists.filter {
            $0.ownership == .local
                && $0.kind == .playlist
                && !$0.isSystemCollection
                && $0.isEditable
        }
    }

    private var accountSources: [CatalogSource] {
        let present = Set(playlists.lazy.filter { $0.ownership == .account }.map(\.source))
        return accounts.loggedInSources.filter(present.contains)
    }

    private func accountPlaylists(for source: CatalogSource) -> [LibraryPlaylistValue] {
        playlists.filter { $0.ownership == .account && $0.source == source }
    }

    private func systemPlaylist(kind: PlaylistKind) -> LibraryPlaylistValue? {
        playlists
            .filter {
                $0.ownership == .local
                    && $0.source == .mock
                    && $0.kind == kind
            }
            .min { $0.createdAt < $1.createdAt }
    }

    private func canDelete(_ playlist: LibraryPlaylistValue) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    private func delete(_ playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                let deletedID = playlist.localID
                try await library.deleteLocalPlaylist(playlist, in: modelContext)
                if selection == .playlist(deletedID) { selection = .playlists }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
                isShowingError = true
            }
        }
    }
}

private struct AccountPlaylistSidebarSection: View {
    let source: CatalogSource
    let playlists: [LibraryPlaylistValue]
    @State private var isExpanded = true
    @State private var isHeaderHovering = false

    var body: some View {
        Section {
            if isExpanded {
                ForEach(playlists) { playlist in
                    HStack(spacing: 8) {
                        ArtworkView(
                            seed: playlist.coverSeed,
                            url: playlist.pictureID,
                            cornerRadius: 4,
                            showsNote: false,
                            fallbackSystemImage: "music.note",
                            targetSize: 18
                        )
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)

                        Text(playlist.name)
                            .lineLimit(1)
                    }
                    .tag(SidebarItem.playlist(playlist.localID))
                    .transition(SidebarDisclosureMotion.itemTransition)
                    .accessibilityLabel("\(playlist.name)，来源\(source.displayName)")
                }
            }
        } header: {
            Button {
                withAnimation(SidebarDisclosureMotion.animation) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(source.displayName)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .opacity(isHeaderHovering ? 1 : 0)
                        .scaleEffect(isHeaderHovering ? 1 : 0.88)
                        .accessibilityHidden(true)
                        .padding(.trailing, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .onHover { hovering in
                isHeaderHovering = hovering
            }
            .animation(.easeInOut(duration: 0.18), value: isHeaderHovering)
            .accessibilityLabel("\(source.displayName)账号播放列表")
            .accessibilityValue(isExpanded ? "已展开" : "已折叠")
        }
    }
}

private enum SidebarDisclosureMotion {
    static let animation = Animation.easeInOut(duration: 0.2)
    static let itemTransition = AnyTransition.asymmetric(
        insertion: .move(edge: .top).combined(with: .opacity),
        removal: .move(edge: .top).combined(with: .opacity)
    )
}

struct AccountFooter: View {
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isShowingAccounts = false

    private var accountName: String {
        accounts.primaryAccount?.nickname ?? "音乐账号"
    }

    private var initial: String {
        String(accountName.prefix(1)).uppercased()
    }

    var body: some View {
#if os(macOS)
        MusicAccountCapsule()
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
#else
        Button {
            isShowingAccounts.toggle()
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let avatar = accounts.primaryAccount?.avatarURL,
                       let url = URL(string: avatar) {
                        CachedRemoteImage(url: url, targetSize: 28) {
                            accountPlaceholder
                        }
                    } else {
                        accountPlaceholder
                    }
                }
                .frame(width: 28, height: 28)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(accountName)
                        .font(.subheadline)
                        .lineLimit(1)
                    Text(accounts.loggedInSources.isEmpty ? "登录音乐服务" : "管理音乐服务")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
        .popover(isPresented: $isShowingAccounts, arrowEdge: .trailing) {
            MusicAccountsPopover()
        }
#endif
    }

    private var accountPlaceholder: some View {
        Circle()
            .fill(Color.secondary.opacity(0.22))
            .overlay {
                Text(initial)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
    }
}
