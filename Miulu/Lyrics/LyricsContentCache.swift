import CryptoKit
import Foundation

nonisolated struct CachedLyricsContent: Sendable {
    let lyrics: SourceLyrics
    let fetchedAt: Date?
    let document: LyricsDocument

    func isFresh(at now: Date = .now) -> Bool {
        fetchedAt.map { now.timeIntervalSince($0) < LyricsContentCache.lifetime } ?? false
    }
}

/// Provider projections are disposable; downloaded lyrics therefore live in a
/// provider-keyed disk cache. File I/O and parsing stay on this actor's executor.
actor LyricsContentCache {
    static let shared = LyricsContentCache()
    nonisolated static let lifetime: TimeInterval = 30 * 24 * 60 * 60
    private let directory: URL
    private let now: @Sendable () -> Date
    private let memoryLimit: Int
    private var memory: [Key: CachedLyricsContent] = [:]
    private var access: [Key] = []
    private var flights: [Key: Flight] = [:]
    private var writes = 0
    private(set) var parseCount = 0

    init(directory: URL? = nil, memoryLimit: Int = 32, now: @escaping @Sendable () -> Date = { .now }) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("elk/lyrics-v1", isDirectory: true)
        self.memoryLimit = max(1, memoryLimit)
        self.now = now
    }

    func cached(for request: CatalogLyricsRequest, fallback: SourceLyrics? = nil,
                fetchedAt: Date? = nil) throws -> CachedLyricsContent? {
        try Task.checkCancellation()
        let key = Key(request)
        var value = memory[key]
        if value == nil, let data = try? Data(contentsOf: file(for: key)),
           let disk = try? JSONDecoder().decode(DiskEntry.self, from: data), disk.key == key {
            value = parsed(disk.lyrics, fetchedAt: disk.fetchedAt)
        }
        if let fallback, !fallback.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           value == nil || (fetchedAt ?? .distantPast) >= (value?.fetchedAt ?? .distantPast) {
            if value?.lyrics != fallback || value?.fetchedAt != fetchedAt {
                value = parsed(fallback, fetchedAt: fetchedAt)
            }
        }
        try Task.checkCancellation()
        if let value { remember(value, for: key) }
        return value
    }

    /// One request per exact provider endpoint. Cancelling a waiter releases it
    /// immediately; only the last waiter cancels the shared network operation.
    func load(for request: CatalogLyricsRequest, forceRefresh: Bool = false,
              fetch: @escaping @Sendable (CatalogLyricsRequest) async throws -> SourceLyrics) async throws -> CachedLyricsContent? {
        try Task.checkCancellation()
        let key = Key(request)
        if !forceRefresh, let value = try cached(for: request), value.isFresh(at: now()) { return value }
        if forceRefresh { cancelFlight(key) }
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if var flight = flights[key] {
                    flight.waiters[waiter] = continuation
                    flights[key] = flight
                    return
                }
                let token = UUID()
                let task = Task {
                    do {
                        let lyrics = try await fetch(request)
                        try Task.checkCancellation()
                        let content = lyrics.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? nil : self.parsed(lyrics, fetchedAt: self.now())
                        try Task.checkCancellation()
                        self.finish(key, token: token, result: .success(content))
                    } catch {
                        self.finish(key, token: token, result: .failure(error))
                    }
                }
                flights[key] = Flight(token: token, task: task, waiters: [waiter: continuation])
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiter, key: key) }
        }
    }

    func invalidate(_ request: CatalogLyricsRequest) {
        let key = Key(request)
        cancelFlight(key)
        memory.removeValue(forKey: key)
        access.removeAll { $0 == key }
        try? FileManager.default.removeItem(at: file(for: key))
    }

    func diskUsage() throws -> Int64 { try MiuluCacheDisk.usage(at: .custom(directory)) }

    func clear() throws {
        for key in Array(flights.keys) { cancelFlight(key) }
        memory.removeAll()
        access.removeAll()
        writes = 0
        // Removed flight tokens reject providers that ignore cancellation, so
        // an in-flight download cannot silently repopulate a cleared cache.
        try MiuluCacheDisk.removeContents(at: .custom(directory))
    }

    private func parsed(_ lyrics: SourceLyrics, fetchedAt: Date?) -> CachedLyricsContent {
        parseCount += 1
        return CachedLyricsContent(lyrics: lyrics, fetchedAt: fetchedAt,
            document: LyricsDocument.parse(original: lyrics.original, translated: lyrics.translated))
    }

    private func finish(_ key: Key, token: UUID, result: Result<CachedLyricsContent?, Error>) {
        guard let flight = flights[key], flight.token == token else { return }
        flights.removeValue(forKey: key)
        if case let .success(content?) = result {
            remember(content, for: key)
            if let fetchedAt = content.fetchedAt {
                let disk = DiskEntry(key: key, lyrics: content.lyrics, fetchedAt: fetchedAt)
                if let data = try? JSONEncoder().encode(disk) {
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try? data.write(to: file(for: key), options: .atomic)
                    writes += 1
                    if writes == 1 || writes.isMultiple(of: 32) { trimDisk() }
                }
            }
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }

    private func cancelWaiter(_ id: UUID, key: Key) {
        guard var flight = flights[key], let waiter = flight.waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flights.removeValue(forKey: key)
            flight.task.cancel()
        } else {
            flights[key] = flight
        }
    }

    private func cancelFlight(_ key: Key) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        flight.task.cancel()
        for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
    }

    private func remember(_ content: CachedLyricsContent, for key: Key) {
        memory[key] = content
        access.removeAll { $0 == key }
        access.append(key)
        while access.count > memoryLimit { memory.removeValue(forKey: access.removeFirst()) }
    }

    private func file(for key: Key) -> URL {
        let data = (try? JSONEncoder().encode([Optional(key.source), Optional(key.playbackID), key.lyricID])) ?? Data()
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }

    private func trimDisk() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        let dated = files.filter { $0.pathExtension == "json" }.map {
            ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (index, value) in dated.enumerated() where index >= 256 || now().timeIntervalSince(value.1) > Self.lifetime * 3 {
            try? FileManager.default.removeItem(at: value.0)
        }
    }

    private nonisolated struct Key: Codable, Hashable, Sendable {
        let source: String
        let playbackID: String
        let lyricID: String?
        init(_ request: CatalogLyricsRequest) {
            source = request.source.rawValue
            playbackID = request.playbackID
            lyricID = request.lyricID
        }
    }
    private nonisolated struct DiskEntry: Codable, Sendable {
        let key: Key
        let lyrics: SourceLyrics
        let fetchedAt: Date
    }
    private struct Flight {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<CachedLyricsContent?, Error>]
    }
}
