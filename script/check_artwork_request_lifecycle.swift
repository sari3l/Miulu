import Foundation
import CoreGraphics
import ImageIO

nonisolated enum PyncmdSource: String, Sendable { case netease, joox }

// Only the provider URL lookup is stubbed. Production cache, gate, disk store,
// ImageIO validation and image pipeline are compiled unchanged by the script.
nonisolated struct PyncmdClient: Sendable {
    static let shared = PyncmdClient()
    func artwork(source: PyncmdSource, id: String, size: Int) async throws -> URL {
        try Task.checkCancellation()
        return URL(string: "https://artwork-fixture.invalid/\(id).png")!
    }
}

// Every request is served here; this executable cannot contact an artwork service.
nonisolated final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var payload = Data()
    nonisolated(unsafe) static var delay = 0.0
    nonisolated(unsafe) static var started = [String]()
    nonisolated(unsafe) static var active = 0
    nonisolated(unsafe) static var maximumActive = 0

    static func reset(delay: Double) {
        lock.withLock {
            precondition(active == 0)
            self.delay = delay
            started = []
            maximumActive = 0
        }
    }
    static func stats() -> (Int, Int, [String]) {
        lock.withLock { (started.count, maximumActive, started) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private let completionLock = NSLock()
    private var finished = false
    private func finishOnce() -> Bool {
        completionLock.withLock {
            if finished { return false }
            finished = true
            Self.lock.withLock { Self.active -= 1 }
            return true
        }
    }
    override func startLoading() {
        let (delay, data) = Self.lock.withLock {
            Self.started.append(request.url!.path)
            Self.active += 1
            Self.maximumActive = max(Self.maximumActive, Self.active)
            return (Self.delay, Self.payload)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            guard self.finishOnce() else { return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1", headerFields: ["Content-Type":"image/png"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { _ = finishOnce() }
}

@main struct ArtworkRequestLifecycleProbe {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
    static func main() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        FixtureProtocol.payload = pngData()
        let remote = RemoteArtworkCache(session: session(), cacheDirectory: root.appendingPathComponent("remote"),
                                        maximumConcurrentRequests: 2)
        try await exercise("remote", load: { id in
            try await remote.data(for: URL(string: "https://artwork-fixture.invalid/\(id).png")!)
        }, clear: { try await remote.clear() }, usage: { try await remote.diskUsage() })
        let pyncmd = PyncmdArtworkCache(session: session(), cacheDirectory: root.appendingPathComponent("pyncmd"),
                                        maximumConcurrentRequests: 2)
        try await exercise("pyncmd", load: { id in
            try await pyncmd.data(for: PyncmdArtworkRequest(source: .netease, id: id)!)
        }, clear: { try await pyncmd.clear() }, usage: { try await pyncmd.diskUsage() })

        let directory = root.appendingPathComponent("generation")
        let old = UUID(), current = UUID()
        let disk = ArtworkDiskStore(directory: directory, location: .custom(directory),
                                    maximumSize: 1024 * 1024, maximumCount: 10, generation: old)
        await disk.store(FixtureProtocol.payload, forKey: "old", generation: old)
        try await disk.clear(generation: current)
        await disk.store(FixtureProtocol.payload, forKey: "late-old", generation: old)
        let empty = try await disk.usage()
        precondition(empty == 0, "A late write must not repopulate a cleared cache")
        for i in 0..<30 {
            await disk.store(FixtureProtocol.payload, forKey: "current-\(i)", generation: current)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(files.count <= 10, "Amortized cleanup must respect the hard file cap")
        let usage = try await disk.usage()
        precondition(usage > 0)
        print("PASS: disk generation safety and bounded amortized pruning (\(files.count) files)")

        let gate = ArtworkRequestGate(limit: 2)
        let counter = ActiveCounter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    _ = try? await gate.withPermit {
                        await counter.enter()
                        try await Task.sleep(for: .milliseconds(2))
                        await counter.leave()
                    }
                }
            }
        }
        let peak = await counter.maximum
        precondition(peak == 2)
        print("PASS: shared work gate concurrency bound (\(peak))")
    }

    static func exercise(_ name: String,
                         load: @escaping @Sendable (String) async throws -> Data,
                         clear: @escaping @Sendable () async throws -> Void,
                         usage: @escaping @Sendable () async throws -> Int64) async throws {
        FixtureProtocol.reset(delay: 0.08)
        let a = Task { try? await load("shared") }
        let b = Task { try? await load("shared") }
        try await Task.sleep(for: .milliseconds(30))
        a.cancel()
        let cancelled = await a.value
        let surviving = await b.value
        precondition(cancelled == nil && surviving == FixtureProtocol.payload,
                     "Canceling one consumer must preserve the other consumer's shared download")
        precondition(FixtureProtocol.stats().0 == 1, "Same artwork must be coalesced")
        print("PASS: \(name) coalescing survives single-consumer cancellation")

        try await clear()
        FixtureProtocol.reset(delay: 0.08)
        let obsolete = (0..<32).map { i in Task { try? await load("obsolete-\(i)") } }
        try await Task.sleep(for: .milliseconds(30))
        obsolete.forEach { $0.cancel() }
        let next = try await load("current")
        for task in obsolete { _ = await task.value }
        let stats = FixtureProtocol.stats()
        FileHandle.standardOutput.write(Data("OBSERVE: \(name) obsolete queue (\(stats.0) downloads, peak \(stats.1), valid image \(next == FixtureProtocol.payload))\n".utf8))
        precondition(next == FixtureProtocol.payload)
        precondition(stats.0 <= 5, "Canceled queued consumers must not continue downloading: \(stats.0)")
        precondition(stats.1 <= 2)
        print("PASS: \(name) cancels obsolete queue (\(stats.0) downloads, peak \(stats.1))")

        try await clear()
        FixtureProtocol.reset(delay: 0.08)
        let inFlight = Task { try? await load("during-clear") }
        try await Task.sleep(for: .milliseconds(30))
        try await clear()
        let oldResult = await inFlight.value
        precondition(oldResult == nil)
        let empty = try await usage()
        precondition(empty == 0, "Cleared in-flight request must not persist later")
        _ = try await load("during-clear")
        precondition(FixtureProtocol.stats().0 == 2, "Cleared memory must not serve the canceled generation")
        try await clear()
        print("PASS: \(name) clear cancels requests and isolates cache generations")
    }
    static func pngData() -> Data {
        let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.7, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private actor ActiveCounter {
    private var active = 0
    private(set) var maximum = 0
    func enter() { active += 1; maximum = max(maximum, active) }
    func leave() { active -= 1 }
}
