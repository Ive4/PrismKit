// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Foundation

/// 统一兼容鼠标离散滚轮与触控板连续双指滑动的滚动步进累积器。
struct StatusTrioScrollAccumulator {
    static let preciseStepThreshold: CGFloat = 12.0
    static let resetTimeout: TimeInterval = 0.35

    private var accumulator: CGFloat = 0
    private var lastEventTime: TimeInterval = 0

    mutating func consume(deltaY: CGFloat, hasPreciseDeltas: Bool, timestamp: TimeInterval) -> Int {
        guard deltaY.isFinite, deltaY != 0 else { return 0 }

        if lastEventTime > 0, (timestamp - lastEventTime > Self.resetTimeout || accumulator * deltaY < 0) {
            accumulator = 0
        }
        lastEventTime = timestamp

        if !hasPreciseDeltas {
            accumulator = 0
            return deltaY > 0 ? 1 : -1
        }

        accumulator += deltaY
        let steps = Int((accumulator / Self.preciseStepThreshold).rounded(.towardZero))
        if steps != 0 {
            accumulator -= CGFloat(steps) * Self.preciseStepThreshold
        }
        return steps
    }

    mutating func reset() {
        accumulator = 0
        lastEventTime = 0
    }
}

/// 铺满状态栏按钮的轻量交互视图：直接响应左/中/右键与滚轮调音，非前台激活时也可悬停滚轮。
private final class StatusTrioInteractionView: NSView {
    var onLeftClick: ((NSEvent) -> Void)?
    var onRightClick: (() -> Void)?
    var onMiddleClick: (() -> Void)?
    var onScrollWheel: ((NSEvent) -> Void)?
    var onAppearanceChanged: (() -> Void)?
    var onHighlightChanged: ((Bool) -> Void)?
    var toolTipProvider: (() -> String)?

    private var toolTipTag: NSView.ToolTipTag?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func layout() {
        super.layout()
        refreshToolTipRegion()
    }

    func refreshToolTipRegion() {
        if let toolTipTag {
            removeToolTip(toolTipTag)
            self.toolTipTag = nil
        }
        guard !bounds.isEmpty else { return }
        toolTipTag = addToolTip(bounds, owner: self, userData: nil)
    }

    override func mouseDown(with event: NSEvent) {
        onHighlightChanged?(true)
    }

    override func mouseUp(with event: NSEvent) {
        onHighlightChanged?(false)
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        guard inside else { return }
        if event.modifierFlags.contains(.control) {
            onRightClick?()
        } else {
            onLeftClick?(event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onHighlightChanged?(true)
    }

    override func rightMouseUp(with event: NSEvent) {
        onHighlightChanged?(false)
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        guard inside else { return }
        onRightClick?()
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onHighlightChanged?(true)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        onHighlightChanged?(false)
        guard event.buttonNumber == 2 else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        guard inside else { return }
        onMiddleClick?()
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollWheel?(event)
    }
}

extension StatusTrioInteractionView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        toolTipProvider?() ?? L("状态三合一")
    }
}

/// 独立菜单栏状态项：展示 Wi-Fi + 电量 + 音量三合一紧凑图标，支持左键弹框、滚轮调音量、中键/⌥点击静音与右键快捷菜单。
@MainActor
final class StatusTrioStatusItem: NSObject, NSMenuDelegate {
    private struct RenderKey: Equatable {
        let state: StatusTrioIconState
        let tint: StatusTrioIconTint
        let scale: Int
    }

    private struct ObservedConfig: Equatable {
        let statusTrio: StatusTrioConfig
        let hideMenuBarIcon: Bool
    }

    private let configStore: ConfigStore
    private let activeMenus: ActiveMenuTracker?
    private let openSettings: (SettingsTab?) -> Void

    private var item: NSStatusItem?
    private let interactionView = StatusTrioInteractionView()
    private var popover: StatusTrioPopoverController?
    private var config: StatusTrioConfig
    private var hideAllMenuBarIcons = false
    private var scrollAccumulator = StatusTrioScrollAccumulator()
    private var lastRenderKey: RenderKey?
    private var subscriptions: Set<AnyCancellable> = []
    private var serviceSubscription: AnyCancellable?
    private var screenObserver: NSObjectProtocol?

    init(
        configStore: ConfigStore,
        activeMenus: ActiveMenuTracker? = nil,
        openSettings: @escaping (SettingsTab?) -> Void
    ) {
        self.configStore = configStore
        self.activeMenus = activeMenus
        self.openSettings = openSettings
        self.config = configStore.config.statusTrio
        self.hideAllMenuBarIcons = configStore.config.general.hideMenuBarIcon
        super.init()

        setupInteractionCallbacks()
        bindObservables()
        syncEnabledState()
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let item {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    func releaseIdleMemory() {
        popover?.releaseIdleMemory()
    }

    func closePopover(animated: Bool = false) {
        popover?.close(animated: animated)
    }

    // MARK: - Setup & Observation

    private func setupInteractionCallbacks() {
        interactionView.onLeftClick = { [weak self] event in
            guard let self else { return }
            if event.modifierFlags.contains(.option) {
                Self.toggleOutputMuteWithHUD(config: self.config)
                return
            }
            guard self.config.showsPopoverOnClick,
                  let button = self.item?.button else {
                return
            }
            self.ensurePopover().toggle(relativeTo: button)
        }
        interactionView.onMiddleClick = { [weak self] in
            guard let self else { return }
            Self.toggleOutputMuteWithHUD(config: self.config)
        }
        interactionView.onRightClick = { [weak self] in
            guard let self, let button = self.item?.button else { return }
            self.showContextMenu(from: button)
        }
        interactionView.onScrollWheel = { [weak self] event in
            self?.handleScrollWheel(event)
        }
        interactionView.onAppearanceChanged = { [weak self] in
            self?.renderIconIfNeeded(force: true)
        }
        interactionView.onHighlightChanged = { [weak self] highlighted in
            self?.item?.button?.highlight(highlighted)
        }
        interactionView.toolTipProvider = { [weak self] in
            self?.buildTooltip() ?? L("状态三合一")
        }
    }

    private func bindObservables() {
        configStore.$config
            .map { ObservedConfig(statusTrio: $0.statusTrio, hideMenuBarIcon: $0.general.hideMenuBarIcon) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] observed in
                guard let self else { return }
                self.config = observed.statusTrio
                self.hideAllMenuBarIcons = observed.hideMenuBarIcon
                self.syncEnabledState()
            }
            .store(in: &subscriptions)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.renderIconIfNeeded(force: true)
            }
        }
    }

    private func syncServiceSubscription() {
        if shouldShowStandaloneItem {
            guard serviceSubscription == nil else { return }
            let service = StatusTrioService.shared
            serviceSubscription = Publishers.MergeMany([
                service.$audio.map { _ in () }.eraseToAnyPublisher(),
                service.$network.map { _ in () }.eraseToAnyPublisher(),
                service.$battery.map { _ in () }.eraseToAnyPublisher(),
                service.$hasBattery.map { _ in () }.eraseToAnyPublisher(),
                service.$chargingState.map { _ in () }.eraseToAnyPublisher(),
            ])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.renderIconIfNeeded(force: false)
            }
        } else {
            serviceSubscription = nil
        }
    }

    private var serviceShouldRun: Bool {
        config.enabled && !hideAllMenuBarIcons
    }

    private var shouldShowStandaloneItem: Bool {
        config.isStandaloneVisible && !hideAllMenuBarIcons
    }

    private func syncEnabledState() {
        if serviceShouldRun {
            StatusTrioService.shared.apply(enabled: true)
        } else if StatusTrioService.isInstantiated {
            StatusTrioService.shared.apply(enabled: false)
        }
        syncServiceSubscription()
        if !config.showsPopoverOnClick {
            popover?.close(animated: false)
        }
        if shouldShowStandaloneItem {
            _ = ensureStatusItem()
            renderIconIfNeeded(force: true)
        } else {
            removeStatusItem()
        }
    }

    private func ensureStatusItem() -> NSStatusItem {
        if let item { return item }
        let initialSize = StatusTrioIconRenderer.iconSize(
            style: config.iconStyle,
            size: config.iconSize,
            hasBattery: StatusTrioService.shared.hasBattery
        )
        let created = NSStatusBar.system.statusItem(withLength: ceil(initialSize.width) + 4)
        item = created
        created.menu = nil
        if let button = created.button {
            button.imageScaling = .scaleNone
            button.imagePosition = .imageOnly
            interactionView.frame = button.bounds
            button.addSubview(interactionView)
            interactionView.refreshToolTipRegion()
        }
        lastRenderKey = nil
        return created
    }

    private func removeStatusItem() {
        popover?.close(animated: false)
        scrollAccumulator.reset()
        if let existing = item {
            interactionView.removeFromSuperview()
            NSStatusBar.system.removeStatusItem(existing)
            item = nil
        }
        lastRenderKey = nil
    }

    private func currentTint(for button: NSStatusBarButton) -> StatusTrioIconTint {
        button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .darkMenuBar : .lightMenuBar
    }

    private func renderIconIfNeeded(force: Bool) {
        guard shouldShowStandaloneItem, let item, let button = item.button else { return }
        let iconState = StatusTrioService.shared.iconState(config: config)
        let tint = currentTint(for: button)
        let scale = StatusTrioIconRenderer.backingScale()
        let key = RenderKey(state: iconState, tint: tint, scale: max(1, Int(scale.rounded())))
        if !force, key == lastRenderKey {
            return
        }
        lastRenderKey = key

        let targetSize = StatusTrioIconRenderer.iconSize(
            style: iconState.style,
            size: iconState.size,
            hasBattery: iconState.hasBattery
        )
        let targetLength = ceil(targetSize.width) + 4
        if abs(item.length - targetLength) > 0.5 {
            item.length = targetLength
            interactionView.frame = button.bounds
            interactionView.refreshToolTipRegion()
        }

        if let image = StatusTrioIconRenderer.renderNSImage(state: iconState, tint: tint, scale: scale) {
            image.isTemplate = false
            button.image = image
        }
        syncAccessibility(button: button, iconState: iconState)
    }

    private func syncAccessibility(button: NSStatusBarButton, iconState: StatusTrioIconState) {
        let service = StatusTrioService.shared
        button.setAccessibilityLabel(L("状态三合一"))
        let netText: String = switch iconState.connectionKind {
        case .wifi:
            service.network.ssid ?? L("已连接 Wi-Fi")
        case .ethernet:
            L("已连接以太网")
        case .wifiOff:
            L("Wi-Fi 已关闭")
        case .disconnected:
            L("未连接网络")
        }
        let volText = iconState.isOutputMuted
            ? L("静音")
            : "\(Int((iconState.volume * 100).rounded()))%"
        var parts = [netText, L("音量 %@", volText)]
        if iconState.hasBattery {
            parts.append(L("电量 %ld%%", iconState.batteryPercent))
            if iconState.isLowPowerMode {
                parts.append(L("低电量模式"))
            }
            if iconState.chargingState != .system, ChargingManager.isInstantiated {
                parts.append(ChargingManager.shared.phase.compactStatusText)
            }
        }
        button.setAccessibilityValue(parts.joined(separator: ", "))
    }

    private func buildTooltip() -> String {
        let service = StatusTrioService.shared
        var lines: [String] = [L("状态三合一")]
        let audio = service.audio
        let volPercent = Int((audio.outputVolume * 100).rounded())
        let volLine = audio.isOutputMuted
            ? L("音量：已静音")
            : L("音量：%ld%%", volPercent)
        lines.append(volLine)

        let net = service.network
        let netLine: String = switch net.connectionKind {
        case .wifi:
            if let ssid = net.ssid {
                L("网络：Wi-Fi（%@）", ssid)
            } else {
                L("网络：已连接 Wi-Fi")
            }
        case .ethernet:
            L("网络：以太网")
        case .wifiOff:
            L("网络：Wi-Fi 已关闭")
        case .disconnected:
            L("网络：未连接")
        }
        lines.append(netLine)

        if service.hasBattery, let battery = service.battery {
            var batParts: [String] = [StatusTrioBatteryController.statusSummary(for: battery)]
            if battery.isLowPowerMode {
                batParts.append(L("低电量模式"))
            }
            if service.chargingState != .system, ChargingManager.isInstantiated {
                batParts.append(ChargingManager.shared.phase.compactStatusText)
            }
            lines.append(L("电池：%ld%%（%@）", battery.percent, batParts.joined(separator: " · ")))
        }

        if config.showsPopoverOnClick {
            lines.append(L("左键打开控制面板 · 滚轮调音量 · ⌥左键或中键静音 · 右键菜单"))
        } else {
            lines.append(L("滚轮调音量 · ⌥左键或中键静音 · 右键菜单"))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Interactions

    static func adjustVolumeWithScroll(
        _ event: NSEvent,
        accumulator: inout StatusTrioScrollAccumulator,
        config: StatusTrioConfig
    ) {
        let service = StatusTrioService.shared
        guard config.scrollToAdjustVolume,
              service.audio.canAdjustVolume,
              event.scrollingDeltaY != 0,
              event.momentumPhase.isEmpty else {
            return
        }
        var deltaY = event.scrollingDeltaY
        if event.isDirectionInvertedFromDevice {
            deltaY = -deltaY
        }
        let steps = accumulator.consume(
            deltaY: deltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            timestamp: event.timestamp
        )
        guard steps != 0 else { return }

        let stepFraction = Double(StatusTrioConfig.normalizedVolumeStep(config.volumeScrollStep)) / 100.0
        let updatedVolume = service.audioController.adjustOutputVolume(by: Double(steps) * stepFraction)
        if config.showVolumeHUD {
            let pct = Int((updatedVolume * 100).rounded())
            let muted = service.audio.isOutputMuted || updatedVolume <= 0.001
            let symbol = StatusTrioAudioController.volumeSymbol(volume: updatedVolume, isMuted: muted)
            let label = muted ? L("音量：已静音") : L("音量：%ld%%", pct)
            EnhancementHUD.shared.show(symbol: symbol, text: label, progress: muted ? 0 : updatedVolume, duration: 0.9)
        }
    }

    static func toggleOutputMuteWithHUD(config: StatusTrioConfig) {
        let service = StatusTrioService.shared
        guard service.audioController.toggleOutputMute() else { return }
        if config.showVolumeHUD {
            let audio = service.audio
            let pct = Int((audio.outputVolume * 100).rounded())
            let muted = audio.isOutputMuted
            let symbol = StatusTrioAudioController.volumeSymbol(volume: audio.outputVolume, isMuted: muted)
            let label = muted ? L("音量：已静音") : L("音量：%ld%%", pct)
            EnhancementHUD.shared.show(symbol: symbol, text: label, progress: muted ? 0 : audio.outputVolume, duration: 0.9)
        }
    }

    private func handleScrollWheel(_ event: NSEvent) {
        Self.adjustVolumeWithScroll(event, accumulator: &scrollAccumulator, config: config)
    }

    private func toggleMuteWithHUD() {
        Self.toggleOutputMuteWithHUD(config: config)
    }

    private func ensurePopover() -> StatusTrioPopoverController {
        if let popover { return popover }
        let created = StatusTrioPopoverController(
            configStore: configStore,
            onOpenSettings: openSettings
        )
        popover = created
        return created
    }

    // MARK: - Context Menu

    private func showContextMenu(from button: NSStatusBarButton) {
        let service = StatusTrioService.shared
        popover?.close(animated: true)

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let muteTitle = service.audio.isOutputMuted ? L("取消静音") : L("静音输出")
        let muteSymbol = service.audio.isOutputMuted ? "speaker.wave.2.fill" : "speaker.slash.fill"
        menu.addItem(menuAction(muteTitle, #selector(menuToggleOutputMute), symbol: muteSymbol))

        if service.network.wifiAvailable {
            let wifiTitle = service.network.wifiPowerOn ? L("关闭 Wi-Fi") : L("开启 Wi-Fi")
            let wifiSymbol = service.network.wifiPowerOn ? "wifi.slash" : "wifi"
            menu.addItem(menuAction(wifiTitle, #selector(menuToggleWiFi), symbol: wifiSymbol))
        }

        menu.addItem(menuAction(L("立即刷新状态"), #selector(menuRefreshAll), symbol: "arrow.clockwise"))
        menu.addItem(.separator())

        let sysRoot = NSMenuItem(title: L("打开系统设置"), action: nil, keyEquivalent: "")
        sysRoot.image = NSImage(systemSymbolName: "gearshape.2", accessibilityDescription: nil)
        let sysMenu = NSMenu()
        sysMenu.addItem(menuAction(L("Wi-Fi 设置…"), #selector(menuOpenSystemWiFi), symbol: "wifi"))
        sysMenu.addItem(menuAction(L("蓝牙设置…"), #selector(menuOpenSystemBluetooth), symbol: "dot.radiowaves.left.and.right"))
        sysMenu.addItem(menuAction(L("声音设置…"), #selector(menuOpenSystemSound), symbol: "speaker.wave.2"))
        if service.hasBattery {
            sysMenu.addItem(menuAction(L("电池设置…"), #selector(menuOpenSystemBattery), symbol: "battery.100percent"))
        }
        sysRoot.submenu = sysMenu
        menu.addItem(sysRoot)

        menu.addItem(menuAction(L("状态三合一设置…"), #selector(menuOpenStatusTrioSettings), symbol: "switch.2"))
        menu.addItem(.separator())
        menu.addItem(menuAction(L("隐藏状态三合一图标"), #selector(menuDisableStatusTrio), symbol: "eye.slash"))

        item?.menu = menu
        button.performClick(nil)
        item?.menu = nil
    }

    private func menuAction(_ title: String, _ selector: Selector, symbol: String? = nil) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        entry.target = self
        if let symbol {
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return entry
    }

    func menuWillOpen(_ menu: NSMenu) {
        activeMenus?.noteMenuOpened(menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        item?.menu = nil
        activeMenus?.noteMenuClosed(menu)
    }

    @objc private func menuToggleOutputMute() { toggleMuteWithHUD() }
    @objc private func menuToggleWiFi() { StatusTrioService.shared.networkController.toggleWiFiPower() }
    @objc private func menuRefreshAll() { StatusTrioService.shared.refreshAll(includeBluetooth: true) }
    @objc private func menuOpenSystemWiFi() { StatusTrioNetworkController.openWiFiSystemSettings() }
    @objc private func menuOpenSystemBluetooth() { StatusTrioBluetoothController.openBluetoothSystemSettings() }
    @objc private func menuOpenSystemSound() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func menuOpenSystemBattery() { StatusTrioBatteryController.openBatterySystemSettings() }
    @objc private func menuOpenStatusTrioSettings() { openSettings(.statusTrio) }
    @objc private func menuDisableStatusTrio() { configStore.config.statusTrio.enabled = false }
}
