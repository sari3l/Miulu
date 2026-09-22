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
    private var player: PlayerController { services.player }
    private var interfaceController: CPInterfaceController?
    private let libraryTab = CarPlayTemplateFactory.list("资料库", symbol: "music.note.house", emptyMessage: "资料库为空")
    private let playlistsTab = CarPlayTemplateFactory.list("歌单", symbol: "music.note.list", emptyMessage: "还没有歌单")
    private let recentTab = CarPlayTemplateFactory.list("最近播放", symbol: "clock", emptyMessage: "还没有播放记录")
    private let queueTab = CarPlayTemplateFactory.list("播放队列", symbol: "list.bullet", emptyMessage: "还没有播放队列")
    private var snapshot = CarPlayLibrarySnapshot(entries: [], playlists: [])
    private var detail: Detail?
    private var detailTemplate: CPListTemplate?
    private var queueDetailTemplate: CPListTemplate?
    private var detailError: String?
    private var detailTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var saveObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var connectionID = UUID()
    private var lastPlaybackError: String?
    private var libraryError: String?
    private let logger = Logger(subsystem: "app.eonsen.elk", category: "CarPlay")

    init(services: CarPlayServices) {
        self.services = services
    }

    func connect(_ controller: CPInterfaceController) {
        interfaceController = controller
        connectionID = UUID()
        let root = CPTabBarTemplate(templates: [libraryTab, playlistsTab, recentTab, queueTab])
        controller.setRootTemplate(root, animated: false) { [weak self] success, error in
            if !success {
                self?.logger.error("Unable to install CarPlay root: \(error?.localizedDescription ?? "unknown", privacy: .public)")
            }
        }
        CPNowPlayingTemplate.shared.add(self)
        CPNowPlayingTemplate.shared.upNextTitle = "播放队列"
        CPNowPlayingTemplate.shared.isAlbumArtistButtonEnabled = false
        do {
            try services.prepareLocalLibrary()
            reloadLibrary()
        } catch {
            showLibraryError(error)
        }
        saveObserver = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: services.context, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleLibraryReload() }
        }
        observePlayer()
        refreshPlayback()
        startLibrarySync()
        logger.info("CarPlay connected")
    }

    func disconnect() {
        connectionID = UUID()
        startupTask?.cancel()
        detailTask?.cancel()
        refreshTask?.cancel()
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

    func reloadLibrary() {
        guard interfaceController != nil else { return }
        do {
            snapshot = CarPlayLibrarySnapshot(
                entries: try services.context.fetch(FetchDescriptor<PlaylistEntry>()),
                playlists: try services.context.fetch(FetchDescriptor<Playlist>())
            )
            refreshLibraryTab()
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
            refreshDetail()
            refreshPlayback()
        } catch {
            showLibraryError(error)
        }
    }

    private func scheduleLibraryReload() {
        guard refreshTask == nil, interfaceController != nil else { return }
        refreshTask = Task { [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            refreshTask = nil
            reloadLibrary()
        }
    }

    private func showLibraryError(_ error: Error) {
        libraryError = error.localizedDescription
        refreshLibraryTab()
    }

    private func refreshLibraryTab() {
        var sections = [CPListSection(items: [
            CarPlayTemplateFactory.action("所有歌曲", detail: "\(snapshot.tracks.count) 首", symbol: "music.note", disclosure: true) { [weak self] in
                self?.showDetail(.all, title: "所有歌曲")
            },
            CarPlayTemplateFactory.action("我喜欢", detail: "\(snapshot.favorites.count) 首", symbol: "star", disclosure: true) { [weak self] in
                self?.showDetail(.favorites, title: "我喜欢")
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
        let template = CarPlayTemplateFactory.list(title, symbol: "music.note.list", emptyMessage: "还没有歌曲")
        detail = route
        detailTemplate = template
        detailError = nil
        refreshDetail()
        addNowPlayingButton(to: template)
        push(template)
        if case let .playlist(id) = route,
           let playlist = snapshot.playlists.first(where: { $0.localID == id }),
           playlist.ownership == .account {
            loadPlaylist(playlist, template: template, force: playlist.lastSyncedAt == nil)
        }
    }

    private func loadPlaylist(_ playlist: Playlist, template: CPListTemplate, force: Bool) {
        detailTask?.cancel()
        detailError = nil
        if playlist.orderedTracks.isEmpty { template.emptyViewTitleVariants = ["正在加载歌曲…"] }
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
        guard let detail, let template = detailTemplate else { return }
        var playlist: Playlist?
        let tracks: [Track]
        switch detail {
        case .all: tracks = snapshot.tracks
        case .favorites: tracks = snapshot.favorites
        case let .playlist(id):
            playlist = snapshot.playlists.first { $0.localID == id }
            tracks = playlist?.orderedTracks ?? []
        }
        template.emptyViewTitleVariants = ["还没有歌曲"]
        var sections = trackSections(tracks, title: template.title ?? "歌曲", playlist: playlist)
        if let detailError, let playlist {
            // Reserve one row so adding the retry action cannot exceed the template limit.
            sections = trackSections(Array(tracks.prefix(max(0, CarPlayTemplateFactory.rowLimit - 2))),
                                     title: template.title ?? "歌曲", playlist: playlist, fullQueue: tracks)
            sections.append(CPListSection(items: [CarPlayTemplateFactory.action(
                "加载失败，轻点重试", detail: detailError, symbol: "arrow.clockwise"
            ) { [weak self, weak template] in
                guard let template else { return }
                self?.loadPlaylist(playlist, template: template, force: true)
            }]))
        }
        template.updateSections(sections)
    }

    private func trackSections(_ tracks: [Track], title: String, playlist: Playlist? = nil,
                               fullQueue: [Track]? = nil) -> [CPListSection] {
        CarPlayTemplateFactory.tracks(tracks, player: player, playAll: true) { [weak self] track in
            guard let self else { return }
            player.play(track, in: fullQueue ?? tracks, context: services.context,
                        originPlaylist: playlist, originTitle: title)
            showNowPlaying()
        }
    }

    private func observePlayer() {
        let connection = connectionID
        withObservationTracking {
            _ = player.currentTrack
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
        for template in [libraryTab, playlistsTab, recentTab, queueTab] + [detailTemplate, queueDetailTemplate].compactMap({ $0 }) {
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
        return CarPlayTemplateFactory.tracks(queue, player: player, playAll: false) { [weak self] track in
            guard let self else { return }
            player.playFromCurrentQueue(track, context: services.context)
            showNowPlaying()
        }
    }

    private func refreshNowPlayingButtons() {
        let like = CPNowPlayingAddToLibraryButton { [weak self] _ in
            guard let self, let track = player.currentTrack else { return }
            do {
                try services.library.toggleFavorite(track, in: services.context)
                reloadLibrary()
            } catch { showLibraryError(error) }
        }
        like.isSelected = player.currentTrack?.isFavorite ?? false
        like.isEnabled = player.currentTrack != nil
        let shuffle = CPNowPlayingImageButton(image: glyph("shuffle", active: player.isShuffled)) { [weak self] _ in
            self?.player.isShuffled.toggle()
        }
        let repeatButton = CPNowPlayingImageButton(image: glyph(player.repeatMode == .one ? "repeat.1" : "repeat",
                                                               active: player.repeatMode != .off)) { [weak self] _ in
            self?.player.cycleRepeat()
        }
        shuffle.isEnabled = !player.queue.isEmpty
        repeatButton.isEnabled = player.currentTrack != nil
        CPNowPlayingTemplate.shared.isUpNextButtonEnabled = !player.queue.isEmpty
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([like, shuffle, repeatButton])
    }

    private func glyph(_ name: String, active: Bool) -> UIImage {
        (UIImage(systemName: name) ?? UIImage()).withTintColor(active ? .systemOrange : .secondaryLabel,
                                                              renderingMode: .alwaysOriginal)
    }

    private func addNowPlayingButton(to template: CPListTemplate) {
        guard player.currentTrack != nil else { template.trailingNavigationBarButtons = []; return }
        template.trailingNavigationBarButtons = [CPBarButton(title: "正在播放") { [weak self] _ in
            self?.showNowPlaying()
        }]
    }

    private func showNowPlaying() {
        guard player.currentTrack != nil, let controller = interfaceController else { return }
        let template = CPNowPlayingTemplate.shared
        guard controller.topTemplate !== template else { return }
        if controller.templates.contains(where: { $0 === template }) {
            controller.pop(to: template, animated: true, completion: nil)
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
