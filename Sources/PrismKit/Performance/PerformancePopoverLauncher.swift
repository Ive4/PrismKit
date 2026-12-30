// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 监控浮窗九宫格快捷启动台分页。
enum PopoverLauncherPage: Int, CaseIterable, Identifiable, Sendable {
    case primary = 0
    case screen = 1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .primary: L("常用工具")
        case .screen: L("屏幕扩展")
        }
    }
}

/// 监控浮窗九宫格内的小应用工具项（rawValue 持久化在 PerformanceConfig 中）。
enum PopoverLauncherTool: String, Codable, CaseIterable, Identifiable, Sendable {
    // 常用工具（9 项）
    case capture
    case recording
    case fileSearch
    case translation
    case downloads
    case archive
    case localModels
    case aiSessions
    case phoneShare

    // 屏幕扩展（9 项）
    case captureText
    case captureScroll
    case captureColorPicker
    case captureRuler
    case captureBarcode
    case togglePins
    case captureDelayed3s
    case fullscreenRecording
    case openSettings

    var id: String { rawValue }

    static let defaultPrimaryTools: [PopoverLauncherTool] = [
        .capture,
        .recording,
        .fileSearch,
        .translation,
        .downloads,
        .archive,
        .localModels,
        .aiSessions,
        .phoneShare,
    ]

    static let defaultScreenTools: [PopoverLauncherTool] = [
        .captureText,
        .captureScroll,
        .captureColorPicker,
        .captureRuler,
        .captureBarcode,
        .togglePins,
        .captureDelayed3s,
        .fullscreenRecording,
        .openSettings,
    ]

    static func defaults(for page: PopoverLauncherPage) -> [PopoverLauncherTool] {
        switch page {
        case .primary: defaultPrimaryTools
        case .screen: defaultScreenTools
        }
    }

    static func normalizedOrder(
        raw: [String],
        defaults: [PopoverLauncherTool]
    ) -> [PopoverLauncherTool] {
        let allowed = Set(defaults)
        var result: [PopoverLauncherTool] = []
        result.reserveCapacity(defaults.count)
        for token in raw {
            guard let tool = PopoverLauncherTool(rawValue: token),
                  allowed.contains(tool),
                  !result.contains(tool) else { continue }
            result.append(tool)
        }
        for tool in defaults where !result.contains(tool) {
            result.append(tool)
        }
        return result
    }

    static func resolvedTools(for page: PopoverLauncherPage, in config: PerformanceConfig) -> [PopoverLauncherTool] {
        let raw = page == .primary ? config.launcherPrimaryOrder : config.launcherScreenOrder
        return normalizedOrder(raw: raw, defaults: defaults(for: page))
    }

    var title: String {
        switch self {
        case .capture: L("截图")
        case .recording: L("录屏 / GIF")
        case .fileSearch: L("文件搜索")
        case .translation: L("翻译")
        case .downloads: L("下载中心")
        case .archive: L("压缩与解压")
        case .localModels: L("本地模型")
        case .aiSessions: L("AI 记忆")
        case .phoneShare: L("手机互传")
        case .captureText: L("屏幕取字")
        case .captureScroll: L("长截图")
        case .captureColorPicker: L("屏幕取色")
        case .captureRuler: L("像素标尺")
        case .captureBarcode: L("扫码识别")
        case .togglePins: L("显隐贴图")
        case .captureDelayed3s: L("延时 3s")
        case .fullscreenRecording: L("全屏录屏")
        case .openSettings: L("全部设置")
        }
    }

    var symbol: String {
        switch self {
        case .capture: "viewfinder"
        case .recording: "record.circle"
        case .fileSearch: "magnifyingglass"
        case .translation: "character.book.closed"
        case .downloads: "arrow.down.circle"
        case .archive: "doc.zipper"
        case .localModels: "cpu"
        case .aiSessions: "bubble.left.and.text.bubble.right"
        case .phoneShare: "iphone.and.arrow.forward"
        case .captureText: "text.viewfinder"
        case .captureScroll: "arrow.up.and.down.text.horizontal"
        case .captureColorPicker: "eyedropper"
        case .captureRuler: "ruler"
        case .captureBarcode: "qrcode.viewfinder"
        case .togglePins: "pin"
        case .captureDelayed3s: "3.circle"
        case .fullscreenRecording: "record.circle.fill"
        case .openSettings: "gearshape"
        }
    }

    var defaultSubtitle: String {
        switch self {
        case .capture: L("区域截图")
        case .recording: L("选区录制")
        case .fileSearch: L("双击 ⌃")
        case .translation: L("独立面板")
        case .downloads: L("下载管理")
        case .archive: L("工作台")
        case .localModels: L("本地推理")
        case .aiSessions: L("会话 · 知识")
        case .phoneShare: L("扫码收发")
        case .captureText: L("OCR 识别")
        case .captureScroll: L("滚动拼接")
        case .captureColorPicker: L("HEX / RGB")
        case .captureRuler: L("像素测量")
        case .captureBarcode: L("二维码")
        case .togglePins: L("桌面贴图")
        case .captureDelayed3s: L("延迟截图")
        case .fullscreenRecording: L("当前屏幕")
        case .openSettings: L("19 个模块")
        }
    }

    var settingsTab: SettingsTab {
        switch self {
        case .capture, .captureText, .captureScroll, .captureColorPicker, .captureRuler, .captureBarcode, .togglePins, .captureDelayed3s:
            .capture
        case .recording, .fullscreenRecording:
            .recording
        case .phoneShare:
            .clipboard
        case .fileSearch:
            .fileSearch
        case .translation:
            .translation
        case .downloads:
            .downloads
        case .archive:
            .archive
        case .localModels:
            .localModels
        case .aiSessions:
            .aiSessions
        case .openSettings:
            .general
        }
    }

    func isEnabled(in config: AppConfig) -> Bool {
        switch self {
        case .capture, .captureText, .captureColorPicker, .captureRuler, .captureDelayed3s:
            config.capture.enabled
        case .captureScroll:
            config.capture.enabled && config.capture.enableScrollingCapture
        case .captureBarcode:
            config.capture.enabled && config.capture.enableBarcodeScan
        case .togglePins:
            config.capture.enabled && config.capture.enableScreenPins
        case .recording, .fullscreenRecording:
            config.recording.enabled
        case .phoneShare:
            config.clipboard.phoneShareEnabled
        case .fileSearch:
            config.fileSearch.enabled
        case .translation:
            config.translation.enabled
        case .downloads:
            config.downloads.enabled
        case .archive:
            config.archive.enabled
        case .localModels:
            config.localModels.enabled
        case .aiSessions:
            config.aiSessions.enabled
        case .openSettings:
            true
        }
    }

    /// 读取当前用户在 AppConfig 中绑定的快捷键，并按当前键盘布局格式化为紧凑符号（如 `⌥A`）。
    func compactShortcutLabel(
        in config: AppConfig,
        layout: KeyboardLayoutKind? = nil
    ) -> String? {
        if self == .fileSearch {
            return L("双击 ⌃")
        }
        let shortcut: WinShortcut? = switch self {
        case .capture: config.keyboard.captureShortcut
        case .recording: config.recording.shortcut
        case .translation: config.translation.openShortcut
        case .downloads: config.downloads.openShortcut
        case .archive: config.archive.openShortcut
        case .localModels: config.localModels.openShortcut
        case .aiSessions: config.aiSessions.openShortcut
        case .captureText: config.keyboard.captureTextShortcut
        case .captureScroll: config.capture.scrollCaptureShortcut
        case .captureColorPicker: config.capture.colorPickerShortcut
        case .togglePins: config.capture.togglePinsShortcut
        case .openSettings: config.general.openSettingsShortcut
        case .fileSearch, .phoneShare, .captureRuler, .captureBarcode, .captureDelayed3s, .fullscreenRecording:
            nil
        }
        guard let shortcut else { return nil }
        let resolvedLayout = layout ?? FrontAppTracker.shared.keyboardLayout.get()
        return Self.formatCompact(shortcut, layout: resolvedLayout)
    }

    static func formatCompact(_ shortcut: WinShortcut, layout: KeyboardLayoutKind) -> String {
        let flags = WinShortcut.flags(for: shortcut.winModifiers, layout: layout)
        var parts = ""
        if flags.contains(.maskControl) { parts += "⌃" }
        if flags.contains(.maskAlternate) { parts += "⌥" }
        if flags.contains(.maskShift) { parts += "⇧" }
        if flags.contains(.maskCommand) { parts += "⌘" }
        parts += WinShortcut.keyName(shortcut.keyCode)
        return parts
    }
}

/// 监控浮窗九宫格动作回调集合（全字段带安全默认实现，便于单独预览和单元测试）。
@MainActor
struct PopoverLauncherCallbacks {
    var openFileSearch: () -> Void = {}
    var openTranslation: () -> Void = {}
    var openDownloads: () -> Void = { DownloadWorkbenchWindowController.shared.show() }
    var openArchive: () -> Void = { ArchiveWindowController.shared.show() }
    var openLocalModels: () -> Void = { LocalModelWindowController.shared.show(section: .installed) }
    var openAISessions: () -> Void = { AISessionWindowController.shared.show() }
    var openPhoneShare: () -> Void = { PhoneSharePresenter.showReceiveFromPhone() }
    var capture: (CaptureMode) -> Void = { _ in }
    var captureDelayed: (CaptureMode, Int) -> Void = { _, _ in }
    var startRecording: (_ fullscreen: Bool) -> Void = { _ in }
    var stopRecording: () -> Void = { AreaRecorder.shared.stopRecording() }
    var toggleAllPins: () -> Bool = { ScreenPins.shared.toggleAllVisibility() }
}

struct PopoverLauncherHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

struct PopoverLauncherView: View {
    @ObservedObject var model: PerformancePopoverModel
    let configStore: ConfigStore?
    @ObservedObject var downloadController: DownloadWorkbenchController
    @ObservedObject private var areaRecorder = AreaRecorder.shared
    @ObservedObject private var keepAwake = KeepAwakeManager.shared
    @ObservedObject private var presentationMode = PresentationModeManager.shared
    @ObservedObject private var micLocker = MicrophoneLocker.shared
    let callbacks: PopoverLauncherCallbacks
    let onOpenSettings: (SettingsTab?) -> Void
    let onDismissImmediate: () -> Void
    @Namespace private var pageNamespace
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var currentConfig: AppConfig {
        configStore?.config ?? AppConfig()
    }

    private var currentTools: [PopoverLauncherTool] {
        PopoverLauncherTool.resolvedTools(for: model.launcherPage, in: currentConfig.performance)
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 3)
    }

    var body: some View {
        VStack(spacing: 0) {
            launcherToolbar
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)

            pageSwitcher
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(currentTools.enumerated()), id: \.element.id) { index, tool in
                    launcherTile(tool: tool, index: index)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            footerSection
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PopoverLauncherHeightKey.self, value: geo.size.height)
            }
        )
        .onAppear {
            model.refreshLauncherLiveStatus()
        }
    }

    // MARK: - Toolbar

    private var launcherToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(L("快捷工具"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                if model.isEditingLauncher {
                    Text(L("点两格交换"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(PrismColors.statusCheckText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(PrismColors.statusCheckFill))
                }
            }

            Spacer(minLength: 8)

            if model.isEditingLauncher {
                HStack(spacing: 6) {
                    Button {
                        resetCurrentPageOrder()
                    } label: {
                        Text(L("恢复"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(PrismColors.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
                    }
                    .buttonStyle(.plain)

                    Button {
                        model.exitLauncherEditing()
                    } label: {
                        Text(L("完成"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PrismColors.onActionPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(PrismColors.actionPrimary))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    model.selectedSwapIndex = nil
                    model.isEditingLauncher = true
                } label: {
                    Text(L("编辑"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
                }
                .buttonStyle(.plain)
                .help(L("编辑九宫格排序"))
            }
        }
    }

    // MARK: - Page Switcher

    private var pageSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(PopoverLauncherPage.allCases) { page in
                let selected = model.launcherPage == page
                Button {
                    selectPage(page)
                } label: {
                    HoverReader { hovering in
                        Text(page.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? PrismColors.textPrimary : (hovering ? PrismColors.textPrimary : PrismColors.textSecondary))
                            .frame(maxWidth: .infinity)
                            .frame(height: 23)
                            .background(
                                Group {
                                    if selected {
                                        Capsule(style: .continuous)
                                            .fill(PrismColors.surfaceRaised)
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                            )
                                            .shadow(color: Color.black.opacity(0.06), radius: 1.5, y: 0.5)
                                            .matchedGeometryEffect(id: "launcherPagePill", in: pageNamespace)
                                    }
                                }
                            )
                            .contentShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
        .overlay(Capsule(style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
    }

    // MARK: - Tile

    private struct TileDisplayState {
        let title: String
        let symbol: String
        let subtitle: String
        let isKeycap: Bool
        let isRecordingActive: Bool
        let badgeText: String?
        let badgeDotColor: Color?
        let badgeFillColor: Color
        let badgeTextColor: Color
        let isEnabled: Bool
    }

    private func displayState(for tool: PopoverLauncherTool) -> TileDisplayState {
        let config = currentConfig
        let enabled = tool.isEnabled(in: config)

        if tool == .recording && areaRecorder.isRecording {
            let mins = areaRecorder.elapsedSeconds / 60
            let secs = areaRecorder.elapsedSeconds % 60
            let elapsed = String(format: "%02d:%02d", mins, secs)
            let subtitle = areaRecorder.phase == .finalizing ? L("正在保存…") : elapsed
            return TileDisplayState(
                title: L("停止录屏"),
                symbol: "stop.fill",
                subtitle: subtitle,
                isKeycap: false,
                isRecordingActive: true,
                badgeText: nil,
                badgeDotColor: nil,
                badgeFillColor: .clear,
                badgeTextColor: .white,
                isEnabled: true
            )
        }

        if !enabled {
            return TileDisplayState(
                title: tool.title,
                symbol: tool.symbol,
                subtitle: L("未启用"),
                isKeycap: false,
                isRecordingActive: false,
                badgeText: nil,
                badgeDotColor: nil,
                badgeFillColor: .clear,
                badgeTextColor: .white,
                isEnabled: false
            )
        }

        if tool == .downloads && model.downloadsEnabled && downloadController.activeCount > 0 {
            let count = downloadController.activeCount
            return TileDisplayState(
                title: tool.title,
                symbol: tool.symbol,
                subtitle: L("%ld 任务", count),
                isKeycap: false,
                isRecordingActive: false,
                badgeText: "\(count)",
                badgeDotColor: nil,
                badgeFillColor: PrismColors.Chart.sky,
                badgeTextColor: .white,
                isEnabled: true
            )
        }

        if tool == .localModels && (model.localModelRunningCount > 0 || model.localModelGatewayRunning) {
            let subtitle = model.localModelRunningCount > 0 ? L("运行中") : L("网关就绪")
            return TileDisplayState(
                title: tool.title,
                symbol: tool.symbol,
                subtitle: subtitle,
                isKeycap: false,
                isRecordingActive: false,
                badgeText: nil,
                badgeDotColor: PrismColors.statusSafeText,
                badgeFillColor: .clear,
                badgeTextColor: .white,
                isEnabled: true
            )
        }

        if tool == .togglePins && model.screenPinCount > 0 {
            return TileDisplayState(
                title: model.screenPinsHidden ? L("显示贴图") : L("隐藏贴图"),
                symbol: model.screenPinsHidden ? "pin" : "pin.slash",
                subtitle: L("%ld 张贴图", model.screenPinCount),
                isKeycap: false,
                isRecordingActive: false,
                badgeText: "\(model.screenPinCount)",
                badgeDotColor: nil,
                badgeFillColor: PrismColors.fillSecondary,
                badgeTextColor: PrismColors.textSecondary,
                isEnabled: true
            )
        }

        if let shortcut = tool.compactShortcutLabel(in: config) {
            return TileDisplayState(
                title: tool.title,
                symbol: tool.symbol,
                subtitle: shortcut,
                isKeycap: true,
                isRecordingActive: false,
                badgeText: nil,
                badgeDotColor: nil,
                badgeFillColor: .clear,
                badgeTextColor: .white,
                isEnabled: true
            )
        }

        return TileDisplayState(
            title: tool.title,
            symbol: tool.symbol,
            subtitle: tool.defaultSubtitle,
            isKeycap: false,
            isRecordingActive: false,
            badgeText: nil,
            badgeDotColor: nil,
            badgeFillColor: .clear,
            badgeTextColor: .white,
            isEnabled: true
        )
    }

    private func launcherTile(tool: PopoverLauncherTool, index: Int) -> some View {
        let state = displayState(for: tool)
        let isSwapSelected = model.isEditingLauncher && model.selectedSwapIndex == index
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        return Button {
            handleTileTap(tool: tool, index: index, isEnabled: state.isEnabled)
        } label: {
            HoverReader { hovering in
                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 5) {
                        Group {
                            if tool == .aiSessions {
                                AIHubBrandIconView(variant: .mono, size: 19, fallbackSymbol: state.symbol)
                            } else {
                                Image(systemName: state.symbol)
                                    .font(.system(size: 14, weight: .semibold))
                            }
                        }
                        .foregroundStyle(state.isRecordingActive ? Color.white : PrismColors.textPrimary)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .fill(
                                    state.isRecordingActive
                                        ? PrismColors.actionDestructive
                                        : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                                )
                        )

                        Text(state.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if state.isKeycap && !model.isEditingLauncher {
                            Text(state.subtitle)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                                .padding(.horizontal, 5)
                                .frame(height: 16)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
                                        .fill(PrismColors.fillSecondary)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                )
                        } else {
                            Text(state.subtitle)
                                .font(.system(size: 10, weight: .regular))
                                .monospacedDigit()
                                .foregroundStyle(state.isRecordingActive ? PrismColors.statusDangerText : PrismColors.textSecondary)
                                .lineLimit(1)
                                .frame(height: 16)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: 84)
                    .background(
                        shape.fill(tileBackground(state: state, isSwapSelected: isSwapSelected, hovering: hovering))
                    )
                    .overlay(tileBorder(state: state, isSwapSelected: isSwapSelected, hovering: hovering, shape: shape))
                    .opacity((state.isEnabled || model.isEditingLauncher) ? 1.0 : 0.45)
                    .contentShape(shape)

                    if let badgeText = state.badgeText, !model.isEditingLauncher {
                        Text(badgeText)
                            .font(PrismTypography.numbers(10, weight: .semibold))
                            .foregroundStyle(state.badgeTextColor)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule(style: .continuous).fill(state.badgeFillColor))
                            .padding(6)
                    } else if let dotColor = state.badgeDotColor, !model.isEditingLauncher {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                            .padding(8)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.title)
    }

    private func tileBackground(state: TileDisplayState, isSwapSelected: Bool, hovering: Bool) -> Color {
        if isSwapSelected { return PrismColors.fillSecondary }
        if state.isRecordingActive { return PrismColors.statusDangerFill }
        return hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceCard
    }

    @ViewBuilder
    private func tileBorder(
        state: TileDisplayState,
        isSwapSelected: Bool,
        hovering: Bool,
        shape: RoundedRectangle
    ) -> some View {
        if isSwapSelected {
            shape.strokeBorder(PrismColors.actionPrimary, lineWidth: 1.5)
                .allowsHitTesting(false)
        } else if model.isEditingLauncher {
            shape.strokeBorder(
                PrismColors.borderStrong,
                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
            )
            .allowsHitTesting(false)
        } else if state.isRecordingActive {
            shape.strokeBorder(PrismColors.statusDangerText.opacity(0.35), lineWidth: 0.5)
                .allowsHitTesting(false)
        } else {
            shape.strokeBorder(
                hovering ? PrismColors.borderStrong : PrismColors.borderSubtle,
                lineWidth: 0.5
            )
            .allowsHitTesting(false)
        }
    }

    // MARK: - Footer

    private var keepAwakePillTitle: String {
        if keepAwake.isActive, let badge = keepAwake.compactBadge {
            return L("防休眠 · %@", badge)
        }
        return L("防休眠")
    }

    private var footerSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                togglePill(
                    title: keepAwakePillTitle,
                    symbol: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                    isOn: keepAwake.isActive,
                    isDanger: false
                ) {
                    if model.isEditingLauncher {
                        model.exitLauncherEditing()
                    }
                    model.setKeepAwakePickerPresented(true, effectLevel: effectLevel)
                }

                let presEnabled = currentConfig.enhancements.presentationModeEnabled
                let presActive = presEnabled && presentationMode.isActive
                togglePill(
                    title: L("演示模式"),
                    symbol: presActive ? "person.wave.2.fill" : "person.wave.2",
                    isOn: presActive,
                    isDanger: false,
                    dimmed: !presEnabled
                ) {
                    guard presEnabled else {
                        onDismissImmediate()
                        DispatchQueue.main.async { onOpenSettings(.presentationMode) }
                        return
                    }
                    presentationMode.toggle()
                    model.showNotice(presentationMode.isActive ? L("已开启演示模式") : L("已退出演示模式"))
                }

                togglePill(
                    title: micLocker.isMuted ? L("已静音") : L("麦克风"),
                    symbol: micLocker.isMuted ? "mic.slash.fill" : "mic",
                    isOn: false,
                    isDanger: micLocker.isMuted
                ) {
                    micLocker.toggleMute()
                    model.showNotice(micLocker.isMuted ? L("麦克风已静音") : L("麦克风已恢复"))
                }
            }

            HStack {
                HStack(spacing: 5) {
                    ForEach(PopoverLauncherPage.allCases) { page in
                        let active = model.launcherPage == page
                        Button {
                            selectPage(page)
                        } label: {
                            Capsule(style: .continuous)
                                .fill(active ? PrismColors.actionPrimary : PrismColors.borderStrong)
                                .frame(width: active ? 14 : 5, height: 5)
                                .contentShape(Rectangle().inset(by: -4))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(page.title)
                    }
                }

                Spacer()

                Button {
                    if model.isEditingLauncher {
                        model.exitLauncherEditing()
                    }
                    model.setLauncherVisible(false, effectLevel: effectLevel)
                } label: {
                    Text(L("Esc 返回监控"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(PrismColors.textTertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)
        }
    }

    private func togglePill(
        title: String,
        symbol: String,
        isOn: Bool,
        isDanger: Bool,
        dimmed: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(
                    isDanger
                        ? PrismColors.statusDangerText
                        : (isOn ? PrismColors.onActionPrimary : (hovering ? PrismColors.textPrimary : PrismColors.textSecondary))
                )
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .padding(.horizontal, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isDanger
                                ? PrismColors.statusDangerFill
                                : (isOn ? PrismColors.actionPrimary : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                        )
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isDanger
                                ? PrismColors.statusDangerText.opacity(0.35)
                                : (isOn ? PrismColors.actionPrimary : PrismColors.borderSubtle),
                            lineWidth: 0.5
                        )
                )
                .opacity(dimmed ? 0.5 : 1.0)
                .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func selectPage(_ page: PopoverLauncherPage) {
        guard model.launcherPage != page else { return }
        model.selectedSwapIndex = nil
        if effectLevel != .off && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            withAnimation(.easeOut(duration: 0.16)) {
                model.launcherPage = page
            }
        } else {
            model.launcherPage = page
        }
    }

    private func resetCurrentPageOrder() {
        model.selectedSwapIndex = nil
        guard let configStore else { return }
        if model.launcherPage == .primary {
            configStore.config.performance.launcherPrimaryOrder = []
        } else {
            configStore.config.performance.launcherScreenOrder = []
        }
        model.showNotice(L("已恢复默认排序"))
    }

    private func handleTileTap(tool: PopoverLauncherTool, index: Int, isEnabled: Bool) {
        if model.isEditingLauncher {
            if let first = model.selectedSwapIndex {
                if first == index {
                    model.selectedSwapIndex = nil
                } else {
                    swapTools(at: first, and: index)
                    model.selectedSwapIndex = nil
                }
            } else {
                model.selectedSwapIndex = index
            }
            return
        }

        if tool == .recording && areaRecorder.isRecording {
            guard areaRecorder.phase != .finalizing else { return }
            callbacks.stopRecording()
            model.showNotice(L("正在停止录屏…"))
            return
        }

        guard isEnabled else {
            onDismissImmediate()
            DispatchQueue.main.async { onOpenSettings(tool.settingsTab) }
            return
        }

        if tool == .togglePins {
            model.refreshLauncherLiveStatus()
            guard model.screenPinCount > 0 else {
                model.showNotice(L("当前无桌面贴图"))
                return
            }
            let hidden = callbacks.toggleAllPins()
            model.screenPinsHidden = hidden
            model.showNotice(hidden ? L("已隐藏全部贴图") : L("已显示全部贴图"))
            return
        }

        let action: () -> Void = switch tool {
        case .capture: { callbacks.capture(.image) }
        case .recording: { callbacks.startRecording(false) }
        case .fileSearch: { callbacks.openFileSearch() }
        case .translation: { callbacks.openTranslation() }
        case .downloads: { callbacks.openDownloads() }
        case .archive: { callbacks.openArchive() }
        case .localModels: { callbacks.openLocalModels() }
        case .aiSessions: { callbacks.openAISessions() }
        case .phoneShare: { callbacks.openPhoneShare() }
        case .captureText: { callbacks.capture(.text) }
        case .captureScroll: { callbacks.capture(.scroll) }
        case .captureColorPicker: { callbacks.capture(.colorPicker) }
        case .captureRuler: { callbacks.capture(.ruler) }
        case .captureBarcode: { callbacks.capture(.barcode) }
        case .togglePins: { }
        case .captureDelayed3s: { callbacks.captureDelayed(.image, 3) }
        case .fullscreenRecording: { callbacks.startRecording(true) }
        case .openSettings: { onOpenSettings(nil) }
        }

        onDismissImmediate()
        DispatchQueue.main.async {
            action()
        }
    }

    private func swapTools(at first: Int, and second: Int) {
        var order = currentTools
        guard order.indices.contains(first), order.indices.contains(second) else { return }
        order.swapAt(first, second)
        let raw = order.map(\.rawValue)
        guard let configStore else { return }
        if model.launcherPage == .primary {
            configStore.config.performance.launcherPrimaryOrder = raw
        } else {
            configStore.config.performance.launcherScreenOrder = raw
        }
        model.showNotice(L("已交换位置"))
    }
}

/// 监控浮窗内的防休眠时长选择弹框（避免打开独立 child window 触发浮窗失焦收起）。
struct KeepAwakeDurationDialog: View {
    @ObservedObject var model: PerformancePopoverModel
    @ObservedObject var keepAwake: KeepAwakeManager
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var timedDurations: [KeepAwakeDuration] {
        [.minutes15, .minutes30, .hour1, .hours2]
    }

    private var subtitleText: String {
        if keepAwake.isActive {
            if keepAwake.manualMode == .off, let app = keepAwake.activeRuleAppName {
                return L("随「%@」自动保持", app)
            }
            if keepAwake.manualMode == .indefinite {
                return L("当前已开启 · 一直保持")
            }
            if let badge = keepAwake.compactBadge {
                return L("当前剩余 %@", badge)
            }
            return L("保持亮屏")
        }
        return L("选择保持屏幕常亮的时长")
    }

    var body: some View {
        ZStack {
            PrismColors.scrim
                .contentShape(Rectangle())
                .onTapGesture {
                    dismiss()
                }

            VStack(spacing: 12) {
                header
                durationChoices
                footerButtons
            }
            .padding(14)
            .frame(width: 292)
            .background(
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .fill(PrismColors.surfaceRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 18, y: 8)
            .contentShape(RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
            .onTapGesture {}
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(keepAwake.isActive ? PrismColors.onActionPrimary : PrismColors.textPrimary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(keepAwake.isActive ? PrismColors.actionPrimary : PrismColors.fillSecondary)
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(L("防休眠时长"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                Text(subtitleText)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                dismiss()
            } label: {
                HoverReader { hovering in
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                        )
                        .contentShape(Circle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("取消"))
        }
    }

    private var durationChoices: some View {
        VStack(spacing: 8) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 2),
                spacing: 8
            ) {
                ForEach(timedDurations) { duration in
                    durationCard(duration)
                }
            }

            indefiniteRow
        }
    }

    private func durationCard(_ duration: KeepAwakeDuration) -> some View {
        let isSelected = keepAwake.manualMode == duration
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)

        return Button {
            select(duration)
        } label: {
            HoverReader { hovering in
                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 2) {
                        Text(duration.shortLabel)
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? PrismColors.onActionPrimary : PrismColors.textPrimary)
                        Text(duration.title)
                            .font(.system(size: 10.5))
                            .foregroundStyle(
                                isSelected
                                    ? PrismColors.onActionPrimary.opacity(0.85)
                                    : PrismColors.textSecondary
                            )
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        shape.fill(
                            isSelected
                                ? PrismColors.actionPrimary
                                : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceCard)
                        )
                    )
                    .overlay(
                        shape.strokeBorder(
                            isSelected
                                ? PrismColors.actionPrimary
                                : (hovering ? PrismColors.borderStrong : PrismColors.borderSubtle),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                    )
                    .contentShape(shape)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PrismColors.onActionPrimary)
                            .padding(6)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var indefiniteRow: some View {
        let isSelected = keepAwake.manualMode == .indefinite
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)

        return Button {
            select(.indefinite)
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8) {
                    Text(KeepAwakeDuration.indefinite.shortLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSelected ? PrismColors.onActionPrimary : PrismColors.textPrimary)
                    Text(KeepAwakeDuration.indefinite.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isSelected ? PrismColors.onActionPrimary : PrismColors.textPrimary)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PrismColors.onActionPrimary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    shape.fill(
                        isSelected
                            ? PrismColors.actionPrimary
                            : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceCard)
                    )
                )
                .overlay(
                    shape.strokeBorder(
                        isSelected
                            ? PrismColors.actionPrimary
                            : (hovering ? PrismColors.borderStrong : PrismColors.borderSubtle),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }

    private var footerButtons: some View {
        HStack(spacing: 8) {
            Button {
                dismiss()
            } label: {
                HoverReader { hovering in
                    Text(L("取消"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                }
            }
            .buttonStyle(.plain)

            if keepAwake.isActive {
                Button {
                    turnOff()
                } label: {
                    HoverReader { hovering in
                        Text(L("关闭防休眠"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.statusDangerText)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                    .fill(PrismColors.statusDangerFill.opacity(hovering ? 1.0 : 0.85))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                    .strokeBorder(PrismColors.statusDangerText.opacity(0.35), lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func select(_ duration: KeepAwakeDuration) {
        keepAwake.start(duration)
        dismiss()
        model.showNotice(L("已开启防休眠（%@）", duration.title))
    }

    private func turnOff() {
        if keepAwake.activeRuleAppName != nil {
            keepAwake.stop()
        } else {
            keepAwake.start(.off)
        }
        dismiss()
        model.showNotice(L("已关闭防休眠"))
    }

    private func dismiss() {
        model.setKeepAwakePickerPresented(false, effectLevel: effectLevel)
    }
}
