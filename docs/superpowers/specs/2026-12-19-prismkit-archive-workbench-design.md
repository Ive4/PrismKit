# PrismKit BetterZip 风格压缩工作台设计文档

日期：2026-12-19  
状态：已确认（Approved）

---

## 1. 背景与目标（Intent & Why）

在 PrismKit 现有的菜单栏工具箱中补充一套**原生 BetterZip 风格的压缩与解压工作台**，底层统一由官方 7-Zip（`7zz`）引擎驱动，让用户在日常处理压缩包时无需离开 PrismKit 或额外购买第三方解压软件：

- **直接浏览与局部处理**：打开压缩包即可浏览完整目录树、搜索包内文件、空格 Quick Look 预览单文件、拖出单个文件或勾选局部解压，而不必把整个压缩包解压出来。
- **高效修改与打包**：支持向现有压缩包增删改文件、选择不同压缩格式/压缩等级/AES-256 加密/分卷大小，并保存一键复用的压缩与解压预设。
- **无缝衔接 macOS 与 PrismKit 生态**：支持访达「打开方式 / 双击默认打开」、访达右键服务、菜单栏入口、全局快捷键以及「连按两下 Ctrl」文件搜索动作。

### 目标（Goals）
1. 提供多标签、三栏布局的 BetterZip 风格独立工作台窗口（参考 `CleanerWindowController`）。
2. 基于官方独立 `7zz` 命令行二进制实现 `7z`、`zip`、`rar`、`tar`、`gz`、`tgz`、`bz2`、`xz`、`txz`、`zst`、`iso`、`cab` 等主流格式读取，以及 `7z`、`zip`、`tar`、`gz`/`tgz`、`bz2`、`xz`、`wim` 等格式的创建与修改（注：官方 7-Zip 仅支持读取/解压 RAR，不支持创建 RAR）。
3. 沿用 `MoleCLIBridge` 的按需外部引擎机制：优先检测本机已有的 `7zz`/`7z`，缺失时支持在工作台或设置页一键从官方发布源下载并校验安装，不向 MIT 主仓库引入非 MIT 源码。
4. 完整支持中英文双语本地化（通过 `scripts/check-l10n.py`）、配置持久化与 JSON 迁移备份（`ConfigBackup`）。

### 非目标（Non-Goals）
- 不把 7-Zip / p7zip 的 C/C++ 源码直接编译进 SwiftPM 目标，也不自行实现压缩算法解析器。
- 不实现云盘挂载、远程 FTP/SFTP 压缩包直连或自定义十六进制二进制编辑器。
- 不在初次版本实现 Finder Sync Extension（系统扩展需要额外签名与沙盒容器权限，首版改用 `CFBundleDocumentTypes` + `NSServices` + 文件搜索动作实现系统级联动，零额外权限摩擦）。

### 反目标（Anti-Goals）
- **绝不因调用交互式 CLI 密码提示而挂死后台进程**：必须始终以非交互参数调用 `7zz`，由 PrismKit UI 主动弹窗采集密码再传参执行。
- **绝不在主仓库或构建产物中静默破坏 MIT 许可证边界**：`7zz` 始终作为外部独立进程调用，仅由用户按需部署或指定本机路径。
- **绝不把耗时 I/O 或包内目录树解析放在主线程**：大压缩包列表解析、进度流读取与临时预览解压全部在异步队列执行。

---

## 2. 约束与项目规范（Constraints）

- **构建环境**：SwiftPM `swift-tools-version:6.0`，`swiftLanguageModes: [.v5]`，最低系统版本 `macOS 14.0`，仅依赖 Xcode Command Line Tools（无 SwiftUI 宏插件，SwiftUI 视图严禁使用 `@State`，统一使用 `@StateObject`、`@ObservedObject`、`Binding`）。
- **源码与本地化**：所有新增 `.swift` 文件首行保留 `// SPDX-License-Identifier: MIT`；界面中文字符串必须包裹 `L("...")` 并在 `Resources/en.lproj/Localizable.strings` 同步补齐英文译文，通过 `scripts/check-l10n.py`。
- **菜单栏应用形态**：`Info.plist` 中 `LSUIElement = true`，窗口管理通过 `WindowPlacement.place` 定位到鼠标所在屏幕并调用 `Foreground.bring(window)` 激活。
- **数据安全**：严格校验压缩包内路径（防止 Zip Slip 目录穿越），临时预览缓存隔离在独立缓存目录并在关闭标签及应用退出时自动清理。

---

## 3. 备选方案与取舍（Approaches）

| 方案 | 核心思路 | 优点 | 代价与放弃/采用结论 |
|---|---|---|---|
| **方案一（已选定）** | **单工作台多标签 + 按需拉取官方通用 `7zz` 引擎** | 安装包不膨胀；主仓库保持纯粹 MIT；多标签在 `LSUIElement` 菜单栏应用下集中管理多个压缩包更顺手；与 `Cleaner` 模块架构一致 | 首次使用且本机无 `7zz` 时需几秒联网拉取一次 |
| 方案二 | 每包一个独立窗口 + `build-app.sh` 打包内置 `7zz` | 完全离线开箱即用 | DMG 体积增加约 1.5–2 MB；`THIRD_PARTY_NOTICES.md` 需随包携带外部二进制许可；菜单栏应用开多窗切换较散 |
| 方案三 | 原生 `libcompression` 处理 ZIP + `7zz` 处理其余格式 | 看似少依赖 | 两套引擎在 AES-256 加密、分卷、进度回调和文件名编码上行为割裂，维护复杂度翻倍，已淘汰 |

---

## 4. 架构与模块设计

在 `Sources/PrismKit/` 下新增 `Archive/` 模块，并与 `App/`、`Settings/`、`FileSearch/`、`Shared/` 对接：

```text
Sources/PrismKit/Archive/
├── ArchiveEngineBridge.swift     # 7zz 探测、按需下载校验、Process 运行器、-slt 与 -bsp1 解析
├── ArchiveModels.swift           # 条目模型、虚拟目录树、预设、任务状态与错误定义
├── ArchiveController.swift       # 多标签状态机、任务队列、临时预览解压缓存、拖拽导入导出
├── ArchiveWindowController.swift # 独立工作台 NSWindow（快捷键、拖放、多屏定位、关闭清理）
└── ArchiveWorkbenchView.swift    # BetterZip 风格三栏多标签 UI（预设栏 / 目录树 / 检查器 / 队列）
```

### 4.1 引擎管理与进程通信（`ArchiveEngineBridge.swift`）

1. **引擎探测优先级**：
   - 用户在设置中指定的自定义路径（`ArchiveConfig.customEnginePath`）
   - PrismKit 托管目录：`~/Library/Application Support/PrismKit/bin/7zz`
   - 常见本机路径：`~/.local/bin/7zz`、`/opt/homebrew/bin/7zz`、`/opt/homebrew/bin/7z`、`/usr/local/bin/7zz`、`/usr/local/bin/7z` 及 `PATH` 查找
   - 通过执行 `7zz i` / 帮助头解析版本号并缓存 `ArchiveEngineAvailability`（`.available(path, version, source)` / `.notFound`）。

2. **按需自动安装**：
   - 请求 GitHub Releases API（`https://api.github.com/repos/ip7z/7zip/releases/latest`）获取最新 macOS 资产（优先匹配 `*-mac.tar.xz` 通用包，Intel 机器回退匹配 `*-mac-x64.tar.xz`；若 GitHub 资产返回 `digest` 字段则校验 SHA-256）。
   - 下载到临时目录后，使用 macOS 原生自带的 `/usr/bin/tar`（`bsdtar` 内建 `liblzma`，无需额外解压工具）解出 `7zz` 二进制，写入 `~/Library/Application Support/PrismKit/bin/7zz` 并赋予 `0755` 权限（`chmod +x`），清除隔离属性后立即重探可用性。

3. **命令执行与解析协议**：
   - **列目录与复合格式透明展开（工程约定）**：
     - 普通多文件格式（`7z`、`zip`、`rar`、`tar`、`iso`、`cab`、`wim`）：执行 `7zz l -slt -sccUTF-8 -y <archive>` 输出结构化键值对（`Path`、`Size`、`Packed Size`、`Modified`、`Attributes`、`Encrypted`、`CRC`、`Method`、`Folder`），在后台构建树形节点。
     - **复合格式（`.tgz` / `.tar.gz` / `.txz` / `.tar.xz` / `.tbz2` / `.tar.bz2` / `.tzst` / `.tar.zst`）**：`7zz l -slt` 单次列目录只能看到外层 `.tar`，因此引擎层自动以双段管道 `7zz x -so <archive> | 7zz l -si -ttar -slt -sccUTF-8` 透明解出内层目录树；预览或局部提取内层单文件时，先流式解包或按需缓存临时 `.tar` 到 `ArchivePreview/<tabID>/` 再精确提取目标条目，用户感知不到套娃层。
     - 若开启头部加密或条目加密导致失败，识别 stderr 中的密码错误特征（如 `Wrong password`、`Can't open encrypted archive`、`Enter password`），不阻塞 stdin（显式传 `-p` 空或无密码首探），而是抛出 `.passwordRequired` / `.wrongPassword` 交由 UI 弹窗输入密码后重试。
   - **解压 / 测试 / 增删改 / 新建（`-bsp1 -y`）**：
     - 解压：`7zz x`（保留目录）或 `7zz e`（平铺，按需支持），带 `-o<targetDir>`，局部解压通过 `@filelist.txt`（UTF-8 临时列表文件）传精确路径，避免命令行参数长度超限或特殊字符转义问题。
     - 创建/更新/提交：`7zz a`（压缩等级 `-mx0/1/3/5/7/9`、加密 `-mhe=on`（7z 格式）+ `-p<pwd>`、加密方式 `-mem=AES256`（zip 格式）、分卷 `-v<size>`）、`7zz d`（删除条目）、`7zz rn`（重命名条目）。对仅调整密码/分卷/格式或复合 `.tar.*` 的保存提交，走「安全临时目录全量重建并原子替换原文件（或另存为）」管线，保证中途失败或取消时不损坏原压缩包。
     - 测试完整性：`7zz t`。
     - 进度解析：通过 `Pipe` 实时读取 stdout 中的 `-bsp1` 百分比（如 `42%`）和当前文件名，节流刷新到主线程任务进度条；支持用户随时点击取消并向子进程发送 `SIGTERM`（超时补 `SIGKILL`）。
   - **路径安全防护（Zip Slip & 命令注入）**：
     - 所有包内条目路径在入树和解压/预览前均做规范化检查，拦截绝对路径或含 `..` 逃逸路径；所有外部路径参数一律经 `Process.arguments` 数组传参（绝不经由 shell 字符串拼接）。

### 4.2 数据模型与核心交互（`ArchiveModels.swift` & `ArchiveController.swift`）

1. **多标签工作台状态与草稿暂存（`ArchiveTabSession`）**：
   - 支持同时打开多个标签页（既可打开现有压缩包，也可点 `+` 新建空白压缩任务草稿）。
   - **非破坏式草稿编辑模型（已确认）**：打开已有压缩包后，用户的拖入添加、删除条目、重命名、新建虚拟目录以及右侧参数调整（格式、压缩等级、分卷、密码、隐藏文件过滤）均先记录在内存中的虚拟覆盖层（`pendingAdditions`、`pendingDeletions`、`pendingRenames`、`pendingFolders` 及参数快照），原压缩包在磁盘上保持只读安全；标签页与工具栏显示未保存标记，只有按下 **`⌘S` 保存**（原子更新原包，若参数或格式变更则走重建替换）或 **`⇧⌘S` 另存为** 时才真正落盘。关闭存在未保存改动的标签或窗口时弹出确认提示（保存 / 放弃改动 / 取消）。
   - 每个标签维护：源压缩包 URL（新建时为 `nil`）、已验证的会话密码（仅驻留内存，不落盘）、当前浏览目录栈（面包屑导航）、目录树基准节点与草稿合并视图、搜索关键词、当前选中条目、排序字段及脏状态标记。
   - **格式能力矩阵（工程约定）**：
     - **可直接读写更新（`7z`、`zip`、`tar`）**：支持草稿增删改并直接按 `⌘S` 原地更新（未改格式/密码/分卷时走增量 `d`/`rn`/`a`；改了打包参数时走重建替换）。
     - **复合格式（`.tgz` / `.tar.gz` / `.txz` / `.tar.xz` / `.tbz2` / `.tar.bz2` / `.tzst` / `.tar.zst`）**：支持透明展开浏览与局部预览/解压；若用户在工作台内修改条目，`⌘S` 提交时自动走「解包合并草稿后重新打包」管线，并在工具栏提示耗时可能略长。
     - **单流压缩格式（`.gz` / `.bz2` / `.xz` / `.zst`）**：仅支持单个文件压缩与解压；打开后目录树展示该单一文件并支持预览与解压，禁用包内多文件/新建目录操作（新建打包时若选此类格式且拖入多个文件，自动提示或包装为 `.tar.*`）。
     - **只读与受限格式（`.rar`、`.iso`、`.cab`；`.wim`）**：`rar` / `iso` / `cab` 为只读浏览、预览、校验与解压（禁用增删改按钮，支持「提取后另存为 7z/ZIP」）；`wim` 支持读取、全量/局部解压与新建归档，禁用包内删改。

2. **Quick Look 预览与拖出单文件**：
   - 选中包内文件按 `Space`（或点击「预览」按钮）时，按单文件路径快速解压到 `~/Library/Caches/PrismKit/ArchivePreview/<tabID>/`（命中同 CRC/路径缓存直接复用），随后调用原生 `QLPreviewPanel` 展示预览。
   - 支持从目录树直接把选中文件/目录拖出到访达或桌面（触发局部提取到临时目录或直接提取至目标目录）。
   - 标签关闭或应用退出时自动清理对应临时预览目录。

3. **BetterZip 风格预设系统（`ArchivePreset`）**：
   - **解压预设**（内置默认 + 用户可增删改）：
     - 解压到当前压缩包所在目录（自动避让同名冲突：智能判断单根目录与多根目录，多根时自动建同名文件夹）
     - 解压到桌面 / 下载 / 每次询问目录
     - 解压后自动删除原压缩包（移入废纸篓，可选开关）并自动在访达中选中结果
   - **压缩预设**（内置默认 + 用户可增删改）：
     - 标准 ZIP（通用分享，兼容 Windows/macOS）
     - 7z 高压缩比（LZMA2 极限压缩）
     - 7z 加密归档（AES-256 + 隐藏文件名 `-mhe=on`）
     - 分卷归档（可设 `100m` / `500m` / `1g` / `2g` 等常见规格）
     - 可选过滤规则（自动排除 `.DS_Store`、`__MACOSX`、`._*`）

4. **并行任务队列（`ArchiveTaskQueue`）**：
   - 窗口底部常驻折叠/可展开任务队列条，支持查看多个进行中/已完成/失败任务的进度、速率估算、耗时、取消与「在访达中显示」。

### 4.3 工作台界面（`ArchiveWindowController.swift` & `ArchiveWorkbenchView.swift`）

1. **窗口形态与三栏布局**：
   - 工具栏：多标签页切换条、`+` 新建空白压缩包、`打开…`、包内搜索框、主操作按钮（解压、添加文件、删除、重命名、测试完整性、保存/重新打包）。
   - 左栏（可收起，默认约 200pt）：快捷「解压预设」与「压缩预设」列表，点击或把文件拖到预设卡片上直接按预设执行。
   - 中栏（主区域）：空状态时为清晰的拖放欢迎区（支持拖入压缩包打开，或拖入普通文件/文件夹直接进入新建压缩配置）；打开压缩包后展示可折叠目录树或当前目录面包屑视图（名称、原始大小、压缩后大小、修改时间、加密锁标志）。
   - 右栏（检查器，可收起，默认约 240pt）：选中条目详情或当前压缩包配置（格式、压缩等级、分卷大小、加密开关与密码设置、排除系统隐藏文件开关）。
   - 底部状态栏 / 任务队列抽屉：当前条目统计与异步队列进度。

2. **窗口快捷键**（参考 `CleanerWindowController` 的局部按键监听）：
   - `Space`：Quick Look 预览选中包内文件
   - `⌘O`：打开压缩包；`⌘N`：新建压缩任务标签；`⌘S` / `⇧⌘S`：保存草稿改动 / 另存为；`⌘W`：关闭当前标签（未保存时弹窗确认；最后一个标签时关闭窗口）
   - `⌘F`：聚焦包内文件搜索框
   - `⌘E` / `⇧⌘E`：按默认预设直接解压 / 选择目录解压
   - `Delete` / `⌘⌫`：从可写压缩包草稿中移除选中条目（未落盘前可随时撤销或放弃改动）

### 4.4 系统入口与 PrismKit 模块联动

1. **文件关联与右键服务**：
   - `Resources/Info.plist`：
     - 新增 `CFBundleDocumentTypes` 声明支持 `.7z`、`.zip`、`.rar`、`.tar`、`.gz`、`.tgz`、`.bz2`、`.xz`、`.txz`、`.zst`、`.iso`、`.cab`（支持在访达「打开方式」中选择 PrismKit，或被用户设为默认打开程序）。
     - 新增 `NSServices` 项：「使用 PrismKit 压缩」「使用 PrismKit 解压到当前文件夹」「在 PrismKit 压缩工作台中打开」，支持文件和文件夹选择。
   - `AppDelegate.swift`：
     - 实现 `application(_:open:)`：当用户双击关联压缩包或从访达「打开方式」传入 URL 时，判断是压缩包则直接打开工作台新标签加载；若是普通文件/文件夹则打开新建压缩标签并自动预填待压缩条目。
     - 注册 `servicesProvider` 处理 `NSServices` 回调（**工程约定**）：
       - 「使用 PrismKit 压缩」：使用设置中配置的默认压缩预设（默认「标准 ZIP」）；选中多个文件/文件夹时自动合并打包为单个压缩包（单选沿用原名，多选以父目录名或 `归档` 命名），目标文件重名时自动追加序号 `(2)`，后台静默执行。
       - 「使用 PrismKit 解压到当前文件夹」：按默认解压预设（智能判断单根/多根目录，重名自动编号）后台静默解压。
       - 两项静默操作均通过 `EnhancementHUD` 或系统通知反馈进度与结果，不抢占窗口焦点；「在 PrismKit 压缩工作台中打开」则激活工作台加载。

2. **菜单栏、设置页与全局快捷键**：
   - `StatusMenu.swift`：在效率工具分组中加入「压缩与解压…」（打开工作台）。
   - `SettingsNavigation.swift` & `SettingsSearch.swift`：在 `.efficiency` 分组新增 `.archive`（「压缩与解压」）设置页。
   - `Settings/Pages/ArchiveSettingsView.swift`：提供功能总开关、打开工作台按钮、全局快捷键录制（`SettingsShortcutRow`）、`7zz` 引擎状态检测/一键安装/自定义路径选择、默认压缩预设（`defaultCompressPresetID`）与默认解压位置/过滤规则配置、压缩/解压预设管理，以及引导设为默认解压应用说明。
   - `Config.swift` & `ConfigBackup.swift`：新增 `ArchiveConfig`（含 `CodingKeys` 防御性解码与版本迁移备份）。

3. **文件搜索（`FileSearch`）联动**：
   - `SystemQuickAction.swift` 新增 `openArchiveWorkbench`（「打开压缩工作台」）。
   - 文件搜索结果操作菜单中（参考 `FileSearchAppLaunchers`），针对文件夹或普通文件提供「使用 PrismKit 压缩…」，针对已知压缩包扩展名提供「在 PrismKit 中浏览 / 解压」。

---

## 5. 测试与验证计划

1. **单元测试（`Tests/PrismKitTests/ArchiveTests.swift`）**：
   - `-slt` 结构化输出解析测试（含普通文件、目录、中文/空格路径、加密标识、缺省字段边界）。
   - 虚拟目录树构建与 Zip Slip（`../`、绝对路径）安全过滤测试。
   - `-bsp1` 进度输出解析与密码错误特征识别测试。
   - `ArchiveConfig` 编码/解码默认值与预设管理测试。
   - 若本机存在 `7zz` 时的端到端压缩/列表/AES-256 加密/局部解压集成测试（无 `7zz` 时自动 `XCTSkip` 真实 CLI 集成用例，保持 CI 稳定）。
2. **全项构建与门禁**：
   - `swift build`
   - `scripts/test.sh --filter ArchiveTests`
   - `scripts/check-l10n.py`
   - `scripts/build-app.sh --install` 替换并启动 `/Applications/PrismKit.app` 后进行真机冒烟验证（打开工作台、拉取/探测 `7zz`、拖入文件压缩、预览加密包内文件并局部解压、访达服务菜单测试）。

---

## 6. 留给实施阶段的细节决策（Left to Builder）

- 具体的 SwiftUI 卡片间距、配色令牌与图标 SF Symbol 选型（对齐 `SettingsDesignSystem` 与 `CleanerDesignSystem`）。
- 列表大数量条目时的虚拟滚动/懒展开具体阈值（如超过一定条目数采用按当前目录层级懒加载或 `NSOutlineView` 宿主视图）。
- GitHub API 镜像或超时重试细节，以及下载进度 UI 文案微调。
