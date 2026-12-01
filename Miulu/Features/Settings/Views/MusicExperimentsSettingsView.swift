import SwiftUI

struct MusicExperimentsSettingsView: View {
    @State private var appleMusicAccess = AppleMusicAccess.shared
    @Environment(MusicExperimentStore.self) private var experiments
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        Form {
            Section {
                Toggle("Apple Music", isOn: Binding(
                    get: { experiments.appleMusicEnabled },
                    set: { enabled in
                        experiments.setEnabled(enabled, for: .appleMusic)
                        if enabled { Task { await appleMusicAccess.authorize() } }
                    }
                ))
                .accessibilityIdentifier("experiment-apple-music")
            } footer: {
                Text("开启后显示账户授权、搜索、播放和歌单同步。")
            }

            Section {
                Toggle("YouTube Music", isOn: Binding(
                    get: { experiments.youtubeMusicEnabled },
                    set: { experiments.setEnabled($0, for: .youtubeMusic) }
                ))
                .accessibilityIdentifier("experiment-youtube-music")
            } footer: {
                Text("开启后可使用 YouTube Music 备用音源，并查看连接状态。")
            }
        }
        .formStyle(.grouped)
        .tint(appTheme.tint)
#if os(iOS)
        .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
        .background(appTheme.background)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }
}
