# iOS 系统播放与实时歌词

系统播放和自定义歌词活动独立工作。系统播放使用绑定 AVPlayer 的 MPNowPlayingSession，向系统提供歌名、艺人、封面、进度、播放状态，以及播放/暂停、上一首/下一首、拖动进度和收藏命令。音频会话仅在用户明确发起播放后激活，启动应用不抢占其他应用音频。

「设置 → 实时歌词 → 锁屏与灵动岛歌词」默认关闭。开启后，前台开始播放会创建 ActivityKit 活动；正在播放的音频进入后台仍随歌词行、暂停、切歌和跳转更新。关闭设置、播放失败或下次冷启动会结束活动。用户手动移除活动后，同一首歌不会反复创建。

- 灵动岛收起：左侧 Elk 鹿角，右侧 24pt 圆角专辑封面；没有封面时使用音符占位，不展示歌词文字。
- 灵动岛展开、锁屏：歌名、艺人、当前句和译文或下一句。锁屏卡片左侧为 48pt 圆角专辑封面，右侧为 Elk 鹿角标志；没有封面时使用音符占位。
- 歌词未到第一句、正在加载或不存在逐句歌词时显示对应状态。
- 长时间未收到更新时使用 staleDate 回退到打开应用同步的提示。

实时活动只传递有长度上限的文字、状态和封面缓存文件名，属性和内容总计不超过 4 KB，不包含账号凭证或音乐地址。主应用复用小组件封面缓存，通过 App Group 提供图片；扩展无网络请求，读取后按展示位置降采样为 72px / 24pt（灵动岛）或 144px / 48pt（锁屏）再交给 ActivityKit。切歌立即清除上一首封面，晚到的旧请求不能覆盖新封面；关闭实时歌词时取消图片任务。Elk 标志使用 24pt 的专用 1x/2x/3x 模板资源，符合实时活动的图片尺寸约束。

桌面歌词小组件也随播放换句，以当前句/下一句向上滚动；其刷新独立于实时活动开关，详见 [Widgets.md](Widgets.md)。

## 启动与系统音频事件

播放器的 currentTrack、队列、播放进度和播放意图只存在于当前进程。普通冷启动显示「未在播放」，不恢复上次歌曲；历史独立保存在资料库与小组件。小组件背景只导航，明确的「播放」入口才选择歌曲。

来电等系统中断开始时暂停；仅在系统允许恢复、原播放请求仍然有效且用户没有主动暂停时恢复。旧输出设备断开会暂停；媒体服务重置会停止并清理当前 item，等待用户重试。

## 验证记录（2026-09-24）

- iOS 26.5 主应用与 ElkWidgets 扩展构建成功，macOS 构建回归成功。
- `script/check_live_lyrics.sh`：歌词边界、前奏、翻译、跳转、暂停、加载/缺失歌词、过期时间修正与 Unicode 4 KB 上限通过。
- `script/check_ios_audio_events.sh <simulator UUID>`：真实 iOS 26.5 命令行探针运行，17 项合成通知断言通过；不等同真实来电/耳机硬件测试。
- `script/check_audio_session.sh`、`script/check_now_playing_artwork.sh` 通过。
- 独立 iPhone 17 Pro / iOS 26.5 模拟器：普通冷启动及 recent 深链保持未播放；明确的小组件播放深链启动真实 QQ 歌单，未登录的网易歌单有明确错误；ActivityKit 创建和后台逐句更新由系统日志确认，锁屏歌词和灵动岛已显示。
- 锁屏封面修正：实际播放「永远在身边」后确认左侧专辑封面与右侧 Elk 鹿角正常显示；截图位于 `.build/system-surfaces-qa/live-lyrics-cover-logo.png`。
- 系统播放器的音频路由、锁屏远程按钮、AirPlay 与真机 App Group 签名仍需真机验证。当前模拟器系统 UI 自动化与截图偶有不同步，未把未完成的远程控制交互计为通过。

官方参考：[媒体信息发布与播放交互](https://developer.apple.com/videos/play/wwdc2022/110338/)、[ActivityKit 实时活动](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)、[实时活动动画限制](https://developer.apple.com/documentation/widgetkit/animating-data-updates-in-widgets-and-live-activities)。
