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
        case .active: L("下载中")
        case .completed: L("已完成")
        case .failed: L("已失败")
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full.fill"
        case .active: "arrow.down.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .all: .cyan
        case .active: .blue
        case .completed: .green
        case .failed: .red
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
    @Published var sortOrder: DownloadSortOrder = .recent
    @Published var searchText = ""
    @Published var selectedTaskID: UUID?
    @Published var isInspectorPresented = false
    @Published var isNewDownloadPresented = false
    @Published var newDownloadInitialURLs: [String] = []
    @Published var isLogSheetPresented = false
    @Published var isAria2HintDismissed = false
    @Published var pendingDeleteTask: DownloadTaskRecord?
}

struct DownloadWorkbenchView: View {
    @ObservedObject var controller: DownloadWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = DownloadWorkbenchUIState()
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var config: DownloadConfig {
        configStore.config.downloads
    }

    private var filteredTasks: [DownloadTaskRecord] {
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = controller.tasks.filter { task in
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

    private var isAllEmptyHero: Bool {
        ui.selectedGroup == .all && ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && controller.tasks.isEmpty
    }

    private var selectedTask: DownloadTaskRecord? {
        guard let id = ui.selectedTaskID else { return nil }
        return controller.tasks.first { $0.taskID == id }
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

    private var hasConditionalBanner: Bool {
        activeDiskFailure != nil || detectedSOCKS5Proxy != nil || showsAria2MissingBanner
    }

    private var showsAria2MissingBanner: Bool {
        if ui.isAria2HintDismissed { return false }
        if activeDiskFailure != nil || detectedSOCKS5Proxy != nil { return false }
        if case .nativeFallback = controller.engineState, config.enabled, controller.detectedBinary == nil {
            return true
        }
        return false
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sidebar(palette: palette)
                    .frame(width: PrismLayout.sidebarWidth)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }

                mainPane(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .frame(minWidth: 880, idealWidth: 1040, minHeight: 560, idealHeight: 660)
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .onDrop(of: [.url, .fileURL, .plainText], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $ui.isNewDownloadPresented, onDismiss: { ui.newDownloadInitialURLs = [] }) {
            NewDownloadSheet(
                controller: controller,
                isPresented: $ui.isNewDownloadPresented,
                initialURLs: ui.newDownloadInitialURLs
            )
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
                        if ui.selectedTaskID == task.taskID {
                            ui.selectedTaskID = nil
                            ui.isInspectorPresented = false
                        }
                    }
                }
                if !task.destinationPath.isEmpty {
                    Button(L("删含文件"), role: .destructive) {
                        Task {
                            await controller.deleteTask(task.taskID, mode: .moveToTrash)
                            if ui.selectedTaskID == task.taskID {
                                ui.selectedTaskID = nil
                                ui.isInspectorPresented = false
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
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.selectTaskNotification)) { note in
            if let id = note.object as? UUID {
                ui.selectedTaskID = id
                ui.isInspectorPresented = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.openNewDownloadNotification)) { note in
            let urls = (note.object as? [String]) ?? []
            ui.newDownloadInitialURLs = urls
            ui.isNewDownloadPresented = true
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.openTorrentsNotification)) { note in
            guard let files = note.object as? [URL], !files.isEmpty else { return }
            if config.enableMagnetBT {
                controller.addTorrentFiles(urls: files)
            } else {
                var cfg = configStore.config
                cfg.downloads.enableMagnetBT = true
                configStore.config = cfg
                controller.applyConfig(cfg.downloads)
                controller.addTorrentFiles(urls: files)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.focusSearchNotification)) { _ in
            searchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadWorkbenchWindowController.selectGroupNotification)) { note in
            if let group = note.object as? DownloadSidebarGroup {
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

    // MARK: - Sidebar (232pt)

    private func sidebar(palette: SettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            PrismBrandMark(title: L("下载中心"), subtitle: sidebarSubtitle)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("任务分组"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                    ForEach(DownloadSidebarGroup.allCases) { group in
                        PrismSidebarRow(
                            symbol: group.symbol,
                            tint: group.tint,
                            title: group.title,
                            isSelected: ui.selectedGroup == group,
                            action: { ui.selectedGroup = group }
                        ) { _ in
                            HStack(spacing: 5) {
                                if group == .active && controller.activeCount > 0 {
                                    Circle()
                                        .fill(PrismColors.statusInfoText)
                                        .frame(width: 6, height: 6)
                                } else if group == .failed && controller.failedCount > 0 {
                                    Circle()
                                        .fill(PrismColors.statusDangerText)
                                        .frame(width: 6, height: 6)
                                }
                                let count = groupCount(for: group)
                                if count > 0 {
                                    Text("\(count)")
                                        .font(PrismTypography.metadata.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(PrismColors.textSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(
                                            Capsule().fill(
                                                ui.selectedGroup == group
                                                ? PrismColors.fillSecondaryPressed
                                                : PrismColors.fillSecondary
                                            )
                                        )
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
                config: config,
                palette: palette
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 1)
                .padding(.horizontal, 12)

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
                    onOpenSettings(nil)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("下载工具设置…"))
                .accessibilityLabel(L("下载工具设置…"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var sidebarSubtitle: String {
        switch controller.engineState {
        case .aria2Running(let ver): "aria2 \(ver)"
        case .aria2Starting: L("正在启动…")
        case .nativeFallback: L("原生回退模式")
        case .idleStandby(let ver): ver.map { "aria2 \($0)" } ?? L("aria2 已就绪")
        case .engineError: L("引擎异常")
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

    // MARK: - Main Pane (Purge Borderless Header + Flat Stage Card)

    private func mainPane(palette: SettingsPalette) -> some View {
        VStack(spacing: PrismSpacing.small) {
            HStack(spacing: PrismSpacing.xSmall) {
                HStack(alignment: .firstTextBaseline, spacing: PrismSpacing.xSmall) {
                    Text(ui.selectedGroup.title)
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
                .frame(minWidth: 180, idealWidth: 230, maxWidth: 260)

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

                Button {
                    ui.newDownloadInitialURLs = []
                    ui.isNewDownloadPresented = true
                } label: {
                    Label(L("新建下载"), systemImage: "plus")
                }
                .buttonStyle(.prism(isAllEmptyHero ? .secondary : .primary))
            }
            .padding(.top, 20)
            .padding(.horizontal, PrismLayout.canvasPadding)

            PrismStageCard {
                VStack(spacing: 0) {
                    if hasConditionalBanner {
                        conditionalBannerView(palette: palette)
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }

                    PrismInspectorSplit(
                        isPresented: Binding(
                            get: { ui.isInspectorPresented && selectedTask != nil },
                            set: { if !$0 { ui.isInspectorPresented = false } }
                        )
                    ) {
                        taskContent(palette: palette)
                    } inspector: {
                        if let task = selectedTask {
                            DownloadTaskInspectorView(
                                task: task,
                                controller: controller,
                                onClose: { ui.isInspectorPresented = false },
                                onRequestDelete: { ui.pendingDeleteTask = $0 }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func conditionalBannerView(palette: SettingsPalette) -> some View {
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
                text: L("检测到仅配置了 SOCKS5 代理（%@），aria2c 暂不支持，已自动回退原生下载。", socks),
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
                text: L("当前使用原生单连接下载；安装 aria2 可开启多线程分片提速。"),
                primaryTitle: L("复制命令"),
                primaryAction: {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("brew install aria2", forType: .string)
                    controller.showToast(L("已复制命令，请在终端粘贴执行"), symbol: "checkmark.circle.fill", tint: .green)
                },
                secondaryTitle: L("选路径"),
                secondaryAction: { chooseAria2Binary() },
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
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(bg)
    }

    @ViewBuilder
    private func taskContent(palette: SettingsPalette) -> some View {
        if isAllEmptyHero {
            PrismHeroStage(
                symbol: "arrow.down.circle.fill",
                tint: .cyan,
                title: L("轻量级共享下载中心"),
                subtitle: L("统一加速应用更新与日常直链下载，空闲自动释放进程。"),
                highlights: [
                    PrismHeroHighlight(symbol: "bolt.fill", text: L("多线程分片提速")),
                    PrismHeroHighlight(symbol: "arrow.clockwise.circle", text: L("断点续传")),
                    PrismHeroHighlight(symbol: "arrow.triangle.2.circlepath", text: L("应用更新共用")),
                ],
                primaryTitle: L("新建下载"),
                primarySymbol: "plus",
                primaryAction: {
                    ui.newDownloadInitialURLs = []
                    ui.isNewDownloadPresented = true
                }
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
                    if ui.searchText.isEmpty {
                        ui.selectedGroup = .all
                    } else {
                        ui.searchText = ""
                    }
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
            }
        }
    }

    // MARK: - Task Row (De-noised + Inline LLM 3-Stage Micro-Pipeline)

    private func taskRow(_ task: DownloadTaskRecord, palette: SettingsPalette) -> some View {
        let isSelected = ui.selectedTaskID == task.taskID
        let icon = DownloadFormatters.iconInfo(for: task)
        let sourceColors = DownloadFormatters.sourceBadgeColors(for: task.sourceLabel, scheme: colorScheme)
        let segments = task.engineKind == .aria2 ? task.sampledSegments(bucketCount: 32) : []
        let showAlwaysActions = isSelected || task.status == .failed

        return HoverReader { hovering in
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 30, height: 30)
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    )
                    .overlay {
                        Image(systemName: icon.symbol)
                            .font(.system(size: 14, weight: .medium))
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

                        // De-noised rule: show channel badge ONLY on fallback.
                        if task.engineKind == .nativeURLSession {
                            PrismBadgePill(
                                text: L("原生通道"),
                                textColor: PrismColors.statusCheckText,
                                bgTint: PrismColors.statusCheckText
                            )
                        }

                        Spacer(minLength: 6)

                        if task.status == .active && task.bytesPerSec > 0 {
                            Text("\(PrismByteFormatter.format(Int64(task.bytesPerSec)))/s")
                                .font(PrismTypography.numbers(12, weight: .semibold))
                                .foregroundStyle(PrismColors.textPrimary)
                        } else if hovering || showAlwaysActions {
                            rowQuickActions(task)
                        }
                    }

                    DownloadSegmentedProgressBar(
                        fraction: task.progressFraction,
                        segments: segments,
                        fillTint: rowProgressTint(task),
                        height: 4,
                        isIndeterminate: (task.status == .active && task.totalBytes == 0) || task.status == .verifying,
                        palette: palette
                    )

                    HStack(spacing: 8) {
                        Text(rowMetaText(task))
                            .font(PrismTypography.metadata.monospacedDigit())
                            .foregroundStyle(task.status == .failed ? PrismColors.statusDangerText : PrismColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 70)
            .background(
                (isSelected || hovering) ? PrismColors.surfaceCardHover : Color.clear
            )
            .contentShape(Rectangle())
            .onTapGesture {
                ui.selectedTaskID = task.taskID
            }
            .onTapGesture(count: 2) {
                ui.selectedTaskID = task.taskID
                ui.isInspectorPresented = true
            }
            .contextMenu {
                taskContextMenu(task)
            }
        }
    }

    @ViewBuilder
    private func rowQuickActions(_ task: DownloadTaskRecord) -> some View {
        HStack(spacing: 4) {
            if task.status == .active || task.status == .queued {
                Button {
                    Task { await controller.pauseTask(task.taskID) }
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("暂停"))
                .accessibilityLabel(L("暂停"))
            } else if task.status == .paused {
                Button {
                    Task { await controller.resumeTask(task.taskID) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("继续"))
                .accessibilityLabel(L("继续"))
            } else if task.status == .failed {
                Button {
                    Task { await controller.resumeTask(task.taskID) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("重试"))
                .accessibilityLabel(L("重试"))
            } else if task.status == .completed {
                if !task.destinationPath.isEmpty {
                    Button {
                        revealInFinder(task)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.prism(.quiet, size: .small, width: .square))
                    .help(L("访达定位"))
                    .accessibilityLabel(L("访达定位"))
                }
            }

            Button {
                ui.selectedTaskID = task.taskID
                ui.isInspectorPresented = true
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("详情"))
            .accessibilityLabel(L("详情"))

            Button {
                ui.pendingDeleteTask = task
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("删除"))
            .accessibilityLabel(L("删除"))
        }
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
            ui.selectedTaskID = task.taskID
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

    // MARK: - Actions & Paste/Drop Zero-Friction Intake

    private func revealInFinder(_ task: DownloadTaskRecord) {
        let url = URL(fileURLWithPath: task.destinationPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func chooseAria2Binary() {
        let panel = NSOpenPanel()
        panel.title = L("选择 aria2c 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            var cfg = configStore.config
            cfg.downloads.customAria2Path = url.path
            configStore.config = cfg
            controller.applyConfig(cfg.downloads)
            controller.refreshEngineStatus()
        }
    }

    private func handleGlobalPaste() {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return }
        let allowMagnet = config.enableMagnetBT
        let parsed = DownloadWorkbenchController.parseSupportedInputs(from: raw, allowMagnet: allowMagnet)
        let combined = parsed.httpURLs + parsed.magnetURLs
        if combined.isEmpty {
            let withMagnet = DownloadWorkbenchController.parseSupportedInputs(from: raw, allowMagnet: true)
            if !withMagnet.magnetURLs.isEmpty {
                ui.newDownloadInitialURLs = withMagnet.magnetURLs.map(\.absoluteString)
                ui.isNewDownloadPresented = true
            }
            return
        }
        if combined.count == 1, let single = combined.first {
            controller.showToast(
                L("已粘贴链接，立即开始下载？"),
                symbol: "link",
                tint: .cyan,
                actionTitle: L("下载"),
                action: {
                    controller.addManualDownloads(urls: [single])
                }
            )
        } else {
            ui.newDownloadInitialURLs = combined.map(\.absoluteString)
            ui.isNewDownloadPresented = true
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
                            if !self.config.enableMagnetBT {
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
                            self.ui.newDownloadInitialURLs = urls
                            self.ui.isNewDownloadPresented = true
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
                        self.ui.newDownloadInitialURLs = [url.absoluteString]
                        self.ui.isNewDownloadPresented = true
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
                        self.ui.newDownloadInitialURLs = urls
                        self.ui.isNewDownloadPresented = true
                    }
                }
            }
        }
        return matched
    }
}

// MARK: - Sidebar Engine Status Pod

private struct DownloadSidebarEnginePod: View {
    @ObservedObject var controller: DownloadWorkbenchController
    let config: DownloadConfig
    let palette: SettingsPalette

    private var statusDisplay: (dot: Color, text: String, spinning: Bool) {
        switch controller.engineState {
        case .aria2Running: (PrismColors.statusSafeText, L("aria2 运行中"), false)
        case .aria2Starting: (PrismColors.statusInfoText, L("正在启动 aria2…"), true)
        case .nativeFallback: (PrismColors.statusCheckText, L("原生回退模式"), false)
        case .idleStandby: (PrismColors.textTertiary, L("空闲待命"), false)
        case .engineError: (PrismColors.statusDangerText, L("引擎异常"), false)
        }
    }

    private var diagnosticTooltip: String {
        var lines: [String] = []
        if let bin = controller.detectedBinary {
            lines.append("aria2c v\(bin.version) · \(bin.path)")
        } else {
            lines.append("aria2c: not installed")
        }
        if let ep = controller.engine.sidecar.currentEndpoint {
            lines.append("RPC: 127.0.0.1:\(ep.port) · PID \(ep.pid)")
        }
        lines.append("\(L("代理")): \(controller.proxyDiagnosticDescription())")
        return DownloadRedactor.redact(lines.joined(separator: "\n"))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        let st = statusDisplay
        let speed = controller.effectiveSpeedBytesPerSec
        let active = controller.activeCount
        let paused = controller.pausedCount
        let conns = controller.effectiveActiveConnections

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if st.spinning {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(st.dot).frame(width: 7, height: 7)
                }
                Text(st.text)
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
            }

            Text(active > 0 ? "↓ \(PrismByteFormatter.format(Int64(max(0, speed))))/s" : L("无活跃下载"))
                .font(PrismTypography.numbers(13, weight: .semibold))
                .foregroundStyle(active > 0 ? PrismColors.textPrimary : PrismColors.textSecondary)

            Text(L("%ld 活跃 · %ld 连接", active, conns))
                .font(PrismTypography.metadata.monospacedDigit())
                .foregroundStyle(PrismColors.textTertiary)

            HStack(spacing: 4) {
                Button {
                    controller.toggleSpeedLimit()
                } label: {
                    Label(
                        config.speedLimitEnabled ? "\(config.speedLimitMBps) MB/s" : L("限速"),
                        systemImage: "speedometer"
                    )
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                }
                .buttonStyle(.prism(config.speedLimitEnabled ? .primary : .secondary, size: .small))
                .help(config.speedLimitEnabled ? L("限速 %ld MB/s", config.speedLimitMBps) : L("限速"))
                .contextMenu {
                    Button(L("不限速")) {
                        controller.setSpeedLimit(enabled: false)
                    }
                    Divider()
                    ForEach([2, 5, 10, 20, 50], id: \.self) { mbps in
                        Button("\(mbps) MB/s") {
                            controller.setSpeedLimit(enabled: true, mbps: mbps)
                        }
                    }
                }

                Spacer(minLength: 2)

                if active > 0 {
                    Button {
                        Task { await controller.pauseAll() }
                    } label: {
                        Text(L("暂停全部"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                } else if paused > 0 {
                    Button {
                        Task { await controller.resumeAll() }
                    } label: {
                        Text(L("继续全部"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .help(diagnosticTooltip)
    }
}
