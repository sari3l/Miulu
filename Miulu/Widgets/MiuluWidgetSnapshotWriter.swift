import Foundation

/// One executor owns snapshot reads, decoding and atomic writes. Keeping reads
/// on the same stream prevents a fallback lookup from racing a partial write.
actor MiuluWidgetSnapshotWriter {
    private var store: MiuluWidgetSnapshotStore?
    private let readSnapshot: (@Sendable () -> MiuluWidgetSnapshot)?
    private let writeSnapshot: (@Sendable (MiuluWidgetSnapshot) throws -> Void)?

    init(store: MiuluWidgetSnapshotStore? = nil,
         read: (@Sendable () -> MiuluWidgetSnapshot)? = nil,
         write: (@Sendable (MiuluWidgetSnapshot) throws -> Void)? = nil) {
        self.store = store
        readSnapshot = read
        writeSnapshot = write
    }

    func storage() -> MiuluWidgetSnapshotStore {
        if let store { return store }
        let value = MiuluWidgetSnapshotStore()
        store = value
        return value
    }

    func read() -> MiuluWidgetSnapshot { readSnapshot?() ?? storage().read() }

    func write(_ snapshot: MiuluWidgetSnapshot) throws {
        if let writeSnapshot { try writeSnapshot(snapshot) }
        else { try storage().write(snapshot) }
    }

    func decode<Value: Decodable & Sendable>(_ type: Value.Type, from data: Data) throws -> Value {
        guard data.count <= MiuluWidgetSnapshotStore.maximumSnapshotBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

/// UI-owned values with asynchronous recovery. Publishing one kind before the
/// disk read finishes replaces only that kind; untouched cached content must
/// survive the first save. This state machine contains no platform UI effects.
@MainActor
final class MiuluWidgetSnapshotSession {
    private let writer: MiuluWidgetSnapshotWriter
    private(set) var snapshot = MiuluWidgetSnapshot()
    private var restored = false
    private var touchedKinds: Set<String> = []
    private var unsavedKinds: Set<String> = []
    private var failedKinds: Set<String> = []
    private var recoveryTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    var onSaved: ((Set<String>) -> Void)?
    var onError: ((any Error) -> Void)?

    init(writer: MiuluWidgetSnapshotWriter) {
        self.writer = writer
        recoveryTask = Task { [weak self, writer] in
            let cached = await writer.read()
            self?.finishRecovery(cached)
        }
    }

    /// The mutation reports whether visible values changed. An explicit empty
    /// publication during recovery still supersedes old cached values.
    @discardableResult
    func update(kind: String, _ mutation: (inout MiuluWidgetSnapshot) -> Bool) -> Bool {
        let replacesCachedValue = !restored && !touchedKinds.contains(kind)
        let changed = mutation(&snapshot)
        guard changed || replacesCachedValue || !failedKinds.isEmpty else { return false }
        touchedKinds.insert(kind)
        snapshot.updatedAt = .now
        unsavedKinds.insert(kind)
        drain()
        return true
    }

    func stopLyricsPlayback() {
        // When recovery is pending and no new lyrics have arrived, recovery
        // itself stops the old frame. Do not replace it with an empty value.
        guard let lyrics = snapshot.lyrics, let stopped = Self.stopped(lyrics) else { return }
        update(kind: MiuluWidgetKind.lyrics) { value in value.lyrics = stopped; return true }
    }

    /// A new playback intent owns lyrics as soon as its asynchronous render is
    /// submitted, not only when the renderer eventually produces a frame.
    func supersedeRecovery(for kind: String) { touchedKinds.insert(kind) }

    func waitUntilRestored() async { await recoveryTask?.value }

    func flush() async {
        await waitUntilRestored()
        while let task = saveTask { await task.value }
    }

    func item(id: String) async throws -> MiuluWidgetItem? {
        await waitUntilRestored()
        try Task.checkCancellation()
        if let item = snapshot.item(id: id) { return item }
        await flush()
        try Task.checkCancellation()
        let persisted = await writer.read()
        try Task.checkCancellation()
        return persisted.item(id: id)
    }

    func decode<Value: Decodable & Sendable>(_ type: Value.Type, from data: Data) async throws -> Value {
        try Task.checkCancellation()
        let value = try await writer.decode(type, from: data)
        try Task.checkCancellation()
        return value
    }

    private func finishRecovery(_ cached: MiuluWidgetSnapshot) {
        if !touchedKinds.contains(MiuluWidgetKind.recent) { snapshot.recent = cached.recent }
        if !touchedKinds.contains(MiuluWidgetKind.recommendations) { snapshot.recommendations = cached.recommendations }
        var stoppedCachedFrame = false
        if !touchedKinds.contains(MiuluWidgetKind.lyrics) {
            snapshot.lyrics = cached.lyrics
            if let lyrics = cached.lyrics, let stopped = Self.stopped(lyrics) {
                snapshot.lyrics = stopped
                stoppedCachedFrame = true
            }
        }
        if touchedKinds.isEmpty { snapshot.updatedAt = cached.updatedAt }
        restored = true
        recoveryTask = nil
        if stoppedCachedFrame {
            snapshot.updatedAt = .now
            unsavedKinds.insert(MiuluWidgetKind.lyrics)
        }
        drain()
    }

    private static func stopped(_ lyrics: MiuluWidgetLyrics) -> MiuluWidgetLyrics? {
        guard let frame = lyrics.frame, frame.isPlaying || frame.isPreparing else { return nil }
        return MiuluWidgetLyrics(track: lyrics.track, lines: lyrics.lines,
            frame: MiuluWidgetLyricsFrame(lineID: frame.lineID, nextLineID: frame.nextLineID,
                current: frame.current, next: frame.next, isPlaying: false, isPreparing: false))
    }

    private func drain() {
        guard saveTask == nil, !unsavedKinds.isEmpty else { return }
        saveTask = Task { [weak self] in
            guard let self else { return }
            await self.waitUntilRestored()
            // Updates arriving during I/O collapse into the next snapshot.
            // Exactly one drain owns this loop across actor suspension points.
            while !self.unsavedKinds.isEmpty {
                let kinds = self.unsavedKinds.union(self.failedKinds)
                self.unsavedKinds.removeAll()
                self.failedKinds.removeAll()
                let value = self.snapshot
                do {
                    try await self.writer.write(value)
                    self.onSaved?(kinds)
                } catch {
                    // Retain dirty kinds for the next publication, including
                    // an identical one, without retrying in a tight I/O loop.
                    self.failedKinds.formUnion(kinds)
                    self.onError?(error)
                }
            }
            self.saveTask = nil
        }
    }
}
