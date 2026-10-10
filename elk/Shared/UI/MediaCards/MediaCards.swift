import SwiftData
import SwiftUI

private enum MediaCardMetrics {
    static let spacing: CGFloat = 8
    static let artworkCornerRadius: CGFloat = 8
    static let metadataHeight: CGFloat = 42
}

struct CategoryCard: View {
    let title: String
    let seed: String
    let colors: [ColorHex]
    var artworkURL: String? = nil

    init(genre: Genre) {
        title = genre.name
        seed = genre.artworkSeed
        colors = genre.colors
    }

    init(title: String, seed: String, colors: [ColorHex], artworkURL: String? = nil) {
        self.title = title
        self.seed = seed
        self.colors = colors
        self.artworkURL = artworkURL
    }

    var body: some View {
        GeometryReader { geometry in
            ArtworkView(seed: seed, url: artworkURL, hexColors: colors, cornerRadius: 14, showsNote: false,
                        targetSize: max(geometry.size.width, geometry.size.height))
        }
            .aspectRatio(1.7, contentMode: .fit)
            .overlay {
                if artworkURL != nil {
                    LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.7)],
                                   startPoint: .top, endPoint: .bottom)
                        .clipShape(.rect(cornerRadius: 14))
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(MusicDisplayText.simplified(title))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                    .padding(14)
            }
    }
}

struct MediaCard: View, Equatable {
    let title: String
    let subtitle: String
    let seed: String
    var url: String? = nil
    var artworkTargetSize: CGFloat = 512
    var reservesFavoriteSpace = false
    var hidesMetadata = false
    var showsMetadata = true

    var body: some View {
        VStack(alignment: .leading, spacing: MediaCardMetrics.spacing) {
            GeometryReader { geometry in
                ArtworkView(
                    seed: seed,
                    url: url,
                    cornerRadius: MediaCardMetrics.artworkCornerRadius,
                    targetSize: min(artworkTargetSize, max(geometry.size.width, geometry.size.height)),
                    placeholderTargetSize: artworkTargetSize
                )
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .musicArtworkSource()
            .shadow(color: .black.opacity(0.18), radius: 10, y: 6)

            if showsMetadata {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MusicDisplayText.simplified(title))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.trailing, reservesFavoriteSpace ? 28 : 0)

                    Text(MusicDisplayText.simplified(subtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(height: MediaCardMetrics.metadataHeight, alignment: .topLeading)
                .opacity(hidesMetadata ? 0 : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

enum MediaCardPlaybackState: Equatable {
    case idle
    case loading
    case playing
    case paused

    var isLoading: Bool { self == .loading }
    var isPlaying: Bool { self == .playing }
}

struct PlayableMediaCard<NavigationValue: Hashable>: View {
    let title: String
    let subtitle: String
    let seed: String
    var url: String? = nil
    var artworkTargetSize: CGFloat = 512
    var reservesFavoriteSpace = false
    var favorite: (target: CatalogFavoriteStore.LocalTarget, value: Bool)? = nil
    var showsMetadata = true
    let navigationValue: NavigationValue?
    let playbackState: MediaCardPlaybackState
    let playbackAction: () -> Void
    var navigationAccessibilityLabel: String? = nil
    var opensPlayerOnArtworkTap = false

    @State private var isHovering = false
    @FocusState private var isPlaybackFocused: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            primaryControl

            playbackButton
                .padding(.trailing, 10)
                .padding(.bottom, showsMetadata ? 60 : 10)
        }
        .overlay(alignment: .bottomLeading) {
            if let favorite, showsMetadata {
                MediaCardFavoriteMetadata(title: title, subtitle: subtitle, target: favorite.target, isFavorite: favorite.value, isHovering: isHovering)
                    .frame(height: MediaCardMetrics.metadataHeight, alignment: .topLeading)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var primaryControl: some View {
        if let navigationValue {
            navigationLink(navigationValue)
            .buttonStyle(.plain)
            .accessibilityLabel(navigationAccessibilityLabel ?? "查看\(title)")
            .accessibilityHint("打开详情")
        } else {
#if os(iOS)
            if opensPlayerOnArtworkTap {
                IOSNowPlayingArtworkButton(
                    title: title,
                    isCurrent: playbackState != .idle,
                    play: playbackAction,
                    matchesArtworkOnly: true
                ) { card }
            } else {
                playbackPrimaryControl
            }
#else
            playbackPrimaryControl
#endif
        }
    }

    @ViewBuilder
    private func navigationLink(_ value: NavigationValue) -> some View {
        if let route = value as? Route {
            MusicArtworkNavigationLink(value: route, matchesArtworkOnly: true) { card }
        } else {
            NavigationLink(value: value) { card }
        }
    }

    private var playbackPrimaryControl: some View {
        Button(action: playbackAction) { card }
            .buttonStyle(.plain)
            .accessibilityLabel(playbackAccessibilityLabel)
            .accessibilityValue(playbackAccessibilityValue)
            .accessibilityHint(playbackAccessibilityHint)
            .disabled(playbackState.isLoading)
    }

    private var card: some View {
        MediaCard(
            title: title,
            subtitle: subtitle,
            seed: seed,
            url: url,
            artworkTargetSize: artworkTargetSize,
            reservesFavoriteSpace: reservesFavoriteSpace,
            hidesMetadata: favorite != nil,
            showsMetadata: showsMetadata
        )
        .equatable()
    }

    private var playbackButton: some View {
        Button(action: playbackAction) {
            Group {
                if playbackState.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(
                        systemName: playbackState.isPlaying
                            ? "pause.fill"
                            : "play.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: playbackState.isPlaying ? 0 : 0.5)
                }
            }
            .frame(width: 32, height: 32)
            .background(.black.opacity(0.58), in: Circle())
            .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focused($isPlaybackFocused)
        .opacity(showsPlaybackControl ? 1 : 0)
        .scaleEffect(showsPlaybackControl ? 1 : 0.86)
        .allowsHitTesting(showsPlaybackControl)
        .disabled(playbackState.isLoading)
        .animation(.easeInOut(duration: 0.18), value: showsPlaybackControl)
        .accessibilityLabel(playbackAccessibilityLabel)
        .accessibilityValue(playbackAccessibilityValue)
        .accessibilityHint(playbackAccessibilityHint)
        .help(playbackAccessibilityLabel)
    }

    private var showsPlaybackControl: Bool {
#if os(macOS)
        isHovering || isPlaybackFocused
#else
        true
#endif
    }

    private var playbackAccessibilityLabel: String {
        switch playbackState {
        case .idle, .paused:
            "播放\(title)"
        case .loading:
            "正在加载\(title)"
        case .playing:
            "暂停\(title)"
        }
    }

    private var playbackAccessibilityValue: String {
        switch playbackState {
        case .idle:
            "未播放"
        case .loading:
            "正在加载"
        case .playing:
            "正在播放"
        case .paused:
            "已暂停"
        }
    }

    private var playbackAccessibilityHint: String {
        playbackState.isPlaying ? "暂停播放" : "开始播放"
    }
}

struct LibraryPlayableAlbumCard: View {
    let album: Album
    let subtitle: String
    var playbackQueue: [Track]? = nil

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        PlayableMediaCard(
            title: album.name,
            subtitle: subtitle,
            seed: albumArtworkSeed(album),
            url: album.pictureID,
            favorite: album.displayValue.map { record in
                (target: .album(record.localID), value: record.isFavorite)
            },
            navigationValue: Route.album(album.localID),
            playbackState: playbackState,
            playbackAction: playbackAction,
            navigationAccessibilityLabel: "查看专辑\(album.name)"
        )
    }

    private var playbackState: MediaCardPlaybackState {
        guard isCurrent else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        player.queueOriginAlbumLocalID == album.localID
    }

    private func playbackAction() {
        guard !isCurrent else {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        let queue = playbackQueue ?? album.orderedTracks
        guard let first = queue.first else { return }
        player.play(
            first,
            in: queue,
            context: modelContext,
            originAlbum: album
        )
    }
}

struct LibraryPlayableTrackCard: View {
    let track: Track
    let subtitle: String
    let playbackQueue: [Track]
    let playbackQueueTitle: String

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        PlayableMediaCard<Route>(
            title: track.name,
            subtitle: subtitle,
            seed: track.sourceIdentity,
            url: track.coverURL,
            navigationValue: nil,
            playbackState: playbackState,
            playbackAction: playbackAction,
            opensPlayerOnArtworkTap: true
        )
    }

    private var playbackState: MediaCardPlaybackState {
        guard isCurrent else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        !player.hasAlbumQueueOrigin
            && player.currentTrack?.localID == track.localID
    }

    private func playbackAction() {
        guard !isCurrent else {
            if !player.isPlaying, player.progress >= 0.999 {
                player.restartCurrentTrack()
            } else {
                player.toggle()
            }
            return
        }

        player.play(
            track,
            in: playbackQueue,
            context: modelContext,
            originTitle: playbackQueueTitle
        )
    }
}

struct MediaCardSkeleton: View {
    var cornerRadius: CGFloat = MediaCardMetrics.artworkCornerRadius

    var body: some View {
        VStack(alignment: .leading, spacing: MediaCardMetrics.spacing) {
            SkeletonBlock(cornerRadius: cornerRadius)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 7) {
                SkeletonBlock(cornerRadius: 4, isAnimated: false)
                    .frame(maxWidth: 132, minHeight: 13, maxHeight: 13)
                SkeletonBlock(cornerRadius: 3, isAnimated: false)
                    .frame(maxWidth: 88, minHeight: 10, maxHeight: 10)
            }
            .frame(height: MediaCardMetrics.metadataHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}
