// SPDX-License-Identifier: MIT

import AppKit
import Combine

/// 追踪本进程内正在占用输入的 NSMenu（状态栏菜单、贴图/搜索右键菜单及子菜单等）。
/// 热键截图先冻结画面保留菜单，再取消菜单跟踪并等事件循环退回默认模式，避免选区窗口被旧菜单吞掉鼠标和 Esc。
@MainActor
final class ActiveMenuTracker {
    private struct WeakMenu {
        weak var value: NSMenu?
    }

    private let notificationCenter: NotificationCenter
    private var notificationMenus: [ObjectIdentifier: WeakMenu] = [:]
    private var delegateMenus: [ObjectIdentifier: WeakMenu] = [:]
    private var waiters: [() -> Void] = []
    private var observers: [NSObjectProtocol] = []

    init(notificationCenter: NotificationCenter = .default, observeNotifications: Bool = true) {
        self.notificationCenter = notificationCenter
        guard observeNotifications else { return }
        observers.append(notificationCenter.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let menu = note.object as? NSMenu else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.didBeginTracking(menu) }
            } else {
                DispatchQueue.main.async { self?.didBeginTracking(menu) }
            }
        })
        observers.append(notificationCenter.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let menu = note.object as? NSMenu else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.didEndTracking(menu) }
            } else {
                DispatchQueue.main.async { self?.didEndTracking(menu) }
            }
        })
    }

    deinit {
        observers.forEach(notificationCenter.removeObserver)
    }

    func didBeginTracking(_ menu: NSMenu) {
        notificationMenus[ObjectIdentifier(menu)] = WeakMenu(value: menu)
    }

    func didEndTracking(_ menu: NSMenu) {
        let id = ObjectIdentifier(menu)
        notificationMenus.removeValue(forKey: id)
        delegateMenus.removeValue(forKey: id)
        resumeWaitersIfIdle()
    }

    func noteMenuOpened(_ menu: NSMenu) {
        delegateMenus[ObjectIdentifier(menu)] = WeakMenu(value: menu)
    }

    func noteMenuClosed(_ menu: NSMenu) {
        delegateMenus.removeValue(forKey: ObjectIdentifier(menu))
        resumeWaitersIfIdle()
    }

    var activeMenuCount: Int {
        liveMenus().count
    }

    private func pruneDeadEntries() {
        notificationMenus = notificationMenus.filter { $0.value.value != nil }
        delegateMenus = delegateMenus.filter { $0.value.value != nil }
    }

    private func liveMenus() -> [NSMenu] {
        pruneDeadEntries()
        var seen: Set<ObjectIdentifier> = []
        var result: [NSMenu] = []
        for (id, weakMenu) in notificationMenus {
            if let menu = weakMenu.value, seen.insert(id).inserted { result.append(menu) }
        }
        for (id, weakMenu) in delegateMenus {
            if let menu = weakMenu.value, seen.insert(id).inserted { result.append(menu) }
        }
        return result
    }

    private func resumeWaitersIfIdle() {
        pruneDeadEntries()
        guard notificationMenus.isEmpty, delegateMenus.isEmpty else { return }
        let pending = waiters
        waiters.removeAll()
        for resume in pending { resume() }
    }

    /// 结束当前进程内任何活跃菜单的输入跟踪，并等待主运行循环退回 `.default` 模式。
    /// 内置超时保护，防止个别系统通知缺失导致截图永久卡死。
    func releaseInputForCapture(timeout: TimeInterval = 0.5, defaultModeTimeout: TimeInterval = 0.25) async -> Bool {
        let menus = liveMenus()
        let inTrackingMode = RunLoop.main.currentMode == .eventTracking
        guard !menus.isEmpty || inTrackingMode else { return false }

        let began = ProcessInfo.processInfo.systemUptime
        Log.capture.notice("capture.menuRelease requested menus=\(menus.count, privacy: .public) trackingMode=\(inTrackingMode, privacy: .public)")

        if !menus.isEmpty {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumed = false
                let finish: @MainActor () -> Void = {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
                waiters.append { finish() }
                for menu in menus.reversed() {
                    menu.cancelTrackingWithoutAnimation()
                }
                // 若 cancelTrackingWithoutAnimation 已同步触发结束通知，resumed 已为 true。
                if !resumed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        MainActor.assumeIsolated {
                            guard !resumed else { return }
                            self?.notificationMenus.removeAll()
                            self?.delegateMenus.removeAll()
                            finish()
                        }
                    }
                }
            }
        }

        if RunLoop.main.currentMode != nil {
            await waitForDefaultRunLoopMode(timeout: defaultModeTimeout)
        }

        let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
        Log.capture.notice("capture.menuRelease done elapsedMs=\(elapsedMs, privacy: .public) remaining=\(self.activeMenuCount, privacy: .public)")
        return true
    }

    private func waitForDefaultRunLoopMode(timeout: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let finish: @MainActor () -> Void = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            let mainLoop = CFRunLoopGetMain()
            CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.defaultMode.rawValue) {
                MainActor.assumeIsolated { finish() }
            }
            CFRunLoopWakeUp(mainLoop)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated { finish() }
            }
        }
    }
}

/// 承载性能监控静动分层图层的轻量宿主：固定背景只画一次，各变动列使用独立双缓冲 IOSurface 局部刷新；点击与悬停直接透传给 NSStatusBarButton。
private final class StatusBarContentView: NSView {
    private let contentLayer = CALayer()
    private let staticLayer = CALayer()
    private var slotLayers: [CALayer] = []
    private let trioLayer = CALayer()
    private var contentSize = NSSize.zero
    private var contentScale: CGFloat = 2
    private var trioSize = NSSize.zero
    private var trioScale: CGFloat = 2
    private var trioOriginX: CGFloat?
    var onAppearanceChanged: (() -> Void)?
    var onWindowChanged: ((NSWindow?) -> Void)?
    var onTrioScrollWheel: ((NSEvent) -> Void)?
    var onTrioMiddleClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.width, .height]
        staticLayer.contentsGravity = .resize
        contentLayer.addSublayer(staticLayer)
        trioLayer.contentsGravity = .resize
        layer?.addSublayer(contentLayer)
        layer?.addSublayer(trioLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent,
           trioSize.width > 0,
           trioLayer.frame.insetBy(dx: -3, dy: -3).contains(point) {
            switch event.type {
            case .scrollWheel, .otherMouseDown, .otherMouseUp:
                return self
            default:
                break
            }
        }
        return nil
    }

    override func scrollWheel(with event: NSEvent) {
        onTrioScrollWheel?(event)
    }

    override func otherMouseDown(with event: NSEvent) {}

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard trioLayer.frame.insetBy(dx: -3, dy: -3).contains(local) else { return }
        onTrioMiddleClick?()
    }

    var contentOrigin: CGPoint {
        contentLayer.frame.origin
    }

    var contentSizeValue: NSSize {
        contentSize
    }

    var trioFrame: CGRect {
        trioLayer.frame
    }

    var currentTint: PerformanceMenuBarImage.Tint {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .darkMenuBar : .lightMenuBar
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChanged?(window)
    }

    func apply(_ update: PerformanceMenuBarImage.MenuBarIncrementalUpdate) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let staticData = update.staticLayer {
            contentSize = staticData.size
            contentScale = max(1, staticData.scale)
            trioOriginX = staticData.trioOriginX
            staticLayer.contentsScale = contentScale
            staticLayer.contents = staticData.cgImage
            staticLayer.frame = CGRect(origin: .zero, size: contentSize)
            rebuildSlotLayers(staticData.slots, scale: contentScale)
            layoutContentLayer()
        }
        for patch in update.patches where slotLayers.indices.contains(patch.slotIndex) {
            let slotLayer = slotLayers[patch.slotIndex]
            slotLayer.contentsScale = max(1, patch.scale)
            slotLayer.contents = patch.contents
        }
        CATransaction.commit()
    }

    func clearPerformance() {
        contentSize = .zero
        trioOriginX = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        staticLayer.contents = nil
        staticLayer.frame = .zero
        for slotLayer in slotLayers {
            slotLayer.contents = nil
            slotLayer.removeFromSuperlayer()
        }
        slotLayers.removeAll()
        layoutContentLayer()
        CATransaction.commit()
    }

    func setTrio(cgImage: CGImage?, size: NSSize, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trioSize = size
        trioScale = max(1, scale)
        trioLayer.contentsScale = trioScale
        trioLayer.contents = cgImage
        layoutContentLayer()
        CATransaction.commit()
    }

    func clearTrio() {
        guard trioSize != .zero || trioLayer.contents != nil else { return }
        trioSize = .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trioLayer.contents = nil
        layoutContentLayer()
        CATransaction.commit()
    }

    func clear() {
        contentSize = .zero
        trioSize = .zero
        trioOriginX = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        staticLayer.contents = nil
        staticLayer.frame = .zero
        for slotLayer in slotLayers {
            slotLayer.contents = nil
            slotLayer.removeFromSuperlayer()
        }
        slotLayers.removeAll()
        trioLayer.contents = nil
        trioLayer.frame = .zero
        contentLayer.frame = .zero
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutContentLayer()
        CATransaction.commit()
    }

    private func rebuildSlotLayers(_ layouts: [PerformanceMenuBarImage.MenuBarSlotLayout], scale: CGFloat) {
        while slotLayers.count > layouts.count {
            slotLayers.removeLast().removeFromSuperlayer()
        }
        while slotLayers.count < layouts.count {
            let slotLayer = CALayer()
            slotLayer.contentsGravity = .resize
            contentLayer.addSublayer(slotLayer)
            slotLayers.append(slotLayer)
        }
        for (index, layout) in layouts.enumerated() {
            let slotLayer = slotLayers[index]
            slotLayer.contents = nil
            slotLayer.contentsScale = scale
            slotLayer.frame = layout.frame
        }
    }

    private func layoutContentLayer() {
        let hasPerf = contentSize.width > 0 && contentSize.height > 0
        let hasTrio = trioSize.width > 0 && trioSize.height > 0
        let scale = max(1, max(contentScale, trioScale))

        switch (hasPerf, hasTrio) {
        case (true, true):
            let startX = (((bounds.width - contentSize.width) * 0.5) * scale).rounded() / scale
            let perfY = (((bounds.height - contentSize.height) * 0.5) * scale).rounded() / scale
            let trioOffset = trioOriginX ?? (contentSize.width + StatusMenu.trioSpacing)
            let trioX = ((startX + trioOffset) * scale).rounded() / scale
            let trioY = (((bounds.height - trioSize.height) * 0.5) * scale).rounded() / scale
            contentLayer.frame = CGRect(x: startX, y: perfY, width: contentSize.width, height: contentSize.height)
            trioLayer.frame = CGRect(x: trioX, y: trioY, width: trioSize.width, height: trioSize.height)
        case (true, false):
            let x = (((bounds.width - contentSize.width) * 0.5) * scale).rounded() / scale
            let y = (((bounds.height - contentSize.height) * 0.5) * scale).rounded() / scale
            contentLayer.frame = CGRect(x: x, y: y, width: contentSize.width, height: contentSize.height)
            trioLayer.frame = .zero
        case (false, true):
            let x = (((bounds.width - trioSize.width) * 0.5) * scale).rounded() / scale
            let y = (((bounds.height - trioSize.height) * 0.5) * scale).rounded() / scale
            contentLayer.frame = .zero
            trioLayer.frame = CGRect(x: x, y: y, width: trioSize.width, height: trioSize.height)
        case (false, false):
            contentLayer.frame = .zero
            trioLayer.frame = .zero
        }
    }
}

/// 菜单栏状态项：左键展开系统监控浮窗（关闭监控时直达设置），右键弹出极简快捷菜单。
final class StatusMenu: NSObject, NSMenuDelegate, NSViewToolTipOwner {
    /// 状态栏按钮贴合内容宽度本身，不再叠加额外水平留白，尽可能节省顶部菜单栏空间。
    static let compactHorizontalPadding: CGFloat = 0
    static let trioSpacing: CGFloat = 4

    static func statusItemLength(for imageWidth: CGFloat, active: Bool) -> CGFloat {
        active ? ceil(imageWidth) + compactHorizontalPadding : NSStatusItem.squareLength
    }

    static func combinedWidth(performanceWidth: CGFloat, trioWidth: CGFloat, hasPerformance: Bool, hasTrio: Bool) -> CGFloat {
        switch (hasPerformance, hasTrio) {
        case (true, true): performanceWidth + trioSpacing + trioWidth
        case (true, false): performanceWidth
        case (false, true): trioWidth + 4
        case (false, false): NSStatusItem.squareLength
        }
    }

    static func trioSlot(
        performanceConfig: PerformanceConfig,
        statusTrioConfig: StatusTrioConfig,
        trioWidth: CGFloat
    ) -> PerformanceMenuBarImage.MenuBarTrioSlot? {
        guard performanceConfig.isActive,
              statusTrioConfig.isIntegratedWithMonitor,
              trioWidth > 0 else {
            return nil
        }
        return PerformanceMenuBarImage.MenuBarTrioSlot(
            insertIndex: statusTrioConfig.activeInsertIndex(in: performanceConfig),
            width: ceil(trioWidth),
            spacing: trioSpacing
        )
    }

    private var item: NSStatusItem?
    private let configStore: ConfigStore
    private let state: AppState
    private let activeMenus: ActiveMenuTracker?
    private let openSettings: (SettingsTab?) -> Void
    private let openClipboard: () -> Void
    private let openFileSearch: () -> Void
    private let openTranslation: () -> Void
    private let capture: (CaptureMode) -> Void
    private let captureDelayed: (CaptureMode, Int) -> Void
    private let startRecording: (_ fullscreen: Bool) -> Void
    private let pinClipboard: () -> Void
    private let performance = PerformanceMonitor.shared
    private let contentView = StatusBarContentView()
    private var mainLayerRenderer: PerformanceMenuBarLayerRenderer?
    private var popover: PerformancePopoverController?
    private var performanceConfig = PerformanceConfig()
    private var statusTrioConfig = StatusTrioConfig()
    private var trioScrollAccumulator = StatusTrioScrollAccumulator()
    private var hideMenuBarIcon = false
    private var subscriptions: Set<AnyCancellable> = []
    private var trioSubscription: AnyCancellable?

    private struct ObservedConfig: Equatable {
        let performance: PerformanceConfig
        let statusTrio: StatusTrioConfig
        let hideMenuBarIcon: Bool
        let downloadsEnabled: Bool
    }

    private struct LayoutKey: Equatable {
        let active: Bool
        let visual: PerformanceConfig.VisualSignature
        let scale: Int
        let trioIntegrated: Bool
        let trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot?
        let trioWidth: Int
        let trioHeight: Int
    }

    private struct RenderKey: Equatable {
        let active: Bool
        let needsAttention: Bool
        let tint: PerformanceMenuBarImage.Tint
        let visual: PerformanceMenuBarImage.VisualKey?
    }

    private struct TrioRenderKey: Equatable {
        let state: StatusTrioIconState
        let tint: StatusTrioIconTint
        let scale: Int
    }

    private struct AccessibilityKey: Equatable {
        let allGood: Bool
        let values: [String]
    }

    private var lastLayoutKey: LayoutKey?
    private var lastRenderKey: RenderKey?
    private var lastTrioRenderKey: TrioRenderKey?
    private var lastSlotKeys: [PerformanceMenuBarImage.MenuBarSlotKey]?
    private var lastAllGood: Bool?
    private var lastAccessibilityKey: AccessibilityKey?
    private var toolTipTag: NSView.ToolTipTag?
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?
    private weak var observedWindow: NSWindow?

    init(
        configStore: ConfigStore,
        state: AppState,
        activeMenus: ActiveMenuTracker? = nil,
        openSettings: @escaping (SettingsTab?) -> Void,
        openClipboard: @escaping () -> Void = {},
        openFileSearch: @escaping () -> Void = {},
        openTranslation: @escaping () -> Void = {},
        capture: @escaping (CaptureMode) -> Void = { _ in },
        captureDelayed: @escaping (CaptureMode, Int) -> Void = { _, _ in },
        startRecording: @escaping (_ fullscreen: Bool) -> Void = { _ in },
        pinClipboard: @escaping () -> Void = { MainActor.assumeIsolated { ScreenPins.shared.showClipboard() } }
    ) {
        self.configStore = configStore
        self.state = state
        self.activeMenus = activeMenus
        self.openSettings = openSettings
        self.openClipboard = openClipboard
        self.openFileSearch = openFileSearch
        self.openTranslation = openTranslation
        self.capture = capture
        self.captureDelayed = captureDelayed
        self.startRecording = startRecording
        self.pinClipboard = pinClipboard
        let initialConfig = configStore.config
        self.performanceConfig = initialConfig.performance
        self.statusTrioConfig = initialConfig.statusTrio
        self.hideMenuBarIcon = initialConfig.general.hideMenuBarIcon
        super.init()

        contentView.onAppearanceChanged = { [weak self] in
            self?.updateIcon()
        }
        contentView.onWindowChanged = { [weak self] window in
            self?.observeWindowOcclusion(window)
        }
        contentView.onTrioScrollWheel = { [weak self] event in
            guard let self, self.statusTrioConfig.isIntegratedWithMonitor else { return }
            MainActor.assumeIsolated {
                StatusTrioStatusItem.adjustVolumeWithScroll(
                    event,
                    accumulator: &self.trioScrollAccumulator,
                    config: self.statusTrioConfig
                )
            }
        }
        contentView.onTrioMiddleClick = { [weak self] in
            guard let self, self.statusTrioConfig.isIntegratedWithMonitor else { return }
            MainActor.assumeIsolated {
                StatusTrioStatusItem.toggleOutputMuteWithHUD(config: self.statusTrioConfig)
            }
        }

        performance.onMenuBarFrame = { [weak self] frame in
            self?.applyMenuBarFrame(frame)
        }

        performance.apply(performanceConfig, menuBarHidden: hideMenuBarIcon)
        updateIcon()

        configStore.$config
            .map {
                ObservedConfig(
                    performance: $0.performance,
                    statusTrio: $0.statusTrio,
                    hideMenuBarIcon: $0.general.hideMenuBarIcon,
                    downloadsEnabled: $0.downloads.enabled
                )
            }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] observed in
                guard let self else { return }
                self.performanceConfig = observed.performance
                self.statusTrioConfig = observed.statusTrio
                self.hideMenuBarIcon = observed.hideMenuBarIcon
                if !observed.statusTrio.isIntegratedWithMonitor {
                    self.trioScrollAccumulator.reset()
                }
                MainActor.assumeIsolated {
                    self.popover?.model.downloadsEnabled = observed.downloadsEnabled
                }
                if !observed.performance.enabled || observed.hideMenuBarIcon {
                    MainActor.assumeIsolated { self.popover?.close() }
                }
                self.performance.apply(observed.performance, menuBarHidden: observed.hideMenuBarIcon)
                self.syncIntegratedTrioSubscription()
                self.updateIcon()
            }
            .store(in: &subscriptions)

        syncIntegratedTrioSubscription()

        Publishers.Merge3(
            state.$accessibilityGranted.removeDuplicates(),
            state.$inputMonitoringGranted.removeDuplicates(),
            state.$eventTapRunning.removeDuplicates()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.updateIcon() }
        .store(in: &subscriptions)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lastLayoutKey = nil
            self.lastRenderKey = nil
            self.lastSlotKeys = nil
            self.updateIcon()
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncMenuBarOcclusion()
        }
    }

    deinit {
        if Thread.isMainThread {
            MainActor.assumeIsolated { popover?.close() }
        }
        performance.onMenuBarFrame = nil
        if let tag = toolTipTag { item?.button?.removeToolTip(tag) }
        if let item { NSStatusBar.system.removeStatusItem(item) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }

    private func ensureStatusItem() -> NSStatusItem {
        if let item { return item }
        PerformanceMenuBarImage.prepareForBackgroundRendering()
        let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = created
        created.menu = nil
        if let button = created.button {
            button.imageScaling = .scaleNone
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            contentView.frame = button.bounds
            contentView.isHidden = true
            button.addSubview(contentView)
            observeWindowOcclusion(button.window)
        }
        lastLayoutKey = nil
        lastRenderKey = nil
        lastTrioRenderKey = nil
        lastSlotKeys = nil
        lastAllGood = nil
        lastAccessibilityKey = nil
        return created
    }

    private func removeStatusItem() {
        MainActor.assumeIsolated { popover?.close() }
        performance.updateMenuBarTarget(nil)
        performance.setMenuBarOccluded(false)
        observeWindowOcclusion(nil)
        if let existing = item {
            if let tag = toolTipTag {
                existing.button?.removeToolTip(tag)
                toolTipTag = nil
            }
            contentView.clear()
            contentView.isHidden = true
            contentView.removeFromSuperview()
            NSStatusBar.system.removeStatusItem(existing)
            item = nil
        }
        mainLayerRenderer = nil
        lastLayoutKey = nil
        lastRenderKey = nil
        lastTrioRenderKey = nil
        lastSlotKeys = nil
        lastAllGood = nil
        lastAccessibilityKey = nil
    }

    static func downloadToolTipLine(
        activeCount: Int,
        speedBytesPerSec: Double,
        primaryTitle: String?,
        primaryProgressPercent: Int?
    ) -> String? {
        guard activeCount > 0 else { return nil }
        let truncated = primaryTitle.map { title in
            title.count > 18 ? String(title.prefix(17)) + "…" : title
        }
        if let truncated, let pct = primaryProgressPercent {
            if speedBytesPerSec > 0 {
                return L("下载：%ld 项进行中 · ↓ %@/s（%@ %ld%%）", activeCount, PrismByteFormatter.format(Int64(speedBytesPerSec)), truncated, pct)
            }
            return L("下载：%ld 项进行中（%@ %ld%%）", activeCount, truncated, pct)
        }
        if speedBytesPerSec > 0 {
            return L("下载：%ld 项进行中 · ↓ %@/s", activeCount, PrismByteFormatter.format(Int64(speedBytesPerSec)))
        }
        return L("下载：%ld 项进行中", activeCount)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let name = state.allGood ? L("PrismKit") : L("PrismKit：需要授权")
        let snapshot = performance.currentSnapshot
        var values: [String] = performanceConfig.isActive
            ? performanceConfig.metrics.map { "\($0.title)：\(snapshot.text($0))" }
            : []
        if statusTrioConfig.isIntegratedWithMonitor {
            let trioSummary = MainActor.assumeIsolated { () -> String in
                let trio = StatusTrioService.shared
                let vol = trio.audio.isOutputMuted
                    ? L("静音")
                    : "\(Int((trio.audio.outputVolume * 100).rounded()))%"
                let net: String = switch trio.network.connectionKind {
                case .wifi: trio.network.ssid ?? "Wi-Fi"
                case .ethernet: L("以太网")
                case .wifiOff: L("Wi-Fi 已关闭")
                case .disconnected: L("未连接")
                }
                if trio.hasBattery, let bat = trio.battery {
                    var batNotes: [String] = []
                    if trio.chargingState != .system, ChargingManager.isInstantiated {
                        batNotes.append(ChargingManager.shared.phase.compactStatusText)
                    } else if bat.isCharging {
                        batNotes.append(L("充电中"))
                    } else if bat.externalConnected {
                        batNotes.append(L("已插电"))
                    }
                    if bat.isLowPowerMode {
                        batNotes.append(L("低电量模式"))
                    }
                    if batNotes.isEmpty {
                        return L("状态：音量 %@ · %@ · 电量 %ld%%", vol, net, bat.percent)
                    }
                    return L("状态：音量 %@ · %@ · 电量 %ld%%（%@）", vol, net, bat.percent, batNotes.joined(separator: " · "))
                }
                return L("状态：音量 %@ · %@", vol, net)
            }
            let insertAt = performanceConfig.isActive
                ? min(max(0, statusTrioConfig.activeInsertIndex(in: performanceConfig)), values.count)
                : values.count
            values.insert(trioSummary, at: insertAt)
        }
        if configStore.config.downloads.enabled, DownloadWorkbenchController.isInstantiated {
            let downloadLine = MainActor.assumeIsolated { () -> String? in
                let dl = DownloadWorkbenchController.shared
                let activeTasks = dl.tasks.filter { $0.status.isActive }
                let primary = activeTasks.first
                return Self.downloadToolTipLine(
                    activeCount: activeTasks.count,
                    speedBytesPerSec: dl.effectiveSpeedBytesPerSec,
                    primaryTitle: primary?.title,
                    primaryProgressPercent: primary.map { Int(($0.progressFraction * 100).rounded()) }
                )
            }
            if let downloadLine {
                values.append(downloadLine)
            }
        }
        let hint = performanceConfig.enabled ? L("左键查看监控，右键更多操作") : L("点击打开设置")
        let lines = [name] + values + [hint]
        return lines.joined(separator: "\n")
    }

    private func refreshToolTipRegion(on button: NSStatusBarButton) {
        if let tag = toolTipTag { button.removeToolTip(tag) }
        toolTipTag = button.addToolTip(button.bounds, owner: self, userData: nil)
    }

    private func observeWindowOcclusion(_ window: NSWindow?) {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        observedWindow = window
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.syncMenuBarOcclusion()
            }
        }
        syncMenuBarOcclusion()
    }

    private func syncMenuBarOcclusion() {
        guard !hideMenuBarIcon,
              performanceConfig.isActive,
              NSScreen.screens.count <= 1,
              let window = observedWindow ?? item?.button?.window else {
            performance.setMenuBarOccluded(false)
            return
        }
        performance.setMenuBarOccluded(!window.occlusionState.contains(.visible))
    }

    private func updateIcon() {
        guard !hideMenuBarIcon else {
            removeStatusItem()
            return
        }
        let item = ensureStatusItem()
        guard let button = item.button else { return }
        let active = performanceConfig.isActive
        let trioIntegrated = statusTrioConfig.isIntegratedWithMonitor
        let needsAttention = !state.allGood
        let scale = PerformanceMenuBarImage.backingScale()
        let quantizedScale = max(1, Int(scale.rounded()))
        let effectiveConfig = active ? performanceConfig : PerformanceConfig()
        let trioSize = trioIntegrated ? MainActor.assumeIsolated {
            StatusTrioIconRenderer.iconSize(
                style: statusTrioConfig.iconStyle,
                size: statusTrioConfig.iconSize,
                hasBattery: StatusTrioService.shared.hasBattery
            )
        } : .zero
        let trioSlot = Self.trioSlot(
            performanceConfig: performanceConfig,
            statusTrioConfig: statusTrioConfig,
            trioWidth: trioSize.width
        )
        let layoutKey = LayoutKey(
            active: active,
            visual: effectiveConfig.visualSignature,
            scale: quantizedScale,
            trioIntegrated: trioIntegrated,
            trioSlot: trioSlot,
            trioWidth: Int(ceil(trioSize.width)),
            trioHeight: Int(ceil(trioSize.height))
        )
        let layoutChanged = layoutKey != lastLayoutKey

        if !active && !trioIntegrated {
            let renderKey = RenderKey(active: false, needsAttention: needsAttention, tint: .template, visual: nil)
            if layoutChanged || renderKey != lastRenderKey {
                lastRenderKey = renderKey
                lastTrioRenderKey = nil
                lastLayoutKey = layoutKey
                lastSlotKeys = nil
                mainLayerRenderer = nil
                performance.updateMenuBarTarget(nil)
                performance.setMenuBarOccluded(false)
                contentView.isHidden = true
                contentView.clear()
                item.length = NSStatusItem.squareLength
                button.image = BrandMark.menuBarImage(needsAttention: needsAttention)
                refreshToolTipRegion(on: button)
            }
            syncAccessibility(active: false, layoutChanged: layoutChanged)
            return
        }

        if !active && trioIntegrated {
            let renderKey = RenderKey(active: false, needsAttention: needsAttention, tint: .template, visual: nil)
            if layoutChanged || renderKey != lastRenderKey {
                lastRenderKey = renderKey
                lastLayoutKey = layoutKey
                lastSlotKeys = nil
                mainLayerRenderer = nil
                performance.updateMenuBarTarget(nil)
                performance.setMenuBarOccluded(false)
                contentView.clearPerformance()
                let totalWidth = Self.combinedWidth(
                    performanceWidth: 0,
                    trioWidth: trioSize.width,
                    hasPerformance: false,
                    hasTrio: true
                )
                item.length = Self.statusItemLength(for: totalWidth, active: true)
                contentView.frame = button.bounds
                refreshToolTipRegion(on: button)
            }
            if button.image != nil {
                button.image = nil
            }
            if contentView.isHidden {
                contentView.isHidden = false
            }
            updateIntegratedTrioLayer(force: layoutChanged)
            syncAccessibility(active: false, layoutChanged: layoutChanged)
            return
        }

        let tint = contentView.currentTint
        let current = performance.currentState
        let visual = PerformanceMenuBarImage.visualKey(
            snapshot: current.snapshot, history: current.history,
            configuration: performanceConfig, needsAttention: needsAttention, scale: scale,
            trioSlot: trioSlot
        )
        let renderKey = RenderKey(active: true, needsAttention: needsAttention, tint: tint, visual: visual)
        let brandCG = performanceConfig.hideBrandIcon ? nil : BrandMark.menuBarCGImage(needsAttention: needsAttention)
        let target = PerformanceMonitor.MenuBarRenderTarget(
            config: performanceConfig,
            needsAttention: needsAttention,
            tint: tint,
            scale: scale,
            brandCG: brandCG,
            trioSlot: trioSlot
        )

        let needsStatic = layoutChanged
            || lastSlotKeys == nil
            || lastRenderKey?.active != true
            || lastRenderKey?.tint != tint
            || lastRenderKey?.needsAttention != needsAttention

        if layoutChanged || renderKey != lastRenderKey {
            let renderer = mainLayerRenderer ?? {
                let created = PerformanceMenuBarLayerRenderer()
                mainLayerRenderer = created
                return created
            }()
            if let update = renderer.renderIncremental(
                snapshot: current.snapshot,
                history: current.history,
                configuration: performanceConfig,
                needsAttention: needsAttention,
                tint: tint,
                scale: scale,
                brandCG: brandCG,
                emitStatic: needsStatic,
                trioSlot: trioSlot,
                previousVisual: lastRenderKey?.visual,
                previousTint: lastRenderKey?.tint,
                previousSlotKeys: lastSlotKeys
            ) {
                lastRenderKey = renderKey
                lastSlotKeys = update.slotKeys
                if layoutChanged {
                    lastLayoutKey = layoutKey
                    let totalWidth = update.staticLayer?.size.width
                        ?? PerformanceMenuBarImage.width(for: performanceConfig, trioSlot: trioSlot)
                    item.length = Self.statusItemLength(for: totalWidth, active: true)
                    contentView.frame = button.bounds
                    refreshToolTipRegion(on: button)
                }
                if button.image != nil {
                    button.image = nil
                }
                if contentView.isHidden {
                    contentView.isHidden = false
                }
                contentView.apply(update)
                if trioIntegrated {
                    updateIntegratedTrioLayer(force: layoutChanged)
                } else {
                    lastTrioRenderKey = nil
                    contentView.clearTrio()
                }
                if NSScreen.screens.count > 1 {
                    button.setNeedsDisplay(button.bounds)
                }
                performance.updateMenuBarTarget(
                    target,
                    renderedVisual: update.visualKey,
                    renderedSlotKeys: update.slotKeys,
                    renderedTint: tint,
                    renderedStatic: true
                )
            } else {
                performance.updateMenuBarTarget(target)
                if trioIntegrated {
                    updateIntegratedTrioLayer(force: layoutChanged)
                } else {
                    lastTrioRenderKey = nil
                    contentView.clearTrio()
                }
            }
        } else {
            if trioIntegrated {
                updateIntegratedTrioLayer(force: false)
            } else {
                lastTrioRenderKey = nil
                contentView.clearTrio()
            }
            performance.updateMenuBarTarget(
                target,
                renderedVisual: visual,
                renderedSlotKeys: lastSlotKeys,
                renderedTint: tint,
                renderedStatic: lastSlotKeys != nil
            )
        }

        syncMenuBarOcclusion()
        syncAccessibility(active: true, layoutChanged: layoutChanged, snapshot: current.snapshot)
    }

    private func syncIntegratedTrioSubscription() {
        if !hideMenuBarIcon && statusTrioConfig.isIntegratedWithMonitor {
            guard trioSubscription == nil else { return }
            MainActor.assumeIsolated {
                let trioService = StatusTrioService.shared
                trioSubscription = Publishers.MergeMany([
                    trioService.$audio.map { _ in () }.eraseToAnyPublisher(),
                    trioService.$network.map { _ in () }.eraseToAnyPublisher(),
                    trioService.$battery.map { _ in () }.eraseToAnyPublisher(),
                    trioService.$hasBattery.map { _ in () }.eraseToAnyPublisher(),
                    trioService.$chargingState.map { _ in () }.eraseToAnyPublisher(),
                ])
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self, self.statusTrioConfig.isIntegratedWithMonitor else { return }
                    self.updateIntegratedTrioLayer(force: false)
                }
            }
        } else {
            trioSubscription = nil
        }
    }

    private func updateIntegratedTrioLayer(force: Bool) {
        guard !hideMenuBarIcon, statusTrioConfig.isIntegratedWithMonitor, let item, let button = item.button else {
            lastTrioRenderKey = nil
            contentView.clearTrio()
            return
        }
        let scale = StatusTrioIconRenderer.backingScale()
        let tint: StatusTrioIconTint = contentView.currentTint == .darkMenuBar ? .darkMenuBar : .lightMenuBar
        let (iconState, trioSize) = MainActor.assumeIsolated { () -> (StatusTrioIconState, NSSize) in
            let s = StatusTrioService.shared.iconState(config: statusTrioConfig)
            let sz = StatusTrioIconRenderer.iconSize(style: s.style, size: s.size, hasBattery: s.hasBattery)
            return (s, sz)
        }
        let expectedWidth = Int(ceil(trioSize.width))
        let expectedHeight = Int(ceil(trioSize.height))
        let expectedSlot = Self.trioSlot(
            performanceConfig: performanceConfig,
            statusTrioConfig: statusTrioConfig,
            trioWidth: trioSize.width
        )
        if let lastLayoutKey,
           (!lastLayoutKey.trioIntegrated
            || lastLayoutKey.trioSlot != expectedSlot
            || lastLayoutKey.trioWidth != expectedWidth
            || lastLayoutKey.trioHeight != expectedHeight) {
            updateIcon()
            return
        }
        let key = TrioRenderKey(state: iconState, tint: tint, scale: max(1, Int(scale.rounded())))
        if !force && key == lastTrioRenderKey {
            return
        }
        lastTrioRenderKey = key
        if let cg = StatusTrioIconRenderer.renderCGImage(state: iconState, tint: tint, scale: scale) {
            contentView.setTrio(cgImage: cg, size: trioSize, scale: scale)
            let totalWidth: CGFloat = if performanceConfig.isActive {
                PerformanceMenuBarImage.width(for: performanceConfig, trioSlot: expectedSlot)
            } else {
                Self.combinedWidth(
                    performanceWidth: 0,
                    trioWidth: trioSize.width,
                    hasPerformance: false,
                    hasTrio: true
                )
            }
            let targetLength = Self.statusItemLength(for: totalWidth, active: true)
            if abs(item.length - targetLength) > 0.5 {
                item.length = targetLength
                contentView.frame = button.bounds
                refreshToolTipRegion(on: button)
            }
            if NSScreen.screens.count > 1 {
                button.setNeedsDisplay(button.bounds)
            }
        }
    }

    var hasMainLayerRenderer: Bool {
        mainLayerRenderer != nil
    }

    var currentMenuBarTint: PerformanceMenuBarImage.Tint {
        contentView.currentTint
    }

    func applyMenuBarFrame(_ frame: PerformanceMonitor.MenuBarFrame) {
        guard !hideMenuBarIcon, let button = item?.button, performanceConfig.isActive else { return }
        let needsAttention = !state.allGood
        let expectedTint = contentView.currentTint
        let expectedAttention = performanceConfig.hideBrandIcon ? false : needsAttention
        guard frame.visualKey.visual == performanceConfig.visualSignature,
              frame.tint == expectedTint,
              frame.visualKey.needsAttention == expectedAttention,
              frame.visualKey.trioSlot == lastLayoutKey?.trioSlot
        else {
            return
        }
        let renderKey = RenderKey(
            active: true, needsAttention: needsAttention,
            tint: frame.tint, visual: frame.visualKey
        )
        let update = frame.update
        guard renderKey != lastRenderKey || update.staticLayer != nil || !update.patches.isEmpty else { return }
        lastRenderKey = renderKey
        lastSlotKeys = update.slotKeys
        if button.image != nil {
            button.image = nil
        }
        if contentView.isHidden {
            contentView.isHidden = false
        }
        contentView.apply(update)
        // Worker 渲染器已接管后续增量帧，释放主线程副本以避免长期驻留双份 IOSurface 缓冲池。
        mainLayerRenderer = nil
        if NSScreen.screens.count > 1 {
            button.setNeedsDisplay(button.bounds)
        }
        if NSWorkspace.shared.isVoiceOverEnabled {
            syncAccessibility(active: true, layoutChanged: false, snapshot: performance.currentSnapshot)
        }
    }

    private func syncAccessibility(active: Bool, layoutChanged: Bool, snapshot: PerformanceSnapshot? = nil) {
        guard let button = item?.button else { return }
        if lastAllGood != state.allGood {
            lastAllGood = state.allGood
            button.setAccessibilityLabel(state.allGood ? L("PrismKit") : L("PrismKit：需要授权"))
        }
        // 悬停提示改由 NSViewToolTipOwner 按需生成，避免无悬停时频繁重建提示与追踪区域；
        // 无障碍读数仅在配置变更或开启旁白时同步更新。
        if layoutChanged || NSWorkspace.shared.isVoiceOverEnabled {
            let source = snapshot ?? performance.currentSnapshot
            let values = active ? performanceConfig.metrics.map { "\($0.title)：\(source.text($0))" } : []
            let accessibilityKey = AccessibilityKey(allGood: state.allGood, values: values)
            if accessibilityKey != lastAccessibilityKey {
                lastAccessibilityKey = accessibilityKey
                button.setAccessibilityValue(values.joined(separator: ", "))
            }
        }
    }

    @MainActor private func ensurePopover() -> PerformancePopoverController {
        if let popover { return popover }
        let callbacks = PopoverLauncherCallbacks(
            openFileSearch: { [weak self] in self?.openFileSearch() },
            openTranslation: { [weak self] in self?.openTranslation() },
            openDownloads: { [weak self] in
                guard self?.configStore.config.downloads.enabled == true else { return }
                DownloadWorkbenchWindowController.shared.show()
            },
            openArchive: { [weak self] in
                guard self?.configStore.config.archive.enabled == true else { return }
                ArchiveWindowController.shared.show()
            },
            openLocalModels: { [weak self] in
                guard self?.configStore.config.localModels.enabled == true else { return }
                LocalModelWindowController.shared.show(section: .installed)
            },
            openAISessions: { [weak self] in
                guard self?.configStore.config.aiSessions.enabled == true else { return }
                AISessionWindowController.shared.show()
            },
            openPhoneShare: { [weak self] in
                guard self?.configStore.config.clipboard.phoneShareEnabled == true else { return }
                PhoneSharePresenter.showReceiveFromPhone()
            },
            capture: { [weak self] mode in self?.capture(mode) },
            captureDelayed: { [weak self] mode, seconds in self?.captureDelayed(mode, seconds) },
            startRecording: { [weak self] fullscreen in self?.startRecording(fullscreen) },
            stopRecording: { AreaRecorder.shared.stopRecording() },
            toggleAllPins: { ScreenPins.shared.toggleAllVisibility() }
        )
        let created = PerformancePopoverController(
            monitor: performance,
            state: state,
            configStore: configStore,
            onOpenSettings: openSettings,
            launcherCallbacks: callbacks
        )
        created.model.downloadsEnabled = configStore.config.downloads.enabled
        self.popover = created
        return created
    }

    @MainActor func releaseIdleMemory() {
        mainLayerRenderer = nil
        popover?.releaseIdleMemory()
    }

    @MainActor @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            showContextMenu(from: sender)
            return
        }

        if statusTrioConfig.isIntegratedWithMonitor,
           event?.type == .leftMouseUp,
           event?.modifierFlags.contains(.option) == true,
           let windowPoint = event?.locationInWindow {
            let localPoint = contentView.convert(windowPoint, from: nil)
            if contentView.trioFrame.insetBy(dx: -3, dy: -3).contains(localPoint) {
                StatusTrioStatusItem.toggleOutputMuteWithHUD(config: statusTrioConfig)
                return
            }
        }

        guard performanceConfig.enabled else {
            popover?.close()
            openSettings(nil)
            return
        }

        ensurePopover().toggle(relativeTo: sender, initialTab: .overview)
    }

    struct DownloadMenuTaskSummary: Equatable {
        let title: String
        let progressPercent: Int
        let etaText: String?
    }

    struct ContextMenuSnapshot {
        var config: AppConfig
        var allGood: Bool = true
        var recordingPhase: AreaRecorder.Phase = .idle
        var pinCount: Int = 0
        var arePinsHidden: Bool = false
        var keepAwakeActive: Bool = false
        var keepAwakeManualMode: KeepAwakeDuration = .off
        var keepAwakeRemaining: String? = nil
        var keepAwakeRuleAppName: String? = nil
        var presentationActive: Bool = false
        var micMuted: Bool = false
        var externalDisplays: [(id: CGDirectDisplayID, name: String)] = []
        var audioMuted: Bool = false
        var wifiAvailable: Bool = false
        var wifiPowerOn: Bool = false
        var downloadEngineState: DownloadEngineState = .idleStandby(version: nil)
        var downloadActiveCount: Int = 0
        var downloadPausedCount: Int = 0
        var downloadFailedCount: Int = 0
        var downloadSpeedBytesPerSec: Double = 0
        var downloadActiveConnections: Int = 0
        var downloadActiveItems: [DownloadMenuTaskSummary] = []

        var isRecording: Bool {
            recordingPhase == .recording || recordingPhase == .finalizing
        }
    }

    @MainActor private func liveContextMenuSnapshot() -> ContextMenuSnapshot {
        let config = configStore.config
        let captureEnabled = config.capture.enabled
        let pinsEnabled = captureEnabled && config.capture.enableScreenPins
        let pinCount = pinsEnabled ? ScreenPins.shared.windows.count : 0
        let arePinsHidden = (pinsEnabled && pinCount > 0) ? ScreenPins.shared.arePinsHidden : false

        let keepAwake = KeepAwakeManager.shared
        let presentationActive = config.enhancements.presentationModeEnabled
            ? PresentationModeManager.shared.isActive
            : false

        let micLocker = MicrophoneLocker.shared
        micLocker.refreshMuteState()

        let trioIntegrated = config.statusTrio.isIntegratedWithMonitor
        let (audioMuted, wifiAvailable, wifiPowerOn): (Bool, Bool, Bool) = if trioIntegrated, StatusTrioService.isInstantiated {
            (
                StatusTrioService.shared.audio.isOutputMuted,
                StatusTrioService.shared.network.wifiAvailable,
                StatusTrioService.shared.network.wifiPowerOn
            )
        } else {
            (false, false, false)
        }

        var downloadEngineState: DownloadEngineState = .idleStandby(version: nil)
        var downloadActiveCount = 0
        var downloadPausedCount = 0
        var downloadFailedCount = 0
        var downloadSpeedBytesPerSec: Double = 0
        var downloadActiveConnections = 0
        var downloadActiveItems: [DownloadMenuTaskSummary] = []
        if DownloadWorkbenchController.isInstantiated {
            let dl = DownloadWorkbenchController.shared
            downloadEngineState = dl.engineState
            let activeTasks = dl.tasks.filter { $0.status.isActive }
            downloadActiveCount = activeTasks.count
            downloadPausedCount = dl.pausedCount
            downloadFailedCount = dl.failedCount
            downloadSpeedBytesPerSec = dl.effectiveSpeedBytesPerSec
            downloadActiveConnections = dl.effectiveActiveConnections
            downloadActiveItems = activeTasks.prefix(2).map { task in
                DownloadMenuTaskSummary(
                    title: task.title,
                    progressPercent: Int((task.progressFraction * 100).rounded()),
                    etaText: task.etaSeconds.map { DownloadFormatters.etaText($0) }
                )
            }
        }

        return ContextMenuSnapshot(
            config: config,
            allGood: state.allGood,
            recordingPhase: AreaRecorder.shared.phase,
            pinCount: pinCount,
            arePinsHidden: arePinsHidden,
            keepAwakeActive: keepAwake.isActive,
            keepAwakeManualMode: keepAwake.manualMode,
            keepAwakeRemaining: keepAwake.remainingDescription,
            keepAwakeRuleAppName: keepAwake.activeRuleAppName,
            presentationActive: presentationActive,
            micMuted: micLocker.isMuted,
            externalDisplays: Self.onlineExternalScreens(),
            audioMuted: audioMuted,
            wifiAvailable: wifiAvailable,
            wifiPowerOn: wifiPowerOn,
            downloadEngineState: downloadEngineState,
            downloadActiveCount: downloadActiveCount,
            downloadPausedCount: downloadPausedCount,
            downloadFailedCount: downloadFailedCount,
            downloadSpeedBytesPerSec: downloadSpeedBytesPerSec,
            downloadActiveConnections: downloadActiveConnections,
            downloadActiveItems: downloadActiveItems
        )
    }

    @MainActor private func showContextMenu(from button: NSStatusBarButton) {
        popover?.close(animated: true)

        let menu = Self.buildContextMenu(
            snapshot: liveContextMenuSnapshot(),
            target: self,
            delegate: self
        )

        item?.menu = menu
        button.performClick(nil)
        item?.menu = nil
    }

    @MainActor static func buildContextMenu(
        snapshot: ContextMenuSnapshot,
        target: AnyObject?,
        delegate: NSMenuDelegate? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = delegate

        let config = snapshot.config

        // 1. 条件置顶：权限告警与进行中的录制会话
        var alertItems: [NSMenuItem] = []
        if !snapshot.allGood {
            alertItems.append(makeMenuAction(
                L("需要授予系统权限…"),
                action: #selector(menuOpenGeneralSettings),
                target: target,
                symbol: "exclamationmark.triangle.fill",
                symbolConfig: .preferringMulticolor()
            ))
        }
        if snapshot.isRecording {
            let isFinalizing = snapshot.recordingPhase == .finalizing
            let stopTitle = isFinalizing ? L("正在保存录屏…") : L("停止录屏")
            alertItems.append(makeMenuAction(
                stopTitle,
                action: #selector(menuStopRecording),
                target: target,
                symbol: "stop.circle.fill",
                symbolConfig: NSImage.SymbolConfiguration(hierarchicalColor: .systemRed),
                isEnabled: !isFinalizing
            ))
        }
        appendSection(title: nil, items: alertItems, to: menu)

        // 2. 屏幕采集
        let captureEnabled = config.capture.enabled
        let recordingEnabled = config.recording.enabled
        var captureItems: [NSMenuItem] = []
        if captureEnabled {
            captureItems.append(makeMenuAction(
                CaptureMode.image.title,
                action: #selector(menuCaptureImage),
                target: target,
                symbol: "viewfinder"
            ))
        }
        if recordingEnabled && !snapshot.isRecording {
            captureItems.append(makeMenuAction(
                L("录屏 / GIF"),
                action: #selector(menuStartAreaRecording),
                target: target,
                symbol: "record.circle"
            ))
        }
        if captureEnabled {
            let toolsItem = NSMenuItem(title: L("屏幕工具"), action: nil, keyEquivalent: "")
            toolsItem.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
            toolsItem.submenu = buildScreenToolsSubmenu(snapshot: snapshot, target: target)
            captureItems.append(toolsItem)
        } else if recordingEnabled && !snapshot.isRecording {
            captureItems.append(makeMenuAction(
                L("录制全屏"),
                action: #selector(menuStartFullscreenRecording),
                target: target,
                symbol: "record.circle.fill"
            ))
        }
        if captureEnabled && config.capture.enableScreenPins && snapshot.pinCount > 0 {
            let title = snapshot.arePinsHidden ? L("显示全部贴图") : L("隐藏全部贴图")
            let symbol = snapshot.arePinsHidden ? "pin" : "pin.slash"
            captureItems.append(makeMenuAction(
                title,
                action: #selector(menuToggleAllPins),
                target: target,
                symbol: symbol,
                badge: NSMenuItemBadge(count: snapshot.pinCount)
            ))
        }
        appendSection(title: L("屏幕采集"), items: captureItems, to: menu)

        // 3. 效率工具
        var productivityItems: [NSMenuItem] = []
        if config.clipboard.enabled {
            productivityItems.append(makeMenuAction(
                L("剪贴板历史"),
                action: #selector(menuOpenClipboard),
                target: target,
                symbol: "doc.on.clipboard"
            ))
        }
        if config.fileSearch.enabled {
            productivityItems.append(makeMenuAction(
                L("文件搜索"),
                action: #selector(menuOpenFileSearch),
                target: target,
                symbol: "doc.text.magnifyingglass"
            ))
        }
        if config.translation.enabled {
            productivityItems.append(makeMenuAction(
                L("翻译"),
                action: #selector(menuOpenTranslation),
                target: target,
                symbol: "character.book.closed"
            ))
        }
        if config.downloads.enabled {
            let dlItem = NSMenuItem(title: L("下载中心"), action: nil, keyEquivalent: "")
            dlItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            if snapshot.downloadActiveCount > 0 {
                dlItem.badge = NSMenuItemBadge(string: L("%ld 进行中", snapshot.downloadActiveCount))
            } else if snapshot.downloadFailedCount > 0 {
                dlItem.badge = NSMenuItemBadge(string: L("%ld 失败", snapshot.downloadFailedCount))
            }
            dlItem.submenu = buildDownloadsSubmenu(snapshot: snapshot, target: target)
            productivityItems.append(dlItem)
        }
        if config.clipboard.phoneShareEnabled {
            productivityItems.append(makeMenuAction(
                L("手机互传"),
                action: #selector(menuOpenPhoneShare),
                target: target,
                symbol: "iphone.and.arrow.forward"
            ))
        }
        if config.archive.enabled {
            productivityItems.append(makeMenuAction(
                L("压缩与解压"),
                action: #selector(menuOpenArchive),
                target: target,
                symbol: "doc.zipper"
            ))
        }
        if config.localModels.enabled {
            let lmItem = NSMenuItem(title: L("本地模型"), action: nil, keyEquivalent: "")
            lmItem.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
            lmItem.submenu = buildLocalModelsSubmenu(snapshot: snapshot, target: target)
            productivityItems.append(lmItem)
        }
        if config.aiSessions.enabled && config.aiSessions.showInMenuBar {
            let aiItem = NSMenuItem(title: L("AI 中枢"), action: nil, keyEquivalent: "")
            aiItem.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
            if config.aiMemory.showMenuBarBadge {
                let pendingCount = MainActor.assumeIsolated { () -> Int in
                    guard AIMemoryController.isInstantiated else { return 0 }
                    return AIMemoryController.shared.status?.pendingInboxCount ?? 0
                }
                if pendingCount > 0 {
                    aiItem.badge = NSMenuItemBadge(count: pendingCount)
                }
            }
            aiItem.submenu = buildAISessionsSubmenu(snapshot: snapshot, target: target)
            productivityItems.append(aiItem)
        }
        appendSection(title: L("效率工具"), items: productivityItems, to: menu)

        // 4. 快捷控制
        var controlItems: [NSMenuItem] = []
        let awakeItem = NSMenuItem(title: L("防休眠"), action: nil, keyEquivalent: "")
        awakeItem.image = NSImage(
            systemSymbolName: snapshot.keepAwakeActive ? "cup.and.saucer.fill" : "cup.and.saucer",
            accessibilityDescription: nil
        )
        awakeItem.state = snapshot.keepAwakeActive ? .on : .off
        if snapshot.keepAwakeActive, let remaining = snapshot.keepAwakeRemaining {
            awakeItem.badge = NSMenuItemBadge(string: remaining)
        }
        awakeItem.submenu = buildKeepAwakeSubmenu(snapshot: snapshot, target: target)
        controlItems.append(awakeItem)

        if config.enhancements.presentationModeEnabled {
            controlItems.append(makeMenuAction(
                L("演示模式"),
                action: #selector(menuTogglePresentationMode),
                target: target,
                symbol: snapshot.presentationActive ? "person.wave.2.fill" : "person.wave.2",
                state: snapshot.presentationActive ? .on : .off
            ))
        }
        controlItems.append(makeMenuAction(
            L("麦克风静音"),
            action: #selector(menuToggleMicMute),
            target: target,
            symbol: snapshot.micMuted ? "mic.slash.fill" : "mic",
            state: snapshot.micMuted ? .on : .off
        ))
        if !config.display.profiles.isEmpty || !snapshot.externalDisplays.isEmpty {
            let displayItem = NSMenuItem(title: L("显示器"), action: nil, keyEquivalent: "")
            displayItem.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
            displayItem.submenu = buildDisplaySubmenu(snapshot: snapshot, target: target)
            controlItems.append(displayItem)
        }
        appendSection(title: L("快捷控制"), items: controlItems, to: menu)

        // 5. 底部应用级页脚
        let settingsItem = makeMenuAction(
            L("设置…"),
            action: #selector(menuOpenSettings),
            target: target,
            key: ",",
            symbol: "gearshape"
        )
        let monitorItem = NSMenuItem(title: L("监控与状态栏"), action: nil, keyEquivalent: "")
        monitorItem.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: nil)
        monitorItem.submenu = buildMonitorSubmenu(snapshot: snapshot, target: target)
        appendSection(title: nil, items: [settingsItem, monitorItem], to: menu)

        let quitItem = makeMenuAction(
            L("退出 PrismKit"),
            action: #selector(menuQuit),
            target: target,
            key: "q",
            symbol: "power"
        )
        appendSection(title: nil, items: [quitItem], to: menu)

        return menu
    }

    private static func buildScreenToolsSubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let config = snapshot.config

        var moreItems: [NSMenuItem] = []
        if config.capture.enableScrollingCapture {
            moreItems.append(makeMenuAction(
                CaptureMode.scroll.title,
                action: #selector(menuCaptureScroll),
                target: target,
                symbol: "arrow.up.and.down.text.horizontal"
            ))
        }
        moreItems.append(makeMenuAction(
            CaptureMode.text.title,
            action: #selector(menuCaptureText),
            target: target,
            symbol: "text.viewfinder"
        ))
        if config.translation.enabled {
            moreItems.append(makeMenuAction(
                CaptureMode.translate.title,
                action: #selector(menuCaptureTranslate),
                target: target,
                symbol: "character.book.closed"
            ))
        }
        if config.capture.enableBarcodeScan {
            moreItems.append(makeMenuAction(
                CaptureMode.barcode.title,
                action: #selector(menuCaptureBarcode),
                target: target,
                symbol: "qrcode.viewfinder"
            ))
        }
        appendSection(title: L("更多截图"), items: moreItems, to: submenu)

        let delayedItems = [
            makeMenuAction(L("3 秒后截图"), action: #selector(menuCaptureDelayed3s), target: target, symbol: "3.circle"),
            makeMenuAction(L("5 秒后截图"), action: #selector(menuCaptureDelayed5s), target: target, symbol: "5.circle"),
            makeMenuAction(L("3 秒后识别文字"), action: #selector(menuCaptureTextDelayed3s), target: target, symbol: "timer"),
        ]
        appendSection(title: L("延时截图"), items: delayedItems, to: submenu)

        var measureItems = [
            makeMenuAction(CaptureMode.colorPicker.title, action: #selector(menuCaptureColorPicker), target: target, symbol: "eyedropper"),
            makeMenuAction(CaptureMode.ruler.title, action: #selector(menuCaptureRuler), target: target, symbol: "ruler"),
        ]
        if config.capture.enableScreenPins {
            measureItems.append(makeMenuAction(
                L("贴出剪贴板图片"),
                action: #selector(menuPinClipboard),
                target: target,
                symbol: "pin"
            ))
        }
        appendSection(title: L("测量与贴图"), items: measureItems, to: submenu)

        if config.recording.enabled && !snapshot.isRecording {
            appendSection(
                title: nil,
                items: [makeMenuAction(
                    L("录制全屏"),
                    action: #selector(menuStartFullscreenRecording),
                    target: target,
                    symbol: "record.circle.fill"
                )],
                to: submenu
            )
        }

        return submenu
    }

    private static func buildKeepAwakeSubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        if snapshot.keepAwakeManualMode == .off,
           let appName = snapshot.keepAwakeRuleAppName,
           !appName.isEmpty {
            let statusItem = NSMenuItem(title: L("随「%@」自动保持", appName), action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            submenu.addItem(statusItem)
            submenu.addItem(.separator())
        }

        for (index, duration) in KeepAwakeDuration.allCases.enumerated() {
            let isSelected = duration == .off
                ? (snapshot.keepAwakeManualMode == .off && !snapshot.keepAwakeActive)
                : (snapshot.keepAwakeManualMode == duration)
            let entry = makeMenuAction(
                duration.title,
                action: #selector(menuSelectKeepAwake(_:)),
                target: target,
                tag: index,
                state: isSelected ? .on : .off
            )
            submenu.addItem(entry)
            if duration == .off {
                submenu.addItem(.separator())
            }
        }

        return submenu
    }

    private static func buildDisplaySubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let profiles = snapshot.config.display.profiles
        if !profiles.isEmpty {
            let items = profiles.enumerated().map { index, profile in
                makeMenuAction(
                    profile.name,
                    action: #selector(menuApplyDisplayProfile(_:)),
                    target: target,
                    tag: index
                )
            }
            appendSection(title: L("显示方案"), items: items, to: submenu)
        }

        let externalDisplays = snapshot.externalDisplays
        if !externalDisplays.isEmpty {
            let sourceItems: [NSMenuItem]
            if externalDisplays.count == 1, let only = externalDisplays.first {
                sourceItems = DisplayInputSource.allCases.map { src in
                    makeMenuAction(
                        src.title,
                        action: #selector(menuSwitchInputSource(_:)),
                        target: target,
                        representedObject: InputSourceMenuPayload(displayID: only.id, source: src)
                    )
                }
            } else {
                sourceItems = externalDisplays.map { display in
                    let displayItem = NSMenuItem(title: display.name, action: nil, keyEquivalent: "")
                    let sub = NSMenu()
                    sub.autoenablesItems = false
                    for src in DisplayInputSource.allCases {
                        sub.addItem(makeMenuAction(
                            src.title,
                            action: #selector(menuSwitchInputSource(_:)),
                            target: target,
                            representedObject: InputSourceMenuPayload(displayID: display.id, source: src)
                        ))
                    }
                    displayItem.submenu = sub
                    return displayItem
                }
            }
            appendSection(title: L("切换信号源"), items: sourceItems, to: submenu)
        }

        let settingsItem = makeMenuAction(
            L("显示器设置…"),
            action: #selector(menuOpenDisplaySettings),
            target: target,
            symbol: "slider.horizontal.3"
        )
        appendSection(title: nil, items: [settingsItem], to: submenu)

        return submenu
    }

    private static func buildMonitorSubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        var actionItems: [NSMenuItem] = []
        if snapshot.config.performance.enabled {
            actionItems.append(makeMenuAction(
                L("打开监控浮窗"),
                action: #selector(menuOpenMonitorPopover),
                target: target,
                symbol: "macwindow"
            ))
        }
        actionItems.append(makeMenuAction(
            L("打开活动监视器"),
            action: #selector(menuOpenActivityMonitor),
            target: target,
            symbol: "waveform.path.ecg"
        ))
        appendSection(title: nil, items: actionItems, to: submenu)

        if snapshot.config.statusTrio.isIntegratedWithMonitor {
            var trioItems: [NSMenuItem] = []
            let muteTitle = snapshot.audioMuted ? L("取消静音") : L("静音输出")
            let muteSymbol = snapshot.audioMuted ? "speaker.wave.2.fill" : "speaker.slash.fill"
            trioItems.append(makeMenuAction(
                muteTitle,
                action: #selector(menuToggleOutputMute),
                target: target,
                symbol: muteSymbol
            ))
            if snapshot.wifiAvailable {
                let wifiTitle = snapshot.wifiPowerOn ? L("关闭 Wi-Fi") : L("开启 Wi-Fi")
                let wifiSymbol = snapshot.wifiPowerOn ? "wifi.slash" : "wifi"
                trioItems.append(makeMenuAction(
                    wifiTitle,
                    action: #selector(menuToggleWiFi),
                    target: target,
                    symbol: wifiSymbol
                ))
            }
            appendSection(title: L("状态三合一"), items: trioItems, to: submenu)
        }

        let settingsItems = [
            makeMenuAction(
                L("监控设置…"),
                action: #selector(menuOpenMonitorSettings),
                target: target,
                symbol: "gauge.with.dots.needle.50percent"
            ),
            makeMenuAction(
                L("状态三合一设置…"),
                action: #selector(menuOpenStatusTrioSettings),
                target: target,
                symbol: "switch.2"
            ),
        ]
        appendSection(title: nil, items: settingsItems, to: submenu)

        return submenu
    }

    private static func buildDownloadsSubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let statusText: String = {
            switch snapshot.downloadEngineState {
            case .aria2Running:
                if snapshot.downloadActiveCount > 0 && snapshot.downloadSpeedBytesPerSec > 0 {
                    return L("aria2 运行中 · ↓ %@/s · %ld 连接", PrismByteFormatter.format(Int64(snapshot.downloadSpeedBytesPerSec)), max(1, snapshot.downloadActiveConnections))
                }
                return L("aria2 运行中")
            case .aria2Starting:
                return L("正在启动 aria2…")
            case .nativeFallback:
                return L("原生回退模式")
            case .idleStandby:
                return L("空闲待命")
            case .engineError:
                return L("引擎异常 · 已切回原生")
            }
        }()
        let statusItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        submenu.addItem(statusItem)

        for item in snapshot.downloadActiveItems.prefix(2) {
            let truncated = item.title.count > 20 ? String(item.title.prefix(19)) + "…" : item.title
            let etaPart = item.etaText.map { " · \($0)" } ?? ""
            let row = NSMenuItem(title: "  \(truncated) · \(item.progressPercent)%\(etaPart)", action: nil, keyEquivalent: "")
            row.isEnabled = false
            submenu.addItem(row)
        }

        submenu.addItem(.separator())
        submenu.addItem(makeMenuAction(
            L("打开下载中心…"),
            action: #selector(menuOpenDownloadWorkbench),
            target: target,
            symbol: "arrow.down.circle"
        ))
        submenu.addItem(makeMenuAction(
            L("新建下载…"),
            action: #selector(menuOpenNewDownload),
            target: target,
            symbol: "plus.circle"
        ))

        submenu.addItem(.separator())
        submenu.addItem(makeMenuAction(
            L("暂停全部"),
            action: #selector(menuPauseAllDownloads),
            target: target,
            symbol: "pause.circle",
            isEnabled: snapshot.downloadActiveCount > 0
        ))
        submenu.addItem(makeMenuAction(
            L("继续全部"),
            action: #selector(menuResumeAllDownloads),
            target: target,
            symbol: "play.circle",
            isEnabled: snapshot.downloadPausedCount > 0
        ))
        submenu.addItem(makeMenuAction(
            L("限速模式（%ld MB/s）", snapshot.config.downloads.speedLimitMBps),
            action: #selector(menuToggleDownloadSpeedLimit),
            target: target,
            symbol: "speedometer",
            state: snapshot.config.downloads.speedLimitEnabled ? .on : .off
        ))

        submenu.addItem(.separator())
        submenu.addItem(makeMenuAction(
            L("下载工具设置…"),
            action: #selector(menuOpenDownloadSettings),
            target: target,
            symbol: "gearshape"
        ))
        return submenu
    }

    private static func appendSection(title: String?, items: [NSMenuItem], to menu: NSMenu) {
        guard !items.isEmpty else { return }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        if let title {
            menu.addItem(.sectionHeader(title: title))
        }
        for item in items {
            menu.addItem(item)
        }
    }

    private static func makeMenuAction(
        _ title: String,
        action: Selector,
        target: AnyObject?,
        key: String = "",
        symbol: String? = nil,
        symbolConfig: NSImage.SymbolConfiguration? = nil,
        tag: Int = 0,
        state: NSControl.StateValue = .off,
        isEnabled: Bool = true,
        badge: NSMenuItemBadge? = nil,
        representedObject: Any? = nil
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = target
        menuItem.tag = tag
        menuItem.state = state
        menuItem.isEnabled = isEnabled
        menuItem.badge = badge
        menuItem.representedObject = representedObject
        if let symbol, var image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            if let symbolConfig, let configured = image.withSymbolConfiguration(symbolConfig) {
                image = configured
            }
            menuItem.image = image
        }
        return menuItem
    }

    @MainActor func menuWillOpen(_ menu: NSMenu) {
        activeMenus?.noteMenuOpened(menu)
    }

    @MainActor func menuDidClose(_ menu: NSMenu) {
        item?.menu = nil
        activeMenus?.noteMenuClosed(menu)
    }

    @objc private func menuOpenSettings() { openSettings(nil) }
    @objc private func menuOpenGeneralSettings() { openSettings(.general) }
    @objc private func menuOpenMonitorSettings() { openSettings(.performance) }
    @objc private func menuOpenStatusTrioSettings() { openSettings(.statusTrio) }
    @objc private func menuOpenDisplaySettings() { openSettings(.display) }
    @MainActor @objc private func menuOpenMonitorPopover() {
        guard performanceConfig.enabled else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.performanceConfig.enabled, let button = self.item?.button else { return }
                self.ensurePopover().show(relativeTo: button, initialTab: .overview)
            }
        }
    }
    @MainActor @objc private func menuToggleOutputMute() {
        StatusTrioStatusItem.toggleOutputMuteWithHUD(config: statusTrioConfig)
    }
    @MainActor @objc private func menuToggleWiFi() {
        StatusTrioService.shared.networkController.toggleWiFiPower()
    }
    @objc private func menuCaptureImage() { capture(.image) }
    @objc private func menuCaptureScroll() { capture(.scroll) }
    @objc private func menuCaptureText() { capture(.text) }
    @objc private func menuCaptureTranslate() { capture(.translate) }
    @objc private func menuCaptureBarcode() { capture(.barcode) }
    @objc private func menuCaptureColorPicker() { capture(.colorPicker) }
    @objc private func menuCaptureRuler() { capture(.ruler) }
    @objc private func menuCaptureDelayed3s() { captureDelayed(.image, 3) }
    @objc private func menuCaptureDelayed5s() { captureDelayed(.image, 5) }
    @objc private func menuCaptureTextDelayed3s() { captureDelayed(.text, 3) }
    @MainActor @objc private func menuStartAreaRecording() { startRecording(false) }
    @MainActor @objc private func menuStartFullscreenRecording() { startRecording(true) }
    @MainActor @objc private func menuStopRecording() { AreaRecorder.shared.stopRecording() }
    @MainActor @objc private func menuPinClipboard() { pinClipboard() }
    @MainActor @objc private func menuToggleAllPins() {
        guard configStore.config.capture.enabled, configStore.config.capture.enableScreenPins else { return }
        _ = ScreenPins.shared.toggleAllVisibility()
    }
    @MainActor @objc private func menuSelectKeepAwake(_ sender: NSMenuItem) {
        let all = KeepAwakeDuration.allCases
        guard all.indices.contains(sender.tag) else { return }
        let selected = all[sender.tag]
        if selected == .off {
            KeepAwakeManager.shared.stop()
        } else {
            KeepAwakeManager.shared.start(selected)
        }
    }
    @MainActor @objc private func menuTogglePresentationMode() {
        guard configStore.config.enhancements.presentationModeEnabled else { return }
        PresentationModeManager.shared.toggle()
    }
    @MainActor @objc private func menuToggleMicMute() { MicrophoneLocker.shared.toggleMute() }
    @MainActor @objc private func menuApplyDisplayProfile(_ sender: NSMenuItem) {
        let profiles = configStore.config.display.profiles
        guard profiles.indices.contains(sender.tag) else { return }
        _ = DisplayProfileManager.apply(profiles[sender.tag], using: DisplayScalingModel.shared)
        DisplayScalingModel.shared.releaseIdleCache()
    }
    @MainActor @objc private func menuSwitchInputSource(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? InputSourceMenuPayload else { return }
        DisplayExternalController.shared.switchInputSource(payload.source, displayID: payload.displayID)
    }

    final class InputSourceMenuPayload {
        let displayID: CGDirectDisplayID
        let source: DisplayInputSource

        init(displayID: CGDirectDisplayID, source: DisplayInputSource) {
            self.displayID = displayID
            self.source = source
        }
    }

    private static func onlineExternalScreens() -> [(id: CGDirectDisplayID, name: String)] {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[key] as? NSNumber)?.uint32Value,
                  CGDisplayIsActive(id) != 0,
                  CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay,
                  CGDisplayIsBuiltin(id) == 0 else { return nil }
            let name = screen.localizedName.isEmpty ? L("外接显示器") : screen.localizedName
            return (id, name)
        }
    }
    @objc private func menuOpenClipboard() { openClipboard() }
    @MainActor @objc private func menuOpenPhoneShare() {
        guard configStore.config.clipboard.phoneShareEnabled else { return }
        PhoneSharePresenter.showReceiveFromPhone()
    }
    @objc private func menuOpenFileSearch() { openFileSearch() }
    @objc private func menuOpenTranslation() { openTranslation() }
    @objc private func menuOpenDownloadWorkbench() {
        guard configStore.config.downloads.enabled else { return }
        MainActor.assumeIsolated { DownloadWorkbenchWindowController.shared.show() }
    }
    @objc private func menuOpenNewDownload() {
        guard configStore.config.downloads.enabled else { return }
        MainActor.assumeIsolated { DownloadWorkbenchWindowController.shared.show(openNewDownload: true) }
    }
    @objc private func menuPauseAllDownloads() {
        MainActor.assumeIsolated {
            _ = Task { await DownloadWorkbenchController.shared.pauseAll() }
        }
    }
    @objc private func menuResumeAllDownloads() {
        MainActor.assumeIsolated {
            _ = Task { await DownloadWorkbenchController.shared.resumeAll() }
        }
    }
    @objc private func menuToggleDownloadSpeedLimit() {
        MainActor.assumeIsolated {
            configStore.config.downloads.speedLimitEnabled.toggle()
            DownloadWorkbenchController.shared.applyConfig(configStore.config.downloads)
        }
    }
    @objc private func menuOpenDownloadSettings() { openSettings(.downloads) }
    @objc private func menuOpenArchive() {
        guard configStore.config.archive.enabled else { return }
        MainActor.assumeIsolated { ArchiveWindowController.shared.show() }
    }
    private static func buildLocalModelsSubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let running = MainActor.assumeIsolated { () -> (gw: Bool, port: Int, hotCount: Int, rss: Int64) in
            guard LocalModelController.isInstantiated else {
                return (false, snapshot.config.localModels.gatewayPort, 0, 0)
            }
            let lm = LocalModelController.shared
            return (lm.gatewayRunning, lm.gatewayPort, lm.runningWorkers.count, lm.totalHotRSSBytes)
        }
        let statusTitle = running.gw
            ? L("网关 127.0.0.1:%ld · 运行中", running.port)
            : L("网关未启动")
        let statusRow = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        submenu.addItem(statusRow)
        if running.hotCount > 0 {
            let hotRow = NSMenuItem(
                title: L("常驻：%ld 个模型 · %@", running.hotCount, PrismByteFormatter.format(running.rss)),
                action: nil,
                keyEquivalent: ""
            )
            hotRow.isEnabled = false
            submenu.addItem(hotRow)
            submenu.addItem(makeMenuAction(
                L("立即释放常驻内存"),
                action: #selector(menuUnloadAllLocalModels),
                target: target,
                symbol: "memorychip"
            ))
        }
        submenu.addItem(.separator())
        submenu.addItem(makeMenuAction(
            L("打开本地模型…"),
            action: #selector(menuOpenLocalModels),
            target: target,
            symbol: "cpu"
        ))
        submenu.addItem(makeMenuAction(
            L("探索与下载…"),
            action: #selector(menuOpenLocalModelExplore),
            target: target,
            symbol: "arrow.down.circle"
        ))
        submenu.addItem(makeMenuAction(
            L("本地模型设置…"),
            action: #selector(menuOpenLocalModelSettings),
            target: target,
            symbol: "gearshape"
        ))
        return submenu
    }
    @objc private func menuOpenLocalModels() {
        guard configStore.config.localModels.enabled else { return }
        MainActor.assumeIsolated { LocalModelWindowController.shared.show(section: .installed) }
    }
    @objc private func menuOpenLocalModelExplore() {
        guard configStore.config.localModels.enabled else { return }
        MainActor.assumeIsolated { LocalModelWindowController.shared.show(section: .explore) }
    }
    @objc private func menuUnloadAllLocalModels() {
        MainActor.assumeIsolated {
            if LocalModelController.isInstantiated {
                LocalModelController.shared.unloadAllModels()
            }
        }
    }
    @objc private func menuOpenLocalModelSettings() { openSettings(.localModels) }
    private static func buildAISessionsSubmenu(snapshot: ContextMenuSnapshot, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let state = MainActor.assumeIsolated { () -> (gw: Bool, port: Int, total: Int, syncing: Bool, pendingInbox: Int) in
            let gwState: (Bool, Int, Int, Bool)
            if AISessionController.isInstantiated {
                let c = AISessionController.shared
                let port = c.gatewayBoundPort > 0 ? c.gatewayBoundPort : snapshot.config.aiSessions.gatewayPort
                gwState = (c.gatewayRunning, port, c.totalSessionCount, c.isSyncing)
            } else {
                gwState = (false, snapshot.config.aiSessions.gatewayPort, 0, false)
            }
            let pending = AIMemoryController.isInstantiated ? (AIMemoryController.shared.status?.pendingInboxCount ?? 0) : 0
            return (gwState.0, gwState.1, gwState.2, gwState.3, pending)
        }
        let statusTitle = state.syncing
            ? L("正在同步节点…")
            : (state.gw
                ? L("网关 127.0.0.1:%ld · %ld 条会话", state.port, state.total)
                : L("网关未启动"))
        let statusRow = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        submenu.addItem(statusRow)
        submenu.addItem(.separator())
        submenu.addItem(makeMenuAction(
            L("打开 AI 中枢概览…"),
            action: #selector(menuOpenAIHubOverview),
            target: target,
            symbol: "square.grid.2x2"
        ))
        submenu.addItem(makeMenuAction(
            L("全部会话…"),
            action: #selector(menuOpenAISessionsWorkbench),
            target: target,
            symbol: "bubble.left.and.text.bubble.right"
        ))
        let inboxItem = makeMenuAction(
            L("收件箱…"),
            action: #selector(menuOpenAIHubInbox),
            target: target,
            symbol: "tray"
        )
        if snapshot.config.aiMemory.showMenuBarBadge && state.pendingInbox > 0 {
            inboxItem.badge = NSMenuItemBadge(count: state.pendingInbox)
        }
        submenu.addItem(inboxItem)
        submenu.addItem(makeMenuAction(
            L("知识库…"),
            action: #selector(menuOpenAIHubKnowledge),
            target: target,
            symbol: "book.closed"
        ))
        submenu.addItem(makeMenuAction(
            L("整理…"),
            action: #selector(menuOpenAIHubDistill),
            target: target,
            symbol: "sparkles"
        ))
        submenu.addItem(.separator())
        submenu.addItem(makeMenuAction(
            L("立即同步所有节点"),
            action: #selector(menuSyncAISessions),
            target: target,
            symbol: "arrow.triangle.2.circlepath"
        ))
        submenu.addItem(makeMenuAction(
            L("复制今日复盘命令"),
            action: #selector(menuCopyAISessionsDigestCommand),
            target: target,
            symbol: "doc.on.doc"
        ))
        submenu.addItem(makeMenuAction(
            L("AI 中枢设置…"),
            action: #selector(menuOpenAISessionsSettings),
            target: target,
            symbol: "gearshape"
        ))
        return submenu
    }
    @objc private func menuOpenAIHubOverview() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated { AISessionWindowController.shared.showPage(.overview) }
    }
    @objc private func menuOpenAISessionsWorkbench() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated { AISessionWindowController.shared.showPage(.sessions) }
    }
    @objc private func menuOpenAIHubInbox() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated { AISessionWindowController.shared.showPage(.inbox) }
    }
    @objc private func menuOpenAIHubKnowledge() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated { AISessionWindowController.shared.showPage(.knowledge) }
    }
    @objc private func menuOpenAIHubDistill() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated { AISessionWindowController.shared.showPage(.distill) }
    }
    @objc private func menuOpenAIMemoryWorkbench() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated { AISessionWindowController.shared.showMemory() }
    }
    @objc private func menuSyncAISessions() {
        guard configStore.config.aiSessions.enabled else { return }
        MainActor.assumeIsolated {
            AISessionController.shared.startIfNeeded()
            Task { await AISessionController.shared.syncAllNodes() }
        }
    }
    @objc private func menuCopyAISessionsDigestCommand() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("prism-sessions digest --days 1", forType: .string)
    }
    @objc private func menuOpenAISessionsSettings() {
        MainActor.assumeIsolated { AISessionWindowController.shared.showPage(.settings) }
    }
    @objc private func menuOpenActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
