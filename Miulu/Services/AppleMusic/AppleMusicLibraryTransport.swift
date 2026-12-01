import Foundation
import CryptoKit
@preconcurrency import MusicKit

/// Tokens remain in memory. The hash scopes cached playlists to this system
/// session; MusicKit does not expose an Apple account identifier.
nonisolated struct AppleMusicLibrarySession: Sendable {
    let developerToken: String
    let userToken: String
    var sessionID: String { SHA256.hash(data: Data(userToken.utf8)).map { String(format: "%02x", $0) }.joined() }
    var account: MusicSourceAccount {
        MusicSourceAccount(source: .appleMusic, userID: sessionID, nickname: "Apple Music", avatarURL: nil)
    }
}

nonisolated protocol AppleMusicLibraryTransport: Sendable {
    func session() async throws -> AppleMusicLibrarySession?
    func response(for request: URLRequest, session: AppleMusicLibrarySession) async throws -> (Data, Int)
}

/// MusicKit generates the credentials. Explicit headers bind each HTTP write
/// to the validated session instead of silently substituting a new account.
nonisolated final class MusicKitLibraryTransport: AppleMusicLibraryTransport, Sendable {
    private let network: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        network = URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
    }

    func session() async throws -> AppleMusicLibrarySession? {
        guard MusicAuthorization.currentStatus == .authorized else { return nil }
        guard try await MusicSubscription.current.hasCloudLibraryEnabled else { return nil }
        let provider = MusicDataRequest.tokenProvider
        let developer = try await provider.developerToken(options: [])
        // MusicKit owns token invalidation. Forcing a newly issued token on
        // every check would turn ordinary rotation into an account switch.
        let user = try await provider.userToken(for: developer, options: [])
        guard MusicAuthorization.currentStatus == .authorized else { return nil }
        guard !developer.isEmpty, !user.isEmpty else { throw MusicServiceError.invalidResponse }
        return AppleMusicLibrarySession(developerToken: developer, userToken: user)
    }

    func response(for request: URLRequest, session: AppleMusicLibrarySession) async throws -> (Data, Int) {
        var request = request
        request.setValue("Bearer \(session.developerToken)", forHTTPHeaderField: "Authorization")
        request.setValue(session.userToken, forHTTPHeaderField: "Music-User-Token")
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MusicServiceError.invalidResponse }
        return (data, http.statusCode)
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
