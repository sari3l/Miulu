import CoreGraphics
import Foundation
import ImageIO

nonisolated enum PyncmdSource: String, Sendable { case netease, joox }

@main
struct ArtworkTransitionCacheProbe {
    static func main() async {
        let pipeline = ArtworkImagePipeline.shared
        pipeline.clear()
        let data = imageData()
        await verifyLocalPlaylistArtwork(data: data, pipeline: pipeline)
        await verifyCardDecodeSizes(data: data, pipeline: pipeline)
        await verifyAppleMusicBorders(pipeline: pipeline)
        let thumbnail = request("https://example.com/cover.jpg", size: 40)
        let hero = request("https://example.com/cover.jpg", size: 800)
        let other = request("https://example.com/other.jpg", size: 800)

        precondition(pipeline.cachedPreviewImage(for: hero) == nil)
        let smallImage = await pipeline.image(data: data, for: thumbnail)!
        precondition(smallImage.width == thumbnail.maximumPixelSize)
        precondition(pipeline.cachedImage(for: hero) == nil,
                     "A preview must not satisfy the exact-size decode request")
        precondition(pipeline.cachedPreviewImage(for: hero) === smallImage,
                     "Opening from a thumbnail must have artwork on its first frame")
        precondition(pipeline.cachedPreviewImage(for: other) == nil,
                     "Changing artwork must never borrow a different song's image")

        let largeImage = await pipeline.image(data: data, for: hero)!
        precondition(largeImage.width == hero.maximumPixelSize,
                     "The initial preview must still upgrade to the hero resolution")
        precondition(pipeline.cachedImage(for: hero) === largeImage)
        let intermediate = request("https://example.com/cover.jpg", size: 260)
        precondition(pipeline.cachedPreviewImage(for: intermediate) === largeImage,
                     "An uncached size should prefer the best resident rendition")

        // Pyncmd may cap image size between the normal decode buckets.
        let internalURL = PyncmdArtworkRequest(source: .netease, id: "cover-a", size: 350)!.reference
        let internalHero = request(internalURL, size: 800)
        let internalSmall = request(internalURL, size: 40)
        let capped = await pipeline.image(data: data, for: internalHero)!
        precondition(capped.width == 350)
        precondition(pipeline.cachedPreviewImage(for: internalSmall) === capped,
                     "Non-bucket provider limits must remain discoverable on return")

        pipeline.clear()
        precondition(pipeline.cachedPreviewImage(for: hero) == nil)
        precondition(pipeline.cachedPreviewImage(for: internalSmall) == nil,
                     "Clearing the cache must also clear transition previews")
        print("PASS: thumbnail-to-hero continuity, exact-size upgrade, source isolation, bounded-cache reuse and clear")
    }

    private static func verifyLocalPlaylistArtwork(data: Data, pipeline: ArtworkImagePipeline) async {
        do {
            let store = LocalPlaylistArtworkStore.shared
            let prepared = try await store.prepare(data)
            let reference = try await store.save(prepared)
            let bytes = try await LocalPlaylistArtworkStore().data(for: reference)
            precondition(bytes == prepared, "Custom covers remain readable by a fresh store instance")
            let cover = ArtworkImageRequest(reference: reference, targetSize: 900, displayScale: 3)!
            let image = await pipeline.image(data: bytes, for: cover)!
            precondition(image.width <= 1200 && image.height <= 1200, "Selected images are downsampled before persistence")
            precondition(ArtworkImageRequest(reference: "playlist-artwork:../../invalid", targetSize: 100, displayScale: 2) == nil)
            await store.remove(reference)
            do { _ = try await store.data(for: reference); preconditionFailure("Cover should be removed") } catch { }
            do { _ = try await store.prepare(Data("invalid image".utf8)); preconditionFailure("Invalid data should be rejected") } catch { }
            print("PASS: custom playlist artwork persists, decodes through shared pipeline, downsamples and rejects invalid images")
        } catch { preconditionFailure("Custom artwork failed: \(error)") }
    }

    private static func verifyAppleMusicBorders(pipeline: ArtworkImagePipeline) async {
        let prefix = "https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/fixture/"
        let framed = framedImageData(horizontal: 20, vertical: 8)
        let apple = request(prefix + "framed.png/256x256bb.png", size: 256)
        let cropped = await pipeline.image(data: framed, for: apple)!
        precondition(cropped.width == 216 && cropped.height == 240,
                     "Apple's white frame is removed before the shared view fills its square")
        precondition(pipeline.cachedPreviewImage(for: request(apple.reference, size: 42)) === cropped,
                     "Search cards and larger surfaces must share the corrected rendition")
        let other = await pipeline.image(data: framed, for: request("https://example.com/framed.png", size: 256))!
        precondition(other.width == 256 && other.height == 256, "Other providers retain their original artwork")
        let plain = await pipeline.image(data: imageData(), for: request(prefix + "plain.png/256x256bb.png", size: 256))!
        precondition(plain.width == 256 && plain.height == 256, "Borderless Apple artwork remains unchanged")
        for (name, border) in [("white", 128), ("wide", 48)] {
            let untouched = await pipeline.image(data: framedImageData(horizontal: border, vertical: border),
                for: request(prefix + name + ".png/256x256bb.png", size: 256))!
            precondition(untouched.width == 256 && untouched.height == 256,
                         "White images and broad white artwork must not be cropped")
        }
        print("PASS: Apple artwork border removal, corrected cache reuse, other-provider isolation and white/borderless artwork preservation")
    }

    private static func framedImageData(horizontal: Int, vertical: Int) -> Data {
        let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: horizontal, y: vertical, width: 256 - horizontal * 2, height: 256 - vertical * 2))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func verifyCardDecodeSizes(data: Data, pipeline: ArtworkImagePipeline) async {
        let reference = "https://example.com/card-size-fixture.jpg"
        let oldPlaylist = request(reference, size: 680, scale: 3)
        let oldAlbum = request(reference, size: 440, scale: 3)
        let playlist = request(reference, size: 240, scale: 3)
        let album = request(reference, size: 168, scale: 3)
        precondition(oldPlaylist.maximumPixelSize == 1200 && oldAlbum.maximumPixelSize == 1200)
        precondition(oldPlaylist.cacheKey == oldAlbum.cacheKey)
        precondition(playlist.maximumPixelSize == 800 && album.maximumPixelSize == 512)

        // Exercise ImageIO through the real decode coordinator. The 2048px
        // source is large enough that all requested resolutions are available.
        let oversized = await pipeline.image(data: data, for: oldPlaylist)!
        let playlistImage = await pipeline.image(data: data, for: playlist)!
        let albumImage = await pipeline.image(data: data, for: album)!
        precondition(oversized.width == 1200 && oversized.height == 1200)
        precondition(playlistImage.width == 800 && playlistImage.height == 800)
        precondition(albumImage.width == 512 && albumImage.height == 512)
        let oldCost = oversized.bytesPerRow * oversized.height
        let playlistCost = playlistImage.bytesPerRow * playlistImage.height
        let albumCost = albumImage.bytesPerRow * albumImage.height
        precondition(playlistCost * 2 < oldCost, "240pt cards should use under half the old decoded allocation")
        precondition(albumCost * 4 < oldCost, "168pt cards should use under a quarter of the old decoded allocation")
        let playlistReduction = 100 * (1 - Double(playlistCost) / Double(oldCost))
        let albumReduction = 100 * (1 - Double(albumCost) / Double(oldCost))
        print("PASS: actual card decode 1200→800/512px; bytesPerRow×height \(oldCost)→\(playlistCost)/\(albumCost), savings \(String(format: "%.1f", playlistReduction))%/\(String(format: "%.1f", albumReduction))%")

        // These are the actual dimensions a card passes to the request API,
        // not a replica of its SwiftUI layout. Both orientations require the
        // same long-edge resolution; a portrait featured cover needs its height.
        for bounds in [CGSize(width: 240, height: 168), CGSize(width: 168, height: 240)] {
            let card = request(reference, size: max(bounds.width, bounds.height), scale: 3)
            let image = await pipeline.image(data: data, for: card)!
            precondition(card.maximumPixelSize == 800 && image.width == 800)
            precondition(image === playlistImage, "Equivalent rectangular bounds should reuse the same rendition")
        }
        let featuredBounds = CGSize(width: 250, height: 250 / 0.88)
        let featured = request(reference, size: max(featuredBounds.width, featuredBounds.height), scale: 3)
        let featuredImage = await pipeline.image(data: data, for: featured)!
        precondition(featured.maximumPixelSize == 1200 && featuredImage.width == 1200,
                     "A portrait card must preserve its longer-edge resolution")
        precondition(request(reference, size: featuredBounds.width, scale: 3).maximumPixelSize == 800,
                     "This fixture must distinguish max-dimension sizing from width-only sizing")
        print("PASS: landscape/portrait max-dimension requests share exact images; 0.88-aspect featured cards retain required resolution")
    }

    private static func request(_ reference: String, size: CGFloat, scale: CGFloat = 1) -> ArtworkImageRequest {
        ArtworkImageRequest(reference: reference, targetSize: size, displayScale: scale)!
    }

    private static func imageData() -> Data {
        let context = CGContext(data: nil, width: 2048, height: 2048, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2048, height: 2048))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
