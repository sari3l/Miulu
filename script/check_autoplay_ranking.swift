import Foundation

// Artwork URL resolution is outside this ranking probe.
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { return nil }
    var reference: String { "" }
}

@main
enum AutoplayRankingChecks {
    static func main() async throws {
        let oldest = Date(timeIntervalSince1970: 1)
        let newest = Date(timeIntervalSince1970: 10)
        func candidate(_ key: String, artists: [String], genre: String, date: Date,
                       data: Data? = nil) throws -> LocalAutoplayCandidate {
            let reference = CatalogTrackReference(id: .init(source: .netease, kind: .track, providerID: key),
                                                  playbackID: key, providerType: nil, lyricID: nil, duration: 1)
            return LocalAutoplayCandidate(id: UUID(), artists: artists, genre: genre, addedAt: date,
                providerReferencesData: try data ?? JSONEncoder().encode([reference]))
        }
        let exact = try candidate("exact", artists: ["Beyoncé"], genre: " POP ", date: oldest)
        let artist = try candidate("artist", artists: [" beyonce "], genre: "rock", date: newest)
        let genre = try candidate("genre", artists: ["Someone"], genre: "Pop", date: newest)
        let excluded = try candidate("excluded", artists: ["Beyoncé"], genre: "Pop", date: newest)
        let other = try candidate("other", artists: ["Someone"], genre: "Jazz", date: newest)
        let tied = try candidate("tied", artists: ["Another"], genre: "Jazz", date: newest)
        let older = try candidate("older", artists: ["Someone"], genre: "Jazz", date: oldest)
        let input = [older, other, exact, excluded, artist, genre, tied]
        let ranked = try await Task.detached {
            precondition(!Thread.isMainThread, "ranking executes off the UI thread")
            return try LocalAutoplayRanking.orderedIDs(input, seedArtists: ["BEYONCE"], seedGenre: "pop",
                                                       excluding: ["netease:excluded"])
        }.value
        precondition(ranked == [exact.id, artist.id, genre.id, other.id, tied.id, older.id])
        print("PASS artist/genre weighting, accent/case/space normalization, exclusion and stable date ties on worker")

        let empty = try await Task.detached {
            try LocalAutoplayRanking.orderedIDs(input, seedArtists: [], seedGenre: "", excluding: [])
        }.value
        precondition(empty == [other.id, excluded.id, artist.id, genre.id, tied.id, older.id, exact.id])
        print("PASS empty seed terms do not favor missing genre or artist")

        let malformed = try candidate("bad", artists: [], genre: "", date: newest, data: Data("bad json".utf8))
        let malformedIDs = try await Task.detached {
            try LocalAutoplayRanking.orderedIDs([malformed], seedArtists: [], seedGenre: "", excluding: ["mock:"])
        }.value
        precondition(malformedIDs.isEmpty)
        print("PASS malformed endpoint uses the existing mock projection identity")

        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LocalAutoplayRanking.orderedIDs(input, seedArtists: [], seedGenre: "", excluding: [])
        }
        do { _ = try await cancelled.value; preconditionFailure("cancelled ranking must throw") }
        catch is CancellationError { print("PASS cancelled ranking stops before publishing a queue") }
    }
}
