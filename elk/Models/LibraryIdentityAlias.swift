import Foundation
import SwiftData

/// Durable redirects are saved in the SAME transaction as canonical merging.
/// Entry/playlist deletion has no redirect. All queued commands resolve here.
@Model
nonisolated final class LibraryIdentityAlias {
    @Attribute(.unique) var key: String
    var kindRaw: String
    var retiredID: UUID
    var survivorID: UUID
    var createdAt: Date

    init(kind: LibraryIdentityKind, retiredID: UUID, survivorID: UUID) {
        key = Self.key(kind: kind, id: retiredID)
        kindRaw = kind.rawValue
        self.retiredID = retiredID
        self.survivorID = survivorID
        createdAt = .now
    }
    static func key(kind: LibraryIdentityKind, id: UUID) -> String { kind.rawValue + ":" + id.uuidString }
}
