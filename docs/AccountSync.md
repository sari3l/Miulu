# 音乐账号登录与 iCloud 同步

Elk 保留网易云音乐扫码登录，以及 QQ 音乐的微信／QQ 扫码登录。仅安装 iOS 版本也能使用原有扫码流程；iCloud 恢复是额外入口，不是登录前提。iOS 登录 sheet 的关闭按钮位于左上角工具栏。

## 使用方式

1. Mac 和 iPhone 安装同一开发团队签名的 Elk，使用同一 Apple 账户，并开启 iCloud 的“密码与钥匙串”同步。
2. 在任一设备完成扫码登录。升级前已保存的登录信息也会迁移到新的存储并尝试同步。
3. 另一台设备启动 Elk 或回到前台后会检查登录信息；前台期间每 30 秒检查一次。也可在登录 sheet 或账号设置中选择“从 iCloud 恢复”。
4. 云端没有凭证或暂时不可用时，可继续扫码。恢复失败不会清除已有的本地凭证。

系统决定 iCloud 钥匙串的上传、下载时机。“检查登录同步”只能重新读取系统当前提供的记录，不能强制下载，也不能保证立即到达。凭证到达后，Elk 会向音乐服务校验账号；服务器若拒绝该会话，仍需重新扫码。

## 退出与失效

- **仅退出此设备**：清除本机账号并持久化自动恢复暂停标记。另一台设备保持登录；本机重启也不会自动重新登录。主动选择“从 iCloud 恢复”或再次扫码后可恢复。
- **退出所有 Elk 设备**：写入同步的退出记录，其他设备收到后退出。离线设备需联网、收到系统同步并打开 Elk 后生效。
- **服务器判定凭证过期**：只清理本机凭证，并记住已拒绝的同步版本，避免每次检查重复导入。另一设备新完成的扫码登录可提供新版本。

这里的“所有设备”指共享该 iCloud 钥匙串记录的 Elk，不是注销 QQ／网易云官方 App，也不是立即撤销服务端 token。尤其网易云的本地退出不能调用 `/logout`，否则会撤销其他设备复用的服务端会话。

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

`./script/check_account_sync.sh` 使用共享内存存储模拟两台设备，不读写真正的钥匙串或联网。覆盖迁移、晚到的云端账号、来源隔离、局部 cookie 更新、本机退出、全设备退出、失效记录、旧请求写入、同步错误重试，以及 QQ 中间凭证过滤。

2026-09-23 验证结果：40 项同步存储检查、来源注册检查、iOS 模拟器构建、iPhone 真机目标签名构建和 macOS 签名构建通过。两端签名访问组均为 `29V78U76L9.app.eonsen.elk`。QQ 与网易云的扫码 sheet、QQ 登录方式切换、左侧关闭和无云端凭证时回到扫码流程已在模拟器验证。完整音乐来源检查在调用播放回退测试时因“pyncmd 未返回可用的播放地址”失败，因此不宣称全量回归通过。

模拟器可验证 sheet、扫码方式切换、关闭、云端无凭证时继续扫码；不能替代以下真机验收：

1. Mac 完成 QQ／网易云扫码后，iPhone 收到并成功校验账号，加载个人歌单。
2. 在 iPhone 本地退出，确认 Mac 仍能读取账号数据；重启 iPhone 不自动恢复，主动恢复有效。
3. 退出所有 Elk 设备，确认另一设备收到同步后退出；再用新扫码登录恢复。
4. iCloud 未启用或网络不可用时，扫码与已有本地登录仍可使用。

Apple 参考：[同步 Keychain 项目](https://developer.apple.com/documentation/security/ksecattrsynchronizable)、[Data Protection Keychain](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain)、[钥匙串访问组](https://developer.apple.com/documentation/security/keychain-access-groups)。
