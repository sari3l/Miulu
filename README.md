<p align="center">
  <img src="site/assets/icon.png" width="120" alt="Miulu 图标">
</p>

<h1 align="center">Miulu</h1>

<p align="center"><b>所有曲库。一个播放器。</b></p>

<p align="center">
  开源的原生音乐播放器。QQ 音乐、网易云音乐、Apple Music，都在一个 App 里听。<br>
  用 SwiftUI 写成，运行在 iPhone、iPad、Mac、Apple Vision Pro 与 CarPlay。
</p>

<p align="center">
  <a href="https://miulu.eonsen.app">项目主页</a> ·
  <a href="#下载">下载 Mac 版</a> ·
  <a href="#从源码构建">从源码构建</a> ·
  <a href="#常见问题">常见问题</a> ·
  <a href="docs/">设计文档</a>
</p>

<p align="center">
  <a href="https://github.com/sari3l/Miulu/actions/workflows/build.yml"><img alt="Build" src="https://github.com/sari3l/Miulu/actions/workflows/build.yml/badge.svg"></a>
  <img alt="平台" src="https://img.shields.io/badge/平台-iOS%20|%20iPadOS%20|%20macOS%20|%20visionOS%20|%20CarPlay-2b2a30">
  <a href="LICENSE"><img alt="许可证" src="https://img.shields.io/badge/许可证-GPL--3.0-4a6b85"></a>
</p>

<p align="center">
  <img src="site/assets/screenshots/ios-home.jpg" width="23%" alt="主页">
  <img src="site/assets/screenshots/ios-album.jpg" width="23%" alt="专辑">
  <img src="site/assets/screenshots/ios-lyrics.jpg" width="23%" alt="逐句歌词">
  <img src="site/assets/screenshots/ios-now-playing.jpg" width="23%" alt="正在播放">
</p>

## 一套代码，五个平台

<p align="center">
  <img src="site/assets/screenshots/mac-home-shadow.png" width="94%" alt="Mac 主页">
</p>

<p align="center">
  <img src="site/assets/screenshots/ipad-home.jpg" width="38%" alt="iPad 主页">
  &nbsp;
  <img src="site/assets/screenshots/carplay-now-playing.jpg" width="56%" alt="CarPlay 正在播放">
</p>

| 平台 | 体验 |
| --- | --- |
| **iPhone** | 主页、新发现、电台、资料库、搜索五个标签；全屏播放页在封面、逐句歌词和播放队列之间切换，支持横屏 |
| **iPad** | 同一套界面适配大屏，顶部标签栏，小组件支持超大尺寸 |
| **Mac** | 原生 macOS 窗口、侧边栏导航和独立设置窗口 |
| **Apple Vision Pro** | 共用同一套 SwiftUI 界面，项目包含 visionOS 目标 |
| **CarPlay** | 连上车机即可使用：主页、发现、广播、资料库四个标签，正在播放页提供收藏、随机、循环和队列；直接使用 iPhone 上的播放器和资料库 |

扫码登录一次，其他设备通过 iCloud 钥匙串自动登录。

## 会员歌曲，也能听

官方音源因会员、版权或地区限制放不了时，Miulu 会按顺序尝试你开启的备用音源，直到有一个能播放：

1. **官方音源**：按来源权重选择；从专辑或歌单播放时，先用它的原始来源。
2. **pyncmd 解析端点**：公共解析服务，沿用你设置的首选音质。默认开启。
3. **YouTube Music**：按歌名、艺人、专辑与时长匹配同一录音。在「设置 → 实验室」开启，默认关闭。

> [!IMPORTANT]
> 能否解锁取决于你的**网络环境**（地区、代理、端点是否可达）和设置里的**功能开关**，不保证每首歌都能播放。
>
> 「设置 → 备用音源」会显示每个渠道的连接状态。失败的渠道会自动冷却，不拖慢正常播放；所有来源都失败时，自动顺延到下一首。

## 功能

- **不登录也能听**：直接浏览 QQ 音乐和网易云音乐的公开歌单与新歌。扫码登录后（网易云扫码，QQ 支持微信 / QQ 扫码），同步账号歌单、收藏和每日推荐。
- **更多来源**：Joox 元数据，以及基于 MusicKit 的 Apple Music（实验室开关，默认关闭）。搜索结果按最佳结果、艺人、专辑、歌曲、播放列表分类。
- **歌词，一句一句来**：逐句同步，歌词模式下控件 5 秒后自动让开；锁屏与灵动岛实时歌词（可在设置中开启）。
- **Miulu 歌单**：不限平台，QQ 音乐和网易云的歌可以放进同一个歌单，无需登录。
- **桌面小组件**：最近播放、为你推荐、实时歌词，跟随浅色、深色和染色主题。
- **分享**：歌词卡片和 `miulu.eonsen.app` 分享链接，装了 Miulu 的朋友点开即播；iMessage 扩展提供富链接卡片。
- **播放细节**：AirPlay、首选音质、随机与循环，锁屏和控制中心完整接管；当前歌曲所有来源都失败时自动顺延。
- **两套主题**：跟随系统的「原生红」，以及炭黑、冰灰与钢蓝的「北境」。

## 下载

**Mac**：在 [Releases](https://github.com/sari3l/Miulu/releases/latest) 下载 `Miulu-*.dmg`，打开后把 Miulu 拖到「应用程序」，然后在「终端」运行一次：

```bash
xattr -dr com.apple.quarantine /Applications/Miulu.app
```

这个版本使用 ad-hoc 签名，没有经过 Apple 公证，所以 macOS 会提示「已损坏」或「无法验证开发者」。这行命令只移除下载时附加的隔离标记，不改动 App 本身；每次更新后再运行一次。也可以先打开一次，再到「系统设置 → 隐私与安全性」点「仍要打开」。

与 TestFlight 版相比，这个版本的登录信息只保存在本机钥匙串、不通过 iCloud 同步，`miulu.eonsen.app` 分享链接不会直接打开 App，Apple Music 实验可能无法使用。

**iPhone 与 iPad**：目前请[从源码构建](#从源码构建)。

## 从源码构建

需要 macOS 与 Xcode 27 或更高版本（项目用到 iOS 27 / macOS 27 SDK 的新接口）。App 最低支持 iOS / iPadOS / macOS / visionOS 26.5。

```bash
git clone https://github.com/sari3l/Miulu.git
cd Miulu
cp Configuration/Signing.local.xcconfig.example Configuration/Signing.local.xcconfig
open Miulu.xcodeproj
```

- **模拟器**：选择 `Miulu` scheme 直接运行，不需要开发者账号。
- **真机与 Mac**：在 `Configuration/Signing.local.xcconfig` 填写你的 Team ID（该文件不会提交）。Bundle ID `app.eonsen.elk`、App Group `group.app.eonsen.elk` 与关联域名 `miulu.eonsen.app` 属于原作者的开发者账号，请在 target 设置和 `Configuration/*.entitlements` 中换成你自己的标识。CarPlay 音频能力需要另行向 Apple 申请。
- **命令行**：`./script/build_and_run.sh` 构建并启动 macOS 版本；`./script/package_dmg.sh --adhoc` 不需要开发者账号，打包与 Releases 相同的 ad-hoc DMG。
- **行为检查**：`script/check_*.sh` 使用本地模拟数据验证播放、资料库、账号同步等逻辑，无需联网，例如 `bash script/check_playback_resolution.sh`。

每次推送到 `main`，[GitHub Actions](.github/workflows/build.yml) 会自动构建 iOS 版本和 macOS DMG，并运行离线检查。推送 `v1.0` 这样的标签时，[发布工作流](.github/workflows/release.yml) 会构建 DMG 并发布到 GitHub Releases。项目主页由 [另一个工作流](.github/workflows/pages.yml) 部署到 GitHub Pages。

## 常见问题

<details>
<summary><b>Miulu 收费吗？</b></summary>

不收费。Miulu 以 GPL-3.0 协议开源。
</details>

<details>
<summary><b>一定要登录音乐账号吗？</b></summary>

不用。不登录也能浏览和播放公开歌单与新歌。登录后可以同步账号歌单、收藏和个性化推荐。
</details>

<details>
<summary><b>VIP 歌曲一定能播放吗？</b></summary>

不一定。备用音源依赖第三方公共服务，能否播放取决于你所在的地区、网络和代理，以及「设置 → 备用音源」和「实验室」里的开关。
</details>

<details>
<summary><b>不同设备之间会同步什么？</b></summary>

登录信息通过 iCloud 钥匙串同步（Releases 中的 Mac DMG 除外，只保存在本机）；账号歌单跟随音乐平台账号。本地资料库和 Miulu 歌单保存在各自设备上。CarPlay 直接使用 iPhone 上的播放器和资料库。
</details>

<details>
<summary><b>Mac 版提示「已损坏」或「无法验证开发者」怎么办？</b></summary>

这是因为 DMG 没有经过 Apple 公证。把 Miulu 拖到「应用程序」后，在「终端」运行一次 `xattr -dr com.apple.quarantine /Applications/Miulu.app` 即可打开。更新后如果 macOS 询问是否允许 Miulu 读取钥匙串，点「始终允许」。
</details>

## 项目结构

```text
Miulu/                      App 源码，iOS / iPadOS / macOS / visionOS 共用
├── App/                  根视图与场景组合
├── Features/             按功能组织的页面与状态
├── Playback/             播放队列、音源解析与系统媒体
├── Services/             各音乐平台、备用音源与网络
├── Library/              资料库持久化
├── CarPlay/              CarPlay 场景与模板
└── ...
LyricsActivityExtension/  桌面小组件与实时歌词活动
MiuluMessages/            iMessage 分享扩展
Shared/                   App 与扩展共享的数据
web/share/                分享链接落地页（Node 服务，可用 Docker 部署）
site/                     项目主页，部署到 GitHub Pages
script/                   构建、打包与行为检查脚本
docs/                     设计与实现文档
```

各模块的实现细节与验证记录见 [`docs/`](docs/)，代码组织约定见 [`docs/CodeOrganization.md`](docs/CodeOrganization.md)。

## 免责声明

Miulu 是个人开发的开源学习项目，与腾讯 QQ 音乐、网易云音乐、Joox、Apple、YouTube 均无关联，文中商标归各自所有者。

- Miulu 不存储、不分发任何音频文件。歌曲与元数据来自各平台的公开接口或你自己登录的账号。
- 备用音源依赖第三方公共服务，其可用性和合规性由服务提供方负责。
- 请在遵守当地法律法规及各平台服务条款的前提下使用，并支持正版音乐。

## 许可证

[GNU General Public License v3.0](LICENSE)
