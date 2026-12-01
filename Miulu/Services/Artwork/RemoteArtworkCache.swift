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
    private let disk: ArtworkDiskStore
    private let requestGate: ArtworkRequestGate
    private let memory = NSCache<NSURL, NSData>()
    private var inFlight: [URL: RemoteArtworkInFlight] = [:]
    private var failedUntil: [URL: Date] = [:]
    private var generation: UUID
    private var persistence: Task<Void, Never>?

    init(
        session: URLSession? = nil,
        cacheDirectory: URL? = nil,
        maximumConcurrentRequests: Int = 4
    ) {
        self.session = session ?? Self.makeSession()
        let generation = UUID()
        self.generation = generation
        let directory = cacheDirectory ?? Self.defaultCacheDirectory()
        self.disk = ArtworkDiskStore(
            directory: directory,
            location: cacheDirectory.map { .custom($0) } ?? .standard(.remoteArtwork),
            maximumSize: Self.maximumDiskSize,
            maximumCount: Self.maximumDiskFileCount,
            generation: generation
        )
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
        if retryFailedRequest {
            failedUntil[url] = nil
        }
        if let expiration = failedUntil[url] {
            guard expiration <= .now else {
                throw RemoteArtworkCacheError.temporarilyUnavailable
            }
            failedUntil[url] = nil
        }

        let consumerID = UUID()
        let pending: RemoteArtworkInFlight
        if var existing = inFlight[url] {
            existing.consumers.insert(consumerID)
            inFlight[url] = existing
            pending = existing
        } else {
            let session = session
            let gate = requestGate
            let disk = disk
            let generation = generation
            let task = Task {
                if let cached = await disk.data(
                    forKey: key, generation: generation,
                    validate: { Self.isValidImageData($0) }
                ) {
                    try Task.checkCancellation()
                    return ArtworkDataResult(data: cached, needsPersistence: false)
                }
                let downloaded = try await gate.withPermit {
                    try Task.checkCancellation()
                    return try await Self.downloadAndValidate(from: url, session: session)
                }
                return ArtworkDataResult(data: downloaded, needsPersistence: true)
            }
            pending = RemoteArtworkInFlight(
                id: UUID(), generation: generation, task: task, consumers: [consumerID]
            )
            inFlight[url] = pending
        }

        do {
            let result = try await withTaskCancellationHandler {
                try await pending.task.value
            } onCancel: {
                Task { await self.cancelConsumer(consumerID, pendingID: pending.id, for: url) }
            }
            let downloaded = result.data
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
                if result.needsPersistence {
                    let disk = disk
                    let previous = persistence
                    persistence = Task(priority: .utility) {
                        await previous?.value
                        await disk.store(downloaded, forKey: key, generation: pending.generation)
                    }
                }
            }
            try Task.checkCancellation()
            return downloaded
        } catch is CancellationError {
            cancelConsumer(consumerID, pendingID: pending.id, for: url)
            throw CancellationError()
        } catch {
            if isCurrent(pending, for: url) {
                inFlight[url] = nil
                failedUntil[url] = Date.now.addingTimeInterval(Self.negativeCacheDuration)
            }
            throw error
        }
    }

    private func cancelConsumer(_ consumerID: UUID, pendingID: UUID, for url: URL) {
        guard var pending = inFlight[url], pending.id == pendingID else { return }
        pending.consumers.remove(consumerID)
        if pending.consumers.isEmpty {
            inFlight[url] = nil
            pending.task.cancel()
        } else {
            inFlight[url] = pending
        }
    }

    func diskUsage() async throws -> Int64 {
        await persistence?.value
        return try await disk.usage()
    }

    func clear() async throws {
        generation = UUID()
        let pending = Array(inFlight.values)
        inFlight.removeAll(keepingCapacity: false)
        failedUntil.removeAll(keepingCapacity: false)
        memory.removeAllObjects()
        persistence = nil
        for request in pending { request.task.cancel() }
        try await disk.clear(generation: generation)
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

    private func isCurrent(_ pending: RemoteArtworkInFlight, for url: URL) -> Bool {
        generation == pending.generation && inFlight[url]?.id == pending.id
    }

    private static func downloadAndValidate(
        from url: URL,
        session: URLSession
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        request.setValue("Miulu/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        do {
            data = try await ArtworkDataLoader.data(for: request, session: session, maximumBytes: maximumDataSize) { http in
                http.url.map(Self.isAllowed) == true && (200..<300).contains(http.statusCode)
            }
            try Task.checkCancellation()
        } catch ArtworkDataLoaderError.invalidResponse {
            throw RemoteArtworkCacheError.invalidResponse
        } catch ArtworkDataLoaderError.imageTooLarge {
            throw RemoteArtworkCacheError.imageTooLarge
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw RemoteArtworkCacheError.downloadFailed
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

    nonisolated private static func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.host != nil
            && url.user == nil
            && url.password == nil
    }

    nonisolated private static func isValidImageData(_ data: Data) -> Bool {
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

    nonisolated private static func positiveInteger(_ value: Any?) -> Int? {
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

nonisolated private struct RemoteArtworkInFlight: Sendable {
    let id: UUID
    let generation: UUID
    let task: Task<ArtworkDataResult, Error>
    var consumers: Set<UUID>
}
