// SPDX-License-Identifier: MIT

import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
private final class CapturePanel: NSPanel {
    let canvas: CaptureCanvas
    let displayID: CGDirectDisplayID
    let axFrame: CGRect
    var onResignKey: (() -> Void)?
    var onInputEvent: ((NSEvent) -> Void)?

    init(frame: CGRect, displayID: CGDirectDisplayID, axFrame: CGRect, canvas: CaptureCanvas) {
        self.displayID = displayID
        self.axFrame = axFrame
        self.canvas = canvas
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        hasShadow = false
        hidesOnDeactivate = false
        allowsToolTipsWhenApplicationIsInactive = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        contentView = canvas
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown { onInputEvent?(event) }
        return canvas.handleKey(event) || super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        onInputEvent?(event)
        _ = canvas.handleKey(event)
    }

    override func sendEvent(_ event: NSEvent) {
        onInputEvent?(event)
        switch event.type {
        case .keyDown where event.keyCode == KeyCode.tab && !canvas.isEditingText && !canvas.isEditingSize:
            if canvas.handleKey(event) { return }
        case .keyUp: canvas.releaseDirectionKey(event)
        case .flagsChanged: canvas.updateDirectionModifiers(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            canvas.stopDirectionRepeat()
            canvas.restoreSystemCursor()
        default: break
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        canvas.stopDirectionRepeat()
        onResignKey?()
        super.resignKey()
    }
}

/// 记本次运行中最近成功输出的屏幕和选区（最多保留 10 条）。显示器移动后仍使用该屏内的位置。
private struct CaptureRegionMemory: Equatable {
    let display: CGDirectDisplayID
    let screenSize: CGSize
    let pixels: CGSize
    let rect: CGRect
    let polygon: CapturePolygon?

    init(display: CGDirectDisplayID, photo: CaptureImage, selection: CGRect, polygon: CapturePolygon?) {
        self.display = display
        screenSize = photo.size
        pixels = CGSize(width: photo.image.width, height: photo.image.height)
        rect = photo.pixelRect(selection)
        self.polygon = polygon
    }

    func matches(_ id: CGDirectDisplayID, _ photo: CaptureImage) -> Bool {
        display == id && screenSize == photo.size && pixels == CGSize(width: photo.image.width, height: photo.image.height)
    }
}

/// 截图历史回看快照（`,` / `.` 翻回之前的冻结图继续标注、打码、取字或贴图）。
/// 以压缩 PNG 存放在内存中（最多 6 条），避免多张 4K 原始位图常驻占满内存。
@MainActor
private final class CaptureHistorySnapshot {
    let displayID: CGDirectDisplayID
    let screenSize: CGSize
    let selection: CGRect
    let polygon: CapturePolygon?
    let marks: [CaptureMark]
    private var pngData: Data?
    private var fallbackImage: CGImage?
    var estimatedBytes: Int { pngData?.count ?? (fallbackImage.map { $0.bytesPerRow * $0.height } ?? 0) }
    var onEncoded: (() -> Void)?

    init(displayID: CGDirectDisplayID, photo: CaptureImage, selection: CGRect, polygon: CapturePolygon?, marks: [CaptureMark], onEncoded: (() -> Void)? = nil) {
        self.displayID = displayID
        self.screenSize = photo.size
        self.selection = selection
        self.polygon = polygon
        self.marks = marks
        self.onEncoded = onEncoded
        self.fallbackImage = photo.image
        let rawImage = photo.image
        Task { [weak self] in
            let encoded = await Task.detached(priority: .utility) {
                CaptureImage.pngData(rawImage)
            }.value
            guard let self, let encoded else { return }
            self.pngData = encoded
            self.fallbackImage = nil
            self.onEncoded?()
        }
    }

    func decodePhoto() -> CaptureImage? {
        if let fallbackImage {
            return CaptureImage(image: fallbackImage, size: screenSize)
        }
        guard let pngData,
              let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return CaptureImage(image: cg, size: screenSize)
    }
}

/// 一次只保留一组冻结画面；全部屏幕取完才显示选区窗口。取消时不写剪贴板或磁盘。
@MainActor
final class ScreenCaptureController: NSObject {
    private static let colorFormatKey = "captureColorFormat"
    private static let windowsOnlyKey = "captureWindowsOnly"
    private static let sizePresetsKey = "captureSizePresets"
    private static let hideKeyHintsKey = "captureHideKeyHints"
    private static let regionHistoryLimit = 10
    private static let captureHistoryLimit = 6
    private static let captureHistoryMaxBytes = 24 * 1024 * 1024

    private var panels: [CapturePanel] = []
    private var liveSnapshots: [CGDirectDisplayID: (photo: CaptureImage, targets: [CaptureWindowTarget])] = [:]
    private var captureHistory: [CaptureHistorySnapshot] = []
    private var browsingHistoryIndex: Int?
    private var regionHistory: [CaptureRegionMemory] = []
    private var recalledRegionIndex: Int?
    private var session: UUID?
    private var savePanel: NSSavePanel?
    private var isSaving = false
    private var activatedForSave = false
    private var isRecognizingText = false
    private var isScanningBarcode = false
    private var isCuttingOut = false
    private var isTranslatingCapture = false
    private var ocrCancelled: Locked<Bool>?
    private var barcodeCancelled: Locked<Bool>?
    private var cutoutCancelled: Locked<Bool>?
    private var translateCancelled: Locked<Bool>?
    private var previousApp: NSRunningApplication?
    private var notice: NSPanel?
    private var scrolling: ScrollingCapture?
    private var delayedPanel: NSPanel?
    private var delayedLabel: NSTextField?
    private var delayedTimer: Timer?
    private var delayedToken: UUID?
    private var delayedRemaining = 0
    private var delayedLocalMonitor: Any?
    private var delayedGlobalMonitor: Any?
    private weak var keyboardPointerCanvas: CaptureCanvas?
    private let colorDefaults: UserDefaults
    private var colorFormat: CaptureColorFormat
    private var windowsOnly: Bool
    private var sizePresets: [CaptureSizePreset]
    private var hideKeyHints: Bool
    private var keepCaptureHistory = true
    private var shiftDown = false
    private var shiftAlone = false
    private var axProbe: CaptureAXProbe?
    private var probedCells: Set<CaptureAXProbeCell> = []
    private var inFlightAXCell: CaptureAXProbeCell?
    private var axProbePermitted: Bool?
    private let visualQueue = DispatchQueue(label: "PrismKit.CaptureVisualRegions", qos: .userInitiated)
    private var visualCancelled = Locked(false)
    // 同一窗口在不同屏幕的冻结图中可能只占各自的一部分，各屏分别识别。
    private var visualAnalyzedWindows: [CGDirectDisplayID: Set<CGWindowID>] = [:]

    private let captureClipboard: CaptureClipboard
    private var pasteboard: NSPasteboard { captureClipboard.pasteboard }
    private let makeScrollSource: ScrollCaptureSource.Factory
    private let freeze: @MainActor () async throws -> [FrozenScreen]
    private let mouseLocation: @MainActor () -> CGPoint
    private let warpPointer: @MainActor (CGPoint) -> CGError
    private let detectVisualRegions: @Sendable (CaptureImage, CGRect) -> [CGRect]
    private let releaseMenuInput: @MainActor () async -> Bool
    private var pointerEvents = 0
    private var axAnswers = 0
    private var axFailures = 0
    private let defaultSaveDirectory: @MainActor () -> URL?
    var captureConfig: () -> CaptureConfig = { CaptureConfig() }
    var onColorFormatChanged: ((CaptureColorFormat) -> Void)?
    var onWindowsOnlyChanged: ((Bool) -> Void)?
    var onHideKeyHintsChanged: ((Bool) -> Void)?
    var copyAtLogical1x: () -> Bool = { false }
    var beautifierPreset: () -> String = { "macOS" }
    var translationConfig: () -> TranslationConfig = { ConfigStore.shared.config.translation }
    var recordingConfig: () -> RecordingConfig = { RecordingConfig() }
    var onOpenTranslation: ((String, TranslationLanguage?, TranslationResult?) -> Void)?
    var onRecordRegionPicked: ((AreaRecordingRegion) -> Void)?

    private func currentCapabilities() -> CaptureToolCapabilities {
        let cfg = captureConfig()
        return CaptureToolCapabilities(
            pin: cfg.enableScreenPins,
            translate: translationConfig().enabled,
            barcode: cfg.enableBarcodeScan,
            redact: cfg.enableSmartRedaction,
            scroll: cfg.enableScrollingCapture,
            beautify: cfg.enableBeautifier,
            cutout: cfg.enableCutout
        )
    }

    private func isModeEnabled(_ mode: CaptureMode) -> Bool {
        let capCfg = captureConfig()
        switch mode {
        case .record:
            return recordingConfig().enabled
        case .translate:
            return capCfg.enabled && translationConfig().enabled
        case .scroll:
            return capCfg.enabled && capCfg.enableScrollingCapture
        case .barcode:
            return capCfg.enabled && capCfg.enableBarcodeScan
        case .image, .text, .colorPicker, .ruler:
            return capCfg.enabled
        }
    }

    func applyConfig(_ config: CaptureConfig) {
        if colorFormat != config.defaultColorFormat {
            colorFormat = config.defaultColorFormat
            colorDefaults.set(colorFormat.rawValue, forKey: Self.colorFormatKey)
            panels.forEach { $0.canvas.setColorFormat(colorFormat) }
        }
        let targetWindowsOnly = !config.detectUIElements
        if windowsOnly != targetWindowsOnly {
            windowsOnly = targetWindowsOnly
            colorDefaults.set(windowsOnly, forKey: Self.windowsOnlyKey)
            panels.forEach { $0.canvas.setWindowsOnly(windowsOnly, announce: false) }
        }
        let targetHideKeyHints = !config.showKeyHints
        if hideKeyHints != targetHideKeyHints {
            hideKeyHints = targetHideKeyHints
            colorDefaults.set(hideKeyHints, forKey: Self.hideKeyHintsKey)
            panels.forEach { $0.canvas.setKeyHintsPermanentlyHidden(hideKeyHints) }
        }
        keepCaptureHistory = config.keepCaptureHistory
        if !keepCaptureHistory && !captureHistory.isEmpty {
            captureHistory.removeAll()
            browsingHistoryIndex = nil
            panels.forEach { $0.canvas.setHasCaptureHistory(false) }
        }
        let capabilities = currentCapabilities()
        panels.forEach { $0.canvas.capabilities = capabilities }
        if !config.enabled, panels.allSatisfy({ $0.canvas.mode != .record }) {
            cancel()
        }
    }

    init(clipboard: CaptureClipboard = .general,
         makeScrollSource: @escaping ScrollCaptureSource.Factory = ScrollCaptureSource.stream,
         freeze: (@MainActor () async throws -> [FrozenScreen])? = nil,
         mouseLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
         warpPointer: @escaping @MainActor (CGPoint) -> CGError = { CGWarpMouseCursorPosition(ScreenGeometry.axPoint($0)) },
         colorDefaults: UserDefaults = .standard,
         detectVisualRegions: @escaping @Sendable (CaptureImage, CGRect) -> [CGRect] = { CaptureVisualRegions.detect(in: $0, windowLocalRect: $1) },
         releaseMenuInput: @escaping @MainActor () async -> Bool = { false },
         defaultSaveDirectory: @escaping @MainActor () -> URL? = { nil }) {
        self.captureClipboard = clipboard
        self.freeze = freeze ?? {
            let excluded = Self.excludedSurfaceWindowIDs()
            return try await FrozenScreen.captureAll(excludingWindowIDs: excluded)
        }
        self.mouseLocation = mouseLocation
        self.warpPointer = warpPointer
        self.colorDefaults = colorDefaults
        self.detectVisualRegions = detectVisualRegions
        self.releaseMenuInput = releaseMenuInput
        self.defaultSaveDirectory = defaultSaveDirectory
        colorFormat = colorDefaults.string(forKey: Self.colorFormatKey).flatMap(CaptureColorFormat.init(rawValue:)) ?? .hex
        windowsOnly = colorDefaults.bool(forKey: Self.windowsOnlyKey)
        let savedPresets = colorDefaults.string(forKey: Self.sizePresetsKey)
        let parsed = savedPresets.map { CaptureSizePreset.parseList($0) } ?? []
        sizePresets = parsed.isEmpty ? CaptureSizePreset.parseList(CaptureSizePreset.defaultsString) : parsed
        hideKeyHints = colorDefaults.bool(forKey: Self.hideKeyHintsKey)
        self.makeScrollSource = makeScrollSource
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(cancelScreenBoundCapture), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancelScreenBoundCapture), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancelScreenBoundCapture), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    private static func excludedSurfaceWindowIDs() -> Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for pin in ScreenPins.shared.windows where pin.windowNumber > 0 {
            ids.insert(CGWindowID(pin.windowNumber))
        }
        for window in NSApp.windows where window is CapturePanel && window.windowNumber > 0 {
            ids.insert(CGWindowID(window.windowNumber))
        }
        return ids
    }

    func start(_ mode: CaptureMode, fromMenu: Bool = false) {
        guard isModeEnabled(mode) else { return }
        guard session == nil else { return }
        notice?.orderOut(nil)
        notice = nil
        let token = UUID()
        session = token
        pointerEvents = 0
        axAnswers = 0
        axFailures = 0
        let began = ProcessInfo.processInfo.systemUptime
        Log.capture.notice("capture.begin fromMenu=\(fromMenu, privacy: .public) windowsOnly=\(self.windowsOnly, privacy: .public)")
        recalledRegionIndex = nil
        browsingHistoryIndex = nil
        liveSnapshots.removeAll()
        probedCells.removeAll()
        inFlightAXCell = nil
        visualAnalyzedWindows.removeAll()
        axProbePermitted = nil
        visualCancelled = Locked(false)
        previousApp = NSWorkspace.shared.frontmostApplication
        Task {
            do {
                let releasedBeforeFreeze = fromMenu ? await releaseMenuInput() : false
                guard session == token else { return }
                let screens = try await freeze()
                guard session == token else { return }
                let frozen = ProcessInfo.processInfo.systemUptime
                let releasedAfterFreeze = await releaseMenuInput()
                guard session == token else { return }
                let releasedMenu = releasedBeforeFreeze || releasedAfterFreeze
                let canRestore = regionHistory.contains { memory in
                    screens.contains { memory.matches($0.displayID, $0.photo) }
                }
                let cursorScale = (mode == .image || mode == .colorPicker)
                    ? CaptureCursorImage.magnification(in: UserDefaults(suiteName: "com.apple.universalaccess"))
                    : 1
                for screen in screens { addPanel(for: screen, mode: mode, canRestore: canRestore, keyboardCursorScale: cursorScale) }
                showPanels()
                let freezeMs = Int((frozen - began) * 1000)
                let readyMs = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
                Log.capture.notice("capture.ready displays=\(screens.count, privacy: .public) freezeMs=\(freezeMs, privacy: .public) totalMs=\(readyMs, privacy: .public) releasedMenu=\(releasedMenu, privacy: .public)")
            } catch {
                guard session == token else { return }
                cancel()
                let error = error as NSError
                let denied = error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue
                if denied || !CGPreflightScreenCaptureAccess() {
                    let alert = NSAlert()
                    alert.messageText = L("允许 PrismKit 截取屏幕")
                    alert.informativeText = L("在系统设置的屏幕录制权限中允许 PrismKit，然后重试。如果系统要求重新打开应用，请按提示操作。")
                    alert.addButton(withTitle: L("打开系统设置"))
                    alert.addButton(withTitle: L("取消"))
                    NSApp.activate()
                    if alert.runModal() == .alertFirstButtonReturn { Permissions.openScreenCaptureSettings() }
                } else {
                    showMessage(L("无法截取屏幕"), detail: error.localizedDescription)
                }
            }
        }
    }

    private func addPanel(for screen: FrozenScreen, mode: CaptureMode, canRestore: Bool, keyboardCursorScale: CGFloat) {
        let canvas = CaptureCanvas(photo: screen.photo, mode: mode, windowRects: screen.windowRects,
                                   windowTargets: screen.windowTargets, canRestore: canRestore,
                                   keyboardCursorScale: keyboardCursorScale)
        let panel = CapturePanel(frame: screen.frame, displayID: screen.displayID, axFrame: screen.axFrame, canvas: canvas)
        liveSnapshots[screen.displayID] = (screen.photo, screen.windowTargets)
        canvas.capabilities = currentCapabilities()
        canvas.setColorFormat(colorFormat)
        canvas.setWindowsOnly(windowsOnly, announce: false)
        canvas.setSizePresets(sizePresets)
        canvas.setKeyHintsPermanentlyHidden(hideKeyHints)
        canvas.setHasCaptureHistory(keepCaptureHistory && captureHistory.contains { $0.displayID == screen.displayID && $0.screenSize == screen.photo.size })
        canvas.onStepCaptureHistory = { [weak self, weak panel] older in
            guard let self, let panel else { return }
            self.stepCaptureHistory(older: older, from: panel)
        }
        canvas.onSizePresetsChanged = { [weak self] presets in
            guard let self else { return }
            self.sizePresets = presets
            self.colorDefaults.set(CaptureSizePreset.serialize(presets), forKey: Self.sizePresetsKey)
            self.panels.forEach { $0.canvas.setSizePresets(presets) }
        }
        canvas.onKeyHintsHiddenChanged = { [weak self] hidden in
            guard let self else { return }
            self.hideKeyHints = hidden
            self.colorDefaults.set(hidden, forKey: Self.hideKeyHintsKey)
            self.panels.forEach { $0.canvas.setKeyHintsPermanentlyHidden(hidden) }
            self.onHideKeyHintsChanged?(hidden)
        }
        panel.onInputEvent = { [weak self, weak canvas] event in
            if event.type == .mouseMoved || event.type == .leftMouseDragged { self?.pointerEvents += 1 }
            if let canvas { self?.handleColorFormatGesture(event, from: canvas) }
        }
        panel.onResignKey = { [weak self] in
            self?.shiftDown = false
            self?.shiftAlone = false
            self?.keyboardPointerCanvas?.endKeyboardPointer()
        }
        canvas.onChooseAnchorMode = { [weak self, weak panel] in
            guard let self, let panel else { return }
            let target = panel.canvas.selection == nil
                ? self.panel(at: self.mouseLocation()) ?? panel
                : panel
            self.panels.filter { $0 !== target }.forEach { $0.canvas.clearSelection() }
            target.makeKeyAndOrderFront(nil)
            target.canvas.beginAnchors()
        }
        canvas.onRestoreRegion = { [weak self] backward in self?.restoreRegion(backward: backward) }
        canvas.onSelectionChanged = { [weak self] in self?.recalledRegionIndex = nil }
        canvas.onToggleWindowsOnly = { [weak self, weak canvas] in
            if let canvas { self?.toggleWindowsOnly(from: canvas) }
        }
        canvas.onProbeElement = { [weak self, weak panel] target, localPoint in
            guard let self, let panel else { return }
            self.probeElement(target: target, localPoint: localPoint, on: panel)
        }
        canvas.onChooseDisplay = { [weak self, weak panel] in
            self?.panels.filter { $0 !== panel }.forEach { $0.canvas.clearSelection() }
        }
        canvas.onPointerEntered = { [weak self, weak panel] in
            guard let self, let panel, panel.isVisible, !panel.isKeyWindow else { return }
            guard self.panel(at: self.mouseLocation()) === panel else { return }
            guard self.panels.allSatisfy({
                $0.canvas.selection == nil && !$0.canvas.isDragging && !$0.canvas.isPlacingAnchors
            }) else { return }
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(panel.canvas)
        }
        canvas.onCopy = { [weak self, weak canvas] in
            if let canvas { self?.copy(canvas) }
        }
        canvas.onCopyText = { [weak self, weak canvas] in
            if let canvas { self?.copyText(canvas) }
        }
        canvas.onTranslate = { [weak self, weak canvas] in
            if let canvas { self?.translateSelection(canvas) }
        }
        canvas.onBarcode = { [weak self, weak canvas] in
            if let canvas { self?.scanBarcode(canvas) }
        }
        canvas.onBeautify = { [weak self, weak canvas] in
            if let canvas { self?.beautifyAndCopy(canvas) }
        }
        canvas.onCutout = { [weak self, weak canvas] in
            if let canvas { self?.cutoutAndCopy(canvas) }
        }
        canvas.onRecord = { [weak self, weak canvas] in
            if let canvas { self?.startAreaRecording(canvas) }
        }
        canvas.canSampleDisplay = { [weak self, weak canvas] in
            self?.panels.allSatisfy { $0.canvas === canvas || $0.canvas.selection == nil } ?? false
        }
        canvas.onCopyColor = { [weak self] in self?.copyColor() }
        canvas.onNudgePointer = { [weak self, weak panel] dx, dy in
            guard let self, let panel else { return }
            self.nudgePointer(dx: dx, dy: dy, from: panel)
        }
        canvas.onPin = { [weak self, weak canvas] in
            guard let self, let canvas, let selection = canvas.selection, let window = canvas.window,
                  let image = output(canvas), let data = png(image), let picture = PinPicture(cgImage: image, png: data) else { return }
            let frame = window.convertToScreen(canvas.convert(selection, to: nil))
            let region = regionMemory(canvas)
            let snapshot = historySnapshot(canvas)
            cancel()
            if ScreenPins.shared.show(picture, at: frame, pasteboard: pasteboard) != nil {
                rememberRegion(region)
                rememberCaptureHistory(snapshot)
            }
        }
        let display = screen.displayID
        canvas.onScrollCapture = { [weak self, weak canvas] in
            guard let self, let canvas, let selection = canvas.selection, let window = canvas.window,
                  canvas.marks.isEmpty, canvas.polygon == nil else { return }
            let region = ScrollCaptureRegion(display: display, screen: window.frame, photo: canvas.photo, selection: selection)
            let remembered = regionMemory(canvas)
            tearDownPanels()
            let token = session
            let capture = ScrollingCapture(region: region, clipboard: captureClipboard) { [weak self] in
                if self?.session == token { self?.cancel() }
            }
            capture.onExport = { [weak self] in self?.rememberRegion(remembered) }
            scrolling = capture
            capture.start(makeSource: makeScrollSource)
        }
        canvas.onSave = { [weak self, weak canvas] forcePrompt in
            if let canvas { self?.save(canvas, forcePrompt: forcePrompt) }
        }
        canvas.onCancel = { [weak self] in self?.cancel() }
        panels.append(panel)
    }

    private func toggleWindowsOnly(from activeCanvas: CaptureCanvas) {
        windowsOnly.toggle()
        colorDefaults.set(windowsOnly, forKey: Self.windowsOnlyKey)
        for panel in panels {
            panel.canvas.setWindowsOnly(windowsOnly, announce: panel.canvas === activeCanvas)
        }
        onWindowsOnlyChanged?(windowsOnly)
    }

    private func scheduleVisualAnalysis(for target: CaptureWindowTarget, on panel: CapturePanel) {
        let displayID = panel.displayID
        guard !windowsOnly, target.windowID != 0,
              let token = session,
              visualAnalyzedWindows[displayID, default: []].insert(target.windowID).inserted else { return }
        let photo = panel.canvas.photo
        let windowID = target.windowID
        let localRect = target.localRect
        let detect = detectVisualRegions
        let cancelled = visualCancelled
        visualQueue.async { [weak self] in
            guard !cancelled.get() else { return }
            let regions = detect(photo, localRect)
            guard !regions.isEmpty, !cancelled.get() else { return }
            DispatchQueue.main.async {
                guard let self, self.session == token, !self.panels.isEmpty,
                      let targetPanel = self.panels.first(where: { $0.displayID == displayID }) else { return }
                targetPanel.canvas.addDiscoveredControls(regions, for: windowID)
            }
        }
    }

    private func prewarmVisualRegions(on panel: CapturePanel) {
        guard !windowsOnly, panel.canvas.mode != .colorPicker, panel.canvas.mode != .ruler else { return }
        let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
        if let frontWindow = panel.canvas.windowTargets.first(where: { $0.layer == normalLevel }) {
            scheduleVisualAnalysis(for: frontWindow, on: panel)
        }
    }

    private func probeElement(target: CaptureWindowTarget, localPoint: CGPoint, on panel: CapturePanel) {
        guard !windowsOnly else { return }

        // 引擎 1：基于冻结像素的一次性窗口视觉分区与闭合框检测（覆盖 Electron / Chrome / 微信 / Flutter / 本进程及所有窗口）。
        scheduleVisualAnalysis(for: target, on: panel)

        // 引擎 2：原生窗口按需 AX 指针探测（与视觉分区互补，提供精确按钮/列表/图标边界）。
        guard target.supportsAXProbe else { return }
        if axProbePermitted == nil { axProbePermitted = Permissions.accessibility }
        guard axProbePermitted == true else { return }
        let axPoint = CaptureWindowSnapshot.axPoint(for: localPoint, in: panel.axFrame)
        let cell = CaptureAXProbeCell(windowID: target.windowID, cellX: Int(floor(axPoint.x / 6)), cellY: Int(floor(axPoint.y / 6)))
        guard !probedCells.contains(cell), inFlightAXCell != cell else { return }
        inFlightAXCell = cell
        if axProbe == nil {
            axProbe = CaptureAXProbe { [weak self] answer in
                self?.handleAXProbeAnswer(answer)
            }
        }
        axProbe?.ask(CaptureAXProbe.Request(
            displayID: panel.displayID,
            screenAXFrame: panel.axFrame,
            target: target,
            axPoint: axPoint,
            cell: cell
        ))
    }

    private func handleAXProbeAnswer(_ answer: CaptureAXProbe.Answer) {
        guard session != nil, !panels.isEmpty else { return }
        axAnswers += 1
        if !answer.completed { axFailures += 1 }
        // 仅在某格实际完成探测后标记已探，避免被合并跳过的中间格永久失效。
        if inFlightAXCell == answer.cell { inFlightAXCell = nil }
        guard answer.completed else { return }
        probedCells.insert(answer.cell)
        guard !answer.localControls.isEmpty else { return }
        guard let panel = panels.first(where: { $0.displayID == answer.displayID }) else { return }
        panel.canvas.addDiscoveredControls(answer.localControls, for: answer.windowID)
    }

    private func stopAXProbe() {
        axProbe?.stop()
        axProbe = nil
        probedCells.removeAll()
        inFlightAXCell = nil
        visualAnalyzedWindows.removeAll()
    }

    private func historySnapshot(_ canvas: CaptureCanvas) -> CaptureHistorySnapshot? {
        guard browsingHistoryIndex == nil,
              let panel = canvas.window as? CapturePanel,
              let selection = canvas.selection else { return nil }
        return CaptureHistorySnapshot(
            displayID: panel.displayID,
            photo: canvas.photo,
            selection: selection,
            polygon: canvas.polygon,
            marks: canvas.marks,
            onEncoded: { [weak self] in self?.trimCaptureHistory() }
        )
    }

    private func rememberCaptureHistory(_ snapshot: CaptureHistorySnapshot?) {
        guard keepCaptureHistory, let snapshot else { return }
        captureHistory.insert(snapshot, at: 0)
        trimCaptureHistory()
    }

    private func trimCaptureHistory() {
        if captureHistory.count > Self.captureHistoryLimit {
            captureHistory.removeLast(captureHistory.count - Self.captureHistoryLimit)
        }
        while captureHistory.count > 1,
              captureHistory.reduce(0, { $0 + $1.estimatedBytes }) > Self.captureHistoryMaxBytes {
            captureHistory.removeLast()
        }
    }

    private func stepCaptureHistory(older: Bool, from sourcePanel: CapturePanel) {
        let matching: [(snapshot: CaptureHistorySnapshot, panel: CapturePanel)] = captureHistory.compactMap { entry in
            guard let target = panels.first(where: { $0.displayID == entry.displayID && $0.canvas.bounds.size == entry.screenSize }) else {
                return nil
            }
            return (entry, target)
        }
        guard !matching.isEmpty else {
            sourcePanel.canvas.showNotice(L("暂无历史截图"))
            return
        }
        let nextIndex: Int?
        if let current = browsingHistoryIndex {
            if older {
                if current + 1 >= matching.count {
                    sourcePanel.canvas.showNotice(L("已是最早的历史截图（%ld/%ld）", matching.count, matching.count))
                    return
                }
                nextIndex = current + 1
            } else {
                nextIndex = current > 0 ? current - 1 : nil
            }
        } else {
            guard older else { return }
            nextIndex = 0
        }

        if let nextIndex {
            let chosen = matching[nextIndex]
            guard let decoded = chosen.snapshot.decodePhoto() else { return }
            browsingHistoryIndex = nextIndex
            for panel in panels where panel !== chosen.panel {
                restoreLiveSnapshot(on: panel, showNotice: false)
                panel.canvas.clearSelection()
            }
            chosen.panel.canvas.replaceSnapshot(
                photo: decoded,
                windowTargets: [],
                selection: chosen.snapshot.selection,
                polygon: chosen.snapshot.polygon,
                marks: chosen.snapshot.marks,
                noticeText: L("历史截图 %ld/%ld · , / . 翻看", nextIndex + 1, matching.count)
            )
            chosen.panel.makeKeyAndOrderFront(nil)
            chosen.panel.makeFirstResponder(chosen.panel.canvas)
        } else {
            browsingHistoryIndex = nil
            for panel in panels {
                restoreLiveSnapshot(on: panel, showNotice: panel === sourcePanel)
            }
        }
    }

    private func restoreLiveSnapshot(on panel: CapturePanel, showNotice: Bool) {
        guard let live = liveSnapshots[panel.displayID] else { return }
        if panel.canvas.photo.image !== live.photo.image || showNotice {
            panel.canvas.replaceSnapshot(
                photo: live.photo,
                windowTargets: live.targets,
                selection: nil,
                polygon: nil,
                marks: [],
                noticeText: showNotice ? L("已回到当前画面") : nil
            )
        }
    }

    private func regionMemory(_ canvas: CaptureCanvas) -> CaptureRegionMemory? {
        guard let panel = canvas.window as? CapturePanel, let selection = canvas.selection else { return nil }
        return CaptureRegionMemory(display: panel.displayID, photo: canvas.photo, selection: selection, polygon: canvas.polygon)
    }

    private func rememberRegion(_ memory: CaptureRegionMemory?) {
        guard let memory else { return }
        regionHistory.removeAll { $0 == memory }
        regionHistory.insert(memory, at: 0)
        if regionHistory.count > Self.regionHistoryLimit {
            regionHistory.removeLast(regionHistory.count - Self.regionHistoryLimit)
        }
    }

    private func restoreRegion(backward: Bool) {
        guard panels.allSatisfy({ $0.canvas.marks.isEmpty && !$0.canvas.isEditingText }) else { return }
        let matching: [(memory: CaptureRegionMemory, panel: CapturePanel)] = regionHistory.compactMap { memory in
            guard let target = panels.first(where: { memory.matches($0.displayID, $0.canvas.photo) }) else { return nil }
            return (memory, target)
        }
        guard !matching.isEmpty else { return }
        let count = matching.count
        let nextIndex: Int
        if let current = recalledRegionIndex, current < count {
            nextIndex = (current + (backward ? -1 : 1) + count) % count
        } else {
            nextIndex = backward ? count - 1 : 0
        }
        recalledRegionIndex = nextIndex
        let chosen = matching[nextIndex]
        let target = chosen.panel
        for panel in panels where panel !== target { panel.canvas.clearSelection() }
        target.canvas.restoreRegion(target.canvas.photo.pointRect(chosen.memory.rect), polygon: chosen.memory.polygon)
        if count > 1 {
            target.canvas.showNotice(L("最近选区 %ld/%ld · R / ⇧R", nextIndex + 1, count))
        }
        target.canvas.hover(at: target.convertPoint(fromScreen: mouseLocation()))
        target.makeKeyAndOrderFront(nil)
        target.makeFirstResponder(target.canvas)
    }

    private func showPanels(focusing preferred: CaptureCanvas? = nil) {
        let mouse = mouseLocation()
        FrontAppTracker.shared.captureActive.set(true)
        for panel in panels { panel.orderFrontRegardless() }
        let panel = panels.first { $0.canvas === preferred } ?? panel(at: mouse) ?? panels.first
        if let panel {
            panel.canvas.hover(at: panel.convertPoint(fromScreen: mouse))
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(panel.canvas)
            prewarmVisualRegions(on: panel)
            for other in panels where other !== panel { prewarmVisualRegions(on: other) }
        }
    }

    private func hidePanels() {
        if panels.contains(where: \.isVisible) {
            let changes = panels.reduce(0) { $0 + $1.canvas.hoverChanges }
            Log.capture.notice("capture.hide pointerEvents=\(self.pointerEvents, privacy: .public) hoverChanges=\(changes, privacy: .public) axAnswers=\(self.axAnswers, privacy: .public) axFailures=\(self.axFailures, privacy: .public)")
        }
        FrontAppTracker.shared.captureActive.set(false)
        shiftDown = false
        shiftAlone = false
        stopAXProbe()
        keyboardPointerCanvas?.endKeyboardPointer()
        keyboardPointerCanvas = nil
        for panel in panels {
            panel.canvas.stopDirectionRepeat()
            panel.orderOut(nil)
        }
    }

    private func tearDownPanels() {
        let hadPanels = !panels.isEmpty
        hidePanels()
        for panel in panels {
            panel.onResignKey = nil
            panel.onInputEvent = nil
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
        if hadPanels {
            MemoryReclaimer.scheduleRelief()
        }
    }

    func releaseIdleMemory() {
        guard session == nil else {
            captureClipboard.refreshIfNeeded()
            return
        }
        captureHistory.removeAll()
        CaptureMark.clearCaches()
        captureClipboard.refreshIfNeeded()
    }

    func finishScrolling() { scrolling?.requestFinish() }
    func cancelScrolling() {
        if scrolling != nil { cancel() }
    }

    /// 屏幕参数变化、切换桌面或休眠时，只取消依赖当前冻结屏幕或实时取帧的阶段；
    /// 保存对话框、异步写盘阶段、已完成的长截图预览/标注窗口、以及后台文字识别不受影响。
    @objc private func cancelScreenBoundCapture() {
        guard session != nil else { return }
        if savePanel != nil || isSaving || isRecognizingText || isScanningBarcode || isCuttingOut || isTranslatingCapture { return }
        if let scrolling {
            if scrolling.isSampling { cancel() }
            return
        }
        cancel()
    }

    func startDelayed(_ mode: CaptureMode, seconds: Int) {
        guard isModeEnabled(mode) else { return }
        guard session == nil else { return }
        cancelDelayedCountdown()
        guard seconds > 0 else {
            start(mode)
            return
        }
        let token = UUID()
        delayedToken = token
        delayedRemaining = seconds

        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation()) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let label = NSTextField(labelWithString: L("%ld 秒后开始截图 · Esc 取消", delayedRemaining))
        label.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .medium)
        label.textColor = .labelColor
        label.sizeToFit()

        let cancelButton = NSButton(title: L("取消"), target: self, action: #selector(cancelDelayedFromButton))
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        cancelButton.sizeToFit()

        let paddingX: CGFloat = 14
        let gap: CGFloat = 10
        let height = max(36, max(label.frame.height, cancelButton.frame.height) + 14)
        let width = paddingX * 2 + label.frame.width + gap + cancelButton.frame.width
        let frame = CGRect(
            x: visible.maxX - width - 20,
            y: visible.maxY - height - 20,
            width: width,
            height: height
        ).integral

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear

        let card = NSVisualEffectView(frame: CGRect(origin: .zero, size: frame.size))
        card.material = .popover
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        label.setFrameOrigin(CGPoint(x: paddingX, y: floor((height - label.frame.height) / 2)))
        cancelButton.setFrameOrigin(CGPoint(x: paddingX + label.frame.width + gap, y: floor((height - cancelButton.frame.height) / 2)))
        card.addSubview(label)
        card.addSubview(cancelButton)
        panel.contentView = card

        delayedPanel = panel
        delayedLabel = label
        panel.orderFrontRegardless()

        delayedLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.delayedToken == token else { return event }
            if event.keyCode == KeyCode.escape {
                self.cancelDelayedCountdown()
                return nil
            }
            return event
        }
        delayedGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.delayedToken == token else { return }
                if event.keyCode == KeyCode.escape {
                    self.cancelDelayedCountdown()
                }
            }
        }

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.delayedToken == token else { return }
                self.delayedRemaining -= 1
                if self.delayedRemaining <= 0 {
                    self.cancelDelayedCountdown()
                    self.start(mode)
                } else {
                    self.delayedLabel?.stringValue = L("%ld 秒后开始截图 · Esc 取消", self.delayedRemaining)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        delayedTimer = timer
    }

    @objc private func cancelDelayedFromButton() {
        cancelDelayedCountdown()
    }

    private func cancelDelayedCountdown() {
        delayedToken = nil
        delayedTimer?.invalidate()
        delayedTimer = nil
        if let monitor = delayedLocalMonitor {
            NSEvent.removeMonitor(monitor)
            delayedLocalMonitor = nil
        }
        if let monitor = delayedGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            delayedGlobalMonitor = nil
        }
        delayedPanel?.orderOut(nil)
        delayedPanel = nil
        delayedLabel = nil
    }

    @objc func cancel() {
        cancelDelayedCountdown()
        guard session != nil else { return }
        visualCancelled.set(true)
        session = nil
        recalledRegionIndex = nil
        browsingHistoryIndex = nil
        liveSnapshots.removeAll()
        isSaving = false
        isRecognizingText = false
        isScanningBarcode = false
        isCuttingOut = false
        isTranslatingCapture = false
        ocrCancelled?.set(true)
        ocrCancelled = nil
        barcodeCancelled?.set(true)
        barcodeCancelled = nil
        cutoutCancelled?.set(true)
        cutoutCancelled = nil
        translateCancelled?.set(true)
        translateCancelled = nil
        let shouldRestoreFocus = activatedForSave
        activatedForSave = false
        scrolling?.close()
        scrolling = nil
        savePanel?.cancel(nil)
        savePanel = nil
        tearDownPanels()
        CaptureMark.clearCaches()
        if shouldRestoreFocus { restoreFocusAfterSave() }
        previousApp = nil
    }

    private func output(_ canvas: CaptureCanvas) -> CGImage? {
        guard let selection = canvas.selection else { return nil }
        let image = canvas.photo.render(selection, marks: canvas.marks, polygon: canvas.polygon)
        if image == nil { toast(L("无法生成图片，请重新选择区域。")) }
        return image
    }

    private func copy(_ canvas: CaptureCanvas) {
        if canvas.mode == .text {
            copyText(canvas)
            return
        }
        if canvas.mode == .translate {
            translateSelection(canvas)
            return
        }
        guard let image = output(canvas), session != nil else { return }
        let scale = max(1, CGFloat(canvas.photo.image.width) / max(1, canvas.photo.size.width))
        let exported = (copyAtLogical1x() ? CaptureImage.downscaledToLogical1x(image, scale: scale) : nil) ?? image
        let remembered = regionMemory(canvas)
        let snapshot = historySnapshot(canvas)
        tearDownPanels()
        cancel()
        guard let data = png(exported) else { toast(L("无法生成图片，请重新选择区域。")); return }
        if captureClipboard.copy(data) {
            rememberRegion(remembered)
            rememberCaptureHistory(snapshot)
        } else {
            toast(L("未能写入剪贴板"))
        }
    }

    private func scanBarcode(_ canvas: CaptureCanvas) {
        guard let image = output(canvas), let token = session else { return }
        let count = pasteboard.changeCount
        let cancelled = Locked(false)
        barcodeCancelled?.set(true)
        barcodeCancelled = cancelled
        tearDownPanels()
        isScanningBarcode = true
        toast(L("正在识别二维码…"))
        Task {
            let barcodes = await Task.detached(priority: .userInitiated) {
                CaptureBarcode.recognize(in: image, isCancelled: { cancelled.get() })
            }.value
            guard session == token, !cancelled.get() else { return }
            cancel()
            guard !barcodes.isEmpty else {
                toast(L("未识别到二维码或条形码"))
                return
            }
            guard pasteboard.changeCount == count else {
                toast(L("剪贴板已更改，请重试"))
                return
            }
            let payload = barcodes.count == 1
                ? barcodes[0].payload
                : barcodes.map(\.payload).joined(separator: "\n")
            let item = NSPasteboardItem()
            item.setString(payload, forType: .string)
            guard write(item) else { return }
            if barcodes.count == 1, barcodes[0].isWebURL,
               let url = URL(string: barcodes[0].payload.trimmingCharacters(in: .whitespacesAndNewlines)) {
                notice?.orderOut(nil)
                notice = nil
                CaptureBarcodeURLToast.show(url: url, payload: barcodes[0].payload)
            } else {
                let singleLine = payload.replacingOccurrences(of: "\n", with: " ")
                let clipped = singleLine.count > 48 ? String(singleLine.prefix(48)) + "…" : singleLine
                toast(L("已复制识别内容：%@", clipped))
            }
        }
    }

    private func beautifyAndCopy(_ canvas: CaptureCanvas) {
        guard let image = output(canvas), session != nil else { return }
        let preset = CaptureBeautifierPreset(rawValue: beautifierPreset()) ?? .macOS
        let scale = max(1, CGFloat(canvas.photo.image.width) / max(1, canvas.photo.size.width))
        let use1x = copyAtLogical1x()
        let remembered = regionMemory(canvas)
        let snapshot = historySnapshot(canvas)
        tearDownPanels()
        cancel()
        toast(L("正在美化截图…"))
        Task {
            let data: Data? = await Task.detached(priority: .userInitiated) {
                guard let rendered = CaptureBeautifier.render(image, preset: preset) else { return nil }
                let exported = (use1x ? CaptureImage.downscaledToLogical1x(rendered, scale: scale) : nil) ?? rendered
                return CaptureImage.pngData(exported)
            }.value
            guard let data else {
                toast(L("无法生成图片，请重新选择区域。"))
                return
            }
            if captureClipboard.copy(data) {
                rememberRegion(remembered)
                rememberCaptureHistory(snapshot)
                toast(L("已美化并复制截图"))
            } else {
                toast(L("未能写入剪贴板"))
            }
        }
    }

    private func startAreaRecording(_ canvas: CaptureCanvas) {
        guard let selection = canvas.selection, let panel = canvas.window as? CapturePanel else { return }
        let region = AreaRecordingRegion(display: panel.displayID, screen: panel.frame, photo: canvas.photo, selection: selection)
        let remembered = regionMemory(canvas)
        rememberRegion(remembered)
        cancel()
        if let onRecordRegionPicked {
            onRecordRegionPicked(region)
        } else {
            AreaRecorder.shared.present(region: region, config: recordingConfig())
        }
    }

    private func cutoutAndCopy(_ canvas: CaptureCanvas) {
        guard let image = output(canvas), let token = session else { return }
        let scale = max(1, CGFloat(canvas.photo.image.width) / max(1, canvas.photo.size.width))
        let use1x = copyAtLogical1x()
        let remembered = regionMemory(canvas)
        let snapshot = historySnapshot(canvas)
        let cancelled = Locked(false)
        cutoutCancelled?.set(true)
        cutoutCancelled = cancelled
        tearDownPanels()
        isCuttingOut = true
        toast(L("正在抠图…"))
        Task {
            let data: Data? = await Task.detached(priority: .userInitiated) {
                guard let pngData = CaptureCutout.removeBackgroundPNG(from: image, isCancelled: { cancelled.get() }) else {
                    return nil
                }
                guard use1x, scale > 1.05,
                      let source = CGImageSourceCreateWithData(pngData as CFData, nil),
                      let cutoutCG = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      let scaledCG = CaptureImage.downscaledToLogical1x(cutoutCG, scale: scale),
                      let scaledData = CaptureImage.pngData(scaledCG) else {
                    return pngData
                }
                return scaledData
            }.value
            guard session == token, !cancelled.get() else { return }
            cancel()
            guard let data else {
                toast(L("未检测到可抠出的前景主体"))
                return
            }
            if captureClipboard.copy(data) {
                rememberRegion(remembered)
                rememberCaptureHistory(snapshot)
                toast(L("已抠图并复制透明 PNG"))
            } else {
                toast(L("未能写入剪贴板"))
            }
        }
    }

    private func translateSelection(_ canvas: CaptureCanvas) {
        guard let selection = canvas.selection,
              let window = canvas.window,
              let image = output(canvas),
              let token = session else { return }
        let screenFrame = window.convertToScreen(canvas.convert(selection, to: nil))
        let remembered = regionMemory(canvas)
        let snapshot = historySnapshot(canvas)
        let cfg = translationConfig()
        let cancelled = Locked(false)
        translateCancelled?.set(true)
        translateCancelled = cancelled
        tearDownPanels()
        isTranslatingCapture = true
        toast(L("正在识别并翻译…"))
        Task {
            do {
                let output = try await CaptureTranslationCoordinator.translateImage(
                    image,
                    config: cfg,
                    isCancelled: { cancelled.get() }
                )
                guard session == token, !cancelled.get() else { return }
                cancel()
                rememberRegion(remembered)
                rememberCaptureHistory(snapshot)
                guard let overlayCG = output.overlayImage,
                      let overlayPNG = png(overlayCG),
                      let origPNG = png(image),
                      let overlayPic = PinPicture(cgImage: overlayCG, png: overlayPNG),
                      let origPic = PinPicture(cgImage: image, png: origPNG) else {
                    onOpenTranslation?(output.sourceText, nil, nil)
                    return
                }
                ScreenPins.shared.showTranslated(
                    overlay: overlayPic,
                    original: origPic,
                    sourceText: output.sourceText,
                    translatedText: output.translatedText,
                    at: screenFrame,
                    pasteboard: pasteboard
                )
                toast(L("已生成译文贴图 · 右键可切换原文或打开翻译窗口"))
            } catch is CancellationError {
                return
            } catch let error as CaptureTranslationError {
                guard session == token, !cancelled.get() else { return }
                cancel()
                switch error {
                case .noTextDetected:
                    toast(L("选区里没有识别到文字"))
                case .translationFailed(let sourceText, _):
                    onOpenTranslation?(sourceText, nil, nil)
                }
            } catch {
                guard session == token, !cancelled.get() else { return }
                cancel()
                toast(error.localizedDescription)
            }
        }
    }

    private func copyText(_ canvas: CaptureCanvas) {
        guard let image = output(canvas), let token = session else { return }
        tearDownPanels()
        let count = pasteboard.changeCount
        isRecognizingText = true
        let cancelled = Locked(false)
        ocrCancelled?.set(true)
        ocrCancelled = cancelled
        toast(L("正在识别文字…"))
        Task {
            let text = await Task.detached(priority: .userInitiated) {
                ContentExtractor.recognizeTextInSubprocess(in: image, isCancelled: { cancelled.get() })
            }.value
            guard session == token, !cancelled.get() else { return }
            cancel()
            guard !text.isEmpty else { toast(L("选区里没有识别到文字")); return }
            guard pasteboard.changeCount == count else {
                toast(L("剪贴板已更改，请重新取字")); return
            }
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if write(item) { toast(L("已复制识别的文字")) }
        }
    }

    private func colorUnderPointer() -> (canvas: CaptureCanvas, value: String)? {
        // 键盘焦点可能仍在另一块屏幕，按实际鼠标位置找到冻结图。
        let mouse = mouseLocation()
        guard let panel = panel(at: mouse) else { return nil }
        let canvas = panel.canvas
        let point = canvas.convert(panel.convertPoint(fromScreen: mouse), from: nil)
        return canvas.colorToCopy(at: point).map { (canvas, $0) }
    }

    private func cycleColorFormat() {
        guard colorUnderPointer() != nil else { return }
        colorFormat = colorFormat.next
        colorDefaults.set(colorFormat.rawValue, forKey: Self.colorFormatKey)
        panels.forEach { $0.canvas.setColorFormat(colorFormat) }
        onColorFormatChanged?(colorFormat)
    }

    private func handleColorFormatGesture(_ event: NSEvent, from canvas: CaptureCanvas) {
        switch event.type {
        case .flagsChanged:
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command, .function])
            let isDown = modifiers.contains(.shift)
            let isShift = event.keyCode == KeyCode.shift || event.keyCode == KeyCode.rightShift
            defer { shiftDown = isDown }
            if isShift, !shiftDown, isDown {
                shiftAlone = modifiers == .shift && (canvas.mode == .image || canvas.mode == .colorPicker)
                    && !canvas.isDragging && !canvas.hasHeldDirection && !canvas.isEditingText
            } else {
                let shouldCycle = isShift && shiftDown && !isDown && modifiers.isEmpty && shiftAlone
                shiftAlone = false
                if shouldCycle { cycleColorFormat() }
            }
        case .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel:
            shiftAlone = false
        default: break
        }
    }

    private func copyColor() {
        guard let (canvas, value) = colorUnderPointer() else { return }
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        guard write(item) else { return }
        if canvas.mode != .colorPicker,
           canvas.polygon != nil || canvas.annotations.canUndo || canvas.annotations.canRedo {
            canvas.showColorCopied()
        } else {
            cancel()
            toast(L("已复制色值 %@", value))
        }
    }

    private func nudgePointer(dx: Int, dy: Int, from source: CapturePanel) {
        let mouse = mouseLocation()
        // 按住鼠标时，继续调整拖动开始的那块屏幕。
        let target = source.canvas.isDragging ? source : panel(at: mouse) ?? source
        let canvas = target.canvas
        let point = canvas.effectivePointer(at: canvas.convert(target.convertPoint(fromScreen: mouse), from: nil))
        let moved = canvas.photo.nudgedPointer(point, dx: dx, dy: dy)
        guard moved != point else { return }
        let screenPoint = target.convertPoint(toScreen: canvas.convert(moved, to: nil))
        // Retina 相邻两个像素可能落在同一个系统坐标，避免在这个位置重复移动系统光标。
        let systemPoint = CGPoint(x: floor(screenPoint.x), y: ceil(screenPoint.y))
        if mouse != systemPoint, warpPointer(screenPoint) != .success { return }
        // 系统移动光标不会发鼠标事件。直接更新取色、悬停或拖动终点。
        let systemPosition = canvas.convert(target.convertPoint(fromScreen: mouseLocation()), from: nil)
        if keyboardPointerCanvas !== canvas {
            keyboardPointerCanvas?.endKeyboardPointer()
            keyboardPointerCanvas = canvas
        }
        canvas.nudgePointer(to: moved, systemPosition: systemPosition)
    }

    private func panel(at mouse: CGPoint) -> CapturePanel? {
        // AppKit 换算后，最上面一行像素落在 maxY。
        panels.first { panel in
            let frame = panel.frame
            return mouse.x >= frame.minX && mouse.x < frame.maxX && mouse.y > frame.minY && mouse.y <= frame.maxY
        } ?? panels.first { $0.frame.contains(mouse) }
    }

    /// 由既有 ClipboardWatcher 按记录开关、权限和大小限制入库。
    private func write(_ item: NSPasteboardItem) -> Bool {
        pasteboard.clearContents()
        let ok = pasteboard.writeObjects([item])
        if !ok { toast(L("未能写入剪贴板")) }
        return ok
    }

    private func png(_ image: CGImage) -> Data? {
        CaptureImage.pngData(image)
    }

    private static func uniqueSaveURL(in directory: URL, baseName: String) -> URL {
        let fm = FileManager.default
        let initial = directory.appendingPathComponent("\(baseName).png")
        if !fm.fileExists(atPath: initial.path) { return initial }
        for index in 2 ... 999 {
            let candidate = directory.appendingPathComponent("\(baseName) (\(index)).png")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(6)).png")
    }

    private func save(_ canvas: CaptureCanvas, forcePrompt: Bool = false) {
        guard savePanel == nil, let token = session, let image = output(canvas) else { return }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let baseName = L("截图 %@", date.string(from: Date()))

        if !forcePrompt, let directory = defaultSaveDirectory() {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue {
                let targetURL = Self.uniqueSaveURL(in: directory, baseName: baseName)
                let remembered = regionMemory(canvas)
                let snapshot = historySnapshot(canvas)
                hidePanels()
                isSaving = true
                Task {
                    let error: Error? = await Task.detached(priority: .userInitiated) {
                        do {
                            guard let data = CaptureImage.pngData(image) else { throw CocoaError(.fileWriteUnknown) }
                            try data.write(to: targetURL, options: .atomic)
                            return nil
                        } catch { return error }
                    }.value
                    guard self.session == token else { return }
                    self.isSaving = false
                    if let error {
                        self.showMessage(L("无法保存截图"), detail: error.localizedDescription)
                        self.showPanels(focusing: canvas)
                        return
                    }
                    self.rememberRegion(remembered)
                    self.rememberCaptureHistory(snapshot)
                    self.cancel()
                    self.toast(L("已保存截图 · %@", targetURL.lastPathComponent))
                }
                return
            }
        }

        hidePanels()
        let panel = NSSavePanel()
        savePanel = panel
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(baseName).png"
        activatedForSave = true
        NSApp.activate()
        let snapshot = historySnapshot(canvas)
        panel.begin { [weak self, weak canvas] response in
            guard let self, session == token, let canvas else { return }
            savePanel = nil
            if response == .OK, let url = panel.url {
                let remembered = regionMemory(canvas)
                isSaving = true
                Task {
                    let error: Error? = await Task.detached(priority: .userInitiated) {
                        do {
                            guard let data = CaptureImage.pngData(image) else { throw CocoaError(.fileWriteUnknown) }
                            try data.write(to: url, options: .atomic)
                            return nil
                        } catch { return error }
                    }.value
                    guard self.session == token else { return }
                    self.isSaving = false
                    if let error {
                        self.showMessage(L("无法保存截图"), detail: error.localizedDescription)
                        self.showPanels(focusing: canvas)
                        return
                    }
                    self.rememberRegion(remembered)
                    self.rememberCaptureHistory(snapshot)
                    self.cancel()
                }
                return
            }
            // 取消保存回到选区时不要先激活原前台应用，以免异步切走焦点令选区快捷键失效；
            // 焦点会在本次截图结束时由 cancel() 统一还回。
            showPanels(focusing: canvas)
        }
    }

    /// 非激活式选区面板不改变前台程序；只有系统保存对话框需要把焦点交回去。
    private func restoreFocusAfterSave() {
        if NSApp.isActive, let previousApp, previousApp != .current { previousApp.activate(options: []) }
    }

    private func showMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate()
        alert.runModal()
    }

    private func toast(_ message: String) {
        notice?.orderOut(nil)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 28, height: label.frame.height + 18)
        let frame = CGRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 20,
                           width: size.width, height: size.height).integral
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // 选区面板在 .screenSaver 层，选区期间弹出的错误提示必须浮在其上方才可见。
        panel.level = panels.isEmpty ? .popUpMenu : NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let card = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        card.material = .popover
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 9
        label.setFrameOrigin(CGPoint(x: 14, y: 9))
        card.addSubview(label)
        panel.contentView = card
        notice = panel
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak panel] in
            if self?.notice === panel { panel?.orderOut(nil); self?.notice = nil }
        }
    }
}

@MainActor
final class CaptureBarcodeURLToast: NSObject {
    private static var activePanel: NSPanel?
    private static var activeTarget: CaptureBarcodeURLToast?
    private let url: URL

    private init(url: URL) {
        self.url = url
    }

    static func show(url: URL, payload: String) {
        activePanel?.orderOut(nil)
        activePanel = nil
        activeTarget = nil
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }

        let target = CaptureBarcodeURLToast(url: url)
        activeTarget = target

        let clipped = payload.count > 44 ? String(payload.prefix(44)) + "…" : payload
        let label = NSTextField(labelWithString: L("已复制链接：%@", clipped))
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.sizeToFit()

        let openButton = NSButton(title: L("打开链接"), target: target, action: #selector(openURL))
        openButton.bezelStyle = .rounded
        openButton.controlSize = .small
        openButton.sizeToFit()

        let closeButton = NSButton(title: "✕", target: target, action: #selector(dismiss))
        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.font = .systemFont(ofSize: 12, weight: .semibold)
        closeButton.sizeToFit()

        let padX: CGFloat = 14
        let gap: CGFloat = 10
        let height = max(38, max(label.frame.height, openButton.frame.height) + 14)
        let width = min(620, padX * 2 + label.frame.width + gap + openButton.frame.width + 6 + closeButton.frame.width)
        let frame = CGRect(
            x: screen.visibleFrame.midX - width / 2,
            y: screen.visibleFrame.maxY - height - 20,
            width: width,
            height: height
        ).integral

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear

        let card = NSVisualEffectView(frame: CGRect(origin: .zero, size: frame.size))
        card.material = .popover
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        let labelW = max(60, width - padX * 2 - gap - openButton.frame.width - 6 - closeButton.frame.width)
        label.frame = CGRect(x: padX, y: floor((height - label.frame.height) / 2), width: labelW, height: label.frame.height)
        openButton.setFrameOrigin(CGPoint(x: label.frame.maxX + gap, y: floor((height - openButton.frame.height) / 2)))
        closeButton.setFrameOrigin(CGPoint(x: openButton.frame.maxX + 6, y: floor((height - closeButton.frame.height) / 2)))
        card.addSubview(label)
        card.addSubview(openButton)
        card.addSubview(closeButton)
        panel.contentView = card
        activePanel = panel
        panel.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
            if activePanel === panel {
                panel.orderOut(nil)
                activePanel = nil
                activeTarget = nil
            }
        }
    }

    @objc private func openURL() {
        NSWorkspace.shared.open(url)
        dismiss()
    }

    @objc private func dismiss() {
        Self.activePanel?.orderOut(nil)
        Self.activePanel = nil
        Self.activeTarget = nil
    }
}
