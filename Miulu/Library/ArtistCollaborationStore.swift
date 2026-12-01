import Foundation
import OSLog

/// Separate from SwiftData provider models: browsing learns compact graph
/// evidence without importing a second library of tracks and albums.
actor ArtistCollaborationStore {
    static let shared = ArtistCollaborationStore(fileURL: URL.applicationSupportDirectory
        .appending(path: "elk/artist-collaborations-v1.json"))

    private let fileURL: URL?
    private var graph = ArtistCollaborationGraph()
    private var hasLoaded = false
    nonisolated private let updates = ArtistGraphUpdateQueue()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "ArtistCollaborations")

    init(fileURL: URL?) { self.fileURL = fileURL }

    /// Search and detail responses can publish immediately. The queue preserves
    /// arrival order and batches evidence; explicit graph reads await its drain.
    /// Async producers capture this token before starting provider work, so a
    /// late response cannot recreate evidence removed by cache clearing.
    nonisolated func recordingGeneration() -> UUID { updates.currentGeneration() }

    nonisolated func recordInBackground(_ tracks: [MusicTrackSnapshot], ifGeneration generation: UUID? = nil) {
        guard !Task.isCancelled, !tracks.isEmpty else { return }
        updates.enqueue(tracks, store: self, ifGeneration: generation)
    }

    @discardableResult
    func record(_ tracks: [MusicTrackSnapshot], ifGeneration expected: UUID? = nil) async -> Bool {
        await updates.waitForCurrentUpdates()
        guard !Task.isCancelled, expected.map(updates.isCurrent) ?? true else { return false }
        recordNow(Array(tracks.suffix(500)))
        return true
    }

    fileprivate func recordQueued(_ tracks: [MusicTrackSnapshot], generation: UUID) {
        guard !Task.isCancelled, updates.isCurrent(generation) else { return }
        recordNow(tracks)
    }

    private func recordNow(_ tracks: [MusicTrackSnapshot]) {
        loadIfNeeded()
        let previous = graph
        graph.record(Array(tracks.suffix(1_000)))
        graph.trim(to: 1_000)
        guard graph != previous, let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try JSONEncoder().encode(graph)
            while data.count > 4 * 1024 * 1024, !graph.recordings.isEmpty {
                graph.trim(to: graph.recordings.count / 2)
                data = try JSONEncoder().encode(graph)
            }
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Unable to persist artist collaboration graph: \(error.localizedDescription, privacy: .public)")
        }
    }

    func collaborators(of artist: MusicArtistSnapshot) async -> [ArtistCollaborator] {
        await updates.waitForCurrentUpdates()
        loadIfNeeded()
        return graph.collaborators(of: artist)
    }

    func identity(for artist: MusicArtistSnapshot) async -> MusicArtistSnapshot? {
        await updates.waitForCurrentUpdates()
        loadIfNeeded()
        return graph.identity(for: artist)
    }

    func clear() throws {
        updates.cancelPending()
        graph = ArtistCollaborationGraph()
        hasLoaded = true
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    func diskUsage() async -> Int64 {
        await updates.waitForCurrentUpdates()
        guard let fileURL else { return 0 }
        return (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }

    private func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            if (try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 4 * 1024 * 1024 {
                try FileManager.default.removeItem(at: fileURL)
                return
            }
            graph = try JSONDecoder().decode(ArtistCollaborationGraph.self, from: Data(contentsOf: fileURL))
            graph.trim(to: 1_000)
        } catch {
            logger.error("Unable to load artist collaboration graph: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Synchronous enqueue keeps a busy graph actor off the search response path.
/// This is disposable, bounded evidence; actual graph mutation stays serialized
/// on its actor. A generation prevents queued work from undoing a cache clear.
nonisolated private final class ArtistGraphUpdateQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [MusicTrackSnapshot] = []
    private var generation = UUID()
    private var worker: (id: UUID, task: Task<Void, Never>)?

    func currentGeneration() -> UUID { lock.withLock { generation } }

    func enqueue(_ tracks: [MusicTrackSnapshot], store: ArtistCollaborationStore, ifGeneration expected: UUID?) {
        lock.withLock {
            guard expected == nil || expected == generation else { return }
            pending.append(contentsOf: tracks.suffix(500))
            if pending.count > 1_000 { pending.removeFirst(pending.count - 1_000) }
            guard worker == nil else { return }
            let id = UUID()
            let generation = generation
            let task = Task.detached(priority: .utility) {
                while !Task.isCancelled,
                      let batch = self.takeBatch(workerID: id, generation: generation) {
                    await store.recordQueued(batch, generation: generation)
                }
                self.finish(workerID: id)
            }
            worker = (id, task)
        }
    }

    func waitForCurrentUpdates() async {
        let task = lock.withLock { worker?.task }
        await task?.value
    }

    func isCurrent(_ generation: UUID) -> Bool {
        lock.withLock { self.generation == generation }
    }

    func cancelPending() {
        let task = lock.withLock {
            generation = UUID()
            pending.removeAll(keepingCapacity: false)
            let task = worker?.task
            worker = nil
            return task
        }
        task?.cancel()
    }

    private func takeBatch(workerID: UUID, generation: UUID) -> [MusicTrackSnapshot]? {
        lock.withLock {
            guard worker?.id == workerID, self.generation == generation else { return nil }
            guard !pending.isEmpty else {
                worker = nil
                return nil
            }
            let batch = pending
            pending.removeAll(keepingCapacity: true)
            return batch
        }
    }

    private func finish(workerID: UUID) {
        lock.withLock { if worker?.id == workerID { worker = nil } }
    }
}
