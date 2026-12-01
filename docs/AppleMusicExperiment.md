# Apple Music 实验

分支：`codex/apple-music-playback`。

设置 → **实验室** 提供 Apple Music 与 YouTube Music 两个独立全局开关，默认关闭，保存于本机。关闭 Apple Music 会隐藏账号胶囊、账号管理和搜索来源入口，停用原生播放、账号恢复、歌单同步与云端追加；取消进行中的播放，并撤销未提交的歌单写入权限。现有系统授权、搜索来源偏好和已导入的统一歌曲记录保留。主动开启 Apple Music 时请求设备授权；先前已开启但未授权的设备也可从连接按钮或主动搜索触发授权。

## 播放结构

```text
界面 / 系统媒体按键
        ↓
PlayerController：队列、循环、随机、备用音源、历史、歌词
        ↓
PlaybackDispatcher：当前播放器、播放会话、暂停、停止、拖动进度
        ├── AVPlayerPlaybackEngine：现有音频 URL、双播放器 Automix
        └── MusicKitPlaybackEngine：ApplicationMusicPlayer、Apple Music 歌曲 ID
```

调度器只允许一个来源播放。切换到 Apple Music 时会清理两个 AVPlayer；切回 URL 时会停止 MusicKit。每个加载会话有独立标识，过期的进度、结束和错误事件不能修改新会话。MusicKit 异步操作串行执行，防止旧 Play/Prepare 的完成覆盖新歌曲或暂停意图。

Apple Music 使用单曲原生队列。下一首、上一首、单曲循环、随机和连续播放仍由 Miulu 决定，以支持同一队列中的跨来源歌曲。原生播放能力通过 `MusicNativePlaybackService` 注册，不伪造 `streamURL`，也不进入 AVPlayer Automix。现有 AVPlayer 的 item 观察、备用音源重试与 Automix 细节暂时保留在 PlayerController 中。

## 使用

1. 在 Apple Developer 后台的 App ID `app.eonsen.elk` 中启用 MusicKit App Service，使用同一个 Bundle ID 签名应用。框架自动管理开发者与用户令牌，无需内置私钥。
2. 在“设置 → 实验室”主动开启 Apple Music 后，系统弹窗请求媒体与 Apple Music 访问权限，使用系统“音乐”App 当前的 Apple 账号。也可点击 macOS 左下角账号胶囊中的 Apple Music 音符或移动端 Apple Music 入口，再点击“连接 Apple Music”；“设置 → 音乐账号 → Apple Music”提供相同入口。
3. 实验开启后，Apple Music 搜索来源默认选中；旧版本偏好迁移一次，此后保留手动选择。关闭再开启实验不会重置搜索来源选择。
4. 选择 Apple Music 歌曲播放。当前实验分支将可用的 Apple Music 官方播放排在 QQ、网易、Joox 前面；未授权、未订阅或歌曲不可用时沿用有限的来源回退策略。
5. 系统账号已授权且开启云端资料库时，Apple Music 会加入现有账号歌单同步。点击账号入口的刷新按钮可重新检查账号并刷新歌单目录；打开歌单时通过现有同步进度入口导入歌曲。

开关关闭时，普通启动、浏览和搜索不会请求系统授权或发送 Apple Music 请求。开启后，浏览本身不触发系统授权，主动搜索可请求尚未决定的授权。iOS、macOS、visionOS 的主应用 Info.plist 已包含 `NSAppleMusicUsageDescription`。授权属于当前设备，不使用 QQ/网易的扫码登录或 iCloud 凭据同步。

Apple Music 入口显示设备授权状态与曲库播放资格。拒绝或受限后不会反复请求授权，需要在系统设置管理访问权限；账号切换在系统“音乐”App 完成。已经授权但没有有效订阅时，授权图标仍显示连接状态，面板会提示订阅要求。订阅检查失败会单独显示错误，不会当作没有订阅。

macOS 账号弹出面板使用紧凑单行布局：左侧图标与简短状态，右侧授权/刷新图标按钮。账号设置中 Apple Music、QQ 和网易复用相同的头像、标题、状态与右侧操作布局；Apple Music 显示授权/订阅状态，错误详情仅在发生错误时显示，鼠标悬停可查看完整状态。Apple Music 图标使用提供的 `music-note-icon-only.svg` 路径，收紧导出画布空白以匹配其他来源图标大小；授权后着品牌色，未授权时置灰。

## 歌单与歌曲入口

```text
MusicKit 系统账号 → MusicAccountStore 账号与会话校验
    → LibraryCollectionStore.syncAccountPlaylists（歌单目录）
    → LibraryCollectionStore.refreshAccountPlaylist（歌曲）
    → AccountPlaylistImporter / CatalogSearchImporter
    → LocalEntityEngine / 统一歌曲记录 / LibraryReadStore

现有歌曲菜单 → LibraryCollectionStore.add
    → 选择目标歌单来源的已验证歌曲映射
    → AppleMusicService → AppleMusicLibraryClient（云端追加）
    → 原有后台写入器提交歌单成员并发布资料库更新
```

Apple Music 使用独立的系统账号能力，参与资料库账号名单，但不参与扫码、应用内退出或 iCloud 凭据同步。MusicKit 生成开发者与用户令牌，令牌仅保留在内存；缓存所有者与写操作绑定使用用户令牌摘要。MusicKit 不提供真实 Apple 账号 ID，因此该摘要表示凭据会话，令牌变化会使旧请求作废并重新同步。授权撤销或云端资料库关闭会移出同步名单；临时检查失败保留已有账号并记录错误。

个人歌单和歌曲请求读取全部分页，分页地址限定为 Apple Music 的个人资料库端点。写请求显式携带 MusicKit 生成的当前会话凭据；发送前及返回后检查会话，账号切换后不能提交旧请求结果。完整歌单仍通过原有导入器与后台写入事务落库。

库内歌曲有 `playParams.catalogId` 时使用曲库歌曲 ID，与搜索结果复用同一来源映射；仅有资料库 ID 时保留 `library:` 标识，通过 `MusicLibraryRequest<Song>` 查询原生播放对象。歌单中的音乐视频不导入歌曲层。添加到 Apple 歌单时，曲库歌曲写为 `songs`，仅资料库歌曲写为 `library-songs`。

歌曲菜单、队列与搜索添加均复用现有 `LibraryCollectionStore.add`。本地歌单接受所有来源；账号歌单选取该歌曲已有的目标来源映射，并按此映射去重。例如当前显示 QQ 的统一歌曲已有 Apple 映射时，向 Apple 歌单发送 Apple ID；没有 Apple 映射时不提供该目标，不通过名称猜测 ID。

Apple Music 的编辑权限来自歌单 `canEdit`。当前 API 适配器仅开放追加；持久化歌单能力会禁用移除与移动，包括无法执行删除补偿的移动目标。仍可将 Apple 歌曲加入本地歌单，在本地按原有逻辑管理。

## 当前范围和限制

- 已接入歌曲搜索、个人歌单目录与歌曲同步、统一歌曲导入、现有添加歌单入口、原生播放、暂停/恢复、进度、播放结束、跨来源切换、历史和媒体控制。
- 已接入歌曲、专辑和艺人搜索，以及专辑曲目、艺人热门歌曲/专辑和公开歌单的只读详情。官方歌词正文尚未实现。Apple Music 歌词使用已启用的 pyncmd 备用查询：按歌曲名、艺人及专辑/时长校验同一录音，再使用匹配来源的歌词 ID 拉取歌词和翻译；未匹配时显示不可用。此过程不更换播放来源，也不把 Apple ID 发给其他来源。
- 云端歌单同步要求设备授权及系统账号启用云端资料库；曲库播放资格与资料库同步资格分别检查。Apple 歌单暂不支持通过本应用移除、移动歌曲或创建云端歌单。
- Apple Music 云端追加返回成功后，服务端资料库可能延迟反映变化；本地通过既有事务提交成功成员，后续刷新以云端结果为准。
- MusicKit 不提供本适配器可设置的应用内音量；Miulu 音量与 Automix 仍只作用于 AVPlayer，Apple Music 使用系统音量。
- macOS 的 AVPlayer 绑定式 AirPlay 控件在 Apple Music 播放时禁用，请使用系统音频输出设置。
- 首版跨引擎切换不做交叉淡入淡出。MusicKit 的播放状态和自然结束通过单曲队列及进度轮询适配，需用有效订阅在设备上验证网络中断、后台、耳机按键与锁屏切歌。
- macOS/iOS/visionOS 编译检查与模拟原生引擎的回归测试不能证明账号授权、地区曲库及受保护音频实际可播。真实播放需要启用 MusicKit 的签名应用与有效订阅。

## 验证

实验室回归入口：`check_source_registry.sh`（默认关闭、持久化、独立开关、即时服务能力门控）、`check_search_state.sh`（搜索与历史卡片、过期请求、禁用页面、保留搜索偏好）、`check_unlock_health.sh`（YouTube 门控、旧设置隔离、探测与解析取消）、`check_account_concurrency.sh`（同步名单、晚到账号、写入权限撤销）、`check_playback_intent.sh`（关闭原生播放及异步加载隔离）。测试使用独立偏好与模拟账号，不操作真实歌单。

2026-10-11 实验室验证：以上回归及来源契约离线检查通过；macOS 签名构建、启动和 iOS Simulator 全量构建通过。macOS 实际检查两个开关默认关闭、开启后的账号／搜索／备用音源入口、重启保留开启状态、关闭后的即时隐藏。验证后两个实验开关恢复关闭。异步原生准备完成后会清理已停用引擎，避免旧任务恢复播放。

`./script/check_playback_intent.sh` 包含真实 AVPlayer 与模拟 MusicKit 引擎的混合队列测试：双向切换、暂停/恢复、拖动进度、循环、队列结束、授权/订阅失败、过期回调、加载期间暂停、异步 Play 期间暂停。

`./script/check_account_playlists.sh --apple` 使用生产 Apple 资料库客户端和现有 SwiftData 资料库链路，HTTP 与账号为模拟边界：分页、编辑权限、曲库/资料库歌曲 ID、204 追加响应、账号切换、分页循环/外站地址、统一歌曲合并、成员去重、目标来源选择、禁止移除与移动。`./script/check_account_concurrency.sh` 包含系统账号加入名单、临时失败保留缓存、显式刷新、写入权限撤销、账号切换及授权撤销。

2026-10-11 验证结果：

| 检查 | 结果 |
| --- | --- |
| macOS 签名构建和 `build_and_run.sh --verify` 启动 | 通过 |
| iOS Simulator 全量编译 | 通过 |
| 播放意图、回退、历史、循环、Automix 与新增原生播放器调度回归 | 通过 |
| 来源注册、音乐来源契约、播放来源解析、音频会话 | 通过 |
| 新增播放模块、Apple Music 服务与授权界面的 visionOS SDK / Swift 6 类型检查 | 通过 |
| macOS 账号设置界面 | 已检查，Apple Music、QQ、网易使用相同的账号行布局、字号、头像尺寸和右侧操作对齐，长说明已移除 |
| macOS 三来源账号胶囊与 Apple Music 连接面板 | 已检查，第三段音符入口及右侧刷新图标正常显示，QQ 账号面板可打开 |
| 账号入口变更后的 macOS / iOS 编译与来源契约离线检查 | 通过；在线 QQ 解锁探测因 pyncmd 未返回可用地址失败 |
| visionOS 全量编译 | 未通过：已有 `isExternalPlaybackActive`、`glassEffect`、`ToolbarSpacer` 的平台兼容问题 |
| 代码组织检查 | 未通过：已有 AccountViews、DesktopLyricsPanel、SynchronizedLyricsView 超过 700 行；基线分别为 725、710、1136 行 |
| 实际 Apple Music 授权和受保护歌曲播放 | 已启用 MusicKit App Service，签名应用实际搜索并播放 `Nocturne — Jay Chou`（夜曲），进度正常推进 |
| 统一歌曲层与 Apple 资料库客户端回归 | 通过：生产 API 客户端读取模拟分页、追加协议和会话检查；现有导入器、集合 Store 与 SwiftData 验证统一歌曲合并、目标来源 ID、去重和追加权限 |
| 含 Apple 场景的完整账号歌单回归 | 15 个场景通过，涵盖本地歌单、并发加载、账号切换、5000 首同步进度、修改会话边界及 SQLite 保存/回滚 |
| 系统账号与原有 QR/Keychain 账号并发回归 | 43 项检查通过 |
| 本次歌单接入后的 macOS / iOS 构建、播放与来源回归 | macOS 签名构建和启动、iOS Simulator 构建通过；147 项播放检查、来源注册和来源契约离线检查通过 |
| Apple 资料库客户端、服务和资料库歌曲原生播放的 visionOS SDK 类型检查 | Swift 6 完整并发检查通过；visionOS 全量构建仍有上表列出的既有兼容问题 |
| 实际 Apple 个人歌单同步与追加 | 尚未实测：当前系统账号未开启云端资料库；回归测试不访问真实账号或修改真实歌单 |

参考：[MusicKit](https://developer.apple.com/documentation/musickit)、[自动令牌配置](https://developer.apple.com/documentation/musickit/using-automatic-token-generation-for-apple-music-api)、[ApplicationMusicPlayer](https://developer.apple.com/documentation/musickit/applicationmusicplayer)、[个人歌单](https://developer.apple.com/documentation/applemusicapi/get-all-library-playlists)、[歌单歌曲关系](https://developer.apple.com/documentation/applemusicapi/fetch-a-relationship-on-this-resource-by-name-5l22w)、[追加歌曲](https://developer.apple.com/documentation/applemusicapi/add-tracks-to-a-library-playlist)。


## 2026-10-16 搜索、分类与推荐

- Apple Music 实验开关仍默认关闭。关闭时注册器不提供该来源，发现页立即移除 Apple Music 数据并取消相关加载；读接口在请求前后再次检查开关和设备授权。重新开启后旧响应不能覆盖新的数据。
- 开启开关时请求设备授权；先前已开启但未授权的设备，在首次主动搜索时也可触发授权。授权改变后自动重新搜索，失效的 Apple Music 缓存会清理，QQ、网易的成功缓存保留。
- iOS 搜索页将标题、输入框、渠道/资料库范围放在同一布局中；来源未授权或 Apple Music 搜索失败时显示连接/重试入口。顶部账号区在开启实验后显示 Apple Music。
- 工具栏图标和统一账号清单共用来源名单：开启后按 Apple Music、QQ、网易排列，关闭后同时移除 Apple Music。移动端点任一来源图标都先打开完整账号清单，再由 Apple Music 行进入系统授权/资料库状态；授权图标不依赖云端资料库是否开启。
- 同等相关度的搜索结果、同一录音的首选提供者按 Apple Music → QQ → 网易排序，并保留其他来源映射。无文本匹配的高优先级来源不会压过有匹配的其他来源。
- 搜索类别优先读取当前 Apple Music 地区的官方 Genre 数据；不可用时回退 QQ，再回退网易。类别详情使用流派歌单榜单，无数据或该组合不支持时改用该流派的歌单搜索。
- 首页个人推荐使用 `MusicPersonalRecommendationsRequest` 的歌单数据，与当前 MusicKit 用户令牌摘要绑定，不要求为了推荐而开启云端资料库；不保存令牌。关闭实验或变更授权后隐藏并隔离旧推荐。
- 首页主题精选使用 Apple Music 公开歌单数据；新歌/新专辑从官方榜单筛选最近 60 天已发行的内容。没有 Apple 数据时仍可显示 QQ、网易的数据；没有将普通热门歌曲伪装为新歌。
- 个人推荐、主题精选和发现页在来源内保留推荐顺序（主题精选使用每日稳定排序），来源之间统一优先 Apple Music → QQ → 网易；空内容由下一来源补齐。
- 本次搜索状态、显示顺序、开关及晚到响应、分类缓存回归使用独立偏好和模拟网络。平台编译不等于真实账号/地区的接口验收，实际内容仍需在开启 Apple Music 且已授权的设备上验证。

2026-10-16「逆言」真机验收：新 Debug 构建已安装并启动。用户协助导航，直接抓取真机截图确认搜索标题/输入框/范围顺序；关闭时无 Apple Music 入口；开启授权后搜索能返回结果、Apple Music 流派和封面能加载，主页今日精选优先显示标注 Apple Music 的歌单。统一账号清单首项为 Apple Music，授权后的粉色图标与 toolbar 一致，QQ/网易登录状态及设置入口正常保留。此设备系统云端资料库未启用，菜单显示“资料库未开启”，不等于实验开关关闭或授权失败。证据见 `.build/acceptance-niyan-20261016/acceptance.json` 及对应截图；个人推荐区域、菜单进入详情后的交互及关闭后的清理尚未完成真机验收，不将编译/回归结果替代这些检查。
