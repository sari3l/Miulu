import SwiftData
import SwiftUI

enum BestSearchResult: Identifiable {
    case artist(MusicArtistSnapshot)
    case track(MusicTrackSnapshot)
    case album(MusicAlbumSnapshot)

    var id: String {
        switch self {
        case .artist(let artist):
            "artist:\(String(describing: artist.id))"
        case .track(let track):
            "track:\(track.id)"
        case .album(let album):
            "album:\(String(describing: album.id))"
        }
    }

    func relevance(to query: String) -> SearchTextRelevance {
        switch self {
        case .artist(let artist):
            SearchTextRelevance.evaluate(
                query: query,
                primaryFields: [],
                secondaryFields: [artist.name]
            )
        case .track(let track):
            SearchTextRelevance.evaluate(
                query: query,
                primaryFields: [track.title],
                secondaryFields: track.artists + [track.album]
            )
        case .album(let album):
            SearchTextRelevance.evaluate(
                query: query,
                primaryFields: [album.title],
                secondaryFields: album.artistNames
            )
        }
    }
}

struct BestSearchResultCard: View {
    private enum FocusedControl: Hashable {
        case primary
        case playback
        case actions
    }

    let item: BestSearchResult
    let sourceTracks: [MusicTrackSnapshot]

    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.modelContext) private var modelContext
    @State private var isHovering = false
    @State private var isLoadingPlayback = false
    @State private var isShowingError = false
    @State private var errorMessage = ""
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            label
                .accessibilityHidden(true)

            mainControl
                .focused($focusedControl, equals: .primary)

            if supportsPlayback {
                artworkPlaybackButton
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .leading
                    )
                    .padding(.leading, 12)
            }

            actionsMenuButton
                .padding(8)
        }
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
        .contentShape(.rect(cornerRadius: 10))
        .onHover { isHovering = $0 }
        .contextMenu { menuActions }
        .buttonStyle(.plain)
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private var mainControl: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: Route.catalogArtist(artist)) {
                mainControlHitArea
            }
            .accessibilityLabel("查看艺人\(artist.name)")
            .accessibilityHint("打开艺人详情")
        case .track:
            Button(action: playbackAction) {
                mainControlHitArea
            }
            .accessibilityLabel(playbackAccessibilityLabel)
            .accessibilityValue(playbackAccessibilityValue)
            .accessibilityHint(isCurrent ? "切换播放状态" : "播放歌曲")
        case .album(let album):
            NavigationLink(value: Route.catalogAlbum(album)) {
                mainControlHitArea
            }
            .accessibilityLabel("查看专辑\(album.title)")
            .accessibilityHint("打开专辑详情")
        }
    }

    private var mainControlHitArea: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
            .contentShape(.rect(cornerRadius: 10))
    }

    private var label: some View {
        HStack(spacing: 12) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 24)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78)
        .background(.quaternary.opacity(0.7), in: .rect(cornerRadius: 10))
    }

    @ViewBuilder
    private var artwork: some View {
        switch item {
        case .artist(let artist):
            ArtworkView(
                seed: String(describing: artist.id),
                url: artist.artworkURL,
                cornerRadius: 26,
                targetSize: 52
            )
            .frame(width: 52, height: 52)
        case .track(let track):
            ArtworkView(
                seed: track.id,
                url: track.artworkReference,
                cornerRadius: 0,
                targetSize: 52
            )
            .frame(width: 52, height: 52)
            .overlay { playbackArtworkOverlay }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 6))
        case .album(let album):
            ArtworkView(
                seed: String(describing: album.id),
                url: album.artworkURL,
                cornerRadius: 0,
                targetSize: 52
            )
            .frame(width: 52, height: 52)
            .overlay { playbackArtworkOverlay }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 6))
        }
    }

    private var playbackArtworkOverlay: some View {
        ZStack {
            if isCurrent || showsControls {
                Color.black.opacity(showsControls ? 0.38 : 0.24)
            }

            if isCurrent, !showsControls {
                BestResultPlaybackIndicator(isPlaying: player.isPlaying)
                    .foregroundStyle(.white)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .bottom
                    )
                    .padding(.bottom, 5)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .animation(.easeInOut(duration: 0.14), value: player.isPlaying)
    }

    private var artworkPlaybackButton: some View {
        Button(action: playbackAction) {
            Group {
                if isLoadingPlayback {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(
                        systemName: isCurrent && player.isPlaying
                            ? "pause.fill"
                            : "play.fill"
                    )
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                }
            }
            .frame(width: 52, height: 52)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .focused($focusedControl, equals: .playback)
        .opacity(showsControls ? (canPlay ? 1 : 0.42) : 0)
        .allowsHitTesting(showsControls)
        .disabled(!canPlay || isLoadingPlayback)
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .accessibilityLabel(playbackAccessibilityLabel)
        .accessibilityValue(playbackAccessibilityValue)
        .accessibilityHint(isCurrent ? "切换播放状态" : "开始播放")
    }

    private var actionsMenuButton: some View {
        Menu {
            menuActions
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($focusedControl, equals: .actions)
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(.easeInOut(duration: 0.14), value: showsControls)
        .help("更多\(title)操作")
        .accessibilityLabel("更多操作")
        .accessibilityValue(title)
        .accessibilityHint("显示可用操作")
    }

    @ViewBuilder
    private var menuActions: some View {
        switch item {
        case .artist(let artist):
            NavigationLink(value: Route.catalogArtist(artist)) {
                Label("查看艺人", systemImage: "person")
            }
        case .track(let track):
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
                )
            }

            Button {
                playNext(track)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }

        case .album(let album):
            Button(action: playbackAction) {
                Label(
                    isCurrent && player.isPlaying ? "暂停" : "播放",
                    systemImage: isCurrent && player.isPlaying ? "pause.fill" : "play.fill"
                )
            }
            .disabled(!canPlay || isLoadingPlayback)

            Button {
                Task { await play(album, shuffled: true) }
            } label: {
                Label("随机播放", systemImage: "shuffle")
            }
            .disabled(!canPlay || isLoadingPlayback)

            NavigationLink(value: Route.catalogAlbum(album)) {
                Label("查看专辑", systemImage: "square.stack")
            }
        }
    }

    private var title: String {
        switch item {
        case .artist(let artist): artist.name
        case .track(let track): track.title
        case .album(let album): album.title
        }
    }

    private var subtitle: String {
        switch item {
        case .artist:
            "艺人"
        case .track(let track):
            "歌曲 · \(track.artistName)"
        case .album(let album):
            "专辑 · \(album.artistNames.joined(separator: " / "))"
        }
    }

    private var supportsPlayback: Bool {
        if case .artist = item { return false }
        return true
    }

    private var showsControls: Bool {
        isHovering || focusedControl != nil
    }

    private var isCurrent: Bool {
        switch item {
        case .artist:
            false
        case .track(let track):
            player.currentTrack?.source == track.source
                && player.currentTrack?.playbackID == track.playbackID
        case .album(let album):
            player.currentTrack?.source == album.source
                && player.currentTrack?.albumID == album.providerID
        }
    }

    private var canPlay: Bool {
        switch item {
        case .artist:
            false
        case .track:
            true
        case .album:
            true
        }
    }

    private var playbackAccessibilityLabel: String {
        isCurrent && player.isPlaying ? "暂停\(title)" : "播放\(title)"
    }

    private var playbackAccessibilityValue: String {
        guard isCurrent else { return "未播放" }
        return player.isPlaying ? "正在播放" : "已暂停"
    }

    private func playbackAction() {
        if isCurrent {
            if hasReachedEnd {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        switch item {
        case .artist:
            break
        case .track(let track):
            play(track)
        case .album(let album):
            Task { await play(album, shuffled: false) }
        }
    }

    private var hasReachedEnd: Bool {
        isCurrent && !player.isPlaying && player.progress >= 0.999
    }

    private func play(_ track: MusicTrackSnapshot) {
        do {
            let imported = try CatalogSearchImporter.track(from: track, in: modelContext)
            try modelContext.save()
            player.play(imported, context: modelContext)
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }

    private func playNext(_ track: MusicTrackSnapshot) {
        do {
            let imported = try CatalogSearchImporter.track(from: track, in: modelContext)
            try modelContext.save()
            player.playNext(imported, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    @MainActor
    private func play(_ album: MusicAlbumSnapshot, shuffled: Bool) async {
        guard !isLoadingPlayback else { return }
        isLoadingPlayback = true
        defer { isLoadingPlayback = false }

        let resolvedSnapshots: [MusicTrackSnapshot]
        do {
            resolvedSnapshots = try await CatalogAlbumTrackResolver.resolve(
                album: album,
                seedTracks: sourceTracks,
                search: search
            )
        } catch is CancellationError {
            return
        } catch {
            present(error)
            return
        }
        let snapshots = shuffled ? resolvedSnapshots.shuffled() : resolvedSnapshots
        guard !snapshots.isEmpty else {
            errorMessage = "当前音乐服务没有返回这张专辑的歌曲。"
            isShowingError = true
            return
        }

        do {
            let queue = try snapshots.map {
                try CatalogSearchImporter.track(from: $0, in: modelContext)
            }
            guard let first = queue.first else { return }
            try modelContext.save()
            player.play(first, in: queue, context: modelContext)
        } catch {
            modelContext.rollback()
            present(error)
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

private struct BestResultPlaybackIndicator: View {
    let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isPlaying, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 12)) { context in
                activeBars(phase: context.date.timeIntervalSinceReferenceDate)
            }
        } else if isPlaying {
            activeBars(phase: 0)
        } else {
            pausedDots
        }
    }

    private func activeBars(phase: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .frame(width: 3, height: activeBarHeight(index: index, phase: phase))
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private var pausedDots: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .frame(width: 3, height: index.isMultiple(of: 2) ? 3 : 5)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private func activeBarHeight(index: Int, phase: TimeInterval) -> CGFloat {
        if reduceMotion {
            return [9, 17, 13, 20][index]
        }
        let speed = 3.0 + (Double(index) * 0.45)
        let wave = (sin((phase * speed) + (Double(index) * 1.35)) + 1) / 2
        return 7 + (CGFloat(wave) * 14)
    }
}
