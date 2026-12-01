#if os(iOS)
import SwiftUI

struct MobileSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.systemAppColorScheme) private var systemColorScheme

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        MusicAccountsSettingsView()
                            .navigationTitle("音乐账号")
                    } label: {
                        SettingsNavigationLabel("音乐账号", systemImage: "person.crop.circle.fill")
                    }
                    NavigationLink {
                        ThemeSettingsView()
                            .navigationTitle("外观与播放")
                    } label: {
                        SettingsNavigationLabel("外观与播放", systemImage: "paintpalette.fill")
                    }
                    NavigationLink {
                        StorageSettingsView()
                            .navigationTitle("存储管理")
                    } label: {
                        SettingsNavigationLabel("存储管理", systemImage: "internaldrive.fill")
                    }
                    NavigationLink {
                        UnlockSettingsView()
                            .navigationTitle("备用音源")
                    } label: {
                        SettingsNavigationLabel("备用音源", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .accessibilityIdentifier("unlock-settings")
                    NavigationLink {
                        MusicExperimentsSettingsView()
                            .navigationTitle("实验室")
                    } label: {
                        SettingsNavigationLabel("实验室", systemImage: "flask.fill")
                    }
                    .accessibilityIdentifier("experiments-settings")
                }

                Section {
                    Picker("首选音质", selection: Binding(
                        get: { player.preferredQuality },
                        set: { player.selectPlaybackQuality($0) }
                    )) {
                        ForEach(PlaybackQuality.allCases) { quality in
                            Text(quality.displayName).tag(quality)
                        }
                    }
                } header: {
                    Text("播放")
                } footer: {
                    Text("实际音质取决于歌曲和音源的可用版本。")
                }

                Section {
                    Toggle("锁屏与灵动岛歌词", isOn: Binding(
                        get: { player.liveLyrics.isEnabled },
                        set: { player.setLiveLyricsEnabled($0) }
                    ))
                    .accessibilityIdentifier("live-lyrics-enabled")
                    .tint(appTheme.tint)
                    if player.liveLyrics.isEnabled, !player.liveLyrics.isAuthorized {
                        Text("请在系统设置中允许 Miulu 使用实时活动。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let message = player.liveLyrics.errorMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("实时歌词")
                } footer: {
                    Text("在锁屏和灵动岛显示当前歌词，长按灵动岛可展开。")
                }

                Section {
                    ForEach(search.availableSources) { source in
                        Toggle(source.displayName, isOn: Binding(
                            get: { search.enabledSources.contains(source) },
                            set: { enabled in
                                if enabled {
                                    search.enabledSources.insert(source)
                                } else {
                                    search.enabledSources.remove(source)
                                }
                            }
                        ))
                        .tint(appTheme.tint)
                    }
                } header: {
                    Text("搜索音源")
                } footer: {
                    Text("搜索时聚合已开启音源的结果。")
                }

                Section("关于") {
                    LabeledContent("Miulu", value: versionDescription)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
            .background(appTheme.background)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(appTheme == .northern ? .dark : systemColorScheme)
        .tint(appTheme.accentText(in: colorScheme))
    }

    private var versionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version)（\(build)）"
    }
}

private struct SettingsNavigationLabel: View {
    @Environment(\.appTheme) private var appTheme
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(appTheme.tint, in: .rect(cornerRadius: 7))
                .accessibilityHidden(true)
            Text(title)
        }
        .padding(.vertical, 2)
    }
}
#endif
