import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

nonisolated enum PyncmdSource: String, Sendable { case netease, joox }

// Stub only transport. Palette extraction, image decoding, cache identity and
// the actual SwiftUI backdrop all run through production code.
actor RemoteArtworkCache {
    static let shared = RemoteArtworkCache()
    private(set) var calls = 0
    func data(for url: URL) async throws -> Data {
        calls += 1
        try await Task.sleep(for: .milliseconds(40))
        if url.lastPathComponent == "failure" { throw URLError(.cannotLoadFromNetwork) }
        return backdropFixtureData(blue: url.query == "blue")
    }
}
actor PyncmdArtworkCache {
    static let shared = PyncmdArtworkCache()
    private(set) var calls = 0
    func data(for request: PyncmdArtworkRequest) async throws -> Data {
        calls += 1
        try await Task.sleep(for: .milliseconds(40))
        return backdropFixtureData(blue: false)
    }
}
enum ArtworkPalette {
    static func colors(from seed: String) -> [Color] {
        seed == "one" ? [.red, .yellow, .green, .blue] : [.blue, .purple, .cyan, .orange]
    }
}

nonisolated func backdropFixtureData(blue: Bool) -> Data {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: blue ? 0.1 : 0.8, green: 0.2, blue: blue ? 0.8 : 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

@main struct ArtworkBackdropChecks {
    @MainActor static func main() async {
        let provider = ArtworkBackdropPaletteProvider.shared
        await provider.clear()
        let reference = "https://example.com/artwork"
        precondition(provider.cachedPalette(for: reference) == nil)
        let cold = pixels(reference: reference, seed: "one")
        precondition(cold == pixels(reference: reference, seed: "two"),
                     "Unloaded real artwork must use a neutral surface, not seed colors")

        let palettes = await withTaskGroup(of: ArtworkBackdropPalette?.self) { group in
            for _ in 0..<20 { group.addTask { await provider.palette(for: reference) } }
            var result: [ArtworkBackdropPalette?] = []
            for await palette in group { result.append(palette) }
            return result
        }
        let warm = provider.cachedPalette(for: reference)
        precondition(warm?.colors.count == 4 && palettes.allSatisfy { $0 == warm })
        let calls = await RemoteArtworkCache.shared.calls
        precondition(calls == 1, "Prewarming and opening must coalesce extraction")
        precondition(provider.cachedPalette(for: "  \(reference)  ") == warm)

        // ImageRenderer does not run the view's async task. This verifies the
        // same production view resolves its cached cover colors synchronously.
        let firstFrame = pixels(reference: reference, seed: "one")
        precondition(firstFrame != cold, "A warm page must render cover colors on its first frame")
        for _ in 0..<5 {
            precondition(pixels(reference: reference, seed: "two") == firstFrame,
                         "Reopening must immediately render identical cover colors")
        }
        precondition(provider.cachedPalette(for: reference + "/another") == nil)
        print("PASS: coalesced prewarm, synchronous palette reads, neutral cold frame and identical first frames on reopen")

        let blue = reference + "?blue"
        precondition(provider.cachedPalette(for: blue) == nil)
        let bluePalette = await provider.palette(for: blue)
        precondition(bluePalette != warm && provider.cachedPalette(for: reference) == warm,
                     "Remote query parameters must retain separate artwork identities")
        let small = PyncmdArtworkRequest(source: .netease, id: "cover", size: 96)!.reference
        let large = PyncmdArtworkRequest(source: .netease, id: "cover", size: 800)!.reference
        let internalPalette = await provider.palette(for: small)
        precondition(provider.cachedPalette(for: large) == internalPalette && internalPalette != nil,
                     "Pyncmd sizes must share their first-frame palette")
        _ = await provider.palette(for: large)
        let internalCalls = await PyncmdArtworkCache.shared.calls
        precondition(internalCalls == 1)
        precondition(provider.cachedPalette(for: nil) == nil && provider.cachedPalette(for: "bad") == nil)
        let failed = await provider.palette(for: "https://example.com/failure")
        precondition(failed == nil && provider.cachedPalette(for: "https://example.com/failure") == nil)
        await provider.clear()
        precondition(provider.cachedPalette(for: reference) == nil && provider.cachedPalette(for: large) == nil)
        print("PASS: artwork/query isolation, normalized provider identity, failure and cache clear")
    }

    @MainActor static func pixels(reference: String, seed: String) -> Data {
        let renderer = ImageRenderer(content: ArtworkKeyLightBackdrop(artworkReference: reference, fallbackSeed: seed)
            .frame(width: 64, height: 64))
        let image = renderer.cgImage!
        var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8,
                                    bytesPerRow: 64 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        return Data(bytes)
    }
}
