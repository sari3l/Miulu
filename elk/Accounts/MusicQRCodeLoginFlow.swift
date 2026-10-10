import Foundation

/// One cancellable flow owns ticket replacement and polling. Expired tickets
/// are removed before requesting a replacement, including after foregrounding.
@MainActor
enum MusicQRCodeLoginFlow {
    static func authenticate(
        begin: () async throws -> MusicLoginTicket,
        poll: (MusicLoginTicket) async throws -> MusicLoginState,
        showTicket: (MusicLoginTicket?) async throws -> Void,
        showState: (MusicLoginState) -> Void,
        wait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(1_200)) }
    ) async throws {
        while true {
            try Task.checkCancellation()
            try await showTicket(nil)
            let ticket = try await begin()
            try Task.checkCancellation()
            try await showTicket(ticket)
            try Task.checkCancellation()
            showState(.waiting)

            var consecutivePollingErrors = 0
            pollTicket: while true {
                try await wait()
                try Task.checkCancellation()
                let state: MusicLoginState
                do {
                    state = try await poll(ticket)
                    consecutivePollingErrors = 0
                } catch let error as MusicServiceError {
                    guard case .transientNetwork = error else { throw error }
                    consecutivePollingErrors += 1
                    if consecutivePollingErrors >= 10 { throw error }
                    continue
                }
                try Task.checkCancellation()
                showState(state)
                switch state {
                case .authenticated:
                    return
                case .expired:
                    break pollTicket
                case .waiting, .scanned:
                    continue
                }
            }
        }
    }
}

nonisolated enum MusicLoginErrorPresentation {
    static func message(for error: Error) -> String {
        if error is URLError { return "网络连接暂时不可用，请检查网络后重试。" }
        if let serviceError = error as? MusicServiceError {
            switch serviceError {
            case .transientNetwork:
                return "网络连接暂时不可用，请检查网络后重试。"
            case .loginExpired:
                return "登录确认已失效，请重新扫码。"
            default:
                break
            }
        }
        // Provider and OS diagnostics may contain internal details or English
        // descriptions. Keep those out of the customer-facing login surface.
        return "暂时无法完成登录，请稍后重试。"
    }
}
