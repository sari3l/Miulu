import SwiftUI
import SwiftData

enum QueueInspectorPresentation: Equatable {
    case inspector
    case nowPlaying
}

private enum QueuePanelMode: Equatable {
    case autoplay
    case automix

    var title: String {
        switch self {
        case .autoplay: "自动连播"
        case .automix: "自动过渡"
        }
    }

    var subtitle: String {
        switch self {
        case .autoplay: "将播放类似歌曲"
        case .automix: "让歌曲之间自然衔接"
        }
    }

}

private struct QueuePanelModeIcon: View {
    let mode: QueuePanelMode

    var body: some View {
        switch mode {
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
    @Environment(PlayerController.self) private var player
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var selectedMode = QueuePanelMode.autoplay

    init(
        presentation: QueueInspectorPresentation = .inspector,
        topContentInset: CGFloat? = nil
    ) {
        self.presentation = presentation
        self.topContentInset = topContentInset
            ?? (presentation == .nowPlaying ? 16 : 10)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                modeControls
                modeDescription

                Divider()
                    .overlay(dividerColor)

                if player.sessionPlaybackHistory.isEmpty, player.upcoming.isEmpty {
                    ContentUnavailableView(
                        "自动连播队列为空",
                        systemImage: "infinity",
                        description: Text("播放歌曲后，相似歌曲会显示在这里。")
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 28)
                } else {
                    if !player.sessionPlaybackHistory.isEmpty {
                        sectionHeader("历史播放")

                        ForEach(player.sessionPlaybackHistory.reversed()) { event in
                            InspectorQueueRow(
                                track: event.track,
                                placement: .history,
                                playlists: playlists
                            )
                            rowDivider
                        }
                    }

                    if !player.upcoming.isEmpty {
                        if !player.sessionPlaybackHistory.isEmpty {
                            HStack(spacing: 8) {
                                Text("继续播放")
                                    .font(.headline)
                                Spacer(minLength: 0)
                                Button("清除", role: .destructive) {
                                    player.clearUpcoming()
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(appTheme.accentText(in: colorScheme))
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 34)

                            Divider()
                                .overlay(dividerColor)
                        }

                        ForEach(player.upcoming) { track in
                            InspectorQueueRow(
                                track: track,
                                placement: .upcoming,
                                playlists: playlists
                            )
                            rowDivider
                        }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(
            .bottom,
            16,
            for: .scrollContent
        )
        .background {
            panelBackground
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: 34)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(dividerColor)
            .padding(.leading, 62)
            .padding(.trailing, 16)
    }

    private var modeControls: some View {
        HStack(spacing: 8) {
            modeButton(.autoplay)
            modeButton(.automix)
        }
        .padding(.horizontal, 10)
        .padding(.top, topContentInset)
        .padding(.bottom, 12)
    }

    private func modeButton(_ mode: QueuePanelMode) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedMode = mode
            }
        } label: {
            HStack(spacing: 7) {
                QueuePanelModeIcon(mode: mode)
                if presentation == .nowPlaying {
                    Text(mode.title)
                        .font(.body.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(modeForegroundStyle)
        .background(modeBackgroundStyle, in: Capsule())
        .overlay {
            if selectedMode == mode {
                Capsule()
                    .strokeBorder(modeSelectionStroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(mode.title)
        .accessibilityValue(selectedMode == mode ? "已选择" : "未选择")
        .accessibilityAddTraits(selectedMode == mode ? .isSelected : [])
        .help(mode.title)
    }

    private var modeDescription: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                QueuePanelModeIcon(mode: selectedMode)
                Text(selectedMode.title)
            }
            .font(.title3.weight(.bold))
            Text(selectedMode.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .animation(.easeInOut(duration: 0.18), value: selectedMode)
    }

    private var modeBackgroundStyle: Color {
        switch presentation {
        case .inspector:
            appTheme.tint
        case .nowPlaying:
            .white.opacity(0.88)
        }
    }

    private var modeForegroundStyle: Color {
        presentation == .inspector ? .white : .black.opacity(0.88)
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
        switch presentation {
        case .inspector:
            Rectangle()
                .fill(.regularMaterial)
        case .nowPlaying:
            Color.black.opacity(0.08)
        }
    }
}

private enum InspectorQueuePlacement {
    case history
    case upcoming
}

private struct InspectorQueueRow: View {
    let track: Track
    let placement: InspectorQueuePlacement
    let playlists: [Playlist]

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
                        Text(track.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(trackDetail)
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
        .contextMenu { actionsMenu }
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

        if placement == .upcoming {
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

    private var addDestinations: [Playlist] {
        library.eligibleDestinations(for: track, playlists: playlists)
    }

    private func play() {
        switch placement {
        case .history:
            player.play(track, context: modelContext)
        case .upcoming:
            player.playFromCurrentQueue(track, context: modelContext)
        }
    }

    private func playNext() {
        player.playNext(track, context: modelContext)
    }

    private func toggleFavorite() {
        do {
            try library.toggleFavorite(track, in: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func add(to playlist: Playlist) {
        Task { @MainActor in
            do {
                try await library.add(track, to: playlist, in: modelContext)
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func removeFromQueue() {
        player.removeFromQueue(track)
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

