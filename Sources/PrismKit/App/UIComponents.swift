// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

#if DEBUG
enum ScreenshotRenderMode {
    static var disableLiquidGlass = false
    static var shouldUseLiquidGlass: Bool { !disableLiquidGlass }
}
#else
enum ScreenshotRenderMode {
    static let shouldUseLiquidGlass = true
}
#endif

extension Text {
    func settingsFooter() -> some View {
        font(PrismTypography.metadata).foregroundStyle(PrismColors.textSecondary)
    }
}

/// 克制的扁平圆角图标块（对齐 Purge `AppStyle.IconTile`，去除了渐变与发光）。
struct IconBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 20
    var customIcon: AnyView? = nil

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(PrismColors.fillSecondary)
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
            )
            .overlay {
                if let customIcon {
                    customIcon
                        .foregroundStyle(resolvedTint)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(resolvedTint)
                }
            }
    }

    private var resolvedTint: Color {
        if tint == .green || tint == .mint { return PrismColors.statusSafeText }
        if tint == .orange || tint == .yellow { return PrismColors.statusCheckText }
        if tint == .red { return PrismColors.statusDangerText }
        if tint == .blue || tint == .cyan || tint == .indigo { return PrismColors.textPrimary }
        return PrismColors.textPrimary
    }
}

/// 设置页顶部页眉（对齐 Purge 无边框页眉风格）。
struct SettingsPageHeader<Accessory: View>: View {
    let tab: SettingsTab
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: PrismSpacing.small) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(tab.headline)
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(subtitle)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: PrismSpacing.small)
            accessory
        }
        .padding(.vertical, PrismSpacing.xxSmall)
    }
}

extension SettingsPageHeader where Accessory == EmptyView {
    init(tab: SettingsTab, subtitle: String) {
        self.init(tab: tab, subtitle: subtitle) { EmptyView() }
    }
}

/// 只用来说明、没有开关的一行：左边小图标，标题和说明。
struct InfoRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PrismSpacing.xSmall) {
            Image(systemName: symbol)
                .foregroundStyle(PrismColors.textTertiary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                Text(title)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(detail)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 鼠标停在上面

/// 鼠标停在上面没有。不能用 @State（命令行工具缺宏插件），每个用到的视图自带一个 @StateObject
final class HoverState: ObservableObject {
    @Published var isHovered = false
    #if DEBUG
    /// 截图用：所有按钮都画成鼠标停在上面的样子
    static var previewAll = false
    #endif
}

/// 把“鼠标停在上面没有”交给里面的视图。不能点（disabled）时当作没停在上面
struct HoverReader<Content: View>: View {
    @StateObject private var state = HoverState()
    @Environment(\.isEnabled) private var isEnabled
    private let content: (Bool) -> Content

    init(@ViewBuilder content: @escaping (Bool) -> Content) {
        self.content = content
    }

    private var hovering: Bool {
        #if DEBUG
        if HoverState.previewAll { return isEnabled }
        #endif
        return state.isHovered && isEnabled
    }

    var body: some View {
        content(hovering)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { inside in
                if state.isHovered != inside { state.isHovered = inside }
            }
    }
}

/// 浅灰底的小按钮：暖石墨风格，hover 稍微加深，destructive 为红底白字。
struct ChipButtonStyle<S: Shape>: ButtonStyle {
    let shape: S
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            configuration.label
                .foregroundStyle(foreground(hovering || configuration.isPressed))
                .background(shape.fill(fill(hovering, pressed: configuration.isPressed)))
                .contentShape(shape)
        }
    }

    private func fill(_ hovering: Bool, pressed: Bool) -> Color {
        if destructive {
            return pressed
                ? PrismColors.actionDestructivePressed
                : (hovering ? PrismColors.actionDestructiveHover : PrismColors.actionDestructive)
        }
        return pressed
            ? PrismColors.fillSecondaryPressed
            : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
    }

    private func foreground(_ active: Bool) -> Color {
        if destructive { return .white }
        return active ? PrismColors.textPrimary : PrismColors.textSecondary
    }
}

extension ButtonStyle where Self == ChipButtonStyle<RoundedRectangle> {
    static func chip(cornerRadius: CGFloat = PrismRadius.sm, destructive: Bool = false) -> Self {
        ChipButtonStyle(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), destructive: destructive)
    }
}

/// 文字链接（“打开系统设置”）：暖石墨高对比文字，hover 加下划线并切换手形指针。
struct HoverLinkStyle: ButtonStyle {
    var color: Color? = PrismColors.textPrimary

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            configuration.label
                .foregroundStyle(ifGiven: color)
                .underline(hovering)
                .opacity(configuration.isPressed ? 0.6 : 1)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .linkCursor()
        }
    }
}

extension ButtonStyle where Self == HoverLinkStyle {
    static var hoverLink: Self { HoverLinkStyle() }
}

/// 只有图标的按钮：平时三级灰，hover 出现柔和圆角底板并加深到主文字色或语义色。
struct HoverIconStyle: ButtonStyle {
    var color: Color = PrismColors.textPrimary
    var size: PrismIconButtonSize? = nil
    var cornerRadius: CGFloat? = nil
    var showHoverBackdrop = true

    func makeBody(configuration: Configuration) -> some View {
        HoverIconBody(
            configuration: configuration,
            color: color,
            size: size,
            cornerRadius: cornerRadius,
            showHoverBackdrop: showHoverBackdrop
        )
    }
}

private struct HoverIconBody: View {
    let configuration: ButtonStyleConfiguration
    let color: Color
    let size: PrismIconButtonSize?
    let cornerRadius: CGFloat?
    let showHoverBackdrop: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let radius = cornerRadius ?? size?.cornerRadius ?? PrismRadius.sm
        let isSemanticColor = color != .primary && color != .secondary && color != PrismColors.textPrimary
        HoverReader { hovering in
            let backdrop: Color = {
                guard showHoverBackdrop && hovering else { return .clear }
                if isSemanticColor {
                    return color.opacity(0.14)
                }
                return PrismColors.fillSecondaryHover
            }()
            configuration.label
                .modifier(OptionalSquareFrameModifier(size: size?.hitSize))
                .foregroundStyle(hovering ? color : PrismColors.textSecondary)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(backdrop)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1.0) : 0.45)
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .contentShape(Rectangle())
        }
    }
}

private struct OptionalSquareFrameModifier: ViewModifier {
    let size: CGFloat?

    func body(content: Content) -> some View {
        if let size {
            content.frame(width: size, height: size)
        } else {
            content
        }
    }
}

/// 有颜色的按钮：鼠标停在上面时盖一层柔和蒙版，按下再深一点。
struct HoverTintStyle<S: Shape>: ButtonStyle {
    let shape: S

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(HoverTint(shape: shape, pressed: configuration.isPressed))
    }
}

private struct HoverTint<S: Shape>: ViewModifier {
    let shape: S
    var pressed = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        HoverReader { hovering in
            let level: Double = pressed ? 2 : hovering ? 1 : 0
            content.overlay(
                shape.fill(colorScheme == .dark ? Color.white.opacity(0.08 * level) : Color.black.opacity(0.05 * level))
                    .allowsHitTesting(false)
            )
        }
    }
}

/// 系统样式的按钮加上悬停效果（仅用于仍需保留原生风格的地方）。
private struct NativeButtonHover: ViewModifier {
    @Environment(\.controlSize) private var controlSize

    func body(content: Content) -> some View {
        content.modifier(HoverTint(shape: shape))
    }

    private var shape: AnyShape {
        switch controlSize {
        case .mini: AnyShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        case .small: AnyShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        case .large, .extraLarge: AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        default: AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

extension View {
    /// 系统样式的按钮加上悬停效果。要放在 .controlSize 前面，才知道按钮多大
    @ViewBuilder func nativeButtonHover() -> some View {
        if #available(macOS 26.0, *) {
            modifier(NativeButtonHover())
        } else {
            self
        }
    }

    /// 给了颜色才设，没给就用外面的
    @ViewBuilder func foregroundStyle(ifGiven color: Color?) -> some View {
        if let color {
            foregroundStyle(color)
        } else {
            self
        }
    }

    /// 手形指针（macOS 15 起才有，14 上不换）
    @ViewBuilder func linkCursor() -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(.link)
        } else {
            self
        }
    }
}

/// 毛玻璃背景，透出窗口后面的内容。
struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

/// 应用的图标和名字，按应用标识查，查过的记下来。只在主线程上使用。
enum AppInfo {
    private static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    private static var missingIcons: Set<String> = []
    private static var names: [String: String] = [:]

    static func icon(_ bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = iconCache.object(forKey: bundleID as NSString) { return cached }
        if missingIcons.contains(bundleID) { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            if missingIcons.count >= 128 { missingIcons.removeAll() }
            missingIcons.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        iconCache.setObject(icon, forKey: bundleID as NSString)
        return icon
    }

    static func clearIconCache() {
        iconCache.removeAllObjects()
        missingIcons.removeAll()
    }

    static func name(_ bundleID: String) -> String {
        if let cached = names[bundleID] { return cached }
        var name = bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
        }
        if names.count >= 256 { names.removeAll() }
        names[bundleID] = name
        return name
    }
}
