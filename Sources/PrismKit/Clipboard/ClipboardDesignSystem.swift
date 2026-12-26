// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 剪贴板调色板（Warm Graphite 暖石墨体系，适配 macOS 深浅色）

struct ClipboardPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var fallbackSurfaceTint: Color {
        PrismColors.surfaceBase.opacity(isDark ? 0.72 : 0.76)
    }

    var rimTop: Color {
        PrismColors.borderStrong
    }

    var rimBottom: Color {
        PrismColors.borderSubtle
    }

    var shadowAmbient: Color {
        isDark ? Color.black.opacity(0.42) : Color.black.opacity(0.14)
    }

    var shadowContact: Color {
        isDark ? Color.black.opacity(0.24) : Color.black.opacity(0.06)
    }

    var divider: Color {
        PrismColors.borderSubtle
    }

    var sidebarFill: Color {
        PrismColors.surfaceCard.opacity(isDark ? 0.45 : 0.55)
    }

    var subSurfaceFill: Color {
        PrismColors.fillSecondary
    }

    var previewWellFill: Color {
        PrismColors.surfaceCard.opacity(isDark ? 0.62 : 0.78)
    }

    var previewWellBorder: Color {
        PrismColors.borderSubtle
    }

    var rowSelectedFill: Color {
        PrismColors.fillSecondary
    }

    var rowBatchFill: Color {
        PrismColors.statusInfoFill
    }

    var rowHoverFill: Color {
        PrismColors.surfaceCardHover
    }

    var pressedFill: Color {
        PrismColors.fillSecondaryPressed
    }

    var chipRestFill: Color {
        PrismColors.fillSecondary
    }

    var chipHoverFill: Color {
        PrismColors.fillSecondaryHover
    }

    var rowActionFill: Color {
        PrismColors.fillSecondary
    }

    var rowActionHoverFill: Color {
        PrismColors.fillSecondaryHover
    }

    var rowActionPressedFill: Color {
        PrismColors.fillSecondaryPressed
    }

    var keyCapFill: Color {
        PrismColors.fillSecondary
    }

    var keyCapBorder: Color {
        PrismColors.borderStrong
    }
}

// MARK: - 玻璃与悬浮表面材质（与 FileSearchFloatingSurface 保持一致）

@available(macOS 26.0, *)
private final class ClipboardGlassView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearanceTint()
    }

    func syncAppearanceTint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        tintColor = isDark
            ? NSColor.hex(0x171615, alpha: 0.32)
            : NSColor.hex(0xF6F5F3, alpha: 0.22)
    }
}

@available(macOS 26.0, *)
private struct ClipboardGlassBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> ClipboardGlassView {
        let view = ClipboardGlassView()
        view.style = .regular
        view.cornerRadius = cornerRadius
        view.syncAppearanceTint()
        return view
    }

    func updateNSView(_ view: ClipboardGlassView, context: Context) {
        if view.cornerRadius != cornerRadius {
            view.cornerRadius = cornerRadius
        }
        view.syncAppearanceTint()
    }
}

/// 主面板背景材质：macOS 26+ 使用原生玻璃，14–15 使用 popover 毛玻璃加暖石墨轻柔层。
struct ClipboardSurfaceBackground: View {
    var cornerRadius: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ClipboardPalette(colorScheme)
        if #available(macOS 26.0, *) {
            ClipboardGlassBackdrop(cornerRadius: cornerRadius)
        } else {
            ZStack {
                VisualEffectBackground()
                palette.fallbackSurfaceTint
            }
        }
    }
}

/// 悬浮卡表面（用于悬停预览浮窗、大图灯箱等）。
struct ClipboardFloatingSurface: ViewModifier {
    let cornerRadius: CGFloat
    var shadow: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .clipShape(shape)
                .background {
                    ClipboardGlassBackdrop(cornerRadius: cornerRadius)
                }
                .overlay {
                    shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .shadow(color: shadow ? palette.shadowAmbient : .clear, radius: 10, y: 4)
                .shadow(color: shadow ? palette.shadowContact : .clear, radius: 2, y: 1)
        } else {
            content
                .clipShape(shape)
                .background {
                    ZStack {
                        VisualEffectBackground()
                        palette.fallbackSurfaceTint
                    }
                    .clipShape(shape)
                }
                .overlay {
                    shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .shadow(color: shadow ? palette.shadowAmbient : .clear, radius: 10, y: 4)
                .shadow(color: shadow ? palette.shadowContact : .clear, radius: 2, y: 1)
        }
    }
}

// MARK: - 微组件（分隔线、分组头、键帽、徽章）

struct ClipboardDivider: View {
    var axis: Axis = .horizontal
    var inset: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color = ClipboardPalette(colorScheme).divider
        if axis == .horizontal {
            Rectangle()
                .fill(color)
                .frame(height: 0.5)
                .padding(.horizontal, inset)
        } else {
            Rectangle()
                .fill(color)
                .frame(width: 0.5)
                .padding(.vertical, inset)
        }
    }
}

struct ClipboardSectionHeader: View {
    let title: String
    var isFirst: Bool = false
    var opensAbove: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    static let height: CGFloat = 22

    var body: some View {
        let palette = ClipboardPalette(colorScheme)
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PrismColors.textTertiary)
            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .padding(opensAbove ? .bottom : .top, isFirst ? 2 : 8)
        .padding(opensAbove ? .top : .bottom, 2)
    }
}

struct ClipboardKeyCap: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
        Text(verbatim: text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(PrismColors.textSecondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 17)
            .background(shape.fill(palette.keyCapFill))
            .overlay(shape.strokeBorder(palette.keyCapBorder, lineWidth: 0.5).allowsHitTesting(false))
    }
}

struct ClipboardBadgePill: View {
    let text: String
    var tint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ClipboardPalette(colorScheme)
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(tint ?? PrismColors.textSecondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
                    .fill(tint.map { $0.opacity(palette.isDark ? 0.18 : 0.12) } ?? palette.subSurfaceFill)
            )
    }
}

// MARK: - 按钮样式（Warm Graphite 暖石墨，对齐 FileSearch 按钮体系）

struct ClipboardToolButtonStyle: ButtonStyle {
    let active: Bool
    var cornerRadius: CGFloat = PrismRadius.sm
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = if active {
                configuration.isPressed
                    ? PrismColors.actionPrimaryPressed
                    : (hovering ? PrismColors.actionPrimaryHover : PrismColors.actionPrimary)
            } else {
                configuration.isPressed ? palette.pressedFill : (hovering ? palette.rowHoverFill : .clear)
            }
            let foreground: Color = active
                ? PrismColors.onActionPrimary
                : ((hovering || configuration.isPressed) ? PrismColors.textPrimary : PrismColors.textSecondary)
            configuration.label
                .foregroundStyle(foreground)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardToolButtonStyle {
    static func clipboardTool(active: Bool = false, cornerRadius: CGFloat = PrismRadius.sm) -> Self {
        ClipboardToolButtonStyle(active: active, cornerRadius: cornerRadius)
    }
}

struct ClipboardFilterChipStyle: ButtonStyle {
    let selected: Bool
    let tinted: Bool
    var cornerRadius: CGFloat = PrismRadius.sm
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let filled = selected && tinted
            let fill: Color = if filled {
                configuration.isPressed
                    ? PrismColors.actionPrimaryPressed
                    : (hovering ? PrismColors.actionPrimaryHover : PrismColors.actionPrimary)
            } else if selected {
                palette.chipRestFill
            } else {
                configuration.isPressed ? palette.pressedFill : (hovering ? palette.chipHoverFill : .clear)
            }
            let foreground: Color = if filled {
                PrismColors.onActionPrimary
            } else if selected || hovering || configuration.isPressed {
                PrismColors.textPrimary
            } else {
                PrismColors.textSecondary
            }
            configuration.label
                .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                .foregroundStyle(foreground)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardFilterChipStyle {
    static func clipboardFilter(selected: Bool, tinted: Bool, cornerRadius: CGFloat = PrismRadius.sm) -> Self {
        ClipboardFilterChipStyle(selected: selected, tinted: tinted, cornerRadius: cornerRadius)
    }
}

struct ClipboardActionChipStyle: ButtonStyle {
    var cornerRadius: CGFloat = PrismRadius.sm
    var destructive: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = if destructive {
                configuration.isPressed
                    ? PrismColors.actionDestructivePressed
                    : (hovering ? PrismColors.actionDestructiveHover : PrismColors.actionDestructive)
            } else {
                configuration.isPressed
                    ? palette.rowActionPressedFill
                    : (hovering ? palette.rowActionHoverFill : palette.rowActionFill)
            }
            let foreground: Color = if destructive {
                .white
            } else {
                (hovering || configuration.isPressed) ? PrismColors.textPrimary : PrismColors.textSecondary
            }
            configuration.label
                .foregroundStyle(foreground)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardActionChipStyle {
    static func clipboardActionChip(cornerRadius: CGFloat = PrismRadius.sm, destructive: Bool = false) -> Self {
        ClipboardActionChipStyle(cornerRadius: cornerRadius, destructive: destructive)
    }
}

struct ClipboardPrimaryButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 7
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = configuration.isPressed
                ? PrismColors.actionPrimaryPressed
                : (hovering ? PrismColors.actionPrimaryHover : PrismColors.actionPrimary)
            configuration.label
                .foregroundStyle(PrismColors.onActionPrimary)
                .background(shape.fill(fill))
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardPrimaryButtonStyle {
    static func clipboardPrimary(cornerRadius: CGFloat = 7) -> Self {
        ClipboardPrimaryButtonStyle(cornerRadius: cornerRadius)
    }
}
