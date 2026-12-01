#if os(iOS)
import SwiftUI

struct PlaylistAddMusicSheet: View {
    let session: PlaylistAddSession
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerController.self) private var player
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.systemAppColorScheme) private var systemColorScheme
    @State private var scope = MusicSearchScope.library
    @State private var query = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Picker("搜索范围", selection: $scope) {
                        ForEach(MusicSearchScope.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("playlist-music-scope")
                    if scope == .library {
                        LibraryMusicSearchContent(query: query.trimmingCharacters(in: .whitespacesAndNewlines), session: session)
                        if query.isEmpty { PlaylistSuggestionsView(session: session, presentation: .searchSection) }
                    } else {
                        PlaylistChannelBrowser(query: query.trimmingCharacters(in: .whitespacesAndNewlines), session: session)
                    }
                }
                .padding(20)
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "歌曲、专辑、播放列表")
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("添加到“\(session.playlist.name)”")
            .navigationBarTitleDisplayMode(.inline)
            .playlistMusicConfirmation()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") {
                        session.cancel()
                        player.stopAudition()
                        dismiss()
                    }
                    .accessibilityIdentifier("playlist-music-close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if session.isSaving {
                    ProgressView("正在更新歌单…").padding().frame(maxWidth: .infinity).background(.bar)
                }
            }
        }
        .environment(session)
        .environment(\.playlistMusicDismissAction, dismiss)
        .preferredColorScheme(appTheme == .northern ? .dark : systemColorScheme)
        .tint(appTheme.accentText(in: colorScheme))
        .interactiveDismissDisabled(session.isSaving)
        .onDisappear { player.stopAudition() }
        .alert("操作失败", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("好") { session.errorMessage = nil }
        } message: { Text(session.errorMessage ?? "") }
    }
}

extension EnvironmentValues {
    @Entry var playlistMusicDismissAction: DismissAction? = nil
}

private struct PlaylistMusicConfirmation: ViewModifier {
    @Environment(\.playlistMusicDismissAction) private var dismiss
    @Environment(PlaylistAddSession.self) private var session
    @Environment(PlayerController.self) private var player

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("确认", systemImage: "checkmark") {
                    session.cancel()
                    player.stopAudition()
                    dismiss?()
                }
                .accessibilityIdentifier("playlist-music-done")
            }
        }
    }
}

extension View {
    func playlistMusicConfirmation() -> some View { modifier(PlaylistMusicConfirmation()) }
}

struct PlaylistAddMusicRow: View {
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 20, weight: .regular))
                    .frame(width: 52, height: 52)
                    .background(.quaternary, in: .rect(cornerRadius: 6))
                Text("添加音乐").font(.subheadline.weight(.semibold))
                Spacer()
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityIdentifier("playlist-add-music")
    }
}
#endif
