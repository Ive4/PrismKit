# PrismKit 原生系统维护与 Siri 控制中心设计规格

- **状态**：已确认（Approved）
- **日期**：2026-12-21
- **范围**：全量 5 大板块一次落地（无分期缩水）
- **适用仓库**：`/Users/ive4/Projects/PrismKit`
- **关联模块**：`Sources/PrismKit/Cleaner/`、`Sources/PrismKit/Settings/`

---

## 一、目标、已确认偏好与安全边界

### 核心目标
彻底替换 [CleanerToolsViews.swift](file:///Users/ive4/Projects/PrismKit/Sources/PrismKit/Cleaner/CleanerToolsViews.swift) 与 [CleanerController.swift](file:///Users/ive4/Projects/PrismKit/Sources/PrismKit/Cleaner/CleanerController.swift) 中依赖外部 `mo optimize` 的黑盒维护入口，构建 **100% 原生 Swift 实现的 5 大系统维护工作台**，无须安装或依赖 `mo` 即可直接体检与执行，并把 **Siri 与 Apple 语音/智能模型控制中心**作为头等模块纳入其中。

### 已确认的用户偏好
1. **一次落齐全部 5 大板块**：Siri 与 Apple 模型控制中心、原生系统缓存与卡顿修复、隐藏系统大资产透视与清理、第三方后台启动项与孤儿启动项管理、智能场景预设与执行报告。
2. **Siri 模型的 SIP 分级处理策略**：
   - **SIP 开启（默认）**：提供免密关闭 Siri 全套开关、清理用户态 Siri 缓存、安全释放空转进程内存、官方 `Speech.AssetInventory` 释放语音包预约、一键直达系统官方卸载/管理页面，以及折叠式「恢复模式手动清理 `/System/Library/AssetsV2` 参考命令」（带风险提示与一键复制）。
   - **SIP 已关闭（用户自行关闭后自动解锁）**：开放按分类勾选并经管理员授权精准清理 `/System/Library/AssetsV2` 中的 Siri / UAF 模型目录，自带显式依赖警告（例如提示删除 `UAF_Speech_AutomaticSpeechRecognition` 会影响系统听写与 PrismKit 的 Apple 语音输入引擎）。
3. **后台进程释放边界**：点击「释放 Siri 空转进程内存」时，仅安全结束/重载当前用户 UID 下可恢复的 Siri 进程以回收常驻内存，**绝不修改系统只读 LaunchAgent plist**。

### 严格反目标（Non-Goals）
- 严禁尝试绕过 macOS 系统完整性保护（SIP）。
- 严禁修改 `/System/Library/LaunchAgents`、`/System/Library/LaunchDaemons` 或任何 `com.apple.*` 系统守护进程。
- 严禁在仅执行免密维护项时弹出管理员密码框。
- 严禁以任何形式保存或缓存用户的管理员密码。

---

## 二、板块 1：Siri 与 Apple 语音/智能控制中心（`SiriControlService.swift`）

### 2.1 实时体检探测
- **SIP 状态**：只读执行 `/usr/bin/csrutil status`，解析 `sipEnabled: Bool`（失败时默认按 `true` 保守处理）。
- **Siri 偏好读取**（`defaults` / `CFPreferences`）：
  - `com.apple.assistant.support` -> `Assistant Enabled`
  - `com.apple.Siri` -> `StatusMenuVisible`、`VoiceTriggerUserEnabled`、`TypeToSiriEnabled`、`LockscreenEnabled`
  - `com.apple.suggestions` -> `SuggestionsAppLibraryEnabled` / 相关建议分析开关
  - `com.apple.CloudSubscriptionFeatures.optIn` -> Apple 智能云端/订阅状态（只读展示）
- **运行中 Siri / 语音 / Apple 智能进程扫描**：识别当前 UID 下的 `Siri`、`assistantd`、`corespeechd`、`sirittsd`、`siriactionsd`、`siriinferenced`、`siriknowledged`、`intelligenceflowd`、`intelligencecontextd`、`intelligenceplatformd`、`intelligencetasksd`、`generativeexperiencesd`、`visualintelligenced`、`com.apple.siri.embeddedspeech` 等，汇总**进程数 + 总常驻内存（RSS）**。
- **双桶磁盘占用审计**：
  1. **用户态可直清缓存（免密）**：
     - `~/Library/Assistant`
     - `~/Library/Application Support/com.apple.siri.inference`
     - `~/Library/Caches/com.apple.Siri*`、`~/Library/Caches/com.apple.assistant*`、`~/Library/Caches/com.apple.speech*`
     - macOS 26+ `Speech.AssetInventory` 已预约离线语言包清单。
  2. **系统级 MobileAsset / UAF 模型资产**（`/System/Library/AssetsV2/com_apple_MobileAsset_*`）：
     映射为清晰中文名称、分类标签、真实体积、`UF_RESTRICTED` 标志与依赖提示：
     - `com_apple_MobileAsset_UAF_Siri_Understanding` -> **Siri 语义理解模型**
     - `com_apple_MobileAsset_UAF_Siri_TextToSpeech` -> **Siri 语音合成模型**
     - `com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition` -> **离线语音识别模型**（⚠️ 标记：`PrismKit 苹果语音输入与系统听写依赖`）
     - `com_apple_MobileAsset_UAF_LinguisticData` -> **语言基础数据**
     - `com_apple_MobileAsset_UAF_Photos_MagicCleanup` -> **照片智能消除模型**
     - `com_apple_MobileAsset_CN_Guardrail` / `CN_GuardrailFramework` -> **内容安全护栏模型**
     - `com_apple_MobileAsset_UAF_SearchQueryUnderstanding` -> **搜索语义理解模型**
     - `com_apple_MobileAsset_TTSAXResourceModelAssets` -> **辅助朗读音色**
     - `com_apple_MobileAsset_UAF_Siri_UnderstandingASRHammer` -> **Siri ASR 辅助模型**
     - `com_apple_MobileAsset_UAF_Translation_Assets` -> **系统离线翻译模型**

### 2.2 可执行控制动作
- **独立开关与一键预设（免密）**：修改用户域 `defaults` 后通知 `cfprefsd` 同步，提供「彻底静默 Siri」（关闭主开关、「嘿 Siri」、锁屏 Siri、菜单栏显示、Siri 建议分析）与「恢复 Siri 默认」。
- **清理用户态 Siri 缓存（免密）**：删除用户目录下可安全重建的 Siri/语音缓存并统计实际释放字节数（保留核心偏好文件）。
- **释放 Siri 空转进程内存（免密）**：向当前用户 UID 下的可恢复 Siri 用户态进程发送 `SIGTERM`（温和退出），1.5 秒后重新采样 RSS 并展示实际回收的内存变化。
- **释放系统语音预约（免密，macOS 26+）**：通过 `Speech.AssetInventory.release(reservedLocale:)` 释放闲置语种预约；若检测到 PrismKit 当前启用 Apple 语音输入法且语种匹配，默认跳过并提示原因。
- **系统级模型清理**：
  - **SIP 开启**：展示 `受 SIP 保护` 徽章，提供直达系统设置深链（`Apple 智能与 Siri`、`辅助功能 > 朗读内容`、`通用 > 储存空间`）以及可折叠的恢复模式参考命令（带清晰警示说明与一键复制按钮）。
  - **SIP 已关闭**：解锁复选框并默认**不勾选** `UAF_Speech_AutomaticSpeechRecognition` 等共享依赖模型；二次确认后经管理员授权安全移除所选子目录、重启 `mobileassetd` 并重新统计释放空间。

---

## 三、板块 2：原生系统缓存与卡顿修复（`SystemMaintenanceService.swift`）

严格区分**免密即时项**与**按需提权项**；若本次勾选不含任何提权项，**绝不弹出管理员密码框**；若包含多项提权项，合并为**单次** `osascript ... with administrator privileges` 执行。

### 免密即时维护（零弹窗）
| 维护项 | 底层命令 | 实际作用 |
| :--- | :--- | :--- |
| 刷新访达缩略图与预览缓存 | `/usr/bin/qlmanage -r` & `/usr/bin/qlmanage -r cache` | 修复 QuickLook 白屏、预览卡死 |
| 重建右键「打开方式」列表 | `lsregister -kill -r -domain local -domain system -domain user` | 清除重复应用与已删旧版菜单项 |
| 刷新系统右键「服务」菜单 | `/System/Library/CoreServices/pbs -flush` | 让新安装/更新的服务菜单生效 |
| 清理当前用户字体缓存 | `/usr/bin/atsutil databases -removeUser` | 解决字体显示异常或渲染残影 |

### 按需提权维护（仅勾选时弹一次密码）
| 维护项 | 预检真实指标 | 执行命令 |
| :--- | :--- | :--- |
| 刷新 DNS 与 mDNS 缓存 | 解析服务状态 | `dscacheutil -flushcache && killall -HUP mDNSResponder` |
| 重置全局系统字体缓存 | — | `atsutil databases -remove` |
| 清理时间机器本地快照 | `tmutil listlocalsnapshots /` 实时快照数（0 个时禁用/提示无需清理） | `tmutil deletelocalsnapshots` / `thinlocalsnapshots` |
| 重建 Spotlight 索引 | `mdutil -s /` 索引状态 | `mdutil -E /`（显式提示重建期间短时高 CPU） |
| 释放非活跃内存 | 实时内存压力、压缩内存与 Swap 占用 | `/usr/sbin/purge` |

---

## 四、板块 3：隐藏系统大资产透视与清理（`SystemMaintenanceService.swift`）

把常被笼统归入「系统数据」的大体积内容拆解透明：
1. **macOS 航拍动态壁纸缓存**（`/Library/Application Support/com.apple.idleassetsd/Customer` 及 `4KSDR240FPS`）：不受 SIP 保护，支持实时测算体积并勾选清理（需管理员授权时并入单次提权批处理）。
2. **系统更新残留与安装包体检**（`/Library/Updates`）：只读统计体积与内容摘要，标记是否可安全清理。
3. **系统下载字体与词典数据包**（`com_apple_MobileAsset_Font8`、`DictionaryServices_dictionary3macOS`）：透明展示体积并提供一键打开「字体册」/「词典」。
4. **临时工作区与 APFS 可清除空间概览**（`/private/var/folders`、`df -h /` 实时读数）：只读健康摘要，避免误删运行中进程的活跃临时文件。

---

## 五、板块 4：第三方后台启动项与孤儿启动项（`LaunchAgentInspector.swift`）

- **扫描范围**：`~/Library/LaunchAgents`、`/Library/LaunchAgents`、`/Library/LaunchDaemons`。
- **绝对安全过滤**：强制跳过 `/System/Library/*` 以及所有 `Label` 以 `com.apple.` 开头的系统项，绝不暴露或操作苹果关键守护进程。
- **元数据与健康探测**：
  - 解析 plist 的 `Label`、`Program` / `ProgramArguments[0]`、`RunAtLoad`、`KeepAlive`、`Disabled`。
  - 对照 `launchctl list` / `launchctl print` 提取运行状态、PID 与常驻 RSS 内存。
  - 检查可执行文件路径在磁盘上是否存在：不存在的项高亮标为 **「孤儿启动项（对应应用已不存在）」**。
- **安全动作**：
  - 启用 / 禁用：用户域直接用 `launchctl disable` / `enable` 与 `bootout` / `bootstrap`（免密）；系统域 `/Library/*` 经单次管理员授权处理。
  - 在访达中显示 plist 文件。
  - 移除孤儿或选中的第三方启动项（先 `bootout` 停止任务，再移入废纸篓留出反悔余地）。

---

## 六、板块 5：场景预设、智能扫描联动与运行记录

- **顶部三大场景预设**（点击即勾选对应项目，仍保留执行前明文确认）：
  1. `日常轻维护（免密）`：缩略图预览 + 打开方式重建 + 服务菜单 + 用户字体缓存。
  2. `网络与卡顿修复`：DNS 缓存 + 打开方式重建 + 视情况勾选快照/非活跃内存。
  3. `Siri 彻底静默与瘦身`：关闭 Siri 全部开关 + 清理用户态缓存 + 释放空转进程 +（SIP 关闭时）预选非共享 Siri 模型。
- **联动 `CleanerSmartScanView`**：`scanOptimize(switchSidebar: false)` 改为执行原生异步体检（无需安装 `mo`，目标 < 1.5s），返回真实可维护项数、Siri 占用与孤儿启动项数。
- **运行报告与历史记录**：每次执行输出逐项成功/跳过/失败明细及释放空间统计，并写入 `configStore.config.cleaner.recordRun(...)`。

---

## 七、模块落位与验证清单

### 文件规划
- **新增**：
  - `Sources/PrismKit/Cleaner/SystemMaintenanceModels.swift`
  - `Sources/PrismKit/Cleaner/SystemMaintenanceService.swift`
  - `Sources/PrismKit/Cleaner/SiriControlService.swift`
  - `Sources/PrismKit/Cleaner/LaunchAgentInspector.swift`
  - `Sources/PrismKit/Cleaner/CleanerSystemMaintenanceView.swift`
- **修改**：
  - `Sources/PrismKit/Cleaner/CleanerModels.swift`
  - `Sources/PrismKit/Cleaner/CleanerController.swift`
  - `Sources/PrismKit/Cleaner/CleanerToolsViews.swift`
  - `Sources/PrismKit/Cleaner/CleanerSmartScanView.swift`
  - `Sources/PrismKit/Cleaner/CleanerWindowView.swift`
  - `Resources/en.lproj/Localizable.strings`
  - `Tests/PrismKitTests/SystemMaintenanceTests.swift`（新增定向单测）

### 工程与验收要求
1. **严格遵循仓库规范**：零 `@State` 宏、保留 `// SPDX-License-Identifier: MIT`、`.nativeButtonHover()` 置于 `.controlSize(...)` 前、Liquid Glass 守卫 `ScreenshotRenderMode.shouldUseLiquidGlass`、浅深色文字对比度 >= 4.5:1。
2. **核心单元测试**：
   - `csrutil status` 解析（enabled / disabled / 未知回退保守 true）。
   - `AssetsV2` 目录名到中文标签映射、体积排序、SIP/UF_RESTRICTED 判断及 `UAF_Speech_AutomaticSpeechRecognition` 依赖告警标记。
   - `LaunchAgentInspector` 严格排除 `com.apple.*` 与 `/System/Library/*`，准确识别可执行文件缺失的孤儿启动项。
   - 维护任务批处理拆分：纯免密任务绝不走提权分支；含提权项时合并为单次授权调用；无快照时不生成快照删除命令。
   - Siri 偏好切换与缓存清理（使用临时测试目录验证，绝不破坏宿主真实系统状态）。
3. **验证门禁**：`scripts/test.sh --filter "SystemMaintenanceTests|CleanerTests"`、`python3 scripts/check-l10n.py`（新增 0 问题）、`scripts/build-app.sh --install`、`codesign --verify --strict /Applications/PrismKit.app`。
