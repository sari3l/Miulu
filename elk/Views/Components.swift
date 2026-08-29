import SwiftUI
import SwiftData
import ImageIO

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

    @State private var loadedPyncmdArtwork: LoadedPyncmdArtwork?

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.clear)
            .overlay {
                if let url, PyncmdArtworkRequest(reference: url) != nil {
                    if let loadedPyncmdArtwork,
                       loadedPyncmdArtwork.reference == url {
                        Image(
                            decorative: loadedPyncmdArtwork.image,
                            scale: 1,
                            orientation: .up
                        )
                        .resizable()
                        .scaledToFill()
                    } else {
                        palette
                    }
                } else if let url, let parsed = URL(string: url) {
                    AsyncImage(url: parsed) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            palette
                        }
                    }
                } else {
                    palette
                }
            }
            .overlay {
                if url == nil && showsNote {
                    Image(systemName: "music.note")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: url) {
                await loadPyncmdArtwork()
            }
    }

    private func loadPyncmdArtwork() async {
        loadedPyncmdArtwork = nil
        guard let reference = url,
              let request = PyncmdArtworkRequest(reference: reference)
        else {
            return
        }

        do {
            let data = try await PyncmdArtworkCache.shared.data(for: request)
            try Task.checkCancellation()
            guard let decoded = await ArtworkImageDecoder.decode(
                data,
                maxPixelSize: request.size
            ) else {
                return
            }
            try Task.checkCancellation()
            loadedPyncmdArtwork = LoadedPyncmdArtwork(
                reference: reference,
                image: decoded.image
            )
        } catch {
            // The palette is the intentional loading and error fallback.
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

private struct LoadedPyncmdArtwork {
    let reference: String
    let image: CGImage
}

nonisolated private struct SendableArtworkImage: @unchecked Sendable {
    let image: CGImage
}

nonisolated private enum ArtworkImageDecoder {
    static func decode(
        _ data: Data,
        maxPixelSize: Int
    ) async -> SendableArtworkImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                options as CFDictionary
            ) else {
                return nil
            }
            return SendableArtworkImage(image: image)
        }.value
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
            ArtworkView(seed: seed, url: url, cornerRadius: 8)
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

struct TrackRow: View {
    let track: Track
    var index: Int? = nil
    var showsArtist: Bool = true

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Button {
            play()
        } label: {
            HStack(spacing: 12) {
                if let index {
                    Text("\(index)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                } else {
                    ArtworkView(seed: track.coverSeed, url: track.coverURL, cornerRadius: 4, showsNote: false)
                        .frame(width: 40, height: 40)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .foregroundStyle(isCurrent ? Color.pink : .primary)
                        .lineLimit(1)
                    if showsArtist {
                        Text(track.artistName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if track.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.pink)
                }
                Text(track.duration.mmss)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var isCurrent: Bool {
        player.currentTrack?.sourceKey == track.sourceKey
    }

    private var playbackQueue: [Track] {
        track.album?.orderedTracks ?? [track]
    }

    private func play() {
        player.play(track, in: playbackQueue, context: modelContext)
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
            .font(.caption.weight(.medium))
            .frame(minWidth: 38)
        }
        .menuStyle(.borderlessButton)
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
