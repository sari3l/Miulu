import SwiftUI
import SwiftData

enum ElkGlassShape {
    case capsule
    case circle
    case rounded(CGFloat)
}

extension View {
    @ViewBuilder
    func elkGlass(_ shape: ElkGlassShape = .capsule) -> some View {
        switch shape {
        case .capsule:
            glassEffect(.regular.interactive(), in: .capsule)
        case .circle:
            glassEffect(.regular.interactive(), in: .circle)
        case .rounded(let radius):
            glassEffect(.regular.interactive(), in: .rect(cornerRadius: radius))
        }
    }
}

struct ArtworkView: View {
    var seed: String
    var url: String? = nil
    var hexColors: [ColorHex] = []
    var cornerRadius: CGFloat = 8
    var showsNote: Bool = true
    var fallbackSystemImage: String? = nil
    var targetSize: CGFloat = 160

    @Environment(\.displayScale) private var displayScale
    @State private var loadedArtwork: LoadedArtwork?

    private var imageRequest: ArtworkImageRequest? {
        guard let url else { return nil }
        return ArtworkImageRequest(
            reference: url,
            targetSize: targetSize,
            displayScale: displayScale
        )
    }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.clear)
            .overlay {
                if let imageRequest {
                    if let image = displayedImage(for: imageRequest) {
                        artworkImage(image)
                    } else if let fallbackSystemImage {
                        fallback(systemImage: fallbackSystemImage)
                    } else {
                        palette
                    }
                } else if let fallbackSystemImage {
                    fallback(systemImage: fallbackSystemImage)
                } else {
                    palette
                }
            }
            .overlay {
                if url == nil && fallbackSystemImage == nil && showsNote {
                    Image(systemName: "music.note")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: imageRequest?.cacheKey) {
                guard let imageRequest else { return }
                await loadArtwork(for: imageRequest)
            }
    }

    private func fallback(systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func displayedImage(for request: ArtworkImageRequest) -> CGImage? {
        if let loadedArtwork,
           loadedArtwork.cacheKey == request.cacheKey {
            return loadedArtwork.image
        }
        return ArtworkImagePipeline.shared.cachedImage(for: request)
    }

    private func artworkImage(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1, orientation: .up)
            .resizable()
            .scaledToFill()
    }

    private func loadArtwork(for request: ArtworkImageRequest) async {
        if let cached = ArtworkImagePipeline.shared.cachedImage(for: request) {
            loadedArtwork = LoadedArtwork(cacheKey: request.cacheKey, image: cached)
            return
        }

        do {
            let data: Data
            if let pyncmdRequest = PyncmdArtworkRequest(reference: request.reference) {
                data = try await PyncmdArtworkCache.shared.data(for: pyncmdRequest)
            } else {
                guard let remoteURL = URL(string: request.reference) else { return }
                data = try await RemoteArtworkCache.shared.data(for: remoteURL)
            }
            try Task.checkCancellation()
            guard let image = await ArtworkImagePipeline.shared.image(
                data: data,
                for: request
            ) else {
                return
            }
            try Task.checkCancellation()
            loadedArtwork = LoadedArtwork(
                cacheKey: request.cacheKey,
                image: image
            )
        } catch {
            // The configured placeholder is the intentional loading and error fallback.
        }
    }

    private var palette: some View {
        let colors = resolvedColors
        return MeshGradient(
            width: 2,
            height: 2,
            points: [
                .init(0, 0), .init(1, 0),
                .init(0, 1), .init(1, 1),
            ],
            colors: colors
        )
    }

    private var resolvedColors: [Color] {
        let parsed = hexColors.map { Color(hex: $0.hex) }
        if parsed.count >= 4 { return Array(parsed.prefix(4)) }
        return ArtworkPalette.colors(from: seed)
    }
}

private struct LoadedArtwork {
    let cacheKey: String
    let image: CGImage
}

struct CachedRemoteImage<Placeholder: View>: View {
    let url: URL?
    var targetSize: CGFloat = 160
    private let placeholder: Placeholder

    @Environment(\.displayScale) private var displayScale
    @State private var loadedArtwork: LoadedArtwork?

    init(
        url: URL?,
        targetSize: CGFloat = 160,
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.url = url
        self.targetSize = targetSize
        self.placeholder = placeholder()
    }

    private var imageRequest: ArtworkImageRequest? {
        guard let url else { return nil }
        return ArtworkImageRequest(
            reference: url.absoluteString,
            targetSize: targetSize,
            displayScale: displayScale
        )
    }

    var body: some View {
        Group {
            if let imageRequest,
               let image = displayedImage(for: imageRequest) {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: imageRequest?.cacheKey) {
            guard let imageRequest else { return }
            await loadImage(for: imageRequest)
        }
    }

    private func displayedImage(for request: ArtworkImageRequest) -> CGImage? {
        if let loadedArtwork,
           loadedArtwork.cacheKey == request.cacheKey {
            return loadedArtwork.image
        }
        return ArtworkImagePipeline.shared.cachedImage(for: request)
    }

    private func loadImage(for request: ArtworkImageRequest) async {
        if let cached = ArtworkImagePipeline.shared.cachedImage(for: request) {
            loadedArtwork = LoadedArtwork(cacheKey: request.cacheKey, image: cached)
            return
        }

        do {
            guard let url = URL(string: request.reference) else { return }
            let data = try await RemoteArtworkCache.shared.data(for: url)
            try Task.checkCancellation()
            guard let image = await ArtworkImagePipeline.shared.image(
                data: data,
                for: request
            ) else {
                return
            }
            try Task.checkCancellation()
            loadedArtwork = LoadedArtwork(cacheKey: request.cacheKey, image: image)
        } catch {
            // The caller-provided placeholder is also the intentional error state.
        }
    }
}

enum ArtworkPalette {
    static func colors(from seed: String) -> [Color] {
        var hash: UInt64 = 5381
        for byte in seed.utf8 {
            hash = hash &* 33 &+ UInt64(byte)
        }
        let h1 = Double(hash % 360) / 360
        let h2 = Double((hash / 360) % 360) / 360
        let h3 = Double((hash / 129_600) % 360) / 360
        let h4 = (h1 + 0.18).truncatingRemainder(dividingBy: 1)
        return [
            Color(hue: h1, saturation: 0.72, brightness: 0.96),
            Color(hue: h2, saturation: 0.68, brightness: 0.62),
            Color(hue: h3, saturation: 0.55, brightness: 0.88),
            Color(hue: h4, saturation: 0.78, brightness: 0.48),
        ]
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        default:
            r = 0.9; g = 0.2; b = 0.4
        }
        self.init(red: r, green: g, blue: b)
    }
}

struct CategoryCard: View {
    let genre: Genre

    var body: some View {
        ArtworkView(seed: genre.artworkSeed, hexColors: genre.colors, cornerRadius: 14, showsNote: false)
            .aspectRatio(1.7, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                Text(genre.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                    .padding(14)
            }
    }
}

struct MediaCard: View {
    let title: String
    let subtitle: String
    let seed: String
    var url: String? = nil
    var size: CGFloat = 160

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(seed: seed, url: url, cornerRadius: 8, targetSize: size)
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: size, alignment: .leading)
    }
}

struct TrackMetadataRow: View {
    let artworkSeed: String
    let artworkURL: String?
    let name: String
    let artistName: String
    let albumName: String
    let duration: TimeInterval
    let isFavorite: Bool
    let isCurrent: Bool
    var index: Int? = nil
    var sourceName: String? = nil
    let accessibilitySourceName: String
    let play: () -> Void
    let toggleFavorite: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: play) {
                HStack(spacing: 12) {
                    if let index {
                        Text("\(index)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 24, alignment: .trailing)
                            .accessibilityHidden(true)
                    }

                    ArtworkView(
                        seed: artworkSeed,
                        url: artworkURL,
                        cornerRadius: 5,
                        showsNote: false,
                        targetSize: 46
                    )
                    .frame(width: 46, height: 46)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(name)
                                .foregroundStyle(isCurrent ? Color.pink : .primary)
                                .lineLimit(1)

                            if let sourceName {
                                Text(sourceName)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                                    .fixedSize()
                            }
                        }

                        Text(artistName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(2)
                }
                .padding(.trailing, 12)
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("播放歌曲")

            Button(action: toggleFavorite) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.subheadline)
                    .foregroundStyle(isFavorite ? Color.pink : .secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isFavorite ? "取消喜欢" : "喜欢")
            .accessibilityValue(name)

            Button(action: play) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        Text(albumName.isEmpty ? "未知专辑" : albumName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(minWidth: 88, idealWidth: 170, maxWidth: 220, alignment: .leading)

                        durationLabel
                    }

                    durationLabel
                }
                .padding(.leading, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(0)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var accessibilityLabel: String {
        let album = albumName.isEmpty ? "未知专辑" : albumName
        let durationText = duration > 0 ? duration.mmss : "未知时长"
        let favorite = isFavorite ? "已喜欢" : "未喜欢"
        let position = index.map { "第\($0)首，" } ?? ""
        return "\(position)\(name)，\(artistName)，专辑\(album)，时长\(durationText)，\(favorite)，来源\(accessibilitySourceName)"
    }

    private var durationLabel: some View {
        Text(duration > 0 ? duration.mmss : "—")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 40, alignment: .trailing)
    }
}

struct PlaylistTrackLayout: Equatable {
    enum Content: Equatable {
        case favorites
        case regular
    }

    let content: Content
    let ownership: PlaylistOwnership

    init(playlist: Playlist) {
        content = playlist.kind == .favorites ? .favorites : .regular
        ownership = playlist.ownership
    }

    var showsAlbumColumn: Bool { content == .regular }
    var showsSourceColumn: Bool { ownership == .local }
    var usesAlbumSubtitle: Bool { content == .favorites }
}

private enum PlaylistTrackColumnMetrics {
    static let favoriteWidth: CGFloat = 24
    static let artworkSize: CGFloat = 46
    static let artistMinWidth: CGFloat = 90
    static let artistIdealWidth: CGFloat = 140
    static let artistMaxWidth: CGFloat = 180
    static let albumMinWidth: CGFloat = 100
    static let albumIdealWidth: CGFloat = 165
    static let albumMaxWidth: CGFloat = 220
    static let sourceWidth: CGFloat = 80
    static let durationWidth: CGFloat = 46
    static let actionsWidth: CGFloat = 28
    static let spacing: CGFloat = 12
}

struct PlaylistTrackColumnHeader: View {
    let layout: PlaylistTrackLayout

    var body: some View {
        HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
            Color.clear
                .frame(width: PlaylistTrackColumnMetrics.favoriteWidth)
                .accessibilityHidden(true)

            Text("歌曲")
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(3)

            Text("艺人")
                .frame(
                    minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                    idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                    maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                    alignment: .leading
                )

            if layout.showsAlbumColumn {
                Text("专辑")
                    .frame(
                        minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                        idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                        maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                        alignment: .leading
                    )
            }

            if layout.showsSourceColumn {
                Text("来源")
                    .frame(width: PlaylistTrackColumnMetrics.sourceWidth, alignment: .leading)
            }

            Text("时长")
                .frame(width: PlaylistTrackColumnMetrics.durationWidth, alignment: .trailing)

            Color.clear
                .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                .accessibilityHidden(true)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct PlaylistTrackMetadataRow: View {
    let track: Track
    let layout: PlaylistTrackLayout
    let isCurrent: Bool
    let play: () -> Void
    let toggleFavorite: () -> Void

    var body: some View {
        HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
            favoriteButton

            Button(action: play) {
                HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
                    songCell

                    Text(track.artistName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(
                            minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                            idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                            maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                            alignment: .leading
                        )

                    if layout.showsAlbumColumn {
                        Text(albumName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(
                                minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                                idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                                maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                                alignment: .leading
                            )
                    }

                    if layout.showsSourceColumn {
                        SourceBadge(source: track.source)
                            .frame(
                                width: PlaylistTrackColumnMetrics.sourceWidth,
                                alignment: .leading
                            )
                    }

                    Text(track.duration > 0 ? track.duration.mmss : "—")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(
                            width: PlaylistTrackColumnMetrics.durationWidth,
                            alignment: .trailing
                        )

                    Color.clear
                        .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("播放歌曲")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var favoriteButton: some View {
        Button(action: toggleFavorite) {
            Image(systemName: track.isFavorite ? "star.fill" : "star")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(track.isFavorite ? Color.pink : Color.secondary.opacity(0.55))
                .frame(
                    width: PlaylistTrackColumnMetrics.favoriteWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(track.isFavorite ? "取消喜欢" : "喜欢")
        .accessibilityValue(track.name)
    }

    private var songCell: some View {
        HStack(spacing: 10) {
            ArtworkView(
                seed: track.sourceIdentity,
                url: track.coverURL,
                cornerRadius: 5,
                showsNote: false,
                targetSize: PlaylistTrackColumnMetrics.artworkSize
            )
            .frame(
                width: PlaylistTrackColumnMetrics.artworkSize,
                height: PlaylistTrackColumnMetrics.artworkSize
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.name)
                    .foregroundStyle(isCurrent ? Color.pink : Color.primary)
                    .lineLimit(1)

                if layout.usesAlbumSubtitle {
                    Text(albumName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(3)
    }

    private var albumName: String {
        track.albumName.isEmpty ? "未知专辑" : track.albumName
    }

    private var accessibilityLabel: String {
        let duration = track.duration > 0 ? track.duration.mmss : "未知时长"
        let favorite = track.isFavorite ? "已喜欢" : "未喜欢"
        return "\(track.name)，\(track.artistName)，专辑\(albumName)，来源\(track.source.displayName)，时长\(duration)，\(favorite)"
    }
}

struct TrackRow: View {
    let track: Track
    var index: Int? = nil
    var playbackQueue: [Track] = []
    var currentPlaylist: Playlist? = nil
    var playlistEntry: PlaylistEntry? = nil
    var showsSourceBadge = false
    var playsWithinCurrentQueue = false
    var playlistLayout: PlaylistTrackLayout? = nil

    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        VStack(spacing: 0) {
            if let playlistLayout {
                PlaylistTrackMetadataRow(
                    track: track,
                    layout: playlistLayout,
                    isCurrent: isCurrent,
                    play: play,
                    toggleFavorite: toggleFavorite
                )
            } else {
                TrackMetadataRow(
                    artworkSeed: track.sourceIdentity,
                    artworkURL: track.coverURL,
                    name: track.name,
                    artistName: track.artistName,
                    albumName: track.albumName,
                    duration: track.duration,
                    isFavorite: track.isFavorite,
                    isCurrent: isCurrent,
                    index: index,
                    sourceName: showsSourceBadge ? track.source.displayName : nil,
                    accessibilitySourceName: track.source.displayName,
                    play: play,
                    toggleFavorite: toggleFavorite
                )
            }
        }
        .overlay(alignment: .trailing) {
            if playlistLayout != nil {
                actionsMenuButton
            }
        }
        .contextMenu { contextMenu }
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var actionsMenuButton: some View {
        Menu {
            contextMenu
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .frame(
                    width: PlaylistTrackColumnMetrics.actionsWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
    }

    @ViewBuilder
    private var contextMenu: some View {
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

        if canMoveEntry {
            Menu {
                if moveDestinations.isEmpty {
                    Text("没有可移动到的歌单")
                        .disabled(true)
                } else {
                    ForEach(moveDestinations) { playlist in
                        Button(playlist.name) {
                            move(to: playlist)
                        }
                    }
                }
            } label: {
                Label("移动到", systemImage: "arrow.right.square")
            }
        }

        if canRemoveEntry {
            Divider()
            Button(role: .destructive, action: removeFromPlaylist) {
                Label("从歌单中删除", systemImage: "trash")
            }
        }
    }

    private var isCurrent: Bool {
        player.currentTrack?.localID == track.localID
    }

    private var addDestinations: [Playlist] {
        library.eligibleDestinations(for: track, playlists: playlists)
            .filter { $0.localID != currentPlaylist?.localID }
    }

    private var moveDestinations: [Playlist] {
        addDestinations.filter { playlist in
            playlist.kind == .playlist
                && (playlist.ownership == .local || playlist.source == track.source)
        }
    }

    private var canMoveEntry: Bool {
        currentPlaylist?.canMoveEntries == true && playlistEntry != nil
    }

    private var canRemoveEntry: Bool {
        currentPlaylist?.canRemoveEntries == true && playlistEntry != nil
    }

    private func play() {
        if playsWithinCurrentQueue {
            player.playFromCurrentQueue(track, context: modelContext)
            return
        }
        player.play(
            track,
            in: playbackQueue,
            context: modelContext,
            originPlaylist: currentPlaylist
        )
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

    private func move(to playlist: Playlist) {
        guard let currentPlaylist, let playlistEntry else { return }
        Task { @MainActor in
            do {
                try await library.move(
                    playlistEntry,
                    from: currentPlaylist,
                    to: playlist,
                    in: modelContext
                )
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func removeFromPlaylist() {
        guard let currentPlaylist, let playlistEntry else { return }
        Task { @MainActor in
            do {
                try await library.remove(
                    playlistEntry,
                    from: currentPlaylist,
                    in: modelContext
                )
            } catch {
                modelContext.rollback()
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}

#if os(macOS)
struct PlaybackQualityMenu: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Menu {
            ForEach(PlaybackQuality.allCases) { quality in
                Button {
                    player.selectPlaybackQuality(quality)
                } label: {
                    if player.preferredQuality == quality {
                        Label(menuTitle(for: quality), systemImage: "checkmark")
                    } else {
                        Text(menuTitle(for: quality))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if player.isSwitchingQuality {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Text(menuTitle(for: player.preferredQuality))
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(minWidth: 48, minHeight: 24)
            .background(.primary.opacity(0.14), in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.primary.opacity(0.78), lineWidth: 1.5)
            }
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .disabled(player.isSwitchingQuality)
        .help(helpText)
        .accessibilityLabel("播放音质")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("打开菜单选择播放音质")
    }

    private func menuTitle(for quality: PlaybackQuality) -> String {
        switch quality {
        case .standard: "标准"
        case .higher: "较高"
        case .high: "高品质"
        case .lossless: "无损"
        case .hiRes: "Hi-Res"
        }
    }

    private var helpText: String {
        if player.isSwitchingQuality {
            return "正在切换到\(menuTitle(for: player.preferredQuality))"
        }
        return "选择播放音质"
    }

    private var accessibilityValue: String {
        if player.isSwitchingQuality {
            return "正在切换到\(menuTitle(for: player.preferredQuality))"
        }
        return "偏好\(menuTitle(for: player.preferredQuality))"
    }
}

struct CurrentTrackActionsMenu: View {
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @State private var errorMessage = ""
    @State private var isShowingError = false

    let track: Track

    var body: some View {
        Menu {
            Button(action: player.toggle) {
                Label(
                    player.isPlaying ? "暂停" : "播放",
                    systemImage: player.isPlaying ? "pause.fill" : "play.fill"
                )
            }

            Divider()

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
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多歌曲操作")
        .accessibilityLabel("更多歌曲操作")
        .alert("操作失败", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var addDestinations: [Playlist] {
        library.eligibleDestinations(for: track, playlists: playlists)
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

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        isShowingError = true
    }
}
#endif

struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    var card: (Item) -> Card

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(items) { item in
                            card(item)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
        }
    }
}

struct PlayShuffleButtons: View {
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                Label("播放", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.pink)
            .controlSize(.large)

            Button(action: shuffle) {
                Label("随机播放", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.pink)
            .controlSize(.large)
        }
    }
}

struct LibraryLinkRow: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.pink)
                .frame(width: 28)
            Text(title)
                .font(.body.weight(.semibold))
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}
