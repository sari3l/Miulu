# 音乐账号登录与 iCloud 同步

Miulu 保留网易云音乐扫码登录，以及 QQ 音乐的微信／QQ 扫码登录。仅安装 iOS 版本也能使用原有扫码流程；iCloud 恢复是额外入口，不是登录前提。iOS 登录 sheet 的关闭按钮位于左上角工具栏。

## 使用方式

1. Mac 和 iPhone 安装同一开发团队签名的 Miulu，使用同一 Apple 账户，并开启 iCloud 的“密码与钥匙串”同步。
2. 在任一设备完成扫码登录。升级前已保存的登录信息也会迁移到新的存储并尝试同步。
3. 另一台设备启动 Miulu 或回到前台后会检查登录信息；前台期间每 30 秒检查一次。也可在登录 sheet 或账号设置中选择“从 iCloud 恢复”。
4. 云端没有凭证或暂时不可用时，可继续扫码。恢复失败不会清除已有的本地凭证。

系统决定 iCloud 钥匙串的上传、下载时机。“检查登录同步”只能重新读取系统当前提供的记录，不能强制下载，也不能保证立即到达。凭证到达后，Miulu 会向音乐服务校验账号；服务器若拒绝该会话，仍需重新扫码。

## 歌单同步进度

账号恢复后先获取歌单列表，歌曲在需要时载入。歌单详情中的“查看同步进度”可打开进度窗口，展示获取歌曲、整理歌曲、更新歌单和保存的真实阶段；有可计数的工作时显示当前步骤的进度，网络等待和保存阶段不显示估算百分比。

首次同步至少 500 首歌曲的歌单，在详情页等待超过 350 毫秒后自动打开一次。较小歌单、快速完成的任务和后续刷新不会自动打断浏览。选择“收起，继续同步”或下滑关闭后，同步会在 App 内继续，可从同一入口重新打开；重复刷新复用正在执行的任务。只有保存成功才显示“同步完成”。这里的继续同步不承诺 App 被系统挂起或终止后仍能运行。

## 资料库写入边界

页面通过 `LibraryCollectionStore`、`CatalogFavoriteStore` 等业务服务提交 ID 和值类型命令。所有服务先进入同一 `ModelContainer` 的 `LibraryPersistence` 写入队列，再在私有后台 context 中读取目标并开始第一次模型修改；页面不持有数据库对象，也不能先修改 SwiftData 模型，再等待保存。自动保存关闭，远端网络请求放在写入许可之外。收藏命令捕获目标及期望状态，普通离页不会取消已接受的命令。

账号歌单导入、移除歌曲、删除歌单、身份合并、收藏和播放历史写入统一由 `BackgroundLibraryWriter` 在后台任务内创建独立 `ModelActor` 和 context，使用 `LocalEntityEngine` 的身份匹配算法。跨 actor 只传快照、ID、提交凭证与结果，不传 SwiftData 模型。后台事务一次保存，保存前出错只回滚私有 context；兼容调用方已有的前台修改先作为独立基线保存，基线保存失败时保留待保存内容并停止导入。

后台还负责生成不可变的 `LibraryReadSnapshot`。提交后的 `LibraryWriteReceipt` 携带完整读快照、保留／删除的 ID 和身份重定向；`LibraryReceiptHydrator` 在后台验证后，将快照交给 `LibraryReadStore` 发布。页面通过 `@LibraryRead` 读取，播放器、小组件和 CarPlay 复用同一值类型读层，不刷新或访问旧 context 的实体关系。写入许可一直持有到交接结束，期间收藏和播放历史异步排队。保存成功后，即使发起页面取消或账号退出，也必须完成交接；交接失败则保留旧的安全快照和恢复任务，在恢复成功前拒绝后续写入。页面、导航和编辑草稿不因数据库刷新而整体重建。

小命令通过显式 `LibraryReadUpdateScope` 限定快照更新范围：歌单标题等信息复用不变的成员值；已有专辑、艺人的收藏只更新相关状态；已有歌曲的收藏和播放历史更新对应系统歌单的旧／新条目、计数和派生成员关系。所有索引与签名仍在后台生成，避免每次操作读取整个 SwiftData 关系图。基线只能在取得写入许可、完成恢复及兼容修改发布之后获取，真正空库与尚未加载的状态分别记录。范围外的插入、删除、身份合并或关系变更仍由同一后台服务完整读取，不在主线程补做。增量结果还携带基线版本；提交后版本不匹配时重新后台读取已提交数据，不重执业务命令。

账号会话版本变化会同时撤销该来源及账号列表尚未进入最终提交的作业；已经获准保存的作业完成结果交接后，退出流程才结束。旧库首次整理、历史归并及遗留 staging 清理由 `BackgroundLibraryStartup` 在内容页面挂载前完成，失败回滚整个后台事务。

同步删除、重复身份合并和旧版 provider 关系均在后台事务内处理，不再回退前台分批导入。旧读快照不依赖持久对象，因此物理删除后、发布新快照前仍可安全显示。合并会在同一事务保存带实体类型的旧 ID 别名，重启后的导航及小组件命令仍可找到保留对象；真正删除的目标不会被迟到命令重新创建。歌单条目操作还核对条目 ID、所属歌单和来源端点，避免删除已被重新绑定的条目。

## 退出与失效

- **仅退出此设备**：清除本机账号并持久化自动恢复暂停标记。另一台设备保持登录；本机重启也不会自动重新登录。主动选择“从 iCloud 恢复”或再次扫码后可恢复。
- **退出所有 Miulu 设备**：写入同步的退出记录，其他设备收到后退出。离线设备需联网、收到系统同步并打开 Miulu 后生效。
- **服务器判定凭证过期**：只清理本机凭证，并记住已拒绝的同步版本，避免每次检查重复导入。另一设备新完成的扫码登录可提供新版本。

这里的“所有设备”指共享该 iCloud 钥匙串记录的 Miulu，不是注销 QQ／网易云官方 App，也不是立即撤销服务端 token。尤其网易云的本地退出不能调用 `/logout`，否则会撤销其他设备复用的服务端会话。

## 存储与签名

凭证只存入 Keychain，不写入 UserDefaults、CloudKit、日志或普通文件。每个音乐来源独立存储。

| 用途 | Keychain service | 属性 |
| --- | --- | --- |
| 旧版迁移来源 | `app.eonsen.elk.music-session` | 原查询方式，兼容旧 macOS 钥匙串 |
| 本机状态 | `app.eonsen.elk.music-session.local.v2` | 不同步，`WhenUnlockedThisDeviceOnly` |
| 同步记录 | `app.eonsen.elk.music-session.sync.v1` | `kSecAttrSynchronizable = true`，`WhenUnlocked` |

新记录在 macOS 使用 Data Protection Keychain。iOS 和 macOS 的 entitlement 文件都声明 `$(AppIdentifierPrefix)app.eonsen.elk` 访问组，查询使用签名后的默认组。两端最终签名中的组必须相同；只有 Bundle ID 相同而签名前缀不同，不能共享记录。若更换构建配置、禁用 CarPlay entitlement 文件或换开发团队，需要重新核对最终签名中的访问组。

同步内容只保留登录所需的字段：网易云为 `MUSIC_U`、`__csrf`、`MUSIC_A`、`NMTID`；QQ 使用最终音乐凭证字段白名单，不包含 `qrsig`、`p_skey` 等扫码中间态。常规 HTTP cookie 更新仅写本地；只有完成账号校验的扫码登录和旧版迁移会发布云端记录。

同步记录带格式版本和随机代次 ID；退出所有设备使用空会话记录，避免旧版凭证在稍后上线时重新恢复账号。设备本地状态先持久化，再移除旧凭证。云端暂不可用时保留本地会话与待上传标记，下次检查重试。并发请求使用来源级修订号，较旧请求不能覆盖本进程内较新的退出或恢复结果；跨设备冲突最终由系统钥匙串同步解决。

## 验证

资料库服务层的本地回归入口：`check_library_persistence.sh` 检查写入互斥、取消、基线保存失败与交接恢复；`check_library_background.sh` 使用实际生产 worker、SQLite 和 5,000 首数据检查执行线程、单次提交、回滚、收藏／播放历史并发及旧库整理。`check_library_deletion.sh` 覆盖 5,000→10→0 首同步、歌单物理删除、跨三类实体合并、持久别名与旧快照安全；`check_library_read_boundaries.sh` 阻止展示层重新引入直接数据库查询或实体引用。`check_account_import.sh` 和 `check_account_playlists.sh` 保留原有导入、身份匹配、账号和歌单语义回归。这些受控测试不能替代真实 iCloud 到达、真实账号登录或真机掉帧测量。

`check_library_read_updates.sh` 使用实际业务服务和独立 SQLite 容器，对照增量与完整读快照的所有字段、成员索引及缓存签名，并验证未保存基线、提交后取消、版本冲突恢复和 5,000 首收藏重排回滚。统一入口的测试也覆盖同库不同 context 的恢复与缓存通知，避免把 context 生命周期误当作数据库生命周期。

`./script/check_account_sync.sh` 使用共享内存存储模拟两台设备，不读写真正的钥匙串或联网。覆盖迁移、晚到的云端账号、来源隔离、局部 cookie 更新、本机退出、全设备退出、失效记录、旧请求写入、同步错误重试，以及 QQ 中间凭证过滤。

2026-09-23 验证结果：40 项同步存储检查、来源注册检查、iOS 模拟器构建、iPhone 真机目标签名构建和 macOS 签名构建通过。两端签名访问组均为 `<TeamID>.app.eonsen.elk`。QQ 与网易云的扫码 sheet、QQ 登录方式切换、左侧关闭和无云端凭证时回到扫码流程已在模拟器验证。完整音乐来源检查在调用播放回退测试时因“pyncmd 未返回可用的播放地址”失败，因此不宣称全量回归通过。

模拟器可验证 sheet、扫码方式切换、关闭、云端无凭证时继续扫码；不能替代以下真机验收：

1. Mac 完成 QQ／网易云扫码后，iPhone 收到并成功校验账号，加载个人歌单。
2. 在 iPhone 本地退出，确认 Mac 仍能读取账号数据；重启 iPhone 不自动恢复，主动恢复有效。
3. 退出所有 Miulu 设备，确认另一设备收到同步后退出；再用新扫码登录恢复。
4. iCloud 未启用或网络不可用时，扫码与已有本地登录仍可使用。

Apple 参考：[同步 Keychain 项目](https://developer.apple.com/documentation/security/ksecattrsynchronizable)、[Data Protection Keychain](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain)、[钥匙串访问组](https://developer.apple.com/documentation/security/keychain-access-groups)。
