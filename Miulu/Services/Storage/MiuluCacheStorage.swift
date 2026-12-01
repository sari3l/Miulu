import Darwin
import Foundation

nonisolated enum MiuluCacheStorageError: LocalizedError, Sendable {
    case sizeOverflow
    case invalidCacheLocation
    case unsafeCacheLayout

    var errorDescription: String? {
        switch self {
        case .sizeOverflow:
            "缓存大小超出可表示范围"
        case .invalidCacheLocation:
            "缓存目录无效"
        case .unsafeCacheLayout:
            "缓存目录包含不安全的链接或异常文件"
        }
    }
}

/// Process-wide cache accounting and invalidation.
///
/// The coordinator serializes reads and destructive operations across settings
/// page lifetimes. Once a clear starts, it is owned by the process-wide task,
/// not by the SwiftUI task that happened to initiate it.
nonisolated enum MiuluCacheStorage {
    static func size() async throws -> Int64 {
        try await MiuluCacheStorageCoordinator.shared.size()
    }

    static func clear() async throws {
        try Task.checkCancellation()
        try await MiuluCacheStorageCoordinator.shared.clear()
    }
}

private actor MiuluCacheStorageCoordinator {
    static let shared = MiuluCacheStorageCoordinator()

    private struct Barrier {
        let id: UUID
        let task: Task<Void, Never>
    }

    private struct ClearOperation {
        let id: UUID
        let task: Task<Void, Error>
    }

    private var barrier: Barrier?
    private var clearOperation: ClearOperation?

    func size() async throws -> Int64 {
        let predecessor = barrier?.task
        let id = UUID()
        let operation = Task<Int64, Error> {
            if let predecessor { await predecessor.value }
            return try await Self.calculateSize()
        }
        barrier = Barrier(
            id: id,
            task: Task { _ = try? await operation.value }
        )

        do {
            let result = try await operation.value
            finishBarrier(id: id)
            return result
        } catch {
            finishBarrier(id: id)
            throw error
        }
    }

    func clear() async throws {
        try Task.checkCancellation()

        if let clearOperation {
            try await clearOperation.task.value
            return
        }

        let predecessor = barrier?.task
        let id = UUID()
        let operation = Task<Void, Error> {
            if let predecessor { await predecessor.value }
            try await Self.performClear()
        }
        clearOperation = ClearOperation(id: id, task: operation)
        barrier = Barrier(
            id: id,
            task: Task { _ = try? await operation.value }
        )

        do {
            try await operation.value
            finishClear(id: id)
        } catch {
            finishClear(id: id)
            throw error
        }
    }

    private func finishBarrier(id: UUID) {
        guard barrier?.id == id else { return }
        barrier = nil
    }

    private func finishClear(id: UUID) {
        if clearOperation?.id == id {
            clearOperation = nil
        }
        finishBarrier(id: id)
    }

    nonisolated private static func calculateSize() async throws -> Int64 {
        async let remote = RemoteArtworkCache.shared.diskUsage()
        async let pyncmd = PyncmdArtworkCache.shared.diskUsage()
        async let lyrics = LyricsContentCache.shared.diskUsage()
        let (remoteSize, pyncmdSize, lyricsSize) = try await (remote, pyncmd, lyrics)
        let graphSize = await ArtistCollaborationStore.shared.diskUsage()
        let (artwork, overflow) = remoteSize.addingReportingOverflow(pyncmdSize)
        let (withGraph, graphOverflow) = artwork.addingReportingOverflow(graphSize)
        let (total, lyricsOverflow) = withGraph.addingReportingOverflow(lyricsSize)
        guard !overflow && !graphOverflow && !lyricsOverflow else { throw MiuluCacheStorageError.sizeOverflow }
        return total
    }

    nonisolated private static func performClear() async throws {
        async let remote: Void = RemoteArtworkCache.shared.clear()
        async let pyncmd: Void = PyncmdArtworkCache.shared.clear()
        async let palettes: Void = ArtworkBackdropPaletteProvider.shared.clear()
        async let artistArtwork: Void = NeteaseMusicService.shared.clearArtworkCache()
        async let lyrics: Void = LyricsContentCache.shared.clear()

        ArtworkImagePipeline.shared.clear()

        var firstError: (any Error)?
        do {
            try await remote
        } catch {
            firstError = error
        }
        do {
            try await pyncmd
        } catch {
            if firstError == nil { firstError = error }
        }
        await palettes
        await artistArtwork
        await NeteaseMusicService.shared.clearDetailCache()
        await CatalogPlaylistSnapshots.clear()
        await CatalogResponseCache.shared.clear()
        do { try await lyrics }
        catch { if firstError == nil { firstError = error } }
        do { try await ArtistCollaborationStore.shared.clear() }
        catch { if firstError == nil { firstError = error } }

        if let firstError { throw firstError }
    }
}

/// No-follow filesystem primitives used from inside each cache actor.
///
/// Cache contents are intentionally flat. Directory descriptors are opened one
/// path component at a time, and entries are inspected and removed relative to
/// the already-open descriptor so neither accounting nor deletion follows a
/// symbolic link or a path swapped after validation.
nonisolated enum MiuluCacheDisk {
    enum StandardCache: String, Sendable {
        case remoteArtwork = "RemoteArtwork"
        case pyncmdArtwork = "PyncmdArtwork"
    }

    enum Location: Sendable {
        case standard(StandardCache)
        case custom(URL)
    }

    static func usage(at location: Location) throws -> Int64 {
        guard let descriptor = try openDirectory(at: url(for: location)) else {
            return 0
        }
        defer { close(descriptor) }

        var total: Int64 = 0
        for name in try entryNames(in: descriptor) {
            var metadata = stat()
            guard fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw posixError()
            }
            guard metadata.st_mode & S_IFMT == S_IFREG else {
                throw MiuluCacheStorageError.unsafeCacheLayout
            }

            let (allocatedBytes, multiplicationOverflow) = Int64(metadata.st_blocks)
                .multipliedReportingOverflow(by: 512)
            guard !multiplicationOverflow else {
                throw MiuluCacheStorageError.sizeOverflow
            }
            let (sum, additionOverflow) = total.addingReportingOverflow(allocatedBytes)
            guard !additionOverflow else { throw MiuluCacheStorageError.sizeOverflow }
            total = sum
        }
        return total
    }

    static func removeContents(at location: Location) throws {
        guard let descriptor = try openDirectory(at: url(for: location)) else {
            return
        }
        defer { close(descriptor) }

        let names = try entryNames(in: descriptor)
        for name in names {
            var metadata = stat()
            guard fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw posixError()
            }
            guard metadata.st_mode & S_IFMT == S_IFREG else {
                throw MiuluCacheStorageError.unsafeCacheLayout
            }
        }

        for name in names {
            guard unlinkat(descriptor, name, 0) == 0 else {
                if errno == ENOENT { continue }
                throw posixError()
            }
        }
    }

    private static func url(for location: Location) throws -> URL {
        switch location {
        case let .standard(cache):
            guard let root = FileManager.default.urls(
                for: .cachesDirectory,
                in: .userDomainMask
            ).first else {
                throw MiuluCacheStorageError.invalidCacheLocation
            }
            return root
                .appendingPathComponent("elk", isDirectory: true)
                .appendingPathComponent(cache.rawValue, isDirectory: true)
        case let .custom(url):
            guard url.isFileURL,
                  url.path.hasPrefix("/"),
                  url.standardizedFileURL.path != "/"
            else {
                throw MiuluCacheStorageError.invalidCacheLocation
            }
            return url.standardizedFileURL
        }
    }

    private static func openDirectory(at url: URL) throws -> Int32? {
        let descriptor = open(
            url.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        )
        if descriptor < 0 {
            let code = errno
            if code == ENOENT { return nil }
            if code == ELOOP || code == ENOTDIR {
                throw MiuluCacheStorageError.unsafeCacheLayout
            }
            throw posixError(code)
        }
        return descriptor
    }

    private static func entryNames(in descriptor: Int32) throws -> [String] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw posixError() }
        guard let stream = fdopendir(duplicate) else {
            let code = errno
            close(duplicate)
            throw posixError(code)
        }
        defer { closedir(stream) }

        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." {
                names.append(name)
            }
            errno = 0
        }
        guard errno == 0 else { throw posixError() }
        return names
    }

    private static func posixError(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
