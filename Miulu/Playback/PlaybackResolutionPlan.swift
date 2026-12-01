import Foundation

/// A collection carries a deliberate source; a search result's primary
/// provider is only a presentation choice made by catalogue deduplication.
nonisolated enum PlaybackSourceContext: Sendable {
    case automatic
    case collection(CatalogSource?)

    static func catalog(albumID: CatalogEntityID?, playlistID: String?, trackSource: CatalogSource) -> Self {
        if let albumID { return .collection(albumID.source) }
        guard let playlistID else { return .automatic }
        // MusicPlaylistSnapshot.id includes the provider. Prefer it over a
        // track projection that may already have been merged with another source.
        let parts = playlistID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        let source = parts.count == 3 && parts[1] == "playlist"
            ? CatalogSource(rawValue: String(parts[0])) : nil
        return .collection(source ?? trackSource)
    }

    func preferredSource(for trackSource: CatalogSource) -> CatalogSource? {
        guard case .collection(let source) = self else { return nil }
        let preferred = source == nil || source == .mock ? trackSource : source
        return preferred == .mock ? nil : preferred
    }
}

/// A finite queue shared by URL resolution and AVPlayer runtime failures.
/// Availability is probed by requesting audio, never inferred from login state.
nonisolated struct PlaybackResolutionPlan: Sendable {
    struct Attempt: Sendable {
        let request: CatalogPlaybackRequest
        let query: UnblockQuery
        let route: PlaybackRoute
        let cachedURL: URL?
        var unlockChannel: UnblockChannel = .pyncmd
    }

    enum Step: Sendable {
        case attempt(Attempt)
        case discover(CatalogSource)
    }

    let recording: MusicTrackSnapshot
    private let officialSources: [CatalogSource]
    private let preferredSource: CatalogSource?
    private let availableSources: Set<CatalogSource>
    private let unlockChannels: Set<UnblockChannel>
    private(set) var discoveredReferences: [CatalogTrackReference] = []
    private var official: [Attempt] = []
    private var unlock: [Attempt] = []
    private var qqMetadataFallback: Attempt?
    private var didAttemptQQMetadata = false
    private var hasJooxReference = false
    private var youtubeFallback: Attempt?
    private var didAttemptYouTube = false
    private var undiscoveredSources: [CatalogSource] = []
    private var endpoints = Set<String>()
    private(set) var didAttemptUnlock = false

    init(recording: MusicTrackSnapshot, officialSources: [CatalogSource], cachedURL: URL? = nil,
         preferredSource: CatalogSource? = nil, availableSources: [CatalogSource] = CatalogSource.remoteSources,
         unlockChannels: Set<UnblockChannel> = [.pyncmd]) {
        self.recording = recording
        self.preferredSource = preferredSource
        self.availableSources = Set(availableSources)
        self.unlockChannels = unlockChannels
        self.officialSources = CatalogSourcePriority.ordered(
            UnifiedCatalogIdentity.unique(officialSources.filter { availableSources.contains($0) }, by: \.self), by: { $0 })
        if recording.source == .mock, recording.hasPrimaryProvider != false {
            if let reference = recording.providerReferences.first {
                official = [Attempt(request: CatalogPlaybackRequest(recording: recording, reference: reference),
                                    query: UnblockQuery(recording: recording, reference: reference),
                                    route: .official, cachedURL: cachedURL)]
            }
            return
        }
        append(recording.providerReferences)
        let knownSources = Set(recording.providerReferences.map { $0.id.source })
        undiscoveredSources = self.officialSources.filter { !knownSources.contains($0) }
    }

    var hasRemainingSteps: Bool {
        !official.isEmpty || !undiscoveredSources.isEmpty || !unlock.isEmpty
            || qqMetadataFallback != nil || youtubeFallback != nil
    }

    mutating func next() -> Step? {
        // Collection provenance survives even when the saved recording has
        // only another provider's mapping. Discover its original source first.
        if let preferredSource, let index = undiscoveredSources.firstIndex(of: preferredSource) {
            return .discover(undiscoveredSources.remove(at: index))
        }
        // Some catalogues (e.g. Joox) only expose a fallback audio route. That
        // is still the collection's first source, before other providers.
        if let preferredSource, !officialSources.contains(preferredSource),
           let index = unlock.firstIndex(where: { $0.request.source == preferredSource }) {
            didAttemptUnlock = true
            return .attempt(unlock.remove(at: index))
        }
        if !official.isEmpty { return .attempt(official.removeFirst()) }
        if !undiscoveredSources.isEmpty {
            // Resolve one missing source, then try its endpoints before looking
            // anywhere else. Successful playback leaves the other sources alone.
            return .discover(undiscoveredSources.removeFirst())
        }
        if !unlock.isEmpty {
            didAttemptUnlock = true
            return .attempt(unlock.removeFirst())
        }
        if let attempt = qqMetadataFallback {
            qqMetadataFallback = nil
            didAttemptQQMetadata = true
            didAttemptUnlock = true
            return .attempt(attempt)
        }
        if let attempt = youtubeFallback {
            youtubeFallback = nil
            didAttemptYouTube = true
            didAttemptUnlock = true
            return .attempt(attempt)
        }
        return nil
    }

    /// Only recording matches accepted by the unified identity layer can add
    /// endpoints. Search relevance alone must never substitute a cover/remix.
    mutating func includeDiscovered(_ candidates: [MusicTrackSnapshot]) {
        let values = [recording] + candidates
        guard let group = UnifiedCatalogIdentity.recordingGroups(values).first(where: { $0.contains(0) }) else { return }
        for index in group where index != 0 {
            discoveredReferences = UnifiedCatalogIdentity.unique(discoveredReferences + values[index].providerReferences, by: \.searchID)
            append(values[index].providerReferences)
        }
    }

    private mutating func append(_ references: [CatalogTrackReference]) {
        for reference in references where !reference.playbackID.isEmpty && availableSources.contains(reference.id.source) {
            guard endpoints.insert(reference.searchID).inserted else { continue }
            let request = CatalogPlaybackRequest(recording: recording, reference: reference)
            let query = UnblockQuery(recording: recording, reference: reference)
            if officialSources.contains(reference.id.source) {
                official.append(Attempt(request: request, query: query, route: .official, cachedURL: nil))
            }
            if reference.id.source == .joox {
                hasJooxReference = true
                qqMetadataFallback = nil
            }
            if unlockChannels.contains(.pyncmd) {
                if PyncmdSource(catalogSource: reference.id.source) != nil {
                    unlock.append(Attempt(request: request, query: query, route: .unlock, cachedURL: nil))
                } else if reference.id.source == .qq, availableSources.contains(.joox),
                          !hasJooxReference, !didAttemptQQMetadata, qqMetadataFallback == nil {
                    // QQ metadata has display priority, but QQ is not a pyncmd
                    // endpoint. Search Joox only when its native mapping is
                    // missing, once and after all known provider IDs fail.
                    qqMetadataFallback = Attempt(request: request, query: query, route: .unlock, cachedURL: nil)
                }
            }
            // YouTube searches by recording metadata, not by catalog ID. Try it
            // only once after all pyncmd endpoints, including across player failures.
            if unlockChannels.contains(.youtube), youtubeFallback == nil, !didAttemptYouTube {
                youtubeFallback = Attempt(request: request, query: query, route: .unlock,
                                          cachedURL: nil, unlockChannel: .youtube)
            }
        }
        official = prioritized(official)
        unlock = prioritized(unlock)
    }

    private func prioritized(_ attempts: [Attempt]) -> [Attempt] {
        let ordered = CatalogSourcePriority.ordered(attempts, by: { $0.request.source })
        guard let preferredSource else { return ordered }
        // Collection provenance and the source menu affect this playback only;
        // remaining providers retain the release weights.
        return ordered.filter { $0.request.source == preferredSource }
            + ordered.filter { $0.request.source != preferredSource }
    }
}

extension CatalogPlaybackRequest {
    nonisolated init(recording: MusicTrackSnapshot, reference: CatalogTrackReference) {
        source = reference.id.source
        playbackID = reference.playbackID
        providerType = reference.providerType
        title = recording.title
        artistName = recording.artistName
        duration = reference.duration > 0 ? reference.duration : recording.displayDuration
    }
}

extension UnblockQuery {
    nonisolated init(recording: MusicTrackSnapshot, reference: CatalogTrackReference) {
        source = reference.id.source
        playbackID = reference.playbackID
        title = recording.title
        artists = recording.artists
        album = recording.album
        duration = reference.duration > 0 ? reference.duration : recording.displayDuration
    }
}
