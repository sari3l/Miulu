import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

/// QR generation and image decoding stay on this executor, including the first
/// CIContext allocation. Only the finished, immutable CGImage reaches the view.
actor QRCodeRenderer {
    static let shared = QRCodeRenderer()
    private let maximumPixelSize = 600
    private var context: CIContext?
    private var cached: (payload: MusicQRCodePayload, image: RenderedQRCode)?

    func image(for payload: MusicQRCodePayload) -> RenderedQRCode? {
        guard !Task.isCancelled else { return nil }
        if let cached, cached.payload == payload { return cached.image }
        let image: CGImage?
        switch payload {
        case .text(let value):
            image = textQRCode(value)
        case .imageData(let data):
            image = decodedImage(data)
        }
        guard !Task.isCancelled, let image else { return nil }
        let rendered = RenderedQRCode(image: image)
        // A single ticket bounds memory and never writes login data to disk.
        cached = (payload, rendered)
        return rendered
    }

    private func textQRCode(_ value: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(CGFloat(maximumPixelSize) / output.extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if context == nil { context = CIContext(options: [.useSoftwareRenderer: false]) }
        return context?.createCGImage(scaled, from: scaled.extent)
    }

    private func decodedImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

/// CGImage is immutable. Its owning actor does not expose a mutable bitmap or
/// Core Image filter/context across the isolation boundary.
nonisolated struct RenderedQRCode: @unchecked Sendable {
    let image: CGImage
}
