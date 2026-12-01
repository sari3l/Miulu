# Miulu 代码组织约定

本项目采用“功能内聚、共享下沉”的目录结构。重构时以行为与布局稳定为第一约束：文件移动、类型拆分、命名整理和数值语义化必须分开进行，并在每一步后完成多平台编译。

## 目录职责

```text
Miulu/
├── App/                 # App 根视图与场景组合
├── DesignSystem/        # 主题和跨功能复用的视觉组件
├── Features/            # 按业务功能组织的页面、局部组件和状态
├── Shared/UI/           # 不依赖具体功能的通用 SwiftUI 组件
├── Models/              # 持久化与领域值类型
├── Playback/            # 播放状态与播放业务
├── Services/            # 外部数据源、网络和系统能力
├── Library/             # 资料库持久化与同步
├── Accounts/            # 账号与凭据存储
└── Data/                # 导入器与开发数据
```

`Features/<Feature>/` 内优先放置该功能专用的 View、局部状态和 helper。只有被两个或更多功能实际复用、且语义一致的 UI，才下沉到 `Shared/UI` 或 `DesignSystem`。

## 文件与类型

- 文件名使用主要类型名；避免继续新增 `Components.swift`、`Views.swift`、`Helpers.swift` 这类无法定位职责的桶文件。
- 一个文件可以包含主要类型及其紧密关联的 `private` helper；不为追求“一文件一类型”而放宽访问级别。
- 页面根 View 只负责组合稳定的布局区域。复杂、可独立理解或持有状态的区域使用独立 `View` 类型。
- 模型、网络、持久化和播放副作用不新增到 View 中；放入对应 Store、Service 或专用状态对象。
- `@State`、`@FocusState`、View 自有的 environment 依赖保持 `private`；只读输入使用 `let`，仅在子 View 需要写回时使用 `@Binding`。

## 命名

- 页面：`<Feature>View`；页面区块：`<Feature><Section>Section`；列表行：`<Domain>Row`；卡片：`<Domain>Card`。
- 状态和加载器：使用表达职责的名词，例如 `SearchState`、`CatalogArtistLoader`；避免 `Manager`、`Helper` 等宽泛命名。
- 操作方法使用动词开头，例如 `loadNextPage()`、`toggleFavorite()`、`refreshAccountPlaylists()`。
- 同一领域统一输入命名：本地持久化歌曲用 `track`/`localTrack`，跨服务播放快照用 `snapshot`，远端搜索结果用 `result`。

## 布局数值与样式

- 不建立按数值大小命名的全局 `Spacing.s/m/l`，也不因为两个字面量相同就强行复用。
- 响应式公式、窗口约束、表格列宽、歌词滚动比例和图片请求 `targetSize` 都是布局或性能契约，只能在所属组件内命名，不能改变计算。
- 同一组件内重复并共同变化的数值放入该组件的 `private enum Metrics`，例如卡片圆角、元数据高度与 skeleton 对应尺寸。
- 跨功能完全同构的控件或 modifier 组合可以进入 `DesignSystem/Components`，但调用方应保留自己的业务状态与动作。
- 命名数值时一对一替换现有字面量，保持值、modifier 顺序和 View 层级不变；行为重构与布局 token 化不得混在同一步。

## 验证顺序

每个结构批次至少执行：

```sh
./script/check_code_organization.sh
./script/check_music_source_contract.sh
xcodebuild -project Miulu.xcodeproj -scheme Miulu -configuration Debug \
  -sdk macosx -destination 'platform=macOS' \
  -derivedDataPath .build/codex-derived-data CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Miulu.xcodeproj -scheme Miulu -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/codex-derived-data-ios CODE_SIGNING_ALLOWED=NO build
# 本机安装 visionOS Platform 后执行
xcodebuild -project Miulu.xcodeproj -scheme Miulu -configuration Debug \
  -sdk xrsimulator -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath .build/codex-derived-data-visionos CODE_SIGNING_ALLOWED=NO build
```

涉及 View 树、modifier 或布局 metrics 的改动还需使用固定窗口尺寸，对首页、搜索、播放列表等代表页面进行前后视觉对比。
