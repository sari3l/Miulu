import Foundation

/// Preparation errors abort the private transaction before its single save.
nonisolated enum BackgroundLibraryWriteError: Error, Sendable {
    case invalidIdentityAlias
    case missingPlaylist
    case unexpectedPendingChanges
}
