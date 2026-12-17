// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// README 截图：用假数据渲染设置窗口、剪贴板面板、文件搜索、翻译、系统清理、性能浮窗和状态三合一，不碰真实配置与数据。
// 由 scripts/readme-shots.sh 编译运行。
// 用法：shots <输出目录> <light|dark> <zh|en> [settings|display|panel|search|translation|cleaner|performance|status-trio] -AppleLanguages "(en)"

/// 截图时假装程序在前台：开关、分段控件按激活的样子画，又不用真的抢走焦点。
final class ActiveApp: NSApplication {
    override var isActive: Bool { true }
}
let app = ActiveApp.shared
app.setActivationPolicy(.accessory)
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let dark = CommandLine.arguments[2] == "dark"
let en = CommandLine.arguments[3] == "en"
let only = CommandLine.arguments.count > 4 && !CommandLine.arguments[4].hasPrefix("-") ? CommandLine.arguments[4] : nil
let suffix = (dark ? "dark" : "light") + (en ? "-en" : "")
let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
NSApp.appearance = appearance
func wants(_ name: String) -> Bool { only == nil || only == name }

AppVersion.previewDisplayOverride = "1.0.0"
ScreenshotRenderMode.disableLiquidGlass = true

let suite = "prismkit-readme-shots-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
let config = ConfigStore(defaults: defaults)
let state = AppState()
state.accessibilityGranted = true
state.inputMonitoringGranted = true
state.eventTapRunning = true
state.launchAtLogin = true
state.pasteboardAccess = .allowed

let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("prismkit-shots-\(UUID().uuidString)")
let store = MainActor.assumeIsolated { ClipboardStore(directory: scratch.appendingPathComponent("clip")) }
let clipboardController = MainActor.assumeIsolated { ClipboardController(configStore: config, store: store) }
let now = Date()
let repositoryURL = "https://github.com/\(Updater.repository)"

MainActor.assumeIsolated {
    let workGroup = store.addGroup(en ? "Work" : "常用工作")
    let samples: [(text: String, app: String, age: Double, pin: Bool, note: String?, color: ClipboardNoteColor?, group: Bool)] = en ? [
        ("git commit -m \"Release PrismKit v1.0.0\"", "Terminal", 3600, false, nil, nil, false),
        ("Please share the latest deck before 4 PM. Thanks!", "Slack", 1800, false, nil, nil, false),
        ("221B Baker Street, London NW1 6XE", "Messages", 900, false, nil, nil, false),
        (repositoryURL, "Safari", 600, true, "Repo", .green, true),
        ("#3B82F6", "Figma", 300, false, "Brand Blue", .blue, false),
        ("Thank you for your email. I'll get back to you by Monday.", "Mail", 120, true, "Reply", .orange, true),
        ("Meeting notes: v1.0.0 launch checklist & release demo", "Notes", 30, false, nil, nil, false),
    ] : [
        ("git commit -m \"Release PrismKit v1.0.0\"", "终端", 3600, false, nil, nil, false),
        ("下周二之前把设计稿发给我，谢谢！", "飞书", 1800, false, nil, nil, false),
        ("北京市朝阳区建国路 88 号", "微信", 900, false, nil, nil, false),
        (repositoryURL, "Safari 浏览器", 600, true, "开源仓库", .green, true),
        ("#3B82F6", "Figma", 300, false, "主色值", .blue, false),
        ("Thank you for your email. I'll get back to you by Monday.", "邮件", 120, true, "回复模板", .orange, true),
        ("会议纪要：v1.0.0 发布清单与功能走查记录", "备忘录", 30, false, nil, nil, false),
    ]
    for (i, s) in samples.enumerated() {
        let cap = ClipboardCapture(kind: .text, text: s.text, fingerprint: "sample-\(i)", sourceApp: s.app)
        store.add(cap, maxItems: 200, now: now.addingTimeInterval(-s.age))
        if let added = store.items.first(where: { $0.fingerprint == "sample-\(i)" }) {
            if s.pin { store.togglePin(added.id) }
            if let note = s.note { store.setNote(note, color: s.color, for: added.id) }
            if s.group, let gid = workGroup?.id { store.setGroup(gid, for: [added.id]) }
        }
    }
}

func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

/// 程序不在前台时，左上角三个圆点是灰的；截图里按前台窗口的颜色画上去。
func paintTrafficLights(_ view: NSView, _ rep: NSBitmapImageRep) {
    guard let window = view.window, window.styleMask.contains(.closable) else { return }
    let colors: [(NSWindow.ButtonType, NSColor)] = [
        (.closeButton, NSColor(red: 1.00, green: 0.37, blue: 0.34, alpha: 1)),
        (.miniaturizeButton, NSColor(red: 1.00, green: 0.74, blue: 0.18, alpha: 1)),
        (.zoomButton, NSColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)),
    ]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    for (type, color) in colors {
        guard let button = window.standardWindowButton(type), !button.isHidden else { continue }
        var r = button.convert(button.bounds, to: view)
        if view.isFlipped { r.origin.y = view.bounds.height - r.maxY }
        let side = min(r.width, r.height) - 2
        let dot = NSRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        color.blended(withFraction: 0.25, of: .black)!.setStroke()
        let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.25, dy: 0.25))
        ring.lineWidth = 0.5
        ring.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
}

/// 截下视图（只要 area 那一块）
func capture(_ view: NSView, area: NSRect? = nil) -> NSBitmapImageRep {
    let area = area ?? view.bounds
    let full = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: full)
    paintTrafficLights(view, full)
    let s0 = CGFloat(full.pixelsWide) / view.bounds.width
    let flippedY = view.isFlipped ? area.minY : view.bounds.height - area.maxY
    let crop = full.cgImage!.cropping(to: CGRect(x: area.minX * s0, y: flippedY * s0, width: area.width * s0, height: area.height * s0))!
    let rep = NSBitmapImageRep(cgImage: crop)
    rep.size = area.size
    return rep
}

/// 切成圆角，四周留白加上阴影（像系统截图那样），存成 PNG。
func save(_ rep: NSBitmapImageRep, _ name: String, radius: CGFloat) {
    let scale = CGFloat(rep.pixelsWide) / rep.size.width
    let pad: CGFloat = 40
    let w = rep.size.width, h = rep.size.height
    let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((w + 2 * pad) * scale), pixelsHigh: Int((h + 2 * pad) * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    out.size = NSSize(width: w + 2 * pad, height: h + 2 * pad)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
    let rect = NSRect(x: pad, y: pad, width: w, height: h)
    let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -8)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    shape.addClip()
    rep.draw(in: rect)
    // 细边框，深色模式下边缘才看得清
    NSColor(white: dark ? 1 : 0, alpha: dark ? 0.18 : 0.12).setStroke()
    let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
    border.lineWidth = 0.5
    border.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try! out.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(name))
}

/// 截图时假装是当前窗口：开关、选中色和左上角三个圆点都显示成激活的样子，又不用真的抢走焦点。
final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 设置窗口某一页
@MainActor
func settingsWindow(_ tab: SettingsTab, size: NSSize) -> NSBitmapImageRep {
    let selection = SettingsSelection()
    selection.tab = tab
    selection.windowVisible = false
    let root = SettingsView(
        configStore: config,
        state: state,
        clipboardProvider: { clipboardController },
        selection: selection
    )
    .environment(\.controlActiveState, .key)
    .environmentObject(selection)
    let win = ActiveWindow(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
    win.appearance = appearance
    win.titlebarAppearsTransparent = true
    win.titleVisibility = .hidden
    win.contentViewController = NSHostingController(rootView: root)
    win.setContentSize(size)
    win.setFrameOrigin(NSPoint(x: -4000, y: 0))
    win.orderFrontRegardless()
    win.makeKey()
    win.makeMain()
    pump(1.0)
    win.makeFirstResponder(nil)
    pump(0.3)
    let rep = capture(win.contentView!.superview!)
    win.orderOut(nil)
    return rep
}

/// 桌面背景：一张柔和的渐变
var desktop: LinearGradient {
    LinearGradient(colors: dark ? [Color(red: 0.12, green: 0.14, blue: 0.22), Color(red: 0.25, green: 0.18, blue: 0.3)]
                                : [Color(red: 0.62, green: 0.75, blue: 0.95), Color(red: 0.95, green: 0.8, blue: 0.75)],
                   startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// 把一个 SwiftUI 视图画在无边框窗口里截下来
func render<V: View>(_ view: V, size: NSSize, wait: Double = 0.8) -> NSBitmapImageRep {
    let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key).frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    let win = ActiveWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    win.appearance = appearance
    win.contentView = host
    win.setFrameOrigin(NSPoint(x: -4000, y: 0))
    win.orderFrontRegardless()
    win.makeKey()
    win.makeMain()
    pump(wait)
    let rep = capture(host)
    win.orderOut(nil)
    return rep
}

// MARK: - 设置总览页

if wants("settings") {
    MainActor.assumeIsolated {
        save(settingsWindow(.capture, size: NSSize(width: 840, height: 750)), "settings-\(suffix).png", radius: 16)
    }
}

// MARK: - 显示器设置

if wants("display") {
    func mode(_ w: Int, _ h: Int, hiDPI: Bool, _ hz: Double) -> DisplayScaling.ModeSpec {
        DisplayScaling.ModeSpec(width: w, height: h, pixelWidth: hiDPI ? w * 2 : w, pixelHeight: hiDPI ? h * 2 : h, refreshRate: hz)
    }
    let fourK = [(100, mode(3840, 2160, hiDPI: false, 60)), (125, mode(3072, 1728, hiDPI: true, 60)),
                 (150, mode(2560, 1440, hiDPI: true, 60)), (200, mode(1920, 1080, hiDPI: true, 60))]
    let twoK = [(100, mode(2560, 1440, hiDPI: false, 144)), (200, mode(1280, 720, hiDPI: true, 144))]
    func options(_ list: [(Int, DisplayScaling.ModeSpec)]) -> [DisplayScaling.Option] {
        list.enumerated().map { DisplayScaling.Option(percent: $1.0, mode: $1.1, index: $0) }
    }
    func rates(_ list: [Double]) -> [DisplayScaling.RefreshOption] {
        list.enumerated().map { DisplayScaling.RefreshOption(rate: $1, index: $0) }
    }
    DisplayScalingModel.shared.showPreview([
        DisplayInfo(id: 1, name: "LG ULTRAFINE", isMain: true, nativeWidth: 3840, nativeHeight: 2160,
                    options: options(fourK), refreshOptions: rates([60, 30]), current: mode(2560, 1440, hiDPI: true, 60)),
        DisplayInfo(id: 2, name: "UF255S PLUS", isMain: false, nativeWidth: 2560, nativeHeight: 1440,
                    options: options(twoK), refreshOptions: rates([144, 120, 60]), current: mode(2560, 1440, hiDPI: false, 144)),
    ])
    MainActor.assumeIsolated {
        save(settingsWindow(.display, size: NSSize(width: 840, height: 750)), "display-\(suffix).png", radius: 16)
    }
}

// MARK: - 剪贴板面板

@MainActor func renderClipboardPanel() {
    let model = ClipboardPanelModel(store: store)
    model.prepareForShow()
    let panel = ClipboardPanel()
    panel.appearance = appearance
    let host = NSHostingView(rootView: ClipboardPanelView(model: model).environment(\.controlActiveState, .key))
    host.safeAreaRegions = []
    panel.contentView = host
    panel.setFrameOrigin(NSPoint(x: -4000, y: 0))
    panel.orderFrontRegardless()
    pump(1.0)
    save(capture(host), "panel-\(suffix).png", radius: 12)
    panel.orderOut(nil)
}
if wants("panel") { MainActor.assumeIsolated { renderClipboardPanel() } }

// MARK: - 文件搜索

@MainActor func renderFileSearch() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let contentIndex = ContentIndex(directory: scratch.appendingPathComponent("content"))
    let model = FileSearchModel(index: FileIndex.shared, contentIndex: contentIndex)
    model.searchesContent = true
    model.isShown = true
    let query: String
    let results: [FileSearchResult]
    if en {
        query = "invoice"
        results = [
            FileSearchResult(path: home + "/Documents/Finance/Invoice 2026-09.pdf", name: "Invoice 2026-09.pdf", isDirectory: false, score: 90),
            FileSearchResult(path: home + "/Documents/Templates/Invoice template.docx", name: "Invoice template.docx", isDirectory: false, score: 85),
            FileSearchResult(path: "/Volumes/Data/Archive/Invoices", name: "Invoices", isDirectory: true, score: 80),
            FileSearchResult(path: home + "/Documents/Projects/Budget 2026.xlsx", name: "Budget 2026.xlsx", isDirectory: false, score: 0,
                             snippet: "Client: Northwind Ltd. Payment due 30 days after the invoice date, in three installments"),
            FileSearchResult(path: home + "/Desktop/Meeting notes.txt", name: "Meeting notes.txt", isDirectory: false, score: 0,
                             snippet: "…ask finance whether the September invoice was paid, then send the updated contract on Monday"),
            FileSearchResult(path: home + "/Downloads/Purchasing guide.pdf", name: "Purchasing guide.pdf", isDirectory: false, score: 0,
                             snippet: "3.2 Every invoice over $5,000 must be approved by the department head and finance"),
        ]
    } else {
        query = "合同"
        results = [
            FileSearchResult(path: home + "/Documents/工作/2026 合同模板.docx", name: "2026 合同模板.docx", isDirectory: false, score: 90),
            FileSearchResult(path: home + "/Documents/工作/租房合同.pdf", name: "租房合同.pdf", isDirectory: false, score: 85),
            FileSearchResult(path: "/Volumes/数据/资料/合同", name: "合同", isDirectory: true, score: 80),
            FileSearchResult(path: home + "/Documents/项目/报价单-华东.xlsx", name: "报价单-华东.xlsx", isDirectory: false, score: 0,
                             snippet: "客户 上海某某科技有限公司 合同金额 128,000 元 付款方式 分三期"),
            FileSearchResult(path: home + "/Desktop/会议记录.txt", name: "会议记录.txt", isDirectory: false, score: 0,
                             snippet: "…周三和法务过了一遍，合同第 7 条违约责任要改成双方对等，下周一前发回给对方"),
            FileSearchResult(path: home + "/Downloads/采购流程说明.pdf", name: "采购流程说明.pdf", isDirectory: false, score: 0,
                             snippet: "3.2 合同审批：金额超过 5 万元的合同须经部门负责人和财务共同审批"),
        ]
    }
    var icons: [String: NSImage] = [:]
    for r in results {
        let type = r.isDirectory ? UTType.folder : (UTType(filenameExtension: (r.name as NSString).pathExtension) ?? .data)
        icons[r.path] = NSWorkspace.shared.icon(for: type)
    }
    model.scope = .all
    pump(0.3)
    model.showPreview(query: query, results: results, icons: icons)
    pump(0.3)
    let height = FileSearchView.height(resultCount: results.count, hasSectionHeader: model.contentStart != nil,
                                       showsStatus: false, typeAreaHeight: model.compactLayout.visible.fileTypes)
    let size = NSSize(width: FileSearchPanel.width + 80, height: height + 56)
    let view = ZStack(alignment: .top) {
        desktop
        FileSearchView(model: model, index: FileIndex.shared, contentIndex: contentIndex)
            .frame(width: FileSearchPanel.width, height: height)
            .padding(.top, 28)
    }
    save(render(view, size: size), "search-\(suffix).png", radius: 12)
}
if wants("search") { MainActor.assumeIsolated { renderFileSearch() } }

// MARK: - 多引擎翻译

@MainActor func renderTranslation() {
    let model = TranslationViewModel()
    model.configProvider = { config.config.translation }
    let source = "serendipity"
    let result: TranslationResult
    if en {
        result = TranslationResult(
            sourceText: source,
            translatedText: "意外发现珍宝的运气",
            detectedSource: .en,
            targetLanguage: .zhCN,
            pronunciation: "ˌser.ənˈdɪp.ə.ti",
            dictionaryEntries: [
                TranslationDictEntry(partOfSpeech: "noun", terms: ["机缘巧合", "意外之喜", "不期而遇的好运"]),
            ],
            providerName: "Built-in"
        )
    } else {
        result = TranslationResult(
            sourceText: source,
            translatedText: "机缘巧合；意外发现珍宝的运气",
            detectedSource: .en,
            targetLanguage: .zhCN,
            pronunciation: "ˌser.ənˈdɪp.ə.ti",
            dictionaryEntries: [
                TranslationDictEntry(partOfSpeech: "n.", terms: ["机缘巧合", "意外之喜", "意外发现珍奇事物的才能"]),
            ],
            providerName: "内置翻译"
        )
    }
    model.prepare(text: source, target: .zhCN, prefilledResult: result)
    let surfaceColor = dark ? Color(white: 0.14).opacity(0.92) : Color(white: 0.98).opacity(0.90)
    let view = ZStack {
        desktop
        TranslationView(model: model)
            .background(surfaceColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.black.opacity(0.24), radius: 18, x: 0, y: 8)
            .padding(28)
    }
    save(render(view, size: NSSize(width: 576, height: 446)), "translation-\(suffix).png", radius: 16)
}
if wants("translation") { MainActor.assumeIsolated { renderTranslation() } }

// MARK: - 系统清理工作台

@MainActor func renderCleaner() {
    let controller = CleanerController.shared
    let disk = CleanerDiskSummary(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: 342_800_000_000)

    let junkItems: [MolePreviewItem] = en ? [
        MolePreviewItem(id: "clean-xcode", section: "Developer", title: "Xcode DerivedData & Logs", path: "~/Library/Developer/Xcode/DerivedData", sizeText: "4.82 GB", estimatedBytes: 4_820_000_000),
        MolePreviewItem(id: "clean-safari", section: "Browsers", title: "Browser Media & WebKit Caches", path: "~/Library/Caches/com.apple.Safari", sizeText: "1.46 GB", estimatedBytes: 1_460_000_000),
        MolePreviewItem(id: "clean-apps", section: "User Caches", title: "App Temp & Diagnostic Logs", path: "~/Library/Caches/PrismKitDemo", sizeText: "980 MB", estimatedBytes: 980_000_000),
    ] : [
        MolePreviewItem(id: "clean-xcode", section: "开发与构建", title: "Xcode 派生数据与构建日志", path: "~/Library/Developer/Xcode/DerivedData", sizeText: "4.82 GB", estimatedBytes: 4_820_000_000),
        MolePreviewItem(id: "clean-safari", section: "浏览器缓存", title: "浏览器媒体与网页资源缓存", path: "~/Library/Caches/com.apple.Safari", sizeText: "1.46 GB", estimatedBytes: 1_460_000_000),
        MolePreviewItem(id: "clean-apps", section: "应用缓存", title: "应用临时文件与诊断日志", path: "~/Library/Caches/PrismKitDemo", sizeText: "980 MB", estimatedBytes: 980_000_000),
    ]
    let devItems: [DevCacheItem] = [
        DevCacheItem(id: "dev-rust", ecosystem: .rust, ruleID: "cargo-registry", title: "Cargo Registry Cache", subtitle: "Cargo crates", path: "~/.cargo/registry", displayPath: "~/.cargo/registry", sizeText: "1.85 GB", estimatedBytes: 1_850_000_000, recommendation: .recommended),
        DevCacheItem(id: "dev-node", ecosystem: .nodejs, ruleID: "pnpm-store", title: "pnpm Content Store", subtitle: "pnpm store", path: "~/Library/pnpm/store", displayPath: "~/Library/pnpm/store", sizeText: "1.42 GB", estimatedBytes: 1_420_000_000, recommendation: .recommended),
        DevCacheItem(id: "dev-python", ecosystem: .python, ruleID: "uv-cache", title: "uv & pip Wheel Cache", subtitle: "Python cache", path: "~/.cache/uv", displayPath: "~/.cache/uv", sizeText: "960 MB", estimatedBytes: 960_000_000, recommendation: .recommended),
    ]
    let installerItems: [MoleInstallerItem] = [
        MoleInstallerItem(id: "inst-1", name: "Xcode_16.3.xip", path: "~/Downloads/Xcode_16.3.xip", sourceLabel: en ? "Downloads" : "下载", sizeText: "1.65 GB", estimatedBytes: 1_650_000_000, modifiedAt: now.addingTimeInterval(-86400 * 14)),
        MoleInstallerItem(id: "inst-2", name: "Figma-124.5.dmg", path: "~/Downloads/Figma-124.5.dmg", sourceLabel: en ? "Downloads" : "下载", sizeText: "360 MB", estimatedBytes: 360_000_000, modifiedAt: now.addingTimeInterval(-86400 * 7)),
    ]
    let optimize = MoleOptimizePreview(
        systemSummary: "macOS · Apple Silicon",
        diagnosisLines: [],
        sections: [
            MoleOptimizeSection(title: en ? "QuickLook & Icon Cache" : "缩略图与图标缓存", items: ["qlmanage -r"]),
            MoleOptimizeSection(title: en ? "DNS & Network Cache" : "DNS 与网络缓存", items: ["dscacheutil -flushcache"]),
        ],
        rawOutput: ""
    )

    controller.showPreview(
        moleVersion: "Mole 1.12.0",
        diskSummary: disk,
        molePreview: MolePreviewResult(items: junkItems, estimatedTotalBytes: 7_260_000_000, rawOutput: "", skippedSystemCount: 0),
        devCacheItems: devItems,
        installerItems: installerItems,
        optimizePreview: optimize
    )

    let size = NSSize(width: 960, height: 720)
    let root = CleanerWindowView(configStore: config, controller: controller)
        .environment(\.controlActiveState, .key)
    let win = ActiveWindow(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
    win.appearance = appearance
    win.titlebarAppearsTransparent = true
    win.titleVisibility = .hidden
    win.contentViewController = NSHostingController(rootView: root)
    win.setContentSize(size)
    win.setFrameOrigin(NSPoint(x: -4000, y: 0))
    win.orderFrontRegardless()
    win.makeKey()
    win.makeMain()
    pump(1.0)
    let rep = capture(win.contentView!.superview!)
    win.orderOut(nil)
    save(rep, "cleaner-\(suffix).png", radius: 16)
}
if wants("cleaner") { MainActor.assumeIsolated { renderCleaner() } }

// MARK: - 性能监控浮窗

@MainActor func renderPerformancePopover() {
    let monitor = PerformanceMonitor.shared
    var perfHistory = PerformanceHistory()
    var detailHistory = PerformanceDetailHistory()

    let series: [(Double, Double, Double, Double, Double)] = [
        (18, 12, 54, 420_000, 95_000), (22, 16, 55, 680_000, 120_000), (26, 21, 55, 1_120_000, 160_000),
        (24, 18, 56, 980_000, 145_000), (31, 24, 57, 2_450_000, 210_000), (29, 22, 57, 3_180_000, 260_000),
        (25, 19, 58, 2_050_000, 190_000), (27, 20, 58, 2_640_000, 240_000), (23, 17, 58, 1_890_000, 180_000),
        (24, 18, 58, 2_380_000, 215_000),
    ]
    let mem = MemoryUsage(used: 18.6 * 1_073_741_824, total: 32 * 1_073_741_824,
                          app: 11.4 * 1_073_741_824, wired: 3.9 * 1_073_741_824,
                          compressed: 3.3 * 1_073_741_824, cached: 9.2 * 1_073_741_824)
    var lastSnapshot = PerformanceSnapshot()
    for (idx, s) in series.enumerated() {
        var snap = PerformanceSnapshot()
        snap.cpu = s.0
        snap.gpu = s.1
        snap.gpuCount = 1
        snap.memory = mem
        snap.temperature = 52
        snap.network = NetworkUsage(downloadBytesPerSecond: s.3, uploadBytesPerSecond: s.4)
        snap.sampledAt = now.addingTimeInterval(Double(idx - series.count) * 2)
        snap.fanSpeeds = [1380]
        snap.sampledForMenu = true
        perfHistory.append(snap)
        lastSnapshot = snap
    }
    for i in 0..<24 {
        let p = series[i % series.count]
        detailHistory.append(PerformanceDetailTrendPoint(
            cpuTotal: p.0,
            cpuUser: p.0 * 0.72,
            cpuSystem: p.0 * 0.28,
            gpu: p.1,
            memoryPercent: p.2,
            downloadBytesPerSecond: p.3,
            uploadBytesPerSecond: p.4
        ))
    }

    var detail = PerformanceDetailSnapshot()
    detail.sampledAt = now
    detail.overview = SystemOverviewMeta(machineTitle: "MacBook Pro (M4 Pro)", uptimeSeconds: 3 * 86400 + 7 * 3600, load1: 2.14, load5: 1.92, load15: 1.85)
    detail.cpuBreakdown = CPUBreakdown(total: 24, user: 17.3, system: 6.7, idle: 76.0)
    detail.gpus = [GPUDeviceUsage(id: "gpu0", name: "Apple M4 Pro", usage: 18)]
    detail.memory = MemoryDetails(usage: mem, swapUsed: 0, swapTotal: 2_147_483_648, pressure: .normal)
    detail.networkInterfaces = [
        NetworkInterfaceDetail(id: "en0", displayName: "Wi-Fi (en0)", isWiFi: true, isActive: true, ipv4: "192.168.1.24", ipv6: nil, downloadBytesPerSecond: 2_380_000, uploadBytesPerSecond: 215_000),
    ]
    detail.fans = [FanReading(id: 0, currentRPM: 1380, minRPM: 1200, maxRPM: 5400)]
    detail.volumes = [DiskVolumeInfo(id: "/", name: "Macintosh HD", url: URL(fileURLWithPath: "/"), totalBytes: 1_000_000_000_000, availableBytes: 342_800_000_000, isInternal: true, isEjectable: false, isNetwork: false)]
    detail.battery = BatteryDetails(percent: 86, isCharging: true, isFullyCharged: false, externalConnected: true, isLowPowerMode: false, powerWatts: 22.4, inputPowerWatts: 46.8, systemPowerWatts: 24.4, adapterWatts: 96, timeRemainingMinutes: 28, cycleCount: 42, healthPercent: 99, temperatureCelsius: 31.5)
    detail.topCPUProcesses = [
        ProcessGroupUsage(id: "app:xcode", name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", bundlePath: "/Applications/Xcode.app", executablePath: nil, primaryPID: 412, pids: [412], processCount: 3, cpuPercent: 9.8, memoryBytes: 3_420_000_000, canTerminate: false),
        ProcessGroupUsage(id: "app:safari", name: "Safari", bundleIdentifier: "com.apple.Safari", bundlePath: "/Applications/Safari.app", executablePath: nil, primaryPID: 518, pids: [518], processCount: 6, cpuPercent: 5.4, memoryBytes: 2_150_000_000, canTerminate: false),
        ProcessGroupUsage(id: "app:figma", name: "Figma", bundleIdentifier: nil, bundlePath: nil, executablePath: nil, primaryPID: 640, pids: [640], processCount: 4, cpuPercent: 3.9, memoryBytes: 1_640_000_000, canTerminate: false),
        ProcessGroupUsage(id: "app:terminal", name: "Terminal", bundleIdentifier: "com.apple.Terminal", bundlePath: "/System/Applications/Utilities/Terminal.app", executablePath: nil, primaryPID: 710, pids: [710], processCount: 2, cpuPercent: 2.1, memoryBytes: 420_000_000, canTerminate: false),
        ProcessGroupUsage(id: "app:notes", name: "Notes", bundleIdentifier: "com.apple.Notes", bundlePath: "/System/Applications/Notes.app", executablePath: nil, primaryPID: 825, pids: [825], processCount: 1, cpuPercent: 0.9, memoryBytes: 290_000_000, canTerminate: false),
        ProcessGroupUsage(id: "app:finder", name: "Finder", bundleIdentifier: "com.apple.finder", bundlePath: "/System/Library/CoreServices/Finder.app", executablePath: nil, primaryPID: 302, pids: [302], processCount: 1, cpuPercent: 0.6, memoryBytes: 210_000_000, canTerminate: false),
    ]

    monitor.showPreview(snapshot: lastSnapshot, history: perfHistory, detailSnapshot: detail, detailHistory: detailHistory)

    let model = PerformancePopoverModel()
    model.isPresented = true
    model.needsScrolling = false
    model.cleanerEnabled = true

    let width = PerformancePopoverView.panelWidth
    let cardBg = dark ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.92) : Color(red: 0.96, green: 0.97, blue: 0.99).opacity(0.92)

    let root = PerformancePopoverView(
        monitor: monitor,
        state: state,
        model: model,
        onOpenSettings: { _ in },
        onOpenCleaner: {},
        onDismiss: {}
    )
    .background(cardBg)
    .environment(\.controlActiveState, .key)

    // 先测真实内容高度再重排，避免卡片被裁切
    let probeHost = NSHostingView(rootView: root.frame(width: width, height: 640))
    probeHost.frame = NSRect(x: 0, y: 0, width: width, height: 640)
    let probeWin = ActiveWindow(contentRect: probeHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    probeWin.appearance = appearance
    probeWin.contentView = probeHost
    probeWin.setFrameOrigin(NSPoint(x: -4000, y: 0))
    probeWin.orderFrontRegardless()
    probeWin.makeKey()
    pump(0.8)
    let fittedHeight = max(480, ceil(model.measuredHeaderHeight + model.measuredContentHeight))
    probeWin.orderOut(nil)

    let container = ZStack {
        desktop
        root
            .frame(width: width, height: fittedHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(dark ? 0.18 : 0.65), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 18, x: 0, y: 8)
            .padding(28)
    }
    save(render(container, size: NSSize(width: width + 56, height: fittedHeight + 56)), "performance-\(suffix).png", radius: 16)
}
if wants("performance") { MainActor.assumeIsolated { renderPerformancePopover() } }

// MARK: - 状态三合一浮窗

@MainActor func renderStatusTrioPopover() {
    let service = StatusTrioService.shared
    let speaker = StatusTrioAudioDevice(id: "speaker", deviceID: 1, name: "MacBook Pro Speakers", category: .builtInSpeaker, isBuiltIn: true, isBluetooth: false, isOutput: true, isDefault: false)
    let airpods = StatusTrioAudioDevice(id: "airpods", deviceID: 2, name: "AirPods Pro", category: .bluetoothHeadphones, isBuiltIn: false, isBluetooth: true, isOutput: true, isDefault: true)
    let mic = StatusTrioAudioDevice(id: "mic", deviceID: 3, name: "MacBook Pro Microphone", category: .microphone, isBuiltIn: true, isBluetooth: false, isOutput: false, isDefault: true)
    let audio = StatusTrioAudioState(
        outputVolume: 0.64,
        isOutputMuted: false,
        canAdjustVolume: true,
        defaultOutput: airpods,
        defaultInput: mic,
        outputDevices: [airpods, speaker],
        inputDevices: [mic],
        isInputMuted: false
    )
    let network = StatusTrioNetworkState(
        connectionKind: .wifi,
        wifiPowerOn: true,
        wifiAvailable: true,
        ssid: "Studio-5G",
        bssid: nil,
        rssi: -48,
        signalBars: 3,
        transmitRateMbps: 1200,
        bandLabel: "5 GHz",
        interfaceName: "en0",
        ipv4Address: "192.168.1.24",
        locationStatus: .authorized,
        nearbyNetworks: [],
        isScanning: false,
        isTogglingPower: false,
        connectingNetworkID: nil,
        lastError: nil
    )
    let bluetooth = StatusTrioBluetoothState(
        isPoweredOn: true,
        devices: [
            StatusTrioBluetoothDevice(id: "bt-1", address: "00-11-22-33-44-01", name: "AirPods Pro", kind: .headphones, isConnected: true, isAudio: true,
                                       battery: BluetoothBatteryReading(id: "bt-1", name: "AirPods Pro", kind: .headphones, percent: nil, leftPercent: 92, rightPercent: 90, casePercent: 78)),
            StatusTrioBluetoothDevice(id: "bt-2", address: "00-11-22-33-44-02", name: "Magic Keyboard", kind: .keyboard, isConnected: true, isAudio: false,
                                       battery: BluetoothBatteryReading(id: "bt-2", name: "Magic Keyboard", kind: .keyboard, percent: 84, leftPercent: nil, rightPercent: nil, casePercent: nil)),
            StatusTrioBluetoothDevice(id: "bt-3", address: "00-11-22-33-44-03", name: "MX Master 3S", kind: .mouse, isConnected: true, isAudio: false,
                                       battery: BluetoothBatteryReading(id: "bt-3", name: "MX Master 3S", kind: .mouse, percent: 68, leftPercent: nil, rightPercent: nil, casePercent: nil)),
        ],
        busyDeviceIDs: [],
        lastError: nil
    )
    let battery = BatteryDetails(percent: 86, isCharging: true, isFullyCharged: false, externalConnected: true, isLowPowerMode: false, powerWatts: 22.4, inputPowerWatts: 46.8, systemPowerWatts: 24.4, adapterWatts: 96, timeRemainingMinutes: 28, cycleCount: 42, healthPercent: 99, temperatureCelsius: 31.5)

    service.showPreview(audio: audio, network: network, bluetooth: bluetooth, battery: battery)

    let model = StatusTrioPopoverModel()
    model.isPresented = true
    model.needsScrolling = false

    let width = StatusTrioPopoverView.panelWidth
    let cardBg = dark ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.92) : Color(red: 0.96, green: 0.97, blue: 0.99).opacity(0.92)
    let root = StatusTrioPopoverView(
        configStore: config,
        service: service,
        model: model,
        onOpenSettings: { _ in },
        onDismiss: {}
    )
    .background(cardBg)
    .environment(\.controlActiveState, .key)

    let probeHost = NSHostingView(rootView: root.frame(width: width, height: 640))
    probeHost.frame = NSRect(x: 0, y: 0, width: width, height: 640)
    let probeWin = ActiveWindow(contentRect: probeHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    probeWin.appearance = appearance
    probeWin.contentView = probeHost
    probeWin.setFrameOrigin(NSPoint(x: -4000, y: 0))
    probeWin.orderFrontRegardless()
    probeWin.makeKey()
    pump(0.8)
    let fittedHeight = max(440, ceil(model.measuredContentHeight))
    probeWin.orderOut(nil)

    let container = ZStack {
        desktop
        root
            .frame(width: width, height: fittedHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(dark ? 0.18 : 0.65), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 18, x: 0, y: 8)
            .padding(28)
    }
    save(render(container, size: NSSize(width: width + 56, height: fittedHeight + 56)), "status-trio-\(suffix).png", radius: 16)
}
if wants("status-trio") { MainActor.assumeIsolated { renderStatusTrioPopover() } }

try? FileManager.default.removeItem(at: scratch)
defaults.removePersistentDomain(forName: suite)
exit(0)
