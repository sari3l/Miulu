import Foundation

nonisolated enum CatalogCollectionSupport {
    static func normalized(_ value: String) -> String {
        MusicDisplayText.normalized(value)
    }

    static func uniqued<Element, Key: Hashable>(
        _ elements: [Element],
        by key: KeyPath<Element, Key>
    ) -> [Element] {
        var seen: Set<Key> = []
        return elements.filter { seen.insert($0[keyPath: key]).inserted }
    }
}
