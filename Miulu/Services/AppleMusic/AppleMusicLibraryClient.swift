import Foundation

nonisolated struct AppleMusicLibraryClient: Sendable {
    static let shared = AppleMusicLibraryClient(transport: MusicKitLibraryTransport())
    let transport: any AppleMusicLibraryTransport

    func account() async throws -> MusicSourceAccount? {
        try await transport.session()?.account
    }

    func playlists(for account: MusicSourceAccount) async throws -> [MusicPlaylistSnapshot] {
        let session = try await requireSession(owner: account.id)
        let values = try await resources(path: "/v1/me/library/playlists?limit=100", session: session)
        return try values.map { value in
            guard value.type == "library-playlists", let attributes = value.attributes,
                  let name = attributes.name, !value.id.isEmpty else { throw MusicServiceError.invalidResponse }
            return MusicPlaylistSnapshot(source: .appleMusic, externalID: value.id, title: name,
                subtitle: attributes.description?.standard ?? "", artworkURL: attributes.artworkURL,
                trackCount: 0, ownerAccountID: account.userID,
                isEditable: attributes.canEdit == true, allowsRemovingTracks: false)
        }
    }

    func tracks(id: String, owner: String) async throws -> [MusicTrackSnapshot] {
        let session = try await requireSession(owner: owner)
        let values = try await resources(path: "/v1/me/library/playlists/\(try component(id))/tracks?limit=100", session: session)
        // Music videos are valid playlist entries, but not songs in our library.
        return try values.filter { $0.type == "library-songs" || $0.type == "songs" }.map { value in
            guard let attributes = value.attributes, let name = attributes.name,
                  let artist = attributes.artistName, !value.id.isEmpty else { throw MusicServiceError.invalidResponse }
            let catalogID = value.type == "songs" ? value.id : attributes.playParams?.catalogId
            let identifier = catalogID.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 } ?? "library:\(value.id)"
            return MusicTrackSnapshot(source: .appleMusic, catalogID: identifier, playbackID: identifier,
                title: name, artists: [artist], album: attributes.albumName ?? "",
                pictureID: attributes.artworkURL, lyricID: nil,
                duration: Double(attributes.durationInMillis ?? 0) / 1000)
        }
    }

    func mutationContext(owner: String) async throws -> MusicPlaylistMutationContext {
        let session = try await requireSession(owner: owner)
        return MusicPlaylistMutationContext(source: .appleMusic, ownerAccountID: owner, sessionID: session.sessionID)
    }

    func validate(_ context: MusicPlaylistMutationContext) async throws {
        _ = try await requireSession(context: context)
    }

    func add(id: String, to playlistID: String, context: MusicPlaylistMutationContext) async throws {
        let session = try await requireSession(context: context)
        let library = id.hasPrefix("library:")
        let songID = library ? String(id.dropFirst("library:".count)) : id
        guard !songID.isEmpty else { throw MusicServiceError.invalidResponse }
        var request = try request(path: "/v1/me/library/playlists/\(try component(playlistID))/tracks")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TracksBody(data: [.init(id: songID, type: library ? "library-songs" : "songs")]))
        _ = try await response(request, session: session, expectedStatus: 204)
        try await validate(context)
    }

    private func requireSession(owner: String? = nil, context: MusicPlaylistMutationContext? = nil) async throws -> AppleMusicLibrarySession {
        try Task.checkCancellation()
        guard let session = try await transport.session() else { throw MusicServiceError.loginRequired }
        if let owner, session.account.id != owner { throw CancellationError() }
        if let context {
            guard context.source == .appleMusic, context.ownerAccountID == session.account.id,
                  context.sessionID == session.sessionID else { throw CancellationError() }
        }
        try Task.checkCancellation()
        return session
    }

    private func resources(path: String, session: AppleMusicLibrarySession) async throws -> [Resource] {
        var next: String? = path
        var seenPages: Set<URL> = []
        var result: [Resource] = []
        while let path = next {
            let request = try request(path: path)
            guard let url = request.url, seenPages.insert(url).inserted else { throw MusicServiceError.invalidResponse }
            let data = try await response(request, session: session, expectedStatus: 200)
            let page = try JSONDecoder().decode(Page.self, from: data)
            result.append(contentsOf: page.data)
            next = page.next
        }
        _ = try await requireSession(owner: session.account.id)
        return result
    }

    private func response(_ request: URLRequest, session: AppleMusicLibrarySession, expectedStatus: Int) async throws -> Data {
        _ = try await requireSession(owner: session.account.id)
        let (data, status) = try await transport.response(for: request, session: session)
        try Task.checkCancellation()
        guard status == expectedStatus else {
            switch status {
            case 401: throw MusicServiceError.requestFailed("Apple Music 登录状态已失效，请刷新授权状态")
            case 403: throw MusicServiceError.requestFailed("Apple Music 无法访问云端资料库，请检查订阅、资料库同步与 MusicKit 配置")
            default: throw MusicServiceError.requestFailed("Apple Music 资料库请求失败（\(status)）")
            }
        }
        return data
    }

    /// Pagination must stay on the personal-library endpoint before attaching credentials.
    private func request(path: String) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: URL(string: "https://api.music.apple.com")!)?.absoluteURL,
              url.scheme == "https", url.host == "api.music.apple.com", url.port == nil,
              url.user == nil, url.password == nil, url.path.hasPrefix("/v1/me/library/") else {
            throw MusicServiceError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func component(_ value: String) throws -> String {
        guard !value.isEmpty, value != ".", value != "..",
              let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: ".-_"))) else {
            throw MusicServiceError.invalidResponse
        }
        return encoded
    }

    private struct Page: Decodable { let data: [Resource]; let next: String? }
    private struct Resource: Decodable { let id: String; let type: String; let attributes: Attributes? }
    private struct Attributes: Decodable {
        let name: String?
        let artistName: String?
        let albumName: String?
        let durationInMillis: Int?
        let canEdit: Bool?
        let artwork: Artwork?
        let playParams: PlayParameters?
        let description: Description?
        var artworkURL: String? {
            artwork?.url.replacingOccurrences(of: "{w}", with: "600").replacingOccurrences(of: "{h}", with: "600")
                .replacingOccurrences(of: "{f}", with: "jpg")
        }
    }
    private struct Artwork: Decodable { let url: String }
    private struct PlayParameters: Decodable { let catalogId: String? }
    private struct Description: Decodable { let standard: String? }
    private struct TracksBody: Encodable {
        struct Item: Encodable { let id: String; let type: String }
        let data: [Item]
    }
}
