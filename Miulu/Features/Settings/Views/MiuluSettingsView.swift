#if os(macOS)
import SwiftUI

private enum MiuluSettingsSection: String, CaseIterable, Identifiable {
    case general
    case accounts
    case unlock
    case storage
    case experiments
    case about

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: "通用"
        case .accounts: "账号管理"
        case .unlock: "备用音源"
        case .storage: "存储管理"
        case .experiments: "实验室"
        case .about: "关于"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .accounts: "person.crop.circle"
        case .unlock: "antenna.radiowaves.left.and.right"
        case .storage: "internaldrive"
        case .experiments: "flask"
        case .about: "info.circle"
        }
    }
}

struct MiuluSettingsView: View {
    @Environment(MusicAccountStore.self) private var accounts
    @State private var selection: MiuluSettingsSection = .general

    let onDesktopLyricsPreferenceChange: @MainActor (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            SettingsSectionPicker(selection: $selection)

            Divider()

            switch selection {
            case .general:
                ThemeSettingsView(
                    onDesktopLyricsPreferenceChange: onDesktopLyricsPreferenceChange
                )
            case .accounts:
                MusicAccountsSettingsView()
            case .unlock:
                UnlockSettingsView()
            case .storage:
                StorageSettingsView()
            case .experiments:
                MusicExperimentsSettingsView()
            case .about:
                AboutSettingsView()
            }
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .ignoresSafeArea(.container, edges: .top)
        .frame(width: 580, height: 460)
        .task {
            await accounts.bootstrap()
        }
    }
}

private struct SettingsSectionPicker: View {
    @Environment(\.appTheme) private var appTheme
    @Binding var selection: MiuluSettingsSection

    var body: some View {
        VStack(spacing: 2) {
            ForEach(MiuluSettingsSection.allCases) { section in
                Button {
                    selection = section
                } label: {
                    Label(section.label, systemImage: section.systemImage)
                        .font(.system(size: 14, weight: selection == section ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selection == section ? Color.white : Color.primary)
                .background(
                    selection == section ? appTheme.tint : .clear,
                    ignoresSafeAreaEdges: []
                )
                .accessibilityValue(selection == section ? "已选择" : "")
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 30)
        .frame(width: 165)
        .background(Color.secondary.opacity(0.055))
    }
}

private struct AboutSettingsView: View {
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        VStack(spacing: 14) {
            Image("MiuluSymbolTemplate")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(appTheme.accentForeground)
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)

            Text("Miulu")
                .font(.title.weight(.semibold))

            Text(versionDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var versionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
            as? String ?? "—"
        return "版本 \(version)（\(build)）"
    }
}
#endif
