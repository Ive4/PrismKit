# 模块划分与实现

PrismKit（原名 Mac顺 / MacShun）是基于 SwiftPM 的 macOS 14+ 菜单栏应用，界面由 AppKit 与 SwiftUI 混合实现。

## 模块总览

| 目录 | 职责 | 核心系统接口与技术 | 主要系统权限 |
|---|---|---|---|
| `App/` | 程序入口、菜单栏图标与右键快捷菜单（可选彻底隐藏）、开机自启、权限引导、自动更新、真机自测 | SwiftUI、AppKit、`SMAppService`、`URLSession`、Security | 无（更新与引导依赖已授予权限） |
| `Settings/` | 模块化设置窗口、分组导航、拼音检索与现代原生卡片式设置页面（含 macOS 26+ Liquid Glass 适配） | SwiftUI、AppKit | 无 |
| `Keyboard/` | 全局截图/取字/显隐全部贴图/剪贴板/纯文本粘贴/麦克风静音/打开设置热键分发、防误触 `⌘Q` 守卫、双击 Ctrl 检测与原生复制/剪切通知 | `CGEventTap` | 辅助功能 |
| `Clipboard/` | 剪贴板轮询、URL 去追踪参数、本地存储与文本转换、动态片段变量、扫码传手机、分类筛选、预览、拼音与图中文字/条码检索、模拟粘贴 | `NSPasteboard`、`NSPanel`、`CGEvent`、Vision、`Network.framework`（HTTP 临时页） | 读取剪贴板（始终允许）、辅助功能 |
| `ClipboardSync/` | 跨设备剪贴板共享（ShunSync v1）：局域网/直连多机对等网、6 位码与邀请码配对、X25519+AES-256-GCM 加密、文件与文件夹流式传输 | `Network.framework`（TCP/Bonjour）、UDP 广播、`CryptoKit` | 本地网络（仅开启共享时使用） |
| `FileSearch/` | 文件名索引、FSEvents 增量更新、展开筛选与排序、路径/同音查找、内联计算器、已打开窗口搜索、终端/编辑器启动、系统聚焦轻量检索、本地全文索引、系统功能口语搜索、原生文件面板跳转 | `readdir`、FSEvents、`MDQuery`、SQLite FTS5、PDFKit、libcompression、Vision OCR、`NSPanel`、`CGWindowListCopyWindowInfo` | 文件和文件夹（桌面/文稿/下载等） |
| `Capture/` | 区域/窗口/延时截图、十字像素测量、屏幕取色、矢量与文字/步骤/多边形/锚点选区标注、敏感信息辅助打码、二维码识别、渐变背景美化、长截图拼接与再标注、选区 MP4/GIF 录屏、屏幕取字、桌面贴图 | ScreenCaptureKit（`SCScreenshotManager` / `SCStream`）、AVFoundation、Vision、`NSPanel` | 屏幕录制 |
| `Display/` | 每块显示器按百分比选清晰缩放档位、选刷新率、外接屏 DDC/CI 亮度与音量调节、软件遮罩调光与多屏显示方案 | `CGDisplayCopyAllDisplayModes`、`CGConfigureDisplayWithDisplayMode`、`IOAVService`、遮罩 `NSWindow` | 无 |
| `Performance/` | 菜单栏与聚合浮窗 CPU、GPU、内存、温度/风扇、网速、监听端口、蓝牙电量、存储/占用排查与电池只读监控，自定义顺序与紧凑间距多样式渲染、阈值通知与安全推出外接盘 | Mach host/processor statistics、IOKit（GPU / AppleSMC / Battery / Storage / HID）、`sysctl`、`libproc`、`SystemConfiguration`、CoreGraphics / CoreText、`IOSurface`、`CALayer`、`UNUserNotificationCenter` | 无（提醒按需通知授权） |
| `SystemEnhancements/` | 默认麦克风锁定与静音快捷键、按应用自动切换输入法与状态浮标、防休眠保持亮屏与电池/应用守卫、防误触 `⌘Q` 退出确认、轻量 HUD 反馈 | CoreAudio、IOKit Power (`IOPMAssertion`)、Text Input Sources、AX 焦点坐标、AppKit | 辅助功能（防误触/光标定位） |
| `Cleaner/` | 独立「系统清理」多模块工作台：基于开源 `tw93/Mole` CLI 的垃圾与缓存分组清理、应用彻底卸载、旧安装包清理、项目产物清理、磁盘空间分析、系统优化、通用应用内置瘦身、清理记录及 `~/.config/mole/{whitelist,purge_paths}` 管理（未安装时支持从官方 GitHub 自动部署到 `~/.local/bin`） | `URLSession`、`Process`、`FileManager`、`MachO`、`codesign`/`spctl`、按需管理员授权 | 无（受 TCC 保护路径按需引导完全磁盘访问权限；系统维护按需授权） |
| `Shared/` | 事件拦截独立线程、键盘设备监控、前台应用与输入法追踪、焦点查询、配置持久化与 JSON 迁移备份、拼音转换、本地化、多屏窗口定位与屏幕几何坐标、日志 | `CGEventTap`、IOKit HID、`CFStringTransform`、Text Input Sources | — |

## 核心文件索引

- **App & Settings**：`AppDelegate.swift` 组装各控制器与生命周期；`Settings/`（`SettingsView.swift`、`SettingsNavigation.swift`、`SettingsDesignSystem.swift`、`SettingsWindowController.swift`、`SettingsSearch.swift` 及 `Pages/`）提供三组分组导航、卡片设计系统、拼音与键盘可搜目录及 13 个独立设置页（效率工具：截图、剪贴板、文件搜索、翻译、输入法；设备与监控：显示器、麦克风、监控；系统：系统清理、防休眠、演示模式、防误触、通用，统一承接各模块与子功能的开关、入口及快捷键管理）；`Updater.swift` / `UpdateWindow.swift` / `UpdateProbe.swift` 负责通过拾穗发布服务下载、核对 SHA-256 与代码签名并原地替换；`InstallReport.swift` 负责可选的每日一次匿名装机上报；`ConfigBackup.swift` 负责全局配置与常用筛选的 JSON 导入导出；`SelfTest.swift` / `GuideTest.swift` 承担真机交互自测。
- **Keyboard**：`KeyMapper.swift` 为纯规则层与 `WinShortcut` 定义；`KeyboardEngine.swift` 运行在 `EventTapService` 独立线程，协同 `QuitGuard` 处理热键分发与防误触 `⌘Q` 确认。
- **Clipboard**：`ClipboardWatcher.swift` 轮询 `changeCount`、集成 `ClipboardURLCleaner` 清理追踪参数、跳过密码管理器隐藏条目与用户排除应用、保留 GIF 动图、对超长文本/Word 跳过重型富格式防卡顿并支持菜单栏暂停/恢复；`ClipboardStore.swift` 管理文本/富格式附件/图片与动图/Finder 文件引用、自定义分组（`groups.json`）、手动排序、彩色备注、遮住内容、就地改字、保留天数、保留重复项与 `⌘Z` 删除撤销及图像 OCR；`ClipboardTransforms.swift` 提供 15 种纯本地文本转换；`ClipboardSnippetExpander.swift` 与 `SnippetTriggerEngine.swift` 负责已固定/分组条目的动态变量展开及全局快捷触发词绑定与输入匹配；`ClipboardPhoneShare.swift` 提供离线二维码与基于流式 HTTP 的局域网双向收发网页；`ClipboardColor.swift`、`ClipboardFileExport.swift`、`ClipboardBackup.swift` 分别提供色值识别转换、智能文件导出与拖出及 ZIP 备份还原；`ClipboardHistoryList.swift` 用原生 `NSScrollView` 与可复用宿主视图池承载长列表双向流畅滚动；`ClipboardPanel.swift` / `ClipboardController.swift` / `ClipboardPreview.swift` / `ClipboardHoverPreview.swift` / `ClipboardImageLightbox.swift` / `ClipboardPasteTarget.swift` 提供可调尺寸与钉住连续粘贴面板、全局纯文本粘贴热键、目标窗口核对、分类/分组与 `@应用` 筛选、编号快贴、可交互悬停预览、侧边 Quick Look/动图/大图预览与选段粘贴、剪贴板图片抠图/二次标注/条码识别/轻量 JPG/1x 尺寸复制/文字贴屏、多选自定义分隔符合并粘贴及与文件搜索框联动叠放。
- **ClipboardSync**：`SyncCrypto.swift` 与 `SyncProtocol.swift` 实现与 Win顺 共用的 ShunSync v1 加密握手（X25519 + HKDF-SHA256 + HMAC-SHA256 + AES-256-GCM）、长度前缀二进制分帧与多机防回环仲裁（详见 [shunsync-protocol.md](shunsync-protocol.md)）；`SyncDiscovery.swift` 提供 Bonjour 与 UDP 广播双轨局域网发现；`SyncFileTransfer.swift` 负责文件/文件夹扫描注册、路径安全清洗与接收缓存 LRU 清理；`ClipboardSyncService.swift` 统筹多机对等 Mesh、6 位码配对、群组邀请码、设备移除密钥轮换与专用通道断点续传；`ClipboardSyncSettingsView.swift` 提供设置界面。
- **FileSearch**：`FileIndex.swift` 与 `IndexedFolders.swift` 维护按目录紧凑存储（`FolderEntries`）的分区索引快照；`FileNameSearch.swift` 与 `FileSearchFilters.swift` 处理多核并行匹配、路径加分、同音回退与未收录目录直读；`SpotlightContentSearch.swift` 默认通过系统聚焦（`MDQuery`）提供零磁盘轻量全文检索与轻量文档实时摘要截取；`ContentIndex.swift` / `ContentExtractor.swift` / `ZipReader.swift` 提供可选的本地 SQLite FTS5 全文索引与隔离进程 Vision OCR（含边框识别块与前景抠图）/条码识别；`QuickCalculator.swift` 提供内联四则、进制、时间戳、单位/时区/日期、颜色、人民币大写及编码生成器；`OpenWindowSearch.swift` 与 `FileSearchAppLaunchers.swift` 提供已开窗口检索切换与终端/编辑器快速打开；`SystemFeatureCatalog.swift` / `SystemFeatureQuery.swift` / `SystemQuickAction.swift` 提供本机系统设置口语检索及 14 项可执行系统动作；`FileSearchPanel.swift` 与辅助视图实现胶囊/展开双态面板、原生文件对话框定位（`FileDialogTarget.swift`）和结果拖出。
- **Capture**：`ScreenCaptureController.swift` 统筹冻结选区（`FrozenScreen.swift`）、延时截图、截图历史回看（`,`/`.`）、窗口与后台按需 AX 元素探测（`CaptureWindowSnapshot.swift`）、基于冻结像素的窗口视觉分区/闭合控件/无边框内容块检测（`CaptureVisualRegions.swift`）、选区边角几何与边缘磁吸（`CaptureSelectionGeometry.swift`）、原地尺寸/比例预设面板（`CaptureSizePanel.swift`）、角落快捷键浮卡（`CaptureKeyHintsView.swift`）、静默快速保存、取字、截图翻译与抠图输出，并支持在设置页通过总开关与子功能开关按需启用选区贴图、长截图、选区录屏、辅助打码、一键抠图、扫码及美化；`CaptureCanvas.swift` / `CaptureToolbar.swift` / `CaptureAnnotations.swift` / `CaptureLineShape.swift` / `CapturePolygon.swift` 管理多层自动选区、滚轮切层级、选区编辑、阶梯回退、箭头/折线/曲线/画笔/荧光笔/马赛克模糊/聚光灯/文字/序号标注及撤销重做；`CaptureCutout.swift` 与 `CaptureTranslation.swift` 分别实现本地 Vision 前景抠图与截图段落聚合及译文覆写贴图；`CaptureRuler.swift`、`CaptureBarcode.swift`、`CaptureBeautifier.swift`、`AreaRecorder.swift` 分别承担像素测量标尺（`M`）、二维码/条码识别、渐变背景美化及 MP4/GIF 选区录制；`CaptureLoupe.swift` 负责放大镜、像素坐标与 HEX/RGB/HSL 取色；`CaptureRedaction.swift` 用快速 Vision 识别在本机检测手机号、邮箱、身份证号、银行卡、密钥令牌与 IPv4；`ScrollingCapture.swift` / `ScrollCaptureSource.swift` / `ScrollStitcher.swift` / `LongCaptureEditor.swift` 处理长截图滚动拼接与滚动标注；`ScreenPins.swift` 管理桌面悬浮贴图（含贴图内 OCR/译文切换/一键抠图/条码/美化/1x 复制、二次标注编辑、旋转/翻转、鼠标穿透恢复与全局显隐）。
- **Display & Performance**：`DisplayScaling.swift` 计算清晰 HiDPI 缩放比例与刷新率档位；`DisplayDDC.swift`、`DisplaySoftwareDimmer.swift`、`DisplayExternalController.swift` 与 `DisplayProfiles.swift` 分别负责外接屏 DDC/CI 亮度音量/输入源读写、软件遮罩调光回退、媒体键与 `F14`/`F15` 快捷调控及多屏显示方案保存与切换；`PerformanceMonitor.swift` 在低优先级串行队列按配置的刷新间隔采样 `SystemMetrics.swift` 与 `ChipTemperature.swift`，并在后台完成静噪、去重及 `IOSurface` 局部增量渲染，由 `StatusMenu.swift` 轻量 `CALayer` 宿主零拷贝合成；`PerformancePopover.swift`（通过隐藏标题栏的 `.titled` `NSPanel` 获得原生连续圆角、系统阴影与开关/缩放动画）与 `PerformancePopoverView.swift`（右上角提供系统清理直达按钮，覆盖切换过渡、数值滚动与柱图缓动动效）协同 `PerformanceDetails.swift`、`BluetoothBattery.swift`、`ListeningPorts.swift`、`VolumeUsageInspector.swift` 及 `PerformanceAlerts.swift` 呈现五分页监控浮窗与阈值通知。
- **SystemEnhancements**：`MicrophoneLocker.swift`、`InputSourceSwitcher.swift`、`InputSourceHUD.swift`、`KeepAwakeManager.swift`、`PresentationModeManager.swift`、`QuitGuard.swift` 与 `EnhancementHUD.swift` 实现麦克风锁定/静音、按应用输入法切换与指示浮标、防休眠与电池/应用规则、一键演示/会议模式与退出快照恢复、防误触 `⌘Q` 守卫及统一轻量 HUD（含百分比进度条）提示。
- **Cleaner**：`MoleCLIBridge.swift` 与 `MoleModuleParsers.swift` 负责探测 `~/.local/bin/mo`、`/opt/homebrew/bin/mo` 与 `/usr/local/bin/mo`，在未安装时一键从 `tw93/Mole` 官方安装脚本自动部署到用户本地目录（`~/.local/bin` 与 `~/.config/mole`，无需提权且不捆绑任何 GPL-3.0 源码），并以非交互子进程方式执行 `clean`/`uninstall`/`installer`/`purge`/`analyze`/`optimize`/`slim`/`history` 预览与分析（`mo optimize` 与系统级 `mo clean` 先在同进程建立用户级 sudo 凭据后 `exec` 到 `mo`，避免 `EUID == 0` 拒绝）；`AppSlimmer.swift` 在应用副本上原生提取 Mach-O `arm64` 切片、避开 `CodeResources` 密封文件并经 `codesign`/`spctl` 验签后将原应用移入废纸篓再替换，全流程不依赖终端或 `lipo`；`CleanerModels.swift` 提供动态祖先去重（`CleanerByteCalculator`）与同应用碎文件折叠分组（`CleanerItemGroup`）；`CleanerController.swift`、`CleanerWindowController.swift`、`CleanerWindowView.swift` 及各模块子视图（`CleanerCleanView.swift`、`CleanerUninstallView.swift`、`CleanerAnalyzeView.swift`、`CleanerToolsViews.swift`）组成多模块清理工作台。

## 关键设计与约束

### 1. 事件拦截与设备区分
- `EventTapService` 在独立线程拦截键盘事件（以及只读监听滚轮/鼠标按键以打断双击 Ctrl 误触），避免界面繁忙时阻塞输入。共享配置和前台状态一律通过基于 `OSAllocatedUnfairLock` 的 `Locked` 传递；应用睡眠/唤醒或会话切换后自动核对并自愈拦截端口。
- `InputDeviceMonitor` 通过 IOKit 监听键盘原始输入，自动区分当前操作的是 Windows 键盘还是 Mac 键盘以适配快捷键修饰键映射；系统原生按键全部透传。
- 密码框等“安全键盘输入”状态下，macOS 会暂停将按键送入 `CGEventTap`，这是用户态事件拦截的固有系统边界。

### 2. 文件索引与全文检索
- 个人目录和应用程序使用 `FileIndex` 扫盘加 FSEvents 增量维护（排除 `~/Library` 与 `~/.Trash`），外接硬盘（含 NTFS，排除挂载的 `.dmg` 虚拟映像）改用 `readdir` 与多线程后台增量对账，跳过缓存、依赖包（`node_modules`、`Pods`、`DerivedData` 等）、构建产物与日志文件。
- 默认通过 `SpotlightContentSearch` 使用系统聚焦（`CoreServices.MDQuery`）零磁盘检索正文，并仅对最终展示的轻量文本文档实时截取匹配行；在「设置 › 文件搜索 › 文件内容」切为「本地索引」后，启用 `ContentIndex` 在 `~/Library/Application Support/PrismKit/ContentIndex/` 维护 contentless SQLite FTS5 索引（WAL 模式读写分离 + 增量 `auto_vacuum`），中文按单字加标点分隔符（`U+E000`）切分，原文经 zlib 压缩另存用于截取匹配行，切回聚焦模式时停止并删除本地正文库；PDF、图片 OCR（含剪贴板与截图取字）以及截图辅助打码均通过可复用短命隔离子进程（`--extract-worker`，空闲 15 秒或处理 64 次自动退出并带 90 秒超时）执行，避免单文件崩溃与 Vision/PDFKit 模型内存常驻主进程。
- `OpenHistory`（UserDefaults 最多 300 条）与 `PinnedSearchFolders` 分别保存打开加权和固定项目夹。

### 3. 显示器与性能监控
- `DisplayScaling` 仅保留原生分辨率及渲染像素不少于原生分辨率的清晰 HiDPI 档位，修改通过 `CGCompleteDisplayConfiguration(.permanently)` 持久化。
- `PerformanceMonitor` 在关闭监控、单指标关闭、隐藏菜单栏图标（设置窗口未显示监控页和未展开浮窗时）、系统睡眠、息屏、切换用户会话或单屏菜单栏被全屏遮挡时停止采集并清理缓存；`SystemDetailSampler` 仅在监控浮窗打开时运行，不写硬件、不申请定位/提权权限，也不自动发起公网请求；`ChipTemperature` 与 `SystemMetrics` 改写了 MIT 许可的 `exelban/stats` 只读 SMC / GPU 统计定义，详见根目录 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。

### 4. 更新、统计与构建环境
- `Updater` 通过拾穗发布服务检查版本，按 `mirrors` 优先、GitHub 原始地址兜底的顺序下载 DMG，强制核对字节大小、SHA-256 与同证书代码签名（`WinShun Development` / `io.github.lingcore.winshun`）后原地替换重启。
- `Package.swift` 当前使用 Swift 5 语言模式；为兼容仅安装 Command Line Tools（无 Xcode SwiftUI 宏插件）的环境，SwiftUI 视图不使用 `@State`。
