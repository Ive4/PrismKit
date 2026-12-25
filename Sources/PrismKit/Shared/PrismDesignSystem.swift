// SPDX-License-Identifier: MIT

import SwiftUI

// MARK: - Unified Layout & Motion Tokens

enum PrismLayout {
    static let sidebarWidth: CGFloat = 224
    static let trafficLightClearance: CGFloat = 34
    static let topBarHeight: CGFloat = 48
    static let canvasPadding: CGFloat = 20
    static let stageCornerRadius: CGFloat = 16
    static let inspectorWidth: CGFloat = 320
    static let inspectorInlineMinWidth: CGFloat = 980
    static let modelInspectorWidth: CGFloat = 340
    static let modelInspectorInlineMinWidth: CGFloat = 1000
    static let sidebarRowCornerRadius: CGFloat = 9
    static let sidebarHeaderIconSize: CGFloat = 26
    static let sidebarRowIconSize: CGFloat = 22
}

enum PrismMotion {
    static let hover = Animation.easeOut(duration: 0.12)
    static let segment = Animation.spring(response: 0.22, dampingFraction: 0.88)
    static let drawer = Animation.easeInOut(duration: 0.20)
    static let toast = Animation.easeOut(duration: 0.18)
    static let progressThrottleHz: Double = 5.0
}

// MARK: - Contrast-Safe Semantic Palette (WCAG 2.1 AA >= 4.95:1)

enum PrismContrastColor {
    static func accentBlue(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x5E / 255.0, green: 0xA9 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x5E / 255.0, blue: 0xC4 / 255.0)
    }

    static func cyan(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x5C / 255.0, green: 0xE1 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x6E / 255.0, blue: 0x96 / 255.0)
    }

    static func purple(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xD4 / 255.0, green: 0x8C / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x7A / 255.0, green: 0x28 / 255.0, blue: 0xA8 / 255.0)
    }

    static func indigo(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xA5 / 255.0, green: 0xA6 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x3A / 255.0, green: 0x34 / 255.0, blue: 0xB8 / 255.0)
    }

    static func teal(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x5E / 255.0, green: 0xEA / 255.0, blue: 0xD4 / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x6B / 255.0, blue: 0x6B / 255.0)
    }

    static func mint(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x4D / 255.0, green: 0xE6 / 255.0, blue: 0xDC / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x6D / 255.0, blue: 0x68 / 255.0)
    }

    static func success(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x6E / 255.0, green: 0xE7 / 255.0, blue: 0x87 / 255.0)
            : Color(red: 0x15 / 255.0, green: 0x7A / 255.0, blue: 0x34 / 255.0)
    }

    static func warning(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xFF / 255.0, green: 0xB3 / 255.0, blue: 0x40 / 255.0)
            : Color(red: 0xA6 / 255.0, green: 0x4B / 255.0, blue: 0x00 / 255.0)
    }

    static func danger(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xFF / 255.0, green: 0x69 / 255.0, blue: 0x61 / 255.0)
            : Color(red: 0xC4 / 255.0, green: 0x1E / 255.0, blue: 0x14 / 255.0)
    }

    static func dangerChip(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xFF / 255.0, green: 0x8A / 255.0, blue: 0x84 / 255.0)
            : danger(.light)
    }

    static func neutral(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xD1 / 255.0, green: 0xD1 / 255.0, blue: 0xD6 / 255.0)
            : Color(red: 0x4A / 255.0, green: 0x4A / 255.0, blue: 0x4F / 255.0)
    }
}

// MARK: - Dual-Guarded Liquid Glass Surface (Zero AnyView)

@available(macOS 26.0, *)
private func makePrismGlass(tint: Color? = nil, interactive: Bool = false) -> Glass {
    var glass: Glass = .regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive()
    }
    return glass
}

struct PrismGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var interactive = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            content.glassEffect(makePrismGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            let isDark = colorScheme == .dark
            content
                .background(shape.fill(.ultraThinMaterial))
                .overlay {
                    if let tint {
                        shape.fill(tint).allowsHitTesting(false)
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.24 : 0.80),
                                Color.white.opacity(isDark ? 0.05 : 0.16),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
        }
    }
}

// MARK: - Unified Popover Palette

struct PrismPopoverPalette {
    let isDark: Bool

    init(_ scheme: ColorScheme) {
        self.isDark = scheme == .dark
    }

    var primaryText: Color { isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88) }
    var secondaryText: Color { isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.58) }
    var tertiaryText: Color { isDark ? Color.white.opacity(0.56) : Color.black.opacity(0.46) }
    var dividerColor: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.09) }
    var subTileFill: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.045) }
    var trackFill: Color { isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.08) }
    var rowHoverFill: Color { isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06) }
    var controlGlassTint: Color? { isDark ? Color.white.opacity(0.10) : nil }
    var toastTint: Color { isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.58) }
}

// MARK: - Unified Segmented Control Alias

typealias PrismSegmentedControl<Item: Hashable & Identifiable> = SettingsSegmentedControl<Item>

// MARK: - Sidebar Row with Inactive-Window Dimming

struct PrismSidebarRow<Trailing: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let trailing: (_ activeSelected: Bool) -> Trailing
    @Environment(\.controlActiveState) private var controlActiveState

    init(
        symbol: String,
        tint: Color,
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping (_ activeSelected: Bool) -> Trailing
    ) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.isSelected = isSelected
        self.action = action
        self.trailing = trailing
    }

    init(
        symbol: String,
        tint: Color,
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.init(
            symbol: symbol,
            tint: tint,
            title: title,
            isSelected: isSelected,
            action: action,
            trailing: { _ in trailing() }
        )
    }

    var body: some View {
        let activeSelected = isSelected && controlActiveState != .inactive
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 9) {
                    IconBadge(symbol: symbol, tint: tint, size: PrismLayout.sidebarRowIconSize)
                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(activeSelected ? Color.white : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    trailing(activeSelected)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(
                    shape.fill(
                        isSelected
                        ? (activeSelected ? Color.accentColor : Color.primary.opacity(0.12))
                        : (hovering ? Color.primary.opacity(0.055) : Color.clear)
                    )
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }
}

extension PrismSidebarRow where Trailing == EmptyView {
    init(
        symbol: String,
        tint: Color,
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) {
        self.init(
            symbol: symbol,
            tint: tint,
            title: title,
            isSelected: isSelected,
            action: action,
            trailing: { _ in EmptyView() }
        )
    }
}

// MARK: - Single Primary Stage Card

struct PrismStageCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: PrismLayout.stageCornerRadius, style: .continuous)
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(palette.cardFill))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [palette.cardBorderTop, palette.cardBorderBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            )
            .shadow(color: palette.cardShadow, radius: 5, y: 1)
    }
}

// MARK: - Unified Badge Pill

struct PrismBadgePill: View {
    enum Density {
        case compact
        case regular
    }

    let text: String
    var symbol: String? = nil
    let textColor: Color
    let bgTint: Color
    var density: Density = .compact
    var monospacedDigits = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let baseFont: Font = density == .compact
            ? .system(size: 10.5, weight: .semibold)
            : .system(size: 11.5, weight: .medium)
        HStack(spacing: 3.5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: density == .compact ? 9 : 10.5, weight: .semibold))
            }
            Text(text)
                .font(monospacedDigits ? baseFont.monospacedDigit() : baseFont)
                .lineLimit(1)
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, density == .compact ? 6.5 : 8)
        .padding(.vertical, density == .compact ? 1.5 : 3)
        .background(Capsule().fill(bgTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
    }
}

// MARK: - Unified Search Field

struct PrismSearchField: View {
    @Binding var text: String
    let placeholder: String
    var isLoading = false
    var shortcutHint: String? = nil
    var onSubmit: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil
    var focus: FocusState<Bool>.Binding? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            inputField

            if isLoading {
                ProgressView().controlSize(.mini)
            } else if !text.isEmpty {
                Button {
                    text = ""
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverIconStyle())
                .help(L("清空搜索"))
                .accessibilityLabel(L("清空搜索"))
            } else if let shortcutHint {
                Text(verbatim: shortcutHint)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(shape.fill(palette.searchFieldFill))
        .overlay(
            shape.strokeBorder(palette.searchFieldBorder, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private var inputField: some View {
        if let focus {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused(focus)
                .onSubmit { onSubmit?() }
        } else {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onSubmit { onSubmit?() }
        }
    }
}

// MARK: - Unified Bottom Action Bar (No .bar Material)

struct PrismActionBar<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
            HStack(spacing: 10) {
                content()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(palette.cardFill)
        }
    }
}

// MARK: - Responsive Inspector Split (980pt Inline / Sheet Fallback)

struct PrismInspectorSplit<Main: View, Inspector: View>: View {
    @Binding var isPresented: Bool
    var inspectorWidth: CGFloat = PrismLayout.inspectorWidth
    var inlineMinWidth: CGFloat = PrismLayout.inspectorInlineMinWidth
    @ViewBuilder let main: () -> Main
    @ViewBuilder let inspector: () -> Inspector
    @Environment(\.colorScheme) private var colorScheme

    private var inlineThreshold: CGFloat {
        inlineMinWidth
            - PrismLayout.sidebarWidth
            - PrismLayout.canvasPadding * 2
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let isWideModel = inspectorWidth >= 340
        GeometryReader { geo in
            let canInline = geo.size.width >= inlineThreshold
            HStack(spacing: 0) {
                main()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isPresented && canInline {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 0.5)
                    inspector()
                        .frame(width: inspectorWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(PrismMotion.drawer, value: isPresented)
            .sheet(isPresented: Binding(
                get: { isPresented && !canInline },
                set: { if !$0 { isPresented = false } }
            )) {
                inspector()
                    .frame(width: isWideModel ? 540 : 520, height: isWideModel ? 500 : 480)
                    .background(palette.canvasBackground)
            }
        }
    }
}

// MARK: - Lightweight Loading Skeleton List

@MainActor
private final class PrismSkeletonPulseState: ObservableObject {
    @Published var dimmed = false
}

struct PrismSkeletonList: View {
    var rowCount = 4
    @StateObject private var pulse = PrismSkeletonPulseState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fill = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
        VStack(spacing: 0) {
            ForEach(0..<rowCount, id: \.self) { idx in
                if idx > 0 { SettingsCardDivider() }
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(fill)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(fill)
                            .frame(width: idx.isMultiple(of: 2) ? 180 : 140, height: 11)
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(fill.opacity(0.65))
                            .frame(width: idx.isMultiple(of: 2) ? 260 : 210, height: 8.5)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .opacity(reduceMotion ? 1.0 : (pulse.dimmed ? 0.55 : 1.0))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse.dimmed = true
            }
        }
    }
}

// MARK: - Unified Button Scale Tokens

enum PrismButtonSize {
    case hero      // 36pt — 空态 Hero / 完成庆祝页
    case standard  // 28pt — 默认主尺度：>=880pt 主工作台（含 AI 工作台与下载中心）全部交互按钮 / 顶栏 / 底栏 / Sheet / 设置行
    case compact   // 24pt — 仅限 <=368pt 菜单栏浮窗及超窄悬浮面板 / Toast

    var controlSize: ControlSize {
        switch self {
        case .hero: .large
        case .standard: .regular
        case .compact: .small
        }
    }

    var minHeight: CGFloat {
        switch self {
        case .hero: 36
        case .standard: 28
        case .compact: 24
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .hero: 13.5
        case .standard: 12.5
        case .compact: 12
        }
    }
}

enum PrismButtonRole {
    case primary    // 每个可见区域最多 1 个
    case secondary
    case destructive
}

struct PrismButtonModifier: ViewModifier {
    let size: PrismButtonSize
    let role: PrismButtonRole
    let tint: Color?

    func body(content: Content) -> some View {
        // 关键顺序：.nativeButtonHover() 必须置于 .controlSize(...) 之前，方能读取正确环境尺寸
        switch role {
        case .primary:
            content
                .font(.system(size: size.fontSize, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(size == .hero ? .roundedRectangle(radius: 8) : .automatic)
                .tint(tint ?? .accentColor)
                .nativeButtonHover()
                .controlSize(size.controlSize)
                .frame(minHeight: size.minHeight)
        case .secondary:
            content
                .font(.system(size: size.fontSize, weight: .medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(size == .hero ? .roundedRectangle(radius: 8) : .automatic)
                .tint(tint)
                .nativeButtonHover()
                .controlSize(size.controlSize)
                .frame(minHeight: size.minHeight)
        case .destructive:
            content
                .font(.system(size: size.fontSize, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(size == .hero ? .roundedRectangle(radius: 8) : .automatic)
                .tint(tint ?? .red)
                .nativeButtonHover()
                .controlSize(size.controlSize)
                .frame(minHeight: size.minHeight)
        }
    }
}

extension View {
    func prismButton(
        _ size: PrismButtonSize = .standard,
        role: PrismButtonRole = .secondary,
        tint: Color? = nil
    ) -> some View {
        modifier(PrismButtonModifier(size: size, role: role, tint: tint))
    }
}

// MARK: - Unified Icon Button (30 / 28 / 24pt, Hover Pill Built-In)

enum PrismIconButtonSize {
    case toolbar  // 30×30pt (13.5pt icon)
    case row      // 28×28pt (13.0pt icon) — 默认
    case compact  // 24×24pt (12.0pt icon) — 严格底线

    var hitSize: CGFloat {
        switch self {
        case .toolbar: 30
        case .row: 28
        case .compact: 24
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .toolbar: 13.5
        case .row: 13
        case .compact: 12
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .toolbar: 8
        case .row: 7
        case .compact: 6
        }
    }
}

struct PrismIconButton: View {
    let symbol: String
    var size: PrismIconButtonSize = .row
    var hoverColor: Color? = nil
    var isActive = false
    var isCircle = false
    var isLoading = false
    var useGlass = false
    var glassTint: Color? = nil
    let helpText: String
    var accessibilityLabel: String? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                let isDark = colorScheme == .dark
                let activeFG: Color = isActive
                    ? .white
                    : (hovering ? (hoverColor ?? .primary) : .secondary)
                let hoverBG: Color = {
                    if isActive { return .accentColor }
                    guard hovering else { return .clear }
                    if let hoverColor {
                        return hoverColor.opacity(isDark ? 0.22 : 0.14)
                    }
                    return Color.primary.opacity(isDark ? 0.11 : 0.075)
                }()

                ZStack {
                    if isCircle {
                        Circle().fill(hoverBG)
                    } else {
                        RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                            .fill(hoverBG)
                    }
                    if isLoading {
                        ProgressView().controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: size.iconSize, weight: .medium))
                            .foregroundStyle(activeFG)
                    }
                }
                .frame(width: size.hitSize, height: size.hitSize)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1.0 : 0.42)
                .modifier(OptionalGlassCircleModifier(enabled: useGlass && isCircle, tint: glassTint))
            }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel ?? helpText)
    }
}

private struct OptionalGlassCircleModifier: ViewModifier {
    let enabled: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if enabled {
            if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
                content.glassEffect(makePrismGlass(tint: tint, interactive: true), in: Circle())
            } else {
                content.modifier(PrismGlassSurfaceModifier(shape: Circle(), tint: tint, interactive: true))
            }
        } else {
            content
        }
    }
}

// MARK: - Unified Interactive Chip Button (26 / 24pt, 0.75pt Border)

enum PrismChipSize {
    case regular  // minHeight 26pt — Skill/MCP 部署胶囊、筛选芯片
    case compact  // minHeight 24pt — 浮窗复制芯片、工具链可点击安装胶囊

    var minHeight: CGFloat {
        switch self {
        case .regular: 26
        case .compact: 24
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular: 12
        case .compact: 11.5
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .regular: 11
        case .compact: 10.5
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: 10
        case .compact: 9
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .regular: 4.5
        case .compact: 4
        }
    }
}

struct PrismChipButton: View {
    let title: String
    var symbol: String? = nil
    var size: PrismChipSize = .regular
    var tint: Color = .secondary
    var textColor: Color? = nil
    var isSelected = false
    var isLoading = false
    var monospacedDigits = false
    var helpText: String? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isDark = colorScheme == .dark
        let baseFont: Font = .system(size: size.fontSize, weight: isSelected ? .semibold : .medium)

        Button(action: action) {
            HoverReader { hovering in
                let bgAlpha: Double = {
                    if isSelected { return isDark ? (hovering ? 0.28 : 0.22) : (hovering ? 0.18 : 0.13) }
                    return isDark ? (hovering ? 0.16 : 0.09) : (hovering ? 0.10 : 0.05)
                }()
                let borderAlpha: Double = {
                    if isSelected { return isDark ? 0.52 : 0.38 }
                    return isDark ? (hovering ? 0.28 : 0.15) : (hovering ? 0.22 : 0.12)
                }()
                let resolvedDefaultFG: Color = {
                    if tint == .red && isDark {
                        return PrismContrastColor.dangerChip(colorScheme)
                    }
                    return isSelected ? tint : (hovering ? .primary : .secondary)
                }()
                let fg: Color = textColor ?? resolvedDefaultFG

                HStack(spacing: 4.5) {
                    if isLoading {
                        ProgressView().controlSize(.mini)
                            .scaleEffect(0.65)
                            .frame(width: 11, height: 11)
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: size.iconSize, weight: .semibold))
                            .frame(width: 11)
                    }
                    Text(title)
                        .font(monospacedDigits ? baseFont.monospacedDigit() : baseFont)
                        .lineLimit(1)
                }
                .foregroundStyle(fg)
                .padding(.horizontal, size.horizontalPadding)
                .padding(.vertical, size.verticalPadding)
                .frame(minHeight: size.minHeight)
                .background(Capsule().fill(tint.opacity(bgAlpha)))
                .overlay(
                    Capsule()
                        .strokeBorder(tint.opacity(borderAlpha), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule())
                .opacity(isEnabled ? 1.0 : 0.48)
            }
        }
        .buttonStyle(.plain)
        .help(helpText ?? "")
    }
}

// MARK: - 字节格式化、浮动提示与空态 Hero 舞台

enum PrismByteFormatter {
    private static let formatter = Locked<ByteCountFormatter>({
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useTB, .useGB, .useMB, .useKB, .useBytes]
        f.isAdaptive = true
        return f
    }())

    static func format(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "—" }
        return formatter.withLock { $0.string(fromByteCount: bytes) }
    }
}

struct PrismFloatingToast: View {
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var symbol: String = "info.circle.fill"
    var tint: Color = .mint
    var lineLimit: Int = 1
    var onDismiss: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let glassTint = isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.62)

        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12.5))
                .foregroundStyle(tint)

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(lineLimit)
                .truncationMode(.middle)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.system(size: 11.5, weight: .semibold))
                    .buttonStyle(.hoverLink)
            }

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(HoverIconStyle(size: .compact))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .modifier(PrismGlassSurfaceModifier(shape: Capsule(), tint: glassTint, interactive: true))
        .shadow(color: Color.black.opacity(isDark ? 0.32 : 0.12), radius: 10, y: 4)
    }
}

struct PrismHeroHighlight: Identifiable {
    let id = UUID()
    let symbol: String
    let text: String
}

struct PrismHeroStage<Footer: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var highlights: [PrismHeroHighlight] = []
    let primaryTitle: String
    var primarySymbol: String = "sparkle.magnifyingglass"
    var primaryDisabled: Bool = false
    let primaryAction: () -> Void
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    @ViewBuilder let footer: () -> Footer

    @Environment(\.colorScheme) private var colorScheme

    init(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        highlights: [PrismHeroHighlight] = [],
        primaryTitle: String,
        primarySymbol: String = "sparkle.magnifyingglass",
        primaryDisabled: Bool = false,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.highlights = highlights
        self.primaryTitle = primaryTitle
        self.primarySymbol = primarySymbol
        self.primaryDisabled = primaryDisabled
        self.primaryAction = primaryAction
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
        self.footer = footer
    }

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(isDark ? 0.28 : 0.16))
                        .frame(width: 96, height: 96)
                        .blur(radius: 18)
                    IconBadge(symbol: symbol, tint: tint, size: 62)
                }

                VStack(spacing: 6) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !highlights.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(highlights) { item in
                            HStack(spacing: 5) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(tint)
                                Text(item.text)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.primary.opacity(isDark ? 0.065 : 0.045)))
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button(action: primaryAction) {
                        Label(primaryTitle, systemImage: primarySymbol)
                            .font(.system(size: 13.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 8))
                    .tint(tint)
                    .nativeButtonHover()
                    .controlSize(.large)
                    .disabled(primaryDisabled)

                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonBorderShape(.roundedRectangle(radius: 8))
                            .nativeButtonHover()
                            .controlSize(.large)
                    }
                }
                .padding(.top, 2)

                footer()
            }
            .frame(maxWidth: 560)

            Spacer(minLength: 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 28)
    }
}

extension PrismHeroStage where Footer == EmptyView {
    init(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        highlights: [PrismHeroHighlight] = [],
        primaryTitle: String,
        primarySymbol: String = "sparkle.magnifyingglass",
        primaryDisabled: Bool = false,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) {
        self.init(
            symbol: symbol,
            tint: tint,
            title: title,
            subtitle: subtitle,
            highlights: highlights,
            primaryTitle: primaryTitle,
            primarySymbol: primarySymbol,
            primaryDisabled: primaryDisabled,
            primaryAction: primaryAction,
            secondaryTitle: secondaryTitle,
            secondaryAction: secondaryAction,
            footer: { EmptyView() }
        )
    }
}
