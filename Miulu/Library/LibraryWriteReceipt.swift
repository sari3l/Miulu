import Foundation

/// The only persistent state a private writer publishes across its actor
/// boundary. Old and new relationship roots are both included for inverse refresh.
nonisolated struct LibraryWriteReceipt: Sendable {
    let commitID: UUID
    var usedIncrementalSnapshot = false
    var expectedBaseRevision: UUID? = nil
    var playlistIDs: Set<UUID>
    var entryIDs: Set<UUID>
    var trackIDs: Set<UUID>
    var albumIDs: Set<UUID>
    var artistIDs: Set<UUID>
    var deletedPlaylistIDs: Set<UUID> = []
    var deletedEntryIDs: Set<UUID> = []
    var deletedTrackIDs: Set<UUID> = []
    var deletedAlbumIDs: Set<UUID> = []
    var deletedArtistIDs: Set<UUID> = []
    var deletedGenreIDs: Set<UUID> = []
    var trackRedirects: [UUID: UUID] = [:]
    var albumRedirects: [UUID: UUID] = [:]
    var artistRedirects: [UUID: UUID] = [:]
    var readSnapshot: LibraryReadSnapshot = .empty

    init(commitID: UUID = UUID(), playlistIDs: Set<UUID> = [], entryIDs: Set<UUID> = [],
         trackIDs: Set<UUID> = [], albumIDs: Set<UUID> = [], artistIDs: Set<UUID> = []) {
        self.commitID = commitID
        self.playlistIDs = playlistIDs
        self.entryIDs = entryIDs
        self.trackIDs = trackIDs
        self.albumIDs = albumIDs
        self.artistIDs = artistIDs
    }
}

/// Disk has committed; publication recovery must finish before another write.
/// A caller must not repeat the already-saved command when handling this error.
nonisolated struct LibraryCommittedWriteError: LocalizedError {
    let underlying: any Error
    var errorDescription: String? { underlying.localizedDescription }
}
