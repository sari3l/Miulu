import SwiftUI

struct ArtworkView: View {
    private static let retryDelays: [Duration] = [
        .milliseconds(750),
        .seconds(2),
    ]

    var seed: String
    var url: String? = nil
    var hexColors: [ColorHex] = []
    var cornerRadius: CGFloat = 8
    var showsNote: Bool = true
    var fallbackSystemImage: String? = nil
    var targetSize: CGFloat = 160
    var placeholderTargetSize: CGFloat? = nil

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
        min(32, max(11, (placeholderTargetSize ?? targetSize) * 0.16))
    }

    private func displayedImage(for request: ArtworkImageRequest) -> CGImage? {
        if let loadedArtwork,
           loadedArtwork.cacheKey == request.cacheKey {
            return loadedArtwork.image
        }
        return ArtworkImagePipeline.shared.cachedPreviewImage(for: request)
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

        for attempt in 0...Self.retryDelays.count {
            do {
                try Task.checkCancellation()
                let data = try await artworkData(
                    for: request,
                    retryFailedRequest: attempt > 0
                )
                try Task.checkCancellation()
                guard let image = await ArtworkImagePipeline.shared.image(
                    data: data,
                    for: request
                ) else {
                    markFailed(request)
                    return
                }
                try Task.checkCancellation()
                guard canCommit(request) else { return }
                loadedArtwork = LoadedArtwork(
                    cacheKey: request.cacheKey,
                    image: image
                )
                loadPhase = .idle
                return
            } catch is CancellationError {
                return
            } catch {
                guard canCommit(request),
                      attempt < Self.retryDelays.count,
                      isRetriableArtworkError(error)
                else {
                    markFailed(request)
                    return
                }

                do {
                    try await Task.sleep(for: Self.retryDelays[attempt])
                } catch {
                    return
                }
            }
        }
    }

    private func artworkData(
        for request: ArtworkImageRequest,
        retryFailedRequest: Bool
    ) async throws -> Data {
        if LocalPlaylistArtworkStore.recognizes(request.reference) {
            return try await LocalPlaylistArtworkStore.shared.data(for: request.reference)
        }
        if let pyncmdRequest = PyncmdArtworkRequest(reference: request.reference) {
            return try await cancellationAwareArtworkData {
                try await PyncmdArtworkCache.shared.data(
                    for: pyncmdRequest,
                    retryFailedRequest: retryFailedRequest
                )
            }
        }

        guard let remoteURL = URL(string: request.reference) else {
            throw RemoteArtworkCacheError.insecureURL
        }
        return try await cancellationAwareArtworkData {
            try await RemoteArtworkCache.shared.data(
                for: remoteURL,
                retryFailedRequest: retryFailedRequest
            )
        }
    }

    private func markFailed(_ request: ArtworkImageRequest) {
        guard canCommit(request) else { return }
        loadPhase = .failed(request.cacheKey)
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

/// Stops this view's load immediately when SwiftUI cancels its task. The
/// shared cache request is still allowed to finish for another visible view
/// and populate the cache, so cancellation cannot create duplicate downloads.
nonisolated private func cancellationAwareArtworkData(
    _ operation: @escaping @Sendable () async throws -> Data
) async throws -> Data {
    let waiter = ArtworkDataWaiter()
    let loader = Task {
        do {
            waiter.resolve(.success(try await operation()))
        } catch {
            waiter.resolve(.failure(error))
        }
    }

    return try await withTaskCancellationHandler {
        try await waiter.value()
    } onCancel: {
        loader.cancel()
        waiter.resolve(.failure(CancellationError()))
    }
}

nonisolated private final class ArtworkDataWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var result: Result<Data, Error>?

    func value() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let result = lock.withLock { () -> Result<Data, Error>? in
                if let result = self.result {
                    return result
                }
                self.continuation = continuation
                return nil
            }
            if let result {
                continuation.resume(with: result)
            }
        }
    }

    func resolve(_ result: Result<Data, Error>) {
        let continuation: CheckedContinuation<Data, Error>? = lock.withLock {
            guard self.result == nil else { return nil }
            self.result = result
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume(with: result)
    }
}

nonisolated private func isRetriableArtworkError(_ error: Error) -> Bool {
    if let error = error as? RemoteArtworkCacheError {
        switch error {
        case .temporarilyUnavailable, .downloadFailed, .invalidResponse:
            return true
        case .insecureURL, .imageTooLarge, .invalidImage:
            return false
        }
    }

    if let error = error as? PyncmdArtworkCacheError {
        switch error {
        case .temporarilyUnavailable, .downloadFailed, .invalidResponse:
            return true
        case .invalidRequest, .insecureArtworkURL, .imageTooLarge, .invalidImage:
            return false
        }
    }

    return true
}

struct CachedRemoteImage<Placeholder: View>: View {
    private var retryDelays: [Duration] {
        [.milliseconds(750), .seconds(2)]
    }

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
        return ArtworkImagePipeline.shared.cachedPreviewImage(for: request)
    }

    private func loadImage(for request: ArtworkImageRequest) async {
        if let cached = ArtworkImagePipeline.shared.cachedImage(for: request) {
            loadedArtwork = LoadedArtwork(cacheKey: request.cacheKey, image: cached)
            return
        }

        guard let url = URL(string: request.reference) else { return }
        for attempt in 0...retryDelays.count {
            do {
                let data = try await cancellationAwareArtworkData {
                    try await RemoteArtworkCache.shared.data(
                        for: url,
                        retryFailedRequest: attempt > 0
                    )
                }
                try Task.checkCancellation()
                guard let image = await ArtworkImagePipeline.shared.image(
                    data: data,
                    for: request
                ) else {
                    return
                }
                try Task.checkCancellation()
                loadedArtwork = LoadedArtwork(cacheKey: request.cacheKey, image: image)
                return
            } catch is CancellationError {
                return
            } catch {
                guard attempt < retryDelays.count,
                      isRetriableArtworkError(error)
                else {
                    // The caller-provided placeholder is also the intentional error state.
                    return
                }
                do {
                    try await Task.sleep(for: retryDelays[attempt])
                } catch {
                    return
                }
            }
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
