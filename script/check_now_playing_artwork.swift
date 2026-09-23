import AppKit
import MediaPlayer

@MainActor
private final class ArtworkSource {
    var requests: [String] = []
    var pending: [Int: CheckedContinuation<MPMediaItemArtwork?, Never>] = [:]

    func load(_ reference: String) async -> MPMediaItemArtwork? {
        let index = requests.count
        requests.append(reference)
        return await withCheckedContinuation { pending[index] = $0 }
    }

    func finish(_ index: Int, with artwork: MPMediaItemArtwork?) {
        pending.removeValue(forKey: index)!.resume(returning: artwork)
    }
}

@main
struct ArtworkProbe {
    @MainActor static func main() async {
        let source = ArtworkSource()
        var changes = 0
        let loader = NowPlayingArtworkLoader(load: { await source.load($0) }, didChange: { changes += 1 })
        let image = NSImage(size: NSSize(width: 32, height: 32))
        let firstCover = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        let secondCover = MPMediaItemArtwork(boundsSize: image.size) { _ in image }

        precondition(loader.artwork(for: nil) == nil)
        precondition(loader.artwork(for: "A") == nil)
        await settle()
        for _ in 0..<10 { precondition(loader.artwork(for: "A") == nil) }
        precondition(source.requests == ["A"], "Transport refreshes must coalesce cover loads")
        source.finish(0, with: firstCover)
        await settle()
        precondition(loader.artwork(for: "A") === firstCover && changes == 1)

        precondition(loader.artwork(for: "B") == nil, "Changing songs must clear the previous cover immediately")
        await settle()
        precondition(loader.artwork(for: "C") == nil)
        await settle()
        source.finish(2, with: secondCover)
        await settle()
        source.finish(1, with: firstCover)
        await settle()
        precondition(loader.artwork(for: "C") === secondCover && changes == 2,
                     "A late cover must not replace the current song's artwork")

        precondition(loader.artwork(for: "D") == nil)
        await settle()
        precondition(loader.artwork(for: nil) == nil)
        source.finish(3, with: firstCover)
        await settle()
        precondition(loader.artwork(for: nil) == nil && changes == 2,
                     "Clearing playback must cancel pending artwork publication")

        _ = loader.artwork(for: "A")
        await settle()
        _ = loader.artwork(for: "B")
        await settle()
        _ = loader.artwork(for: "A")
        await settle()
        source.finish(4, with: firstCover)
        source.finish(5, with: firstCover)
        await settle()
        precondition(loader.artwork(for: "A") == nil && changes == 2,
                     "A→B→A must reject the first A request even though its reference matches")
        source.finish(6, with: secondCover)
        await settle()
        precondition(loader.artwork(for: "A") === secondCover && changes == 3)

        _ = loader.artwork(for: "missing")
        await settle()
        source.finish(7, with: nil)
        await settle()
        precondition(loader.artwork(for: "missing") == nil && changes == 4)
        precondition(source.requests.count == 8, "Failed images must not cause a refresh/request loop")
        precondition(loader.artwork(for: "  ") == nil)
        print("PASS: Now Playing artwork coalescing, clearing, out-of-order completion, A→B→A, cancellation and missing covers")
    }

    private static func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
}
