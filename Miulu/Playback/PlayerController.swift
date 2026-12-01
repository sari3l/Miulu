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

/// Captured when a user selects playback, before any asynchronous preparation.
/// A late album/playlist response cannot replace a newer selection.
nonisolated struct PlaybackIntent: Equatable, Sendable {
    fileprivate let id = UUID()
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
@MainActor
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
            invalidatePreparedTransition()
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
    var isAutomixEnabled = false {
        didSet { if !isAutomixEnabled { cancelAutomix() } }
    }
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
    let audition = PlaybackAudition()
    @ObservationIgnored private var auditionResume: (intent: PlaybackIntent, wasPlaying: Bool)?
    private var engineIsPlaying = false
    /// Playback intent also covers resolving and buffering. Decorative activity
    /// must follow the active engine's actual state, while pause remains available early.
    var isPlaybackActive: Bool { isPlaying && !isResolving && engineIsPlaying }
    var isShuffled = false {
        didSet { invalidatePreparedTransition() }
    }
    var repeatMode: RepeatMode = .off {
        didSet { invalidatePreparedTransition() }
    }
    var showNowPlaying = false
    private(set) var nowPlayingTransitionSourceID: UUID?
    private(set) var nowPlayingTransitionTrackID: UUID?
    @ObservationIgnored private var artworkSelectionSourceID: UUID?
    var volume: Double = 0.8 {
        didSet { applyAutomixVolumes() }
    }
    var isInspectorPresented = false
    var inspector: PlayerInspector = .lyrics
#if os(iOS)
    private var isNowPlayingLyricsEnabled = true
    private var isNowPlayingQueuePresented = false
    var canShowNowPlayingLyrics: Bool {
        guard let currentTrack, lyricsTrackID == currentTrack.localID,
              lyricsState == .loaded else { return false }
        guard let document = lyricsDocument else { return false }
        return !document.lines.isEmpty
            || document.plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
    var nowPlayingPanel: PlayerInspector? {
        get {
            if isNowPlayingQueuePresented { return .queue }
            return isNowPlayingLyricsEnabled && canShowNowPlayingLyrics ? .lyrics : nil
        }
        set {
            guard newValue != .lyrics || canShowNowPlayingLyrics else { return }
            isNowPlayingQueuePresented = newValue == .queue
            // The queue temporarily covers the content without changing lyrics.
            if newValue != .queue {
                isNowPlayingLyricsEnabled = newValue == .lyrics
            }
        }
    }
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
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "Playback")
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
    var lyricsDocument: LyricsDocument? {
        didSet { widgetLyricsRevision &+= 1 }
    }
    @ObservationIgnored private var widgetLyricsRevision: UInt64 = 0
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

    // Route pickers must observe player identity when an overlap hands off.
    @ObservationIgnored private let playback: PlaybackDispatcher
    private var engine: AVPlayer { playback.audio.player }
    private var standbyEngine: AVPlayer { playback.audio.standbyPlayer }
    var activeEngineKind: PlaybackEngineKind? { playback.activeKind }
    var supportsAppVolume: Bool { playback.activeKind != .appleMusic }
    var routePlayers: [AVPlayer] { [engine, standbyEngine] }
    private enum MixOrigin { case pending, autoplay, cycle }
    private struct PreparedTransition {
        let track: Track
        let origin: MixOrigin
        let item: AVPlayerItem
        let candidate: PlaybackCandidate
        let attempt: PlaybackResolutionPlan.Attempt
        let remainingPlan: PlaybackResolutionPlan
    }
    @ObservationIgnored private var mixPreparationTask: Task<Void, Never>?
    private var mixPreparationToken: UUID?
    private var mixAttemptedGeneration: Int?
    private var preparedTransition: PreparedTransition?
    private var mixDuration: TimeInterval?
    private var mixProgress: Double = 0
#if os(iOS)
    @ObservationIgnored private let playbackStart = PlaybackStartGate()
    @ObservationIgnored private var audioEvents: IOSPlaybackAudioEvents?
    private var interruptionResumeGeneration: Int?
    let liveLyrics = LiveLyricsActivityController()
    let floatingLyrics = LyricsPictureInPictureController()
#endif
    @ObservationIgnored private let catalog: MusicCatalogService
    @ObservationIgnored private let library: LibraryCollectionStore
    @ObservationIgnored private let prepareCatalogQueue: @Sendable ([MusicTrackSnapshot]) async -> [MusicTrackSnapshot]
    @ObservationIgnored private var modelContext: ModelContext?
    @ObservationIgnored private var externalCommitObservation: LibraryExternalCommitObservation?
    @ObservationIgnored private var projectionRefreshTask: Task<Void, Never>?
    @ObservationIgnored private weak var accountStore: MusicAccountStore?
#if os(iOS) || os(macOS)
    @ObservationIgnored private var systemMediaControls: SystemMediaControls?
#endif
    var routePlayer: AVPlayer { engine }
    private var timeObservers: [(AVPlayer, Any)] = []
#if os(iOS) || os(macOS)
    private var timeControlStatusObservations: [NSKeyValueObservation] = []
#endif
    private var endObserver: NSObjectProtocol?
    private var failedEndObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?
    private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private(set) var catalogQueueTask: Task<Void, Never>?
    @ObservationIgnored private var playbackIntent = PlaybackIntent()
    private var lyricsTask: Task<Void, Never>?
    private var qualitySwitchTask: Task<Void, Never>?
    @ObservationIgnored private(set) var autoplayTask: Task<Void, Never>?
    private var qualitySwitchToken: UUID?
    private var resolveGeneration = 0
    private var lyricsGeneration = 0
    private var autoplayGeneration = 0
    private var recentRecordedGeneration: Int?
    @ObservationIgnored private var materializationTask: Task<Void, Never>?
    @ObservationIgnored private var currentRecordingID: UUID?
    @ObservationIgnored private var recentWriteTask: Task<Void, Never>?
    @ObservationIgnored private var pendingRecentEvents: [RecentPlaybackEvent] = []
    @ObservationIgnored private var recentRetryAfter = Date.distantPast
    private struct RecentPlaybackEvent {
        let snapshot: MusicTrackSnapshot
        let recordingID: UUID?
        let reference: CatalogTrackReference
        let context: ModelContext
        let playedAt: Date
    }
    @ObservationIgnored private var activeResolutionPlan: PlaybackResolutionPlan?
    @ObservationIgnored private var activeAttempt: PlaybackResolutionPlan.Attempt?
    @ObservationIgnored private var resolvingAttempt: PlaybackResolutionPlan.Attempt?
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
    private enum AdvanceReason { case manual, natural, failure }
    private var waitingForAutoplay: AdvanceReason?
    private var priorityNextID: UUID?
    private var cycleHistory: [Track] = []
    private var failedTrackIDs: Set<UUID> = []
    @ObservationIgnored private let randomQueueOffset: (Int) -> Int

    var isUsingUnlock: Bool { activePlaybackRoute == .unlock }
    var isUsingYouTube: Bool { isUsingUnlock && activeAttempt?.unlockChannel == .youtube }

    init(catalog: MusicCatalogService, library: LibraryCollectionStore,
         prepareCatalogQueue: @escaping @Sendable ([MusicTrackSnapshot]) async -> [MusicTrackSnapshot] = { input in
             await Task.detached(priority: .userInitiated) { UnifiedCatalogIdentity.tracks(input) }.value
         }, randomQueueOffset: @escaping (Int) -> Int = { Int.random(in: 0..<$0) },
         playback: PlaybackDispatcher? = nil) {
        let playback = playback ?? PlaybackDispatcher()
        self.catalog = catalog
        self.library = library
        self.playback = playback
        self.prepareCatalogQueue = prepareCatalogQueue
        self.randomQueueOffset = randomQueueOffset
        let defaults = UserDefaults.standard
        if let rawQuality = defaults.object(forKey: Self.preferredQualityKey) as? NSNumber,
           let storedQuality = PlaybackQuality(rawValue: rawQuality.intValue) {
            preferredQuality = storedQuality
        }
        for playbackEngine in [engine, standbyEngine] {
            playbackEngine.actionAtItemEnd = .pause
            playbackEngine.volume = Float(volume)
            let observer = playbackEngine.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                queue: .main
            ) { [weak self, weak playbackEngine] _ in
                MainActor.assumeIsolated {
                    guard let self, self.playback.activeKind == .audioURL,
                          self.engine === playbackEngine, let currentItem = self.engine.currentItem else { return }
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
#if os(iOS)
                    self.floatingLyrics.synchronizePlayback(time: self.currentTime, duration: self.duration,
                                                           isPlaying: self.isPlaybackActive)
#endif
                    self.updateAutomix()
                }
            }
            timeObservers.append((playbackEngine, observer))
#if os(iOS) || os(macOS)
            let observation = playbackEngine.observe(
                \.timeControlStatus,
                options: [.new]
            ) { [weak self] player, change in
                let didStartPlaying = change.newValue == .playing
                let observedItemID = player.currentItem.map(ObjectIdentifier.init)
                Task { @MainActor [weak self] in
                    guard let self, self.playback.activeKind == .audioURL, self.engine === player else { return }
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
            timeControlStatusObservations.append(observation)
#endif
        }
#if os(iOS) || os(macOS)
        systemMediaControls = SystemMediaControls(player: self)
#endif
#if os(iOS)
        floatingLyrics.connect(to: self)
        audioEvents = IOSPlaybackAudioEvents(
            onInterruptionBegan: { [weak self] in self?.audioInterruptionBegan() },
            onInterruptionEnded: { [weak self] shouldResume in self?.audioInterruptionEnded(shouldResume: shouldResume) },
            onOutputDisconnected: { [weak self] in self?.pause() },
            onMediaServicesReset: { [weak self] in
                self?.pause()
                self?.playback.stop()
                self?.refreshSystemMediaControls()
            }
        )
#endif
        playback.onEvent = { [weak self] event in self?.handlePlaybackEngineEvent(event) }
    }

    func presentNowPlaying() {
        nowPlayingTransitionSourceID = nil
        nowPlayingTransitionTrackID = nil
        showNowPlaying = true
    }

    func presentNowPlaying(from sourceID: UUID) {
        nowPlayingTransitionSourceID = sourceID
        nowPlayingTransitionTrackID = currentTrack?.localID
        showNowPlaying = true
    }

    /// The source is scoped to this user action. A later unrelated play request
    /// cannot inherit it, and cancelling a catalogue request cancels presentation.
    func selectAndPresentNowPlaying(from sourceID: UUID, perform selection: () -> Void) {
        artworkSelectionSourceID = sourceID
        defer { artworkSelectionSourceID = nil }
        selection()
    }

    func dismissNowPlaying() {
        showNowPlaying = false
    }

    var upcoming: [Track] {
        let next = queueIndex + 1
        guard next < queue.count else { return [] }
        return Array(queue[next...])
    }

    var canPlayPreviousTrack: Bool {
        currentTrack != nil && !sessionPlaybackHistory.isEmpty
    }

    var canPlayNextTrack: Bool {
        guard let currentTrack else { return false }
        // Checking availability must not draw a random shuffle candidate.
        if queue.indices.contains(queueIndex + 1) { return true }
        if isAutoplayEnabled { return !autoplayQueue.isEmpty }
        guard repeatMode == .all else { return false }
        return !failedTrackIDs.contains(currentTrack.localID)
            || cycleHistory.contains { !failedTrackIDs.contains($0.localID) }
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
#if os(iOS)
        guard canShowNowPlayingLyrics else { return }
#endif
        nowPlayingPanel = nowPlayingPanel == .lyrics ? nil : .lyrics
    }

    func toggleNowPlayingQueue() {
#if os(iOS)
        isNowPlayingQueuePresented.toggle()
#else
        nowPlayingPanel = nowPlayingPanel == .queue ? nil : .queue
#endif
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
        cycleHistory.removeAll()
        invalidatePreparedTransition()
    }

    @discardableResult
    func beginPlaybackIntent() -> PlaybackIntent {
        stopAudition(resumeOriginal: false)
        waitingForAutoplay = nil
        cancelAutomix()
        catalogQueueTask?.cancel()
        catalogQueueTask = nil
        playbackIntent = PlaybackIntent()
        return playbackIntent
    }

    func isCurrentPlaybackIntent(_ intent: PlaybackIntent) -> Bool {
        playbackIntent == intent
    }

    private func acceptedPlaybackIntent(_ intent: PlaybackIntent?) -> PlaybackIntent? {
        guard let intent else { return beginPlaybackIntent() }
        guard isCurrentPlaybackIntent(intent) else { return nil }
        stopAudition(resumeOriginal: false)
        return intent
    }

    func setAutoplayEnabled(
        _ isEnabled: Bool,
        context: ModelContext,
        accounts: MusicAccountStore
    ) {
        guard isAutoplayEnabled != isEnabled else { return }
        isAutoplayEnabled = isEnabled
        useModelContext(context)
        accountStore = accounts

        if isEnabled {
            refreshAutoplayQueue()
        } else {
            cancelAutoplayLoad(clearQueue: true)
            if waitingForAutoplay != nil {
                waitingForAutoplay = nil
                isPlaying = false
            }
        }
        invalidatePreparedTransition()
    }

    func toggleAutomix() {
        isAutomixEnabled.toggle()
    }

    func retryAutoplay(context: ModelContext, accounts: MusicAccountStore) {
        guard isAutoplayEnabled else { return }
        useModelContext(context)
        accountStore = accounts
        refreshAutoplayQueue()
    }

    func playFromAutoplayQueue(_ track: Track, context: ModelContext) {
        let intent = beginPlaybackIntent()
        useModelContext(context)
        guard let selectedIndex = autoplayQueue.firstIndex(where: {
            $0.localID == track.localID
        }) else {
            play(track, context: context, originTitle: "自动连播", playbackIntent: intent)
            return
        }

        autoplayQueue = Array(autoplayQueue.dropFirst(selectedIndex + 1))
        queuePreferredSources = [:]
        queue = [track]
        queueIndex = 0
        queueOrigin = PlaybackQueueOrigin(title: "自动连播")
        transitionCurrentTrack(to: track)
        startPlayback()
        refillAutoplayIfNeeded()
    }

    func removeFromAutoplayQueue(_ track: Track) {
        autoplayQueue.removeAll { $0.localID == track.localID }
        invalidatePreparedTransition()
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
    /// `onPrepared` confirms the selected queue was committed, not that the
    /// stream has finished resolving or AVPlayer is ready to play.
    func playCatalog(
        _ selected: MusicTrackSnapshot,
        in snapshots: [MusicTrackSnapshot] = [],
        context: ModelContext,
        originRemotePlaylistID: String? = nil,
        originCatalogAlbumID: CatalogEntityID? = nil,
        originTitle: String? = nil,
        playbackIntent: PlaybackIntent? = nil,
        onPrepared: (@MainActor () -> Void)? = nil
    ) {
        guard let intent = acceptedPlaybackIntent(playbackIntent) else { return }
        catalogQueueTask?.cancel()
        playbackError = nil
        let presentationSourceID = artworkSelectionSourceID
        let input = snapshots.isEmpty ? [selected] : snapshots
        let sourceContext = PlaybackSourceContext.catalog(albumID: originCatalogAlbumID,
            playlistID: originRemotePlaylistID, trackSource: selected.source)
        let prepareCatalogQueue = prepareCatalogQueue
        catalogQueueTask = Task { [weak self] in
            var resolved = await prepareCatalogQueue(input)
            guard let self, !Task.isCancelled, isCurrentPlaybackIntent(intent) else { return }
            if let index = resolved.firstIndex(where: { $0.providerReferences.contains { $0.searchID == selected.id } }) {
                resolved[index] = UnifiedCatalogIdentity.tracks([selected, resolved[index]])[0]
            } else { resolved.insert(selected, at: 0) }
            var queue: [Track] = []
            for (index, snapshot) in resolved.enumerated() {
                if index.isMultiple(of: 16) { await Task.yield() }
                guard !Task.isCancelled, isCurrentPlaybackIntent(intent) else { return }
                queue.append(CatalogSearchImporter.transientTrack(from: snapshot))
            }
            // The preferred provider may differ from the clicked snapshot.
            guard let selectedIndex = resolved.firstIndex(where: {
                $0.providerReferences.contains { $0.searchID == selected.id }
            }) else { return }
            let track = queue[selectedIndex]
            catalogQueueTask = nil
            play(track, in: queue, context: context, originRemotePlaylistID: originRemotePlaylistID,
                 originCatalogAlbumID: originCatalogAlbumID, originTitle: originTitle, sourceContext: sourceContext,
                 playbackIntent: intent)
            guard isCurrentPlaybackIntent(intent) else { return }
            if let presentationSourceID { presentNowPlaying(from: presentationSourceID) }
            onPrepared?()
        }
    }

    func play(
        _ track: Track,
        in queue: [Track] = [],
        startingAt requestedIndex: Int? = nil,
        context: ModelContext,
        originPlaylist: LibraryPlaylistValue? = nil,
        originRemotePlaylistID: String? = nil,
        originAlbum: Album? = nil,
        originCatalogAlbumID: CatalogEntityID? = nil,
        originTitle: String? = nil,
        sourceContext: PlaybackSourceContext? = nil,
        preferredSource: CatalogSource? = nil,
        playbackIntent: PlaybackIntent? = nil
    ) {
        guard acceptedPlaybackIntent(playbackIntent) != nil else { return }
        catalogQueueTask?.cancel()
        catalogQueueTask = nil
        useModelContext(context)
        transitionCurrentTrack(to: track)
        cycleHistory = []
        failedTrackIDs = []
        priorityNextID = nil
        if let artworkSelectionSourceID { presentNowPlaying(from: artworkSelectionSourceID) }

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

        let selectedIndex = requestedIndex.flatMap { index in
            queue.indices.contains(index) && queue[index].localID == track.localID ? index : nil
        } ?? queue.firstIndex(where: { $0.localID == track.localID })
        if let selectedIndex {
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

    func playFromCurrentQueue(_ track: Track, at requestedIndex: Int? = nil, context: ModelContext) {
        let intent = beginPlaybackIntent()
        useModelContext(context)
        let selectedIndex = requestedIndex.flatMap { index in
            queue.indices.contains(index) && queue[index].localID == track.localID ? index : nil
        } ?? queue.indices.dropFirst(queueIndex + 1).first(where: { queue[$0].localID == track.localID })
            ?? queue.firstIndex(where: { $0.localID == track.localID })
        guard let index = selectedIndex else {
            play(track, context: context, playbackIntent: intent)
            return
        }
        transitionCurrentTrack(to: track)
        queueIndex = index
        startPlayback()
    }

    func playNext(_ track: Track, context: ModelContext, preferredSource: CatalogSource? = nil) {
        useModelContext(context)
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
        priorityNextID = track.localID
    }

    /// Queue edits never replace the playing item or disturb an active audition.
    func enqueue(_ tracks: [Track], next: Bool, context: ModelContext, preferredSource: CatalogSource? = nil) {
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        let normalized = tracks.map { track in
            snapshot.trackIDsBySourceIdentity[track.sourceIdentity].flatMap { snapshot.displayTrack(id: $0, reference: track.providerReference) } ?? track
        }
        var identities = Set<String>()
        let items = normalized.filter { identities.insert($0.libraryIdentity).inserted && $0.libraryIdentity != currentTrack?.libraryIdentity }
        let itemIdentities = Set(items.map(\.libraryIdentity))
        guard !items.isEmpty else { return }
        guard let currentTrack else {
            play(items[0], in: items, context: context, preferredSource: preferredSource)
            return
        }
        useModelContext(context)
        if !queue.indices.contains(queueIndex) || queue[queueIndex].localID != currentTrack.localID {
            queue = [currentTrack]; queueIndex = 0
        }
        let prefix = Array(queue.prefix(queueIndex + 1))
        let remaining = queue.dropFirst(queueIndex + 1).filter { !itemIdentities.contains($0.libraryIdentity) }
        queue = next ? prefix + items + remaining : prefix + remaining + items
        for track in items { queuePreferredSources[track.localID] = preferredSource }
        if next { priorityNextID = items[0].localID }
        else if let priorityNextID, items.contains(where: { $0.localID == priorityNextID }) { self.priorityNextID = nil }
    }

    func removeFromQueue(_ track: Track) {
        removeFromQueue(localID: track.localID)
    }

    /// A repeated recording is a distinct row in the queue.
    func removeFromQueue(_ track: Track, at index: Int) {
        guard index > queueIndex, queue.indices.contains(index), queue[index].localID == track.localID else { return }
        queue.remove(at: index)
        if upcoming.isEmpty { queueOrigin = nil }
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
        cancelAutomix()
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
        beginPlaybackIntent()
        resumeCurrentTrack()
    }

    private func resumeCurrentTrack() {
        // A terminal failure can leave an unusable AVPlayerItem attached.
        // Resolve a fresh stream when retrying instead of replaying that item.
        if (playback.activeKind == .appleMusic ? !playback.isPrepared : engine.currentItem == nil)
            || activeItemToken == nil || playbackError != nil {
            startPlayback()
        } else {
            if duration > 0, currentTime >= duration - 0.1 { seek(0) }
            isPlaying = true
            playEngine()
        }
    }

    func pause() {
        stopAudition(resumeOriginal: false)
#if os(iOS)
        interruptionResumeGeneration = nil
#endif
        guard currentTrack != nil, isPlaying else { return }
        waitingForAutoplay = nil
        cancelAutomix()
        playback.pause()
        isPlaying = false
    }

    func toggleAudition(_ track: Track, onError: ((String) -> Void)? = nil) {
        if audition.track?.sourceIdentity == track.sourceIdentity {
            stopAudition()
            return
        }
        if auditionResume == nil {
            let wasPlaying = isPlaying
            pause()
            auditionResume = (playbackIntent, wasPlaying)
        }
        audition.start(track, volume: volume, resolve: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.resolveAuditionURL(for: track)
        }, completion: { [weak self] error in
            self?.stopAudition()
            if let error { onError?(error) }
        })
    }

    func stopAudition(resumeOriginal: Bool = true) {
        guard let saved = auditionResume else { return }
        auditionResume = nil
        audition.stop()
        guard resumeOriginal, saved.wasPlaying, saved.intent == playbackIntent, currentTrack != nil else { return }
        // A paused load may still be resolving; let that same load finish.
        if isResolvingSource { isPlaying = true }
        else { resumeCurrentTrack() }
    }

    private func resolveAuditionURL(for track: Track) async throws -> URL {
        var plan = resolutionPlan(for: track)
        var lastError: Error = MusicServiceError.streamUnavailable
        while let step = plan.next() {
            try Task.checkCancellation()
            switch step {
            case .discover(let source):
                let candidates = await catalog.playbackCandidates(for: plan.recording, source: source)
                try Task.checkCancellation()
                plan.includeDiscovered(candidates)
            case .attempt(let attempt):
                do {
                    if attempt.route == .official,
                       let native = catalog.registry.nativePlaybackService(for: attempt.request.source) {
                        return try await native.previewURL(for: attempt.request)
                    }
                    let candidate = try await resolveCandidate(attempt.route, request: attempt.request,
                        fallbackQuery: attempt.query, cachedURL: attempt.cachedURL, unlockChannel: attempt.unlockChannel)
                    try Task.checkCancellation()
                    return candidate.url
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
        }
        throw lastError
    }

    func disableExperimentalPlayback(_ experiment: MusicExperiment) {
        // A prepared Automix item may also belong to the disabled channel.
        cancelAutomix()
        let attempts = [activeAttempt, resolvingAttempt].compactMap { $0 }
        let affected: Bool
        switch experiment {
        case .appleMusic:
            affected = playback.activeKind == .appleMusic || attempts.contains {
                $0.route == .official && $0.request.source == .appleMusic
            }
        case .youtubeMusic:
            affected = attempts.contains { $0.route == .unlock && $0.unlockChannel == .youtube }
        }
        guard affected else { return }
        beginPlaybackIntent()
        cancelQualitySwitch()
        resolveTask?.cancel()
        resolveTask = nil
        resolveGeneration += 1
        detachItemObservers()
        playback.stop()
        activeAttempt = nil
        resolvingAttempt = nil
        activeResolutionPlan = nil
        activePlaybackRoute = nil
        playbackProvenance = nil
        actualBitrate = nil
        activeStreamSize = nil
        isResolvingSource = false
        isPlaying = false
        refreshSystemMediaControls()
    }

    func restartCurrentTrack() {
        guard currentTrack != nil else { return }
        beginPlaybackIntent()
        guard (playback.activeKind == .appleMusic ? playback.isPrepared : engine.currentItem != nil),
              activeItemToken != nil else {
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
        beginPlaybackIntent()
        advanceToNextTrack(reason: .manual)
    }

    private func advanceToNextTrack(reason: AdvanceReason = .natural) {
        cancelAutomix()
        if reason == .natural, repeatMode == .one {
            seek(0)
            isPlaying = true
            playEngine()
            return
        }
        if let index = nextPendingIndex() {
            consumePendingTrack(at: index)
            startPlayback()
            refillAutoplayIfNeeded()
            return
        }
        if advanceToAutoplay() { return }
        if isAutoplayEnabled, isLoadingAutoplay {
            // Keep the intent alive while a finite recommendation request is
            // pending. Pause or any newer transport intent cancels this wait.
            waitingForAutoplay = reason
            playback.pause()
            detachItemObservers()
            isPlaying = true
            return
        }
        if !isAutoplayEnabled, repeatMode == .all, reason != .failure {
            let history = (cycleHistory + (currentTrack.map { [$0] } ?? []))
                .filter { !failedTrackIDs.contains($0.localID) }
            if !history.isEmpty {
                let index = isShuffled ? randomQueueOffset(history.count) : 0
                var nextCycle = history
                let first = nextCycle.remove(at: index)
                transitionCurrentTrack(to: first)
                cycleHistory = []
                queue = [first] + nextCycle
                queueIndex = 0
                startPlayback()
                return
            }
        }
        playback.pause()
        isPlaying = false
        waitingForAutoplay = nil
        refreshSystemMediaControls()
    }

    private func nextPendingIndex() -> Int? {
        let start = queueIndex + 1
        guard start < queue.count else { return nil }
        if let priorityNextID,
           let index = queue.indices.dropFirst(start).first(where: { queue[$0].localID == priorityNextID }) {
            return index
        }
        return isShuffled ? start + randomQueueOffset(queue.count - start) : start
    }

    private func consumePendingTrack(at index: Int) {
        let track = queue[index]
        if index != queueIndex + 1 {
            var reordered = queue
            reordered.remove(at: index)
            reordered.insert(track, at: queueIndex + 1)
            queue = reordered
        }
        priorityNextID = nil
        queueIndex += 1
        transitionCurrentTrack(to: track)
    }

    func previous() {
        beginPlaybackIntent()
        guard let previous = sessionPlaybackHistory.popLast()?.track else {
            restartCurrentTrack()
            return
        }
        if cycleHistory.last?.localID == previous.localID { cycleHistory.removeLast() }
        priorityNextID = currentTrack?.localID
        if queueIndex > 0, queue[queueIndex - 1].localID == previous.localID {
            queueIndex -= 1
        } else {
            queue.insert(previous, at: min(queueIndex, queue.count))
        }
        currentOccurrenceWasRequested = false
        transitionCurrentTrack(to: previous)
        startPlayback()
    }

    func seek(_ time: TimeInterval) {
        guard canSeek, time.isFinite else { return }
        cancelAutomix()
        let clamped = min(max(time, 0), duration)
        currentTime = clamped
        updateActiveLyricsLine(at: clamped)
        playback.seek(to: clamped)
        refreshSystemMediaControls()
        refreshLiveLyrics(force: true)
    }

    var canSeek: Bool {
        // A prepared Automix item is already seekable while iOS asynchronously
        // activates its audio session. A user seek must still cancel the fade.
        currentTrack != nil && playbackError == nil && !isResolvingSource && playback.isPrepared
            && duration.isFinite && duration > 0
    }

    var canFavoriteCurrentTrack: Bool {
        guard let currentTrack, let modelContext else { return false }
        guard let id = currentTrack.displayValue?.localID else { return true }
        return LibraryReadStore.shared(in: modelContext).snapshot.resolve(.track, id: id) != nil
    }

    func toggleCurrentTrackFavorite() {
        guard canFavoriteCurrentTrack, let currentTrack, let modelContext else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await library.toggleFavorite(currentTrack, in: modelContext)
                refreshSystemMediaControls()
            } catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "NowPlaying")
                    .error("Unable to save favorite: \(error.localizedDescription, privacy: .private)")
            }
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
        useModelContext(context)
#if os(iOS)
        Task { [weak self] in
            guard let self, modelContext === context else { return }
            await MiuluWidgetPublisher.shared.publishRecent(in: context, library: library)
        }
#endif
    }

    private func useModelContext(_ context: ModelContext) {
        LibraryPersistence.configure(context)
        guard modelContext !== context else { return }
        projectionRefreshTask?.cancel()
        modelContext = context
        externalCommitObservation = LibraryExternalCommitObservation(context: context) { [weak self, weak context] in
            guard let self, let context, self.modelContext === context else { return }
            self.refreshLibraryProjections(in: context)
        }
    }

    private func refreshLibraryProjections(in context: ModelContext) {
        projectionRefreshTask?.cancel()
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        projectionRefreshTask = Task { [weak self] in
            guard let self else { return }
            var seen = Set<ObjectIdentifier>()
            let tracks = (currentTrack.map { [$0] } ?? []) + queue + autoplayQueue + sessionPlaybackHistory.map(\.track)
            var budget = LibraryWorkBudget()
            do {
                for track in tracks where seen.insert(ObjectIdentifier(track)).inserted {
                    try await budget.checkpoint()
                    guard !Task.isCancelled, modelContext === context else { return }
                    guard let id = track.displayValue?.localID,
                          let value = snapshot.displayTrack(id: id, reference: track.providerReference) else { continue }
                    applyDisplayMetadata(value, to: track)
                    if currentTrack === track { currentRecordingID = value.displayValue?.localID }
                }
                refreshSystemMediaControls()
                refreshLiveLyrics(force: true)
            } catch is CancellationError { return }
            catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "PlaybackHistory")
                    .error("Unable to refresh playback metadata: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func applyDisplayMetadata(_ value: Track, to track: Track) {
        track.name = value.name
        track.artistNames = value.artistNames
        track.albumID = value.albumID
        track.albumName = value.albumName
        track.pictureID = value.pictureID
        track.duration = value.duration
        track.trackNumber = value.trackNumber
        track.discNumber = value.discNumber
        track.streamURL = value.streamURL
        track.genreName = value.genreName
        track.lyrics = value.lyrics
        track.translatedLyrics = value.translatedLyrics
        track.isInLibrary = value.isInLibrary
        track.addedAt = value.addedAt
        track.playCount = value.playCount
        track.album = value.album
        track.artists = value.artists
        track.displayValue = value.displayValue
        track.pendingCatalogSnapshotData = nil
        // Keep the occurrence's projected UUID/provider endpoint and the
        // AVPlayerItem. Only immutable snapshot metadata changes.
    }

    private func startPlayback() {
        guard let track = currentTrack else { return }
        cancelAutomix()
#if os(iOS)
        interruptionResumeGeneration = nil
        playbackStart.cancel()
#endif
        cancelQualitySwitch()
        resolveTask?.cancel()
        resolveGeneration += 1
        let generation = resolveGeneration
        currentRecordingID = track.displayValue?.localID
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
        playback.stop()
        detachItemObservers()
        refreshSystemMediaControls()

        let plan = resolutionPlan(for: track)
        activeAttempt = nil
        resolvingAttempt = nil
        activeResolutionPlan = nil
        resolveTask = Task { await resolveAndLoad(plan, generation: generation) }
        persistSelectedTrack(track, generation: generation)
    }

    private func recordRecentIfNeeded(_ track: Track, generation: Int) {
        failedTrackIDs.remove(track.localID)
        guard let modelContext else { return }
        if recentRecordedGeneration != generation {
            // Capture an actual audible occurrence before another selection can
            // replace its model. History must survive skipping while a writer
            // is busy; it must never restore that old selection on completion.
            pendingRecentEvents.append(RecentPlaybackEvent(
                snapshot: persistenceSnapshot(for: track), recordingID: track.displayValue?.localID,
                reference: track.providerReference, context: modelContext, playedAt: .now
            ))
            recentRecordedGeneration = generation
        }
        drainRecentEvents()
    }

    private func drainRecentEvents() {
        guard recentWriteTask == nil, !pendingRecentEvents.isEmpty, Date.now >= recentRetryAfter else { return }
        recentWriteTask = Task { [weak self] in
            guard let self else { return }
            defer { recentWriteTask = nil }
            while let event = pendingRecentEvents.first {
                do {
                    let recent = try await library.recordRecent(event.snapshot,
                        recordingID: event.recordingID, reference: event.reference,
                        in: event.context, playedAt: event.playedAt)
                    pendingRecentEvents.removeFirst()
#if os(iOS)
                    if modelContext === event.context {
                        let snapshot = LibraryReadStore.shared(in: event.context).snapshot
                        MiuluWidgetPublisher.shared.publishRecent(recent.orderedEntries(in: snapshot).prefix(8).compactMap { $0.resolvedTrack(in: snapshot) })
                    }
#endif
                } catch is LibraryCommittedWriteError {
                    // Disk already contains this listen. The write gate owns
                    // its pending snapshot recovery; replaying the command
                    // after that recovery would count the occurrence twice.
                    pendingRecentEvents.removeFirst()
                    continue
                } catch LibraryCollectionStore.CollectionError.missingTrack {
                    // A deliberate deletion wins over an already queued listen.
                    // It must neither resurrect that identity nor block later events.
                    pendingRecentEvents.removeFirst()
                    continue
                } catch {
                    // A later playback signal retries the same event, without
                    // counting it twice or spinning on every 50 ms time tick.
                    recentRetryAfter = .now.addingTimeInterval(2)
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "PlaybackHistory")
                        .error("Unable to save playback history: \(error.localizedDescription, privacy: .private)")
                    return
                }
            }
        }
    }

    private func persistenceSnapshot(for track: Track) -> MusicTrackSnapshot {
        if let data = track.pendingCatalogSnapshotData,
           let snapshot = try? JSONDecoder().decode(MusicTrackSnapshot.self, from: data) { return snapshot }
        let metadata = UnifiedRecordingStore.snapshot(track)
        var snapshot = MusicTrackSnapshot(source: track.source, catalogID: track.providerID,
            playbackID: track.playbackID, providerType: track.providerType, title: metadata.title,
            artists: metadata.artists, album: metadata.album, pictureID: metadata.pictureID,
            lyricID: track.lyricID, duration: track.duration,
            artistSnapshots: metadata.artistSnapshots.allSatisfy { $0.source == track.source } ? metadata.artistSnapshots : nil,
            albumSnapshot: metadata.albumSnapshot.flatMap { $0.source == track.source ? $0 : nil })
        snapshot.alternateProviders = metadata.providerReferences
        snapshot.hasPrimaryProvider = metadata.hasPrimaryProvider
        return snapshot
    }

    private func persistSelectedTrack(_ track: Track, generation: Int) {
        materializationTask?.cancel()
        guard track.displayValue == nil, let context = modelContext else { return }
        let intent = playbackIntent
        let snapshot = persistenceSnapshot(for: track)
        materializationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let recordingID = try await library.retainTrack(snapshot, in: context, isCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.modelContext === context && generation == self.resolveGeneration
                        && self.isCurrentPlaybackIntent(intent) && self.currentTrack === track
                })
                guard !Task.isCancelled, modelContext === context, generation == resolveGeneration,
                      isCurrentPlaybackIntent(intent), currentTrack === track, let recordingID else { return }
                let read = LibraryReadStore.shared(in: context).snapshot
                guard let value = read.displayTrack(id: recordingID, reference: track.providerReference) else { return }
                applyDisplayMetadata(value, to: track)
                currentRecordingID = value.displayValue?.localID
                refreshSystemMediaControls()
            } catch is CancellationError { return }
            catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "PlaybackHistory")
                    .error("Unable to retain selected recording: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    @discardableResult
    private func persistDiscoveredReferences(_ references: [CatalogTrackReference], generation: Int) -> Task<Void, Never>? {
        guard !references.isEmpty, let context = modelContext, let track = currentTrack else { return nil }
        let intent = playbackIntent
        let endpoint = track.providerReference
        let preparation = materializationTask
        return Task { [weak self] in
            await preparation?.value
            guard let self, let id = currentRecordingID else { return }
            do {
                try await library.linkProviderReferences(references, recordingID: id, in: context, isCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.modelContext === context && generation == self.resolveGeneration
                        && self.isCurrentPlaybackIntent(intent) && self.currentTrack === track
                        && track.providerReference == endpoint
                })
            } catch is CancellationError { return }
            catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "Miulu", category: "PlaybackHistory")
                    .error("Unable to retain discovered providers: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

#if MIULU_PLAYBACK_INTENT_TEST || MIULU_PLAYBACK_DEVICE_TEST
    // Exercise the production confirmation/queue paths without an external
    // streaming server or system audio session in the command-line fixture.
    func confirmPlaybackForTesting() {
        if let currentTrack { recordRecentIfNeeded(currentTrack, generation: resolveGeneration) }
    }

    func waitForPersistenceForTesting() async {
        await materializationTask?.value
        await recentWriteTask?.value
        await projectionRefreshTask?.value
    }

    func waitForResolutionForTesting() async { await resolveTask?.value }

    func retainDiscoveredReferencesForTesting(_ references: [CatalogTrackReference]) -> Task<Void, Never>? {
        persistDiscoveredReferences(references, generation: resolveGeneration)
    }

    var resolutionGenerationForTesting: Int { resolveGeneration }
    var isAutomixPreparedForTesting: Bool { preparedTransition != nil }
    var isMixingForTesting: Bool { mixDuration != nil }
#endif

    private func refreshAutoplayQueueIfEnabled() {
        guard isAutoplayEnabled else { return }
        refreshAutoplayQueue()
    }

    private func refillAutoplayIfNeeded() {
        guard isAutoplayEnabled, !isLoadingAutoplay,
              upcoming.count + autoplayQueue.count < 5 else { return }
        refreshAutoplayQueue(clearExisting: false)
    }

    private func refreshAutoplayQueue(clearExisting: Bool = true) {
        autoplayTask?.cancel()
        autoplayGeneration &+= 1
        let generation = autoplayGeneration
        if clearExisting { autoplayQueue = [] }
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
                + autoplayQueue.map(\.sourceIdentity)
                + sessionPlaybackHistory.map { $0.track.sourceIdentity }
                + [seedIdentity]
        )

        autoplayTask = Task { [weak self] in
            guard let self else { return }
            defer {
                // Every exit, including cancellation and a changed seed, ends
                // this request's loading state without clearing a newer owner.
                if generation == autoplayGeneration {
                    isLoadingAutoplay = false
                    autoplayTask = nil
                    if !Task.isCancelled, isAutoplayEnabled,
                       currentTrack?.sourceIdentity != seedIdentity {
                        refreshAutoplayQueue(clearExisting: false)
                    } else if let reason = waitingForAutoplay, !Task.isCancelled {
                        waitingForAutoplay = nil
                        advanceToNextTrack(reason: reason)
                    }
                }
            }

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
                    recommendations = try await localAutoplayCandidates(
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

                autoplayQueue += Array(recommendations.prefix(max(0, 24 - autoplayQueue.count)))
                invalidatePreparedTransition()
                autoplayErrorMessage = autoplayQueue.isEmpty
                    ? providerErrorMessage
                    : nil
            } catch is CancellationError {
                return
            } catch {
                guard generation == autoplayGeneration else { return }
                autoplayErrorMessage = error.localizedDescription
            }
        }
    }

    private func localAutoplayCandidates(
        for seedTrack: Track,
        excluding excludedIdentities: Set<String>,
        in context: ModelContext
    ) async throws -> [Track] {
        let snapshot = LibraryReadStore.shared(in: context).snapshot
        let seedArtists = seedTrack.artistNames
        let seedGenre = seedTrack.genreName
        let ranking = Task.detached(priority: .utility) {
            let newest = snapshot.tracks.sorted {
                $0.addedAt == $1.addedAt ? $0.localID.uuidString < $1.localID.uuidString : $0.addedAt > $1.addedAt
            }.prefix(200)
            let candidates = try newest.filter(\.isInLibrary).map { value in
                LocalAutoplayCandidate(id: value.localID, artists: value.artistNames, genre: value.genreName,
                    addedAt: value.addedAt, providerReferencesData: try JSONEncoder().encode(value.providerReferences))
            }
            return try LocalAutoplayRanking.orderedIDs(candidates, seedArtists: seedArtists,
                                                       seedGenre: seedGenre, excluding: excludedIdentities)
        }
        let ids = try await withTaskCancellationHandler {
            try await ranking.value
        } onCancel: { ranking.cancel() }
        try Task.checkCancellation()
        let current = LibraryReadStore.shared(in: context).snapshot
        var selected: [Track] = []
        var budget = LibraryWorkBudget()
        for id in ids {
            guard let resolved = current.resolve(.track, id: id), current.tracksByID[resolved]?.isInLibrary == true,
                  let track = current.displayTrack(id: resolved) else { continue }
            if !excludedIdentities.contains(track.sourceIdentity) { selected.append(track) }
            if selected.count == 24 { break }
            try await budget.checkpoint()
        }
        return selected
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
        guard isAutoplayEnabled, !autoplayQueue.isEmpty else {
            return false
        }
        queue += autoplayQueue
        autoplayQueue = []
        queueOrigin = PlaybackQueueOrigin(title: "自动连播")
        guard let index = nextPendingIndex() else { return false }
        consumePendingTrack(at: index)
        startPlayback()
        refillAutoplayIfNeeded()
        return true
    }

    private func resolutionPlan(for track: Track) -> PlaybackResolutionPlan {
        PlaybackResolutionPlan(
            recording: UnifiedRecordingStore.snapshot(track),
            officialSources: catalog.registry.catalogSources.filter {
                catalog.registry.supportsOfficialPlayback(for: $0)
            },
            cachedURL: track.source == .mock ? track.streamURL.flatMap(URL.init(string:)) : nil,
            preferredSource: queuePreferredSources[track.localID],
            availableSources: catalog.registry.catalogSources,
            unlockChannels: UnlockChannelStore.shared.enabledChannels
        )
    }

    /// Preloading never consumes the queue. Transport/queue changes invalidate
    /// its token so a late provider response cannot take over a newer choice.
    private func invalidatePreparedTransition() {
        mixPreparationTask?.cancel()
        mixPreparationTask = nil
        mixPreparationToken = nil
        mixAttemptedGeneration = nil
        preparedTransition = nil
        if mixDuration == nil {
            standbyEngine.cancelPendingPrerolls()
            standbyEngine.pause()
            standbyEngine.replaceCurrentItem(with: nil)
        }
    }

    private func cancelAutomix() {
        mixDuration = nil
        mixProgress = 0
        invalidatePreparedTransition()
        applyAutomixVolumes()
    }

    private func applyAutomixVolumes() {
        let level = Float(min(max(volume, 0), 1))
        if mixDuration != nil {
            // Equal-power curves avoid a volume dip at the midpoint.
            engine.volume = level * Float(sin(mixProgress * .pi / 2))
            standbyEngine.volume = level * Float(cos(mixProgress * .pi / 2))
        } else {
            engine.volume = level
            standbyEngine.volume = 0
        }
    }

    private func updateAutomix() {
        if let mixDuration {
            if engine.isExternalPlaybackActive || standbyEngine.isExternalPlaybackActive {
                cancelAutomix()
                return
            }
            // Audio time, rather than a wall-clock timer: buffering or a
            // delayed iOS session activation must not fade the old song early.
            if engine.timeControlStatus == .playing, currentTime.isFinite {
                mixProgress = min(max(currentTime / mixDuration, 0), 1)
                applyAutomixVolumes()
                if mixProgress >= 1 { cancelAutomix() }
            }
            return
        }
        guard playback.activeKind == .audioURL, isAutomixEnabled, isPlaying, !isResolving, !isSwitchingQuality,
              catalogQueueTask == nil, repeatMode != .one,
              engine.timeControlStatus == .playing,
              !engine.isExternalPlaybackActive,
              duration.isFinite, duration > 1 else { return }
        let remaining = duration - currentTime
        if remaining > 0, remaining <= 20, mixAttemptedGeneration != resolveGeneration {
            prepareAutomix()
        }
        guard remaining > 0, let prepared = preparedTransition,
              prepared.item.status == .readyToPlay else { return }
        let measuredDuration = prepared.item.duration.seconds
        let incomingDuration = measuredDuration.isFinite && measuredDuration > 0
            ? measuredDuration : prepared.track.displayDuration
        let overlap = min(5, duration / 4, incomingDuration > 0 ? incomingDuration / 4 : 5)
        guard remaining <= overlap else { return }
        beginAutomix(prepared, duration: remaining)
    }

    private func prepareAutomix() {
        mixAttemptedGeneration = resolveGeneration
        let target: (Track, MixOrigin)
        if let index = nextPendingIndex() {
            target = (queue[index], .pending)
        } else if isAutoplayEnabled, !autoplayQueue.isEmpty {
            let index = isShuffled ? randomQueueOffset(autoplayQueue.count) : 0
            target = (autoplayQueue[index], .autoplay)
        } else if !isAutoplayEnabled, repeatMode == .all {
            let history = (cycleHistory + (currentTrack.map { [$0] } ?? []))
                .filter { !failedTrackIDs.contains($0.localID) }
            guard !history.isEmpty else { return }
            target = (history[isShuffled ? randomQueueOffset(history.count) : 0], .cycle)
        } else { return }
        guard target.0.localID != currentTrack?.localID else { return }
        let token = UUID()
        mixPreparationToken = token
        let standby = standbyEngine
        var plan = resolutionPlan(for: target.0)
        mixPreparationTask = Task { [weak self] in
            guard let self else { return }
            while let step = plan.next() {
                guard !Task.isCancelled, mixPreparationToken == token else { return }
                switch step {
                case .discover(let source):
                    let candidates = await catalog.playbackCandidates(for: plan.recording, source: source)
                    guard !Task.isCancelled, mixPreparationToken == token else { return }
                    plan = await Task.detached(priority: .utility) { [plan] in
                        var result = plan
                        result.includeDiscovered(candidates)
                        return result
                    }.value
                case .attempt(let attempt):
                    // Crossing into MusicKit is a normal handoff, never an AVPlayer overlap.
                    if attempt.route == .official, catalog.registry.nativePlaybackService(for: attempt.request.source) != nil {
                        return
                    }
                    do {
                        let candidate = try await resolveCandidate(attempt.route, request: attempt.request,
                            fallbackQuery: attempt.query, cachedURL: attempt.cachedURL,
                            unlockChannel: attempt.unlockChannel)
                        try Task.checkCancellation()
                        guard mixPreparationToken == token else { return }
                        let asset = AVURLAsset(url: candidate.url)
                        guard try await asset.load(.isPlayable) else { continue }
                        guard !Task.isCancelled, mixPreparationToken == token else { return }
                        let item = AVPlayerItem(asset: asset)
                        standby.volume = 0
                        standby.replaceCurrentItem(with: item)
                        let deadline = ContinuousClock.now + .seconds(10)
                        while item.status == .unknown, ContinuousClock.now < deadline {
                            try await Task.sleep(for: .milliseconds(50))
                            guard mixPreparationToken == token else { return }
                        }
                        guard item.status == .readyToPlay else { continue }
                        let prepared = PreparedTransition(track: target.0, origin: target.1,
                            item: item, candidate: candidate, attempt: attempt, remainingPlan: plan)
                        standby.preroll(atRate: 1) { [weak self] finished in
                            Task { @MainActor [weak self] in
                                guard let self, self.mixPreparationToken == token,
                                      standby.currentItem === item, finished else { return }
                                self.preparedTransition = prepared
                                self.updateAutomix()
                            }
                        }
                        return
                    } catch is CancellationError { return }
                    catch { continue }
                }
            }
            // A failed speculative load does not fail the audible song. The
            // ordinary finite fallback chain still runs when this song ends.
            guard mixPreparationToken == token else { return }
            standby.replaceCurrentItem(with: nil)
        }
    }

    private func beginAutomix(_ prepared: PreparedTransition, duration: TimeInterval) {
        if prepared.candidate.route == .unlock {
            guard UnlockChannelStore.shared.enabledChannels.contains(prepared.attempt.unlockChannel),
                  prepared.candidate.healthRevision == UnlockChannelStore.shared.revision(for: prepared.attempt.unlockChannel)
            else { invalidatePreparedTransition(); return }
            if let revision = prepared.candidate.healthRevision {
                UnlockChannelStore.shared.recordAudioSuccess(for: prepared.attempt.unlockChannel, revision: revision)
            }
        }
        // Protect the prepared item while queue mutations invalidate the
        // speculative request. From here the spare player is the outgoing one.
        mixDuration = duration
        mixProgress = 0
        mixPreparationToken = nil
        preparedTransition = nil
        switch prepared.origin {
        case .pending:
            guard let index = queue.indices.dropFirst(queueIndex + 1).first(where: {
                queue[$0].localID == prepared.track.localID
            }) else { cancelAutomix(); return }
            consumePendingTrack(at: index)
        case .autoplay:
            guard autoplayQueue.contains(where: { $0.localID == prepared.track.localID }) else { cancelAutomix(); return }
            queue += autoplayQueue
            autoplayQueue = []
            queueOrigin = PlaybackQueueOrigin(title: "自动连播")
            guard let index = queue.indices.dropFirst(queueIndex + 1).first(where: {
                queue[$0].localID == prepared.track.localID
            }) else { cancelAutomix(); return }
            consumePendingTrack(at: index)
        case .cycle:
            let history = (cycleHistory + (currentTrack.map { [$0] } ?? []))
                .filter { !failedTrackIDs.contains($0.localID) }
            transitionCurrentTrack(to: prepared.track)
            cycleHistory = []
            queue = [prepared.track] + history.filter { $0.localID != prepared.track.localID }
            queueIndex = 0
        }
        cancelQualitySwitch()
        resolveTask?.cancel()
        resolveGeneration += 1
        detachItemObservers()
        playback.audio.swapForAutomix()
        currentOccurrenceWasRequested = true
        currentRecordingID = prepared.track.displayValue?.localID
        currentTime = 0
        itemDuration = prepared.item.duration.seconds.isFinite
            ? prepared.item.duration.seconds : prepared.track.displayDuration
        isResolvingSource = false
        playbackError = nil
        playbackProvenance = prepared.candidate.provenance
        beginLyricsLoad(for: prepared.track, context: modelContext)
        let attempt = prepared.attempt
        _ = attach(prepared.item, request: attempt.request, fallbackQuery: attempt.query,
            cachedURL: attempt.cachedURL, remainingRoutes: prepared.remainingPlan,
            provenance: prepared.candidate.provenance, route: prepared.candidate.route,
            unlockChannel: attempt.unlockChannel, actualBitrate: prepared.candidate.actualBitrate,
            streamSize: prepared.candidate.streamSize, fallbackResumeTime: nil,
            terminalError: nil, generation: resolveGeneration)
        persistDiscoveredReferences(prepared.remainingPlan.discoveredReferences, generation: resolveGeneration)
        persistSelectedTrack(prepared.track, generation: resolveGeneration)
        applyAutomixVolumes()
        playEngine()
        refillAutoplayIfNeeded()
        refreshSystemMediaControls()
    }

    /// Resolve only when a song menu opens. Reuses the playback cache without
    /// changing the playing song, lyric position, or playback lyric document.
    func lyricsForSharing(_ track: Track) async -> LyricsDocument? {
        if currentTrack?.libraryIdentity == track.libraryIdentity,
           lyricsTrackID == currentTrack?.localID, let lyricsDocument {
            return lyricsDocument.shareLines.isEmpty ? nil : lyricsDocument
        }
        let request = CatalogLyricsRequest(track)
        let fallback = SourceLyrics(original: track.lyrics, translated: track.translatedLyrics,
            provenance: SourceLyricsProvenance(rawValue: track.lyricsProvenance ?? "") ?? .official)
        do {
            if let cached = try await LyricsContentCache.shared.cached(for: request, fallback: fallback),
               !cached.document.shareLines.isEmpty { return cached.document }
            guard track.source != .mock else { return nil }
            let catalog = catalog
            let fetched = try await LyricsContentCache.shared.load(for: request) {
                try await catalog.lyrics(for: $0)
            }
            guard let document = fetched?.document, !document.shareLines.isEmpty else { return nil }
            return document
        } catch { return nil }
    }

    private func beginLyricsLoad(for track: Track, context _: ModelContext?) {
        lyricsTask?.cancel()
        lyricsTask = nil
        lyricsGeneration += 1
        let generation = lyricsGeneration
        let trackLocalID = track.localID
        lyricsTrackID = trackLocalID
        activeLyricsLineID = nil
        lyricsDocument = nil
        lyricsState = track.source == .mock ? .idle : .loading

        let request = CatalogLyricsRequest(track)
        let fallback = SourceLyrics(original: track.lyrics, translated: track.translatedLyrics,
            provenance: SourceLyricsProvenance(rawValue: track.lyricsProvenance ?? "") ?? .official)
        let catalog = catalog
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            var hasCachedLyrics = false
            do {
                // Both persistent lookup and parsing run on the cache actor.
                let cached = try await LyricsContentCache.shared.cached(
                    for: request, fallback: fallback)
                try Task.checkCancellation()
                guard generation == lyricsGeneration, currentTrack?.localID == trackLocalID else { return }
                if let cached {
                    hasCachedLyrics = true
                    lyricsDocument = cached.document
                    lyricsState = .loaded
                    updateActiveLyricsLine(at: currentTime)
                }
                if track.source == .mock || cached?.isFresh() == true {
                    lyricsState = hasCachedLyrics ? .loaded : .unavailable
                    lyricsTask = nil
                    return
                }
                let fetched = try await LyricsContentCache.shared.load(for: request) { request in
                    try await catalog.lyrics(for: request)
                }
                try Task.checkCancellation()
                guard generation == lyricsGeneration, currentTrack?.localID == trackLocalID else { return }
                guard let fetched else {
                    lyricsState = hasCachedLyrics ? .loaded : .unavailable
                    lyricsTask = nil
                    return
                }
                lyricsDocument = fetched.document
                lyricsState = .loaded
                updateActiveLyricsLine(at: currentTime)
                // The dedicated cache owns downloaded copies. Keep embedded
                // user lyrics intact, and don't turn a disposable Track into
                // a second cache that survives Settings > Clear Cache.
                lyricsTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard generation == lyricsGeneration, currentTrack?.localID == trackLocalID else { return }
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
                persistDiscoveredReferences(plan.discoveredReferences, generation: generation)
            case .attempt(let attempt):
                resolvingAttempt = attempt
                defer { if generation == resolveGeneration { resolvingAttempt = nil } }
                do {
                    if attempt.route == .official, attempt.request.source == .appleMusic,
                       let service = catalog.registry.nativePlaybackService(for: attempt.request.source) {
                        let id = try await service.nativePlaybackID(for: attempt.request)
                        guard !Task.isCancelled, generation == resolveGeneration else { return }
                        try await playback.prepare(.appleMusic(songID: id))
                        guard !Task.isCancelled, generation == resolveGeneration else { return }
                        detachItemObservers()
                        activeItemToken = UUID()
                        activeAttempt = attempt
                        activeResolutionPlan = plan
                        isResolvingSource = false
                        playbackProvenance = attempt.request.source.displayName
                        activePlaybackRoute = .official
                        actualBitrate = nil
                        activeStreamSize = nil
                        if let resumeTime { playback.seek(to: resumeTime.seconds) }
                        if isPlaying { playEngine() }
                        refreshSystemMediaControls()
                        return
                    }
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
            reason: .sourcesExhausted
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
        playback.activateAudioPlayer()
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
                      itemToken == self.activeItemToken,
                      self.isPlaying,
                      self.catalogQueueTask == nil
                else { return }
                // An old item ending is not a new user choice. It must not
                // cancel a newer album/playlist still being prepared.
                self.advanceToNextTrack()
            }
        }
        failedEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let errorMessage = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                as? Error)?.localizedDescription
            MainActor.assumeIsolated {
                self?.handleItemPlaybackFailure(
                    errorMessage: errorMessage,
                    request: request,
                    fallbackQuery: fallbackQuery,
                    cachedURL: cachedURL,
                    remainingRoutes: remainingRoutes,
                    resumeTime: fallbackResumeTime,
                    provenance: provenance,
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
                    terminalError: terminalError,
                    generation: generation,
                    itemToken: itemToken
                )
            }
        }
#if os(iOS) || os(macOS)
        if let track = currentTrack { systemMediaControls?.prepare(item, for: track) }
#endif
        if engine.currentItem !== item { engine.replaceCurrentItem(with: item) }
        applyAutomixVolumes()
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
        terminalError: String?,
        generation: Int,
        itemToken: UUID
    ) {
        guard generation == resolveGeneration,
              itemToken == activeItemToken
        else { return }

        cancelAutomix()
        let failureSeconds = playback.activeKind == .appleMusic ? currentTime : engine.currentTime().seconds
        let effectiveResumeTime = failureSeconds.isFinite && failureSeconds > 0
            ? CMTime(seconds: failureSeconds, preferredTimescale: 600)
            : resumeTime
        cancelQualitySwitch()

        guard remainingRoutes.hasRemainingSteps else {
            finishTerminalPlaybackFailure(
                errorMessage: errorMessage
                    ?? terminalError
                    ?? "\(provenance)播放失败",
                reason: .sourcesExhausted
            )
            return
        }
        isResolvingSource = true
        playbackError = nil
        playback.stop()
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
        reason: PlaybackFailurePolicy.Reason
    ) {
        cancelAutomix()
        let shouldAutoAdvance = PlaybackFailurePolicy.shouldAutoAdvance(isPlaying: isPlaying, reason: reason)
        playbackError = errorMessage
        isResolvingSource = false
        isPlaying = false
        playback.pause()
        detachItemObservers()
        activePlaybackRoute = nil
        actualBitrate = nil
        activeStreamSize = nil

        guard shouldAutoAdvance else { return }
        advanceAfterPlaybackFailure()
    }

    private func advanceAfterPlaybackFailure() {
        if let currentTrack { failedTrackIDs.insert(currentTrack.localID) }
        advanceToNextTrack(reason: .failure)
    }

    private func transitionCurrentTrack(to track: Track) {
        if currentTrack?.localID == track.localID {
            if currentTrack !== track {
                currentTrack = track
            }
            return
        }
        if let outgoingTrack = currentTrack, currentOccurrenceWasRequested {
            cycleHistory.append(outgoingTrack)
            sessionPlaybackHistory.append(
                SessionPlaybackHistoryEvent(track: outgoingTrack)
            )
        }
        currentTime = 0
        currentTrack = track
        currentOccurrenceWasRequested = false
    }

    private func playEngine() {
        if playback.activeKind == .appleMusic {
            guard currentTrack != nil, playback.isPrepared else { return }
            currentOccurrenceWasRequested = true
            playback.play()
            return
        }
        guard currentTrack != nil, let item = engine.currentItem else { return }
        currentOccurrenceWasRequested = true
#if os(iOS)
        let generation = resolveGeneration
        playbackStart.start {
            try await IOSAudioSessionActivation.shared.activate()
        } isCurrent: { [weak self] in
            guard let self else { return false }
            return self.isPlaying && self.resolveGeneration == generation
                && self.playback.activeKind == .audioURL && self.engine.currentItem === item
        } play: { [weak self] in
            self?.playback.play()
        } failed: { [weak self] error in
            // Device/session failures are not source failures. Keep the song
            // selected for retry instead of exhausting sources or auto-skipping.
            self?.finishTerminalPlaybackFailure(errorMessage: error.localizedDescription, reason: .audioSession)
        }
#else
        playback.play()
#endif
    }

    private func handlePlaybackEngineEvent(_ event: PlaybackEngineEvent) {
        guard playback.activeKind == .appleMusic, activeItemToken != nil else { return }
        switch event {
        case .progress(let time, let duration, let playing):
            engineIsPlaying = playing
            if time.isFinite {
                currentTime = max(time, 0)
                updateActiveLyricsLine(at: currentTime)
            }
            if duration.isFinite, duration > 0 { itemDuration = duration }
            if playing, isPlaying, let track = currentTrack {
                recordRecentIfNeeded(track, generation: resolveGeneration)
            }
#if os(iOS)
            floatingLyrics.synchronizePlayback(time: currentTime, duration: self.duration,
                                               isPlaying: isPlaybackActive)
#endif
            refreshSystemMediaControls()
        case .ended:
            engineIsPlaying = false
            guard isPlaying, catalogQueueTask == nil else { return }
            advanceToNextTrack()
        case .pausedExternally:
            pause()
        case .failed(let message):
            guard let attempt = activeAttempt, let remaining = activeResolutionPlan,
                  let token = activeItemToken else { return }
            handleItemPlaybackFailure(errorMessage: message, request: attempt.request,
                fallbackQuery: attempt.query, cachedURL: attempt.cachedURL,
                remainingRoutes: remaining, resumeTime: nil,
                provenance: playbackProvenance ?? "Apple Music", terminalError: nil,
                generation: resolveGeneration, itemToken: token)
        }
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
            floatingLyrics.update(nil)
            MiuluWidgetPublisher.shared.stopLyricsPlayback()
            return
        }
        let document = lyricsTrackID == track.localID ? lyricsDocument : nil
        // Home Screen widgets follow playback even when the optional Lock
        // Screen / Dynamic Island lyrics activity is switched off.
        MiuluWidgetPublisher.shared.publishLyrics(track: track, document: document, documentRevision: widgetLyricsRevision,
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
        floatingLyrics.update(snapshot, time: currentTime, duration: duration,
                              isPlaying: isPlaybackActive, force: force)
#endif
    }

#if os(iOS)
    private func audioInterruptionBegan() {
        let pendingResume = (isPlaying || auditionResume?.wasPlaying == true) ? resolveGeneration : nil
        pause()
        interruptionResumeGeneration = pendingResume
    }

    private func audioInterruptionEnded(shouldResume: Bool) {
        let pendingResume = interruptionResumeGeneration
        interruptionResumeGeneration = nil
        guard shouldResume, pendingResume == resolveGeneration, pendingResume != nil else { return }
        resumeCurrentTrack()
    }

    func playWidget(itemID: String, context: ModelContext, playbackIntent: PlaybackIntent? = nil) async throws {
        try Task.checkCancellation()
        guard let intent = acceptedPlaybackIntent(playbackIntent) else { throw CancellationError() }
        let tracks = try await MiuluWidgetPublisher.shared.tracksForPlayback(
            itemID: itemID, library: library, catalog: catalog, registry: catalog.registry, in: context
        )
        try Task.checkCancellation()
        guard isCurrentPlaybackIntent(intent) else { throw CancellationError() }
        guard let first = tracks.first else { return }
        play(first, in: tracks, context: context, originTitle: "小组件", playbackIntent: intent)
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
