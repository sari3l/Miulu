import Foundation
import SwiftData

/// Stable local identities. Provider models remain the playback/navigation endpoints.
@Model
final class LocalTrackRecord {
    @Attribute(.unique) var localID: UUID
    var matchKey: String
    var providerReferencesData: Data?
    var artworkURL: String?
    @Relationship(deleteRule: .nullify, inverse: \Track.localRecord)
    var variants: [Track] = []

    init(matchKey: String) {
        localID = UUID()
        self.matchKey = matchKey
    }
}

@Model
final class LocalAlbumRecord {
    var isFavorite: Bool = false
    @Attribute(.unique) var localID: UUID
    var matchKey: String
    var providerReferencesData: Data?
    var artworkURL: String?
    @Relationship(deleteRule: .nullify, inverse: \Album.localRecord)
    var variants: [Album] = []

    init(matchKey: String) {
        localID = UUID()
        self.matchKey = matchKey
    }
}

@Model
final class LocalArtistRecord {
    var isFavorite: Bool = false
    var artworkSourceRaw: String?
    var artworkProviderID: String?
    var artworkCheckedAt: Date?
    @Attribute(.unique) var localID: UUID
    var matchKey: String
    var providerReferencesData: Data?
    var artworkURL: String?
    @Relationship(deleteRule: .nullify, inverse: \Artist.localRecord)
    var variants: [Artist] = []

    init(matchKey: String) {
        localID = UUID()
        self.matchKey = matchKey
    }
}

/// Preserve version labels and punctuation. Do not infer aliases or translations.
nonisolated enum LibraryIdentityKey {
    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func joined(_ values: [String]) -> String {
        values.map { value in
            let normalized = normalized(value)
            return "\(normalized.utf8.count):\(normalized)"
        }.joined(separator: "|")
    }
}
