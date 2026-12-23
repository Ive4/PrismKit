// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import SwiftUI

enum PerformancePopoverTab: String, CaseIterable, Identifiable {
    case overview
    case processor
    case memory
    case network
    case hardware

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: L("总览")
        case .processor: L("处理器")
        case .memory: L("内存")
        case .network: L("网络")
        case .hardware: L("硬件")
        }
    }

    static func preferredTab(for metric: PerformanceMetric?) -> PerformancePopoverTab {
        switch metric {
        case .cpu, .gpu: .processor
        case .memory: .memory
        case .network: .network
        case .temperature: .hardware
        case nil: .overview
        }
    }
}

enum ProcessSortMode: String, CaseIterable, Identifiable {
    case cpu
    case memory
    case network

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: L("内存")
        case .network: L("流量")
        }
    }
}

@MainActor
final class PerformancePopoverModel: ObservableObject {
    @Published var selectedTab: PerformancePopoverTab = .overview
    @Published var tabTransitionForward = true
    @Published var isPresented = false
    @Published var processSort: ProcessSortMode = .cpu
    @Published var expandedSensors = false
    @Published var expandedListeningPorts = false
    @Published var cleanerEnabled = true
    @Published var aiCenterEnabled = true
    @Published var downloadsEnabled = true
    @Published var archiveEnabled = true
    @Published var copiedTextID: String?
    @Published var pendingForceQuitID: String?
    @Published var pendingTerminatePortID: String?
    @Published var pendingTerminateBlockerPID: pid_t?
    @Published var ejectingVolumeIDs: Set<String> = []
    @Published var inspectingBlockerVolumeIDs: Set<String> = []
    @Published var volumeBlockersByID: [String: [VolumeBlockerProcess]] = [:]
    @Published var actionNotice: String?
    @Published var measuredHeaderHeight: CGFloat = 96
    @Published var measuredContentHeight: CGFloat = 360
    @Published var maxBodyHeight: CGFloat = 640
    @Published var needsScrolling = false

    var collapsedBodyHeights: [PerformancePopoverTab: CGFloat] = [:]
    var lastMeasuredBodyHeights: [PerformancePopoverTab: CGFloat] = [:]

    var isCurrentTabExpanded: Bool {
        switch selectedTab {
        case .network: expandedListeningPorts
        case .hardware: expandedSensors
        default: false
        }
    }

    private var copiedWorkItem: DispatchWorkItem?
    private var forceQuitWorkItem: DispatchWorkItem?
    private var portTerminateWorkItem: DispatchWorkItem?
    private var blockerTerminateWorkItem: DispatchWorkItem?
    private var noticeWorkItem: DispatchWorkItem?

    func selectTab(_ tab: PerformancePopoverTab, animated: Bool = true, effectLevel: PerformanceEffectLevel = .standard) {
        guard selectedTab != tab else { return }
        let cases = PerformancePopoverTab.allCases
        let oldIndex = cases.firstIndex(of: selectedTab) ?? 0
        let newIndex = cases.firstIndex(of: tab) ?? 0
        tabTransitionForward = newIndex >= oldIndex
        if animated && effectLevel != .off && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation: Animation = effectLevel == .vivid
                ? .spring(response: 0.26, dampingFraction: 0.90)
                : .easeOut(duration: 0.18)
            withAnimation(animation) {
                selectedTab = tab
            }
        } else {
            selectedTab = tab
        }
    }

    func markCopied(_ id: String, value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        copiedTextID = id
        showNotice(L("已复制：%@", value))
        copiedWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.copiedTextID == id {
                self?.copiedTextID = nil
            }
        }
        copiedWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    func armForceQuit(for groupID: String) {
        pendingForceQuitID = groupID
        forceQuitWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.pendingForceQuitID == groupID {
                self?.pendingForceQuitID = nil
            }
        }
        forceQuitWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    func clearForceQuit() {
        forceQuitWorkItem?.cancel()
        forceQuitWorkItem = nil
        pendingForceQuitID = nil
    }

    func armPortTerminate(for entryID: String) {
        pendingTerminatePortID = entryID
        portTerminateWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.pendingTerminatePortID == entryID {
                self?.pendingTerminatePortID = nil
            }
        }
        portTerminateWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    func clearPortTerminate() {
        portTerminateWorkItem?.cancel()
        portTerminateWorkItem = nil
        pendingTerminatePortID = nil
    }

    func armBlockerTerminate(for pid: pid_t) {
        pendingTerminateBlockerPID = pid
        blockerTerminateWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.pendingTerminateBlockerPID == pid {
                self?.pendingTerminateBlockerPID = nil
            }
        }
        blockerTerminateWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    func clearBlockerTerminate() {
        blockerTerminateWorkItem?.cancel()
        blockerTerminateWorkItem = nil
        pendingTerminateBlockerPID = nil
    }

    func showNotice(_ text: String) {
        actionNotice = text
        noticeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.actionNotice = nil
        }
        noticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
    }

    func resetTransientState() {
        copiedWorkItem?.cancel()
        forceQuitWorkItem?.cancel()
        portTerminateWorkItem?.cancel()
        blockerTerminateWorkItem?.cancel()
        noticeWorkItem?.cancel()
        copiedTextID = nil
        pendingForceQuitID = nil
        pendingTerminatePortID = nil
        pendingTerminateBlockerPID = nil
        volumeBlockersByID.removeAll()
        inspectingBlockerVolumeIDs.removeAll()
        lastMeasuredBodyHeights.removeAll()
        actionNotice = nil
    }
}

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 48
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    func icon(for process: ProcessGroupUsage) -> NSImage {
        icon(bundlePath: process.bundlePath, executablePath: process.executablePath)
    }

    func icon(for app: AppNetworkTrafficUsage) -> NSImage {
        icon(bundlePath: app.bundlePath, executablePath: app.executablePath)
    }

    private func icon(bundlePath: String?, executablePath: String?) -> NSImage {
        let keyPath = bundlePath ?? executablePath ?? ""
        let cacheKey = (keyPath.isEmpty ? "__default__" : keyPath) as NSString
        if let existing = cache.object(forKey: cacheKey) {
            return existing
        }
        let icon: NSImage
        if !keyPath.isEmpty && FileManager.default.fileExists(atPath: keyPath) {
            icon = NSWorkspace.shared.icon(forFile: keyPath)
        } else {
            icon = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
                ?? NSWorkspace.shared.icon(for: .executable)
        }
        let copy = (icon.copy() as? NSImage) ?? icon
        copy.size = NSSize(width: 16, height: 16)
        cache.setObject(copy, forKey: cacheKey)
        return copy
    }
}

private enum PopoverFormat {
    private static let diskFormatter = Locked<ByteCountFormatter>({
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useTB, .useGB, .useMB]
        return f
    }())

    static func diskBytes(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "—" }
        return diskFormatter.withLock { $0.string(fromByteCount: bytes) }
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds / 60))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return L("%ld天 %ld时", days, hours)
        }
        if hours > 0 {
            return L("%ld时 %ld分", hours, minutes)
        }
        return L("%ld分", max(1, minutes))
    }

    static func durationMinutes(_ minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return L("%ld时 %ld分", hours, mins)
        }
        return L("%ld分", max(1, mins))
    }
}

private struct PerformanceEffectLevelKey: EnvironmentKey {
    static let defaultValue: PerformanceEffectLevel = .standard
}

extension EnvironmentValues {
    var performanceEffectLevel: PerformanceEffectLevel {
        get { self[PerformanceEffectLevelKey.self] }
        set { self[PerformanceEffectLevelKey.self] = newValue }
    }
}

private struct PopoverHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PopoverTabHeightsKey: PreferenceKey {
    static var defaultValue: [PerformancePopoverTab: CGFloat] = [:]
    static func reduce(value: inout [PerformancePopoverTab: CGFloat], nextValue: () -> [PerformancePopoverTab: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct PopoverPalette {
    private let base: PrismPopoverPalette

    init(_ colorScheme: ColorScheme) {
        self.base = PrismPopoverPalette(colorScheme)
    }

    var isDark: Bool { base.isDark }
    var primaryText: Color { base.primaryText }
    var secondaryText: Color { base.secondaryText }
    var tertiaryText: Color { base.tertiaryText }

    var selectedTabText: Color {
        isDark ? Color.white : Color.black.opacity(0.92)
    }

    var unselectedTabText: Color {
        isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.62)
    }

    var tabTrackFill: Color {
        isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.06)
    }

    var tabTrackBorder: Color {
        isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.40)
    }

    var selectedTabTint: Color {
        isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.62)
    }

    var controlGlassTint: Color? { base.controlGlassTint }
    var toastTint: Color { base.toastTint }
    var subTileFill: Color { base.subTileFill }
    var trackFill: Color { base.trackFill }
    var rowHoverFill: Color { base.rowHoverFill }
    var dividerColor: Color { base.dividerColor }

    var chartGridColor: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
    }
}

struct PerformancePopoverView: View {
    static let panelWidth: CGFloat = 368
    static let overviewProcessLimit = 6
    static let detailProcessLimit = 5

    static func coreGridColumnCount(for coreCount: Int) -> Int {
        guard coreCount > 0 else { return 4 }
        if coreCount <= 8 { return max(4, coreCount) }
        return min(16, (coreCount + 1) / 2)
    }

    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var state: AppState
    @ObservedObject var model: PerformancePopoverModel
    @ObservedObject private var downloadController = DownloadWorkbenchController.shared
    let onOpenSettings: (SettingsTab?) -> Void
    let onOpenCleaner: () -> Void
    var onOpenAIWorkbench: () -> Void = {}
    var onOpenDownloads: () -> Void = {}
    var onOpenArchive: () -> Void = {}
    let onDismiss: () -> Void
    @Namespace private var tabNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    private var hasQuickLaunchActivity: Bool {
        let hasActiveDownloads = downloadController.activeCount > 0
        let hasHotAIModels = AIWorkbenchController.isInstantiated && !AIWorkbenchController.shared.runningModels.isEmpty
        return (model.downloadsEnabled && hasActiveDownloads) || (model.aiCenterEnabled && hasHotAIModels)
    }

    private var quickLaunchDotColor: Color {
        downloadController.activeCount > 0 ? .cyan : .purple
    }

    private var effectiveEffectLevel: PerformanceEffectLevel {
        reduceMotion ? .off : monitor.effectLevel
    }

    private var tabTransition: AnyTransition {
        switch effectiveEffectLevel {
        case .off:
            return .identity
        case .standard:
            return .opacity
        case .vivid:
            return .asymmetric(
                insertion: .opacity.combined(with: .offset(x: model.tabTransitionForward ? 12 : -12)),
                removal: .opacity
            )
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    headerBar
                        .padding(.horizontal, 14)
                        .padding(.top, 14)
                        .padding(.bottom, 10)

                    if !state.allGood {
                        permissionBanner
                            .padding(.horizontal, 12)
                            .padding(.bottom, 9)
                    }

                    tabBar
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)

                    LinearGradient(
                        colors: [.clear, palette.dividerColor, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 0.75)
                }
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: PopoverHeaderHeightKey.self, value: geo.size.height)
                    }
                )
                .onPreferenceChange(PopoverHeaderHeightKey.self) { height in
                    guard height > 0, abs(model.measuredHeaderHeight - height) > 0.5 else { return }
                    model.measuredHeaderHeight = height
                }

                ZStack(alignment: .top) {
                    PopoverTabScrollPage(
                        tab: model.selectedTab,
                        bottomPadding: 12,
                        needsScrolling: model.needsScrolling
                    ) {
                        tabContent(for: model.selectedTab)
                    }
                    .id(model.selectedTab)
                    .transition(tabTransition)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .onPreferenceChange(PopoverTabHeightsKey.self) { heights in
                    guard let height = heights[model.selectedTab], height > 0 else { return }
                    model.lastMeasuredBodyHeights[model.selectedTab] = height
                    if !model.isCurrentTabExpanded {
                        model.collapsedBodyHeights[model.selectedTab] = height
                    }
                    if abs(model.measuredContentHeight - height) > 0.5 {
                        model.measuredContentHeight = height
                    }
                }
            }

            if let notice = model.actionNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                    Text(notice)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .modifier(LiquidGlassShapeModifier(shape: Capsule(), tint: palette.toastTint, interactive: false))
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(effectiveEffectLevel == .off ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .foregroundStyle(palette.primaryText)
        .animation(effectiveEffectLevel == .off ? nil : .easeOut(duration: 0.20), value: model.actionNotice)
        .offset(y: effectiveEffectLevel == .vivid ? (model.isPresented ? 0 : -4) : 0)
        .opacity(effectiveEffectLevel == .off || model.isPresented ? 1 : 0)
        .environment(\.performanceEffectLevel, effectiveEffectLevel)
        .frame(width: Self.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            monitor.configureDetailView(
                tab: model.selectedTab,
                processSort: model.processSort,
                listeningPortsExpanded: model.expandedListeningPorts
            )
        }
        .onChange(of: model.selectedTab) { _, tab in
            monitor.setDetailTab(tab)
        }
        .onChange(of: model.processSort) { _, sort in
            monitor.setProcessSort(sort)
        }
        .onChange(of: model.expandedListeningPorts) { _, expanded in
            monitor.setListeningPortsExpanded(expanded)
        }
        .onChange(of: monitor.showListeningPorts) { _, shown in
            if !shown {
                model.expandedListeningPorts = false
            }
        }
    }

    enum PopoverHeaderAction: String, CaseIterable, Equatable, Sendable {
        case quickLaunch
        case activityMonitor
        case settings
    }

    static func headerActions(
        aiCenterEnabled: Bool,
        downloadsEnabled: Bool = true,
        cleanerEnabled: Bool,
        archiveEnabled: Bool = true
    ) -> [PopoverHeaderAction] {
        var actions: [PopoverHeaderAction] = []
        if aiCenterEnabled || downloadsEnabled || cleanerEnabled || archiveEnabled {
            actions.append(.quickLaunch)
        }
        actions.append(.activityMonitor)
        actions.append(.settings)
        return actions
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                let title = monitor.detailSnapshot.overview?.machineTitle ?? CPUHardwareProfile.shared.machineTitle
                Text(title.isEmpty ? L("系统监控") : title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                if let overview = monitor.detailSnapshot.overview {
                    Text(L("已运行 %@", PopoverFormat.uptime(overview.uptimeSeconds)))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                } else {
                    Text(L("正在读取系统信息…"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                }
            }
            Spacer(minLength: 8)

            LiquidGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(
                        Self.headerActions(
                            aiCenterEnabled: model.aiCenterEnabled,
                            downloadsEnabled: model.downloadsEnabled,
                            cleanerEnabled: model.cleanerEnabled,
                            archiveEnabled: model.archiveEnabled
                        ),
                        id: \.self
                    ) { action in
                        switch action {
                        case .quickLaunch:
                            Menu {
                                if model.aiCenterEnabled {
                                    Button {
                                        onDismiss()
                                        onOpenAIWorkbench()
                                    } label: {
                                        Label(L("AI 工作台"), systemImage: "cpu.fill")
                                    }
                                }
                                if model.downloadsEnabled {
                                    Button {
                                        onDismiss()
                                        onOpenDownloads()
                                    } label: {
                                        Label(L("下载中心"), systemImage: "arrow.down.circle.fill")
                                    }
                                }
                                if model.cleanerEnabled {
                                    Button {
                                        onDismiss()
                                        onOpenCleaner()
                                    } label: {
                                        Label(L("清理与升级"), systemImage: "sparkles.rectangle.stack")
                                    }
                                }
                                if model.archiveEnabled {
                                    Button {
                                        onDismiss()
                                        onOpenArchive()
                                    } label: {
                                        Label(L("压缩与解压"), systemImage: "doc.zipper")
                                    }
                                }
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: "square.grid.2x2")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Circle())
                                        .modifier(LiquidGlassShapeModifier(shape: Circle(), tint: palette.controlGlassTint, interactive: true))
                                    if hasQuickLaunchActivity {
                                        Circle()
                                            .fill(quickLaunchDotColor)
                                            .frame(width: 6, height: 6)
                                            .offset(x: -1, y: 1)
                                    }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help(L("工作台快启"))
                            .accessibilityLabel(L("工作台快启"))
                        case .activityMonitor:
                            PopoverHeaderCircleButton(
                                symbol: "waveform.path.ecg",
                                symbolColor: palette.primaryText,
                                tint: palette.controlGlassTint,
                                helpText: L("打开活动监视器"),
                                effectLevel: effectiveEffectLevel
                            ) {
                                onDismiss()
                                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                            }
                        case .settings:
                            PopoverHeaderCircleButton(
                                symbol: "gearshape",
                                symbolColor: palette.primaryText,
                                tint: palette.controlGlassTint,
                                helpText: L("打开监控设置"),
                                effectLevel: effectiveEffectLevel
                            ) {
                                onDismiss()
                                onOpenSettings(.performance)
                            }
                        }
                    }
                }
            }
        }
    }

    private var permissionBanner: some View {
        Button {
            onDismiss()
            onOpenSettings(.general)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                Text(L("部分功能缺少系统权限，点此前往授权"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(LiquidGlassShapeModifier(
            shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
            tint: .orange.opacity(palette.isDark ? 0.28 : 0.22),
            interactive: true
        ))
    }

    private var tabBar: some View {
        LiquidGlassGroup(spacing: 4) {
            HStack(spacing: 3) {
                ForEach(PerformancePopoverTab.allCases) { tab in
                    let selected = model.selectedTab == tab
                    Button {
                        model.selectTab(tab, effectLevel: effectiveEffectLevel)
                    } label: {
                        HoverReader { hovering in
                            Text(tab.title)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? palette.selectedTabText : (hovering ? palette.primaryText : palette.unselectedTabText))
                                .transaction { $0.animation = nil }
                                .frame(maxWidth: .infinity)
                                .frame(height: 25)
                                .contentShape(Capsule())
                        }
                        .modifier(LiquidGlassTabPillModifier(
                            selected: selected,
                            tint: palette.selectedTabTint,
                            id: "activePopoverTab",
                            namespace: tabNamespace
                        ))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(palette.tabTrackFill)
        )
        .overlay(
            Capsule()
                .strokeBorder(palette.tabTrackBorder, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func tabContent(for tab: PerformancePopoverTab) -> some View {
        switch tab {
        case .overview:
            OverviewTabView(
                monitor: monitor,
                model: model,
                downloadController: downloadController,
                onOpenDownloads: {
                    onDismiss()
                    onOpenDownloads()
                }
            )
        case .processor:
            ProcessorTabView(monitor: monitor, model: model)
        case .memory:
            MemoryTabView(monitor: monitor, model: model)
        case .network:
            NetworkTabView(
                monitor: monitor,
                model: model,
                downloadController: downloadController,
                onOpenDownloads: {
                    onDismiss()
                    onOpenDownloads()
                }
            )
        case .hardware:
            HardwareTabView(
                monitor: monitor,
                model: model,
                onOpenBatterySettings: {
                    onDismiss()
                    onOpenSettings(.battery)
                },
                onOpenCleaner: {
                    onDismiss()
                    onOpenCleaner()
                }
            )
        }
    }
}

private struct PopoverTabScrollPage<Content: View>: View {
    let tab: PerformancePopoverTab
    let bottomPadding: CGFloat
    let needsScrolling: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.vertical) {
            content()
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, bottomPadding)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: PopoverTabHeightsKey.self,
                            value: [tab: geo.size.height]
                        )
                    }
                )
        }
        .scrollIndicators(needsScrolling ? .automatic : .hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(!needsScrolling)
    }
}

// MARK: - Overview Tab

private struct PopoverActiveDownloadStrip: View {
    let activeCount: Int
    let bytesPerSec: Double
    let onTap: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    private var summaryText: String {
        if bytesPerSec > 0 {
            return L("下载中 · %ld 项 · ↓ %@/s", activeCount, CleanerByteFormatter.format(Int64(bytesPerSec)))
        }
        return L("下载中 · %ld 项", activeCount)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismContrastColor.cyan(colorScheme))
                Text(summaryText)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 11)
            .frame(height: 34)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(PopoverCardModifier(interactive: true, cornerRadius: 12))
    }
}

private struct OverviewTabView: View {
    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var model: PerformancePopoverModel
    @ObservedObject var downloadController: DownloadWorkbenchController
    let onOpenDownloads: () -> Void
    @ObservedObject private var fanControl = FanControlManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let snapshot = monitor.snapshot
        let detail = monitor.detailSnapshot
        let points = monitor.detailHistory.points

        VStack(spacing: 10) {
            HStack(spacing: 8) {
                summaryMetricCard(
                    title: "CPU",
                    valueText: snapshot.text(.cpu, compact: true),
                    subtitle: cpuSubtitle(snapshot: snapshot, detail: detail),
                    color: .blue,
                    series: points.map(\.cpuTotal)
                ) {
                    model.selectTab(.processor, effectLevel: effectLevel)
                }

                summaryMetricCard(
                    title: "GPU",
                    valueText: snapshot.text(.gpu, compact: true),
                    subtitle: gpuSubtitle(detail: detail),
                    color: .indigo,
                    series: points.map(\.gpu)
                ) {
                    model.selectTab(.processor, effectLevel: effectLevel)
                }

                memorySummaryCard(snapshot: snapshot, detail: detail, points: points)
            }
            .fixedSize(horizontal: false, vertical: true)

            networkOverviewCard(snapshot: snapshot, detail: detail, points: points)
            if downloadController.activeCount > 0 {
                PopoverActiveDownloadStrip(
                    activeCount: downloadController.activeCount,
                    bytesPerSec: downloadController.effectiveSpeedBytesPerSec,
                    onTap: onOpenDownloads
                )
            }
            hardwareSummaryStrip(snapshot: snapshot, detail: detail)
            ProcessRankingCard(
                monitor: monitor,
                model: model,
                fixedMode: nil,
                rowCount: PerformancePopoverView.overviewProcessLimit
            )
        }
    }

    private func cpuSubtitle(snapshot: PerformanceSnapshot, detail: PerformanceDetailSnapshot) -> String {
        if let temp = snapshot.temperature, temp.isFinite {
            return String(format: "%.0f°C", temp)
        }
        if let overview = detail.overview {
            return String(format: "%.2f", overview.load1)
        }
        return L("处理器")
    }

    private func gpuSubtitle(detail: PerformanceDetailSnapshot) -> String {
        if let first = detail.gpus.first {
            return first.name
        }
        return L("图形处理")
    }

    private func summaryMetricCard(
        title: String,
        valueText: String,
        subtitle: String,
        color: Color,
        series: [Double?],
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    Text(valueText)
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .modifier(PopoverNumericTextModifier(value: valueText))
                }

                MiniSparkline(values: series, maxValue: 100, color: color)
                    .frame(height: 22)

                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(PopoverCardModifier(interactive: true))
        }
        .buttonStyle(.plain)
    }

    private func memorySummaryCard(
        snapshot: PerformanceSnapshot,
        detail: PerformanceDetailSnapshot,
        points: [PerformanceDetailTrendPoint]
    ) -> some View {
        let pressure = detail.memory?.pressure ?? .normal
        let pressureColor: Color = switch pressure {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
        let subtitle = detail.memory?.usage.description
            ?? snapshot.memory?.description
            ?? L("正在读取…")

        return Button {
            model.selectTab(.memory, effectLevel: effectLevel)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(pressureColor)
                            .frame(width: 6, height: 6)
                        Text(L("内存"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 2)
                    Text(snapshot.text(.memory, compact: true))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .modifier(PopoverNumericTextModifier(value: snapshot.text(.memory, compact: true)))
                }

                MiniSparkline(values: points.map(\.memoryPercent), maxValue: 100, color: .teal)
                    .frame(height: 22)

                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(PopoverCardModifier(interactive: true))
        }
        .buttonStyle(.plain)
    }

    private func networkOverviewCard(
        snapshot: PerformanceSnapshot,
        detail: PerformanceDetailSnapshot,
        points: [PerformanceDetailTrendPoint]
    ) -> some View {
        let activeIface = detail.networkInterfaces.first(where: \.isActive)
            ?? detail.networkInterfaces.first
        let down = snapshot.network.map(\.fullDownload) ?? "—"
        let up = snapshot.network.map(\.fullUpload) ?? "—"

        return HStack(spacing: 10) {
            Button {
                model.selectTab(.network, effectLevel: effectLevel)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: activeIface?.isWiFi == true ? "wifi" : "network")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.cyan)
                            Text(activeIface?.displayName ?? L("网络"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            Text("↓ \(down)")
                                .lineLimit(1)
                            Text("↑ \(up)")
                                .lineLimit(1)
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                        .monospacedDigit()
                    }

                    Spacer(minLength: 4)

                    MiniDualSparkline(
                        primary: points.map(\.downloadBytesPerSecond),
                        secondary: points.map(\.uploadBytesPerSecond),
                        primaryColor: .cyan,
                        secondaryColor: .indigo
                    )
                    .frame(width: 58, height: 24)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let ipv4 = activeIface?.ipv4 {
                CopyPillButton(
                    id: "overview-ipv4",
                    text: ipv4,
                    model: model
                )
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .modifier(PopoverCardModifier(interactive: true))
    }

    private func hardwareSummaryStrip(snapshot: PerformanceSnapshot, detail: PerformanceDetailSnapshot) -> some View {
        let fanText: String = {
            if let fans = detail.fans {
                if fans.isEmpty { return L("无风扇") }
                if let rpm = fans.compactMap(\.currentRPM).max() {
                    return "\(rpm) RPM"
                }
                return L("暂不可用")
            }
            if let legacyFans = snapshot.fanSpeeds {
                if legacyFans.isEmpty { return L("无风扇") }
                if let rpm = legacyFans.compactMap({ $0 }).max() {
                    return "\(rpm) RPM"
                }
            }
            return "—"
        }()

        let hasFans: Bool = {
            if let fans = detail.fans { return !fans.isEmpty }
            if let legacyFans = snapshot.fanSpeeds { return !legacyFans.isEmpty }
            return false
        }()

        let tempText = snapshot.temperature.map { String(format: "%.0f°C", $0) } ?? "—"
        let primaryDisk = detail.volumes.first
        let diskText = primaryDisk.map { PopoverFormat.diskBytes($0.availableBytes) } ?? "—"

        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    model.selectTab(.hardware, effectLevel: effectLevel)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "thermometer.medium")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tempText)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .monospacedDigit()
                                .modifier(PopoverNumericTextModifier(value: tempText))
                            Text(fanText)
                                .font(.system(size: 10))
                                .foregroundStyle(palette.secondaryText)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.9)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 2)

                if hasFans {
                    fanSpeedCycleButton
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(palette.dividerColor)
                .frame(width: 0.75, height: 24)
                .padding(.horizontal, 5)

            Button {
                model.selectTab(.hardware, effectLevel: effectLevel)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 11))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("可用"))
                            .font(.system(size: 10))
                            .foregroundStyle(palette.secondaryText)
                        Text(diskText)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let battery = detail.battery {
                Rectangle()
                    .fill(palette.dividerColor)
                    .frame(width: 0.75, height: 24)
                    .padding(.horizontal, 5)

                Button {
                    model.selectTab(.hardware, effectLevel: effectLevel)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: batterySymbol(battery))
                            .font(.system(size: 11))
                            .foregroundStyle(battery.isCharging ? .green : (battery.percent <= 20 ? .red : .green))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(battery.percent)%")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .monospacedDigit()
                                .modifier(PopoverNumericTextModifier(value: battery.percent))
                            Text(batteryCompactSubtitle(battery))
                                .font(.system(size: 10))
                                .foregroundStyle(palette.secondaryText)
                                .monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .modifier(PopoverCardModifier(interactive: true))
    }

    private var fanSpeedCycleButton: some View {
        let preset = fanControl.preset
        let tintColor: Color = {
            switch preset {
            case .auto: palette.secondaryText
            case .low: .cyan
            case .medium: .blue
            case .high: .orange
            }
        }()
        let helpText: String = {
            if fanControl.isSyncing && preset != .auto {
                return L("风扇：%ld 档（系统释放控制中，可继续点击切换）", preset.rawValue)
            }
            switch preset {
            case .auto: return L("风扇：自动（点击切至 1 档）")
            case .low: return L("风扇：1 档（点击切至 2 档）")
            case .medium: return L("风扇：2 档（点击切至 3 档）")
            case .high: return L("风扇：3 档（点击恢复自动）")
            }
        }()

        return Button {
            fanControl.cyclePreset { notice in
                model.showNotice(notice)
            }
        } label: {
            HStack(spacing: 2.5) {
                if fanControl.isAuthorizing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 11, height: 11)
                } else {
                    Image(systemName: preset == .auto ? "fan" : "fan.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tintColor)
                        .symbolEffect(.pulse, isActive: fanControl.isSyncing)
                }
                if preset != .auto {
                    Text("\(preset.rawValue)")
                        .font(.system(size: 9.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(tintColor)
                }
            }
            .padding(.horizontal, preset == .auto ? 5 : 6)
            .frame(height: 21)
            .background(
                Capsule()
                    .fill(preset == .auto ? palette.subTileFill : tintColor.opacity(palette.isDark ? 0.22 : 0.14))
            )
            .overlay(
                Capsule()
                    .strokeBorder(preset == .auto ? palette.dividerColor : tintColor.opacity(0.45), lineWidth: 0.6)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(fanControl.isAuthorizing)
        .help(helpText)
        .accessibilityLabel(L("切换风扇转速档位"))
    }

    private func batterySymbol(_ battery: BatteryDetails) -> String {
        if battery.isCharging { return "battery.100.bolt" }
        if battery.percent >= 75 { return "battery.100" }
        if battery.percent >= 50 { return "battery.75" }
        if battery.percent >= 25 { return "battery.50" }
        return "battery.25"
    }

    private func batteryCompactSubtitle(_ battery: BatteryDetails) -> String {
        if battery.isCharging {
            if let charge = battery.chargingPowerWatts, charge >= 0.2 {
                return String(format: "+%.1fW", charge)
            }
            if let input = battery.inputPowerWatts, input >= 0.2 {
                return String(format: "+%.1fW", input)
            }
            return L("正在充电")
        }
        if battery.externalConnected {
            if let watts = battery.powerWatts, watts <= -0.2 {
                return String(format: "%+.1fW", watts)
            }
            if let input = battery.inputPowerWatts, input >= 0.2 {
                return String(format: "%.1fW", input)
            }
            return battery.isFullyCharged ? L("已充满") : L("接通电源")
        }
        if let watts = battery.powerWatts, watts <= -0.2 {
            return String(format: "%+.1fW", watts)
        }
        if let sys = battery.systemPowerWatts, sys >= 0.2 {
            return String(format: "-%.1fW", sys)
        }
        return L("电池供电")
    }
}

// MARK: - Processor Tab

private struct ProcessorTabView: View {
    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var model: PerformancePopoverModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let snapshot = monitor.snapshot
        let detail = monitor.detailSnapshot
        let points = monitor.detailHistory.points
        let breakdown = detail.cpuBreakdown

        VStack(spacing: 8) {
            HStack(spacing: 8) {
                cpuCompactCard(snapshot: snapshot, detail: detail, points: points, breakdown: breakdown)
                gpuCompactCard(snapshot: snapshot, detail: detail, points: points)
            }
            .fixedSize(horizontal: false, vertical: true)

            perCoreSection(detail: detail)

            ProcessRankingCard(
                monitor: monitor,
                model: model,
                fixedMode: .cpu,
                rowCount: PerformancePopoverView.detailProcessLimit
            )
        }
    }

    private func cpuCompactCard(
        snapshot: PerformanceSnapshot,
        detail: PerformanceDetailSnapshot,
        points: [PerformanceDetailTrendPoint],
        breakdown: CPUBreakdown?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("CPU")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Text(snapshot.text(.cpu, compact: true))
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .monospacedDigit()
                    .modifier(PopoverNumericTextModifier(value: snapshot.text(.cpu, compact: true)))
            }

            AreaTrendChart(
                primary: points.map(\.cpuTotal),
                secondary: points.map(\.cpuSystem),
                maxValue: 100,
                primaryColor: .blue,
                secondaryColor: .orange,
                height: 44
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    compactStatBadge(
                        label: L("用户"),
                        value: breakdown.map { String(format: "%.0f%%", $0.user) } ?? "—",
                        color: .blue
                    )
                    Spacer(minLength: 2)
                    compactStatBadge(
                        label: L("系统"),
                        value: breakdown.map { String(format: "%.0f%%", $0.system) } ?? "—",
                        color: .orange
                    )
                }
                .help(breakdown.map {
                    "\(L("用户")) \(String(format: "%.1f%%", $0.user)) · \(L("系统")) \(String(format: "%.1f%%", $0.system)) · \(L("空闲")) \(String(format: "%.1f%%", $0.idle))"
                } ?? "")

                if let ov = detail.overview {
                    HStack(spacing: 4) {
                        Text(L("负载"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.tertiaryText)
                        Spacer(minLength: 2)
                        Text(String(format: "%.2f / %.2f / %.2f", ov.load1, ov.load5, ov.load15))
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.secondaryText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .help(L("1 / 5 / 15 分钟系统负载均值"))
                }
            }

            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(PopoverCardModifier())
    }

    private func gpuCompactCard(
        snapshot: PerformanceSnapshot,
        detail: PerformanceDetailSnapshot,
        points: [PerformanceDetailTrendPoint]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("GPU")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Text(snapshot.text(.gpu, compact: true))
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .monospacedDigit()
                    .modifier(PopoverNumericTextModifier(value: snapshot.text(.gpu, compact: true)))
            }

            if detail.gpus.isEmpty {
                Text(L("未检测到可用的 GPU 统计"))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(height: 44)
                    .frame(maxWidth: .infinity)
            } else {
                AreaTrendChart(
                    primary: points.map(\.gpu),
                    maxValue: 100,
                    primaryColor: .indigo,
                    height: 44
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                if detail.gpus.count == 1, let gpu = detail.gpus.first {
                    Text(gpu.name)
                        .font(.system(size: 10))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(gpu.name)

                    if let gpuTemp = detail.gpuTemperature ?? detail.sensors.filter({ $0.category == .gpu }).map(\.celsius).max() {
                        HStack(spacing: 4) {
                            Text(L("温度"))
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.tertiaryText)
                            Spacer(minLength: 2)
                            Text(String(format: "%.0f°C", gpuTemp))
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.secondaryText)
                                .monospacedDigit()
                        }
                    } else if gpu.usage == nil {
                        Text(L("空闲"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.tertiaryText)
                    }
                } else if detail.gpus.count > 1 {
                    ForEach(Array(detail.gpus.prefix(2))) { gpu in
                        HStack(spacing: 4) {
                            Text(gpu.name)
                                .font(.system(size: 10))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(gpu.usage.map { String(format: "%.0f%%", $0) } ?? L("空闲"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                                .monospacedDigit()
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(PopoverCardModifier())
    }

    private func compactStatBadge(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(label).font(.system(size: 10)).foregroundStyle(palette.secondaryText)
            Text(value).font(.system(size: 10, weight: .medium)).foregroundStyle(palette.primaryText).monospacedDigit()
        }
    }

    private func coreLegendBadge(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.system(size: 10)).foregroundStyle(palette.secondaryText)
            Text("\(count)").font(.system(size: 10, weight: .medium)).foregroundStyle(palette.primaryText).monospacedDigit()
        }
    }

    @ViewBuilder
    private func perCoreSection(detail: PerformanceDetailSnapshot) -> some View {
        let cores = detail.cpuCores.isEmpty ? CPUHardwareProfile.shared.placeholderCores : detail.cpuCores
        let pCores = cores.filter { $0.cluster == .performance }
        let eCores = cores.filter { $0.cluster == .efficiency }
        let isHybrid = !pCores.isEmpty && !eCores.isEmpty
        let orderedCores = isHybrid ? (pCores + eCores) : cores

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L("核心负载"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                if isHybrid {
                    coreLegendBadge(title: CoreCluster.performance.title, count: pCores.count, color: .blue)
                    coreLegendBadge(title: CoreCluster.efficiency.title, count: eCores.count, color: .teal)
                } else if !cores.isEmpty {
                    Text(L("%ld 个核心", cores.count))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                }
            }

            if cores.isEmpty {
                Text(detail.cpuCoresPending ? L("正在读取…") : L("暂不可用"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: detail.cpuCoresPending ? 46 : nil, alignment: .topLeading)
            } else {
                unifiedCoreGrid(orderedCores: orderedCores)
            }
        }
        .padding(9)
        .modifier(PopoverCardModifier())
    }

    private func unifiedCoreGrid(orderedCores: [CPUCoreUsage]) -> some View {
        var pIdx = 0
        var eIdx = 0
        var sIdx = 0
        let items: [(globalIndex: Int, clusterOrdinal: Int, core: CPUCoreUsage)] = orderedCores.enumerated().map { idx, core in
            let ordinal: Int
            switch core.cluster {
            case .performance:
                pIdx += 1
                ordinal = pIdx
            case .efficiency:
                eIdx += 1
                ordinal = eIdx
            case .standard:
                sIdx += 1
                ordinal = sIdx
            }
            return (idx, ordinal, core)
        }
        let colCount = PerformancePopoverView.coreGridColumnCount(for: items.count)
        let gridSpacing: CGFloat = colCount > 10 ? 3 : 4
        let columns = Array(repeating: GridItem(.flexible(), spacing: gridSpacing), count: colCount)

        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(items, id: \.core.id) { item in
                let color: Color = item.core.cluster == .efficiency ? .teal : .blue
                let trackTint = color.opacity(palette.isDark ? 0.17 : 0.11)
                VStack(spacing: 2) {
                    GeometryReader { geo in
                        let fraction = min(1, max(0, item.core.usage / 100))
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(trackTint)
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(color.opacity(0.90))
                                .frame(height: max(2.5, geo.size.height * fraction))
                                .animation(effectLevel == .vivid ? .easeOut(duration: 0.28) : nil, value: fraction)
                        }
                    }
                    .frame(height: 18)

                    Text("\(item.globalIndex + 1)")
                        .font(.system(size: 8.5))
                        .foregroundStyle(palette.tertiaryText)
                        .monospacedDigit()
                }
                .help("\(item.core.cluster.title) \(item.clusterOrdinal) · \(String(format: "%.0f%%", item.core.usage))")
            }
        }
    }
}

// MARK: - Memory Tab

private struct MemoryTabView: View {
    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var model: PerformancePopoverModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let detail = monitor.detailSnapshot
        let memDetails = detail.memory
        let usage = memDetails?.usage ?? monitor.snapshot.memory
        let points = monitor.detailHistory.points
        let pressure = memDetails?.pressure ?? .normal
        let pressureColor: Color = switch pressure {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }

        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    Text(L("内存占用"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(pressure.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(pressureColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(pressureColor.opacity(palette.isDark ? 0.22 : 0.14), in: Capsule())
                    Spacer()
                    Text(usage.map { String(format: "%.0f%%", $0.percent) } ?? "—")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .monospacedDigit()
                        .modifier(PopoverNumericTextModifier(value: usage?.percent ?? -1))
                }

                if let usage {
                    Text(usage.description)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                        .monospacedDigit()
                }

                AreaTrendChart(
                    primary: points.map(\.memoryPercent),
                    maxValue: 100,
                    primaryColor: .teal,
                    height: 62
                )

                if let usage, usage.total > 0 {
                    stackedMemoryBar(usage: usage)

                    VStack(spacing: 6) {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 14),
                                GridItem(.flexible(), spacing: 14),
                            ],
                            spacing: 6
                        ) {
                            memoryCell(title: L("应用内存"), bytes: usage.app, color: .blue)
                            memoryCell(title: L("联动内存"), bytes: usage.wired, color: .orange)
                            memoryCell(title: L("已压缩"), bytes: usage.compressed, color: .purple)
                            memoryCell(title: L("可回收缓存"), bytes: usage.cached, color: .teal)
                        }
                        if let memDetails {
                            let highSwap = memDetails.swapUsed >= 1_073_741_824
                            HStack {
                                Circle().fill(highSwap ? Color.orange : palette.tertiaryText).frame(width: 6, height: 6)
                                Text(L("交换空间 (Swap)"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(highSwap ? .orange : palette.secondaryText)
                                Spacer()
                                Text(swapDescription(used: memDetails.swapUsed, total: memDetails.swapTotal))
                                    .font(.system(size: 11, weight: highSwap ? .semibold : .regular))
                                    .foregroundStyle(highSwap ? .orange : palette.primaryText)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .modifier(PopoverCardModifier())

            ProcessRankingCard(
                monitor: monitor,
                model: model,
                fixedMode: .memory,
                rowCount: PerformancePopoverView.detailProcessLimit
            )
        }
    }

    private func stackedMemoryBar(usage: MemoryUsage) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let total = max(1, usage.total)
            let segments: [(Double, Color)] = [
                (usage.app, .blue),
                (usage.wired, .orange),
                (usage.compressed, .purple),
                (usage.cached, .teal.opacity(0.65)),
            ]
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.trackFill)
                HStack(spacing: 1) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                        let segWidth = max(0, w * CGFloat(min(1, seg.0 / total)))
                        if segWidth >= 1 {
                            Rectangle()
                                .fill(seg.1)
                                .frame(width: segWidth)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .animation(effectLevel == .vivid ? .easeOut(duration: 0.30) : nil, value: [usage.app, usage.wired, usage.compressed, usage.cached])
            }
        }
        .frame(height: 8)
    }

    private func memoryCell(title: String, bytes: Double, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(MemoryUsage.formatBytes(bytes))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    private func swapDescription(used: UInt64, total: UInt64) -> String {
        if used == 0 && total == 0 {
            return MemoryUsage.formatBytes(0)
        }
        return "\(MemoryUsage.formatBytes(Double(used))) / \(MemoryUsage.formatBytes(Double(total)))"
    }
}

// MARK: - Network Tab

private struct NetworkTabView: View {
    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var model: PerformancePopoverModel
    @ObservedObject var downloadController: DownloadWorkbenchController
    let onOpenDownloads: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let snapshot = monitor.snapshot
        let detail = monitor.detailSnapshot
        let points = monitor.detailHistory.points

        VStack(spacing: 10) {
            if downloadController.activeCount > 0 {
                PopoverActiveDownloadStrip(
                    activeCount: downloadController.activeCount,
                    bytesPerSec: downloadController.effectiveSpeedBytesPerSec,
                    onTap: onOpenDownloads
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    HStack(spacing: 5) {
                        Circle().fill(.cyan).frame(width: 6, height: 6)
                        Text(L("下载"))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryText)
                        Text(snapshot.network?.fullDownload ?? "—")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .monospacedDigit()
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Circle().fill(.indigo).frame(width: 6, height: 6)
                        Text(L("上传"))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryText)
                        Text(snapshot.network?.fullUpload ?? "—")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .monospacedDigit()
                    }
                }

                DualTrendChart(
                    download: points.map(\.downloadBytesPerSecond),
                    upload: points.map(\.uploadBytesPerSecond),
                    primaryColor: .cyan,
                    secondaryColor: .indigo,
                    height: 76
                )

                Text(L("实线为下载，虚线为上传"))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(10)
            .modifier(PopoverCardModifier())

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("本次会话流量"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    HStack(spacing: 12) {
                        Text("↓ \(PopoverFormat.diskBytes(Int64(detail.networkSessionDownloadBytes)))")
                        Text("↑ \(PopoverFormat.diskBytes(Int64(detail.networkSessionUploadBytes)))")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                    .monospacedDigit()
                }
                Spacer()
                Button(L("清零")) {
                    monitor.resetNetworkSessionTotals()
                    model.showNotice(L("已清零本次会话流量统计"))
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .modifier(LiquidGlassShapeModifier(shape: Capsule(), tint: palette.controlGlassTint, interactive: true))
            }
            .padding(10)
            .modifier(PopoverCardModifier())

            VStack(alignment: .leading, spacing: 8) {
                Text(L("网络接口"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)

                if detail.networkInterfaces.isEmpty {
                    Text(L("暂无活跃物理网卡"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(detail.networkInterfaces) { iface in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: iface.isWiFi ? "wifi" : "cable.connector")
                                    .font(.system(size: 11))
                                    .foregroundStyle(iface.isActive ? .cyan : palette.secondaryText)
                                Text("\(iface.displayName) (\(iface.id))")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Spacer()
                                Text("↓\(NetworkUsage.formatCompact(iface.downloadBytesPerSecond))  ↑\(NetworkUsage.formatCompact(iface.uploadBytesPerSecond))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .monospacedDigit()
                            }

                            if iface.ipv4 != nil || iface.ipv6 != nil {
                                LiquidGlassGroup(spacing: 6) {
                                    HStack(spacing: 6) {
                                        if let ipv4 = iface.ipv4 {
                                            CopyPillButton(id: "v4-\(iface.id)", text: ipv4, model: model)
                                        }
                                        if let ipv6 = iface.ipv6 {
                                            CopyPillButton(id: "v6-\(iface.id)", text: ipv6, model: model)
                                        }
                                    }
                                }
                            }
                        }
                        if iface.id != detail.networkInterfaces.last?.id {
                            Rectangle()
                                .fill(palette.dividerColor)
                                .frame(height: 0.75)
                        }
                    }
                }
            }
            .padding(10)
            .modifier(PopoverCardModifier())

            ProcessRankingCard(
                monitor: monitor,
                model: model,
                fixedMode: .network,
                rowCount: PerformancePopoverView.detailProcessLimit
            )

            if monitor.showListeningPorts {
                listeningPortsCard(ports: detail.listeningPorts)
            }
        }
    }

    private func listeningPortsCard(ports: [ListeningPortEntry]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    let action = { model.expandedListeningPorts.toggle() }
                    if effectLevel == .off {
                        action()
                    } else {
                        withAnimation(.easeOut(duration: 0.20)) {
                            action()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.expandedListeningPorts ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 10)
                        Text(L("本机监听端口"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Text(model.expandedListeningPorts ? L("%ld 个", ports.count) : L("点击展开"))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(palette.subTileFill, in: Capsule())
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if model.expandedListeningPorts {
                    Button {
                        monitor.refreshListeningPortsNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(PopoverHoverIconStyle())
                    .help(L("刷新监听端口"))
                    .accessibilityLabel(L("刷新监听端口"))
                }
            }

            if model.expandedListeningPorts {
                if ports.isEmpty {
                    Text(L("暂无本地监听端口"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.vertical, 2)
                } else {
                    VStack(spacing: 3) {
                        ForEach(ports) { entry in
                            listeningPortRow(entry)
                        }
                    }
                }
            }
        }
        .padding(10)
        .modifier(PopoverCardModifier())
    }

    private func listeningPortRow(_ entry: ListeningPortEntry) -> some View {
        let isPendingTerminate = model.pendingTerminatePortID == entry.id
        let isCopied = model.copiedTextID == "port-\(entry.id)"
        let canTerminate = canTerminatePortEntry(entry)

        return HoverReader { hovering in
            HStack(spacing: 6) {
                Text(verbatim: ":\(entry.port)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.cyan.opacity(palette.isDark ? 0.16 : 0.11), in: Capsule())

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.processName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: "\(entry.bindAddress) · PID \(entry.pid)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.tertiaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    if hovering || isCopied || isPendingTerminate {
                        Button {
                            if let url = URL(string: entry.localURLString) {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(PopoverHoverIconStyle(hoverColor: .cyan))
                        .help(L("在浏览器中打开 %@", entry.localURLString))
                        .accessibilityLabel(L("在浏览器中打开 %@", entry.localURLString))

                        Button {
                            model.markCopied("port-\(entry.id)", value: entry.localURLString)
                        } label: {
                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isCopied ? .green : palette.secondaryText)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(PopoverHoverIconStyle())
                        .help(L("复制地址"))
                        .accessibilityLabel(L("复制地址"))
                    }

                    if canTerminate {
                        if isPendingTerminate {
                            Button(L("结束")) {
                                terminatePortEntry(entry)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .modifier(LiquidGlassShapeModifier(shape: Capsule(), tint: .red.opacity(0.82), interactive: true))
                            .help(L("确认结束进程 %@", entry.processName))
                        } else if hovering {
                            Button {
                                model.armPortTerminate(for: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(PopoverHoverIconStyle(hoverColor: .red))
                            .help(L("结束进程 %@", entry.processName))
                            .accessibilityLabel(L("结束进程 %@", entry.processName))
                        }
                    }
                }
                .frame(height: 20)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? palette.rowHoverFill : Color.clear)
            )
        }
    }

    private func canTerminatePortEntry(_ entry: ListeningPortEntry) -> Bool {
        guard entry.pid > 1, entry.pid != ProcessInfo.processInfo.processIdentifier else { return false }
        if let bundleID = entry.bundleID, ProcessAggregator.protectedBundleIDs.contains(bundleID) {
            return false
        }
        return true
    }

    private func terminatePortEntry(_ entry: ListeningPortEntry) {
        model.clearPortTerminate()
        guard canTerminatePortEntry(entry) else { return }

        if let app = NSRunningApplication(processIdentifier: entry.pid) {
            if app.terminate() {
                model.showNotice(L("已请求退出 %@", entry.processName))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    monitor.refreshListeningPortsNow()
                }
                return
            }
        }

        if kill(entry.pid, SIGTERM) == 0 {
            model.showNotice(L("已结束 %@ (PID %ld)", entry.processName, Int(entry.pid)))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                monitor.refreshListeningPortsNow()
            }
        } else {
            let err = errno
            if err == ESRCH {
                model.showNotice(L("%@ 已不在运行", entry.processName))
                monitor.refreshListeningPortsNow()
            } else {
                model.showNotice(L("无权限结束 %@ (PID %ld)", entry.processName, Int(entry.pid)))
            }
        }
    }
}

// MARK: - Hardware Tab

private struct HardwareTabView: View {
    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var model: PerformancePopoverModel
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var chargingManager = ChargingManager.shared
    let onOpenBatterySettings: () -> Void
    let onOpenCleaner: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let detail = monitor.detailSnapshot

        VStack(spacing: 8) {
            thermalAndFanCard(detail: detail)
            storageCard(detail: detail)
            if let battery = detail.battery {
                batteryCard(battery: battery)
            }
            if !detail.bluetoothBatteries.isEmpty {
                bluetoothBatteryCard(devices: detail.bluetoothBatteries)
            }
        }
    }

    private func bluetoothBatteryCard(devices: [BluetoothBatteryReading]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("蓝牙外设电量"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text(L("%ld 台设备", devices.count))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondaryText)
            }

            VStack(spacing: 5) {
                ForEach(devices) { device in
                    HStack(spacing: 7) {
                        Image(systemName: device.kind.symbol)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 16)
                        Text(device.name)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 6)
                        bluetoothBatteryBadges(device)
                    }
                }
            }
        }
        .padding(9)
        .modifier(PopoverCardModifier())
    }

    @ViewBuilder
    private func bluetoothBatteryBadges(_ device: BluetoothBatteryReading) -> some View {
        if device.leftPercent != nil || device.rightPercent != nil || device.casePercent != nil {
            HStack(spacing: 6) {
                if let left = device.leftPercent {
                    Text(L("左 %ld%%", left))
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(batteryTint(left))
                }
                if let right = device.rightPercent {
                    Text(L("右 %ld%%", right))
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(batteryTint(right))
                }
                if let box = device.casePercent {
                    Text(L("盒 %ld%%", box))
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                }
            }
        } else if let percent = device.percent {
            Text("\(percent)%")
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(batteryTint(percent))
        }
    }

    private func batteryTint(_ percent: Int) -> Color {
        if percent <= 15 { return .red }
        if percent <= 30 { return .orange }
        return palette.primaryText
    }

    private func thermalAndFanCard(detail: PerformanceDetailSnapshot) -> some View {
        let grouped = Dictionary(grouping: detail.sensors, by: \.category)
        let activeCategories: [(category: ThermalSensorCategory, peak: Double)] = ThermalSensorCategory.allCases.compactMap { category in
            guard let list = grouped[category], !list.isEmpty else { return nil }
            let values: [Double]
            if category == .cpu {
                let coreValues = list.filter { !ChipTemperatureReader.isPeakOrAggregateKey($0.id) }.map(\.celsius)
                values = coreValues.isEmpty ? list.map(\.celsius) : coreValues
            } else {
                values = list.map(\.celsius)
            }
            let avg = values.reduce(0, +) / Double(values.count)
            return (category, avg)
        }

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("温度与散热"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                if activeCategories.count == 4 && !detail.sensors.isEmpty {
                    allSensorsHeaderButton(count: detail.sensors.count)
                }
                Spacer()
                if let displayTemp = monitor.snapshot.temperature
                    ?? activeCategories.first(where: { $0.category == .cpu })?.peak
                    ?? activeCategories.first?.peak {
                    Text(String(format: "%.0f°C", displayTemp))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .monospacedDigit()
                        .modifier(PopoverNumericTextModifier(value: Int(displayTemp.rounded())))
                }
            }

            if detail.sensors.isEmpty {
                Text(L("暂未读取到可用的温度传感器"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
            } else {
                if activeCategories.count <= 3 {
                    HStack(spacing: 5) {
                        ForEach(activeCategories, id: \.category) { item in
                            sensorCompactTile(category: item.category, peak: item.peak)
                        }
                        allSensorsToggleTile(title: L("全部 (%ld)", detail.sensors.count), expandWidthSpacer: false)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else if activeCategories.count == 4 {
                    HStack(spacing: 5) {
                        ForEach(activeCategories, id: \.category) { item in
                            sensorCompactTile(category: item.category, peak: item.peak)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 5) {
                        HStack(spacing: 5) {
                            ForEach(Array(activeCategories.prefix(4)), id: \.category) { item in
                                sensorCompactTile(category: item.category, peak: item.peak)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 5) {
                            ForEach(Array(activeCategories.dropFirst(4)), id: \.category) { item in
                                sensorInlineTile(category: item.category, peak: item.peak)
                            }
                            allSensorsToggleTile(title: L("全部传感器 (%ld)", detail.sensors.count), expandWidthSpacer: true)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if model.expandedSensors {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 3
                    ) {
                        ForEach(detail.sensors) { sensor in
                            HStack(spacing: 3) {
                                Text(sensor.label)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 2)
                                Text(String(format: "%.1f°C", sensor.celsius))
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.primaryText)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 0.75)

            fansSection(fans: detail.fans)
        }
        .padding(9)
        .modifier(PopoverCardModifier())
    }

    private func sensorCompactTile(category: ThermalSensorCategory, peak: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(category.title)
                .font(.system(size: 10))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(String(format: "%.0f°C", peak))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.primaryText)
                .monospacedDigit()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func sensorInlineTile(category: ThermalSensorCategory, peak: Double) -> some View {
        HStack(spacing: 4) {
            Text(category.title)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 2)
            Text(String(format: "%.0f°C", peak))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.primaryText)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func allSensorsHeaderButton(count: Int) -> some View {
        Button {
            let action = { model.expandedSensors.toggle() }
            if effectLevel == .off {
                action()
            } else {
                withAnimation(.easeOut(duration: 0.20)) {
                    action()
                }
            }
        } label: {
            HoverReader { hovering in
                HStack(spacing: 3) {
                    Image(systemName: model.expandedSensors ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(L("全部 (%ld)", count))
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(hovering || model.expandedSensors ? palette.primaryText : palette.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(hovering || model.expandedSensors ? palette.rowHoverFill : palette.subTileFill)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(palette.dividerColor, lineWidth: 0.75)
                )
                .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain)
    }

    private func allSensorsToggleTile(title: String, expandWidthSpacer: Bool) -> some View {
        Button {
            let action = { model.expandedSensors.toggle() }
            if effectLevel == .off {
                action()
            } else {
                withAnimation(.easeOut(duration: 0.20)) {
                    action()
                }
            }
        } label: {
            HoverReader { hovering in
                HStack(spacing: 3.5) {
                    Image(systemName: model.expandedSensors ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(title)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if expandWidthSpacer {
                        Spacer(minLength: 0)
                    }
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovering || model.expandedSensors ? palette.rowHoverFill : palette.subTileFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.dividerColor, lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func fansSection(fans: [FanReading]?) -> some View {
        if let fans {
            if fans.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "fan.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                    Text(L("无风扇（被动散热）"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                }
            } else if fans.count == 1, let fan = fans.first {
                HStack(spacing: 7) {
                    Image(systemName: "fan")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                    Text(L("风扇"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                    if let pct = fan.percent {
                        slimLinearBar(percent: pct, color: .blue)
                            .frame(height: 4)
                    } else {
                        Spacer(minLength: 4)
                    }
                    Text(fan.currentRPM.map { "\($0) RPM" } ?? L("暂不可用"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .monospacedDigit()
                }
            } else if fans.count <= 3 {
                HStack(spacing: 6) {
                    ForEach(fans) { fan in
                        fanTile(fan)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(fans) { fan in
                        fanTile(fan)
                    }
                }
            }
        } else {
            HStack(spacing: 5) {
                Image(systemName: "fan")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                Text(L("风扇转速暂不可用"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private func fanTile(_ fan: FanReading) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "fan")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText)
                Text(L("风扇 %ld", fan.id + 1))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(fan.currentRPM.map { "\($0) RPM" } ?? L("暂不可用"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            if let pct = fan.percent {
                slimLinearBar(percent: pct, color: .blue)
                    .frame(height: 3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func slimLinearBar(percent: Double, color: Color) -> some View {
        GeometryReader { geo in
            let fraction = min(1, max(0, percent / 100))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.trackFill)
                if fraction > 0 {
                    Capsule()
                        .fill(color.opacity(0.85))
                        .frame(width: max(3, geo.size.width * fraction))
                        .animation(effectLevel == .vivid ? .easeOut(duration: 0.28) : nil, value: fraction)
                }
            }
        }
    }

    private func storageCard(detail: PerformanceDetailSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("存储与磁盘"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let io = detail.diskIO {
                    Text("\(L("读")) \(NetworkUsage.formatCompact(io.readBytesPerSecond))  \(L("写")) \(NetworkUsage.formatCompact(io.writeBytesPerSecond))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                        .monospacedDigit()
                }
                if model.cleanerEnabled {
                    Button {
                        onOpenCleaner()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(L("去清理"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.mint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.mint.opacity(palette.isDark ? 0.16 : 0.12)))
                    }
                    .buttonStyle(.plain)
                    .help(L("打开清理与升级"))
                }
            }

            if detail.volumes.isEmpty {
                Text(L("正在读取磁盘信息…"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(detail.volumes) { volume in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Button {
                                NSWorkspace.shared.open(volume.url)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: volumeIcon(volume))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(volume.isInternal ? .blue : .orange)
                                    Text(volume.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(L("可用 %@ / %@", PopoverFormat.diskBytes(volume.availableBytes), PopoverFormat.diskBytes(volume.totalBytes)))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.secondaryText)
                                        .monospacedDigit()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if volume.isEjectable && volume.id != "/" {
                                let ejecting = model.ejectingVolumeIDs.contains(volume.id)
                                Button {
                                    ejectVolume(volume)
                                } label: {
                                    Image(systemName: "eject.fill")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(PopoverHoverIconStyle(hoverColor: .orange))
                                .disabled(ejecting)
                                .help(L("安全推出 %@", volume.name))
                                .accessibilityLabel(L("安全推出 %@", volume.name))
                            }
                        }

                        ProgressView(value: volume.usedPercent, total: 100).controlSize(.mini)
                            .progressViewStyle(.linear)
                            .tint(volume.usedPercent >= 90 ? .red : .blue)
                            .animation(effectLevel == .vivid ? .easeOut(duration: 0.30) : nil, value: volume.usedPercent)

                        if model.inspectingBlockerVolumeIDs.contains(volume.id) {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L("正在检查占用进程…"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else if let blockers = model.volumeBlockersByID[volume.id] {
                            volumeBlockersInlineCard(volume: volume, blockers: blockers)
                        }
                    }
                }
            }
        }
        .padding(10)
        .modifier(PopoverCardModifier())
    }

    private func volumeIcon(_ volume: DiskVolumeInfo) -> String {
        if volume.isNetwork { return "externaldrive.connected.to.line.below" }
        return volume.isInternal ? "internaldrive" : "externaldrive"
    }

    private func volumeBlockersInlineCard(volume: DiskVolumeInfo, blockers: [VolumeBlockerProcess]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Text(blockers.isEmpty ? L("未检测到本机用户进程占用该磁盘") : L("以下进程正在占用该磁盘："))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Button(L("重试推出")) {
                    ejectVolume(volume)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(palette.isDark ? 0.18 : 0.12), in: Capsule())

                Button {
                    model.volumeBlockersByID.removeValue(forKey: volume.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(PopoverHoverIconStyle())
                .help(L("关闭"))
            }

            ForEach(blockers) { blocker in
                let isPending = model.pendingTerminateBlockerPID == blocker.pid
                let canTerminate = canTerminateBlocker(blocker)
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(blocker.name)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            Text(verbatim: "PID \(blocker.pid)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.tertiaryText)
                                .monospacedDigit()
                        }
                        Text(blocker.samplePath)
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    Button {
                        revealBlocker(blocker)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(PopoverHoverIconStyle())
                    .help(L("在访达中显示"))
                    .accessibilityLabel(L("在访达中显示"))

                    if canTerminate {
                        if isPending {
                            Button(L("结束")) {
                                terminateBlocker(blocker, for: volume)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .frame(minHeight: 24)
                            .modifier(LiquidGlassShapeModifier(shape: Capsule(), tint: .red.opacity(0.82), interactive: true))
                            .help(L("确认结束进程 %@", blocker.name))
                        } else {
                            Button {
                                model.armBlockerTerminate(for: blocker.pid)
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(PopoverHoverIconStyle(hoverColor: .red))
                            .help(L("结束进程 %@", blocker.name))
                            .accessibilityLabel(L("结束进程 %@", blocker.name))
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(7)
        .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func canTerminateBlocker(_ blocker: VolumeBlockerProcess) -> Bool {
        guard blocker.pid > 1, blocker.pid != ProcessInfo.processInfo.processIdentifier else { return false }
        if let bundleID = blocker.bundleID, ProcessAggregator.protectedBundleIDs.contains(bundleID) {
            return false
        }
        return true
    }

    private func revealBlocker(_ blocker: VolumeBlockerProcess) {
        let targetURL = URL(fileURLWithPath: blocker.samplePath)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
            return
        }
        if let bundleID = blocker.bundleID,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        }
    }

    private func terminateBlocker(_ blocker: VolumeBlockerProcess, for volume: DiskVolumeInfo) {
        model.clearBlockerTerminate()
        guard canTerminateBlocker(blocker) else { return }

        var terminated = false
        if let app = NSRunningApplication(processIdentifier: blocker.pid) {
            terminated = app.terminate()
        }
        if !terminated {
            if kill(blocker.pid, SIGTERM) == 0 {
                terminated = true
            } else {
                let err = errno
                if err == ESRCH {
                    terminated = true
                } else {
                    model.showNotice(L("无权限结束 %@ (PID %ld)", blocker.name, Int(blocker.pid)))
                    return
                }
            }
        }
        if terminated {
            model.showNotice(L("已结束 %@ (PID %ld)", blocker.name, Int(blocker.pid)))
            let runningApps = monitor.runningAppsSnapshot()
            let volumeURL = volume.url
            let volumeID = volume.id
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
                let updated = VolumeUsageInspector.blockers(forVolumeAt: volumeURL, runningApps: runningApps)
                DispatchQueue.main.async {
                    model.volumeBlockersByID[volumeID] = updated
                }
            }
        }
    }

    private func ejectVolume(_ volume: DiskVolumeInfo) {
        model.ejectingVolumeIDs.insert(volume.id)
        model.volumeBlockersByID.removeValue(forKey: volume.id)
        let url = volume.url
        let name = volume.name
        let id = volume.id
        let runningApps = monitor.runningAppsSnapshot()
        DispatchQueue.global(qos: .userInitiated).async {
            var errorMessage: String?
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            } catch {
                errorMessage = error.localizedDescription
            }
            DispatchQueue.main.async {
                model.ejectingVolumeIDs.remove(id)
                if let errorMessage {
                    model.showNotice(L("无法推出 %@：%@", name, errorMessage))
                    model.inspectingBlockerVolumeIDs.insert(id)
                    DispatchQueue.global(qos: .userInitiated).async {
                        let blockers = VolumeUsageInspector.blockers(forVolumeAt: url, runningApps: runningApps)
                        DispatchQueue.main.async {
                            model.inspectingBlockerVolumeIDs.remove(id)
                            model.volumeBlockersByID[id] = blockers
                        }
                    }
                } else {
                    model.volumeBlockersByID.removeValue(forKey: id)
                    model.showNotice(L("已推出 %@", name))
                    monitor.refreshDisksNow()
                }
            }
        }
    }

    private func batteryCard(battery: BatteryDetails) -> some View {
        let statusText: String = {
            if battery.isCharging { return L("正在充电") }
            if battery.isFullyCharged { return L("已充满") }
            if battery.externalConnected { return L("接通电源") }
            return L("电池供电")
        }()

        let systemPowerText: String? = {
            if let sys = battery.systemPowerWatts {
                return String(format: "%.1f W", sys)
            }
            if !battery.externalConnected, let p = battery.powerWatts {
                return String(format: "%.1f W", abs(p))
            }
            return nil
        }()
        let powerInText: String? = {
            guard battery.externalConnected else { return nil }
            if let input = battery.inputPowerWatts, let adapter = battery.adapterWatts {
                return String(format: "%.1f / %ld W", input, adapter)
            }
            if let input = battery.inputPowerWatts {
                return String(format: "%.1f W", input)
            }
            if let adapter = battery.adapterWatts {
                return "\(adapter) W"
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("电池与电源"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text(statusText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondaryText)
                if battery.isLowPowerMode {
                    Text(L("低电量模式"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(palette.isDark ? 0.22 : 0.14), in: Capsule())
                }
                Spacer()
                Text("\(battery.percent)%")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .monospacedDigit()
                    .modifier(PopoverNumericTextModifier(value: battery.percent))
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                if let systemPowerText {
                    batteryInfoCell(
                        label: L("整机功耗"),
                        value: systemPowerText
                    )
                }
                if let powerInText {
                    batteryInfoCell(
                        label: L("电源输入"),
                        value: powerInText
                    )
                }
                if let charge = battery.chargingPowerWatts {
                    batteryInfoCell(
                        label: L("充电功率"),
                        value: String(format: "+%.1f W", charge)
                    )
                }
                if battery.externalConnected, let p = battery.powerWatts, p <= -0.2 {
                    batteryInfoCell(
                        label: L("电池放电"),
                        value: String(format: "%+.1f W", p)
                    )
                }
                if let minutes = battery.timeRemainingMinutes {
                    batteryInfoCell(
                        label: battery.isCharging ? L("距充满约") : L("预计可用"),
                        value: PopoverFormat.durationMinutes(minutes)
                    )
                }
                if let health = battery.healthPercent {
                    batteryInfoCell(
                        label: L("最大容量"),
                        value: String(format: "%.1f%%", health)
                    )
                }
                if let cycles = battery.cycleCount {
                    batteryInfoCell(
                        label: L("循环次数"),
                        value: L("%ld 次", cycles)
                    )
                }
                if let temp = battery.temperatureCelsius {
                    batteryInfoCell(
                        label: L("电池温度"),
                        value: String(format: "%.1f°C", temp)
                    )
                }
            }

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 0.75)

            ChargingQuickControlStrip(
                configStore: configStore,
                manager: chargingManager,
                isDark: palette.isDark,
                compactSpacing: true,
                onNotice: { model.showNotice($0) },
                onOpenChargingSettings: onOpenBatterySettings
            )
        }
        .padding(9)
        .modifier(PopoverCardModifier())
    }

    private func batteryInfoCell(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Shared Components

private struct ProcessRankingCard: View {
    static func listMinHeight(for rowCount: Int) -> CGFloat {
        let count = max(1, rowCount)
        return CGFloat(count) * 33 + CGFloat(count - 1) * 3
    }

    @ObservedObject var monitor: PerformanceMonitor
    @ObservedObject var model: PerformancePopoverModel
    let fixedMode: ProcessSortMode?
    var rowCount: Int = PerformancePopoverView.detailProcessLimit
    @Namespace private var sortNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    private var activeMode: ProcessSortMode {
        fixedMode ?? model.processSort
    }

    private var cardTitle: String {
        switch fixedMode {
        case nil: L("资源占用排行")
        case .cpu: L("CPU 占用排行")
        case .memory: L("内存占用排行")
        case .network: L("流量占用排行")
        }
    }

    var body: some View {
        let detail = monitor.detailSnapshot
        let listMinHeight = Self.listMinHeight(for: rowCount)
        let reservedMinHeight: CGFloat = fixedMode == .network ? 0 : listMinHeight

        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(cardTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if fixedMode == nil {
                    LiquidGlassGroup(spacing: 2) {
                        HStack(spacing: 2) {
                            ForEach(ProcessSortMode.allCases) { mode in
                                let selected = model.processSort == mode
                                Button {
                                    let action = { model.processSort = mode }
                                    if effectLevel == .off {
                                        action()
                                    } else {
                                        let anim: Animation = effectLevel == .vivid
                                            ? .spring(response: 0.22, dampingFraction: 0.90)
                                            : .easeOut(duration: 0.18)
                                        withAnimation(anim) {
                                            action()
                                        }
                                    }
                                } label: {
                                    HoverReader { hovering in
                                        Text(mode.title)
                                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                            .foregroundStyle(selected ? palette.selectedTabText : (hovering ? palette.primaryText : palette.unselectedTabText))
                                            .transaction { $0.animation = nil }
                                            .padding(.horizontal, 7)
                                            .frame(height: 19)
                                            .contentShape(Capsule())
                                    }
                                    .modifier(LiquidGlassTabPillModifier(
                                        selected: selected,
                                        tint: palette.selectedTabTint,
                                        id: "activeSortMode",
                                        namespace: sortNamespace
                                    ))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(2)
                    .background(
                        Capsule()
                            .fill(palette.tabTrackFill)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(palette.tabTrackBorder, lineWidth: 0.5)
                    )
                }
            }

            if activeMode == .network {
                let apps = Array(detail.appNetworkTraffic.prefix(rowCount))
                if apps.isEmpty {
                    let pending = detail.sampledAt == nil || detail.appNetworkTrafficPending
                    Text(pending ? L("正在读取…") : L("暂无活跃流量应用"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, minHeight: reservedMinHeight, alignment: .topLeading)
                } else {
                    let peakRate = max(1, apps.first?.totalBytesPerSecond ?? 1)
                    VStack(spacing: 3) {
                        ForEach(apps) { app in
                            AppNetworkTrafficRowView(app: app, maxRate: peakRate)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: reservedMinHeight, alignment: .topLeading)
                }
            } else {
                let allProcesses = activeMode == .cpu ? detail.topCPUProcesses : detail.topMemoryProcesses
                let processes = Array(allProcesses.prefix(rowCount))
                if processes.isEmpty {
                    let pending = activeMode == .cpu && (detail.sampledAt == nil || detail.processCPUPending)
                    Text(pending ? L("正在读取…") : L("暂无显著占用进程"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, minHeight: reservedMinHeight, alignment: .topLeading)
                } else {
                    VStack(spacing: 3) {
                        let peakMetric: Double = {
                            switch activeMode {
                            case .cpu: return max(1, processes.first?.cpuPercent ?? 100)
                            case .memory: return Double(max(1, processes.first?.memoryBytes ?? 1))
                            case .network: return 1
                            }
                        }()
                        ForEach(processes) { group in
                            ProcessRowView(group: group, mode: activeMode, maxMetric: peakMetric, model: model)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: reservedMinHeight, alignment: .topLeading)
                }
            }
        }
        .padding(10)
        .modifier(PopoverCardModifier())
    }
}

private struct AppNetworkTrafficRowView: View {
    let app: AppNetworkTrafficUsage
    let maxRate: Double
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let total = max(0, app.totalBytesPerSecond)
        let ratio = maxRate > 0 ? min(1, max(0, total / maxRate)) : 0
        let downloadShare = total > 0 ? min(1, max(0, app.downloadBytesPerSecond / total)) : 0
        let showDownload = app.downloadBytesPerSecond >= 1
        let showUpload = app.uploadBytesPerSecond >= 1

        HoverReader { hovering in
            VStack(spacing: 3) {
                HStack(spacing: 7) {
                    Image(nsImage: AppIconCache.shared.icon(for: app))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)

                    HStack(spacing: 4) {
                        Text(app.name)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if app.processCount > 1 {
                            Text("×\(app.processCount)")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(palette.subTileFill, in: Capsule())
                        }
                    }

                    Spacer(minLength: 4)

                    if hovering, let path = app.bundlePath ?? app.executablePath {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(PopoverHoverIconStyle())
                        .help(L("在访达中显示"))
                        .accessibilityLabel(L("在访达中显示"))
                        .transition(.opacity)
                    }

                    HStack(spacing: 6) {
                        Text("↓\(NetworkUsage.formatCompact(app.downloadBytesPerSecond))")
                            .foregroundStyle(showDownload ? AnyShapeStyle(.cyan) : AnyShapeStyle(palette.tertiaryText))
                        Text("↑\(NetworkUsage.formatCompact(app.uploadBytesPerSecond))")
                            .foregroundStyle(showUpload ? AnyShapeStyle(.indigo) : AnyShapeStyle(palette.tertiaryText))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .fixedSize()
                }
                .frame(height: 20)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.trackFill.opacity(0.55))
                        if ratio > 0 && (showDownload || showUpload) {
                            let activeWidth = max(3, geo.size.width * ratio)
                            HStack(spacing: 0) {
                                if showDownload && showUpload {
                                    Color.cyan
                                        .frame(width: activeWidth * downloadShare)
                                    Color.indigo
                                        .frame(maxWidth: .infinity)
                                } else if showDownload {
                                    Color.cyan
                                } else {
                                    Color.indigo
                                }
                            }
                            .frame(width: activeWidth)
                            .opacity(hovering ? 0.85 : 0.65)
                            .clipShape(Capsule())
                            .animation(effectLevel == .vivid ? .easeOut(duration: 0.28) : nil, value: ratio)
                        }
                    }
                }
                .frame(height: 2)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? palette.rowHoverFill : Color.clear)
            )
        }
    }
}

private struct ProcessRowView: View {
    let group: ProcessGroupUsage
    let mode: ProcessSortMode
    let maxMetric: Double
    @ObservedObject var model: PerformancePopoverModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    private var shareRatio: Double {
        let value: Double = mode == .cpu ? group.cpuPercent : Double(group.memoryBytes)
        guard maxMetric > 0 else { return 0 }
        return min(1, max(0, value / maxMetric))
    }

    var body: some View {
        HoverReader { hovering in
            let isPendingForceQuit = model.pendingForceQuitID == group.id
            VStack(spacing: 3) {
                HStack(spacing: 7) {
                    Image(nsImage: AppIconCache.shared.icon(for: group))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)

                    HStack(spacing: 4) {
                        Text(group.name)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if group.processCount > 1 {
                            Text("×\(group.processCount)")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(palette.subTileFill, in: Capsule())
                        }
                    }

                    Spacer(minLength: 4)

                    if hovering || isPendingForceQuit {
                        HStack(spacing: 3) {
                            if let path = group.bundlePath ?? group.executablePath {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12, weight: .medium))
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(PopoverHoverIconStyle())
                                .help(L("在访达中显示"))
                                .accessibilityLabel(L("在访达中显示"))
                            }

                            if group.canTerminate {
                                if isPendingForceQuit {
                                    Button(L("强退")) {
                                        terminateProcess(force: true)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .modifier(LiquidGlassShapeModifier(shape: Capsule(), tint: .red.opacity(0.82), interactive: true))
                                    .help(L("强制退出 %@", group.name))
                                } else {
                                    Button {
                                        terminateProcess(force: false)
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.system(size: 12, weight: .medium))
                                            .frame(width: 24, height: 24)
                                    }
                                    .buttonStyle(PopoverHoverIconStyle(hoverColor: .red))
                                    .help(L("退出 %@", group.name))
                                    .accessibilityLabel(L("退出 %@", group.name))
                                }
                            }
                        }
                        .transition(.opacity)
                    }

                    Text(formattedMetric)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.primaryText)
                        .frame(minWidth: 52, alignment: .trailing)
                }
                .frame(height: 20)

                GeometryReader { geo in
                    let barColor: Color = mode == .cpu ? .blue : .teal
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.trackFill.opacity(0.55))
                        if shareRatio > 0 {
                            Capsule()
                                .fill(barColor.opacity(hovering ? 0.85 : 0.62))
                                .frame(width: max(3, geo.size.width * shareRatio))
                                .animation(effectLevel == .vivid ? .easeOut(duration: 0.28) : nil, value: shareRatio)
                        }
                    }
                }
                .frame(height: 2)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? palette.rowHoverFill : Color.clear)
            )
        }
    }

    private var formattedMetric: String {
        switch mode {
        case .cpu:
            return String(format: "%.1f%%", group.cpuPercent)
        case .memory:
            return MemoryUsage.formatBytes(Double(group.memoryBytes))
        case .network:
            return ""
        }
    }

    private func terminateProcess(force: Bool) {
        guard let app = NSRunningApplication(processIdentifier: group.primaryPID) else {
            model.clearForceQuit()
            model.showNotice(L("%@ 已不在运行", group.name))
            return
        }
        if force {
            _ = app.forceTerminate()
            model.clearForceQuit()
            model.showNotice(L("已强制退出 %@", group.name))
        } else {
            _ = app.terminate()
            model.armForceQuit(for: group.id)
            model.showNotice(L("已请求退出 %@，若无响应可点“强退”", group.name))
        }
    }
}

private struct CopyPillButton: View {
    let id: String
    let text: String
    @ObservedObject var model: PerformancePopoverModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: PopoverPalette { PopoverPalette(colorScheme) }

    var body: some View {
        let copied = model.copiedTextID == id
        Button {
            model.markCopied(id, value: text)
        } label: {
            HStack(spacing: 4) {
                Text(text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(copied ? .green : palette.secondaryText)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minHeight: 24)
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12), lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(LiquidGlassShapeModifier(
            shape: Capsule(),
            tint: copied ? .green.opacity(0.28) : palette.controlGlassTint,
            interactive: true
        ))
        .help(L("点击复制"))
    }
}

private struct PopoverNumericTextModifier<V: Equatable>: ViewModifier {
    let value: V
    @Environment(\.performanceEffectLevel) private var effectLevel

    func body(content: Content) -> some View {
        let roll = effectLevel == .vivid
        content
            .contentTransition(roll ? .numericText() : .identity)
            .animation(roll ? .easeOut(duration: 0.20) : nil, value: value)
    }
}

private struct PopoverCircleButtonStyle: ButtonStyle {
    let effectLevel: PerformanceEffectLevel

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            let scale: CGFloat = switch effectLevel {
            case .off: 1.0
            case .standard: configuration.isPressed ? 0.95 : 1.0
            case .vivid: configuration.isPressed ? 0.92 : (hovering ? 1.05 : 1.0)
            }
            configuration.label
                .scaleEffect(scale)
                .animation(effectLevel == .off ? nil : .easeOut(duration: 0.16), value: hovering)
                .animation(effectLevel == .off ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        }
    }
}

private struct PopoverHeaderCircleButton: View {
    let symbol: String
    let symbolColor: Color
    let tint: Color?
    let helpText: String
    let effectLevel: PerformanceEffectLevel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .modifier(LiquidGlassShapeModifier(shape: Circle(), tint: tint, interactive: true))
        }
        .buttonStyle(PopoverCircleButtonStyle(effectLevel: effectLevel))
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

private struct PopoverHoverIconStyle: ButtonStyle {
    var hoverColor: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let palette = PopoverPalette(colorScheme)
        let isDark = colorScheme == .dark
        HoverReader { hovering in
            let backdrop: Color = {
                guard hovering else { return .clear }
                if let hoverColor {
                    return hoverColor.opacity(isDark ? 0.22 : 0.14)
                }
                return Color.primary.opacity(isDark ? 0.11 : 0.075)
            }()
            configuration.label
                .foregroundStyle(hovering ? (hoverColor ?? palette.primaryText) : palette.secondaryText)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(backdrop)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1.0) : 0.42)
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .contentShape(Rectangle())
        }
    }
}

private struct LiquidGlassGroup<Content: View>: View {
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
private func makeLiquidGlass(clear: Bool = false, tint: Color? = nil, interactive: Bool = true) -> Glass {
    var glass: Glass = clear ? .clear : .regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive()
    }
    return glass
}

private struct LiquidGlassTabPillModifier: ViewModifier {
    let selected: Bool
    let tint: Color
    let id: String
    let namespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            if selected {
                content
                    .glassEffect(makeLiquidGlass(tint: tint, interactive: effectLevel == .vivid), in: Capsule())
                    .glassEffectID(id, in: namespace)
            } else {
                content
            }
        } else {
            if selected {
                let isDark = colorScheme == .dark
                content
                    .background(
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(tint))
                            .overlay(
                                Capsule().strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(isDark ? 0.28 : 0.78),
                                            Color.white.opacity(isDark ? 0.06 : 0.16),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                            )
                            .matchedGeometryEffect(id: id, in: namespace)
                    )
            } else {
                content
            }
        }
    }
}

private struct LiquidGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var clear = false
    var tint: Color? = nil
    var interactive = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            content
                .glassEffect(makeLiquidGlass(clear: clear, tint: tint, interactive: interactive && effectLevel == .vivid), in: shape)
        } else {
            let isDark = colorScheme == .dark
            content
                .background(shape.fill(.ultraThinMaterial))
                .overlay {
                    if let tint {
                        shape.fill(tint).allowsHitTesting(false)
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.24 : 0.72),
                                Color.white.opacity(isDark ? 0.05 : 0.14),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
        }
    }
}

private struct PopoverCardModifier: ViewModifier {
    var interactive = false
    var cornerRadius: CGFloat = 14
    @StateObject private var hoverState = HoverState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.performanceEffectLevel) private var effectLevel

    private var isHovered: Bool {
        interactive && hoverState.isHovered
    }

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let fillOpacity: Double = isDark
            ? (isHovered ? 0.13 : 0.08)
            : (isHovered ? 0.68 : 0.48)
        let topRim: Double = isDark
            ? (isHovered ? 0.34 : 0.22)
            : (isHovered ? 0.90 : 0.75)
        let bottomRim: Double = isDark ? 0.05 : 0.16
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let hoverAnimation: Animation? = effectLevel == .off ? nil : .easeOut(duration: 0.14)

        let styled = content
            .background(
                shape.fill(Color.white.opacity(fillOpacity))
                    .animation(hoverAnimation, value: isHovered)
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(topRim), Color.white.opacity(bottomRim)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .animation(hoverAnimation, value: isHovered)
                .allowsHitTesting(false)
            )

        if interactive {
            styled.onHover { inside in
                if hoverState.isHovered != inside {
                    hoverState.isHovered = inside
                }
            }
        } else {
            styled
        }
    }
}

// MARK: - Charts

private struct MiniSparkline: View {
    let values: [Double?]
    let maxValue: Double
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard size.width > 2, size.height > 2 else { return }
            let count = max(2, values.count)
            let step = size.width / CGFloat(count - 1)
            let offset = values.count < 2 ? 1 : 0
            let upper = max(1, maxValue)

            var stroke = Path()
            var fill = Path()
            var segmentStarted = false
            var firstX: CGFloat = 0
            var lastX: CGFloat = 0

            for (idx, raw) in values.enumerated() {
                guard let raw, raw.isFinite else {
                    if segmentStarted {
                        fill.addLine(to: CGPoint(x: lastX, y: size.height))
                        fill.closeSubpath()
                        segmentStarted = false
                    }
                    continue
                }
                let x = CGFloat(idx + offset) * step
                let frac = CGFloat(min(1, max(0, raw / upper)))
                let y = size.height - 1.5 - (size.height - 3) * frac
                let pt = CGPoint(x: x, y: y)
                if !segmentStarted {
                    stroke.move(to: pt)
                    fill.move(to: CGPoint(x: x, y: size.height))
                    fill.addLine(to: pt)
                    firstX = x
                    segmentStarted = true
                } else {
                    stroke.addLine(to: pt)
                    fill.addLine(to: pt)
                }
                lastX = x
            }
            if segmentStarted {
                if lastX == firstX {
                    let dot = CGRect(x: lastX - 1.5, y: size.height - 3, width: 3, height: 3)
                    context.fill(Path(ellipseIn: dot), with: .color(color))
                } else {
                    fill.addLine(to: CGPoint(x: lastX, y: size.height))
                    fill.closeSubpath()
                    context.fill(fill, with: .linearGradient(
                        Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)
                    ))
                    context.stroke(stroke, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

private struct MiniDualSparkline: View {
    let primary: [Double?]
    let secondary: [Double?]
    let primaryColor: Color
    let secondaryColor: Color

    var body: some View {
        let peak = max(1024, (primary + secondary).compactMap { $0 }.filter(\.isFinite).max() ?? 0)
        ZStack {
            MiniSparkline(values: secondary, maxValue: peak, color: secondaryColor.opacity(0.7))
            MiniSparkline(values: primary, maxValue: peak, color: primaryColor)
        }
    }
}

private struct TrendSeriesSpec {
    let values: [Double?]
    let color: Color
    let dashed: Bool
    let fillArea: Bool
}

private struct TrendPlotCanvas: View {
    let series: [TrendSeriesSpec]
    let maxValue: Double
    let height: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let gridColor = PopoverPalette(colorScheme).chartGridColor
        Canvas { context, size in
            for frac in [0.25, 0.5, 0.75] {
                let y = size.height * CGFloat(frac)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(gridColor), style: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
            }
            let upper = max(1, maxValue)
            for item in series {
                drawSeries(item, upper: upper, in: &context, size: size)
            }
        }
        .frame(height: height)
    }

    private func drawSeries(_ item: TrendSeriesSpec, upper: Double, in context: inout GraphicsContext, size: CGSize) {
        let capacity = max(2, PerformanceDetailHistory.capacity)
        let padding = max(0, capacity - item.values.count)
        let step = size.width / CGFloat(capacity - 1)

        var stroke = Path()
        var fill = Path()
        var started = false
        var lastX: CGFloat = 0

        for (index, raw) in item.values.enumerated() {
            guard let raw, raw.isFinite else {
                if started {
                    fill.addLine(to: CGPoint(x: lastX, y: size.height))
                    fill.closeSubpath()
                    started = false
                }
                continue
            }
            let x = CGFloat(padding + index) * step
            let frac = CGFloat(min(1, max(0, raw / upper)))
            let y = size.height - 2 - (size.height - 4) * frac
            let pt = CGPoint(x: x, y: y)
            if !started {
                stroke.move(to: pt)
                fill.move(to: CGPoint(x: x, y: size.height))
                fill.addLine(to: pt)
                started = true
            } else {
                stroke.addLine(to: pt)
                fill.addLine(to: pt)
            }
            lastX = x
        }

        if started {
            fill.addLine(to: CGPoint(x: lastX, y: size.height))
            fill.closeSubpath()
        }

        if item.fillArea {
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [item.color.opacity(0.28), item.color.opacity(0.02)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            ))
        }
        let style = item.dashed
            ? StrokeStyle(lineWidth: 1.4, lineCap: .butt, lineJoin: .round, dash: [4, 3])
            : StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        context.stroke(stroke, with: .color(item.color), style: style)
    }
}

private struct AreaTrendChart: View {
    let primary: [Double?]
    var secondary: [Double?]? = nil
    let maxValue: Double
    let primaryColor: Color
    var secondaryColor: Color = .orange
    var height: CGFloat = 72

    var body: some View {
        var list = [TrendSeriesSpec(values: primary, color: primaryColor, dashed: false, fillArea: true)]
        if let secondary {
            list.append(TrendSeriesSpec(values: secondary, color: secondaryColor, dashed: false, fillArea: true))
        }
        return TrendPlotCanvas(series: list, maxValue: maxValue, height: height)
    }
}

private struct DualTrendChart: View {
    let download: [Double?]
    let upload: [Double?]
    let primaryColor: Color
    let secondaryColor: Color
    var height: CGFloat = 76
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = PopoverPalette(colorScheme)
        let rawMax = (download + upload).compactMap { $0 }.filter(\.isFinite).max() ?? 0
        let peak = max(1024, rawMax * 1.15)

        ZStack(alignment: .topTrailing) {
            TrendPlotCanvas(
                series: [
                    TrendSeriesSpec(values: download, color: primaryColor, dashed: false, fillArea: true),
                    TrendSeriesSpec(values: upload, color: secondaryColor, dashed: true, fillArea: false),
                ],
                maxValue: peak,
                height: height
            )

            Text(NetworkUsage.formatCompact(peak))
                .font(.system(size: 9.5))
                .foregroundStyle(palette.secondaryText)
                .monospacedDigit()
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
    }
}
