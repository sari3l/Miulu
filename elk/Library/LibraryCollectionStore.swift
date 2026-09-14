import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class LibraryCollectionStore {
    enum CollectionError: LocalizedError {
        case playlistNotEditable
        case incompatibleSource
        case accountServiceUnavailable
        case missingTrack
        case invalidName
        case duplicateName
        case playlistCannotBeDeleted

        var errorDescription: String? {
            switch self {
            case .playlistNotEditable:
                "这个歌单不可编辑"
            case .incompatibleSource:
                "账号歌单只能添加同一音乐来源的歌曲"
            case .accountServiceUnavailable:
                "这个音乐来源暂不支持账号歌单"
            case .missingTrack:
                "歌单条目中的歌曲已不存在"
            case .invalidName:
                "歌单名称不能为空"
            case .duplicateName:
                "已经有同名的本地歌单"
            case .playlistCannotBeDeleted:
                "系统列表或账号歌单不能在本地删除"
            }
        }
    }

    @ObservationIgnored let snapshotCache = PlaylistLibraryCache()
    @ObservationIgnored private weak var reconciledContext: ModelContext?

    func prepareLibrary(in context: ModelContext) throws {
        guard reconciledContext !== context else { return }
        try LocalLibraryIdentityStore.reconcile(in: context)
        reconciledContext = context
    }

    @ObservationIgnored private let registry: MusicSourceRegistry
    @ObservationIgnored private var lastAutomaticAccountSyncFingerprint: Set<String>?
    @ObservationIgnored private var accountSyncGeneration: UInt64 = 0
    @ObservationIgnored private var automaticAccountSyncGeneration: UInt64?
    @ObservationIgnored private var automaticAccountSyncFingerprint: Set<String>?
    @ObservationIgnored private var automaticallyAttemptedPlaylistIDs: Set<UUID> = []
    @ObservationIgnored private var refreshingPlaylistIDs: Set<UUID> = []
    @ObservationIgnored private var loadingArtistArtworkIDs: Set<UUID> = []

    private static let favoritesProviderID = "elk-system-favorites"
    private static let recentProviderID = "elk-system-recently-played"
    private static let recentLimit = 200

    init(registry: MusicSourceRegistry) {
        self.registry = registry
    }

    func bootstrap(in context: ModelContext) throws {
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        let favorites = ensureSystemPlaylist(
            kind: .favorites,
            providerID: Self.favoritesProviderID,
            name: "我喜欢",
            descriptionText: "你收藏的歌曲",
            isEditable: true,
            from: playlists,
            in: context
        )
        let recent = ensureSystemPlaylist(
            kind: .recentlyPlayed,
            providerID: Self.recentProviderID,
            name: "最近播放",
            descriptionText: "最近听过的歌曲",
            isEditable: false,
            from: playlists,
            in: context
        )
        normalize(favorites, in: context)
        trimAndNormalizeRecent(recent, in: context)
        try context.save()
    }

    func favoritesPlaylist(in context: ModelContext) throws -> Playlist {
        let playlist = ensureSystemPlaylist(
            kind: .favorites,
            providerID: Self.favoritesProviderID,
            name: "我喜欢",
            descriptionText: "你收藏的歌曲",
            isEditable: true,
            from: try context.fetch(FetchDescriptor<Playlist>()),
            in: context
        )
        normalize(playlist, in: context)
        try context.save()
        return playlist
    }

    func recentPlaylist(in context: ModelContext) throws -> Playlist {
        let playlist = ensureSystemPlaylist(
            kind: .recentlyPlayed,
            providerID: Self.recentProviderID,
            name: "最近播放",
            descriptionText: "最近听过的歌曲",
            isEditable: false,
            from: try context.fetch(FetchDescriptor<Playlist>()),
            in: context
        )
        trimAndNormalizeRecent(playlist, in: context)
        try context.save()
        return playlist
    }

    func isFavorite(_ track: Track, in context: ModelContext) throws -> Bool {
        track.isFavorite
    }

    func toggleFavorite(_ track: Track, in context: ModelContext) throws {
        let favorites = ensureSystemPlaylist(
            kind: .favorites,
            providerID: Self.favoritesProviderID,
            name: "我喜欢",
            descriptionText: "你收藏的歌曲",
            isEditable: true,
            from: try context.fetch(FetchDescriptor<Playlist>()),
            in: context
        )
        let favoriteEntries = track.playbackVariants.flatMap { entries(for: $0, in: favorites) }
        if !favoriteEntries.isEmpty {
            for entry in favoriteEntries { delete(entry, from: favorites, in: context) }
        } else {
            append(track, to: favorites, in: context)
        }
        normalize(favorites, in: context)
        try LocalLibraryIdentityStore.reconcile(in: context)
        try context.save()
    }

    func toggleFavorite(_ playlist: Playlist, in context: ModelContext) throws {
        playlist.isFavorite.toggle()
        try context.save()
    }

    @discardableResult
    func recordRecent(
        _ track: Track,
        in context: ModelContext,
        playedAt: Date = .now
    ) throws -> Playlist {
        let recent = ensureSystemPlaylist(
            kind: .recentlyPlayed,
            providerID: Self.recentProviderID,
            name: "最近播放",
            descriptionText: "最近听过的歌曲",
            isEditable: false,
            from: try context.fetch(FetchDescriptor<Playlist>()),
            in: context
        )
        let matches = entries(for: track, in: recent)
        let entry: PlaylistEntry
        if let existing = matches.first {
            entry = existing
            for duplicate in matches.dropFirst() {
                delete(duplicate, from: recent, in: context)
            }
        } else {
            entry = PlaylistEntry(
                position: 0,
                addedAt: playedAt,
                lastPlayedAt: playedAt,
                playlist: recent,
                track: track
            )
            context.insert(entry)
        }
        entry.addedAt = playedAt
        entry.lastPlayedAt = playedAt
        track.playCount += 1
        trimAndNormalizeRecent(recent, prioritizing: entry, in: context)
        try context.save()
        return recent
    }

    func eligibleDestinations(
        for track: Track,
        playlists: [Playlist]
    ) -> [Playlist] {
        playlists.filter { playlist in
            playlist.canAddTracks
                && !playlist.isSystemCollection
                && playlist.accepts(track)
                && !contains(track, in: playlist)
        }
    }

    @discardableResult
    func createLocalPlaylist(
        name: String,
        description: String,
        in context: ModelContext
    ) throws -> Playlist {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw CollectionError.invalidName }
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        guard !playlists.contains(where: {
            $0.ownership == .local
                && $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw CollectionError.duplicateName
        }

        let localID = UUID()
        let playlist = Playlist(
            localID: localID,
            source: .mock,
            providerID: localID.uuidString,
            name: trimmedName,
            descriptionText: description.trimmingCharacters(in: .whitespacesAndNewlines),
            ownership: .local,
            isEditable: true
        )
        context.insert(playlist)
        try context.save()
        return playlist
    }

    func updateLocalPlaylist(
        _ playlist: Playlist,
        name: String,
        description: String,
        in context: ModelContext
    ) throws {
        guard playlist.ownership == .local,
              playlist.kind == .playlist,
              !playlist.isSystemCollection,
              playlist.isEditable
        else {
            throw CollectionError.playlistNotEditable
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw CollectionError.invalidName }
        let playlists = try context.fetch(FetchDescriptor<Playlist>())
        guard !playlists.contains(where: {
            $0.localID != playlist.localID
                && $0.ownership == .local
                && $0.name.compare(
                    trimmedName,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ) == .orderedSame
        }) else {
            throw CollectionError.duplicateName
        }

        playlist.name = trimmedName
        playlist.descriptionText = description.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        try context.save()
    }

    func deleteLocalPlaylist(
        _ playlist: Playlist,
        in context: ModelContext
    ) throws {
        guard playlist.ownership == .local,
              playlist.kind == .playlist,
              !playlist.isSystemCollection,
              playlist.isEditable
        else {
            throw CollectionError.playlistCannotBeDeleted
        }
        context.delete(playlist)
        try context.save()
    }

    func add(
        _ track: Track,
        to playlist: Playlist,
        in context: ModelContext
    ) async throws {
        guard playlist.canAddTracks else { throw CollectionError.playlistNotEditable }
        guard playlist.accepts(track) else { throw CollectionError.incompatibleSource }
        guard !contains(track, in: playlist) else { return }

        if playlist.ownership == .account {
            try await accountPlaylistService(for: playlist).addTrack(
                id: track.providerID,
                to: mutationID(for: playlist)
            )
        }

        append(track, to: playlist, in: context)
        normalize(playlist, in: context)
        try LocalLibraryIdentityStore.reconcile(in: context)
        if playlist.ownership == .account {
            playlist.remoteTrackCount = playlist.entries.count
        }
        try context.save()
    }

    func remove(
        _ entry: PlaylistEntry,
        from playlist: Playlist,
        in context: ModelContext
    ) async throws {
        guard playlist.canRemoveEntries else { throw CollectionError.playlistNotEditable }
        guard let track = entry.track else { throw CollectionError.missingTrack }
        guard entry.playlist === playlist || playlist.entries.contains(where: { $0 === entry }) else {
            return
        }

        if playlist.ownership == .account {
            try await accountPlaylistService(for: playlist).removeTrack(
                id: track.providerID,
                from: mutationID(for: playlist)
            )
        }

        delete(entry, from: playlist, in: context)
        normalize(playlist, in: context)
        if playlist.ownership == .account {
            playlist.remoteTrackCount = playlist.entries.count
        }
        try context.save()
    }

    func remove(
        _ track: Track,
        from playlist: Playlist,
        in context: ModelContext
    ) async throws {
        guard let entry = entries(for: track, in: playlist).first else { return }
        try await remove(entry, from: playlist, in: context)
    }

    func move(
        _ entry: PlaylistEntry,
        from source: Playlist,
        to destination: Playlist,
        in context: ModelContext
    ) async throws {
        guard source !== destination else { return }
        guard source.canMoveEntries, destination.canAddTracks else {
            throw CollectionError.playlistNotEditable
        }
        guard let track = entry.track else { throw CollectionError.missingTrack }
        guard destination.accepts(track) else { throw CollectionError.incompatibleSource }
        guard entry.playlist === source || source.entries.contains(where: { $0 === entry }) else {
            return
        }

        let destinationAlreadyContainsTrack = contains(track, in: destination)
        let destinationService = destination.ownership == .account
            ? try accountPlaylistService(for: destination)
            : nil
        let sourceService = source.ownership == .account
            ? try accountPlaylistService(for: source)
            : nil
        var addedToRemoteDestination = false
        var removedFromRemoteSource = false

        do {
            if let destinationService, !destinationAlreadyContainsTrack {
                try await destinationService.addTrack(
                    id: track.providerID,
                    providerType: track.providerType,
                    to: mutationID(for: destination)
                )
                addedToRemoteDestination = true
            }
            if let sourceService {
                try await sourceService.removeTrack(
                    id: track.providerID,
                    providerType: track.providerType,
                    from: mutationID(for: source)
                )
                removedFromRemoteSource = true
            }

            if !destinationAlreadyContainsTrack {
                append(track, to: destination, in: context)
            }
            delete(entry, from: source, in: context)
            normalize(source, in: context)
            normalize(destination, in: context)
            if source.ownership == .account {
                source.remoteTrackCount = source.entries.count
            }
            if destination.ownership == .account {
                destination.remoteTrackCount = destination.entries.count
            }
            try context.save()
        } catch {
            let originalError = error
            // Reverse only remote mutations that this move completed. These
            // calls are best effort; callers own ModelContext rollback after
            // a local save failure.
            if removedFromRemoteSource, let sourceService {
                try? await sourceService.addTrack(
                    id: track.providerID,
                    providerType: track.providerType,
                    to: mutationID(for: source)
                )
            }
            if addedToRemoteDestination, let destinationService {
                try? await destinationService.removeTrack(
                    id: track.providerID,
                    providerType: track.providerType,
                    from: mutationID(for: destination)
                )
            }
            throw originalError
        }
    }

    func syncAccountPlaylists(
        accounts: [MusicSourceAccount],
        context: ModelContext,
        forceRefresh: Bool
    ) async throws {
        let accountFingerprint = Set(accounts.map(\.id))
        if !forceRefresh {
            guard accountFingerprint != lastAutomaticAccountSyncFingerprint else { return }
            guard accountFingerprint != automaticAccountSyncFingerprint else { return }
        }

        accountSyncGeneration &+= 1
        let syncGeneration = accountSyncGeneration
        if !forceRefresh {
            automaticAccountSyncGeneration = syncGeneration
            automaticAccountSyncFingerprint = accountFingerprint
        }
        defer {
            if automaticAccountSyncGeneration == syncGeneration {
                automaticAccountSyncGeneration = nil
                automaticAccountSyncFingerprint = nil
            }
        }

        var fetched: [(MusicSourceAccount, [MusicPlaylistSnapshot])] = []
        fetched.reserveCapacity(accounts.count)

        for account in accounts {
            guard let service = registry.accountPlaylistService(for: account.source) else {
                throw CollectionError.accountServiceUnavailable
            }
            let snapshots = try await service.playlists(for: account)
            guard syncGeneration == accountSyncGeneration else { return }
            guard snapshots.allSatisfy({ $0.source == account.source }) else {
                throw CollectionError.incompatibleSource
            }
            fetched.append((account, snapshots))
        }

        guard syncGeneration == accountSyncGeneration else { return }
        let existing = try context.fetch(FetchDescriptor<Playlist>())
        let activeAccountIDs = Set(accounts.map(\.id))
        var remoteProviderIDsByAccount: [String: Set<String>] = [:]
        for (account, snapshots) in fetched {
            remoteProviderIDsByAccount[account.id, default: []]
                .formUnion(snapshots.map(\.externalID))
        }

        for playlist in existing where playlist.ownership == .account {
            guard let ownerAccountID = playlist.ownerAccountID,
                  activeAccountIDs.contains(ownerAccountID),
                  remoteProviderIDsByAccount[ownerAccountID]?.contains(playlist.providerID) == true
            else {
                context.delete(playlist)
                continue
            }
        }

        var accountPlaylistsByIdentity: [String: Playlist] = [:]
        for playlist in existing where playlist.ownership == .account {
            guard let ownerAccountID = playlist.ownerAccountID,
                  activeAccountIDs.contains(ownerAccountID),
                  remoteProviderIDsByAccount[ownerAccountID]?.contains(playlist.providerID) == true
            else { continue }
            let identity = "\(ownerAccountID):\(playlist.sourceRaw):\(playlist.providerID)"
            if let canonical = accountPlaylistsByIdentity[identity] {
                canonical.isFavorite = canonical.isFavorite || playlist.isFavorite
                context.delete(playlist)
            } else {
                accountPlaylistsByIdentity[identity] = playlist
            }
        }
        for (account, snapshots) in fetched {
            for snapshot in snapshots {
                let playlist: Playlist
                let identity = "\(account.id):\(snapshot.source.rawValue):\(snapshot.externalID)"
                if let matched = accountPlaylistsByIdentity[identity] {
                    playlist = matched
                } else {
                    playlist = Playlist(
                        source: snapshot.source,
                        providerID: snapshot.externalID,
                        remoteMutationID: snapshot.mutationID,
                        name: snapshot.title,
                        descriptionText: snapshot.subtitle,
                        pictureID: snapshot.artworkURL,
                        kind: snapshot.kind,
                        ownership: .account,
                        ownerAccountID: account.id,
                        isEditable: snapshot.isEditable,
                        remoteTrackCount: snapshot.trackCount
                    )
                    context.insert(playlist)
                    accountPlaylistsByIdentity[identity] = playlist
                }

                playlist.name = snapshot.title
                playlist.descriptionText = snapshot.subtitle
                playlist.pictureID = snapshot.artworkURL
                playlist.kind = snapshot.kind
                playlist.ownership = .account
                playlist.ownerAccountID = account.id
                playlist.isEditable = snapshot.isEditable
                playlist.isFeatured = false
                playlist.remoteTrackCount = snapshot.trackCount
                playlist.remoteMutationID = snapshot.mutationID
            }
        }
        try context.save()
        if !forceRefresh {
            lastAutomaticAccountSyncFingerprint = accountFingerprint
        }
    }

    func refreshAccountPlaylist(
        _ playlist: Playlist,
        context: ModelContext,
        forceRefresh: Bool
    ) async throws {
        guard playlist.ownership == .account else { return }
        let playlistID = playlist.localID
        guard !refreshingPlaylistIDs.contains(playlistID) else { return }
        if !forceRefresh {
            guard !automaticallyAttemptedPlaylistIDs.contains(playlistID) else { return }
        }
        automaticallyAttemptedPlaylistIDs.insert(playlistID)
        refreshingPlaylistIDs.insert(playlistID)
        defer { refreshingPlaylistIDs.remove(playlistID) }

        let service = try accountPlaylistService(for: playlist)
        let snapshots = try await service.playlistTracks(id: playlist.providerID)
        guard snapshots.allSatisfy({ $0.source == playlist.source }) else {
            throw CollectionError.incompatibleSource
        }

        var imported: [Track] = []
        var seenLocalIDs = Set<UUID>()
        for snapshot in snapshots {
            let track = try CatalogSearchImporter.track(from: snapshot, in: context)
            guard seenLocalIDs.insert(track.localID).inserted else { continue }
            imported.append(track)
        }

        var reusableByTrackID: [UUID: PlaylistEntry] = [:]
        for entry in playlist.orderedEntries {
            guard let trackID = entry.track?.localID else {
                delete(entry, from: playlist, in: context)
                continue
            }
            if reusableByTrackID[trackID] == nil {
                reusableByTrackID[trackID] = entry
            } else {
                delete(entry, from: playlist, in: context)
            }
        }

        let importedIDs = Set(imported.map(\.localID))
        for (trackID, entry) in reusableByTrackID where !importedIDs.contains(trackID) {
            delete(entry, from: playlist, in: context)
        }

        for (position, track) in imported.enumerated() {
            if let entry = reusableByTrackID[track.localID] {
                entry.position = position
                entry.track = track
                entry.playlist = playlist
            } else {
                context.insert(PlaylistEntry(
                    position: position,
                    playlist: playlist,
                    track: track
                ))
            }
        }

        playlist.remoteTrackCount = imported.count
        playlist.lastSyncedAt = .now
        try LocalLibraryIdentityStore.reconcile(in: context)
        try context.save()
    }

    private func ensureSystemPlaylist(
        kind: PlaylistKind,
        providerID: String,
        name: String,
        descriptionText: String,
        isEditable: Bool,
        from playlists: [Playlist],
        in context: ModelContext
    ) -> Playlist {
        let candidates = playlists.filter {
            $0.kind == kind && $0.ownership == .local && $0.source == .mock
        }
        let canonical = candidates.min(by: { $0.createdAt < $1.createdAt })
            ?? Playlist(
                source: .mock,
                providerID: providerID,
                name: name,
                descriptionText: descriptionText,
                kind: kind,
                ownership: .local,
                isEditable: isEditable
            )
        if candidates.isEmpty { context.insert(canonical) }

        canonical.providerID = providerID
        canonical.name = name
        canonical.descriptionText = descriptionText
        canonical.pictureID = nil
        canonical.kind = kind
        canonical.ownership = .local
        canonical.ownerAccountID = nil
        canonical.isEditable = isEditable
        canonical.isFeatured = false
        canonical.remoteMutationID = nil
        canonical.remoteTrackCount = 0

        merge(candidates.filter { $0 !== canonical }, into: canonical, in: context)
        return canonical
    }

    private func merge(
        _ duplicates: [Playlist],
        into canonical: Playlist,
        in context: ModelContext
    ) {
        canonical.isFavorite = canonical.isFavorite
            || duplicates.contains(where: \.isFavorite)
        var knownIDs = Set(canonical.entries.compactMap { $0.track?.localID })
        for duplicate in duplicates {
            for entry in duplicate.orderedEntries {
                guard let trackID = entry.track?.localID else {
                    context.delete(entry)
                    continue
                }
                if knownIDs.insert(trackID).inserted {
                    entry.playlist = canonical
                } else {
                    context.delete(entry)
                }
            }
            context.delete(duplicate)
        }
    }

    private func append(
        _ track: Track,
        to playlist: Playlist,
        in context: ModelContext
    ) {
        guard !contains(track, in: playlist) else { return }
        context.insert(PlaylistEntry(
            position: playlist.entries.count,
            playlist: playlist,
            track: track
        ))
    }

    private func entries(for track: Track, in playlist: Playlist) -> [PlaylistEntry] {
        playlist.entries.filter { $0.track?.localID == track.localID }
    }

    private func contains(_ track: Track, in playlist: Playlist) -> Bool {
        playlist.entries.contains { $0.track?.localID == track.localID }
    }

    private func delete(
        _ entry: PlaylistEntry,
        from playlist: Playlist,
        in context: ModelContext
    ) {
        playlist.entries.removeAll { $0 === entry }
        entry.playlist = nil
        context.delete(entry)
    }

    private func normalize(_ playlist: Playlist, in context: ModelContext) {
        var seen = Set<UUID>()
        var valid: [PlaylistEntry] = []
        for entry in playlist.orderedEntries {
            guard let trackID = entry.track?.localID, seen.insert(trackID).inserted else {
                delete(entry, from: playlist, in: context)
                continue
            }
            valid.append(entry)
        }
        for (position, entry) in valid.enumerated() {
            entry.position = position
        }
    }

    private func trimAndNormalizeRecent(
        _ playlist: Playlist,
        prioritizing priorityEntry: PlaylistEntry? = nil,
        in context: ModelContext
    ) {
        var seen = Set<UUID>()
        var ordered = playlist.entries.sorted {
            if $0 === priorityEntry { return $1 !== priorityEntry }
            if $1 === priorityEntry { return false }
            let lhsDate = $0.lastPlayedAt ?? $0.addedAt
            let rhsDate = $1.lastPlayedAt ?? $1.addedAt
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return $0.position < $1.position
        }
        ordered = ordered.filter { entry in
            guard let trackID = entry.track?.localID, seen.insert(trackID).inserted else {
                delete(entry, from: playlist, in: context)
                return false
            }
            return true
        }
        for entry in ordered.dropFirst(Self.recentLimit) {
            delete(entry, from: playlist, in: context)
        }
        for (position, entry) in ordered.prefix(Self.recentLimit).enumerated() {
            if entry.position != position {
                entry.position = position
            }
        }
    }

    func loadArtistArtwork(_ record: LocalArtistRecord, context: ModelContext) async {
        guard record.artworkURL == nil,
              !loadingArtistArtworkIDs.contains(record.localID),
              record.artworkCheckedAt.map({ Date.now.timeIntervalSince($0) > 3600 }) ?? true else { return }
        loadingArtistArtworkIDs.insert(record.localID)
        defer { loadingArtistArtworkIDs.remove(record.localID) }
        for variant in record.variants {
            guard !Task.isCancelled else { return }
            if let url = variant.artworkURL {
                record.artworkURL = url
                record.artworkSourceRaw = variant.sourceRaw
                record.artworkProviderID = variant.providerID
                break
            }
            guard variant.source != .mock,
                  !variant.providerID.hasPrefix("search-track:") else { continue }
            let pages = await MusicCatalogService(registry: registry).search(
                variant.name, sources: [variant.source], limit: 20
            )
            guard !Task.isCancelled else { return }
            if let match = pages.flatMap(\.artists).first(where: {
                $0.source == variant.source && $0.providerID == variant.providerID && $0.artworkURL != nil
            }) {
                record.artworkURL = match.artworkURL
                record.artworkSourceRaw = match.source.rawValue
                record.artworkProviderID = match.providerID
                break
            }
        }
        record.artworkCheckedAt = .now
        try? context.save()
    }

    private func accountPlaylistService(
        for playlist: Playlist
    ) throws -> any MusicAccountPlaylistService {
        guard let service = registry.accountPlaylistService(for: playlist.source) else {
            throw CollectionError.accountServiceUnavailable
        }
        return service
    }

    private func mutationID(for playlist: Playlist) -> String {
        playlist.remoteMutationID ?? playlist.providerID
    }
}
