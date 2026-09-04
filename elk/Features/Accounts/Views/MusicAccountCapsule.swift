#if os(macOS)
import SwiftUI

struct MusicAccountCapsule: View {
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredSource: CatalogSource?
    @State private var presentedSource: CatalogSource?
    @State private var logoState = AccountLoginState.signedOut
    @State private var ambienceState = AccountLoginState.signedOut
    @FocusState private var focusedSource: CatalogSource?

    private enum Metrics {
        static let height: CGFloat = 44
        static let logoSize: CGFloat = 23
        static let separatorInset: CGFloat = 6
        static let separatorTilt: CGFloat = 6.8
        static let hoverRadius: CGFloat = 74
    }

    var body: some View {
        ZStack {
            Capsule()
                .fill(brandAmbience)

            hoverHighlight

            AccountCapsuleSeparator(
                verticalInset: Metrics.separatorInset,
                tilt: Metrics.separatorTilt
            )
                .stroke(separatorStyle, lineWidth: 0.65)
                .allowsHitTesting(false)

            HStack(spacing: 0) {
                MusicSourceLogo(source: .netease, isLoggedIn: logoState.netease)
                    .frame(maxWidth: .infinity)

                MusicSourceLogo(source: .qq, isLoggedIn: logoState.qq)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: Metrics.logoSize)
            .padding(.horizontal, 7)
            .allowsHitTesting(false)

            hitAreas
        }
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.height)
        .clipShape(Capsule())
        .glassEffect(.regular, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.045), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .light ? 0.09 : 0.18),
            radius: 7,
            y: 2
        )
        .onAppear {
            synchronizeVisualState(animated: false)
        }
        .onChange(of: currentLoginState) { _, _ in
            synchronizeVisualState(animated: accounts.hasBootstrapped)
        }
        .onChange(of: accounts.hasBootstrapped) { _, hasBootstrapped in
            if hasBootstrapped {
                synchronizeVisualState(animated: false)
            }
        }
    }

    private var currentLoginState: AccountLoginState {
        AccountLoginState(
            netease: accounts.account(for: .netease) != nil,
            qq: accounts.account(for: .qq) != nil
        )
    }

    private var brandAmbience: LinearGradient {
        let middleColor: Color
        if ambienceState.netease && ambienceState.qq {
            middleColor = Color(red: 0.91, green: 0.69, blue: 0.36).opacity(0.055)
        } else {
            middleColor = .clear
        }

        return LinearGradient(
            stops: [
                .init(
                    color: ambienceState.netease
                        ? MusicSourceBrand.neteaseRed.opacity(0.13)
                        : .clear,
                    location: 0
                ),
                .init(color: middleColor, location: 0.5),
                .init(
                    color: ambienceState.qq
                        ? MusicSourceBrand.qqLime.opacity(0.11)
                        : .clear,
                    location: 1
                ),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var hoverHighlight: some View {
        RadialGradient(
            colors: [
                Color.white.opacity(highlightedSource == nil ? 0 : 0.105),
                Color.white.opacity(highlightedSource == nil ? 0 : 0.025),
                .clear,
            ],
            center: UnitPoint(
                x: highlightedSource == .qq ? 0.76 : 0.24,
                y: 0.45
            ),
            startRadius: 0,
            endRadius: Metrics.hoverRadius
        )
        .animation(.easeInOut(duration: reduceMotion ? 0 : 0.16), value: highlightedSource)
        .allowsHitTesting(false)
    }

    private var highlightedSource: CatalogSource? {
        hoveredSource ?? focusedSource
    }

    private var separatorStyle: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.02),
                Color.primary.opacity(0.12),
                Color.white.opacity(0.06),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var hitAreas: some View {
        HStack(spacing: 0) {
            sourceButton(.netease, isLoggedIn: currentLoginState.netease)
            sourceButton(.qq, isLoggedIn: currentLoginState.qq)
        }
    }

    private func sourceButton(
        _ source: CatalogSource,
        isLoggedIn: Bool
    ) -> some View {
        Button {
            presentedSource = source
        } label: {
            Color.clear
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedSource, equals: source)
        .onHover { isHovering in
            if isHovering {
                hoveredSource = source
            } else if hoveredSource == source {
                hoveredSource = nil
            }
        }
        .accessibilityLabel(source.displayName)
        .accessibilityValue(isLoggedIn ? "已登录" : "未登录")
        .accessibilityHint("打开\(source.displayName)账户菜单")
        .help("\(source.displayName) · \(isLoggedIn ? "已登录" : "未登录")")
        .popover(
            isPresented: presentationBinding(for: source),
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            MusicSourceAccountPopover(source: source)
        }
    }

    private func presentationBinding(for source: CatalogSource) -> Binding<Bool> {
        Binding(
            get: { presentedSource == source },
            set: { isPresented in
                if isPresented {
                    presentedSource = source
                } else if presentedSource == source {
                    presentedSource = nil
                }
            }
        )
    }

    private func synchronizeVisualState(animated: Bool) {
        let newState = currentLoginState
        guard animated, !reduceMotion else {
            logoState = newState
            ambienceState = newState
            return
        }

        let gainedLogin = (!logoState.netease && newState.netease)
            || (!logoState.qq && newState.qq)

        if gainedLogin {
            withAnimation(.easeInOut(duration: 0.3)) {
                logoState = newState
            }
            withAnimation(.easeInOut(duration: 0.42).delay(0.07)) {
                ambienceState = newState
            }
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                logoState = newState
                ambienceState = newState
            }
        }
    }
}

private struct AccountLoginState: Equatable {
    var netease: Bool
    var qq: Bool

    static let signedOut = AccountLoginState(netease: false, qq: false)
}

private enum MusicSourceBrand {
    static let neteaseRed = Color(red: 0.91, green: 0.06, blue: 0.10)
    static let qqLime = Color(red: 0.68, green: 0.78, blue: 0.08)
}

private struct AccountCapsuleSeparator: Shape {
    let verticalInset: CGFloat
    let tilt: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(
            to: CGPoint(
                x: rect.midX + tilt / 2,
                y: rect.minY + verticalInset
            )
        )
        path.addLine(
            to: CGPoint(
                x: rect.midX - tilt / 2,
                y: rect.maxY - verticalInset
            )
        )
        return path
    }
}

private struct MusicSourceLogo: View {
    let source: CatalogSource
    let isLoggedIn: Bool

    var body: some View {
        Group {
            switch source {
            case .netease:
                Image("NeteaseMusicLogo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(
                        isLoggedIn ? MusicSourceBrand.neteaseRed : Color.secondary
                    )
            case .qq:
                Image("QQMusicLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .saturation(isLoggedIn ? 1 : 0)
                    .brightness(isLoggedIn ? 0 : -0.12)
                    .opacity(isLoggedIn ? 1 : 0.72)
            case .mock, .joox, .spotify:
                EmptyView()
            }
        }
        .accessibilityHidden(true)
    }
}

private struct MusicSourceAccountPopover: View {
    let source: CatalogSource

    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var isLoggingOut = false

    private enum Metrics {
        static let width: CGFloat = 200
        static let logoSize: CGFloat = 28
        static let actionButtonSize: CGFloat = 32
        static let actionIconFont = Font.system(size: 14, weight: .medium)
    }

    private var account: MusicSourceAccount? {
        accounts.account(for: source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let account {
                HStack(spacing: 11) {
                    MusicSourceAccountAvatar(source: source, account: account)
                        .frame(width: 36, height: 36)

                    Text(account.nickname)
                        .font(.headline)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Button(role: .destructive) {
                        logout()
                    } label: {
                        Group {
                            if isLoggingOut {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                            }
                        }
                        .font(Metrics.actionIconFont)
                        .frame(
                            width: Metrics.actionButtonSize,
                            height: Metrics.actionButtonSize
                        )
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(isLoggingOut)
                    .help("退出登录")
                    .accessibilityLabel(
                        isLoggingOut
                            ? "正在退出\(source.displayName)"
                            : "退出\(source.displayName)登录"
                    )
                }
                .padding(14)
            } else {
                HStack(spacing: 11) {
                    MusicSourceLogo(source: source, isLoggedIn: false)
                        .frame(width: Metrics.logoSize, height: Metrics.logoSize)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.displayName)
                            .font(.headline)
                        Text("未登录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Button {
                        accounts.requestLogin(for: source)
                        dismiss()
                    } label: {
                        Image(systemName: "person.badge.plus")
                            .font(Metrics.actionIconFont)
                            .frame(
                                width: Metrics.actionButtonSize,
                                height: Metrics.actionButtonSize
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("登录\(source.displayName)")
                    .accessibilityLabel("登录\(source.displayName)")
                }
                .padding(14)
            }
        }
        .frame(width: Metrics.width)
    }

    private func logout() {
        guard !isLoggingOut else { return }
        isLoggingOut = true

        Task { @MainActor in
            await accounts.logout(source)
            isLoggingOut = false
            dismiss()
        }
    }
}

private struct MusicSourceAccountAvatar: View {
    let source: CatalogSource
    let account: MusicSourceAccount

    var body: some View {
        Group {
            if let avatarURL = account.avatarURL,
               let url = URL(string: avatarURL) {
                CachedRemoteImage(url: url, targetSize: 36) {
                    fallback
                }
            } else {
                fallback
            }
        }
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        Circle()
            .fill(Color.secondary.opacity(0.12))
            .overlay {
                MusicSourceLogo(source: source, isLoggedIn: true)
                    .frame(width: 20, height: 20)
            }
    }
}
#endif
