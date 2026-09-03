import SwiftUI
import SwiftData

struct RadioView: View {
    private static let maximumRadioQueueLength = 500

    @Environment(PlayerController.self) private var player
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @State private var recommendationStates: [
        CatalogSource: RadioSourceRecommendationState
    ] = [:]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                RadioPageHeader()

                RadioAccountRecommendationSection(
                    source: .netease,
                    account: accounts.account(for: .netease),
                    state: recommendationState(for: .netease),
                    login: { accounts.requestLogin(for: .netease) },
                    retry: { retryRecommendations(for: .netease) },
                    playDailyMix: { playDailyMix(for: .netease) },
                    playPlaylist: play
                )

                RadioAccountRecommendationSection(
                    source: .qq,
                    account: accounts.account(for: .qq),
                    state: recommendationState(for: .qq),
                    login: { accounts.requestLogin(for: .qq) },
                    retry: { retryRecommendations(for: .qq) },
                    playDailyMix: { playDailyMix(for: .qq) },
                    playPlaylist: play
                )
            }
            .padding(.bottom, 20)
        }
        .task(id: recommendationTaskID(for: .netease)) {
            await loadRecommendations(
                for: .netease,
                accountID: recommendationAccountID(for: .netease),
                sessionVersion: accounts.sessionVersion(for: .netease)
            )
        }
        .task(id: recommendationTaskID(for: .qq)) {
            await loadRecommendations(
                for: .qq,
                accountID: recommendationAccountID(for: .qq),
                sessionVersion: accounts.sessionVersion(for: .qq)
            )
        }
        .navigationTitle("电台")
    }

    private func playDailyMix(for source: CatalogSource) {
        let tracks = recommendationState(for: source).tracks
        guard let first = tracks.first else { return }
        player.play(
            first,
            in: tracks,
            context: modelContext,
            originTitle: "\(source.displayName)每日推荐"
        )
    }

    private func play(_ playlist: MusicPlaylistSnapshot) async throws {
        let snapshots = try await accounts.playlistTracks(for: playlist)
        do {
            let queue = try importTracks(
                Array(snapshots.prefix(Self.maximumRadioQueueLength))
            )
            guard let first = queue.first else {
                throw MusicServiceError.streamUnavailable
            }
            try modelContext.save()
            player.play(
                first,
                in: queue,
                context: modelContext,
                originRemotePlaylistID: playlist.id,
                originTitle: playlist.title
            )
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func retryRecommendations(for source: CatalogSource) {
        Task {
            await loadRecommendations(
                for: source,
                accountID: recommendationAccountID(for: source),
                sessionVersion: accounts.sessionVersion(for: source),
                forceRefresh: true
            )
        }
    }

    private func loadRecommendations(
        for source: CatalogSource,
        accountID: String?,
        sessionVersion: UInt64,
        forceRefresh: Bool = false
    ) async {
        guard let accountID else {
            recommendationStates[source] = RadioSourceRecommendationState()
            return
        }

        var state = recommendationState(for: source)
        if state.loadedAccountID != accountID
            || state.loadedSessionVersion != sessionVersion {
            state = RadioSourceRecommendationState(
                loadedAccountID: accountID,
                loadedSessionVersion: sessionVersion
            )
        }
        let loadID = UUID()
        state.phase = .loading
        state.loadID = loadID
        recommendationStates[source] = state

        do {
            let recommendations = try await accounts.homeRecommendations(
                for: source,
                forceRefresh: forceRefresh
            )
            try Task.checkCancellation()
            guard recommendationAccountID(for: source) == accountID,
                  accounts.sessionVersion(for: source) == sessionVersion,
                  recommendationStates[source]?.loadID == loadID else {
                return
            }

            let tracks = transientTracks(Array(recommendations.tracks.prefix(30)))
            recommendationStates[source] = RadioSourceRecommendationState(
                phase: recommendations.playlists.isEmpty && tracks.isEmpty
                    ? .empty
                    : .loaded,
                playlists: recommendations.playlists,
                tracks: tracks,
                loadedAccountID: accountID,
                loadedSessionVersion: sessionVersion,
                loadID: nil
            )
        } catch is CancellationError {
            guard recommendationAccountID(for: source) == accountID,
                  accounts.sessionVersion(for: source) == sessionVersion,
                  var cancelledState = recommendationStates[source],
                  cancelledState.loadID == loadID else {
                return
            }
            cancelledState.phase = .idle
            cancelledState.loadID = nil
            recommendationStates[source] = cancelledState
            return
        } catch {
            guard recommendationAccountID(for: source) == accountID,
                  accounts.sessionVersion(for: source) == sessionVersion,
                  recommendationStates[source]?.loadID == loadID else {
                return
            }
            var failedState = recommendationState(for: source)
            failedState.phase = .failed(error.localizedDescription)
            failedState.loadID = nil
            recommendationStates[source] = failedState
        }
    }

    private func recommendationState(
        for source: CatalogSource
    ) -> RadioSourceRecommendationState {
        guard let state = recommendationStates[source],
              state.loadedAccountID == recommendationAccountID(for: source),
              state.loadedSessionVersion == accounts.sessionVersion(for: source) else {
            return RadioSourceRecommendationState()
        }
        return state
    }

    private func recommendationAccountID(for source: CatalogSource) -> String? {
        accounts.account(for: source)?.id
    }

    private func recommendationTaskID(for source: CatalogSource) -> String {
        let accountID = recommendationAccountID(for: source) ?? "signed-out"
        return "\(source.rawValue):\(accountID):\(accounts.sessionVersion(for: source))"
    }

    private func importTracks(_ snapshots: [MusicTrackSnapshot]) throws -> [Track] {
        var imported: [Track] = []
        for snapshot in snapshots {
            try Task.checkCancellation()
            let track = try CatalogSearchImporter.track(from: snapshot, in: modelContext)
            let playbackID = track.playbackID
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !playbackID.isEmpty || track.streamURL?.isEmpty == false else { continue }
            imported.append(track)
        }
        return imported
    }

    private func transientTracks(_ snapshots: [MusicTrackSnapshot]) -> [Track] {
        snapshots.compactMap { snapshot in
            let playbackID = snapshot.playbackID
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !playbackID.isEmpty else { return nil }
            return Track(
                source: snapshot.source,
                providerID: snapshot.catalogID,
                playbackID: playbackID,
                providerType: snapshot.providerType,
                name: snapshot.title,
                artistNames: snapshot.artists,
                albumID: snapshot.albumSnapshot?.providerID,
                albumName: snapshot.album,
                pictureID: snapshot.artworkReference,
                lyricID: snapshot.lyricID,
                duration: snapshot.duration,
                isInLibrary: false
            )
        }
    }
}

private struct RadioPageHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("账号电台")
                .font(.largeTitle.weight(.bold))
            Text("优先同步登录账号的每日推荐与个性化歌单")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }
}

private enum RadioRecommendationLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case empty
    case failed(String)
}

private struct RadioSourceRecommendationState {
    var phase: RadioRecommendationLoadPhase = .idle
    var playlists: [MusicPlaylistSnapshot] = []
    var tracks: [Track] = []
    var loadedAccountID: String?
    var loadedSessionVersion: UInt64?
    var loadID: UUID?
}

private struct RadioAccountRecommendationSection: View {
    let source: CatalogSource
    let account: MusicSourceAccount?
    let state: RadioSourceRecommendationState
    let login: () -> Void
    let retry: () -> Void
    let playDailyMix: () -> Void
    let playPlaylist: (MusicPlaylistSnapshot) async throws -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            header

            if account == nil {
                RadioStatusCard(
                    systemImage: "person.crop.circle.badge.plus",
                    title: "尚未登录\(source.displayName)",
                    message: "登录后可在这里同步账号的个性化推荐。",
                    actionTitle: "登录",
                    action: login
                )
            } else {
                loadStatus

                if let firstTrack = state.tracks.first {
                    RadioDailyMixCard(
                        source: source,
                        firstTrack: firstTrack,
                        tracks: state.tracks,
                        play: playDailyMix
                    )
                    .padding(.horizontal, 20)
                }

                if !state.playlists.isEmpty {
                    Shelf(title: "为你推荐的歌单", items: state.playlists) { playlist in
                        RemotePlaylistPlayableCard(
                            playlist: playlist,
                            playPlaylist: playPlaylist
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sourceTitle)
                    .font(.title2.weight(.bold))
                Text(accountDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            SourceBadge(source: source)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var loadStatus: some View {
        switch state.phase {
        case .idle:
            RadioLoadingRow(title: "准备同步\(source.displayName)推荐…")
        case .loading:
            RadioLoadingRow(title: "正在同步\(source.displayName)推荐…")
        case .loaded:
            EmptyView()
        case .empty:
            RadioStatusCard(
                systemImage: "music.note.list",
                title: "暂无个性化推荐",
                message: "\(source.displayName)暂时没有返回推荐内容。",
                actionTitle: "重试",
                action: retry
            )
        case .failed(let message):
            RadioStatusCard(
                systemImage: "exclamationmark.triangle",
                title: "\(source.displayName)推荐同步失败",
                message: message,
                actionTitle: "重试",
                action: retry
            )
        }
    }

    private var sourceTitle: String {
        switch source {
        case .netease: "网易云账号推荐"
        case .qq: "QQ 音乐账号推荐"
        default: "\(source.displayName)账号推荐"
        }
    }

    private var accountDescription: String {
        guard let account else { return "连接账号以同步个性化内容" }
        return "已连接 · \(account.nickname)"
    }
}

private struct RadioLoadingRow: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct RadioStatusCard: View {
    let systemImage: String
    let title: String
    let message: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            Spacer(minLength: 12)

            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("\(actionTitle)\(title)")
        }
        .padding(14)
        .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 12))
        .padding(.horizontal, 20)
    }
}

private struct RadioDailyMixCard: View {
    let source: CatalogSource
    let firstTrack: Track
    let tracks: [Track]
    let play: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        Button(action: playbackAction) {
            HStack(spacing: 14) {
                ArtworkView(
                    seed: firstTrack.sourceIdentity,
                    url: firstTrack.coverURL,
                    cornerRadius: 10,
                    targetSize: 180
                )
                .frame(width: 92, height: 92)

                VStack(alignment: .leading, spacing: 5) {
                    Label(mixTitle, systemImage: "sparkles")
                        .font(.headline)
                    Text("\(tracks.count) 首个性化曲目 · \(source.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("从 \(firstTrack.name) 开始播放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                Group {
                    if playbackState.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(
                            systemName: playbackState.isPlaying
                                ? "pause.fill"
                                : "play.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(.white)
                    }
                }
                .frame(width: 38, height: 38)
                .background(.tint, in: Circle())
                .accessibilityHidden(true)
            }
            .padding(12)
            .contentShape(.rect)
            .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(playbackState.isLoading)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
    }

    private var mixTitle: String {
        source == .netease ? "每日推荐" : "为你推荐"
    }

    private var playbackState: MediaCardPlaybackState {
        guard isCurrent else { return .idle }
        if player.isResolving { return .loading }
        return player.isPlaying ? .playing : .paused
    }

    private var isCurrent: Bool {
        guard tracks.count == player.queue.count,
              let currentTrack = player.currentTrack,
              tracks.contains(where: { matches($0, currentTrack) }) else {
            return false
        }

        return zip(tracks, player.queue).allSatisfy { pair in
            matches(pair.0, pair.1)
        }
    }

    private func matches(_ lhs: Track, _ rhs: Track) -> Bool {
        lhs.source == rhs.source && lhs.playbackID == rhs.playbackID
    }

    private func playbackAction() {
        guard isCurrent else {
            play()
            return
        }

        if !player.isPlaying, player.progress >= 0.999 {
            play()
        } else {
            player.toggle()
        }
    }

    private var accessibilityLabel: String {
        playbackState.isPlaying
            ? "暂停\(mixTitle)"
            : "播放\(mixTitle)，共\(tracks.count)首"
    }

    private var accessibilityValue: String {
        switch playbackState {
        case .idle: "未播放"
        case .loading: "正在加载"
        case .playing: "正在播放"
        case .paused: "已暂停"
        }
    }

    private var accessibilityHint: String {
        playbackState.isPlaying
            ? "暂停播放"
            : "播放\(source.displayName)推荐队列"
    }
}
