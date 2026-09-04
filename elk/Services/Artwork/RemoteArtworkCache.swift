import CryptoKit
import Foundation
import ImageIO

nonisolated enum RemoteArtworkCacheError: LocalizedError, Sendable {
    case insecureURL
    case temporarilyUnavailable
    case downloadFailed
    case invalidResponse
    case imageTooLarge
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .insecureURL:
            "专辑图地址不安全"
        case .temporarilyUnavailable:
            "专辑图暂时无法加载"
        case .downloadFailed:
            "专辑图下载失败"
        case .invalidResponse:
            "专辑图服务返回异常"
        case .imageTooLarge:
            "专辑图文件过大"
        case .invalidImage:
            "专辑图数据无效"
        }
    }
}

/// Ordered, coalescing memory + disk cache for provider-hosted artwork.
///
/// Visible lazy rows and explicit page prefetches enter the same FIFO gate, so
/// earlier (normally top-most) rows start first without serializing all image
/// work. The disk cache keeps covers reusable across launches.
actor RemoteArtworkCache {
    static let shared = RemoteArtworkCache()

    private static let maximumDataSize = 20 * 1_024 * 1_024
    private static let maximumPixelDimension = 32_768
    private static let maximumPixelCount: Int64 = 100_000_000
    private static let negativeCacheDuration: TimeInterval = 120
    private static let maximumDiskSize = 384 * 1_024 * 1_024
    private static let maximumDiskFileCount = 1_200

    private let session: URLSession
    private let cacheDirectory: URL
    private let diskLocation: ElkCacheDisk.Location
    private let requestGate: ArtworkRequestGate
    private let memory = NSCache<NSURL, NSData>()
    private var inFlight: [URL: RemoteArtworkInFlight] = [:]
    private var failedUntil: [URL: Date] = [:]
    private var generation = UUID()

    init(
        session: URLSession? = nil,
        cacheDirectory: URL? = nil,
        maximumConcurrentRequests: Int = 4
    ) {
        self.session = session ?? Self.makeSession()
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
            self.diskLocation = .custom(cacheDirectory)
        } else {
            self.cacheDirectory = Self.defaultCacheDirectory()
            self.diskLocation = .standard(.remoteArtwork)
        }
        self.requestGate = ArtworkRequestGate(limit: maximumConcurrentRequests)
        memory.countLimit = 160
        memory.totalCostLimit = 160 * 1_024 * 1_024
    }

    func data(
        for url: URL,
        retryFailedRequest: Bool = false
    ) async throws -> Data {
        try Task.checkCancellation()
        guard Self.isAllowed(url) else {
            throw RemoteArtworkCacheError.insecureURL
        }

        if let cached = memory.object(forKey: url as NSURL) {
            return cached as Data
        }

        let key = Self.cacheKey(for: url)
        if let cached = loadDiskData(forKey: key) {
            memory.setObject(cached as NSData, forKey: url as NSURL, cost: cached.count)
            failedUntil[url] = nil
            return cached
        }

        if retryFailedRequest {
            failedUntil[url] = nil
        }
        if let expiration = failedUntil[url] {
            guard expiration <= .now else {
                throw RemoteArtworkCacheError.temporarilyUnavailable
            }
            failedUntil[url] = nil
        }

        let pending: RemoteArtworkInFlight
        if let existing = inFlight[url] {
            pending = existing
        } else {
            let session = session
            let gate = requestGate
            let task = Task {
                await gate.acquire()
                do {
                    try Task.checkCancellation()
                    let downloaded = try await Self.downloadAndValidate(
                        from: url,
                        session: session
                    )
                    await gate.release()
                    return downloaded
                } catch {
                    await gate.release()
                    throw error
                }
            }
            pending = RemoteArtworkInFlight(
                id: UUID(),
                generation: generation,
                task: task
            )
            inFlight[url] = pending
        }

        do {
            let downloaded = try await pending.task.value
            guard generation == pending.generation else {
                throw CancellationError()
            }
            if isCurrent(pending, for: url) {
                inFlight[url] = nil
                failedUntil[url] = nil
                memory.setObject(
                    downloaded as NSData,
                    forKey: url as NSURL,
                    cost: downloaded.count
                )
                persist(downloaded, forKey: key)
            }
            try Task.checkCancellation()
            return downloaded
        } catch is CancellationError {
            if isCurrent(pending, for: url) {
                inFlight[url] = nil
            }
            throw CancellationError()
        } catch {
            if isCurrent(pending, for: url) {
                inFlight[url] = nil
                failedUntil[url] = Date.now.addingTimeInterval(Self.negativeCacheDuration)
            }
            throw error
        }
    }

    func diskUsage() throws -> Int64 {
        try ElkCacheDisk.usage(at: diskLocation)
    }

    func clear() throws {
        generation = UUID()
        let pending = Array(inFlight.values)
        inFlight.removeAll(keepingCapacity: false)
        failedUntil.removeAll(keepingCapacity: false)
        memory.removeAllObjects()
        for request in pending {
            request.task.cancel()
        }
        try ElkCacheDisk.removeContents(at: diskLocation)
    }

    func prefetch(_ urls: [URL], maxConcurrent: Int = 3) async {
        var seen = Set<URL>()
        let uniqueURLs = urls.filter { seen.insert($0).inserted }
        guard !uniqueURLs.isEmpty else { return }
        let concurrency = min(max(1, maxConcurrent), uniqueURLs.count)
        var nextIndex = 0

        await withTaskGroup(of: Void.self) { group in
            func addNext() {
                guard nextIndex < uniqueURLs.count else { return }
                let url = uniqueURLs[nextIndex]
                nextIndex += 1
                group.addTask { [self] in
                    _ = try? await data(for: url)
                }
            }

            for _ in 0..<concurrency {
                addNext()
            }

            while await group.next() != nil {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                addNext()
            }
        }
    }

    private func loadDiskData(forKey key: String) -> Data? {
        let fileURL = fileURL(forKey: key)
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
            return nil
        }
        guard Self.isValidImageData(data) else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date.now],
            ofItemAtPath: fileURL.path
        )
        return data
    }

    private func isCurrent(_ pending: RemoteArtworkInFlight, for url: URL) -> Bool {
        generation == pending.generation && inFlight[url]?.id == pending.id
    }

    private func persist(_ data: Data, forKey key: String) {
        do {
            try FileManager.default.createDirectory(
                at: cacheDirectory,
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL(forKey: key), options: .atomic)
            pruneDiskCacheIfNeeded()
        } catch {
            // A valid cover still remains in memory when disk storage fails.
        }
    }

    private func pruneDiskCacheIfNeeded() {
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else { return }

        let entries = urls.compactMap { url -> RemoteArtworkDiskEntry? in
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true
            else { return nil }
            return RemoteArtworkDiskEntry(
                url: url,
                size: max(values.fileSize ?? 0, 0),
                lastAccessedAt: values.contentModificationDate ?? .distantPast
            )
        }
        var remainingSize = entries.reduce(0) { $0 + $1.size }
        var remainingCount = entries.count
        guard remainingSize > Self.maximumDiskSize
                || remainingCount > Self.maximumDiskFileCount
        else { return }

        for entry in entries.sorted(by: { $0.lastAccessedAt < $1.lastAccessedAt }) {
            guard remainingSize > Self.maximumDiskSize
                    || remainingCount > Self.maximumDiskFileCount
            else { break }
            do {
                try FileManager.default.removeItem(at: entry.url)
                remainingSize -= entry.size
                remainingCount -= 1
            } catch {
                continue
            }
        }
    }

    private func fileURL(forKey key: String) -> URL {
        cacheDirectory.appendingPathComponent(key, isDirectory: false)
    }

    private static func downloadAndValidate(
        from url: URL,
        session: URLSession
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        request.setValue("Elk/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw RemoteArtworkCacheError.downloadFailed
        }

        guard let http = response as? HTTPURLResponse,
              let responseURL = http.url,
              isAllowed(responseURL),
              (200..<300).contains(http.statusCode)
        else {
            throw RemoteArtworkCacheError.invalidResponse
        }
        if response.expectedContentLength > Int64(maximumDataSize) {
            throw RemoteArtworkCacheError.imageTooLarge
        }
        guard !data.isEmpty else {
            throw RemoteArtworkCacheError.invalidImage
        }
        guard data.count <= maximumDataSize else {
            throw RemoteArtworkCacheError.imageTooLarge
        }
        guard isValidImageData(data) else {
            throw RemoteArtworkCacheError.invalidImage
        }
        return data
    }

    private static func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.host != nil
            && url.user == nil
            && url.password == nil
    }

    private static func isValidImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              data.count <= maximumDataSize,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = positiveInteger(properties[kCGImagePropertyPixelWidth]),
              let height = positiveInteger(properties[kCGImagePropertyPixelHeight]),
              width <= maximumPixelDimension,
              height <= maximumPixelDimension,
              Int64(width) * Int64(height) <= maximumPixelCount
        else { return false }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
    }

    private static func positiveInteger(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            let result = number.intValue
            return result > 0 ? result : nil
        }
        if let value = value as? Int, value > 0 { return value }
        return nil
    }

    private static func cacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".image"
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }

    private static func defaultCacheDirectory() -> URL {
        let fileManager = FileManager.default
        let root = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return root
            .appendingPathComponent("elk", isDirectory: true)
            .appendingPathComponent("RemoteArtwork", isDirectory: true)
    }
}

private actor ArtworkRequestGate {
    private let limit: Int
    private var activeCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if activeCount < limit {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            activeCount = max(0, activeCount - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

nonisolated private struct RemoteArtworkDiskEntry {
    let url: URL
    let size: Int
    let lastAccessedAt: Date
}

nonisolated private struct RemoteArtworkInFlight: Sendable {
    let id: UUID
    let generation: UUID
    let task: Task<Data, Error>
}
