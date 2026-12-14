// SPDX-License-Identifier: MIT

import AppKit

/// 轻量不抢焦点的胶囊浮层提示（用于系统增强动作反馈，如麦克风静音、输入法切换、防误触退出提示）。
/// 完全基于 AppKit 实现，无常驻窗口或定时轮询开销；不显示时自动隐藏并停用全部计时器。
@MainActor
final class EnhancementHUD {
    static let shared = EnhancementHUD()

    private var panel: HUDPanel?
    private var contentView: HUDContentView?
    private var dismissWork: DispatchWorkItem?
    private var showToken: UInt64 = 0

    private init() {}

    /// 显示胶囊提示浮层。
    /// - Parameters:
    ///   - symbol: SF Symbol 名称。
    ///   - text: 简短提示文字。
    ///   - progress: 可选进度条（0...1），传 nil 时不显示进度条。
    ///   - point: 可选屏幕坐标锚点（AppKit 全局坐标，左上角对齐）；传 nil 时默认居中偏上显示在指针所在屏幕。
    ///   - duration: 自动淡出前的停留时长（秒）。
    func show(symbol: String, text: String, progress: Double? = nil, at point: NSPoint? = nil, duration: TimeInterval = 1.0) {
        guard !text.isEmpty || !symbol.isEmpty else { return }

        showToken &+= 1
        let token = showToken
        dismissWork?.cancel()
        dismissWork = nil

        let (panel, content) = ensurePanel()
        content.configure(symbol: symbol, text: text, progress: progress)
        let size = content.preferredSize

        let refPoint = point ?? NSEvent.mouseLocation
        let screen = WindowPlacement.pointerScreen(at: refPoint) ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = Self.targetFrame(size: size, anchor: point, visibleFrame: visibleFrame)

        content.frame = NSRect(origin: .zero, size: frame.size)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()

        let stayDuration = max(0.2, duration)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.fadeOut(expectedToken: token)
            }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + stayDuration, execute: work)
    }

    func hide() {
        showToken &+= 1
        dismissWork?.cancel()
        dismissWork = nil
        panel?.orderOut(nil)
    }

    /// 计算约束在目标屏幕可用区域内的窗口坐标。
    nonisolated static func targetFrame(size: NSSize, anchor: NSPoint?, visibleFrame: NSRect) -> NSRect {
        let margin: CGFloat = 8
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - size.width - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - size.height - margin)

        let rawX: CGFloat
        let rawY: CGFloat
        if let anchor {
            rawX = anchor.x
            rawY = anchor.y - size.height
        } else {
            rawX = visibleFrame.midX - size.width / 2
            rawY = visibleFrame.maxY - size.height - 28
        }

        let x = min(max(rawX, minX), maxX).rounded()
        let y = min(max(rawY, minY), maxY).rounded()
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func fadeOut(expectedToken: UInt64) {
        guard showToken == expectedToken, let panel else { return }
        dismissWork = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.showToken == expectedToken else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    private func ensurePanel() -> (HUDPanel, HUDContentView) {
        if let panel, let contentView {
            return (panel, contentView)
        }
        let p = HUDPanel()
        let content = HUDContentView(frame: NSRect(x: 0, y: 0, width: 80, height: 30))
        p.contentView = content
        self.panel = p
        self.contentView = content
        return (p, content)
    }
}

private final class HUDPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 30),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class HUDContentView: NSVisualEffectView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var progressValue: Double?

    private static let horizontalPadding: CGFloat = 12
    private static let verticalPadding: CGFloat = 6
    private static let iconTextSpacing: CGFloat = 6
    private static let iconSize: CGFloat = 15
    private static let maxLabelWidth: CGFloat = 340
    private static let progressSpacing: CGFloat = 8
    private static let progressWidth: CGFloat = 68
    private static let progressHeight: CGFloat = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .labelColor

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail

        progressTrack.wantsLayer = true
        progressTrack.layer?.cornerRadius = Self.progressHeight / 2
        progressTrack.isHidden = true
        progressFill.wantsLayer = true
        progressFill.layer?.cornerRadius = Self.progressHeight / 2
        progressTrack.addSubview(progressFill)

        addSubview(iconView)
        addSubview(label)
        addSubview(progressTrack)
        updateLayerStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbol: String, text: String, progress: Double? = nil) {
        if !symbol.isEmpty,
           let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            iconView.image = base.withSymbolConfiguration(config) ?? base
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        label.stringValue = text
        label.isHidden = text.isEmpty
        if let progress, progress.isFinite {
            progressValue = min(1, max(0, progress))
            progressTrack.isHidden = false
        } else {
            progressValue = nil
            progressTrack.isHidden = true
        }
        needsLayout = true
    }

    var preferredSize: NSSize {
        let hasIcon = !iconView.isHidden && iconView.image != nil
        let hasText = !label.isHidden && !label.stringValue.isEmpty
        let hasProgress = progressValue != nil
        let textSize = hasText ? label.intrinsicContentSize : .zero
        let clampedTextWidth = min(ceil(textSize.width), Self.maxLabelWidth)
        let textHeight = hasText ? ceil(textSize.height) : Self.iconSize

        let height = max(30, textHeight + Self.verticalPadding * 2)
        var contentWidth: CGFloat = Self.horizontalPadding * 2
        if hasIcon { contentWidth += Self.iconSize }
        if hasIcon && hasText { contentWidth += Self.iconTextSpacing }
        if hasText { contentWidth += clampedTextWidth }
        if hasProgress {
            if hasIcon || hasText { contentWidth += Self.progressSpacing }
            contentWidth += Self.progressWidth
        }

        return NSSize(width: max(height, contentWidth), height: height)
    }

    override func layout() {
        super.layout()
        updateLayerStyle()

        let hasIcon = !iconView.isHidden && iconView.image != nil
        let hasText = !label.isHidden && !label.stringValue.isEmpty
        let hasProgress = progressValue != nil
        var cursorX = Self.horizontalPadding

        if hasIcon {
            let y = ((bounds.height - Self.iconSize) * 0.5).rounded()
            iconView.frame = NSRect(x: cursorX, y: y, width: Self.iconSize, height: Self.iconSize)
            cursorX += Self.iconSize + (hasText ? Self.iconTextSpacing : 0)
        }
        if hasText {
            let textSize = label.intrinsicContentSize
            let reservedProgress = hasProgress ? (Self.progressSpacing + Self.progressWidth) : 0
            let textWidth = min(ceil(textSize.width), max(0, bounds.width - cursorX - Self.horizontalPadding - reservedProgress))
            let textHeight = ceil(textSize.height)
            let y = ((bounds.height - textHeight) * 0.5).rounded()
            label.frame = NSRect(x: cursorX, y: y, width: textWidth, height: textHeight)
            cursorX += textWidth
        }
        if let value = progressValue {
            if hasIcon || hasText {
                cursorX += Self.progressSpacing
            }
            let y = ((bounds.height - Self.progressHeight) * 0.5).rounded()
            progressTrack.frame = NSRect(x: cursorX, y: y, width: Self.progressWidth, height: Self.progressHeight)
            let fillWidth = max(value > 0.001 ? Self.progressHeight : 0, (Self.progressWidth * CGFloat(value)).rounded())
            progressFill.frame = NSRect(x: 0, y: 0, width: min(Self.progressWidth, fillWidth), height: Self.progressHeight)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerStyle()
    }

    private func updateLayerStyle() {
        layer?.cornerRadius = bounds.height / 2
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
            self.progressTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.15).cgColor
            self.progressFill.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }
}
