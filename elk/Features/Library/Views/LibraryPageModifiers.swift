import SwiftUI
import SwiftData

extension View {
    func librarySearch(_ text: Binding<String>, prompt: String) -> some View {
        toolbar {
            ToolbarSpacer(.flexible, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchField(text: text, prompt: LocalizedStringKey(prompt), clearAccessibilityLabel: "清除搜索")
                    .foregroundStyle(.primary)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    func loadLibraryPlaylists() -> some View {
        modifier(LibraryPlaylistLoadingModifier())
    }
}

private struct LibraryPlaylistLoadingModifier: ViewModifier {
    @Query private var playlists: [Playlist]
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var revision = 0

    private var pending: [Playlist] {
        playlists.filter { $0.ownership == .account && $0.kind != .recentlyPlayed && $0.lastSyncedAt == nil }
    }

    func body(content: Content) -> some View {
        content
            .task(id: playlists.filter { $0.ownership == .account }.map { $0.localID.uuidString }.sorted().joined() + "-\(revision)") {
                isLoading = true
                errorMessage = nil
                defer { isLoading = false }
                do { try library.prepareLibrary(in: context) }
                catch { errorMessage = error.localizedDescription }
                for playlist in pending {
                    guard !Task.isCancelled else { return }
                    do {
                        try await library.refreshAccountPlaylist(playlist, context: context, forceRefresh: true)
                    } catch is CancellationError {
                        return
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    if isLoading {
                        ProgressView().controlSize(.small).help("正在载入歌单中的歌曲")
                    } else if let errorMessage {
                        Button("重试载入歌单", systemImage: "arrow.clockwise") { revision += 1 }
                            .help(errorMessage)
                    }
                }
            }
    }
}
