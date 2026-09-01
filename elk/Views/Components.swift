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

extension EnvironmentValues {
    @Entry var skeletonShimmerPosition: CGFloat? = nil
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
    @State private var loadPhase: ArtworkLoadPhase = .idle
    @State private var activeRequestKey: String?

    private var imageRequest: ArtworkImageRequest? {
        guard let url,
              !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return ArtworkImageRequest(
            reference: url,
            targetSize: targetSize,
            displayScale: displayScale
        )
    }

    var body: some View {
        let request = imageRequest
        let image = request.flatMap(displayedImage(for:))

        return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.clear)
            .overlay {
                if let image {
                    artworkImage(image)
                        .transition(.opacity)
                } else if let request {
                    if loadPhase.failedRequestKey == request.cacheKey {
                        emptyArtwork
                    } else {
                        SkeletonBlock(cornerRadius: cornerRadius)
                    }
                } else if !hexColors.isEmpty {
                    palette
                } else {
                    emptyArtwork
                }
            }
            .animation(.easeOut(duration: 0.22), value: image != nil)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: request?.cacheKey) {
                activeRequestKey = request?.cacheKey
                guard let request else { return }
                await loadArtwork(for: request)
            }
    }

    private var emptyArtwork: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.09))
            .overlay {
                LinearGradient(
                    colors: [
                        Color.primary.opacity(0.025),
                        .clear,
                        Color.primary.opacity(0.04),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .overlay {
                if let systemImage = fallbackSystemImage ?? (showsNote ? "music.note" : nil) {
                    Image(systemName: systemImage)
                        .font(.system(size: placeholderSymbolSize, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.58))
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                Rectangle()
                    .strokeBorder(Color.primary.opacity(0.055), lineWidth: 1)
            }
            .compositingGroup()
    }

    private var placeholderSymbolSize: CGFloat {
        min(32, max(11, targetSize * 0.16))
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
        guard canCommit(request) else { return }
        loadPhase = .loading(request.cacheKey)

        if let cached = ArtworkImagePipeline.shared.cachedImage(for: request) {
            guard canCommit(request) else { return }
            loadedArtwork = LoadedArtwork(cacheKey: request.cacheKey, image: cached)
            loadPhase = .idle
            return
        }

        do {
            let data: Data
            if let pyncmdRequest = PyncmdArtworkRequest(reference: request.reference) {
                data = try await PyncmdArtworkCache.shared.data(for: pyncmdRequest)
            } else {
                guard let remoteURL = URL(string: request.reference) else {
                    if canCommit(request) {
                        loadPhase = .failed(request.cacheKey)
                    }
                    return
                }
                data = try await RemoteArtworkCache.shared.data(for: remoteURL)
            }
            try Task.checkCancellation()
            guard let image = await ArtworkImagePipeline.shared.image(
                data: data,
                for: request
            ) else {
                if canCommit(request) {
                    loadPhase = .failed(request.cacheKey)
                }
                return
            }
            try Task.checkCancellation()
            guard canCommit(request) else { return }
            loadedArtwork = LoadedArtwork(
                cacheKey: request.cacheKey,
                image: image
            )
            loadPhase = .idle
        } catch is CancellationError {
            return
        } catch {
            guard canCommit(request) else { return }
            loadPhase = .failed(request.cacheKey)
        }
    }

    private func canCommit(_ request: ArtworkImageRequest) -> Bool {
        !Task.isCancelled && activeRequestKey == request.cacheKey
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

private enum ArtworkLoadPhase: Equatable {
    case idle
    case loading(String)
    case failed(String)

    var failedRequestKey: String? {
        guard case .failed(let key) = self else { return nil }
        return key
    }
}

struct SkeletonBlock: View {
    var cornerRadius: CGFloat = 8
    var isAnimated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skeletonShimmerPosition) private var sharedShimmerPosition

    var body: some View {
        if reduceMotion || !isAnimated {
            surface(shimmerPosition: nil)
        } else if let sharedShimmerPosition {
            surface(shimmerPosition: sharedShimmerPosition)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 16)) { context in
                surface(
                    shimmerPosition: SkeletonAnimation.shimmerPosition(at: context.date)
                )
            }
        }
    }

    private func surface(shimmerPosition: CGFloat?) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.11))
            .overlay {
                if let shimmerPosition {
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.16), .clear],
                        startPoint: UnitPoint(x: shimmerPosition - 0.42, y: 0.5),
                        endPoint: UnitPoint(x: shimmerPosition + 0.42, y: 0.5)
                    )
                }
            }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }
}

struct SkeletonLoadingGroup<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skeletonShimmerPosition) private var inheritedShimmerPosition

    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if reduceMotion || inheritedShimmerPosition != nil {
            content
        } else {
            TimelineView(.animation(minimumInterval: 1 / 16)) { context in
                content.environment(
                    \.skeletonShimmerPosition,
                    SkeletonAnimation.shimmerPosition(at: context.date)
                )
            }
        }
    }
}

private enum SkeletonAnimation {
    static func shimmerPosition(at date: Date) -> CGFloat {
        let duration = 1.7
        let progress = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: duration) / duration
        return CGFloat(progress * 1.9) - 0.45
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
    var artworkTargetSize: CGFloat = 512

    private let metadataHeight: CGFloat = 42

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(
                seed: seed,
                url: url,
                cornerRadius: 8,
                targetSize: artworkTargetSize
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(height: metadataHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MediaCardSkeleton: View {
    var cornerRadius: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonBlock(cornerRadius: cornerRadius)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 7) {
                SkeletonBlock(cornerRadius: 4, isAnimated: false)
                    .frame(maxWidth: 132, minHeight: 13, maxHeight: 13)
                SkeletonBlock(cornerRadius: 3, isAnimated: false)
                    .frame(maxWidth: 88, minHeight: 10, maxHeight: 10)
            }
            .frame(height: 42, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

struct MediaGridSkeleton: View {
    var count: Int = 10
    var minimumCardWidth: CGFloat = 170
    var maximumColumns: Int = 5

    var body: some View {
        SkeletonLoadingGroup {
            ResponsiveMediaGrid(
                items: (0..<max(0, count)).map { SkeletonGridItem(id: $0) },
                minimumCardWidth: minimumCardWidth,
                maximumColumns: maximumColumns
            ) { _ in
                MediaCardSkeleton()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载内容")
    }
}

private struct SkeletonGridItem: Identifiable {
    let id: Int
}

struct TrackListSkeleton: View {
    var rowCount: Int = 6
    var leadingAccessoryWidth: CGFloat = 0

    var body: some View {
        SkeletonLoadingGroup {
            VStack(spacing: 0) {
                ForEach(0..<max(0, rowCount), id: \.self) { index in
                    HStack(spacing: 12) {
                        if leadingAccessoryWidth > 0 {
                            Color.clear
                                .frame(width: leadingAccessoryWidth)
                                .accessibilityHidden(true)
                        }

                        SkeletonBlock(cornerRadius: 5)
                            .frame(width: 46, height: 46)

                        VStack(alignment: .leading, spacing: 7) {
                            SkeletonBlock(cornerRadius: 4, isAnimated: false)
                                .frame(maxWidth: 220, minHeight: 13, maxHeight: 13)
                            SkeletonBlock(cornerRadius: 3, isAnimated: false)
                                .frame(maxWidth: 140, minHeight: 10, maxHeight: 10)
                        }

                        Spacer(minLength: 20)

                        SkeletonBlock(cornerRadius: 3, isAnimated: false)
                            .frame(width: 44, height: 10)
                    }
                    .padding(.vertical, 8)

                    if index < rowCount - 1 {
                        Divider()
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载歌曲")
    }
}

private struct HoverRevealFavoriteButton<Label: View>: View {
    let isFavorite: Bool
    let isHoveringInExpandedRegion: Bool
    let accessibilityLabel: String
    let accessibilityValue: String
    let action: () -> Void
    private let label: Label

    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    init(
        isFavorite: Bool,
        isHoveringInExpandedRegion: Bool = false,
        accessibilityLabel: String,
        accessibilityValue: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) {
        self.isFavorite = isFavorite
        self.isHoveringInExpandedRegion = isHoveringInExpandedRegion
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) {
            label
                .opacity(showsIcon ? 1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focused($isFocused)
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: showsIcon)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
    }

    private var showsIcon: Bool {
        isFavorite || isHovering || isHoveringInExpandedRegion || isFocused
    }
}

struct TrackMetadataRow: View {
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme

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
                                .foregroundStyle(
                                    isCurrent
                                        ? appTheme.accentText(in: colorScheme)
                                        : .primary
                                )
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

            HoverRevealFavoriteButton(
                isFavorite: isFavorite,
                accessibilityLabel: isFavorite ? "取消喜欢" : "喜欢",
                accessibilityValue: name,
                action: toggleFavorite
            ) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.subheadline)
                    .foregroundStyle(isFavorite ? appTheme.accentForeground : .secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }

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
        case album
    }

    let content: Content
    let ownership: PlaylistOwnership

    init(playlist: Playlist) {
        content = playlist.kind == .favorites ? .favorites : .regular
        ownership = playlist.ownership
    }

    init(content: Content, ownership: PlaylistOwnership) {
        self.content = content
        self.ownership = ownership
    }

    var showsAlbumColumn: Bool { content == .regular }
    var showsSourceColumn: Bool { ownership == .local }
    var usesAlbumSubtitle: Bool { content == .favorites }
}

enum PlaylistTrackColumnMetrics {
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
    static let favoriteContentSpacing: CGFloat = 6
    static let outerHorizontalPadding: CGFloat = 20
    static let contentHorizontalPadding: CGFloat = 12
    static let contentVerticalPadding: CGFloat = 7
    static let rowCornerRadius: CGFloat = 7

    static var favoriteVisualSlotWidth: CGFloat {
        outerHorizontalPadding + favoriteWidth + favoriteContentSpacing
    }

    static var favoriteVisualCenteringOffset: CGFloat {
        favoriteVisualSlotWidth / 2 - (outerHorizontalPadding + favoriteWidth / 2)
    }

    // Keep separators inside the rounded metadata background so its corners mask the line ends.
    static var separatorLeadingInset: CGFloat {
        outerHorizontalPadding
            + favoriteWidth
            + favoriteContentSpacing
            + rowCornerRadius
    }

    static var separatorTrailingInset: CGFloat {
        outerHorizontalPadding + rowCornerRadius
    }
}

struct PlaylistTrackColumnHeader: View {
    let layout: PlaylistTrackLayout

    var body: some View {
        HStack(spacing: PlaylistTrackColumnMetrics.favoriteContentSpacing) {
            Color.clear
                .frame(width: PlaylistTrackColumnMetrics.favoriteWidth)
                .accessibilityHidden(true)

            HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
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
                        .frame(
                            width: PlaylistTrackColumnMetrics.sourceWidth,
                            alignment: .leading
                        )
                }

                Text("时长")
                    .frame(
                        width: PlaylistTrackColumnMetrics.durationWidth,
                        alignment: .trailing
                    )

                Color.clear
                    .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PlaylistTrackColumnMetrics.contentHorizontalPadding)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .padding(.horizontal, PlaylistTrackColumnMetrics.outerHorizontalPadding)
        .accessibilityElement(children: .combine)
    }
}

struct PlaylistTrackListSkeleton: View {
    let layout: PlaylistTrackLayout
    var rowCount: Int = 7

    var body: some View {
        SkeletonLoadingGroup {
            VStack(spacing: 0) {
                ForEach(0..<max(0, rowCount), id: \.self) { index in
                    skeletonRow(at: index)

                    if index < rowCount - 1 {
                        Divider()
                            .padding(
                                .leading,
                                PlaylistTrackColumnMetrics.separatorLeadingInset
                            )
                            .padding(
                                .trailing,
                                PlaylistTrackColumnMetrics.separatorTrailingInset
                            )
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载歌曲")
    }

    private func skeletonRow(at index: Int) -> some View {
        HStack(spacing: PlaylistTrackColumnMetrics.favoriteContentSpacing) {
            SkeletonBlock(cornerRadius: 6)
                .frame(width: 12, height: 12)
                .frame(
                    width: PlaylistTrackColumnMetrics.favoriteWidth,
                    height: 28
                )

            HStack(spacing: 10) {
                SkeletonBlock(cornerRadius: 5)
                    .frame(
                        width: PlaylistTrackColumnMetrics.artworkSize,
                        height: PlaylistTrackColumnMetrics.artworkSize
                    )

                HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
                    VStack(alignment: .leading, spacing: 6) {
                        skeletonLine(maxWidth: titleWidth(at: index), height: 13)

                        if layout.usesAlbumSubtitle {
                            skeletonLine(maxWidth: subtitleWidth(at: index))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(3)

                    skeletonLine(maxWidth: artistWidth(at: index))
                        .frame(
                            minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                            idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                            maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                            alignment: .leading
                        )

                    if layout.showsAlbumColumn {
                        skeletonLine(maxWidth: albumWidth(at: index))
                            .frame(
                                minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                                idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                                maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                                alignment: .leading
                            )
                    }

                    if layout.showsSourceColumn {
                        SkeletonBlock(cornerRadius: 5)
                            .frame(width: 54, height: 18)
                            .frame(
                                width: PlaylistTrackColumnMetrics.sourceWidth,
                                alignment: .leading
                            )
                    }

                    skeletonLine(maxWidth: durationWidth(at: index))
                        .frame(
                            width: PlaylistTrackColumnMetrics.durationWidth,
                            alignment: .trailing
                        )

                    Color.clear
                        .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PlaylistTrackColumnMetrics.contentHorizontalPadding)
            .padding(.vertical, PlaylistTrackColumnMetrics.contentVerticalPadding)
        }
        .padding(.horizontal, PlaylistTrackColumnMetrics.outerHorizontalPadding)
    }

    private func skeletonLine(maxWidth: CGFloat, height: CGFloat = 10) -> some View {
        SkeletonBlock(cornerRadius: height / 2)
            .frame(maxWidth: maxWidth, minHeight: height, maxHeight: height)
    }

    private func titleWidth(at index: Int) -> CGFloat {
        [210, 168, 232, 184][index % 4]
    }

    private func subtitleWidth(at index: Int) -> CGFloat {
        [132, 104, 148][index % 3]
    }

    private func artistWidth(at index: Int) -> CGFloat {
        [112, 86, 126, 98][index % 4]
    }

    private func albumWidth(at index: Int) -> CGFloat {
        [146, 118, 174, 132][index % 4]
    }

    private func durationWidth(at index: Int) -> CGFloat {
        [34, 38, 31][index % 3]
    }
}

struct PlaylistTrackMetadataRow: View {
    @Environment(\.appTheme) private var appTheme

    let artworkSeed: String
    let artworkURL: String?
    let name: String
    let artistName: String
    let albumName: String
    let source: CatalogSource
    let duration: TimeInterval
    let isFavorite: Bool
    let layout: PlaylistTrackLayout
    let isCurrent: Bool
    let isPlaying: Bool
    let isHovering: Bool
    let play: () -> Void
    let togglePlayback: () -> Void
    let restart: () -> Void
    let toggleFavorite: () -> Void
    @State private var isFavoriteGutterHovering = false
    @FocusState private var isArtworkControlFocused: Bool

    var body: some View {
        HStack(spacing: PlaylistTrackColumnMetrics.favoriteContentSpacing) {
            favoriteButton

            HStack(spacing: 10) {
                artworkControl

                HStack(spacing: PlaylistTrackColumnMetrics.spacing) {
                    songMetadata

                    Text(artistName)
                        .font(.caption)
                        .foregroundStyle(secondaryForeground)
                        .lineLimit(1)
                        .frame(
                            minWidth: PlaylistTrackColumnMetrics.artistMinWidth,
                            idealWidth: PlaylistTrackColumnMetrics.artistIdealWidth,
                            maxWidth: PlaylistTrackColumnMetrics.artistMaxWidth,
                            alignment: .leading
                        )

                    if layout.showsAlbumColumn {
                        Text(resolvedAlbumName)
                            .font(.caption)
                            .foregroundStyle(secondaryForeground)
                            .lineLimit(1)
                            .frame(
                                minWidth: PlaylistTrackColumnMetrics.albumMinWidth,
                                idealWidth: PlaylistTrackColumnMetrics.albumIdealWidth,
                                maxWidth: PlaylistTrackColumnMetrics.albumMaxWidth,
                                alignment: .leading
                            )
                    }

                    if layout.showsSourceColumn {
                        SourceBadge(source: source, isEmphasized: isCurrent)
                            .frame(
                                width: PlaylistTrackColumnMetrics.sourceWidth,
                                alignment: .leading
                            )
                    }

                    Text(duration > 0 ? duration.mmss : "—")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(secondaryForeground)
                        .frame(
                            width: PlaylistTrackColumnMetrics.durationWidth,
                            alignment: .trailing
                        )

                    Color.clear
                        .frame(width: PlaylistTrackColumnMetrics.actionsWidth)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: restart)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint("双击鼠标从头播放")
                .accessibilityAction(named: "从头播放", restart)
                .accessibilityAction(
                    named: isCurrent && isPlaying ? "暂停" : "播放",
                    togglePlayback
                )
            }
            .padding(.horizontal, PlaylistTrackColumnMetrics.contentHorizontalPadding)
            .padding(.vertical, PlaylistTrackColumnMetrics.contentVerticalPadding)
            .background(
                rowBackground,
                in: .rect(cornerRadius: PlaylistTrackColumnMetrics.rowCornerRadius)
            )
            .contentShape(.rect(cornerRadius: PlaylistTrackColumnMetrics.rowCornerRadius))
            .animation(.easeInOut(duration: 0.14), value: isHovering)
            .animation(.easeInOut(duration: 0.14), value: isCurrent)
        }
        .padding(.horizontal, PlaylistTrackColumnMetrics.outerHorizontalPadding)
        .background(alignment: .leading) {
            Color.clear
                .frame(width: favoriteGutterWidth)
                .contentShape(Rectangle())
                .onHover { isFavoriteGutterHovering = $0 }
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private var favoriteButton: some View {
        HoverRevealFavoriteButton(
            isFavorite: isFavorite,
            isHoveringInExpandedRegion: isFavoriteGutterHovering,
            accessibilityLabel: isFavorite ? "取消喜欢" : "喜欢",
            accessibilityValue: name,
            action: toggleFavorite
        ) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    isFavorite ? appTheme.accentForeground : Color.secondary.opacity(0.55)
                )
                .frame(
                    width: PlaylistTrackColumnMetrics.favoriteWidth,
                    height: 28
                )
                .contentShape(Rectangle())
        }
        .offset(x: PlaylistTrackColumnMetrics.favoriteVisualCenteringOffset)
    }

    private var favoriteGutterWidth: CGFloat {
        PlaylistTrackColumnMetrics.outerHorizontalPadding
            + PlaylistTrackColumnMetrics.favoriteWidth
            + PlaylistTrackColumnMetrics.favoriteContentSpacing
            + PlaylistTrackColumnMetrics.contentHorizontalPadding
    }

    private var songMetadata: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .foregroundStyle(primaryForeground)
                .lineLimit(1)

            if layout.usesAlbumSubtitle {
                Text(resolvedAlbumName)
                    .font(.caption)
                    .foregroundStyle(secondaryForeground)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(3)
    }

    private var artworkControl: some View {
        ArtworkView(
            seed: artworkSeed,
            url: artworkURL,
            cornerRadius: 5,
            showsNote: false,
            targetSize: PlaylistTrackColumnMetrics.artworkSize
        )
        .frame(
            width: PlaylistTrackColumnMetrics.artworkSize,
            height: PlaylistTrackColumnMetrics.artworkSize
        )
        .overlay {
            ZStack {
                if isCurrent && isPlaying && !showsPlaybackButton {
                    Color.black.opacity(0.18)
                    AnimatedNowPlayingWaveform()
                        .foregroundStyle(.white)
                }

                Button(action: playbackButtonAction) {
                    ZStack {
                        Color.black.opacity(0.32)
                        Image(
                            systemName: isCurrent && isPlaying
                                ? "pause.fill"
                                : "play.fill"
                        )
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($isArtworkControlFocused)
                .opacity(showsPlaybackButton ? 1 : 0)
                .allowsHitTesting(isHovering)
                .accessibilityLabel(
                    isCurrent && isPlaying ? "暂停\(name)" : "播放\(name)"
                )
                .accessibilityValue(
                    isCurrent
                        ? (isPlaying ? "正在播放" : "已暂停")
                        : "未播放"
                )
            }
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 5))
            .animation(.easeInOut(duration: 0.14), value: isHovering)
            .animation(.easeInOut(duration: 0.14), value: isArtworkControlFocused)
            .animation(.easeInOut(duration: 0.14), value: isPlaying)
        }
    }

    private var showsPlaybackButton: Bool {
        isHovering || isArtworkControlFocused
    }

    private func playbackButtonAction() {
        if isCurrent {
            togglePlayback()
        } else {
            play()
        }
    }

    private var rowBackground: Color {
        if isCurrent { return appTheme.tint }
        return isHovering ? Color.primary.opacity(0.07) : .clear
    }

    private var primaryForeground: Color {
        isCurrent ? .white : .primary
    }

    private var secondaryForeground: Color {
        isCurrent ? .white.opacity(0.78) : .secondary
    }

    private var resolvedAlbumName: String {
        albumName.isEmpty ? "未知专辑" : albumName
    }

    private var accessibilityLabel: String {
        let durationText = duration > 0 ? duration.mmss : "未知时长"
        let favorite = isFavorite ? "已喜欢" : "未喜欢"
        return "\(name)，\(artistName)，专辑\(resolvedAlbumName)，来源\(source.displayName)，时长\(durationText)，\(favorite)"
    }
}

private struct AnimatedNowPlayingWaveform: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            bars(phase: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 12)) { context in
                bars(phase: context.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func bars(phase: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .frame(
                        width: 3,
                        height: barHeight(index: index, phase: phase)
                    )
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private func barHeight(index: Int, phase: TimeInterval) -> CGFloat {
        guard !reduceMotion else {
            return [9, 17, 13, 20][index]
        }
        let speed = 3.0 + (Double(index) * 0.45)
        let wave = (sin((phase * speed) + (Double(index) * 1.35)) + 1) / 2
        return 7 + (CGFloat(wave) * 14)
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
    @State private var isHovering = false
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        VStack(spacing: 0) {
            if let playlistLayout {
                PlaylistTrackMetadataRow(
                    artworkSeed: track.sourceIdentity,
                    artworkURL: track.coverURL,
                    name: track.name,
                    artistName: track.artistName,
                    albumName: track.albumName,
                    source: track.source,
                    duration: track.duration,
                    isFavorite: track.isFavorite,
                    layout: playlistLayout,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && player.isPlaying,
                    isHovering: isHovering,
                    play: play,
                    togglePlayback: togglePlayback,
                    restart: restart,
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
                    .padding(
                        .trailing,
                        PlaylistTrackColumnMetrics.outerHorizontalPadding
                            + PlaylistTrackColumnMetrics.contentHorizontalPadding
                    )
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            guard playlistLayout != nil else { return }
            isHovering = hovering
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
                .foregroundStyle(isCurrent ? Color.white : Color.primary)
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

    private func togglePlayback() {
        if isCurrent {
            player.toggle()
        } else {
            play()
        }
    }

    private func restart() {
        if isCurrent {
            player.restartCurrentTrack()
        } else {
            play()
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
    var minimumCardWidth: CGFloat
    var maximumVisibleCards: Int
    var spacing: CGFloat
    var showsTitleChevron: Bool

    private let titleRoute: Route?
    private let titleAction: (() -> Void)?
    private let card: (Item) -> Card
    @State private var availableWidth: CGFloat = 0

    init(
        title: String,
        items: [Item],
        minimumCardWidth: CGFloat = 160,
        maximumVisibleCards: Int = 6,
        spacing: CGFloat = 16,
        showsTitleChevron: Bool = false,
        titleRoute: Route? = nil,
        titleAction: (() -> Void)? = nil,
        @ViewBuilder card: @escaping (Item) -> Card
    ) {
        self.title = title
        self.items = items
        self.minimumCardWidth = max(1, minimumCardWidth)
        self.maximumVisibleCards = max(1, maximumVisibleCards)
        self.spacing = max(0, spacing)
        self.showsTitleChevron = showsTitleChevron
        self.titleRoute = titleRoute
        self.titleAction = titleAction
        self.card = card
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle
                    .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: spacing) {
                        ForEach(items) { item in
                            card(item)
                                .frame(width: cardWidth, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                guard abs(newWidth - availableWidth) >= 2 else { return }
                availableWidth = newWidth
            }
        }
    }

    @ViewBuilder
    private var sectionTitle: some View {
        if let titleRoute {
            NavigationLink(value: titleRoute) {
                titleLabel
            }
            .buttonStyle(.plain)
        } else if let titleAction {
            Button(action: titleAction) {
                titleLabel
            }
            .buttonStyle(.plain)
        } else {
            titleLabel
        }
    }

    private var titleLabel: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.title2.weight(.bold))

            if showsTitleChevron {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var cardWidth: CGFloat {
        guard availableWidth > 0 else { return minimumCardWidth }

        let horizontalPadding: CGFloat = 40
        let contentWidth = max(minimumCardWidth, availableWidth - horizontalPadding)
        let requestedColumns = Int(
            floor((contentWidth + spacing) / (minimumCardWidth + spacing))
        )
        let columnCount = min(
            max(1, maximumVisibleCards),
            max(1, requestedColumns)
        )
        let totalSpacing = spacing * CGFloat(columnCount - 1)
        return max(minimumCardWidth, (contentWidth - totalSpacing) / CGFloat(columnCount))
    }
}

struct ResponsiveMediaGrid<Item: Identifiable, Content: View>: View {
    let items: [Item]
    var minimumCardWidth: CGFloat
    var maximumColumns: Int
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    private let content: (Item) -> Content
    @State private var availableWidth: CGFloat = 0

    init(
        items: [Item],
        minimumCardWidth: CGFloat = 160,
        maximumColumns: Int = 6,
        horizontalSpacing: CGFloat = 16,
        verticalSpacing: CGFloat = 20,
        @ViewBuilder content: @escaping (Item) -> Content
    ) {
        self.items = items
        self.minimumCardWidth = max(1, minimumCardWidth)
        self.maximumColumns = max(1, maximumColumns)
        self.horizontalSpacing = max(0, horizontalSpacing)
        self.verticalSpacing = max(0, verticalSpacing)
        self.content = content
    }

    var body: some View {
        LazyVGrid(
            columns: columns,
            alignment: .leading,
            spacing: verticalSpacing
        ) {
            ForEach(items) { item in
                content(item)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            guard abs(newWidth - availableWidth) >= 2 else { return }
            availableWidth = newWidth
        }
    }

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(
                .flexible(minimum: 0, maximum: .infinity),
                spacing: horizontalSpacing,
                alignment: .top
            ),
            count: columnCount
        )
    }

    private var columnCount: Int {
        guard availableWidth > 0 else { return 1 }
        let fittingColumns = Int(
            floor((availableWidth + horizontalSpacing) / (minimumCardWidth + horizontalSpacing))
        )
        return min(max(1, maximumColumns), max(1, fittingColumns))
    }
}

struct PlayShuffleButtons: View {
    @Environment(\.appTheme) private var appTheme

    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                Label("播放", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(appTheme.tint)
            .controlSize(.large)

            Button(action: shuffle) {
                Label("随机播放", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(appTheme.tint)
            .controlSize(.large)
        }
    }
}

struct CollectionDetailHeader<Artwork: View, Metadata: View>: View {
    let hasTracks: Bool
    let play: () -> Void
    let shuffle: () -> Void
    private let artwork: Artwork
    private let metadata: Metadata
    @State private var availableWidth: CGFloat = 0

    init(
        hasTracks: Bool,
        play: @escaping () -> Void,
        shuffle: @escaping () -> Void,
        @ViewBuilder artwork: () -> Artwork,
        @ViewBuilder metadata: () -> Metadata
    ) {
        self.hasTracks = hasTracks
        self.play = play
        self.shuffle = shuffle
        self.artwork = artwork()
        self.metadata = metadata()
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 28) {
            artwork
                .frame(width: artworkSize, height: artworkSize)
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)

            VStack(alignment: .leading, spacing: 14) {
                metadata
                    .frame(maxWidth: .infinity, alignment: .leading)

                PlayShuffleButtons(play: play, shuffle: shuffle)
                    .frame(maxWidth: 440)
                    .disabled(!hasTracks)
            }
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            guard abs(newWidth - availableWidth) >= 2 else { return }
            availableWidth = newWidth
        }
    }

    private var artworkSize: CGFloat {
        guard availableWidth > 0 else { return 220 }
        let contentWidth = max(220, availableWidth - 40)
        return min(380, max(220, contentWidth * 0.3))
    }
}

struct LibraryLinkRow: View {
    @Environment(\.appTheme) private var appTheme

    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(appTheme.accentForeground)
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
