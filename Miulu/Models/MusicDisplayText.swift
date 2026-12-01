import Foundation

/// Shared presentation/search policy for music metadata, including old saved
/// records and decoded catalogue snapshots. Provider payloads and IDs stay raw.
nonisolated enum MusicDisplayText {
    private static let cache = Cache()

    static func simplified(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0.value > 127 }) else { return value }
        let key = value as NSString
        if let cached = cache.values.object(forKey: key) { return cached as String }
        let result = value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
        cache.values.setObject(result as NSString, forKey: key)
        return result
    }

    static func normalized(_ value: String) -> String {
        simplified(value)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func matches(_ value: String, query: String) -> Bool {
        simplified(value).localizedStandardContains(simplified(query))
    }

    // NSCache synchronizes access; conversions may happen on service actors
    // and the main actor. A bounded cache avoids repeated work while scrolling.
    private final class Cache: @unchecked Sendable {
        let values = NSCache<NSString, NSString>()
        init() { values.countLimit = 4096 }
    }
}
