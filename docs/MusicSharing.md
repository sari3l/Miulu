# Miulu 菜单与分享链接

## 当前实现

- 歌曲、播放页、专辑和歌单使用统一菜单：顶部横向「添加 / 收藏 / 分享」，下方按收藏、播放队列、导航、编辑分组。已保存的歌单首项是不可点击的下载占位。
- 播放页在更多菜单左侧独立显示收藏星标，状态与歌曲菜单、资料库一致。
- 「添加」独立保存到资料库，不等同于收藏；取消收藏或移出歌单不会抹掉显式保存的歌曲。
- 「添加到播放列表」支持歌曲及整个已加载的专辑/歌单。选择页支持搜索、按名称/最近创建/最近添加歌曲排序、新建歌单，以及多选后统一确认。单选时点击目标直接提交，多选期间切换搜索不会丢失选择。
- 目标已有歌曲时弹出「再次添加 / 跳过 / 取消」。本地歌单可保留重复条目；跳过只补齐缺少歌曲。渠道接口目前仍去重，弹窗会提示该限制。添加失败保留未完成目标供重试，成功部分按实际写入数量反馈。
- 添加后显示约 1 秒提示。单个目标显示封面、名称和跳转箭头，可点击打开；多个目标显示歌曲数与目标数，不提供跳转。歌曲数按实际新增统计，不乘以目标数，全部跳过时不声称新增。
- 歌单内部「添加音乐」仍使用另一套即时添加/取消交互：完整专辑可取消全部，部分移除后再点专辑会补齐缺少歌曲。
- 「插播」保持批次顺序插入当前歌曲之后，「随后播放」移动到队尾；对待播歌曲去重并保留当前歌曲、播放位置及历史。
- 本地歌单编辑一次提交名称、描述、封面、顺序和批量移除。取消不提交；若编辑期间歌曲列表已被其他操作修改，则提示重新打开编辑，避免覆盖新歌曲。
- 当前未实现下载、协作、文件夹、减少推荐、置顶。自建歌单目前分享名称和歌曲清单，公开可访问的歌单链接需后续服务端保存与权限设计。

## 链接约定

- App scheme：`miulu://`。小组件和实时活动已同步更新，旧 `elk://` 不再注册。
- 对外分享：`https://miulu.eonsen.app/v1/{kind}/{source}/{id}`。
- App 对应路由：`miulu://content/v1/{kind}/{source}/{id}`。
- `kind` 支持 `track`、`album`、`artist`、`playlist`、`lyrics`；`source` 使用现有渠道枚举值。
- 可选查询参数仅包含展示及公开曲目元数据：`title`、`subtitle`、`playback`、`type`、`lyric`、`album`、`albumTitle`、`artwork`。`lyrics` 额外要求有效的 `excerpt`；其他类型禁止该参数。
- 不包含 Cookie、账号授权、音频签名 URL、本地封面路径或本地数据库 UUID。曲目链接保留播放 ID、QQ 歌曲类型及歌词 ID。
- 普通内容链接导航到相应内容，不自动播放或重置当前队列。歌词卡片链接直接在 App 内从头播放歌曲，不跳转到歌词时间点。冷启动由 App 暂存 URL，资料库就绪后处理。
- 解析器限制域名、路由、渠道、长度及参数，拒绝重复/未知参数和无效图片地址。展示文本超长时截断；超长链接优先省略图片等非路由信息。

## 歌词分享

- 分享选择页独立于播放歌词页，打开时记录当前播放行，之后不随播放移动；范围仅包含原文，不包含翻译。
- 上限为 149 个可见字符（Swift `Character`），计空格及标点，不计换行。连续范围可双向扩展；点范围内一行重新锚定单行，点已选单行清空。超限询问是否替换，取消保留原范围；单行超限不能选择。
- 播放页 header 的标题、副标题、收藏及菜单共用 namespace；封面保留既有单一 artwork overlay 的过渡。歌词正文没有位置匹配动画。
- iOS 底部是页面内的横向分享入口。信息和邮件仅在设备已配置对应发送能力时显示，打开公开的 MessageUI 编辑器，由用户确认发送；「更多」按需打开正常尺寸的系统分享面板。进入选择页不自动弹出分享面板，不裁剪或嵌入 UIActivityViewController，不伪造已安装应用列表。
- 公共 API 不提供 Apple Music 的完整内嵌分享对象行。第三方应用及 AirDrop 的可用性、排序由「更多」里的系统面板决定；模拟器未配置信息/邮件时只显示「更多」。
- 点击目的地时才冻结选区并渲染卡片。卡片包含现有 Miulu 鹿角标志、歌曲、艺人和播放标识，使用封面扩散色与暗部层次，不显示官网域名。
- 普通导出图片使用 32pt 连续圆角；「信息」使用不带预裁圆角的全幅不透明图片，由系统消息容器负责外轮廓，避免透明圆角被合成到白底。`MSMessageTemplateLayout` 没有可设置的外圆角半径，不能在消息图片上加大透明裁切来模拟，否则会重新露出底色。
- 「信息」通过 `MFMessageComposeViewController.message` 发送 `MSMessage`：`MSMessageTemplateLayout.image` 直接携带当前选区渲染的 PNG，不把官网地址写进消息正文，不依赖官网抓取来显示卡片。Xcode 的 iOS App target 嵌入并签名 `MiuluMessages.appex`，同时复用现有 App 标志作为 iMessage 图标。
- 点击已发送/接收的歌词卡片时，iMessage 扩展复用 App 的严格链接解析器，仅接受有效歌词链接，再通过 `NSExtensionContext.open` 打开对应的 `miulu://content/v1/lyrics/...`；草稿消息（`isPending`）不自动打开 App。打开失败时保留手动播放按钮。App 沿用从歌曲开头播放、不定位歌词的行为。
- 这是 iMessage 消息卡片；普通短信及第三方分享目的地不承诺同样的交互。没有公开路由的本地歌曲只附加图片，不编造可播放链接；邮件仍附加图片与链接。「更多」里的系统 URL 分享预览使用本地图片，但接收端是否生成富预览仍由目标应用及公开元数据决定。未安装 Miulu 的接收端不能在官网播放歌曲。

## 域名部署

**官网没有音乐库、音源或网页播放器。** `web/share` 仅负责卡片预览、链接元数据及打开 Miulu 的交接，音频播放始终在 App 内完成。

1. 使用 Node 服务部署：在 `web/share` 运行 `npm ci`、`npm start`，默认监听 `127.0.0.1:8787`，由 HTTPS 反向代理转发；也提供 `Dockerfile`（内置 Noto CJK 字体）。
2. `/v1/*` 返回含服务端 Open Graph 元数据的落地页；`/card/v1/lyrics/*` 根据有效分享参数渲染 PNG。服务不抓取用户提供的音频或封面 URL，不提供歌曲播放接口。
3. Linux 渲染中文需 Noto CJK 字体，可通过 `MIULU_CARD_FONT` 和 `MIULU_CARD_FONT_FAMILY` 指定字体。静态托管只能提供打开 App 的落地页，不能代替动态卡片/链接元数据服务。
4. `https://miulu.eonsen.app/.well-known/apple-app-site-association` 必须直接返回 JSON、HTTP 200、`Content-Type: application/json`，不经过重定向或登录拦截。
5. 当前 AASA 使用项目 Team ID 与 Bundle ID：`29V78U76L9.app.eonsen.elk`。签名账号需启用 Associated Domains 能力并生成相应 provisioning profile；iOS、CarPlay 与 macOS entitlement 已加入 `applinks:miulu.eonsen.app`。
6. 域名部署后，用签名构建在真机从信息/备忘录验证 HTTPS 冷启动及已运行场景。歌词落地页只提供打开 Miulu；未安装 App 时不能在网站播放。尚无 App Store 地址，因此没有编造下载跳转。

Apple 说明：[Associated Domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains)、[Custom URL schemes](https://developer.apple.com/documentation/xcode/defining-a-custom-url-scheme-for-your-app)、[系统分享面板](https://developer.apple.com/documentation/uikit/uiactivityviewcontroller)、[信息编辑器](https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontroller)、[消息卡片](https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontroller/message)、[扩展打开主 App](https://developer.apple.com/documentation/foundation/nsextensioncontext/open(_:completionhandler:))。

截至 2026-10-14：已准备本地配置、卡片服务和解析器，未部署公开站点，未验证真机 Universal Links 与外部接收端卡片；编译通过不能证明域名关联生效。

## 验证

- `bash script/check_music_links.sh`：四类内容 HTTPS/scheme 往返、QQ 路由元数据、Unicode/编码标识、恶意/损坏链接及超长展示文本。
- `bash script/check_account_playlists.sh --local-create`：独立保存及持久化、歌单编辑顺序/移除/并发保护、收藏及批量加入/取消、多目标数量、重复提示策略对应的数据写入、重复条目持久化与部分失败。
- `bash script/check_playback_intent.sh`：批量插播/随后播放及去重；重复队列按条目播放/移除；既有播放意图、队列、试听恢复回归。
- `bash script/check_widgets.sh`：新 scheme 小组件路由与既有小组件状态。
- iOS 模拟器及 macOS Debug 构建通过；模拟器已核对独立收藏、顶部横向菜单、选择页配色/排序选项/多选、重复提示及再次添加提交、系统分享面板；验证 `miulu://content` 暖启动和冷启动导航均不自动播放。

歌词分享追加验证（2026-10-14）：

- `bash script/check_lyrics_sharing.sh`：26 项选择状态、字符边界、重复歌词行及播放路由检查通过。
- `bash script/check_music_links.sh`：29 项链接检查通过。
- `npm test --prefix web/share`：3 组服务端校验、元数据/PNG 及 HTTP 路由测试通过。
- 模拟器已核对默认单行、四行选区、按需打开「更多」及返回保留选区；再次选择两行后实际执行系统「复制」，确认剪贴板链接携带准确的两行内容且没有歌词时间点。信息/邮件的实际发送需要具备对应能力的真机验证，未代用户发送消息。

消息卡片修复验证（2026-10-14）：

- iOS 真机签名构建、macOS 构建通过；`codesign --verify --deep --strict` 通过。确认最终 iOS App 包含 `MiuluMessages.appex`，扩展点为 `com.apple.message-payload-provider`。
- 已重新安装并启动在「逆言」iPhone 12 Pro；歌词选择 26 项、链接解析 29 项回归通过。
- 用户已在「逆言」确认信息编辑器显示歌词卡片，并确认点击能够跳转；未代用户发送测试消息，未将跳转确认视为音频播放验证。

卡片圆角修复（2026-10-14）：

- 修复前图片自身的透明圆角在信息编辑器下方露出白底。信息目的地现在导出全幅不透明图片，取消重复裁切与预烘焙的边框；普通图片圆角从 20pt 增至 32pt。
- 使用实际 `LyricsShareCard` 渲染代码导出检查：信息图片为 1080×972、无 Alpha 通道，四角均为深色且完全不透明。此检查验证导出内容，不代替新版本真机编辑器的外观验收。
- iOS 真机签名构建、macOS 构建及签名完整性检查通过；已安装并启动在「逆言」。需要重新生成分享卡片，已有消息和草稿不会自动替换图片。
