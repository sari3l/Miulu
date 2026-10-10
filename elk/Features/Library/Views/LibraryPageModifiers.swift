import SwiftUI
import SwiftData

extension View {
    func librarySearch(_ text: Binding<String>, prompt: String) -> some View {
#if os(macOS)
        toolbar {
            ToolbarSpacer(.flexible, placement: .principal)
                .hidden()
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                LibraryToolbarSearchField(text: text, prompt: prompt)
                    .frame(width: 220)
            }
        }
#else
        searchable(text: text, prompt: Text(prompt))
#endif
    }

    func loadLibraryPlaylists() -> some View {
        modifier(LibraryPlaylistLoadingModifier())
    }
}

private struct LibraryPlaylistLoadingModifier: ViewModifier {
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    private var playlists: [LibraryPlaylistValue] { libraryRead.playlists }
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var revision = 0

    private var pending: [LibraryPlaylistValue] {
        playlists.filter { $0.ownership == .account && $0.kind != .recentlyPlayed && $0.lastSyncedAt == nil }
    }

    func body(content: Content) -> some View {
        content
            .task(id: playlists.filter { $0.ownership == .account }.map { $0.localID.uuidString }.sorted().joined() + "-\(revision)") {
                isLoading = true
                errorMessage = nil
                defer { isLoading = false }
                do { try await library.prepareLibrary(in: context) }
                catch is CancellationError { return }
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
