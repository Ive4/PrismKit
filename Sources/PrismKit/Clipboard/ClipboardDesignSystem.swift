// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 剪贴板调色板（对齐 FileSearchPalette 极简中性层次，适配 macOS 深浅色）

struct ClipboardPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var fallbackSurfaceTint: Color {
        isDark ? Color.black.opacity(0.10) : Color.white.opacity(0.22)
    }

    var rimTop: Color {
        isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.78)
    }

    var rimBottom: Color {
        isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.10)
    }

    var shadowAmbient: Color {
        isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.16)
    }

    var shadowContact: Color {
        isDark ? Color.black.opacity(0.20) : Color.black.opacity(0.06)
    }

    var divider: Color {
        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)
    }

    var sidebarFill: Color {
        isDark ? Color.white.opacity(0.025) : Color.black.opacity(0.02)
    }

    var subSurfaceFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    var previewWellFill: Color {
        isDark ? Color.black.opacity(0.14) : Color.black.opacity(0.028)
    }

    var previewWellBorder: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    var rowSelectedFill: Color {
        isDark ? Color.white.opacity(0.115) : Color.black.opacity(0.075)
    }

    var rowBatchFill: Color {
        Color.accentColor.opacity(isDark ? 0.18 : 0.11)
    }

    var rowHoverFill: Color {
        isDark ? Color.white.opacity(0.055) : Color.black.opacity(0.038)
    }

    var pressedFill: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.07)
    }

    var chipRestFill: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.065)
    }

    var chipHoverFill: Color {
        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
    }

    var rowActionFill: Color {
        isDark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }

    var rowActionHoverFill: Color {
        isDark ? Color.white.opacity(0.17) : Color.black.opacity(0.135)
    }

    var rowActionPressedFill: Color {
        isDark ? Color.white.opacity(0.23) : Color.black.opacity(0.19)
    }

    var keyCapFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    var keyCapBorder: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.09)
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
        tintColor = isDark ? NSColor.black.withAlphaComponent(0.24) : nil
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

/// 主面板背景材质：macOS 26+ 使用原生玻璃，14–15 使用 popover 毛玻璃加轻柔中性层。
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

/// 无边框悬浮卡表面（用于悬停预览浮窗、大图灯箱等）。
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
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [palette.rimTop, palette.rimBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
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
                .foregroundStyle(.secondary)
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [palette.divider, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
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
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Text(verbatim: text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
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
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(tint.map { $0.opacity(palette.isDark ? 0.18 : 0.11) } ?? palette.subSurfaceFill)
            )
    }
}

// MARK: - 按钮样式（对齐 FileSearch 按钮体系）

struct ClipboardToolButtonStyle: ButtonStyle {
    let active: Bool
    var cornerRadius: CGFloat = 6
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = if active {
                Color.accentColor.opacity(configuration.isPressed ? 0.85 : 1.0)
            } else {
                configuration.isPressed ? palette.pressedFill : (hovering ? palette.rowHoverFill : .clear)
            }
            let foreground: AnyShapeStyle = active
                ? AnyShapeStyle(Color.white)
                : ((hovering || configuration.isPressed) ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            configuration.label
                .foregroundStyle(foreground)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardToolButtonStyle {
    static func clipboardTool(active: Bool = false, cornerRadius: CGFloat = 6) -> Self {
        ClipboardToolButtonStyle(active: active, cornerRadius: cornerRadius)
    }
}

struct ClipboardFilterChipStyle: ButtonStyle {
    let selected: Bool
    let tinted: Bool
    var cornerRadius: CGFloat = 6
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let filled = selected && tinted
            let fill: Color = if filled {
                Color.accentColor.opacity(configuration.isPressed ? 0.85 : 1.0)
            } else if selected {
                palette.chipRestFill
            } else {
                configuration.isPressed ? palette.pressedFill : (hovering ? palette.chipHoverFill : .clear)
            }
            let foreground: AnyShapeStyle = if filled {
                AnyShapeStyle(Color.white)
            } else if selected || hovering || configuration.isPressed {
                AnyShapeStyle(.primary)
            } else {
                AnyShapeStyle(.secondary)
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
    static func clipboardFilter(selected: Bool, tinted: Bool, cornerRadius: CGFloat = 6) -> Self {
        ClipboardFilterChipStyle(selected: selected, tinted: tinted, cornerRadius: cornerRadius)
    }
}

struct ClipboardActionChipStyle: ButtonStyle {
    var cornerRadius: CGFloat = 6
    var destructive: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = ClipboardPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = if destructive {
                Color.red.opacity(configuration.isPressed ? 1.0 : hovering ? 0.95 : 0.86)
            } else {
                configuration.isPressed
                    ? palette.rowActionPressedFill
                    : (hovering ? palette.rowActionHoverFill : palette.rowActionFill)
            }
            let foreground: AnyShapeStyle = if destructive {
                AnyShapeStyle(Color.white)
            } else {
                (hovering || configuration.isPressed) ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
            }
            configuration.label
                .foregroundStyle(foreground)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardActionChipStyle {
    static func clipboardActionChip(cornerRadius: CGFloat = 6, destructive: Bool = false) -> Self {
        ClipboardActionChipStyle(cornerRadius: cornerRadius, destructive: destructive)
    }
}

struct ClipboardPrimaryButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 7
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let opacity: Double = !isEnabled ? 0.38 : (configuration.isPressed ? 0.82 : (hovering ? 0.92 : 1.0))
            configuration.label
                .foregroundStyle(Color.white.opacity(isEnabled ? 1 : 0.72))
                .background(shape.fill(Color.accentColor.opacity(opacity)))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == ClipboardPrimaryButtonStyle {
    static func clipboardPrimary(cornerRadius: CGFloat = 7) -> Self {
        ClipboardPrimaryButtonStyle(cornerRadius: cornerRadius)
    }
}
