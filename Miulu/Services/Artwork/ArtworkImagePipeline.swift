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
    let sourcePixelLimit: Int
    static let pixelBuckets = [32, 64, 96, 128, 256, 512, 800, 1_200]

    init?(reference: String, targetSize: CGFloat, displayScale: CGFloat) {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.isEmpty else { return nil }

        let normalizedReference: String
        let sourceLimit: Int
        if let request = PyncmdArtworkRequest(reference: reference) {
            normalizedReference = request.reference
            sourceLimit = request.size
        } else if reference.hasPrefix("playlist-artwork:"),
                  let id = UUID(uuidString: String(reference.dropFirst("playlist-artwork:".count))) {
            normalizedReference = "playlist-artwork:" + id.uuidString
            sourceLimit = 1_200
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
        self.sourcePixelLimit = sourceLimit
    }

    private static func pixelBucket(for requestedPixels: Int) -> Int {
        return pixelBuckets.first(where: { $0 >= requestedPixels }) ?? 1_200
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
    private let decodeGate = ArtworkRequestGate(limit: 2)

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

    /// A transition can need a different decode size on its very first frame.
    /// Reuse any resident rendition of the same reference while the exact-size
    /// decode still runs. Probe the finite buckets in the existing bounded cache
    /// instead of retaining a second, potentially unbounded collection of images.
    func cachedPreviewImage(for request: ArtworkImageRequest) -> CGImage? {
        if let exact = cachedImage(for: request) { return exact }
        for bucket in ArtworkImageRequest.pixelBuckets.reversed() {
            let pixels = min(bucket, request.sourcePixelLimit)
            let key = "\(request.reference)#pixels=\(pixels)"
            if let image = images.object(forKey: key as NSString)?.image { return image }
        }
        return nil
    }

    func image(
        data: Data,
        for request: ArtworkImageRequest
    ) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedImage(for: request) {
            return cached
        }

        let consumerID = UUID()
        let decode = decodeTask(data: data, for: request, consumerID: consumerID)
        let decoded = await withTaskCancellationHandler {
            await decode.task.value
        } onCancel: {
            self.cancelConsumer(consumerID, decodeID: decode.id, cacheKey: request.cacheKey)
        }
        completeDecode(decode, decoded: decoded, cacheKey: request.cacheKey)
        guard !Task.isCancelled else { return nil }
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
        for request: ArtworkImageRequest,
        consumerID: UUID
    ) -> InFlightDecode {
        inFlightLock.withLock {
            if var existing = inFlight[request.cacheKey] {
                existing.consumers.insert(consumerID)
                inFlight[request.cacheKey] = existing
                return existing
            }

            let maximumPixelSize = request.maximumPixelSize
            let reference = request.reference
            let gate = decodeGate
            let decode = InFlightDecode(
                id: UUID(),
                task: Task.detached(priority: .utility) {
                    try? await gate.withPermit {
                        try Task.checkCancellation()
                        return Self.decode(data, maximumPixelSize: maximumPixelSize, reference: reference)
                    }
                },
                consumers: [consumerID]
            )
            inFlight[request.cacheKey] = decode
            return decode
        }
    }

    private func cancelConsumer(_ consumerID: UUID, decodeID: UUID, cacheKey: String) {
        let cancelled = inFlightLock.withLock { () -> Task<SendableArtworkImage?, Never>? in
            guard var pending = inFlight[cacheKey], pending.id == decodeID else { return nil }
            pending.consumers.remove(consumerID)
            if pending.consumers.isEmpty {
                inFlight[cacheKey] = nil
                return pending.task
            }
            inFlight[cacheKey] = pending
            return nil
        }
        cancelled?.cancel()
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
        maximumPixelSize: Int,
        reference: String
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
        return SendableArtworkImage(image: AppleMusicArtworkCrop.image(image, reference: reference))
    }
}

/// Some Apple covers include a narrow white frame in the asset itself. Trim only
/// uniform, opaque borders on all four sides; keep raw cached bytes unchanged.
nonisolated private enum AppleMusicArtworkCrop {
    static func image(_ image: CGImage, reference: String) -> CGImage {
        guard let url = URL(string: reference),
              url.host?.lowercased().hasSuffix(".mzstatic.com") == true,
              url.path.hasPrefix("/image/thumb/Music"),
              image.width >= 32, image.height >= 32,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                  bitsPerComponent: 8, bytesPerRow: image.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { return image }
        let width = image.width, height = image.height
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func isWhite(_ x: Int, _ y: Int) -> Bool {
            let offset = y * context.bytesPerRow + x * 4
            return pixels[offset] >= 245 && pixels[offset + 1] >= 245
                && pixels[offset + 2] >= 245 && pixels[offset + 3] >= 250
        }
        func rowIsWhite(_ y: Int) -> Bool { (0..<width).allSatisfy { isWhite($0, y) } }
        func columnIsWhite(_ x: Int) -> Bool { (0..<height).allSatisfy { isWhite(x, $0) } }
        let horizontalLimit = width / 8, verticalLimit = height / 8
        var left = 0, right = 0, top = 0, bottom = 0
        while left < horizontalLimit && columnIsWhite(left) { left += 1 }
        while right < horizontalLimit && columnIsWhite(width - right - 1) { right += 1 }
        while top < verticalLimit && rowIsWhite(top) { top += 1 }
        while bottom < verticalLimit && rowIsWhite(height - bottom - 1) { bottom += 1 }
        guard left > 0, right > 0, top > 0, bottom > 0,
              left < horizontalLimit, right < horizontalLimit,
              top < verticalLimit, bottom < verticalLimit,
              abs(left - right) <= 2, abs(top - bottom) <= 2 else { return image }
        let bounds = CGRect(x: left, y: top, width: width - left - right, height: height - top - bottom)
        return image.cropping(to: bounds) ?? image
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
    var consumers: Set<UUID>
}
