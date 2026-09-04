import SwiftData
import SwiftUI

struct RadioView: View {
    private static let maximumRadioQueueLength = 500
    private static let sources: [CatalogSource] = [.netease, .qq]

    @Environment(PlayerController.self) private var player
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.modelContext) private var modelContext
    @State private var sourceStates: [CatalogSource: RadioSourceState] = [:]
    @State private var retryGenerations: [CatalogSource: UInt64] = [:]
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
        .task(id: loadTaskID(for: .netease)) {
            await loadRadioSections(taskID: loadTaskID(for: .netease))
        }
        .task(id: loadTaskID(for: .qq)) {
            await loadRadioSections(taskID: loadTaskID(for: .qq))
        }
        .navigationTitle("电台")
    }

    private func retry(_ source: CatalogSource) {
        retryGenerations[source, default: 0] &+= 1
    }

    private func loadRadioSections(taskID: RadioLoadTaskID) async {
        let source = taskID.source
        let contextID = sourceContextID(for: source)
        var state = sourceState(for: source)
        if state.contextID != contextID {
            state = RadioSourceState(contextID: contextID)
        }

        let loadID = UUID()
        state.phase = .loading
        state.loadID = loadID
        sourceStates[source] = state

        do {
            let sections = try await accounts.radioSections(for: source)
            try Task.checkCancellation()
            guard loadTaskID(for: source) == taskID,
                  sourceContextID(for: source) == contextID,
                  sourceStates[source]?.loadID == loadID else {
                return
            }

            sourceStates[source] = RadioSourceState(
                phase: sections.isEmpty ? .empty : .loaded,
                sections: sections,
                contextID: contextID
            )
        } catch is CancellationError {
            guard loadTaskID(for: source) == taskID,
                  sourceStates[source]?.loadID == loadID else {
                return
            }
            var cancelledState = sourceState(for: source)
            cancelledState.phase = cancelledState.sections.isEmpty ? .idle : .loaded
            cancelledState.loadID = nil
            sourceStates[source] = cancelledState
        } catch {
            guard loadTaskID(for: source) == taskID,
                  sourceContextID(for: source) == contextID,
                  sourceStates[source]?.loadID == loadID else {
                return
            }
            var failedState = sourceState(for: source)
            failedState.phase = .failed(error.localizedDescription)
            failedState.loadID = nil
            sourceStates[source] = failedState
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
        guard let state = sourceStates[source],
              state.contextID == sourceContextID(for: source) else {
            return RadioSourceState(contextID: sourceContextID(for: source))
        }
        return state
    }

    private func sourceContextID(for source: CatalogSource) -> String {
        let accountID = accounts.account(for: source)?.id ?? "signed-out"
        return "\(source.rawValue):\(accountID):\(accounts.sessionVersion(for: source))"
    }

    private func loadTaskID(for source: CatalogSource) -> RadioLoadTaskID {
        RadioLoadTaskID(
            source: source,
            accountID: accounts.account(for: source)?.id,
            sessionVersion: accounts.sessionVersion(for: source),
            retryGeneration: retryGenerations[source, default: 0]
        )
    }
}

private struct RadioLoadTaskID: Hashable {
    let source: CatalogSource
    let accountID: String?
    let sessionVersion: UInt64
    let retryGeneration: UInt64
}

private enum RadioLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case empty
    case failed(String)
}

private struct RadioSourceState {
    var phase: RadioLoadPhase = .idle
    var sections: [MusicRadioSectionSnapshot] = []
    var contextID: String
    var loadID: UUID?
}

private struct RadioPageHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("电台")
                .font(.largeTitle.weight(.bold))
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
            SourceBadge(source: source)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        switch state.phase {
        case .idle:
            RadioLoadingRow(title: "准备加载\(sourceTitle)…")
        case .loading:
            RadioLoadingRow(title: "正在加载\(sourceTitle)…")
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
