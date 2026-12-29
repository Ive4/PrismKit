// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - Warm Graphite Color System (Purge Design Language)

/// 全应用统一语义色板，参照 Purge 的 Warm Graphite（暖石墨）中性色体系，自动适配浅色与深色模式。
enum PrismColors {
    // MARK: Text

    /// 主文本与标题。浅色使用暖石墨而非纯黑，深色使用温润米白。
    static let textPrimary = Color(light: 0x2E2D2B, dark: 0xECEAE6)
    /// 辅助文本：元信息、说明、未选中侧栏项。
    static let textSecondary = Color(light: 0x64625E, dark: 0xA6A39D)
    /// 三级文本：图标、占位符、时间戳、分组标签。
    static let textTertiary = Color(light: 0x85827C, dark: 0x807D78)

    // MARK: Surfaces

    /// 窗口主画布底色。
    static let surfaceBase = Color(light: 0xF6F5F3, dark: 0x171615)
    /// 卡片、侧边栏、列表、Sheet 底色。
    static let surfaceCard = Color(light: 0xFFFFFF, dark: 0x1E1D1C)
    /// 菜单、下拉、选择器、分段激活块与画布上悬停底色。
    static let surfaceRaised = Color(light: 0xFFFFFF, dark: 0x2B2A28)
    /// 卡片内部行的悬停或选中底色。
    static let surfaceCardHover = Color(light: 0xF4F2EF, dark: 0x2A2927)

    // MARK: Fills

    /// 次要按钮、侧栏选中项、输入框、轨道与底部摘要卡底色。
    static let fillSecondary = Color(light: 0xEFEDEA, dark: 0x282725)
    static let fillSecondaryHover = Color(light: 0xE8E6E2, dark: 0x2F2E2C)
    static let fillSecondaryPressed = Color(light: 0xDFDCD8, dark: 0x373533)

    // MARK: Borders

    /// 卡片 `0.5pt` 细边、分隔线与侧栏分割线。
    static let borderSubtle = Color(light: 0xE6E3DF, dark: 0x302F2D)
    /// 控件描边：次要按钮、输入框、复选框、气泡浮层。
    static let borderStrong = Color(light: 0xD5D2CD, dark: 0x3D3B38)

    // MARK: Actions

    /// 页面唯一主操作按钮与聚焦描边（浅色深石墨 / 深色暖白）。
    static let actionPrimary = Color(nsColor: actionPrimaryNSColor)
    static let actionPrimaryHover = Color(light: 0x42403D, dark: 0xF6F4F1)
    static let actionPrimaryPressed = Color(light: 0x2A2927, dark: 0xD8D5D0)
    /// `actionPrimary` 之上的文字颜色。
    static let onActionPrimary = Color(light: 0xFFFFFF, dark: 0x171615)

    /// 破坏性确认操作按钮（白字）。
    static let actionDestructive = Color(light: 0xD1312A, dark: 0xD9372D)
    static let actionDestructiveHover = Color(light: 0xBC2B25, dark: 0xE2453B)
    static let actionDestructivePressed = Color(light: 0xA92620, dark: 0xC4302A)

    // MARK: Status

    static let statusSafeText = Color(light: 0x1F7A35, dark: 0x5FD36B)
    static let statusSafeFill = Color(light: 0xE6F4EA, dark: 0x1B2E22)
    static let statusCheckText = Color(light: 0x8A5300, dark: 0xF2B84B)
    static let statusCheckFill = Color(light: 0xFAEEDA, dark: 0x332910)
    static let statusDangerText = Color(light: 0xB4302A, dark: 0xF47468)
    static let statusDangerFill = Color(light: 0xFBE8E5, dark: 0x321B19)
    static let statusInfoText = Color(light: 0x1E6BB8, dark: 0x6CB4EE)
    static let statusInfoFill = Color(light: 0xEBF4FC, dark: 0x172736)
    static let statusNeutralText = Color(light: 0x5A5853, dark: 0xA9A6A0)
    static let statusNeutralFill = Color(light: 0xEFEDEA, dark: 0x282725)

    // MARK: Charts (Okabe–Ito Accessible Hues)

    enum Chart {
        static let sky = Color(light: 0x56B4E9, dark: 0x6CC3F0)
        static let blue = Color(light: 0x0072B2, dark: 0x3A94D0)
        static let amber = Color(light: 0xE69F00, dark: 0xF0B020)
        static let vermillion = Color(light: 0xD55E00, dark: 0xE8772A)
        static let purple = Color(light: 0xCC79A7, dark: 0xDA93BA)
        static let green = Color(light: 0x009E73, dark: 0x3BB896)
        static let neutral = Color(light: 0x8C8983, dark: 0xA8A49D)
        static let track = Color(light: 0xDAD7D2, dark: 0x3A3835)
    }

    // MARK: Overlays & AppKit

    static let scrim = Color.black.opacity(0.38)
    static var controlAccentNSColor: NSColor { actionPrimaryNSColor }
    private static let actionPrimaryNSColor = NSColor(light: 0x353431, dark: 0xECEAE6)
}

extension NSColor {
    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    convenience init(light: UInt32, dark: UInt32) {
        let lightColor = NSColor.hex(light)
        let darkColor = NSColor.hex(dark)
        self.init(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(light: light, dark: dark))
    }
}

// MARK: - Unified Shape, Spacing & Typography Tokens

enum PrismRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 14
    static let xl: CGFloat = 18
}

enum PrismSpacing {
    static let xxxSmall: CGFloat = 2
    static let xxSmall: CGFloat = 4
    static let xxSmallPlus: CGFloat = 6
    static let xSmall: CGFloat = 8
    static let small: CGFloat = 12
    static let medium: CGFloat = 16
    static let large: CGFloat = 24
    static let xLarge: CGFloat = 32
}

enum PrismTypography {
    static let display = Font.system(size: 56, weight: .bold, design: .rounded)
    static let displaySmall = Font.system(size: 36, weight: .bold, design: .rounded)
    static let title = Font.system(size: 24, weight: .semibold)
    static let pageTitle = Font.system(size: 20, weight: .semibold)
    static let sectionTitle = Font.system(size: 15, weight: .semibold)
    static let headline = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13, weight: .regular)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let callout = Font.system(size: 12, weight: .regular)
    static let metadata = Font.system(size: 11, weight: .regular)
    static let metadataEmphasis = Font.system(size: 11, weight: .medium)
    static let micro = Font.system(size: 10, weight: .semibold)

    static func numbers(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        Font.system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }

    static func monospaced(_ size: CGFloat = 11.5, weight: Font.Weight = .regular) -> Font {
        Font.system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Unified Layout & Motion Tokens

enum PrismLayout {
    static let sidebarWidth: CGFloat = 232
    static let trafficLightClearance: CGFloat = 40
    static let topBarHeight: CGFloat = 48
    static let canvasPadding: CGFloat = 20
    static let stageCornerRadius: CGFloat = PrismRadius.lg
    static let inspectorWidth: CGFloat = 320
    static let inspectorInlineMinWidth: CGFloat = 980
    static let modelInspectorWidth: CGFloat = 340
    static let modelInspectorInlineMinWidth: CGFloat = 1000
    static let sidebarRowCornerRadius: CGFloat = PrismRadius.md
    static let sidebarHeaderIconSize: CGFloat = 22
    static let sidebarRowIconSize: CGFloat = 16
}

enum PrismMotion {
    static let hover = Animation.easeOut(duration: 0.12)
    static let segment = Animation.spring(response: 0.22, dampingFraction: 0.88)
    static let drawer = Animation.easeInOut(duration: 0.20)
    static let toast = Animation.easeOut(duration: 0.18)
    static let progressThrottleHz: Double = 5.0
}

// MARK: - Purge-Style Brand Mark

struct PrismBrandMark: View {
    let title: String
    var subtitle: String? = nil
    var iconSize: CGFloat = PrismLayout.sidebarHeaderIconSize

    var body: some View {
        HStack(spacing: PrismSpacing.xSmall) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)
                .clipShape(RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(PrismTypography.sectionTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(PrismTypography.metadata.monospacedDigit())
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

// MARK: - Unified Action Button Style (Purge Pill Buttons, Zero @State)

struct PrismActionButtonStyle: ButtonStyle {
    enum Role {
        case primary
        case secondary
        case destructive
        case quiet
        case soft
    }

    enum Size {
        case small
        case regular
        case large
    }

    enum Width {
        case fit
        case fill
        case fixed(CGFloat)
        case square
    }

    var role: Role = .secondary
    var size: Size = .regular
    var width: Width = .fit

    func makeBody(configuration: Configuration) -> some View {
        PrismActionButtonBody(configuration: configuration, role: role, size: size, width: width)
    }
}

extension ButtonStyle where Self == PrismActionButtonStyle {
    static func prism(
        _ role: PrismActionButtonStyle.Role = .secondary,
        size: PrismActionButtonStyle.Size = .regular,
        width: PrismActionButtonStyle.Width = .fit
    ) -> PrismActionButtonStyle {
        PrismActionButtonStyle(role: role, size: size, width: width)
    }
}

private struct PrismActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let role: PrismActionButtonStyle.Role
    let size: PrismActionButtonStyle.Size
    let width: PrismActionButtonStyle.Width

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HoverReader { hovering in
            let isActive = isEnabled && hovering
            let pressed = configuration.isPressed
            sizedLabel
                .font(font)
                .foregroundStyle(foreground(isActive: isActive))
                .tint(foreground(isActive: isActive))
                .lineLimit(1)
                .padding(.horizontal, isSquare ? 0 : horizontalPadding)
                .frame(height: height)
                .background(background(isActive: isActive, pressed: pressed), in: Capsule(style: .continuous))
                .overlay {
                    if let border {
                        Capsule(style: .continuous)
                            .strokeBorder(border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Capsule(style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isEnabled)
        }
    }

    @ViewBuilder
    private var sizedLabel: some View {
        switch width {
        case .fit:
            configuration.label
        case .fill:
            configuration.label.frame(maxWidth: .infinity)
        case .fixed(let value):
            configuration.label.frame(width: max(0, value - horizontalPadding * 2))
        case .square:
            configuration.label.frame(width: height)
        }
    }

    private var isSquare: Bool {
        if case .square = width { return true }
        return false
    }

    private var height: CGFloat {
        switch size {
        case .small: 24
        case .regular: 30
        case .large: 38
        }
    }

    private var horizontalPadding: CGFloat {
        switch size {
        case .small: 10
        case .regular: 14
        case .large: 20
        }
    }

    private var font: Font {
        switch size {
        case .small: Font.system(size: 12, weight: .semibold)
        case .regular: Font.system(size: 13, weight: .semibold)
        case .large: Font.system(size: 15, weight: .semibold)
        }
    }

    private func foreground(isActive: Bool) -> Color {
        switch role {
        case .primary: PrismColors.onActionPrimary
        case .secondary: PrismColors.textPrimary
        case .destructive: .white
        case .quiet, .soft: isActive ? PrismColors.textPrimary : PrismColors.textSecondary
        }
    }

    private func background(isActive: Bool, pressed: Bool) -> Color {
        switch role {
        case .primary:
            return pressed
                ? PrismColors.actionPrimaryPressed
                : (isActive ? PrismColors.actionPrimaryHover : PrismColors.actionPrimary)
        case .secondary:
            return pressed
                ? PrismColors.fillSecondaryPressed
                : (isActive ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
        case .destructive:
            return pressed
                ? PrismColors.actionDestructivePressed
                : (isActive ? PrismColors.actionDestructiveHover : PrismColors.actionDestructive)
        case .quiet:
            return pressed
                ? PrismColors.fillSecondaryPressed
                : (isActive ? PrismColors.fillSecondaryHover : .clear)
        case .soft:
            return pressed
                ? PrismColors.fillSecondaryPressed
                : (isActive ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
        }
    }

    private var border: Color? {
        role == .secondary ? PrismColors.borderStrong : nil
    }
}

// MARK: - Contrast-Safe Semantic Palette (Warm Graphite Adapted)

enum PrismContrastColor {
    static func accentBlue(_ scheme: ColorScheme) -> Color { PrismColors.statusInfoText }
    static func cyan(_ scheme: ColorScheme) -> Color { PrismColors.statusInfoText }
    static func purple(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(light: 0x8250DF, dark: 0xC69AEF) : Color(light: 0x7A3FA0, dark: 0xC69AEF)
    }
    static func indigo(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(light: 0x4C46A6, dark: 0xB3B0F5) : Color(light: 0x4C46A6, dark: 0xB3B0F5)
    }
    static func teal(_ scheme: ColorScheme) -> Color { PrismColors.statusSafeText }
    static func mint(_ scheme: ColorScheme) -> Color { PrismColors.statusSafeText }
    static func success(_ scheme: ColorScheme) -> Color { PrismColors.statusSafeText }
    static func warning(_ scheme: ColorScheme) -> Color { PrismColors.statusCheckText }
    static func danger(_ scheme: ColorScheme) -> Color { PrismColors.statusDangerText }
    static func dangerChip(_ scheme: ColorScheme) -> Color { PrismColors.statusDangerText }
    static func neutral(_ scheme: ColorScheme) -> Color { PrismColors.statusNeutralText }
}

// MARK: - Clean Raised Surface Modifier (API Compatible)

struct PrismGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var interactive = false

    func body(content: Content) -> some View {
        content
            .background(shape.fill(PrismColors.surfaceRaised))
            .overlay {
                if let tint {
                    shape.fill(tint.opacity(0.08)).allowsHitTesting(false)
                }
            }
            .overlay {
                shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
    }
}

// MARK: - Unified Popover Palette (Warm Graphite)

struct PrismPopoverPalette {
    let isDark: Bool

    init(_ scheme: ColorScheme) {
        self.isDark = scheme == .dark
    }

    var primaryText: Color { PrismColors.textPrimary }
    var secondaryText: Color { PrismColors.textSecondary }
    var tertiaryText: Color { PrismColors.textTertiary }
    var dividerColor: Color { PrismColors.borderSubtle }
    var subTileFill: Color { PrismColors.fillSecondary }
    var trackFill: Color { PrismColors.fillSecondaryPressed }
    var rowHoverFill: Color { PrismColors.surfaceCardHover }
    var controlGlassTint: Color? { nil }
    var toastTint: Color { PrismColors.surfaceRaised }
}

// MARK: - Unified Segmented Control Alias

typealias PrismSegmentedControl<Item: Hashable & Identifiable> = SettingsSegmentedControl<Item>

// MARK: - Sidebar Row (Purge AppNavRow Style — Monochrome Icon, Soft Selected Pill)

struct PrismSidebarRow<Trailing: View>: View {
    let symbol: String
    let customIcon: AnyView?
    let tint: Color
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let trailing: (_ activeSelected: Bool) -> Trailing

    init(
        symbol: String,
        customIcon: AnyView? = nil,
        tint: Color,
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping (_ activeSelected: Bool) -> Trailing
    ) {
        self.symbol = symbol
        self.customIcon = customIcon
        self.tint = tint
        self.title = title
        self.isSelected = isSelected
        self.action = action
        self.trailing = trailing
    }

    init(
        symbol: String,
        customIcon: AnyView? = nil,
        tint: Color,
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.init(
            symbol: symbol,
            customIcon: customIcon,
            tint: tint,
            title: title,
            isSelected: isSelected,
            action: action,
            trailing: { _ in trailing() }
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: PrismSpacing.xSmall) {
                    if let customIcon {
                        customIcon
                            .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .frame(width: 18)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .frame(width: 18)
                    }

                    Text(title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: PrismSpacing.xSmall)

                    // 暖石墨选中态不再反转成白字，保持与未选中一致的语义对比。
                    trailing(false)
                }
                .padding(.horizontal, PrismSpacing.xSmall)
                .padding(.vertical, PrismSpacing.xxSmallPlus)
                .background(
                    shape.fill(
                        isSelected
                        ? PrismColors.fillSecondary
                        : (hovering ? PrismColors.surfaceCardHover : Color.clear)
                    )
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

// MARK: - Single Primary Stage Card (Flat Hairline, No Shadow)

struct PrismStageCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismLayout.stageCornerRadius, style: .continuous)
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(PrismColors.surfaceCard))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
    }
}

// MARK: - Unified Badge Pill (Purge AppBadge Style)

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

    private var resolvedColors: (fg: Color, bg: Color, border: Color) {
        if bgTint == .green || bgTint == PrismColors.statusSafeText {
            return (PrismColors.statusSafeText, PrismColors.statusSafeFill, PrismColors.statusSafeText.opacity(0.22))
        }
        if bgTint == .orange || bgTint == .yellow || bgTint == PrismColors.statusCheckText {
            return (PrismColors.statusCheckText, PrismColors.statusCheckFill, PrismColors.statusCheckText.opacity(0.22))
        }
        if bgTint == .red || bgTint == PrismColors.statusDangerText {
            return (PrismColors.statusDangerText, PrismColors.statusDangerFill, PrismColors.statusDangerText.opacity(0.22))
        }
        if bgTint == .blue || bgTint == .cyan || bgTint == .indigo || bgTint == PrismColors.statusInfoText {
            return (PrismColors.statusInfoText, PrismColors.statusInfoFill, PrismColors.statusInfoText.opacity(0.22))
        }
        if bgTint == .secondary || bgTint == .gray || bgTint == PrismColors.statusNeutralText {
            return (PrismColors.statusNeutralText, PrismColors.statusNeutralFill, PrismColors.borderSubtle)
        }
        return (textColor, bgTint.opacity(0.12), bgTint.opacity(0.22))
    }

    var body: some View {
        let colors = resolvedColors
        let shape = RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
        let baseFont: Font = density == .compact
            ? .system(size: 10.5, weight: .medium)
            : .system(size: 11, weight: .medium)
        HStack(spacing: 3.5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: density == .compact ? 9 : 10, weight: .semibold))
            }
            Text(text)
                .font(monospacedDigits ? baseFont.monospacedDigit() : baseFont)
                .lineLimit(1)
        }
        .foregroundStyle(colors.fg)
        .padding(.horizontal, density == .compact ? PrismSpacing.xxSmallPlus : PrismSpacing.xSmall)
        .padding(.vertical, density == .compact ? 2 : 3)
        .background(shape.fill(colors.bg))
        .overlay(
            shape.strokeBorder(colors.border, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Unified Search Field (Purge CapsuleSearchField Style)

struct PrismSearchField: View {
    @Binding var text: String
    let placeholder: String
    var isLoading = false
    var shortcutHint: String? = nil
    var onSubmit: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil
    var focus: FocusState<Bool>.Binding? = nil

    private var isFocused: Bool {
        focus?.wrappedValue ?? false
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: PrismSpacing.xxSmallPlus) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(PrismColors.textSecondary)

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
                        .foregroundStyle(PrismColors.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("清空搜索"))
                .accessibilityLabel(L("清空搜索"))
            } else if let shortcutHint {
                Text(verbatim: shortcutHint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)
            }
        }
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, PrismSpacing.xxSmallPlus)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(
                isFocused ? PrismColors.actionPrimary : PrismColors.borderSubtle,
                lineWidth: 1
            )
            .allowsHitTesting(false)
        )
        .animation(.easeInOut(duration: 0.15), value: isFocused)
    }

    @ViewBuilder
    private var inputField: some View {
        if let focus {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(PrismTypography.body)
                .foregroundStyle(PrismColors.textPrimary)
                .focused(focus)
                .onSubmit { onSubmit?() }
        } else {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(PrismTypography.body)
                .foregroundStyle(PrismColors.textPrimary)
                .onSubmit { onSubmit?() }
        }
    }
}

// MARK: - Unified Bottom Action Bar

struct PrismActionBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)
            HStack(spacing: 10) {
                content()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(PrismColors.surfaceCard)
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

    private var inlineThreshold: CGFloat {
        inlineMinWidth
            - PrismLayout.sidebarWidth
            - PrismLayout.canvasPadding * 2
    }

    var body: some View {
        let isWideModel = inspectorWidth >= 340
        GeometryReader { geo in
            let canInline = geo.size.width >= inlineThreshold
            HStack(spacing: 0) {
                main()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isPresented && canInline {
                    Rectangle()
                        .fill(PrismColors.borderSubtle)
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
                    .background(PrismColors.surfaceBase)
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

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rowCount, id: \.self) { idx in
                if idx > 0 { SettingsCardDivider() }
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
                            .fill(PrismColors.fillSecondary)
                            .frame(width: idx.isMultiple(of: 2) ? 180 : 140, height: 11)
                        RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
                            .fill(PrismColors.fillSecondaryHover)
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

// MARK: - Unified Button Scale Tokens (Legacy Modifier Delegating to Purge Style)

enum PrismButtonSize {
    case hero
    case standard
    case compact

    var controlSize: ControlSize {
        switch self {
        case .hero: .large
        case .standard: .regular
        case .compact: .small
        }
    }

    var actionSize: PrismActionButtonStyle.Size {
        switch self {
        case .hero: .large
        case .standard: .regular
        case .compact: .small
        }
    }

    var minHeight: CGFloat {
        switch self {
        case .hero: 38
        case .standard: 30
        case .compact: 24
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .hero: 15
        case .standard: 13
        case .compact: 12
        }
    }
}

enum PrismButtonRole {
    case primary
    case secondary
    case destructive

    var actionRole: PrismActionButtonStyle.Role {
        switch self {
        case .primary: .primary
        case .secondary: .secondary
        case .destructive: .destructive
        }
    }
}

struct PrismButtonModifier: ViewModifier {
    let size: PrismButtonSize
    let role: PrismButtonRole
    let tint: Color?

    func body(content: Content) -> some View {
        content
            .buttonStyle(PrismActionButtonStyle(role: role.actionRole, size: size.actionSize))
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

// MARK: - Unified Icon Button (Purge Quiet Circle / Rounded Style)

enum PrismIconButtonSize {
    case toolbar
    case row
    case compact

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
        case .toolbar: PrismRadius.md
        case .row: PrismRadius.sm
        case .compact: PrismRadius.sm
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

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                let activeFG: Color = isActive
                    ? PrismColors.onActionPrimary
                    : (hovering ? (hoverColor ?? PrismColors.textPrimary) : PrismColors.textSecondary)
                let hoverBG: Color = {
                    if isActive { return PrismColors.actionPrimary }
                    guard hovering else {
                        return useGlass ? PrismColors.fillSecondary : .clear
                    }
                    if let hoverColor {
                        return hoverColor.opacity(0.14)
                    }
                    return PrismColors.fillSecondaryHover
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
                .opacity(isEnabled ? 1.0 : 0.45)
            }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel ?? helpText)
    }
}

// MARK: - Unified Interactive Chip Button (Purge FilterChip Style)

enum PrismChipSize {
    case regular
    case compact

    var minHeight: CGFloat {
        switch self {
        case .regular: 26
        case .compact: 24
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular: 12.5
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
        case .regular: 11
        case .compact: 9
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .regular: 4.5
        case .compact: 3.5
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

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let baseFont: Font = .system(size: size.fontSize, weight: isSelected ? .semibold : .medium)

        Button(action: action) {
            HoverReader { hovering in
                let bg: Color = {
                    if isSelected {
                        if tint == .green { return PrismColors.statusSafeFill }
                        if tint == .orange || tint == .yellow { return PrismColors.statusCheckFill }
                        if tint == .red { return PrismColors.statusDangerFill }
                        if tint == .blue || tint == .cyan || tint == .indigo { return PrismColors.statusInfoFill }
                        return PrismColors.surfaceRaised
                    }
                    return hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary
                }()
                let fg: Color = {
                    if let textColor { return textColor }
                    if isSelected {
                        if tint == .green { return PrismColors.statusSafeText }
                        if tint == .orange || tint == .yellow { return PrismColors.statusCheckText }
                        if tint == .red { return PrismColors.statusDangerText }
                        if tint == .blue || tint == .cyan || tint == .indigo { return PrismColors.statusInfoText }
                        return PrismColors.textPrimary
                    }
                    return hovering ? PrismColors.textPrimary : PrismColors.textSecondary
                }()
                let border: Color = isSelected ? PrismColors.borderStrong : PrismColors.borderSubtle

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
                .background(Capsule(style: .continuous).fill(bg))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(border, lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule(style: .continuous))
                .opacity(isEnabled ? 1.0 : 0.45)
            }
        }
        .buttonStyle(.plain)
        .help(helpText ?? "")
    }
}

// MARK: - Byte Formatter, Floating Toast & Hero Stage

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
    var tint: Color = .secondary
    var lineLimit: Int = 1
    var onDismiss: (() -> Void)? = nil

    private var resolvedTint: Color {
        if tint == .green || tint == .mint { return PrismColors.statusSafeText }
        if tint == .orange || tint == .yellow { return PrismColors.statusCheckText }
        if tint == .red { return PrismColors.statusDangerText }
        if tint == .blue || tint == .cyan { return PrismColors.statusInfoText }
        return PrismColors.textSecondary
    }

    var body: some View {
        HStack(spacing: PrismSpacing.xSmall) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(resolvedTint)

            Text(message)
                .font(PrismTypography.callout.weight(.medium))
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(lineLimit)
                .truncationMode(.middle)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.prism(.soft, size: .small))
            }

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("关闭"))
                .accessibilityLabel(L("关闭"))
            }
        }
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, PrismSpacing.xSmall)
        .background(Capsule(style: .continuous).fill(PrismColors.surfaceRaised))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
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
        VStack(spacing: 0) {
            Spacer(minLength: PrismSpacing.large)

            VStack(spacing: PrismSpacing.medium) {
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    )
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                    }

                VStack(spacing: PrismSpacing.xxSmallPlus) {
                    Text(title)
                        .font(PrismTypography.title)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(subtitle)
                        .font(PrismTypography.body)
                        .foregroundStyle(PrismColors.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !highlights.isEmpty {
                    HStack(spacing: PrismSpacing.xSmall) {
                        ForEach(highlights) { item in
                            HStack(spacing: 5) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(PrismColors.textSecondary)
                                Text(item.text)
                                    .font(PrismTypography.callout)
                                    .foregroundStyle(PrismColors.textSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            )
                        }
                    }
                }

                HStack(spacing: PrismSpacing.small) {
                    Button(action: primaryAction) {
                        Label(primaryTitle, systemImage: primarySymbol)
                    }
                    .buttonStyle(.prism(.primary, size: .large))
                    .disabled(primaryDisabled)

                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(.prism(.secondary, size: .large))
                    }
                }
                .padding(.top, PrismSpacing.xxSmall)

                footer()
            }
            .frame(maxWidth: 560)

            Spacer(minLength: PrismSpacing.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PrismSpacing.large)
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
