# CarPlay 接入与测试

Elk 的 CarPlay 是连接车机后由系统打开的独立场景，不需要在手机设置里切换“车载模式”。它使用 Apple 的列表、标签栏和正在播放模板，与手机共用 `PlayerController`、账号和 SwiftData 资料库。

## 这一版提供什么

- 资料库：所有已保存的歌曲、我喜欢。
- 歌单：本地歌单和已同步的账号歌单；打开账号歌单时加载歌曲，失败可以重试。
- 最近播放：复用手机上的播放记录和排序。
- 播放队列：查看当前及后续歌曲，选择歌曲后跳转到该队列位置。
- 正在播放：系统播放／暂停、上一首／下一首；自定义收藏、随机和循环按钮，以及队列入口。
- 手机切歌、增删收藏或保存歌单后，更新车机列表。断开 CarPlay 只释放场景，不主动停止音频。
- 车机先于手机界面启动时，也会初始化本地资料库和账号；账号同步失败时仍保留已保存内容。

列表最多展示 100 行，并进一步遵守系统提供的最大行数。歌曲页面的“播放全部”占一行，仍把完整歌曲集合交给播放器，浏览上限不会截断播放队列。当前未加入车机搜索、歌词、登录流程、Siri 点歌和在线推荐；系统正在播放页沿用现有媒体信息，尚未补充专辑封面。

## 实现位置

| 文件 | 作用 |
| --- | --- |
| `elk/CarPlay/CarPlaySceneDelegate.swift` | 音频类 CarPlay 场景连接、激活和断开 |
| `elk/CarPlay/CarPlayServices.swift` | 共用手机的服务和主 ModelContext，合并启动任务 |
| `elk/CarPlay/CarPlayCoordinator.swift` | 模板导航、播放控制、列表更新和失败重试 |
| `elk/CarPlay/CarPlayTemplateFactory.swift` | 系统列表、行数限制和点击完成回调 |
| `elk/CarPlay/CarPlayLibrarySnapshot.swift` | 从真实保存关系生成歌曲、收藏、历史和歌单 |
| `Configuration/Info-iOS.plist` | iOS 专用 CarPlay 场景注册和后台音频声明 |
| `Configuration/CarPlay.entitlements` | `com.apple.developer.carplay-audio` |

参考了 [Kumone 的 CarPlay 模块](https://github.com/missuo/kumone/tree/main/Sources/Kumone/Core/CarPlay)（阅读时 HEAD：`3ecc855b48e60920af617735732b8ca8a7f5e3f7`）的场景连接、模板工厂、数据层拆分思路；这里重新实现为 Elk 的多音源、保存关系和 Observation 模型。音频类实现使用不带 `CPWindow` 的连接回调。

`UIApplicationSceneManifest_Generation` 在 iOS 配置中设为 `NO`，避免 Xcode 自动生成的空场景表覆盖显式的 CarPlay 注册。macOS 仍使用原来的 `elk/Info.plist`，CarPlay UI 代码受 `#if os(iOS)` 保护。

## 路线一：先在 iPhone 模拟器测试

这一阶段不用汽车，也不需要给真 iPhone 签名。项目已给 `iphonesimulator` 构建配置 CarPlay 音频 entitlement。最低系统仍为 iOS 26.5。

1. 在 Xcode 打开 `elk.xcodeproj`，选择 `elk` scheme 和 iOS 26.5 或更新的 iPhone 模拟器，运行应用。
2. 先在手机端收藏几首可播放歌曲，创建一个本地歌单，播放一首以产生历史记录。
3. 如果使用带有传统 Simulator 应用的 Xcode，在模拟器菜单选择 **I/O → External Displays → CarPlay**，再从车机主屏打开 Elk。这是 [Apple 模拟器文档](https://developer.apple.com/documentation/carplay/using-the-carplay-simulator) 中的路径。
4. 逐项执行下方的交互检查。空资料库应显示引导，不应把搜索缓存当成已保存歌曲。

命令行构建和检查：

```sh
xcodebuild -project elk.xcodeproj -scheme elk -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/carplay-derived CODE_SIGN_IDENTITY=- build

./script/check_carplay.sh .build/carplay-derived/Build/Products/Debug-iphonesimulator/elk.app
```

保留模拟器 ad-hoc 签名，不要用 `CODE_SIGNING_ALLOWED=NO` 生成要安装运行的 iOS 产物。检查脚本会验证最终 `.app/Info.plist`，能发现“Swift 编译通过，但 CarPlay 场景被构建工具覆盖”的问题。

**本机 Xcode 27 注意事项：** 工具应用已变成 Device Hub，不能照着旧教程去找不存在的 Simulator.app。Apple 在 [WWDC26 的 CarPlay 介绍](https://developer.apple.com/videos/play/wwdc2026/212/) 中说明 CarPlay Simulator 已集成进 Device Hub。若当前版本没有给虚拟 iPhone 提供可用的车机窗口，可使用具有上述菜单的 Xcode／Simulator 版本，或走下面的真实 iPhone 路线。不要把“CarPlay Simulator”误解为总能直接连接一个虚拟 iPhone。

## 路线二：真 iPhone + Mac，不需要汽车

先完成下一节的真机权限和签名，然后把装好 Elk 的 iPhone 用 USB 接到 Mac。通过 Device Hub 的 CarPlay Simulator，或从 [Apple Additional Tools for Xcode](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode) 下载独立 CarPlay Simulator，在 Mac 上显示车机界面。

独立工具连接的是**真实 iPhone**。这条路径可以先验证真实手机的 CarPlay 场景和播放，再去车上验证音频路由、方向盘按键与中断行为。Apple 在 [WWDC22 的测试介绍](https://developer.apple.com/videos/play/wwdc2022/10016/) 中演示了这条路线。

## 真机必须具备的权限

CarPlay 音频是 Apple 审批的 managed capability。只在 plist 中写一个布尔值，不能让普通开发证书获得真机 CarPlay 权限。流程见 [Apple 权限申请文档](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements)。

1. 在 [Apple CarPlay 页面](https://developer.apple.com/carplay/) 申请 Audio 类 entitlement。
2. 获批后，为 Elk 实际使用的 App ID 启用 **CarPlay Audio App (CarPlay framework)**，更新对应 provisioning profile。
3. 在 Xcode → elk target → Build Settings → User-Defined，把 `ELK_CARPLAY_ENTITLEMENTS` 的 Debug／Release 值设为 `Configuration/CarPlay.entitlements`。
4. 确认签名使用包含 `com.apple.developer.carplay-audio` 的 profile，再构建到真实 iPhone。

也可以为一次构建传入：

```sh
xcodebuild -project elk.xcodeproj -scheme elk -configuration Debug \
  -destination 'generic/platform=iOS' \
  ELK_CARPLAY_ENTITLEMENTS=Configuration/CarPlay.entitlements build
```

这个命令不会申请或授予权限；签名 profile 必须已经准备好。项目默认将真机的 `ELK_CARPLAY_ENTITLEMENTS` 留空，因此尚未获批时仍可以构建普通 iPhone 应用，但不会获得完整 CarPlay 应用入口。模拟器始终使用独立的 CarPlay entitlement 配置。

## 交互检查清单（仍需在可用的 CarPlay 窗口执行）

| 场景 | 预期 |
| --- | --- |
| 空资料库、无登录 | 四个标签可打开；空列表有说明，无崩溃 |
| 从所有歌曲、收藏、本地歌单点歌 | 手机和车机显示同一首歌，进入系统正在播放页 |
| 播放全部／超过 100 首的歌单 | 浏览限制生效，播放器仍获得完整集合 |
| 播放／暂停、上一首／下一首 | 手机和车机状态一致，没有第二个播放器 |
| 手机切歌、车机切歌 | 队列和当前播放标记更新 |
| 喜欢／取消喜欢、随机、循环 | 手机和车机状态一致；循环经过关闭、全部、单曲 |
| 正在播放 → 播放队列 → 选歌 | 跳转到所选队列位置，返回正在播放页 |
| 手机增删收藏、编辑或删除歌单 | 保存后车机更新，打开的详情不会继续播放已删除的列表内容 |
| 账号歌单加载失败 | 已保存内容仍可见，有失败说明和重试入口 |
| 音源不可播放或断网 | 显示播放错误，可重试，列表点击不会一直转圈 |
| 只从 CarPlay 冷启动 | 不需要先打开手机界面，能读取持久化资料库和恢复账号 |
| 反复连接／断开 | 无重复处理按钮事件，断开不主动暂停播放器 |
| 锁屏、导航播报、电话、方向盘控制、无线重连 | 用真机／真车核验音频会话和系统行为 |

调试日志分类为 `CarPlay`，subsystem 为 `app.eonsen.elk`。若车机没有图标，先检查 entitlement 和安装包场景注册；若有图标但页面打不开，查场景连接或模板错误日志；若能点歌但不能播放，检查现有音源和解析服务，CarPlay 使用同一条播放链路。

## 2026-09-23 验证记录

- iOS Simulator Debug 构建通过；生成的场景表包含 `elk.CarPlaySceneDelegate`，模拟器 `.xcent` 包含 CarPlay 音频 entitlement。
- 更新后的安装包在 iPhone 17e / iOS 26.5 成功启动，手机主页和原有导航可正常呈现。
- macOS Debug 构建通过。
- `script/check_carplay.sh` 通过：真实保存关系、重复成员去重、收藏、历史顺序、本地／账号歌单、空状态，以及超过显示上限仍保留完整数据。
- 本机 Device Hub 的 UI 自动化连续超时，虚拟 CarPlay 显示也未提供可截图的画面（`Timeout waiting for screen surfaces`）。因此**没有宣称已通过 CarPlay 窗口的端到端点歌测试**；上述交互清单、真 iPhone 和真车测试仍待执行。

Apple 明确建议不要把模拟器作为唯一测试手段。锁屏启动、Siri、音频混合和车辆输出应在真实环境验证。本版未实现 Siri 媒体 intent，不能把系统 Siri 可用性当成 Elk 已支持语音点歌。
