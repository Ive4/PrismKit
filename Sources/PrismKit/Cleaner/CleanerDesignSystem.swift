// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 模块色调映射

extension CleanerModule {
    var tint: Color {
        switch self {
        case .clean: .mint
        case .devCache: .cyan
        case .chat: .green
        case .largeFiles: .pink
        case .appUpdate: .blue
        case .uninstall: .red
        case .installer: .orange
        case .purge: .indigo
        case .analyze: .blue
        case .optimize: .teal
        case .slim: .purple
        }
    }
}

extension DevLanguageEcosystem {
    var tint: Color {
        switch self {
        case .rust: .orange
        case .go: .cyan
        case .nodejs: .green
        case .python: .blue
        case .swift: .orange
        case .jvm: .red
        case .flutter: .teal
        case .cpp: .indigo
        case .ruby: .pink
        case .php: .purple
        case .dotnet: .indigo
        case .zig: .yellow
        case .packageManager: .mint
        }
    }
}

extension ProjectArtifactEcosystem {
    var tint: Color {
        switch self {
        case .rust: .orange
        case .swift: .orange
        case .nodejs: .green
        case .python: .blue
        case .jvm: .red
        case .flutter: .teal
        case .cpp: .indigo
        case .zig: .yellow
        case .dotnet: .indigo
        case .php: .purple
        case .elixir: .purple
        case .haskell: .cyan
        case .game: .pink
        case .other: .secondary
        }
    }
}

extension ChatAppKind {
    var tint: Color {
        switch self {
        case .wechat: .green
        case .wecom: .blue
        case .qq: .cyan
        case .dingtalk: .indigo
        case .feishu: .teal
        case .telegram: .blue
        case .ime: .purple
        case .discord: .indigo
        case .slack: .orange
        }
    }
}

extension LargeFileCategory {
    var tint: Color {
        switch self {
        case .all: .pink
        case .video: .purple
        case .archive: .orange
        case .document: .blue
        case .audio: .teal
        case .other: .secondary
        }
    }
}

extension GitWorktreeStatus {
    var tint: Color {
        switch self {
        case .mergedAndClean: .green
        case .prunable: .teal
        case .mergedWithChanges: .orange
        case .unmerged: .blue
        case .locked: .secondary
        }
    }
}

// MARK: - 玻璃胶囊与浮动提示

private typealias CleanerGlassShapeModifier<S: InsettableShape> = PrismGlassSurfaceModifier<S>

struct CleanerFloatingToast: View {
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
        .modifier(CleanerGlassShapeModifier(shape: Capsule(), tint: glassTint, interactive: true))
        .shadow(color: Color.black.opacity(isDark ? 0.32 : 0.12), radius: 10, y: 4)
    }
}

// MARK: - 统一四态舞台组件（Hero 引导 / 扫描中 / 清理中 / 完成庆祝）

struct CleanerHeroHighlight: Identifiable {
    let id = UUID()
    let symbol: String
    let text: String
}

struct CleanerHeroStage<Footer: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var highlights: [CleanerHeroHighlight] = []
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
        highlights: [CleanerHeroHighlight] = [],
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

extension CleanerHeroStage where Footer == EmptyView {
    init(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        highlights: [CleanerHeroHighlight] = [],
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

@MainActor
private final class CleanerScanRingState: ObservableObject {
    @Published var rotating = false
}

struct CleanerScanningStage: View {
    let symbol: String
    let tint: Color
    let title: String
    var detail: String = ""
    var subtitle: String = ""
    var discoveredBytes: Int64 = 0
    var stopTitle: String = L("停止")
    let onStop: () -> Void

    @StateObject private var ring = CleanerScanRingState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(spacing: 16) {
            Spacer()

            ZStack {
                Circle()
                    .fill(tint.opacity(isDark ? 0.22 : 0.12))
                    .frame(width: 96, height: 96)
                    .blur(radius: 16)

                Circle()
                    .stroke(tint.opacity(0.18), lineWidth: 3)
                    .frame(width: 78, height: 78)

                if !reduceMotion {
                    Circle()
                        .trim(from: 0.06, to: 0.72)
                        .stroke(
                            AngularGradient(
                                colors: [tint.opacity(0.05), tint],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round)
                        )
                        .frame(width: 78, height: 78)
                        .rotationEffect(.degrees(ring.rotating ? 360 : 0))
                        .animation(.linear(duration: 1.3).repeatForever(autoreverses: false), value: ring.rotating)
                }

                IconBadge(symbol: symbol, tint: tint, size: 52)
            }
            .onAppear {
                if !reduceMotion {
                    ring.rotating = true
                }
            }

            VStack(spacing: 5) {
                Text(title)
                    .font(.headline)

                if discoveredBytes > 0 {
                    SettingsStatusPill(
                        text: L("已发现 %@", CleanerByteFormatter.format(discoveredBytes)),
                        dotColor: tint,
                        tint: tint
                    )
                    .padding(.top, 2)
                }

                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 420)
                }

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Button(stopTitle, action: onStop)
                .nativeButtonHover()
                .padding(.top, 2)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

struct CleanerCleaningStage: View {
    let title: String
    let tint: Color
    let target: String
    let completed: Int
    let total: Int
    let freedBytes: Int64
    var onCancel: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            Spacer()

            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(title)
                            .font(.headline)
                        Spacer()
                        Text("\(completed) / \(max(1, total))")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: Double(completed), total: Double(max(1, total)))
                        .progressViewStyle(.linear)
                        .tint(tint)

                    HStack {
                        Text(target.isEmpty ? L("正在收尾…") : target)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 10)
                        Text(L("已释放 %@", CleanerByteFormatter.format(freedBytes)))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(tint)
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: 460)

            if let onCancel {
                Button(L("停止"), action: onCancel)
                    .nativeButtonHover()
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

@MainActor
private final class CleanerFailureDisclosureState: ObservableObject {
    @Published var expanded = false
}

struct CleanerCompletionStage: View {
    let report: CleanerRunReport
    let tint: Color
    var primaryTitle: String
    let primaryAction: () -> Void
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    @StateObject private var failureDisclosure = CleanerFailureDisclosureState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let hasFailures = !report.failedItems.isEmpty
        let statusTint: Color = hasFailures ? .orange : .green
        let modeHint = report.deletionMode == .trash
            ? L("已移入废纸篓")
            : L("已永久删除")

        ScrollView(.vertical) {
            VStack(spacing: 18) {
                Spacer(minLength: 20)

                ZStack {
                    Circle()
                        .fill(statusTint.opacity(isDark ? 0.25 : 0.14))
                        .frame(width: 96, height: 96)
                        .blur(radius: 18)
                    IconBadge(
                        symbol: hasFailures ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        tint: statusTint,
                        size: 58
                    )
                }

                VStack(spacing: 6) {
                    Text(report.wasCancelled ? L("已停止清理") : L("清理完成"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(CleanerByteFormatter.format(report.freedBytes))
                        .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.primary)

                    Text(L("已处理 %ld 项（%@），跳过 %ld 项", report.removedItems, modeHint, report.failedItems.count))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 8))
                        .tint(tint)
                        .nativeButtonHover()
                        .controlSize(.large)

                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonBorderShape(.roundedRectangle(radius: 8))
                            .nativeButtonHover()
                            .controlSize(.large)
                    }
                }
                .padding(.top, 2)

                if hasFailures {
                    SettingsCard(
                        title: L("未能清理或已跳过的条目（%ld 项）", report.failedItems.count),
                        headerTrailing: {
                            Button(failureDisclosure.expanded ? L("收起") : L("查看详情")) {
                                failureDisclosure.expanded.toggle()
                            }
                            .controlSize(.small)
                            .buttonStyle(.hoverLink)
                        }
                    ) {
                        if failureDisclosure.expanded {
                            ForEach(Array(report.failedItems.prefix(60).enumerated()), id: \.offset) { idx, line in
                                if idx > 0 { SettingsCardDivider() }
                                Text(line)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                            }
                        } else {
                            Text(L("受保护或正在使用的条目已保留，不影响本次其余清理结果。"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                        }
                    }
                    .frame(maxWidth: 540)
                }

                Spacer(minLength: 20)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }
}

// MARK: - 列表行与底部操作栏

struct CleanerActionBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        PrismActionBar(content: content)
    }
}

struct CleanerHoverRow<Leading: View, HoverActions: View, Trailing: View>: View {
    var verticalPadding: CGFloat = 8
    var horizontalPadding: CGFloat = 14
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let hoverActions: () -> HoverActions
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.colorScheme) private var colorScheme

    init(
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 8,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder hoverActions: @escaping () -> HoverActions,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.leading = leading
        self.hoverActions = hoverActions
        self.trailing = trailing
    }

    var body: some View {
        let isDark = colorScheme == .dark
        HoverReader { hovering in
            HStack(spacing: 10) {
                leading()
                Spacer(minLength: 8)
                hoverActions()
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                trailing()
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(Color.primary.opacity(hovering ? (isDark ? 0.055 : 0.032) : 0))
            .contentShape(Rectangle())
        }
    }
}

extension CleanerHoverRow where HoverActions == EmptyView {
    init(
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 8,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.init(
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            leading: leading,
            hoverActions: { EmptyView() },
            trailing: trailing
        )
    }
}

// MARK: - 侧栏磁盘条与共用控件

struct CleanerDiskMiniGauge: View {
    let disk: CleanerDiskSummary
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let barColor: Color = disk.usedFraction >= 0.9 ? .red : (disk.usedFraction >= 0.8 ? .orange : .mint)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(barColor)
                Text(disk.volumeName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(L("可用 %@", CleanerByteFormatter.format(disk.availableBytes)))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(isDark ? 0.12 : 0.08))
                    Capsule()
                        .fill(barColor.gradient)
                        .frame(width: max(4, geo.size.width * disk.usedFraction))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isDark ? 0.05 : 0.035))
        )
    }
}

struct CleanerSearchBar: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        PrismSearchField(text: $text, placeholder: placeholder)
    }
}

struct CleanerDeletionModeMenu: View {
    @ObservedObject var configStore: ConfigStore
    var disabled: Bool = false

    private var mode: CleanerDeletionMode {
        configStore.config.cleaner.deletionMode
    }

    var body: some View {
        Menu {
            ForEach(CleanerDeletionMode.allCases) { item in
                Button {
                    configStore.config.cleaner.deletionMode = item
                } label: {
                    HStack {
                        Text(item.title)
                        if item == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode == .trash ? "trash" : "flame")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(mode == .trash ? Color.mint : Color.orange)
                Text(mode.title)
                    .font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .frame(minHeight: 26)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(disabled)
        .help(mode.subtitle)
    }
}

struct CleanerAppIconView: View {
    let appPath: String
    var size: CGFloat = 24

    var body: some View {
        Image(nsImage: CleanerAppIconCache.shared.icon(forPath: appPath))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

struct CleanerDiskSummaryCard: View {
    @ObservedObject var controller: CleanerController
    let config: CleanerConfig

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                if let disk = controller.diskSummary {
                    HStack(spacing: 8) {
                        Image(systemName: "internaldrive.fill")
                            .foregroundStyle(.mint)
                        Text(disk.volumeName)
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(L("可用 %@ / %@", CleanerByteFormatter.format(disk.availableBytes), CleanerByteFormatter.format(disk.totalBytes)))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: disk.usedFraction, total: 1)
                        .progressViewStyle(.linear)
                        .tint(disk.usedFraction >= 0.9 ? .red : .mint)
                }
                Text(CleanerFormatters.lastCleanedSummary(config: config))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}

struct CleanerModuleHeader: View {
    let module: CleanerModule
    let tint: Color

    var body: some View {
        HStack(spacing: 11) {
            IconBadge(symbol: module.symbol, tint: tint, size: 34)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(module.title)
                    .font(.title3.weight(.semibold))
                Text(module.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
    }
}

// MARK: - 独立终端日志弹窗（同时承接清理与升级日志）

struct CleanerTerminalLogSheet: View {
    @ObservedObject var cleanerLogStore: CleanerLogStore
    @ObservedObject var appUpdateLogStore: AppUpdateLogStore
    @Binding var activeTab: CleanerTerminalLogTab
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var activeText: String {
        switch activeTab {
        case .cleaner: cleanerLogStore.text
        case .appUpdate: appUpdateLogStore.text
        }
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(.secondary)
                Text(L("运行日志"))
                    .font(.headline)

                Picker("", selection: $activeTab) {
                    ForEach(CleanerTerminalLogTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 176)

                Spacer()
                Button(L("复制日志")) {
                    switch activeTab {
                    case .cleaner: cleanerLogStore.copy()
                    case .appUpdate: appUpdateLogStore.copy()
                    }
                }
                .nativeButtonHover()
                .controlSize(.small)
                .disabled(activeText.isEmpty)

                Button(L("清空")) {
                    switch activeTab {
                    case .cleaner: cleanerLogStore.clear()
                    case .appUpdate: appUpdateLogStore.clear()
                    }
                }
                .nativeButtonHover()
                .controlSize(.small)
                .disabled(activeText.isEmpty)

                Button(L("关闭")) {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
                .nativeButtonHover()
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if activeText.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "terminal")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text(L("暂无运行日志"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(verbatim: activeText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(16)
                }
            }
        }
        .frame(width: 700, height: 460)
        .background(palette.canvasBackground)
    }
}

// MARK: - 格式化器与文件选择器

enum CleanerFormatters {
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func lastCleanedSummary(config: CleanerConfig) -> String {
        guard let last = config.lastCleanedAt else {
            return L("尚未执行清理 · 累计已释放 0 字节")
        }
        relativeFormatter.locale = AppLanguage.uiLocale
        let relative = relativeFormatter.localizedString(for: last, relativeTo: Date())
        return L("上次清理：%@ · 累计已释放 %@", relative, CleanerByteFormatter.format(config.totalFreedBytes))
    }

    static func shortDate(_ date: Date) -> String {
        dateFormatter.locale = AppLanguage.uiLocale
        return dateFormatter.string(from: date)
    }

    static func actionVerbTitle(for mode: CleanerDeletionMode, bytesText: String) -> String {
        switch mode {
        case .trash: L("移入废纸篓（%@）", bytesText)
        case .permanent: L("永久删除（%@）", bytesText)
        }
    }

    static func confirmVerbTitle(for mode: CleanerDeletionMode, count: Int, bytesText: String) -> String {
        switch mode {
        case .trash: L("确认移入废纸篓 %ld 项（%@）", count, bytesText)
        case .permanent: L("确认永久删除 %ld 项（%@）", count, bytesText)
        }
    }
}

enum CleanerFilePickers {
    @MainActor
    static func chooseCustomMoleExecutable(configStore: ConfigStore, controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = MoleCLIBridge.defaultInstallPrefix()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        configStore.config.cleaner.customMolePath = url.path
        controller.probeMole(customPath: url.path)
    }

    @MainActor
    static func chooseCustomBrewExecutable(configStore: ConfigStore, controller: AppUpdateController) {
        let panel = NSOpenPanel()
        panel.title = L("选择 brew 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        configStore.config.appUpdate.customBrewPath = url.path
        controller.probeToolchains(configStore: configStore)
    }

    @MainActor
    static func chooseCustomMiseExecutable(configStore: ConfigStore, controller: AppUpdateController) {
        let panel = NSOpenPanel()
        panel.title = L("选择 mise 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        panel.directoryURL = FileManager.default.fileExists(atPath: localBin.path)
            ? localBin
            : URL(fileURLWithPath: "/opt/homebrew/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        configStore.config.appUpdate.customMisePath = url.path
        controller.probeToolchains(configStore: configStore)
    }

    @MainActor
    static func chooseCustomMasExecutable(configStore: ConfigStore, controller: AppUpdateController) {
        let panel = NSOpenPanel()
        panel.title = L("选择 mas 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        configStore.config.appUpdate.customMasPath = url.path
        controller.probeToolchains(configStore: configStore)
    }

    @MainActor
    static func chooseWhitelistPath(controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            controller.addToWhitelist(url.path)
        }
    }

    @MainActor
    static func choosePurgeDirectory(controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            controller.addPurgePath(url.path)
        }
    }

    @MainActor
    static func chooseAnalyzeDirectory(controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller.runAnalyze(path: url.path)
    }
}
