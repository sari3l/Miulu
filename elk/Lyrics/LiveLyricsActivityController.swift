#if os(iOS)
import ActivityKit
import Observation
import OSLog

/// Serializes ActivityKit operations. A late update cannot revive an activity
/// after its setting was switched off or overwrite a newer song/seek.
@Observable @MainActor
final class LiveLyricsActivityController {
    static let preferenceKey = "player.liveLyricsEnabled"
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: preferenceKey)
    private(set) var isAuthorized = ActivityAuthorizationInfo().areActivitiesEnabled
    private(set) var errorMessage: String?
    @ObservationIgnored private var snapshot: LiveLyricsSnapshot?
    @ObservationIgnored private var isForeground = false
    @ObservationIgnored private var activity: Activity<LyricsActivityAttributes>?
    @ObservationIgnored private var dismissedTrackID: String?
    @ObservationIgnored private var failedTrackID: String?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var published: LiveLyricsSnapshot?
    @ObservationIgnored private var needsForcedUpdate = false
    @ObservationIgnored private var artworkReference: String?
    @ObservationIgnored private var requestedArtworkReference: String?
    @ObservationIgnored private var artworkFileName: String?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?

    init() {
        authorizationTask = Task { [weak self] in
            for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates {
                guard !Task.isCancelled, let self else { return }
                self.isAuthorized = enabled
                self.reconcile()
            }
        }
        // Playback is not restored on process launch. Remove an orphan left by
        // a previous process instead of showing lyrics for audio that stopped.
        reconcile()
    }

    deinit {
        operation?.cancel()
        authorizationTask?.cancel()
        stateTask?.cancel()
        artworkTask?.cancel()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
        dismissedTrackID = nil
        failedTrackID = nil
        errorMessage = nil
        reconcile()
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        if foreground {
            isAuthorized = ActivityAuthorizationInfo().areActivitiesEnabled
            failedTrackID = nil
        }
        reconcile()
    }

    func update(_ snapshot: LiveLyricsSnapshot?, artworkReference: String? = nil, force: Bool = false) {
        self.snapshot = snapshot
        self.artworkReference = artworkReference
        needsForcedUpdate = needsForcedUpdate || force
        reconcile()
    }

    private func reconcile() {
        prepareArtworkIfNeeded()
        revision &+= 1
        guard operation == nil else { return }
        operation = Task { [weak self] in
            guard let self else { return }
            var processed = -1
            while !Task.isCancelled, processed != self.revision {
                processed = self.revision
                await self.publishLatest()
            }
            self.operation = nil
        }
    }

    private func publishLatest() async {
        guard isEnabled, isAuthorized, var snapshot else {
            stateTask?.cancel()
            stateTask = nil
            activity = nil
            published = nil
            for existing in Activity<LyricsActivityAttributes>.activities {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            return
        }
        snapshot.content.artworkFileName = artworkFileName
        if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
            dismissedTrackID = published?.content.trackID
            self.activity = nil
            published = nil
        }
        let content = ActivityContent(state: snapshot.content, staleDate: snapshot.staleDate)
        if let activity {
            guard needsForcedUpdate || snapshot.needsPublication(after: published) else { return }
            needsForcedUpdate = false
            await activity.update(content)
            published = snapshot
        } else {
            guard isForeground, snapshot.content.isPlaying,
                  dismissedTrackID != snapshot.content.trackID,
                  failedTrackID != snapshot.content.trackID else { return }
            do {
                let activity = try Activity.request(
                    attributes: LyricsActivityAttributes(sessionID: UUID()), content: content, pushType: nil
                )
                self.activity = activity
                published = snapshot
                needsForcedUpdate = false
                errorMessage = nil
                observeState(of: activity)
            } catch {
                failedTrackID = snapshot.content.trackID
                errorMessage = "暂时无法显示歌词实况，请稍后重新开启。"
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "elk", category: "LiveLyrics")
                    .error("Unable to start lyrics activity: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func prepareArtworkIfNeeded() {
        guard isEnabled, isAuthorized, snapshot != nil, let reference = artworkReference else {
            artworkTask?.cancel()
            artworkTask = nil
            requestedArtworkReference = nil
            artworkFileName = nil
            return
        }
        guard reference != requestedArtworkReference else { return }
        artworkTask?.cancel()
        requestedArtworkReference = reference
        let store = ElkWidgetSnapshotStore()
        // Clear the outgoing cover immediately, even while the next is loading.
        artworkFileName = ElkWidgetArtworkCache.cachedFileName(reference: reference, store: store)
        guard artworkFileName == nil else { return }
        artworkTask = Task { [weak self] in
            let name = await ElkWidgetArtworkCache.prepare(reference: reference, store: store)
            guard !Task.isCancelled, let self,
                  self.requestedArtworkReference == reference else { return }
            self.artworkTask = nil
            guard let name else { return }
            self.artworkFileName = name
            self.reconcile()
        }
    }

    private func observeState(of activity: Activity<LyricsActivityAttributes>) {
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled, let self, self.activity?.id == activity.id else { return }
                if state == .dismissed || state == .ended {
                    self.dismissedTrackID = self.published?.content.trackID
                    self.activity = nil
                    self.published = nil
                    return
                }
            }
        }
    }
}
#endif
