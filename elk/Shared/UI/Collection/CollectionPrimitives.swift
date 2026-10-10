import SwiftUI

extension View {
    func collectionDetailNavigationTitle(_ title: String) -> some View {
#if os(iOS)
        navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
#else
        navigationTitle(MusicDisplayText.simplified(title))
#endif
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
#if os(iOS)
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(minHeight: 24)
#endif
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(appTheme.tint)
            .controlSize(.large)

            Button(action: shuffle) {
                Label("随机播放", systemImage: "shuffle")
#if os(iOS)
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                    .foregroundStyle(appTheme.accentForeground)
                    .frame(minHeight: 24)
#endif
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
    private let spreadsMetadata: Bool
    private let artwork: Artwork
    private let metadata: Metadata
    @State private var availableWidth: CGFloat = 0

    init(
        hasTracks: Bool,
        play: @escaping () -> Void,
        shuffle: @escaping () -> Void,
        spreadsMetadata: Bool = false,
        @ViewBuilder artwork: () -> Artwork,
        @ViewBuilder metadata: () -> Metadata
    ) {
        self.spreadsMetadata = spreadsMetadata
        self.hasTracks = hasTracks
        self.play = play
        self.shuffle = shuffle
        self.artwork = artwork()
        self.metadata = metadata()
    }

    var body: some View {
        Group {
#if os(iOS)
        VStack(spacing: 18) {
            artwork
                .frame(width: artworkSize, height: artworkSize)

            metadata
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            PlayShuffleButtons(play: play, shuffle: shuffle)
                .frame(maxWidth: 440)
                .disabled(!hasTracks)
        }
        .frame(maxWidth: .infinity)
#else
        HStack(alignment: .bottom, spacing: 28) {
            artwork
                .frame(width: artworkSize, height: artworkSize)
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)

            VStack(alignment: .leading, spacing: 14) {
                metadata
                    .frame(maxWidth: .infinity, alignment: .leading)

                if spreadsMetadata { Spacer(minLength: 14) }

                PlayShuffleButtons(play: play, shuffle: shuffle)
                    .frame(maxWidth: 440)
                    .disabled(!hasTracks)
            }
            .frame(height: spreadsMetadata ? artworkSize : nil)
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
#endif
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, bottomPadding)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            guard abs(newWidth - availableWidth) >= 2 else { return }
            availableWidth = newWidth
        }
    }

    private var artworkSize: CGFloat {
#if os(iOS)
        guard availableWidth > 0 else { return 280 }
        return min(280, max(0, availableWidth - 40))
#else
        guard availableWidth > 0 else { return 220 }
        let contentWidth = max(220, availableWidth - 40)
        return min(380, max(220, contentWidth * 0.3))
#endif
    }

    private var bottomPadding: CGFloat {
#if os(iOS)
        20
#else
        16
#endif
    }
}

#if os(iOS)
/// Public, account and app-owned playlists share the same mobile header.
struct IOSPlaylistDetailHeader<Artwork: View>: View {
    let title: String
    let subtitle: String
    let trackCount: Int
    let hasTracks: Bool
    var isFavoriteCollection = false
    let play: () -> Void
    let shuffle: () -> Void
    @ViewBuilder let artwork: Artwork
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        CollectionDetailHeader(hasTracks: hasTracks, play: play, shuffle: shuffle) {
            artwork
        } metadata: {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text(MusicDisplayText.simplified(title))
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    if isFavoriteCollection {
                        Image(systemName: "star.fill")
                            .foregroundStyle(appTheme.accentForeground)
                            .accessibilityHidden(true)
                    }
                }
                if !subtitle.isEmpty {
                    Text(MusicDisplayText.simplified(subtitle))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("\(trackCount) 首")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
#endif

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
            Text(MusicDisplayText.simplified(title))
                .font(.body.weight(.semibold))
            Spacer()
#if !os(iOS)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
#endif
        }
        .padding(.vertical, 4)
    }
}
