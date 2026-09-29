import SwiftData
import SwiftUI

struct RadioView: View {
    private static let maximumRadioQueueLength = 500
    private static let sources: [CatalogSource] = [.netease, .qq]

    @Environment(PlayerController.self) private var player
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @Environment(RadioContentStore.self) private var content
    @State private var playbackRequestID: UUID?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                RadioPageHeader()

                ForEach(Self.sources, id: \.self) { source in
                    RadioProviderSection(
                        source: source,
                        state: sourceState(for: source),
                        retry: { retry(source) },
                        login: { accounts.requestLogin(for: source) },
                        playStation: play
                    )
                }
            }
            .padding(.bottom, 20)
        }
        .task(id: sourceContextID(for: .netease)) { await load(.netease) }
        .task(id: sourceContextID(for: .qq)) { await load(.qq) }
        .refreshable {
            async let netease: Void = load(.netease, forceRefresh: true)
            async let qq: Void = load(.qq, forceRefresh: true)
            _ = await (netease, qq)
        }
        .navigationTitle("电台")
    }

    private func retry(_ source: CatalogSource) {
        Task { await load(source, forceRefresh: true) }
    }

    private func load(_ source: CatalogSource, forceRefresh: Bool = false) async {
        await content.load(source: source, contextID: sourceContextID(for: source), forceRefresh: forceRefresh) {
            try await accounts.radioSections(for: source)
        }
    }

    private func play(_ station: MusicRadioStationSnapshot) async throws {
        let requestID = UUID()
        playbackRequestID = requestID
        do {
            let snapshots = try await accounts.radioTracks(for: station)
            try Task.checkCancellation()
            guard playbackRequestID == requestID else {
                throw CancellationError()
            }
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
                originRemotePlaylistID: station.id,
                originTitle: station.title
            )
            playbackRequestID = nil
        } catch {
            if playbackRequestID == requestID {
                modelContext.rollback()
                playbackRequestID = nil
            }
            throw error
        }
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

    private func sourceState(for source: CatalogSource) -> RadioSourceState {
        content.state(for: source, contextID: sourceContextID(for: source))
    }

    private func sourceContextID(for source: CatalogSource) -> String {
        let accountID = accounts.account(for: source)?.id ?? "signed-out"
        return "\(source.rawValue):\(accountID):\(accounts.sessionVersion(for: source))"
    }

}

private struct RadioPageHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
#if !os(iOS)
            Text("电台")
                .font(.largeTitle.weight(.bold))
#endif
            Text("发现网易云播客与 QQ 音乐电台")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct RadioProviderSection: View {
    let source: CatalogSource
    let state: RadioSourceState
    let retry: () -> Void
    let login: () -> Void
    let playStation: (MusicRadioStationSnapshot) async throws -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            header
            status

            ForEach(state.sections) { section in
                Shelf(title: section.title, items: section.radios) { station in
                    RadioStationPlayableCard(
                        station: station,
                        contextID: state.contextID,
                        playStation: playStation,
                        login: login
                    )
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
                Text(sourceDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        switch state.phase {
        case .idle, .loading:
            if state.sections.isEmpty { RadioShelfSkeleton() }
        case .loaded:
            EmptyView()
        case .empty:
            RadioStatusCard(
                systemImage: "dot.radiowaves.left.and.right",
                title: "暂无电台内容",
                message: "\(source.displayName)暂时没有返回可用电台。",
                actionTitle: "重试",
                action: retry
            )
        case .failed(let message):
            RadioStatusCard(
                systemImage: "exclamationmark.triangle",
                title: "\(sourceTitle)加载失败",
                message: message,
                actionTitle: "重试",
                action: retry
            )
        }
    }

    private var sourceTitle: String {
        switch source {
        case .netease: "网易云播客"
        case .qq: "QQ 音乐电台"
        default: "\(source.displayName)电台"
        }
    }

    private var sourceDescription: String {
        switch source {
        case .netease: "公开播客与声音节目，无需登录即可浏览"
        case .qq: "按真实分类浏览公开电台，部分个性化频道需要登录"
        default: "浏览公开电台内容"
        }
    }
}

private struct RadioShelfSkeleton: View {
    private struct Item: Identifiable { let id: Int }

    var body: some View {
        SkeletonLoadingGroup {
            VStack(alignment: .leading, spacing: 12) {
                SkeletonBlock(cornerRadius: 4, isAnimated: false)
                    .frame(width: 120, height: 23).padding(.horizontal, 20)
                Shelf(title: "", items: (0..<6).map { Item(id: $0) }) { _ in
                    MediaCardSkeleton()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载电台")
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
