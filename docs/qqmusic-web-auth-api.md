# QQ Music 网页端登录与接口契约

> QQ Music 协议事实和研究基线以 [QQ Music 网页协议参考](./qqmusic-web-protocol-reference.md) 为唯一入口。本文只记录 Miulu 当前实现差异、合同检查和人工验收；出现冲突时，Miulu 现状以代码和合同脚本为准。

本文记录 Miulu 对 QQ Music 网页端的兼容边界。接口名、参数和响应路径于 **2026-09-02** 通过 `y.qq.com` 当前页面脚本及 QQ Music 官方域名的实际响应核对；它们是网页端内部契约，不是腾讯承诺长期稳定的开放 API。上线前和接口异常时应先运行：

```sh
./script/check_qqmusic_web_contract.sh
./script/check_qq_unlock_fallback.sh
```

这些脚本只发匿名请求，不读取本地 Cookie 或 Keychain。二维码和图片检查使用 `curl --disable` 忽略用户 `.curlrc`；资源检查会临时编译一个使用 CryptoKit 与 ephemeral `URLSession` 的 Swift probe，实际走签名加密的 `musics.fcg`。Unlock probe 直接编译生产环境的 fallback policy、匹配器和 pyncmd client，执行正反例并验证候选 HTTPS 音频可由 AVFoundation 解析，且有 20 秒总截止时间。系统代理配置仍由对应网络栈正常使用。脚本会在内存中确认新响应含有效的临时 `qrsig`/`uuid` 和二维码图片，但不轮询、不授权、不输出或持久化这些临时标识。它们不能替代下文的人工扫码验收。

macOS 和移动端都已有 QQ Music 账号入口，但当前实现统一使用上文所述的 **QQ/微信官方二维码流程**，并未实现 QQ 或微信客户端的 native deep-link OAuth。iPhone 无法用同一台设备扫描自己屏幕上的二维码：移动端验收需要另一台装有 QQ/微信的设备扫码，或把二维码显示在另一块可信屏幕上；不要通过截图上传到第三方服务来“代扫”。

## 网络与会话边界

- 普通资源请求使用当前官网浏览器传输：将由可选 `comm` 和 `{module, method, param}` 组成的同一份 JSON 字节先生成 `zzc` 签名，再以 AES-128-GCM 加密，向 `POST https://u.y.qq.com/cgi-bin/musics.fcg?encoding=ag-1&sign=...` 发送标准 Base64 文本；响应按官网当前 ag-1 循环 XOR key 解码后再解析 JSON。签名和加密之间不得重新序列化请求，否则 JSON key 顺序变化会令签名失效。
- 官网资源请求发送 `Origin: https://y.qq.com`、`Referer: https://y.qq.com/`、`text/plain` 和正常浏览器 `User-Agent`。AES-GCM 每次生成新的 12 字节安全 nonce，body 的原始布局是 `nonce | ciphertext | tag`。
- 登录换取 QQ Music 凭据是上游 OAuth 回调的协议例外：继续向 `musicu.fcg` 发送未加密 JSON 文本，但声明 `application/x-www-form-urlencoded`，并按 `u → szu → shu` 顺序回退。该例外不能扩散到搜索、歌单、歌词或播放等资源接口。
- `zzc` permutation、AES key 和 ag-1 response key 都来自当前网页 bundle，属于可能轮换的内部常量。静态契约检查固定已知签名向量，线上异常时还必须用官网当前 bundle 与匿名加密探测复核，不能悄悄退回旧明文资源传输。
- 仅接受 HTTPS 业务地址；播放接口返回的 CDN 基址和相对 `purl` 也必须在组合后再次校验。
- QQ 源使用 `URLSessionConfiguration.ephemeral`，关闭自动 Cookie 接受和共享 Cookie 存储。OAuth 中间 Cookie 只在当前授权请求间显式传递，不进入系统 Cookie 池。
- 搜索和歌词使用官网公共逻辑信封。歌词固定匿名；搜索在存在 credential 时当前会先携带会话，收到已分类的失效码后按 revision 清理旧会话并匿名重试。账号私有读写和播放 URL 不能匿名降级。

典型网页 `comm` 为：

```json
{
  "ct": 24,
  "cv": 4747474,
  "platform": "yqq.json",
  "uin": "0",
  "g_tk": 5381,
  "g_tk_new_20200303": 5381,
  "format": "json",
  "inCharset": "utf-8",
  "outCharset": "utf-8",
  "notice": 0,
  "needNewCode": 1
}
```

登录后，`uin` 使用 `musicid`，`g_tk` 使用 `hash33(musickey, seed: 5381)`。不要把示例中的匿名值替换成硬编码账号信息，也不要把旧移动端 `ct=11/authst/tmeLoginType` 预设混入当前网页资源请求。

## QQ 扫码 OAuth 链路

1. 先请求官网当前嵌入的 `https://xui.ptlogin2.qq.com/cgi-bin/xlogin`，建立仅存在于本次扫码内存会话中的 `pt_login_sig` 等临时 Cookie，并读取当前 `ptui_version`。
2. 请求 `https://xui.ptlogin2.qq.com/ssl/ptqrshow`，使用网页当前的 `appid=716027609`、`daid=383`、`pt_3rd_aid=100497308` 和 `u1=https://graph.qq.com/oauth2.0/login_jump`，携带 xlogin 会话 Cookie，从图片响应读取临时 `qrsig`。
3. 计算 `ptqrtoken = hash33(qrsig, seed: 0) & 0x7fffffff`，携带本次会话 Cookie 轮询 `https://xui.ptlogin2.qq.com/ssl/ptqrlogin`。状态 `66` 为等待扫码，`67` 为已扫码待确认，`65` 为过期，`68` 为拒绝，`0` 为成功。
4. 成功回调的第三个参数本身就是一次性的完整 `https://ssl.ptlogin2.graph.qq.com/check_sig?...` 地址。必须严格校验 HTTPS、host、path、`uin`、`ptsigx` 和 `s_url` 后原样请求，不能只摘取参数再用固定模板重建。禁止自动跟随该跳转；合并响应 Cookie，并以 `p_skey`、`p_lskey`、`skey`、`lskey` 的官方兼容顺序计算授权 token。
5. 向 `https://graph.qq.com/oauth2.0/authorize` 提交标准授权表单。`client_id=100497308`，回调为 QQ Music 的 `wx_redirect.html?login_type=1...`，`g_tk` 由上一步得到的授权 Cookie 计算。每次授权生成随机 `state`；只接受 HTTPS `y.qq.com/portal/wx_redirect.html` 的 3xx `Location`，并在 `state` 完全匹配后读取短期 `code`。
6. 合并 Graph authorize 的 302 Cookie，把匹配 `.qq.com` 的 OAuth Cookie 带到 QQ Music exchange，并按 `qqmusic_key → p_skey → skey → p_lskey → lskey` 计算 `g_tk`。将 `code` 交给 `QQConnectLogin.LoginServer / QQLogin`；当前 QQ 回调 `comm` 不发 `tmeAppID/tmeLoginType`。传输不可达时按官网顺序尝试 `u.y.qq.com → szu.y.qq.com → shu.y.qq.com`。
7. 用新凭据读取账号主页并得到 `musicid`、昵称和头像。只有该请求成功后，才发布会话并写入 Keychain。

`qrsig`、`p_skey`、`ptsigx`、OAuth `code` 都是短期交换材料，不得持久化或记录到日志。新的扫码会递增授权 generation；旧二维码即使稍后返回成功，也不能覆盖新会话。

## 微信扫码 OAuth 链路

1. 打开 `https://open.weixin.qq.com/connect/qrconnect`，使用 `appid=wx48db31d50e334801`、`scope=snsapi_login` 和 QQ Music 的 `login_type=2` 回调，从页面提取格式受限的 `uuid`。
2. 从 `https://open.weixin.qq.com/connect/qrcode/{uuid}` 下载二维码。
3. 轮询 `https://lp.open.weixin.qq.com/connect/l/qrconnect`。状态 `408` 为等待，`404` 为已扫码待确认，`405` 为确认并返回授权 `code`，`402` 为过期，`403` 为拒绝。
4. 将 `code` 和 `strAppid=wx48db31d50e334801` 交给 `music.login.LoginServer / Login`；微信 exchange 的 `comm` 包含 `tmeAppID=qqmusic`、`tmeLoginType=1`。
5. 与 QQ 登录相同，接受 JSON 或 `Set-Cookie` 的最终 `musicid`/`musickey` 形状，读取账号主页验证后再写入 Keychain。微信会话请求额外发送 `wxuin`。

## `musics` 资源契约

下表中的“响应路径”位于对应请求 key 的信封之下，例如请求 key 为 `album` 时读取 `root.album.data`。

| 场景 | module / method | 关键参数 | 响应路径 | 认证 |
| --- | --- | --- | --- | --- |
| 搜索（主路径） | `music.search.SearchCgiService / DoSearchForQQMusicDesktop` | `search_type=0`, `query`, `page_num`, `num_per_page` | `data.body.song.list` 或 `data.body.item_song` | 匿名可用；当前网页形状下可省略 `comm` |
| 专辑歌曲 | `music.musichallAlbum.AlbumSongList / GetAlbumSongList` | `albumMid` 或数字 `albumID`, `begin`, `num`, `order=2` | `data.songList[].songInfo`, `data.totalNum` | 匿名可用 |
| 歌手歌曲 | `musichall.song_list_server / GetSingerSongList` | `singerMid`, `order=1`, `begin`, `num` | `data.songList[].songInfo`, `data.totalNum` | 匿名可用；不要使用已失效的 `music.musichallSinger.SingerSongList` module |
| 歌手专辑 | `music.musichallAlbum.AlbumListServer / GetAlbumList` | `singerMid`, `order=0`, `begin`, `num`, `songNumTag=0`, `singerID=0` | `data.albumList`, `data.total` | 匿名可用 |
| 艺人头像 | `https://y.gtimg.cn/music/photo_new/T001R300x300M000{singerMid}.jpg` | 14 位字母数字 singer MID | 300×300 JPEG | 匿名可用；不得用歌手名或数字 ID 拼接 |
| 首页歌单 | `music.playlist.PlaylistSquare / GetRecommendFeed` | `From=0`, `Size=25` | `data.List[].Playlist.basic` | 原始网页接口匿名可返回；Miulu 的账号首页入口要求当前 QQ 账号 |
| 首页新歌 | `newsong.NewSongServer / get_new_song_info` | `type=5` | `data.songlist` | 原始网页接口匿名可返回；Miulu 的账号首页入口要求当前 QQ 账号 |
| 歌词 | `music.musichallSong.PlayLyricInfo / GetPlayLyricInfo` | 字符 MID 用 `songMID`，纯数字 ID 用 `songID` Number，`trans=1` | `data.lyric`, `data.trans` | 匿名；行歌词为 Base64 UTF-8 LRC |
| 账号歌单 | `music.musicasset.PlaylistBaseRead / GetPlaylistByUin` | 当前账号 `uin`, `bWithoutStatus=false` | `data.v_playlist` | 必须登录，且账号必须匹配 |
| 歌单详情 | `music.srfDissInfo.aiDissInfo / uniform_get_Dissinfo` | Number `disstid`；`userinfo/tag/orderlist=1`；`onlysonglist=0`；`enc_host_uin=""`；数字分页 | `data.songlist`, `total_song_num`, `hasmore` | 公开歌单可匿名；私有歌单按上游权限 |
| 歌单增删歌曲 | `music.musicasset.PlaylistDetailWrite / AddSonglist` 或 `DelSonglist` | Number `dirId`, `v_songInfo[{songType:Number,songId:Number}]` | 请求信封 `code` | 必须登录；只允许当前账号可编辑歌单 |
| 播放 | `music.vkey.GetEVkey / GetUrl` | `guid`, 单项 `songmid[]`, 真实 `songtype[]`, `uin`, `loginflag=1`, `platform=20`, `xcdn=1` | `data.midurlinfo[].purl`，CDN 优先 `thirdip` | 当前网页强制登录；完整资源取决于权益 |

所有歌曲映射都应保留 QQ 的数字歌曲 ID（目录/歌单写入）、歌曲 MID（播放和歌词）、歌手 MID、专辑 MID。不要把显示名称或本地散列值回传给 QQ 接口。

搜索、歌手歌曲、歌手专辑和歌单歌曲都要把 singer MID 映射为艺人头像 URL。新导入记录会把 URL 写入 `Artist.pictureID`；旧版已保存且图片字段为空的 QQ 艺人，在展示时也会用其合法的 14 位 singer MID 回退生成同一地址，因此不需要删除资料库或重新导入。

## 认证边界与凭据生命周期

- Keychain 只保存 QQ Music 最终交换响应的允许字段。最低有效组合是 `musicid`（或 `str_musicid`）和 `musickey`；`loginType` 区分微信 `1` 与 QQ `2`。
- 业务请求按官网 Cookie 名组装 `uin`、`qqmusic_uin`、`qqmusic_key`、`qm_keyst`和 `login_type`（QQ=`1`，微信=`2`）。微信会话另带 `wxuin/wxopenid/wxrefresh_token/wxunionid`，QQ 会话另带 `psrf_qq*` allowlist。`login_type` 不是 API 响应里的 `loginType`，不能直接互换。不得持久化完整响应头或 OAuth 中间 Cookie。
- 登录成功先用 `fcg_get_profile_homepage.fcg` 验证账号，再发布 credential revision 并持久化。若 Keychain 写入、取消或并发校验失败，必须回滚刚发布的会话。
- `1000`、`104400`、`104401` 在已有凭据时表示会话失效：只允许清除产生该响应时仍为当前 revision 的凭据，防止旧请求登出刚完成的新登录。
- 搜索、专辑、歌手、歌词、公开歌单详情可匿名工作。账号资料、账号歌单和歌单修改必须登录。Miulu 的首页推荐入口也绑定当前账号，尽管底层两个网页 feed 在核对日可匿名返回。
- 播放地址不是“登录即保证可用”。当前官网未登录直接要求登录，不再用 `CgiGetVkey/CgiGetEVkey/UrlGetVkey` 或 `M800/M500/C400` 文件名猜测做匿名回退。曲目版权、地区、VIP、付费专辑、设备和试听策略由 QQ Music 决定。官网当前可直接确认 `1000` 会进入登录流程；`104003`、`104004`、`104013` 是 Miulu 对传统上游码的兼容分类，不是 QQ 官方错误码文档。未登录、会话失效、无官方播放地址、`104003` 和 `104004` 会先由 `UnlockService` 按歌名、艺人、专辑和时长证据严格匹配 JOOX 同一录音；`104013` 不得触发降级。

## 风控与合规约束

实现只复现用户主动发起的 QQ Music 官方网页扫码和官方资源请求，不提供也不得新增以下行为：

- 绕过验证码、设备确认、扫码确认、登录设备上限、账号限制、地区限制或频率限制；
- 伪造 `musickey`、复用他人的 Cookie、抓取第三方凭据、自动批量登录或将二维码发送给无关第三方；
- 通过修改客户端时间、设备标识、代理轮换或高频重试规避风控；
- 将 QQ Music 的 MID、账号标识、Cookie 或其他凭据交给第三方“解锁”服务。当前歌曲级不可播放路径会自动进入 Unlock，尚未实现用户 opt-in、第三方披露和默认关闭 gate；这是上线前必须关闭的安全/合规缺口，不能把现状视为已满足要求。当前第三方搜索实际发送“歌名 + 最多前两位艺人”，专辑和时长仅在本地校验，命中后发送 JOOX candidate ID 与码率；歌名和至少一位艺人必须精确匹配，并且专辑相等或双方时长在五秒容差内，至少存在一种正向版本证据。只有用户明确同意、第三方独立提供合法播放权益、且符合双方条款时才可启用。设备限制、旧 revision 响应、网络、未知业务错误以及已取得官方 URL 后的 CDN/播放器错误都不得触发该降级。

服务端错误 `20279`（设备数上限）、`20277`/`20278`/`20450`（账号受限）、`104604`（频率限制）必须原样转为可理解的失败并停止自动尝试。出现验证码或额外确认页时，应让用户回到官方 QQ/微信完成操作；客户端不解析、不代答。

## 人工完整验收

在真实账号上分别完成一次 QQ 和微信流程；两次之间先退出 QQ Music 账号。测试歌单写入时使用专门的临时歌单，并在验收结束前恢复原状。iPhone 验收须准备第二台扫码设备或另一块可信屏幕；验收目标是官方二维码链路，不应期待点击按钮后跳转 QQ/微信 App 并自动回调。

1. 运行 `./script/check_qqmusic_web_contract.sh` 和 `./script/check_qq_unlock_fallback.sh`，确认 QQ/微信登录引导、公开目录、歌词、歌单详情、播放登录边界以及 104003 严格匹配检查全部为 `ok`。
2. 清除 Miulu 中现有 QQ Music 会话并重新启动应用。确认未登录时搜索、专辑歌曲、歌手歌曲/专辑、公开歌单和歌词仍能加载；账号歌单和账号首页明确提示登录。
3. 选择“QQ 扫码”。确认二维码能显示，轮询先保持等待；扫码后 UI 进入“已扫码”，在手机确认后显示正确昵称和头像。取消、拒绝或等待二维码过期时，应用不得创建账号或残留可恢复会话。
4. 登录后验证首页推荐歌单和新歌、账号歌单、公开歌单详情。进入专辑和歌手页翻到下一页，确认没有重复第一页且 `hasMore` 在末页停止。
5. 在临时可编辑歌单中添加一首歌，刷新确认只新增一次；再删除该歌并刷新确认恢复。不得用推荐歌单的展示 `tid` 误作账号目录 `dirId`。
6. 分别播放一首免费歌曲和一首当前账号有权益的歌曲，验证 URL 来自 QQ Music HTTPS CDN。再分别验证未登录、会话失效、无官方播放地址、`104003` 和 `104004` 等歌曲级异常，确认在歌名、艺人、专辑以及可用时长证据严格匹配时切到 `UnlockService` 的 JOOX 音源，并拒绝同名不同艺人、Live、翻唱、错误专辑或明显时长不符的结果；`104013`、网络、旧 revision 响应以及官方 URL 的后续播放错误仍应停止并显示原错误。打开歌词并核对原文与翻译。
7. 完全退出并重启 Miulu，确认 Keychain 会话可恢复且账号资料一致。随后在 Miulu 中登出，重启后不得恢复账号；匿名目录请求仍应正常。
8. 选择“微信扫码”，重复步骤 3–7。确认微信登录生成 `loginType=1` 会话，账号请求有效，登出后不残留 `wxuin` 或其他中间 Cookie。
9. 并发检查：生成二维码 A 后立即生成二维码 B，只允许 B 完成；登录完成同时触发多个资源请求时，旧 credential 的过期响应不得清除新会话。
10. 验收日志中搜索 `musickey`、`qm_keyst`、`p_skey`、`qrsig`、`access_token` 和 `refresh_token`，确认没有值被打印。截图和缺陷报告也必须遮盖二维码与账号标识。

如果匿名检查失败，先判断是网络/地区不可达还是响应结构变化；不要通过加入个人 Cookie 让 CI “变绿”。若扫码验收失败，记录失败阶段、HTTP 状态和业务 code 即可，禁止附带响应 Cookie 或凭据正文。
