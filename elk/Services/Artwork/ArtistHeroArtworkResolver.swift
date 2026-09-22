import Foundation

/// The banner can use a different provider's image without changing the artist
/// route or rebinding that provider's album/song IDs.
actor ArtistHeroArtworkResolver {
    static let shared = ArtistHeroArtworkResolver()
    private var resolved: [CatalogEntityID: String] = [:]

    func artwork(
        for artist: MusicArtistSnapshot,
        recordings: [MusicTrackSnapshot],
        search: @Sendable (String) async throws -> [MusicTrackSnapshot],
        validate: @Sendable (URL) async throws -> Void
    ) async -> String? {
        if let cached = resolved[artist.id] { return cached }
        do {
            try Task.checkCancellation()
            var qqArtist = ArtistHeroArtworkPolicy.qqArtworkURL(for: artist) == nil ? nil : artist
            if qqArtist == nil {
                let evidence = recordings.filter { $0.artistSnapshots.contains { $0.matches(artist) } }
                guard !evidence.isEmpty else { return nil }
                // Resolve by a shared recording, not just an equal artist name.
                // A couple of targeted songs also handle restricted catalogues
                // whose artist-search results contain little overlap.
                let queries = [artist.name] + evidence.prefix(2).map { "\($0.title) \(artist.name)" }
                for query in queries {
                    try Task.checkCancellation()
                    let candidates = try await search(query)
                    qqArtist = ArtistHeroArtworkPolicy.qqArtist(for: artist, evidence: evidence, candidates: candidates)
                    if qqArtist != nil { break }
                }
            }
            guard let qqArtist, let reference = ArtistHeroArtworkPolicy.qqArtworkURL(for: qqArtist),
                  let url = URL(string: reference) else { return nil }
            // Keep displaying the original until QQ's image has actually loaded.
            try await validate(url)
            try Task.checkCancellation()
            if resolved.count >= 256 { resolved.removeAll(keepingCapacity: true) }
            resolved[artist.id] = reference
            return reference
        } catch { return nil }
    }
}

nonisolated enum ArtistHeroArtworkPolicy {
    static func qqArtworkURL(for artist: MusicArtistSnapshot) -> String? {
        guard let id = artist.providerIDs.first(where: {
            $0.source == .qq && MusicArtistSnapshot.isProviderIdentity($0)
                && $0.providerID.range(of: #"^[A-Za-z0-9]{14}$"#, options: .regularExpression) != nil
        }) else { return nil }
        return "https://y.gtimg.cn/music/photo_new/T001R800x800M000\(id.providerID).jpg?max_age=2592000"
    }

    static func qqArtist(for artist: MusicArtistSnapshot, evidence: [MusicTrackSnapshot],
                         candidates: [MusicTrackSnapshot]) -> MusicArtistSnapshot? {
        let merged = UnifiedCatalogIdentity.tracks(evidence + candidates.filter { $0.source == .qq })
        let matches = UnifiedCatalogIdentity.artists(merged.flatMap(\.artistSnapshots), recordings: merged)
            .filter { $0.matches(artist) && qqArtworkURL(for: $0) != nil }
        return matches.count == 1 ? matches.first : nil
    }
}
