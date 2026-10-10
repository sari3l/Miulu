#if os(iOS)
import AVKit
import SwiftUI

struct LyricsPictureInPictureButton: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let controller = player.floatingLyrics
        Button(action: controller.toggle) {
            ZStack {
                Image(uiImage: controller.isActive
                      ? AVPictureInPictureController.pictureInPictureButtonStopImage
                      : AVPictureInPictureController.pictureInPictureButtonStartImage)
                    .renderingMode(.template)
                    .opacity(controller.isStarting ? 0 : controller.isActive ? 1 : 0.65)
                if controller.isStarting { ProgressView().tint(.white) }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .disabled(!controller.isSupported || controller.isStopping)
        .accessibilityLabel(controller.isStopping ? "正在关闭悬浮歌词" : controller.isActive || controller.isStarting ? "关闭悬浮歌词" : "开启悬浮歌词")
        .accessibilityValue(controller.isStopping ? "正在关闭" : controller.isActive ? "已开启" : controller.isStarting ? "正在开启" : "已关闭")
        .accessibilityHint(controller.isSupported ? "在其他应用中显示当前歌词" : "此设备不支持画中画")
        .accessibilityIdentifier("lyricsPictureInPicture")
        .alert("悬浮歌词", isPresented: Binding(
            get: { controller.errorMessage != nil },
            set: { if !$0 { controller.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { controller.errorMessage = nil }
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }
}
#endif
