import Foundation

nonisolated enum ArtworkDataLoaderError: Error, Sendable {
    case invalidResponse
    case imageTooLarge
}

/// Reuses the caller's session and receives bounded Data chunks. A task delegate
/// rejects oversized headers before buffering body chunks and cancels unknown-length bodies
/// as soon as a chunk would exceed the budget, without a second unbounded buffer.
nonisolated enum ArtworkDataLoader {
    static func data(for request: URLRequest, session: URLSession, maximumBytes: Int,
                     validateResponse: @escaping @Sendable (HTTPURLResponse) -> Bool) async throws -> Data {
        try Task.checkCancellation()
        let receiver = ArtworkDataReceiver(maximumBytes: maximumBytes, validateResponse: validateResponse)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                task.delegate = receiver
                receiver.start(task: task, continuation: continuation)
            }
        } onCancel: {
            receiver.cancel()
        }
    }
}

private nonisolated final class ArtworkDataReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private let validateResponse: @Sendable (HTTPURLResponse) -> Bool
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data, Error>?
    private var result: Result<Data, Error>?
    private var acceptedResponse = false
    private var buffer = Data()

    init(maximumBytes: Int, validateResponse: @escaping @Sendable (HTTPURLResponse) -> Bool) {
        self.maximumBytes = max(0, maximumBytes)
        self.validateResponse = validateResponse
    }

    func start(task: URLSessionDataTask, continuation: CheckedContinuation<Data, Error>) {
        let completed = lock.withLock { () -> Result<Data, Error>? in
            if let result { return result }
            self.task = task
            self.continuation = continuation
            return nil
        }
        if let completed {
            task.cancel()
            continuation.resume(with: completed)
        } else {
            task.resume()
        }
    }

    func cancel() { finish(.failure(CancellationError()), cancelTask: true) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, validateResponse(http) else {
            finish(.failure(ArtworkDataLoaderError.invalidResponse), cancelTask: true)
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength <= Int64(maximumBytes) else {
            finish(.failure(ArtworkDataLoaderError.imageTooLarge), cancelTask: true)
            completionHandler(.cancel)
            return
        }
        let accepted = lock.withLock {
            guard result == nil else { return false }
            acceptedResponse = true
            if response.expectedContentLength > 0 {
                buffer.reserveCapacity(Int(response.expectedContentLength))
            }
            return true
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let overflow = lock.withLock {
            guard result == nil else { return false }
            guard acceptedResponse, data.count <= maximumBytes - buffer.count else { return true }
            buffer.append(data)
            return false
        }
        if overflow { finish(.failure(ArtworkDataLoaderError.imageTooLarge), cancelTask: true) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error), cancelTask: false)
        } else {
            let value: Result<Data, Error> = lock.withLock {
                acceptedResponse ? .success(buffer) : .failure(ArtworkDataLoaderError.invalidResponse)
            }
            finish(value, cancelTask: false)
        }
    }

    private func finish(_ value: Result<Data, Error>, cancelTask: Bool) {
        let pending = lock.withLock { () -> (CheckedContinuation<Data, Error>?, URLSessionDataTask?, Result<Data, Error>) in
            if result == nil {
                result = value
                buffer = Data()
            }
            let terminal = result!
            if cancelTask, let task {
                // Keep the request gate occupied until URLSession acknowledges
                // cancellation. Resuming here would allow a replacement request
                // to start while the old transport is still stopping.
                return (nil, task, terminal)
            }
            let pending = (continuation, nil as URLSessionDataTask?, terminal)
            continuation = nil
            task = nil
            return pending
        }
        if cancelTask { pending.1?.cancel() }
        pending.0?.resume(with: pending.2)
    }
}
