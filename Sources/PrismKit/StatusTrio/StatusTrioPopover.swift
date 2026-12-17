// SPDX-License-Identifier: MIT

import AppKit
import Combine
import QuartzCore
import SwiftUI

@available(macOS 26.0, *)
private final class StatusTrioGlassView: NSGlassEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearanceTint()
    }

    func syncAppearanceTint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        tintColor = isDark ? NSColor.black.withAlphaComponent(0.20) : nil
    }
}

final class StatusTrioPopoverPanel: NSPanel {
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

/// 锚定在 Status Trio 状态栏图标下方的四合一控制浮窗控制器：自适应高度、按需刷新蓝牙与网络、支持 Esc 与外部点击收起。
@MainActor
final class StatusTrioPopoverController {
    private nonisolated static let horizontalScreenMargin: CGFloat = 8
    private nonisolated static let bottomScreenMargin: CGFloat = 12
    private nonisolated static let topGapBelowMenuBar: CGFloat = 6
    private nonisolated static let minPanelHeight: CGFloat = 180
    private static let idleTearDownDelay: TimeInterval = 120

    nonisolated static func resolvePanelHeight(
        visibleFrame: CGRect,
        anchorRect: CGRect,
        contentHeight: CGFloat
    ) -> (panelHeight: CGFloat, needsScrolling: Bool) {
        let safeContent = max(minPanelHeight, ceil(contentHeight))
        let screenMaxPanelHeight = max(minPanelHeight, visibleFrame.height - horizontalScreenMargin * 2)
        let desiredTop = anchorRect.minY - topGapBelowMenuBar
        let availableBelowAnchor: CGFloat
        if anchorRect.height > 0 && desiredTop > visibleFrame.minY + minPanelHeight {
            availableBelowAnchor = desiredTop - (visibleFrame.minY + bottomScreenMargin)
        } else {
            availableBelowAnchor = screenMaxPanelHeight
        }
        let maxHeight = max(minPanelHeight, min(screenMaxPanelHeight, availableBelowAnchor))
        let panelHeight = min(maxHeight, safeContent)
        let needsScrolling = safeContent > maxHeight + 1
        return (panelHeight, needsScrolling)
    }

    private struct BluetoothLayoutSignature: Equatable {
        let isPoweredOn: Bool
        let deviceCount: Int
        let lastError: String?

        init(_ state: StatusTrioBluetoothState) {
            self.isPoweredOn = state.isPoweredOn
            self.deviceCount = state.devices.count
            self.lastError = state.lastError
        }
    }

    private struct NetworkLayoutSignature: Equatable {
        let connectionKind: StatusTrioConnectionKind
        let ssid: String?
        let locationStatus: LocationAccessState
        let nearbyCount: Int
        let isScanning: Bool
        let lastError: String?

        init(_ state: StatusTrioNetworkState) {
            self.connectionKind = state.connectionKind
            self.ssid = state.ssid
            self.locationStatus = state.locationStatus
            self.nearbyCount = state.nearbyNetworks.count
            self.isScanning = state.isScanning
            self.lastError = state.lastError
        }
    }

    private let configStore: ConfigStore
    private let service = StatusTrioService.shared
    private let onOpenSettings: (SettingsTab?) -> Void
    let model = StatusTrioPopoverModel()

    private var panel: StatusTrioPopoverPanel?
    private var containerView: NSView?
    private var hostingView: NSHostingView<StatusTrioPopoverView>?
    private weak var anchorButton: NSStatusBarButton?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var subscriptions: Set<AnyCancellable> = []
    private var resizeScheduled = false
    private var transitionGeneration = 0
    private var isClosing = false
    private var idleTearDownWork: DispatchWorkItem?

    var isVisible: Bool {
        panel?.isVisible == true && !isClosing
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(
        configStore: ConfigStore,
        onOpenSettings: @escaping (SettingsTab?) -> Void
    ) {
        self.configStore = configStore
        self.onOpenSettings = onOpenSettings

        Publishers.MergeMany([
            model.$measuredContentHeight.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            model.$audioOutputsExpanded.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            model.$audioInputsExpanded.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            model.$wifiNetworksExpanded.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            model.$bluetoothShowAll.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            model.$passwordTargetID.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            service.$hasBattery.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            service.$bluetooth.map(BluetoothLayoutSignature.init).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            service.$network.map(NetworkLayoutSignature.init).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            configStore.$config.map(\.statusTrio.visibleSections).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ])
        .sink { [weak self] in
            self?.scheduleResize()
        }
        .store(in: &subscriptions)
    }

    deinit {
        idleTearDownWork?.cancel()
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if isVisible {
            close(animated: true)
        } else {
            show(relativeTo: button)
        }
    }

    func show(relativeTo button: NSStatusBarButton) {
        cancelIdleTearDown()
        transitionGeneration += 1
        let gen = transitionGeneration
        isClosing = false

        anchorButton = button
        if let cached = model.collapsedContentHeight ?? model.lastMeasuredContentHeight {
            model.measuredContentHeight = cached
        }
        let buttonScreenRect = screenRect(for: button)
        let screen = WindowPlacement.screen(containing: CGPoint(x: buttonScreenRect.midX, y: buttonScreenRect.midY))
            ?? button.window?.screen
            ?? NSScreen.main

        let panel = ensurePanel()
        service.setPopoverVisible(true)
        layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen)
        containerView?.layoutSubtreeIfNeeded()
        hostingView?.layoutSubtreeIfNeeded()
        panel.layoutIfNeeded()
        layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen)

        if reduceMotion {
            panel.alphaValue = 1
            model.isPresented = true
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.transitionGeneration == gen, !self.isClosing else { return }
                self.relayoutVisiblePanel()
            }
        } else {
            panel.alphaValue = 0
            model.isPresented = false
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            layoutPanel(panel, anchorRect: buttonScreenRect, screen: screen)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.transitionGeneration == gen, !self.isClosing else { return }
                self.relayoutVisiblePanel()
                withAnimation(.easeOut(duration: 0.15)) {
                    self.model.isPresented = true
                }
            }
        }

        installDismissMonitors()
    }

    func close(animated: Bool = false) {
        transitionGeneration += 1
        let gen = transitionGeneration
        removeDismissMonitors()

        if animated && !reduceMotion, let panel, panel.isVisible {
            isClosing = true
            withAnimation(.easeOut(duration: 0.13)) {
                model.isPresented = false
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.13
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

    // MARK: - Panel Lifecycle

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
        model.resetTransientState(clearHeightCache: false)
        service.setPopoverVisible(false)
        scheduleIdleTearDown()
    }

    private func tearDownPanel() {
        cancelIdleTearDown()
        resizeScheduled = false
        isClosing = false
        if let panel {
            panel.onEscape = nil
            panel.onResignKeyWindow = nil
            panel.orderOut(nil)
            panel.alphaValue = 1
            panel.contentView = nil
            panel.close()
        }
        panel = nil
        hostingView = nil
        containerView = nil
        anchorButton = nil
        model.resetTransientState(clearHeightCache: true)
        service.setPopoverVisible(false)
    }

    private func ensurePanel() -> StatusTrioPopoverPanel {
        if let panel {
            if #available(macOS 26.0, *) {
                (containerView as? StatusTrioGlassView)?.syncAppearanceTint()
            }
            bindPanelHandlers(panel)
            return panel
        }

        let rootView = StatusTrioPopoverView(
            configStore: configStore,
            service: service,
            model: model,
            onOpenSettings: onOpenSettings,
            onDismiss: { [weak self] in
                self?.close(animated: true)
            }
        )

        let initialFrame = NSRect(x: 0, y: 0, width: StatusTrioPopoverView.panelWidth, height: 380)
        let hosting = NSHostingView(rootView: rootView)
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]

        let container: NSView
        if #available(macOS 26.0, *) {
            let glass = StatusTrioGlassView(frame: initialFrame)
            glass.style = .regular
            glass.cornerRadius = 0
            glass.autoresizingMask = [.width, .height]
            glass.syncAppearanceTint()
            hosting.frame = glass.bounds
            glass.contentView = hosting
            container = glass
        } else {
            let backdrop = NSVisualEffectView(frame: initialFrame)
            backdrop.material = .popover
            backdrop.blendingMode = .behindWindow
            backdrop.state = .active
            backdrop.autoresizingMask = [.width, .height]
            hosting.frame = backdrop.bounds
            backdrop.addSubview(hosting)
            container = backdrop
        }

        let panel = StatusTrioPopoverPanel(contentRect: initialFrame)
        panel.contentView = container
        bindPanelHandlers(panel)

        self.containerView = container
        self.hostingView = hosting
        self.panel = panel
        return panel
    }

    private func bindPanelHandlers(_ panel: StatusTrioPopoverPanel) {
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if self.model.passwordTargetID != nil {
                self.model.cancelPasswordPrompt()
            } else {
                self.close(animated: true)
            }
        }
        panel.onResignKeyWindow = { [weak self] in
            guard let self, self.isVisible else { return }
            if self.isPointInsideAnchorButton(NSEvent.mouseLocation) { return }
            self.close(animated: true)
        }
    }

    private func relayoutVisiblePanel() {
        guard let panel else { return }
        containerView?.layoutSubtreeIfNeeded()
        hostingView?.layoutSubtreeIfNeeded()
        panel.layoutIfNeeded()
        let anchorRect = anchorButton.map { screenRect(for: $0) } ?? panel.frame
        let screen = WindowPlacement.screen(containing: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
            ?? anchorButton?.window?.screen
            ?? NSScreen.main
        layoutPanel(panel, anchorRect: anchorRect, screen: screen)
    }

    private func scheduleResize() {
        guard isVisible, !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            guard self.isVisible else { return }
            self.relayoutVisiblePanel()
        }
    }

    private func layoutPanel(
        _ panel: StatusTrioPopoverPanel,
        anchorRect: CGRect,
        screen: NSScreen?
    ) {
        let width = StatusTrioPopoverView.panelWidth
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let resolved = Self.resolvePanelHeight(
            visibleFrame: visible,
            anchorRect: anchorRect,
            contentHeight: model.measuredContentHeight
        )
        if abs(model.maxPanelBodyHeight - resolved.panelHeight) > 0.5 {
            model.maxPanelBodyHeight = resolved.panelHeight
        }
        if model.needsScrolling != resolved.needsScrolling {
            model.needsScrolling = resolved.needsScrolling
        }

        let centeredX = anchorRect.midX - width * 0.5
        let minX = visible.minX + Self.horizontalScreenMargin
        let maxX = max(minX, visible.maxX - width - Self.horizontalScreenMargin)
        let x = min(max(centeredX, minX), maxX).rounded()
        let desiredTop = anchorRect.minY - Self.topGapBelowMenuBar
        let y = max(visible.minY + Self.bottomScreenMargin, desiredTop - resolved.panelHeight).rounded()

        let targetFrame = NSRect(x: x, y: y, width: width, height: resolved.panelHeight)
        guard panel.frame != targetFrame else { return }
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
            if event.keyCode == 53 {
                if self.model.passwordTargetID != nil {
                    self.model.cancelPasswordPrompt()
                    return nil
                }
                self.close(animated: true)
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
