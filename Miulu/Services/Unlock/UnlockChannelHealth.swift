import Foundation

nonisolated enum UnlockFailureScope: Sendable {
    case connection, audioConnection, restricted, recording

    static func classify(_ error: Error) -> Self {
        if let error = error as? YouTubeUnlockError {
            switch error {
            case .transport, .timedOut: return .connection
            case .audioTransport: return .audioConnection
            case .http(let status): return status == 429 || status >= 500 ? .connection : .restricted
            case .regionUnavailable, .loginRequired, .verificationRequired,
                 .unsupportedClient, .bootstrapChanged: return .restricted
            default: return .recording
            }
        }
        if let error = error as? PyncmdError {
            return error.affectsServiceAvailability ? .connection : .recording
        }
        if case UnblockService.ResolutionError.serviceUnavailable = error { return .connection }
        if case UnlockChannelError.timedOut = error { return .connection }
        return .recording
    }
}

nonisolated enum UnlockChannelError: LocalizedError {
    case skipped(String), timedOut
    var errorDescription: String? {
        switch self {
        case .skipped(let channel): "\(channel)已关闭或暂不可用，已跳过"
        case .timedOut: "备用音源解析超时"
        }
    }
}

/// Ephemeral evidence for this device/network. A homepage/API success cannot
/// erase a player verification requirement or prove that audio can be played.
nonisolated struct UnlockChannelHealth: Equatable, Sendable {
    var checkedAt: Date?
    var serviceReachable: Bool?
    var audioVerifiedAt: Date?
    var failureCount = 0
    var retryAfter: Date?
    var restriction: String?
    var lastFailure: String?
    var audioConnectionFailure = false

    func shouldSkip(at now: Date) -> Bool {
        retryAfter.map { now < $0 } ?? false
    }

    mutating func serviceSucceeded(at now: Date) {
        checkedAt = now
        serviceReachable = true
        // Probing the API does not establish that an audio/CDN failure recovered.
        // Let one real request try again after an audio cooldown instead.
        if restriction == nil, !audioConnectionFailure {
            failureCount = 0
            retryAfter = nil
            lastFailure = nil
        }
    }

    mutating func audioSucceeded(at now: Date) {
        serviceSucceeded(at: now)
        audioVerifiedAt = now
        audioConnectionFailure = false
        failureCount = 0
        retryAfter = nil
        restriction = nil
        lastFailure = nil
    }

    mutating func failed(_ scope: UnlockFailureScope, message: String, at now: Date) {
        guard scope != .recording else { return }
        checkedAt = now
        lastFailure = message
        audioVerifiedAt = nil
        switch scope {
        case .connection, .audioConnection:
            if scope == .connection { serviceReachable = false }
            if scope == .audioConnection { audioConnectionFailure = true }
            failureCount += 1
            if failureCount >= 2 {
                let delay = min(900.0, 180 * pow(2, Double(min(failureCount - 2, 3))))
                retryAfter = now.addingTimeInterval(delay)
            }
        case .restricted:
            restriction = message
            retryAfter = now.addingTimeInterval(900)
        case .recording: break
        }
    }

    mutating func allowManualRetry() {
        retryAfter = nil
        failureCount = 0
        // Keep the actual restriction visible until an audio attempt succeeds.
    }
}

nonisolated func withUnlockDeadline<Value: Sendable>(
    seconds: Double, operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw UnlockChannelError.timedOut
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
