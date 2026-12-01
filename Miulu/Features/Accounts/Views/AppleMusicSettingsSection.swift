import SwiftUI

struct AppleMusicSettingsSection: View {
    @State private var access = AppleMusicAccess.shared
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase
#if os(iOS)
    @Environment(\.openURL) private var openURL
#endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
#if os(macOS)
            MusicAccountSettingsRowLayout(
                title: "Apple Music",
                subtitle: subtitle
            ) {
                avatar(size: 42)
            } actions: {
                actionButton
                    .frame(minWidth: 64)
            }
#else
            HStack(spacing: 12) {
                avatar(size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Apple Music")
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                actionButton
                    .buttonStyle(.borderless)
                    .frame(width: 44, height: 44)
            }
#endif
            if let error = access.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
#if os(iOS)
            if !access.isAuthorized, !access.canRequestAuthorization {
                Button("前往系统设置管理授权") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.subheadline)
            }
#endif
        }
#if os(macOS)
        .padding(.vertical, 14)
#else
        .padding(.vertical, 4)
#endif
        .help(access.statusText)
        .task(id: scenePhase) {
            if scenePhase == .active { await access.refresh() }
        }
    }

    private var subtitle: String {
        if access.isAuthorized, access.canPlayCatalog == false {
            return "已授权 · 需订阅"
        }
        return access.compactStatusText
    }

    private func avatar(size: CGFloat) -> some View {
        Circle()
            .fill(Color.secondary.opacity(0.12))
            .overlay {
                MusicSourceLogo(source: .appleMusic, isLoggedIn: access.isAuthorized)
                    .padding(size * 0.24)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var actionButton: some View {
        Button {
            Task {
                await access.connectLibrary(using: accounts)
            }
        } label: {
            if access.isWorking {
                ProgressView().controlSize(.small)
            } else {
#if os(macOS)
                Text(access.isAuthorized ? "刷新状态" : "授权")
#else
                Image(systemName: access.isAuthorized ? "arrow.triangle.2.circlepath" : "person.badge.plus")
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
#endif
            }
        }
        .disabled(access.isWorking || (!access.isAuthorized && !access.canRequestAuthorization))
        .accessibilityLabel(access.actionTitle)
        .accessibilityIdentifier("apple-music-authorize")
    }
}
