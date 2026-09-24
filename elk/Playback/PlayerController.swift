import AVFoundation
import Foundation
import Observation
import OSLog
import SwiftData

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one
}

enum PlayerInspector: Equatable {
    case lyrics
    case queue
}

enum LyricsState: Equatable {
    case idle
    case loading
    case loaded
    case unavailable
    case error(String)
}

struct PlaybackQueueOrigin: Equatable, Sendable {
    let playlistLocalID: UUID?
    let remotePlaylistID: String?
    let albumLocalID: UUID?
    let catalogAlbumID: CatalogEntityID?
    let title: String?

    init(
        playlistLocalID: UUID? = nil,
        remotePlaylistID: String? = nil,
        albumLocalID: UUID? = nil,
        catalogAlbumID: CatalogEntityID? = nil,
        title: String? = nil
    ) {
        self.playlistLocalID = playlistLocalID
        self.remotePlaylistID = remotePlaylistID
        self.albumLocalID = albumLocalID
        self.catalogAlbumID = catalogAlbumID
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct SessionPlaybackHistoryEvent: Identifiable {
    let id: UUID
    let track: Track

    init(id: UUID = UUID(), track: Track) {
        self.id = id
        self.track = track
    }
}

/// Internal provenance of the active stream. Unlock is a fallback pipeline,
/// never a user-selectable catalog or playback source.
nonisolated enum PlaybackRoute: Equatable, Sendable {
    case official
    case unlock

    var displayName: String {
        switch self {
        case .official: "官方渠道"
        case .unlock: "备用音源"
        }
    }
}

enum PlaybackQuality: Int, CaseIterable, Identifiable, Sendable {
    case standard = 128
    case higher = 192
    case high = 320
    case lossless = 740
    case hiRes = 999

    var id: Self { self }

    var displayName: String {
        switch self {
        case .standard: "标准"
        case .higher: "较高"
        case .high: "高品质"
        case .lossless: "无损"
        case .hiRes: "Hi-Res"
        }
    }
}

nonisolated private struct PlaybackRouteError: LocalizedError, Sendable {
    let sourceName: String

    var errorDescription: String? {
        "无法通过\(sourceName)解析播放地址"
    }
}

@Observable
final class PlayerController {
    // Preserve the existing storage key so previous quality choices survive
    // the product-facing rename from bitrate to quality.
    private static let preferredQualityKey = "player.preferredBitrate"

    // Session-only state: cold launch must not restore the last song or audio.
    // Listening history is published separately for the library and widgets.
    var currentTrack: Track? {
        didSet { refreshSystemMediaControls() }
    }
    var queue: [Track] = [] {
        didSet {
            let ids = Set(queue.map(\.localID))
            queuePreferredSources = queuePreferredSources.filter { ids.contains($0.key) }
            refreshSystemMediaControls()
        }
    }
    var queueIndex: Int = 0 {
        didSet { refreshSystemMediaControls() }
    }
    var queueOrigin: PlaybackQueueOrigin?
    private(set) var sessionPlaybackHistory: [SessionPlaybackHistoryEvent] = []
    var isAutoplayEnabled = false
    var isAutomixEnabled = false
    private(set) var autoplayQueue: [Track] = []
    private(set) var isLoadingAutoplay = false
    private(set) var autoplayErrorMessage: String?
    var isPlaying = false {
        didSet {
#if os(iOS)
            if !isPlaying { playbackStart.cancel() }
#endif
            refreshSystemMediaControls()
        }
    }
    var currentTime: TimeInterval = 0
    private var engineIsPlaying = false
    /// Playback intent also covers resolving and buffering. Decorative activity
    /// must follow AVPlayer's actual state, while pause remains available early.
    var isPlaybackActive: Bool { isPlaying && !isResolving && engineIsPlaying }
    var isShuffled = false
    var repeatMode: RepeatMode = .off
    var showNowPlaying = false
    var volume: Double = 0.8 {
        didSet { engine.volume = Float(volume) }
    }
    var isInspectorPresented = false
    var inspector: PlayerInspector = .lyrics
#if os(iOS)
    var nowPlayingPanel: PlayerInspector? = .lyrics
#else
    var nowPlayingPanel: PlayerInspector? = nil
#endif
    private var isResolvingSource = false {
        didSet { refreshLiveLyrics() }
    }
    var isResolving: Bool {
#if os(iOS)
        isResolvingSource || playbackStart.isPreparing
#else
        isResolvingSource
#endif
    }
    var playbackProvenance: String?
    var playbackError: String? {
        didSet {
            guard let playbackError, playbackError != oldValue else { return }
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "elk", category: "Playback")
                .error("Playback failed: \(playbackError, privacy: .private)")
        }
    }
    var activePlaybackRoute: PlaybackRoute?
    var actualBitrate: Int?
    var activeStreamSize: Int64?
    var isSwitchingQuality = false
    var lyricsState: LyricsState = .idle {
        didSet { refreshLiveLyrics() }
    }
    var lyricsDocument: LyricsDocument?
    private var lyricsTrackID: UUID?
    var activeLyricsLineID: LyricsLine.ID? {
        didSet {
            if activeLyricsLineID != oldValue { refreshLiveLyrics() }
        }
    }
    var preferredQuality: PlaybackQuality = .hiRes {
        didSet {
            guard preferredQuality != oldValue else { return }
            UserDefaults.standard.set(
                preferredQuality.rawValue,
                forKey: Self.preferredQualityKey
            )
        }
    }

    private let engine = AVPlayer()
#if os(iOS)
    @ObservationIgnored private let playbackStart = PlaybackStartGate()
    @ObservationIgnored private var audioEvents: IOSPlaybackAudioEvents?
    private var interruptionResumeGeneration: Int?
    let liveLyrics = LiveLyricsActivityController()
#endif
    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let library: LibraryCollectionStore
    @ObservationIgnored private var modelContext: ModelContext?
    @ObservationIgnored private weak var accountStore: MusicAccountStore?
#if os(iOS) || os(macOS)
    @ObservationIgnored private var systemMediaControls: SystemMediaControls?
#endif
    var routePlayer: AVPlayer { engine }
    private var timeObserver: Any?
#if os(iOS) || os(macOS)
    private var timeControlStatusObservation: NSKeyValueObservation?
#endif
    private var endObserver: NSObjectProtocol?
    private var failedEndObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?
    private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var catalogQueueTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var qualitySwitchTask: Task<Void, Never>?
    private var autoplayTask: Task<Void, Never>?
    private var qualitySwitchToken: UUID?
    private var resolveGeneration = 0
    private var lyricsGeneration = 0
    private var autoplayGeneration = 0
    private var recentRecordedGeneration: Int?
    @ObservationIgnored private var activeResolutionPlan: PlaybackResolutionPlan?
    @ObservationIgnored private var activeAttempt: PlaybackResolutionPlan.Attempt?
    // Per queue entry, so navigation/retry keeps provenance while an inserted
    // search result cannot inherit the surrounding album or playlist's source.
    @ObservationIgnored private var queuePreferredSources: [UUID: CatalogSource] = [:]
    private var activeItemToken: UUID?
    private var itemDuration: TimeInterval = 0 {
        didSet {
            guard abs(itemDuration - oldValue) > 0.5 else { return }
            refreshSystemMediaControls()
        }
    }
    private var currentOccurrenceWasRequested = false

    var isUsingUnlock: Bool { activePlaybackRoute == .unlock }
    var isUsingYouTube: Bool { isUsingUnlock && activeAttempt?.unlockChannel == .youtube }

    init(catalog: MusicCatalogService, library: LibraryCollectionStore) {
        self.catalog = catalog
        self.library = library
        let defaults = UserDefaults.standard
        if let rawQuality = defaults.object(forKey: Self.preferredQualityKey) as? NSNumber,
           let storedQuality = PlaybackQuality(rawValue: rawQuality.intValue) {
            preferredQuality = storedQuality
        }
        engine.actionAtItemEnd = .pause
        engine.volume = Float(volume)
        timeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let currentItem = self.engine.currentItem else { return }
                let seconds = self.engine.currentTime().seconds
                if seconds.isFinite {
                    self.currentTime = seconds
                    self.updateActiveLyricsLine(at: seconds)
                    // KVO may settle after an AVPlayer status transition. Confirm
                    // actual advancing playback as well, once per occurrence.
                    if seconds > 0, self.engine.timeControlStatus == .playing,
                       let track = self.currentTrack {
                        self.recordRecentIfNeeded(track, generation: self.resolveGeneration)
                    }
                }
                let itemSeconds = currentItem.duration.seconds
                if itemSeconds.isFinite, itemSeconds > 0 {
                    self.itemDuration = itemSeconds
                }
            }
        }
#if os(iOS) || os(macOS)
        timeControlStatusObservation = engine.observe(
            \.timeControlStatus,
            options: [.new]
        ) { [weak self] player, change in
            let didStartPlaying = change.newValue == .playing
            let observedItemID = player.currentItem.map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let currentItemID = self.engine.currentItem.map(ObjectIdentifier.init)
                guard observedItemID == currentItemID else { return }
                self.engineIsPlaying = self.engine.timeControlStatus == .playing
                if didStartPlaying,
                   self.engine.timeControlStatus == .playing,
                   observedItemID == currentItemID,
                   let currentTrack = self.currentTrack {
                    self.recordRecentIfNeeded(
                        currentTrack,
                        generation: self.resolveGeneration
                    )
                }
                self.refreshSystemMediaControls()
            }
        }
#endif
#if os(iOS) || os(macOS)
        systemMediaControls = SystemMediaControls(player: self)
#endif
#if os(iOS)
        audioEvents = IOSPlaybackAudioEvents(
            onInterruptionBegan: { [weak self] in self?.audioInterruptionBegan() },
            onInterruptionEnded: { [weak self] shouldResume in self?.audioInterruptionEnded(shouldResume: shouldResume) },
            onOutputDisconnected: { [weak self] in self?.pause() },
            onMediaServicesReset: { [weak self] in
                self?.pause()
                self?.engine.replaceCurrentItem(with: nil)
                self?.refreshSystemMediaControls()
            }
        )
#endif
    }

    func presentNowPlaying() {
        showNowPlaying = true
    }

    func dismissNowPlaying() {
        showNowPlaying = false
    }

    var upcoming: [Track] {
        let next = queueIndex + 1
        guard next < queue.count else { return [] }
        return Array(queue[next...])
    }

    var queueOriginTitle: String {
        guard let title = queueOrigin?.title, !title.isEmpty else {
            return "当前播放列表"
        }
        return title
    }

    var queueOriginPlaylistID: UUID? {
        queueOrigin?.playlistLocalID
    }

    var queueOriginRemotePlaylistID: String? {
        queueOrigin?.remotePlaylistID
    }

    var queueOriginAlbumLocalID: UUID? {
        queueOrigin?.albumLocalID
    }

    var queueOriginCatalogAlbumID: CatalogEntityID? {
        queueOrigin?.catalogAlbumID
    }

    var hasAlbumQueueOrigin: Bool {
        queueOriginAlbumLocalID != nil || queueOriginCatalogAlbumID != nil
    }

    func toggleLyrics() {
        if inspector == .lyrics, isInspectorPresented {
            isInspectorPresented = false
        } else {
            inspector = .lyrics
            isInspectorPresented = true
        }
    }

    func toggleQueue() {
        if inspector == .queue, isInspectorPresented {
            isInspectorPresented = false
        } else {
            inspector = .queue
            isInspectorPresented = true
        }
    }

    func toggleNowPlayingLyrics() {
        nowPlayingPanel = nowPlayingPanel == .lyrics ? nil : .lyrics
    }

    func toggleNowPlayingQueue() {
        nowPlayingPanel = nowPlayingPanel == .queue ? nil : .queue
    }

    func clearUpcoming() {
        guard let currentTrack else {
            queue.removeAll()
            queueIndex = 0
            queueOrigin = nil
            return
        }

        guard queue.indices.contains(queueIndex),
              queue[queueIndex].localID == currentTrack.localID
        else {
            queue = [currentTrack]
            queueIndex = 0
            queueOrigin = nil
            return
        }
        queue.removeSubrange((queueIndex + 1)..<queue.endIndex)
        queueOrigin = nil
    }

    func clearPlaybackHistory() {
        sessionPlaybackHistory.removeAll()
    }

    func setAutoplayEnabled(
        _ isEnabled: Bool,
        context: ModelContext,
        accounts: MusicAccountStore
    ) {
        guard isAutoplayEnabled != isEnabled else { return }
        isAutoplayEnabled = isEnabled
        modelContext = context
        accountStore = accounts

        if isEnabled {
            refreshAutoplayQueue()
        } else {
            cancelAutoplayLoad(clearQueue: true)
        }
    }

    func toggleAutomix() {
        isAutomixEnabled.toggle()
    }

    func retryAutoplay(context: ModelContext, accounts: MusicAccountStore) {
        guard isAutoplayEnabled else { return }
        modelContext = context
        accountStore = accounts
        refreshAutoplayQueue()
    }

    func playFromAutoplayQueue(_ track: Track, context: ModelContext) {
        modelContext = context
        guard let selectedIndex = autoplayQueue.firstIndex(where: {
            $0.localID == track.localID
        }) else {
            play(track, context: context, originTitle: "自动连播")
            return
        }

        autoplayQueue = Array(autoplayQueue.dropFirst(selectedIndex + 1))
        queuePreferredSources = [:]
        queue = [track]
        queueIndex = 0
        queueOrigin = PlaybackQueueOrigin(title: "自动连播")
        transitionCurrentTrack(to: track)
        startPlayback()
    }

    func removeFromAutoplayQueue(_ track: Track) {
        autoplayQueue.removeAll { $0.localID == track.localID }
    }

    var duration: TimeInterval {
        if itemDuration > 0 { return itemDuration }
        return currentTrack?.displayDuration ?? 0
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    /// Catalogue results are a session queue, not a bulk library import. Keep
    /// endpoints in memory and materialize only the recording being played.
    func playCatalog(
        _ selected: MusicTrackSnapshot,
        in snapshots: [MusicTrackSnapshot] = [],
        context: ModelContext,
        originRemotePlaylistID: String? = nil,
        originCatalogAlbumID: CatalogEntityID? = nil,
        originTitle: String? = nil
    ) {
        catalogQueueTask?.cancel()
        playbackError = nil
        let input = snapshots.isEmpty ? [selected] : snapshots
        let sourceContext = PlaybackSourceContext.catalog(albumID: originCatalogAlbumID,
            playlistID: originRemotePlaylistID, trackSource: selected.source)
        catalogQueueTask = Task { [weak self] in
            let merge = Task.detached(priority: .userInitiated) { UnifiedCatalogIdentity.tracks(input) }
            var resolved = await merge.value
            guard let self, !Task.isCancelled else { return }
            if let index = resolved.firstIndex(where: { $0.providerReferences.contains { $0.searchID == selected.id } }) {
                resolved[index] = UnifiedCatalogIdentity.tracks([selected, resolved[index]])[0]
            } else { resolved.insert(selected, at: 0) }
            var queue: [Track] = []
            for (index, snapshot) in resolved.enumerated() {
                if index.isMultiple(of: 16) { await Task.yield() }
                guard !Task.isCancelled else { return }
                queue.append(CatalogSearchImporter.transientTrack(from: snapshot))
            }
            // The preferred provider may differ from the clicked snapshot.
            guard let selectedIndex = resolved.firstIndex(where: {
                $0.providerReferences.contains { $0.searchID == selected.id }
            }) else { return }
            let track = queue[selectedIndex]
            catalogQueueTask = nil
            play(track, in: queue, context: context, originRemotePlaylistID: originRemotePlaylistID,
                 originCatalogAlbumID: originCatalogAlbumID, originTitle: originTitle, sourceContext: sourceContext)
        }
    }

    func play(
        _ track: Track,
        in queue: [Track] = [],
        context: ModelContext,
        originPlaylist: Playlist? = nil,
        originRemotePlaylistID: String? = nil,
        originAlbum: Album? = nil,
        originCatalogAlbumID: CatalogEntityID? = nil,
        originTitle: String? = nil,
        sourceContext: PlaybackSourceContext? = nil,
        preferredSource: CatalogSource? = nil
    ) {
        catalogQueueTask?.cancel()
        catalogQueueTask = nil
        modelContext = context
        transitionCurrentTrack(to: track)

        let inferredSourceContext: PlaybackSourceContext
        if originAlbum != nil || originPlaylist != nil {
            inferredSourceContext = .collection(originAlbum?.source ?? originPlaylist?.source)
        } else {
            inferredSourceContext = .catalog(albumID: originCatalogAlbumID,
                playlistID: originRemotePlaylistID, trackSource: track.source)
        }
        let resolvedSourceContext = sourceContext ?? inferredSourceContext
        queuePreferredSources = [:]
        for item in [track] + queue {
            queuePreferredSources[item.localID] = resolvedSourceContext.preferredSource(for: item.source)
        }
        if let preferredSource { queuePreferredSources[track.localID] = preferredSource }

        let resolvedOriginTitle = originTitle
            ?? originPlaylist?.name
            ?? originAlbum?.name

        if queue.isEmpty {
            self.queue = [track]
            queueIndex = 0
            queueOrigin = PlaybackQueueOrigin(
                playlistLocalID: originPlaylist?.localID,
                remotePlaylistID: originRemotePlaylistID,
                albumLocalID: originAlbum?.localID,
                catalogAlbumID: originCatalogAlbumID,
                title: resolvedOriginTitle
            )
            startPlayback()
            refreshAutoplayQueueIfEnabled()
            return
        }

        if let selectedIndex = queue.firstIndex(where: { $0.localID == track.localID }) {
            self.queue = Array(queue[selectedIndex...])
            queueIndex = 0
        } else {
            self.queue = [track] + queue.filter { $0.localID != track.localID }
            queueIndex = 0
        }
        queueOrigin = PlaybackQueueOrigin(
            playlistLocalID: originPlaylist?.localID,
            remotePlaylistID: originRemotePlaylistID,
            albumLocalID: originAlbum?.localID,
            catalogAlbumID: originCatalogAlbumID,
            title: resolvedOriginTitle
        )
        startPlayback()
        refreshAutoplayQueueIfEnabled()
    }

    func playFromCurrentQueue(_ track: Track, context: ModelContext) {
        modelContext = context
        guard let index = queue.firstIndex(where: { $0.localID == track.localID }) else {
            play(track, context: context)
            return
        }
        transitionCurrentTrack(to: track)
        queueIndex = index
        startPlayback()
    }

    func playNext(_ track: Track, context: ModelContext, preferredSource: CatalogSource? = nil) {
        modelContext = context
        guard let currentTrack else {
            play(track, context: context, preferredSource: preferredSource)
            return
        }
        guard track.localID != currentTrack.localID else { return }

        if !queue.indices.contains(queueIndex)
            || queue[queueIndex].localID != currentTrack.localID
        {
            queue = [currentTrack]
            queueIndex = 0
        }

        let insertionIndex = queueIndex + 1
        let prefix = queue.prefix(insertionIndex)
        let deduplicatedUpcoming = queue.dropFirst(insertionIndex).filter {
            $0.localID != track.localID
        }
        queue = Array(prefix) + [track] + deduplicatedUpcoming
        queuePreferredSources[track.localID] = preferredSource
    }

    func removeFromQueue(_ track: Track) {
        removeFromQueue(localID: track.localID)
    }

    func removeFromQueue(localID: UUID) {
        guard queue.indices.contains(queueIndex) else {
            clearUpcoming()
            return
        }
        let upcomingStart = queueIndex + 1
        queue = Array(queue.prefix(upcomingStart))
            + queue.dropFirst(upcomingStart).filter { $0.localID != localID }
        if upcoming.isEmpty {
            queueOrigin = nil
        }
    }

    /// Stores the pyncmd quality preference. If the active item already uses pyncmd,
    /// the replacement URL is prepared while the existing item keeps playing.
    func selectPlaybackQuality(_ quality: PlaybackQuality) {
        preferredQuality = quality
        cancelQualitySwitch()

        guard isUsingUnlock, !isUsingYouTube,
              let track = currentTrack,
              engine.currentItem != nil,
              let itemToken = activeItemToken,
              let attempt = activeAttempt
        else { return }

        let generation = resolveGeneration
        let trackLocalID = track.localID
        let request = attempt.request
        let query = attempt.query
        let cachedURL = attempt.cachedURL
        let switchToken = UUID()
        qualitySwitchToken = switchToken
        isSwitchingQuality = true
        qualitySwitchTask = Task { [weak self] in
            guard let self else { return }
            let resolved = try? await UnlockChannelStore.shared.resolve(query, channel: .pyncmd, bitrate: quality.rawValue)
            guard !Task.isCancelled,
                  qualitySwitchToken == switchToken
            else { return }

            guard let resolved else {
                finishQualitySwitch(token: switchToken)
                return
            }
            let channelRevision = UnlockChannelStore.shared.revision(for: .pyncmd)

            let asset = AVURLAsset(url: resolved.url)
            let isPlayable: Bool
            do {
                isPlayable = try await asset.load(.isPlayable)
            } catch {
                guard qualitySwitchToken == switchToken else { return }
                finishQualitySwitch(token: switchToken)
                return
            }
            guard isPlayable else {
                finishQualitySwitch(token: switchToken)
                return
            }
            guard generation == resolveGeneration,
                  itemToken == activeItemToken,
                  currentTrack?.localID == trackLocalID,
                  isUsingUnlock,
                  UnlockChannelStore.shared.enabledChannels.contains(.pyncmd),
                  channelRevision == UnlockChannelStore.shared.revision(for: .pyncmd),
                  !Task.isCancelled,
                  qualitySwitchToken == switchToken
            else {
                finishQualitySwitch(token: switchToken)
                return
            }
            UnlockChannelStore.shared.recordAudioSuccess(for: .pyncmd, revision: channelRevision)

            replaceUnlockItemPreservingPlayback(
                resolved,
                preparedItem: AVPlayerItem(asset: asset),
                request: request,
                fallbackQuery: query,
                cachedURL: cachedURL,
                generation: generation,
                trackLocalID: trackLocalID,
                switchToken: switchToken
            )
        }
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
#if os(iOS)
        interruptionResumeGeneration = nil
#endif
        guard currentTrack != nil, !isPlaying else { return }
        // A terminal failure can leave an unusable AVPlayerItem attached.
        // Resolve a fresh stream when retrying instead of replaying that item.
        if engine.currentItem == nil || playbackError != nil {
            startPlayback()
        } else {
            isPlaying = true
            playEngine()
        }
    }

    func pause() {
#if os(iOS)
        interruptionResumeGeneration = nil
#endif
        guard currentTrack != nil, isPlaying else { return }
        engine.pause()
        isPlaying = false
    }

    func restartCurrentTrack() {
        guard currentTrack != nil else { return }
        guard engine.currentItem != nil else {
            startPlayback()
            return
        }

        seek(0)
        if !isPlaying {
            isPlaying = true
            playEngine()
        }
    }

    func next() {
        if catalogQueueTask != nil {
            catalogQueueTask?.cancel()
            catalogQueueTask = nil
        }
        guard !queue.isEmpty else {
            _ = advanceToAutoplay()
            return
        }
        switch repeatMode {
        case .one:
            seek(0)
            isPlaying = true
            playEngine()
        case .all, .off:
            let nextIndex = queueIndex + 1
            if nextIndex < queue.count {
                queueIndex = nextIndex
                transitionCurrentTrack(to: queue[nextIndex])
                startPlayback()
            } else if repeatMode == .all {
                queueIndex = 0
                transitionCurrentTrack(to: queue[0])
                startPlayback()
            } else if advanceToAutoplay() {
                return
            } else {
                currentTime = duration
                engine.pause()
                isPlaying = false
                refreshSystemMediaControls()
            }
        }
    }

    func previous() {
        if catalogQueueTask != nil {
            catalogQueueTask?.cancel()
            catalogQueueTask = nil
        }
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(0)
            return
        }
        let prev = queueIndex - 1
        if prev >= 0 {
            queueIndex = prev
            transitionCurrentTrack(to: queue[prev])
            startPlayback()
        } else {
            seek(0)
        }
    }

    func seek(_ time: TimeInterval) {
        guard canSeek, time.isFinite else { return }
        let clamped = min(max(time, 0), duration)
        currentTime = clamped
        updateActiveLyricsLine(at: clamped)
        engine.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        refreshSystemMediaControls()
        refreshLiveLyrics(force: true)
    }

    var canSeek: Bool {
        currentTrack != nil && !isResolving && engine.currentItem?.status == .readyToPlay
            && duration.isFinite && duration > 0
    }

    var canFavoriteCurrentTrack: Bool { currentTrack != nil && modelContext != nil }

    func toggleCurrentTrackFavorite() {
        guard let currentTrack, let modelContext else { return }
        do {
            try library.toggleFavorite(currentTrack, in: modelContext)
            refreshSystemMediaControls()
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "elk", category: "NowPlaying")
                .error("Unable to save favorite: \(error.localizedDescription, privacy: .private)")
        }
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    /// Attach persistence without selecting a song. Playback starts only after
    /// an explicit user action; recent history remains available in the library.
    func attach(to context: ModelContext) {
        modelContext = context
#if os(iOS)
        ElkWidgetPublisher.shared.publishRecent(in: context, library: library)
#endif
    }

    private func startPlayback() {
        guard var track = currentTrack else { return }
        let preferredSource = queuePreferredSources[track.localID]
#if os(iOS)
        interruptionResumeGeneration = nil
        playbackStart.cancel()
#endif
        cancelQualitySwitch()
        resolveTask?.cancel()
        resolveGeneration += 1
        let generation = resolveGeneration
        if track.modelContext == nil, let context = modelContext {
            do {
                let originalID = track.localID
                track = try CatalogSearchImporter.materialize(track, in: context)
                queuePreferredSources[originalID] = nil
                queuePreferredSources[track.localID] = preferredSource
                currentTrack = track
                if queue.indices.contains(queueIndex) { queue[queueIndex] = track }
            } catch {
                engine.pause()
                engine.replaceCurrentItem(with: nil)
                detachItemObservers()
                isResolvingSource = false
                isPlaying = false
                playbackError = error.localizedDescription
                return
            }
        }
        // A requested occurrence belongs in session history even if the user
        // skips it before asynchronous source resolution finishes.
        currentOccurrenceWasRequested = true
        currentTime = 0
        itemDuration = track.displayDuration
        beginLyricsLoad(for: track, context: modelContext)
        isPlaying = true
        isResolvingSource = true
        playbackProvenance = nil
        playbackError = nil
        activePlaybackRoute = nil
        actualBitrate = nil
        activeStreamSize = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        detachItemObservers()
        refreshSystemMediaControls()

        let plan = PlaybackResolutionPlan(
            recording: UnifiedRecordingStore.snapshot(track),
            officialSources: catalog.registry.catalogSources.filter {
                catalog.registry.officialPlaybackService(for: $0) != nil
            },
            cachedURL: track.source == .mock ? track.streamURL.flatMap(URL.init(string:)) : nil,
            preferredSource: preferredSource,
            availableSources: catalog.registry.catalogSources,
            unlockChannels: UnlockChannelStore.shared.enabledChannels
        )
        activeAttempt = nil
        activeResolutionPlan = nil
        resolveTask = Task { await resolveAndLoad(plan, generation: generation) }
    }

    private func recordRecentIfNeeded(_ track: Track, generation: Int) {
        guard recentRecordedGeneration != generation,
              let modelContext
        else { return }
        do {
            _ = try library.recordRecent(track, in: modelContext)
            recentRecordedGeneration = generation
#if os(iOS)
            ElkWidgetPublisher.shared.publishRecent(in: modelContext, library: library)
#endif
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "elk", category: "PlaybackHistory")
                .error("Unable to save playback history: \(error.localizedDescription)")
        }
    }

    private func refreshAutoplayQueueIfEnabled() {
        guard isAutoplayEnabled else { return }
        refreshAutoplayQueue()
    }

    private func refreshAutoplayQueue() {
        autoplayTask?.cancel()
        autoplayGeneration &+= 1
        let generation = autoplayGeneration
        autoplayQueue = []
        autoplayErrorMessage = nil

        guard isAutoplayEnabled,
              let seedTrack = currentTrack,
              let modelContext
        else {
            isLoadingAutoplay = false
            return
        }

        isLoadingAutoplay = true
        let seedIdentity = seedTrack.sourceIdentity
        let source = seedTrack.source
        let query = seedTrack.artistName == "未知艺人"
            ? seedTrack.name
            : seedTrack.artistName
        let excludedIdentities = Set(
            queue.map(\.sourceIdentity)
                + sessionPlaybackHistory.map { $0.track.sourceIdentity }
                + [seedIdentity]
        )

        autoplayTask = Task { [weak self] in
            guard let self else { return }

            var snapshots: [MusicTrackSnapshot] = []
            var providerErrorMessage: String?
            if source != .mock,
               let accountStore,
               accountStore.account(for: source) != nil {
                do {
                    snapshots = try await accountStore
                        .homeRecommendations(for: source)
                        .tracks
                } catch is CancellationError {
                    return
                } catch {
                    providerErrorMessage = error.localizedDescription
                }
            }

            if snapshots.isEmpty, source != .mock {
                let results = await catalog.search(
                    query,
                    sources: [source],
                    page: 1,
                    limit: 24
                )
                snapshots = results.flatMap(\.tracks)
                if providerErrorMessage == nil {
                    providerErrorMessage = results.compactMap(\.errorMessage).first
                }
            }
            guard !Task.isCancelled,
                  generation == autoplayGeneration,
                  isAutoplayEnabled,
                  currentTrack?.sourceIdentity == seedIdentity
            else { return }

            do {
                let input = snapshots
                let merged = await Task.detached(priority: .utility) { UnifiedCatalogIdentity.tracks(input) }.value
                guard !Task.isCancelled, generation == autoplayGeneration else { return }
                var seen = excludedIdentities
                var recommendations: [Track] = []
                for snapshot in merged {
                    let identity = "\(snapshot.source.rawValue):\(snapshot.playbackID)"
                    guard seen.insert(identity).inserted else { continue }
                    recommendations.append(
                        CatalogSearchImporter.transientTrack(from: snapshot)
                    )
                    if recommendations.count == 24 { break }
                }

                if recommendations.isEmpty {
                    recommendations = try localAutoplayCandidates(
                        for: seedTrack,
                        excluding: seen,
                        in: modelContext
                    )
                }

                guard !Task.isCancelled,
                      generation == autoplayGeneration,
                      isAutoplayEnabled,
                      currentTrack?.sourceIdentity == seedIdentity
                else { return }

                autoplayQueue = Array(recommendations.prefix(24))
                autoplayErrorMessage = autoplayQueue.isEmpty
                    ? providerErrorMessage
                    : nil
                isLoadingAutoplay = false
                autoplayTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard generation == autoplayGeneration else { return }
                autoplayQueue = []
                autoplayErrorMessage = error.localizedDescription
                isLoadingAutoplay = false
                autoplayTask = nil
            }
        }
    }

    private func localAutoplayCandidates(
        for seedTrack: Track,
        excluding excludedIdentities: Set<String>,
        in context: ModelContext
    ) throws -> [Track] {
        var descriptor = FetchDescriptor<LocalTrackRecord>(
            sortBy: [SortDescriptor(\LocalTrackRecord.addedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 200
        let seedArtists = Set(seedTrack.artistNames.map(normalizedRecommendationTerm))
        let seedGenre = normalizedRecommendationTerm(seedTrack.genreName)

        return try context.fetch(descriptor)
            .filter(\.isInLibrary).map { $0.projection() }
            .filter { !excludedIdentities.contains($0.sourceIdentity) }
            .sorted { lhs, rhs in
                let lhsScore = recommendationScore(
                    lhs,
                    seedArtists: seedArtists,
                    seedGenre: seedGenre
                )
                let rhsScore = recommendationScore(
                    rhs,
                    seedArtists: seedArtists,
                    seedGenre: seedGenre
                )
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                return lhs.addedAt > rhs.addedAt
            }
    }

    private func recommendationScore(
        _ track: Track,
        seedArtists: Set<String>,
        seedGenre: String
    ) -> Int {
        let artists = Set(track.artistNames.map(normalizedRecommendationTerm))
        let artistScore = seedArtists.isDisjoint(with: artists) ? 0 : 4
        let genreScore = !seedGenre.isEmpty
            && normalizedRecommendationTerm(track.genreName) == seedGenre ? 2 : 0
        return artistScore + genreScore
    }

    private func normalizedRecommendationTerm(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func cancelAutoplayLoad(clearQueue: Bool) {
        autoplayTask?.cancel()
        autoplayTask = nil
        autoplayGeneration &+= 1
        isLoadingAutoplay = false
        autoplayErrorMessage = nil
        if clearQueue {
            autoplayQueue = []
        }
    }

    @discardableResult
    private func advanceToAutoplay() -> Bool {
        guard isAutoplayEnabled, let nextTrack = autoplayQueue.first else {
            return false
        }
        autoplayQueue.removeFirst()
        queuePreferredSources = [:]
        queue = [nextTrack]
        queueIndex = 0
        queueOrigin = PlaybackQueueOrigin(title: "自动连播")
        transitionCurrentTrack(to: nextTrack)
        startPlayback()
        return true
    }

    private func beginLyricsLoad(for track: Track, context: ModelContext?) {
        lyricsTask?.cancel()
        lyricsTask = nil
        lyricsGeneration += 1
        let generation = lyricsGeneration
        let trackLocalID = track.localID
        lyricsTrackID = nil
        activeLyricsLineID = nil

        let cachedOriginal = track.lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCachedLyrics = !cachedOriginal.isEmpty
        if hasCachedLyrics {
            lyricsDocument = LyricsDocument.parse(
                original: track.lyrics,
                translated: track.translatedLyrics
            )
            lyricsTrackID = trackLocalID
            lyricsState = .loaded
            updateActiveLyricsLine(at: currentTime)
        } else {
            lyricsDocument = nil
            lyricsTrackID = trackLocalID
            lyricsState = .idle
        }

        guard track.source != .mock else {
            lyricsState = hasCachedLyrics ? .loaded : .unavailable
            return
        }

        let cacheLifetime: TimeInterval = 30 * 24 * 60 * 60
        if hasCachedLyrics,
           let fetchedAt = track.lyricsFetchedAt,
           Date.now.timeIntervalSince(fetchedAt) < cacheLifetime
        {
            return
        }

        if !hasCachedLyrics {
            lyricsState = .loading
        }
        let request = CatalogLyricsRequest(track)
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fetched = try await catalog.lyrics(for: request)
                try Task.checkCancellation()
                guard generation == lyricsGeneration,
                      currentTrack?.localID == trackLocalID
                else { return }

                let original = fetched.original
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !original.isEmpty else {
                    lyricsState = hasCachedLyrics ? .loaded : .unavailable
                    lyricsTask = nil
                    return
                }

                track.lyrics = fetched.original
                track.translatedLyrics = fetched.translated ?? ""
                track.lyricsProvenance = fetched.provenance.rawValue
                track.lyricsFetchedAt = .now
                lyricsDocument = LyricsDocument.parse(
                    original: fetched.original,
                    translated: fetched.translated
                )
                lyricsState = .loaded
                updateActiveLyricsLine(at: currentTime)
                try? context?.save()
                lyricsTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard generation == lyricsGeneration,
                      currentTrack?.localID == trackLocalID
                else { return }
                lyricsState = hasCachedLyrics ? .loaded : lyricsFailureState(for: error)
                lyricsTask = nil
            }
        }
    }

    private func lyricsFailureState(for error: Error) -> LyricsState {
        guard let serviceError = error as? MusicServiceError else {
            return .error(error.localizedDescription)
        }
        switch serviceError {
        case .lyricsUnavailable, .sourceUnavailable:
            return .unavailable
        case .invalidResponse, .loginRequired, .loginExpired,
             .streamUnavailable, .playbackPermissionDenied,
             .playbackCredentialUnavailable,
             .transientNetwork, .requestFailed:
            return .error(serviceError.localizedDescription)
        }
    }

    private func updateActiveLyricsLine(at time: TimeInterval) {
        let nextLineID: LyricsLine.ID?
        if time.isFinite,
           let lyricsDocument,
           lyricsDocument.plainText == nil
        {
            let milliseconds = time * 1_000
            if milliseconds >= TimeInterval(Int.min),
               milliseconds <= TimeInterval(Int.max)
            {
                nextLineID = lyricsDocument.currentLine(
                    atMilliseconds: Int(milliseconds.rounded(.down))
                )?.id
            } else {
                nextLineID = nil
            }
        } else {
            nextLineID = nil
        }
        guard activeLyricsLineID != nextLineID else { return }
        activeLyricsLineID = nextLineID
    }

    private func resolveAndLoad(
        _ pendingPlan: PlaybackResolutionPlan,
        priorError: String? = nil,
        resumeTime: CMTime? = nil,
        generation: Int
    ) async {
        var plan = pendingPlan
        var resolutionError = priorError

        while let step = plan.next() {
            guard !Task.isCancelled, generation == resolveGeneration else { return }
            switch step {
            case .discover(let source):
                let candidates = await catalog.playbackCandidates(for: plan.recording, source: source)
                guard !Task.isCancelled, generation == resolveGeneration else { return }
                // Matching is value-only work; keep it off the UI actor.
                plan = await Task.detached(priority: .userInitiated) { [plan] in
                    var plan = plan
                    plan.includeDiscovered(candidates)
                    return plan
                }.value
                guard !Task.isCancelled, generation == resolveGeneration else { return }
                if let record = currentTrack?.identityRecord, let context = modelContext {
                    try? LocalEntityStore.link(plan.discoveredReferences, to: record)
                    try? context.save()
                }
            case .attempt(let attempt):
                do {
                    let candidate = try await resolveCandidate(
                        attempt.route, request: attempt.request,
                        fallbackQuery: attempt.query, cachedURL: attempt.cachedURL,
                        unlockChannel: attempt.unlockChannel
                    )
                    guard !Task.isCancelled, generation == resolveGeneration else { return }
                    let asset = AVURLAsset(url: candidate.url)
                    let isPlayable = try await asset.load(.isPlayable)
                    guard !Task.isCancelled, generation == resolveGeneration else { return }
                    guard isPlayable else { throw MusicServiceError.invalidResponse }
                    if candidate.route == .unlock, let revision = candidate.healthRevision {
                        guard UnlockChannelStore.shared.enabledChannels.contains(attempt.unlockChannel),
                              revision == UnlockChannelStore.shared.revision(for: attempt.unlockChannel)
                        else { throw CancellationError() }
                        UnlockChannelStore.shared.recordAudioSuccess(for: attempt.unlockChannel, revision: revision)
                    }

                    isResolvingSource = false
                    playbackProvenance = candidate.provenance
                    activePlaybackRoute = candidate.route
                    actualBitrate = candidate.actualBitrate
                    activeStreamSize = candidate.streamSize
                    let itemToken = attach(
                        AVPlayerItem(asset: asset),
                        request: attempt.request,
                        fallbackQuery: attempt.query,
                        cachedURL: attempt.cachedURL,
                        remainingRoutes: plan,
                        provenance: candidate.provenance,
                        route: candidate.route,
                        unlockChannel: attempt.unlockChannel,
                        actualBitrate: candidate.actualBitrate,
                        streamSize: candidate.streamSize,
                        fallbackResumeTime: resumeTime,
                        terminalError: nil,
                        generation: generation
                    )
                    resumeAttachedItem(token: itemToken, generation: generation, at: resumeTime)
                    return
                } catch {
                    // Cancellation of this playback must stop everything. A
                    // stale provider credential only invalidates that attempt.
                    guard !Task.isCancelled, generation == resolveGeneration else { return }
                    resolutionError = error is CancellationError
                        ? "播放来源状态已更新"
                        : error.localizedDescription
                }
            }
        }
        guard !Task.isCancelled, generation == resolveGeneration else { return }
        finishTerminalPlaybackFailure(
            errorMessage: resolutionError ?? "所有来源暂时都无法播放这首歌曲",
            failedRoute: plan.didAttemptUnlock ? .unlock : nil
        )
    }

    private struct PlaybackCandidate {
        let url: URL
        let provenance: String
        let route: PlaybackRoute
        let actualBitrate: Int?
        let streamSize: Int64?
        var healthRevision: UInt64? = nil
    }

    private func resolveCandidate(
        _ route: PlaybackRoute,
        request: CatalogPlaybackRequest,
        fallbackQuery: UnblockQuery,
        cachedURL: URL?,
        unlockChannel: UnblockChannel
    ) async throws -> PlaybackCandidate {
        switch route {
        case .official:
            switch request.source {
            case let source where source != .mock:
                return PlaybackCandidate(
                    url: try await catalog.streamURL(for: request),
                    provenance: request.source.displayName,
                    route: .official,
                    actualBitrate: nil,
                    streamSize: nil
                )
            case .mock:
                guard let cachedURL else {
                    throw PlaybackRouteError(sourceName: route.displayName)
                }
                return PlaybackCandidate(
                    url: cachedURL,
                    provenance: request.source.displayName,
                    route: .official,
                    actualBitrate: nil,
                    streamSize: nil
                )
            default:
                throw PlaybackRouteError(sourceName: route.displayName)
            }
        case .unlock:
            let resolved = try await UnlockChannelStore.shared.resolve(
                fallbackQuery,
                channel: unlockChannel,
                bitrate: preferredQuality.rawValue
            )
            return PlaybackCandidate(
                url: resolved.url,
                provenance: resolved.channel.displayName,
                route: .unlock,
                actualBitrate: resolved.bitrate,
                streamSize: resolved.size,
                healthRevision: UnlockChannelStore.shared.revision(for: unlockChannel)
            )
        }
    }

    private func attach(
        _ item: AVPlayerItem,
        request: CatalogPlaybackRequest,
        fallbackQuery: UnblockQuery,
        cachedURL: URL?,
        remainingRoutes: PlaybackResolutionPlan,
        provenance: String,
        route: PlaybackRoute,
        unlockChannel: UnblockChannel = .pyncmd,
        actualBitrate: Int?,
        streamSize: Int64?,
        fallbackResumeTime: CMTime?,
        terminalError: String?,
        generation: Int
    ) -> UUID {
        detachItemObservers()
        activeResolutionPlan = remainingRoutes
        activeAttempt = PlaybackResolutionPlan.Attempt(request: request, query: fallbackQuery, route: route,
                                                      cachedURL: cachedURL, unlockChannel: unlockChannel)
        let itemToken = UUID()
        activeItemToken = itemToken
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      generation == self.resolveGeneration,
                      itemToken == self.activeItemToken
                else { return }
                self.next()
            }
        }
        failedEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                    as? Error
                self?.handleItemPlaybackFailure(
                    errorMessage: error?.localizedDescription,
                    request: request,
                    fallbackQuery: fallbackQuery,
                    cachedURL: cachedURL,
                    remainingRoutes: remainingRoutes,
                    resumeTime: fallbackResumeTime,
                    provenance: provenance,
                    failedRoute: route,
                    terminalError: terminalError,
                    generation: generation,
                    itemToken: itemToken
                )
            }
        }
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, item === self.engine.currentItem else { return }
                self.refreshSystemMediaControls()
            }
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleItemPlaybackFailure(
                    errorMessage: message,
                    request: request,
                    fallbackQuery: fallbackQuery,
                    cachedURL: cachedURL,
                    remainingRoutes: remainingRoutes,
                    resumeTime: fallbackResumeTime,
                    provenance: provenance,
                    failedRoute: route,
                    terminalError: terminalError,
                    generation: generation,
                    itemToken: itemToken
                )
            }
        }
#if os(iOS) || os(macOS)
        if let track = currentTrack { systemMediaControls?.prepare(item, for: track) }
#endif
        engine.replaceCurrentItem(with: item)
        engine.volume = Float(volume)
        activePlaybackRoute = route
        self.actualBitrate = actualBitrate
        activeStreamSize = streamSize
        return itemToken
    }

    private func handleItemPlaybackFailure(
        errorMessage: String?,
        request: CatalogPlaybackRequest,
        fallbackQuery: UnblockQuery,
        cachedURL: URL?,
        remainingRoutes: PlaybackResolutionPlan,
        resumeTime: CMTime?,
        provenance: String,
        failedRoute: PlaybackRoute,
        terminalError: String?,
        generation: Int,
        itemToken: UUID
    ) {
        guard generation == resolveGeneration,
              itemToken == activeItemToken
        else { return }

        let failureSeconds = engine.currentTime().seconds
        let effectiveResumeTime = failureSeconds.isFinite && failureSeconds > 0
            ? CMTime(seconds: failureSeconds, preferredTimescale: 600)
            : resumeTime
        cancelQualitySwitch()

        guard remainingRoutes.hasRemainingSteps else {
            finishTerminalPlaybackFailure(
                errorMessage: errorMessage
                    ?? terminalError
                    ?? "\(provenance)播放失败",
                failedRoute: failedRoute
            )
            return
        }
        isResolvingSource = true
        playbackError = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        detachItemObservers()
        activePlaybackRoute = nil
        actualBitrate = nil
        activeStreamSize = nil

        let primaryError = errorMessage ?? "\(provenance)播放失败"
        resolveTask?.cancel()
        resolveTask = Task { [weak self] in
            guard let self else { return }
            await resolveAndLoad(
                remainingRoutes,
                priorError: primaryError,
                resumeTime: effectiveResumeTime,
                generation: generation
            )
        }
    }

    private func replaceUnlockItemPreservingPlayback(
        _ resolved: UnblockService.Resolved,
        preparedItem: AVPlayerItem,
        request: CatalogPlaybackRequest,
        fallbackQuery: UnblockQuery,
        cachedURL: URL?,
        generation: Int,
        trackLocalID: UUID,
        switchToken: UUID
    ) {
        let seconds = engine.currentTime().seconds
        let resumeTime = seconds.isFinite && seconds > 0
            ? CMTime(seconds: seconds, preferredTimescale: 600)
            : .zero

        // Continue the existing finite plan if a quality replacement fails.
        // Official endpoints were already exhausted before entering unlock.
        guard let remainingRoutes = activeResolutionPlan else {
            finishQualitySwitch(token: switchToken)
            return
        }
        playbackProvenance = resolved.channel.displayName
        playbackError = nil
        engine.pause()
        let replacementToken = attach(
            preparedItem,
            request: request,
            fallbackQuery: fallbackQuery,
            cachedURL: cachedURL,
            remainingRoutes: remainingRoutes,
            provenance: resolved.channel.displayName,
            route: .unlock,
            actualBitrate: resolved.bitrate,
            streamSize: resolved.size,
            fallbackResumeTime: resumeTime,
            terminalError: nil,
            generation: generation
        )
        currentTime = resumeTime.seconds
        refreshSystemMediaControls()

        engine.seek(
            to: resumeTime,
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self,
                      generation == self.resolveGeneration,
                      replacementToken == self.activeItemToken,
                      self.currentTrack?.localID == trackLocalID
                else { return }
                guard finished else {
                    self.handleItemPlaybackFailure(
                        errorMessage: "音质切换后无法恢复播放位置",
                        request: request,
                        fallbackQuery: fallbackQuery,
                        cachedURL: cachedURL,
                        remainingRoutes: remainingRoutes,
                        resumeTime: resumeTime,
                        provenance: resolved.channel.displayName,
                        failedRoute: .unlock,
                        terminalError: nil,
                        generation: generation,
                        itemToken: replacementToken
                    )
                    return
                }
                self.finishQualitySwitch(token: switchToken)
                if self.isPlaying {
                    self.playEngine()
                }
            }
        }
    }

    private func resumeAttachedItem(
        token: UUID,
        generation: Int,
        at resumeTime: CMTime?
    ) {
        guard let resumeTime,
              resumeTime.seconds.isFinite,
              resumeTime.seconds > 0
        else {
            if isPlaying {
                playEngine()
            }
            return
        }

        engine.pause()
        currentTime = resumeTime.seconds
        refreshSystemMediaControls()
        engine.seek(
            to: resumeTime,
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      generation == self.resolveGeneration,
                      token == self.activeItemToken
                else { return }
                if self.isPlaying {
                    self.playEngine()
                }
            }
        }
    }

    private func finishQualitySwitch(token: UUID) {
        guard qualitySwitchToken == token else { return }
        qualitySwitchTask = nil
        qualitySwitchToken = nil
        isSwitchingQuality = false
    }

    private func cancelQualitySwitch() {
        qualitySwitchTask?.cancel()
        qualitySwitchTask = nil
        qualitySwitchToken = nil
        isSwitchingQuality = false
    }

    private func finishTerminalPlaybackFailure(
        errorMessage: String,
        failedRoute: PlaybackRoute?
    ) {
        playbackError = errorMessage
        isResolvingSource = false
        isPlaying = false
        engine.pause()
        detachItemObservers()
        activePlaybackRoute = nil
        actualBitrate = nil
        activeStreamSize = nil

        let defaults = UserDefaults.standard
        let isAutoAdvanceEnabled = defaults.object(
            forKey: PlaybackPreferences.autoAdvanceAfterUnlockFailureStorageKey
        ) == nil
            ? PlaybackPreferences.autoAdvanceAfterUnlockFailureDefault
            : defaults.bool(
                forKey: PlaybackPreferences.autoAdvanceAfterUnlockFailureStorageKey
            )
        guard UnlockFailurePlaybackPolicy.shouldAutoAdvance(
            isEnabled: isAutoAdvanceEnabled,
            failedRoute: failedRoute
        ) else { return }

        advanceAfterUnlockFailure()
    }

    private func advanceAfterUnlockFailure() {
        if let nextIndex = UnlockFailurePlaybackPolicy.nextQueueIndex(
            after: queueIndex,
            queueCount: queue.count
        ) {
            queueIndex = nextIndex
            transitionCurrentTrack(to: queue[nextIndex])
            startPlayback()
            return
        }

        _ = advanceToAutoplay()
    }

    private func transitionCurrentTrack(to track: Track) {
        if currentTrack?.localID == track.localID {
            if currentTrack !== track {
                currentTrack = track
            }
            return
        }
        if let outgoingTrack = currentTrack, currentOccurrenceWasRequested {
            sessionPlaybackHistory.append(
                SessionPlaybackHistoryEvent(track: outgoingTrack)
            )
        }
        currentTime = 0
        currentTrack = track
        currentOccurrenceWasRequested = false
    }

    private func playEngine() {
        guard currentTrack != nil, let item = engine.currentItem else { return }
        currentOccurrenceWasRequested = true
#if os(iOS)
        let generation = resolveGeneration
        playbackStart.start {
            try await IOSAudioSessionActivation.shared.activate()
        } isCurrent: { [weak self] in
            guard let self else { return false }
            return self.isPlaying && self.resolveGeneration == generation && self.engine.currentItem === item
        } play: { [weak self] in
            self?.engine.play()
        } failed: { [weak self] error in
            // Device/session failures are not source failures. Keep the song
            // selected for retry instead of exhausting sources or auto-skipping.
            self?.finishTerminalPlaybackFailure(errorMessage: error.localizedDescription, failedRoute: nil)
        }
#else
        engine.play()
#endif
    }

    private func refreshSystemMediaControls() {
#if os(iOS) || os(macOS)
        systemMediaControls?.refresh()
#endif
        refreshLiveLyrics()
    }

    private func refreshLiveLyrics(force: Bool = false) {
#if os(iOS)
        guard let track = currentTrack, playbackError == nil else {
            liveLyrics.update(nil)
            ElkWidgetPublisher.shared.stopLyricsPlayback()
            return
        }
        let document = lyricsTrackID == track.localID ? lyricsDocument : nil
        // Home Screen widgets follow playback even when the optional Lock
        // Screen / Dynamic Island lyrics activity is switched off.
        ElkWidgetPublisher.shared.publishLyrics(track: track, document: document,
            time: currentTime, isPlaying: isPlaying, isPreparing: isPlaying && !isPlaybackActive,
            isLoading: lyricsState == .loading)
        let snapshot = LiveLyricsSnapshot(
            trackID: track.localID.uuidString, title: MusicDisplayText.simplified(track.name),
            artist: MusicDisplayText.simplified(track.artistName),
            document: document,
            time: currentTime, duration: duration, isPlaying: isPlaying,
            isPreparing: isPlaying && !isPlaybackActive, isLoadingLyrics: lyricsState == .loading
        )
        liveLyrics.update(snapshot, artworkReference: track.coverURL, force: force)
#endif
    }

#if os(iOS)
    private func audioInterruptionBegan() {
        let pendingResume = isPlaying ? resolveGeneration : nil
        pause()
        interruptionResumeGeneration = pendingResume
    }

    private func audioInterruptionEnded(shouldResume: Bool) {
        let pendingResume = interruptionResumeGeneration
        interruptionResumeGeneration = nil
        guard shouldResume, pendingResume == resolveGeneration, pendingResume != nil else { return }
        resume()
    }

    func playWidget(itemID: String, context: ModelContext) async throws {
        let tracks = try await ElkWidgetPublisher.shared.tracksForPlayback(
            itemID: itemID, library: library, catalog: catalog, registry: catalog.registry, in: context
        )
        try Task.checkCancellation()
        guard let first = tracks.first else { return }
        play(first, in: tracks, context: context, originTitle: "小组件")
    }

    func setLiveLyricsEnabled(_ enabled: Bool) {
        liveLyrics.setEnabled(enabled)
        refreshLiveLyrics(force: true)
    }

    func setLiveLyricsForeground(_ foreground: Bool) {
        liveLyrics.setForeground(foreground)
        refreshLiveLyrics(force: foreground)
    }
#endif

    private func detachItemObservers() {
        engineIsPlaying = false
#if os(iOS)
        playbackStart.cancel()
#endif
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedEndObserver {
            NotificationCenter.default.removeObserver(failedEndObserver)
            self.failedEndObserver = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        activeItemToken = nil
    }
}
