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
            .playbackControlTransition(symbol: systemName)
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

struct NowPlayingVolumeControls: View {
    @Environment(PlayerController.self) private var player
    @State private var lastAudibleVolume = 0.8

    var body: some View {
        HStack(spacing: 5) {
            AirPlayButton(player: player.routePlayer)
                .controlSize(.regular)
                .accessibilityLabel("隔空播放")
                .disabled(player.activeEngineKind == .appleMusic)
                .help(player.activeEngineKind == .appleMusic ? "Apple Music 请使用系统音频输出设置" : "选择隔空播放设备")

            Divider()
                .frame(height: 18)

            Slider(value: Bindable(player).volume, in: 0...1)
                .frame(width: 120)
                .controlSize(.small)
                .tint(.white)
                .accessibilityLabel("音量")
                .disabled(!player.supportsAppVolume)
                .help(player.supportsAppVolume ? "调整音量" : "Apple Music 请使用系统音量")

            Button {
                toggleMuted()
            } label: {
                NowPlayingToolbarLabel(title: "静音", systemName: volumeSymbol)
            }
            .controlSize(.regular)
            .buttonStyle(PlaybackControlButtonStyle())
            .disabled(!player.supportsAppVolume)
            .accessibilityValue(player.volume <= 0.001 ? "已静音" : "未静音")
            .help(player.volume <= 0.001 ? "恢复音量" : "静音")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .glassEffect(.clear, in: .capsule)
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
/// Hide covered page actions without hiding the window toolbar itself. Keeping
/// that toolbar mounted preserves its titlebar height and native traffic lights.
struct PlaybackToolbarVisibility: NSViewRepresentable {
    let isCovered: Bool

    func makeNSView(context: Context) -> ToolbarObserver { ToolbarObserver() }

    func updateNSView(_ view: ToolbarObserver, context: Context) {
        view.isCovered = isCovered
        // SwiftUI may still be updating the toolbar during this view update.
        DispatchQueue.main.async { [weak view] in view?.synchronize() }
    }

    static func dismantleNSView(_ view: ToolbarObserver, coordinator: ()) {
        view.restore()
    }

    final class ToolbarObserver: NSView {
        var isCovered = false
        private weak var observedToolbar: NSToolbar?
        private var originalVisibility: [ObjectIdentifier: (NSToolbarItem, Bool)] = [:]
        private var itemObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            synchronize()
        }

        func synchronize() {
            guard let toolbar = window?.toolbar else {
                restore()
                return
            }
            if observedToolbar !== toolbar {
                restore()
                observedToolbar = toolbar
                itemObserver = NotificationCenter.default.addObserver(
                    forName: NSToolbar.willAddItemNotification,
                    object: toolbar,
                    queue: .main
                ) { [weak self] _ in
                    // Defer until AppKit has finished adding the item.
                    Task { @MainActor [weak self] in self?.synchronize() }
                }
            }
            guard isCovered else {
                restoreItemVisibility()
                return
            }
            for item in toolbar.items {
                let key = ObjectIdentifier(item)
                if originalVisibility[key] == nil {
                    originalVisibility[key] = (item, item.isHidden)
                }
                if !item.isHidden { item.isHidden = true }
            }
        }

        func restore() {
            restoreItemVisibility()
            if let itemObserver {
                NotificationCenter.default.removeObserver(itemObserver)
            }
            itemObserver = nil
            observedToolbar = nil
        }

        private func restoreItemVisibility() {
            for (item, wasHidden) in originalVisibility.values {
                item.isHidden = wasHidden
            }
            originalVisibility.removeAll()
        }
    }
}
#endif
