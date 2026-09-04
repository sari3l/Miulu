import CoreGraphics
import Foundation
import ImageIO

/// A scale-aware request for a decoded artwork image.
///
/// The reference remains lossless for normal URLs (including their query), while
/// pyncmd references are normalized through `PyncmdArtworkRequest` so equivalent
/// internal references share one decoded image.
nonisolated struct ArtworkImageRequest: Hashable, Sendable {
    let reference: String
    let cacheKey: String
    let maximumPixelSize: Int

    init?(reference: String, targetSize: CGFloat, displayScale: CGFloat) {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.isEmpty else { return nil }

        let normalizedReference: String
        let sourceLimit: Int
        if let request = PyncmdArtworkRequest(reference: reference) {
            normalizedReference = request.reference
            sourceLimit = request.size
        } else {
            guard let components = URLComponents(string: reference),
                  components.scheme?.lowercased() == "https",
                  components.host?.isEmpty == false,
                  components.user == nil,
                  components.password == nil,
                  let url = components.url
            else { return nil }
            normalizedReference = url.absoluteString
            sourceLimit = 1_200
        }

        let pointSize = targetSize.isFinite ? max(1, targetSize) : 160
        let scale = displayScale.isFinite ? max(1, displayScale) : 1
        let requestedPixels = Int(min(ceil(pointSize * scale), 1_200))
        let bucket = Self.pixelBucket(for: requestedPixels)
        let effectiveMaximumPixelSize = min(bucket, sourceLimit)

        self.reference = normalizedReference
        self.cacheKey = "\(normalizedReference)#pixels=\(effectiveMaximumPixelSize)"
        self.maximumPixelSize = effectiveMaximumPixelSize
    }

    private static func pixelBucket(for requestedPixels: Int) -> Int {
        let buckets = [32, 64, 96, 128, 256, 512, 800, 1_200]
        return buckets.first(where: { $0 >= requestedPixels }) ?? 1_200
    }
}

/// Process-wide cache and decode coordinator for display-ready artwork.
///
/// `NSCache` provides bounded, pressure-sensitive storage. A small lock protects
/// the in-flight table, allowing synchronous cache reads during SwiftUI body
/// evaluation while coalescing identical asynchronous decodes.
nonisolated final class ArtworkImagePipeline: @unchecked Sendable {
    static let shared = ArtworkImagePipeline()

    private let images = NSCache<NSString, ArtworkImageBox>()
    private let inFlightLock = NSLock()
    private var inFlight: [String: InFlightDecode] = [:]

    private init() {
        let physicalMemory = ProcessInfo.processInfo.physicalMemory
        let proposedLimit = physicalMemory / 128
        let minimumLimit = UInt64(64 * 1_024 * 1_024)
        let maximumLimit = UInt64(128 * 1_024 * 1_024)
        let boundedLimit = min(max(proposedLimit, minimumLimit), maximumLimit)

        images.countLimit = 256
        images.totalCostLimit = Int(boundedLimit)
    }

    /// Synchronous and thread-safe so a reconstructed SwiftUI row can render a
    /// cached image on its first frame instead of flashing its placeholder.
    func cachedImage(for request: ArtworkImageRequest) -> CGImage? {
        images.object(forKey: request.cacheKey as NSString)?.image
    }

    func image(
        data: Data,
        for request: ArtworkImageRequest
    ) async -> CGImage? {
        if let cached = cachedImage(for: request) {
            return cached
        }

        let decode = decodeTask(data: data, for: request)
        let decoded = await decode.task.value
        completeDecode(decode, decoded: decoded, cacheKey: request.cacheKey)
        return decoded?.image
    }

    func clear() {
        let pending = inFlightLock.withLock {
            let pending = inFlight.values.map(\.task)
            inFlight.removeAll(keepingCapacity: false)
            images.removeAllObjects()
            return pending
        }
        for task in pending {
            task.cancel()
        }
    }

    private func decodeTask(
        data: Data,
        for request: ArtworkImageRequest
    ) -> InFlightDecode {
        inFlightLock.withLock {
            if let existing = inFlight[request.cacheKey] {
                return existing
            }

            let maximumPixelSize = request.maximumPixelSize
            let decode = InFlightDecode(
                id: UUID(),
                task: Task.detached(priority: .utility) {
                    Self.decode(data, maximumPixelSize: maximumPixelSize)
                }
            )
            inFlight[request.cacheKey] = decode
            return decode
        }
    }

    private func completeDecode(
        _ decode: InFlightDecode,
        decoded: SendableArtworkImage?,
        cacheKey: String
    ) {
        inFlightLock.withLock {
            guard inFlight[cacheKey]?.id == decode.id else { return }
            if let decoded {
                let cost = decoded.image.bytesPerRow * decoded.image.height
                images.setObject(
                    ArtworkImageBox(image: decoded.image),
                    forKey: cacheKey as NSString,
                    cost: cost
                )
            }
            inFlight[cacheKey] = nil
        }
    }

    private static func decode(
        _ data: Data,
        maximumPixelSize: Int
    ) -> SendableArtworkImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            sourceOptions as CFDictionary
        ) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            return nil
        }
        return SendableArtworkImage(image: image)
    }
}

nonisolated private final class ArtworkImageBox: NSObject {
    let image: CGImage

    init(image: CGImage) {
        self.image = image
    }
}

nonisolated private struct SendableArtworkImage: @unchecked Sendable {
    let image: CGImage
}

nonisolated private struct InFlightDecode: Sendable {
    let id: UUID
    let task: Task<SendableArtworkImage?, Never>
}
