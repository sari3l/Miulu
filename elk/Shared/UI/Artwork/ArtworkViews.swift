import SwiftUI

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

