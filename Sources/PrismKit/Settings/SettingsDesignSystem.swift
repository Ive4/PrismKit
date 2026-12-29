// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 调色板（映射到 PrismColors Warm Graphite）

struct SettingsPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var canvasBackground: Color { PrismColors.surfaceBase }
    var cardFill: Color { PrismColors.surfaceCard }
    var nestedCardFill: Color { PrismColors.fillSecondary }
    var cardBorderTop: Color { PrismColors.borderSubtle }
    var cardBorderBottom: Color { PrismColors.borderSubtle }
    var cardShadow: Color { .clear }
    var divider: Color { PrismColors.borderSubtle }
    var subSurfaceFill: Color { PrismColors.fillSecondary }
    var keyCapFill: Color { PrismColors.fillSecondary }
    var keyCapBorder: Color { PrismColors.borderStrong }
    var keyCapShadow: Color { .clear }
    var sidebarSeparator: Color { PrismColors.borderSubtle }
    var segmentedTrackFill: Color { PrismColors.fillSecondary }
    var segmentedTrackBorder: Color { PrismColors.borderSubtle }
    var segmentedPillTint: Color { PrismColors.surfaceRaised }
    var searchFieldFill: Color { PrismColors.fillSecondary }
    var searchFieldBorder: Color { PrismColors.borderSubtle }
}

// MARK: - 兼容容器（去除高光渐变与玻璃噪点）

struct SettingsGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    init(spacing: CGFloat = 6, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        content
    }
}

struct SettingsGlassPillModifier<S: InsettableShape>: ViewModifier {
    let selected: Bool
    let shape: S
    let tint: Color
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if selected {
            content
                .background(
                    shape
                        .fill(PrismColors.surfaceRaised)
                        .overlay(
                            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        )
                        .matchedGeometryEffect(id: id, in: namespace)
                )
        } else {
            content
        }
    }
}

// MARK: - 页面滚动骨架与 Purge 风格无边框页眉

struct SettingsScrollPage<Accessory: View, Content: View>: View {
    let tab: SettingsTab
    let subtitle: String
    var heroAnchor: SettingsItem.ID? = nil
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    @EnvironmentObject private var selection: SettingsSelection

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
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    SettingsHeroCard(tab: tab, subtitle: subtitle, accessory: accessory)
                        .settingsAnchor(heroAnchor)
                        .padding(.bottom, PrismSpacing.xxSmall)
                    content()
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, PrismSpacing.large)
                .padding(.top, 20)
                .padding(.bottom, PrismSpacing.large)
                .frame(maxWidth: .infinity)
            }
            .background(PrismColors.surfaceBase.ignoresSafeArea())
            .tint(PrismColors.textPrimary)
            .onAppear { reveal(proxy) }
            .onChange(of: selection.highlight) { reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard let id = selection.highlight else { return }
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

/// 无边框页眉（对齐 Purge `AppSectionPageHeader`）：直接平铺在 `surfaceBase` 顶部，去除发光圆晕与外框。
struct SettingsHeroCard<Accessory: View>: View {
    let tab: SettingsTab
    let subtitle: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(tab.headline)
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(subtitle)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: PrismSpacing.medium)

            accessory()
                .tint(PrismColors.statusSafeText)
        }
        .padding(.vertical, PrismSpacing.xxSmall)
    }
}

// MARK: - 卡片容器与分隔线（无阴影，0.5pt borderSubtle 细边）

struct SettingsCard<HeaderTrailing: View, Footer: View, Content: View>: View {
    let title: String?
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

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
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)

        VStack(alignment: .leading, spacing: PrismSpacing.xxSmallPlus) {
            if title != nil || HeaderTrailing.self != EmptyView.self {
                HStack(alignment: .firstTextBaseline, spacing: PrismSpacing.xSmall) {
                    if let title {
                        Text(title)
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    Spacer(minLength: PrismSpacing.xSmall)
                    headerTrailing()
                }
                .padding(.horizontal, PrismSpacing.xxSmall)
            }

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .opacity(isEnabled ? 1 : 0.48)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(PrismColors.surfaceCard))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )

            if Footer.self != EmptyView.self {
                footer()
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, PrismSpacing.xxSmall)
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
    var body: some View {
        Rectangle()
            .fill(PrismColors.borderSubtle)
            .frame(height: 0.5)
            .padding(.horizontal, PrismSpacing.medium)
    }
}

// MARK: - 标准行组件

struct SettingsRow<Control: View>: View {
    let symbol: String?
    let customIcon: AnyView?
    let symbolColor: Color
    let title: String
    let subtitle: String?
    @ViewBuilder let control: () -> Control

    init(
        symbol: String? = nil,
        customIcon: AnyView? = nil,
        symbolColor: Color = PrismColors.textTertiary,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.symbol = symbol
        self.customIcon = customIcon
        self.symbolColor = symbolColor
        self.title = title
        self.subtitle = subtitle
        self.control = control
    }

    var body: some View {
        HStack(alignment: .center, spacing: PrismSpacing.small) {
            if let customIcon {
                customIcon
                    .foregroundStyle(resolvedSymbolColor)
                    .frame(width: 18)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(resolvedSymbolColor)
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                Text(title)
                    .font(PrismTypography.body)
                    .foregroundStyle(PrismColors.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: PrismSpacing.small)
            control()
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
        .frame(minHeight: 44)
    }

    private var resolvedSymbolColor: Color {
        if symbolColor == .secondary { return PrismColors.textTertiary }
        if symbolColor == .green { return PrismColors.statusSafeText }
        if symbolColor == .orange || symbolColor == .yellow { return PrismColors.statusCheckText }
        if symbolColor == .red { return PrismColors.statusDangerText }
        return PrismColors.textSecondary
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
        symbolColor: Color = PrismColors.textTertiary,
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
                .tint(PrismColors.statusSafeText)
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
        symbolColor: Color = PrismColors.textTertiary,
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
        HStack(alignment: .center, spacing: PrismSpacing.small) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                Text(title)
                    .font(PrismTypography.body)
                    .foregroundStyle(PrismColors.textPrimary)
                detail()
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: PrismSpacing.small)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: PrismSpacing.xSmall) {
                    Text(valueText)
                        .font(PrismTypography.numbers(11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
                    HStack(spacing: 6) {
                        Text(minLabel)
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Slider(value: $value, in: range, step: step)
                            .tint(PrismColors.actionPrimary)
                            .frame(width: 156)
                        Text(maxLabel)
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
        .frame(minHeight: 44)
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
            HStack(spacing: PrismSpacing.xSmall) {
                ShortcutRecorder(shortcut: $shortcut, validationMessage: validationMessage)
                    .fixedSize()
                if shortcut != nil {
                    Button { shortcut = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .square))
                    .help(L("清除快捷键"))
                    .accessibilityLabel(L("清除快捷键"))
                }
            }
        }
    }
}

struct SettingsInfoRow: View {
    let symbol: String
    var symbolColor: Color = PrismColors.textTertiary
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PrismSpacing.small) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(symbolColor == .secondary ? PrismColors.textTertiary : symbolColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                Text(title)
                    .font(PrismTypography.body)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(detail)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
    }
}

// MARK: - 视觉化反馈组件（横幅、分段控件、键帽、状态标签）

struct SettingsBanner: View {
    enum Tone {
        case warning, info, success

        var textColor: Color {
            switch self {
            case .warning: PrismColors.statusCheckText
            case .info: PrismColors.statusInfoText
            case .success: PrismColors.statusSafeText
            }
        }

        var fillColor: Color {
            switch self {
            case .warning: PrismColors.statusCheckFill
            case .info: PrismColors.statusInfoFill
            case .success: PrismColors.statusSafeFill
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
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)

        HStack(alignment: .center, spacing: PrismSpacing.small) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tone.textColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                Text(title)
                    .font(PrismTypography.rowTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: PrismSpacing.xSmall)

            if secondaryTitle != nil || primaryTitle != nil {
                HStack(spacing: PrismSpacing.xSmall) {
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(.prism(.quiet, size: .small))
                    }
                    if let primaryTitle, let primaryAction {
                        Button(primaryTitle, action: primaryAction)
                            .buttonStyle(.prism(.primary, size: .small))
                    }
                }
            }
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
        .background(shape.fill(tone.fillColor))
        .overlay(
            shape.strokeBorder(tone.textColor.opacity(0.22), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }
}

/// 分段控件（值选择控件，按 Purge 规范使用 `md` 8pt 圆角矩形，而非胶囊）。
struct SettingsSegmentedControl<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var symbol: ((Item) -> String?)? = nil
    var dotColor: ((Item) -> Color?)? = nil
    var equalWidth = true
    @Namespace private var pillNamespace

    var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
        HStack(spacing: 2) {
            ForEach(items) { item in
                let selected = selection == item
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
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
                        .foregroundStyle(selected || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .padding(.horizontal, equalWidth ? 10 : 12)
                        .padding(.vertical, 5)
                        .frame(maxWidth: equalWidth ? .infinity : nil)
                        .contentShape(innerShape)
                        .modifier(
                            SettingsGlassPillModifier(
                                selected: selected,
                                shape: innerShape,
                                tint: PrismColors.surfaceRaised,
                                id: "segmentedPill",
                                namespace: pillNamespace
                            )
                        )
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(outerShape.fill(PrismColors.fillSecondary))
        .overlay(outerShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
    }
}

enum SettingsKeyToken: Hashable {
    case key(String)
    case joiner(String)
}

struct SettingsKeyCap: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(PrismColors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(shape.fill(PrismColors.fillSecondary))
            .overlay(shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.5))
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
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }
        }
    }
}

/// 状态标签（对齐 Purge `AppBadge`：6pt 圆角、柔和底色、0.5pt 细边）。
struct SettingsStatusPill: View {
    let text: String
    var symbol: String? = nil
    var dotColor: Color? = nil
    var tint: Color = .secondary

    private var resolved: (fg: Color, bg: Color, border: Color) {
        if tint == .green || tint == PrismColors.statusSafeText {
            return (PrismColors.statusSafeText, PrismColors.statusSafeFill, PrismColors.statusSafeText.opacity(0.22))
        }
        if tint == .orange || tint == .yellow || tint == PrismColors.statusCheckText {
            return (PrismColors.statusCheckText, PrismColors.statusCheckFill, PrismColors.statusCheckText.opacity(0.22))
        }
        if tint == .red || tint == PrismColors.statusDangerText {
            return (PrismColors.statusDangerText, PrismColors.statusDangerFill, PrismColors.statusDangerText.opacity(0.22))
        }
        if tint == .blue || tint == .cyan || tint == .indigo || tint == PrismColors.statusInfoText {
            return (PrismColors.statusInfoText, PrismColors.statusInfoFill, PrismColors.statusInfoText.opacity(0.22))
        }
        return (PrismColors.statusNeutralText, PrismColors.statusNeutralFill, PrismColors.borderSubtle)
    }

    var body: some View {
        let colors = resolved
        let shape = RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
        HStack(spacing: 5) {
            if let dotColor {
                Circle()
                    .fill(dotColor == .green ? PrismColors.statusSafeText : (dotColor == .orange ? PrismColors.statusCheckText : (dotColor == .red ? PrismColors.statusDangerText : dotColor)))
                    .frame(width: 6, height: 6)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(PrismTypography.metadataEmphasis.monospacedDigit())
        }
        .foregroundStyle(colors.fg)
        .padding(.horizontal, PrismSpacing.xxSmallPlus)
        .padding(.vertical, 3)
        .background(shape.fill(colors.bg))
        .overlay(
            shape.strokeBorder(colors.border, lineWidth: 0.5)
                .allowsHitTesting(false)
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
    var symbolColor: Color = PrismColors.textTertiary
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
                HStack(spacing: PrismSpacing.small) {
                    Image(systemName: symbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(symbolColor == .secondary ? PrismColors.textTertiary : symbolColor)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                        Text(title)
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: PrismSpacing.xSmall)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismColors.textTertiary)
                        .rotationEffect(.degrees(state.isExpanded ? 90 : 0))
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, PrismSpacing.small)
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
                HStack(spacing: PrismSpacing.xSmall) {
                    if let icon = AppInfo.icon(id) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "app.dashed")
                            .frame(width: 22, height: 22)
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AppInfo.name(id))
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Text(id)
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        bundleIDs.removeAll { $0 == id }
                    } label: {
                        Label(L("移除"), systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .square))
                    .help(L("移除"))
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, PrismSpacing.xSmall)
                SettingsCardDivider()
            }

            SettingsRow(
                symbol: "app.badge.plus",
                title: title,
                subtitle: subtitle
            ) {
                Button(L("添加"), action: addApp)
                    .buttonStyle(.prism(.secondary, size: .small))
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
