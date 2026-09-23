import SwiftUI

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
