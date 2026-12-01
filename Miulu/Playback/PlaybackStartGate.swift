import Foundation
import Observation

/// Authorizes an engine start only while its original playback intent and item
/// are still current, even if a non-cancellable system activation finishes late.
@Observable @MainActor final class PlaybackStartGate {
    private(set) var isPreparing = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    deinit { task?.cancel() }

    func start(
        activate: @escaping @Sendable () async throws -> Void,
        isCurrent: @escaping @MainActor () -> Bool,
        play: @escaping @MainActor () -> Void,
        failed: @escaping @MainActor (Error) -> Void
    ) {
        cancel()
        let token = generation
        isPreparing = true
        task = Task { [weak self] in
            let result: Result<Void, Error>
            do {
                try await activate()
                result = .success(())
            } catch {
                result = .failure(error)
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.task = nil
            self.isPreparing = false
            guard isCurrent() else { return }
            switch result {
            case .success: play()
            case .failure(let error): failed(error)
            }
        }
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        isPreparing = false
    }
}
