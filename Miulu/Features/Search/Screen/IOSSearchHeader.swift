#if os(iOS)
import SwiftUI

/// Keep title, field and scope in one layout instead of splitting the title
/// into scroll content and the field into a different navigation-bar host.
struct IOSSearchHeader: View {
    @FocusState.Binding var isSearchFocused: Bool
    let onSubmit: () -> Void
    @Environment(SearchState.self) private var search
    @State private var access = AppleMusicAccess.shared
    @State private var showsAppleMusic = false

    var body: some View {
        @Bindable var search = search
        VStack(spacing: 12) {
            MobileMusicPageHeader(title: "搜索")
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("歌曲、艺人、歌词", text: $search.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isSearchFocused)
                        .onSubmit(onSubmit)
                        .accessibilityIdentifier("music-search-field")
                    if !search.text.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { search.text = "" }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 44)
                    }
                }
                .padding(.leading, 16).padding(.trailing, 8)
                .frame(minHeight: 48)
                .glassEffect(.regular.interactive(), in: .capsule)
                if isSearchFocused {
                    Button("取消搜索", systemImage: "xmark") {
                        search.text = ""
                        isSearchFocused = false
                    }
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
            .buttonStyle(.plain)
            Picker("搜索范围", selection: $search.scope) {
                ForEach(MusicSearchScope.allCases) { scope in Text(scope.rawValue).tag(scope) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("search-scope")
            appleMusicStatus
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
        .background(.background)
        .sheet(isPresented: $showsAppleMusic) { AppleMusicAccountPopover() }
    }

    @ViewBuilder private var appleMusicStatus: some View {
        if search.scope == .channels, search.activeSources.contains(.appleMusic) {
            if !access.isAuthorized {
                statusRow("Apple Music 尚未授权", action: "连接") { showsAppleMusic = true }
            } else if search.remoteResults.contains(where: { $0.source == .appleMusic && $0.errorMessage != nil }) {
                statusRow("Apple Music 暂时无法搜索", action: "重试") { search.retrySearch() }
            }
        }
    }

    private func statusRow(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(text).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(action, action: perform)
        }
        .font(.subheadline)
        .accessibilityIdentifier("apple-music-search-status")
    }
}
#endif
