#if os(iOS)
import UIKit

/// Each visible item subscribes to the shared artwork pipeline without retaining its template.
@MainActor
final class CarPlayArtworkLoader {
    private var tasks: [String: Task<Void, Never>] = [:]
    private var subscribers: [String: [(UIImage) -> Void]] = [:]

    func load(_ reference: String?, size: CGFloat, scale: CGFloat, apply: @escaping (UIImage) -> Void) {
        guard let reference, let request = ArtworkImageRequest(reference: reference, targetSize: size, displayScale: scale) else { return }
        if let cached = ArtworkImagePipeline.shared.cachedImage(for: request) {
            apply(Self.squareArtwork(cached))
            return
        }
        subscribers[request.cacheKey, default: []].append(apply)
        guard tasks[request.cacheKey] == nil else { return }
        tasks[request.cacheKey] = Task { [weak self] in
            var image: UIImage?
            do {
                let data: Data
                if let source = PyncmdArtworkRequest(reference: request.reference) {
                    data = try await PyncmdArtworkCache.shared.data(for: source)
                } else if let url = URL(string: request.reference) {
                    data = try await RemoteArtworkCache.shared.data(for: url)
                } else { throw RemoteArtworkCacheError.insecureURL }
                try Task.checkCancellation()
                if let decoded = await ArtworkImagePipeline.shared.image(data: data, for: request) {
                    image = Self.squareArtwork(decoded)
                }
            } catch { /* Keep the native placeholder when a cover is unavailable. */ }
            guard !Task.isCancelled, let self else { return }
            let callbacks = subscribers.removeValue(forKey: request.cacheKey) ?? []
            tasks[request.cacheKey] = nil
            if let image { callbacks.forEach { $0(image) } }
        }
    }

    func cancel() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        subscribers.removeAll()
    }

    // CarPlay resizes supplied artwork to its square slots. Crop before handing it
    // over so non-square source images retain their proportions instead of stretching.
    private static func squareArtwork(_ image: CGImage) -> UIImage {
        let side = min(image.width, image.height)
        let rect = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2,
                          width: side, height: side)
        return UIImage(cgImage: image.cropping(to: rect) ?? image)
    }
}
#endif
