import CoreGraphics
import Darwin
import Foundation
import ImageIO

nonisolated enum PyncmdSource: String, Sendable { case netease, joox }
nonisolated struct PyncmdClient: Sendable {
    static let shared = PyncmdClient()
    func artwork(source: PyncmdSource, id: String, size: Int) async throws -> URL {
        try Task.checkCancellation()
        return URL(string: "https://artwork-fixture.invalid/\(id)")!
    }
}

nonisolated struct StreamPlan: Sendable {
    var payload: Data? = nil
    var length: Int
    var contentLength: Int? = nil
    var chunkSize = 64 * 1024
    var headerDelay = 0.0
    var bodyDelay = 0.01
    var chunkDelay = 0.0005
    var status = 200
}
nonisolated final class StreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var plan = StreamPlan(length: 0)
    private var calls = 0, delivered = 0, stopped = 0, active = 0
    func configure(_ plan: StreamPlan) { lock.withLock {
        precondition(active == 0)
        self.plan = plan; calls = 0; delivered = 0; stopped = 0
    } }
    func start() -> StreamPlan { lock.withLock { calls += 1; active += 1; return plan } }
    func sent(_ count: Int) { lock.withLock { delivered += count } }
    func finish(stopped: Bool) { lock.withLock { active -= 1; if stopped { self.stopped += 1 } } }
    func stats() -> (calls: Int, delivered: Int, stopped: Int, active: Int) { lock.withLock { (calls, delivered, stopped, active) } }
}
nonisolated final class DispositionCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func receive(_ disposition: URLSession.ResponseDisposition) { lock.withLock { cancelled = disposition == .cancel } }
    var wasCancelled: Bool { lock.withLock { cancelled } }
}
nonisolated final class StreamProtocol: URLProtocol, @unchecked Sendable {
    static let state = StreamState()
    private let lock = NSLock()
    private var finished = false
    private var plan = StreamPlan(length: 0)
    private var offset = 0
    private let queue = DispatchQueue(label: "miulu.artwork-stream-fixture")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        plan = Self.state.start()
        queue.asyncAfter(deadline: .now() + plan.headerDelay) { self.beginResponse() }
    }
    private func beginResponse() {
        guard !lock.withLock({ finished }) else { return }
        var headers = ["Content-Type": "image/png"]
        if let count = plan.contentLength { headers["Content-Length"] = String(count) }
        let response = HTTPURLResponse(url: request.url!, statusCode: plan.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        queue.asyncAfter(deadline: .now() + plan.bodyDelay) { self.emit() }
    }
    private func finish(stopped: Bool) -> Bool {
        lock.withLock {
            guard !finished else { return false }
            finished = true
            Self.state.finish(stopped: stopped)
            return true
        }
    }
    private func emit() {
        guard !lock.withLock({ finished }) else { return }
        let end = min(offset + plan.chunkSize, plan.length)
        let data = plan.payload?.subdata(in: offset..<end) ?? Data(repeating: 0x55, count: end - offset)
        Self.state.sent(data.count)
        client?.urlProtocol(self, didLoad: data)
        offset = end
        if end == plan.length {
            if finish(stopped: false) { client?.urlProtocolDidFinishLoading(self) }
        } else {
            queue.asyncAfter(deadline: .now() + plan.chunkDelay) { self.emit() }
        }
    }
    override func stopLoading() { _ = finish(stopped: true) }
}

@main struct ArtworkDownloadLimitsProbe {
    static let maximum = 20 * 1024 * 1024
    static var failures = 0
    static func expect(_ success: Bool, _ description: String) {
        if !success { failures += 1 }
        FileHandle.standardOutput.write(Data("\(success ? "PASS" : "FAIL") \(description)\n".utf8))
    }
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
    static func settled() async throws {
        for _ in 0..<1000 {
            if StreamProtocol.state.stats().active == 0 { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw ProbeError.fixtureDidNotStop
    }
    static func tooLarge(_ error: Error) -> Bool {
        if let remote = error as? RemoteArtworkCacheError, case .imageTooLarge = remote { return true }
        if let pyncmd = error as? PyncmdArtworkCacheError, case .imageTooLarge = pyncmd { return true }
        return false
    }
    static func invalidResponse(_ error: Error) -> Bool {
        if let remote = error as? RemoteArtworkCacheError, case .invalidResponse = remote { return true }
        if let pyncmd = error as? PyncmdArtworkCacheError, case .invalidResponse = pyncmd { return true }
        return false
    }
    static func exercise(_ name: String, png: Data,
                         load: @escaping @Sendable (String) async throws -> Data,
                         clear: @escaping @Sendable () async throws -> Void) async throws {
        for declared in [maximum + 4 * 1024 * 1024, nil, 1024] {
            let length = maximum + 4 * 1024 * 1024
            let known = declared == length
            let scenario = known ? "header" : (declared == nil ? "unknown-length stream" : "understated-length stream")
            StreamProtocol.state.configure(.init(length: length, contentLength: declared, bodyDelay: 0.03))
            do { _ = try await load("oversized-\(scenario)"); expect(false, "\(name) must reject oversized image") }
            catch { expect(tooLarge(error), "\(name) oversized \(scenario) retains imageTooLarge error") }
            try await settled()
            let stats = StreamProtocol.state.stats()
            // URLProtocol deliveries are upstream of URLSession's delegate;
            // Foundation can hand over response headers with in-flight body
            // chunks. This measures early transport stop, not receiver storage.
            let upperBound = known ? 16 * 64 * 1024 : maximum + 4 * 64 * 1024
            expect(stats.stopped == 1 && stats.delivered <= upperBound,
                   "\(name) oversized \(scenario) stops early: bytes=\(stats.delivered), stopped=\(stats.stopped)")
            try await clear()
        }
        StreamProtocol.state.configure(.init(length: 64 * 1024 * 1024, bodyDelay: 0.01, chunkDelay: 0.001))
        let cancelled = Task { try await load("cancel-stream") }
        for _ in 0..<1000 {
            if StreamProtocol.state.stats().delivered >= 64 * 1024 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; expect(false, "\(name) cancellation must fail") }
        catch { expect(error is CancellationError, "\(name) active stream cancellation remains CancellationError") }
        try await settled()
        let cancellation = StreamProtocol.state.stats()
        expect(cancellation.stopped == 1 && cancellation.delivered < maximum,
               "\(name) cancellation stops the active transfer: bytes=\(cancellation.delivered)")
        try await clear()

        StreamProtocol.state.configure(.init(payload: png, length: png.count, contentLength: png.count))
        let image = try await load("normal-image")
        let cached = try await load("normal-image")
        try await settled()
        expect(image == png && cached == png && StreamProtocol.state.stats().calls == 1,
               "\(name) valid image bytes and memory cache reuse remain unchanged")
        try await clear()

        StreamProtocol.state.configure(.init(length: maximum + 4 * 1024 * 1024, bodyDelay: 0.03, status: 503))
        do { _ = try await load("bad-http"); expect(false, "\(name) rejects bad HTTP response") }
        catch { expect(invalidResponse(error), "\(name) HTTP failure retains invalidResponse error") }
        try await settled()
        let badHTTP = StreamProtocol.state.stats()
        expect(badHTTP.stopped == 1 && badHTTP.delivered <= 16 * 64 * 1024,
               "\(name) bad HTTP header stops transfer early: bytes=\(badHTTP.delivered), stopped=\(badHTTP.stopped)")
        try await clear()
    }
    static func headerDisposition() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://artwork-fixture.invalid/header-disposition")!
        // No task resumes here. Exercise the production delegate in Foundation
        // callback order; only its access modifier differs in the test target.
        for oversized in [true, false] {
            let receiver = ArtworkDataReceiver(maximumBytes: maximum) { $0.statusCode == 200 }
            let task = session.dataTask(with: url)
            let decision = DispositionCapture()
            let response = HTTPURLResponse(url: url, statusCode: oversized ? 200 : 503, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": String(maximum + 1)])!
            receiver.urlSession(session, dataTask: task, didReceive: response) { decision.receive($0) }
            // A queued late data callback cannot turn a rejected response into
            // success or replace its original error when start registers later.
            receiver.urlSession(session, dataTask: task, didReceive: Data(repeating: 0x55, count: 64 * 1024))
            receiver.urlSession(session, task: task, didCompleteWithError: nil)
            do {
                _ = try await withCheckedThrowingContinuation { receiver.start(task: task, continuation: $0) }
                expect(false, "rejected header must retain its original failure")
            } catch {
                let correct: Bool
                if let error = error as? ArtworkDataLoaderError {
                    switch error {
                    case .imageTooLarge: correct = oversized
                    case .invalidResponse: correct = !oversized
                    }
                } else { correct = false }
                expect(decision.wasCancelled && correct,
                       "receiver \(oversized ? "oversized" : "bad HTTP") header returns cancel, preserves error through late data and continuation registration")
            }
        }
    }
    static func cancellationBoundaries() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://artwork-fixture.invalid/cancel-boundary")!)
        let load: @Sendable () async throws -> Data = {
            try await ArtworkDataLoader.data(for: request, session: session, maximumBytes: maximum) { $0.statusCode == 200 }
        }
        StreamProtocol.state.configure(.init(length: 1024, headerDelay: 0.1))
        let preCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await load()
        }
        do { _ = try await preCancelled.value; expect(false, "loader rejects pre-cancelled task") }
        catch { expect(error is CancellationError && StreamProtocol.state.stats().calls == 0,
                       "loader pre-cancelled task creates no HTTP request") }

        let waiting = Task { try await load() }
        while StreamProtocol.state.stats().calls == 0 { try await Task.sleep(for: .milliseconds(1)) }
        waiting.cancel()
        do { _ = try await waiting.value; expect(false, "loader waiting-header cancellation must throw") }
        catch { expect(error is CancellationError, "loader cancellation after task install completes while awaiting header") }
        try await settled()
        let waitingStats = StreamProtocol.state.stats()
        expect(waitingStats.stopped == 1 && waitingStats.delivered == 0,
               "loader cancellation while awaiting header stops with zero body bytes")

        StreamProtocol.state.configure(.init(length: 1024, headerDelay: 0.1))
        var tasks: [Task<Data, Error>] = []
        for attempt in 0..<100 {
            let task = Task.detached { try await load() }
            tasks.append(task)
            if attempt.isMultiple(of: 2) { try await Task.sleep(for: .microseconds(100)) }
            task.cancel()
        }
        var cancelled = 0
        for task in tasks {
            do { _ = try await task.value }
            catch is CancellationError { cancelled += 1 }
            catch let error as URLError where error.code == .cancelled { cancelled += 1 }
        }
        try await settled()
        expect(cancelled == 100 && StreamProtocol.state.stats().calls > 0 && StreamProtocol.state.stats().delivered == 0,
               "loader 100 concurrent start/cancel attempts complete once with cancellation (HTTP starts=\(StreamProtocol.state.stats().calls))")
    }
    static func benchmark() async throws {
        let session = session()
        let request = URLRequest(url: URL(string: "https://artwork-fixture.invalid/one-megabyte")!)
        let payload = Data(repeating: 0x55, count: 1024 * 1024)
        var legacy: [Double] = [], bounded: [Double] = []
        for round in 0..<23 {
            for current in (round.isMultiple(of: 2) ? [false, true] : [true, false]) {
                StreamProtocol.state.configure(.init(payload: payload, length: payload.count, contentLength: payload.count,
                                                    bodyDelay: 0, chunkDelay: 0))
                let start = Date()
                let data: Data
                if current {
                    data = try await ArtworkDataLoader.data(for: request, session: session, maximumBytes: maximum) {
                        $0.statusCode == 200 && $0.url?.scheme == "https"
                    }
                } else { data = try await session.data(for: request).0 }
                let milliseconds = Date().timeIntervalSince(start) * 1000
                precondition(data == payload)
                try await settled()
                if round >= 3 {
                    if current { bounded.append(milliseconds) } else { legacy.append(milliseconds) }
                }
            }
        }
        let old = legacy.sorted()[legacy.count / 2], new = bounded.sorted()[bounded.count / 2]
        print(String(format: "MEASURE 1MiB transport only / 20 warmed alternating rounds: old data(for:) median %.3f ms, bounded chunk delegate %.3f ms, ratio %.2fx", old, new, new / old))
        // Guard against a material CPU/scheduling regression while allowing
        // normal sub-millisecond host jitter; this is not device UI profiling.
        expect(new <= max(old * 2, old + 2), "1MiB bounded receive stays within 2ms or 2x of the legacy transport")
    }
    static func pngData() -> Data {
        let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let png = pngData()
        let remote = RemoteArtworkCache(session: session(), cacheDirectory: root.appendingPathComponent("remote"))
        try await exercise("remote", png: png, load: { id in
            try await remote.data(for: URL(string: "https://artwork-fixture.invalid/\(id)")!)
        }, clear: { try await remote.clear() })
        let pyncmd = PyncmdArtworkCache(session: session(), cacheDirectory: root.appendingPathComponent("pyncmd"))
        try await exercise("pyncmd", png: png, load: { id in
            try await pyncmd.data(for: PyncmdArtworkRequest(source: .netease, id: id)!)
        }, clear: { try await pyncmd.clear() })
        try await cancellationBoundaries()
        try await headerDisposition()
        try await benchmark()
        if failures > 0 { exit(1) }
    }
    enum ProbeError: Error { case fixtureDidNotStop }
}
