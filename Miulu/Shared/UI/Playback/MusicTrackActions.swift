import SwiftUI
import SwiftData

private struct MusicTrackActionsModifier: ViewModifier {
    let track: Track
    var asButton = false
    var currentPlaylist: LibraryPlaylistValue?
    var entry: LibraryEntryValue?
    var isNowPlaying = false
    var play: (() -> Void)?
    var onNavigate: ((Route) -> Void)?
    var onPresentationChange: (Bool) -> Void = { _ in }
    var additionalActions: [MusicMenuItem] = []
    @Environment(PlayerController.self) private var player
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @State private var share: MusicShareItem?
    @State private var lyricsShare: LyricsShareSession?
    @State private var playlistPicker: MusicPlaylistSelection?
    @State private var error: String?
    @State private var isWorking = false

    func body(content: Content) -> some View {
        Group {
            if asButton {
                MusicMenuButton(title: "更多歌曲操作", onPresentationChange: onPresentationChange, items: menuItems)
            } else {
                content.unhighlightedContextMenu { MusicMenuItems(items: menuItems()) }
            }
        }
        .musicShareSheet(item: $share)
        .sheet(item: $lyricsShare) { session in LyricsShareSheet(session: session) }
        .onChange(of: lyricsShare != nil) { _, presented in onPresentationChange(presented) }
        .sheet(item: $playlistPicker) { selection in MusicPlaylistPicker(selection: selection) }
        .alert("操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private var current: Track { snapshot.matchingTrack(track) ?? track }
    private func menuItems() -> [MusicMenuItem] {
        let value = current
        let favorite = value.isFavorite
        let inLibrary = snapshot.matchingTrack(track)?.isInLibrary == true
        var items: [MusicMenuItem] = [
            .group("quick", quick: true, [
                .button(inLibrary ? "已添加" : "添加", inLibrary ? "checkmark" : "plus.circle.fill", disabled: inLibrary || isWorking) {
                    perform { try await library.saveToLibrary([value], in: context) }
                },
                .button(favorite ? "取消收藏" : "收藏", favorite ? "star.fill" : "star", disabled: isWorking) {
                    perform { try await library.toggleFavorite(value, in: context) }
                },
                .button("分享", "square.and.arrow.up") { share = .track(value) }
            ]),
            .group("collection", [
                .button("添加到播放列表", "text.badge.plus") { playlistPicker = MusicPlaylistSelection(title: value.name, tracks: [value]) }
            ])
        ]
        if !isNowPlaying {
            let isPlaying = player.currentTrack?.libraryIdentity == value.libraryIdentity && player.isPlaying
            var queue: [MusicMenuItem] = [.button(isPlaying ? "暂停" : "播放", isPlaying ? "pause.fill" : "play.fill") {
                if let play { play() }
                else if isPlaying { player.toggle() }
                else { player.play(value, context: context) }
            }]
            if player.currentTrack?.libraryIdentity != value.libraryIdentity {
                queue += [
                    .button("插播", "text.line.first.and.arrowtriangle.forward") { player.enqueue([value], next: true, context: context) },
                    .button("随后播放", "text.line.last.and.arrowtriangle.forward") { player.enqueue([value], next: false, context: context) }
                ]
            }
            if value.playbackVariants.count > 1 {
                queue.append(.submenu("使用来源播放", "antenna.radiowaves.left.and.right", value.playbackVariants.map { variant in
                    .button(variant.source.displayName, "play.fill") { player.play(variant, context: context, preferredSource: variant.source) }
                }))
            }
            items.append(.group("queue", queue))
        }
#if os(iOS)
        let destinations = IOSPlayerTrackDestination.destinations(for: value)
        if !destinations.isEmpty {
            items.append(.group("navigation", destinations.map { destination in
                .button(destination.title, destination.symbol, subtitle: destination.subtitle) {
                    if let onNavigate { onNavigate(destination.route) }
                    else { navigate(destination.route) }
                }
            }))
        }
#endif
        items.append(.deferred("lyrics") {
            guard let document = await player.lyricsForSharing(value) else { return [] }
            return [.group("lyrics", [
                .button("分享歌词", "quote.bubble") {
                    let lineID = player.currentTrack?.libraryIdentity == value.libraryIdentity
                        ? document.currentLine(at: player.currentTime)?.id : nil
                    lyricsShare = LyricsShareSession(track: value, document: document, initialLineID: lineID)
                }
            ])]
        })
        if isNowPlaying, !player.isUsingYouTube {
            items.append(.submenu("音质 · \(player.preferredQuality.displayName)", "waveform", PlaybackQuality.allCases.map { quality in
                .button(quality.displayName, player.preferredQuality == quality ? "checkmark" : "", disabled: player.isSwitchingQuality) { player.selectPlaybackQuality(quality) }
            }))
        }
        if let currentPlaylist, let entry, currentPlaylist.canRemoveEntries {
            var editing: [MusicMenuItem] = []
            if currentPlaylist.canMoveEntries {
                let targets = library.eligibleDestinations(for: value, playlists: snapshot.playlistsByName, snapshot: snapshot)
                    .filter { $0.localID != currentPlaylist.localID && $0.canRemoveEntries }
                if !targets.isEmpty {
                    editing.append(.submenu("移动到播放列表", "arrow.right.square", targets.map { target in
                        .button(target.name, "music.note.list", id: target.localID.uuidString, disabled: isWorking) {
                            perform { try await library.move(entry, from: currentPlaylist, to: target, in: context) }
                        }
                    }))
                }
            }
            editing.append(.button("从歌单中移除", "trash", disabled: isWorking, destructive: true) {
                perform { try await library.remove(entry, from: currentPlaylist, in: context) }
            })
            items.append(.group("editing", editing))
        }
        if !additionalActions.isEmpty { items.append(.group("additional", additionalActions)) }
        return items
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }; isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do { try await action() }
            catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
    private func navigate(_ route: Route) {
        // Route locally through the app shell, including local-only entities.
        NotificationCenter.default.post(name: .musicNavigate, object: MusicNavigationRequest(route: route))
    }
}

struct MusicNavigationRequest { let route: Route }
extension Notification.Name { static let musicNavigate = Notification.Name("Miulu.navigate") }

extension View {
    func musicTrackContextMenu(_ track: Track, playlist: LibraryPlaylistValue? = nil,
                               entry: LibraryEntryValue? = nil, play: (() -> Void)? = nil,
                               additionalActions: [MusicMenuItem] = []) -> some View {
        modifier(MusicTrackActionsModifier(track: track, currentPlaylist: playlist, entry: entry, play: play,
                                          additionalActions: additionalActions))
    }
}
struct MusicTrackMenu: View {
    let track: Track
    var playlist: LibraryPlaylistValue?
    var entry: LibraryEntryValue?
    var isNowPlaying = false
    var play: (() -> Void)?
    var onNavigate: ((Route) -> Void)?
    var onPresentationChange: (Bool) -> Void = { _ in }
    var additionalActions: [MusicMenuItem] = []
    var body: some View {
        Color.clear.modifier(MusicTrackActionsModifier(track: track, asButton: true, currentPlaylist: playlist,
            entry: entry, isNowPlaying: isNowPlaying, play: play, onNavigate: onNavigate,
            onPresentationChange: onPresentationChange, additionalActions: additionalActions))
    }
}

struct TrackFavoriteButton: View {
    let track: Track
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @State private var error: String?
    @State private var working = false
    var body: some View {
        let value = snapshot.matchingTrack(track) ?? track
        Button {
            working = true
            Task { @MainActor in
                defer { working = false }
                do { try await library.toggleFavorite(value, in: context) }
                catch { self.error = error.localizedDescription }
            }
        } label: {
            Image(systemName: value.isFavorite ? "star.fill" : "star")
                .font(.system(size: 22, weight: .regular))
                .playbackControlTransition(symbol: value.isFavorite ? "star.fill" : "star")
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(working)
        .accessibilityLabel(value.isFavorite ? "取消收藏" : "收藏")
        .accessibilityIdentifier("nowPlayingFavorite")
        .alert("无法更新收藏", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
}

extension LibraryReadSnapshot {
    @MainActor func matchingTrack(_ track: Track) -> Track? {
        if let id = resolve(.track, id: track.localID), tracksByID[id] != nil { return displayTrack(id: id, reference: track.providerReference) }
        guard let id = trackIDsBySourceIdentity[track.sourceIdentity] else { return nil }
        return displayTrack(id: id, reference: track.providerReference)
    }
}
