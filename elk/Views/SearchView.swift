import SwiftData
import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
        @Bindable var search = search

        ScrollView {
            if let source = search.activeSource {
                if query.isEmpty {
                    SourceSearchPrompt(
                        source: source
                    )
                } else {
                    SearchResultsContent(
                        query: query,
                        source: source,
                        remoteResults: search.remoteResults,
                        isLoading: search.isLoading
                    )
                }
            }
        }
        .navigationTitle("搜索")
#if !os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if search.showsSourceSwitcher {
                HStack {
                    Spacer(minLength: 0)
                    SearchSourceSwitcher(
                        selection: $search.selectedSource,
                        sources: search.availableSources
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
#endif
        .task(id: search.request) {
            await search.refreshRemoteResults()
        }
    }

    private var query: String {
        search.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

struct SearchSourceSwitcher: View {
    @Binding var selection: CatalogSource?
    let sources: [CatalogSource]

    var body: some View {
        Picker("音乐来源", selection: $selection) {
            ForEach(sources) { source in
                Text(source.displayName)
                    .tag(source as CatalogSource?)
            }
        }
        .pickerStyle(.palette)
        .labelsHidden()
        .accessibilityLabel("搜索音乐来源")
        .glassEffect()
    }
}

private struct SourceSearchPrompt: View {
    let source: CatalogSource

    var body: some View {
        ContentUnavailableView(
            "搜索\(source.displayName)",
            systemImage: source.systemImage,
            description: Text("在搜索框中输入歌曲、艺人或歌词关键词")
        )
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}

private struct SearchResultsContent: View {
    let query: String
    let source: CatalogSource
    let remoteResults: [SourceSearchResult]
    let isLoading: Bool

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 24) {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在搜索\(source.displayName)…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            ForEach(remoteResults) { result in
                RemoteSourceResults(result: result)
            }

            if showsEmptyState {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, minHeight: 280)
            }

            Text("搜索与播放由当前所选音乐服务提供")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8)
        }
        .padding(20)
    }

    private var showsEmptyState: Bool {
        guard !isLoading else { return false }
        return remoteResults.isEmpty
            || remoteResults.allSatisfy { $0.tracks.isEmpty && $0.errorMessage == nil }
    }
}

private struct RemoteSourceResults: View {
    let result: SourceSearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let errorMessage = result.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if result.tracks.isEmpty {
                Text("没有找到歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(result.tracks) { track in
                    RemoteTrackRow(result: track)
                    Divider()
                }
            }
        }
        .task(id: artworkPrefetchID) {
            let requests = artworkPrefetchRequests
            guard !requests.isEmpty else { return }
            await PyncmdArtworkCache.shared.prefetch(
                requests,
                maxConcurrent: 3
            )
        }
    }

    private var artworkPrefetchID: [String] {
        artworkPrefetchRequests.compactMap(\.reference)
    }

    private var artworkPrefetchRequests: [PyncmdArtworkRequest] {
        guard result.source == .joox else { return [] }

        var seen = Set<String>()
        return result.tracks.compactMap { track in
            guard let reference = track.artworkReference,
                  let request = PyncmdArtworkRequest(reference: reference),
                  seen.insert(reference).inserted
            else {
                return nil
            }
            return request
        }
    }
}

private struct RemoteTrackRow: View {
    let result: CatalogSearchTrack

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var isShowingPersistenceError = false
    @State private var persistenceError = ""

    var body: some View {
        Button {
            play()
        } label: {
            HStack(spacing: 12) {
                ArtworkView(
                    seed: "\(result.source.rawValue)-\(result.title)",
                    url: result.artworkReference,
                    cornerRadius: 5,
                    showsNote: false
                )
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(result.title)
                        .foregroundStyle(isCurrent ? Color.pink : .primary)
                        .lineLimit(1)
                    Text(result.artistName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if result.duration > 0 {
                    Text(result.duration.mmss)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放\(result.title)，\(result.artistName)，来源\(result.source.displayName)")
        .alert("无法保存歌曲", isPresented: $isShowingPersistenceError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(persistenceError)
        }
    }

    private var isCurrent: Bool {
        player.currentTrack?.source == result.source
            && player.currentTrack?.externalID == result.playbackID
    }

    private func play() {
        do {
            let track = try CatalogSearchImporter.track(from: result, in: modelContext)
            try modelContext.save()
            player.play(track, context: modelContext)
        } catch {
            modelContext.rollback()
            persistenceError = error.localizedDescription
            isShowingPersistenceError = true
        }
    }
}
