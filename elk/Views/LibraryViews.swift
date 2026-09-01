import SwiftUI
import SwiftData

struct LibraryHomeView: View {
    @Query(sort: \Album.addedAt, order: .reverse) private var albums: [Album]

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.libraryPlaylists) {
                    LibraryLinkRow(title: "播放列表", systemImage: "music.note.list")
                }
                NavigationLink(value: Route.libraryArtists) {
                    LibraryLinkRow(title: "艺人", systemImage: "music.mic")
                }
                NavigationLink(value: Route.libraryAlbums) {
                    LibraryLinkRow(title: "专辑", systemImage: "square.stack")
                }
                NavigationLink(value: Route.librarySongs) {
                    LibraryLinkRow(title: "歌曲", systemImage: "music.note")
                }
            }

            Section("最近添加") {
                ForEach(albums.prefix(8)) { album in
                    NavigationLink(value: Route.album(album.localID)) {
                        HStack(spacing: 12) {
                            ArtworkView(
                                seed: albumArtworkSeed(album),
                                url: album.pictureID,
                                cornerRadius: 6,
                                targetSize: 50
                            )
                            .frame(width: 50, height: 50)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.name)
                                Text(album.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("资料库")
    }
}

struct RecentlyAddedView: View {
    @Query(
        filter: #Predicate<Track> { $0.isInLibrary == true },
        sort: \Track.addedAt,
        order: .reverse
    )
    private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(groupedTracks) { group in
                    VStack(alignment: .leading, spacing: 16) {
                        Text(group.period.title)
                            .font(.title2.weight(.bold))

                        ResponsiveMediaGrid(items: group.tracks) { track in
                            Button {
                                player.play(track, in: sortedTracks, context: modelContext)
                            } label: {
                                MediaCard(
                                    title: track.name,
                                    subtitle: albumName(for: track),
                                    seed: track.sourceIdentity,
                                    url: track.coverURL
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(track.name)，专辑\(albumName(for: track))")
                            .accessibilityHint("播放歌曲")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView(
                    "没有最近添加的歌曲",
                    systemImage: "music.note",
                    description: Text("添加到资料库的歌曲会显示在这里。")
                )
            }
        }
        .navigationTitle("最近添加")
    }

    private var sortedTracks: [Track] {
        tracks.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt {
                return lhs.addedAt > rhs.addedAt
            }

            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }

            return lhs.localID.uuidString < rhs.localID.uuidString
        }
    }

    private var groupedTracks: [RecentlyAddedTrackGroup] {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date.now
        let currentYear = calendar.component(.year, from: now)
        var groups: [RecentlyAddedPeriod: [Track]] = [:]
        var orderedPeriods: [RecentlyAddedPeriod] = []

        for track in sortedTracks {
            let period = RecentlyAddedPeriod(
                date: track.addedAt,
                now: now,
                currentYear: currentYear,
                calendar: calendar
            )

            if groups[period] == nil {
                orderedPeriods.append(period)
            }
            groups[period, default: []].append(track)
        }

        return orderedPeriods.compactMap { period in
            guard let tracks = groups[period] else { return nil }
            return RecentlyAddedTrackGroup(period: period, tracks: tracks)
        }
    }

    private func albumName(for track: Track) -> String {
        let name = track.albumName.isEmpty ? track.album?.name ?? "" : track.albumName
        return name.isEmpty ? "未知专辑" : name
    }

}

private struct RecentlyAddedTrackGroup: Identifiable {
    let period: RecentlyAddedPeriod
    let tracks: [Track]

    var id: RecentlyAddedPeriod { period }
}

private enum RecentlyAddedPeriod: Hashable {
    case today
    case currentYear(Int)
    case year(Int)

    init(date: Date, now: Date, currentYear: Int, calendar: Calendar) {
        if calendar.isDate(date, inSameDayAs: now) {
            self = .today
            return
        }

        let year = calendar.component(.year, from: date)
        self = year == currentYear ? .currentYear(year) : .year(year)
    }

    var title: String {
        switch self {
        case .today:
            "今天"
        case .currentYear:
            "今年"
        case let .year(year):
            String(year)
        }
    }
}

struct ArtistsView: View {
    @Query(filter: #Predicate<Artist> { $0.isInLibrary == true }, sort: \Artist.name)
    private var artists: [Artist]

    var body: some View {
        List(artists) { artist in
            NavigationLink(value: Route.artist(artist.localID)) {
                HStack(spacing: 12) {
                    ArtworkView(
                        seed: artistArtworkSeed(artist),
                        url: artist.pictureID,
                        cornerRadius: 22,
                        showsNote: false,
                        targetSize: 44
                    )
                    .frame(width: 44, height: 44)
                    Text(artist.name)
                }
            }
        }
        .navigationTitle("艺人")
    }
}

struct AlbumsView: View {
    @Query(filter: #Predicate<Album> { $0.isInLibrary == true }, sort: \Album.name)
    private var albums: [Album]

    var body: some View {
        ScrollView {
            ResponsiveMediaGrid(items: albums) { album in
                NavigationLink(value: Route.album(album.localID)) {
                    MediaCard(
                        title: album.name,
                        subtitle: album.artistName,
                        seed: albumArtworkSeed(album),
                        url: album.pictureID
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(20)
        }
        .navigationTitle("专辑")
    }
}

struct SongsView: View {
    @Query(filter: #Predicate<Track> { $0.isInLibrary == true }, sort: \Track.name)
    private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        List {
            PlayShuffleButtons {
                if let first = tracks.first {
                    player.play(first, in: tracks, context: modelContext)
                }
            } shuffle: {
                let shuffled = tracks.shuffled()
                if let first = shuffled.first {
                    player.play(first, in: shuffled, context: modelContext)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)

            ForEach(tracks) { track in
                TrackRow(track: track, playbackQueue: tracks)
            }
        }
        .listStyle(.plain)
        .navigationTitle("歌曲")
    }
}

private enum PlaylistsFilter: String, CaseIterable, Identifiable {
    case all
    case favorites

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "所有播放列表"
        case .favorites: "仅喜爱"
        }
    }
}

struct PlaylistsView: View {
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isCreatingPlaylist = false
    @State private var isSyncingAccounts = false
    @State private var filter: PlaylistsFilter = .all
    @State private var searchText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    private let columns = [
        GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 20, alignment: .top)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(displayedPlaylists) { playlist in
                    NavigationLink(value: Route.playlist(playlist.localID)) {
                        PlaylistGridCard(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(
                            playlist.isFavorite ? "取消喜爱" : "喜爱",
                            systemImage: playlist.isFavorite ? "star.slash" : "star"
                        ) {
                            toggleFavorite(playlist)
                        }

                        if canDelete(playlist) {
                            Divider()
                            Button("删除播放列表", systemImage: "trash", role: .destructive) {
                                delete(playlist)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .overlay {
            if allPlaylists.isEmpty {
                ContentUnavailableView(
                    "还没有播放列表",
                    systemImage: "music.note.list",
                    description: Text("本地和账号同步的播放列表会显示在这里。")
                )
            } else if displayedPlaylists.isEmpty {
                if !normalizedSearchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ContentUnavailableView(
                        "没有喜爱列表",
                        systemImage: "star",
                        description: Text("将播放列表标记为喜爱后会显示在这里。")
                    )
                }
            }
        }
        .navigationTitle("播放列表")
        .toolbar {
#if os(macOS)
            ToolbarItem(placement: .principal) {
                Text("")
            }
            .hidden()
#endif

            ToolbarItem(placement: .primaryAction) {
                if !accounts.activeAccounts.isEmpty {
                    Button {
                        syncAccounts()
                    } label: {
                        if isSyncingAccounts {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("刷新账号播放列表", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isSyncingAccounts)
                }
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    isCreatingPlaylist = true
                } label: {
                    Label("新建播放列表", systemImage: "plus")
                }
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                PlaylistsFilterMenu(filter: $filter)
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                PlaylistsSearchToolbarField(text: $searchText)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .sheet(isPresented: $isCreatingPlaylist) {
            CreateLocalPlaylistSheet()
        }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var allPlaylists: [Playlist] {
        playlists
            .filter { playlist in
                playlist.ownership == .account
                    || (
                        playlist.ownership == .local
                            && playlist.kind == .playlist
                            && playlist.isEditable
                    )
            }
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedPlaylists: [Playlist] {
        let filtered = allPlaylists.filter { playlist in
            switch filter {
            case .all:
                true
            case .favorites:
                playlist.isFavorite
            }
        }

        guard !normalizedSearchText.isEmpty else { return filtered }
        return filtered.filter {
            $0.name.localizedCaseInsensitiveContains(normalizedSearchText)
        }
    }

    private func canDelete(_ playlist: Playlist) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
    }

    private func toggleFavorite(_ playlist: Playlist) {
        do {
            try library.toggleFavorite(playlist, in: modelContext)
        } catch {
            present(error)
        }
    }

    private func delete(_ playlist: Playlist) {
        do {
            try library.deleteLocalPlaylist(playlist, in: modelContext)
        } catch {
            present(error)
        }
    }

    private func syncAccounts() {
        guard !isSyncingAccounts else { return }
        isSyncingAccounts = true
        Task {
            defer { isSyncingAccounts = false }
            do {
                try await library.syncAccountPlaylists(
                    accounts: accounts.activeAccounts,
                    context: modelContext,
                    forceRefresh: true
                )
            } catch {
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct PlaylistsFilterMenu: View {
    @Binding var filter: PlaylistsFilter

    var body: some View {
        Menu {
            ForEach(PlaylistsFilter.allCases) { option in
                Button {
                    filter = option
                } label: {
                    if filter == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Label("筛选播放列表", systemImage: "line.3.horizontal.decrease")
        }
        .tint(.primary)
        .menuIndicator(.hidden)
        .help("筛选播放列表")
        .accessibilityLabel("筛选播放列表")
        .accessibilityValue(filter.title)
    }
}

private struct PlaylistsSearchToolbarField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField("在所有播放列表中查找", text: $text)
                .textFieldStyle(.plain)

            Button {
                text = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(text.isEmpty ? 0 : 1)
            .allowsHitTesting(!text.isEmpty)
            .accessibilityHidden(text.isEmpty)
            .accessibilityLabel("清除播放列表搜索")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 9)
        .frame(width: 220, height: 28)
        .background(.regularMaterial, in: Capsule())
        .tint(.primary)
    }
}

private struct PlaylistGridCard: View {
    @Environment(\.appTheme) private var appTheme

    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            artwork
                .aspectRatio(1, contentMode: .fit)

            Text(playlist.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("打开播放列表")
    }

    @ViewBuilder
    private var artwork: some View {
        if playlist.isSystemCollection {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary)
                .overlay {
                    Image(systemName: systemArtworkName)
                        .font(.system(size: 52, weight: .semibold))
                        .foregroundStyle(appTheme.accentForeground)
                }
        } else {
            ArtworkView(
                seed: playlist.coverSeed,
                url: artworkURL,
                cornerRadius: 10,
                targetSize: 220
            )
        }
    }

    private var artworkURL: String? {
        playlist.pictureID
            ?? playlist.orderedTracks.lazy.compactMap(\.coverURL).first
    }

    private var systemArtworkName: String {
        playlist.kind == .favorites ? "star.fill" : "clock.arrow.circlepath"
    }

    private var accessibilityLabel: String {
        guard playlist.ownership == .account else { return playlist.name }
        return "\(playlist.name)，来源\(playlist.source.displayName)"
    }
}

struct SourceBadge: View {
    let source: CatalogSource
    var isEmphasized = false

    var body: some View {
        Label(source.displayName, systemImage: source.systemImage)
            .font(.caption2.weight(.medium))
            .foregroundStyle(isEmphasized ? Color.white.opacity(0.9) : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(badgeBackground, in: Capsule())
            .labelStyle(.titleOnly)
            .fixedSize()
            .accessibilityLabel("来源：\(source.displayName)")
    }

    private var badgeBackground: Color {
        isEmphasized ? Color.white.opacity(0.16) : Color.secondary.opacity(0.12)
    }
}

struct CreateLocalPlaylistSheet: View {
    var onCreated: (Playlist) -> Void = { _ in }

    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                TextField("描述（可选）", text: $descriptionText, axis: .vertical)
                    .lineLimit(2...4)
            }
            .navigationTitle("新建播放列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        create()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
#if os(macOS)
        .frame(width: 420, height: 220)
#endif
        .alert("无法创建播放列表", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func create() {
        do {
            let playlist = try library.createLocalPlaylist(
                name: name,
                description: descriptionText,
                in: modelContext
            )
            onCreated(playlist)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

struct EditLocalPlaylistSheet: View {
    let playlist: Playlist

    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                TextField("描述（可选）", text: $descriptionText, axis: .vertical)
                    .lineLimit(2...4)
            }
            .navigationTitle("编辑播放列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") {
                        save()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task(id: playlist.localID) {
            name = playlist.name
            descriptionText = playlist.descriptionText
        }
#if os(macOS)
        .frame(width: 420, height: 220)
#endif
        .alert("无法编辑播放列表", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func save() {
        do {
            try library.updateLocalPlaylist(
                playlist,
                name: name,
                description: descriptionText,
                in: modelContext
            )
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

func albumArtworkSeed(_ album: Album) -> String {
    "\(album.sourceRaw):\(album.providerID)"
}

func artistArtworkSeed(_ artist: Artist) -> String {
    "\(artist.sourceRaw):\(artist.providerID)"
}
