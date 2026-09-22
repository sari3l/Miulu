import Foundation

nonisolated struct SearchResultOrderingKey: Comparable, Sendable {
    let adjustedProviderRank: Int
    let providerRank: Int
    let relevance: SearchTextRelevance

    static func < (
        lhs: SearchResultOrderingKey,
        rhs: SearchResultOrderingKey
    ) -> Bool {
        if lhs.adjustedProviderRank != rhs.adjustedProviderRank {
            return lhs.adjustedProviderRank < rhs.adjustedProviderRank
        }
        if lhs.providerRank != rhs.providerRank {
            return lhs.providerRank < rhs.providerRank
        }
        return lhs.relevance > rhs.relevance
    }
}

/// Text relevance used as a bounded adjustment to a provider's own order.
nonisolated struct SearchTextRelevance: Comparable, Sendable {
    private let strongestMatch: Int
    private let coveredTermCount: Int
    private let matchingFieldCount: Int
    private let closestLengthDelta: Int

    /// A bounded promotion measured in upstream result positions. Provider
    /// order remains authoritative while strong text matches can move within
    /// a small neighborhood.
    var providerRankBoost: Int {
        if strongestMatch >= 13 { return 3 }
        if strongestMatch >= 4 { return 2 }
        if strongestMatch > 0 { return 1 }
        return min(coveredTermCount, 2)
    }

    func orderingKey(providerRank: Int) -> SearchResultOrderingKey {
        let normalizedProviderRank = max(0, providerRank)
        return SearchResultOrderingKey(
            adjustedProviderRank: max(0, normalizedProviderRank - providerRankBoost),
            providerRank: normalizedProviderRank,
            relevance: self
        )
    }

    static func evaluate(
        query: String,
        primaryFields: [String],
        secondaryFields: [String] = []
    ) -> SearchTextRelevance {
        let normalizedQuery = normalized(query)
        guard !normalizedQuery.isEmpty else {
            return SearchTextRelevance(
                strongestMatch: 0,
                coveredTermCount: 0,
                matchingFieldCount: 0,
                closestLengthDelta: .max
            )
        }

        let normalizedPrimaryFields = primaryFields
            .map(normalized)
            .filter { !$0.isEmpty }
        let normalizedSecondaryFields = secondaryFields
            .map(normalized)
            .filter { !$0.isEmpty }
        let allFields = normalizedPrimaryFields + normalizedSecondaryFields
        let terms = uniqueTerms(in: normalizedQuery)

        let primaryMatch = normalizedPrimaryFields
            .map { matchStrength(of: normalizedQuery, in: $0, isPrimary: true) }
            .max() ?? 0
        let secondaryMatch = normalizedSecondaryFields
            .map { matchStrength(of: normalizedQuery, in: $0, isPrimary: false) }
            .max() ?? 0
        let coveredTermCount = terms.filter { term in
            allFields.contains { matchesEitherDirection(term, $0) }
        }.count
        let matchingFields = allFields.filter { field in
            matchesEitherDirection(normalizedQuery, field)
                || terms.contains { matchesEitherDirection($0, field) }
        }
        let closestLengthDelta = allFields
            .filter { matchesEitherDirection(normalizedQuery, $0) }
            .map { abs($0.count - normalizedQuery.count) }
            .min() ?? .max

        return SearchTextRelevance(
            strongestMatch: max(primaryMatch, secondaryMatch),
            coveredTermCount: coveredTermCount,
            matchingFieldCount: matchingFields.count,
            closestLengthDelta: closestLengthDelta
        )
    }

    static func < (lhs: SearchTextRelevance, rhs: SearchTextRelevance) -> Bool {
        if lhs.strongestMatch != rhs.strongestMatch {
            return lhs.strongestMatch < rhs.strongestMatch
        }
        if lhs.coveredTermCount != rhs.coveredTermCount {
            return lhs.coveredTermCount < rhs.coveredTermCount
        }
        if lhs.matchingFieldCount != rhs.matchingFieldCount {
            return lhs.matchingFieldCount < rhs.matchingFieldCount
        }
        return lhs.closestLengthDelta > rhs.closestLengthDelta
    }

    private static func matchStrength(
        of query: String,
        in field: String,
        isPrimary: Bool
    ) -> Int {
        let fieldPriority = isPrimary ? 10 : 0
        if field == query { return fieldPriority + 5 }
        if field.hasPrefix(query) { return fieldPriority + 4 }
        if field.contains(query) { return fieldPriority + 3 }
        if query.hasPrefix(field) { return fieldPriority + 2 }
        if query.contains(field) { return fieldPriority + 1 }
        return 0
    }

    private static func matchesEitherDirection(_ lhs: String, _ rhs: String) -> Bool {
        lhs.contains(rhs) || rhs.contains(lhs)
    }

    private static func normalized(_ value: String) -> String {
        let folded = MusicDisplayText.simplified(value).folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        )
        let words = folded.unicodeScalars.split { scalar in
            !CharacterSet.alphanumerics.contains(scalar)
        }
        let alphanumericText = words.map(String.init).joined(separator: " ")
        if !alphanumericText.isEmpty { return alphanumericText }
        return folded
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func uniqueTerms(in query: String) -> [String] {
        var seen = Set<String>()
        return query.split(separator: " ").map(String.init).filter {
            seen.insert($0).inserted
        }
    }
}
