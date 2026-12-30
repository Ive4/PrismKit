// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum DownloadSidebarGroup: String, CaseIterable, Identifiable {
    case all
    case active
    case completed
    case failed

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .active: L("进行中")
        case .completed: L("已完成")
        case .failed: L("异常")
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .active: "arrow.down.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        }
    }
}

enum DownloadSourceLens: String, CaseIterable, Identifiable {
    case manual
    case localModel
    case system
    case magnet

    var id: Self { self }

    var title: String {
        switch self {
        case .manual: L("手动下载")
        case .localModel: L("本地模型")
        case .system: L("系统与组件")
        case .magnet: L("磁力 / BT")
        }
    }

    var symbol: String {
        switch self {
        case .manual: "link"
        case .localModel: "cpu"
        case .system: "sparkles"
        case .magnet: "antenna.radiowaves.left.and.right"
        }
    }

    func matches(_ task: DownloadTaskRecord) -> Bool {
        switch self {
        case .manual:
            return task.originKind == .userManual && !task.isBitTorrentLike
        case .localModel:
            return task.originKind == .localModel
        case .system:
            return task.originKind == .appUpdate || task.originKind == .archive7zz
        case .magnet:
            return task.isBitTorrentLike
        }
    }
}

enum DownloadSortOrder: String, CaseIterable, Identifiable {
    case recent
    case progress
    case size
    case name

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: L("最近添加")
        case .progress: L("进度百分比")
        case .size: L("文件大小")
        case .name: L("任务名称")
        }
    }
}

@MainActor
private final class DownloadWorkbenchUIState: ObservableObject {
    @Published var selectedGroup: DownloadSidebarGroup = .all
    @Published var selectedLens: DownloadSourceLens?
    @Published var sortOrder: DownloadSortOrder = .recent
    @Published var searchText = ""
    @Published var selectedTaskIDs: Set<UUID> = []
    @Published var activeInspectorTaskID: UUID?
    @Published var isInspectorPresented = true
    @Published var inspectorTab: DownloadInspectorTab = .overview
    @Published var isLogSheetPresented = false
    @Published var isAria2HintDismissed = false
    @Published var pendingDeleteTask: DownloadTaskRecord?
    @Published var pendingBatchDelete = false
    @Published var hoveredTaskID: UUID?
}

struct DownloadWorkbenchView: View {
    @ObservedObject var controller: DownloadWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = DownloadWorkbenchUIState()
    @StateObject private var quickAdd = DownloadQuickAddState()
    @FocusState private var searchFocused: Bool
    @FocusState private var quickURLFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private let downloadSidebarWidth: CGFloat = 220

    private var config: DownloadConfig {
        configStore.config.downloads
    }

    private var filteredTasks: [DownloadTaskRecord] {
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = controller.tasks.filter { task in
            if let lens = ui.selectedLens {
                if !lens.matches(task) { return false }
            } else {
                switch ui.selectedGroup {
                case .all:
                    break
                case .active:
                    if !task.status.isActive && task.status != .paused { return false }
                case .completed:
                    if task.status != .completed { return false }
                case .failed:
                    if task.status != .failed { return false }
                }
            }
            guard !q.isEmpty else { return true }
            return task.title.lowercased().contains(q)
                || task.sourceLabel.lowercased().contains(q)
                || task.sanitizedURL.lowercased().contains(q)
        }
        switch ui.sortOrder {
        case .recent:
            return base.sorted { $0.createdAt > $1.createdAt }
        case .progress:
            return base.sorted { $0.progressFraction > $1.progressFraction }
        case .size:
            return base.sorted { $0.totalBytes > $1.totalBytes }
        case .name:
            return base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private var pageTitle: String {
        if let lens = ui.selectedLens {
            return lens.title
        }
        return ui.selectedGroup.title
    }

    private var isAllEmptyHero: Bool {
        ui.selectedLens == nil
            && ui.selectedGroup == .all
            && ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && controller.tasks.isEmpty
    }

    private var inspectorTask: DownloadTaskRecord? {
        if let id = ui.activeInspectorTaskID,
           let matched = controller.tasks.first(where: { $0.taskID == id }) {
            return matched
        }
        return nil
    }

    private var activeDiskFailure: DownloadTaskRecord? {
        controller.tasks.first { $0.status == .failed && $0.errorCode == "insufficient_disk" }
    }

    private var detectedSOCKS5Proxy: String? {
        if case .socks5Only(let addr) = DownloadProxyDetector.detect(config: config) {
            return addr
        }
        return nil
    }

    private var showsAria2MissingBanner: Bool {
        if ui.isAria2HintDismissed { return false }
        if activeDiskFailure != nil || detectedSOCKS5Proxy != nil { return false }
        if case .nativeFallback = controller.engineState, config.enabled, controller.detectedBinary == nil {
            return true
        }
        return false
    }

    private var hasConditionalBanner: Bool {
        activeDiskFailure != nil || detectedSOCKS5Proxy != nil || showsAria2MissingBanner
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: downloadSidebarWidth)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }

                mainPane(palette: palette)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase.ignoresSafeArea())
            }

            if let toast = controller.toast {
                PrismFloatingToast(
                    message: toast.message,
                    actionTitle: toast.actionTitle,
                    action: toast.action,
                    symbol: toast.symbol,
                    tint: toast.tint,
                    lineLimit: toast.isError ? 2 : 1,
                    onDismiss: { controller.toast = nil }
                )
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 920, idealWidth: 1200, minHeight: 580, idealHeight: 740)
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .onDrop(of: [.url, .fileURL, .plainText], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $ui.isLogSheetPresented) {
            DownloadDiagnosticLogSheet(controller: controller, isPresented: $ui.isLogSheetPresented)
        }
        .confirmationDialog(
            L("删除下载任务"),
            isPresented: Binding(
                get: { ui.pendingDeleteTask != nil },
                set: { if !$0 { ui.pendingDeleteTask = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let task = ui.pendingDeleteTask {
                Button(L("移除记录")) {
                    Task {
                        await controller.deleteTask(task.taskID, mode: .recordOnly)
                        ui.selectedTaskIDs.remove(task.taskID)
                        if ui.activeInspectorTaskID == task.taskID {
                            ui.activeInspectorTaskID = controller.tasks.first?.taskID
                        }
                    }
                }
                if !task.destinationPath.isEmpty {
                    Button(L("删含文件"), role: .destructive) {
                        Task {
                            await controller.deleteTask(task.taskID, mode: .moveToTrash)
                            ui.selectedTaskIDs.remove(task.taskID)
                            if ui.activeInspectorTaskID == task.taskID {
                                ui.activeInspectorTaskID = controller.tasks.first?.taskID
                            }
                        }
                    }
                }
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            if let task = ui.pendingDeleteTask {
                Text(task.status == .completed
                     ? L("默认仅从列表移除「%@」，保留本地已完成文件。", task.title)
                     : L("可选择仅移除记录，或同时将「%@」及未完成分片移入废纸篓。", task.title))
            }
        }
        .confirmationDialog(
            L("批量移除所选任务记录？"),
            isPresented: $ui.pendingBatchDelete,
            titleVisibility: .visible
        ) {
            Button(L("移除记录"), role: .destructive) {
                let ids = Array(ui.selectedTaskIDs)
                Task {
                    for id in ids {
                        await controller.deleteTask(id, mode: .recordOnly)
                    }
                    ui.selectedTaskIDs.removeAll()
                    ui.activeInspectorTaskID = controller.tasks.first?.taskID
                }
            }
            Button(L("取消"), role: .cancel) {}
        }
        .onAppear {
            if ui.activeInspectorTaskID == nil, let first = controller.tasks.first {
                ui.activeInspectorTaskID = first.taskID
                ui.selectedTaskIDs = [first.taskID]
            }
        }
        .onChange(of: controller.tasks.map(\.taskID)) { _, ids in
            let valid = Set(ids)
            ui.selectedTaskIDs.formIntersection(valid)
            if let activeID = ui.activeInspectorTaskID, !valid.contains(activeID) {
                ui.activeInspectorTaskID = ids.first
            }
            if let hoveredID = ui.hoveredTaskID, !valid.contains(hoveredID) {
                ui.hoveredTaskID = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.selectTaskNotification)) { note in
            if let id = note.object as? UUID {
                ui.selectedTaskIDs = [id]
                ui.activeInspectorTaskID = id
                ui.isInspectorPresented = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.openNewDownloadNotification)) { note in
            let urls = (note.object as? [String]) ?? []
            if !urls.isEmpty {
                quickAdd.prefillURLs(urls, expandOptions: urls.count > 1)
            } else if let clip = controller.prefillURLFromClipboardIfAllowed() {
                quickAdd.detectedClipboardURL = clip
            }
            quickURLFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.openTorrentsNotification)) { note in
            guard let files = note.object as? [URL], !files.isEmpty else { return }
            if !config.enableMagnetBT {
                var cfg = configStore.config
                cfg.downloads.enableMagnetBT = true
                configStore.config = cfg
                controller.applyConfig(cfg.downloads)
            }
            controller.addTorrentFiles(urls: files)
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.focusSearchNotification)) { _ in
            searchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.selectGroupNotification)) { note in
            if let group = note.object as? DownloadSidebarGroup {
                ui.selectedLens = nil
                ui.selectedGroup = group
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.closeInspectorNotification)) { _ in
            if ui.isInspectorPresented {
                ui.isInspectorPresented = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.pasteURLNotification)) { _ in
            handleGlobalPaste()
        }
    }

    // MARK: - Sidebar (220pt: Status Groups + Source Lenses + Live Sparkline Pod)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            PrismBrandMark(title: L("下载中心"), subtitle: sidebarSubtitle)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("任务状态"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)

                        ForEach(DownloadSidebarGroup.allCases) { group in
                            let count = groupCount(for: group)
                            let isSelected = ui.selectedLens == nil && ui.selectedGroup == group
                            PrismSidebarRow(
                                symbol: group.symbol,
                                tint: PrismColors.textSecondary,
                                title: group.title,
                                isSelected: isSelected,
                                action: {
                                    ui.selectedLens = nil
                                    ui.selectedGroup = group
                                }
                            ) { _ in
                                HStack(spacing: 5) {
                                    if group == .active && controller.activeCount > 0 {
                                        Circle()
                                            .fill(PrismColors.statusInfoText)
                                            .frame(width: 6, height: 6)
                                    }
                                    if count > 0 {
                                        countPill(
                                            count,
                                            isSelected: isSelected,
                                            isDanger: group == .failed && controller.failedCount > 0
                                        )
                                    }
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("来源分组"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)

                        ForEach(DownloadSourceLens.allCases) { lens in
                            let count = controller.tasks.filter { lens.matches($0) }.count
                            let isSelected = ui.selectedLens == lens
                            PrismSidebarRow(
                                symbol: lens.symbol,
                                tint: PrismColors.textSecondary,
                                title: lens.title,
                                isSelected: isSelected,
                                action: {
                                    ui.selectedLens = lens
                                    ui.selectedGroup = .all
                                }
                            ) { _ in
                                if count > 0 {
                                    countPill(count, isSelected: isSelected, isDanger: false)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            Spacer(minLength: 8)

            DownloadSidebarEnginePod(
                controller: controller,
                config: config
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 1)
                .padding(.horizontal, 10)

            HStack {
                Button {
                    ui.isLogSheetPresented = true
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("查看引擎日志"))
                .accessibilityLabel(L("查看引擎日志"))

                Spacer()

                Button {
                    NSWorkspace.shared.open(config.resolvedDirectoryURL)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("下载目录"))
                .accessibilityLabel(L("下载目录"))

                Spacer()

                Button {
                    onOpenSettings(nil)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("下载工具设置…"))
                .accessibilityLabel(L("下载工具设置…"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func countPill(_ count: Int, isSelected: Bool, isDanger: Bool) -> some View {
        Text("\(count)")
            .font(PrismTypography.metadata.weight(.semibold).monospacedDigit())
            .foregroundStyle(isDanger ? PrismColors.statusDangerText : PrismColors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                Capsule().fill(
                    isDanger
                    ? PrismColors.statusDangerFill
                    : (isSelected ? PrismColors.fillSecondaryPressed : PrismColors.fillSecondary)
                )
            )
    }

    private var sidebarSubtitle: String {
        if config.speedLimitEnabled {
            return String(format: L("限速 %ld MB/s"), config.speedLimitMBps)
        }
        switch controller.engineState {
        case .aria2Running: return L("多线程加速")
        case .aria2Starting: return L("正在启动…")
        case .nativeFallback: return L("标准模式")
        case .idleStandby: return L("就绪待命")
        case .engineError: return L("服务异常")
        }
    }

    private func groupCount(for group: DownloadSidebarGroup) -> Int {
        switch group {
        case .all: controller.tasks.count
        case .active: controller.tasks.filter { $0.status.isActive || $0.status == .paused }.count
        case .completed: controller.tasks.filter { $0.status == .completed }.count
        case .failed: controller.tasks.filter { $0.status == .failed }.count
        }
    }

    // MARK: - Main Pane (Header + Inline Quick-Add Bar + Split Stage/Inspector)

    private func mainPane(palette: SettingsPalette) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: PrismSpacing.xSmall) {
                    Text(pageTitle)
                        .font(PrismTypography.pageTitle)
                        .foregroundStyle(PrismColors.textPrimary)

                    if !controller.tasks.isEmpty {
                        Text(String(format: L("%ld 项"), filteredTasks.count))
                            .font(PrismTypography.metadata.monospacedDigit())
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: PrismSpacing.xSmall)

                PrismSearchField(
                    text: $ui.searchText,
                    placeholder: L("筛选文件名、来源或链接…"),
                    shortcutHint: "⌘F",
                    focus: $searchFocused
                )
                .frame(minWidth: 160, idealWidth: 215, maxWidth: 250)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        ui.isInspectorPresented.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.prism(ui.isInspectorPresented ? .soft : .quiet, width: .square))
                .help(L("切换右侧检查器"))
                .accessibilityLabel(L("切换右侧检查器"))

                Menu {
                    if controller.activeCount > 0 {
                        Button(L("全部暂停")) {
                            Task { await controller.pauseAll() }
                        }
                    }
                    if controller.pausedCount > 0 {
                        Button(L("全部继续")) {
                            Task { await controller.resumeAll() }
                        }
                    }
                    Button(L("清已完成")) {
                        controller.clearCompleted()
                    }
                    .disabled(!controller.tasks.contains { $0.status.isTerminal })

                    Divider()

                    Menu(L("排序方式")) {
                        ForEach(DownloadSortOrder.allCases) { order in
                            Button {
                                ui.sortOrder = order
                            } label: {
                                if ui.sortOrder == order {
                                    Label(order.title, systemImage: "checkmark")
                                } else {
                                    Text(order.title)
                                }
                            }
                        }
                    }

                    Divider()

                    Button(L("下载目录")) {
                        NSWorkspace.shared.open(config.resolvedDirectoryURL)
                    }
                    Button(L("引擎日志")) {
                        ui.isLogSheetPresented = true
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(PrismColors.fillSecondary))
                        .overlay(Circle().strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("更多操作"))
                .accessibilityLabel(L("更多操作"))
            }
            .padding(.top, 18)
            .padding(.horizontal, 16)

            // Zero-Modal Inline Quick-Add Command Bar
            DownloadQuickAddBar(
                controller: controller,
                state: quickAdd,
                urlFieldFocus: $quickURLFocused,
                onOpenSettings: { onOpenSettings(nil) }
            )
            .padding(.horizontal, 16)

            PrismInspectorSplit(
                isPresented: Binding(
                    get: { ui.isInspectorPresented && inspectorTask != nil },
                    set: { if !$0 { ui.isInspectorPresented = false } }
                ),
                inspectorWidth: 304,
                inlineMinWidth: 960
            ) {
                PrismStageCard {
                    ZStack(alignment: .bottom) {
                        VStack(spacing: 0) {
                            if hasConditionalBanner {
                                conditionalBannerView
                                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                            }
                            taskContent(palette: palette)
                        }

                        if ui.selectedTaskIDs.count > 1 {
                            floatingBatchBar
                                .padding(.bottom, 12)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.16), value: ui.selectedTaskIDs.count > 1)
                }
                .padding(.trailing, (ui.isInspectorPresented && inspectorTask != nil) ? 10 : 0)
            } inspector: {
                if let task = inspectorTask {
                    DownloadTaskInspectorView(
                        task: task,
                        controller: controller,
                        activeTab: $ui.inspectorTab,
                        onClose: { ui.isInspectorPresented = false },
                        onRequestDelete: { ui.pendingDeleteTask = $0 },
                        onRefreshURL: { expired in
                            quickAdd.prefillURLs([expired.sanitizedURL], expandOptions: true)
                            quickURLFocused = true
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
    }

    @ViewBuilder
    private var conditionalBannerView: some View {
        if let diskTask = activeDiskFailure {
            bannerStrip(
                symbol: "externaldrive.badge.exclamationmark",
                tint: PrismColors.statusDangerText,
                bg: PrismColors.statusDangerFill,
                text: diskTask.errorMessage ?? L("磁盘空间不足，请清理后重试。"),
                primaryTitle: L("下载目录"),
                primaryAction: { NSWorkspace.shared.open(config.resolvedDirectoryURL) },
                secondaryTitle: nil,
                secondaryAction: nil,
                onDismiss: nil
            )
        } else if let socks = detectedSOCKS5Proxy {
            bannerStrip(
                symbol: "exclamationmark.triangle.fill",
                tint: PrismColors.statusCheckText,
                bg: PrismColors.statusCheckFill,
                text: L("检测到仅配置了 SOCKS5 代理（%@），已自动切换为标准模式下载。", socks),
                primaryTitle: L("代理"),
                primaryAction: { onOpenSettings(.downloadsProxy) },
                secondaryTitle: nil,
                secondaryAction: nil,
                onDismiss: nil
            )
        } else if showsAria2MissingBanner {
            bannerStrip(
                symbol: "bolt.circle",
                tint: PrismColors.statusInfoText,
                bg: PrismColors.statusInfoFill,
                text: L("当前使用标准单连接下载，可在设置中配置多线程加速组件。"),
                primaryTitle: L("前往设置"),
                primaryAction: { onOpenSettings(nil) },
                secondaryTitle: nil,
                secondaryAction: nil,
                onDismiss: { ui.isAria2HintDismissed = true }
            )
        }
    }

    private func bannerStrip(
        symbol: String,
        tint: Color,
        bg: Color,
        text: String,
        primaryTitle: String,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String?,
        secondaryAction: (() -> Void)?,
        onDismiss: (() -> Void)?
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(PrismTypography.callout)
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(.prism(.quiet, size: .small))
            }
            Button(primaryTitle, action: primaryAction)
                .buttonStyle(.prism(.secondary, size: .small))
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .accessibilityLabel(L("关闭"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(bg)
    }

    @ViewBuilder
    private func taskContent(palette: SettingsPalette) -> some View {
        if isAllEmptyHero {
            PrismHeroStage(
                symbol: "arrow.down.circle.fill",
                tint: .cyan,
                title: L("统一、安静的多线程下载中心"),
                subtitle: L("直接在上方快捷栏粘贴 HTTP(S) 或 Magnet 链接回车即可下载，空闲自动释放进程。"),
                highlights: [
                    PrismHeroHighlight(symbol: "bolt.fill", text: L("多线程分片提速")),
                    PrismHeroHighlight(symbol: "arrow.clockwise.circle", text: L("断点续传")),
                    PrismHeroHighlight(symbol: "doc.zipper", text: L("完成直达解压工作台")),
                ],
                primaryTitle: L("新建下载"),
                primarySymbol: "plus",
                primaryAction: { quickURLFocused = true }
            )
        } else if filteredTasks.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: ui.searchText.isEmpty ? "tray" : "magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(ui.searchText.isEmpty ? L("当前分组暂无任务") : L("没有匹配的下载任务"))
                    .font(PrismTypography.callout.weight(.medium))
                    .foregroundStyle(PrismColors.textSecondary)
                Button(ui.searchText.isEmpty ? L("全部") : L("清除筛选")) {
                    ui.selectedLens = nil
                    ui.selectedGroup = .all
                    ui.searchText = ""
                }
                .buttonStyle(.prism(.secondary, size: .small))
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredTasks.enumerated()), id: \.element.taskID) { idx, task in
                        if idx > 0 { SettingsCardDivider() }
                        taskRow(task, palette: palette)
                    }
                }
                .padding(.bottom, ui.selectedTaskIDs.count > 1 ? 58 : 4)
            }
        }
    }

    // MARK: - Bug-Fixed State-Aware Task Row (Hover Actions Beside Fixed-Width Speed)

    private func taskRow(_ task: DownloadTaskRecord, palette: SettingsPalette) -> some View {
        let isSelected = ui.selectedTaskIDs.contains(task.taskID)
        let isHovered = ui.hoveredTaskID == task.taskID
        let icon = DownloadFormatters.iconInfo(for: task)
        let sourceColors = DownloadFormatters.sourceBadgeColors(for: task.sourceLabel, scheme: colorScheme)
        let segments = task.engineKind == .aria2 ? task.sampledSegments(bucketCount: 32) : []
        let isCompletedArchive = task.status == .completed
            && !task.destinationPath.isEmpty
            && configStore.config.archive.enabled
            && DownloadFormatters.isArchiveOrDMGPath(task.destinationPath)
            && FileManager.default.fileExists(atPath: task.destinationPath)
        let alwaysShowActions = isSelected || task.status == .failed || isCompletedArchive

        return HStack(alignment: .center, spacing: 10) {
            Button {
                if ui.selectedTaskIDs.contains(task.taskID) {
                    ui.selectedTaskIDs.remove(task.taskID)
                } else {
                    ui.selectedTaskIDs.insert(task.taskID)
                    ui.activeInspectorTaskID = task.taskID
                }
            } label: {
                DownloadCheckboxGlyph(checked: isSelected)
                    .opacity((isSelected || isHovered || ui.selectedTaskIDs.count > 1) ? 1 : 0)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(isSelected || isHovered || ui.selectedTaskIDs.count > 1)
            .accessibilityLabel(task.title)

            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                .fill(PrismColors.fillSecondary)
                .frame(width: 30, height: 30)
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                )
                .overlay {
                    Image(systemName: icon.symbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(task.title)
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    PrismBadgePill(
                        text: task.sourceLabel,
                        textColor: sourceColors.fg,
                        bgTint: sourceColors.tint
                    )

                    Spacer(minLength: 6)

                    // Bug-fixed: hover action buttons ALWAYS sit beside fixed-width speed readout
                    HStack(spacing: 6) {
                        rowQuickActions(task)
                            .fixedSize()
                            .opacity((isHovered || alwaysShowActions) ? 1 : 0)
                            .allowsHitTesting(isHovered || alwaysShowActions)

                        Text(speedReadoutText(task))
                            .font(PrismTypography.numbers(11.5, weight: .semibold))
                            .foregroundStyle(task.status == .verifying ? PrismColors.statusInfoText : PrismColors.textPrimary)
                            .frame(minWidth: 68, alignment: .trailing)
                    }
                    .layoutPriority(1)
                }

                DownloadSegmentedProgressBar(
                    fraction: task.progressFraction,
                    segments: segments,
                    fillTint: rowProgressTint(task),
                    height: 4,
                    isIndeterminate: (task.status == .active && task.totalBytes == 0) || task.status == .verifying,
                    palette: palette
                )

                Text(rowMetaText(task))
                    .font(PrismTypography.metadata.monospacedDigit())
                    .foregroundStyle(task.status == .failed ? PrismColors.statusDangerText : PrismColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 68)
        .background(isSelected ? PrismColors.fillSecondary : (isHovered ? PrismColors.surfaceCardHover : Color.clear))
        .overlay(alignment: .leading) {
            if task.status == .failed {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(PrismColors.actionDestructive)
                    .frame(width: 3)
                    .padding(.vertical, 6)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            ui.hoveredTaskID = hovering ? task.taskID : (ui.hoveredTaskID == task.taskID ? nil : ui.hoveredTaskID)
        }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                if ui.selectedTaskIDs.contains(task.taskID) {
                    ui.selectedTaskIDs.remove(task.taskID)
                } else {
                    ui.selectedTaskIDs.insert(task.taskID)
                    ui.activeInspectorTaskID = task.taskID
                }
            } else {
                ui.selectedTaskIDs = [task.taskID]
                ui.activeInspectorTaskID = task.taskID
                ui.isInspectorPresented = true
            }
        }
        .onTapGesture(count: 2) {
            ui.selectedTaskIDs = [task.taskID]
            ui.activeInspectorTaskID = task.taskID
            ui.isInspectorPresented = true
        }
        .contextMenu {
            taskContextMenu(task)
        }
    }

    private func speedReadoutText(_ task: DownloadTaskRecord) -> String {
        if task.status == .active && task.bytesPerSec > 0 {
            return "\(PrismByteFormatter.format(Int64(task.bytesPerSec)))/s"
        }
        if task.status == .verifying {
            return L("校验中")
        }
        return ""
    }

    @ViewBuilder
    private func rowQuickActions(_ task: DownloadTaskRecord) -> some View {
        HStack(spacing: 3) {
            if task.status == .active || task.status == .queued {
                Button {
                    Task { await controller.pauseTask(task.taskID) }
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.prism(.secondary, size: .small, width: .square))
                .help(L("暂停"))
                .accessibilityLabel(L("暂停"))
            } else if task.status == .paused {
                Button {
                    Task { await controller.resumeTask(task.taskID) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.prism(.primary, size: .small, width: .square))
                .help(L("继续"))
                .accessibilityLabel(L("继续"))
            } else if task.status == .failed {
                Button {
                    Task { await controller.resumeTask(task.taskID) }
                } label: {
                    Label(L("重试"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.prism(.primary, size: .small))

                if task.errorCode == "signed_url_expired" {
                    Button(L("更新链接")) {
                        quickAdd.prefillURLs([task.sanitizedURL], expandOptions: true)
                        quickURLFocused = true
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            } else if task.status == .completed && !task.destinationPath.isEmpty {
                if configStore.config.archive.enabled
                    && DownloadFormatters.isArchiveOrDMGPath(task.destinationPath)
                    && FileManager.default.fileExists(atPath: task.destinationPath) {
                    Button {
                        ArchiveWindowController.shared.show(opening: [URL(fileURLWithPath: task.destinationPath)])
                    } label: {
                        Label(L("归档打开"), systemImage: "doc.zipper")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                } else {
                    Button {
                        revealInFinder(task)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.prism(.quiet, size: .small, width: .square))
                    .help(L("访达定位"))
                    .accessibilityLabel(L("访达定位"))
                }
            }

            Button {
                ui.selectedTaskIDs = [task.taskID]
                ui.activeInspectorTaskID = task.taskID
                ui.isInspectorPresented = true
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("详情"))
            .accessibilityLabel(L("详情"))

            Button {
                ui.pendingDeleteTask = task
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("删除"))
            .accessibilityLabel(L("删除"))
        }
    }

    private var floatingBatchBar: some View {
        HStack(spacing: 6) {
            Text(String(format: L("已选 %ld 项"), ui.selectedTaskIDs.count))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(PrismColors.textPrimary)
                .padding(.leading, 6)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 2)

            Button {
                let ids = Array(ui.selectedTaskIDs)
                Task {
                    for id in ids {
                        if let t = controller.tasks.first(where: { $0.taskID == id }), t.status.isActive {
                            await controller.pauseTask(id)
                        }
                    }
                }
            } label: {
                Label(L("暂停所选"), systemImage: "pause.fill")
            }
            .buttonStyle(.prism(.secondary, size: .small))

            Button {
                let ids = Array(ui.selectedTaskIDs)
                Task {
                    for id in ids {
                        if let t = controller.tasks.first(where: { $0.taskID == id }), t.status == .paused || t.status == .failed {
                            await controller.resumeTask(id)
                        }
                    }
                }
            } label: {
                Label(L("继续所选"), systemImage: "play.fill")
            }
            .buttonStyle(.prism(.secondary, size: .small))

            Button {
                ui.pendingBatchDelete = true
            } label: {
                Label(L("删除所选"), systemImage: "trash")
                    .foregroundStyle(PrismColors.statusDangerText)
            }
            .buttonStyle(.prism(.soft, size: .small))

            Button {
                ui.selectedTaskIDs.removeAll()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .accessibilityLabel(L("取消选择"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Capsule().fill(PrismColors.surfaceRaised))
        .overlay(Capsule().strokeBorder(PrismColors.borderStrong, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 5)
    }

    @ViewBuilder
    private func taskContextMenu(_ task: DownloadTaskRecord) -> some View {
        if task.status == .active || task.status == .queued {
            Button(L("暂停")) { Task { await controller.pauseTask(task.taskID) } }
        } else if task.status == .paused {
            Button(L("继续")) { Task { await controller.resumeTask(task.taskID) } }
        } else if task.status == .failed {
            Button(L("重试")) { Task { await controller.resumeTask(task.taskID) } }
        }
        Button(L("详情")) {
            ui.selectedTaskIDs = [task.taskID]
            ui.activeInspectorTaskID = task.taskID
            ui.isInspectorPresented = true
        }
        if task.status == .completed && !task.destinationPath.isEmpty && FileManager.default.fileExists(atPath: task.destinationPath) {
            Button(L("打开文件")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: task.destinationPath))
            }
            if configStore.config.archive.enabled && DownloadFormatters.isArchiveOrDMGPath(task.destinationPath) {
                Button(L("在归档工作台打开")) {
                    ArchiveWindowController.shared.show(opening: [URL(fileURLWithPath: task.destinationPath)])
                }
            }
        }
        if !task.destinationPath.isEmpty {
            Button(L("访达定位")) { revealInFinder(task) }
        }
        if !task.sanitizedURL.isEmpty {
            Button(L("复制链接")) {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(DownloadRedactor.sanitizeURLString(task.sanitizedURL), forType: .string)
                controller.showToast(L("已复制链接"), symbol: "doc.on.doc", tint: .green)
            }
        }
        if task.originKind == .userManual && (task.status == .completed || task.status == .failed) {
            Button(L("重新下载")) {
                Task { await controller.redownloadTask(task.taskID) }
            }
        }
        Divider()
        Button(L("删除"), role: .destructive) { ui.pendingDeleteTask = task }
    }

    private func rowProgressTint(_ task: DownloadTaskRecord) -> Color {
        switch task.status {
        case .completed: PrismColors.statusSafeText
        case .paused: PrismColors.fillSecondaryPressed
        case .failed: PrismColors.actionDestructive
        case .cancelled: PrismColors.fillSecondaryPressed
        default: PrismColors.actionPrimary
        }
    }

    private func rowMetaText(_ task: DownloadTaskRecord) -> String {
        let pct = String(format: "%.1f%%", task.progressFraction * 100.0)
        let sizeText = task.totalBytes > 0
            ? "\(PrismByteFormatter.format(task.completedBytes)) / \(PrismByteFormatter.format(task.totalBytes))"
            : PrismByteFormatter.format(task.completedBytes)
        switch task.status {
        case .queued:
            return L("排队中")
        case .active:
            var parts = [sizeText, pct]
            if task.childFileCount > 1 {
                parts.append(L("%ld/%ld 文件", task.completedFileCount, task.childFileCount))
            }
            if let eta = task.etaSeconds, eta > 0 {
                parts.append(DownloadFormatters.etaText(eta))
            }
            if task.connections > 0 {
                parts.append(L("%ld 连接", task.connections))
            }
            return parts.joined(separator: " · ")
        case .paused:
            return "\(sizeText) · \(pct) · \(L("已暂停（断点已保留）"))"
        case .verifying:
            return "\(sizeText) · \(L("正在校验 SHA-256…"))"
        case .completed:
            let rel = DownloadFormatters.relativeTimeText(task.updatedAt)
            var parts = [PrismByteFormatter.format(max(task.totalBytes, task.completedBytes))]
            if task.childFileCount > 1 {
                parts.append(L("%ld/%ld 文件", task.completedFileCount, task.childFileCount))
            }
            if task.verifiedSHA256 != nil {
                parts.append(L("SHA-256 已校验"))
            }
            parts.append(rel)
            return parts.joined(separator: " · ")
        case .failed:
            return "\(L("下载失败")) · \(task.errorMessage ?? L("请查看诊断详情"))"
        case .cancelled:
            return L("已取消")
        }
    }

    // MARK: - Actions & Paste/Drop Intake

    private func revealInFinder(_ task: DownloadTaskRecord) {
        let url = URL(fileURLWithPath: task.destinationPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func handleGlobalPaste() {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return }
        let parsed = DownloadWorkbenchController.parseSupportedInputs(from: raw, allowMagnet: true)
        let combined = (parsed.httpURLs + parsed.magnetURLs).map(\.absoluteString)
        guard !combined.isEmpty else { return }
        if combined.count == 1, let single = parsed.httpURLs.first {
            quickAdd.prefillURLs([single.absoluteString], expandOptions: false)
            quickURLFocused = true
            controller.showToast(
                L("已粘贴链接，立即开始下载？"),
                symbol: "link",
                tint: .cyan,
                actionTitle: L("下载"),
                action: {
                    controller.addManualDownloads(urls: [single])
                    quickAdd.resetAfterSubmit()
                }
            )
        } else {
            quickAdd.prefillURLs(combined, expandOptions: true)
            quickURLFocused = true
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    let ext = url.pathExtension.lowercased()
                    if ext == "torrent" {
                        Task { @MainActor in
                            if !self.configStore.config.downloads.enableMagnetBT {
                                var cfg = self.configStore.config
                                cfg.downloads.enableMagnetBT = true
                                self.configStore.config = cfg
                                self.controller.applyConfig(cfg.downloads)
                            }
                            self.controller.addTorrentFiles(urls: [url])
                        }
                    } else if ext == "txt",
                              let text = try? String(contentsOf: url, encoding: .utf8) {
                        Task { @MainActor in
                            let parsed = DownloadWorkbenchController.parseSupportedInputs(from: text, allowMagnet: true)
                            let urls = (parsed.httpURLs + parsed.magnetURLs).map(\.absoluteString)
                            guard !urls.isEmpty else { return }
                            self.quickAdd.prefillURLs(urls, expandOptions: true)
                            self.quickURLFocused = true
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url else { return }
                    let s = url.scheme?.lowercased() ?? ""
                    guard s == "http" || s == "https" || s == "magnet" else { return }
                    Task { @MainActor in
                        self.quickAdd.prefillURLs([url.absoluteString], expandOptions: false)
                        self.quickURLFocused = true
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text: String? = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    guard let text else { return }
                    Task { @MainActor in
                        let parsed = DownloadWorkbenchController.parseSupportedInputs(from: text, allowMagnet: true)
                        let urls = (parsed.httpURLs + parsed.magnetURLs).map(\.absoluteString)
                        guard !urls.isEmpty else { return }
                        self.quickAdd.prefillURLs(urls, expandOptions: urls.count > 1)
                        self.quickURLFocused = true
                    }
                }
            }
        }
        return matched
    }
}

// MARK: - Checkbox Glyph

private struct DownloadCheckboxGlyph: View {
    let checked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            shape
                .fill(checked ? PrismColors.actionPrimary : PrismColors.surfaceCard)
                .frame(width: 15, height: 15)
            shape
                .strokeBorder(checked ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1)
                .frame(width: 15, height: 15)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(PrismColors.onActionPrimary)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Live Bandwidth Sparkline

private struct DownloadBandwidthSparkline: View {
    let values: [Double]
    let limitMBps: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let samples = values.count >= 2 ? values : [0, 0]
            let maxV = max(10.0, samples.max() ?? 0, limitMBps > 0 ? limitMBps * 1.15 : 0)

            let points: [CGPoint] = samples.enumerated().map { idx, val in
                let x = CGFloat(idx) / CGFloat(max(1, samples.count - 1)) * w
                let norm = CGFloat(min(1.0, max(0.0, val / maxV)))
                let y = h - 3 - norm * (h - 6)
                return CGPoint(x: x, y: y)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(PrismColors.surfaceCard)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)

                Path { path in
                    guard let first = points.first, let last = points.last else { return }
                    path.move(to: CGPoint(x: first.x, y: h))
                    for pt in points { path.addLine(to: pt) }
                    path.addLine(to: CGPoint(x: last.x, y: h))
                    path.closeSubpath()
                }
                .fill(PrismColors.Chart.sky.opacity(0.22))

                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for pt in points.dropFirst() { path.addLine(to: pt) }
                }
                .stroke(PrismColors.Chart.sky, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .frame(height: 30)
    }
}

// MARK: - Sidebar Engine Status Pod (Sparkline + Interactive Speed Limit Menu)

private struct DownloadSidebarEnginePod: View {
    @ObservedObject var controller: DownloadWorkbenchController
    let config: DownloadConfig

    private var statusDisplay: (dot: Color, text: String, spinning: Bool) {
        switch controller.engineState {
        case .aria2Running: (PrismColors.statusSafeText, L("多线程加速"), false)
        case .aria2Starting: (PrismColors.statusInfoText, L("正在启动…"), true)
        case .nativeFallback: (PrismColors.statusCheckText, L("标准模式"), false)
        case .idleStandby: (PrismColors.textTertiary, L("空闲待命"), false)
        case .engineError: (PrismColors.statusDangerText, L("服务异常"), false)
        }
    }

    private var diagnosticTooltip: String {
        DownloadRedactor.redact("\(L("代理")): \(controller.proxyDiagnosticDescription())")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        let st = statusDisplay
        let speed = controller.effectiveSpeedBytesPerSec
        let active = controller.activeCount
        let paused = controller.pausedCount
        let conns = controller.effectiveActiveConnections

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if st.spinning {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(st.dot).frame(width: 6.5, height: 6.5)
                }
                Text(st.text)
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(L("%ld 活跃 · %ld 连接", active, conns))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
            }

            Text(active > 0 ? "↓ \(PrismByteFormatter.format(Int64(max(0, speed))))/s" : L("无活跃下载"))
                .font(PrismTypography.numbers(13.5, weight: .bold))
                .foregroundStyle(active > 0 ? PrismColors.textPrimary : PrismColors.textSecondary)

            DownloadBandwidthSparkline(
                values: controller.speedHistory,
                limitMBps: config.speedLimitEnabled ? Double(config.speedLimitMBps) : 0
            )

            HStack(spacing: 4) {
                Menu {
                    Button {
                        controller.setSpeedLimit(enabled: false)
                    } label: {
                        if !config.speedLimitEnabled {
                            Label(L("不限速"), systemImage: "checkmark")
                        } else {
                            Text(L("不限速"))
                        }
                    }
                    Divider()
                    ForEach([2, 5, 10, 20, 50], id: \.self) { mbps in
                        Button {
                            controller.setSpeedLimit(enabled: true, mbps: mbps)
                        } label: {
                            if config.speedLimitEnabled && config.speedLimitMBps == mbps {
                                Label("\(mbps) MB/s", systemImage: "checkmark")
                            } else {
                                Text("\(mbps) MB/s")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "speedometer")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(config.speedLimitEnabled ? "\(config.speedLimitMBps) MB/s" : L("限速"))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundStyle(config.speedLimitEnabled ? PrismColors.onActionPrimary : PrismColors.textPrimary)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(Capsule().fill(config.speedLimitEnabled ? PrismColors.actionPrimary : PrismColors.surfaceCard))
                    .overlay(
                        Capsule().strokeBorder(config.speedLimitEnabled ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 0.75)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Spacer(minLength: 2)

                if active > 0 {
                    Button {
                        Task { await controller.pauseAll() }
                    } label: {
                        Text(L("暂停全部"))
                            .lineLimit(1)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                } else if paused > 0 {
                    Button {
                        Task { await controller.resumeAll() }
                    } label: {
                        Text(L("继续全部"))
                            .lineLimit(1)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .help(diagnosticTooltip)
    }
}
