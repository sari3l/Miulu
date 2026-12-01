# Miulu iOS 桌面小组件

桌面小组件与系统「正在播放」/歌词实时活动使用不同的数据和刷新机制。

## 小组件

| 类型 | 尺寸 | 内容 |
| --- | --- | --- |
| 最近播放 | 小、中、大；iPad 超大；iOS 27 超大竖版 | 最近听过的歌曲、封面和明确的播放入口；大尺寸包含历史列表 |
| 为你推荐 | 中、大；iPad 超大；iOS 27 超大竖版 | Miulu 主页已经加载的推荐与公共精选歌单 |
| 实时歌词 | 中、大 | 当前句、下一句、封面、歌名和艺人；换句时向上滚动 |

布局参考用户提供的音乐小组件截图，图标使用仓库中的 Miulu 模板标志，不包含其他应用的 logo 或截图。使用系统小组件容器，支持浅色、深色和系统染色；图片在染色模式中去饱和，正文保留系统前景色。无真实数据时展示相应空态，不填充假歌曲或虚构推荐。

## 主应用接线

所有发布调用都在 MainActor 上，主应用实现仅编译到 iOS：

```swift
MiuluWidgetPublisher.shared.publishRecent(in: context, library: library)
MiuluWidgetPublisher.shared.publishRecommendations(
    featuredRecommendations,
    editorial: editorial.sections.flatMap(\.playlists)
)
MiuluWidgetPublisher.shared.publishLyrics(
    track: track, document: document, time: player.currentTime,
    isPlaying: player.isPlaying, isPreparing: !player.isPlaybackActive, isLoading: false
)
```

最近播放应在资料库初始化完成和真实播放记录成功后发布；推荐应在主页加载完成或内容改变时发布。歌词由播放器的换句、歌词加载、播放/暂停、缓冲、seek 和切歌事件发布，不在每个 50ms 进度 tick 上写文件。桌面歌词独立于锁屏实时歌词开关。

`MiuluWidgetLyricPlayback` 选择当前句与下一句，保留时间戳身份，跳过开头标题、制作信息和独立演唱角色标记。前奏、缺失歌词和缓冲显示明确状态；暂停保持两句；无时间轴歌词只显示真实的前两句，不伪造进度。冷启动会将缓存帧停止，播放器仍不恢复上次歌曲。

扩展 `WidgetBundle` 加入 `MiuluRecentlyPlayedWidget()`、`MiuluRecommendationsWidget()` 和 `MiuluLyricsWidget()`。桌面使用 `MiuluWidgetBrand(size:)`；实时活动使用专用小尺寸标志资源。

## App Group 与数据

主应用和扩展都需要 `group.app.eonsen.elk` entitlement。共享目录为 `Widgets/snapshot.json` 与 `Widgets/Artwork/`。快照采用带版本的 Codable JSON，原子替换，最多 2 MB；歌词增加可选展示帧（两句、行身份、播放/准备标记），兼容旧快照；`nextLineID` 也是可选字段，使预览句升为当前句时保留同一身份，并兼容此前已经持久化的展示帧。不包含账号凭证、音频 URL、可用于恢复播放的进度或队列状态。

封面复用主应用现有安全下载/解码缓存，写入最大 512 像素 JPEG。扩展只读取本地封面，不进行网络请求。图片文件名必须是 SHA-256 十六进制摘要，不能通过快照路径访问容器外文件。缓存保留当前快照引用和 24 张旧图，兼容系统尚未替换的旧时间线。文件使用首次解锁后可读的保护级别。

每次有实质内容改变时发布快照；相同两句与状态不重复写入。歌词使用独立合并队列，刷新请求最少相隔 0.8 秒，合并过快的 seek/换句并始终读取最新帧。其余组件仍使用原有的低频刷新。图片任务不会因换句而重复启动；异步封面回填保留最新歌词帧。

扩展保持 `.never` 时间线，由音频主应用在真实歌词边界调用 `reloadTimelines`。活动音频会话期间的刷新不计入通常每日预算，但系统仍决定实际渲染时机。两句歌词分别使用歌曲 ID + 时间戳行 ID，原来的第二句保留视图身份，在 0.6 秒内从原位置移动到顶部。距离由 SwiftUI 根据第一句实际换行高度 + 段落间距布局，不按字数估算，也不整块推走视口。新的下一句配置为在上移结束附近用 0.12 秒淡入；WidgetKit 的实际呈现可能与上移短暂重叠，保留这种自然衔接，不额外插入空白帧或等待回调。seek 或切歌产生的新当前句不等该延迟。刷新请求间隔为两段动画时长加余量，过快歌词合并到最新帧，不排队累积延迟；此间隔不代表能收到系统渲染完成回调。两句使用相同字号/字重/颜色，并通过固定视口从上到下渐隐；大组件歌词使用至多 38pt 粗体占据上方主要区域，封面/歌名/Miulu 标志固定在底部；减少动态效果和常亮低亮度状态下不执行滚动。扩展不使用常驻 Timer，也不假设动画完成回调能运行任意代码。

## 点击行为与冷启动

- 背景/标题：`miulu://widget/open?page=home|recent|lyrics`，只打开对应页面。
- 标记「播放」的入口：`miulu://widget/play?item=<opaqueID>`，才显式解析并播放快照中的条目。
- `MiuluWidgetRoute(url:)` 严格验证 scheme、host、路径和唯一参数。音乐地址不能直接由外部 URL 注入。
- 主应用先完成资料库初始化，再调用 `tracksForPlayback(itemID:library:catalog:registry:in:)`，拿到队列后显式 `player.play`。目录条目失效或解析失败应显示错误，不能切换成另一首歌。
- 直接启动应用或只打开小组件页面不恢复 currentTrack，不触发播放。历史保留在「最近播放」小组件/资料库中，不等于播放器启动状态。

## 验证

`bash script/check_widgets.sh` 的 115 项检查通过，覆盖快照读写、损坏/版本不兼容回退、打开与播放深链、路径限制及歌词摘录（包括过滤标题/制作信息）。主应用和扩展已统一构建，macOS 构建回归通过。桌面大尺寸歌词组件已实际添加：真实 QQ 播放下，两句歌词持续更新；录屏逐帧确认向上过渡，封面与歌曲元数据保持静止（`.build/system-surfaces-qa/rolling-widget-lyrics.mp4`）。逐句身份与实际行高移动的录屏为 `.build/system-surfaces-qa/lyrics-measured-scroll.mp4`；第二句保留内容向顶部移动，新下一句允许短暂渐变重叠。iPhone 17 Pro / iOS 26.5 系统小组件库已核对最近播放小/中、推荐中/大、歌词中/大预览，主屏幕已放置最近播放中尺寸并显示真实封面；深链验证见 [NowPlaying.md](NowPlaying.md)。iPad 超大、iOS 27 超大竖版与真机染色模式仍待设备验收。

官方资料：[刷新预算与时间线](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)、[小组件深链](https://developer.apple.com/documentation/widgetkit/linking-to-specific-app-scenes-from-your-widget-or-live-activity)、[系统染色与其他上下文](https://developer.apple.com/documentation/widgetkit/preparing-widgets-for-additional-contexts-and-appearances)。
