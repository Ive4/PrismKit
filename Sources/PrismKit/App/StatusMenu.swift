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
    private var contentSize = NSSize.zero
    private var contentScale: CGFloat = 2
    var onAppearanceChanged: (() -> Void)?
    var onWindowChanged: ((NSWindow?) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.width, .height]
        staticLayer.contentsGravity = .resize
        contentLayer.addSublayer(staticLayer)
        layer?.addSublayer(contentLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    var contentOrigin: CGPoint {
        contentLayer.frame.origin
    }

    var contentSizeValue: NSSize {
        contentSize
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

    func clear() {
        contentSize = .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        staticLayer.contents = nil
        staticLayer.frame = .zero
        for slotLayer in slotLayers {
            slotLayer.contents = nil
            slotLayer.removeFromSuperlayer()
        }
        slotLayers.removeAll()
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
        guard contentSize.width > 0, contentSize.height > 0 else {
            contentLayer.frame = .zero
            return
        }
        let scale = max(1, contentScale)
        let x = (((bounds.width - contentSize.width) * 0.5) * scale).rounded() / scale
        let y = (((bounds.height - contentSize.height) * 0.5) * scale).rounded() / scale
        contentLayer.frame = CGRect(x: x, y: y, width: contentSize.width, height: contentSize.height)
    }
}

/// 菜单栏状态项：左键展开系统监控浮窗（关闭监控时直达设置），右键弹出极简快捷菜单。
final class StatusMenu: NSObject, NSMenuDelegate, NSViewToolTipOwner {
    /// 状态栏按钮贴合内容宽度本身，不再叠加额外水平留白，尽可能节省顶部菜单栏空间。
    static let compactHorizontalPadding: CGFloat = 0

    static func statusItemLength(for imageWidth: CGFloat, active: Bool) -> CGFloat {
        active ? ceil(imageWidth) + compactHorizontalPadding : NSStatusItem.squareLength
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
    private let performance = PerformanceMonitor.shared
    private let contentView = StatusBarContentView()
    private var mainLayerRenderer: PerformanceMenuBarLayerRenderer?
    private var popover: PerformancePopoverController?
    private var performanceConfig = PerformanceConfig()
    private var hideMenuBarIcon = false
    private var subscriptions: Set<AnyCancellable> = []

    private struct ObservedConfig: Equatable {
        let performance: PerformanceConfig
        let hideMenuBarIcon: Bool
        let cleanerEnabled: Bool
    }

    private struct LayoutKey: Equatable {
        let active: Bool
        let visual: PerformanceConfig.VisualSignature
        let scale: Int
    }

    private struct RenderKey: Equatable {
        let active: Bool
        let needsAttention: Bool
        let tint: PerformanceMenuBarImage.Tint
        let visual: PerformanceMenuBarImage.VisualKey?
    }

    private struct AccessibilityKey: Equatable {
        let allGood: Bool
        let values: [String]
    }

    private var lastLayoutKey: LayoutKey?
    private var lastRenderKey: RenderKey?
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
        captureDelayed: @escaping (CaptureMode, Int) -> Void = { _, _ in }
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
        let initialConfig = configStore.config
        self.performanceConfig = initialConfig.performance
        self.hideMenuBarIcon = initialConfig.general.hideMenuBarIcon
        super.init()

        contentView.onAppearanceChanged = { [weak self] in
            self?.updateIcon()
        }
        contentView.onWindowChanged = { [weak self] window in
            self?.observeWindowOcclusion(window)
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
                    hideMenuBarIcon: $0.general.hideMenuBarIcon,
                    cleanerEnabled: $0.cleaner.enabled
                )
            }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] observed in
                guard let self else { return }
                self.performanceConfig = observed.performance
                self.hideMenuBarIcon = observed.hideMenuBarIcon
                MainActor.assumeIsolated {
                    self.popover?.model.cleanerEnabled = observed.cleanerEnabled
                }
                if !observed.performance.enabled || observed.hideMenuBarIcon {
                    MainActor.assumeIsolated { self.popover?.close() }
                }
                self.performance.apply(observed.performance, menuBarHidden: observed.hideMenuBarIcon)
                self.updateIcon()
            }
            .store(in: &subscriptions)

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
        lastSlotKeys = nil
        lastAllGood = nil
        lastAccessibilityKey = nil
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let name = state.allGood ? L("PrismKit") : L("PrismKit：需要授权")
        let snapshot = performance.currentSnapshot
        let values = performanceConfig.isActive
            ? performanceConfig.metrics.map { "\($0.title)：\(snapshot.text($0))" }
            : []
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
        let needsAttention = !state.allGood
        let scale = PerformanceMenuBarImage.backingScale()
        let quantizedScale = max(1, Int(scale.rounded()))
        let effectiveConfig = active ? performanceConfig : PerformanceConfig()
        let layoutKey = LayoutKey(active: active, visual: effectiveConfig.visualSignature, scale: quantizedScale)
        let layoutChanged = layoutKey != lastLayoutKey

        if !active {
            let renderKey = RenderKey(active: false, needsAttention: needsAttention, tint: .template, visual: nil)
            if layoutChanged || renderKey != lastRenderKey {
                lastRenderKey = renderKey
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

        let tint = contentView.currentTint
        let current = performance.currentState
        let visual = PerformanceMenuBarImage.visualKey(
            snapshot: current.snapshot, history: current.history,
            configuration: performanceConfig, needsAttention: needsAttention, scale: scale
        )
        let renderKey = RenderKey(active: true, needsAttention: needsAttention, tint: tint, visual: visual)
        let brandCG = performanceConfig.hideBrandIcon ? nil : BrandMark.menuBarCGImage(needsAttention: needsAttention)
        let target = PerformanceMonitor.MenuBarRenderTarget(
            config: performanceConfig,
            needsAttention: needsAttention,
            tint: tint,
            scale: scale,
            brandCG: brandCG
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
                previousVisual: lastRenderKey?.visual,
                previousTint: lastRenderKey?.tint,
                previousSlotKeys: lastSlotKeys
            ) {
                lastRenderKey = renderKey
                lastSlotKeys = update.slotKeys
                if layoutChanged {
                    lastLayoutKey = layoutKey
                    let width = update.staticLayer?.size.width ?? PerformanceMenuBarImage.width(for: performanceConfig)
                    item.length = Self.statusItemLength(for: width, active: true)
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
            }
        } else {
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

    private func applyMenuBarFrame(_ frame: PerformanceMonitor.MenuBarFrame) {
        guard !hideMenuBarIcon, let button = item?.button, performanceConfig.isActive else { return }
        let needsAttention = !state.allGood
        let expectedTint = contentView.currentTint
        let expectedAttention = performanceConfig.hideBrandIcon ? false : needsAttention
        guard frame.visualKey.visual == performanceConfig.visualSignature,
              frame.tint == expectedTint,
              frame.visualKey.needsAttention == expectedAttention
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
        let created = PerformancePopoverController(
            monitor: performance,
            state: state,
            onOpenSettings: openSettings
        )
        created.model.cleanerEnabled = configStore.config.cleaner.enabled
        self.popover = created
        return created
    }

    @MainActor func releaseIdleMemory() {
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

        guard performanceConfig.enabled else {
            popover?.close()
            openSettings(nil)
            return
        }

        ensurePopover().toggle(relativeTo: sender, initialTab: .overview)
    }

    @MainActor private func showContextMenu(from button: NSStatusBarButton) {
        popover?.close(animated: true)

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        menu.addItem(menuAction(L("打开设置…"), #selector(menuOpenSettings), key: ",", symbol: "gearshape"))
        menu.addItem(menuAction(L("监控设置…"), #selector(menuOpenMonitorSettings), symbol: "gauge.with.dots.needle.50percent"))
        menu.addItem(.separator())

        let captureEnabled = configStore.config.capture.enabled
        let captureImageItem = menuAction(CaptureMode.image.title, #selector(menuCaptureImage), symbol: "viewfinder")
        captureImageItem.isEnabled = captureEnabled
        menu.addItem(captureImageItem)
        let captureTextItem = menuAction(CaptureMode.text.title, #selector(menuCaptureText), symbol: "text.viewfinder")
        captureTextItem.isEnabled = captureEnabled
        menu.addItem(captureTextItem)
        let captureTranslateItem = menuAction(CaptureMode.translate.title, #selector(menuCaptureTranslate), symbol: "character.book.closed")
        captureTranslateItem.isEnabled = captureEnabled && configStore.config.translation.enabled
        menu.addItem(captureTranslateItem)

        let delayedItem = NSMenuItem(title: L("延时截图"), action: nil, keyEquivalent: "")
        delayedItem.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        delayedItem.isEnabled = captureEnabled
        let delayedMenu = NSMenu()
        let delayed3 = menuAction(L("3 秒后截图"), #selector(menuCaptureDelayed3s), symbol: "3.circle")
        delayed3.isEnabled = captureEnabled
        delayedMenu.addItem(delayed3)
        let delayed5 = menuAction(L("5 秒后截图"), #selector(menuCaptureDelayed5s), symbol: "5.circle")
        delayed5.isEnabled = captureEnabled
        delayedMenu.addItem(delayed5)
        let delayedText3 = menuAction(L("3 秒后识别文字"), #selector(menuCaptureTextDelayed3s), symbol: "text.viewfinder")
        delayedText3.isEnabled = captureEnabled
        delayedMenu.addItem(delayedText3)
        delayedItem.submenu = delayedMenu
        menu.addItem(delayedItem)

        if captureEnabled && configStore.config.capture.enableScreenPins && !ScreenPins.shared.windows.isEmpty {
            let title = ScreenPins.shared.arePinsHidden ? L("显示全部贴图") : L("隐藏全部贴图")
            let symbol = ScreenPins.shared.arePinsHidden ? "pin" : "pin.slash"
            menu.addItem(menuAction(title, #selector(menuToggleAllPins), symbol: symbol))
        }

        let clipboardItem = menuAction(L("剪贴板历史"), #selector(menuOpenClipboard), symbol: "doc.on.clipboard")
        clipboardItem.isEnabled = configStore.config.clipboard.enabled
        menu.addItem(clipboardItem)
        let phoneShareItem = menuAction(L("手机互传（扫码收发）"), #selector(menuOpenPhoneShare), symbol: "iphone.and.arrow.forward")
        phoneShareItem.isEnabled = configStore.config.clipboard.phoneShareEnabled
        menu.addItem(phoneShareItem)
        let searchItem = menuAction(L("文件搜索"), #selector(menuOpenFileSearch), symbol: "doc.text.magnifyingglass")
        searchItem.isEnabled = configStore.config.fileSearch.enabled
        menu.addItem(searchItem)
        let translationItem = menuAction(L("翻译"), #selector(menuOpenTranslation), symbol: "character.book.closed")
        translationItem.isEnabled = configStore.config.translation.enabled
        menu.addItem(translationItem)
        let cleanerItem = menuAction(L("系统清理…"), #selector(menuOpenCleaner), symbol: "bubbles.and.sparkles")
        cleanerItem.isEnabled = configStore.config.cleaner.enabled
        menu.addItem(cleanerItem)
        menu.addItem(.separator())

        let keepAwake = KeepAwakeManager.shared
        let awakeTitle: String = if keepAwake.isActive, let desc = keepAwake.remainingDescription {
            L("保持亮屏（%@）", desc)
        } else {
            L("保持亮屏（防休眠）")
        }
        let awakeItem = NSMenuItem(title: awakeTitle, action: nil, keyEquivalent: "")
        awakeItem.image = NSImage(systemSymbolName: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer", accessibilityDescription: nil)
        let awakeMenu = NSMenu()
        for (index, duration) in KeepAwakeDuration.allCases.enumerated() {
            let entry = NSMenuItem(title: duration.title, action: #selector(menuSelectKeepAwake(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = index
            if keepAwake.manualMode == duration && (duration != .off || !keepAwake.isActive) {
                entry.state = .on
            }
            awakeMenu.addItem(entry)
        }
        awakeItem.submenu = awakeMenu
        menu.addItem(awakeItem)

        let presentation = PresentationModeManager.shared
        let presentationItem = menuAction(L("演示/会议模式"), #selector(menuTogglePresentationMode), symbol: "person.wave.2")
        presentationItem.state = presentation.isActive ? .on : .off
        presentationItem.isEnabled = configStore.config.enhancements.presentationModeEnabled
        menu.addItem(presentationItem)

        let micLocker = MicrophoneLocker.shared
        micLocker.refreshMuteState()
        let micItem = menuAction(L("麦克风静音"), #selector(menuToggleMicMute), symbol: micLocker.isMuted ? "mic.slash.fill" : "mic.fill")
        micItem.state = micLocker.isMuted ? .on : .off
        menu.addItem(micItem)

        let profiles = configStore.config.display.profiles
        if !profiles.isEmpty {
            let profileRoot = NSMenuItem(title: L("显示方案"), action: nil, keyEquivalent: "")
            profileRoot.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
            let profileMenu = NSMenu()
            for (index, profile) in profiles.enumerated() {
                let entry = NSMenuItem(title: profile.name, action: #selector(menuApplyDisplayProfile(_:)), keyEquivalent: "")
                entry.target = self
                entry.tag = index
                profileMenu.addItem(entry)
            }
            profileRoot.submenu = profileMenu
            menu.addItem(profileRoot)
        }

        let externalDisplays = Self.onlineExternalScreens()
        if !externalDisplays.isEmpty {
            let sourceRoot = NSMenuItem(title: L("切换信号源"), action: nil, keyEquivalent: "")
            sourceRoot.image = NSImage(systemSymbolName: "rectangle.connected.to.line.below", accessibilityDescription: nil)
            let sourceMenu = NSMenu()
            if externalDisplays.count == 1, let only = externalDisplays.first {
                for src in DisplayInputSource.allCases {
                    let entry = NSMenuItem(title: src.title, action: #selector(menuSwitchInputSource(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.representedObject = InputSourceMenuPayload(displayID: only.id, source: src)
                    sourceMenu.addItem(entry)
                }
            } else {
                for display in externalDisplays {
                    let displayItem = NSMenuItem(title: display.name, action: nil, keyEquivalent: "")
                    let sub = NSMenu()
                    for src in DisplayInputSource.allCases {
                        let entry = NSMenuItem(title: src.title, action: #selector(menuSwitchInputSource(_:)), keyEquivalent: "")
                        entry.target = self
                        entry.representedObject = InputSourceMenuPayload(displayID: display.id, source: src)
                        sub.addItem(entry)
                    }
                    displayItem.submenu = sub
                    sourceMenu.addItem(displayItem)
                }
            }
            sourceRoot.submenu = sourceMenu
            menu.addItem(sourceRoot)
        }
        menu.addItem(.separator())

        menu.addItem(menuAction(L("打开活动监视器"), #selector(menuOpenActivityMonitor), symbol: "waveform.path.ecg"))
        menu.addItem(menuAction(L("退出 PrismKit"), #selector(menuQuit), key: "q", symbol: "power"))

        item?.menu = menu
        button.performClick(nil)
        item?.menu = nil
    }

    private func menuAction(_ title: String, _ selector: Selector, key: String = "", symbol: String? = nil) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        menuItem.target = self
        if let symbol {
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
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
    @objc private func menuOpenMonitorSettings() { openSettings(.performance) }
    @objc private func menuCaptureImage() { capture(.image) }
    @objc private func menuCaptureText() { capture(.text) }
    @objc private func menuCaptureTranslate() { capture(.translate) }
    @objc private func menuCaptureDelayed3s() { captureDelayed(.image, 3) }
    @objc private func menuCaptureDelayed5s() { captureDelayed(.image, 5) }
    @objc private func menuCaptureTextDelayed3s() { captureDelayed(.text, 3) }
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

    private final class InputSourceMenuPayload {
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
    @objc private func menuOpenCleaner() {
        guard configStore.config.cleaner.enabled else { return }
        MainActor.assumeIsolated { CleanerWindowController.shared.show() }
    }
    @objc private func menuOpenActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
