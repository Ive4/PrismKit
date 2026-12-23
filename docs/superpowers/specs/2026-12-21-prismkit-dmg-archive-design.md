# PrismKit DMG 磁盘镜像、软件包智能分流与四向拖拽设计规格

- **状态**：已确认（Approved）
- **日期**：2026-12-21
- **适用仓库**：`/Users/ive4/Projects/PrismKit`
- **关联模块**：`Sources/PrismKit/Archive/`、`Sources/PrismKitFinderSync/`、`Sources/PrismKit/Settings/Pages/ArchiveSettingsView.swift`、`Sources/PrismKit/App/AppDelegate.swift`

---

## 一、目标、反目标与已确认偏好

### 核心目标
1. **原生 DMG 磁盘镜像支持**：使用 macOS 系统自带 `hdiutil` 在后台静音只读挂载 `.dmg`（不污染桌面与访达侧栏），支持识别镜像内的 `.app` 应用、`.pkg` 安装器、`Applications` 替身与普通文档，并提供安装、试运行、提取、在访达中挂载打开与弹出清理。
2. **软件包智能分流**：不再把所有文件一刀切当做「解压」。对 `.app` / `.pkg` 等整体软件与办公/开发容器永久排除出解压流；对顶层包含 `.app` / `.pkg` 的压缩包（如 `.zip` / `.7z` / `.tar.*`）提供软件模式安装卡片。
3. **四向原生拖拽**：打通窗内拖拽安装（`.app` -> `/Applications`）、多选拖出到访达/桌面/任意目录（原生 `NSFilePromiseProvider`）、拖入工作台智能分流，以及可编辑压缩包内的拖拽移动整理。
4. **可控的默认关联**：将默认关联拆分为「常规压缩包（默认勾选）」与「磁盘镜像（DMG/ISO，独立可选开关）」，避免一次性抢占用户不希望接管的文件类型。

### 已确认的用户默认偏好
- **双击 `.dmg` 默认行为**：启用磁盘镜像关联后，默认进入 **PrismKit 智能工作台**（`dmgOpenBehavior = .smartWorkbench`），设置页支持切换为 `系统原生挂载`（`.systemMount`）或 `仅右键菜单使用`（`.contextMenuOnly`）。
- **工作台内双击 `.app`**：弹出简洁动作菜单（`安装到应用程序` / `直接试运行` / `仅提取到…` / `查看应用信息与签名` / `显示包内容`），避免误钻入 `Contents/` 目录。
- **分期范围**：
  - **Phase 1（本期实现）**：原生 DMG 静音挂载 + `.app` / `.pkg` 智能识别与安装/试运行/提取/访达挂载打开 + 含 `.app` 的压缩包软件提示卡片 + 四向原生拖拽 + 分组默认关联与永久排除名单。
  - **Phase 2（后续按需）**：打包创建新 `.dmg` 镜像（`hdiutil create`）。

### 严格反目标（Non-Goals）
- 禁止用 `7zz` 解压 `.dmg` 镜像（APFS 分区文件无意义且极易破坏 `.app` 软链接与签名）。
- 禁止将 `.app`、`.pkg`、`.mpkg`、`.ipa`、`.xip`、`.docx`、`.xlsx`、`.pptx`、`.epub`、`.jar`、`.apk`、`.vsix` 关联为默认压缩包或提供「解压」菜单。
- 禁止静默剥离 macOS Gatekeeper 的 `com.apple.quarantine` 隔离属性。
- 禁止在标签页关闭、删除原 DMG 或退出 PrismKit 后残留孤立的挂载卷或临时挂载目录。

---

## 二、四级文件分流与永久排除规则

| 层级 | 文件类型 | 处理路径 | 默认双击/右键行为 |
| :--- | :--- | :--- | :--- |
| **1. 常规压缩包** | `zip`, `7z`, `rar`, `tar`, `tar.gz`/`tgz`, `tar.xz`/`txz`, `tar.bz2`/`tbz`/`tbz2`, `tar.zst`/`tzst`, `gz`, `bz2`, `xz`, `zst`, `cab`, `wim`（顶层非 `.app`/`.pkg`） | 现有 BetterZip 工作台（`7zz`） | 正常浏览、编辑、智能解压 |
| **2. DMG 磁盘镜像** | `dmg` | 原生 `hdiutil` 后台静音只读挂载 + 智能软件工作台 | 按 `dmgOpenBehavior` 决定；右键显示「用 PrismKit 预览 / 安装镜像」与「使用 PrismKit 压缩」，**绝不显示「解压到当前目录」** |
| **3. 含软件压缩包** | 常规压缩包中顶层主要为 `.app` 或 `.pkg` | 工作台展示顶部「软件拖拽安装卡片」 | 若 `appArchiveBehavior == .promptInstall`，右键静默解压/拖到解压预设时改为打开工作台引导安装，避免直接乱撒文件 |
| **4. 永久排除容器** | `app`, `pkg`, `mpkg`, `ipa`, `xip`, `docx`, `xlsx`, `pptx`, `epub`, `jar`, `apk`, `vsix` | `ArchiveFormat.excludedSoftwareAndContainerExtensions` | 不接管双击；访达右键仅保留「使用 PrismKit 压缩」，**不显示「解压」或「在工作台中打开」** |

---

## 三、核心服务与生命周期设计

### 3.1 `ArchiveDMGService.swift`（原生 DMG 静音挂载管理）
- **预检**：挂载前执行 `/usr/bin/hdiutil imageinfo -plist <dmgPath>`，解析是否加密（`Format` / `Encrypted`）以及是否包含许可协议（SLA/EULA）。
  - 加密镜像：复用工作台已有密码弹窗，通过 stdin 配合 `-stdinpass` 传递密码（**严禁将密码拼入命令行参数**）。
  - 含 SLA/EULA 协议：提取协议正文弹窗请求用户确认，确认后再通过 stdin 传入 `Y\n`。
- **静音只读挂载**：使用临时随机目录 `<tmp>/PrismKit-DMG/<tabID>` 执行：
  `/usr/bin/hdiutil attach <dmgPath> -nobrowse -readonly -noautoopen -noverify -mountrandom <baseDir> -plist`
  解析返回的 `system-entities` 提取所有挂载点（`mount-point`）与设备节点（`dev-entry`）。
- **生命周期清理**：
  - 按 `tabID` 与标准化 `dmgURL` 记录活跃挂载句柄（避免同一 DMG 被重复挂载）。
  - 在关闭标签页、用户点击「卸载」、将原 DMG 移入废纸篓前，调用 `/usr/bin/hdiutil detach <mountPoint>`（失败时重试 `-force`）并清理空目录。
  - 在 `AppDelegate.applicationWillTerminate` 中同步卸载全部残留挂载点（复用 `ArchiveController.isInstantiated` 守卫避免未初始化时误创建）。
- **在访达中挂载打开**：一键卸载当前静音只读挂载，再调用 `NSWorkspace.shared.open(dmgURL)`（或指定 `DiskImageMounter.app`）交由 macOS 原生呈现完整背景图与安装窗口。
- **格式识别**：在 `ArchiveFormat` 新增 `case dmg = "dmg"`（`capability = .readOnly` 或独立判断 `isDiskImage == true`，不可编辑、不走 `7zz` 列表/解压）。

### 3.2 `ArchiveAppBundleInspector.swift`（`.app` / `.pkg` 识别与安全安装）
- **原子节点分类**：在 `ArchiveModels.swift` 新增：
  ```swift
  enum ArchiveNodeKind: String, Codable, Equatable, Hashable, Sendable {
      case folder
      case file
      case macAppBundle
      case macInstallerPackage
      case applicationsSymlink
  }
  ```
  - `ArchiveController.buildTreeNodes` 在常规浏览时自动将 `Foo.app/...` 折叠为单一 `.macAppBundle` 节点（不暴露 `Contents/` 子树），除非用户点击「显示包内容」显式进入该目录。
  - 指向 `/Applications` 的符号链接或名为 `Applications` 的系统替身识别为 `.applicationsSymlink`，在软件卡片中折叠提示，不干扰主列表。
- **应用元信息检查**（针对已挂载 DMG 内的 `.app` 或已提取副本）：
  - 读取真实应用图标（`NSWorkspace.shared.icon(forFile:)`）、`CFBundleDisplayName` / `CFBundleName`、`CFBundleIdentifier`、`CFBundleShortVersionString` / `CFBundleVersion`、`LSMinimumSystemVersion`。
  - 通过 Mach-O 头部或 `file` / `lipo -archs` 识别架构（`Apple Silicon` / `Universal` / `Intel`）。
  - 异步调用 `/usr/bin/codesign --verify --deep --strict` 与 `codesign -dv` 解析签名状态（`已签名` / `未签名或异常` / `检查中`）与团队信息，不阻塞首帧渲染。
  - 与 `/Applications/<AppName>.app`（及 `~/Applications/<AppName>.app`）对比版本号，输出状态：`.notInstalled`、`.upgrade(installedVersion:)`、`.sameVersion`、`.downgrade(installedVersion:)`。
- **安全安装流程**：
  - 安装前检查目标 `.app` 是否正在运行（按 `CFBundleIdentifier` 匹配 `NSRunningApplication.runningApplications`），若正在运行则提示用户先退出。
  - 目标路径已存在时弹出版本冲突确认 sheet：`覆盖升级`（先把旧 `.app` `trashItem` 移入废纸篓再写入，避免半截损坏）、`保留两者`（自动重命名如 `App 2.app`）、`取消`。
  - 优先使用 `/usr/bin/ditto <srcApp> <destApp>` 拷贝（若来源是 `.zip` 内 `.app`，使用 `/usr/bin/ditto -x -k <zip> <destDir>` 解包以 100% 保留软链接与签名；其他压缩包走 `7zz` 仅提取指定 `.app` 子树到临时目录后再 `ditto` 到目标位置）。
  - 若 `/Applications` 无写权限，提供回退到 `~/Applications` 选项。
  - 安装完成提示支持勾选或点击「打开应用」与「将原 DMG 移入废纸篓」（移入前必须先卸载挂载卷）。
- **直接试运行与 `.pkg` 处理**：
  - DMG 内 `.app` 支持直接 `NSWorkspace.shared.openApplication(at:)` 只读试运行；压缩包内 `.app` 提示先解压到预览缓存或安装后运行。
  - `.pkg` / `.mpkg` 支持：`运行安装器`（交给系统 `Installer.app`）、`仅提取到…`、`查看安装清单`（只读执行 `pkgutil --payload-files <pkgPath>` 或对扁平包读取 `PackageInfo` 列表）。

---

## 四、四向原生拖拽架构（`ArchiveFilePromiseDrag.swift`）

1. **窗内拖拽安装（DMG / 含 `.app` 的压缩包）**
   - 顶部「软件拖拽安装卡片」左侧为可拖拽 `.app` 卡片（携带真实应用图标与名称，支持拖住移动），右侧为 `/Applications` 落点区。
   - 拖入悬停时高亮描边与提示文案；松手即触发 `ditto` 安装流程（有旧版或运行中则弹出冲突/退出提示）。
   - 若 DMG 包含 2 个及以上 `.app`，卡片顶部提供应用选择器切换主安装目标。

2. **拖出到访达 / 桌面 / `/Applications`（多选支持）**
   - 使用 AppKit 原生 `NSFilePromiseProvider` + `NSFilePromiseProviderDelegate`（通过轻量 `NSView` 包装接入 SwiftUI 行视图，支持单选与 `⌘` 多选批量拖出）。
   - **已挂载 DMG 内条目**：松手时通过 `/usr/bin/ditto` 从只读挂载点完整拷贝至目标文件夹（绝不对只读卷执行 move），确保 `.app` 签名与软链接完整。
   - **压缩包内条目**：延迟在松手后直接解压到目标文件夹（含 `.app` 的 `.zip` 走 `ditto -x -k` 提取该路径再落盘，其他格式走 `7zz` 局部解压到临时目录再移入目标位置），并同步到侧栏任务进度条。

3. **拖入工作台智能分流**
   - `.dmg` 拖到主画布、空态 Hero、只读标签页或左侧「一键解压预设」：一律调用 `controller.openArchive(url:)` 走原生 DMG 静音挂载打开标签页（**绝不添加到压缩草稿、绝不用 `7zz` 解压**）。
   - 永久排除的软件/文档容器（如 `.app`、`.pkg`、`.docx`）拖到「一键解压预设」：弹出明确提示 toast，不执行解压。
   - `.app`、普通文件或文件夹拖到左侧「打包预设」：按既有流程正常压缩打包。

4. **包内拖拽移动整理（仅可编辑压缩包：ZIP / 7z / TAR）**
   - 在可写草稿或已打开的可编辑压缩包内，支持将列表行拖放到**普通文件夹行**（禁止拖入 `.app` 原子包节点）或顶部面包屑的任意目录段上。
   - 调用现有 `stageRename` 机制暂存移动，并严格拦截「拖到自身」「拖到原父目录」「父目录拖入自身子孙目录」三类非法操作。

---

## 五、设置页、系统关联与右键菜单改造

### 5.1 `ArchiveConfig`（向后兼容解码）
新增字段（均带默认值，兼容旧配置）：
- `dmgOpenBehavior: ArchiveDMGOpenBehavior = .smartWorkbench`（枚举：`.smartWorkbench` / `.systemMount` / `.contextMenuOnly`）
- `appArchiveBehavior: ArchiveAppArchiveBehavior = .promptInstall`（枚举：`.promptInstall` / `.extractNormally`）
- `associateDiskImages: Bool = false`（磁盘镜像分组关联独立开关，默认不抢占；用户开启后「一键设为默认」或独立按钮才接管 `.dmg` / `.iso`）

### 5.2 `ArchiveSystemIntegration.swift` & `Resources/Info.plist`
- 将 `archiveExtensions` 拆分为：
  - `standardArchiveExtensions`：`["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "cab", "wim"]`
  - `diskImageExtensions`：`["dmg", "iso"]`
- `Resources/Info.plist` 的 `CFBundleDocumentTypes` 中单独补充 `Disk Image` 类型（`com.apple.disk-image-udif`，扩展名 `dmg`，`LSHandlerRank = Alternate`），**不加入任何 `.app`/`.pkg`/`.docx`/`.jar` 等排除扩展名**。
- `AppDelegate.application(_:open:)` 接收 `.dmg` 时，根据 `config.archive.dmgOpenBehavior` 决定：`.smartWorkbench` 进 PrismKit 工作台，`.systemMount` 或 `.contextMenuOnly` 直接转交系统原生 `DiskImageMounter` 挂载。

### 5.3 `FinderSyncExtension.swift`
- 同步维护 `excludedExtensions`、`diskImageExtensions`（仅 `dmg` 单独标出）与 `standardArchiveExtensions`。
- 右键菜单规则：
  - 选中 `.app` / `.pkg` / `.docx` 等排除项：仅显示「使用 PrismKit 压缩」。
  - 选中 `.dmg`：显示「使用 PrismKit 压缩」与「用 PrismKit 预览 / 安装镜像」（触发 `prismkit://archive-action?op=open`），**不显示「解压到当前目录」**。
  - 选中常规压缩包：保持现有「压缩」「解压到当前目录」「在工作台中打开」。

### 5.4 `ArchiveSettingsView.swift`
- 「默认关联」卡片拆为两组勾选与独立状态：常规压缩包（默认勾选）与磁盘镜像（DMG/ISO，独立开关），并在底部折叠/摘要说明永久排除的软件与文档容器（`.app`、`.pkg`、`.ipa`、`.xip`、`.docx`、`.jar` 等）。
- 新增「DMG 与软件包策略」卡片：配置双击 `.dmg` 默认行为（`dmgOpenBehavior`）与含 `.app` 压缩包静默解压行为（`appArchiveBehavior`）。

---

## 六、模块落位与验证计划

### 文件清单
- **新增**：
  - `Sources/PrismKit/Archive/ArchiveDMGService.swift`
  - `Sources/PrismKit/Archive/ArchiveAppBundleInspector.swift`
  - `Sources/PrismKit/Archive/ArchiveFilePromiseDrag.swift`
- **修改**：
  - `Sources/PrismKit/Archive/ArchiveModels.swift`
  - `Sources/PrismKit/Archive/ArchiveController.swift`
  - `Sources/PrismKit/Archive/ArchiveWindowController.swift`
  - `Sources/PrismKit/Archive/ArchiveWorkbenchView.swift`
  - `Sources/PrismKit/Archive/ArchiveSystemIntegration.swift`
  - `Sources/PrismKit/Settings/Pages/ArchiveSettingsView.swift`
  - `Sources/PrismKit/Shared/Config.swift`
  - `Sources/PrismKit/App/AppDelegate.swift`
  - `Sources/PrismKitFinderSync/FinderSyncExtension.swift`
  - `Resources/Info.plist`
  - `Resources/en.lproj/Localizable.strings`
  - `Tests/PrismKitTests/ArchiveTests.swift`

### 验收与测试标准
1. **真实合成 DMG 端到端测试**：测试中用 `/usr/bin/hdiutil create` 生成带占位 `.app`（含合法 `Info.plist`）与文本文件的临时 `.dmg`，校验静音挂载、`.app` 原子节点折叠与元数据解析、`ditto` 安全安装至临时目录及版本冲突判断、卸载后挂载点完全清除。
2. **排除与分流单测**：覆盖 `.app`/`.pkg`/`.ipa`/`.xip`/`.docx`/`.jar`/`.apk` 全部不被 `ArchiveFormat.detect` 识别；`.dmg` 识别为磁盘镜像且不会触发 `7zz`；`ArchiveActionURLParser` 与 FinderSync 分流规则一致。
3. **拖拽安全与 Promise 单测**：校验包内拖拽移动拦截自身、同父目录与父入子；校验 `NSFilePromiseProvider` 文件名安全化与目标路径生成。
4. **本地化与工程门禁**：零 `@State` 宏、保留 `// SPDX-License-Identifier: MIT`、`scripts/test.sh --filter ArchiveTests` 全过、`python3 scripts/check-l10n.py` 新增 0 问题、`scripts/build-app.sh --install` 与主程序及 `PrismKitFinderSync.appex` 的 `codesign --verify --strict` 全过。
