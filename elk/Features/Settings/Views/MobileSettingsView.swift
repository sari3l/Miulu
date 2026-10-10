#if os(iOS)
import SwiftUI

struct MobileSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerController.self) private var player
    @Environment(SearchState.self) private var search
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        MusicAccountsSettingsView()
                            .navigationTitle("音乐账号")
                    } label: {
                        Label("音乐账号", systemImage: "person.crop.circle")
                    }
                    NavigationLink {
                        ThemeSettingsView()
                            .navigationTitle("外观与播放")
                    } label: {
                        Label("外观与播放", systemImage: "paintpalette")
                    }
                    NavigationLink {
                        StorageSettingsView()
                            .navigationTitle("存储管理")
                    } label: {
                        Label("存储管理", systemImage: "internaldrive")
                    }
                    NavigationLink {
                        UnlockSettingsView()
                            .navigationTitle("备用音源")
                    } label: {
                        Label("备用音源", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .accessibilityIdentifier("unlock-settings")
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
                } footer: {
                    Text("实际音质取决于歌曲和音源的可用版本。")
                }

                Section {
                    Toggle("锁屏与灵动岛歌词", isOn: Binding(
                        get: { player.liveLyrics.isEnabled },
                        set: { player.setLiveLyricsEnabled($0) }
                    ))
                    .accessibilityIdentifier("live-lyrics-enabled")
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
                    Text("播放时在实时活动中显示当前歌词，长按灵动岛可展开。关闭后仍可使用系统播放器；歌词刷新与灵动岛展示由系统调度。")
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
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .tint(appTheme.accentForeground)
    }

    private var versionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version)（\(build)）"
    }
}
#endif
