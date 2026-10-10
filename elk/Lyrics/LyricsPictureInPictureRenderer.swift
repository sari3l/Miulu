#if os(iOS)
import AVFoundation
import UIKit

/// Render only when the lyric content changes; no screen capture or video file.
actor LyricsPictureInPictureRenderer {
    static let shared = LyricsPictureInPictureRenderer()
    static let width = 640
    private static let spacing: CGFloat = 8
    private static let verticalInset: CGFloat = 12

    func sampleBuffer(content: LiveLyricsContent, at time: CMTime) -> RenderedLyricsFrame? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool { Self.drawSampleBuffer(content: content, at: time) }
    }

    private static func drawSampleBuffer(content: LiveLyricsContent, at time: CMTime) -> RenderedLyricsFrame? {
        let blocks = textBlocks(for: content)
        let height = canvasHeight(for: blocks)
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, attributes as CFDictionary,
                                  &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }

        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        UIColor(white: 0.055, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var y = (CGFloat(height) - contentHeight(for: blocks)) / 2
        for block in blocks {
            block.text.draw(with: CGRect(x: (CGFloat(width) - block.width) / 2, y: y,
                                         width: block.width, height: block.height),
                            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
                            attributes: block.attributes, context: nil)
            y += block.height + spacing
        }

        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescriptionOut: &format
        ) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr else { return nil }
        guard !Task.isCancelled, let sample else { return nil }
        return RenderedLyricsFrame(sampleBuffer: sample)
    }

    private struct TextBlock {
        let text: NSString
        let attributes: [NSAttributedString.Key: Any]
        let width: CGFloat
        let height: CGFloat
    }

    private static func textBlocks(for content: LiveLyricsContent) -> [TextBlock] {
        [
            textBlock("\(content.title) · \(content.artist)", width: 584, maximumLines: 1,
                      fontSize: 18, minimumSize: 18, weight: .medium, color: .white.withAlphaComponent(0.55)),
            textBlock(content.line, width: 584, maximumLines: 2,
                      fontSize: 36, minimumSize: 24, weight: .semibold, color: .white),
            textBlock(content.secondaryLine, width: 584, maximumLines: 2,
                      fontSize: 24, minimumSize: 18, weight: .regular, color: .white.withAlphaComponent(0.65)),
        ].compactMap { $0 }
    }

    private static func contentHeight(for blocks: [TextBlock]) -> CGFloat {
        blocks.reduce(0) { $0 + $1.height } + CGFloat(max(0, blocks.count - 1)) * spacing
    }

    private static func canvasHeight(for blocks: [TextBlock]) -> Int {
        // Trim the actual video frame, including the empty area outside text.
        // Keep dimensions even for the video renderer.
        Int(ceil((contentHeight(for: blocks) + verticalInset * 2) / 2)) * 2
    }

    private static func textBlock(_ text: String, width: CGFloat, maximumLines: Int,
                                  fontSize: CGFloat, minimumSize: CGFloat,
                                  weight: UIFont.Weight, color: UIColor) -> TextBlock? {
        guard !text.isEmpty else { return nil }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = .standard
        paragraph.lineSpacing = 2
        var size = fontSize
        var attributes: [NSAttributedString.Key: Any] = [:]
        var bounds = CGRect.zero
        var maximumHeight: CGFloat = 0
        repeat {
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            // Fit whole lines at the preferred size before reducing the font.
            // A fixed pixel cap can squeeze out the second line or clip its baseline.
            maximumHeight = ceil(font.lineHeight * CGFloat(maximumLines)
                                 + paragraph.lineSpacing * CGFloat(maximumLines - 1))
            attributes = [.font: font,
                          .foregroundColor: color, .paragraphStyle: paragraph]
            bounds = (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
            if bounds.height <= maximumHeight || size <= minimumSize { break }
            size -= 2
        } while true
        // Preserve word wrapping for drawing, just as when measuring. Changing
        // this to truncatingTail draws one line inside the reserved two-line box.
        // The drawing option truncates only the last visible line if still too long.
        let height = min(maximumHeight, ceil(bounds.height))
        var drawingWidth = width
        if maximumLines > 1, bounds.height <= maximumHeight,
           bounds.height > maximumHeight / CGFloat(maximumLines) {
            // Balance centered multiline text by finding the narrowest box
            // with the same line count. Let the text system choose word/CJK breaks.
            var lower = width / CGFloat(maximumLines)
            var upper = width
            while upper - lower > 1 {
                let candidate = (lower + upper) / 2
                let measured = (text as NSString).boundingRect(
                    with: CGSize(width: candidate, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
                if ceil(measured.height) <= height { upper = candidate } else { lower = candidate }
            }
            drawingWidth = ceil(upper)
        }
        return TextBlock(text: text as NSString, attributes: attributes, width: drawingWidth, height: height)
    }
}

/// The worker transfers the completed sample exactly once and retains no
/// mutable pixel-buffer alias. AVFoundation owns it after the UI enqueues it.
nonisolated struct RenderedLyricsFrame: @unchecked Sendable {
    let sampleBuffer: CMSampleBuffer
}

/// Cancelling a render cannot interrupt Core Graphics halfway through a draw.
/// Gate publication separately so a completed old song/seek/start never wins.
@MainActor
final class LyricsPictureInPictureFrameScheduler {
    typealias Render = @Sendable (LiveLyricsContent, CMTime) async -> RenderedLyricsFrame?
    private let render: Render
    private var revision = 0
    private var task: Task<Void, Never>?

    convenience init() {
        self.init { content, time in
            await LyricsPictureInPictureRenderer.shared.sampleBuffer(content: content, at: time)
        }
    }

    init(render: @escaping Render) {
        self.render = render
    }

    deinit { task?.cancel() }

    func submit(content: LiveLyricsContent, at time: CMTime,
                completion: @escaping @MainActor (RenderedLyricsFrame?) -> Void) {
        cancel()
        let requestedRevision = revision
        let render = render
        task = Task { [weak self] in
            let frame = await render(content, time)
            guard !Task.isCancelled, let self,
                  self.revision == requestedRevision else { return }
            self.task = nil
            completion(frame)
        }
    }

    func cancel() {
        revision &+= 1
        task?.cancel()
        task = nil
    }
}
#endif
