# PrismKit 全界面按钮尺寸统一设计规范（Stage 1）

- **文档状态**：待用户确认尺度后进入 Stage 2 编码落地（本阶段仅设计筹划与 1:1 预览，未修改任何源码）
- **适用范围**：`/Users/ive4/Projects/PrismKit` 全部 21 个源码子目录（292 个 `.swift` 文件 / 94 个含 SwiftUI 视图或按钮样式文件）
- **设计基线**：`DESIGN.md`（Lucent Native Workbench）、`Sources/PrismKit/Shared/PrismDesignSystem.swift`、`Sources/PrismKit/App/UIComponents.swift`
- **配套 1:1 视觉对比预览页**：`/Users/ive4/OpenBot/Shared/prismkit-button-scale-preview.html`
- **日期**：2026-12-22

---

## §1 背景与全模块按钮审计矩阵

用户反馈「所有的 UI 中有些按钮过于小了，重新统一筹划一下」。经对 `/Users/ive4/Projects/PrismKit/Sources/PrismKit/` 全部 21 个子目录进行逐行静态盘点，核心病灶集中在 4 点：

1. **交互按钮误用 `.controlSize(.mini)`（实测 ~16pt 高）**：全库 `.controlSize(.mini)` 共 **124 处**。剔除 **47 处** `ProgressView` 旋转圈（非按钮保留）后，共有 **77 处**非进度圈 `.mini`（**69 处**可点击 Button / Menu / Picker + **8 处**过小的 `Toggle(.switch)`）。*(说明：与总控粗筛口径「78 处非进度圈」相差 1 处，系本表按 AST 链严格溯源归类 `ProgressView` / `Toggle` / `Button` 导致。)*
2. **`.controlSize(.small)` 泛滥与 `.regular` 尺度分裂**：全库 `.controlSize(.small)` 共 **553 处**（含 **438 处**可点击 Button / Menu / Picker 与 **115 处** `Toggle` / `ProgressView` / `TextField` / `Other`）。主工作台顶栏、底栏、设置页与 Sheet 普遍压小到 `.small`（~20pt），而 `ArchiveSoftwareStageViews`（30+ 处）与 `ArchiveWorkbenchView`（10 处）已使用 `.regular`（24–28pt），`AppUpdateSubViews.swift` 甚至在同一条 `CleanerActionBar` 内混排 `.small` 与 `.regular`。
3. **过小图标按钮与裸图标**：`HoverIconStyle` 共 **120 处**（其中 `22×22pt` 59 处、`20×20pt` 12 处、`18×18pt` 11 处、`24×24pt` 4 处、`26×26pt` 12 处，另有 **15 处无 `.frame` 裸图标按钮**）；`PopoverHoverIconStyle` 共 **12 处**（`16×16pt` 1 处、`18×18pt` 8 处、`20×20pt` 2 处、`26×26pt` 1 处）；全库 `16–24pt` 方形小框共 **130 处**。同时 `HoverIconStyle` 仅改前景色，缺乏圆角悬停底板反馈，视觉上像不可点的静态小字。
4. **手写超矮交互胶囊缺乏可点击信号**：`AISkillsManagerView.agentCapsule`（`10.5pt` + `vertical: 2.5`，~18pt 高）、`AIMCPManagerView.mcpAgentCapsulesRow`（~18pt 高）、`AppUpdateView.toolchainChip`（`11pt` + `vertical: 3`，~19pt 高）、`PerformancePopoverView.CopyPillButton`（~20pt 高）、`StatusTrioPopoverView` IPv4 复制胶囊（~20pt 高）等均无细描边与统一悬停底板，难以与纯展示徽章（`PrismBadgePill`）区分。

> **工程基线复核（当前 HEAD 只读实查）**
> - 真实代码 `@State`（不含 `@StateObject`）：**0 处**（扫描命中 7 处均为注释说明）。
> - 真实代码 `AnyView`：**0 处**（命中 1 处为注释 `// Zero AnyView`）。
> - 真实同链修饰器倒置（`.controlSize(...)` 紧邻在 `.nativeButtonHover()` 之前）：**0 处**（早期脚本宽窗口误报 44 处系跨 sibling 按钮统计；Stage 2 新增/改动仍须严格保持 `.nativeButtonHover()` 在 `.controlSize(...)` 之前）。

### 1.1 按 5 大场景分类的全模块审计矩阵

| 场景类别 | 模块目录 | Swift 文件 / UI 文件 | `.mini` 交互按钮 (Button/Menu/Picker) | `.mini` Toggle | `.mini` 进度圈 (保留) | `.small` 交互控件 (Button/Menu/Picker) | `.small` Toggle / 进度圈等 | `.regular` / `.large` | `HoverIcon` / `PopoverHover` | `16–24pt` 方框数 | 现状突出问题 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **主工作台** | `AIWorkbench` | 17 / 12 | **47** | **7** | 13 | **211** | 37 | 2 / 0 | 16 / 0 | 11 | 全库重灾区：47 处 `.mini` 按钮/菜单/选择器、`18pt` Skill/MCP 胶囊、侧栏舱双按钮偏小 |
| **主工作台** | `AppUpdate` | 6 / 2 | **8** | 0 | 6 | **31** | 5 | 3 / 0 | 18 / 0 | 13 | 安装横幅全 `.mini`；4 处裸 `HoverIconStyle`；底栏混排 `.small` 与 `.regular` |
| **主工作台** | `Cleaner` | 28 / 11 | **1** | 0 | 11 | **70** | 23 | 4 / 4 | 43 / 0 | 35 | 大量 `22×22` 图标按钮 + 5 处裸 `HoverIconStyle`；工具行与底栏按钮偏矮 |
| **主工作台** | `Download` | 9 / 5 | **5** | 0 | 1 | **19** | 0 | 0 / 0 | 11 / 0 | 9 | 侧栏引擎舱 3 处 `.mini` + 列表行内 2 处 `.mini` + 顶栏「新建下载」为 `.small` |
| **主工作台** | `Archive` | 10 / 3 | **1** | 0 | 2 | **13** | 5 | 34 / 0 | 1 / 0 | 5 | `ArchiveSoftwareStageViews` 已用 `.regular`，`ArchiveWorkbenchView` 混用 `.mini/.small/.regular` |
| **设置页** | `Settings` | 24 / 22 | **2** | 0 | 2 | **84** | 29 | 0 / 0 | 11 / 0 | 11 | `SettingsRow` 行高 `42pt` 足够大但右侧按钮全 `.small`；6 处裸 `HoverIconStyle`（含 `ExcludedAppsCardContent`） |
| **设置页** | `ClipboardSync` | 9 / 2 | **1** | 0 | 0 | **15** | 2 | 0 / 0 | 0 / 0 | 2 | `SyncFileToast` 进度取消按钮 `.mini`；设置页按钮全 `.small` |
| **快捷浮层** | `Clipboard` | 21 / 9 | **4** | 0 | 0 | **3** | 0 | 2 / 0 | 1 / 0 | 13 | `ClipboardPhoneShare` 4 处 `.mini`；`ClipboardPanel` `16×16` 备注色点与 `20×20` 清空图标 |
| **快捷浮层** | `FileSearch` | 36 / 10 | 0 | 0 | 2 | 0 | 2 | 1 / 0 | 1 / 0 | 4 | 过滤/动作芯片多为 `22–26pt`；`18×18`/`22×22` 行图标偏小 |
| **快捷浮层** | `Translation` | 7 / 2 | 0 | 0 | 2 | **5** | 3 | 0 / 0 | 0 / 0 | 3 | `520pt` 面板底栏操作按钮偏小（`.small`），`24×24` 交换/关闭图标尚可 |
| **快捷浮层** | `VoiceInput` | 14 / 1 | 0 | 0 | 0 | 0 | 1 | 0 / 0 | 0 / 0 | 1 | `VoiceHUDActionPill`（~22pt）与 `22×22` `VoiceHUDCloseButton` 需轻提至 `24pt` |
| **菜单栏浮窗** | `Performance` | 15 / 3 | 0 | 0 | 3 | **4** | 1 | 0 / 0 | 5 / 12 | 17 | `PopoverHoverIconStyle` 含 `16×16`（1 处）/`18×18`（8 处）/`20×20`（2 处）；`CopyPillButton` ~20pt |
| **菜单栏浮窗** | `StatusTrio` | 9 / 2 | 0 | **1** | 3 | **3** | 2 | 0 / 0 | 0 / 0 | 3 | Wi-Fi 开关为 `.mini`；`22×22` 静音图标、IPv4 复制胶囊 ~20pt；头部 `26×26` |
| **菜单栏浮窗** | `Battery` | 2 / 1 | 0 | 0 | 1 | 0 | 0 | 0 / 0 | 0 / 0 | 1 | `ChargingQuickControlStrip` 设置齿轮 `20×20`；4 段模式胶囊约 `21pt` 高 |
| **截图/录制/壳** | `Capture` | 30 / 3 | 0 | 0 | 0 | 0 | 2 | 0 / 0 | 0 / 0 | 1 | AppKit `CaptureToolbar` 主行已 `32pt`/次行 `28pt`；`ScrollCaptureView` `20×20` 关闭按钮 |
| **截图/录制/壳** | `Recording` | 2 / 1 | 0 | 0 | 0 | 0 | 1 | 0 / 0 | 0 / 0 | 0 | `AreaRecorder` 主控 `30×30pt`，合规保留 |
| **截图/录制/壳** | `App` | 17 / 3 | 0 | 0 | 0 | 0 | 1 | 0 / 0 | 1 / 0 | 1 | `PermissionGuide` `18×18` 关闭按钮过小；`UpdateWindow` 底部 4 个主/次按钮未显式统一尺度 |
| **截图/录制/壳** | `Shared` | 20 / 2 | 0 | 0 | 1 | 0 | 0 | 0 / 0 | 0 / 0 | 0 | `PrismSearchField` 清空 `×` 无显式 `22×22` 点击框架；缺共享按钮令牌与组件 |
| **无独立按钮** | `Display` / `Keyboard` / `SystemEnhancements` | 16 / 0 | 0 | 0 | 0 | 0 | 0 | 0 / 0 | 0 / 0 | 0 | 无视图按钮，无需改动 |
| **全库合计** | **21 子目录** | **292 / 94** | **69** | **8** | **47** | **438** | **115** | **46 / 4** | **120 / 12** | **130** | **Stage 2 目标：非进度圈 `.mini` = 0，裸图标 = 0，独立 `<24pt` 图标 = 0** |

### 1.2 全库 15 处无 `.frame` 裸 `HoverIconStyle` 清单（必补热区）

| 文件（相对 `Sources/PrismKit/`） | 行号 | 建议热区级别 |
| :--- | :--- | :--- |
| `Settings/SettingsDesignSystem.swift` | `:1054`（`ExcludedAppsCardContent` `minus.circle.fill`） | `.row` (`28×28`) |
| `Settings/SettingsSearch.swift` | `:506` | `.row` (`28×28`) |
| `Settings/Pages/DisplaySettingsView.swift` | `:460` | `.row` (`28×28`) |
| `Settings/Pages/VoiceInputSettingsView.swift` | `:698`、`:970`、`:1206` | `.row` (`28×28`) |
| `AppUpdate/AppUpdateSubViews.swift` | `:379`、`:394`、`:409`、`:424` | `.row` (`28×28`) |
| `Cleaner/CleanerSystemMaintenanceView.swift` | `:1529`、`:1582`、`:1939`、`:1949` | `.row` (`28×28`) |
| `Cleaner/CleanerToolsViews.swift` | `:577` | `.row` (`28×28`) |

### 1.3 交互按钮 vs 非按钮控件边界隔离表（严禁误放大）

| 控件类型 | 典型组件 / 写法 | 是否属于交互按钮 | Stage 2 处理策略 |
| :--- | :--- | :---: | :--- |
| 加载旋转圈 | `ProgressView().controlSize(.mini / .small)`（全库 47 处 `.mini` + 71 处 `.small`） | 否（状态指示） | **原样保留**，严禁放大撑高行高或破坏胶囊平衡 |
| 滑动开关 | `Toggle(...).toggleStyle(.switch)`（41 处 `.small` + 8 处 `.mini`） | 否（开关） | `.small` **原样保留**；8 处 `.mini`（`AIWorkbench` 7、`StatusTrio` 1）**升至 `.controlSize(.small)`** 对齐 `SettingsToggleRow` |
| 静态状态徽章 | `PrismBadgePill` / `SettingsStatusPill` / `AIMemoryFitBadge` / `ClipboardBadgePill` / `FileSearchBadgePill` | 否（纯展示） | **原样保留无描边紧凑形态（18–20pt）**，与可点击交互胶囊的 `24–26pt + 细描边` 拉开视觉区分 |
| 快捷键键帽 | `SettingsKeyCap` / `ClipboardKeyCap` / `FileSearchKeyCap` | 否（键位提示） | **原样保留**（17–20pt 键帽比例） |
| **文字/标签按钮** | `Button` / `Menu` / 可点击 `Picker` | **是** | 严格按 §2.A 映射 `.hero` / `.standard` / `.compact` / `.inlineLink` |
| **纯图标按钮** | `HoverIconStyle` / `PopoverHoverIconStyle` / 裸图标 `Button` | **是** | 严格按 §2.B 映射 `.toolbar` / `.row` / `.compact`（底线 `24×24pt`） |
| **交互胶囊** | `agentCapsule`、`mcpAgentCapsulesRow`、可点击安装 `toolchainChip`、`CopyPillButton`、`VoiceHUDActionPill` | **是** | 严格按 §2.C 映射 `PrismChipButton`（`.regular` `26pt` / `.compact` `24pt`） |

---

## §2 统一按钮层级与尺寸规范（Lucent Native Button System）

### 2.A 文字 / 标签按钮 4 级规范（`PrismButtonSize` + `HoverLinkStyle`）

| 层级令牌 | 视高（Min Height） | 最小点击热区 | 水平 / 垂直内边距 | 字号 / 字重 | 图标字号 | 圆角（continuous） | SwiftUI `controlSize` | 典型适用场景 | 禁用红线 |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- | :--- |
| **`.hero`**（L） | `36pt` | `>= 36pt` | `18 × 7pt` | `13.5pt Semibold` | `14pt` | `8pt`（统一连续圆角矩形） | `.large` | 空态 Hero 舞台、完成庆祝页主/次操作 | 禁止放进 `48pt` 顶栏、列表行、设置行或浮窗 |
| **`.standard`**（M，**默认主尺度**） | **`28pt`** | **`>= 28pt`** | `12 × 5pt` | `12.5–13pt Medium / Semibold` | `12.5pt` | `8pt` | **`.regular`** | `48pt` 顶栏、底栏 `PrismActionBar` / `CleanerActionBar`、全部 Sheet/弹窗底栏、`SettingsRow`（`42pt`）右侧操作与 `SettingsBanner` 主按钮、`ArchiveSoftwareStageCard` 顶/底栏、`UpdateWindow` / `PermissionGuide`、`TranslationPanel` 底栏 | 禁止同区出现 `>= 2` 个 `.borderedProminent` 主 CTA |
| **`.compact`**（S） | **`24pt`** | **`>= 26pt`**（外扩 `contentShape`） | `10 × 3.5pt` | `12pt Medium` | `11.5pt` | `7pt` | **`.small`** + `frame(minHeight: 24)` | 高密度列表行内操作（`AIWorkbench`、`Download`、`CleanerSystemMaintenanceView`）、`224pt` 侧栏状态舱（内宽 `178pt`）、工具链安装/告警横幅、`<= 368pt` 菜单栏浮窗、`SyncFileToast` / `ClipboardPhoneShare` 窄行 | 禁止用于 Sheet 主提交栏、主工作台顶栏主 CTA、空态页 |
| **`.inlineLink`**（`HoverLinkStyle`） | `18–20pt` 文本 | **`>= 22pt`** 高 | `4 × 3pt` | `12pt Medium / Semibold` | `11pt` | `4pt` | 随父级（无独立边框） | 次级文字跳转（「前往 Agent 设置」「查看详情」「重试注册」「打开系统设置」） | 禁止用于破坏性操作或主流程唯一提交入口 |

> **全局绝对红线**
> 1. **零 `.mini` 交互按钮**：全库任何可点击 `Button`、`Menu`、`Picker` 严禁使用 `.controlSize(.mini)`。
> 2. **单可见区单主 CTA 铁律**：同一工具栏、底栏或弹窗内最多 1 个实心 `.borderedProminent` 主按钮，其余全部降为 `.bordered`、`.plain`（带悬停底板）或 `.hoverLink`。
> 3. **双语弹性宽度**：严禁为文字按钮写死固定 `width`，仅设 `minHeight` 与 `padding`；中文/英文长度变化时保持自然呼吸间距。

### 2.B 纯图标按钮 3 级规范（`PrismIconButtonSize`）

| 层级令牌 | 固定热区框（W×H） | 图标字号 / 字重 | 圆角（`continuous`） | 适用场景 | 悬停 / 按下 / 禁用反馈 |
| :--- | :---: | :---: | :---: | :--- | :--- |
| **`.toolbar`** | **`30 × 30pt`**（玻璃浮窗头部圆钮允许 `28 × 28pt Circle`） | `13.5pt Medium` | `8pt`（或 `Circle`） | `48pt` 主工作台顶栏、侧栏页脚日志/设置图标、快捷面板顶栏（`Clipboard` 钉住/返回、`FileSearch` 筛选） | 悬停浮现柔和底板（中性 `primary.opacity(dark ? 0.11 : 0.075)`）；按下 `opacity 0.65` + `scale 0.96` |
| **`.row`**（**默认**） | **`28 × 28pt`** | `13pt Medium` | `7pt` | 全部工作台/设置页列表行（删除、访达定位、刷新、编辑、详情、更多 `⋯`）、安装横幅关闭 `×`、全部 15 处原裸图标 | 中性色同上；危险/语义色悬停：`hoverColor` 前景 + `hoverColor.opacity(dark ? 0.22 : 0.14)` 柔和底板 |
| **`.compact`**（**严格底线**） | **`24 × 24pt`** | `12pt Medium` | `6pt`（或 `Circle`） | 仅限 `<= 368pt` 菜单栏浮窗（`Performance` / `StatusTrio` / `Battery`）、`ClipboardPanel` / `FileSearchPanel` 行内操作、`VoiceHUDCloseButton`、`SyncFileToast` / `CleanerFloatingToast` / `PermissionGuide` 关闭 `×` | 悬停柔和底板（`contentShape` 完整覆盖 `24×24pt` 框，绝不紧贴字形） |

> **两类有据豁免（唯一允许 `< 24×24pt` 的交互微控件）**
> 1. **搜索框内嵌清除 `×`**：位于 `28–30pt` 高的 `PrismSearchField` / `ClipboardPanel` 搜索槽内部，热区固定 **`22 × 22pt`**（`xmark.circle.fill` `12.5pt`），避免撑破搜索框内边距。
> 2. **调色盘色点与笔触点选择器**：`ClipboardPanel` 备注 6 枚色点由 `16×16pt` 提升至 **`20 × 20pt`** 命中区（内含 `12pt` 色圆）；AppKit `CaptureToolbar` 色块维持 **`22pt`** 宽、笔触圆点维持 **`24pt`** 宽。

### 2.C 可点击交互胶囊 2 级规范（`PrismChipSize`）

| 层级令牌 | 最小高度 | 水平 / 垂直内边距 | 字号 / 字重 | 图标字号 | 描边与可点击信号 | 适用场景 |
| :--- | :---: | :---: | :---: | :---: | :--- | :--- |
| **`.regular`**（**默认**） | **`26pt`** | `10 × 4.5pt` | `12pt Medium`（选中 `Semibold`） | `11pt Semibold` | **`Capsule` + `0.75pt` 细描边**（未选 `primary.opacity(dark ? 0.14 : 0.11)`，选中 `tint.opacity(dark ? 0.42 : 0.30)`），一眼区别于无描边静态 `PrismBadgePill` | `AISkillsManagerView.agentCapsule`、`AIMCPManagerView.mcpAgentCapsulesRow`、`CleanerDeletionModeMenu`、`ArchiveWorkbenchView` 格式/筛选芯片、`ClipboardPanel` / `FileSearchPanel` 筛选与动作芯片 |
| **`.compact`**（紧凑位） | **`24pt`** | `9 × 4pt` | `11.5pt Medium`（选中 `Semibold`） | `10.5pt Semibold` | 同上 `Capsule` + `0.75pt` 细描边 + 悬停增亮 | `AppUpdateView` 未安装可点击 `toolchainChip`（已安装纯展示态维持无描边 `PrismBadgePill`）、`VoiceHUDActionPill`、`PerformancePopoverView.CopyPillButton`、`StatusTrio` IPv4 复制胶囊、`ChargingQuickControlStrip` 4 段模式内胶囊 |

### 2.D 交互状态矩阵与明暗双色 WCAG 2.1 AA 对比度校核表

| 状态 | 文字按钮（Primary / Secondary） | 纯图标按钮（`PrismIconButton`） | 交互胶囊（`PrismChipButton`） |
| :--- | :--- | :--- | :--- |
| **Default** | Primary: `accentBlue` 实心 + `#FFFFFF`；Secondary: 系统 `.bordered` | `secondary` 前景，透明底板，完整 `W×H` `contentShape` | `0.75pt` 细描边，语义底色 `11%`（浅）/ `18%`（深） |
| **Hover** | `.nativeButtonHover()`（macOS 26+ 叠层，置于 `.controlSize` 前） | 柔和圆角/圆形底板（中性 `7.5%`/`11%`；语义 `14%`/`22%`），前景切 `.primary`/`hoverColor` | 描边加浓至 `0.38`/`0.52`，底色增亮 `+5%` |
| **Pressed** | 亮度压暗 / `scale 0.98` | 底板加深 `+6%`，`opacity 0.65` | 底色再增亮 `+6%`，`opacity 0.88` |
| **Selected / Active** | `.borderedProminent` / 激活态高亮（单区最多 1 个） | `accentColor` 填充 + 白色图标（如 `pin.fill`） | `tint` 底色 + 高对比语义前景 + 粗细升 `Semibold` |
| **Disabled** | 系统禁用态（`opacity ~0.45`） | `opacity 0.42`，悬停失效 | `opacity 0.48`，悬停失效，只读锁icon保留 |
| **Loading** | 原位切换 `ProgressView(.small)`，锁定按钮宽度不抖动 | 图标位替换为 `12pt` 旋转圈（保持原 `W×H` 框） | 左侧图标位替换为 `11×11` `ProgressView(.mini)`，宽度零抖动 |
| **Focus** | 系统原生键盘焦点环（`keyboardShortcut` 支持） | 系统原生焦点环 + `accessibilityLabel` + `.help` | `accessibilityAddTraits(.isSelected)` + `.help` |

以下对比度均基于 `Sources/PrismKit/Shared/PrismDesignSystem.swift` 真实 RGB 值与 sRGB 相对亮度公式实算（`>= 4.5:1` AA 标准）：

| 语义令牌 | 浅色前景 / 浅底（`#FFFFFF` 卡片 · `#F4F4F7` 画布 · `11%` 胶囊混合底） | 浅色比值 | 深色前景 / 深底（`#2A2A2F` 卡片 · `#1E1E22` 画布 · `18%` 胶囊混合底） | 深色比值 | 结论 |
| :--- | :--- | :---: | :--- | :---: | :---: |
| `accentBlue` | `#005EC4` on `#FFFFFF` / `#F4F4F7` / `#E3F0FF` | `6.18 / 5.63 / 5.35` | `#5EA9FF` on `#2A2A2F` / `#1E1E22` / `#223854` | `5.84 / 6.80 / 4.88` | PASS |
| `cyan` | `#006E96` on `#FFFFFF` / `#F4F4F7` / `#E3F7FB` | `5.72 / 5.21 / 5.17` | `#5CE1FF` on `#2A2A2F` / `#1E1E22` / `#2B4250` | `9.29 / 10.81 / 6.84` | PASS |
| `purple` | `#7A28A8` on `#FFFFFF` / `#F4F4F7` / `#F6ECFB` | `7.79 / 7.09 / 6.79` | `#D48CFF` on `#2A2A2F` / `#1E1E22` / `#42314E` | `6.12 / 7.12 / 5.05` | PASS |
| `indigo` | `#3A34B8` on `#FFFFFF` / `#F4F4F7` / `#EDECFA` | `8.89 / 8.09 / 7.61` | `#A5A6FF` on `#2A2A2F` / `#1E1E22` / `#32324D` | `6.46 / 7.51 / 5.59` | PASS |
| `teal` | `#006B6B` on `#FFFFFF` / `#F4F4F7` / `#E8F6F9` | `6.33 / 5.77 / 5.73` | `#5EEAD4` on `#2A2A2F` / `#1E1E22` / `#2B424A` | `9.65 / 11.23 / 7.17` | PASS |
| `mint` | `#006D68` on `#FFFFFF` / `#F4F4F7` / `#E3F9F8` | `6.20 / 5.65 / 5.66` | `#4DE6DC` on `#2A2A2F` / `#1E1E22` / `#224649` | `9.29 / 10.81 / 6.70` | PASS |
| `success` | `#157A34` on `#FFFFFF` / `#F4F4F7` / `#E9F9ED` | `5.43 / 4.95 / 4.98` | `#6EE787` on `#2A2A2F` / `#1E1E22` / `#2C4637` | `9.14 / 10.64 / 6.60` | PASS |
| `warning` | `#A64B00` on `#FFFFFF` / `#F4F4F7` / `#FFF4E4` | `5.79 / 5.27 / 5.32` | `#FFB340` on `#2A2A2F` / `#1E1E22` / `#503F28` | `8.01 / 9.31 / 5.65` | PASS |
| `danger` | `#C41E14` on `#FFFFFF` / `#F4F4F7` / `#FFE9E8` | `5.93 / 5.40 / 5.10` | `#FF6961` on `#2A2A2F` / `#1E1E22` / `#502D2F` | `5.06 / 5.89 / 4.24` ⚠️ | **注 1** |
| `neutral` | `#4A4A4F` on `#FFFFFF` / `#F4F4F7` / `#F3F3F3` | `8.81 / 8.03 / 7.94` | `#D1D1D6` on `#2A2A2F` / `#1E1E22` / `#3C3C41` | `9.38 / 10.92 / 7.21` | PASS |
| Primary 实心白字 | `#FFFFFF` on `#005EC4`（对比色）/ `#007AFF`（System Blue） | `6.18` / `4.02` | `#FFFFFF` on `#0A66D6` / `#1C1C1E` on `#5EA9FF` | `5.41` / `6.96` | **注 2** |
| 常规正文/次文 | `#1C1C1E` / `#6E6E73` on `#FFFFFF` | `17.01` / `5.07` | `#E5E5EA` / `#A1A1A6` on `#2A2A2F` | `11.37` / `5.55` | PASS |

- **注 1（深色 `danger` 胶囊微调）**：`#FF6961` 叠加在 `#2A2A2F` + `18%` `.red`（`#502D2F`）上实算为 **`4.24:1`**，略低于 `4.5:1`；即使用 `13%` `.red`（`#462C2F`）亦仅 `4.48:1`。Stage 2 中对深色危险态 `PrismChipButton` 应把前景微提至 `#FF8A84`（在 `18%` 底 `#502D2F` 上达 **`5.25:1`**，在 `13%` 底 `#462C2F` 上达 **`5.55:1`**）。
- **注 2（实心主 CTA）**：macOS 原生 `#007AFF` 底白字实算 `4.02:1`（接近大号加粗边界），自定义高对比按钮或自绘胶囊主按钮优先使用 `PrismContrastColor.accentBlue(.light)` `#005EC4`（`6.18:1`）或深色 `#0A66D6`（`5.41:1`），`13.5pt Semibold` 以上在浅深双色下均稳过 AA。

---

## §3 共享组件与令牌 API 蓝图（零 `@State`、零 `AnyView`）

### 3.1 拟新增至 `Sources/PrismKit/Shared/PrismDesignSystem.swift`

```swift
// SPDX-License-Identifier: MIT

import SwiftUI

// MARK: - Unified Button Scale Tokens

enum PrismButtonSize {
    case hero      // 36pt — 空态 Hero / 完成庆祝页
    case standard  // 28pt — 默认主尺度：顶栏 / 底栏 / Sheet / 设置行
    case compact   // 24pt — 高密度列表行 / 224pt 侧栏舱 / 工具链横幅 / <=368pt 浮窗

    var controlSize: ControlSize {
        switch self {
        case .hero: .large
        case .standard: .regular
        case .compact: .small
        }
    }

    var minHeight: CGFloat {
        switch self {
        case .hero: 36
        case .standard: 28
        case .compact: 24
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .hero: 13.5
        case .standard: 12.5
        case .compact: 12
        }
    }
}

enum PrismButtonRole {
    case primary    // 每个可见区域最多 1 个
    case secondary
    case destructive
}

struct PrismButtonModifier: ViewModifier {
    let size: PrismButtonSize
    let role: PrismButtonRole
    let tint: Color?

    func body(content: Content) -> some View {
        // 关键顺序：.nativeButtonHover() 必须置于 .controlSize(...) 之前，方能读取正确环境尺寸
        switch role {
        case .primary:
            content
                .font(.system(size: size.fontSize, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(tint ?? .accentColor)
                .nativeButtonHover()
                .controlSize(size.controlSize)
                .frame(minHeight: size.minHeight)
        case .secondary:
            content
                .font(.system(size: size.fontSize, weight: .medium))
                .buttonStyle(.bordered)
                .tint(tint)
                .nativeButtonHover()
                .controlSize(size.controlSize)
                .frame(minHeight: size.minHeight)
        case .destructive:
            content
                .font(.system(size: size.fontSize, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(tint ?? .red)
                .nativeButtonHover()
                .controlSize(size.controlSize)
                .frame(minHeight: size.minHeight)
        }
    }
}

extension View {
    func prismButton(
        _ size: PrismButtonSize = .standard,
        role: PrismButtonRole = .secondary,
        tint: Color? = nil
    ) -> some View {
        modifier(PrismButtonModifier(size: size, role: role, tint: tint))
    }
}

// MARK: - Unified Icon Button (30 / 28 / 24pt, Hover Pill Built-In)

enum PrismIconButtonSize {
    case toolbar  // 30×30pt (13.5pt icon)
    case row      // 28×28pt (13.0pt icon) — 默认
    case compact  // 24×24pt (12.0pt icon) — 严格底线

    var hitSize: CGFloat {
        switch self {
        case .toolbar: 30
        case .row: 28
        case .compact: 24
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .toolbar: 13.5
        case .row: 13
        case .compact: 12
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .toolbar: 8
        case .row: 7
        case .compact: 6
        }
    }
}

struct PrismIconButton: View {
    let symbol: String
    var size: PrismIconButtonSize = .row
    var hoverColor: Color? = nil
    var isActive = false
    var isCircle = false
    var isLoading = false
    var useGlass = false
    var glassTint: Color? = nil
    let helpText: String
    var accessibilityLabel: String? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                let isDark = colorScheme == .dark
                let activeFG: Color = isActive
                    ? .white
                    : (hovering ? (hoverColor ?? .primary) : .secondary)
                let hoverBG: Color = {
                    if isActive { return .accentColor }
                    guard hovering else { return .clear }
                    if let hoverColor {
                        return hoverColor.opacity(isDark ? 0.22 : 0.14)
                    }
                    return Color.primary.opacity(isDark ? 0.11 : 0.075)
                }()

                ZStack {
                    if isCircle {
                        Circle().fill(hoverBG)
                    } else {
                        RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                            .fill(hoverBG)
                    }
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: size.iconSize, weight: .medium))
                            .foregroundStyle(activeFG)
                    }
                }
                .frame(width: size.hitSize, height: size.hitSize)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1.0 : 0.42)
                .modifier(OptionalGlassCircleModifier(enabled: useGlass && isCircle, tint: glassTint))
            }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel ?? helpText)
    }
}

private struct OptionalGlassCircleModifier: ViewModifier {
    let enabled: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if enabled {
            if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
                content.glassEffect(makePrismGlass(tint: tint, interactive: true), in: Circle())
            } else {
                content.modifier(PrismGlassSurfaceModifier(shape: Circle(), tint: tint, interactive: true))
            }
        } else {
            content
        }
    }
}

// MARK: - Unified Interactive Chip Button (26 / 24pt, 0.75pt Border)

enum PrismChipSize {
    case regular  // minHeight 26pt — Skill/MCP 部署胶囊、筛选芯片
    case compact  // minHeight 24pt — 浮窗复制芯片、工具链可点击安装胶囊、VoiceHUD 动作胶囊

    var minHeight: CGFloat {
        switch self {
        case .regular: 26
        case .compact: 24
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular: 12
        case .compact: 11.5
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .regular: 11
        case .compact: 10.5
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: 10
        case .compact: 9
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .regular: 4.5
        case .compact: 4
        }
    }
}

struct PrismChipButton: View {
    let title: String
    var symbol: String? = nil
    var size: PrismChipSize = .regular
    var tint: Color = .secondary
    var textColor: Color? = nil
    var isSelected = false
    var isLoading = false
    var monospacedDigits = false
    var helpText: String? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isDark = colorScheme == .dark
        let baseFont: Font = .system(size: size.fontSize, weight: isSelected ? .semibold : .medium)

        Button(action: action) {
            HoverReader { hovering in
                let bgAlpha: Double = {
                    if isSelected { return isDark ? (hovering ? 0.28 : 0.22) : (hovering ? 0.18 : 0.13) }
                    return isDark ? (hovering ? 0.16 : 0.09) : (hovering ? 0.10 : 0.05)
                }()
                let borderAlpha: Double = {
                    if isSelected { return isDark ? 0.52 : 0.38 }
                    return isDark ? (hovering ? 0.28 : 0.15) : (hovering ? 0.22 : 0.12)
                }()
                let fg: Color = textColor ?? (isSelected ? tint : (hovering ? .primary : .secondary))

                HStack(spacing: 4.5) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                            .frame(width: 11, height: 11)
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: size.iconSize, weight: .semibold))
                            .frame(width: 11)
                    }
                    Text(title)
                        .font(monospacedDigits ? baseFont.monospacedDigit() : baseFont)
                        .lineLimit(1)
                }
                .foregroundStyle(fg)
                .padding(.horizontal, size.horizontalPadding)
                .padding(.vertical, size.verticalPadding)
                .frame(minHeight: size.minHeight)
                .background(Capsule().fill(tint.opacity(bgAlpha)))
                .overlay(
                    Capsule()
                        .strokeBorder(tint.opacity(borderAlpha), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule())
                .opacity(isEnabled ? 1.0 : 0.48)
            }
        }
        .buttonStyle(.plain)
        .help(helpText ?? "")
    }
}
```

> **`PrismSearchField` 同步微调点**：将其清空按钮 `xmark.circle.fill` 外层包覆 `.frame(width: 22, height: 22).contentShape(Rectangle())` + `HoverIconStyle()`（属 §2.B 内嵌清除豁免，图标字号升至 `12.5pt`）。

### 3.2 `Sources/PrismKit/App/UIComponents.swift` 向后兼容升级

- **`HoverIconStyle`**：新增可选参数 `var size: PrismIconButtonSize? = nil`、`var cornerRadius: CGFloat = 7`、`var showHoverBackdrop = true`；保留既有 `HoverIconStyle(color:)` 无参/单参调用兼容，同时补齐柔和圆角悬停底板与 `opacity 0.65` 按压态。
- **`HoverLinkStyle`**：在 `contentShape(Rectangle())` 前增加 `.padding(.vertical, 2)`，保证独立文字链接最小垂直热区达 `>= 22pt`。
- **注意**：`HoverIconStyle` 默认补 `showHoverBackdrop = true`，可让存量 120 处图标按钮在 Wave 1 立即获得统一悬停视觉信号，无需等待逐行重构才看到改善。

### 3.3 拟同步更新到 `DESIGN.md` 的 `Buttons` 与 `Chips / Pills` 章节文案（Stage 2 Wave 1 参考，Stage 1 严禁修改）

```markdown
### Buttons
- **Unified Scale (`PrismButtonSize`):**
  - **Hero (`.hero` / `.large`, 36pt min height):** Empty-state heroes and completion stages only.
  - **Standard (`.standard` / `.regular`, 28pt min height, default):** All `48pt` toolbars, `PrismActionBar` footers, sheets/dialogs, `SettingsRow` actions, `SettingsBanner` primary actions, and `ArchiveSoftwareStageCard` bars.
  - **Compact (`.compact` / `.small` + `minHeight: 24pt`):** Dense list row actions, `224pt` sidebar status pods, inline alert banners, and `<= 368pt` menu bar popovers.
  - **Hard Ban:** Interactive `Button`, `Menu`, and `Picker` controls NEVER use `.controlSize(.mini)` (reserved strictly for `ProgressView` spinners).
- **Icon Buttons (`PrismIconButtonSize`):** Always framed with explicit hitboxes and soft hover backdrops: **Toolbar** `30×30pt` (`28×28pt` circle allowed on glass popover headers), **Row** `28×28pt` (default), **Compact** `24×24pt` (strict floor; only search-field clear `22×22pt` and swatch/dot pickers `20–24pt` are exempt).
- **Modifier Order:** Always place `.nativeButtonHover()` before `.controlSize(...)`.

### Chips / Pills
- **Static Badges (`PrismBadgePill`, 18–20pt):** Borderless translucent capsule for read-only metadata and status.
- **Interactive Chips (`PrismChipButton`):** Always carries a `0.75pt` hairline border, `HoverReader` fill lift, and minimum height **`26pt` (`.regular`)** or **`24pt` (`.compact`)** so clickable pills are unmistakably distinct from static badges.
```

---

## §4 紧凑界面防拥挤、防溢出与豁免边界专项规范

放大按钮后最容易出现的风险是撑爆窄容器与多语言截断。以下逐一给出宽度预算与收敛规则：

| 紧凑容器 | 真实可用内宽 | 放大后元素宽度预算（zh-Hans / en） | 防溢出策略与豁免边界 |
| :--- | :---: | :--- | :--- |
| **`48pt` 主工作台顶栏**（AI / Download / Cleaner / Archive） | `>= 616pt`（`880 - 224 - 40`） | `28pt` Standard 按钮 + `30×30pt` 图标在 `48pt` 行内上下各留 `9–10pt` 呼吸空隙 | 单行顶栏文字按钮 `<= 2` 个（其余收进 `ellipsis.circle` 菜单）；禁止将 `.hero` (`36pt`) 放入顶栏 |
| **`AISidebarStatusPod`**（`224pt` 侧栏） | `178pt`（`224 - 24 - 22`） | `卸载全部`+`停止`（`~132pt`） / `Unload All`+`Stop`（`~148pt`）@ `.compact 24pt` | 双 `.compact` 按钮保留 `>= 30pt` 弹性余量，零换行；`查看日志`+`重试` 同理（`~138pt`） |
| **`DownloadSidebarEnginePod`**（`224pt` 侧栏） | `178pt` | 若保留 `限速 10 MB/s` + `暂停全部`（EN `Limit 10 MB/s` + `Pause All` ≈ `188pt` **超宽！**） | **强制简写**：限速激活态显示图标 `speedometer` + `10 MB/s`（省去「限速/Limit」前缀，`tooltip` 保留完整说明），总宽降至 `~148pt <= 178pt` |
| **高密度列表行**（`AIWorkbench` / `AppUpdate` / `Cleaner`） | `>= 580pt` | 右翼最多 `2` 个 `.compact 24pt` 文字按钮 + `1` 个 `.small` 开关 + `1–2` 个 `28×28pt` 图标（合计 `<= 210pt`） | 左翼标题 `>= 280pt` 截断优雅；超 2 个行内文字操作收进行尾 `Menu`；Skill/MCP 胶囊行本就包在横向 `ScrollView` 内，升 `26pt` 后仅每行增加 `+7pt` 高度 |
| **`AppUpdateView` 安装横幅** | `>= 580pt` | 失败态含 `重试`+`复制命令`+`查看日志`+`×` ≈ `270pt`（`.compact 24pt`） | 文案保留 `>= 300pt`（`lineLimit(2)`）；若窄窗 `< 620pt` 将「复制命令」降为图标或次级 `.hoverLink` |
| **`PerformancePopoverView`**（锁宽 `368pt`） | `344pt`（左右 `12pt`） | 顶栏 3 枚玻璃圆钮 `26→28pt`（`+6pt`）；悬停行 3 图标 `18×18 (s:3)=60pt` → `24×24 (s:2)=76pt`（`+16pt`） | **紧凑豁免**：头部圆钮允许 `28×28pt Circle`；行内图标锁 `.compact 24×24pt`（仅悬停显露）；`CopyPillButton` 升 `24pt` |
| **`StatusTrioPopoverView`**（锁宽 `348pt`） | `324pt`（左右 `12pt`） | 头部 2 枚圆钮 `26→28pt`（`+4pt`）；Wi-Fi 开关 `.mini→.small`（`+4pt` 宽）；静音图标 `22→24pt`；IPv4 复制芯片 `20→24pt` | **紧凑豁免**：维持 `348pt` 面板宽度不变；`metaChip` 静态速率/频段保持无描边 `19pt` 徽章 |
| **`Battery/ChargingQuickControlStrip`** | `300–324pt` | 4 段模式按钮（`系统/限充/航行/补满`）平均 `74pt` 宽，高 `21→24pt`；设置齿轮 `20→24pt` | 零水平溢出，仅卡片高度增加 `+4pt` |
| **`ClipboardPanel`**（`320–400pt`） | `>= 296pt` | 顶栏搜索 + 钉住 `28pt`（原 `26`）+ 计数 + 清除；筛选芯片 `24→26pt`；行操作 `24×24pt` | **两项豁免**：① 搜索框内清除 `×` `22×22pt`；② 备注 6 枚色点 `16→20pt` 命中区（`6×20 + 5×4 = 140pt <= 296pt`） |
| **`FileSearchPanel`**（`>= 600pt`） | `>= 560pt` | 筛选/动作芯片 `22→26pt`；行内图标 `18/22→24pt`；搜索框内清除 `22×22pt` | 维持键帽 `FileSearchKeyCap` 与静态徽章 `FileSearchBadgePill` 原尺寸不变 |
| **`TranslationPanel`**（`520pt`） | `488pt` | 底栏 2–3 个按钮（`翻译`+`复制`+`替换`）由 `.small` 升 **`.standard 28pt`**（总宽 `~230pt <= 488pt`） | 顶栏交换/钉住/关闭 `24/26→28×28pt`（`.row`）；语言下拉 Picker 升 `.regular`（`maxWidth: 120`） |
| **`VoiceHUDController`** | 动态 `184–420pt` | `VoiceHUDActionPill` `~22→24pt`（`.compact`）；`VoiceHUDCloseButton` `22→24pt` | 胶囊外总高控制在 `<= 42pt`，不增加悬浮视觉压迫感 |
| **`SyncFileToast`**（`340pt`） | `316pt` | 底部「接收并复制」「存到下载」升 `.compact 24pt`（已 `.small`）；下载进度条「取消」`.mini→.compact 24pt`；右上关闭 `20→24pt` | `316pt` 足够容纳，进度行百分比宽 `34pt` 不动 |
| **`CaptureToolbar`**（AppKit） | 自适应 | 主行已 `32pt`、次行已 `28pt` | **AppKit 原生豁免**：主/次工具按钮与 `22pt` 色块/`24pt` 笔触点保持不动；仅 `ScrollCaptureView` 关闭 `×` 由 `20→24pt` |

---

## §5 分波次落地计划（Wave 1 – Wave 4 逐文件改造矩阵）

### Wave 1：共享令牌、组件与设计文档基座（3 个文件）

| 文件路径 | 改造内容 |
| :--- | :--- |
| `Sources/PrismKit/Shared/PrismDesignSystem.swift` | 新增 `PrismButtonSize`、`PrismButtonRole`、`PrismButtonModifier`、`View.prismButton`、`PrismIconButtonSize`、`PrismIconButton`、`PrismChipSize`、`PrismChipButton`；`PrismSearchField` 清除按钮加 `22×22pt` 热区框架与 `HoverIconStyle` |
| `Sources/PrismKit/App/UIComponents.swift` | `HoverIconStyle` 升级柔和圆角悬停底板 + 可选 `size` 参数（默认兼容存量调用）；`HoverLinkStyle` 增加 `.padding(.vertical, 2)` 最小点击区 |
| `DESIGN.md` | 同步写入 §3.3 的 `Buttons` 与 `Chips / Pills` 规范章节 |

### Wave 2：重灾区 `AIWorkbench` & `AppUpdate`（14 个文件，一次性消灭 **55 处** `.mini` 交互按钮 + **7 处** `.mini` 开关）

| 文件路径 | `.mini` 按钮 / 开关 | `.small` 交互 | `HoverIcon` / `<=24` 方框 | 关键改造动作 |
| :--- | :---: | :---: | :---: | :--- |
| `AIWorkbench/AIWorkbenchDesignSystem.swift` | 4 / 0 | 5 | 0 / 0 | `AISidebarStatusPod` 4 处 `.mini` → `.compact 24pt`；`AITerminalLogSheet` 顶栏 3 按钮 → `.standard 28pt` |
| `AIWorkbench/AIWorkbenchView.swift` | 0 / 0 | 1 | 3 / 0 | 侧栏页脚日志/设置 `26×26` → `.toolbar 30×30pt` |
| `AIWorkbench/AIAgentsSettingsView.swift` | 3 / 0 | 19 | 2 / 1 | 行内 `Menu(软链/拷贝)`、`一键配置`、`路径` 全升 `.compact 24pt`；工具栏 3 按钮 → `.standard 28pt`（主 CTA 唯一）；删除垃圾桶 `22→28pt` |
| `AIWorkbench/AISkillsManagerView.swift` | 6 / 0 | 33 | 4 / 3 | `agentCapsule` 全量切 `PrismChipButton(.regular 26pt)`；行内「更新」「详情」「一键全配」升 `.compact 24pt`；底栏 `PrismActionBar` 升 `.standard 28pt`；垃圾桶 `22→28pt` |
| `AIWorkbench/AIMCPManagerView.swift` | 3 / 0 | 24 | 2 / 1 | `mcpAgentCapsulesRow` 切 `PrismChipButton(.regular 26pt)`；「测试探测」「编辑」「一键全配」升 `.compact 24pt`；垃圾桶 `22→28pt` |
| `AIWorkbench/AILanSyncViews.swift` | 7 / 0 | 31 | 1 / 1 | 6 处 `.mini` 按钮 + 1 处 `.mini` Picker 升 `.compact 24pt`；弹窗底部按钮升 `.standard 28pt` |
| `AIWorkbench/AIMemorySecondaryViews.swift` | 9 / 2 | 13 | 1 / 1 | 9 处 `.mini` 按钮 → `.compact 24pt`；2 处 `.mini` 开关 → `.small`；导出/交接包主操作升 `.standard 28pt` |
| `AIWorkbench/AIMemorySessionsView.swift` | 6 / 5 | 24 | 1 / 1 | 5 处 `.mini` 按钮 + 1 处 `.mini` Picker → `.compact 24pt`；5 处 `.mini` 开关 → `.small` |
| `AIWorkbench/AIModelExploreView.swift` | 8 / 0 | 10 | 1 / 1 | 5 处 `.mini` 按钮 + 3 处 `.mini` Menu → `.compact 24pt` |
| `AIWorkbench/AIModelHubView.swift` | 0 / 0 | 30 | 1 / 1 | 顶栏/底栏/Sheet 主次按钮升 `.standard 28pt`；行内操作保留 `.compact 24pt`；垃圾桶 `22→28pt` |
| `AIWorkbench/AIInstalledModelsView.swift` | 0 / 0 | 13 | 0 / 1 | 行内卸载/试聊保留 `.compact 24pt`；工具栏/弹窗按钮升 `.standard 28pt` |
| `AIWorkbench/AIQuickBenchmarkView.swift` | 1 / 0 | 1 | 0 / 0 | 「设为语音润色默认」`.mini` → `.compact 24pt` |
| `AppUpdate/AppUpdateView.swift` | 8 / 0 | 7 | 3 / 2 | 安装横幅 8 处 `.mini` → `.compact 24pt`；可点击 `toolchainChip` 切 `PrismChipButton(.compact 24pt)`（已安装维持 `PrismBadgePill`）；顶栏 `同步索引`/`刷新` 升 `.standard 28pt`；齿轮/关闭 `26/18→30/28pt` |
| `AppUpdate/AppUpdateSubViews.swift` | 0 / 0 | 25 | 15 / 11 | **消除底栏混排**（统一 `CleanerActionBar` 内按钮为 `.standard 28pt`）；补齐 4 处裸 `HoverIconStyle` 为 `28×28pt`；其余 `<=24pt` 图标升 `28×28pt` |

### Wave 3：主工作台与设置页（`Cleaner` / `Download` / `Archive` / `Settings`）

| 模块 | 文件范围 | 重点改造动作 |
| :--- | :--- | :--- |
| **`Cleaner`**（10 个视图文件） | `CleanerDesignSystem`、`CleanerCleanView`、`CleanerDevCacheView`、`CleanerChatAndLargeViews`、`CleanerToolsViews`、`CleanerUninstallView`、`CleanerSystemMaintenanceView`、`CleanerAnalyzeView`、`CleanerPathInspector`、`CleanerSmartScanView` | `CleanerSystemMaintenanceView:1263` `.mini` 归零；补齐 **5 处裸 `HoverIconStyle`**（`CleanerSystemMaintenanceView` 4 + `CleanerToolsViews` 1）至 `28×28pt`；`35` 处 `18–22pt` 行图标统一升 `28×28pt`；底栏 `CleanerActionBar`、`CleanerHeroStage`（保持 `.large`）、确认弹窗统一 `.standard 28pt`；`CleanerDeletionModeMenu` 升 `26pt` 带描边胶囊；`CleanerFloatingToast` 关闭 `×` `18→24pt` |
| **`Download`**（4 个视图文件） | `DownloadWorkbenchView`、`DownloadTaskInspectorView`、`NewDownloadSheet`、`DownloadDesignSystem` | 顶栏「新建下载」`.small→.standard 28pt`；侧栏引擎舱 3 处 `.mini` → `.compact 24pt`（限速激活态按 §4 简写 `10 MB/s`）；行内 2 处 `.mini` → `.compact 24pt`；`9` 处 `HoverIconStyle` `22→28pt`（页脚 `26→30pt`）；`NewDownloadSheet` 与 `DownloadDiagnosticLogSheet` 按钮升 `.standard 28pt` |
| **`Archive`**（2 个视图文件） | `ArchiveWorkbenchView`、`ArchiveSoftwareStageViews` | `ArchiveWorkbenchView:1441` 「立即保存」`.mini→.standard 28pt`；对齐 `ArchiveSoftwareStageViews` 的 `.regular 28pt` 基线（顶栏「在访达挂载打开」「卸载」与重压缩工具栏按钮全升 `.standard 28pt`）；可点击芯片统一 `26pt` |
| **`Settings`**（20 个含控件文件） | `SettingsDesignSystem`、`SettingsSearch`、`Pages/AICenterSettingsView`（2 处 `.mini`）、`ArchiveSettingsView`、`CleanerSettingsView`、`DownloadSettingsView`、`VoiceInputSettingsView`（3 处裸图标）、`DisplaySettingsView`（1 处裸图标）等其余 12 个 Page | `AICenterSettingsView:296/301` 2 处 `.mini` → `.compact 24pt`；补齐 **6 处裸 `HoverIconStyle`** 至 `28×28pt`；`SettingsBanner` 主按钮及 `SettingsRow`（`minHeight 42pt`）内独立右侧操作按钮由 `.small` 统一升 **`.standard 28pt`**；`Toggle(.switch).controlSize(.small)` 保持不变 |

### Wave 4：紧凑浮窗、面板与外壳（11 个模块）

| 模块（重点文件） | 重点改造动作与豁免说明 |
| :--- | :--- |
| **`Performance`**（`PerformancePopoverView` / `PerformanceSettings`） | 12 处 `PopoverHoverIconStyle` 统一替换/升级：`16×16`（`:2673`）、`18×18`（8 处）、`20×20`（2 处）全部升 **`.compact 24×24pt`**；顶部 3 枚玻璃圆钮 `26→28×28pt`；`CopyPillButton` 升 `PrismChipButton(.compact 24pt)`；`PerformanceSettings` 对齐 Wave 3 设置页 `.standard 28pt` |
| **`StatusTrio`**（`StatusTrioPopoverView`） | Wi-Fi 开关 `.mini→.small`（`:555`）；顶部 2 枚圆钮 `26→28×28pt`；静音/输入/展开图标 `22→24pt`；IPv4 复制芯片升 `PrismChipButton(.compact 24pt)`；静态速率/频段徽章保持原样 |
| **`Battery`**（`ChargingQuickControlStrip`） | 设置齿轮 `20→24×24pt`；4 段充电模式胶囊高 `21→24pt`（`minHeight: 24`） |
| **`Clipboard`**（`ClipboardPanel` / `ClipboardPhoneShare` / `ClipboardPreview` / `ClipboardImageLightbox`） | `ClipboardPhoneShare` 4 处 `.mini` → `.compact 24pt`；`ClipboardPanel` 钉住/返回 `26/24→28×28pt`、清除搜索 `×` `20→22×22pt`（豁免）、备注色点 `16→20×20pt`（豁免）、行动作与筛选芯片升 `24–26pt` |
| **`ClipboardSync`**（`ClipboardSyncSettingsView` / `SyncFileToast`） | `SyncFileToast` 进度取消 `.mini→.compact 24pt`、右上关闭 `20→24×24pt`；`ClipboardSyncSettingsView` 按钮升 `.standard 28pt` |
| **`FileSearch`**（`FileSearchPanel` / `FileSearchPanelControls` / `FileSearchOverflowStrip`） | 搜索框内清除 `×` `22×22pt`（豁免）；行内操作 `18/22→24×24pt`；过滤与动作芯片升 `24–26pt`；保留 `KeyCap` 与 `BadgePill` |
| **`Translation`**（`TranslationPanel` / `QuickTranslationRow`） | `520pt` 面板底栏操作按钮 `.small→.standard 28pt`；语言下拉 Picker 升 `.regular`；交换/钉住/关闭 `24/26→28×28pt` |
| **`VoiceInput`**（`VoiceHUDController`） | `VoiceHUDActionPill` 升 `24pt` 高（`.compact`）；`VoiceHUDCloseButton` `22→24×24pt`；整体胶囊外高 `<= 42pt` |
| **`Capture`**（`CaptureToolbar` / `ScrollCaptureView`） | `CaptureToolbar` AppKit 主 `32pt`/次 `28pt`/色块 `22pt`/笔触 `24pt` **豁免保留**；`ScrollCaptureView` 关闭 `×` `20→24×24pt` |
| **`Recording`**（`AreaRecorder`） | 主控 `30×30pt` 已合规，仅核验无遗漏 |
| **`App`**（`UpdateWindow` / `PermissionGuide`） | `UpdateWindow` 4 处主/次按钮显式统一 `.standard 28pt`；`PermissionGuide` 关闭 `×` `18→24×24pt` |

---

## §6 Stage 2 验收清单与自动化静态扫描守卫

### 6.1 自动化只读扫描守卫脚本（全部归零后方可合并）

```bash
python3 - <<'PY'
import os, re

root = "/Users/ive4/Projects/PrismKit/Sources/PrismKit"
errs = []

for dp, _, fns in os.walk(root):
    for fn in sorted(fns):
        if not fn.endswith(".swift"): continue
        fp = os.path.join(dp, fn)
        rel = os.path.relpath(fp, root)
        lines = open(fp, encoding="utf-8").readlines()
        for i, line in enumerate(lines, 1):
            s = line.strip()
            # 1. 代码级 @State / AnyView 禁令（排除注释）
            if not s.startswith("//") and re.search(r"@State\b(?!Object)", s):
                errs.append(f"[@State] {rel}:{i}: {s}")
            if not s.startswith("//") and re.search(r"\bAnyView\b", s):
                errs.append(f"[AnyView] {rel}:{i}: {s}")
            # 2. 非 ProgressView 的 .controlSize(.mini) 归零
            if ".controlSize(.mini)" in line and "ProgressView" not in line:
                prev = "".join(lines[max(0, i-12):i])
                if not re.search(r"\bProgressView\b", prev.split("\n")[-6] if False else prev[-220:]):
                    errs.append(f"[.mini non-progress] {rel}:{i}: {s}")
            # 3. 裸 HoverIconStyle 归零（前 14 行必须含 frame 或 size:）
            if re.search(r"\.buttonStyle\(HoverIconStyle\(", line):
                prev = "".join(lines[max(0, i-14):i])
                if ".frame(" not in prev and "size:" not in line:
                    errs.append(f"[bare HoverIconStyle] {rel}:{i}: {s}")
            # 4. 同链 .controlSize(...) 先于 .nativeButtonHover() 归零
            if ".nativeButtonHover()" in line:
                cur = i - 2
                while cur >= 0 and lines[cur].strip().startswith("."):
                    if ".controlSize(" in lines[cur]:
                        errs.append(f"[hover order] {rel}:{cur+1}->{i}")
                        break
                    cur -= 1
            # 5. Liquid Glass 必须含 ScreenshotRenderMode.shouldUseLiquidGlass 守卫
            if ".glassEffect(" in line and not s.startswith("//"):
                ctx = "".join(lines[max(0, i-10):i+1])
                if "ScreenshotRenderMode.shouldUseLiquidGlass" not in ctx and "makePrismGlass" not in ctx:
                    errs.append(f"[unguarded glassEffect] {rel}:{i}: {s}")

print(f"Total violations: {len(errs)}")
for e in errs[:50]:
    print(" ", e)
raise SystemExit(1 if errs else 0)
PY
```

### 6.2 窄窗 / 深浅色 / 双语人工走查清单

- [ ] **主工作台最小窗口无截断/溢出**：`AIWorkbench`（`880×560`）、`DownloadWorkbench`（`880×560`）、`CleanerWindow`（`840×560`）、`ArchiveWorkbench`（`880×560`）、`Settings`（`740×520`）。
- [ ] **紧凑浮窗宽度零膨胀**：`PerformancePopover`（`368pt`）、`StatusTrioPopover`（`348pt`）、`ClipboardPanel`（`320pt` 最小宽）、`TranslationPanel`（`520pt`）、`SyncFileToast`（`340pt`）、`VoiceHUD`（外高 `<= 42pt`）。
- [ ] **侧栏状态舱双语实测**：`zh-Hans` 与 `en` 下 `AISidebarStatusPod` 与 `DownloadSidebarEnginePod`（含开启限速态）无换行、无裁切。
- [ ] **单区单主 CTA 与胶囊区分度**：每个顶栏、底栏、Sheet 最多 1 个实心 `.borderedProminent`；交互胶囊均具 `0.75pt` 细描边与悬停底板，一眼区别于静态 `PrismBadgePill`。
- [ ] **深浅色对比度与高对比度模式**：Light / Dark 双态下文字与图标均 `>= 4.5:1`（重点复核深色危险态胶囊微调与 macOS 26+ Liquid Glass / macOS 14–15 `.ultraThinMaterial` 回退）。
- [ ] **编译验证**：Xcode Command Line Tools 下 `swift build` 与现有 UI 测试通过，零新增警告。
