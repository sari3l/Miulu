# CarPlay 接入与测试

Miulu 的 CarPlay 是连接车机后由系统打开的独立场景，不需要在手机设置里切换“车载模式”。它使用 Apple 的列表、标签栏和正在播放模板，与手机共用 `PlayerController`、账号和 SwiftData 资料库。

## 这一版提供什么

- 主页：复用手机的今日精选、主题歌单、最近播放、个人推荐、歌单和艺人内容；本地有歌曲时提供专属电台。
- 发现：复用多音源的新歌、新专辑、热门歌单；无需登录即可浏览公共内容。
- 广播：复用网易云和 QQ 音乐电台，点开加载节目／歌曲，失败可重试。
- 资料库：所有已保存歌曲、我喜欢、本地与账号歌单、最近播放、播放队列。查看队列时可选择歌曲跳转到该位置。
- 图片行：使用 `CPListImageRowItemRowElement`，封面保持方形，标题放在图片下方，没有 CardElement 的长方形背景；非方形源图居中裁切，不拉伸。
- 歌曲集合详情：使用 `CPListTemplateDetailsHeader` 展示封面、名称、来源和数量，系统横向按钮提供播放和随机播放；移除原先混在歌曲列表中的“播放全部”行。封面加载后由系统生成自适应背景。
- 正在播放：系统播放／暂停、上一首／下一首；自定义收藏、随机和循环按钮，以及队列入口。
- 专辑封面：通过系统媒体信息提供，复用现有图片缓存；快速切歌时取消旧请求，避免上一首的封面覆盖当前歌曲。
- 按钮状态：收藏使用空心／实心星标，随机和循环使用系统选中背景；单曲循环显示带数字 1 的图标。手机修改收藏或播放模式时同步刷新。
- 手机切歌、增删收藏或保存歌单后，更新车机列表。断开 CarPlay 只释放场景，不主动停止音频。
- 车机先于手机界面启动时，也会初始化本地资料库和账号；账号同步失败时仍保留已保存内容。

列表最多展示 100 行，并进一步遵守系统提供的最大行数。详情标题区的播放与随机播放不占歌曲行，均把完整的已加载歌曲集合交给播放器，浏览上限不会截断播放队列；远端专辑和广播最多加载 500 首，艺人页目前加载前 50 首。卡片首屏最多四张，点击分组标题可查看完整分组。浏览公共内容不会批量导入资料库，播放沿用手机的临时目录队列。当前未加入车机歌词、登录流程和 Siri 点歌。没有封面地址或图片加载失败时，系统保留占位图，音频播放不受影响。

### 与 Apple Music 系统界面的边界

- Apple Music 顶部的搜索图标唤起 Siri 语音点歌，并不是键盘搜索。`CPTabBarTemplate` 中的根列表不会显示自定义导航栏按钮，这是 [CPBarButtonProviding 的公开限制](https://developer.apple.com/documentation/carplay/cpbarbuttonproviding)，与下一首按钮是否占用空间无关。按照产品要求，本版删除新增的 CarPlay 键盘搜索及其入口，不以大搜索头部或列表入口代替原生语音按钮。
- iOS 27 的迷你播放器由系统绘制，公开的 `allowsMiniPlayer` 只能整体开关，没有单独设置下一首可见性的属性。Apple 在 WWDC26 说明控制数量会随显示空间变化；Apple Music 截图中仅有播放／暂停的具体原因尚未证实，不能据此认定它使用私有接口。保留系统迷你播放器，也保留方向盘和正在播放页的切歌能力。

## 实现位置

| 文件 | 作用 |
| --- | --- |
| `Miulu/CarPlay/CarPlaySceneDelegate.swift` | 音频类 CarPlay 场景连接、激活和断开 |
| `Miulu/CarPlay/CarPlayServices.swift` | 共用手机的服务和主 ModelContext，合并启动任务 |
| `Miulu/CarPlay/CarPlayCoordinator.swift` | 模板导航、播放控制、列表更新和失败重试 |
| `Miulu/CarPlay/CarPlayBrowseCoordinator.swift` | 主页／发现／广播卡片、详情和目录播放 |
| `Miulu/CarPlay/CarPlayContentStore.swift` | 复用手机内容服务，处理账号切换与异步请求 |
| `Miulu/CarPlay/CarPlayArtworkLoader.swift` | 车机封面缓存、请求合并和等比例裁切 |
| `Miulu/CarPlay/CarPlayDetailHeader.swift` | 原生详情标题区、播放／随机播放按钮与封面更新 |
| `Miulu/CarPlay/CarPlayTemplateFactory.swift` | 系统列表、行数限制和点击完成回调 |
| `Miulu/CarPlay/CarPlayLibrarySnapshot.swift` | 从真实保存关系生成歌曲、收藏、历史和歌单 |
| `Miulu/Playback/SystemMediaControls.swift` | 向 CarPlay、锁屏等系统界面发布歌曲信息和封面 |
| `Miulu/Playback/NowPlayingArtworkLoader.swift` | 合并重复封面请求、取消过期加载，阻止异步结果串歌 |
| `Configuration/Info-iOS.plist` | iOS 专用 CarPlay 场景注册和后台音频声明 |
| `Configuration/CarPlay.entitlements` | `com.apple.developer.carplay-audio` |

参考了 [Kumone 的 CarPlay 模块](https://github.com/missuo/kumone/tree/main/Sources/Kumone/Core/CarPlay)（阅读时 HEAD：`3ecc855b48e60920af617735732b8ca8a7f5e3f7`）的场景连接、模板工厂、数据层拆分思路；这里重新实现为 Miulu 的多音源、保存关系和 Observation 模型。音频类实现使用不带 `CPWindow` 的连接回调。

`UIApplicationSceneManifest_Generation` 在 iOS 配置中设为 `NO`，避免 Xcode 自动生成的空场景表覆盖显式的 CarPlay 注册。macOS 仍使用原来的 `Miulu/Info.plist`，CarPlay UI 代码受 `#if os(iOS)` 保护。

## 路线一：使用传统 Simulator 的 iPhone 模拟器测试

这条路线需要带有传统 `Simulator.app` 的 Xcode 26.x，以及 iOS 26.5 或更新的兼容模拟器运行时；**不适用于 Xcode 27 的 Device Hub**。这一阶段不用汽车，也不需要给真 iPhone 签名。项目已给 `iphonesimulator` 构建配置 CarPlay 音频 entitlement。最低系统仍为 iOS 26.5。

1. 在 Xcode 打开 `Miulu.xcodeproj`，选择 `Miulu` scheme 和 iOS 26.5 或更新的 iPhone 模拟器，运行应用。
2. 先在手机端收藏几首可播放歌曲，创建一个本地歌单，播放一首以产生历史记录。
3. 如果使用带有传统 Simulator 应用的 Xcode，在模拟器菜单选择 **I/O → External Displays → CarPlay**，再从车机主屏打开 Miulu。这是 [Apple 模拟器文档](https://developer.apple.com/documentation/carplay/using-the-carplay-simulator) 中的路径。
4. 逐项执行下方的交互检查。空资料库应显示引导，不应把搜索缓存当成已保存歌曲。

命令行构建和检查：

```sh
xcodebuild -project Miulu.xcodeproj -scheme Miulu -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/carplay-derived CODE_SIGN_IDENTITY=- build

./script/check_carplay.sh .build/carplay-derived/Build/Products/Debug-iphonesimulator/Miulu.app
```

保留模拟器 ad-hoc 签名，不要用 `CODE_SIGNING_ALLOWED=NO` 生成要安装运行的 iOS 产物。检查脚本会验证最终 `.app/Info.plist`，能发现“Swift 编译通过，但 CarPlay 场景被构建工具覆盖”的问题。

**本机 Xcode 27 注意事项（已核实）：** Apple 的 Developer Tools Engineer 在 [DeviceHub lacks any CarPlay simulator](https://developer.apple.com/forums/thread/834440) 中明确说明：Device Hub 不支持虚拟设备的 CarPlay，只支持通过 USB 连接的真实设备。因此，在虚拟 iPhone 上找不到 CarPlay 入口是工具限制，不是 Miulu 的场景配置或尚未获批的真机权限导致。WWDC26 所说的“CarPlay Simulator 已集成进 Device Hub”不能理解为支持虚拟 iPhone。若要在权限申请期间测试界面，需要另装保留传统 Simulator 的 Xcode 26.x，并使用兼容运行时；不必替换现有 Xcode 27。

## 路线二：真 iPhone + Mac，不需要汽车

先完成下一节的真机权限和签名，然后把装好 Miulu 的 iPhone 用 USB 接到 Mac。通过 Device Hub 的 CarPlay Simulator，或从 [Apple Additional Tools for Xcode](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode) 下载独立 CarPlay Simulator，在 Mac 上显示车机界面。

独立工具连接的是**真实 iPhone**。这条路径可以先验证真实手机的 CarPlay 场景和播放，再去车上验证音频路由、方向盘按键与中断行为。Apple 在 [WWDC22 的测试介绍](https://developer.apple.com/videos/play/wwdc2022/10016/) 中演示了这条路线。

本机已安装 `/Applications/CarPlay Simulator.app`，可在“应用程序”中打开，或运行 `open -a "CarPlay Simulator"`。它不能替代虚拟 iPhone 的 CarPlay 外接显示。当前 Miulu 已使用包含 CarPlay 权限的签名 profile，在真实 iPhone 连接的 CarPlay 窗口中成功打开。

## 真机必须具备的权限

CarPlay 音频是 Apple 审批的 managed capability。只在 plist 中写一个布尔值，不能让普通开发证书获得真机 CarPlay 权限。流程见 [Apple 权限申请文档](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements)。

1. 在 [Apple CarPlay 页面](https://developer.apple.com/carplay/) 申请 Audio 类 entitlement。
2. 获批后，为 Miulu 实际使用的 App ID 启用 **CarPlay Audio App (CarPlay framework)**，更新对应 provisioning profile。
3. 在 Xcode → Miulu target → Build Settings → User-Defined，确认 `MIULU_CARPLAY_ENTITLEMENTS` 的 Debug／Release 值为 `Configuration/CarPlay.entitlements`（当前项目已启用）。
4. 确认签名使用包含 `com.apple.developer.carplay-audio` 的 profile，再构建到真实 iPhone。

也可以为一次构建传入：

```sh
xcodebuild -project Miulu.xcodeproj -scheme Miulu -configuration Debug \
  -destination 'generic/platform=iOS' \
  MIULU_CARPLAY_ENTITLEMENTS=Configuration/CarPlay.entitlements build
```

这个命令不会申请或授予权限；签名 profile 必须已经准备好。当前项目已为真机启用 `MIULU_CARPLAY_ENTITLEMENTS=Configuration/CarPlay.entitlements`。未获批的其他开发团队仍可把该值留空来构建普通 iPhone 应用，但该安装包不会获得 CarPlay 应用入口。模拟器始终使用独立的 CarPlay entitlement 配置。

### 已添加 capability，车机仍没有图标

Xcode 的 Signing & Capabilities 面板可能把权限写进通用的 `Miulu/Miulu.entitlements`。本项目的 `CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]` 会覆盖通用值，并使用 `MIULU_CARPLAY_ENTITLEMENTS` 指定的文件。如果这个变量为空，即使面板显示 CarPlay Audio、签名 profile 也已包含该权限，最终签名的 App 仍可能没有 CarPlay entitlement。

2026-09-23 已确认并修复这一情况：旧的真机构建中，profile 的 CarPlay 权限为 true，但 App 签名中缺失。现在 Debug／Release 都指向 `Configuration/CarPlay.entitlements`。修改后需要重新构建并覆盖安装到 iPhone，单纯重开 CarPlay 不会改变旧安装包的签名。

对真机 `.app` 运行 `./script/check_carplay.sh /path/to/Miulu.app`，除了检查场景注册，还会同时检查实际代码签名和嵌入的 provisioning profile，而不是只查看项目里的 entitlement 文件。

## 交互检查清单

| 场景 | 预期 |
| --- | --- |
| 空资料库、无登录 | 四个标签可打开；空列表有说明，无崩溃 |
| 主页／发现的公共歌单 | 无需账号也能加载歌曲，点歌沿用手机的播放链路 |
| 卡片与分组标题 | 点击封面打开内容，点击标题展开分组；方形封面不拉伸 |
| 广播 | 网易云与 QQ 的电台可打开，加载失败可重试 |
| 顶部迷你播放器 | 播放／暂停更新系统状态，系统可能同时显示下一首 |
| 从所有歌曲、收藏、本地歌单点歌 | 手机和车机显示同一首歌，进入系统正在播放页 |
| 详情页播放／随机播放、超过 100 首的歌单 | 标题区按钮独立于歌曲列表；播放从首曲开始，随机播放打乱完整集合，浏览限制不截断队列 |
| 空列表、加载中、加载失败 | 详情页播放和随机播放禁用；账号歌单已有的本地歌曲仍可播放 |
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

- iOS Simulator Debug 构建通过；生成的场景表包含 `Miulu.CarPlaySceneDelegate`，模拟器 `.xcent` 包含 CarPlay 音频 entitlement。
- 更新后的安装包在 iPhone 17e / iOS 26.5 成功启动，手机主页和原有导航可正常呈现。
- macOS Debug 构建通过。
- `script/check_carplay.sh` 通过：真实保存关系、重复成员去重、收藏、历史顺序、本地／账号歌单、空状态，以及超过显示上限仍保留完整数据。
- `script/check_now_playing_artwork.sh` 通过：重复刷新不重复加载、换歌立即清除旧图、请求乱序和 A→B→A 切换不串图、清空播放取消发布，以及无封面时不循环请求。
- iPhone 真机 Debug 签名构建通过；检查脚本确认 App 的实际代码签名和嵌入的 provisioning profile 均包含 CarPlay 音频 entitlement。
- iPhone 12 Pro / iOS 27.0 通过 USB 连接 Mac，CarPlay 场景成功打开；已实际点击检查资料库、歌单、最近播放、播放队列，以及“所有歌曲”和“我喜欢”的空列表引导，未出现崩溃或持续加载。空队列和空收藏截图保存在本地 `.build/carplay-qa/`。
- 添加《夜曲》后，已在真实 CarPlay 正在播放页验证《十一月的萧邦》专辑封面显示；收藏／取消收藏切换实心／空心星标和选中背景，随机开关切换选中背景，循环按关闭 → 全部 → 单曲 → 关闭切换，单曲状态显示数字 1。测试后已恢复原先的收藏开启、随机关闭、循环关闭。
- 更新安装后重新连接 CarPlay，资料库正常恢复。实测截图保存在 `.build/carplay-qa/now-playing-cover.png`、`repeat-one.png` 和 `favorite-off.png`。安装期间若旧场景留白，可断开再连接 CarPlay 会话后重新打开 Miulu。
- 此次《夜曲》试播遇到“Joox 备用音源：pyncmd 未返回可用的播放地址”；封面与按钮测试通过，但本次未因此宣称音频播放、切歌和完整队列流程通过。Device Hub 的手机 UI 自动化仍超时；手机侧联动和真实车辆测试仍需补充。
- 主页／发现／广播移植后，iOS 真机和 macOS 构建通过；公共发现与艺人内容的现有检查脚本通过。初次真机截图确认四页与在线推荐显示，但发现根标签页的导航栏搜索被系统隐藏，长卡片也拉伸了方形封面。
- 后续截图确认 CardElement 即使使用方形封面，仍保留不需要的长方形背景；已切换到 RowElement，使封面和下方文字直接显示在页面上。用户确认要参考的是 Apple Music 的 Siri 语音入口，新增的 CarPlay 键盘搜索已删除。
- 删除搜索后的真机构建和 `check_carplay.sh` 通过，最终安装包已覆盖安装。重新建立 CarPlay 会话后已实测主页与发现：主页直接展示精选，方形图片和下方标题没有 CardElement 背景，发现直接展示新歌和专辑，没有残留搜索入口。截图为 `.build/carplay-qa/native-rows-no-search.png` 和 `discover-no-search.png`。本轮未重新验证完整音频播放链路。
- 详情页改用 `CPListTemplateDetailsHeader`，删除占用歌曲行的“播放全部”。真机截图 `.build/carplay-qa/detail-native-buttons.png` 已确认方形封面、标题、歌曲数量、系统「▶ 播放」胶囊按钮和圆形随机按钮；`CPPlaybackConfiguration` 用于提供首个按钮的系统播放图标，背景由系统根据封面生成。
- 本次对照测试中，从歌曲行播放《Rain after Summer》后，正在播放页正确显示封面，进度推进到 0:38；随后已暂停。标题区按钮的早期实现点击无响应，现已改为通过详情模板初始化接口注册标题区、保留按钮对象并原地更新数据，避免异步封面加载时重复替换标题区。最终构建已安装，Mac 窗口自动化随后持续报 `noWindowsAvailable`，因此最终版本的播放／随机按钮回调仍待手动复测，不能将外观检查当成交互通过。

按钮实现依据 Apple 的 `CPNowPlayingButton.isSelected` 语义：自定义图片按钮可用它表示选中状态，系统预设按钮则有自己的状态来源；`CPNowPlayingImageButton` 图片会被系统重新着色，因此不依赖图片 tint 表示开关。

Apple 明确建议不要把模拟器作为唯一测试手段。锁屏启动、Siri、音频混合和车辆输出应在真实环境验证。本版未实现 Siri 媒体 intent，不能把系统 Siri 可用性当成 Miulu 已支持语音点歌。
