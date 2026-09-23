import Foundation

/// One recording with provider endpoints, independent of album reissues and
/// provider ranking. No database rows are created while browsing a catalogue.
nonisolated enum UnifiedCatalogIdentity {
    private static let creditAliasExpression = try? NSRegularExpression(pattern: #"^[a-z][a-z.·\s-]*([\p{Han}]{2,})$"#)
    static func normalized(_ value: String) -> String {
        let simplified = MusicDisplayText.simplified(value)
        return simplified.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func recordingKey(title: String, artists: [String]) -> String? {
        let title = normalized(title)
        let credits = Set(artists.map(artistCreditKey).filter { !$0.isEmpty }).sorted()
        guard !title.isEmpty, !credits.isEmpty, !credits.contains("未知艺人") else { return nil }
        return ([title] + credits).map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }

    /// A leading Latin stage name is only a candidate alias, never enough to
    /// link artists by itself. Recording matching supplies the extra evidence.
    static func artistCreditKey(_ value: String) -> String {
        let value = normalized(value)
        guard let expression = creditAliasExpression,
              let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return value }
        return String(value[range])
    }

    static func creditsMatch(_ lhs: [String], source: CatalogSource, album: String,
                             _ rhs: [String], otherSource: CatalogSource, otherAlbum: String) -> Bool {
        if Set(lhs.map(normalized)) == Set(rhs.map(normalized)) { return true }
        return source != otherSource && !normalized(album).isEmpty
            && normalized(album) == normalized(otherAlbum)
            && Set(lhs.map(artistCreditKey)) == Set(rhs.map(artistCreditKey))
    }

    static func tracks(_ values: [MusicTrackSnapshot], knownIdentities: [String: String] = [:]) -> [MusicTrackSnapshot] {
        recordingGroups(values, knownIdentities: knownIdentities).map { indices in
            let preferred = CatalogSourcePriority.ordered(indices, by: { values[$0].source })
            var merged = values[preferred[0]]
            for index in preferred.dropFirst() {
                let value = values[index]
                merged.alternateProviders = unique(merged.providerReferences + value.providerReferences, by: \.searchID)
                merged = mergingArtists(in: merged, with: value)
            }
            return merged
        }
    }

    /// Shared by browsing, persistence and history. Missing duration is missing
    /// metadata, not a different recording: exact album evidence can replace it.
    static func recordingGroups(_ values: [MusicTrackSnapshot], knownIdentities: [String: String] = [:]) -> [[Int]] {
        let metadata = values.map(RecordingMetadata.init)
        var parents = Array(values.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parents[index] != index { index = parents[index] }
            return index
        }
        var byExplicitID: [String: Int] = [:]
        for (index, value) in values.enumerated() {
            for reference in value.providerReferences {
                var keys = ["provider:" + reference.searchID]
                if let known = knownIdentities[reference.searchID] { keys.append("saved:" + known) }
                for key in keys {
                    if let previous = byExplicitID[key] { parents[root(index)] = root(previous) }
                    else { byExplicitID[key] = index }
                }
            }
        }
        let explicitGroups = Dictionary(grouping: values.indices, by: root).values.map { $0.sorted() }.sorted {
            let leftKnown = $0.contains { !metadata[$0].durations.isEmpty }
            let rightKnown = $1.contains { !metadata[$0].durations.isEmpty }
            if leftKnown != rightKnown { return leftKnown }
            return $0[0] < $1[0]
        }
        var groups: [[Int]] = []
        var byKey: [String: Set<Int>] = [:]
        for indices in explicitGroups {
            let keys = Set(indices.compactMap { metadata[$0].key })
            let candidates = Set(keys.flatMap { byKey[$0] ?? [] }).filter {
                canMerge(indices, groups[$0], metadata: metadata)
            }
            let index: Int
            if candidates.count == 1, let candidate = candidates.first {
                index = candidate
                groups[index].append(contentsOf: indices)
            } else {
                // Known recordings are considered first, so a zero-duration row
                // cannot bridge two conflicting versions just due to result order.
                index = groups.count
                groups.append(indices)
            }
            for key in keys { byKey[key, default: []].insert(index) }
        }
        return groups.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    private struct RecordingMetadata {
        let key: String?
        let source: CatalogSource
        let album: String
        let credits: Set<String>
        let aliases: Set<String>
        let durations: [Double]

        init(_ value: MusicTrackSnapshot) {
            key = recordingKey(title: value.title, artists: value.artists)
            source = value.source
            album = normalized(value.album)
            credits = Set(value.artists.map(normalized))
            aliases = Set(value.artists.map(artistCreditKey))
            durations = (value.providerReferences.map(\.duration) + [value.duration]).filter { $0.isFinite && $0 > 0 }
        }
    }

    private static func canMerge(_ lhs: [Int], _ rhs: [Int], metadata: [RecordingMetadata]) -> Bool {
        let leftDurations = lhs.flatMap { metadata[$0].durations }
        let rightDurations = rhs.flatMap { metadata[$0].durations }
        let durations = leftDurations + rightDurations
        if let minimum = durations.min(), let maximum = durations.max(), maximum - minimum > 2 { return false }
        let bothHaveDuration = !leftDurations.isEmpty && !rightDurations.isEmpty
        return lhs.contains { leftIndex in
            let left = metadata[leftIndex]
            return rhs.contains { rightIndex in
                let right = metadata[rightIndex]
                guard let key = left.key, key == right.key else { return false }
                let sameAlbum = !left.album.isEmpty && left.album == right.album
                let sameCredits = left.credits == right.credits
                    || (left.source != right.source && sameAlbum && left.aliases == right.aliases)
                return sameCredits && (bothHaveDuration || sameAlbum)
            }
        }
    }

    private static func mergingArtists(in primary: MusicTrackSnapshot, with other: MusicTrackSnapshot) -> MusicTrackSnapshot {
        var result = primary
        result.artistSnapshots = primary.artistSnapshots.map { artist in
            var artist = artist
            let matches = other.artistSnapshots.filter { artistCreditKey($0.name) == artistCreditKey(artist.name) }
            artist.alternateIDs = unique(artist.providerIDs + matches.flatMap(\.providerIDs), by: \.self)
            return artist
        }
        return result
    }

    static func artists(_ values: [MusicArtistSnapshot], recordings: [MusicTrackSnapshot], knownIdentities: [String: String] = [:]) -> [MusicArtistSnapshot] {
        var aliases: [CatalogEntityID: [CatalogEntityID]] = [:]
        for artist in recordings.flatMap(\.artistSnapshots) {
            for id in artist.providerIDs { aliases[id] = unique((aliases[id] ?? []) + artist.providerIDs, by: \.self) }
        }
        var result: [MusicArtistSnapshot] = []
        for var value in values {
            value.alternateIDs = unique(value.providerIDs + (aliases[value.id] ?? []), by: \.self)
            let known = knownIdentities[key(value.id)]
            if let index = result.firstIndex(where: { other in
                !Set(other.providerIDs).isDisjoint(with: value.providerIDs)
                    || (known != nil && known == knownIdentities[key(other.id)])
            }) {
                let ids = unique(result[index].providerIDs + value.providerIDs, by: \.self)
                if CatalogSourcePriority.weight(value.source) > CatalogSourcePriority.weight(result[index].source) {
                    result[index] = value
                }
                result[index].alternateIDs = ids
            } else { result.append(value) }
        }
        return result
    }

    /// Album routes retain the preferred provider's own ID. Identical titles alone
    /// do not identify an edition; only explicit saved mappings merge albums.
    static func albums(_ values: [MusicAlbumSnapshot], knownIdentities: [String: String] = [:]) -> [MusicAlbumSnapshot] {
        var result: [MusicAlbumSnapshot] = []
        for value in values {
            let known = knownIdentities[key(value.id)]
            if let index = result.firstIndex(where: { other in
                !Set(other.providerIDs).isDisjoint(with: value.providerIDs)
                    || (known != nil && known == knownIdentities[key(other.id)])
            }) {
                let ids = unique(result[index].providerIDs + value.providerIDs, by: \.self)
                if CatalogSourcePriority.weight(value.source) > CatalogSourcePriority.weight(result[index].source) {
                    result[index] = value
                }
                result[index].alternateIDs = ids
            } else { result.append(value) }
        }
        return result
    }

    static func key(_ id: CatalogEntityID) -> String { "\(id.source.rawValue):\(id.kind.rawValue):\(id.providerID)" }

    static func unique<Value, Key: Hashable>(_ values: [Value], by key: KeyPath<Value, Key>) -> [Value] {
        var seen = Set<Key>()
        return values.filter { seen.insert($0[keyPath: key]).inserted }
    }
}
