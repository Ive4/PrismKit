// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 设置里能搜到的每一项。标题是界面文字的键（简体中文），显示时翻译；搜索时中文、英文、拼音、
/// 首字母和额外的关键词都能匹配，不管界面是哪种语言。
struct SettingsItem: Identifiable {
    enum ID: String {
        case captureEnabled, captureShortcuts, captureScrollShortcut, captureColorShortcut, captureSaveDirectory, captureLogical1x, captureTogglePins
        case captureDetectElements, captureKeyHints, captureHistory, captureColorFormat
        case captureScreenPins, captureScrolling, captureRedaction, captureCutout, captureBarcode, captureBeautifier
        case recordingEnabled, recordingShortcut, recordingFormat, recordingCursor, recordingFPS, recordingSaveDirectory
        case fileSearchEnabled, fileSearchBarSize, fileIndex, quickCalculator, searchOpenWindows
        case searchSystemFeatures, systemQuickActions, fileDialogJump
        case externalDrives, indexedLocations, fileContents, contentEngine, imageText
        case translationEnabled, translationSearchPrefix, translationContextMenu, translationShortcuts, translationProvider, translationLanguages
        case displayScale, refreshRate, displayBrightness, displayKeyboardControl, displayInputSource, displayProfiles
        case performanceEnabled, cpuUsage, gpuUsage, memoryUsage, chipTemperature, networkSpeed, bluetoothBattery, listeningPorts, performanceAlerts
        case performanceMenuBarStyle, combinePerformanceProcessors, performanceRefreshInterval, performanceEffects
        case chargingMode, chargingLimit, chargingSailing, chargingDischarge, chargingHeatProtection, chargingSleepPolicy, chargingHelper
        case statusTrioEnabled, statusTrioPlacement, statusTrioPopoverEnabled, statusTrioStyle, statusTrioScrollVolume, statusTrioSections, statusTrioLocation
        case archiveEnabled, archiveShortcut, archiveEngine, archivePresets, archiveDMGPolicy, archiveFinderMenu
        case downloadsEnabled, downloadsShortcut, downloadsEngine, downloadsDirectory, downloadsProxy, downloadsClipboard
        case localModelsEnabled, localModelsShortcut, localModelsGateway, localModelsRuntimes, localModelsMemory, localModelsAlma, localModelsDirectory
        case aiSessionsEnabled, aiSessionsShortcut, aiSessionsSkillGateway, aiSessionsNodes, aiSessionsBindInterface, aiSessionsToolsPrivacy
        case lockMicrophone, toggleMicMute, autoSwitchInputSource, inputSourceIndicator, keepAwake, presentationMode, presentationModeShortcut, quitGuard
        case clipboardEnabled, clipboardPhoneShare, clipboardShortcuts, maxItems, clipboardMaxDays, recordImages, clipboardKeepDuplicates, clipboardStripTracking, clipboardSnippetVariables, clipboardSnippetExpansion
        case clipboardHoverPreview, clipboardDefaultFilter, clipboardBatchSeparator
        case clipboardPastePlain, clipboardClickToPaste, clipboardKeepPlace, clipboardOpenPinned, clipboardRestorePreview
        case clipboardSyncEnabled, clipboardSyncDevices, clipboardSyncBindInterface, clipboardSyncAutoWrite, clipboardSyncFiles, clipboardSyncManualPeers
        case clipboardPrivacy, clipboardExcludedApps, clipboardBackup, showInFinder, clearHistory
        case grantAll, accessibility, inputMonitoring, pasteboardPermission, relaunch, quitApp, launchAtLogin, language, hideMenuBarIcon, openSettingsShortcut, configBackup, version
        case autoUpdate, stats
    }

    let id: ID
    let tab: SettingsTab
    /// 界面文字的键
    let title: String
    /// 额外的搜索词：同义词、英文、快捷键，不显示
    let keywords: String
    private let lowerTitles: [String]
    private let titlePinyin: PinyinIndex
    private let lowerKeywords: String
    private let keywordsPinyin: PinyinIndex

    init(id: ID, tab: SettingsTab, title: String, keywords: String) {
        self.id = id
        self.tab = tab
        self.title = title
        self.keywords = keywords
        self.lowerTitles = [title.lowercased(), Self.english(title).lowercased()]
        self.titlePinyin = PinyinIndex(text: title)
        self.lowerKeywords = keywords.lowercased()
        self.keywordsPinyin = PinyinIndex(text: keywords)
    }

    var localizedTitle: String { L(title) }

    /// 匹配程度，越大越靠前；0 表示不匹配。
    func score(_ query: String) -> Int {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return 0 }
        if lowerTitles.contains(where: { $0.hasPrefix(q) }) { return 4 }
        if lowerTitles.contains(where: { $0.contains(q) }) { return 3 }
        let term = PinyinIndex.Query(q)
        if titlePinyin.matches(term) { return 2 }
        if lowerKeywords.contains(q) || keywordsPinyin.matches(term) { return 1 }
        return 0
    }

    /// 英文译文，界面是中文时也要能用英文搜到
    private static let englishBundle = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))

    static func english(_ key: String) -> String {
        englishBundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    /// 剪贴板设置页内的分段映射，跳到共享项时自动切到“跨设备共享”分段。
    static func clipboardSection(for id: ID) -> ClipboardSettingsSection? {
        switch id {
        case .clipboardSyncEnabled, .clipboardSyncDevices, .clipboardSyncBindInterface, .clipboardSyncAutoWrite,
             .clipboardSyncFiles, .clipboardSyncManualPeers:
            return .sync
        case .clipboardEnabled, .clipboardPhoneShare, .clipboardShortcuts, .maxItems, .clipboardMaxDays,
             .recordImages, .clipboardKeepDuplicates, .clipboardStripTracking, .clipboardSnippetVariables,
             .clipboardSnippetExpansion, .clipboardHoverPreview, .clipboardDefaultFilter, .clipboardBatchSeparator,
             .clipboardPastePlain, .clipboardClickToPaste, .clipboardKeepPlace,
             .clipboardOpenPinned, .clipboardRestorePreview, .clipboardPrivacy, .clipboardExcludedApps,
             .clipboardBackup, .showInFinder, .clearHistory:
            return .history
        default:
            return nil
        }
    }
}

extension SettingsItem {
    // keywords: 后面是搜索用的词，不是界面文字
    static let all: [SettingsItem] = [
        .init(id: .captureEnabled, tab: .capture, title: "启用截图与贴图",
              keywords: "截图 截屏 启用 开关 贴图 screenshot capture enable toggle"),
        .init(id: .captureShortcuts, tab: .capture, title: "截图快捷键",
              keywords: "截图 截屏 识别屏幕文字 取字 screenshot capture screen text ocr"),
        .init(id: .captureScrollShortcut, tab: .capture, title: "滚动长截图快捷键",
              keywords: "长截图 滚动 拼接 快捷键 热键 scroll capture long screenshot shortcut hotkey"),
        .init(id: .captureColorShortcut, tab: .capture, title: "屏幕取色快捷键",
              keywords: "取色 吸管 颜色 放大镜 快捷键 热键 color picker eyedropper shortcut hotkey"),
        .init(id: .captureDetectElements, tab: .capture, title: "智能识别界面元素",
              keywords: "选区 元素 窗口 只框窗口 tab 自动识别 ui element window capture"),
        .init(id: .captureKeyHints, tab: .capture, title: "显示快捷键提示浮卡",
              keywords: "快捷键 提示 浮卡 key hints overlay f1 ?"),
        .init(id: .captureHistory, tab: .capture, title: "保留最近截图历史",
              keywords: "截图历史 回看 翻看 逗号 句号 capture history recent"),
        .init(id: .captureColorFormat, tab: .capture, title: "取色默认格式",
              keywords: "取色 放大镜 颜色 hex rgb hsl color picker format"),
        .init(id: .captureScreenPins, tab: .capture, title: "桌面贴图（F3）",
              keywords: "贴图 置顶 悬浮 桌面 f3 pin floating image text"),
        .init(id: .captureScrolling, tab: .capture, title: "长截图（滚动拼接）",
              keywords: "长截图 滚动 拼接 scrolling capture long screenshot"),
        .init(id: .captureRedaction, tab: .capture, title: "辅助打码（敏感信息识别）",
              keywords: "打码 脱敏 隐私 手机号 邮箱 身份证 银行卡 密钥 ip redact privacy mask"),
        .init(id: .captureCutout, tab: .capture, title: "一键抠图（去背景）",
              keywords: "抠图 去背景 透明 png 主体 cutout remove background vision"),
        .init(id: .captureBarcode, tab: .capture, title: "二维码 / 条码识别",
              keywords: "二维码 条形码 扫码 识别 qr barcode scan"),
        .init(id: .captureSaveDirectory, tab: .capture, title: "默认保存目录",
              keywords: "截图 保存 文件夹 路径 快速保存 自动保存 screenshot save folder directory"),
        .init(id: .captureLogical1x, tab: .capture, title: "按 1x 逻辑尺寸复制",
              keywords: "retina hidpi 1x 缩放 缩小 复制 图片 太大 微信 飞书 logical size copy scale"),
        .init(id: .captureTogglePins, tab: .capture, title: "显隐全部贴图",
              keywords: "贴图 隐藏 显示 一键 快捷键 热键 pin toggle show hide shortcut"),
        .init(id: .captureBeautifier, tab: .capture, title: "渐变背景美化",
              keywords: "美化 套壳 圆角 阴影 渐变 背景 预设 beautify mockup frame shadow gradient preset"),

        .init(id: .recordingEnabled, tab: .recording, title: "启用录屏与 GIF",
              keywords: "选区录屏 录屏 录制 视频 全屏录屏 mp4 gif 动图 screen record recording fullscreen enable"),
        .init(id: .recordingShortcut, tab: .recording, title: "录屏快捷键",
              keywords: "录屏 录制 视频 gif 快捷键 热键 screen record recording shortcut hotkey"),
        .init(id: .recordingFormat, tab: .recording, title: "默认格式",
              keywords: "录屏 默认格式 mp4 gif 动图 视频 format video"),
        .init(id: .recordingCursor, tab: .recording, title: "录制鼠标指针",
              keywords: "录屏 光标 鼠标 指针 显示指针 cursor mouse pointer recording"),
        .init(id: .recordingFPS, tab: .recording, title: "MP4 帧率",
              keywords: "录屏 帧率 fps 30 60 gif 10 12 15 时长 duration frame rate"),
        .init(id: .recordingSaveDirectory, tab: .recording, title: "默认保存目录",
              keywords: "录屏 保存 文件夹 路径 目录 save folder directory recording"),

        .init(id: .fileSearchEnabled, tab: .fileSearch, title: "文件搜索",
              keywords: "everything 系统功能 系统搜索 口语搜索 system features system search 搜索文件 查找 找文件 ctrl 连按 双击 file search find spotlight"),
        .init(id: .fileSearchBarSize, tab: .fileSearch, title: "搜索栏大小",
              keywords: "搜索栏 大小 尺寸 档位 大 中 小 宽 窄 字体 bar size small medium large compact"),
        .init(id: .fileIndex, tab: .fileSearch, title: "重新建立索引",
              keywords: "索引 收录 权限 桌面 文稿 下载 index rebuild permission"),
        .init(id: .quickCalculator, tab: .fileSearch, title: "内联计算器与换算",
              keywords: "计算器 算术 时间戳 timestamp 进制 hex bin 单位换算 px rem gb 日期 时区 大写金额 uuid 密码 ip calculator unit convert"),
        .init(id: .searchOpenWindows, tab: .fileSearch, title: "搜索已打开窗口",
              keywords: "窗口 切换 跳转 标题 找窗口 open windows switch jump focus"),
        .init(id: .searchSystemFeatures, tab: .fileSearch, title: "系统功能口语搜索",
              keywords: "系统设置 口语 拼音 蓝牙 网络 任务管理器 system settings natural language search"),
        .init(id: .systemQuickActions, tab: .fileSearch, title: "可执行系统快捷动作",
              keywords: "快捷动作 锁屏 深色模式 桌面图标 清空废纸篓 重启访达 推出磁盘 quick actions lock screen dark mode eject"),
        .init(id: .fileDialogJump, tab: .fileSearch, title: "打开/存储对话框快速跳转",
              keywords: "文件对话框 打开 保存 另存为 跳转 open save panel dialog jump"),

        .init(id: .fileContents, tab: .fileSearch, title: "搜索文件内容",
              keywords: "内容 全文 正文 文字 word excel ppt pdf csv json txt markdown 文档 表格 content full text"),
        .init(id: .contentEngine, tab: .fileSearch, title: "检索方式",
              keywords: "聚焦 系统聚焦 轻量 本地索引 省空间 省电 spotlight lightweight content index engine"),
        .init(id: .imageText, tab: .fileSearch, title: "认图片里的文字",
              keywords: "图片 截图 照片 识别 文字识别 ocr 扫描 扫描件 image screenshot photo scan"),
        .init(id: .externalDrives, tab: .fileSearch, title: "包括外接硬盘",
              keywords: "硬盘 移动硬盘 u盘 外接 ntfs drive volume external usb"),
        .init(id: .indexedLocations, tab: .fileSearch, title: "添加搜索目录…",
              keywords: "搜索范围 文件夹 共享 网络 NAS SMB search folder location network share"),

        .init(id: .translationEnabled, tab: .translation, title: "翻译",
              keywords: "翻译 中英 词典 划词 译文 translate translation dictionary fy fanyi"),
        .init(id: .translationSearchPrefix, tab: .translation, title: "搜索框 fy 快捷翻译",
              keywords: "搜索框 fy fanyi tr 翻译 前缀 快捷 translate search prefix"),
        .init(id: .translationContextMenu, tab: .translation, title: "选中文字右键翻译",
              keywords: "右键 选中 划词 菜单 服务 浮钮 right click context menu selection translate"),
        .init(id: .translationShortcuts, tab: .translation, title: "翻译快捷键",
              keywords: "翻译 快捷键 热键 划词翻译 translate shortcut hotkey selection"),
        .init(id: .translationLanguages, tab: .translation, title: "默认翻译语种",
              keywords: "语种 语言 中文 英文 日语 韩语 自动检测 language target source"),
        .init(id: .translationProvider, tab: .translation, title: "翻译引擎",
              keywords: "引擎 内置 google bing 必应 百度 baidu 腾讯 tencent tmt 有道 youdao 阿里 aliyun 彩云 caiyun openai deepl deepseek llama.cpp mlx 本地模型 硅基流动 siliconflow api key llm provider engine"),

        .init(id: .displayScale, tab: .display, title: "显示器缩放",
              keywords: "缩放 分辨率 文字大小 放大 屏幕 显示器 双屏 高分屏 scale scaling resolution text size monitor screen hidpi retina dpi"),
        .init(id: .refreshRate, tab: .display, title: "刷新率",
              keywords: "赫兹 hz 高刷 144 120 60 流畅 帧率 refresh rate fps monitor screen"),
        .init(id: .displayBrightness, tab: .display, title: "外接屏亮度与音量",
              keywords: "亮度 音量 调光 外接显示器 ddc ci 硬件 调暗 brightness volume external monitor dimming"),
        .init(id: .displayKeyboardControl, tab: .display, title: "外接屏键盘快捷键",
              keywords: "外接显示器 快捷键 亮度 音量 f14 f15 媒体键 brightness volume media keys keyboard external display"),
        .init(id: .displayInputSource, tab: .display, title: "外接屏输入源切换 (DDC/CI)",
              keywords: "输入源 切换 ddc ci hdmi displayport dp usbc type-c input source switch monitor"),
        .init(id: .displayProfiles, tab: .display, title: "显示方案",
              keywords: "显示方案 预设 多屏 办公 投屏 切换 display profile preset layout"),

        .init(id: .performanceEnabled, tab: .performance, title: "监控",
              keywords: "监控 性能监控 排序 顺序 菜单栏 状态栏 系统 占用 performance monitor stats order sort menu bar status"),
        .init(id: .performanceMenuBarStyle, tab: .performance, title: "菜单栏样式",
              keywords: "性能监控 状态栏 图表 图标 折线 menu bar style chart icon trend"),
        .init(id: .combinePerformanceProcessors, tab: .performance, title: "合并 CPU 和 GPU",
              keywords: "处理器 显卡 节省空间 图表 combine gpu cpu compact"),
        .init(id: .performanceRefreshInterval, tab: .performance, title: "刷新间隔",
              keywords: "性能监控 采样 频率 省电 耗电 电量 2秒 5秒 10秒 refresh interval rate power battery"),
        .init(id: .performanceEffects, tab: .performance, title: "浮窗特效",
              keywords: "特效 动效 动画 监控 浮窗 视觉 流畅 无特效 标准 灵动 effect animation motion popover glass"),
        .init(id: .cpuUsage, tab: .performance, title: "CPU",
              keywords: "处理器 占用 使用率 cpu processor usage load"),
        .init(id: .gpuUsage, tab: .performance, title: "GPU",
              keywords: "显卡 图形 占用 使用率 gpu graphics usage load"),
        .init(id: .memoryUsage, tab: .performance, title: "内存",
              keywords: "ram memory 占用 使用率"),
        .init(id: .chipTemperature, tab: .performance, title: "芯片温度",
              keywords: "电脑 发热 温度 传感器 cpu gpu temperature sensor heat"),
        .init(id: .networkSpeed, tab: .performance, title: "网速",
              keywords: "网络 速度 上传 下载 流量 宽带 network speed bandwidth upload download traffic"),
        .init(id: .bluetoothBattery, tab: .performance, title: "显示蓝牙外设电量",
              keywords: "蓝牙 耳机 airpods 鼠标 键盘 电量 电池 bluetooth battery peripheral"),
        .init(id: .listeningPorts, tab: .performance, title: "显示本机监听端口",
              keywords: "端口 监听 tcp 进程 占用 port listening network process"),
        .init(id: .performanceAlerts, tab: .performance, title: "资源与低电提醒",
              keywords: "通知 告警 警告 cpu 占用过高 内存紧张 低电量 alert notification warning threshold"),
        .init(id: .chargingMode, tab: .battery, title: "充电模式",
              keywords: "充电管理 电池管理 充电模式 限充 养护 航行 临时充满 aldente battery charging mode limit sailing top up"),
        .init(id: .chargingLimit, tab: .battery, title: "充电上限",
              keywords: "电池保护 限充 百分比 80% 70% 60% 90% charge limit threshold max battery health"),
        .init(id: .chargingSailing, tab: .battery, title: "航行补电下限",
              keywords: "航行模式 区间 滞回 补电 电池保护 sailing mode lower threshold hysteresis"),
        .init(id: .chargingDischarge, tab: .battery, title: "高于上限时自动放电",
              keywords: "强制放电 放电 高于上限 电源直供 discharge above limit adapter cutoff chie"),
        .init(id: .chargingHeatProtection, tab: .battery, title: "高温自动暂停充电",
              keywords: "高温暂停 高温保护 电池温度 过热 停充 heat protection thermal temperature pause charging"),
        .init(id: .chargingSleepPolicy, tab: .battery, title: "休眠时充电策略",
              keywords: "合盖 休眠 睡眠 保持限充 magsafe 指示灯 退出恢复 sleep policy lid close magsafe led restore"),
        .init(id: .chargingHelper, tab: .battery, title: "硬件控制服务",
              keywords: "授权 提权 守护进程 smc helper daemon uninstall 卸载 恢复默认"),
        .init(id: .statusTrioEnabled, tab: .statusTrio, title: "状态三合一",
              keywords: "status trio 三合一 菜单栏 状态栏 wifi 电池 电量 音量 蓝牙 快捷 控制中心 menu bar status icon"),
        .init(id: .statusTrioPlacement, tab: .statusTrio, title: "显示方式",
              keywords: "status trio 融入监控 合并监控 独立图标 监控栏 顺序 排序 位置 左侧 integrated monitor standalone placement order position left"),
        .init(id: .statusTrioPopoverEnabled, tab: .statusTrio, title: "点击展开四合一控制浮窗",
              keywords: "status trio 浮窗 弹窗 关闭浮窗 禁用浮窗 重合 popover control panel toggle"),
        .init(id: .statusTrioStyle, tab: .statusTrio, title: "图标样式与配色",
              keywords: "status trio 圆环 胶囊 尺寸 配色 蓝牙耳机 图标 icon style ring capsule size color"),
        .init(id: .statusTrioScrollVolume, tab: .statusTrio, title: "滚轮调节音量",
              keywords: "status trio 滚轮 音量 静音 步进 hud 中键 scroll wheel volume mute step"),
        .init(id: .statusTrioSections, tab: .statusTrio, title: "控制面板模块",
              keywords: "status trio 音频 麦克风 wifi 蓝牙 电池 排序 开关 sections audio bluetooth battery order"),
        .init(id: .statusTrioLocation, tab: .statusTrio, title: "Wi-Fi 名称（定位服务）",
              keywords: "status trio 定位 位置 权限 ssid wifi 名称 location permission privacy"),
        .init(id: .archiveEnabled, tab: .archive, title: "启用压缩与解压",
              keywords: "压缩 解压 7zip 7z zip rar tar tgz txz betterzip 打包 分卷 加密 archive extract compress"),
        .init(id: .archiveShortcut, tab: .archive, title: "打开压缩工作台快捷键",
              keywords: "压缩 工作台 快捷键 热键 archive shortcut hotkey"),
        .init(id: .archiveEngine, tab: .archive, title: "7zz 引擎状态",
              keywords: "7zip 7zz 引擎 下载 安装 路径 engine install"),
        .init(id: .archivePresets, tab: .archive, title: "访达右键默认压缩预设",
              keywords: "压缩预设 解压目录 分卷 加密 隐藏文件 preset extract compress default"),
        .init(id: .archiveDMGPolicy, tab: .archive, title: "DMG 与软件包策略",
              keywords: "dmg 磁盘镜像 app pkg 挂载 安装 关联 排除 容器 disk image mount install"),
        .init(id: .archiveFinderMenu, tab: .archive, title: "访达右键菜单",
              keywords: "右键 访达 扩展 菜单 压缩 解压 右键解压 右键压缩 finder context menu extension right click"),
        .init(id: .autoSwitchInputSource, tab: .inputSource, title: "按应用自动切换输入法",
              keywords: "输入法 自动切换 中英文 记忆 规则 input source method keyboard switch app"),
        .init(id: .inputSourceIndicator, tab: .inputSource, title: "光标旁显示输入法浮标",
              keywords: "输入法 浮标 提示 光标 中英 状态 input source indicator hud badge caret"),
        .init(id: .downloadsEnabled, tab: .downloads, title: "下载工具",
              keywords: "下载中心 下载工具 aria2 多线程 分片 断点续传 downloads engine"),
        .init(id: .downloadsShortcut, tab: .downloads, title: "打开下载中心快捷键",
              keywords: "下载 快捷键 热键 downloads shortcut hotkey"),
        .init(id: .downloadsEngine, tab: .downloads, title: "aria2c 引擎状态",
              keywords: "aria2 aria2c 引擎 homebrew 路径 回退 engine binary"),
        .init(id: .downloadsDirectory, tab: .downloads, title: "默认下载目录",
              keywords: "下载目录 保存位置 限速 带宽 downloads directory folder speed limit"),
        .init(id: .downloadsProxy, tab: .downloads, title: "代理模式",
              keywords: "代理 socks5 http https 直连 proxy download"),
        .init(id: .downloadsClipboard, tab: .downloads, title: "剪贴板链接轻量识别",
              keywords: "剪贴板 链接 识别 自动填入 clipboard url detect download"),
        .init(id: .localModelsEnabled, tab: .localModels, title: "本地模型",
              keywords: "本地模型 local model llama.cpp llama-server mlx gguf alma 工具模型 tool model"),
        .init(id: .localModelsGateway, tab: .localModels, title: "统一 OpenAI 兼容网关",
              keywords: "网关 gateway 11435 openai api local-tool local-vision"),
        .init(id: .localModelsShortcut, tab: .localModels, title: "打开本地模型工作台快捷键",
              keywords: "本地模型 快捷键 热键 local model shortcut hotkey"),
        .init(id: .localModelsRuntimes, tab: .localModels, title: "llama.cpp 与 MLX 推理引擎",
              keywords: "llama.cpp llama-server mlx vllm-mlx omlx mlx-lm mlx-vlm uv homebrew"),
        .init(id: .localModelsMemory, tab: .localModels, title: "空闲自动卸载推理进程",
              keywords: "内存回收 空闲卸载 统一内存 think 思考链 idle unload memory pressure"),
        .init(id: .localModelsAlma, tab: .localModels, title: "Alma 联动状态",
              keywords: "alma tool model vision model 同步 绑定 工具模型 视觉模型"),
        .init(id: .localModelsDirectory, tab: .localModels, title: "模型托管目录",
              keywords: "模型目录 扫描 镜像 hf-mirror hugging face modelscope 魔搭"),
        .init(id: .aiSessionsEnabled, tab: .aiSessions, title: "AI 记忆",
              keywords: "ai memory hub session 记忆 知识库 wiki 中枢 会话 跨设备 菜单栏 入口 开关 工作台 tailscale codex claude t3code alma antigravity skill menu bar"),
        .init(id: .aiSessionsShortcut, tab: .aiSessions, title: "打开 AI 记忆快捷键",
              keywords: "ai memory hub 记忆 中枢 会话 工作台 快捷键 热键 session workbench shortcut hotkey"),
        .init(id: .aiSessionsSkillGateway, tab: .aiSessions, title: "LLM Skill 与本地网关（AI 记忆窗口内）",
              keywords: "skill cli gateway 11436 prism-sessions prism-memory 网关 接口 agent 记忆 中枢 知识库 wiki 设置 独立窗口 settings"),
        .init(id: .aiSessionsNodes, tab: .aiSessions, title: "多机节点与服务发现（AI 记忆窗口内）",
              keywords: "tailscale bonjour lan 局域网 服务发现 蓝牙 节点 多机 多设备 配对 prism-node 同步 sync node pair discovery 记忆 中枢 设置 独立窗口 设备管理 settings"),
        .init(id: .aiSessionsBindInterface, tab: .aiSessions, title: "绑定网卡（AI 记忆窗口内）",
              keywords: "ai memory hub 记忆 中枢 会话 节点 worker 网卡 接口 绑定 tailscale vpn wifi 以太网 en0 utun bind interface network adapter 设置 独立窗口 settings"),
        .init(id: .aiSessionsToolsPrivacy, tab: .aiSessions, title: "采集工具、隐私脱敏与阅读导出（AI 记忆窗口内）",
              keywords: "codex claude t3code alma antigravity gemini opencode cursor windsurf pi amp hermes aider 去重 脱敏 排除路径 自定义目录 重建索引 markdown 接力 导出 记忆 中枢 知识库 wiki redact secret api key handoff export reading 设置 独立窗口 settings"),
        .init(id: .lockMicrophone, tab: .microphone, title: "锁定默认麦克风",
              keywords: "麦克风 蓝牙 耳机 airpods 音质 变糊 hfp 音频 输入 lock microphone audio input"),
        .init(id: .toggleMicMute, tab: .microphone, title: "全局静音快捷键",
              keywords: "麦克风 静音 闭麦 开会 快捷键 mute mic microphone shortcut"),
        .init(id: .keepAwake, tab: .keepAwake, title: "防休眠与亮屏保持",
              keywords: "防休眠 保持亮屏 咖啡 熬夜 息屏 锁屏 电池 应用 自动亮屏 keep awake caffeinate sleep display"),
        .init(id: .presentationMode, tab: .presentationMode, title: "演示/会议模式",
              keywords: "演示模式 演示 会议 投屏 亮屏 贴图 隐藏桌面 静音 麦克风 暂停剪贴板 presentation meeting mode"),
        .init(id: .presentationModeShortcut, tab: .presentationMode, title: "演示模式快捷键",
              keywords: "演示 会议 快捷键 热键 presentation meeting shortcut hotkey"),
        .init(id: .quitGuard, tab: .quitGuard, title: "防误触退出",
              keywords: "防误触 退出 command q cmd+q 双按 双击 长按 排除 确认 quit guard slow quit confirm"),

        .init(id: .clipboardEnabled, tab: .clipboard, title: "剪贴板历史",
              keywords: "win+v option+v ⌥v command+v cmd+v ⌘v clipboard history 历史 粘贴 复制记录"),
        .init(id: .clipboardPhoneShare, tab: .clipboard, title: "启用手机互传（扫码收发）",
              keywords: "手机互传 二维码 扫码 局域网 传图 传文件 qr code phone share lan"),
        .init(id: .clipboardShortcuts, tab: .clipboard, title: "全局纯文本粘贴",
              keywords: "快捷键 呼出 剪贴板 纯文本 去格式 无格式 shortcut hotkey plain text puretext"),
        .init(id: .maxItems, tab: .clipboard, title: "最多保存",
              keywords: "数量 条数 上限 limit count"),
        .init(id: .clipboardMaxDays, tab: .clipboard, title: "保留时间",
              keywords: "天数 过期 自动清理 期限 days expire retention"),
        .init(id: .recordImages, tab: .clipboard, title: "记录图片",
              keywords: "截图 图片 gif 动图 images screenshots"),
        .init(id: .clipboardKeepDuplicates, tab: .clipboard, title: "保留重复项",
              keywords: "重复 去重 ditto duplicates keep"),
        .init(id: .clipboardStripTracking, tab: .clipboard, title: "复制链接自动去追踪参数",
              keywords: "链接 网址 净化 清理 追踪 utm spm fbclid url clean tracking strip"),
        .init(id: .clipboardSnippetVariables, tab: .clipboard, title: "片段动态变量展开",
              keywords: "片段 模板 动态变量 日期 时间 uuid clipboard snippet variable template date time"),
        .init(id: .clipboardSnippetExpansion, tab: .clipboard, title: "全局快捷短语自动展开",
              keywords: "短语 触发词 缩写 自动展开 文本扩展 模板 snippet trigger expansion prefix"),
        .init(id: .clipboardHoverPreview, tab: .clipboard, title: "悬停预览浮窗",
              keywords: "悬停 预览 浮窗 鼠标 滚选 hover preview popup"),
        .init(id: .clipboardDefaultFilter, tab: .clipboard, title: "打开时默认显示栏",
              keywords: "默认 分类 分组 记住上次 栏位 default open filter tab group"),
        .init(id: .clipboardBatchSeparator, tab: .clipboard, title: "多选合并粘贴分隔符",
              keywords: "合并 批量 多选 分隔符 换行 逗号 batch paste separator"),
        .init(id: .clipboardPastePlain, tab: .clipboard, title: "默认粘贴为纯文本",
              keywords: "纯文本 去格式 格式 plain text formatting shift enter"),
        .init(id: .clipboardClickToPaste, tab: .clipboard, title: "单击直接粘贴",
              keywords: "单击 点击 粘贴 single click paste"),
        .init(id: .clipboardKeepPlace, tab: .clipboard, title: "粘贴后保持位置",
              keywords: "保持顺序 不置顶 已粘贴 keep place order"),
        .init(id: .clipboardOpenPinned, tab: .clipboard, title: "打开时默认钉住窗口",
              keywords: "钉住 置顶 连续粘贴 pin window always on top"),
        .init(id: .clipboardRestorePreview, tab: .clipboard, title: "再次打开时恢复预览",
              keywords: "预览 记住 展开 preview restore"),
        .init(id: .clipboardSyncEnabled, tab: .clipboard, title: "跨设备剪贴板共享",
              keywords: "同步 共享 多设备 windows winshun macshun prismkit 局域网 传文件 sync share cross device lan"),
        .init(id: .clipboardSyncDevices, tab: .clipboard, title: "我的设备",
              keywords: "配对 邀请码 设备 群组 密钥 连接 pair invite code group devices connect"),
        .init(id: .clipboardSyncBindInterface, tab: .clipboard, title: "绑定网卡",
              keywords: "网卡 接口 绑定 tailscale vpn wifi 以太网 en0 utun bind interface network adapter"),
        .init(id: .clipboardSyncAutoWrite, tab: .clipboard, title: "收到内容时自动写入系统剪贴板",
              keywords: "自动粘贴 覆盖 剪贴板 历史 auto write pasteboard"),
        .init(id: .clipboardSyncFiles, tab: .clipboard, title: "小文件自动预取",
              keywords: "文件 文件夹 传输 大文件 缓存 预下载 下载 提示 file transfer prefetch cache downloads"),
        .init(id: .clipboardSyncManualPeers, tab: .clipboard, title: "已保存的手动设备地址（Tailscale / 跨网段）",
              keywords: "tailscale zerotier vpn ip 端口 跨网段 manual peer host port"),
        .init(id: .clipboardPrivacy, tab: .clipboard, title: "只保存在这台电脑上",
              keywords: "隐私 本地 联网 账号 密码 privacy local password"),
        .init(id: .clipboardExcludedApps, tab: .clipboard, title: "不记录这些应用复制的内容",
              keywords: "黑名单 排除 忽略 应用 密码 exclude ignore apps blacklist"),
        .init(id: .clipboardBackup, tab: .clipboard, title: "备份与还原",
              keywords: "备份 还原 导出 导入 迁移 zip backup restore export import"),
        .init(id: .showInFinder, tab: .clipboard, title: "在 Finder 中显示",
              keywords: "文件夹 位置 folder location"),
        .init(id: .clearHistory, tab: .clipboard, title: "清空历史…",
              keywords: "删除 清除 clear delete erase"),

        .init(id: .grantAll, tab: .general, title: "一键授权",
              keywords: "权限 授权 permissions grant access"),
        .init(id: .accessibility, tab: .general, title: "辅助功能",
              keywords: "accessibility 设备控制和数据访问 device control 权限 permission"),
        .init(id: .inputMonitoring, tab: .general, title: "输入监控",
              keywords: "input monitoring 权限 permission"),
        .init(id: .pasteboardPermission, tab: .general, title: "读取剪贴板",
              keywords: "粘贴 始终允许 paste always allow 权限 permission"),
        .init(id: .relaunch, tab: .general, title: "重新启动 PrismKit",
              keywords: "重启 restart relaunch"),
        .init(id: .quitApp, tab: .general, title: "退出 PrismKit",
              keywords: "退出 关闭 结束 quit exit terminate"),
        .init(id: .launchAtLogin, tab: .general, title: "登录时自动启动",
              keywords: "开机 启动 自启 login startup boot"),
        .init(id: .language, tab: .general, title: "语言",
              keywords: "language english chinese 中文 英文 简体"),
        .init(id: .hideMenuBarIcon, tab: .general, title: "隐藏菜单栏图标",
              keywords: "隐藏 隐藏任务栏 隐藏任务栏图标 任务栏 状态栏 菜单栏 托盘 图标 静默 后台 无图标 hide menu bar status bar taskbar tray icon silent"),
        .init(id: .openSettingsShortcut, tab: .general, title: "打开设置快捷键",
              keywords: "设置 窗口 快捷键 热键 呼出 唤出 隐藏图标 open settings preferences shortcut hotkey"),
        .init(id: .configBackup, tab: .general, title: "配置备份与迁移",
              keywords: "配置 备份 迁移 导出 导入 json config backup export import migrate"),
        .init(id: .stats, tab: .general, title: "发送匿名统计",
              keywords: "统计 用户数 隐私 联网 上报 telemetry analytics privacy anonymous statistics"),
        .init(id: .version, tab: .general, title: "检查更新",
              keywords: "版本 version 关于 about 更新 升级 新版本 update upgrade github"),
        .init(id: .autoUpdate, tab: .general, title: "自动检查更新",
              keywords: "更新 升级 新版本 自动 update upgrade automatic github"),
    ]

    static var visibleAll: [SettingsItem] {
        InstallReport.endpoint(feed: Updater.feedURL) != nil ? all : all.filter { $0.id != .stats }
    }

    static func search(_ query: String) -> [SettingsItem] {
        visibleAll.map { ($0, $0.score(query)) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }
}

// MARK: - 跳到某一项

extension View {
    /// 设置里能被搜到的一行：搜索结果点过来时滚到这里，闪一下高亮。
    /// 传 nil 时什么也不做（同一组设置出现在好几处时，只让第一处能被搜到）。
    @ViewBuilder
    func settingsAnchor(_ id: SettingsItem.ID?) -> some View {
        if let id { modifier(SettingsAnchor(id: id)) } else { self }
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: SettingsItem.ID
    @EnvironmentObject private var selection: SettingsSelection

    func body(content: Content) -> some View {
        let active = selection.highlight == id
        content
            .id(id)
            .background(
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.statusSafeText.opacity(active ? 0.14 : 0))
                    .padding(2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .strokeBorder(PrismColors.statusSafeText.opacity(active ? 0.45 : 0), lineWidth: 1)
                    .padding(2)
                    .allowsHitTesting(false)
            )
            .animation(.easeOut(duration: 0.25), value: active)
    }
}

// MARK: - 搜索框

/// 侧栏搜索框：支持 ↑/↓ 选结果、Enter 打开当前选中项、Esc 清空；兼容中文输入法组字。
struct SettingsSearchField: View {
    @ObservedObject var selection: SettingsSelection
    var onMove: (Int) -> Void = { _ in }
    let onSubmit: () -> Void
    var onCancel: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme

    /// ⌘F 时让输入框获得焦点
    static var current: NSTextField? {
        SettingsSearchInput.current
    }

    var body: some View {
        let shape = Capsule(style: .continuous)

        HStack(spacing: PrismSpacing.xxSmallPlus) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(PrismColors.textSecondary)

            SettingsSearchInput(
                selection: selection,
                onMove: onMove,
                onSubmit: onSubmit,
                onCancel: onCancel
            )

            if selection.query.isEmpty {
                SettingsKeyCap(text: "⌘F")
                    .opacity(0.7)
            } else {
                Button {
                    selection.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(PrismColors.textTertiary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(L("清空搜索"))
                .accessibilityLabel(L("清空搜索"))
            }
        }
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, PrismSpacing.xxSmallPlus)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }
}

private struct SettingsSearchInput: NSViewRepresentable {
    @ObservedObject var selection: SettingsSelection
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    static weak var current: NSTextField?

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.placeholderString = L("搜索设置")
        field.delegate = context.coordinator
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        Self.current = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        let programmatic = selection.query != context.coordinator.lastSyncedText
        if programmatic {
            context.coordinator.lastSyncedText = selection.query
        }
        context.coordinator.isApplyingQuery = true
        field.applySearchQuery(selection.query, force: programmatic)
        context.coordinator.isApplyingQuery = false
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsSearchInput
        var lastSyncedText: String
        var isApplyingQuery = false

        init(_ parent: SettingsSearchInput) {
            self.parent = parent
            self.lastSyncedText = parent.selection.query
        }

        func controlTextDidChange(_ note: Notification) {
            guard !isApplyingQuery,
                  let field = note.object as? NSTextField,
                  let query = field.committedSearchQuery else { return }
            lastSyncedText = query
            guard query != parent.selection.query else { return }
            parent.selection.query = query
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMove(-1)
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMove(1)
                return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if !parent.selection.query.isEmpty {
                    parent.onCancel()
                    return true
                }
                control.window?.makeFirstResponder(nil)
                return true
            default:
                return false
            }
        }
    }
}

/// 侧栏里的搜索结果。
struct SettingsSearchResults: View {
    @ObservedObject var selection: SettingsSelection
    let results: [SettingsItem]
    let open: (SettingsItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if results.isEmpty {
                VStack(spacing: PrismSpacing.xSmall) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("没有找到相关设置"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
            } else {
                Text(L("匹配结果（%ld）", results.count))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, PrismSpacing.xSmall)
                    .padding(.top, 2)

                let clampedIndex = min(max(selection.selectedSearchIndex, 0), results.count - 1)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                let selected = index == clampedIndex
                                Button {
                                    selection.selectedSearchIndex = index
                                    open(item)
                                } label: {
                                    HoverReader { hovering in
                                        HStack(spacing: PrismSpacing.xSmall) {
                                            Group {
                                                if item.tab == .aiSessions {
                                                    AIHubBrandIconView(variant: .mono, size: 16, fallbackSymbol: item.tab.symbol)
                                                } else {
                                                    Image(systemName: item.tab.symbol)
                                                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                                }
                                            }
                                            .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                                            .frame(width: 18)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.localizedTitle)
                                                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                                    .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                                                    .lineLimit(1)
                                                Text("\(item.tab.group.title) · \(item.tab.title)")
                                                    .font(PrismTypography.metadata)
                                                    .foregroundStyle(PrismColors.textTertiary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, PrismSpacing.xSmall)
                                        .padding(.vertical, PrismSpacing.xxSmallPlus)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                                .fill(selected ? PrismColors.fillSecondary : (hovering ? PrismColors.surfaceCardHover : .clear))
                                        )
                                        .contentShape(Rectangle())
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                            }
                        }
                    }
                    .onChange(of: selection.selectedSearchIndex) {
                        let target = results[min(max(selection.selectedSearchIndex, 0), results.count - 1)].id
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }
}
