import Foundation

enum CatalogCollectionSupport {
    static func normalized(_ value: String) -> String {
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func uniqued<Element, Key: Hashable>(
        _ elements: [Element],
        by key: KeyPath<Element, Key>
    ) -> [Element] {
        var seen: Set<Key> = []
        return elements.filter { seen.insert($0[keyPath: key]).inserted }
    }
}
