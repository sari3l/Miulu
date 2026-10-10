import SwiftUI
import SwiftData

enum QueueInspectorPresentation: Equatable {
    case inspector
    case nowPlaying
}

private enum QueuePanelMode: Equatable {
    case shuffle
    case repeatPlayback
    case autoplay
    case automix

    var title: String {
        switch self {
        case .shuffle: "随机播放"
        case .repeatPlayback: "循环播放"
        case .autoplay: "自动连播"
        case .automix: "自动过渡"
        }
    }

    var subtitle: String {
        switch self {
        case .shuffle: "随机播放队列中的歌曲"
        case .repeatPlayback: "循环播放当前列表或歌曲"
        case .autoplay: "将播放类似歌曲"
        case .automix: "让歌曲之间自然衔接"
        }
    }

}

private struct QueuePanelModeIcon: View {
    let mode: QueuePanelMode
    var repeatsOne = false

    var body: some View {
        switch mode {
        case .shuffle:
            Image(systemName: "shuffle")
                .font(.system(size: 18, weight: .semibold))
        case .repeatPlayback:
            Image(systemName: repeatsOne ? "repeat.1" : "repeat")
                .font(.system(size: 18, weight: .semibold))
        case .autoplay:
            Image(systemName: "infinity")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 22, height: 18)
        case .automix:
            HStack(spacing: -6) {
                Circle().strokeBorder(lineWidth: 2.8)
                Circle().strokeBorder(lineWidth: 2.8)
            }
            .frame(width: 22, height: 16)
            .compositingGroup()
        }
    }
}

struct QueueInspectorView: View {
    static let preferredInspectorWidth: CGFloat = 300

    let presentation: QueueInspectorPresentation
    let topContentInset: CGFloat

    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerController.self) private var player
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var idleScrollTrigger = 0
    @State private var isUserScrolling = false
    @State private var upcomingRowHeight: CGFloat = 48
    @State private var upcomingHeaderHeight: CGFloat = 0
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlistsByName }

    init(
        presentation: QueueInspectorPresentation = .inspector,
        topContentInset: CGFloat? = nil
    ) {
        self.presentation = presentation
        self.topContentInset = topContentInset
            ?? (presentation == .nowPlaying ? 16 : 10)
    }

    var body: some View {
        VStack(spacing: 0) {
            modeControls

#if !os(iOS)
            Divider().overlay(dividerColor)
#endif

            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: pinnedHeaders) {
                            if !hasVisibleSections {
                                ContentUnavailableView(
                                    "播放队列为空",
                                    systemImage: "music.note.list",
                                    description: Text("从歌曲列表中选择一首歌曲开始播放。")
                                )
                                .padding(.horizontal, 16)
                                .padding(.vertical, 28)
                            }

                            if !player.sessionPlaybackHistory.isEmpty {
                                Section {
                                    ForEach(player.sessionPlaybackHistory) { event in
                                        queueRow(event.track, placement: .history)
                                    }
                                } header: {
                                    sectionHeader("历史播放") {
                                        player.clearPlaybackHistory()
                                    }
                                }
                            }

                            if !player.upcoming.isEmpty {
                                Section {
                                    ForEach(player.upcoming) { track in
                                        queueRow(track, placement: .upcoming)
                                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                                upcomingRowHeight = $0
                                            }
                                    }
                                } header: {
                                    sectionHeader(
                                        "继续播放",
                                        subtitle: "来自：\(player.queueOriginTitle)"
                                    ) {
                                        player.clearUpcoming()
                                    }
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                        upcomingHeaderHeight = $0
                                    }
                                }
                                .id(QueueScrollTarget.upcoming)
                            }

                            if player.isAutoplayEnabled {
                                Section {
                                    autoplayContent
                                } header: {
                                    sectionHeader(
                                        QueuePanelMode.autoplay.title,
                                        subtitle: QueuePanelMode.autoplay.subtitle
                                    )
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .contentMargins(.horizontal, 0, for: .scrollContent)
                    // Leave enough room to hide history even with only one upcoming song.
                    .contentMargins(
                        .bottom,
                        player.upcoming.isEmpty ? 16 : max(
                            16, geometry.size.height
                                - CGFloat(player.upcoming.count) * upcomingRowHeight
                                - upcomingHeaderHeight
                        ),
                        for: .scrollContent
                    )
                    .onScrollPhaseChange { _, phase in
                        switch phase {
                        case .tracking, .interacting, .decelerating:
                            isUserScrolling = true
                            idleScrollTrigger &+= 1
                        case .idle:
                            if isUserScrolling {
                                isUserScrolling = false
                                idleScrollTrigger &+= 1
                            }
                        case .animating:
                            break
                        }
                    }
                    .onChange(of: player.upcoming.first?.localID) { _, _ in
                        idleScrollTrigger &+= 1
                    }
                    .task(id: idleScrollTrigger) {
                        await scrollToUpcomingAfterIdle(using: proxy)
                    }
                }
            }
        }
        .simultaneousGesture(TapGesture().onEnded {
            idleScrollTrigger &+= 1
        })
        .onContinuousHover { phase in
            if case .active = phase {
                idleScrollTrigger &+= 1
            }
        }
        .background {
            panelBackground
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private nonisolated enum QueueScrollTarget: Hashable {
        case upcoming
    }

    @MainActor
    private func scrollToUpcomingAfterIdle(using proxy: ScrollViewProxy) async {
        let trigger = idleScrollTrigger
        guard !isUserScrolling else { return }
        do {
            try await Task.sleep(for: .seconds(3))
        } catch {
            return
        }
        // Read the live queue after waiting; playback may have advanced meanwhile.
        guard !Task.isCancelled,
              trigger == idleScrollTrigger,
              !isUserScrolling,
              !player.upcoming.isEmpty else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.48, extraBounce: 0)) {
            proxy.scrollTo(QueueScrollTarget.upcoming, anchor: .top)
        }
    }

    private var hasVisibleSections: Bool {
        !player.sessionPlaybackHistory.isEmpty
            || !player.upcoming.isEmpty
            || player.isAutoplayEnabled
    }

    private func queueRow(
        _ track: Track,
        placement: InspectorQueuePlacement
    ) -> some View {
        VStack(spacing: 0) {
            InspectorQueueRow(
                track: track,
                placement: placement,
                playlists: playlists
            )
            rowDivider
        }
    }

    @ViewBuilder
    private var autoplayContent: some View {
        if player.isLoadingAutoplay {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在加载推荐歌曲…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        } else if player.autoplayQueue.isEmpty {
            VStack(spacing: 8) {
                Text(player.autoplayErrorMessage ?? "暂时没有可推荐的歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("重新加载") {
                    player.retryAutoplay(context: modelContext, accounts: accounts)
                }
                .buttonStyle(.plain)
                .foregroundStyle(appTheme.accentText(in: colorScheme))
            }
            .frame(maxWidth: .infinity, minHeight: 84)
            .padding(.horizontal, 16)
        } else {
            ForEach(player.autoplayQueue) { track in
                queueRow(track, placement: .autoplay)
            }
        }
    }

    private func sectionHeader(
        _ title: String,
        subtitle: String? = nil,
        clear: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if let clear {
                    Button("清除", role: .destructive, action: clear)
                        .buttonStyle(.plain)
                        .foregroundStyle(appTheme.accentText(in: colorScheme))
                }
            }

            if let subtitle {
                Text(MusicDisplayText.simplified(subtitle))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .textCase(nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { panelBackground }
        .zIndex(1)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(dividerColor)
            .padding(.leading, 62)
            .padding(.trailing, 16)
    }

    private var modeControls: some View {
        HStack(spacing: 8) {
#if os(iOS)
            modeButton(.shuffle)
            modeButton(.repeatPlayback)
#endif
            modeButton(.autoplay)
            modeButton(.automix)
        }
        .padding(.horizontal, 10)
        .padding(.top, topContentInset)
        .padding(.bottom, 12)
    }

    private func modeButton(_ mode: QueuePanelMode) -> some View {
        let isEnabled = isModeEnabled(mode)

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                switch mode {
                case .shuffle:
                    player.isShuffled.toggle()
                case .repeatPlayback:
                    player.cycleRepeat()
                case .autoplay:
                    player.setAutoplayEnabled(
                        !isEnabled,
                        context: modelContext,
                        accounts: accounts
                    )
                case .automix:
                    player.toggleAutomix()
                }
            }
        } label: {
            HStack(spacing: 7) {
                QueuePanelModeIcon(mode: mode, repeatsOne: player.repeatMode == .one)
#if !os(iOS)
                if presentation == .nowPlaying {
                    Text(mode.title)
                        .font(.body.weight(.semibold))
                }
#endif
            }
            .frame(maxWidth: .infinity)
            .frame(height: modeControlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(modeForegroundStyle(isEnabled: isEnabled))
        .background(modeBackgroundStyle(isEnabled: isEnabled), in: Capsule())
        .overlay {
            if isEnabled {
                Capsule()
                    .strokeBorder(modeSelectionStroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(mode.title)
        .accessibilityValue(mode == .repeatPlayback ? repeatDescription : isEnabled ? "已开启" : "已关闭")
        .accessibilityAddTraits(isEnabled ? .isSelected : [])
        .help(mode.title)
#if os(iOS)
        .disabled(player.currentTrack == nil)
        .opacity(player.currentTrack == nil ? 0.45 : 1)
#endif
    }

    private func isModeEnabled(_ mode: QueuePanelMode) -> Bool {
        switch mode {
        case .shuffle: player.isShuffled
        case .repeatPlayback: player.repeatMode != .off
        case .autoplay: player.isAutoplayEnabled
        case .automix: player.isAutomixEnabled
        }
    }

    private var repeatDescription: String {
        switch player.repeatMode {
        case .off: "已关闭"
        case .all: "列表循环"
        case .one: "单曲循环"
        }
    }

    private var modeControlHeight: CGFloat {
#if os(iOS)
        44
#else
        36
#endif
    }

    private var pinnedHeaders: PinnedScrollableViews {
#if os(iOS)
        []
#else
        [.sectionHeaders]
#endif
    }

    private func modeBackgroundStyle(isEnabled: Bool) -> Color {
        if isEnabled {
            switch presentation {
            case .inspector: appTheme.tint
            case .nowPlaying: .white.opacity(0.88)
            }
        } else {
            switch presentation {
            case .inspector: .primary.opacity(0.08)
            case .nowPlaying: .white.opacity(0.12)
            }
        }
    }

    private func modeForegroundStyle(isEnabled: Bool) -> Color {
        if isEnabled {
            return presentation == .inspector ? .white : .black.opacity(0.88)
        }
        return presentation == .inspector ? .primary : .white.opacity(0.78)
    }

    private var modeSelectionStroke: Color {
        presentation == .inspector
            ? .white.opacity(0.34)
            : .white.opacity(0.58)
    }

    private var dividerColor: Color {
        .primary.opacity(presentation == .inspector ? 0.12 : 0.16)
    }

    @ViewBuilder
    private var panelBackground: some View {
#if os(iOS)
        Color.clear
#else
        switch presentation {
        case .inspector:
            Rectangle()
                .fill(.regularMaterial)
        case .nowPlaying:
            Color.black.opacity(0.08)
        }
#endif
    }
}

private enum InspectorQueuePlacement {
    case history
    case upcoming
    case autoplay
}

private struct InspectorQueueRow: View {
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    let track: Track
    let placement: InspectorQueuePlacement
    let playlists: [LibraryPlaylistValue]

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    ArtworkView(
                        seed: track.coverSeed,
                        url: track.coverURL,
                        cornerRadius: 5,
                        showsNote: false,
                        targetSize: 34
                    )
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(MusicDisplayText.simplified(track.name))
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(MusicDisplayText.simplified(trackDetail))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                actionsMenu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 28, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多歌曲操作")
            .accessibilityLabel("\(track.name)的更多歌曲操作")
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .unhighlightedContextMenu { actionsMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var actionsMenu: some View {
        Button(action: play) {
            Label("播放", systemImage: "play.fill")
        }

        Button(action: playNext) {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button(action: toggleFavorite) {
            Label(
                track.isFavorite ? "取消喜欢" : "喜欢",
                systemImage: track.isFavorite ? "heart.slash" : "heart"
            )
        }

        Menu {
            if addDestinations.isEmpty {
                Text("没有可添加的歌单")
                    .disabled(true)
            } else {
                ForEach(addDestinations) { playlist in
                    Button(playlist.name) {
                        add(to: playlist)
                    }
                }
            }
        } label: {
            Label("添加到", systemImage: "text.badge.plus")
        }

        if placement != .history {
            Divider()
            Button(role: .destructive, action: removeFromQueue) {
                Label("从队列中移除", systemImage: "xmark")
            }
        }
    }

    private var trackDetail: String {
        let artist = track.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.albumName.trimmingCharacters(in: .whitespacesAndNewlines)

        switch (artist.isEmpty, album.isEmpty) {
        case (false, false): return "\(artist) — \(album)"
        case (false, true): return artist
        case (true, false): return album
        case (true, true): return "未知艺人"
        }
    }

    private var addDestinations: [LibraryPlaylistValue] {
        library.eligibleDestinations(for: track, playlists: playlists, snapshot: libraryRead)
    }

    private func play() {
        switch placement {
        case .history:
            player.play(track, context: modelContext)
        case .upcoming:
            player.playFromCurrentQueue(track, context: modelContext)
        case .autoplay:
            player.playFromAutoplayQueue(track, context: modelContext)
        }
    }

    private func playNext() {
        player.playNext(track, context: modelContext)
    }

    private func toggleFavorite() {
        Task { @MainActor in
            do {
                try await library.toggleFavorite(track, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func add(to playlist: LibraryPlaylistValue) {
        Task { @MainActor in
            do {
                try await library.add(track, to: playlist, in: modelContext)
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func removeFromQueue() {
        switch placement {
        case .history:
            break
        case .upcoming:
            player.removeFromQueue(track)
        case .autoplay:
            player.removeFromAutoplayQueue(track)
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
