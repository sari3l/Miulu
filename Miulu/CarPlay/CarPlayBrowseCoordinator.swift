#if os(iOS) || MIULU_CARPLAY_TEST
import Foundation

/// Value-only bridge between shared feed state and a single CarPlay status row.
@MainActor
enum CarPlayFeedPresentation {
    struct SourceState {
        let hasContent: Bool
        let isWaiting: Bool
        let error: String?
    }

    struct Notice: Equatable {
        let title: String
        let detail: String?
        let canRetry: Bool
    }

    static func status(_ sources: [SourceState]) -> MusicDiscoverySectionStatus {
        if sources.contains(where: \.hasContent) { return .content }
        if sources.contains(where: \.isWaiting) { return .loading }
        return sources.contains(where: { $0.error != nil }) ? .unavailable : .empty
    }

    static func notice(for status: MusicDiscoverySectionStatus, title: String,
                       errors: [String] = []) -> Notice? {
        switch status {
        case .content:
            return nil
        case .loading:
            return Notice(title: "\(title) · 正在加载…", detail: nil, canRetry: false)
        case .unavailable:
            return Notice(title: "\(title)暂不可用", detail: failureDetail(errors: errors), canRetry: true)
        case .empty:
            return Notice(title: "\(title)暂无内容", detail: "轻点重新加载", canRetry: true)
        }
    }

    static func failureDetail(errors: [String]) -> String {
        if errors.contains(MusicServiceError.loginRequired.localizedDescription)
            || errors.contains(MusicServiceError.loginExpired.localizedDescription) {
            return "请在 iPhone 上登录或重新登录音乐账号，然后轻点重试"
        }
        return "暂时无法加载，请稍后重试"
    }

    static func reload(_ kind: MusicDiscoveryFeedKind, using discovery: MusicDiscoveryStore) async {
        await withTaskGroup(of: Void.self) { group in
            for source in discovery.sources(for: kind) {
                group.addTask { await discovery.load(.init(source: source, kind: kind), forceRefresh: true) }
            }
        }
    }
}

@MainActor
enum CarPlayPlaybackPresentation {
    static func completion(for connection: UUID,
                           currentConnection: @escaping @MainActor () -> UUID?,
                           present: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        {
            guard currentConnection() == connection else { return }
            present()
        }
    }
}
#endif

#if os(iOS)
import CarPlay
import Observation
import OSLog
import UIKit

@MainActor
final class CarPlayBrowseCoordinator {
    private static let logger = Logger(subsystem: "app.eonsen.elk", category: "CarPlayBrowse")
    struct Item {
        let title: String
        let subtitle: String
        let artwork: String?
        var symbol = "music.note"
        let select: () -> Void
    }

    let home = CarPlayTemplateFactory.list("主页", symbol: "house", emptyMessage: "正在加载推荐…")
    let discover = CarPlayTemplateFactory.list("发现", symbol: "square.grid.2x2", emptyMessage: "正在加载音乐…")
    let radio = CarPlayTemplateFactory.list("广播", symbol: "dot.radiowaves.left.and.right", emptyMessage: "正在加载广播…")
    var templates: [CPListTemplate] { [home, discover, radio] }
    var openLocalPlaylist: ((LibraryPlaylistValue) -> Void)?
    var showNowPlaying: (() -> Void)?
    var configureNavigation: ((CPListTemplate) -> Void)?
    private let services: CarPlayServices
    private let content: CarPlayContentStore
    private let artwork = CarPlayArtworkLoader()
    private let detailHeader = CarPlayDetailHeader()
    private var controller: CPInterfaceController?
    private var local = CarPlayLibrarySnapshot(entries: [], playlists: [])
    private var connection = UUID()
    private var selectionTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    init(services: CarPlayServices) {
        self.services = services
        content = CarPlayContentStore(services: services)
        templates.forEach { $0.emptyViewSubtitleVariants = [] }
    }

    func connect(_ controller: CPInterfaceController) {
        self.controller = controller
        connection = UUID()
        observeContent()
        observeAccounts()
        content.load()
    }

    func disconnect() {
        connection = UUID()
        controller = nil
        selectionTask?.cancel()
        refreshTask?.cancel()
        selectionTask = nil
        refreshTask = nil
        content.stop()
        artwork.cancel()
        detailHeader.cancel()
    }

    func updateLibrary(_ snapshot: CarPlayLibrarySnapshot) {
        local = snapshot
        content.loadArtists()
        refresh()
    }

    private func observeAccounts() {
        let connection = connection
        withObservationTracking { _ = content.accountIdentity } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connection == connection, controller != nil else { return }
                observeAccounts()
                content.loadAccounts()
            }
        }
    }

    private func observeContent() {
        let connection = connection
        withObservationTracking { refresh() } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connection == connection, controller != nil else { return }
                // Coalesce feed completions before rebuilding visible rows.
                guard refreshTask == nil else { return }
                refreshTask = Task { [weak self] in
                    await Task.yield()
                    guard let self, self.connection == connection, controller != nil else { return }
                    refreshTask = nil
                    observeContent()
                }
            }
        }
    }

    private func refresh() {
        guard controller != nil else { return }
        refreshHome()
        refreshDiscovery()
        refreshRadio()
        templates.forEach { configureNavigation?($0) }
    }

    private func refreshHome() {
        var rows: [any CPListTemplateItem] = []
        let editorial = content.editorial.sections
        if let first = editorial.first { appendEditorial(first, to: &rows) }
        if !local.recent.isEmpty {
            rows.append(shelf("最近播放", items: localTrackItems(local.recent, title: "最近播放"), condensed: true))
        }
        let listening = HomeListeningQueue.tracks(recent: local.recent, library: local.tracks)
        if let first = listening.first {
            rows.append(shelf("为你播放", items: [Item(title: "专属电台", subtitle: "从最近播放与收藏中随机播放",
                artwork: first.coverURL, symbol: "dot.radiowaves.left.and.right", select: { [weak self] in
                    guard let self else { return }
                    let queue = listening.shuffled()
                    guard let first = queue.first else { return }
                    services.player.play(first, in: queue, context: services.context, originTitle: "专属电台")
                    showNowPlaying?()
                })], condensed: true))
        }
        for source in CarPlayContentStore.accountSources {
            if let recommendations = content.recommendations[source] {
                let items = recommendations.playlists.map { playlistItem($0, account: true) }
                if !items.isEmpty { rows.append(shelf("为你推荐 · \(source.displayName)", items: items)) }
                if !recommendations.tracks.isEmpty {
                    rows.append(shelf("每日推荐", items: trackItems(recommendations.tracks, title: "每日推荐"), condensed: true))
                }
            }
        }
        let recommendationStates = CarPlayContentStore.accountSources.compactMap { source -> CarPlayFeedPresentation.SourceState? in
            guard services.accounts.account(for: source) != nil else { return nil }
            let value = content.recommendations[source]
            let error = content.recommendationErrors[source]
            return .init(hasContent: value.map { !$0.playlists.isEmpty || !$0.tracks.isEmpty } ?? false,
                         isWaiting: value == nil && error == nil, error: error)
        }
        if case .unavailable = CarPlayFeedPresentation.status(recommendationStates),
           let notice = CarPlayFeedPresentation.notice(for: .unavailable, title: "推荐",
                                                       errors: recommendationStates.compactMap(\.error)) {
            rows.append(noticeRow(notice) { [weak self] in self?.content.loadAccounts(force: true) })
        }
        if let second = editorial.dropFirst().first { appendEditorial(second, to: &rows) }
        if !local.playlists.isEmpty {
            rows.append(shelf("你的歌单", items: local.playlists.map { playlist in
                Item(title: playlist.name, subtitle: "\(local.playlistCards[playlist.localID]?.count ?? 0) 首",
                     artwork: local.playlistCards[playlist.localID]?.artwork,
                     symbol: "music.note.list", select: { [weak self] in self?.openLocalPlaylist?(playlist) })
            }))
        }
        let artists = content.artists
        if !artists.profile.interests.isEmpty {
            rows.append(shelf(artists.profile.title, items: artists.profile.interests.map { artistItem($0.artist, reason: $0.reason) }, condensed: true))
        }
        if !artists.releases.isEmpty { rows.append(shelf("艺人新作", items: artists.releases.map(albumItem))) }
        for work in artists.works { rows.append(shelf("再听听\(work.interest.artist.name)", items: work.albums.map(albumItem))) }
        for section in editorial.dropFirst(2) { appendEditorial(section, to: &rows) }
        home.updateSections(rows.isEmpty ? [] : [CPListSection(items: Array(rows.prefix(CarPlayTemplateFactory.rowLimit)))])
    }

    private func appendEditorial(_ section: HomeEditorialSection, to rows: inout [any CPListTemplateItem]) {
        if !section.playlists.isEmpty {
            rows.append(shelf(section.slot.title, items: section.playlists.map(playlistItem)))
        } else if section.isLoading {
            rows.append(status("\(section.slot.title) · 正在加载…"))
        } else if section.unavailable {
            rows.append(retry("\(section.slot.title)暂不可用", detail: "轻点重新加载") { [weak self] in self?.content.load(force: true) })
        }
    }

    private func refreshDiscovery() {
        var rows: [any CPListTemplateItem] = []
        for kind in CarPlayContentStore.discoveryKinds {
            let sources = services.discovery.sources(for: kind)
            guard !sources.isEmpty else { continue }
            let states = sources.map { services.discovery.state(for: .init(source: $0, kind: kind)) }
            let items: [Item]
            switch kind {
            case .playlists: items = interleaved(states.map { $0.feed.playlists }).map(playlistItem)
            case .newAlbums: items = interleaved(states.map { $0.feed.albums }).map(albumItem)
            case .newReleases: items = trackItems(interleaved(states.map { $0.feed.tracks }), title: kind.title)
            }
            if !items.isEmpty { rows.append(shelf(kind.title, items: items, condensed: kind == .newReleases)) }
            if let notice = CarPlayFeedPresentation.notice(for: services.discovery.sectionStatus(for: kind), title: kind.title) {
                rows.append(noticeRow(notice) { [weak self] in
                    guard let self else { return }
                    Task { await CarPlayFeedPresentation.reload(kind, using: self.services.discovery) }
                })
            }
        }
        discover.updateSections(rows.isEmpty ? [] : [CPListSection(items: rows)])
    }

    private func refreshRadio() {
        var rows: [any CPListTemplateItem] = []
        var states: [CarPlayFeedPresentation.SourceState] = []
        for source in CarPlayContentStore.accountSources {
            let state = content.radio[source] ?? CarPlayRadioFeed()
            for section in state.sections where !section.radios.isEmpty {
                rows.append(shelf("\(section.title) · \(source.displayName)", items: section.radios.map(stationItem)))
            }
            states.append(.init(hasContent: state.sections.contains { !$0.radios.isEmpty },
                                isWaiting: state.isLoading, error: state.error))
        }
        if let notice = CarPlayFeedPresentation.notice(for: CarPlayFeedPresentation.status(states), title: "广播",
                                                       errors: states.compactMap(\.error)) {
            rows.append(noticeRow(notice) { [weak self] in self?.content.loadAccounts(force: true) })
        }
        radio.updateSections(rows.isEmpty ? [] : [CPListSection(items: Array(rows.prefix(CarPlayTemplateFactory.rowLimit)))])
    }

    private func interleaved<T>(_ groups: [[T]]) -> [T] {
        (0..<(groups.map(\.count).max() ?? 0)).flatMap { index in groups.compactMap { index < $0.count ? $0[index] : nil } }
    }

    private func shelf(_ title: String, items: [Item], condensed: Bool = false) -> CPListImageRowItem {
        let visible = Array(items.prefix(min(4, Int(CPMaximumNumberOfGridImages))))
        let row: CPListImageRowItem
        if condensed {
            let elements = visible.map { CPListImageRowItemCondensedElement(image: placeholder($0.symbol), imageShape: .roundedRectangle,
                title: MusicDisplayText.simplified($0.title), subtitle: MusicDisplayText.simplified($0.subtitle), accessorySymbolName: nil) }
            row = CPListImageRowItem(text: title, condensedElements: elements, allowsMultipleLines: true)
        } else {
            let elements = visible.map { CPListImageRowItemRowElement(image: placeholder($0.symbol),
                title: MusicDisplayText.simplified($0.title), subtitle: nil) }
            row = CPListImageRowItem(text: title, elements: elements, allowsMultipleLines: false)
        }
        row.handler = { [weak self] _, completion in
            defer { completion() }
            self?.showCollection(title, items: items)
        }
        row.listImageRowHandler = { _, index, completion in
            defer { completion() }
            guard visible.indices.contains(index) else { return }
            visible[index].select()
        }
        let size = condensed ? CPListImageRowItemCondensedElement.maximumImageSize : CPListImageRowItemRowElement.maximumImageSize
        for (item, element) in zip(visible, row.elements) {
            element.accessibilityLabel = "\(item.title)，\(item.subtitle)"
            artwork.load(item.artwork, size: max(size.width, size.height), scale: controller?.carTraitCollection.displayScale ?? 2) { [weak row, weak element] image in
                guard let row, let element else { return }
                element.image = image
                row.elements = row.elements
            }
        }
        return row
    }

    private func listItem(_ item: Item) -> CPListItem {
        let row = CarPlayTemplateFactory.action(MusicDisplayText.simplified(item.title),
            detail: MusicDisplayText.simplified(item.subtitle), symbol: item.symbol, perform: item.select)
        artwork.load(item.artwork, size: CPListItem.maximumImageSize.width,
                     scale: controller?.carTraitCollection.displayScale ?? 2) { [weak row] in row?.setImage($0) }
        return row
    }

    private func showCollection(_ title: String, items: [Item]) {
        let template = CarPlayTemplateFactory.list(title, symbol: "music.note.list", emptyMessage: "暂无内容")
        template.emptyViewSubtitleVariants = []
        template.updateSections(items.isEmpty ? [] : [CPListSection(items: items.prefix(CarPlayTemplateFactory.rowLimit).map(listItem))])
        push(template)
    }

    private func playlistItem(_ playlist: MusicPlaylistSnapshot) -> Item {
        playlistItem(playlist, account: false)
    }

    private func playlistItem(_ playlist: MusicPlaylistSnapshot, account: Bool) -> Item {
        Item(title: playlist.title, subtitle: playlist.source.displayName, artwork: playlist.artworkURL, symbol: "music.note.list") { [weak self] in
            self?.showRemoteTracks(content: .init(title: playlist.title, subtitle: playlist.source.displayName, artwork: playlist.artworkURL),
                                   playlistID: playlist.id) { [services = self?.services] in
                guard let services else { throw CancellationError() }
                if account { return try await services.accounts.playlistTracks(for: playlist) }
                let contextID = SearchState.playlistContextID(for: playlist.source, accounts: services.accounts)
                let tracks = try await services.search.publicPlaylistTracks(for: playlist, contextID: contextID)
                try Task.checkCancellation()
                guard contextID == SearchState.playlistContextID(for: playlist.source, accounts: services.accounts) else {
                    throw CancellationError()
                }
                return tracks
            }
        }
    }

    private func albumItem(_ album: MusicAlbumSnapshot) -> Item {
        Item(title: album.title, subtitle: album.artistNames.joined(separator: " / "), artwork: album.artworkURL, symbol: "square.stack") { [weak self] in
            self?.showRemoteTracks(content: .init(title: album.title, subtitle: album.artistNames.joined(separator: " / "), artwork: album.artworkURL),
                                   albumID: album.id) { [services = self?.services] in
                guard let services else { throw CancellationError() }
                var tracks: [MusicTrackSnapshot] = []
                for page in 1...10 {
                    let response = try await services.search.albumTracks(for: album, page: page, limit: 50)
                    try Task.checkCancellation()
                    tracks.append(contentsOf: response.items)
                    if !response.hasMore || response.items.isEmpty { break }
                }
                return tracks
            }
        }
    }

    private func artistItem(_ artist: MusicArtistSnapshot, reason: String) -> Item {
        Item(title: artist.name, subtitle: reason, artwork: artist.artworkURL, symbol: "person.crop.circle") { [weak self] in
            self?.showRemoteTracks(content: .init(title: artist.name, subtitle: "艺人", artwork: artist.artworkURL)) { [services = self?.services] in
                guard let services else { throw CancellationError() }
                return try await services.search.artistTracks(for: artist.id, page: 1, limit: 50).items
            }
        }
    }

    private func stationItem(_ station: MusicRadioStationSnapshot) -> Item {
        Item(title: station.title, subtitle: station.subtitle, artwork: station.artworkURL, symbol: "dot.radiowaves.left.and.right") { [weak self] in
            self?.showRemoteTracks(content: .init(title: station.title, subtitle: station.subtitle, artwork: station.artworkURL),
                                   playlistID: station.id) { [services = self?.services] in
                guard let services else { throw CancellationError() }
                return Array(try await services.accounts.radioTracks(for: station).prefix(500))
            }
        }
    }

    private func trackItems(_ tracks: [MusicTrackSnapshot], title: String, playlistID: String? = nil, albumID: CatalogEntityID? = nil) -> [Item] {
        tracks.map { track in
            Item(title: track.title, subtitle: track.artists.joined(separator: " / "), artwork: track.pictureID) { [weak self] in
                guard let self else { return }
                services.player.playCatalog(track, in: tracks, context: services.context,
                    originRemotePlaylistID: playlistID, originCatalogAlbumID: albumID, originTitle: title,
                    onPrepared: playbackPreparedHandler())
            }
        }
    }

    private func localTrackItems(_ tracks: [Track], title: String) -> [Item] {
        tracks.map { track in
            Item(title: track.name, subtitle: track.artistName, artwork: track.coverURL) { [weak self] in
                guard let self else { return }
                services.player.play(track, in: tracks, context: services.context, originTitle: title)
                showNowPlaying?()
            }
        }
    }

    private func showRemoteTracks(content: CarPlayDetailContent, playlistID: String? = nil, albumID: CatalogEntityID? = nil,
                                  load: @escaping @MainActor () async throws -> [MusicTrackSnapshot]) {
        let template = detailHeader.makeTemplate(content.title, symbol: "music.note.list", emptyMessage: "正在加载…")
        template.emptyViewSubtitleVariants = []
        loadTracks(template: template, content: content, playlistID: playlistID, albumID: albumID, load: load)
        push(template)
    }

    private func loadTracks(template: CPListTemplate, content: CarPlayDetailContent, playlistID: String?, albumID: CatalogEntityID?,
                            load: @escaping @MainActor () async throws -> [MusicTrackSnapshot]) {
        selectionTask?.cancel()
        let connection = connection
        template.updateSections([])
        template.emptyViewTitleVariants = ["正在加载…"]
        updateDetailHeader(template, content: content, tracks: nil, playlistID: playlistID, albumID: albumID)
        selectionTask = Task { [weak self, weak template] in
            guard let self, let template else { return }
            do {
                let tracks = try await load()
                guard !Task.isCancelled, self.connection == connection, controller?.templates.contains(where: { $0 === template }) == true else { return }
                let items = trackItems(tracks, title: content.title, playlistID: playlistID, albumID: albumID)
                let rows = items.prefix(CarPlayTemplateFactory.rowLimit).map(listItem)
                updateDetailHeader(template, content: content, tracks: tracks, playlistID: playlistID, albumID: albumID)
                template.emptyViewTitleVariants = ["暂无可播放内容"]
                template.updateSections(rows.isEmpty ? [] : [CPListSection(items: rows)])
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.connection == connection, controller?.templates.contains(where: { $0 === template }) == true else { return }
                Self.logger.error("Detail load failed: \(error.localizedDescription, privacy: .private)")
                let detail = CarPlayFeedPresentation.failureDetail(errors: [error.localizedDescription])
                template.updateSections([CPListSection(items: [retry("加载失败，轻点重试", detail: detail) { [weak self, weak template] in
                    guard let template else { return }
                    self?.loadTracks(template: template, content: content, playlistID: playlistID, albumID: albumID, load: load)
                }])])
            }
        }
    }

    private func updateDetailHeader(_ template: CPListTemplate, content: CarPlayDetailContent,
                                    tracks: [MusicTrackSnapshot]?, playlistID: String?, albumID: CatalogEntityID?) {
        detailHeader.update(template, content: content, count: tracks?.count,
                            scale: controller?.carTraitCollection.displayScale ?? 2) { [weak self] shuffled in
            guard let self, let tracks else { return }
            let queue = shuffled ? tracks.shuffled() : tracks
            guard let first = queue.first else { return }
            services.player.isShuffled = shuffled
            services.player.playCatalog(first, in: queue, context: services.context,
                originRemotePlaylistID: playlistID, originCatalogAlbumID: albumID, originTitle: content.title,
                onPrepared: playbackPreparedHandler())
        }
    }

    private func playbackPreparedHandler() -> @MainActor () -> Void {
        CarPlayPlaybackPresentation.completion(for: connection, currentConnection: { [weak self] in
            guard let self, controller != nil else { return nil }
            return connection
        }, present: { [weak self] in self?.showNowPlaying?() })
    }

    private func status(_ title: String) -> CPListItem {
        let row = CPListItem(text: title, detailText: nil)
        row.isEnabled = false
        return row
    }

    private func retry(_ title: String, detail: String, action: @escaping () -> Void) -> CPListItem {
        CarPlayTemplateFactory.action(title, detail: detail, symbol: "arrow.clockwise", perform: action)
    }

    private func noticeRow(_ notice: CarPlayFeedPresentation.Notice, action: @escaping () -> Void) -> CPListItem {
        if notice.canRetry { return retry(notice.title, detail: notice.detail ?? "", action: action) }
        return status(notice.title)
    }

    private func placeholder(_ symbol: String) -> UIImage { UIImage(systemName: symbol) ?? UIImage() }

    private func push(_ template: CPListTemplate) {
        configureNavigation?(template)
        controller?.pushTemplate(template, animated: true, completion: nil)
    }
}
#endif
