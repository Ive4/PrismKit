// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 搜索面板调色板（参考 WinShun liquid 极简中性层次，适配 macOS 深浅色）

struct FileSearchPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var glassTintColor: NSColor? {
        isDark ? NSColor.black.withAlphaComponent(0.24) : nil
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
        isDark ? Color.black.opacity(0.14) : Color.black.opacity(0.025)
    }

    var gripIdle: Color {
        isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.16)
    }

    var rowSelectedFill: Color {
        isDark ? Color.white.opacity(0.115) : Color.black.opacity(0.075)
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

// MARK: - 整窗单一悬浮玻璃材质（无内嵌二次玻璃）

@available(macOS 26.0, *)
private final class SearchGlassView: NSGlassEffectView {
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
        .frame(height: FileSearchView.sectionHeaderHeight)
    }
}

struct FileSearchKeyCap: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = FileSearchPalette(colorScheme)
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

struct FileSearchKeyHint: View {
    let key: String
    let action: String

    var body: some View {
        HStack(spacing: 5) {
            FileSearchKeyCap(text: key)
            Text(action)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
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
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(tint.map { $0.opacity(palette.isDark ? 0.18 : 0.11) } ?? palette.subSurfaceFill)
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
                Color.red.opacity(configuration.isPressed ? 1.0 : hovering ? 0.95 : 0.85)
            } else {
                configuration.isPressed ? palette.rowActionPressedFill : (hovering ? palette.rowActionHoverFill : palette.rowActionFill)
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

extension ButtonStyle where Self == FileSearchActionChipStyle {
    static func searchActionChip(cornerRadius: CGFloat = 6, destructive: Bool = false) -> Self {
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
                .foregroundStyle((hovering || configuration.isPressed) ? .primary : .secondary)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
    }
}

extension ButtonStyle where Self == FileSearchGhostButtonStyle {
    static func searchGhostButton(cornerRadius: CGFloat = 6) -> Self {
        FileSearchGhostButtonStyle(cornerRadius: cornerRadius)
    }
}

struct FileSearchToolButtonStyle: ButtonStyle {
    let active: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = FileSearchPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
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

extension ButtonStyle where Self == FileSearchToolButtonStyle {
    static func searchToolButton(active: Bool = false) -> Self {
        FileSearchToolButtonStyle(active: active)
    }
}
