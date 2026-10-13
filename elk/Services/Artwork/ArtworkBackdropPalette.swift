import CoreGraphics
import Foundation

/// An sRGB color prepared for use as one of the lights in a dark artwork backdrop.
nonisolated struct ArtworkBackdropColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }
}

nonisolated struct ArtworkBackdropPalette: Equatable, Sendable {
    let colors: [ArtworkBackdropColor]
}

nonisolated enum ArtworkBackdropPaletteError: Error, Sendable {
    case invalidReference
    case imageDecodingFailed
    case noUsableColors
}

/// Loads artwork through the shared artwork caches and derives four distinct,
/// dark-backdrop colors from its visible pixels.
///
/// Results are cached by the normalized artwork identity. Decode dimensions are
/// deliberately not part of the key, so callers displaying the same cover at
/// different sizes share one palette extraction.
actor ArtworkBackdropPaletteProvider {
    static let shared = ArtworkBackdropPaletteProvider()

    nonisolated private static let analysisPointSize: CGFloat = 96

    nonisolated private let palettes = ArtworkBackdropPaletteCache()
    private var inFlight: [String: InFlightArtworkBackdropPalette] = [:]

    private init() {}

    /// A rebuilt player can use its cover colors on the very first frame.
    /// This reads only the bounded, thread-safe memory cache; it never decodes.
    nonisolated func cachedPalette(for reference: String?) -> ArtworkBackdropPalette? {
        guard let reference,
              let request = ArtworkImageRequest(
                reference: reference,
                targetSize: Self.analysisPointSize,
                displayScale: 1
              ),
              let colors = palettes.colors(for: Self.paletteCacheKey(for: request))
        else { return nil }
        return ArtworkBackdropPalette(colors: colors)
    }

    func palette(for reference: String) async -> ArtworkBackdropPalette? {
        guard let request = ArtworkImageRequest(
            reference: reference,
            targetSize: Self.analysisPointSize,
            displayScale: 1
        ) else {
            return nil
        }
        do {
            return ArtworkBackdropPalette(colors: try await colors(for: request))
        } catch {
            return nil
        }
    }

    func clear() {
        let pending = inFlight.values.map(\.task)
        inFlight.removeAll(keepingCapacity: false)
        palettes.clear()
        for task in pending {
            task.cancel()
        }
    }

    private func colors(for request: ArtworkImageRequest) async throws -> [ArtworkBackdropColor] {
        let key = Self.paletteCacheKey(for: request)
        if let cached = palettes.colors(for: key) {
            return cached
        }

        let pending: InFlightArtworkBackdropPalette
        if let existing = inFlight[key] {
            pending = existing
        } else {
            let analysisRequest = ArtworkImageRequest(
                reference: request.reference,
                targetSize: Self.analysisPointSize,
                displayScale: 1
            ) ?? request
            pending = InFlightArtworkBackdropPalette(
                id: UUID(),
                task: Task.detached(priority: .utility) {
                    try await Self.loadAndExtractColors(for: analysisRequest)
                }
            )
            inFlight[key] = pending
        }

        do {
            let colors = try await pending.task.value
            if inFlight[key]?.id == pending.id {
                palettes.insert(colors, for: key)
                inFlight[key] = nil
            }
            try Task.checkCancellation()
            return colors
        } catch {
            if inFlight[key]?.id == pending.id {
                inFlight[key] = nil
            }
            throw error
        }
    }

    /// Pyncmd image size is a transport detail, not an artwork identity. Remote
    /// references remain lossless because query parameters can identify a
    /// genuinely different image at a provider.
    nonisolated private static func paletteCacheKey(
        for request: ArtworkImageRequest
    ) -> String {
        if let pyncmd = PyncmdArtworkRequest(reference: request.reference) {
            return "pyncmd:\(pyncmd.source.rawValue):\(pyncmd.id)"
        }
        return "remote:\(request.reference)"
    }

    nonisolated private static func loadAndExtractColors(
        for request: ArtworkImageRequest
    ) async throws -> [ArtworkBackdropColor] {
        let data: Data
        if let pyncmdRequest = PyncmdArtworkRequest(reference: request.reference) {
            data = try await PyncmdArtworkCache.shared.data(for: pyncmdRequest)
        } else {
            guard let url = URL(string: request.reference) else {
                throw ArtworkBackdropPaletteError.invalidReference
            }
            data = try await RemoteArtworkCache.shared.data(for: url)
        }

        try Task.checkCancellation()
        guard let image = await ArtworkImagePipeline.shared.image(
            data: data,
            for: request
        ) else {
            throw ArtworkBackdropPaletteError.imageDecodingFailed
        }
        try Task.checkCancellation()

        let sendableImage = SendableBackdropImage(image: image)
        return try await Task.detached(priority: .utility) {
            try Self.extractColors(from: sendableImage.image)
        }.value
    }

    nonisolated private static func extractColors(
        from image: CGImage
    ) throws -> [ArtworkBackdropColor] {
        let side = 72
        let bytesPerPixel = 4
        let bytesPerRow = side * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: side * bytesPerRow)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                    | CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            throw ArtworkBackdropPaletteError.imageDecodingFailed
        }

        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        var bins: [Int: ColorAccumulator] = [:]
        bins.reserveCapacity(512)

        for offset in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            let alpha = Double(pixels[offset + 3]) / 255
            guard alpha >= 0.35 else { continue }

            // The context contains premultiplied RGBA, so recover straight sRGB
            // before filtering and accumulating colors.
            let red = min(Double(pixels[offset]) / 255 / alpha, 1)
            let green = min(Double(pixels[offset + 1]) / 255 / alpha, 1)
            let blue = min(Double(pixels[offset + 2]) / 255 / alpha, 1)
            let maximum = max(red, green, blue)
            let minimum = min(red, green, blue)
            let luma = red * 0.2126 + green * 0.7152 + blue * 0.0722

            // Pure shadows/highlights describe lighting or transparent padding,
            // not the useful chroma of a cover.
            guard maximum >= 0.08,
                  luma >= 0.035,
                  !(luma > 0.92 && maximum - minimum < 0.16)
            else { continue }

            let redBucket = min(Int(red * 15), 15)
            let greenBucket = min(Int(green * 15), 15)
            let blueBucket = min(Int(blue * 15), 15)
            let key = (redBucket << 8) | (greenBucket << 4) | blueBucket
            bins[key, default: ColorAccumulator()].add(
                red: red,
                green: green,
                blue: blue,
                saturation: maximum - minimum
            )
        }

        guard !bins.isEmpty else {
            throw ArtworkBackdropPaletteError.noUsableColors
        }

        let candidates = bins.values
            .map { accumulator -> ColorCandidate in
                let count = Double(accumulator.count)
                let source = ArtworkBackdropColor(
                    red: accumulator.red / count,
                    green: accumulator.green / count,
                    blue: accumulator.blue / count
                )
                let averageSaturation = accumulator.saturation / count
                return ColorCandidate(
                    color: backdropColor(from: source),
                    score: count * (0.72 + averageSaturation * 1.45)
                )
            }
            .sorted { lhs, rhs in
                if lhs.score == rhs.score {
                    return lhs.color.packedValue < rhs.color.packedValue
                }
                return lhs.score > rhs.score
            }

        var selected: [ArtworkBackdropColor] = []
        if let dominant = candidates.first {
            selected.append(dominant.color)
        }

        // Greedy farthest-point selection protects the backdrop from collapsing
        // into four barely distinguishable shades of the dominant bin.
        while selected.count < 4 {
            let remaining = candidates.filter { candidate in
                selected.allSatisfy { colorDistance(candidate.color, $0) >= 0.115 }
            }
            guard let next = remaining.max(by: { lhs, rhs in
                diversityScore(lhs, selected: selected)
                    < diversityScore(rhs, selected: selected)
            }) else { break }
            selected.append(next.color)
        }

        guard let base = selected.first else {
            throw ArtworkBackdropPaletteError.noUsableColors
        }
        appendDerivedColors(to: &selected, base: base)
        return Array(selected.prefix(4))
    }

    nonisolated private static func diversityScore(
        _ candidate: ColorCandidate,
        selected: [ArtworkBackdropColor]
    ) -> Double {
        let nearestDistance = selected
            .map { colorDistance(candidate.color, $0) }
            .min() ?? 1
        return log1p(candidate.score) * (0.30 + nearestDistance * nearestDistance)
    }

    nonisolated private static func appendDerivedColors(
        to colors: inout [ArtworkBackdropColor],
        base: ArtworkBackdropColor
    ) {
        let hsv = HSV(rgb: base)
        let variants: [(Double, Double, Double)]
        if hsv.saturation < 0.10 {
            variants = [
                (hsv.hue, hsv.saturation, 0.26),
                (hsv.hue, hsv.saturation, 0.39),
                (hsv.hue, hsv.saturation, 0.53),
                (hsv.hue, hsv.saturation, 0.66),
            ]
        } else {
            variants = [
                (hsv.hue + 0.085, min(hsv.saturation * 1.12, 0.92), 0.63),
                (hsv.hue - 0.105, min(hsv.saturation * 0.92, 0.86), 0.40),
                (hsv.hue + 0.18, min(hsv.saturation * 1.04, 0.90), 0.52),
                (hsv.hue - 0.19, min(hsv.saturation * 0.82, 0.82), 0.30),
                (hsv.hue + 0.50, min(hsv.saturation * 0.78, 0.78), 0.46),
            ]
        }

        for variant in variants where colors.count < 4 {
            let candidate = ArtworkBackdropColor(
                hsvHue: variant.0,
                saturation: variant.1,
                value: variant.2
            )
            if colors.allSatisfy({ colorDistance(candidate, $0) >= 0.115 }) {
                colors.append(candidate)
            }
        }

        // Brightness-separated fallbacks make the four-color contract total for
        // extremely flat artwork while remaining anchored to its dominant hue.
        for value in stride(from: 0.24, through: 0.72, by: 0.08) where colors.count < 4 {
            let candidate = ArtworkBackdropColor(
                hsvHue: hsv.hue,
                saturation: hsv.saturation,
                value: value
            )
            if colors.allSatisfy({ colorDistance(candidate, $0) >= 0.10 }) {
                colors.append(candidate)
            }
        }

        if colors.count < 4 {
            colors = [0.24, 0.38, 0.52, 0.66].map {
                ArtworkBackdropColor(
                    hsvHue: hsv.hue,
                    saturation: hsv.saturation,
                    value: $0
                )
            }
        }
    }

    nonisolated private static func backdropColor(
        from source: ArtworkBackdropColor
    ) -> ArtworkBackdropColor {
        let hsv = HSV(rgb: source)
        let saturation = min(hsv.saturation * 1.16, 0.90)
        let value = min(max(hsv.value * 0.72, 0.24), 0.64)
        return ArtworkBackdropColor(
            hsvHue: hsv.hue,
            saturation: saturation,
            value: value
        )
    }

    nonisolated private static func colorDistance(
        _ lhs: ArtworkBackdropColor,
        _ rhs: ArtworkBackdropColor
    ) -> Double {
        let red = lhs.red - rhs.red
        let green = lhs.green - rhs.green
        let blue = lhs.blue - rhs.blue
        return sqrt(red * red + green * green + blue * blue)
    }
}

nonisolated private struct ColorAccumulator {
    var red = 0.0
    var green = 0.0
    var blue = 0.0
    var saturation = 0.0
    var count = 0

    mutating func add(red: Double, green: Double, blue: Double, saturation: Double) {
        self.red += red
        self.green += green
        self.blue += blue
        self.saturation += saturation
        count += 1
    }
}

nonisolated private struct ColorCandidate {
    let color: ArtworkBackdropColor
    let score: Double
}

nonisolated private struct HSV {
    let hue: Double
    let saturation: Double
    let value: Double

    init(rgb: ArtworkBackdropColor) {
        let maximum = max(rgb.red, rgb.green, rgb.blue)
        let minimum = min(rgb.red, rgb.green, rgb.blue)
        let delta = maximum - minimum
        value = maximum
        saturation = maximum == 0 ? 0 : delta / maximum

        guard delta > 0 else {
            hue = 0
            return
        }
        let rawHue: Double
        if maximum == rgb.red {
            rawHue = (rgb.green - rgb.blue) / delta
        } else if maximum == rgb.green {
            rawHue = (rgb.blue - rgb.red) / delta + 2
        } else {
            rawHue = (rgb.red - rgb.green) / delta + 4
        }
        let normalized = rawHue / 6
        hue = normalized < 0 ? normalized + 1 : normalized
    }
}

nonisolated private extension ArtworkBackdropColor {
    init(hsvHue: Double, saturation: Double, value: Double) {
        let hue = hsvHue - floor(hsvHue)
        let chroma = value * saturation
        let sector = hue * 6
        let intermediate = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let offset = value - chroma

        let components: (Double, Double, Double)
        switch sector {
        case 0..<1: components = (chroma, intermediate, 0)
        case 1..<2: components = (intermediate, chroma, 0)
        case 2..<3: components = (0, chroma, intermediate)
        case 3..<4: components = (0, intermediate, chroma)
        case 4..<5: components = (intermediate, 0, chroma)
        default: components = (chroma, 0, intermediate)
        }
        self.init(
            red: components.0 + offset,
            green: components.1 + offset,
            blue: components.2 + offset
        )
    }

    var packedValue: Int {
        (Int(red * 255) << 16) | (Int(green * 255) << 8) | Int(blue * 255)
    }
}

/// NSCache synchronizes its own reads, writes and eviction. The only mutable
/// storage lives inside that cache; boxes contain immutable Sendable colors.
nonisolated private final class ArtworkBackdropPaletteCache: @unchecked Sendable {
    private let storage = NSCache<NSString, ArtworkBackdropPaletteBox>()

    init() { storage.countLimit = 256 }

    func colors(for key: String) -> [ArtworkBackdropColor]? {
        storage.object(forKey: key as NSString)?.colors
    }

    func insert(_ colors: [ArtworkBackdropColor], for key: String) {
        storage.setObject(ArtworkBackdropPaletteBox(colors: colors), forKey: key as NSString)
    }

    func clear() { storage.removeAllObjects() }
}

nonisolated private final class ArtworkBackdropPaletteBox: NSObject {
    let colors: [ArtworkBackdropColor]

    init(colors: [ArtworkBackdropColor]) {
        self.colors = colors
    }
}

nonisolated private struct InFlightArtworkBackdropPalette: Sendable {
    let id: UUID
    let task: Task<[ArtworkBackdropColor], Error>
}

nonisolated private struct SendableBackdropImage: @unchecked Sendable {
    let image: CGImage
}
