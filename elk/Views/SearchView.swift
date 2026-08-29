import SwiftData
import SwiftUI

struct SearchView: View {
    @Environment(SearchState.self) private var search

    var body: some View {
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
            } else {
                NoMusicAccountPrompt()
            }
        }
        .navigationTitle("搜索")
#if !os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if search.showsSourceSwitcher {
                HStack {
                    Spacer(minLength: 0)
                    SearchSourceSwitcher(
                        selection: Bindable(search).selectedSource,
                        sources: search.loggedInSources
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
        HStack(spacing: 2) {
            ForEach(sources) { source in
                Button {
                    selection = source
                } label: {
                    Text(source.displayName)
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background {
                            if selection == source {
                                Capsule()
                                    .fill(.background.opacity(0.9))
                                    .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(source.displayName)
                .accessibilityLabel(source.displayName)
                .accessibilityAddTraits(selection == source ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.quaternary.opacity(0.55), in: Capsule())
        .fixedSize()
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

private struct NoMusicAccountPrompt: View {
    var body: some View {
        ContentUnavailableView(
            "未登录音乐账号",
            systemImage: "person.crop.circle.badge.exclamationmark",
            description: Text("登录网易云音乐、QQ 音乐或 Spotify 后即可搜索")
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
                SearchResultSection(
                    title: result.source.displayName,
                    systemImage: result.source.systemImage
                ) {
                    RemoteSourceResults(result: result)
                }
            }

            if showsEmptyState {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, minHeight: 280)
            }

            GDStudioAttribution()
        }
        .padding(20)
    }

    private var showsEmptyState: Bool {
        guard !isLoading else { return false }
        return remoteResults.isEmpty
            || remoteResults.allSatisfy { $0.tracks.isEmpty && $0.errorMessage == nil }
    }
}

private struct SearchResultSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.bold))
            content
        }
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
    }
}

private struct RemoteTrackRow: View {
    let result: CatalogSearchTrack

    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext
    @State private var isShowingPersistenceError = false
    @State private var persistenceError = ""

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                ArtworkView(
                    seed: "\(result.source.rawValue)-\(result.title)",
                    url: result.directArtworkURL,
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

                Text(result.source.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())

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

private struct GDStudioAttribution: View {
    var body: some View {
        HStack(spacing: 4) {
            Text("搜索与备用音源由")
            Link("GD 音乐台", destination: URL(string: "https://music.gdstudio.xyz")!)
            Text("提供")
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 8)
    }
}

private extension CatalogSource {
    var systemImage: String {
        switch self {
        case .mock: "music.note.house"
        case .netease: "waveform.circle"
        case .qq: "music.note.tv"
        case .spotify: "dot.radiowaves.left.and.right"
        }
    }
}
