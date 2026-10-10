import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

@main @MainActor
struct QRRenderingChecks {
    static func main() async throws {
        let payload = "https://example.invalid/login?ticket=测试-1234567890"
        guard let rendered = await QRCodeRenderer.shared.image(for: .text(payload)) else {
            preconditionFailure("Login QR code must render")
        }
        precondition(rendered.image.width <= 600 && rendered.image.height <= 600)
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: rendered.image).perform([request])
        precondition(request.results?.first?.payloadStringValue == payload,
                     "Integer scaling must preserve the complete QR payload")
        let cached = await QRCodeRenderer.shared.image(for: .text(payload))
        precondition(cached?.image === rendered.image, "Repeated ticket must reuse the rendered image")
        let invalid = await QRCodeRenderer.shared.image(for: .imageData(Data("bad image".utf8)))
        precondition(invalid == nil)

        let context = CGContext(data: nil, width: 4_000, height: 4_000,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4_000, height: 4_000))
        let bytes = NSMutableData()
        let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        let decoded = await QRCodeRenderer.shared.image(for: .imageData(bytes as Data))
        precondition(decoded?.image.width == 600 && decoded?.image.height == 600,
                     "Provider images must be decoded at display size rather than at full size")

        let cancelled = Task { await QRCodeRenderer.shared.image(for: .text("cancelled-ticket")) }
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        precondition(cancelledResult == nil, "A cancelled queued ticket must not render or publish")

        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            // A fresh renderer includes the first CIContext initialization.
            let renderer = QRCodeRenderer()
            let result = await renderer.image(for: .text("background-first-context"))
            precondition(result != nil)
            finished.signal()
        }
        precondition(finished.wait(timeout: .now() + 10) == .success,
                     "QR rendering and first CIContext allocation must finish while MainActor is occupied")
        print("PASS: actual QR barcode round trip, bounded decode, cache reuse, cancellation and worker progress while MainActor is blocked")
    }
}
