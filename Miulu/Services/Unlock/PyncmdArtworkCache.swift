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
    private let disk: ArtworkDiskStore
    private let requestGate: ArtworkRequestGate
    private let memory = NSCache<NSString, NSData>()
    private var inFlight: [PyncmdArtworkRequest: PyncmdArtworkInFlight] = [:]
    private var failedUntil: [PyncmdArtworkRequest: Date] = [:]
    private var generation: UUID
    private var persistence: Task<Void, Never>?

    init(
        client: PyncmdClient = .shared,
        session: URLSession? = nil,
        cacheDirectory: URL? = nil,
        maximumConcurrentRequests: Int = 4
    ) {
        self.client = client
        self.session = session ?? Self.makeSession()
        let generation = UUID()
        self.generation = generation
        let directory = cacheDirectory ?? Self.defaultCacheDirectory()
        self.disk = ArtworkDiskStore(
            directory: directory,
            location: cacheDirectory.map { .custom($0) } ?? .standard(.pyncmdArtwork),
            maximumSize: Self.maximumDiskSize,
            maximumCount: Self.maximumDiskFileCount,
            generation: generation
        )
        self.requestGate = ArtworkRequestGate(limit: maximumConcurrentRequests)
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

        if retryFailedRequest {
            failedUntil[request] = nil
        }
        if let expiration = failedUntil[request] {
            guard expiration <= Date() else {
                throw PyncmdArtworkCacheError.temporarilyUnavailable
            }
            failedUntil[request] = nil
        }

        let consumerID = UUID()
        let pending: PyncmdArtworkInFlight
        if var existing = inFlight[request] {
            existing.consumers.insert(consumerID)
            inFlight[request] = existing
            pending = existing
        } else {
            let session = session
            let gate = requestGate
            let disk = disk
            let generation = generation
            let client = client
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
                    let artworkURL = try await client.artwork(
                        source: request.source, id: request.id, size: request.size
                    )
                    return try await Self.downloadAndValidate(from: artworkURL, session: session)
                }
                return ArtworkDataResult(data: downloaded, needsPersistence: true)
            }
            pending = PyncmdArtworkInFlight(
                id: UUID(), generation: generation, task: task, consumers: [consumerID]
            )
            inFlight[request] = pending
        }

        do {
            let result = try await withTaskCancellationHandler {
                try await pending.task.value
            } onCancel: {
                Task { await self.cancelConsumer(consumerID, pendingID: pending.id, for: request) }
            }
            let downloaded = result.data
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
            cancelConsumer(consumerID, pendingID: pending.id, for: request)
            throw CancellationError()
        } catch {
            if isCurrent(pending, for: request) {
                inFlight[request] = nil
                failedUntil[request] = Date().addingTimeInterval(Self.negativeCacheDuration)
            }
            throw error
        }
    }

    private func cancelConsumer(_ consumerID: UUID, pendingID: UUID, for request: PyncmdArtworkRequest) {
        guard var pending = inFlight[request], pending.id == pendingID else { return }
        pending.consumers.remove(consumerID)
        if pending.consumers.isEmpty {
            inFlight[request] = nil
            pending.task.cancel()
        } else {
            inFlight[request] = pending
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

    private func isCurrent(
        _ pending: PyncmdArtworkInFlight,
        for request: PyncmdArtworkRequest
    ) -> Bool {
        generation == pending.generation && inFlight[request]?.id == pending.id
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
        request.setValue("Miulu/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        do {
            data = try await ArtworkDataLoader.data(for: request, session: session, maximumBytes: Self.maximumDataSize) { http in
                http.url?.scheme?.lowercased() == "https" && (200..<300).contains(http.statusCode)
            }
            try Task.checkCancellation()
        } catch ArtworkDataLoaderError.invalidResponse {
            throw PyncmdArtworkCacheError.invalidResponse
        } catch ArtworkDataLoaderError.imageTooLarge {
            throw PyncmdArtworkCacheError.imageTooLarge
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PyncmdArtworkCacheError.downloadFailed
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

nonisolated private struct PyncmdArtworkInFlight: Sendable {
    let id: UUID
    let generation: UUID
    let task: Task<ArtworkDataResult, Error>
    var consumers: Set<UUID>
}
