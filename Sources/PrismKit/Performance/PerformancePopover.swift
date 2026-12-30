// SPDX-License-Identifier: MIT

import AppKit
import Combine
import QuartzCore
import SwiftUI

private final class PopoverBackdropView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        syncAppearanceColor()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        syncAppearanceColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearanceColor()
    }

    func syncAppearanceColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(PrismColors.surfaceBase).cgColor
        }
    }
}

final class PerformancePopoverPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onResignKeyWindow: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        hasShadow = true
        backgroundColor = NSColor(PrismColors.surfaceBase)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKeyWindow?()
    }
}

/// 锚定在菜单栏下方的系统监控浮窗控制器：按需开启深度采样，支持平滑动效与点击外部/Esc 自动收起。
@MainActor
final class PerformancePopoverController {
    private static let horizontalScreenMargin: CGFloat = 8
    private static let bottomScreenMargin: CGFloat = 12
    private static let topGapBelowMenuBar: CGFloat = 6
    private static let minExpandedBodyHeight: CGFloat = 640
    private static let maxExpandedBodyHeight: CGFloat = 820
    private static let expandedExtraBodyHeight: CGFloat = 220

    struct PanelLayoutMetrics: Equatable {
        let maxBodyHeight: CGFloat
        let bodyHeight: CGFloat
        let panelHeight: CGFloat
        let needsScrolling: Bool
    }

    static func resolveLayoutMetrics(
        visibleFrame: CGRect,
        anchorRect: CGRect,
        headerHeight: CGFloat,
        contentHeight: CGFloat,
        isExpanded: Bool,
        collapsedBodyHeight: CGFloat?
    ) -> PanelLayoutMetrics {
        let safeHeader = max(84, ceil(headerHeight))
        let safeContent = max(140, ceil(contentHeight))
        let screenMaxPanelHeight = max(240, visibleFrame.height - horizontalScreenMargin * 2)
        let desiredTop = anchorRect.minY - topGapBelowMenuBar
        let availableBelowAnchor: CGFloat
        if anchorRect.height > 0 && desiredTop > visibleFrame.minY + 240 {
            availableBelowAnchor = desiredTop - (visibleFrame.minY + bottomScreenMargin)
        } else {
            availableBelowAnchor = screenMaxPanelHeight
        }
        let maxPanelHeight = max(240, min(screenMaxPanelHeight, availableBelowAnchor))
        let screenMaxBody = max(240, maxPanelHeight - safeHeader)

        let maxBodyHeight: CGFloat
        if isExpanded {
            let baseCollapsed = collapsedBodyHeight.map { ceil($0) } ?? 0
            let expandedCeiling = min(
                maxExpandedBodyHeight,
                max(minExpandedBodyHeight, baseCollapsed + expandedExtraBodyHeight)
            )
            maxBodyHeight = max(240, min(screenMaxBody, expandedCeiling))
        } else {
            maxBodyHeight = screenMaxBody
        }

        let bodyHeight = min(maxBodyHeight, safeContent)
        let panelHeight = min(maxPanelHeight, max(180, safeHeader + bodyHeight))
        let needsScrolling = safeContent > maxBodyHeight + 1
        return PanelLayoutMetrics(
            maxBodyHeight: maxBodyHeight,
            bodyHeight: bodyHeight,
            panelHeight: panelHeight,
            needsScrolling: needsScrolling
        )
    }

    private let monitor: PerformanceMonitor
    private let state: AppState
    private let configStore: ConfigStore?
    private let onOpenSettings: (SettingsTab?) -> Void
    private let onOpenDownloads: () -> Void
    private let launcherCallbacks: PopoverLauncherCallbacks
    let model = PerformancePopoverModel()

    private var panel: PerformancePopoverPanel?
    private var containerView: NSView?
    private var hostingView: NSHostingView<PerformancePopoverView>?
    private weak var anchorButton: NSStatusBarButton?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var subscriptions: Set<AnyCancellable> = []
    private var resizeScheduled = false
    private var suppressNextAnimatedResize = false
    private var transitionGeneration = 0
    private var isClosing = false
    private static let idleTearDownDelay: TimeInterval = 60
    private var idleTearDownWork: DispatchWorkItem?

    var isVisible: Bool {
        panel?.isVisible == true && !isClosing
    }

    private var effectiveEffectLevel: PerformanceEffectLevel {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .off : monitor.effectLevel
    }

    init(
        monitor: PerformanceMonitor = .shared,
        state: AppState,
        configStore: ConfigStore? = nil,
        onOpenSettings: @escaping (SettingsTab?) -> Void,
        onOpenDownloads: (() -> Void)? = nil,
        launcherCallbacks: PopoverLauncherCallbacks? = nil
    ) {
        self.monitor = monitor
        self.state = state
        self.configStore = configStore
        self.onOpenSettings = onOpenSettings
        let resolvedOpenDownloads = onOpenDownloads ?? { DownloadWorkbenchWindowController.shared.show() }
        self.onOpenDownloads = resolvedOpenDownloads
        var resolvedCallbacks = launcherCallbacks ?? PopoverLauncherCallbacks()
        if launcherCallbacks == nil || onOpenDownloads != nil {
            resolvedCallbacks.openDownloads = resolvedOpenDownloads
        }
        self.launcherCallbacks = resolvedCallbacks

        Publishers.MergeMany(
            model.$measuredHeaderHeight.map { _ in () }.eraseToAnyPublisher(),
            model.$measuredContentHeight.map { _ in () }.eraseToAnyPublisher(),
            model.$expandedSensors.map { _ in () }.eraseToAnyPublisher(),
            model.$expandedListeningPorts.map { _ in () }.eraseToAnyPublisher(),
            model.$isLauncherVisible.map { _ in () }.eraseToAnyPublisher(),
            model.$launcherPage.map { _ in () }.eraseToAnyPublisher(),
            model.$isEditingLauncher.map { _ in () }.eraseToAnyPublisher(),
            state.$accessibilityGranted.map { _ in () }.eraseToAnyPublisher(),
            state.$inputMonitoringGranted.map { _ in () }.eraseToAnyPublisher(),
            state.$eventTapRunning.map { _ in () }.eraseToAnyPublisher()
        )
        .sink { [weak self] in
            self?.scheduleResize()
        }
        .store(in: &subscriptions)

        model.$isLauncherVisible
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] visible in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isVisible else { return }
                    if visible {
                        self.model.refreshLauncherLiveStatus()
                        if let cached = self.model.lastMeasuredLauncherHeight,
                           abs(self.model.measuredContentHeight - cached) > 0.5 {
                            self.model.measuredContentHeight = cached
                        }
                    } else {
                        let tab = self.model.selectedTab
                        let cached = self.model.lastMeasuredBodyHeights[tab]
                            ?? (!self.model.isCurrentTabExpanded ? self.model.collapsedBodyHeights[tab] : nil)
                        if let cached,
                           abs(self.model.measuredContentHeight - cached) > 0.5 {
                            self.model.measuredContentHeight = cached
                        }
                    }
                    self.scheduleResize()
                }
            }
            .store(in: &subscriptions)

        model.$selectedTab
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newTab in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isVisible else { return }
                    let cached = self.model.lastMeasuredBodyHeights[newTab]
                        ?? (!self.model.isCurrentTabExpanded ? self.model.collapsedBodyHeights[newTab] : nil)
                    if let cached,
                       abs(self.model.measuredContentHeight - cached) > 0.5 {
                        self.model.measuredContentHeight = cached
                    }
                    self.scheduleResize()
                }
            }
            .store(in: &subscriptions)
    }

    deinit {
        idleTearDownWork?.cancel()
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    }

    func toggle(relativeTo button: NSStatusBarButton, initialTab: PerformancePopoverTab = .overview) {
        if isVisible {
            close(animated: true)
        } else {
            show(relativeTo: button, initialTab: initialTab)
        }
    }

    func show(relativeTo button: NSStatusBarButton, initialTab: PerformancePopoverTab) {
        cancelIdleTearDown()
        transitionGeneration += 1
        let gen = transitionGeneration
        isClosing = false

        anchorButton = button
        suppressNextAnimatedResize = true
        model.refreshLauncherLiveStatus()
        model.selectTab(initialTab, animated: false)
        if let cached = model.collapsedBodyHeights[initialTab] {
            model.measuredContentHeight = cached
        }

        let buttonScreenRect = screenRect(for: button)
        let screen = WindowPlacement.screen(containing: CGPoint(x: buttonScreenRect.midX, y: buttonScreenRect.midY))
            ?? button.window?.screen
            ?? NSScreen.main

        let panel = ensurePanel()
        monitor.configureDetailView(
            tab: initialTab,
            processSort: model.processSort,
            listeningPortsExpanded: model.expandedListeningPorts
        )
        monitor.setMenuVisible(true)
        layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen, animated: false)
        // 冷启动或闲置回收重建时，先强制宿主视图完成首帧布局以获取真实 Header/Body 高度；
        // 同时在 makeKeyAndOrderFront 后同步复算一次，避免窗口尚未置为 isVisible 时触发的
        // Preference 回调被 scheduleResize() 丢弃，导致首次打开停留在默认 360pt 高度。
        panel.layoutIfNeeded()
        layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen, animated: false)

        let level = effectiveEffectLevel
        if level == .off {
            panel.alphaValue = 1
            model.isPresented = true
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen, animated: false)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.transitionGeneration == gen, !self.isClosing else { return }
                self.relayoutVisiblePanel()
                self.suppressNextAnimatedResize = false
            }
        } else {
            panel.alphaValue = 0
            model.isPresented = false
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen, animated: false)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = level == .vivid ? 0.18 : 0.15
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.transitionGeneration == gen, !self.isClosing else { return }
                self.relayoutVisiblePanel()
                self.suppressNextAnimatedResize = false
                if level == .vivid {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                        self.model.isPresented = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.15)) {
                        self.model.isPresented = true
                    }
                }
            }
        }

        installDismissMonitors()
    }

    func close(animated: Bool = false) {
        transitionGeneration += 1
        let gen = transitionGeneration
        removeDismissMonitors()

        let level = effectiveEffectLevel
        if animated && level != .off, let panel, panel.isVisible {
            isClosing = true
            withAnimation(.easeOut(duration: 0.14)) {
                model.isPresented = false
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, self.transitionGeneration == gen else { return }
                    self.parkHiddenPanel()
                }
            })
        } else {
            parkHiddenPanel()
        }
    }

    func releaseIdleMemory() {
        guard !isVisible else { return }
        tearDownPanel()
    }

    private func cancelIdleTearDown() {
        idleTearDownWork?.cancel()
        idleTearDownWork = nil
    }

    private func scheduleIdleTearDown() {
        cancelIdleTearDown()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isVisible else { return }
            self.tearDownPanel()
        }
        idleTearDownWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTearDownDelay, execute: work)
    }

    private func parkHiddenPanel() {
        resizeScheduled = false
        isClosing = false
        if let panel {
            panel.onEscape = nil
            panel.onResignKeyWindow = nil
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
        anchorButton = nil
        AppIconCache.shared.removeAll()
        model.isPresented = false
        model.expandedSensors = false
        model.expandedListeningPorts = false
        if model.processSort == .network {
            model.processSort = .cpu
        }
        model.needsScrolling = false
        model.measuredContentHeight = 360
        model.resetTransientState()
        monitor.setMenuVisible(false)
        scheduleIdleTearDown()
    }

    private func tearDownPanel() {
        cancelIdleTearDown()
        resizeScheduled = false
        isClosing = false
        let hadPanel = panel != nil
        if let panel {
            panel.onEscape = nil
            panel.onResignKeyWindow = nil
            panel.orderOut(nil)
            panel.alphaValue = 1
            panel.contentView = nil
            panel.close()
        }
        self.panel = nil
        self.hostingView = nil
        self.containerView = nil
        self.anchorButton = nil
        AppIconCache.shared.removeAll()
        model.isPresented = false
        model.expandedSensors = false
        model.expandedListeningPorts = false
        if model.processSort == .network {
            model.processSort = .cpu
        }
        model.needsScrolling = false
        model.measuredContentHeight = 360
        model.collapsedBodyHeights.removeAll()
        model.resetTransientState()
        monitor.setMenuVisible(false)
        if hadPanel {
            MemoryReclaimer.scheduleRelief()
        }
    }

    private func ensurePanel() -> PerformancePopoverPanel {
        if let panel {
            (containerView as? PopoverBackdropView)?.syncAppearanceColor()
            bindPanelHandlers(panel)
            return panel
        }

        let rootView = PerformancePopoverView(
            monitor: monitor,
            state: state,
            model: model,
            configStore: configStore,
            launcherCallbacks: launcherCallbacks,
            onOpenSettings: { [weak self] tab in
                self?.close(animated: false)
                self?.onOpenSettings(tab)
            },
            onOpenDownloads: { [weak self] in
                self?.close(animated: false)
                self?.onOpenDownloads()
            },
            onDismiss: { [weak self] in
                self?.close(animated: true)
            },
            onDismissImmediate: { [weak self] in
                self?.close(animated: false)
            }
        )

        let initialFrame = NSRect(x: 0, y: 0, width: PerformancePopoverView.panelWidth, height: 420)
        let hosting = NSHostingView(rootView: rootView)
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]

        let backdrop = PopoverBackdropView(frame: initialFrame)
        backdrop.autoresizingMask = [.width, .height]
        hosting.frame = backdrop.bounds
        backdrop.addSubview(hosting)
        let container: NSView = backdrop

        let panel = PerformancePopoverPanel(contentRect: initialFrame)
        panel.contentView = container
        bindPanelHandlers(panel)

        self.containerView = container
        self.hostingView = hosting
        self.panel = panel
        return panel
    }

    func handleEscape() {
        if model.isKeepAwakePickerPresented {
            model.setKeepAwakePickerPresented(false, effectLevel: effectiveEffectLevel)
        } else if model.isEditingLauncher {
            model.exitLauncherEditing()
        } else if model.isLauncherVisible {
            model.setLauncherVisible(false, effectLevel: effectiveEffectLevel)
        } else {
            close(animated: true)
        }
    }

    private func bindPanelHandlers(_ panel: PerformancePopoverPanel) {
        panel.onEscape = { [weak self] in
            self?.handleEscape()
        }
        panel.onResignKeyWindow = { [weak self] in
            guard let self, self.isVisible else { return }
            // 点击菜单栏按钮本身会先触发 resignKey，再在 mouseUp 触发 toggle；此处放行让 toggle 关闭，避免关后立刻重开。
            if self.isPointInsideAnchorButton(NSEvent.mouseLocation) { return }
            self.close(animated: true)
        }
    }

    private func relayoutVisiblePanel() {
        guard let panel else { return }
        let anchorRect = anchorButton.map { screenRect(for: $0) } ?? panel.frame
        let currentScreen = WindowPlacement.screen(containing: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
            ?? anchorButton?.window?.screen
            ?? NSScreen.main
        layoutPanel(panel, anchorRect: anchorRect, screen: currentScreen, animated: false)
    }

    private func scheduleResize() {
        guard isVisible, !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            guard self.isVisible, let panel = self.panel else { return }
            let anchorRect = self.anchorButton.map { self.screenRect(for: $0) } ?? panel.frame
            let screen = WindowPlacement.screen(containing: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
                ?? self.anchorButton?.window?.screen
                ?? NSScreen.main
            let animate = !self.suppressNextAnimatedResize
            self.suppressNextAnimatedResize = false
            self.layoutPanel(panel, anchorRect: anchorRect, screen: screen, animated: animate)
        }
    }

    private func layoutPanel(
        _ panel: PerformancePopoverPanel,
        anchorRect: CGRect,
        screen: NSScreen?,
        animated: Bool
    ) {
        let width = PerformancePopoverView.panelWidth
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let metrics = Self.resolveLayoutMetrics(
            visibleFrame: visible,
            anchorRect: anchorRect,
            headerHeight: model.measuredHeaderHeight,
            contentHeight: model.measuredContentHeight,
            isExpanded: model.isCurrentTabExpanded,
            collapsedBodyHeight: model.collapsedBodyHeights[model.selectedTab]
        )
        if abs(model.maxBodyHeight - metrics.maxBodyHeight) > 0.5 {
            model.maxBodyHeight = metrics.maxBodyHeight
        }
        if model.needsScrolling != metrics.needsScrolling {
            model.needsScrolling = metrics.needsScrolling
        }

        let centeredX = anchorRect.midX - width * 0.5
        let minX = visible.minX + Self.horizontalScreenMargin
        let maxX = max(minX, visible.maxX - width - Self.horizontalScreenMargin)
        let x = min(max(centeredX, minX), maxX).rounded()
        let desiredTop = anchorRect.minY - Self.topGapBelowMenuBar
        let y = max(visible.minY + Self.bottomScreenMargin, desiredTop - metrics.panelHeight).rounded()

        let targetFrame = NSRect(x: x, y: y, width: width, height: metrics.panelHeight)
        guard panel.frame != targetFrame else { return }

        // 切页或展开时直接一次性更新窗口框架，避免 NSWindow.animator().setFrame 在底边步进缩放时
        // 导致顶边（菜单栏锚点与 Tab 栏）及 NSGlassEffectView 产生 1px 抖动。
        panel.setFrame(targetFrame, display: panel.isVisible)
        panel.invalidateShadow()
    }

    private func screenRect(for button: NSStatusBarButton) -> CGRect {
        let inWindow = button.convert(button.bounds, to: nil)
        return button.window?.convertToScreen(inWindow) ?? .zero
    }

    private func isPointInsideAnchorButton(_ screenPoint: CGPoint) -> Bool {
        guard let anchorButton, anchorButton.window != nil else { return false }
        return screenRect(for: anchorButton).insetBy(dx: -2, dy: -2).contains(screenPoint)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.keyCode == 53 { // Esc
                self.handleEscape()
                return nil
            }
            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                let point = NSEvent.mouseLocation
                if let panel = self.panel, panel.frame.contains(point) { return }
                if self.isPointInsideAnchorButton(point) { return }
                self.close(animated: true)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let point = NSEvent.mouseLocation
            if let panel = self.panel, panel.frame.contains(point) { return event }
            if self.isPointInsideAnchorButton(point) { return event }
            self.close(animated: true)
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}
