# QQ Music 网页协议参考

> 最后核对：**2026-09-02（Asia/Shanghai）**
> 状态：基于 QQ Music 官网页面脚本、官方域名响应与 Miulu 实现验证的内部协议记录。
> 注意：这不是腾讯公开、授权或承诺稳定的开放 API；参数、常量、模块名和响应结构都可能无预告变化。

本文面向 Miulu 后续维护者和希望复用研究方法的其他项目。固定 `appid`、`client_id`、redirect URI 和其他客户端参数只是 QQ Music 注册客户端在核对日期的官网观察，**不代表腾讯授权其他产品照搬使用**。其他项目进入生产前必须取得提供方许可或使用获授权的客户端配置，并独立完成服务条款、隐私、数据跨境和安全审查。

文中严格区分：

- **官网观察**：核对日期能从官网脚本或官方域名响应直接确认。
- **Miulu 策略**：为安全、并发一致性或产品体验增加的约束，不属于 QQ Music 协议。
- **研究储备**：已定位格式，但尚未在 Miulu 生产路径完整落地。

## 1. 范围与边界

本文覆盖 `musics.fcg` 传输、QQ/微信扫码、credential、搜索、专辑、艺人、歌单、歌词、图片、播放地址、错误分类、并发 revision 和协议漂移检查。

本文不提供验证码、设备确认、地区、版权、VIP、风控或账号限制的绕过，也不允许自动批量登录、抓取浏览器 Cookie、复用他人凭据或二维码代扫。

本文是本仓库 QQ Music **协议事实和研究基线**的权威入口；[Miulu 登录与接口契约](./qqmusic-web-auth-api.md) 记录当前产品实现差异、合同脚本和人工验收。两者发生冲突时，协议事实按本文重新核对，Miulu 当前行为以代码和合同脚本为准。

```text
QQ / 微信官方扫码
        │
        ▼
一次性 OAuth code
        │
        ▼
明文 musicu.fcg 登录 exchange（严格例外）
        │
        ▼
QQ Music credential + profile 验证
        │
        ▼
签名、加密 musics.fcg 资源请求
        ├── 搜索 / 专辑 / 艺人 / 歌单 / 歌词
        └── GetUrl 播放地址
```

核心地址：

| 用途 | 地址 |
| --- | --- |
| 加密资源入口 | `https://u.y.qq.com/cgi-bin/musics.fcg` |
| 登录 exchange | `https://{u|szu|shu}.y.qq.com/cgi-bin/musicu.fcg` |
| QQ PTLogin | `https://xui.ptlogin2.qq.com/` |
| QQ Graph OAuth | `https://graph.qq.com/oauth2.0/authorize` |
| 微信扫码 | `https://open.weixin.qq.com/`、`https://lp.open.weixin.qq.com/` |
| 账号资料 | `https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg` |
| 图片 CDN | `https://y.gtimg.cn/music/photo_new/` |

## 2. `musics.fcg` 资源传输

### 2.1 逻辑请求信封

```json
{
  "comm": {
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
  },
  "req_1": {
    "module": "module.name",
    "method": "MethodName",
    "param": {}
  }
}
```

请求 key 只负责关联响应；真正的业务标识是 `module + method`。登录后：

```text
comm.uin = credential.musicid
comm.g_tk = hash33(credential.musickey, seed: 5381)
comm.g_tk_new_20200303 = comm.g_tk
```

部分匿名接口在明文兼容入口省略 `comm` 才能返回正确结果。生产资源请求应优先复现官网当前加密传输。

### 2.2 HTTP 形式

```text
POST https://u.y.qq.com/cgi-bin/musics.fcg?_=<milliseconds>&encoding=ag-1&sign=<zzc>
Content-Type: text/plain
Origin: https://y.qq.com
Referer: https://y.qq.com/
User-Agent: 正常浏览器 UA
Cookie: 匿名调用不发送；认证调用只发送匹配目标域和用途的 provider Cookie
```

响应必须按二进制处理。最重要的不变量是：**签名输入与 AES-GCM 明文必须是同一份 UTF-8 JSON bytes。** 签名后不能重新序列化 JSON。

**Miulu 当前行为**：搜索接口具备匿名能力，但存在 credential 时会先携带当前会话；若收到已分类的会话失效码，会在 revision 校验后清理该会话并匿名重试。歌词固定匿名。不要把“上游可匿名”误读为“当前所有调用都与登录态隔离”。

### 2.3 `zzc` 签名

1. `digest = SHA1(payload)`，20 bytes；
2. digest 转 40 位大写十六进制；
3. prefix 索引为 `[23,14,6,36,16,40,7,19]`；索引 40 越界时按官网 JS 语义忽略；
4. digest 与下列 20 bytes 逐位 XOR；
5. XOR 结果做标准 Base64，并删除 `/`、`+`、`=`；
6. suffix 索引为 `[16,1,32,12,19,27,8,5]`；
7. 输出 `lowercase("zzc" + prefix + filteredBase64 + suffix)`。

```text
[89,39,179,150,218,82,58,252,177,52,
 186,123,120,64,242,133,143,161,121,179]
```

固定向量：

```text
payload: abc
SHA1: A9993E364706816ABA3E25717850C26C9CD0D89D
sign: zzc163db6e8l6noj1uu5ylcp8kabaw6rnxos4b998e04e
```

### 2.4 `ag-1` 请求与响应

核对日期观察到的 AES-128 key：

```text
bd305f10d0ff74b6ef54dab835b5e1cf
```

请求流程：每次生成新的 12-byte CSPRNG nonce，以 AES-128-GCM 加密原始 payload，无 AAD，tag 为 16 bytes；布局为 `nonce || ciphertext || tag`，整体做标准 Base64 后作为 body。不得使用 Base64URL 或复用 nonce。

响应不是请求 AES-GCM 的逆过程，而是用下列 21-byte key 对原始 bytes 循环 XOR：

```text
7a3f8c1d5e9b2f0a6c4d7e8b1f3a5c9d0e2b6f4a81
plain[i] = encrypted[i] XOR key[i % 21]
```

随后严格按 UTF-8 解码并解析 JSON。不要先做 Base64 解码，也不要用请求 AES key 解响应。

### 2.5 响应信封

同时检查：

```text
root.code
root[requestKey].code
root[requestKey].data
```

兼容解析可以依次尝试 `root[requestKey]`、`root[module]`、`root["<module>.<method>"]`，以及第一个同时含 `code` 和 `data` 的对象。未知非零码不能当作空成功。

## 3. 明文 `musicu.fcg` 登录例外

OAuth 获得一次性 code 后，credential exchange 当前仍使用：

```text
POST https://{u|szu|shu}.y.qq.com/cgi-bin/musicu.fcg
Content-Type: application/x-www-form-urlencoded
Accept: */*
Origin: https://y.qq.com
Referer: 对应官方回调页
```

虽然声明为 form-urlencoded，body 实际是 JSON bytes。该分支只服务：

- QQ：`QQConnectLogin.LoginServer / QQLogin`
- 微信：`music.login.LoginServer / Login`

**Miulu 策略**：只有显式提供 login exchange endpoints 时才能进入明文分支；普通资源禁止自动退回 `musicu.fcg`。

## 4. QQ 二维码登录

### 4.1 初始化与二维码

```text
GET https://xui.ptlogin2.qq.com/cgi-bin/xlogin
appid=716027609
daid=383
style=33
s_url=https://graph.qq.com/oauth2.0/login_jump
pt_3rd_aid=100497308
```

响应页面提供当前 `ptui_version`，临时 Cookie 包含 `pt_login_sig` 等不透明材料。

```text
GET https://xui.ptlogin2.qq.com/ssl/ptqrshow
appid=716027609
e=2
l=M
s=3
d=72
v=4
t=<random>
daid=383
pt_3rd_aid=100497308
u1=https://graph.qq.com/oauth2.0/login_jump
```

响应 body 是二维码图片，`Set-Cookie` 中的 `qrsig` 是本轮轮询 token。

### 4.2 轮询

```text
GET https://xui.ptlogin2.qq.com/ssl/ptqrlogin
ptqrtoken=hash33(qrsig, seed:0) & 0x7fffffff
u1=https://graph.qq.com/oauth2.0/login_jump
js_ver=<current ptui_version>
aid=716027609
daid=383
pt_3rd_aid=100497308
login_sig=<pt_login_sig when present>
```

| code | 含义 |
| ---: | --- |
| `66` | 等待扫码 |
| `67` | 已扫码，等待确认 |
| `65` | 过期 |
| `68` | 拒绝 |
| `0` | PTLogin 成功 |

成功回调的第三个参数是一次性完整 `check_sig` URL，不能只摘取参数再拼装。

### 4.3 `check_sig` 与 Graph OAuth

只接受 `https://ssl.ptlogin2.graph.qq.com/check_sig`，并校验无 userinfo、端口为空或 443、`uin/ptsigx` 非空、`s_url` 精确指向 `https://graph.qq.com/oauth2.0/login_jump`。

请求原始 URL，禁止自动跳转并合并第一跳 Cookie。Graph `g_tk` 的 key 顺序为：

```text
p_skey → p_lskey → skey → lskey
```

随后提交：

```text
POST https://graph.qq.com/oauth2.0/authorize
response_type=code
client_id=100497308
redirect_uri=https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/
scope=get_user_info,get_app_friends
state=<fresh random state>
g_tk=hash33(cookieKey, seed:5381)
```

禁止自动跳转。只接受 HTTPS `y.qq.com/portal/wx_redirect.html` 的 3xx `Location`，并要求 `state` 完全相等后才读取 code。

### 4.4 QQ Music exchange

```json
{
  "comm": { "g_tk": 5381, "platform": "yqq", "ct": 24, "cv": 0 },
  "req": {
    "module": "QQConnectLogin.LoginServer",
    "method": "QQLogin",
    "param": { "code": "<short-lived-code>" }
  }
}
```

QQ exchange 当前不发送 `tmeAppID` 或 `tmeLoginType`。exchange `g_tk` 的 key 顺序为：

```text
qqmusic_key → p_skey → skey → p_lskey → lskey
```

示例中的 `5381` 只是未取得上述 Cookie key 时的 fallback。存在 key 时，`g_tk` 必须是 `hash33(cookieKey, seed: 5381)` 的整数结果，不能固定发送 `5381`。

## 5. 微信二维码登录

```text
GET https://open.weixin.qq.com/connect/qrconnect
appid=wx48db31d50e334801
redirect_uri=https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/
response_type=code
scope=snsapi_login
state=<random>
```

从页面提取只含 `[A-Za-z0-9_-]+` 的 `uuid`，再下载 `https://open.weixin.qq.com/connect/qrcode/{uuid}`。

轮询：

```text
GET https://lp.open.weixin.qq.com/connect/l/qrconnect?uuid=<uuid>&_=<milliseconds>
```

| code | 含义 |
| ---: | --- |
| `408` | 等待扫码 |
| `404` | 已扫码，等待确认 |
| `405` | 已确认并返回 code |
| `402` | 过期 |
| `403` | 拒绝 |

微信 exchange：

```json
{
  "comm": {
    "g_tk": 5381,
    "platform": "yqq",
    "ct": 24,
    "cv": 0,
    "tmeAppID": "qqmusic",
    "tmeLoginType": "1"
  },
  "req": {
    "module": "music.login.LoginServer",
    "method": "Login",
    "param": { "code": "<short-lived-code>", "strAppid": "wx48db31d50e334801" }
  }
}
```

TME `loginType`：微信为 `1`、QQ 为 `2`；网页 Cookie `login_type` 恰好相反：微信为 `2`、QQ 为 `1`。

## 6. Credential 与会话

当前恢复逻辑的最低有效字段：

```text
musicid 或 str_musicid
musickey
```

`loginType` 用于区分 provider（微信=`1`、QQ=`2`），但不是 ID + key 有效组合的第三个必需字段；exchange 未返回时，Miulu 按本轮登录 provider 推断。

exchange 可能在 JSON 或 `Set-Cookie` 返回数据。只接受 allowlist；JSON 与 Cookie 同时提供 ID/key 时要求一致；JSON 缺失时才用 Cookie 补齐；不要保存完整响应头、临时 Cookie jar 或未知字段。

可解析的业务字段 allowlist：

```text
openid, refresh_token, access_token, expired_at, musicid, musickey,
unionid, str_musicid, refresh_key, musickeyCreateTime, keyExpiresIn,
first_login, bindAccountType, needRefreshKeyIn, encryptUin, loginType
```

可解析的 provider Cookie allowlist：

```text
qm_keyst, wxopenid, wxrefresh_token, wxunionid, login_type, wxuin,
lqm_keyst, lwxuin, psrf_qqaccess_token, psrf_qqopenid,
psrf_qqrefresh_token, psrf_qqunionid
```

allowlist 只表示解析器可以识别，不表示所有字段都应持久化。跨项目实现至少按下列等级处理：

| 等级 | 典型字段 | 最小处理要求 |
| --- | --- | --- |
| 认证 secret | `musickey`、access/refresh token、`refresh_key`、`qm_keyst`、`lqm_keyst`、`psrf_qq*token` | 只在确有请求用途时保留；使用不可同步、设备绑定的系统安全存储；登出、撤销或过期立即删除 |
| 账号标识/个人数据 | `musicid`、`openid`、`unionid`、`encryptUin`、`wxuin`、昵称和头像 | 数据最小化，说明用途与保留期，不写遥测或公开日志 |
| 生命周期/类型元数据 | `expired_at`、`musickeyCreateTime`、`keyExpiresIn`、`loginType` | 仅用于过期和 provider 判断，不据此扩大权限 |

Miulu 使用 `WhenUnlockedThisDeviceOnly` Keychain item；其他平台必须提供等价的 OS 安全存储和不可同步备份语义。不得把解析到的完整 exchange 响应直接落盘。

认证业务请求至少组装：

```text
uin=<musicid>
qqmusic_uin=<musicid>
qqmusic_key=<musickey>
qm_keyst=<musickey>
login_type=<QQ:1 | WeChat:2>
```

不要发送名为 `tmeLoginType` 的 Cookie。

账号验证：

```text
GET https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg
g_tk=hash33(musickey, seed:5381)
cid=205360838
ct=24
needNewCode=0
loginUin=<musicid>
```

展示字段为 `data.creator.nick` 和 `data.creator.headpic`。账号 identity 应使用 credential `musicid`。**Miulu 策略**：profile 成功后才发布会话并写 Keychain。

## 7. 资源接口矩阵

| 场景 | module / method | 关键参数 | 主要响应路径 | 认证 |
| --- | --- | --- | --- | --- |
| 歌曲搜索 | `music.search.SearchCgiService / DoSearchForQQMusicDesktop` | `search_type=0`, `query`, `page_num`, `num_per_page<=50` | `data.body.song.list` | 匿名 |
| 艺人搜索 | 同上 | `search_type=1` | `data.body.singer.list` | 匿名 |
| 专辑搜索 | 同上 | `search_type=2` | `data.body.album.list` | 匿名 |
| 专辑详情（官网观察/研究储备） | `music.musichallAlbum.AlbumInfoServer / GetAlbumDetail` | `albumMid` | `data.basicInfo`, `data.singer` | 匿名 |
| 专辑歌曲 | `music.musichallAlbum.AlbumSongList / GetAlbumSongList` | `albumMid/albumID`, `begin`, `num`, `order=2` | `data.songList[].songInfo`, `data.totalNum` | 匿名 |
| 艺人详情（官网观察/研究储备） | `music.musichallSinger.SingerInfoInter / GetSingerDetail` | `singer_mids[]`, `ex_singer/wiki_singer/pic` | `data.singer_list[]` | 匿名 |
| 艺人歌曲 | `musichall.song_list_server / GetSingerSongList` | `singerMid`, `order=1`, `begin`, `num` | `data.songList[].songInfo`, `data.totalNum` | 匿名 |
| 艺人专辑 | `music.musichallAlbum.AlbumListServer / GetAlbumList` | `singerMid`, `order=0`, `begin`, `num`, `songNumTag=0`, `singerID=0` | `data.albumList`, `data.total` | 匿名 |
| 推荐歌单 | `music.playlist.PlaylistSquare / GetRecommendFeed` | `From=0`, `Size=25` | `data.List[].Playlist.basic` | 底层匿名可用 |
| 首页新歌 | `newsong.NewSongServer / get_new_song_info` | `type=5` | `data.songlist` | 底层匿名可用 |
| 公开歌单 | `music.srfDissInfo.aiDissInfo / uniform_get_Dissinfo` | 数字 `disstid`, 分页、整数开关 | `data.songlist`, `total_song_num`, `hasmore` | 公开内容匿名 |
| 账号歌单 | `music.musicasset.PlaylistBaseRead / GetPlaylistByUin` | 当前 `uin`, `bWithoutStatus=false` | `data.v_playlist` | 登录 |
| 歌单增删 | `music.musicasset.PlaylistDetailWrite / AddSonglist|DelSonglist` | 数字 `dirId`, `v_songInfo[]` | 信封 `code` | 登录且可编辑 |
| 行歌词 | `music.musichallSong.PlayLyricInfo / GetPlayLyricInfo` | `songMID` 或数字 `songID`, `trans=1` | `data.lyric`, `data.trans` | 匿名 |
| 播放地址 | `music.vkey.GetEVkey / GetUrl` | `guid`, `songmid[]`, `songtype[]`, `uin`, `loginflag=1`, `platform=20`, `xcdn=1` | `data.midurlinfo[].purl` | 登录 |

搜索总数位于 `data.meta.sum`。公开歌单 `disstid` 必须作为 64 位 JSON Number；`userinfo/tag/orderlist/onlysonglist` 使用整数 `0/1`，不要发送 Boolean。

账号歌单中的 `tid` 用于公开详情，`dirId` 用于修改，两者不能互换。

## 8. ID、MID 与图片

| 实体 | 字段 | 用途 |
| --- | --- | --- |
| 歌曲 | `id/songid` | 数字 ID；歌单增删、部分详情 |
| 歌曲 | `mid/songmid` | MID；播放、歌词、导航 |
| 歌曲 | `type/songtype` | 媒体类型 |
| 文件 | `file.media_mid` | 音频文件 MID，不能替代歌曲 MID |
| 艺人 | `singerID/singerMID` | 数字 ID / 详情、导航、头像 MID |
| 专辑 | `albumID/albumMID` | 数字 ID / 详情、封面 MID |
| 歌单 | `tid/disstid` | 公开歌单 ID，可能超过 32 位 |
| 歌单 | `dirId` | 当前账号修改 ID |
| 账号 | `uin/musicid` | QQ Music 业务账号 ID |

图片模板：

```text
艺人 https://y.gtimg.cn/music/photo_new/T001R{size}x{size}M000{singerMID}.jpg?max_age=2592000
专辑 https://y.gtimg.cn/music/photo_new/T002R{size}x{size}M000{albumMID}.jpg?max_age=2592000
```

尺寸是离散集合。常用/已验证值包括 `68`、`150`、`180`、`300`、`500`、`800`、`1200`；例如 `240` 可能返回 404。无效 MID 应回退本地占位图。

## 9. 播放 `GetUrl`

```json
{
  "req_1": {
    "module": "music.vkey.GetEVkey",
    "method": "GetUrl",
    "param": {
      "guid": "<temporary-decimal-guid>",
      "songmid": ["<song-mid>"],
      "songtype": [0],
      "uin": "<musicid>",
      "loginflag": 1,
      "platform": "20",
      "xcdn": 1
    }
  }
}
```

`songtype` 优先使用歌曲响应中的真实 `type/songtype`，缺失时才回退 `0`。完整播放不发送 `filename`，不得通过 `M800/M500/C400` 枚举资源。

响应读取 `data.midurlinfo[].songmid/purl`。完整 HTTPS `purl` 校验后直接使用；相对 `purl` 按顺序尝试全部合法 `data.thirdip`，再尝试全部合法 `data.sip`，最后使用 `https://ws6.stream.qqmusic.qq.com/`。官网响应还可包含 `data.expiration`，但 Miulu 当前尚未用它管理 URL 缓存，不应把该字段描述成已落地行为。

当前网页要求先登录，匿名 `GetUrl` 返回 `1000` 并进入登录流程。官网当前可直接确认：

| 信号 | 处理 |
| --- | --- |
| `code=0` 且合法 `purl` | 成功 |
| `code=1000` | 登录/会话失效处理 |
| 未知非零 code | 停止，不切旧 vkey 协议 |
| 空 `purl` 且无明确码 | 资源不可用，不猜测原因 |

以下是 Miulu 对传统上游码的兼容分类，**不是 QQ 官方错误码文档**：

| code | Miulu 分类 |
| ---: | --- |
| `104003` | 当前凭据没有该录音的官方播放权益 |
| `104004` | 未取得有效播放凭据，可继续尝试 Unlock |
| `104013` | 当前设备受到播放策略限制 |

Miulu 防御性地在信封 `code` 和匹配 `midurlinfo[].result` 两处识别这些值；这不表示官网保证固定返回位置。同一歌曲有多个 `midurlinfo` 条目时，Miulu 会先扫描全部条目的合法官方 `purl`，只有全部不可用后才按收集到的错误码分类，避免某一音质的拒绝遮住其他可播放条目。全部条目不可用后，只有明确归类为“歌曲级不可播放”的状态才允许进入 Unlock；设备限制、未知码或传输错误禁止降级。

禁止恢复 `CgiGetVkey`、`CgiGetEVkey`、`UrlGetVkey`、文件名猜测、`1000` 后匿名重试或空 `purl` 后拼媒体路径。

## 10. 歌词

当前生产路径：

```text
music.musichallSong.PlayLyricInfo / GetPlayLyricInfo
非数字 MID: { "songMID": "<mid>", "trans": 1 }
数字 ID:    { "songID": 123456, "trans": 1 }
```

不要使用含混的 `songMid`，也不要把数字 ID 放进 `songMID`。正常响应中的 `data.lyric` 和 `data.trans` 是 Base64 UTF-8 LRC；解码后将 `&#10;` 规范为换行，翻译中的 `//` 表示本行无翻译。

**Miulu 当前兼容行为**：Base64/UTF-8 解码失败时会返回裁剪后的原字符串，上层可能继续缓存。更安全的跨项目实现应识别响应模式并拒绝缓存密文或无效原串；在 Miulu 完成这一加固前，不要把该推荐当作现状。

歌词是公共资源，推荐匿名请求；歌词失败不得清除登录态。

**研究储备：QRC 逐字歌词**

```json
{ "songMID": "<mid>", "qrc": 1, "roma": 1, "trans": 1 }
```

观察到的边界为 `hex → QQ Music 自定义 Triple-DES 兼容过程 → zlib → UTF-8 XML`。它不能直接替换为标准 3DES。Miulu 当前模型只正式支持行级歌词，尚未启用 QRC；实现前必须增加词级时间模型、fixture 和独立缓存模式。

## 11. Revision 与并发

以下主要是 Miulu 策略，但适合客户端复用：

- 每次新二维码或登出递增 authorization generation；
- 每个关键 `await` 后重新检查 generation/token；
- 认证请求捕获 `{credential, revision}` 快照；
- 已发布 credential 的请求携带 expected revision；
- stale 响应不能清除新会话或触发 Unlock；
- 新 credential 先 profile 验证，再发布、递增 revision、持久化；
- Keychain 失败、取消或并发校验失败时，只回滚自己发布的 revision。

## 12. UnlockService：Miulu 应用策略，不是可复用 QQ 协议

本节只披露 Miulu 的项目内数据流和边界，**不构成跨项目接入第三方音源的建议或授权**。其他项目只有在用户明确启用并同意向第三方发送查询、第三方独立提供合法播放权益、且实现符合双方服务条款和适用法律时，才可启用同类产品功能；它不得用于绕过 QQ Music 的版权、VIP、地区或风控限制。

**Miulu 当前安全缺口/上线前待办**：现有歌曲级不可播放路由会自动进入 Unlock，尚无用户 opt-in、第三方披露和默认关闭 gate。下述数据流是现状说明，不表示这些合规前提已经满足；在 gate 和披露落地前，不应把该功能视为可跨项目复用的合规基线。

Miulu 当前只有在“QQ 来源 + 官方 GetUrl 路由 + 当前 revision + 全部匹配条目均无合法官方 `purl` + 歌曲级不可播放状态”成立时才进入 UnlockService。歌曲级状态包括未登录、会话失效、无官方播放地址、`104003` 无权益和 `104004` 无播放凭据。解析器先扫描所有匹配条目的官方 URL，再对收集到的 `result` 分类。

真实的两阶段第三方数据流为：

1. 搜索阶段发送“歌名 + 最多前两位艺人”和结果上限；专辑、时长只留在本地匹配。
2. 命中候选后发送该候选的 JOOX ID 和请求码率，以取得播放响应。

禁止发送 QQ MID、musicid、musickey、Cookie 或 OAuth 字段。上线前 UI/隐私声明必须标明第三方服务运营方、用途、可能的保留策略和关闭方式；无法确认时应默认关闭。候选在本地要求：

- 简繁规范化后的歌名完全一致；
- 至少一位艺人完全一致；
- 专辑相等或双方时长在五秒容差内，至少存在一种正向版本证据；
- 任一可比较证据冲突立即拒绝；
- Live、翻唱、同音不同字、同名异艺人和无版本证据均拒绝。

`104013`、网络错误、未知错误、取消、stale 响应，以及已经取得官方 URL 后的 CDN/播放器错误都不能触发 Unlock。未登录、会话失效、空 `purl` 或无官方播放地址会先经过明确的歌曲级分类，再按严格元数据匹配尝试 Unlock；分类失败仍显示原错误。

## 13. 错误、安全与隐私

Miulu 当前兼容分类：

| code | 行为 |
| ---: | --- |
| `1000`, `104400`, `104401` | 已有 credential 时按会话失效；清理前检查 revision |
| `20279` | 设备数量达到上限，停止重试 |
| `20277`, `20278`, `20450` | 账号受限，停止重试 |
| `104604` | 请求频繁，停止自动尝试 |

这些值来自网页兼容实践和上游响应，不是稳定公开规范。未知码应保留安全消息和数值，不推断含义。

强制安全约束：

- 不把 `qrsig`、微信 `uuid`、`pt_login_sig`、`p_skey`、`skey`、`ptsigx`、OAuth code、`musickey`、token、二维码 URL、二维码图片或截图写入日志、遥测、上传内容或缺陷附件；
- 错误最多输出 Cookie 名称，不输出值；
- 不读取浏览器或系统共享 CookieStorage；
- 不持久化二维码、OAuth 临时 Cookie、完整响应头或未知 credential 字段；跨项目实现应在登录成功、失败、取消或过期后立即销毁本轮 token、uuid、图片和临时 Cookie；
- 不自动跟随 `check_sig` 和 Graph authorize 跳转；
- 严格校验 callback scheme、host、path、port、userinfo、state 和 `s_url`；
- Cookie 发送遵守 Domain、Path、Secure 和 expiry；
- 自动化 probe 只做匿名检查，不读取 Keychain。

**Miulu 当前清理缺口**：取消按钮目前只取消 UI task，未统一通知 `QQMusicService` 清空 token/Cookie；部分 exchange、profile 或未知状态失败会保留 actor 临时状态，过期/失败后的二维码图片也可能由 UI 持有到刷新或关闭。实现统一 cancel/finally 清理前，上一条“立即销毁”是目标安全要求，不是已满足的 Miulu 行为。

## 14. 协议漂移与测试

推荐四层：

1. `zzc`、AES-GCM 固定 nonce 和响应 XOR 算法 fixture；
2. 资源默认加密、登录明文分支唯一、module/method/关键参数的静态合同；
3. QR 图片、搜索、歌词、专辑、艺人、公开歌单和匿名 GetUrl 边界的线上 probe；
4. QQ/微信扫码、profile、账号歌单写入、权益播放和登出的人工验收。

```text
静态向量
→ 当前官网页面加载的 bundle 清单
→ 匿名 ag-1 probe
→ module/method/response shape
→ 人工登录验收
```

bundle 文件名带内容 hash，变化只是审计信号。不能把第三方 GitHub 实现当作唯一真相，也不能在探测失败时自动退回旧协议。

Miulu 检查入口：

```sh
./script/check_music_source_contract.sh
./script/check_qqmusic_web_contract.sh
./script/check_qq_unlock_fallback.sh
```

## 15. Miulu 代码映射

| 能力 | 文件 |
| --- | --- |
| 登录、资源协议、credential | `Miulu/Services/QQMusic/QQMusicService.swift` |
| 账号抽象与错误 | `Miulu/Services/MusicSourceService.swift` |
| Keychain revision gate | `Miulu/Accounts/KeychainSessionStore.swift` |
| 播放路由 | `Miulu/Playback/PlayerController.swift` |
| 104003 策略 | `Miulu/Playback/QQPlaybackFallbackPolicy.swift` |
| 元数据严格匹配 | `Miulu/Playback/UnblockService.swift` |
| pyncmd/JOOX transport | `Miulu/Services/Unlock/PyncmdClient.swift` |
| 官网匿名合同 | `script/check_qqmusic_web_contract.sh` |
| Unlock 行为 probe | `script/check_qq_unlock_fallback.swift` |

## 16. 官方证据入口

优先从页面入口重新发现当前 bundle，不要永久依赖本文记录时的 hash：

- [QQ Music 首页](https://y.qq.com/)
- [网页播放器](https://y.qq.com/n/ryqq/player)
- [QQ Connect 登录跳转](https://graph.qq.com/oauth2.0/login_jump)
- [微信开放平台扫码登录](https://open.weixin.qq.com/connect/qrconnect)

核对时重点定位当前 `vendor`、`common`、`player`、`search`、`albumDetail`、`singer`、`songDetail` 和首页 chunk；保留核对日期、bundle URL、算法 fixture 和匿名响应形状，但不要保存任何真实登录数据。

## 17. 变更记录

| 日期 | 变更 |
| --- | --- |
| 2026-09-02 | 建立首个可复用基线：加密 transport、QQ/微信扫码、catalog、歌词、GetUrl、revision 与 Unlock 边界。 |

后续更新应同时记录：核对日期、发生变化的官网入口或 bundle、旧/新请求 fixture、匿名探测结果、是否需要迁移持久化数据，以及本次没有重新验证的章节。
