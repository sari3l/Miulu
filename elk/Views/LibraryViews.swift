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

    private let columns = [
        GridItem(.adaptive(minimum: 160), spacing: 16)
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(groupedTracks) { group in
                    VStack(alignment: .leading, spacing: 16) {
                        Text(group.period.title)
                            .font(.title2.weight(.bold))

                        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                            ForEach(group.tracks) { track in
                                Button {
                                    player.play(track, in: sortedTracks, context: modelContext)
                                } label: {
                                    MediaCard(
                                        title: track.name,
                                        subtitle: albumName(for: track),
                                        seed: track.sourceIdentity,
                                        url: track.coverURL,
                                        size: 160
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(track.name)，专辑\(albumName(for: track))")
                                .accessibilityHint("播放歌曲")
                            }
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
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 160), spacing: 16)],
                spacing: 20
            ) {
                ForEach(albums) { album in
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

struct PlaylistsView: View {
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var isCreatingPlaylist = false
    @State private var isSyncingAccounts = false
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        List {
            if !systemPlaylists.isEmpty {
                Section("系统列表") {
                    ForEach(systemPlaylists) { playlist in
                        playlistLink(playlist, showsSource: false)
                    }
                }
            }

            Section {
                if localPlaylists.isEmpty {
                    Text("还没有本地播放列表")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(localPlaylists) { playlist in
                        playlistLink(playlist, showsSource: false)
                            .contextMenu {
                                if canDelete(playlist) {
                                    Button("删除播放列表", systemImage: "trash", role: .destructive) {
                                        delete(playlist)
                                    }
                                }
                            }
                    }
                }
            } header: {
                HStack {
                    Text("本地播放列表")
                    Spacer()
                    Button {
                        isCreatingPlaylist = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("新建本地播放列表")
                }
            } footer: {
                Text("本地播放列表可以混合收录不同音乐来源的歌曲。")
            }

            ForEach(accountSources, id: \.self) { source in
                Section("\(source.displayName)账号") {
                    ForEach(accountPlaylists(for: source)) { playlist in
                        playlistLink(playlist, showsSource: true)
                    }
                }
            }
        }
        .navigationTitle("播放列表")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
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

                Button {
                    isCreatingPlaylist = true
                } label: {
                    Label("新建播放列表", systemImage: "plus")
                }
            }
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

    @ViewBuilder
    private func playlistLink(_ playlist: Playlist, showsSource: Bool) -> some View {
        NavigationLink(value: Route.playlist(playlist.localID)) {
            PlaylistListRow(playlist: playlist, showsSource: showsSource)
        }
    }

    private var systemPlaylists: [Playlist] {
        playlists
            .filter(\.isSystemCollection)
            .sorted { lhs, rhs in
                if lhs.kind == rhs.kind { return lhs.name < rhs.name }
                return lhs.kind == .favorites
            }
    }

    private var localPlaylists: [Playlist] {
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

    private func accountPlaylists(for source: CatalogSource) -> [Playlist] {
        playlists.filter { $0.ownership == .account && $0.source == source }
    }

    private func canDelete(_ playlist: Playlist) -> Bool {
        playlist.ownership == .local
            && playlist.kind == .playlist
            && !playlist.isSystemCollection
            && playlist.isEditable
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
                    context: modelContext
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

struct PlaylistListRow: View {
    let playlist: Playlist
    var showsSource = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(
                seed: playlist.coverSeed,
                url: playlist.pictureID,
                cornerRadius: 6,
                targetSize: 48
            )
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(playlist.name)
                        .lineLimit(1)
                    if showsSource {
                        SourceBadge(source: playlist.source)
                    }
                }

                Text(playlistSecondaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var playlistSecondaryText: String {
        let count = max(playlist.entries.count, playlist.remoteTrackCount)
        if playlist.ownership == .local,
           playlist.kind == .playlist,
           !playlist.isSystemCollection
        {
            return "可混合来源 · \(count) 首"
        }
        return "\(count) 首"
    }
}

struct SourceBadge: View {
    let source: CatalogSource

    var body: some View {
        Label(source.displayName, systemImage: source.systemImage)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .labelStyle(.titleOnly)
            .fixedSize()
            .accessibilityLabel("来源：\(source.displayName)")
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
