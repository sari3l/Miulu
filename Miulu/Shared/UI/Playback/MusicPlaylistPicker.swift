import SwiftUI
import SwiftData

struct MusicPlaylistSelection: Identifiable {
    let id = UUID()
    let title: String
    let tracks: [Track]
    var excludingPlaylistID: UUID?
}

/// Quick-add controls use the same searchable, multi-destination picker as menus.
struct MusicPlaylistAddButton: View {
    let track: Track
    @State private var selection: MusicPlaylistSelection?

    var body: some View {
        Button {
            selection = MusicPlaylistSelection(title: track.name, tracks: [track])
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .regular))
                .frame(width: targetSize, height: targetSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加到播放列表")
        .accessibilityValue(track.name)
        .sheet(item: $selection) { MusicPlaylistPicker(selection: $0) }
    }

    private var targetSize: CGFloat {
#if os(iOS)
        44
#else
        28
#endif
    }
}

struct MusicPlaylistPicker: View {
    private enum SortOrder: String, CaseIterable, Identifiable {
        case name, newest, recentlyUpdated
        var id: String { rawValue }
        var title: String {
            switch self { case .name: "名称"; case .newest: "最近创建"; case .recentlyUpdated: "最近添加歌曲" }
        }
    }
    let selection: MusicPlaylistSelection
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @Environment(\.systemAppColorScheme) private var systemColorScheme
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @AppStorage("playlistDestinationSort") private var sortRaw = SortOrder.name.rawValue
    @State private var query = ""
    @State private var selectedIDs = Set<UUID>()
    @State private var selectingMultiple = false
    @State private var creating = false
    @State private var createdPlaylist: LibraryPlaylistValue?
    @State private var working = false
    @State private var error: String?
    @State private var duplicateTargets: [LibraryPlaylistValue] = []
    @State private var showsDuplicates = false
    @State private var completed: [UUID: LibraryCollectionStore.PlaylistAdditionOutcome.Destination] = [:]

    private var available: [LibraryPlaylistValue] {
        snapshot.playlistsByName.filter { $0.canAddTracks && !$0.isSystemCollection && $0.localID != selection.excludingPlaylistID }
    }
    private var visible: [LibraryPlaylistValue] {
        let sort = SortOrder(rawValue: sortRaw) ?? .name
        let dates = sort == .recentlyUpdated ? Dictionary(grouping: snapshot.entries, by: \.playlistID)
            .mapValues { $0.map(\.addedAt).max() ?? .distantPast } : [:]
        return available.filter { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.name.localizedStandardContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .sorted { lhs, rhs in
                if sort != .name {
                    let a = sort == .newest ? lhs.createdAt : dates[lhs.localID] ?? lhs.createdAt
                    let b = sort == .newest ? rhs.createdAt : dates[rhs.localID] ?? rhs.createdAt
                    if a != b { return a > b }
                }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.localID.uuidString < rhs.localID.uuidString : order == .orderedAscending
            }
    }
    private var navigationTitle: String {
        selectingMultiple && !selectedIDs.isEmpty ? "添加到 \(selectedIDs.count) 个播放列表" : "添加到播放列表"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("所有播放列表") {
                    ForEach(visible) { playlist in playlistRow(playlist) }
                }
            }
            .listStyle(.plain)
            .overlay {
                if available.isEmpty { ContentUnavailableView("还没有可添加的播放列表", systemImage: "music.note.list", description: Text("点左下角加号新建播放列表。")) }
                else if visible.isEmpty { ContentUnavailableView.search(text: query) }
            }
#if os(iOS)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "在播放列表中查找")
            .searchPresentationToolbarBehavior(.avoidHidingContent)
#else
            .searchable(text: $query, prompt: "在播放列表中查找")
#endif
            .navigationTitle(navigationTitle)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark", action: finish).disabled(working)
                }
                ToolbarItem(placement: .primaryAction) {
                    if selectingMultiple {
                        Button("确认添加", systemImage: "checkmark") { requestAdd(to: available.filter { selectedIDs.contains($0.localID) }) }
                            .disabled(working || selectedIDs.isEmpty)
                            .accessibilityIdentifier("playlist-destination-confirm")
                    } else {
                        Menu {
                            Picker("排序", selection: $sortRaw) {
                                ForEach(SortOrder.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                        } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
                        .disabled(working)
                    }
                }
#if os(iOS)
                ToolbarItem(placement: .bottomBar) { newPlaylistButton }
                ToolbarItem(placement: .bottomBar) { Spacer() }
                ToolbarItem(placement: .bottomBar) { multipleSelectionButton }
#else
                ToolbarItem(placement: .automatic) { newPlaylistButton }
                ToolbarItem(placement: .automatic) { multipleSelectionButton }
#endif
            }
            .overlay {
                if working { ProgressView("正在添加…").padding(20).background(.regularMaterial, in: .rect(cornerRadius: 16)) }
            }
        }
        .environment(\.colorScheme, appTheme == .northern ? .dark : systemColorScheme ?? .light)
        .preferredColorScheme(appTheme == .northern ? .dark : systemColorScheme)
        .tint(appTheme.accentText(in: appTheme == .northern ? .dark : systemColorScheme ?? .light))
        .interactiveDismissDisabled(working)
        .onDisappear { publishCompletedAdditions() }
        .sheet(isPresented: $creating, onDismiss: {
            guard let playlist = createdPlaylist else { return }; createdPlaylist = nil
            if selectingMultiple { selectedIDs.insert(playlist.localID) }
            else { requestAdd(to: [playlist]) }
        }) {
            CreateLocalPlaylistSheet { createdPlaylist = $0 }
        }
        .alert("部分播放列表未能添加", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
        .alert("部分歌曲已在播放列表中。", isPresented: $showsDuplicates) {
            if duplicateTargets.contains(where: { $0.ownership == .local }) {
                Button("再次添加") { add(to: duplicateTargets, allowingDuplicates: true) }
            } else {
                Button("取消", role: .cancel) { duplicateTargets = [] }
            }
            Button("跳过") { add(to: duplicateTargets, allowingDuplicates: false) }
                .keyboardShortcut(.defaultAction)
        } message: {
            if duplicateTargets.contains(where: { $0.ownership == .account }) {
                Text("跳过将只添加缺少的歌曲。渠道歌单暂不支持重复条目，会跳过已有歌曲。")
            }
        }
#if os(macOS)
        .frame(minWidth: 440, minHeight: 480)
#endif
    }

    private var newPlaylistButton: some View {
        Button("新建播放列表", systemImage: "plus") { creating = true }
            .disabled(working).accessibilityIdentifier("playlist-destination-create")
    }
    private var multipleSelectionButton: some View {
        Button(selectingMultiple ? "退出多选" : "多选", systemImage: selectingMultiple ? "xmark" : "checklist") {
            selectingMultiple.toggle(); selectedIDs = []
        }.disabled(working).accessibilityIdentifier("playlist-destination-multiple")
    }
    private func playlistRow(_ playlist: LibraryPlaylistValue) -> some View {
        let accepted = selection.tracks.filter { playlist.accepts($0) }
        let count = accepted.filter { LibraryCollectionStore.contains($0, in: playlist, snapshot: snapshot) }.count
        let selected = selectedIDs.contains(playlist.localID)
        return Button {
            if selectingMultiple {
                if !selectedIDs.insert(playlist.localID).inserted { selectedIDs.remove(playlist.localID) }
            } else { requestAdd(to: [playlist]) }
        } label: {
            HStack(spacing: 12) {
                if selectingMultiple {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22)).foregroundStyle(selected ? Color.accentColor : Color.secondary)
                }
                ArtworkView(seed: playlist.localID.uuidString, url: playlist.resolvedArtworkURL, targetSize: 52)
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.name).foregroundStyle(.primary)
                    if count > 0 {
                        Text(count == accepted.count ? "\(accepted.count == 1 ? "歌曲" : "所选歌曲")已在播放列表中" : "已有 \(count) / \(accepted.count) 首歌曲")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if accepted.count < selection.tracks.count {
                        Text("仅支持\(playlist.source.displayName)的歌曲").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? Color.primary.opacity(0.08) : Color.clear)
        .disabled(working || accepted.isEmpty)
        .accessibilityLabel(playlist.name)
        .accessibilityValue(selectingMultiple ? (selected ? "已选择" : "未选择") : count == accepted.count ? "歌曲已在播放列表中" : "添加到此播放列表")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func requestAdd(to playlists: [LibraryPlaylistValue]) {
        guard !working else { return }
        let duplicates = playlists.contains { playlist in
            selection.tracks.contains { playlist.accepts($0) && LibraryCollectionStore.contains($0, in: playlist, snapshot: snapshot) }
        }
        if duplicates { duplicateTargets = playlists; showsDuplicates = true }
        else { add(to: playlists) }
    }
    private func add(to playlists: [LibraryPlaylistValue], allowingDuplicates: Bool = false) {
        guard !working, !playlists.isEmpty else { return }; working = true
        Task { @MainActor in
            let result = await library.addToPlaylists(selection.tracks, destinations: playlists, in: context, allowingDuplicates: allowingDuplicates)
            for destination in result.destinations {
                var counts = completed[destination.playlist.localID]?.addedTrackCounts ?? [:]
                counts.merge(destination.addedTrackCounts, uniquingKeysWith: +)
                completed[destination.playlist.localID] = .init(playlist: destination.playlist, addedTrackCounts: counts)
            }
            working = false
            if result.failures.isEmpty { finish() }
            else {
                selectedIDs = Set(result.failures.map(\.playlistID)); selectingMultiple = true
                error = result.failures.map { "\($0.title)：\($0.message)" }.joined(separator: "\n")
            }
        }
    }
    private func finish() {
        publishCompletedAdditions()
        dismiss()
    }
    private func publishCompletedAdditions() {
        if !completed.isEmpty {
            let result = MusicPlaylistAdditionFeedback(destinations: completed.values.sorted { $0.playlist.name < $1.playlist.name })
            NotificationCenter.default.post(name: .musicPlaylistAdded, object: result)
            completed = [:]
        }
    }
}
