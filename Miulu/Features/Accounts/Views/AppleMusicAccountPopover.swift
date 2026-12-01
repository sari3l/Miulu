import SwiftUI

struct AppleMusicAccountPopover: View {
    @Environment(\.dismiss) private var dismiss
    @State private var access = AppleMusicAccess.shared
    @Environment(MusicAccountStore.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase

    private enum Metrics {
        static let width: CGFloat = 220
        static let logoSize: CGFloat = 28
        static let actionButtonSize: CGFloat = 32
        static let actionIconFont = Font.system(size: 14, weight: .medium)
    }

    var body: some View {
#if os(macOS)
        HStack(spacing: 11) {
            MusicSourceLogo(source: .appleMusic, isLoggedIn: access.isAuthorized)
                .frame(width: Metrics.logoSize, height: Metrics.logoSize)
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Music")
                    .font(.headline)
                    .lineLimit(1)
                Text(access.compactStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                Task {
                    await access.connectLibrary(using: accounts)
                }
            } label: {
                Group {
                    if access.isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: access.isAuthorized ? "arrow.clockwise" : "person.badge.plus")
                            .font(Metrics.actionIconFont)
                    }
                }
                .frame(width: Metrics.actionButtonSize, height: Metrics.actionButtonSize)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(access.isWorking || (!access.isAuthorized && !access.canRequestAuthorization))
            .help(access.actionTitle)
            .accessibilityLabel(access.actionTitle)
            .accessibilityIdentifier("apple-music-authorize")
        }
        .padding(14)
        .frame(width: Metrics.width)
        .help(access.errorMessage ?? access.statusText)
        .task(id: scenePhase) {
            if scenePhase == .active { await access.refresh() }
        }
#else
        NavigationStack {
            Form {
                AppleMusicSettingsSection()
            }
            .navigationTitle("连接 Apple Music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
#endif
    }
}

/// Native MusicKit permission is independent of the QR account menu callbacks.
struct AppleMusicAccountRow: View {
    var onSelect: (() -> Void)? = nil
    @State private var access = AppleMusicAccess.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShowingDetails = false

    var body: some View {
        Button {
            if let onSelect { onSelect() }
            else { isShowingDetails = true }
        } label: {
            HStack(spacing: 12) {
                MusicSourceLogo(source: .appleMusic, isLoggedIn: access.isAuthorized)
                    .frame(width: 28, height: 28)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Apple Music")
                        .font(.subheadline.weight(.semibold))
                    Text(access.canRequestAuthorization ? "未连接，点击授权" : access.compactStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Apple Music")
        .accessibilityValue(access.statusText)
        .accessibilityHint("查看 Apple Music 授权和订阅状态")
        .accessibilityIdentifier("music-accounts-apple-music")
        .task(id: scenePhase) {
            if scenePhase == .active { await access.refresh() }
        }
#if os(macOS)
        .popover(isPresented: $isShowingDetails) { AppleMusicAccountPopover() }
#else
        .sheet(isPresented: $isShowingDetails) { AppleMusicAccountPopover() }
#endif
    }
}
