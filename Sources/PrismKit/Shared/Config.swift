// SPDX-License-Identifier: MIT

import Combine
import CoreGraphics
import Foundation

/// 键盘的布局，看紧挨空格键左边的键发出什么（K8）。
enum KeyboardLayoutKind: String, Codable, CaseIterable, Identifiable {
    /// 那个键发出 ⌥：普通模式的 Windows 键盘。Ctrl 键 = control，Win 键 = command，Alt 键 = option。
    case windows
    /// 那个键发出 ⌘：Mac 键盘，或切到 Mac 模式的 Windows 键盘。
    /// 按位置对应：control = Ctrl，option = Win，command（紧挨空格）= Alt。
    case mac

    var id: String { rawValue }
}

struct KeyboardConfig: Codable, Equatable {
    var layout: KeyboardLayoutKind = .windows
    var captureShortcut: WinShortcut?
    var captureTextShortcut: WinShortcut?
    /// 每把键盘的布局，键是 InputDevice.key。没识别过的键盘用上面的 `layout`。
    var layouts: [String: KeyboardLayoutKind] = [:]

    init() {}

    /// 某把键盘用哪种布局：学到过的按记录；苹果键盘一定是 ⌘ 紧挨空格；其他用默认值。
    func layout(for device: InputDevice?) -> KeyboardLayoutKind {
        guard let device else { return layout }
        if let known = layouts[device.key] { return known }
        return device.isApple ? .mac : layout
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = KeyboardConfig()
        layout = c.value(.layout, default: d.layout)
        captureShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .captureShortcut)
        captureTextShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .captureTextShortcut)
        layouts = c.value(.layouts, default: d.layouts)
    }
}

struct ClipboardSyncConfig: Codable, Equatable {
    /// 默认关闭，不开启时不初始化任何网络监听或局域网发现。
    var enabled = false
    /// 本机显示名称，留空时使用系统电脑名称。
    var deviceName = ""
    var syncText = true
    var syncImages = true
    var syncFiles = true
    /// 收到其他设备内容后自动写入本机系统剪贴板；关闭时仅加入剪贴板历史。
    var autoWritePasteboard = true
    /// 收到远端文件清单时在屏幕右上角弹出不抢焦点的轻量接收提示。
    var notifyIncomingFiles = true
    /// 开启共享后默认允许局域网或手动地址的设备发起 6 位码配对（仍需手动核对确认，内置频控）。
    var allowPairingRequests = true
    /// 小于等于该体积（MB）的远端文件自动后台预取并写入剪贴板；默认 0 表示仅手动接收。
    var autoDownloadFileLimitMB = 0
    /// 接收文件缓存上限（MB），超限时按最久未使用自动清理。
    var maxCacheMB = 2048
    /// 监听的 TCP 端口（默认 37219；0 表示自动分配）。
    var listenPort: UInt16 = SyncProtocol.defaultTCPPort
    /// 绑定监听与局域网广播的网卡 BSD 名称（例如 `en0`、`utun5`）；留空表示自动/全部网卡。
    var bindInterface = ""
    /// 手动添加的对端地址（`IP:端口` 或主机名），便于 Tailscale / 跨网段直连。
    var manualPeers: [String] = []
    /// 按设备 ID 单独覆盖是否自动写入系统剪贴板。
    var deviceAutoWriteOverrides: [String: Bool] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClipboardSyncConfig()
        enabled = c.value(.enabled, default: d.enabled)
        deviceName = c.value(.deviceName, default: d.deviceName)
        syncText = c.value(.syncText, default: d.syncText)
        syncImages = c.value(.syncImages, default: d.syncImages)
        syncFiles = c.value(.syncFiles, default: d.syncFiles)
        autoWritePasteboard = c.value(.autoWritePasteboard, default: d.autoWritePasteboard)
        notifyIncomingFiles = c.value(.notifyIncomingFiles, default: d.notifyIncomingFiles)
        allowPairingRequests = c.value(.allowPairingRequests, default: d.allowPairingRequests)
        autoDownloadFileLimitMB = min(max(c.value(.autoDownloadFileLimitMB, default: d.autoDownloadFileLimitMB), 0), 500)
        maxCacheMB = min(max(c.value(.maxCacheMB, default: d.maxCacheMB), 128), 20_480)
        listenPort = c.value(.listenPort, default: d.listenPort)
        bindInterface = c.value(.bindInterface, default: d.bindInterface).trimmingCharacters(in: .whitespacesAndNewlines)
        manualPeers = c.value(.manualPeers, default: d.manualPeers)
        deviceAutoWriteOverrides = c.value(.deviceAutoWriteOverrides, default: d.deviceAutoWriteOverrides)
    }
}

enum ClipboardBatchSeparator: String, Codable, CaseIterable {
    case newline, space, comma, tab, none

    var value: String {
        switch self {
        case .newline: "\n"
        case .space: " "
        case .comma: ", "
        case .tab: "\t"
        case .none: ""
        }
    }

    var title: String {
        switch self {
        case .newline: L("换行")
        case .space: L("空格")
        case .comma: L("逗号")
        case .tab: "Tab"
        case .none: L("不分隔")
        }
    }

    var next: Self {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

struct ClipboardConfig: Codable, Equatable {
    var enabled = true
    /// 最多保存多少条（固定与分组内的条目不算在内）。
    var maxItems = 200
    /// 最多保留多少天（0 表示不限；固定与分组内的条目不过期）。
    var maxDays = 0
    var recordImages = true
    /// 开启后每次复制单独成条（0.5 秒内的连续同内容写操作仍自动去抖）。
    var keepDuplicates = false
    /// 默认以纯文本粘贴（Shift+Enter 反过来保留格式粘贴）。
    var pastePlainByDefault = false
    /// 单击条目即粘贴（类似 Windows 原生剪贴板）。
    var clickToPaste = false
    /// 从历史粘贴后不将条目移到最前，并在条目上显示已粘贴标记。
    var keepPlaceOnPaste = false
    /// 打开剪贴板面板时默认钉住窗口，方便连续粘贴。
    var openPinned = false
    /// 再次打开剪贴板面板时恢复上次侧边预览状态。
    var restorePreview = false
    /// 自定义呼出剪贴板快捷键（留空时沿用默认 ⌥V / Win+V）。
    var openShortcut: WinShortcut?
    /// 全局纯文本粘贴快捷键（任意应用直接去除当前剪贴板格式并粘贴）。
    var pastePlainShortcut: WinShortcut?
    /// 不记录这些应用复制的内容（bundleID 列表）。
    var excludedApps: [String] = []
    /// 多选文字合并粘贴时的分隔符。
    var batchSeparator: ClipboardBatchSeparator = .newline
    /// 打开面板时默认显示的分类/分组标识（"all" / "text" / "links" / "images" / "files" / "pinned" / "last" / "group:<uuid>"）。
    var defaultOpenFilter = "all"
    /// 复制链接时自动移除常见的追踪参数（utm_*、spm、fbclid、vd_source 等）。
    var stripTrackingParameters = false
    /// 粘贴固定或分组内的片段时自动展开 {date} / {time} / {uuid} / {clipboard} 等变量。
    var enableSnippetVariables = true
    /// 在任意输入框敲出已绑定触发词（如 `;mail`）时自动展开对应片段。
    var enableGlobalSnippetExpansion = true
    /// 启用扫码传手机 / 局域网双向收发网页。
    var phoneShareEnabled = true
    /// 鼠标悬停在剪贴板条目上时弹出预览浮窗。
    var hoverPreviewEnabled = true
    var sync = ClipboardSyncConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClipboardConfig()
        enabled = c.value(.enabled, default: d.enabled)
        maxItems = min(max(c.value(.maxItems, default: d.maxItems), 10), 1000)
        maxDays = min(max(c.value(.maxDays, default: d.maxDays), 0), 3650)
        recordImages = c.value(.recordImages, default: d.recordImages)
        keepDuplicates = c.value(.keepDuplicates, default: d.keepDuplicates)
        pastePlainByDefault = c.value(.pastePlainByDefault, default: d.pastePlainByDefault)
        clickToPaste = c.value(.clickToPaste, default: d.clickToPaste)
        keepPlaceOnPaste = c.value(.keepPlaceOnPaste, default: d.keepPlaceOnPaste)
        openPinned = c.value(.openPinned, default: d.openPinned)
        restorePreview = c.value(.restorePreview, default: d.restorePreview)
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        pastePlainShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .pastePlainShortcut)
        excludedApps = c.value(.excludedApps, default: d.excludedApps)
        batchSeparator = c.value(.batchSeparator, default: d.batchSeparator)
        defaultOpenFilter = c.value(.defaultOpenFilter, default: d.defaultOpenFilter)
        stripTrackingParameters = c.value(.stripTrackingParameters, default: d.stripTrackingParameters)
        enableSnippetVariables = c.value(.enableSnippetVariables, default: d.enableSnippetVariables)
        enableGlobalSnippetExpansion = c.value(.enableGlobalSnippetExpansion, default: d.enableGlobalSnippetExpansion)
        phoneShareEnabled = c.value(.phoneShareEnabled, default: d.phoneShareEnabled)
        hoverPreviewEnabled = c.value(.hoverPreviewEnabled, default: d.hoverPreviewEnabled)
        sync = c.value(.sync, default: d.sync)
    }
}

enum FileContentSearchEngine: String, Codable, CaseIterable, Identifiable {
    /// 借用系统聚焦（Spotlight / MDQuery）轻量模式（默认）：零额外磁盘占用、零后台读取与 OCR 耗电
    case spotlight
    /// 本地 SQLite FTS5 全文索引与子进程 OCR（支持外接盘、GBK 文本、扫描版 PDF 及完整匹配行预览）
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotlight: L("系统聚焦（轻量）")
        case .local: L("本地索引")
        }
    }
}

enum FileSearchBarSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: L("小")
        case .medium: L("中")
        case .large: L("大")
        }
    }

    var compactWidth: CGFloat {
        switch self {
        case .small: 540
        case .medium: 640
        case .large: 760
        }
    }

    var capsuleHeight: CGFloat {
        switch self {
        case .small: 46
        case .medium: 56
        case .large: 66
        }
    }

    var expandedSearchHeight: CGFloat {
        switch self {
        case .small: 46
        case .medium: 54
        case .large: 62
        }
    }

    var compactFontSize: CGFloat {
        switch self {
        case .small: 16
        case .medium: 19
        case .large: 22
        }
    }

    var expandedFontSize: CGFloat {
        switch self {
        case .small: 15.5
        case .medium: 17.5
        case .large: 19.5
        }
    }

    var panelCornerRadius: CGFloat {
        switch self {
        case .small: 14
        case .medium: 16
        case .large: 18
        }
    }

    var compactHorizontalPadding: CGFloat {
        switch self {
        case .small: 13
        case .medium: 16
        case .large: 18
        }
    }
}

struct FileSearchConfig: Codable, Equatable {
    /// F1：连按两下 Ctrl 呼出文件搜索
    var enabled = true
    /// 用过一次文件搜索之后才在启动时建立索引：第一次扫描“桌面”“文稿”“下载”时系统会询问权限，
    /// 放在用户自己打开文件搜索的时候问，而不是一启动就弹出来。
    var activated = false
    /// 也搜索外接硬盘
    var includeExternalDrives = true
    var indexedLocations: [FileSearchLocation] = []
    /// F2：也按文件内容搜（文本、代码、Word、Excel、PowerPoint、PDF）
    var searchContents = true
    /// F2：全文检索引擎（系统聚焦轻量模式 vs 本地索引）
    var contentEngine: FileContentSearchEngine = .spotlight
    /// 也认图片（截图、照片）和扫描版 PDF 里的文字
    var searchImageText = true
    /// 在搜索框顶部支持内联计算器、时间戳、进制与常用单位换算
    var quickCalculator = true
    /// 在文件搜索中同时检索当前打开的窗口标题并一键跳转
    var searchOpenWindows = true
    /// 在搜索框支持按口语、功能名或 Windows 叫法搜索 macOS 系统设置与实用工具
    var searchSystemFeatures = true
    /// 允许直接在文件搜索框中执行系统快捷动作（锁屏、切换深色模式等）
    var enableSystemQuickActions = true
    /// 当打开/存储文件对话框位于前台时，呼出搜索可直接跳转到选定目录
    var fileDialogJump = true
    /// 悬浮搜索栏尺寸档位（小 / 中 / 大，默认中）
    var barSize: FileSearchBarSize = .medium

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FileSearchConfig()
        enabled = c.value(.enabled, default: d.enabled)
        activated = c.value(.activated, default: d.activated)
        includeExternalDrives = c.value(.includeExternalDrives, default: d.includeExternalDrives)
        indexedLocations = c.value(.indexedLocations, default: d.indexedLocations)
        searchContents = c.value(.searchContents, default: d.searchContents)
        contentEngine = c.value(.contentEngine, default: d.contentEngine)
        searchImageText = c.value(.searchImageText, default: d.searchImageText)
        quickCalculator = c.value(.quickCalculator, default: d.quickCalculator)
        searchOpenWindows = c.value(.searchOpenWindows, default: d.searchOpenWindows)
        searchSystemFeatures = c.value(.searchSystemFeatures, default: d.searchSystemFeatures)
        enableSystemQuickActions = c.value(.enableSystemQuickActions, default: d.enableSystemQuickActions)
        fileDialogJump = c.value(.fileDialogJump, default: d.fileDialogJump)
        barSize = c.value(.barSize, default: d.barSize)
    }

    mutating func addIndexedLocation(_ location: FileSearchLocation) {
        guard !indexedLocations.contains(where: { $0.matches(location) }) else { return }
        indexedLocations.append(location)
    }
}

struct UpdateConfig: Codable, Equatable {
    /// 定期到 GitHub 看有没有新版本（见 Updater）
    var automatic = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        automatic = c.value(.automatic, default: UpdateConfig().automatic)
    }
}

enum PerformanceMenuBarStyle: String, Codable, CaseIterable {
    case text, icons, trend

    var title: String {
        switch self {
        case .text: L("文字读数")
        case .icons: L("纯图标仪表")
        case .trend: L("折线走势")
        }
    }
}

enum PerformanceRefreshInterval: Int, Codable, CaseIterable {
    case twoSeconds = 2
    case fiveSeconds = 5
    case tenSeconds = 10

    var title: String {
        switch self {
        case .twoSeconds: L("每 2 秒")
        case .fiveSeconds: L("每 5 秒")
        case .tenSeconds: L("每 10 秒")
        }
    }
}

enum PerformanceEffectLevel: String, Codable, CaseIterable, Identifiable {
    case off, standard, vivid

    var id: Self { self }

    var title: String {
        switch self {
        case .off: L("无特效")
        case .standard: L("标准")
        case .vivid: L("灵动")
        }
    }

    var summary: String {
        switch self {
        case .off: L("关闭监控浮窗动画与过渡特效，切换即时响应")
        case .standard: L("保留平滑开关、淡入切换与柱图缓动，兼顾稳定与流畅")
        case .vivid: L("开启完整弹性过渡、数字滚动与交互玻璃光效")
        }
    }
}

struct PerformanceConfig: Codable, Equatable {
    /// 仅包含影响菜单栏渲染外观的配置项（不含刷新间隔），避免调整采样周期时触发多余重绘。
    struct VisualSignature: Equatable {
        let enabled: Bool
        let cpu: Bool
        let gpu: Bool
        let memory: Bool
        let temperature: Bool
        let network: Bool
        let order: [PerformanceMetric]
        let menuBarStyle: PerformanceMenuBarStyle
        let combineProcessors: Bool
        let hideBrandIcon: Bool
    }

    var enabled = true
    var cpu = true
    var gpu = false
    var memory = true
    var temperature = false
    var network = false
    var order: [PerformanceMetric] = PerformanceMetric.allCases
    var menuBarStyle: PerformanceMenuBarStyle = .text
    var combineProcessors = true
    var hideBrandIcon = true
    var refreshInterval: PerformanceRefreshInterval = .fiveSeconds
    var effectLevel: PerformanceEffectLevel = .standard
    /// 在监控浮窗的“硬件”页显示已连接蓝牙外设的电量（仅打开浮窗时本机读取）
    var showBluetoothBattery = true
    /// 在监控浮窗的“网络”页显示本机监听 TCP 端口列表与一键终止占用进程
    var showListeningPorts = true
    /// 可选系统通知提醒（持续高 CPU、内存紧张、蓝牙外设低电量）
    var alertsEnabled = false
    /// CPU 持续高于该阈值百分比时提醒（50–99）
    var cpuAlertThreshold = 85
    /// 蓝牙外设电量低于或等于该阈值时提醒（5–40）
    var bluetoothLowBatteryThreshold = 15
    /// 监控浮窗九宫格「常用工具」页自定义排序（存储 PopoverLauncherTool rawValue；空数组表示默认顺序）
    var launcherPrimaryOrder: [String] = []
    /// 监控浮窗九宫格「屏幕扩展」页自定义排序（存储 PopoverLauncherTool rawValue；空数组表示默认顺序）
    var launcherScreenOrder: [String] = []

    static func normalizedOrder(_ raw: [PerformanceMetric]) -> [PerformanceMetric] {
        var result: [PerformanceMetric] = []
        result.reserveCapacity(PerformanceMetric.allCases.count)
        for metric in raw where !result.contains(metric) {
            result.append(metric)
        }
        for metric in PerformanceMetric.allCases where !result.contains(metric) {
            result.append(metric)
        }
        return result
    }

    mutating func moveMetric(_ metric: PerformanceMetric, offset: Int) {
        var current = Self.normalizedOrder(order)
        guard let index = current.firstIndex(of: metric) else { return }
        let target = index + offset
        guard current.indices.contains(target) else { return }
        current.swapAt(index, target)
        order = current
    }

    mutating func moveMetrics(from source: IndexSet, to destination: Int) {
        var current = Self.normalizedOrder(order)
        let moving = source.sorted().compactMap { current.indices.contains($0) ? current[$0] : nil }
        guard !moving.isEmpty else { return }
        for index in source.sorted(by: >) where current.indices.contains(index) {
            current.remove(at: index)
        }
        let adjusted = destination - source.filter { $0 < destination }.count
        let insertion = min(max(0, adjusted), current.count)
        current.insert(contentsOf: moving, at: insertion)
        order = current
    }

    var visualSignature: VisualSignature {
        VisualSignature(
            enabled: enabled,
            cpu: cpu,
            gpu: gpu,
            memory: memory,
            temperature: temperature,
            network: network,
            order: Self.normalizedOrder(order),
            menuBarStyle: menuBarStyle,
            combineProcessors: combineProcessors,
            hideBrandIcon: hideBrandIcon
        )
    }

    func isMetricEnabled(_ metric: PerformanceMetric) -> Bool {
        switch metric {
        case .cpu: cpu
        case .gpu: gpu
        case .memory: memory
        case .temperature: temperature
        case .network: network
        }
    }

    var metrics: [PerformanceMetric] {
        Self.normalizedOrder(order).filter(isMetricEnabled)
    }

    var isActive: Bool { enabled && !metrics.isEmpty }
    var canCombineProcessors: Bool { menuBarStyle != .text && cpu && gpu }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PerformanceConfig()
        enabled = c.value(.enabled, default: d.enabled)
        cpu = c.value(.cpu, default: d.cpu)
        gpu = c.value(.gpu, default: d.gpu)
        memory = c.value(.memory, default: d.memory)
        temperature = c.value(.temperature, default: d.temperature)
        network = c.value(.network, default: d.network)
        let rawOrder = c.value(.order, default: d.order.map(\.rawValue))
            .compactMap(PerformanceMetric.init(rawValue:))
        order = Self.normalizedOrder(rawOrder)
        menuBarStyle = c.value(.menuBarStyle, default: d.menuBarStyle)
        combineProcessors = c.value(.combineProcessors, default: d.combineProcessors)
        hideBrandIcon = true
        refreshInterval = c.value(.refreshInterval, default: d.refreshInterval)
        effectLevel = c.value(.effectLevel, default: d.effectLevel)
        showBluetoothBattery = c.value(.showBluetoothBattery, default: d.showBluetoothBattery)
        showListeningPorts = c.value(.showListeningPorts, default: d.showListeningPorts)
        alertsEnabled = c.value(.alertsEnabled, default: d.alertsEnabled)
        cpuAlertThreshold = min(max(c.value(.cpuAlertThreshold, default: d.cpuAlertThreshold), 50), 99)
        bluetoothLowBatteryThreshold = min(max(c.value(.bluetoothLowBatteryThreshold, default: d.bluetoothLowBatteryThreshold), 5), 40)
        launcherPrimaryOrder = c.value(.launcherPrimaryOrder, default: d.launcherPrimaryOrder)
        launcherScreenOrder = c.value(.launcherScreenOrder, default: d.launcherScreenOrder)
    }
}

struct CaptureConfig: Codable, Equatable {
    /// 启用截图与桌面贴图功能。
    var enabled = true
    /// 截图默认保存目录（留空时 ⌘S 打开“另存为”对话框；设置后 ⌘S 静默保存，⇧⌘S 另存为）。
    var saveDirectory = ""
    /// 复制截图或贴图时按 1x 逻辑像素尺寸输出（避免在 HiDPI 屏上粘贴到聊天框过大）。
    var copyAtLogical1x = false
    /// 全局一键隐藏/显示所有桌面贴图快捷键（留空时不占用按键）。
    var togglePinsShortcut: WinShortcut?
    /// 截图美化预设标识（"macOS" / "sunset" / "ocean" / "graphite" / "paper" / "adaptive"）。
    var beautifierPreset = "macOS"
    /// 自动识别窗口内的按钮/面板等界面元素（关闭即只框窗口）。
    var detectUIElements = true
    /// 截图时在角落显示常用快捷键提示浮卡。
    var showKeyHints = true
    /// 取色默认格式（HEX / RGB / HSL）。
    var defaultColorFormat: CaptureColorFormat = .hex
    /// 保留最近几次截图画面以便通过 , / . 回看。
    var keepCaptureHistory = true
    /// 启用桌面悬浮贴图功能（F3 与剪贴板贴图）。
    var enableScreenPins = true
    /// 启用滚动拼接长截图功能（⌘L）。
    var enableScrollingCapture = true
    /// 启用选区 MP4 / GIF 录屏功能。
    var enableAreaRecording = true
    /// 启用本地敏感信息辅助打码功能。
    var enableSmartRedaction = true
    /// 启用本地 Vision 一键抠图（去背景）功能。
    var enableCutout = true
    /// 启用截图与剪贴板中的二维码/条码识别功能。
    var enableBarcodeScan = true
    /// 启用渐变背景美化功能。
    var enableBeautifier = true
    /// 可选。直接开始滚动长截图的全局快捷键。
    var scrollCaptureShortcut: WinShortcut?
    /// 可选。直接进入屏幕取色放大镜的全局快捷键。
    var colorPickerShortcut: WinShortcut?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptureConfig()
        enabled = c.value(.enabled, default: d.enabled)
        saveDirectory = c.value(.saveDirectory, default: d.saveDirectory)
        copyAtLogical1x = c.value(.copyAtLogical1x, default: d.copyAtLogical1x)
        togglePinsShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .togglePinsShortcut)
        beautifierPreset = c.value(.beautifierPreset, default: d.beautifierPreset)
        detectUIElements = c.value(.detectUIElements, default: d.detectUIElements)
        showKeyHints = c.value(.showKeyHints, default: d.showKeyHints)
        defaultColorFormat = c.value(.defaultColorFormat, default: d.defaultColorFormat)
        keepCaptureHistory = c.value(.keepCaptureHistory, default: d.keepCaptureHistory)
        enableScreenPins = c.value(.enableScreenPins, default: d.enableScreenPins)
        enableScrollingCapture = c.value(.enableScrollingCapture, default: d.enableScrollingCapture)
        enableAreaRecording = c.value(.enableAreaRecording, default: d.enableAreaRecording)
        enableSmartRedaction = c.value(.enableSmartRedaction, default: d.enableSmartRedaction)
        enableCutout = c.value(.enableCutout, default: d.enableCutout)
        enableBarcodeScan = c.value(.enableBarcodeScan, default: d.enableBarcodeScan)
        enableBeautifier = c.value(.enableBeautifier, default: d.enableBeautifier)
        scrollCaptureShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .scrollCaptureShortcut)
        colorPickerShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .colorPickerShortcut)
    }
}

enum RecordingFormatOption: String, Codable, CaseIterable, Identifiable {
    case mp4
    case gif

    var id: Self { self }

    var title: String {
        switch self {
        case .mp4: "MP4"
        case .gif: "GIF"
        }
    }
}

struct RecordingConfig: Codable, Equatable {
    var enabled = true
    var shortcut: WinShortcut?
    var defaultFormat: RecordingFormatOption = .mp4
    var saveDirectory = ""
    var showsCursor = true
    var mp4FPS = 30
    var gifFPS = 12
    var gifMaxDuration = 60

    static let supportedMP4FPS = [30, 60]
    static let supportedGIFFPS = [10, 12, 15]
    static let supportedGIFMaxDurations = [30, 60, 120]

    static func normalizedOption(_ raw: Int, among allowed: [Int], fallback: Int) -> Int {
        if allowed.contains(raw) { return raw }
        return allowed.min { abs($0 - raw) < abs($1 - raw) } ?? fallback
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RecordingConfig()
        enabled = c.value(.enabled, default: d.enabled)
        shortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .shortcut)
        defaultFormat = c.value(.defaultFormat, default: d.defaultFormat)
        saveDirectory = c.value(.saveDirectory, default: d.saveDirectory)
        showsCursor = c.value(.showsCursor, default: d.showsCursor)
        mp4FPS = Self.normalizedOption(c.value(.mp4FPS, default: d.mp4FPS), among: Self.supportedMP4FPS, fallback: d.mp4FPS)
        gifFPS = Self.normalizedOption(c.value(.gifFPS, default: d.gifFPS), among: Self.supportedGIFFPS, fallback: d.gifFPS)
        gifMaxDuration = Self.normalizedOption(
            c.value(.gifMaxDuration, default: d.gifMaxDuration),
            among: Self.supportedGIFMaxDurations,
            fallback: d.gifMaxDuration
        )
    }
}

struct GeneralConfig: Codable, Equatable {
    /// 彻底隐藏顶部菜单栏中的 PrismKit 图标（含监控读数），仅在后台运行。
    var hideMenuBarIcon = false
    /// 全局打开设置窗口的快捷键（留空时不占用任何按键）。
    var openSettingsShortcut: WinShortcut?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneralConfig()
        hideMenuBarIcon = c.value(.hideMenuBarIcon, default: d.hideMenuBarIcon)
        openSettingsShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openSettingsShortcut)
    }
}

enum QuitGuardMode: String, Codable, CaseIterable, Identifiable {
    case doubleTap
    case hold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .doubleTap: L("连续按两次 ⌘Q")
        case .hold: L("长按 ⌘Q 0.5 秒")
        }
    }
}

enum PresentationMicBehavior: String, Codable, CaseIterable, Equatable, Sendable {
    case keep
    case mute
    case forceLock
}

struct SystemEnhancementsConfig: Codable, Equatable {
    /// 锁定默认麦克风，阻止蓝牙耳机（HFP）或会议软件抢占输入导致音质变糊。
    var lockMicrophoneEnabled = false
    /// 锁定的麦克风 UID；留空表示“自动防蓝牙降音质（优先内置麦克风）”。
    var lockedMicrophoneUID = ""
    /// 全局一键静音/取消静音默认麦克风快捷键。
    var toggleMicMuteShortcut: WinShortcut?
    /// 切换应用时自动切换输入法。
    var autoSwitchInputSourceEnabled = false
    /// 开启后自动记住每个应用上次使用的输入法（未配置固定规则的应用生效）。
    var rememberInputSourcePerApp = true
    /// 按应用固定输入法规则：bundleID -> inputSourceID。
    var appInputSourceRules: [String: String] = [:]
    /// 切换应用或切换输入法时，在光标或鼠标旁显示极简中/英状态浮标。
    var inputSourceIndicatorEnabled = false
    /// 防休眠在使用电池供电时自动停止。
    var keepAwakeStopOnBattery = true
    /// 指定前台运行或启动时自动开启防休眠的应用 bundleID 列表。
    var keepAwakeApps: [String] = []
    /// 防误触退出（拦截单次 ⌘Q，需双击或长按确认）。
    var quitGuardEnabled = false
    /// 防误触退出触发方式。
    var quitGuardMode: QuitGuardMode = .doubleTap
    /// 不启用防误触退出的排除应用 bundleID 列表。
    var quitGuardExcludedApps: [String] = []
    /// 启用一键演示/会议模式。
    var presentationModeEnabled = true
    /// 演示模式：保持屏幕唤醒。
    var presentationKeepAwake = true
    /// 演示模式：隐藏所有桌面贴图。
    var presentationHidePins = true
    /// 演示模式：暂停剪贴板历史记录。
    var presentationPauseClipboard = true
    /// 演示模式：隐藏桌面文件与磁盘图标。
    var presentationHideDesktopIcons = false
    /// 演示模式：麦克风静音/锁定策略。
    var presentationMicBehavior: PresentationMicBehavior = .keep
    /// 全局切换演示/会议模式快捷键。
    var togglePresentationModeShortcut: WinShortcut?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SystemEnhancementsConfig()
        lockMicrophoneEnabled = c.value(.lockMicrophoneEnabled, default: d.lockMicrophoneEnabled)
        lockedMicrophoneUID = c.value(.lockedMicrophoneUID, default: d.lockedMicrophoneUID)
        toggleMicMuteShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .toggleMicMuteShortcut)
        autoSwitchInputSourceEnabled = c.value(.autoSwitchInputSourceEnabled, default: d.autoSwitchInputSourceEnabled)
        rememberInputSourcePerApp = c.value(.rememberInputSourcePerApp, default: d.rememberInputSourcePerApp)
        appInputSourceRules = c.value(.appInputSourceRules, default: d.appInputSourceRules)
        inputSourceIndicatorEnabled = c.value(.inputSourceIndicatorEnabled, default: d.inputSourceIndicatorEnabled)
        keepAwakeStopOnBattery = c.value(.keepAwakeStopOnBattery, default: d.keepAwakeStopOnBattery)
        keepAwakeApps = c.value(.keepAwakeApps, default: d.keepAwakeApps)
        quitGuardEnabled = c.value(.quitGuardEnabled, default: d.quitGuardEnabled)
        quitGuardMode = c.value(.quitGuardMode, default: d.quitGuardMode)
        quitGuardExcludedApps = c.value(.quitGuardExcludedApps, default: d.quitGuardExcludedApps)
        presentationModeEnabled = c.value(.presentationModeEnabled, default: d.presentationModeEnabled)
        presentationKeepAwake = c.value(.presentationKeepAwake, default: d.presentationKeepAwake)
        presentationHidePins = c.value(.presentationHidePins, default: d.presentationHidePins)
        presentationPauseClipboard = c.value(.presentationPauseClipboard, default: d.presentationPauseClipboard)
        presentationHideDesktopIcons = c.value(.presentationHideDesktopIcons, default: d.presentationHideDesktopIcons)
        presentationMicBehavior = c.value(.presentationMicBehavior, default: d.presentationMicBehavior)
        togglePresentationModeShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .togglePresentationModeShortcut)
    }
}

struct DisplayProfileEntry: Codable, Equatable, Hashable {
    var displayName: String
    var vendorID: UInt32
    var modelID: UInt32
    var width: Int
    var height: Int
    var isHiDPI: Bool
    var refreshRate: Double
}

struct DisplayProfile: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var entries: [DisplayProfileEntry]

    init(id: UUID = UUID(), name: String, entries: [DisplayProfileEntry]) {
        self.id = id
        self.name = name
        self.entries = entries
    }
}

struct DisplayConfig: Codable, Equatable {
    var profiles: [DisplayProfile] = []
    /// 软件调光兜底亮度（displayKey -> 0.0...1.0，1.0 表示原亮度无遮罩）。
    var softwareDimLevels: [String: Double] = [:]
    /// 光标位于外接屏时，使用键盘亮度键调节该外接屏亮度（DDC/CI 或软件调光）。
    var keyboardBrightnessControlEnabled = true
    /// 光标位于支持 DDC 音量的外接屏时，使用键盘音量键调节外接屏音量。
    var keyboardVolumeControlEnabled = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DisplayConfig()
        profiles = c.value(.profiles, default: d.profiles)
        softwareDimLevels = c.value(.softwareDimLevels, default: d.softwareDimLevels)
        keyboardBrightnessControlEnabled = c.value(.keyboardBrightnessControlEnabled, default: d.keyboardBrightnessControlEnabled)
        keyboardVolumeControlEnabled = c.value(.keyboardVolumeControlEnabled, default: d.keyboardVolumeControlEnabled)
    }
}

struct ArchiveConfig: Codable, Equatable {
    var enabled = true
    var finderContextMenuEnabled = true
    var openShortcut: WinShortcut?
    var customEnginePath = ""
    var defaultCompressPresetID = ArchiveCompressPreset.standardZipID
    var defaultExtractDestinationMode: ArchiveExtractDestinationMode = .sameFolderSmart
    var customExtractDirectory = ""
    var moveArchiveToTrashAfterExtract = false
    var autoOpenDestinationAfterExtract = true
    var excludeSystemHiddenFiles = true
    var dmgOpenBehavior: ArchiveDMGOpenBehavior = .smartWorkbench
    var appArchiveBehavior: ArchiveAppArchiveBehavior = .promptInstall
    var associateDiskImages = false
    var compressPresets: [ArchiveCompressPreset] = ArchiveCompressPreset.builtInDefaults
    var extractPresets: [ArchiveExtractPreset] = ArchiveExtractPreset.builtInDefaults
    var recentArchives: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ArchiveConfig()
        enabled = c.value(.enabled, default: d.enabled)
        finderContextMenuEnabled = c.value(.finderContextMenuEnabled, default: d.finderContextMenuEnabled)
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        customEnginePath = c.value(.customEnginePath, default: d.customEnginePath)
        defaultCompressPresetID = c.value(.defaultCompressPresetID, default: d.defaultCompressPresetID)
        defaultExtractDestinationMode = c.value(.defaultExtractDestinationMode, default: d.defaultExtractDestinationMode)
        customExtractDirectory = c.value(.customExtractDirectory, default: d.customExtractDirectory)
        moveArchiveToTrashAfterExtract = c.value(.moveArchiveToTrashAfterExtract, default: d.moveArchiveToTrashAfterExtract)
        autoOpenDestinationAfterExtract = c.value(.autoOpenDestinationAfterExtract, default: d.autoOpenDestinationAfterExtract)
        excludeSystemHiddenFiles = c.value(.excludeSystemHiddenFiles, default: d.excludeSystemHiddenFiles)
        dmgOpenBehavior = c.value(.dmgOpenBehavior, default: d.dmgOpenBehavior)
        appArchiveBehavior = c.value(.appArchiveBehavior, default: d.appArchiveBehavior)
        associateDiskImages = c.value(.associateDiskImages, default: d.associateDiskImages)
        let loadedCompress = c.value(.compressPresets, default: d.compressPresets)
        compressPresets = loadedCompress.isEmpty ? d.compressPresets : loadedCompress
        let loadedExtract = c.value(.extractPresets, default: d.extractPresets)
        extractPresets = loadedExtract.isEmpty ? d.extractPresets : loadedExtract
        recentArchives = c.value(.recentArchives, default: d.recentArchives)
    }

    mutating func recordRecentArchive(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentArchives.removeAll { $0 == trimmed }
        recentArchives.insert(trimmed, at: 0)
        if recentArchives.count > 20 {
            recentArchives = Array(recentArchives.prefix(20))
        }
    }
}

enum StatusTrioIconStyle: String, Codable, CaseIterable, Identifiable {
    case ring
    case capsule

    var id: Self { self }

    var title: String {
        switch self {
        case .ring: L("圆环三合一")
        case .capsule: L("紧凑胶囊")
        }
    }
}

enum StatusTrioIconSize: String, Codable, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: Self { self }

    var title: String {
        switch self {
        case .small: L("紧凑")
        case .medium: L("标准")
        case .large: L("大号")
        }
    }
}

enum StatusTrioColorMode: String, Codable, CaseIterable, Identifiable {
    case semantic
    case monochrome

    var id: Self { self }

    var title: String {
        switch self {
        case .semantic: L("彩色状态")
        case .monochrome: L("单色自适应")
        }
    }
}

enum StatusTrioPlacement: String, Codable, CaseIterable, Identifiable {
    case standalone
    case integratedWithMonitor

    var id: Self { self }

    var title: String {
        switch self {
        case .standalone: L("独立图标")
        case .integratedWithMonitor: L("融入监控栏")
        }
    }
}

enum MonitorMenuBarEntry: Hashable, Identifiable {
    case metric(PerformanceMetric)
    case statusTrio

    var id: String {
        switch self {
        case .metric(let metric): "metric.\(metric.rawValue)"
        case .statusTrio: "statusTrio"
        }
    }
}

enum StatusTrioSection: String, Codable, CaseIterable, Identifiable {
    case audio
    case wifi
    case bluetooth
    case battery

    var id: Self { self }

    var title: String {
        switch self {
        case .audio: L("音频")
        case .wifi: L("Wi-Fi")
        case .bluetooth: L("蓝牙")
        case .battery: L("电池")
        }
    }

    var symbol: String {
        switch self {
        case .audio: "speaker.wave.2.fill"
        case .wifi: "wifi"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .battery: "battery.100percent"
        }
    }
}

struct StatusTrioConfig: Codable, Equatable {
    struct VisualSignature: Equatable {
        let enabled: Bool
        let placement: StatusTrioPlacement
        let monitorBarIndex: Int
        let iconStyle: StatusTrioIconStyle
        let iconSize: StatusTrioIconSize
        let colorMode: StatusTrioColorMode
        let prioritizeBluetoothAudio: Bool
    }

    var enabled = true
    var placement: StatusTrioPlacement = .standalone
    var popoverEnabled = true
    var monitorBarIndex: Int = 0
    var iconStyle: StatusTrioIconStyle = .ring
    var iconSize: StatusTrioIconSize = .medium
    var colorMode: StatusTrioColorMode = .semantic
    var prioritizeBluetoothAudio = true
    var scrollToAdjustVolume = true
    var volumeScrollStep: Int = 5
    var showVolumeHUD = true
    var showAudioSection = true
    var showWiFiSection = true
    var showBluetoothSection = true
    var showBatterySection = true
    var sectionOrder: [StatusTrioSection] = StatusTrioSection.allCases

    static let supportedVolumeSteps = [2, 5, 10]

    static func normalizedVolumeStep(_ raw: Int) -> Int {
        if supportedVolumeSteps.contains(raw) { return raw }
        return supportedVolumeSteps.min { abs($0 - raw) < abs($1 - raw) } ?? 5
    }

    static func normalizedMonitorBarIndex(_ raw: Int) -> Int {
        min(max(0, raw), PerformanceMetric.allCases.count)
    }

    static func combinedMonitorOrder(
        performanceOrder: [PerformanceMetric],
        trioIndex: Int
    ) -> [MonitorMenuBarEntry] {
        var entries = PerformanceConfig.normalizedOrder(performanceOrder).map(MonitorMenuBarEntry.metric)
        let insertion = min(max(0, normalizedMonitorBarIndex(trioIndex)), entries.count)
        entries.insert(.statusTrio, at: insertion)
        return entries
    }

    static func splitCombinedMonitorOrder(
        _ entries: [MonitorMenuBarEntry]
    ) -> (performanceOrder: [PerformanceMetric], trioIndex: Int) {
        var metrics: [PerformanceMetric] = []
        var trioIndex: Int?
        for entry in entries {
            switch entry {
            case .metric(let metric):
                if !metrics.contains(metric) {
                    metrics.append(metric)
                }
            case .statusTrio:
                if trioIndex == nil {
                    trioIndex = metrics.count
                }
            }
        }
        return (
            performanceOrder: PerformanceConfig.normalizedOrder(metrics),
            trioIndex: normalizedMonitorBarIndex(trioIndex ?? 0)
        )
    }

    static func moveCombinedMonitorEntry(
        _ entry: MonitorMenuBarEntry,
        offset: Int,
        performance: inout PerformanceConfig,
        statusTrio: inout StatusTrioConfig
    ) {
        var entries = combinedMonitorOrder(
            performanceOrder: performance.order,
            trioIndex: statusTrio.monitorBarIndex
        )
        guard let index = entries.firstIndex(of: entry) else { return }
        let target = index + offset
        guard entries.indices.contains(target) else { return }
        entries.swapAt(index, target)
        let split = splitCombinedMonitorOrder(entries)
        performance.order = split.performanceOrder
        statusTrio.monitorBarIndex = split.trioIndex
    }

    static func moveCombinedMonitorEntries(
        from source: IndexSet,
        to destination: Int,
        performance: inout PerformanceConfig,
        statusTrio: inout StatusTrioConfig
    ) {
        var entries = combinedMonitorOrder(
            performanceOrder: performance.order,
            trioIndex: statusTrio.monitorBarIndex
        )
        let moving = source.sorted().compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        guard !moving.isEmpty else { return }
        for index in source.sorted(by: >) where entries.indices.contains(index) {
            entries.remove(at: index)
        }
        let adjusted = destination - source.filter { $0 < destination }.count
        let insertion = min(max(0, adjusted), entries.count)
        entries.insert(contentsOf: moving, at: insertion)
        let split = splitCombinedMonitorOrder(entries)
        performance.order = split.performanceOrder
        statusTrio.monitorBarIndex = split.trioIndex
    }

    static func visualActiveMetricIndices(in performance: PerformanceConfig) -> [Int] {
        let normalized = PerformanceConfig.normalizedOrder(performance.order)
        let combineProcessors = performance.canCombineProcessors && performance.combineProcessors
        var addedProcessor = false
        var indices: [Int] = []
        for (index, metric) in normalized.enumerated() where performance.isMetricEnabled(metric) {
            if combineProcessors && (metric == .cpu || metric == .gpu) {
                if addedProcessor { continue }
                addedProcessor = true
            }
            indices.append(index)
        }
        return indices
    }

    static func visibleMonitorSlotCount(in performance: PerformanceConfig) -> Int {
        visualActiveMetricIndices(in: performance).count
    }

    func activeInsertIndex(in performance: PerformanceConfig) -> Int {
        let normalized = PerformanceConfig.normalizedOrder(performance.order)
        let limit = min(Self.normalizedMonitorBarIndex(monitorBarIndex), normalized.count)
        return normalized.prefix(limit).filter(performance.isMetricEnabled).count
    }

    func visibleMonitorPosition(in performance: PerformanceConfig) -> Int {
        let clamped = Self.normalizedMonitorBarIndex(monitorBarIndex)
        return Self.visualActiveMetricIndices(in: performance).filter { $0 < clamped }.count
    }

    mutating func stepVisibleMonitorPosition(offset: Int, in performance: PerformanceConfig) {
        guard offset != 0 else { return }
        let normalized = PerformanceConfig.normalizedOrder(performance.order)
        let activeIndices = Self.visualActiveMetricIndices(in: performance)
        guard !activeIndices.isEmpty else { return }
        let currentVisible = visibleMonitorPosition(in: performance)
        let targetVisible = min(max(0, currentVisible + offset), activeIndices.count)
        guard targetVisible != currentVisible else { return }
        if targetVisible == 0 {
            monitorBarIndex = 0
        } else if targetVisible == activeIndices.count {
            monitorBarIndex = normalized.count
        } else if offset < 0 {
            monitorBarIndex = activeIndices[targetVisible]
        } else {
            monitorBarIndex = activeIndices[targetVisible - 1] + 1
        }
    }

    static func normalizedSectionOrder(_ raw: [StatusTrioSection]) -> [StatusTrioSection] {
        var result: [StatusTrioSection] = []
        result.reserveCapacity(StatusTrioSection.allCases.count)
        for section in raw where !result.contains(section) {
            result.append(section)
        }
        for section in StatusTrioSection.allCases where !result.contains(section) {
            result.append(section)
        }
        return result
    }

    var visualSignature: VisualSignature {
        VisualSignature(
            enabled: enabled,
            placement: placement,
            monitorBarIndex: Self.normalizedMonitorBarIndex(monitorBarIndex),
            iconStyle: iconStyle,
            iconSize: iconSize,
            colorMode: colorMode,
            prioritizeBluetoothAudio: prioritizeBluetoothAudio
        )
    }

    var isIntegratedWithMonitor: Bool {
        enabled && placement == .integratedWithMonitor
    }

    var isStandaloneVisible: Bool {
        enabled && placement == .standalone
    }

    var showsPopoverOnClick: Bool {
        enabled && placement == .standalone && popoverEnabled
    }

    var visibleSections: [StatusTrioSection] {
        Self.normalizedSectionOrder(sectionOrder).filter { isSectionEnabled($0) }
    }

    func isSectionEnabled(_ section: StatusTrioSection) -> Bool {
        switch section {
        case .audio: showAudioSection
        case .wifi: showWiFiSection
        case .bluetooth: showBluetoothSection
        case .battery: showBatterySection
        }
    }

    mutating func setSectionEnabled(_ section: StatusTrioSection, _ value: Bool) {
        switch section {
        case .audio: showAudioSection = value
        case .wifi: showWiFiSection = value
        case .bluetooth: showBluetoothSection = value
        case .battery: showBatterySection = value
        }
    }

    mutating func moveSection(_ section: StatusTrioSection, offset: Int) {
        var current = Self.normalizedSectionOrder(sectionOrder)
        guard let index = current.firstIndex(of: section) else { return }
        let target = index + offset
        guard current.indices.contains(target) else { return }
        current.swapAt(index, target)
        sectionOrder = current
    }

    mutating func moveSections(from source: IndexSet, to destination: Int) {
        var current = Self.normalizedSectionOrder(sectionOrder)
        let moving = source.sorted().compactMap { current.indices.contains($0) ? current[$0] : nil }
        guard !moving.isEmpty else { return }
        for index in source.sorted(by: >) where current.indices.contains(index) {
            current.remove(at: index)
        }
        let adjusted = destination - source.filter { $0 < destination }.count
        let insertion = min(max(0, adjusted), current.count)
        current.insert(contentsOf: moving, at: insertion)
        sectionOrder = current
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StatusTrioConfig()
        enabled = c.value(.enabled, default: d.enabled)
        placement = c.value(.placement, default: d.placement)
        popoverEnabled = c.value(.popoverEnabled, default: d.popoverEnabled)
        monitorBarIndex = Self.normalizedMonitorBarIndex(c.value(.monitorBarIndex, default: d.monitorBarIndex))
        iconStyle = c.value(.iconStyle, default: d.iconStyle)
        iconSize = c.value(.iconSize, default: d.iconSize)
        colorMode = c.value(.colorMode, default: d.colorMode)
        prioritizeBluetoothAudio = c.value(.prioritizeBluetoothAudio, default: d.prioritizeBluetoothAudio)
        scrollToAdjustVolume = c.value(.scrollToAdjustVolume, default: d.scrollToAdjustVolume)
        volumeScrollStep = Self.normalizedVolumeStep(c.value(.volumeScrollStep, default: d.volumeScrollStep))
        showVolumeHUD = c.value(.showVolumeHUD, default: d.showVolumeHUD)
        showAudioSection = c.value(.showAudioSection, default: d.showAudioSection)
        showWiFiSection = c.value(.showWiFiSection, default: d.showWiFiSection)
        showBluetoothSection = c.value(.showBluetoothSection, default: d.showBluetoothSection)
        showBatterySection = c.value(.showBatterySection, default: d.showBatterySection)
        let rawOrder = c.value(.sectionOrder, default: d.sectionOrder.map(\.rawValue))
            .compactMap(StatusTrioSection.init(rawValue:))
        sectionOrder = Self.normalizedSectionOrder(rawOrder)
    }
}

enum ChargingMode: String, Codable, Equatable, CaseIterable, Identifiable {
    case system
    case limit
    case sailing
    case topUp

    var id: Self { self }

    var title: String {
        switch self {
        case .system: L("系统默认")
        case .limit: L("上限养护")
        case .sailing: L("航行模式")
        case .topUp: L("临时充满")
        }
    }

    var compactTitle: String {
        switch self {
        case .system: L("自动")
        case .limit: L("养护")
        case .sailing: L("航行")
        case .topUp: L("充满")
        }
    }

    var symbol: String {
        switch self {
        case .system: "bolt.circle"
        case .limit: "battery.75"
        case .sailing: "arrow.up.and.down.circle"
        case .topUp: "battery.100percent.bolt"
        }
    }
}

enum ChargingSleepPolicy: String, Codable, Equatable, CaseIterable, Identifiable {
    case keepLimit
    case allowSystem

    var id: Self { self }

    var title: String {
        switch self {
        case .keepLimit: L("保持限充")
        case .allowSystem: L("休眠交还系统")
        }
    }
}

struct ChargingConfig: Codable, Equatable {
    static let minChargeLimit = 50
    static let maxChargeLimit = 100
    static let minSailingLowerLimit = 40
    static let minSailingGap = 5
    static let minHeatCelsius = 33
    static let maxHeatCelsius = 45
    static let presetLimits = [60, 70, 80, 90]
    static let heatThresholdChoices = [35, 38, 40, 42]

    var mode: ChargingMode = .system
    var previousNonTopUpMode: ChargingMode = .limit
    var chargeLimit: Int = 80
    var sailingLowerLimit: Int = 70
    var dischargeAboveLimit = false
    var heatProtectionEnabled = true
    var heatProtectionCelsius: Int = 38
    var sleepPolicy: ChargingSleepPolicy = .keepLimit
    var syncMagSafeLED = true
    var restoreOnQuit = true

    static func normalizedChargeLimit(_ raw: Int) -> Int {
        min(maxChargeLimit, max(minChargeLimit, raw))
    }

    static func normalizedSailingLowerLimit(_ raw: Int, upperLimit: Int) -> Int {
        let clampedUpper = normalizedChargeLimit(upperLimit)
        let maxLower = max(minSailingLowerLimit, clampedUpper - minSailingGap)
        return min(maxLower, max(minSailingLowerLimit, raw))
    }

    static func normalizedHeatCelsius(_ raw: Int) -> Int {
        min(maxHeatCelsius, max(minHeatCelsius, raw))
    }

    static func normalizedPreviousMode(_ raw: ChargingMode) -> ChargingMode {
        raw == .topUp ? .limit : raw
    }

    mutating func normalize() {
        chargeLimit = Self.normalizedChargeLimit(chargeLimit)
        sailingLowerLimit = Self.normalizedSailingLowerLimit(sailingLowerLimit, upperLimit: chargeLimit)
        heatProtectionCelsius = Self.normalizedHeatCelsius(heatProtectionCelsius)
        previousNonTopUpMode = Self.normalizedPreviousMode(previousNonTopUpMode)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChargingConfig()
        mode = c.value(.mode, default: d.mode)
        previousNonTopUpMode = Self.normalizedPreviousMode(
            c.value(.previousNonTopUpMode, default: d.previousNonTopUpMode)
        )
        chargeLimit = Self.normalizedChargeLimit(c.value(.chargeLimit, default: d.chargeLimit))
        sailingLowerLimit = Self.normalizedSailingLowerLimit(
            c.value(.sailingLowerLimit, default: d.sailingLowerLimit),
            upperLimit: chargeLimit
        )
        dischargeAboveLimit = c.value(.dischargeAboveLimit, default: d.dischargeAboveLimit)
        heatProtectionEnabled = c.value(.heatProtectionEnabled, default: d.heatProtectionEnabled)
        heatProtectionCelsius = Self.normalizedHeatCelsius(
            c.value(.heatProtectionCelsius, default: d.heatProtectionCelsius)
        )
        sleepPolicy = c.value(.sleepPolicy, default: d.sleepPolicy)
        syncMagSafeLED = c.value(.syncMagSafeLED, default: d.syncMagSafeLED)
        restoreOnQuit = c.value(.restoreOnQuit, default: d.restoreOnQuit)
    }
}

struct AppConfig: Codable, Equatable {
    var keyboard = KeyboardConfig()
    var clipboard = ClipboardConfig()
    var fileSearch = FileSearchConfig()
    var translation = TranslationConfig()
    var capture = CaptureConfig()
    var recording = RecordingConfig()
    var update = UpdateConfig()
    var performance = PerformanceConfig()
    var statusTrio = StatusTrioConfig()
    var charging = ChargingConfig()
    var enhancements = SystemEnhancementsConfig()
    var archive = ArchiveConfig()
    var display = DisplayConfig()
    var general = GeneralConfig()
    var downloads = DownloadConfig()
    var localModels = LocalModelConfig()
    var aiSessions = AISessionConfig()
    var aiMemory = AIMemoryConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyboard = c.value(.keyboard, default: KeyboardConfig())
        clipboard = c.value(.clipboard, default: ClipboardConfig())
        fileSearch = c.value(.fileSearch, default: FileSearchConfig())
        translation = c.value(.translation, default: TranslationConfig())
        capture = c.value(.capture, default: CaptureConfig())
        recording = c.value(.recording, default: RecordingConfig())
        if !c.contains(.recording) {
            recording.enabled = capture.enableAreaRecording
        }
        update = c.value(.update, default: UpdateConfig())
        performance = c.value(.performance, default: PerformanceConfig())
        statusTrio = c.value(.statusTrio, default: StatusTrioConfig())
        charging = c.value(.charging, default: ChargingConfig())
        enhancements = c.value(.enhancements, default: SystemEnhancementsConfig())
        archive = c.value(.archive, default: ArchiveConfig())
        display = c.value(.display, default: DisplayConfig())
        general = c.value(.general, default: GeneralConfig())
        downloads = c.value(.downloads, default: DownloadConfig())
        localModels = c.value(.localModels, default: LocalModelConfig())
        aiSessions = c.value(.aiSessions, default: AISessionConfig())
        aiMemory = c.value(.aiMemory, default: AIMemoryConfig())
    }
}

extension KeyedDecodingContainer {
    /// 读不到或格式不对时使用默认值。以后增加新的设置项时，旧的配置文件仍然能读。
    func value<T: Decodable>(_ key: Key, default fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

/// 事件拦截线程专用不可变热路径快照；仅在配置变更时重建，避免每次按键整份值拷贝嵌套的 AppConfig。
final class KeyboardHotSnapshot: @unchecked Sendable {
    let keyboard: KeyboardConfig
    let fileSearchEnabled: Bool
    let quitGuardEnabled: Bool
    let quitGuardMode: QuitGuardMode
    let quitGuardConfig: QuitGuard.Config
    let displayBrightnessControlEnabled: Bool
    let displayVolumeControlEnabled: Bool
    let clipboardEnabled: Bool
    let clipboardOpenShortcut: WinShortcut?
    let clipboardPastePlainShortcut: WinShortcut?
    let clipboardSnippetExpansionEnabled: Bool
    let clipboardExcludedApps: Set<String>
    let openSettingsShortcut: WinShortcut?
    let toggleMicMuteShortcut: WinShortcut?
    let togglePresentationModeShortcut: WinShortcut?
    let presentationModeEnabled: Bool
    let captureEnabled: Bool
    let screenPinsEnabled: Bool
    let togglePinsShortcut: WinShortcut?
    let scrollCaptureEnabled: Bool
    let scrollCaptureShortcut: WinShortcut?
    let colorPickerShortcut: WinShortcut?
    let translationEnabled: Bool
    let translationOpenShortcut: WinShortcut?
    let translationSelectionShortcut: WinShortcut?
    let translationCaptureShortcut: WinShortcut?
    let archiveEnabled: Bool
    let openArchiveShortcut: WinShortcut?
    let downloadsEnabled: Bool
    let openDownloadWorkbenchShortcut: WinShortcut?
    let localModelsEnabled: Bool
    let openLocalModelsShortcut: WinShortcut?
    let aiSessionsEnabled: Bool
    let openAISessionsShortcut: WinShortcut?
    let recordingEnabled: Bool
    let recordingShortcut: WinShortcut?

    init(_ config: AppConfig) {
        self.keyboard = config.keyboard
        self.fileSearchEnabled = config.fileSearch.enabled
        self.quitGuardEnabled = config.enhancements.quitGuardEnabled
        self.quitGuardMode = config.enhancements.quitGuardMode
        self.quitGuardConfig = QuitGuard.Config(config.enhancements)
        self.displayBrightnessControlEnabled = config.display.keyboardBrightnessControlEnabled
        self.displayVolumeControlEnabled = config.display.keyboardVolumeControlEnabled
        self.clipboardEnabled = config.clipboard.enabled
        self.clipboardOpenShortcut = config.clipboard.openShortcut
        self.clipboardPastePlainShortcut = config.clipboard.pastePlainShortcut
        self.clipboardSnippetExpansionEnabled = config.clipboard.enableGlobalSnippetExpansion
        self.clipboardExcludedApps = Set(config.clipboard.excludedApps)
        self.openSettingsShortcut = config.general.openSettingsShortcut
        self.toggleMicMuteShortcut = config.enhancements.toggleMicMuteShortcut
        self.togglePresentationModeShortcut = config.enhancements.togglePresentationModeShortcut
        self.presentationModeEnabled = config.enhancements.presentationModeEnabled
        self.captureEnabled = config.capture.enabled
        self.screenPinsEnabled = config.capture.enableScreenPins
        self.togglePinsShortcut = config.capture.togglePinsShortcut
        self.scrollCaptureEnabled = config.capture.enableScrollingCapture
        self.scrollCaptureShortcut = config.capture.scrollCaptureShortcut
        self.colorPickerShortcut = config.capture.colorPickerShortcut
        self.translationEnabled = config.translation.enabled
        self.translationOpenShortcut = config.translation.openShortcut
        self.translationSelectionShortcut = config.translation.selectionShortcut
        self.translationCaptureShortcut = config.translation.captureShortcut
        self.archiveEnabled = config.archive.enabled
        self.openArchiveShortcut = config.archive.openShortcut
        self.downloadsEnabled = config.downloads.enabled
        self.openDownloadWorkbenchShortcut = config.downloads.openShortcut
        self.localModelsEnabled = config.localModels.enabled
        self.openLocalModelsShortcut = config.localModels.openShortcut
        self.aiSessionsEnabled = config.aiSessions.enabled
        self.openAISessionsShortcut = config.aiSessions.openShortcut
        self.recordingEnabled = config.recording.enabled
        self.recordingShortcut = config.recording.shortcut
    }
}

/// 配置的读写。界面在主线程上修改 `config`；事件拦截线程通过 `keyboardSnapshot` 读取轻量不可变快照。
final class ConfigStore: ObservableObject {
    static let shared = ConfigStore()

    private static let defaultsKey = "config.v1"

    /// 供后台线程读取的完整配置副本。
    let snapshot: Locked<AppConfig>
    /// 供事件拦截热路径读取的扁平不可变快照。
    let keyboardSnapshot: Locked<KeyboardHotSnapshot>

    @Published var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            snapshot.set(config)
            keyboardSnapshot.set(KeyboardHotSnapshot(config))
            save()
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded = AppConfig()
        if let data = defaults.data(forKey: Self.defaultsKey) {
            do {
                loaded = try JSONDecoder().decode(AppConfig.self, from: data)
            } catch {
                Log.app.error("配置读取失败，使用默认值：\(error.localizedDescription, privacy: .public)")
            }
        }
        config = loaded
        snapshot = Locked(loaded)
        keyboardSnapshot = Locked(KeyboardHotSnapshot(loaded))
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(config)
            defaults.set(data, forKey: Self.defaultsKey)
        } catch {
            Log.app.error("配置保存失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
