#if os(iOS)
import SwiftUI

struct IOSPlaybackTransportControls: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack(spacing: 0) {
            // Balance the PiP affordance while keeping play/pause centered.
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            Button(action: player.previous) {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("上一首")
            .accessibilityIdentifier("nowPlayingPrevious")
            .disabled(!player.canPlayPreviousTrack)
            .opacity(player.canPlayPreviousTrack ? 1 : 0.35)
            Button(action: player.toggle) {
                ZStack {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 38))
                        .opacity(player.isResolving ? 0 : 1)
                        .playbackControlTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                    if player.isResolving {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 60)
                .contentShape(Rectangle())
            }
            .disabled(player.isResolving)
            .accessibilityLabel(player.isResolving ? "正在准备播放" : player.isPlaying ? "暂停" : "播放")
            .accessibilityIdentifier("nowPlayingPlayPause")
            Button(action: player.next) {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("下一首")
            .accessibilityIdentifier("nowPlayingNext")
            .disabled(!player.canPlayNextTrack)
            .opacity(player.canPlayNextTrack ? 1 : 0.35)
            LyricsPictureInPictureButton()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PlaybackControlButtonStyle())
        .disabled(player.currentTrack == nil)
    }

}

struct IOSPlaybackProgressControls: View {
    @Environment(PlayerController.self) private var player
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var scrubTime: TimeInterval = 0
    @State private var isScrubbing = false

    private var upperBound: TimeInterval { max(player.duration, 1) }
    private var displayedTime: TimeInterval {
        min(max(isScrubbing ? scrubTime : player.currentTime, 0), upperBound)
    }

    var body: some View {
        VStack(spacing: 0) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { value in
                        scrubTime = value
                        // VoiceOver adjustments do not begin a drag session.
                        if !isScrubbing { player.seek(value) }
                    }
                ),
                in: 0...upperBound,
                onEditingChanged: { editing in
                    onEditingChanged(editing)
                    if editing {
                        scrubTime = player.currentTime
                        isScrubbing = true
                    } else if isScrubbing {
                        player.seek(scrubTime)
                        isScrubbing = false
                    }
                }
            )
            .disabled(player.currentTrack == nil || player.isResolving || player.duration <= 0)
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(displayedTime.mmss)，共 \(player.duration.mmss)")

            HStack {
                Text(displayedTime.mmss)
                Spacer()
                Text("−\(max(0, player.duration - displayedTime).mmss)")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.65))
        }
        .onChange(of: player.currentTrack?.localID) {
            if isScrubbing { onEditingChanged(false) }
            isScrubbing = false
            scrubTime = 0
        }
        .onDisappear {
            if isScrubbing { onEditingChanged(false) }
        }
    }
}

struct IOSPlaybackVolumeControls: View {
    @Environment(PlayerController.self) private var player
    @State private var isEditing = false
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .accessibilityHidden(true)
            Slider(value: Bindable(player).volume, in: 0...1) { editing in
                isEditing = editing
                onEditingChanged(editing)
            }
                .accessibilityLabel("播放器音量")
                .disabled(!player.supportsAppVolume)
                .accessibilityHint(player.supportsAppVolume ? "" : "Apple Music 请使用系统音量")
            Image(systemName: "speaker.wave.3.fill")
                .accessibilityHidden(true)
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.65))
        .onDisappear {
            if isEditing { onEditingChanged(false) }
        }
    }
}
#endif
