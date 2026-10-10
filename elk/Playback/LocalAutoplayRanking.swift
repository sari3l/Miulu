import Foundation

/// Only persisted scalar values cross the executor boundary. Models and their
/// relationships are materialized for the selected queue on their owning actor.
nonisolated struct LocalAutoplayCandidate: Sendable {
    let id: UUID
    let artists: [String]
    let genre: String
    let addedAt: Date
    let providerReferencesData: Data?
}

nonisolated enum LocalAutoplayRanking {
    static func orderedIDs(_ candidates: [LocalAutoplayCandidate], seedArtists: [String],
                           seedGenre: String, excluding excluded: Set<String>) throws -> [UUID] {
        let artists = Set(seedArtists.map(normalized))
        let genre = normalized(seedGenre)
        let decoder = JSONDecoder()
        var ranked: [(id: UUID, score: Int, date: Date, offset: Int)] = []
        ranked.reserveCapacity(candidates.count)
        for (offset, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            let references = candidate.providerReferencesData.flatMap {
                try? decoder.decode([CatalogTrackReference].self, from: $0)
            } ?? []
            let endpoint = CatalogSourcePriority.ordered(references, by: { $0.id.source }).first
            let identity = "\(endpoint?.id.source.rawValue ?? CatalogSource.mock.rawValue):\(endpoint?.playbackID ?? "")"
            guard !excluded.contains(identity) else { continue }
            let artistScore = artists.isDisjoint(with: candidate.artists.map(normalized)) ? 0 : 4
            let genreScore = !genre.isEmpty && normalized(candidate.genre) == genre ? 2 : 0
            ranked.append((candidate.id, artistScore + genreScore, candidate.addedAt, offset))
        }
        return ranked.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.offset < $1.offset
        }.map(\.id)
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
