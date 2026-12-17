// SPDX-License-Identifier: MIT

import AppKit
import QuartzCore

/// 工具栏和尺寸气泡使用的结构化悬浮提示数据。
struct CaptureTooltipInfo: Equatable {
    let title: String
    var shortcut: String? = nil
    var subtitle: String? = nil
}

/// 每个窗口持有一个弱键协调器，在无激活 / 屏保层级窗口中绘制顶层提示气泡。
@MainActor
final class CaptureTooltipHost {
    private static let hosts = NSMapTable<NSWindow, CaptureTooltipHost>.weakToStrongObjects()
    private static let initialDelay: TimeInterval = 0.12
    private static let instantSwitchWindow: TimeInterval = 0.35

    private weak var window: NSWindow?
    private let bubbleView = CaptureTooltipBubbleView()
    private weak var currentAnchor: NSView?
    private weak var pendingAnchor: NSView?
    private var pendingInfo: CaptureTooltipInfo?
    private var showWorkItem: DispatchWorkItem?
    private var lastHiddenAt: TimeInterval?
    private var closeObserver: NSObjectProtocol?

    private init(window: NSWindow) {
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hideAll(allowInstantSwitch: false)
            }
        }
    }

    deinit {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }

    static func host(for window: NSWindow) -> CaptureTooltipHost {
        if let existing = hosts.object(forKey: window) { return existing }
        let created = CaptureTooltipHost(window: window)
        hosts.setObject(created, forKey: window)
        return created
    }

    static func existing(for window: NSWindow) -> CaptureTooltipHost? {
        hosts.object(forKey: window)
    }

    var isBubbleVisible: Bool {
        bubbleView.superview != nil && !bubbleView.isHidden
    }

    var displayedInfo: CaptureTooltipInfo? {
        isBubbleVisible ? bubbleView.currentInfo : nil
    }

    func scheduleShow(for anchor: NSView, info: CaptureTooltipInfo) {
        guard !info.title.isEmpty || !(info.subtitle ?? "").isEmpty else {
            hide(for: anchor, allowInstantSwitch: false)
            return
        }
        showWorkItem?.cancel()
        showWorkItem = nil

        let now = ProcessInfo.processInfo.systemUptime
        let visible = isBubbleVisible
        let recentlyHidden = lastHiddenAt.map { now - $0 <= Self.instantSwitchWindow } ?? false
        if visible || recentlyHidden {
            pendingAnchor = nil
            pendingInfo = nil
            present(info, anchoredTo: anchor, animated: !visible)
            return
        }

        pendingAnchor = anchor
        pendingInfo = info
        let work = DispatchWorkItem { [weak self, weak anchor] in
            guard let self, let anchor else { return }
            guard self.pendingAnchor === anchor, let info = self.pendingInfo else { return }
            self.pendingAnchor = nil
            self.pendingInfo = nil
            self.showWorkItem = nil
            guard self.shouldPresent(for: anchor) else { return }
            self.present(info, anchoredTo: anchor, animated: true)
        }
        showWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.initialDelay, execute: work)
    }

    func update(for anchor: NSView, info: CaptureTooltipInfo?) {
        guard let info, !info.title.isEmpty || !(info.subtitle ?? "").isEmpty else {
            hide(for: anchor, allowInstantSwitch: false)
            return
        }
        if currentAnchor === anchor {
            present(info, anchoredTo: anchor, animated: false)
        } else if pendingAnchor === anchor {
            pendingInfo = info
        }
    }

    func hide(for anchor: NSView, allowInstantSwitch: Bool = true) {
        if pendingAnchor === anchor {
            showWorkItem?.cancel()
            showWorkItem = nil
            pendingAnchor = nil
            pendingInfo = nil
        }
        if currentAnchor === anchor {
            hideCurrent(recordTime: allowInstantSwitch)
        }
    }

    func hideIfDescendant(of root: NSView, allowInstantSwitch: Bool = false) {
        if let pending = pendingAnchor, pending.isDescendant(of: root) {
            showWorkItem?.cancel()
            showWorkItem = nil
            pendingAnchor = nil
            pendingInfo = nil
        }
        if let current = currentAnchor, current.isDescendant(of: root) {
            hideCurrent(recordTime: allowInstantSwitch)
        }
    }

    func hideAll(allowInstantSwitch: Bool = false) {
        showWorkItem?.cancel()
        showWorkItem = nil
        pendingAnchor = nil
        pendingInfo = nil
        hideCurrent(recordTime: allowInstantSwitch)
    }

    private func shouldPresent(for anchor: NSView) -> Bool {
        guard let window, anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor else { return false }
        if let button = anchor as? CaptureHoverButton, !button.hovered {
            return false
        }
        return true
    }

    private func hideCurrent(recordTime: Bool) {
        let wasVisible = isBubbleVisible
        currentAnchor = nil
        bubbleView.layer?.removeAllAnimations()
        bubbleView.isHidden = true
        bubbleView.removeFromSuperview()
        lastHiddenAt = (recordTime && wasVisible) ? ProcessInfo.processInfo.systemUptime : nil
    }

    private func present(_ info: CaptureTooltipInfo, anchoredTo anchor: NSView, animated: Bool) {
        guard let window, let contentView = window.contentView,
              anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor else { return }

        currentAnchor = anchor
        lastHiddenAt = nil

        let maxBubbleWidth = max(160, min(280, contentView.bounds.width - 16))
        bubbleView.appearance = anchor.appearance
        bubbleView.configure(with: info, maxWidth: maxBubbleWidth)
        let bubbleSize = bubbleView.frame.size

        let anchorRect = contentView.convert(anchor.bounds, from: anchor)
        let bounds = contentView.bounds
        let margin: CGFloat = 8
        let gap: CGFloat = 6

        let minX = bounds.minX + margin
        let maxX = max(minX, bounds.maxX - margin - bubbleSize.width)
        let x = min(max(minX, round(anchorRect.midX - bubbleSize.width / 2)), maxX)

        let y: CGFloat
        if contentView.isFlipped {
            let aboveY = anchorRect.minY - gap - bubbleSize.height
            let belowY = anchorRect.maxY + gap
            if aboveY >= bounds.minY + margin {
                y = aboveY
            } else if belowY + bubbleSize.height <= bounds.maxY - margin {
                y = belowY
            } else {
                let minY = bounds.minY + margin
                let maxY = max(minY, bounds.maxY - margin - bubbleSize.height)
                y = min(max(minY, aboveY), maxY)
            }
        } else {
            let aboveY = anchorRect.maxY + gap
            let belowY = anchorRect.minY - gap - bubbleSize.height
            if aboveY + bubbleSize.height <= bounds.maxY - margin {
                y = aboveY
            } else if belowY >= bounds.minY + margin {
                y = belowY
            } else {
                let minY = bounds.minY + margin
                let maxY = max(minY, bounds.maxY - margin - bubbleSize.height)
                y = min(max(minY, aboveY), maxY)
            }
        }

        bubbleView.frame = CGRect(x: round(x), y: round(y), width: bubbleSize.width, height: bubbleSize.height)
        if bubbleView.superview !== contentView {
            bubbleView.removeFromSuperview()
            contentView.addSubview(bubbleView, positioned: .above, relativeTo: nil)
        } else if contentView.subviews.last !== bubbleView {
            contentView.addSubview(bubbleView, positioned: .above, relativeTo: nil)
        }
        bubbleView.isHidden = false
        bubbleView.needsDisplay = true

        if animated {
            bubbleView.layer?.removeAllAnimations()
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.08
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bubbleView.layer?.add(fade, forKey: "tooltipFadeIn")
        }
    }
}

/// 顶层自绘高对比度圆角气泡，支持快捷键键帽与灰阶副标题且不拦截任何指针事件。
@MainActor
final class CaptureTooltipBubbleView: NSView {
    private enum Metrics {
        static let padX: CGFloat = 10
        static let padY: CGFloat = 6
        static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
        static let subtitleFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        static let keycapFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        static let shortcutGap: CGFloat = 6
        static let keycapGap: CGFloat = 3
        static let keycapHeight: CGFloat = 17
        static let keycapMinWidth: CGFloat = 18
        static let keycapPadX: CGFloat = 5
        static let subtitleGap: CGFloat = 3
        static let radius: CGFloat = 8.5
    }

    private struct KeycapLayout {
        let token: String
        let rect: CGRect
    }

    private(set) var currentInfo: CaptureTooltipInfo?
    private var titleLinesRect: CGRect = .zero
    private var subtitleRect: CGRect = .zero
    private var keycaps: [KeycapLayout] = []

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 8
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        self.shadow = shadow
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configure(with info: CaptureTooltipInfo, maxWidth: CGFloat) {
        currentInfo = info
        let contentLimit = max(80, maxWidth - Metrics.padX * 2)
        let tokens = info.shortcut.map(Self.keycapTokens(for:)) ?? []

        var keycapWidths: [CGFloat] = []
        var keycapsTotalWidth: CGFloat = 0
        if !tokens.isEmpty {
            keycapWidths = tokens.map { token in
                let textWidth = ceil((token as NSString).size(withAttributes: [.font: Metrics.keycapFont]).width)
                return max(Metrics.keycapMinWidth, textWidth + Metrics.keycapPadX * 2)
            }
            keycapsTotalWidth = keycapWidths.reduce(0, +) + CGFloat(max(0, keycapWidths.count - 1)) * Metrics.keycapGap
        }

        let titleBudget = tokens.isEmpty
            ? contentLimit
            : max(48, contentLimit - keycapsTotalWidth - Metrics.shortcutGap)
        let titleSize = Self.measureText(info.title, font: Metrics.titleFont, maxWidth: titleBudget)
        let firstRowHeight = max(titleSize.height, tokens.isEmpty ? 0 : Metrics.keycapHeight)
        let firstRowWidth = titleSize.width + (tokens.isEmpty ? 0 : Metrics.shortcutGap + keycapsTotalWidth)

        let cleanSubtitle = info.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSubtitle = cleanSubtitle.map { !$0.isEmpty } ?? false
        let subtitleSize = hasSubtitle
            ? Self.measureText(cleanSubtitle!, font: Metrics.subtitleFont, maxWidth: contentLimit)
            : .zero

        let innerWidth = min(contentLimit, max(firstRowWidth, subtitleSize.width))
        let totalWidth = ceil(innerWidth + Metrics.padX * 2)

        titleLinesRect = CGRect(
            x: Metrics.padX,
            y: Metrics.padY + floor((firstRowHeight - titleSize.height) / 2),
            width: titleSize.width,
            height: titleSize.height
        )

        var nextKeyX = titleLinesRect.maxX + Metrics.shortcutGap
        let keyY = Metrics.padY + floor((firstRowHeight - Metrics.keycapHeight) / 2)
        keycaps = zip(tokens, keycapWidths).map { token, width in
            let rect = CGRect(x: nextKeyX, y: keyY, width: width, height: Metrics.keycapHeight)
            nextKeyX += width + Metrics.keycapGap
            return KeycapLayout(token: token, rect: rect)
        }

        if hasSubtitle {
            subtitleRect = CGRect(
                x: Metrics.padX,
                y: Metrics.padY + firstRowHeight + Metrics.subtitleGap,
                width: subtitleSize.width,
                height: subtitleSize.height
            )
            setFrameSize(CGSize(width: totalWidth, height: ceil(subtitleRect.maxY + Metrics.padY)))
        } else {
            subtitleRect = .zero
            setFrameSize(CGSize(width: totalWidth, height: ceil(Metrics.padY * 2 + firstRowHeight)))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let info = currentInfo else { return }

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bgColor: NSColor
        let borderColor: NSColor
        let titleColor: NSColor
        let subtitleColor: NSColor
        let keycapFill: NSColor
        let keycapBorder: NSColor
        let keycapText: NSColor

        if isDark {
            bgColor = NSColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 0.96)
            borderColor = NSColor.white.withAlphaComponent(0.18)
            titleColor = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1)
            subtitleColor = NSColor(srgbRed: 0.68, green: 0.69, blue: 0.73, alpha: 1)
            keycapFill = NSColor.white.withAlphaComponent(0.13)
            keycapBorder = NSColor.white.withAlphaComponent(0.22)
            keycapText = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
        } else {
            bgColor = NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 0.97)
            borderColor = NSColor.black.withAlphaComponent(0.11)
            titleColor = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1)
            subtitleColor = NSColor(srgbRed: 0.40, green: 0.41, blue: 0.45, alpha: 1)
            keycapFill = NSColor.black.withAlphaComponent(0.06)
            keycapBorder = NSColor.black.withAlphaComponent(0.14)
            keycapText = NSColor(srgbRed: 0.18, green: 0.19, blue: 0.22, alpha: 1)
        }

        let hairline = 1 / max(1, window?.backingScaleFactor ?? 1)
        let cardRect = bounds.insetBy(dx: hairline / 2, dy: hairline / 2)
        let pill = NSBezierPath(roundedRect: cardRect, xRadius: Metrics.radius, yRadius: Metrics.radius)
        bgColor.setFill()
        pill.fill()
        borderColor.setStroke()
        pill.lineWidth = hairline
        pill.stroke()

        if !info.title.isEmpty {
            let titleAttr = NSAttributedString(
                string: info.title,
                attributes: [.font: Metrics.titleFont, .foregroundColor: titleColor]
            )
            titleAttr.draw(with: titleLinesRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }

        for cap in keycaps {
            let capPath = NSBezierPath(roundedRect: cap.rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 4.5, yRadius: 4.5)
            keycapFill.setFill()
            capPath.fill()
            keycapBorder.setStroke()
            capPath.lineWidth = hairline
            capPath.stroke()

            let capText = NSAttributedString(
                string: cap.token,
                attributes: [.font: Metrics.keycapFont, .foregroundColor: keycapText]
            )
            let textSize = capText.size()
            let textOrigin = CGPoint(
                x: cap.rect.minX + (cap.rect.width - textSize.width) / 2,
                y: cap.rect.minY + (cap.rect.height - textSize.height) / 2 - 0.5
            )
            capText.draw(at: textOrigin)
        }

        if let subtitle = info.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subtitle.isEmpty,
           !subtitleRect.isEmpty {
            let subAttr = NSAttributedString(
                string: subtitle,
                attributes: [.font: Metrics.subtitleFont, .foregroundColor: subtitleColor]
            )
            subAttr.draw(with: subtitleRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private static func measureText(_ text: String, font: NSFont, maxWidth: CGFloat) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: 160),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return CGSize(width: min(maxWidth, ceil(rect.width)), height: ceil(rect.height))
    }

    private static func keycapTokens(for shortcut: String) -> [String] {
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let modifiers: Set<Character> = ["⌘", "⌃", "⌥", "⇧"]
        var tokens: [String] = []
        for part in trimmed.split(whereSeparator: \.isWhitespace) {
            var remaining = String(part)
            while let first = remaining.first, modifiers.contains(first) {
                tokens.append(String(first))
                remaining.removeFirst()
            }
            if !remaining.isEmpty {
                tokens.append(remaining)
            }
        }
        return tokens
    }
}
