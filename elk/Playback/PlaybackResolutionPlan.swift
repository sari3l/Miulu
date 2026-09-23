import Foundation

/// A finite queue shared by URL resolution and AVPlayer runtime failures.
/// Availability is probed by requesting audio, never inferred from login state.
nonisolated struct PlaybackResolutionPlan: Sendable {
    struct Attempt: Sendable {
        let request: CatalogPlaybackRequest
        let query: UnblockQuery
        let route: PlaybackRoute
        let cachedURL: URL?
    }

    enum Step: Sendable {
        case attempt(Attempt)
        case discover(CatalogSource)
    }

    let recording: MusicTrackSnapshot
    private let officialSources: [CatalogSource]
    private let preferredSource: CatalogSource?
    private let availableSources: Set<CatalogSource>
    private(set) var discoveredReferences: [CatalogTrackReference] = []
    private var official: [Attempt] = []
    private var unlock: [Attempt] = []
    private var undiscoveredSources: [CatalogSource] = []
    private var endpoints = Set<String>()
    private(set) var didAttemptUnlock = false

    init(recording: MusicTrackSnapshot, officialSources: [CatalogSource], cachedURL: URL? = nil,
         preferredSource: CatalogSource? = nil, availableSources: [CatalogSource] = CatalogSource.remoteSources) {
        self.recording = recording
        self.preferredSource = preferredSource
        self.availableSources = Set(availableSources)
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

    var hasRemainingSteps: Bool { !official.isEmpty || !undiscoveredSources.isEmpty || !unlock.isEmpty }

    mutating func next() -> Step? {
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
            if [.netease, .qq, .joox].contains(reference.id.source) {
                unlock.append(Attempt(request: request, query: query, route: .unlock, cachedURL: nil))
            }
        }
        official = prioritized(official)
        unlock = prioritized(unlock)
    }

    private func prioritized(_ attempts: [Attempt]) -> [Attempt] {
        let ordered = CatalogSourcePriority.ordered(attempts, by: { $0.request.source })
        guard let preferredSource else { return ordered }
        // The existing source menu selects this playback only, never changes
        // the release policy or persists a user-configurable priority.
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
