import SwiftUI
import SwiftData
#if os(iOS)
import UIKit
#endif

struct PlaybackQualityMenu: View {
    @Environment(PlayerController.self) private var player
    var onPresentationChange: (Bool) -> Void = { _ in }

    var body: some View {
        Group {
            if player.isUsingYouTube {
                Text("AAC")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .help("YouTube Music 实验渠道暂不支持切换音质")
            } else {
#if os(iOS)
        IOSPlayerMenuButton(
            title: player.isSwitchingQuality ? "切换中" : menuTitle(for: player.preferredQuality),
            accessibilityTitle: "播放音质",
            onPresentationChange: onPresentationChange
        ) {
            UIMenu(children: PlaybackQuality.allCases.map { quality in
                UIAction(title: menuTitle(for: quality), state: player.preferredQuality == quality ? .on : .off) { _ in
                    player.selectPlaybackQuality(quality)
                }
            })
        }
        .frame(width: 68, height: 44)
        .background(.primary.opacity(0.14), in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(.primary.opacity(0.5), lineWidth: 1)
        }
#else
        Menu {
            ForEach(PlaybackQuality.allCases) { quality in
                Button {
                    player.selectPlaybackQuality(quality)
                } label: {
                    if player.preferredQuality == quality {
                        Label(menuTitle(for: quality), systemImage: "checkmark")
                    } else {
                        Text(menuTitle(for: quality))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if player.isSwitchingQuality {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Text(menuTitle(for: player.preferredQuality))
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
#if os(iOS)
            .frame(minWidth: 48, minHeight: 44)
#else
            .frame(minWidth: 48, minHeight: 24)
#endif
            .background(.primary.opacity(0.14), in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.primary.opacity(0.78), lineWidth: 1.5)
            }
        }
#endif
            }
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .disabled(player.isSwitchingQuality)
        .help(helpText)
        .accessibilityLabel("播放音质")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("打开菜单选择播放音质")
    }

    private func menuTitle(for quality: PlaybackQuality) -> String {
        switch quality {
        case .standard: "标准"
        case .higher: "较高"
        case .high: "高品质"
        case .lossless: "无损"
        case .hiRes: "Hi-Res"
        }
    }

    private var helpText: String {
        if player.isSwitchingQuality {
            return "正在切换到\(menuTitle(for: player.preferredQuality))"
        }
        return "选择播放音质"
    }

    private var accessibilityValue: String {
        if player.isUsingYouTube { return "YouTube Music AAC 音频" }
        if player.isSwitchingQuality {
            return "正在切换到\(menuTitle(for: player.preferredQuality))"
        }
        return "偏好\(menuTitle(for: player.preferredQuality))"
    }
}

struct CurrentTrackActionsMenu: View {
    let track: Track
    var onNavigate: ((Route) -> Void)?
    var onPresentationChange: (Bool) -> Void = { _ in }
    var body: some View {
        MusicTrackMenu(track: track, isNowPlaying: true, onNavigate: onNavigate, onPresentationChange: onPresentationChange)
    }
}
