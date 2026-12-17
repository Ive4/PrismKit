// SPDX-License-Identifier: MIT

import AppKit

private enum ToolbarMetrics {
    static let inset: CGFloat = 6
    static let primaryButton: CGFloat = 32
    static let secondaryHeight: CGFloat = 28
    static let secondaryIcon: CGFloat = 28
    static let dotWidth: CGFloat = 24
    static let swatchWidth: CGFloat = 22
    static let spacing: CGFloat = 3
    static let secondarySpacing: CGFloat = 2
    static let dividerMargin: CGFloat = 6
    static let dividerHeight: CGFloat = 18
    static let secondaryDividerHeight: CGFloat = 16
    static let radius: CGFloat = 12
    static let secondaryRadius: CGFloat = 11
    static let buttonRadius: CGFloat = 6
    static let cardGap: CGFloat = 5
}

@MainActor
private final class CaptureToolbarCard: NSView {
    var cornerRadius: CGFloat = ToolbarMetrics.radius {
        didSet {
            if oldValue != cornerRadius { needsDisplay = true }
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 1)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 控制截图工具栏上可选扩展功能按钮的可见性。
struct CaptureToolCapabilities: Equatable {
    var pin = true
    var translate = true
    var barcode = true
    var redact = true
    var scroll = true
    var beautify = true
    var cutout = true
}

/// 微信风格双层截图工具栏：`cards[0]` 为主工具条，`cards[1]` 按当前工具或抽屉状态按需展开。
@MainActor
final class CaptureToolbar: NSView {
    enum Action: Equatable {
        case select, anchors, tool(CaptureMark.Kind), ruler, style, lineEnds, arrowHead
        case ocr, translate, barcode, redact, redactAll, scroll, beautify, cutout, undo, redo, pin, save, cancel, copy
    }

    private enum ToolGroup: Equatable {
        case shape, lineArrow, brush, privacy, text, number
    }

    private enum PrivacyMode: Equatable {
        case pixelate, blur, cover, redact

        var symbol: String {
            switch self {
            case .pixelate: "checkerboard.rectangle"
            case .blur: "drop.halffull"
            case .cover: "rectangle.fill"
            case .redact: "text.viewfinder"
            }
        }

        var title: String {
            switch self {
            case .pixelate: L("像素马赛克")
            case .blur: L("高斯模糊")
            case .cover: L("实心遮挡")
            case .redact: L("辅助打码")
            }
        }

        var shortcut: String? {
            switch self {
            case .pixelate, .blur: "9"
            case .cover, .redact: nil
            }
        }
    }

    private enum SecondaryStyleKind: Equatable {
        case stroke, spotlight, mosaic, fill, text, number
    }

    private struct SecondaryLayoutKey: Equatable {
        let styleOnly: Bool
        let drawerOpen: Bool
        let isMeasuring: Bool
        let redactionActive: Bool
        let activeGroup: ToolGroup?
        let tool: CaptureMark.Kind?
        let styleKind: SecondaryStyleKind?
        let hasLineStyle: Bool
        let hasLineMode: Bool
        let hasHeadButton: Bool
        let allowsPolyline: Bool
        let status: String?
    }

    private enum ControlRole {
        case action(Action)
        case toolGroup(ToolGroup)
        case shapeSub(CaptureMark.Kind)
        case lineSub(CaptureMark.Kind)
        case brushSub(CaptureMark.Kind)
        case privacySub(PrivacyMode)
        case lineMode(AnnotationLineMode)
        case redactionStyle(CaptureRedaction.RedactionStyle)
        case spotlightShade(AnnotationSpotlightStyle.Shade)
        case mosaicLevel(AnnotationMosaicStyle.Level)
        case strokeWidth(AnnotationStroke.Width)
        case fontSize(AnnotationLettering.Size)
        case textBold
        case textBackground
        case textAlignment(AnnotationTextFormat.Alignment)
        case colorSwatch(AnnotationColor)
        case drawerToggle
        case drawerAction(Action)
        case exitRuler
    }

    private let document: Bool
    private let cards = [CaptureToolbarCard(), CaptureToolbarCard()]
    private var dividers: [NSBox] = []
    private var availableWidth: CGFloat?
    private var primaryRowOnTop = true
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var status: String?
    private var styleOnly = false

    private(set) var isToolsDrawerOpen = false

    private var currentTool: CaptureMark.Kind?
    private var lastTool: CaptureMark.Kind?
    private var lastMeasuring = false
    private var lastRedactionActive = false
    private var style: AnnotationStyle?
    private var lineStyle: AnnotationLineStyle?
    private var lineMode: AnnotationLineMode?
    private var allowsPolyline = false
    private var redactionActive = false
    private var isMeasuring = false
    private var redactionStyle: CaptureRedaction.RedactionStyle = .solid
    private var canRedactAll = false

    private var rememberedShape: CaptureMark.Kind = .rectangle
    private var rememberedLine: CaptureMark.Kind = .arrow
    private var rememberedBrush: CaptureMark.Kind = .pen
    private var rememberedPrivacy: PrivacyMode = .pixelate
    private var lastMosaicMode: AnnotationMosaicStyle.Mode = .pixelate
    private var lastMosaicLevel: AnnotationMosaicStyle.Level = .medium
    private var pendingMosaicMode: AnnotationMosaicStyle.Mode?

    private var lastCanScroll = false
    private var lastHasMarks = false
    private var lastHasPolygon = false
    private var lastAnchorStatus: String?
    private var lastPathStatus: String?

    // MARK: - Primary row buttons
    private var selectButton: CaptureToolButton?
    private let shapeGroupButton = CaptureToolButton(action: .tool(.rectangle), name: L("形状标注"), symbol: CaptureMark.Kind.rectangle.symbol, dropdown: true)
    private let lineArrowGroupButton = CaptureToolButton(action: .tool(.arrow), name: L("线条标注"), symbol: CaptureMark.Kind.arrow.symbol, dropdown: true)
    private let brushGroupButton = CaptureToolButton(action: .tool(.pen), name: L("画笔标注"), symbol: CaptureMark.Kind.pen.symbol, dropdown: true)
    private let privacyGroupButton = CaptureToolButton(action: .tool(.mosaic), name: L("遮挡与打码"), symbol: CaptureMark.Kind.mosaic.symbol, dropdown: true)
    private let textGroupButton = CaptureToolButton(action: .tool(.text), name: CaptureMark.Kind.text.title, symbol: CaptureMark.Kind.text.symbol)
    private let numberGroupButton = CaptureToolButton(action: .tool(.number), name: CaptureMark.Kind.number.title, symbol: CaptureMark.Kind.number.symbol)
    private let undoButton = CaptureToolButton(action: .undo, name: L("撤销标注"), symbol: "arrow.uturn.backward")
    private let redoButton = CaptureToolButton(action: .redo, name: L("重做标注"), symbol: "arrow.uturn.forward")
    private var drawerButton: CaptureToolButton?
    private var pinButton: CaptureToolButton?
    private var saveButton: CaptureToolButton?
    private var cancelButton: CaptureToolButton?
    private var copyButton: CaptureToolButton?

    // MARK: - Secondary bar controls
    private var shapeSubButtons: [(CaptureMark.Kind, CaptureToolButton)] = []
    private var lineSubButtons: [(CaptureMark.Kind, CaptureToolButton)] = []
    private var brushSubButtons: [(CaptureMark.Kind, CaptureToolButton)] = []
    private var privacySubButtons: [(PrivacyMode, CaptureToolButton)] = []
    private var lineModeButtons: [(AnnotationLineMode, CaptureToolButton)] = []
    private let endsButton = CaptureToolButton(action: .lineEnds, name: L("箭头位置"), symbol: "arrow.right", side: ToolbarMetrics.secondaryIcon, dropdown: true)
    private let headButton = CaptureToolButton(action: .arrowHead, name: L("箭头样式"), symbol: "arrowtriangle.right.fill", side: ToolbarMetrics.secondaryIcon, dropdown: true)
    private var redactionStyleButtons: [(CaptureRedaction.RedactionStyle, CaptureToolButton)] = []
    private var redactAllButton: CapturePillButton?
    private var spotlightShadeButtons: [(AnnotationSpotlightStyle.Shade, CapturePillButton)] = []
    private var mosaicLevelButtons: [(AnnotationMosaicStyle.Level, CaptureDotButton)] = []
    private var strokeWidthButtons: [(AnnotationStroke.Width, CaptureDotButton)] = []
    private var fontSizeButtons: [(AnnotationLettering.Size, CapturePillButton)] = []
    private let boldButton = CaptureToolButton(action: .style, name: L("粗体"), symbol: "bold", side: ToolbarMetrics.secondaryIcon)
    private let textBackgroundButton = CaptureToolButton(action: .style, name: L("文字底框"), symbol: "rectangle", side: ToolbarMetrics.secondaryIcon)
    private var alignmentButtons: [(AnnotationTextFormat.Alignment, CaptureToolButton)] = []
    private var colorSwatchButtons: [(AnnotationColor, CaptureSwatchButton)] = []
    private var drawerToolButtons: [(Action, CapturePillButton)] = []
    private var rulerStatusBadge: CaptureToolbarBadgeView?
    private var exitRulerButton: CapturePillButton?

    private var controlRoles: [ObjectIdentifier: ControlRole] = [:]
    private var allManagedControls: [NSView] = []

    var perform: ((Action) -> Void)?
    var changeStyle: ((AnnotationStyle) -> Void)?
    var changeLineStyle: ((AnnotationLineStyle) -> Void)?
    var changeLineMode: ((AnnotationLineMode) -> Void)?
    var changeRedactionStyle: ((CaptureRedaction.RedactionStyle) -> Void)?
    var onLayoutChanged: (() -> Void)?
    var capabilities = CaptureToolCapabilities() {
        didSet {
            guard capabilities != oldValue else { return }
            if !capabilities.redact && rememberedPrivacy == .redact {
                rememberedPrivacy = .pixelate
            }
            syncGroupButtons()
            refit()
            onLayoutChanged?()
        }
    }

    init(document: Bool = false) {
        self.document = document
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        for (index, card) in cards.enumerated() {
            card.wantsLayer = true
            card.cornerRadius = index == 0 ? ToolbarMetrics.radius : ToolbarMetrics.secondaryRadius
            card.shadow = shadow
            addSubview(card)
        }

        buildPrimaryControls()
        buildSecondaryControls()

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.isHidden = true
        addSubview(statusLabel)

        update(tool: nil, canUndo: false, canRedo: false, canScroll: false, hasMarks: false)
        fit(within: .greatestFiniteMagnitude)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var isHidden: Bool {
        didSet {
            if isHidden { dismissHoverTooltip() }
        }
    }

    // MARK: - Control Construction

    private func registerControl(_ view: NSView, role: ControlRole? = nil) {
        if let control = view as? NSControl {
            control.target = self
            control.action = #selector(controlClicked(_:))
        }
        if let role {
            controlRoles[ObjectIdentifier(view)] = role
        }
        allManagedControls.append(view)
        addSubview(view)
    }

    private func buildPrimaryControls() {
        if document {
            let select = CaptureToolButton(action: .select, name: L("选择标注"), symbol: "cursorarrow")
            select.tooltipInfo = CaptureTooltipInfo(title: L("选择标注"))
            registerControl(select, role: .action(.select))
            selectButton = select
        }

        let groupButtons: [(ToolGroup, CaptureToolButton)] = [
            (.shape, shapeGroupButton),
            (.lineArrow, lineArrowGroupButton),
            (.brush, brushGroupButton),
            (.privacy, privacyGroupButton),
            (.text, textGroupButton),
            (.number, numberGroupButton),
        ]
        for (group, button) in groupButtons {
            button.setButtonType(.pushOnPushOff)
            registerControl(button, role: .toolGroup(group))
        }

        undoButton.tooltipInfo = CaptureTooltipInfo(title: L("撤销标注"), shortcut: "⌘Z")
        redoButton.tooltipInfo = CaptureTooltipInfo(title: L("重做标注"), shortcut: "⇧⌘Z")
        registerControl(undoButton, role: .action(.undo))
        registerControl(redoButton, role: .action(.redo))

        if !document {
            let drawer = CaptureToolButton(action: .style, name: L("更多工具"), symbol: "square.grid.2x2")
            drawer.setButtonType(.pushOnPushOff)
            drawer.tooltipInfo = CaptureTooltipInfo(
                title: L("更多工具"),
                subtitle: L("取字 / 翻译 / 扫码 / 长截图 / 抠图 / 美化 / 标尺")
            )
            registerControl(drawer, role: .drawerToggle)
            drawerButton = drawer

            let pin = CaptureToolButton(action: .pin, name: L("贴到屏幕"), symbol: "pin")
            pin.tooltipInfo = CaptureTooltipInfo(title: L("贴到屏幕"), shortcut: "F3")
            registerControl(pin, role: .action(.pin))
            pinButton = pin

            let save = CaptureToolButton(action: .save, name: L("保存 PNG…"), symbol: "square.and.arrow.down")
            save.tooltipInfo = CaptureTooltipInfo(title: L("保存 PNG…"), shortcut: "⌘S", subtitle: L("⇧⌘S 另存为"))
            registerControl(save, role: .action(.save))
            saveButton = save

            let cancel = CaptureToolButton(action: .cancel, name: L("取消"), symbol: "xmark")
            cancel.tooltipInfo = CaptureTooltipInfo(title: L("取消"), shortcut: "Esc")
            registerControl(cancel, role: .action(.cancel))
            cancelButton = cancel

            let copy = CaptureToolButton(action: .copy, name: L("复制图片"), symbol: "checkmark")
            copy.tooltipInfo = CaptureTooltipInfo(title: L("复制图片"), shortcut: "Enter")
            registerControl(copy, role: .action(.copy))
            copyButton = copy
        }
    }

    private func buildSecondaryControls() {
        let shapeKinds: [CaptureMark.Kind] = [.rectangle, .ellipse, .polygon, .spotlight]
        shapeSubButtons = shapeKinds.map { kind in
            let button = makeSubToolButton(action: .tool(kind), title: kind.title, symbol: kind.symbol, shortcut: kind.shortcutHint)
            registerControl(button, role: .shapeSub(kind))
            return (kind, button)
        }

        let lineKinds: [CaptureMark.Kind] = [.arrow, .line]
        lineSubButtons = lineKinds.map { kind in
            let button = makeSubToolButton(action: .tool(kind), title: kind.title, symbol: kind.symbol, shortcut: kind.shortcutHint)
            registerControl(button, role: .lineSub(kind))
            return (kind, button)
        }

        let brushKinds: [CaptureMark.Kind] = [.pen, .highlighter]
        brushSubButtons = brushKinds.map { kind in
            let button = makeSubToolButton(action: .tool(kind), title: kind.title, symbol: kind.symbol, shortcut: kind.shortcutHint)
            registerControl(button, role: .brushSub(kind))
            return (kind, button)
        }

        let privacyModes: [PrivacyMode] = [.pixelate, .blur, .cover, .redact]
        privacySubButtons = privacyModes.map { mode in
            let action: Action = mode == .redact ? .redact : .tool(mode == .cover ? .cover : .mosaic)
            let button = makeSubToolButton(action: action, title: mode.title, symbol: mode.symbol, shortcut: mode.shortcut)
            registerControl(button, role: .privacySub(mode))
            return (mode, button)
        }

        lineModeButtons = AnnotationLineMode.allCases.map { mode in
            let button = makeSubToolButton(action: .style, title: mode.title, symbol: mode.symbol, shortcut: nil)
            registerControl(button, role: .lineMode(mode))
            return (mode, button)
        }

        endsButton.setButtonType(.momentaryPushIn)
        registerControl(endsButton, role: .action(.lineEnds))

        headButton.setButtonType(.momentaryPushIn)
        registerControl(headButton, role: .action(.arrowHead))

        redactionStyleButtons = CaptureRedaction.RedactionStyle.allCases.map { mode in
            let button = makeSubToolButton(action: .style, title: mode.title, symbol: mode.symbol, shortcut: nil)
            button.tooltipInfo = CaptureTooltipInfo(title: "\(L("打码样式")) · \(mode.title)")
            registerControl(button, role: .redactionStyle(mode))
            return (mode, button)
        }

        let redactAll = CapturePillButton(symbol: "checkmark.shield", title: L("全部打码"), accessibilityTitle: L("一键全部打码"))
        redactAll.tooltipInfo = CaptureTooltipInfo(title: L("一键全部打码"))
        registerControl(redactAll, role: .action(.redactAll))
        redactAllButton = redactAll

        spotlightShadeButtons = AnnotationSpotlightStyle.Shade.allCases.map { shade in
            let button = CapturePillButton(symbol: nil, title: "\(shade.rawValue)%", accessibilityTitle: shade.title)
            button.setButtonType(.pushOnPushOff)
            button.tooltipInfo = CaptureTooltipInfo(title: shade.title)
            registerControl(button, role: .spotlightShade(shade))
            return (shade, button)
        }

        let mosaicSizes: [CGFloat] = [5.5, 8, 10.5, 13.5]
        mosaicLevelButtons = zip(AnnotationMosaicStyle.Level.allCases, mosaicSizes).map { level, size in
            let button = CaptureDotButton(dotSize: size, isGrid: true, title: level.title)
            button.tooltipInfo = CaptureTooltipInfo(title: level.title)
            registerControl(button, role: .mosaicLevel(level))
            return (level, button)
        }

        let strokeSizes: [CGFloat] = [4.5, 7, 10, 13.5]
        strokeWidthButtons = zip(AnnotationStroke.Width.allCases, strokeSizes).map { width, size in
            let button = CaptureDotButton(dotSize: size, isGrid: false, title: width.title)
            button.tooltipInfo = CaptureTooltipInfo(title: width.title)
            registerControl(button, role: .strokeWidth(width))
            return (width, button)
        }

        fontSizeButtons = AnnotationLettering.Size.allCases.map { size in
            let button = CapturePillButton(symbol: nil, title: "\(size.rawValue)", accessibilityTitle: size.title)
            button.setButtonType(.pushOnPushOff)
            button.tooltipInfo = CaptureTooltipInfo(title: size.title)
            registerControl(button, role: .fontSize(size))
            return (size, button)
        }

        boldButton.setButtonType(.pushOnPushOff)
        boldButton.tooltipInfo = CaptureTooltipInfo(title: L("粗体"))
        registerControl(boldButton, role: .textBold)

        textBackgroundButton.setButtonType(.pushOnPushOff)
        textBackgroundButton.tooltipInfo = CaptureTooltipInfo(title: L("文字底框"))
        registerControl(textBackgroundButton, role: .textBackground)

        alignmentButtons = AnnotationTextFormat.Alignment.allCases.map { alignment in
            let button = makeSubToolButton(action: .style, title: alignment.title, symbol: alignment.symbol, shortcut: nil)
            registerControl(button, role: .textAlignment(alignment))
            return (alignment, button)
        }

        colorSwatchButtons = AnnotationColor.allCases.map { color in
            let button = CaptureSwatchButton(color: color)
            button.tooltipInfo = CaptureTooltipInfo(title: color.title)
            registerControl(button, role: .colorSwatch(color))
            return (color, button)
        }

        if !document {
            let drawerSpecs: [(Action, String, String, String, String?)] = [
                (.ocr, "doc.text.viewfinder", L("取字"), L("识别选区文字"), "⇧C"),
                (.translate, "character.book.closed", L("翻译"), L("截图翻译"), "⇧T"),
                (.barcode, "qrcode.viewfinder", L("扫码"), L("识别二维码"), nil),
                (.scroll, "arrow.up.and.down.text.horizontal", L("长截图"), L("长截图"), "⌘L"),
                (.cutout, "scissors", L("抠图"), L("一键抠图（去背景）"), nil),
                (.beautify, "sparkles", L("美化"), L("美化并复制"), nil),
                (.ruler, "ruler", L("标尺"), L("像素测量"), "M"),
                (.anchors, "point.3.connected.trianglepath.dotted", L("锚点"), L("锚点选区"), "P"),
            ]
            drawerToolButtons = drawerSpecs.map { action, symbol, shortTitle, fullTitle, shortcut in
                let button = CapturePillButton(symbol: symbol, title: shortTitle, accessibilityTitle: fullTitle)
                if action == .ruler { button.setButtonType(.pushOnPushOff) }
                button.tooltipInfo = CaptureTooltipInfo(title: fullTitle, shortcut: shortcut)
                registerControl(button, role: .drawerAction(action))
                return (action, button)
            }

            let badge = CaptureToolbarBadgeView(title: L("像素测量中"))
            registerControl(badge)
            rulerStatusBadge = badge

            let exitRuler = CapturePillButton(symbol: "xmark", title: L("退出标尺"), accessibilityTitle: L("退出像素测量"))
            exitRuler.tooltipInfo = CaptureTooltipInfo(title: L("退出像素测量"), shortcut: "Esc")
            registerControl(exitRuler, role: .exitRuler)
            exitRulerButton = exitRuler
        }
    }

    private func makeSubToolButton(action: Action, title: String, symbol: String, shortcut: String?) -> CaptureToolButton {
        let button = CaptureToolButton(action: action, name: title, symbol: symbol, side: ToolbarMetrics.secondaryIcon)
        button.setButtonType(.pushOnPushOff)
        button.tooltipInfo = CaptureTooltipInfo(title: title, shortcut: shortcut)
        return button
    }

    // MARK: - Public Controls

    func dismissHoverTooltip() {
        if let window {
            CaptureTooltipHost.existing(for: window)?.hideIfDescendant(of: self, allowInstantSwitch: false)
        }
    }

    func closeDrawer() {
        guard isToolsDrawerOpen else { return }
        isToolsDrawerOpen = false
        drawerButton?.select(false)
        dismissHoverTooltip()
        refit()
        onLayoutChanged?()
    }

    func setPrimaryRowOnTop(_ onTop: Bool) {
        guard primaryRowOnTop != onTop else { return }
        primaryRowOnTop = onTop
        refit()
    }

    private func refit() {
        guard let width = availableWidth else { return }
        availableWidth = nil
        fit(within: width)
    }

    // MARK: - State & Layout Resolution

    private var activeGroup: ToolGroup? {
        if redactionActive { return .privacy }
        guard let tool = currentTool else { return nil }
        switch tool {
        case .rectangle, .ellipse, .polygon, .spotlight: return .shape
        case .arrow, .line: return .lineArrow
        case .pen, .highlighter: return .brush
        case .mosaic, .cover: return .privacy
        case .text: return .text
        case .number: return .number
        }
    }

    private var activeStyleKind: SecondaryStyleKind? {
        if let style {
            switch style {
            case .stroke: return .stroke
            case .spotlight: return .spotlight
            case .mosaic: return .mosaic
            case .fill: return .fill
            case .lettering(_, let format): return format != nil ? .text : .number
            }
        }
        guard let tool = currentTool else { return nil }
        switch tool {
        case .spotlight: return .spotlight
        case .mosaic: return .mosaic
        case .cover: return .fill
        case .text: return .text
        case .number: return .number
        default: return .stroke
        }
    }

    private var secondaryLayoutKey: SecondaryLayoutKey {
        let group = activeGroup
        let hasHead = lineStyle.map { $0.ends != .none || currentTool == .arrow } ?? false
        return SecondaryLayoutKey(
            styleOnly: styleOnly,
            drawerOpen: isToolsDrawerOpen && !document,
            isMeasuring: isMeasuring && !document,
            redactionActive: redactionActive,
            activeGroup: group,
            tool: currentTool,
            styleKind: activeStyleKind,
            hasLineStyle: lineStyle != nil,
            hasLineMode: lineMode != nil,
            hasHeadButton: hasHead,
            allowsPolyline: allowsPolyline,
            status: status
        )
    }

    private func isDrawerActionVisible(_ action: Action) -> Bool {
        switch action {
        case .translate: return capabilities.translate
        case .barcode: return capabilities.barcode
        case .scroll: return capabilities.scroll
        case .cutout: return capabilities.cutout
        case .beautify: return capabilities.beautify
        default: return true
        }
    }

    private func primaryGroups() -> [[NSView]] {
        var result: [[NSView]] = []
        if let selectButton {
            result.append([selectButton])
        }
        result.append([
            shapeGroupButton,
            lineArrowGroupButton,
            brushGroupButton,
            privacyGroupButton,
            textGroupButton,
            numberGroupButton,
        ])
        result.append([undoButton, redoButton])
        if !document {
            if let drawerButton {
                result.append([drawerButton])
            }
            var outputs: [NSView] = []
            if capabilities.pin, let pinButton { outputs.append(pinButton) }
            if let saveButton { outputs.append(saveButton) }
            if let cancelButton { outputs.append(cancelButton) }
            if let copyButton { outputs.append(copyButton) }
            if !outputs.isEmpty { result.append(outputs) }
        }
        return result
    }

    private func secondaryGroups() -> [[NSView]] {
        if styleOnly { return [] }
        if isToolsDrawerOpen, !document {
            let visible = drawerToolButtons.compactMap { action, button in
                isDrawerActionVisible(action) ? button : nil
            }
            return visible.isEmpty ? [] : [visible]
        }
        if isMeasuring, !document {
            var group: [NSView] = []
            if let rulerStatusBadge { group.append(rulerStatusBadge) }
            if let exitRulerButton { group.append(exitRulerButton) }
            return group.isEmpty ? [] : [group]
        }

        var groups: [[NSView]] = []
        if let group = activeGroup {
            switch group {
            case .shape:
                groups.append(shapeSubButtons.map(\.1))
            case .lineArrow:
                groups.append(lineSubButtons.map(\.1))
                if lineMode != nil {
                    let modes = lineModeButtons.compactMap { mode, button -> NSView? in
                        (allowsPolyline || mode != .polyline) ? button : nil
                    }
                    if !modes.isEmpty { groups.append(modes) }
                }
            case .brush:
                groups.append(brushSubButtons.map(\.1))
            case .privacy:
                let items = privacySubButtons.compactMap { mode, button -> NSView? in
                    (mode != .redact || (!document && capabilities.redact)) ? button : nil
                }
                if !items.isEmpty { groups.append(items) }
            case .text, .number:
                break
            }
        }

        if redactionActive {
            groups.append(redactionStyleButtons.map(\.1))
            if let redactAllButton { groups.append([redactAllButton]) }
            return groups
        }

        if let lineStyle {
            var arrowControls: [NSView] = [endsButton]
            if lineStyle.ends != .none || currentTool == .arrow {
                arrowControls.append(headButton)
            }
            groups.append(arrowControls)
        }

        if let styleKind = activeStyleKind {
            switch styleKind {
            case .stroke:
                groups.append(strokeWidthButtons.map(\.1))
                groups.append(colorSwatchButtons.map(\.1))
            case .spotlight:
                groups.append(spotlightShadeButtons.map(\.1))
            case .mosaic:
                if activeGroup != .privacy {
                    let mosaicModes = privacySubButtons.compactMap { mode, button -> NSView? in
                        (mode == .pixelate || mode == .blur) ? button : nil
                    }
                    if !mosaicModes.isEmpty { groups.append(mosaicModes) }
                }
                groups.append(mosaicLevelButtons.map(\.1))
            case .fill:
                groups.append(colorSwatchButtons.map(\.1))
            case .text:
                groups.append(fontSizeButtons.map(\.1))
                groups.append([boldButton, textBackgroundButton] + alignmentButtons.map(\.1))
                groups.append(colorSwatchButtons.map(\.1))
            case .number:
                groups.append(fontSizeButtons.map(\.1))
                groups.append(colorSwatchButtons.map(\.1))
            }
        }

        return groups
    }

    // MARK: - Layout Engine

    private struct CardPlacement {
        let cardIndex: Int
        let size: CGSize
        let itemFrames: [(NSView, CGRect)]
        let dividerFrames: [CGRect]
        let statusFrame: CGRect?
    }

    private func computeCardPlacement(
        cardIndex: Int,
        groups: [[NSView]],
        maxWidth: CGFloat,
        itemHeight: CGFloat,
        spacing: CGFloat,
        dividerHeight: CGFloat,
        includeStatus: Bool
    ) -> CardPlacement {
        let inset = ToolbarMetrics.inset
        let dividerGap = ToolbarMetrics.dividerMargin * 2 + 1
        let finiteLimit = maxWidth.isFinite ? max(inset * 2 + 40, maxWidth) : .greatestFiniteMagnitude
        let rightEdge = finiteLimit.isFinite ? max(inset + 32, finiteLimit - inset) : .greatestFiniteMagnitude

        var x = inset
        var y = inset
        var farthest = inset
        var itemFrames: [(NSView, CGRect)] = []
        var dividerFrames: [CGRect] = []

        func itemSize(for view: NSView) -> CGSize {
            if let pill = view as? CapturePillButton {
                return CGSize(width: pill.preferredWidth(height: itemHeight), height: itemHeight)
            }
            if let badge = view as? CaptureToolbarBadgeView {
                return CGSize(width: badge.preferredWidth(height: itemHeight), height: itemHeight)
            }
            if view is CaptureDotButton {
                return CGSize(width: ToolbarMetrics.dotWidth, height: itemHeight)
            }
            if view is CaptureSwatchButton {
                return CGSize(width: ToolbarMetrics.swatchWidth, height: itemHeight)
            }
            if let toolButton = view as? CaptureToolButton {
                return CGSize(width: toolButton.preferredSide, height: itemHeight)
            }
            return CGSize(width: itemHeight, height: itemHeight)
        }

        for group in groups where !group.isEmpty {
            let widths = group.map { itemSize(for: $0).width }
            let groupWidth = widths.reduce(0, +) + CGFloat(max(0, group.count - 1)) * spacing

            if x > inset {
                if x + dividerGap + groupWidth > rightEdge {
                    x = inset
                    y += itemHeight + spacing
                } else {
                    dividerFrames.append(CGRect(
                        x: x + ToolbarMetrics.dividerMargin,
                        y: y + (itemHeight - dividerHeight) / 2,
                        width: 1,
                        height: dividerHeight
                    ))
                    x += dividerGap
                }
            }

            for (idx, item) in group.enumerated() {
                let size = itemSize(for: item)
                if idx > 0 {
                    if x + spacing + size.width > rightEdge {
                        x = inset
                        y += itemHeight + spacing
                    } else {
                        x += spacing
                    }
                }
                itemFrames.append((item, CGRect(x: x, y: y, width: size.width, height: size.height)))
                x += size.width
                farthest = max(farthest, x)
            }
        }

        var cardWidth = max(inset * 2 + 24, farthest + inset)
        var bottom = (itemFrames.isEmpty ? inset : y + itemHeight + inset)
        var statusFrame: CGRect?

        if includeStatus, !statusLabel.isHidden {
            let font = statusLabel.font ?? .systemFont(ofSize: 13)
            let preferred = ceil((statusLabel.stringValue as NSString).size(withAttributes: [.font: font]).width)
            let idealCardWidth = preferred + 6 * inset
            if finiteLimit.isFinite {
                cardWidth = max(cardWidth, min(finiteLimit, idealCardWidth))
            } else {
                cardWidth = max(cardWidth, idealCardWidth)
            }
            let textWidth = max(1, cardWidth - 4 * inset)
            let textHeight = ceil(statusLabel.cell?.cellSize(
                forBounds: CGRect(x: 0, y: 0, width: textWidth, height: 140)
            ).height ?? 16)
            let statusY = itemFrames.isEmpty ? inset : bottom - 1
            statusFrame = CGRect(x: 2 * inset, y: statusY, width: textWidth, height: textHeight)
            bottom = statusY + textHeight + inset
        }

        return CardPlacement(
            cardIndex: cardIndex,
            size: CGSize(width: ceil(cardWidth), height: ceil(bottom)),
            itemFrames: itemFrames,
            dividerFrames: dividerFrames,
            statusFrame: statusFrame
        )
    }

    private func ensureDividerPool(count: Int) {
        while dividers.count < count {
            let divider = NSBox()
            divider.boxType = .separator
            divider.isHidden = true
            addSubview(divider)
            dividers.append(divider)
        }
    }

    func fit(within width: CGFloat) {
        guard width != availableWidth else { return }
        availableWidth = width

        dividers.forEach { $0.isHidden = true }
        cards.forEach { $0.isHidden = true }
        allManagedControls.forEach { $0.isHidden = true }

        if styleOnly {
            let compactGroups: [[NSView]] = [
                strokeWidthButtons.map(\.1),
                colorSwatchButtons.map(\.1),
            ]
            let placement = computeCardPlacement(
                cardIndex: 0,
                groups: compactGroups,
                maxWidth: width,
                itemHeight: ToolbarMetrics.secondaryHeight,
                spacing: ToolbarMetrics.secondarySpacing,
                dividerHeight: ToolbarMetrics.secondaryDividerHeight,
                includeStatus: true
            )
            applyPlacements([placement])
            return
        }

        let primary = computeCardPlacement(
            cardIndex: 0,
            groups: primaryGroups(),
            maxWidth: width,
            itemHeight: ToolbarMetrics.primaryButton,
            spacing: ToolbarMetrics.spacing,
            dividerHeight: ToolbarMetrics.dividerHeight,
            includeStatus: false
        )

        let secGroups = secondaryGroups()
        let hasSecondary = !secGroups.isEmpty || !statusLabel.isHidden
        var placements: [CardPlacement] = [primary]

        if hasSecondary {
            let secondary = computeCardPlacement(
                cardIndex: 1,
                groups: secGroups,
                maxWidth: width,
                itemHeight: ToolbarMetrics.secondaryHeight,
                spacing: ToolbarMetrics.secondarySpacing,
                dividerHeight: ToolbarMetrics.secondaryDividerHeight,
                includeStatus: true
            )
            if primaryRowOnTop || document {
                placements = [primary, secondary]
            } else {
                placements = [secondary, primary]
            }
        }

        applyPlacements(placements)
    }

    private func applyPlacements(_ placements: [CardPlacement]) {
        let totalDividers = placements.reduce(0) { $0 + $1.dividerFrames.count }
        ensureDividerPool(count: totalDividers)

        let widest = placements.map(\.size.width).max() ?? 0
        var top: CGFloat = 0
        var nextDividerIndex = 0

        for placement in placements {
            let cardX = floor((widest - placement.size.width) / 2)
            let cardY = top
            cards[placement.cardIndex].frame = CGRect(
                x: cardX,
                y: cardY,
                width: placement.size.width,
                height: placement.size.height
            )
            cards[placement.cardIndex].isHidden = false

            for (item, localFrame) in placement.itemFrames {
                item.frame = localFrame.offsetBy(dx: cardX, dy: cardY)
                item.isHidden = false
            }

            for localDivider in placement.dividerFrames {
                let divider = dividers[nextDividerIndex]
                divider.frame = localDivider.offsetBy(dx: cardX, dy: cardY)
                divider.isHidden = false
                nextDividerIndex += 1
            }

            if let localStatus = placement.statusFrame {
                statusLabel.frame = localStatus.offsetBy(dx: cardX, dy: cardY)
            }

            top = cardY + placement.size.height + ToolbarMetrics.cardGap
        }

        let totalHeight = max(0, top - ToolbarMetrics.cardGap)
        setFrameSize(CGSize(width: widest, height: totalHeight))
    }

    // MARK: - State Updates

    func update(tool: CaptureMark.Kind?, canUndo: Bool, canRedo: Bool, canScroll: Bool, hasMarks: Bool,
                redactionStatus: String? = nil, hasPolygon: Bool = false,
                anchorStatus: String? = nil, pathStatus: String? = nil, canRemoveAnchor: Bool = false,
                style: AnnotationStyle? = nil, lineStyle: AnnotationLineStyle? = nil,
                lineMode: AnnotationLineMode? = nil, allowsPolyline: Bool = false, styleOnly: Bool = false,
                isMeasuring: Bool = false,
                redactionStyle: CaptureRedaction.RedactionStyle = .solid,
                canRedactAll: Bool = false) {
        let status = anchorStatus ?? pathStatus ?? redactionStatus
        let nextRedactionActive = redactionStatus != nil

        let prevKey = secondaryLayoutKey

        let toolChanged = lastTool != tool
        let startedMeasuring = !lastMeasuring && isMeasuring
        let startedRedaction = !lastRedactionActive && nextRedactionActive
        lastTool = tool
        lastMeasuring = isMeasuring
        lastRedactionActive = nextRedactionActive

        if isToolsDrawerOpen && (toolChanged || startedMeasuring || startedRedaction) {
            isToolsDrawerOpen = false
        }

        self.currentTool = tool
        self.style = style
        self.lineStyle = lineStyle
        self.lineMode = lineMode
        self.allowsPolyline = allowsPolyline
        self.redactionActive = nextRedactionActive
        self.isMeasuring = isMeasuring
        self.redactionStyle = redactionStyle
        self.canRedactAll = canRedactAll
        self.status = status
        self.styleOnly = styleOnly
        self.lastCanScroll = canScroll
        self.lastHasMarks = hasMarks
        self.lastHasPolygon = hasPolygon
        self.lastAnchorStatus = anchorStatus
        self.lastPathStatus = pathStatus

        if case .mosaic(let mosaic) = style {
            lastMosaicMode = mosaic.mode
            lastMosaicLevel = mosaic.level
        }

        // 同步各工具组最近使用的子工具与图标。
        if nextRedactionActive && !document && capabilities.redact {
            rememberedPrivacy = .redact
        } else if let tool {
            switch tool {
            case .rectangle, .ellipse, .polygon, .spotlight:
                rememberedShape = tool
            case .arrow, .line:
                rememberedLine = tool
            case .pen, .highlighter:
                rememberedBrush = tool
            case .cover:
                rememberedPrivacy = .cover
            case .mosaic:
                if let pendingMosaicMode {
                    rememberedPrivacy = pendingMosaicMode == .blur ? .blur : .pixelate
                } else if case .mosaic(let mosaic) = style {
                    rememberedPrivacy = mosaic.mode == .blur ? .blur : .pixelate
                } else {
                    rememberedPrivacy = lastMosaicMode == .blur ? .blur : .pixelate
                }
            case .text, .number:
                break
            }
        }
        if rememberedPrivacy == .redact && (document || !capabilities.redact) {
            rememberedPrivacy = .pixelate
        }

        statusLabel.stringValue = status ?? ""
        statusLabel.isHidden = status == nil

        syncGroupButtons()
        syncPrimaryState(
            canUndo: canUndo,
            canRedo: canRedo,
            hasPolygon: hasPolygon,
            anchorStatus: anchorStatus,
            pathStatus: pathStatus,
            canRemoveAnchor: canRemoveAnchor
        )
        syncSecondaryState(
            canScroll: canScroll,
            hasMarks: hasMarks,
            hasPolygon: hasPolygon,
            anchorStatus: anchorStatus,
            pathStatus: pathStatus
        )

        let nextKey = secondaryLayoutKey
        if prevKey != nextKey {
            refit()
            onLayoutChanged?()
        }
    }

    private func syncGroupButtons() {
        let group = activeGroup

        shapeGroupButton.setGlyph(rememberedShape.symbol)
        shapeGroupButton.select(group == .shape)
        shapeGroupButton.tooltipInfo = CaptureTooltipInfo(
            title: "\(L("形状标注")) · \(rememberedShape.title)",
            shortcut: rememberedShape.shortcutHint,
            subtitle: L("含矩形、椭圆、多边形、聚光灯")
        )
        shapeGroupButton.setAccessibilityValue(rememberedShape.title)

        lineArrowGroupButton.setGlyph(rememberedLine.symbol)
        lineArrowGroupButton.select(group == .lineArrow)
        lineArrowGroupButton.tooltipInfo = CaptureTooltipInfo(
            title: "\(L("线条标注")) · \(rememberedLine.title)",
            shortcut: rememberedLine.shortcutHint,
            subtitle: L("含箭头、直线")
        )
        lineArrowGroupButton.setAccessibilityValue(rememberedLine.title)

        brushGroupButton.setGlyph(rememberedBrush.symbol)
        brushGroupButton.select(group == .brush)
        brushGroupButton.tooltipInfo = CaptureTooltipInfo(
            title: "\(L("画笔标注")) · \(rememberedBrush.title)",
            shortcut: rememberedBrush.shortcutHint,
            subtitle: L("含画笔、荧光笔")
        )
        brushGroupButton.setAccessibilityValue(rememberedBrush.title)

        privacyGroupButton.setGlyph(rememberedPrivacy.symbol)
        privacyGroupButton.select(group == .privacy)
        let privacySubtitle = (!document && capabilities.redact)
            ? L("含马赛克、模糊、实心遮挡、智能打码")
            : L("含马赛克、模糊、实心遮挡")
        privacyGroupButton.tooltipInfo = CaptureTooltipInfo(
            title: "\(L("遮挡与打码")) · \(rememberedPrivacy.title)",
            shortcut: rememberedPrivacy.shortcut,
            subtitle: privacySubtitle
        )
        privacyGroupButton.setAccessibilityValue(rememberedPrivacy.title)

        textGroupButton.select(group == .text)
        textGroupButton.tooltipInfo = CaptureTooltipInfo(
            title: CaptureMark.Kind.text.title,
            shortcut: CaptureMark.Kind.text.shortcutHint
        )

        numberGroupButton.select(group == .number)
        numberGroupButton.tooltipInfo = CaptureTooltipInfo(
            title: CaptureMark.Kind.number.title,
            shortcut: CaptureMark.Kind.number.shortcutHint
        )
    }

    private func syncPrimaryState(
        canUndo: Bool,
        canRedo: Bool,
        hasPolygon: Bool,
        anchorStatus: String?,
        pathStatus: String?,
        canRemoveAnchor: Bool
    ) {
        selectButton?.select(currentTool == nil && !redactionActive && !isMeasuring)

        let undoEnabled = anchorStatus == nil && pathStatus == nil ? canUndo : canRemoveAnchor
        undoButton.isEnabled = undoEnabled
        let undoBase = hasPolygon ? L("撤销") : L("撤销标注")
        let undoName = pathStatus != nil ? L("撤回节点") : (anchorStatus == nil ? undoBase : L("撤回锚点"))
        undoButton.setAccessibilityLabel(undoName)
        undoButton.tooltipInfo = CaptureTooltipInfo(title: undoName, shortcut: "⌘Z")

        let redoEnabled = anchorStatus == nil && pathStatus == nil && canRedo
        redoButton.isEnabled = redoEnabled
        let redoName = hasPolygon ? L("重做") : L("重做标注")
        redoButton.setAccessibilityLabel(redoName)
        redoButton.tooltipInfo = CaptureTooltipInfo(title: redoName, shortcut: "⇧⌘Z")

        drawerButton?.select(isToolsDrawerOpen)
        let normalEnabled = anchorStatus == nil
        drawerButton?.isEnabled = normalEnabled
        pinButton?.isEnabled = normalEnabled
        saveButton?.isEnabled = normalEnabled
        copyButton?.isEnabled = normalEnabled
    }

    private func syncSecondaryState(
        canScroll: Bool,
        hasMarks: Bool,
        hasPolygon: Bool,
        anchorStatus: String?,
        pathStatus: String?
    ) {
        for (kind, button) in shapeSubButtons {
            button.select(currentTool == kind)
        }
        for (kind, button) in lineSubButtons {
            button.select(currentTool == kind)
        }
        for (kind, button) in brushSubButtons {
            button.select(currentTool == kind)
        }
        let activeMosaicMode: AnnotationMosaicStyle.Mode? = {
            if case .mosaic(let mosaic) = style { return mosaic.mode }
            return currentTool == .mosaic ? lastMosaicMode : nil
        }()
        for (mode, button) in privacySubButtons {
            let selected: Bool
            switch mode {
            case .pixelate: selected = !redactionActive && (currentTool == .mosaic || activeMosaicMode == .pixelate) && activeMosaicMode != .blur
            case .blur: selected = !redactionActive && activeMosaicMode == .blur
            case .cover: selected = !redactionActive && currentTool == .cover
            case .redact: selected = redactionActive
            }
            button.select(selected)
        }

        for (mode, button) in lineModeButtons {
            button.select(lineMode == mode)
        }

        if let lineStyle {
            endsButton.setGlyph(lineStyle.ends.symbol)
            endsButton.setAccessibilityValue(lineStyle.ends.title)
            endsButton.tooltipInfo = CaptureTooltipInfo(
                title: "\(L("箭头位置")) · \(lineStyle.ends.title)",
                subtitle: L("点击切换起点 / 终点 / 双向 / 无箭头")
            )
            headButton.setGlyph(lineStyle.head.symbol)
            headButton.setAccessibilityValue(lineStyle.head.title)
            headButton.tooltipInfo = CaptureTooltipInfo(
                title: "\(L("箭头样式")) · \(lineStyle.head.title)",
                subtitle: L("点击切换实心 / 空心 / 开口箭头")
            )
        }

        for (mode, button) in redactionStyleButtons {
            button.select(redactionStyle == mode)
        }
        if let redactAllButton {
            redactAllButton.isEnabled = canRedactAll
            redactAllButton.tooltipInfo = CaptureTooltipInfo(
                title: L("一键全部打码"),
                subtitle: canRedactAll ? nil : L("暂无可打码的敏感信息")
            )
        }

        let currentShade: AnnotationSpotlightStyle.Shade? = {
            if case .spotlight(let spotlight) = style { return spotlight.shade }
            return currentTool == .spotlight ? .medium : nil
        }()
        for (shade, button) in spotlightShadeButtons {
            button.select(currentShade == shade)
        }

        let currentMosaicLevel: AnnotationMosaicStyle.Level? = {
            if case .mosaic(let mosaic) = style { return mosaic.level }
            return currentTool == .mosaic ? lastMosaicLevel : nil
        }()
        for (level, button) in mosaicLevelButtons {
            button.select(currentMosaicLevel == level)
        }

        let currentStroke: AnnotationStroke? = {
            if case .stroke(let stroke) = style { return stroke }
            return currentTool?.usesStroke == true ? AnnotationStroke() : nil
        }()
        for (width, button) in strokeWidthButtons {
            button.select(currentStroke?.width == width)
        }

        let currentLettering: (AnnotationLettering, AnnotationTextFormat?)? = {
            if case .lettering(let lettering, let format) = style { return (lettering, format) }
            if currentTool == .text { return (AnnotationLettering(color: .black), AnnotationTextFormat()) }
            if currentTool == .number { return (AnnotationLettering(color: .red), nil) }
            return nil
        }()
        for (size, button) in fontSizeButtons {
            button.select(currentLettering?.0.size == size)
        }
        if let format = currentLettering?.1 {
            boldButton.select(format.bold)
            textBackgroundButton.select(format.showsBackground)
            for (alignment, button) in alignmentButtons {
                button.select(format.alignment == alignment)
            }
        }

        let activeColor: AnnotationColor? = {
            if let styleColor = style?.color { return styleColor }
            if let stroke = currentStroke { return stroke.color }
            if let lettering = currentLettering { return lettering.0.color }
            if currentTool == .cover { return .black }
            return nil
        }()
        for (color, button) in colorSwatchButtons {
            button.select(activeColor == color)
        }

        for (action, button) in drawerToolButtons {
            switch action {
            case .scroll:
                button.isEnabled = canScroll
                let reason: String?
                if canScroll {
                    reason = nil
                } else if hasPolygon {
                    reason = L("长截图需要矩形选区")
                } else if hasMarks {
                    reason = L("先撤销标注，再开始长截图")
                } else {
                    reason = L("请调整选区大小后再开始长截图")
                }
                button.tooltipInfo = CaptureTooltipInfo(title: L("长截图"), shortcut: "⌘L", subtitle: reason)
            case .anchors:
                let enabled = !hasMarks && anchorStatus == nil && pathStatus == nil
                button.isEnabled = enabled
                let reason = hasMarks ? L("先撤销标注，再切换锚点选区") : nil
                button.tooltipInfo = CaptureTooltipInfo(title: L("锚点选区"), shortcut: "P", subtitle: reason)
            case .ruler:
                button.isEnabled = anchorStatus == nil
                button.select(isMeasuring)
            default:
                button.isEnabled = anchorStatus == nil
            }
        }
    }

    // MARK: - Actions

    @objc private func controlClicked(_ sender: NSControl) {
        guard let role = controlRoles[ObjectIdentifier(sender)] else { return }
        dismissHoverTooltip()

        switch role {
        case .action(let action):
            handleActionClick(action, sender: sender)

        case .toolGroup(let group):
            handleGroupClick(group)

        case .shapeSub(let kind):
            rememberedShape = kind
            if currentTool != kind { perform?(.tool(kind)) }
            resyncVisualSelections()

        case .lineSub(let kind):
            rememberedLine = kind
            if currentTool != kind { perform?(.tool(kind)) }
            resyncVisualSelections()

        case .brushSub(let kind):
            rememberedBrush = kind
            if currentTool != kind { perform?(.tool(kind)) }
            resyncVisualSelections()

        case .privacySub(let mode):
            handlePrivacySubClick(mode)
            resyncVisualSelections()

        case .lineMode(let mode):
            changeLineMode?(mode)
            resyncVisualSelections()

        case .redactionStyle(let mode):
            changeRedactionStyle?(mode)
            resyncVisualSelections()

        case .spotlightShade(let shade):
            changeStyle?(.spotlight(AnnotationSpotlightStyle(shade: shade)))
            resyncVisualSelections()

        case .mosaicLevel(let level):
            lastMosaicLevel = level
            if case .mosaic(var mosaic) = style {
                mosaic.level = level
                changeStyle?(.mosaic(mosaic))
            } else {
                changeStyle?(.mosaic(AnnotationMosaicStyle(mode: lastMosaicMode, level: level)))
            }
            resyncVisualSelections()

        case .strokeWidth(let width):
            if case .stroke(var stroke) = style {
                stroke.width = width
                changeStyle?(.stroke(stroke))
            } else if currentTool?.usesStroke == true {
                changeStyle?(.stroke(AnnotationStroke(color: .red, width: width)))
            }
            resyncVisualSelections()

        case .fontSize(let size):
            if case .lettering(var lettering, let format) = style {
                lettering.size = size
                changeStyle?(.lettering(lettering, text: format))
            } else if currentTool == .text {
                changeStyle?(.lettering(AnnotationLettering(color: .black, size: size), text: AnnotationTextFormat()))
            } else if currentTool == .number {
                changeStyle?(.lettering(AnnotationLettering(color: .red, size: size), text: nil))
            }
            resyncVisualSelections()

        case .textBold:
            if case .lettering(let lettering, var format?) = style {
                format.bold.toggle()
                changeStyle?(.lettering(lettering, text: format))
            } else if currentTool == .text {
                var format = AnnotationTextFormat()
                format.bold = true
                changeStyle?(.lettering(AnnotationLettering(color: .black), text: format))
            }
            resyncVisualSelections()

        case .textBackground:
            if case .lettering(let lettering, var format?) = style {
                format.showsBackground.toggle()
                changeStyle?(.lettering(lettering, text: format))
            } else if currentTool == .text {
                var format = AnnotationTextFormat()
                format.showsBackground = false
                changeStyle?(.lettering(AnnotationLettering(color: .black), text: format))
            }
            resyncVisualSelections()

        case .textAlignment(let alignment):
            if case .lettering(let lettering, var format?) = style {
                format.alignment = alignment
                changeStyle?(.lettering(lettering, text: format))
            } else if currentTool == .text {
                var format = AnnotationTextFormat()
                format.alignment = alignment
                changeStyle?(.lettering(AnnotationLettering(color: .black), text: format))
            }
            resyncVisualSelections()

        case .colorSwatch(let color):
            applyColor(color)
            resyncVisualSelections()

        case .drawerToggle:
            isToolsDrawerOpen.toggle()
            drawerButton?.select(isToolsDrawerOpen)
            refit()
            onLayoutChanged?()

        case .drawerAction(let action):
            if isToolsDrawerOpen {
                isToolsDrawerOpen = false
                drawerButton?.select(false)
                refit()
                onLayoutChanged?()
            }
            perform?(action)

        case .exitRuler:
            perform?(.select)
        }
    }

    private func handleActionClick(_ action: Action, sender: NSControl) {
        switch action {
        case .style:
            let menu = makeStyleMenu()
            menu.popUp(positioning: nil, at: CGPoint(x: sender.frame.minX, y: sender.frame.maxY + 4), in: self)
        case .lineEnds:
            let menu = makeLineEndsMenu()
            menu.popUp(positioning: nil, at: CGPoint(x: sender.frame.minX, y: sender.frame.maxY + 4), in: self)
        case .arrowHead:
            let menu = makeArrowHeadMenu()
            menu.popUp(positioning: nil, at: CGPoint(x: sender.frame.minX, y: sender.frame.maxY + 4), in: self)
        default:
            perform?(action)
        }
    }

    private func handleGroupClick(_ group: ToolGroup) {
        if isToolsDrawerOpen {
            isToolsDrawerOpen = false
            drawerButton?.select(false)
            if activeGroup == group {
                refit()
                onLayoutChanged?()
                return
            }
        }

        if activeGroup == group {
            perform?(.select)
            return
        }

        switch group {
        case .shape: perform?(.tool(rememberedShape))
        case .lineArrow: perform?(.tool(rememberedLine))
        case .brush: perform?(.tool(rememberedBrush))
        case .text: perform?(.tool(.text))
        case .number: perform?(.tool(.number))
        case .privacy:
            switch rememberedPrivacy {
            case .pixelate: activateMosaic(mode: .pixelate)
            case .blur: activateMosaic(mode: .blur)
            case .cover: perform?(.tool(.cover))
            case .redact:
                if !document && capabilities.redact {
                    perform?(.redact)
                } else {
                    activateMosaic(mode: .pixelate)
                }
            }
        }
    }

    private func handlePrivacySubClick(_ mode: PrivacyMode) {
        rememberedPrivacy = mode
        syncGroupButtons()
        switch mode {
        case .pixelate:
            if currentTool == nil, case .mosaic(var mosaic) = style {
                mosaic.mode = .pixelate
                changeStyle?(.mosaic(mosaic))
            } else {
                activateMosaic(mode: .pixelate)
            }
        case .blur:
            if currentTool == nil, case .mosaic(var mosaic) = style {
                mosaic.mode = .blur
                changeStyle?(.mosaic(mosaic))
            } else {
                activateMosaic(mode: .blur)
            }
        case .cover:
            if currentTool != .cover {
                perform?(.tool(.cover))
            }
        case .redact:
            if !document && capabilities.redact && !redactionActive {
                perform?(.redact)
            }
        }
    }

    private func activateMosaic(mode: AnnotationMosaicStyle.Mode) {
        rememberedPrivacy = mode == .blur ? .blur : .pixelate
        lastMosaicMode = mode
        if currentTool != .mosaic {
            pendingMosaicMode = mode
            perform?(.tool(.mosaic))
            pendingMosaicMode = nil
        }
        if case .mosaic(var current) = style {
            if current.mode != mode {
                current.mode = mode
                changeStyle?(.mosaic(current))
            }
        } else {
            changeStyle?(.mosaic(AnnotationMosaicStyle(mode: mode, level: lastMosaicLevel)))
        }
        syncGroupButtons()
    }

    private func resyncVisualSelections() {
        syncGroupButtons()
        syncSecondaryState(
            canScroll: lastCanScroll,
            hasMarks: lastHasMarks,
            hasPolygon: lastHasPolygon,
            anchorStatus: lastAnchorStatus,
            pathStatus: lastPathStatus
        )
    }

    private func applyColor(_ color: AnnotationColor) {
        if let style {
            switch style {
            case .stroke(var stroke):
                stroke.color = color
                changeStyle?(.stroke(stroke))
            case .lettering(var lettering, let format):
                lettering.color = color
                changeStyle?(.lettering(lettering, text: format))
            case .fill:
                changeStyle?(.fill(color))
            case .mosaic, .spotlight:
                break
            }
            return
        }
        if currentTool == .cover {
            changeStyle?(.fill(color))
        } else if currentTool == .text {
            changeStyle?(.lettering(AnnotationLettering(color: color), text: AnnotationTextFormat()))
        } else if currentTool == .number {
            changeStyle?(.lettering(AnnotationLettering(color: color), text: nil))
        } else if currentTool?.usesStroke == true {
            changeStyle?(.stroke(AnnotationStroke(color: color)))
        }
    }

    // MARK: - Menus (Preserved for Line Controls & Unit Tests)

    func makeLineEndsMenu() -> NSMenu {
        let menu = NSMenu(title: L("箭头位置"))
        for ends in AnnotationLineStyle.Ends.allCases {
            let item = NSMenuItem(title: ends.title, action: #selector(chooseLineEnds(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ends
            item.state = ends == lineStyle?.ends ? .on : .off
            item.image = NSImage(systemSymbolName: ends.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    func makeArrowHeadMenu() -> NSMenu {
        let menu = NSMenu(title: L("箭头样式"))
        for head in AnnotationLineStyle.Head.allCases {
            let item = NSMenuItem(title: head.title, action: #selector(chooseArrowHead(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = head
            item.state = head == lineStyle?.head ? .on : .off
            item.image = NSImage(systemSymbolName: head.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseLineEnds(_ sender: NSMenuItem) {
        guard var lineStyle, let ends = sender.representedObject as? AnnotationLineStyle.Ends else { return }
        lineStyle.ends = ends
        changeLineStyle?(lineStyle)
    }

    @objc private func chooseArrowHead(_ sender: NSMenuItem) {
        guard var lineStyle, let head = sender.representedObject as? AnnotationLineStyle.Head else { return }
        lineStyle.head = head
        changeLineStyle?(lineStyle)
    }

    func makeRedactionStyleMenu() -> NSMenu {
        let menu = NSMenu(title: L("打码样式"))
        menu.addItem(.sectionHeader(title: L("打码样式")))
        for mode in CaptureRedaction.RedactionStyle.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(chooseRedactionStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            item.state = mode == redactionStyle ? .on : .off
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseRedactionStyle(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? CaptureRedaction.RedactionStyle else { return }
        changeRedactionStyle?(mode)
    }

    func makeStyleMenu() -> NSMenu {
        let menu = NSMenu(title: L("标注样式"))
        guard let style else {
            return redactionActive ? makeRedactionStyleMenu() : menu
        }
        if case .mosaic(let mosaic) = style {
            menu.addItem(.sectionHeader(title: L("打码样式")))
            for mode in AnnotationMosaicStyle.Mode.allCases {
                let item = NSMenuItem(title: mode.title, action: #selector(chooseMosaicMode(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode
                item.state = mode == mosaic.mode ? .on : .off
                item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: L("打码强度")))
            for level in AnnotationMosaicStyle.Level.allCases {
                let item = NSMenuItem(title: level.title, action: #selector(chooseMosaicLevel(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = level
                item.state = level == mosaic.level ? .on : .off
                menu.addItem(item)
            }
            return menu
        }
        if case .spotlight(let spotlight) = style {
            menu.addItem(.sectionHeader(title: L("遮罩深浅")))
            for shade in AnnotationSpotlightStyle.Shade.allCases {
                let item = NSMenuItem(title: shade.title, action: #selector(chooseSpotlightShade(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = shade
                item.state = shade == spotlight.shade ? .on : .off
                menu.addItem(item)
            }
            return menu
        }
        if case .lettering(_, let format?) = style {
            addTextFormatItems(to: menu, format: format)
        }
        if let lineMode {
            menu.addItem(.sectionHeader(title: L("线型")))
            for mode in AnnotationLineMode.allCases where allowsPolyline || mode != .polyline {
                let item = NSMenuItem(title: mode.title, action: #selector(chooseLineMode(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode
                item.state = mode == lineMode ? .on : .off
                item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.addItem(.sectionHeader(title: L("颜色")))
        for color in AnnotationColor.allCases {
            let item = NSMenuItem(title: color.title, action: #selector(chooseColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = color
            item.state = color == style.color ? .on : .off
            item.image = NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
                let swatch = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
                NSColor(cgColor: color.ink)?.setFill()
                swatch.fill()
                NSColor.separatorColor.setStroke()
                swatch.stroke()
                return true
            }
            menu.addItem(item)
        }
        if case .fill = style { return menu }
        menu.addItem(.separator())
        if case .lettering(let lettering, _) = style {
            menu.addItem(.sectionHeader(title: L("字号")))
            for size in AnnotationLettering.Size.allCases {
                let item = NSMenuItem(title: size.title, action: #selector(chooseFontSize(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = size
                item.state = size == lettering.size ? .on : .off
                menu.addItem(item)
            }
            return menu
        }
        guard case .stroke(let stroke) = style else { return menu }
        menu.addItem(.sectionHeader(title: L("线宽")))
        for width in AnnotationStroke.Width.allCases {
            let item = NSMenuItem(title: width.title, action: #selector(chooseWidth(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = width
            item.state = width == stroke.width ? .on : .off
            item.image = NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
                NSColor.labelColor.setFill()
                let thickness = width.points
                NSBezierPath(roundedRect: CGRect(x: 1, y: rect.midY - thickness / 2, width: 14, height: thickness),
                             xRadius: thickness / 2, yRadius: thickness / 2).fill()
                return true
            }
            menu.addItem(item)
        }
        return menu
    }

    private func addTextFormatItems(to menu: NSMenu, format: AnnotationTextFormat) {
        func add(_ title: String, symbol: String, chosen: Bool, format: AnnotationTextFormat) {
            let item = NSMenuItem(title: title, action: #selector(chooseTextFormat(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = format
            item.state = chosen ? .on : .off
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }

        menu.addItem(.sectionHeader(title: L("文字对齐")))
        for alignment in AnnotationTextFormat.Alignment.allCases {
            var updated = format
            updated.alignment = alignment
            add(alignment.title, symbol: alignment.symbol, chosen: alignment == format.alignment, format: updated)
        }
        menu.addItem(.separator())
        var bold = format
        bold.bold.toggle()
        add(L("粗体"), symbol: "bold", chosen: format.bold, format: bold)
        var background = format
        background.showsBackground.toggle()
        add(L("文字底框"), symbol: "rectangle", chosen: format.showsBackground, format: background)
        menu.addItem(.separator())
    }

    @objc private func chooseTextFormat(_ sender: NSMenuItem) {
        guard let format = sender.representedObject as? AnnotationTextFormat,
              case .lettering(let lettering, _?) = style else { return }
        changeStyle?(.lettering(lettering, text: format))
    }

    @objc private func chooseLineMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? AnnotationLineMode, lineMode != nil else { return }
        changeLineMode?(mode)
    }

    @objc private func chooseColor(_ sender: NSMenuItem) {
        guard let color = sender.representedObject as? AnnotationColor else { return }
        applyColor(color)
    }

    @objc private func chooseMosaicMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? AnnotationMosaicStyle.Mode,
              case .mosaic(var mosaic) = style else { return }
        mosaic.mode = mode
        changeStyle?(.mosaic(mosaic))
    }

    @objc private func chooseMosaicLevel(_ sender: NSMenuItem) {
        guard let level = sender.representedObject as? AnnotationMosaicStyle.Level,
              case .mosaic(var mosaic) = style else { return }
        mosaic.level = level
        changeStyle?(.mosaic(mosaic))
    }

    @objc private func chooseSpotlightShade(_ sender: NSMenuItem) {
        guard let shade = sender.representedObject as? AnnotationSpotlightStyle.Shade,
              case .spotlight(var spotlight) = style else { return }
        spotlight.shade = shade
        changeStyle?(.spotlight(spotlight))
    }

    @objc private func chooseWidth(_ sender: NSMenuItem) {
        guard let width = sender.representedObject as? AnnotationStroke.Width,
              case .stroke(var stroke) = style else { return }
        stroke.width = width
        changeStyle?(.stroke(stroke))
    }

    @objc private func chooseFontSize(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? AnnotationLettering.Size,
              case .lettering(var lettering, let format) = style else { return }
        lettering.size = size
        changeStyle?(.lettering(lettering, text: format))
    }

    // MARK: - Hit Testing

    var visibleCardFrames: [CGRect] {
        guard !isHidden else { return [] }
        return cards.filter { !$0.isHidden }.map { convert($0.frame, to: superview) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard visibleCardFrames.contains(where: { $0.contains(point) }) else { return nil }
        let hit = super.hitTest(point)
        if styleOnly {
            return hit is CaptureHoverButton ? hit : nil
        }
        return hit
    }

    // 工具组之间的留白也属于工具条，点在这里不能重新框选底下的画面。
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
}

// MARK: - Hover Button Base

/// 截图工具和贴图关闭键在非激活面板里也要响应指针与自定义气泡提示。
@MainActor
class CaptureHoverButton: NSButton {
    private var tracking: NSTrackingArea?
    private(set) var hovered = false {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }

    var tooltipInfo: CaptureTooltipInfo? {
        didSet {
            if tooltipInfo != nil, super.toolTip != nil {
                super.toolTip = nil
            }
            if oldValue != tooltipInfo, hovered, let window {
                CaptureTooltipHost.existing(for: window)?.update(for: self, info: tooltipInfo)
            }
        }
    }

    override var toolTip: String? {
        get { super.toolTip }
        set { super.toolTip = tooltipInfo == nil ? newValue : nil }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var wantsUpdateLayer: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        if let window, !isHiddenOrHasHiddenAncestor {
            let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            hovered = inside
            if !inside {
                CaptureTooltipHost.existing(for: window)?.hide(for: self, allowInstantSwitch: false)
            }
        } else {
            hovered = false
            if let window {
                CaptureTooltipHost.existing(for: window)?.hide(for: self, allowInstantSwitch: false)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        if let info = tooltipInfo, let window, !isHiddenOrHasHiddenAncestor {
            CaptureTooltipHost.host(for: window).scheduleShow(for: self, info: info)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if let window {
            CaptureTooltipHost.existing(for: window)?.hide(for: self, allowInstantSwitch: true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let window {
            CaptureTooltipHost.existing(for: window)?.hide(for: self, allowInstantSwitch: false)
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let window {
            CaptureTooltipHost.existing(for: window)?.hide(for: self, allowInstantSwitch: false)
        }
        super.rightMouseDown(with: event)
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
        if let window {
            CaptureTooltipHost.existing(for: window)?.hide(for: self, allowInstantSwitch: false)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let oldWindow = window, oldWindow !== newWindow {
            CaptureTooltipHost.existing(for: oldWindow)?.hide(for: self, allowInstantSwitch: false)
        }
        if newWindow == nil {
            hovered = false
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

// MARK: - Toolbar Button Variants

@MainActor
private class CaptureToolbarButtonBase: CaptureHoverButton {
    let isPrimaryAction: Bool

    init(isPrimaryAction: Bool = false) {
        self.isPrimaryAction = isPrimaryAction
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .exterior
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func select(_ selected: Bool) {
        let next: NSControl.StateValue = selected ? .on : .off
        guard state != next else { return }
        state = next
        setAccessibilityValue(selected ? 1 : 0)
        needsDisplay = true
    }

    var facePath: NSBezierPath {
        NSBezierPath(roundedRect: bounds, xRadius: ToolbarMetrics.buttonRadius, yRadius: ToolbarMetrics.buttonRadius)
    }

    override func drawFocusRingMask() { facePath.fill() }

    func resolvedColors() -> (fill: NSColor, ink: NSColor) {
        let accent = NSColor.controlAccentColor
        if !isEnabled {
            return (.clear, .labelColor.withAlphaComponent(0.42))
        }
        if isPrimaryAction {
            let shade: CGFloat = isHighlighted ? 0.25 : hovered ? 0.13 : 0
            return (accent.shadow(withLevel: shade) ?? accent, .white)
        }
        if state == .on {
            return (accent.withAlphaComponent(isHighlighted ? 0.34 : hovered ? 0.25 : 0.17), accent)
        }
        return (NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.20 : hovered ? 0.11 : 0), .labelColor)
    }
}

@MainActor
private final class CaptureToolButton: CaptureToolbarButtonBase {
    private var glyph: String?
    private let hasDropdownIndicator: Bool
    let preferredSide: CGFloat

    init(action: CaptureToolbar.Action, name: String, symbol: String, side: CGFloat = ToolbarMetrics.primaryButton, dropdown: Bool = false) {
        let isCopy: Bool
        if case .copy = action { isCopy = true } else { isCopy = false }
        self.preferredSide = side
        self.hasDropdownIndicator = dropdown
        super.init(isPrimaryAction: isCopy)
        switch action {
        case .select, .tool, .redact, .ruler: setButtonType(.pushOnPushOff)
        default: setButtonType(.momentaryPushIn)
        }
        imagePosition = .imageOnly
        setGlyph(symbol)
        setAccessibilityLabel(name)
    }

    func setGlyph(_ symbol: String) {
        guard glyph != symbol else { return }
        glyph = symbol
        let pointSize: CGFloat = preferredSide <= 28 ? 13.5 : 15
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: isPrimaryAction ? .bold : .medium))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let (fill, ink) = resolvedColors()
        fill.setFill()
        facePath.fill()

        if let glyph = image?.withSymbolConfiguration(.init(paletteColors: [ink])) {
            let rect = CGRect(
                x: (bounds.width - glyph.size.width) / 2,
                y: (bounds.height - glyph.size.height) / 2,
                width: glyph.size.width,
                height: glyph.size.height
            )
            glyph.draw(
                in: backingAlignedRect(rect, options: [.alignMinXNearest, .alignMinYNearest, .alignWidthNearest, .alignHeightNearest]),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
        }

        if hasDropdownIndicator {
            let triangle = NSBezierPath()
            let r = bounds.maxX - 2.5
            let b = bounds.maxY - 2.5
            triangle.move(to: CGPoint(x: r - 4.2, y: b))
            triangle.line(to: CGPoint(x: r, y: b))
            triangle.line(to: CGPoint(x: r, y: b - 4.2))
            triangle.close()
            ink.withAlphaComponent(isEnabled ? 0.65 : 0.4).setFill()
            triangle.fill()
        }
    }
}

@MainActor
private final class CapturePillButton: CaptureToolbarButtonBase {
    private let symbolName: String?
    private let labelTitle: String
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    init(symbol: String?, title: String, accessibilityTitle: String) {
        self.symbolName = symbol
        self.labelTitle = title
        super.init(isPrimaryAction: false)
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel(accessibilityTitle)
    }

    func preferredWidth(height: CGFloat) -> CGFloat {
        let textWidth = ceil((labelTitle as NSString).size(withAttributes: [.font: Self.font]).width)
        let padX: CGFloat = symbolName == nil ? 8 : 8
        let iconSpace: CGFloat = symbolName == nil ? 0 : 17
        return max(height, ceil(padX * 2 + iconSpace + textWidth))
    }

    override func draw(_ dirtyRect: NSRect) {
        let (fill, ink) = resolvedColors()
        fill.setFill()
        facePath.fill()

        let attr = NSAttributedString(string: labelTitle, attributes: [.font: Self.font, .foregroundColor: ink])
        let textSize = attr.size()

        if let symbolName,
           let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))?
            .withSymbolConfiguration(.init(paletteColors: [ink])) {
            let gap: CGFloat = 4
            let contentWidth = icon.size.width + gap + textSize.width
            let startX = floor((bounds.width - contentWidth) / 2)
            let iconRect = CGRect(
                x: startX,
                y: (bounds.height - icon.size.height) / 2,
                width: icon.size.width,
                height: icon.size.height
            )
            icon.draw(
                in: backingAlignedRect(iconRect, options: [.alignMinXNearest, .alignMinYNearest, .alignWidthNearest, .alignHeightNearest]),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
            attr.draw(at: CGPoint(x: startX + icon.size.width + gap, y: floor((bounds.height - textSize.height) / 2)))
        } else {
            attr.draw(at: CGPoint(x: floor((bounds.width - textSize.width) / 2), y: floor((bounds.height - textSize.height) / 2)))
        }
    }
}

@MainActor
private final class CaptureDotButton: CaptureToolbarButtonBase {
    private let dotSize: CGFloat
    private let isGrid: Bool

    init(dotSize: CGFloat, isGrid: Bool, title: String) {
        self.dotSize = dotSize
        self.isGrid = isGrid
        super.init(isPrimaryAction: false)
        setButtonType(.pushOnPushOff)
        setAccessibilityLabel(title)
    }

    override func draw(_ dirtyRect: NSRect) {
        let (fill, ink) = resolvedColors()
        fill.setFill()
        facePath.fill()

        let dotRect = CGRect(
            x: (bounds.width - dotSize) / 2,
            y: (bounds.height - dotSize) / 2,
            width: dotSize,
            height: dotSize
        )
        if isGrid {
            let cell = max(1.5, (dotSize - 1.5) / 2)
            let radius = max(0.75, cell * 0.25)
            let step = cell + 1.5
            for row in 0..<2 {
                for col in 0..<2 {
                    let cellRect = CGRect(
                        x: dotRect.minX + CGFloat(col) * step,
                        y: dotRect.minY + CGFloat(row) * step,
                        width: cell,
                        height: cell
                    )
                    let box = NSBezierPath(roundedRect: cellRect, xRadius: radius, yRadius: radius)
                    ink.setFill()
                    box.fill()
                }
            }
        } else {
            let circle = NSBezierPath(ovalIn: dotRect)
            ink.setFill()
            circle.fill()
        }
    }
}

@MainActor
private final class CaptureSwatchButton: CaptureToolbarButtonBase {
    private let swatchColor: AnnotationColor

    init(color: AnnotationColor) {
        self.swatchColor = color
        super.init(isPrimaryAction: false)
        setButtonType(.pushOnPushOff)
        setAccessibilityLabel(color.title)
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.09).setFill()
            facePath.fill()
        }

        if state == .on {
            let ringRect = CGRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
            let ring = NSBezierPath(ovalIn: ringRect)
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 1.75
            ring.stroke()
        }

        let fillRect = CGRect(x: bounds.midX - 6.5, y: bounds.midY - 6.5, width: 13, height: 13)
        let circle = NSBezierPath(ovalIn: fillRect)
        NSColor(cgColor: swatchColor.ink)?.setFill()
        circle.fill()
        NSColor.separatorColor.setStroke()
        circle.lineWidth = 1
        circle.stroke()
    }
}

@MainActor
private final class CaptureToolbarBadgeView: NSView {
    private let title: String
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func preferredWidth(height: CGFloat) -> CGFloat {
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: Self.font]).width)
        return ceil(8 + 6 + 5 + textWidth + 6)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dotRect = CGRect(x: 6, y: floor((bounds.height - 6) / 2), width: 6, height: 6)
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let attr = NSAttributedString(
            string: title,
            attributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor]
        )
        let size = attr.size()
        attr.draw(at: CGPoint(x: 17, y: floor((bounds.height - size.height) / 2)))
    }
}
