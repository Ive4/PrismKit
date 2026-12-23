// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 浅深双态高对比文字色令牌（浅色下保证 >= 4.5:1 对比度）。
enum VoiceContrastColor {
    static func tealText(_ scheme: ColorScheme) -> Color { PrismContrastColor.teal(scheme) }
    static func successText(_ scheme: ColorScheme) -> Color { PrismContrastColor.success(scheme) }
    static func warningText(_ scheme: ColorScheme) -> Color { PrismContrastColor.warning(scheme) }
    static func dangerText(_ scheme: ColorScheme) -> Color { PrismContrastColor.danger(scheme) }
}

@MainActor
final class VoiceHUDViewModel: ObservableObject {
    @Published var state: VoiceSessionState = .idle
    @Published var levels: [CGFloat] = Array(repeating: 0, count: 9)
    @Published var isHovering = false
    @Published var copiedFeedback = false
    @Published var pulseOn = true
    @Published var isPrivacyLocked = false
}

@MainActor
final class VoiceHUDController {
    static let shared = VoiceHUDController()

    private let viewModel = VoiceHUDViewModel()
    private var panel: VoiceHUDPanel?
    private var hostingView: FirstMouseHostingView<VoiceHUDView>?
    private var dismissWork: DispatchWorkItem?
    private var lastAutoDismiss: TimeInterval?
    private var currentCaretRect: NSRect?
    private var pulseTimer: Timer?
    private var lastLevelPushAt: TimeInterval = 0
    private var barBuffer: [CGFloat] = Array(repeating: 0, count: 9)
    private var dragStartOrigin: NSPoint?
    private var pendingResizeScheduled = false

    private static let weights: [CGFloat] = [0.34, 0.56, 0.78, 0.94, 1.00, 0.92, 0.74, 0.52, 0.32]

    private init() {}

    func show(
        state: VoiceSessionState,
        caretRect: NSRect? = nil,
        isPrivacyLocked: Bool = false,
        autoDismissAfter: TimeInterval? = nil
    ) {
        currentCaretRect = caretRect
        viewModel.isPrivacyLocked = isPrivacyLocked
        let p = ensurePanel()
        applyState(state, autoDismissAfter: autoDismissAfter)
        reposition(panel: p, caretRect: caretRect)
        p.alphaValue = 1
        p.orderFrontRegardless()
        scheduleDeferredResize()
        announceStateIfNeeded(state)
    }

    func update(state: VoiceSessionState, autoDismissAfter: TimeInterval? = nil) {
        guard let p = panel else {
            show(state: state, autoDismissAfter: autoDismissAfter)
            return
        }
        let previousKind = stateKind(viewModel.state)
        let previousDraft = extractDraft(viewModel.state)
        applyState(state, autoDismissAfter: autoDismissAfter)
        let newKind = stateKind(state)
        let newDraft = extractDraft(state)
        if newKind != previousKind {
            if previousKind == 1 && newKind == 2 {
                resizePreservingAnchor(panel: p)
            } else {
                reposition(panel: p, caretRect: currentCaretRect)
                announceStateIfNeeded(state)
            }
            scheduleDeferredResize()
        } else if newDraft != previousDraft {
            resizePreservingAnchor(panel: p)
            scheduleDeferredResize()
        } else {
            resizePreservingAnchor(panel: p)
        }
        if !p.isVisible {
            p.alphaValue = 1
            p.orderFrontRegardless()
        }
    }

    func hide() {
        dismissWork?.cancel()
        dismissWork = nil
        lastAutoDismiss = nil
        pendingResizeScheduled = false
        pulseTimer?.invalidate()
        pulseTimer = nil
        viewModel.state = .idle
        viewModel.isHovering = false
        viewModel.copiedFeedback = false
        panel?.orderOut(nil)
    }

    func resetSavedPosition() {
        ConfigStore.shared.config.voiceInput.hudOriginX = nil
        ConfigStore.shared.config.voiceInput.hudOriginY = nil
    }

    nonisolated static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private func applyState(_ state: VoiceSessionState, autoDismissAfter: TimeInterval?) {
        dismissWork?.cancel()
        dismissWork = nil
        lastAutoDismiss = autoDismissAfter
        viewModel.state = state

        if case .recording(_, let level, _, _) = state {
            startPulseTimerIfNeeded()
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastLevelPushAt >= (1.0 / 30.0) {
                lastLevelPushAt = now
                let clamped = CGFloat(min(1, max(0, level)))
                for i in 0 ..< barBuffer.count {
                    let phase = now * 7.2 + Double(i) * 0.85
                    let harmonic = CGFloat(sin(phase) * 0.16 + cos(phase * 0.55) * 0.08 + 0.84)
                    let idleRipple = CGFloat((sin(now * 3.1 + Double(i) * 0.65) + 1) * 0.045)
                    let target = max(idleRipple, clamped * Self.weights[i] * harmonic)
                    // 上升灵敏、回落柔和，波形手感接近原生语音备忘录。
                    let blend: CGFloat = target > barBuffer[i] ? 0.58 : 0.34
                    barBuffer[i] = barBuffer[i] * (1 - blend) + target * blend
                }
                viewModel.levels = barBuffer
            }
        } else {
            pulseTimer?.invalidate()
            pulseTimer = nil
            barBuffer = Array(repeating: 0, count: 9)
            viewModel.levels = barBuffer
        }

        if let delay = autoDismissAfter, !viewModel.isHovering {
            scheduleDismiss(after: delay)
        }
    }

    private func scheduleDismiss(after delay: TimeInterval) {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.viewModel.isHovering else { return }
                self.fadeOutAndHide()
            }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, delay), execute: work)
    }

    private func fadeOutAndHide() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.viewModel.isHovering else { return }
                self.hide()
            }
        })
    }

    private func startPulseTimerIfNeeded() {
        guard pulseTimer == nil else { return }
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 0.85, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.viewModel.pulseOn.toggle()
            }
        }
    }

    private func ensurePanel() -> VoiceHUDPanel {
        if let panel { return panel }
        let p = VoiceHUDPanel()
        let root = VoiceHUDView(
            model: viewModel,
            onCancel: { VoiceInputController.shared.cancelActiveSession() },
            onUndo: { VoiceInputController.shared.undoLastInjection() },
            onCopy: { text in
                VoiceInputController.shared.copyTextOnly(text)
            },
            onCopyKeepOpen: { [weak self] text in
                guard let self else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                VoiceInputController.shared.onNotifyClipboardOwnWrite?()
                self.viewModel.copiedFeedback = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.viewModel.copiedFeedback = false
                }
            },
            onRefocusAndPaste: { VoiceInputController.shared.reactivateOriginalAndPaste() },
            onPasteHere: { VoiceInputController.shared.pasteIntoCurrentWindow() },
            onOpenSettings: { VoiceInputController.shared.onOpenSettings?() },
            onHoverChanged: { [weak self] hovering in
                guard let self else { return }
                self.viewModel.isHovering = hovering
                if hovering {
                    self.dismissWork?.cancel()
                    self.dismissWork = nil
                } else if self.lastAutoDismiss != nil {
                    self.scheduleDismiss(after: 1.2)
                }
            },
            onDragChanged: { [weak self] translation in
                guard let self, let panel = self.panel else { return }
                if self.dragStartOrigin == nil {
                    self.dragStartOrigin = panel.frame.origin
                }
                if let start = self.dragStartOrigin {
                    let next = NSPoint(x: start.x + translation.width, y: start.y - translation.height)
                    panel.setFrameOrigin(next)
                }
            },
            onDragEnded: { [weak self] in
                guard let self, let panel = self.panel else { return }
                self.dragStartOrigin = nil
                let origin = panel.frame.origin
                ConfigStore.shared.config.voiceInput.hudOriginX = Double(origin.x)
                ConfigStore.shared.config.voiceInput.hudOriginY = Double(origin.y)
            },
            onDoubleClickBackground: { [weak self] in
                self?.resetSavedPosition()
                if let self, let panel = self.panel {
                    self.reposition(panel: panel, caretRect: self.currentCaretRect)
                }
            }
        )
        let host = FirstMouseHostingView(rootView: root)
        p.contentView = host
        self.panel = p
        self.hostingView = host
        return p
    }

    private func preferredSize(for state: VoiceSessionState) -> NSSize {
        hostingView?.layoutSubtreeIfNeeded()
        let hostSize = hostingView?.fittingSize ?? NSSize(width: 184, height: 62)
        let maxWidth: CGFloat
        switch state {
        case .focusMismatch:
            maxWidth = 500
        case .error:
            maxWidth = 420
        default:
            maxWidth = 388
        }
        let width = min(maxWidth, max(148, ceil(hostSize.width)))
        let height = min(184, max(58, ceil(hostSize.height)))
        return NSSize(width: width, height: height)
    }

    private func reposition(panel: VoiceHUDPanel, caretRect: NSRect?) {
        let size = preferredSize(for: viewModel.state)
        let cfg = ConfigStore.shared.config.voiceInput
        let margin: CGFloat = 10

        if let savedX = cfg.hudOriginX, let savedY = cfg.hudOriginY {
            let pt = NSPoint(x: savedX, y: savedY)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(pt) }) {
                let visible = screen.visibleFrame
                let clampedX = min(max(pt.x, visible.minX + margin), max(visible.minX + margin, visible.maxX - size.width - margin))
                let clampedY = min(max(pt.y, visible.minY + margin), max(visible.minY + margin, visible.maxY - size.height - margin))
                panel.setFrame(NSRect(x: clampedX.rounded(), y: clampedY.rounded(), width: size.width, height: size.height), display: true)
                return
            }
        }

        let screen: NSScreen?
        let rawX: CGFloat
        let rawY: CGFloat
        if let caret = caretRect {
            screen = WindowPlacement.pointerScreen(at: caret.origin) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            rawX = caret.minX - VoiceHUDView.shadowPaddingH
            let below = caret.minY - 6 - size.height + VoiceHUDView.shadowPaddingV
            rawY = below >= visible.minY + margin ? below : (caret.maxY + 6 - VoiceHUDView.shadowPaddingV)
        } else {
            let mouse = NSEvent.mouseLocation
            screen = WindowPlacement.pointerScreen(at: mouse) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            rawX = mouse.x + 12 - VoiceHUDView.shadowPaddingH
            let below = mouse.y - 16 - size.height + VoiceHUDView.shadowPaddingV
            rawY = below >= visible.minY + margin ? below : (mouse.y + 14 - VoiceHUDView.shadowPaddingV)
        }

        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(rawX, visible.minX + margin), max(visible.minX + margin, visible.maxX - size.width - margin))
        let y = min(max(rawY, visible.minY + margin), max(visible.minY + margin, visible.maxY - size.height - margin))
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
    }

    private func resizePreservingAnchor(panel: VoiceHUDPanel) {
        let size = preferredSize(for: viewModel.state)
        let old = panel.frame
        if abs(old.width - size.width) < 1 && abs(old.height - size.height) < 1 { return }
        let screen = WindowPlacement.pointerScreen(at: old.origin) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10
        let topAnchor = old.maxY
        let x = min(max(old.minX, visible.minX + margin), max(visible.minX + margin, visible.maxX - size.width - margin))
        let y = min(max(topAnchor - size.height, visible.minY + margin), max(visible.minY + margin, visible.maxY - size.height - margin))
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
    }

    private func scheduleDeferredResize() {
        guard !pendingResizeScheduled else { return }
        pendingResizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingResizeScheduled = false
            guard let p = self.panel, p.isVisible else { return }
            self.resizePreservingAnchor(panel: p)
        }
    }

    private func extractDraft(_ state: VoiceSessionState) -> VoiceLiveDraft {
        switch state {
        case .recording(_, _, _, let draft): draft
        case .transcribing(_, let draft, _): draft
        default: .empty
        }
    }

    private func stateKind(_ state: VoiceSessionState) -> Int {
        switch state {
        case .idle: 0
        case .recording: 1
        case .transcribing: 2
        case .completed: 3
        case .focusMismatch: 4
        case .error: 5
        }
    }

    private func announceStateIfNeeded(_ state: VoiceSessionState) {
        guard let panel else { return }
        let message: String?
        switch state {
        case .recording: message = L("开始录音")
        case .completed: message = L("已上屏")
        case .focusMismatch(let app, _): message = L("原窗口已切换（%@）", app)
        case .error(let msg, _): message = msg
        case .idle, .transcribing: message = nil
        }
        guard let message else { return }
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )
    }
}

private final class VoiceHUDPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 184, height: 62),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct VoiceHUDView: View {
    static let shadowPaddingH: CGFloat = 14
    static let shadowPaddingV: CGFloat = 12

    @ObservedObject var model: VoiceHUDViewModel
    let onCancel: () -> Void
    let onUndo: () -> Void
    let onCopy: (String) -> Void
    let onCopyKeepOpen: (String) -> Void
    let onRefocusAndPaste: () -> Void
    let onPasteHere: () -> Void
    let onOpenSettings: () -> Void
    let onHoverChanged: (Bool) -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void
    let onDoubleClickBackground: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var draftValue: VoiceLiveDraft? {
        switch model.state {
        case .recording(_, _, _, let draft) where !draft.isEmpty:
            return draft
        case .transcribing(_, let draft, _) where !draft.isEmpty:
            return draft
        default:
            return nil
        }
    }

    private var attributedDraft: AttributedString {
        guard let draft = draftValue else { return AttributedString() }
        var result = AttributedString()
        let hasCommitted = !draft.committed.isEmpty
        let hasVolatile = !draft.volatile.isEmpty
        if hasCommitted {
            var committedAttr = AttributedString(draft.committed)
            committedAttr.foregroundColor = .primary
            result.append(committedAttr)
        }
        if hasVolatile {
            var prefix = ""
            if hasCommitted,
               let last = draft.committed.unicodeScalars.last,
               let first = draft.volatile.unicodeScalars.first,
               last.isASCII, first.isASCII,
               !CharacterSet.whitespaces.contains(last) {
                prefix = " "
            }
            var volatileAttr = AttributedString(prefix + draft.volatile)
            volatileAttr.foregroundColor = Color.primary.opacity(0.60)
            result.append(volatileAttr)
        }
        return result
    }

    private var isMultiLineSurface: Bool {
        if draftValue != nil { return true }
        if case .error(let msg, _) = model.state, msg.count > 26 { return true }
        return false
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let cornerRadius: CGFloat = isMultiLineSurface ? 18 : 999
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            primaryRow(palette: palette)
                .frame(minHeight: draftValue != nil ? 34 : 38)
                .padding(.horizontal, draftValue != nil ? 13 : 14)

            if draftValue != nil {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                    .padding(.horizontal, 13)

                Text(attributedDraft)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .lineLimit(3)
                    .truncationMode(.head)
                    .padding(.horizontal, 13)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                    .frame(minWidth: 220, maxWidth: 344, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(VoiceHUDSurfaceModifier(shape: shape, colorScheme: colorScheme, contrast: contrast))
        .padding(.horizontal, Self.shadowPaddingH)
        .padding(.vertical, Self.shadowPaddingV)
        .contentShape(Rectangle())
        .onHover(perform: onHoverChanged)
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in onDragChanged(value.translation) }
                .onEnded { _ in onDragEnded() }
        )
        .onTapGesture(count: 2, perform: onDoubleClickBackground)
    }

    @ViewBuilder
    private func primaryRow(palette: SettingsPalette) -> some View {
        switch model.state {
        case .idle:
            EmptyView()

        case .recording(let elapsed, _, _, _):
            HStack(spacing: 10) {
                recordingBeacon

                VoiceWaveformView(
                    levels: model.levels,
                    colorScheme: colorScheme,
                    reduceMotion: reduceMotion
                )
                .frame(width: 44, height: 18)

                Text(VoiceHUDController.formatDuration(elapsed))
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()

                if model.isPrivacyLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help(L("隐私保护：纯本地识别"))
                }

                if draftValue != nil {
                    Spacer(minLength: 8)
                }

                hairlineDivider(palette: palette)

                VoiceHUDCloseButton(
                    tooltip: L("取消（Esc）"),
                    accessibilityLabel: L("取消"),
                    action: onCancel
                )
            }

        case .transcribing(_, _, let isPolishing):
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 14, height: 14)

                Text(isPolishing ? L("正在润色…") : L("正在识别…"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize()

                if draftValue != nil {
                    Spacer(minLength: 8)
                }

                hairlineDivider(palette: palette)

                VoiceHUDCloseButton(
                    tooltip: L("取消（Esc）"),
                    accessibilityLabel: L("取消"),
                    action: onCancel
                )
            }

        case .completed(let text, let canUndo, let usedPolish):
            HStack(spacing: 8) {
                Image(systemName: usedPolish ? "sparkles" : (canUndo ? "checkmark.circle.fill" : "doc.on.clipboard"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(usedPolish ? Color.indigo : (canUndo ? VoiceContrastColor.successText(colorScheme) : Color.accentColor))

                Text(usedPolish
                    ? (canUndo ? L("已润色并上屏") : L("已润色"))
                    : (canUndo ? L("已上屏") : L("已识别")))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize()

                hairlineDivider(palette: palette)

                if canUndo {
                    VoiceHUDActionPill(title: L("撤销"), symbol: "arrow.uturn.backward", action: onUndo)
                }
                VoiceHUDActionPill(
                    title: model.copiedFeedback ? L("已复制") : L("复制"),
                    symbol: model.copiedFeedback ? "checkmark" : "doc.on.doc",
                    action: { onCopyKeepOpen(text) }
                )
            }

        case .focusMismatch(let appName, let text):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(VoiceContrastColor.warningText(colorScheme))

                Text(L("原窗口已切换（%@）", appName))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 156, alignment: .leading)

                VoiceHUDActionPill(title: L("切回原窗口"), prominent: true, action: onRefocusAndPaste)
                VoiceHUDActionPill(title: L("贴到此处"), action: onPasteHere)
                VoiceHUDActionPill(title: L("仅复制"), action: { onCopy(text) })

                VoiceHUDCloseButton(
                    tooltip: L("关闭"),
                    accessibilityLabel: L("关闭"),
                    action: onCancel
                )
            }

        case .error(let message, let canOpenPermissions):
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(VoiceContrastColor.dangerText(colorScheme))

                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 260, alignment: .leading)

                if canOpenPermissions {
                    VoiceHUDActionPill(title: L("打开设置"), action: onOpenSettings)
                }

                VoiceHUDCloseButton(
                    tooltip: L("关闭"),
                    accessibilityLabel: L("关闭"),
                    action: onCancel
                )
            }
            .padding(.vertical, 4)
        }
    }

    private var recordingBeacon: some View {
        let red = Color(red: 1.0, green: 0.23, blue: 0.19)
        return ZStack {
            Circle()
                .fill(red.opacity(reduceMotion ? 0.16 : (model.pulseOn ? 0.24 : 0.08)))
                .frame(width: 15, height: 15)
                .scaleEffect(reduceMotion ? 1.0 : (model.pulseOn ? 1.08 : 0.86))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.85), value: model.pulseOn)
            Circle()
                .fill(red)
                .frame(width: 7, height: 7)
        }
        .frame(width: 15, height: 15)
    }

    private func hairlineDivider(palette: SettingsPalette) -> some View {
        Rectangle()
            .fill(palette.divider)
            .frame(width: 0.75, height: 14)
    }
}

private struct VoiceHUDSurfaceModifier: ViewModifier {
    let shape: RoundedRectangle
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            let tint = colorScheme == .dark
                ? Color.black.opacity(0.28)
                : Color.white.opacity(0.42)
            content
                .background {
                    Color.clear
                        .glassEffect(.regular.tint(tint).interactive(), in: shape)
                }
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.10),
                    radius: 11,
                    y: 4
                )
        } else {
            let fallbackFill = colorScheme == .dark
                ? Color(red: 0.11, green: 0.11, blue: 0.13).opacity(0.78)
                : Color.white.opacity(0.82)
            let topOpacity: Double = contrast == .increased
                ? (colorScheme == .dark ? 0.44 : 0.34)
                : (colorScheme == .dark ? 0.22 : 0.90)
            let bottomOpacity: Double = colorScheme == .dark ? 0.06 : 0.18
            content
                .background {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay(shape.fill(fallbackFill))
                }
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(topOpacity),
                                (colorScheme == .dark ? Color.white : Color.black).opacity(bottomOpacity),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.13),
                    radius: 12,
                    y: 4
                )
        }
    }
}

private struct VoiceHUDActionPill: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 4) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : (hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minHeight: 24)
                .background(
                    Capsule().fill(
                        prominent
                            ? Color.accentColor.opacity(hovering ? 0.92 : 1.0)
                            : Color.primary.opacity(hovering ? 0.12 : 0.06)
                    )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            prominent ? Color.clear : Color.primary.opacity(hovering ? 0.22 : 0.12),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

private struct VoiceHUDCloseButton: View {
    let tooltip: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle().fill(Color.primary.opacity(hovering ? 0.12 : 0.001))
                    )
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct VoiceWaveformView: View {
    let levels: [CGFloat]
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        Canvas { context, size in
            let count = 9
            let barWidth: CGFloat = 2.5
            let spacing: CGFloat = 2.5
            let totalWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing
            let startX = (size.width - totalWidth) / 2
            let baseColor = colorScheme == .dark
                ? Color.white
                : Color(red: 0.11, green: 0.11, blue: 0.13)

            for i in 0 ..< count {
                let raw = levels.indices.contains(i) ? levels[i] : 0
                let active = raw > 0.05
                let height: CGFloat = reduceMotion
                    ? (active ? 10 : 3.5)
                    : max(3.5, min(size.height, 3.5 + raw * (size.height - 3.5)))
                let x = startX + CGFloat(i) * (barWidth + spacing)
                let y = (size.height - height) / 2
                let rect = CGRect(x: x, y: y, width: barWidth, height: height)
                let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                let opacity = active
                    ? (colorScheme == .dark ? 0.90 : 0.80)
                    : (colorScheme == .dark ? 0.28 : 0.22)
                context.fill(path, with: .color(baseColor.opacity(opacity)))
            }
        }
    }
}
