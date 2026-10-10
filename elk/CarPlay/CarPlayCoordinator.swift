#if os(iOS)
import CarPlay
import Observation
import OSLog
import SwiftData
import UIKit

@MainActor
final class CarPlayCoordinator: NSObject, CPNowPlayingTemplateObserver {
    private enum Detail {
        case all, favorites, playlist(UUID)
    }

    private let services: CarPlayServices
    private lazy var browse = CarPlayBrowseCoordinator(services: services)
    private let detailHeader = CarPlayDetailHeader()
    private let artwork = CarPlayArtworkLoader()
    private var player: PlayerController { services.player }
    private var interfaceController: CPInterfaceController?
    private let libraryTab = CarPlayTemplateFactory.list("资料库", symbol: "music.note.house", emptyMessage: "资料库为空")
    private let playlistsTab = CarPlayTemplateFactory.list("歌单", symbol: "music.note.list", emptyMessage: "还没有歌单")
    private lazy var recentTab = detailHeader.makeTemplate("最近播放", symbol: "clock", emptyMessage: "还没有播放记录")
    private let queueTab = CarPlayTemplateFactory.list("播放队列", symbol: "list.bullet", emptyMessage: "还没有播放队列")
    private var snapshot = CarPlayLibrarySnapshot(entries: [], playlists: [])
    private let snapshotCache = CarPlayLibrarySnapshotCache()
    private var detail: Detail?
    private var detailTemplate: CPListTemplate?
    private var queueDetailTemplate: CPListTemplate?
    private var detailError: String?
    private var detailTask: Task<Void, Never>?
    private var detailPresentationTask: Task<Void, Never>?
    private var detailPresentationGeneration = UUID()
    private var startupTask: Task<Void, Never>?
    private var saveObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var libraryTask: Task<Void, Never>?
    private var libraryGeneration = UUID()
    private var connectionID = UUID()
    private var isLocalLibraryReady = false
    private var lastPlaybackError: String?
    private var libraryError: String?
    private let logger = Logger(subsystem: "app.eonsen.elk", category: "CarPlay")

    init(services: CarPlayServices) {
        self.services = services
    }

    func connect(_ controller: CPInterfaceController) {
        interfaceController = controller
        connectionID = UUID()
        isLocalLibraryReady = false
        libraryTab.emptyViewTitleVariants = ["正在准备资料库…"]
        snapshotCache.setExternalCommitHandler { [weak self] in self?.scheduleLibraryReload() }
        browse.openLocalPlaylist = { [weak self] in self?.showDetail(.playlist($0.localID), title: $0.name) }
        browse.showNowPlaying = { [weak self] in self?.showNowPlaying() }
        browse.configureNavigation = { [weak self] in self?.addNowPlayingButton(to: $0) }
        let root = CPTabBarTemplate(templates: browse.templates + [libraryTab])
        controller.setRootTemplate(root, animated: false) { [weak self] success, error in
            if !success {
                self?.logger.error("Unable to install CarPlay root: \(error?.localizedDescription ?? "unknown", privacy: .public)")
            }
        }
        CPNowPlayingTemplate.shared.add(self)
        CPNowPlayingTemplate.shared.upNextTitle = "播放队列"
        CPNowPlayingTemplate.shared.isAlbumArtistButtonEnabled = false
        if #available(iOS 27.0, *) { CPNowPlayingTemplate.shared.allowsMiniPlayer = true }
        saveObserver = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: services.context, queue: .main
        ) { [weak self] notification in
            let changes = CarPlayLibraryChanges(notification)
            Task { @MainActor [weak self] in
                guard let self, self.isLocalLibraryReady, self.snapshotCache.requiresReload(after: changes,
                    in: self.services.context) else { return }
                self.scheduleLibraryReload()
            }
        }
        observePlayer()
        refreshPlayback()
        startLibrarySync()
        logger.info("CarPlay connected")
    }

    func disconnect() {
        connectionID = UUID()
        isLocalLibraryReady = false
        browse.disconnect()
        detailHeader.cancel()
        artwork.cancel()
        startupTask?.cancel()
        detailTask?.cancel()
        detailPresentationTask?.cancel()
        detailPresentationTask = nil
        detailPresentationGeneration = UUID()
        refreshTask?.cancel()
        libraryTask?.cancel()
        libraryTask = nil
        libraryGeneration = UUID()
        snapshotCache.cancel()
        snapshotCache.setExternalCommitHandler(nil)
        startupTask = nil
        detailTask = nil
        refreshTask = nil
        if let saveObserver { NotificationCenter.default.removeObserver(saveObserver) }
        saveObserver = nil
        CPNowPlayingTemplate.shared.remove(self)
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([])
        CPNowPlayingTemplate.shared.isUpNextButtonEnabled = false
        interfaceController = nil
        detailTemplate = nil
        queueDetailTemplate = nil
        detail = nil
        // Audio and the app-owned bootstrap task deliberately outlive this scene.
        logger.info("CarPlay disconnected")
    }

    private func startLibrarySync() {
        startupTask?.cancel()
        let connection = connectionID
        startupTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Do not mount model-backed content while a private startup
                // writer is migrating/replacing the legacy graph.
                try await services.prepareLocalLibrary()
                guard !Task.isCancelled, connectionID == connection,
                      let interfaceController else { return }
                if !isLocalLibraryReady { browse.connect(interfaceController) }
                isLocalLibraryReady = true
                libraryTab.emptyViewTitleVariants = ["资料库为空"]
                reloadLibrary()
                try await services.bootstrap()
                guard !Task.isCancelled, connectionID == connection else { return }
                libraryError = nil
                reloadLibrary()
            } catch {
                guard !Task.isCancelled, connectionID == connection else { return }
                showLibraryError(error)
            }
        }
    }

    func reloadLibrary(force: Bool = true) {
        guard interfaceController != nil, isLocalLibraryReady else { return }
        libraryTask?.cancel()
        let token = UUID(), connection = connectionID
        libraryGeneration = token
        libraryTask = Task { [weak self] in
            guard let self else { return }
            defer { if libraryGeneration == token { libraryTask = nil } }
            do {
                guard let updated = try await snapshotCache.update(context: services.context, force: force),
                      !Task.isCancelled, connectionID == connection, libraryGeneration == token,
                      interfaceController != nil else { return }
                snapshot = updated
                refreshLibraryTab()
                browse.updateLibrary(snapshot)
                playlistsTab.updateSections(snapshot.playlists.isEmpty ? [] : [CPListSection(items:
                    snapshot.playlists.prefix(CarPlayTemplateFactory.rowLimit).map { playlist in
                        CarPlayTemplateFactory.action(playlist.name,
                            detail: playlist.ownership == .account ? playlist.source.displayName : "本地歌单",
                            symbol: "music.note.list", disclosure: true) { [weak self] in
                                self?.showDetail(.playlist(playlist.localID), title: playlist.name)
                            }
                    }
                )])
                recentTab.updateSections(trackSections(snapshot.recent, title: "最近播放"))
                updateDetailHeader(recentTab, title: "最近播放", tracks: snapshot.recent)
                refreshDetail()
                refreshPlayback()

            } catch is CancellationError {
                // Saves during capture invalidate the snapshot. A live caller
                // retries after coalescing; disconnected/superseded work stops.
                guard !Task.isCancelled, connectionID == connection, libraryGeneration == token else { return }
                scheduleLibraryReload()
            } catch {
                guard !Task.isCancelled, connectionID == connection, libraryGeneration == token else { return }
                showLibraryError(error)
            }
        }
    }

    private func scheduleLibraryReload() {
        guard refreshTask == nil, interfaceController != nil else { return }
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            refreshTask = nil
            reloadLibrary(force: false)
        }
    }

    private func showLibraryError(_ error: Error) {
        libraryError = error.localizedDescription
        refreshLibraryTab()
    }

    private func refreshLibraryTab() {
        guard isLocalLibraryReady else {
            libraryTab.updateSections([CPListSection(items: [
                CarPlayTemplateFactory.action("资料库暂时无法打开", detail: "轻点重试", symbol: "arrow.clockwise") { [weak self] in
                    self?.startLibrarySync()
                }
            ])])
            return
        }
        var sections = [CPListSection(items: [
            CarPlayTemplateFactory.action("所有歌曲", detail: "\(snapshot.tracks.count) 首", symbol: "music.note", disclosure: true) { [weak self] in
                self?.showDetail(.all, title: "所有歌曲")
            },
            CarPlayTemplateFactory.action("我喜欢", detail: "\(snapshot.favorites.count) 首", symbol: "star", disclosure: true) { [weak self] in
                self?.showDetail(.favorites, title: "我喜欢")
            },
            CarPlayTemplateFactory.action("歌单", detail: "\(snapshot.playlists.count) 个", symbol: "music.note.list", disclosure: true) { [weak self] in
                guard let self else { return }
                addNowPlayingButton(to: playlistsTab)
                push(playlistsTab)
            },
            CarPlayTemplateFactory.action("最近播放", detail: "\(snapshot.recent.count) 首", symbol: "clock", disclosure: true) { [weak self] in
                guard let self else { return }
                addNowPlayingButton(to: recentTab)
                push(recentTab)
            },
            CarPlayTemplateFactory.action("播放队列", symbol: "list.bullet", disclosure: true) { [weak self] in
                guard let self else { return }
                addNowPlayingButton(to: queueTab)
                push(queueTab)
            }
        ])]
        // Keep saved content accessible when account/network sync fails.
        if let libraryError {
            sections.append(CPListSection(items: [
                CarPlayTemplateFactory.action("资料库同步失败，轻点重试", detail: libraryError,
                                              symbol: "arrow.clockwise") { [weak self] in
                    self?.reloadLibrary()
                    self?.startLibrarySync()
                }
            ]))
        }
        libraryTab.updateSections(sections)
    }

    private func showDetail(_ route: Detail, title: String) {
        detailTask?.cancel()
        let template = detailHeader.makeTemplate(title, symbol: "music.note.list", emptyMessage: "还没有歌曲")
        detail = route
        detailTemplate = template
        detailError = nil
        refreshDetail()
        addNowPlayingButton(to: template)
        push(template)
        let read = LibraryReadStore.shared(in: services.context).snapshot
        if case let .playlist(id) = route,
           let resolvedID = read.resolve(.playlist, id: id), let playlist = read.playlistsByID[resolvedID],
           playlist.ownership == .account {
            loadPlaylist(playlist, template: template, force: playlist.lastSyncedAt == nil)
        }
    }

    private func loadPlaylist(_ playlist: LibraryPlaylistValue, template: CPListTemplate, force: Bool) {
        detailTask?.cancel()
        detailError = nil
        let read = LibraryReadStore.shared(in: services.context).snapshot
        if !playlist.entryIDs.contains(where: { read.entriesByID[$0]?.recordingID != nil }) {
            template.emptyViewTitleVariants = ["正在加载歌曲…"]
        }
        let connection = connectionID
        detailTask = Task { [weak self, weak template] in
            guard let self, let template else { return }
            do {
                try await services.library.refreshAccountPlaylist(playlist, context: services.context, forceRefresh: force)
                guard !Task.isCancelled, connectionID == connection, detailTemplate === template else { return }
                reloadLibrary()
            } catch {
                guard !Task.isCancelled, connectionID == connection, detailTemplate === template else { return }
                detailError = error.localizedDescription
                refreshDetail()
            }
        }
    }

    private func refreshDetail() {
        detailPresentationTask?.cancel()
        let token = UUID(), connection = connectionID
        detailPresentationGeneration = token
        guard let detail, let template = detailTemplate else { return }
        switch detail {
        case .all: renderDetail(template, tracks: snapshot.tracks)
        case .favorites: renderDetail(template, tracks: snapshot.favorites)
        case let .playlist(id):
            let read = LibraryReadStore.shared(in: services.context).snapshot
            guard let resolvedID = read.resolve(.playlist, id: id), let currentPlaylist = read.playlistsByID[resolvedID] else {
                renderDetail(template, tracks: [])
                return
            }
            template.emptyViewTitleVariants = ["正在加载歌曲…"]
            detailPresentationTask = Task { [weak self, weak template] in
                guard let self, let template else { return }
                var tracks: [Track] = []
                var budget = LibraryWorkBudget()
                do {
                    for entryID in currentPlaylist.entryIDs {
                        if let track = read.entriesByID[entryID]?.resolvedTrack(in: read) { tracks.append(track) }
                        try await budget.checkpoint()
                    }
                } catch { return }
                guard !Task.isCancelled, connectionID == connection, detailPresentationGeneration == token,
                      detailTemplate === template else { return }
                guard LibraryReadStore.shared(in: services.context).snapshot.revision == read.revision else {
                    refreshDetail()
                    return
                }
                renderDetail(template, tracks: tracks, playlist: currentPlaylist)
            }
        }
    }

    private func renderDetail(_ template: CPListTemplate, tracks: [Track], playlist: LibraryPlaylistValue? = nil) {
        template.emptyViewTitleVariants = ["还没有歌曲"]
        let title = template.tabTitle ?? "歌曲"
        updateDetailHeader(template, title: title, tracks: tracks, playlist: playlist)
        var sections = trackSections(tracks, title: title, playlist: playlist)
        if let detailError, let playlist {
            // Reserve one row so adding the retry action cannot exceed the template limit.
            sections = trackSections(Array(tracks.prefix(max(0, CarPlayTemplateFactory.rowLimit - 1))),
                                     title: title, playlist: playlist, fullQueue: tracks)
            sections.append(CPListSection(items: [CarPlayTemplateFactory.action(
                "加载失败，轻点重试", detail: detailError, symbol: "arrow.clockwise"
            ) { [weak self, weak template] in
                guard let template else { return }
                self?.loadPlaylist(playlist, template: template, force: true)
            }]))
        }
        template.updateSections(sections)
    }

    private func trackSections(_ tracks: [Track], title: String, playlist: LibraryPlaylistValue? = nil,
                               fullQueue: [Track]? = nil) -> [CPListSection] {
        CarPlayTemplateFactory.tracks(tracks, player: player, artwork: artwork,
                                     scale: interfaceController?.carTraitCollection.displayScale ?? 2) { [weak self] track in
            guard let self else { return }
            player.play(track, in: fullQueue ?? tracks, context: services.context,
                        originPlaylist: playlist, originTitle: title)
            showNowPlaying()
        }
    }

    private func updateDetailHeader(_ template: CPListTemplate, title: String, tracks: [Track], playlist: LibraryPlaylistValue? = nil) {
        let subtitle = playlist.map { $0.ownership == .account ? $0.source.displayName : "本地歌单" } ?? "资料库"
        detailHeader.update(template, content: CarPlayDetailContent(title: title, subtitle: subtitle,
            artwork: playlist?.pictureID ?? tracks.first?.coverURL), count: tracks.count,
            scale: interfaceController?.carTraitCollection.displayScale ?? 2) { [weak self] shuffled in
                guard let self else { return }
                let queue = shuffled ? tracks.shuffled() : tracks
                guard let first = queue.first else { return }
                player.isShuffled = shuffled
                player.play(first, in: queue, context: services.context, originPlaylist: playlist, originTitle: title)
                showNowPlaying()
            }
    }

    private func observePlayer() {
        let connection = connectionID
        withObservationTracking {
            _ = player.currentTrack
            _ = player.currentTrack?.isFavorite
            _ = player.queue
            _ = player.queueIndex
            _ = player.isPlaying
            _ = player.isResolving
            _ = player.isShuffled
            _ = player.repeatMode
            _ = player.playbackError
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, interfaceController != nil, connectionID == connection else { return }
                observePlayer()
                refreshPlayback()
            }
        }
    }

    private func refreshPlayback() {
        guard interfaceController != nil else { return }
        queueTab.updateSections(queueSections())
        queueDetailTemplate?.updateSections(queueSections())
        for template in browse.templates + [libraryTab, playlistsTab, recentTab, queueTab]
            + (interfaceController?.templates.compactMap { $0 as? CPListTemplate } ?? [])
            + [detailTemplate, queueDetailTemplate].compactMap({ $0 }) {
            addNowPlayingButton(to: template)
            for section in template.sections {
                for case let item as CPListItem in section.items {
                    if let identity = item.userInfo as? String {
                        item.isPlaying = player.isPlaying && identity == player.currentTrack?.libraryIdentity
                    }
                }
            }
        }
        refreshNowPlayingButtons()
        if let error = player.playbackError, error != lastPlaybackError,
           interfaceController?.presentedTemplate == nil {
            lastPlaybackError = error
            let retry = CPAlertAction(title: "重试", style: .default) { [weak self] _ in
                self?.interfaceController?.dismissTemplate(animated: true, completion: nil)
                self?.player.resume()
            }
            let close = CPAlertAction(title: "好", style: .cancel) { [weak self] _ in
                self?.interfaceController?.dismissTemplate(animated: true, completion: nil)
            }
            interfaceController?.presentTemplate(CPAlertTemplate(titleVariants: ["播放失败：\(error)"], actions: [retry, close]),
                                                 animated: true, completion: nil)
        }
        if player.playbackError == nil { lastPlaybackError = nil }
    }

    private func queueSections() -> [CPListSection] {
        let queue = Array(player.queue.dropFirst(max(0, player.queueIndex)))
        return CarPlayTemplateFactory.tracks(queue, player: player, artwork: artwork,
                                            scale: interfaceController?.carTraitCollection.displayScale ?? 2) { [weak self] track in
            guard let self else { return }
            player.playFromCurrentQueue(track, context: services.context)
            showNowPlaying()
        }
    }

    private func refreshNowPlayingButtons() {
        let isFavorite = player.currentTrack?.isFavorite ?? false
        let like = CPNowPlayingImageButton(image: glyph(isFavorite ? "star.fill" : "star")) { [weak self] _ in
            guard let self, let track = player.currentTrack else { return }
            let connection = connectionID
            Task {
                do {
                    try await self.services.library.toggleFavorite(track, in: self.services.context)
                    guard self.connectionID == connection else { return }
                    self.reloadLibrary()
                } catch {
                    guard self.connectionID == connection else { return }
                    self.showLibraryError(error)
                }
            }
        }
        like.isSelected = isFavorite
        like.isEnabled = player.canFavoriteCurrentTrack
        let shuffle = CPNowPlayingImageButton(image: glyph("shuffle")) { [weak self] _ in
            self?.player.isShuffled.toggle()
        }
        let repeatButton = CPNowPlayingImageButton(image: glyph(player.repeatMode == .one ? "repeat.1" : "repeat")) { [weak self] _ in
            self?.player.cycleRepeat()
        }
        // CarPlay recolors custom images; selected state must be reported explicitly.
        shuffle.isSelected = player.isShuffled
        repeatButton.isSelected = player.repeatMode != .off
        shuffle.isEnabled = !player.queue.isEmpty
        repeatButton.isEnabled = player.currentTrack != nil
        CPNowPlayingTemplate.shared.isUpNextButtonEnabled = !player.queue.isEmpty
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([like, shuffle, repeatButton])
    }

    private func glyph(_ name: String) -> UIImage {
        (UIImage(systemName: name) ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }

    private func addNowPlayingButton(to template: CPListTemplate) {
        if #unavailable(iOS 27.0), player.currentTrack != nil {
            template.trailingNavigationBarButtons = [CPBarButton(title: "正在播放") { [weak self] _ in self?.showNowPlaying() }]
        } else { template.trailingNavigationBarButtons = [] }
    }

    private func showNowPlaying() {
        guard player.currentTrack != nil, let controller = interfaceController else { return }
        let template = CPNowPlayingTemplate.shared
        guard controller.topTemplate !== template else { return }
        if controller.templates.contains(where: { $0 === template }) {
            controller.pop(to: template, animated: true, completion: nil)
        } else if controller.templates.count >= 4 {
            // Reserve one level above Now Playing for its queue within the five-template limit.
            controller.popTemplate(animated: false) { [weak self] success, _ in
                if success { self?.push(template) }
            }
        } else { push(template) }
    }

    private func push(_ template: CPTemplate) {
        guard let controller = interfaceController, controller.topTemplate !== template else { return }
        controller.pushTemplate(template, animated: true) { [weak self] success, error in
            if !success {
                self?.logger.error("CarPlay navigation failed: \(error?.localizedDescription ?? "unknown", privacy: .public)")
            }
        }
    }

    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        // Use a separate template; a tab root cannot also be pushed onto the stack.
        let template = CarPlayTemplateFactory.list("播放队列", symbol: "list.bullet", emptyMessage: "队列为空")
        queueDetailTemplate = template
        template.updateSections(queueSections())
        push(template)
    }
}
#endif
