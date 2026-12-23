// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 调色板与材质

struct SettingsPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var canvasBackground: Color {
        isDark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.955, green: 0.958, blue: 0.966)
    }

    var cardFill: Color {
        isDark ? Color.white.opacity(0.055) : Color.white.opacity(0.94)
    }

    var nestedCardFill: Color {
        isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.025)
    }

    var cardBorderTop: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.075)
    }

    var cardBorderBottom: Color {
        isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.075)
    }

    var cardShadow: Color {
        isDark ? .clear : Color.black.opacity(0.035)
    }

    var divider: Color {
        isDark ? Color.white.opacity(0.085) : Color.black.opacity(0.065)
    }

    var subSurfaceFill: Color {
        isDark ? Color.white.opacity(0.085) : Color.black.opacity(0.048)
    }

    var keyCapFill: Color {
        isDark ? Color.white.opacity(0.10) : Color.white
    }

    var keyCapBorder: Color {
        isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14)
    }

    var keyCapShadow: Color {
        isDark ? Color.black.opacity(0.45) : Color.black.opacity(0.09)
    }

    var sidebarSeparator: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    var segmentedTrackFill: Color {
        isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.055)
    }

    var segmentedTrackBorder: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.06)
    }

    var segmentedPillTint: Color {
        isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.88)
    }

    var searchFieldFill: Color {
        isDark ? Color.white.opacity(0.075) : Color.black.opacity(0.048)
    }

    var searchFieldBorder: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)
    }
}

// MARK: - Liquid Glass 适配（macOS 26+ 使用原生玻璃，14–15 自动回退）

struct SettingsGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    init(spacing: CGFloat = 6, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

@available(macOS 26.0, *)
private func makeSettingsGlass(tint: Color? = nil, interactive: Bool = true) -> Glass {
    var glass: Glass = .regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive()
    }
    return glass
}

struct SettingsGlassPillModifier<S: InsettableShape>: ViewModifier {
    let selected: Bool
    let shape: S
    let tint: Color
    let id: String
    let namespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            if selected {
                content
                    .glassEffect(makeSettingsGlass(tint: tint, interactive: true), in: shape)
                    .glassEffectID(id, in: namespace)
            } else {
                content
            }
        } else if selected {
            let isDark = colorScheme == .dark
            content
                .background(
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay(shape.fill(tint))
                        .overlay(
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(isDark ? 0.24 : 0.85),
                                        Color.white.opacity(isDark ? 0.05 : 0.25),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                        )
                        .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.06), radius: 2, y: 1)
                        .matchedGeometryEffect(id: id, in: namespace)
                )
        } else {
            content
        }
    }
}

// MARK: - 页面滚动骨架与顶部 Hero 卡片

struct SettingsScrollPage<Accessory: View, Content: View>: View {
    let tab: SettingsTab
    let subtitle: String
    var heroAnchor: SettingsItem.ID? = nil
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    @EnvironmentObject private var selection: SettingsSelection
    @Environment(\.colorScheme) private var colorScheme

    init(
        tab: SettingsTab,
        subtitle: String,
        heroAnchor: SettingsItem.ID? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.tab = tab
        self.subtitle = subtitle
        self.heroAnchor = heroAnchor
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    SettingsHeroCard(tab: tab, subtitle: subtitle, accessory: accessory)
                        .settingsAnchor(heroAnchor)
                    content()
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .background(palette.canvasBackground.ignoresSafeArea())
            .onAppear { reveal(proxy) }
            .onChange(of: selection.highlight) { reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard let id = selection.highlight else { return }
        // 等待页面切换、分段切换或折叠区块展开完成再滚动定位
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.easeInOut(duration: 0.28)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }
}

extension SettingsScrollPage where Accessory == EmptyView {
    init(
        tab: SettingsTab,
        subtitle: String,
        heroAnchor: SettingsItem.ID? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(tab: tab, subtitle: subtitle, heroAnchor: heroAnchor, accessory: { EmptyView() }, content: content)
    }
}

struct SettingsHeroCard<Accessory: View>: View {
    let tab: SettingsTab
    let subtitle: String
    @ViewBuilder let accessory: () -> Accessory
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(tab.tint.opacity(palette.isDark ? 0.24 : 0.14))
                    .frame(width: 52, height: 52)
                    .blur(radius: 6)
                IconBadge(symbol: tab.symbol, tint: tab.tint, size: 42)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tab.headline)
                    .font(.title3.weight(.semibold))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(shape.fill(palette.cardFill))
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

// MARK: - 卡片容器与分隔线

struct SettingsCard<HeaderTrailing: View, Footer: View, Content: View>: View {
    let title: String?
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    init(
        title: String? = nil,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.title = title
        self.headerTrailing = headerTrailing
        self.content = content
        self.footer = footer
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            if title != nil || HeaderTrailing.self != EmptyView.self {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let title {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    headerTrailing()
                }
                .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .opacity(isEnabled ? 1 : 0.52)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            .shadow(color: palette.cardShadow, radius: 4, y: 1)

            if Footer.self != EmptyView.self {
                footer()
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

extension SettingsCard where HeaderTrailing == EmptyView, Footer == EmptyView {
    init(
        title: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, headerTrailing: { EmptyView() }, content: content, footer: { EmptyView() })
    }
}

extension SettingsCard where HeaderTrailing == EmptyView, Footer == Text {
    init(
        title: String? = nil,
        footer: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, headerTrailing: { EmptyView() }, content: content, footer: { Text(footer) })
    }
}

extension SettingsCard where HeaderTrailing == EmptyView, Footer == Text? {
    init(
        title: String? = nil,
        optionalFooter: String?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            headerTrailing: { EmptyView() },
            content: content,
            footer: { optionalFooter.map { Text($0) } }
        )
    }
}

extension SettingsCard where HeaderTrailing == EmptyView {
    init(
        title: String? = nil,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.init(title: title, headerTrailing: { EmptyView() }, content: content, footer: footer)
    }
}

extension SettingsCard where Footer == EmptyView {
    init(
        title: String? = nil,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, headerTrailing: headerTrailing, content: content, footer: { EmptyView() })
    }
}

extension SettingsCard where Footer == Text {
    init(
        title: String? = nil,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        footer: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, headerTrailing: headerTrailing, content: content, footer: { Text(footer) })
    }
}

extension SettingsCard where Footer == Text? {
    init(
        title: String? = nil,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        optionalFooter: String?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            headerTrailing: headerTrailing,
            content: content,
            footer: { optionalFooter.map { Text($0) } }
        )
    }
}

struct SettingsCardDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(SettingsPalette(colorScheme).divider)
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }
}

// MARK: - 标准行组件

struct SettingsRow<Control: View>: View {
    let symbol: String?
    let symbolColor: Color
    let title: String
    let subtitle: String?
    @ViewBuilder let control: () -> Control

    init(
        symbol: String? = nil,
        symbolColor: Color = .secondary,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.symbol = symbol
        self.symbolColor = symbolColor
        self.title = title
        self.subtitle = subtitle
        self.control = control
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(symbolColor)
                    .frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 42)
    }
}

struct SettingsToggleRow: View {
    let symbol: String?
    let symbolColor: Color
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool

    init(
        symbol: String? = nil,
        symbolColor: Color = .secondary,
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>
    ) {
        self.symbol = symbol
        self.symbolColor = symbolColor
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(symbol: symbol, symbolColor: symbolColor, title: title, subtitle: subtitle) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
    }
}

struct SettingsPickerRow<SelectionValue: Hashable, Options: View>: View {
    let symbol: String?
    let symbolColor: Color
    let title: String
    let subtitle: String?
    @Binding var selection: SelectionValue
    @ViewBuilder let options: () -> Options

    init(
        symbol: String? = nil,
        symbolColor: Color = .secondary,
        title: String,
        subtitle: String? = nil,
        selection: Binding<SelectionValue>,
        @ViewBuilder options: @escaping () -> Options
    ) {
        self.symbol = symbol
        self.symbolColor = symbolColor
        self.title = title
        self.subtitle = subtitle
        self._selection = selection
        self.options = options
    }

    var body: some View {
        SettingsRow(symbol: symbol, symbolColor: symbolColor, title: title, subtitle: subtitle) {
            Picker(title, selection: $selection) {
                options()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }
}

struct SettingsSliderRow<Detail: View>: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let minLabel: String
    let maxLabel: String
    @ViewBuilder let detail: () -> Detail

    @Environment(\.colorScheme) private var colorScheme

    init(
        title: String,
        valueText: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double,
        minLabel: String,
        maxLabel: String,
        @ViewBuilder detail: @escaping () -> Detail
    ) {
        self.title = title
        self.valueText = valueText
        self._value = value
        self.range = range
        self.step = step
        self.minLabel = minLabel
        self.maxLabel = maxLabel
        self.detail = detail
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                detail()
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 8) {
                    Text(valueText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(palette.subSurfaceFill))
                    HStack(spacing: 6) {
                        Text(minLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Slider(value: $value, in: range, step: step)
                            .frame(width: 156)
                        Text(maxLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 42)
    }
}

struct SettingsShortcutRow: View {
    var symbol: String? = nil
    let title: String
    let subtitle: String?
    @Binding var shortcut: WinShortcut?
    var validationMessage: ((WinShortcut) -> String?)? = nil

    var body: some View {
        SettingsRow(symbol: symbol, title: title, subtitle: subtitle) {
            HStack(spacing: 8) {
                ShortcutRecorder(shortcut: $shortcut, validationMessage: validationMessage)
                    .fixedSize()
                    .nativeButtonHover()
                if shortcut != nil {
                    Button { shortcut = nil } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.chip())
                    .help(L("清除快捷键"))
                    .accessibilityLabel(L("清除快捷键"))
                }
            }
        }
    }
}

struct SettingsInfoRow: View {
    let symbol: String
    var symbolColor: Color = .secondary
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(symbolColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - 视觉化反馈组件（横幅、分段控件、键帽、状态胶囊）

struct SettingsBanner: View {
    enum Tone {
        case warning, info, success

        var color: Color {
            switch self {
            case .warning: .orange
            case .info: .blue
            case .success: .green
            }
        }
    }

    let tone: Tone
    let symbol: String
    let title: String
    let detail: String?
    let primaryTitle: String?
    let primaryAction: (() -> Void)?
    let secondaryTitle: String?
    let secondaryAction: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    init(
        tone: Tone = .warning,
        symbol: String,
        title: String,
        detail: String? = nil,
        primaryTitle: String? = nil,
        primaryAction: (() -> Void)? = nil,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.primaryTitle = primaryTitle
        self.primaryAction = primaryAction
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let accent = tone.color
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 10)

            if secondaryTitle != nil || primaryTitle != nil {
                VStack(alignment: .trailing, spacing: 5) {
                    if let primaryTitle, let primaryAction {
                        Button(primaryTitle, action: primaryAction)
                            .buttonStyle(.borderedProminent)
                            .tint(tone == .warning ? .orange : .accentColor)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                    }
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(.hoverLink)
                            .font(.system(size: 11.5))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(shape.fill(accent.opacity(isDark ? 0.14 : 0.085)))
        .overlay(
            shape.strokeBorder(accent.opacity(isDark ? 0.34 : 0.24), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }
}

struct SettingsSegmentedControl<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var symbol: ((Item) -> String?)? = nil
    var dotColor: ((Item) -> Color?)? = nil
    var equalWidth = true

    @Namespace private var pillNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        SettingsGlassGroup(spacing: 4) {
            HStack(spacing: 3) {
                ForEach(items) { item in
                    let selected = selection == item
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            selection = item
                        }
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 5) {
                                if let symbolName = symbol?(item) {
                                    Image(systemName: symbolName)
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                Text(title(item))
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                if let dot = dotColor?(item) {
                                    Circle()
                                        .fill(dot)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .foregroundStyle(selected ? .primary : (hovering ? .primary : .secondary))
                            .padding(.horizontal, equalWidth ? 10 : 12)
                            .padding(.vertical, 5.5)
                            .frame(maxWidth: equalWidth ? .infinity : nil)
                            .contentShape(Capsule())
                            .modifier(
                                SettingsGlassPillModifier(
                                    selected: selected,
                                    shape: Capsule(),
                                    tint: palette.segmentedPillTint,
                                    id: "segmentedPill",
                                    namespace: pillNamespace
                                )
                            )
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(3)
        .background(Capsule().fill(palette.segmentedTrackFill))
        .overlay(Capsule().strokeBorder(palette.segmentedTrackBorder, lineWidth: 0.5))
    }
}

enum SettingsKeyToken: Hashable {
    case key(String)
    case joiner(String)
}

struct SettingsKeyCap: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(verbatim: text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(shape.fill(palette.keyCapFill))
            .overlay(shape.strokeBorder(palette.keyCapBorder, lineWidth: 0.75))
            .shadow(color: palette.keyCapShadow, radius: 0, x: 0, y: 1)
    }
}

struct SettingsKeyCombo: View {
    let tokens: [SettingsKeyToken]

    init(_ tokens: [SettingsKeyToken]) {
        self.tokens = tokens
    }

    init(keys: [String], separator: String = "+") {
        var result: [SettingsKeyToken] = []
        for (index, key) in keys.enumerated() {
            if index > 0 { result.append(.joiner(separator)) }
            result.append(.key(key))
        }
        self.tokens = result
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                switch token {
                case .key(let text):
                    SettingsKeyCap(text: text)
                case .joiner(let sep):
                    Text(verbatim: sep)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct SettingsStatusPill: View {
    let text: String
    var symbol: String? = nil
    var dotColor: Color? = nil
    var tint: Color = .secondary

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 5) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
        }
        .foregroundStyle(tint == .secondary ? Color.secondary : tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(tint == .secondary
                      ? Color.primary.opacity(isDark ? 0.08 : 0.05)
                      : tint.opacity(isDark ? 0.18 : 0.11))
        )
    }
}

// MARK: - 可折叠卡片与排除应用列表组件

@MainActor
private final class SettingsDisclosureState: ObservableObject {
    @Published var isExpanded = false
}

struct SettingsDisclosureCard<Content: View>: View {
    let symbol: String
    var symbolColor: Color = .secondary
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: () -> Content

    @StateObject private var state = SettingsDisclosureState()

    var body: some View {
        SettingsCard {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    state.isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(symbolColor)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(state.isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if state.isExpanded {
                SettingsCardDivider()
                content()
            }
        }
    }
}

struct ExcludedAppsCardContent: View {
    @Binding var bundleIDs: [String]
    let title: String
    var subtitle: String? = nil
    var emptyTitle: String? = nil
    var emptySubtitle: String? = nil
    var anchor: SettingsItem.ID? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if bundleIDs.isEmpty, let emptyTitle {
                SettingsRow(
                    symbol: "app.dashed",
                    title: emptyTitle,
                    subtitle: emptySubtitle
                ) {
                    EmptyView()
                }
                SettingsCardDivider()
            }

            ForEach(bundleIDs, id: \.self) { id in
                HStack(spacing: 10) {
                    if let icon = AppInfo.icon(id) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "app.dashed")
                            .frame(width: 22, height: 22)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AppInfo.name(id))
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Text(id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        bundleIDs.removeAll { $0 == id }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                    .help(L("移除"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                SettingsCardDivider()
            }

            SettingsRow(
                symbol: "app.badge.plus",
                title: title,
                subtitle: subtitle
            ) {
                Button(L("添加应用…"), action: addApp)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
            .settingsAnchor(anchor)
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !bundleIDs.contains(id) {
                bundleIDs.append(id)
            }
        }
    }
}
