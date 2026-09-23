import SwiftUI

extension View {
    @ViewBuilder
    func mobileMusicToolbar(showsSettings: Bool = false) -> some View {
#if os(iOS)
        modifier(MobileMusicToolbarModifier(showsSettings: showsSettings))
#else
        self
#endif
    }
}

#if os(iOS)
private struct MobileMusicToolbarModifier: ViewModifier {
    let showsSettings: Bool
    @State private var isShowingSettings = false

    func body(content: Content) -> some View {
        content
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                if showsSettings {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("设置", systemImage: "gearshape") {
                            isShowingSettings = true
                        }
                        .tint(.primary)
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    MobileMusicAccountButton(source: .qq)
                    MobileMusicAccountButton(source: .netease)
                }
            }
            .sheet(isPresented: $isShowingSettings) {
                MobileSettingsView()
            }
    }
}

private struct MobileMusicAccountButton: View {
    let source: CatalogSource
    @Environment(MusicAccountStore.self) private var accounts

    private var isLoggedIn: Bool { accounts.account(for: source) != nil }

    var body: some View {
        Button {
            accounts.requestLogin(for: source)
        } label: {
            Group {
                if source == .qq {
                    Image("QQMusicLogo")
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .saturation(isLoggedIn ? 1 : 0)
                        .brightness(isLoggedIn ? 0 : -0.12)
                        .opacity(isLoggedIn ? 1 : 0.72)
                } else {
                    Image("NeteaseMusicLogo")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(
                            isLoggedIn ? Color(red: 0.91, green: 0.06, blue: 0.10) : Color.secondary
                        )
                }
            }
            .frame(width: 23, height: 23)
            .frame(minWidth: 32, minHeight: 32)
        }
        .accessibilityLabel("登录\(source.displayName)")
        .accessibilityValue(isLoggedIn ? "已登录" : "未登录")
        .accessibilityHint("打开扫码登录")
    }
}
#endif
