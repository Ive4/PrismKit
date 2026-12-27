// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 搜索面板调色板（Warm Graphite 暖石墨体系，适配 macOS 深浅色）

struct FileSearchPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var glassTintColor: NSColor? {
        isDark
            ? NSColor.hex(0x171615, alpha: 0.32)
            : NSColor.hex(0xF6F5F3, alpha: 0.22)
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

    var gripIdle: Color {
        PrismColors.borderStrong
    }

    var rowSelectedFill: Color {
        PrismColors.fillSecondary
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

// MARK: - 整窗单一悬浮玻璃材质（无内嵌二次玻璃）

@available(macOS 26.0, *)
private final class SearchGlassView: NSGlassEffectView {
    private var appliedIsDark: Bool?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearanceTint()
    }

    func syncAppearanceTint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard appliedIsDark != isDark else { return }
        appliedIsDark = isDark
        tintColor = isDark
            ? NSColor.hex(0x171615, alpha: 0.32)
            : NSColor.hex(0xF6F5F3, alpha: 0.22)
    }
}

@available(macOS 26.0, *)
private struct SearchGlassBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> SearchGlassView {
        let view = SearchGlassView()
        view.style = .regular
        view.cornerRadius = cornerRadius
        view.syncAppearanceTint()
        return view
    }

    func updateNSView(_ view: SearchGlassView, context: Context) {
        if view.cornerRadius != cornerRadius {
            view.cornerRadius = cornerRadius
        }
        view.syncAppearanceTint()
    }
}

struct FileSearchFloatingSurface: ViewModifier {
    let cornerRadius: CGFloat
    var enabled: Bool = true
    var shadow: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if enabled {
            let palette = FileSearchPalette(colorScheme)
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            if #available(macOS 26.0, *) {
                content
                    .clipShape(shape)
                    .background {
                        SearchGlassBackdrop(cornerRadius: cornerRadius)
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
        } else {
            content
        }
    }
}

// MARK: - 极简微组件与无边框扁平按钮样式

struct FileSearchDivider: View {
    var axis: Axis = .horizontal
    var inset: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color = FileSearchPalette(colorScheme).divider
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

struct FileSearchSectionHeader: View {
    let title: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = FileSearchPalette(colorScheme)
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PrismColors.textTertiary)
            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
        }
        .padding(.horizontal, 10)
        .frame(height: FileSearchView.sectionHeaderHeight)
    }
}

struct FileSearchKeyCap: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = FileSearchPalette(colorScheme)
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

struct FileSearchKeyHint: View {
    let key: String
    let action: String

    var body: some View {
        HStack(spacing: 5) {
            FileSearchKeyCap(text: key)
            Text(action)
                .font(.system(size: 11))
                .foregroundStyle(PrismColors.textSecondary)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

struct FileSearchBadgePill: View {
    let text: String
    var tint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = FileSearchPalette(colorScheme)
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

struct FileSearchActionChipStyle: ButtonStyle {
    let cornerRadius: CGFloat
    var destructive = false
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = FileSearchPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = if destructive {
                configuration.isPressed
                    ? PrismColors.actionDestructivePressed
                    : (hovering ? PrismColors.actionDestructiveHover : PrismColors.actionDestructive)
            } else {
                configuration.isPressed ? palette.rowActionPressedFill : (hovering ? palette.rowActionHoverFill : palette.rowActionFill)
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

extension ButtonStyle where Self == FileSearchActionChipStyle {
    static func searchActionChip(cornerRadius: CGFloat = PrismRadius.sm, destructive: Bool = false) -> Self {
        FileSearchActionChipStyle(cornerRadius: cornerRadius, destructive: destructive)
    }
}

struct FileSearchGhostButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = FileSearchPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HoverReader { hovering in
            let fill: Color = configuration.isPressed ? palette.pressedFill : (hovering ? palette.rowHoverFill : .clear)
            configuration.label
                .foregroundStyle((hovering || configuration.isPressed) ? PrismColors.textPrimary : PrismColors.textSecondary)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == FileSearchGhostButtonStyle {
    static func searchGhostButton(cornerRadius: CGFloat = PrismRadius.sm) -> Self {
        FileSearchGhostButtonStyle(cornerRadius: cornerRadius)
    }
}

struct FileSearchToolButtonStyle: ButtonStyle {
    let active: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = FileSearchPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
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

extension ButtonStyle where Self == FileSearchToolButtonStyle {
    static func searchToolButton(active: Bool = false) -> Self {
        FileSearchToolButtonStyle(active: active)
    }
}
