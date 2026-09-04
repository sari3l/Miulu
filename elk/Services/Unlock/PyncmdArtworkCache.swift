import CryptoKit
import Foundation
import ImageIO

/// A stable, internal reference to artwork resolved through pyncmd.
///
/// The reference deliberately stores the provider image identifier rather than
/// the temporary CDN URL returned by pyncmd. `URLComponents` owns all escaping,
/// which is important for Joox identifiers containing `+`, `/`, `_`, and `=`.
nonisolated struct PyncmdArtworkRequest: Hashable, Sendable {
    static let defaultSize = 800

    let source: PyncmdSource
    let id: String
    let size: Int

    init?(source: PyncmdSource, id: String, size: Int = defaultSize) {
        guard Self.isValidIdentifier(id), Self.isValidSize(size) else { return nil }
        self.source = source
        self.id = id
        self.size = size
    }

    init?(reference: String) {
        guard let components = URLComponents(string: reference),
              components.scheme?.lowercased() == "elk-artwork",
              components.host?.lowercased() == "pyncmd",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }

        let items = components.queryItems ?? []
        guard items.count == 3,
              let sourceValue = Self.singleValue(named: "source", in: items),
              let source = PyncmdSource(rawValue: sourceValue),
              let id = Self.singleValue(named: "id", in: items),
              let sizeValue = Self.singleValue(named: "size", in: items),
              let size = Int(sizeValue),
              Self.isValidIdentifier(id),
              Self.isValidSize(size)
        else { return nil }

        self.source = source
        self.id = id
        self.size = size
    }

    var reference: String {
        var components = URLComponents()
        components.scheme = "elk-artwork"
        components.host = "pyncmd"
        components.queryItems = [
            URLQueryItem(name: "source", value: source.rawValue),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "size", value: String(size)),
        ]
        // All initializer invariants are already validated, so URLComponents
        // can always form this internal URL.
        return components.string!
    }

    var isValid: Bool {
        Self.isValidIdentifier(id) && Self.isValidSize(size)
    }

    private static func singleValue(named name: String, in items: [URLQueryItem]) -> String? {
        let matches = items.filter { $0.name == name }
        guard matches.count == 1 else { return nil }
        return matches[0].value
    }

    private static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.count <= 512,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return false }
        return value.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0)
        }
    }

    private static func isValidSize(_ value: Int) -> Bool {
        (1...2_000).contains(value)
    }
}

nonisolated enum PyncmdArtworkCacheError: LocalizedError, Sendable {
    case invalidRequest
    case temporarilyUnavailable
    case insecureArtworkURL
    case downloadFailed
    case invalidResponse
    case imageTooLarge
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            "专辑图请求参数无效"
        case .temporarilyUnavailable:
            "专辑图暂时无法加载"
        case .insecureArtworkURL:
            "专辑图地址不安全"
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

/// Memory and persistent-disk cache for the actual image bytes returned by a
/// pyncmd picture lookup. It also coalesces concurrent requests for the same
/// provider identifier, so list prefetch and a visible row share one lookup.
actor PyncmdArtworkCache {
    static let shared = PyncmdArtworkCache()

    private static let maximumDataSize = 20 * 1_024 * 1_024
    private static let maximumPixelDimension = 32_768
    private static let maximumPixelCount: Int64 = 100_000_000
    private static let negativeCacheDuration: TimeInterval = 120
    private static let maximumDiskSize = 256 * 1_024 * 1_024
    private static let maximumDiskFileCount = 800

    private let client: PyncmdClient
    private let session: URLSession
    private let cacheDirectory: URL
    private let diskLocation: ElkCacheDisk.Location
    private let requestGate: PyncmdArtworkRequestGate
    private let memory = NSCache<NSString, NSData>()
    private var inFlight: [PyncmdArtworkRequest: PyncmdArtworkInFlight] = [:]
    private var failedUntil: [PyncmdArtworkRequest: Date] = [:]
    private var generation = UUID()

    init(
        client: PyncmdClient = .shared,
        session: URLSession? = nil,
        cacheDirectory: URL? = nil,
        maximumConcurrentRequests: Int = 4
    ) {
        self.client = client
        self.session = session ?? Self.makeSession()
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
            self.diskLocation = .custom(cacheDirectory)
        } else {
            self.cacheDirectory = Self.defaultCacheDirectory()
            self.diskLocation = .standard(.pyncmdArtwork)
        }
        self.requestGate = PyncmdArtworkRequestGate(
            limit: maximumConcurrentRequests
        )
        memory.countLimit = 80
        memory.totalCostLimit = 80 * 1_024 * 1_024
    }

    func data(
        for request: PyncmdArtworkRequest,
        retryFailedRequest: Bool = false
    ) async throws -> Data {
        try Task.checkCancellation()
        guard request.isValid else {
            throw PyncmdArtworkCacheError.invalidRequest
        }

        let key = Self.cacheKey(for: request)
        if let cached = memory.object(forKey: key as NSString) {
            return cached as Data
        }

        if let cached = loadDiskData(forKey: key) {
            memory.setObject(cached as NSData, forKey: key as NSString, cost: cached.count)
            failedUntil[request] = nil
            return cached
        }

        if retryFailedRequest {
            failedUntil[request] = nil
        }
        if let expiration = failedUntil[request] {
            guard expiration <= Date() else {
                throw PyncmdArtworkCacheError.temporarilyUnavailable
            }
            failedUntil[request] = nil
        }

        let pending: PyncmdArtworkInFlight
        if let existing = inFlight[request] {
            pending = existing
        } else {
            let client = client
            let session = session
            let gate = requestGate
            let task = Task {
                try await gate.withPermit {
                    try Task.checkCancellation()
                    let artworkURL = try await client.artwork(
                        source: request.source,
                        id: request.id,
                        size: request.size
                    )
                    return try await Self.downloadAndValidate(
                        from: artworkURL,
                        session: session
                    )
                }
            }
            pending = PyncmdArtworkInFlight(
                id: UUID(),
                generation: generation,
                task: task
            )
            inFlight[request] = pending
        }

        do {
            let downloaded = try await pending.task.value
            guard generation == pending.generation else {
                throw CancellationError()
            }
            if isCurrent(pending, for: request) {
                inFlight[request] = nil
                failedUntil[request] = nil
                memory.setObject(
                    downloaded as NSData,
                    forKey: key as NSString,
                    cost: downloaded.count
                )
                persist(downloaded, forKey: key)
            }
            // The shared fetch is useful even when this particular view task
            // was cancelled. Cache and release it before honoring cancellation
            // so rapid query changes cannot strand completed in-flight tasks.
            try Task.checkCancellation()
            return downloaded
        } catch is CancellationError {
            // Do not negatively cache cancellation. Another consumer can
            // still use any data that was stored immediately before this check.
            if isCurrent(pending, for: request) {
                inFlight[request] = nil
            }
            throw CancellationError()
        } catch {
            if isCurrent(pending, for: request) {
                inFlight[request] = nil
                failedUntil[request] = Date().addingTimeInterval(Self.negativeCacheDuration)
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

    /// Warms unique artwork requests without allowing one failed image to stop
    /// the rest of a result page. The caller owns this task's lifecycle.
    func prefetch(
        _ requests: [PyncmdArtworkRequest],
        maxConcurrent: Int = 3
    ) async {
        var seen = Set<PyncmdArtworkRequest>()
        let uniqueRequests = requests.filter { seen.insert($0).inserted }
        guard !uniqueRequests.isEmpty else { return }
        let concurrency = min(max(1, maxConcurrent), uniqueRequests.count)
        var nextIndex = 0

        await withTaskGroup(of: Void.self) { group in
            func addNext() {
                guard nextIndex < uniqueRequests.count else { return }
                let request = uniqueRequests[nextIndex]
                nextIndex += 1
                group.addTask { [self] in
                    _ = try? await data(for: request)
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
            [.modificationDate: Date()],
            ofItemAtPath: fileURL.path
        )
        return data
    }

    private func isCurrent(
        _ pending: PyncmdArtworkInFlight,
        for request: PyncmdArtworkRequest
    ) -> Bool {
        generation == pending.generation && inFlight[request]?.id == pending.id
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
            // Disk cache failure must not hide an otherwise valid cover. The
            // bounded memory cache still prevents repeated work this session.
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
        ) else {
            return
        }

        let entries = urls.compactMap { url -> DiskCacheEntry? in
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true
            else {
                return nil
            }
            return DiskCacheEntry(
                url: url,
                size: max(values.fileSize ?? 0, 0),
                lastAccessedAt: values.contentModificationDate ?? .distantPast
            )
        }
        var remainingSize = entries.reduce(0) { $0 + $1.size }
        var remainingCount = entries.count
        guard remainingSize > Self.maximumDiskSize
                || remainingCount > Self.maximumDiskFileCount
        else {
            return
        }

        for entry in entries.sorted(by: { $0.lastAccessedAt < $1.lastAccessedAt }) {
            guard remainingSize > Self.maximumDiskSize
                    || remainingCount > Self.maximumDiskFileCount
            else {
                break
            }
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
        guard url.scheme?.lowercased() == "https" else {
            throw PyncmdArtworkCacheError.insecureArtworkURL
        }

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
            throw PyncmdArtworkCacheError.downloadFailed
        }

        guard let http = response as? HTTPURLResponse,
              http.url?.scheme?.lowercased() == "https",
              (200..<300).contains(http.statusCode)
        else {
            throw PyncmdArtworkCacheError.invalidResponse
        }
        if response.expectedContentLength > Int64(Self.maximumDataSize) {
            throw PyncmdArtworkCacheError.imageTooLarge
        }
        guard !data.isEmpty else {
            throw PyncmdArtworkCacheError.invalidImage
        }
        guard data.count <= Self.maximumDataSize else {
            throw PyncmdArtworkCacheError.imageTooLarge
        }
        guard Self.isValidImageData(data) else {
            throw PyncmdArtworkCacheError.invalidImage
        }
        return data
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

    private static func cacheKey(for request: PyncmdArtworkRequest) -> String {
        let material = "\(request.source.rawValue)\u{0}\(request.id)\u{0}\(request.size)"
        let digest = SHA256.hash(data: Data(material.utf8))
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
            .appendingPathComponent("PyncmdArtwork", isDirectory: true)
    }
}

/// A cancellation-aware FIFO gate shared by visible loads and prefetches from
/// one cache instance. The shared cache therefore provides a process-wide
/// request limit, while tests can construct isolated caches with smaller limits.
private actor PyncmdArtworkRequestGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private let limit: Int
    private var activeCount = 0
    private var waiters: [Waiter] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func withPermit<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire()
        defer { release() }

        // Cancellation can race with a queued continuation being resumed. In
        // that case this check returns the transferred permit immediately.
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        guard activeCount >= limit else {
            activeCount += 1
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            return
        }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func release() {
        if waiters.isEmpty {
            activeCount = max(0, activeCount - 1)
        } else {
            // Keep activeCount unchanged while transferring this permit to the
            // oldest waiter.
            waiters.removeFirst().continuation.resume()
        }
    }
}

nonisolated private struct DiskCacheEntry {
    let url: URL
    let size: Int
    let lastAccessedAt: Date
}

nonisolated private struct PyncmdArtworkInFlight: Sendable {
    let id: UUID
    let generation: UUID
    let task: Task<Data, Error>
}
