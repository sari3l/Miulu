#if os(iOS) || os(macOS)
import Foundation
import MediaPlayer

/// Keeps asynchronous cover loads from publishing artwork for a previous song.
@MainActor
final class NowPlayingArtworkLoader {
    private let load: @MainActor (String) async -> MPMediaItemArtwork?
    private let didChange: @MainActor () -> Void
    private var reference: String?
    private var artwork: MPMediaItemArtwork?
    private var generation = UUID()
    private var task: Task<Void, Never>?

    init(load: @escaping @MainActor (String) async -> MPMediaItemArtwork?,
         didChange: @escaping @MainActor () -> Void) {
        self.load = load
        self.didChange = didChange
    }

    deinit { task?.cancel() }

    func artwork(for reference: String?) -> MPMediaItemArtwork? {
        let trimmed = reference?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reference = trimmed?.isEmpty == false ? trimmed : nil
        guard reference != self.reference else { return artwork }

        task?.cancel()
        task = nil
        generation = UUID()
        self.reference = reference
        artwork = nil
        guard let reference else { return nil }

        let generation = generation
        let load = load
        task = Task { [weak self] in
            let artwork = await load(reference)
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            self.task = nil
            self.artwork = artwork
            self.didChange()
        }
        return nil
    }
}
#endif
