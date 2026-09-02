import SwiftUI

#if os(macOS)
import AVKit

private enum NowPlayingToolbarMetrics {
    static let controlSize: CGFloat = 28
    static let iconSize: CGFloat = 15
}

private struct NowPlayingToolbarLabel: View {
    let title: String
    let systemName: String

    var body: some View {
        Label(title, systemImage: systemName)
            .labelStyle(.iconOnly)
            .font(.system(size: NowPlayingToolbarMetrics.iconSize, weight: .medium))
            .frame(
                width: NowPlayingToolbarMetrics.controlSize,
                height: NowPlayingToolbarMetrics.controlSize
            )
    }
}

private struct AirPlayButton: View {
    let player: AVPlayer

    var body: some View {
        AirPlayRoutePicker(
            player: player,
            normalColor: .clear,
            activeColor: .clear
        )
        .frame(
            width: NowPlayingToolbarMetrics.controlSize,
            height: NowPlayingToolbarMetrics.controlSize
        )
        .overlay {
            Image(systemName: "airplayaudio")
                .font(.system(size: NowPlayingToolbarMetrics.iconSize, weight: .medium))
                .frame(
                    width: NowPlayingToolbarMetrics.controlSize,
                    height: NowPlayingToolbarMetrics.controlSize
                )
                .allowsHitTesting(false)
        }
    }
}

struct NowPlayingNavigationToolbarItems: ToolbarContent {
    @Environment(PlayerController.self) private var player

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                player.dismissNowPlaying()
            } label: {
                NowPlayingToolbarLabel(title: "关闭", systemName: "xmark")
            }
            .controlSize(.regular)
            .help("关闭播放页")
        }
    }
}

struct NowPlayingPrimaryActionToolbarItems: ToolbarContent {
    @Environment(PlayerController.self) private var player
    @State private var lastAudibleVolume = 0.8

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 5) {
                AirPlayButton(player: player.routePlayer)
                    .controlSize(.regular)
                    .accessibilityLabel("隔空播放")
                    .help("选择隔空播放设备")

                Divider()
                    .frame(height: 18)

                Slider(value: Bindable(player).volume, in: 0...1)
                    .frame(width: 120)
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityLabel("音量")

                Button {
                    toggleMuted()
                } label: {
                    NowPlayingToolbarLabel(title: "静音", systemName: volumeSymbol)
                }
                .controlSize(.regular)
                .buttonStyle(.plain)
                .accessibilityValue(player.volume <= 0.001 ? "已静音" : "未静音")
                .help(player.volume <= 0.001 ? "恢复音量" : "静音")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .glassEffect(.clear, in: .capsule)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func toggleMuted() {
        if player.volume > 0.001 {
            lastAudibleVolume = player.volume
            player.volume = 0
        } else {
            player.volume = lastAudibleVolume > 0.001 ? lastAudibleVolume : 0.8
        }
    }

    private var volumeSymbol: String {
        if player.volume <= 0.001 { return "speaker.slash.fill" }
        if player.volume < 0.33 { return "speaker.wave.1.fill" }
        if player.volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}
#endif
