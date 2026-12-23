// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum DownloadSidebarGroup: String, CaseIterable, Identifiable {
    case all
    case active
    case modelsAndSystem
    case completed

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .active: L("下载中")
        case .modelsAndSystem: L("模型与系统")
        case .completed: L("已完成")
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full.fill"
        case .active: "arrow.down.circle.fill"
        case .modelsAndSystem: "cpu.fill"
        case .completed: "checkmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .all: .cyan
        case .active: .blue
        case .modelsAndSystem: .purple
        case .completed: .green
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
            case .modelsAndSystem:
                if task.taskKind == .genericFile { return false }
            case .completed:
                if task.status != .completed { return false }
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
                    .background { VisualEffect(material: .sidebar).ignoresSafeArea() }
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(palette.sidebarSeparator)
                            .frame(width: 0.5)
                            .ignoresSafeArea()
                    }

                mainPane(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvasBackground.ignoresSafeArea())
            }

            if let toast = controller.toast {
                CleanerFloatingToast(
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
                Button(L("仅移除记录")) {
                    Task {
                        await controller.deleteTask(task.taskID, mode: .recordOnly)
                        if ui.selectedTaskID == task.taskID {
                            ui.selectedTaskID = nil
                            ui.isInspectorPresented = false
                        }
                    }
                }
                if !task.destinationPath.isEmpty {
                    Button(L("同时移入废纸篓"), role: .destructive) {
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

    // MARK: - Sidebar (224pt)

    private func sidebar(palette: SettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            HStack(spacing: 9) {
                IconBadge(symbol: "arrow.down.circle.fill", tint: .cyan, size: PrismLayout.sidebarHeaderIconSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("下载中心"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(sidebarSubtitle)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("任务分组"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                    ForEach(DownloadSidebarGroup.allCases) { group in
                        PrismSidebarRow(
                            symbol: group.symbol,
                            tint: group.tint,
                            title: group.title,
                            isSelected: ui.selectedGroup == group,
                            action: { ui.selectedGroup = group }
                        ) { activeSelected in
                            HStack(spacing: 5) {
                                if group == .active && controller.activeCount > 0 {
                                    Circle()
                                        .fill(activeSelected ? Color.white : Color.blue)
                                        .frame(width: 6, height: 6)
                                }
                                let count = groupCount(for: group)
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(activeSelected ? Color.white.opacity(0.9) : Color.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(
                                            Capsule().fill(activeSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07))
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
            .padding(.bottom, 8)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            HStack {
                Button {
                    ui.isLogSheetPresented = true
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .help(L("查看引擎日志"))
                .accessibilityLabel(L("查看引擎日志"))

                Spacer()

                Button {
                    onOpenSettings(nil)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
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
        case .modelsAndSystem: controller.tasks.filter { $0.taskKind != .genericFile }.count
        case .completed: controller.tasks.filter { $0.status == .completed }.count
        }
    }

    // MARK: - Main Pane (48pt Single Top Bar + Stage Card)

    private func mainPane(palette: SettingsPalette) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                if isAllEmptyHero {
                    Button {
                        ui.newDownloadInitialURLs = []
                        ui.isNewDownloadPresented = true
                    } label: {
                        Label(L("新建下载"), systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else {
                    Button {
                        ui.newDownloadInitialURLs = []
                        ui.isNewDownloadPresented = true
                    } label: {
                        Label(L("新建下载"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                PrismSearchField(
                    text: $ui.searchText,
                    placeholder: L("筛选文件名、来源或链接…"),
                    shortcutHint: "⌘F",
                    focus: $searchFocused
                )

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
                    Button(L("清理已完成记录")) {
                        controller.clearCompleted()
                    }
                    .disabled(!controller.tasks.contains { $0.status.isTerminal && $0.originKind != .aiModel })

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

                    Button(L("打开默认下载目录")) {
                        NSWorkspace.shared.open(config.resolvedDirectoryURL)
                    }
                    Button(L("查看引擎日志…")) {
                        ui.isLogSheetPresented = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L("更多操作"))
                .accessibilityLabel(L("更多操作"))
            }
            .frame(height: 36)
            .padding(.top, 12)
            .padding(.horizontal, PrismLayout.canvasPadding)

            PrismStageCard {
                VStack(spacing: 0) {
                    if hasConditionalBanner {
                        conditionalBannerView(palette: palette)
                        Rectangle().fill(palette.divider).frame(height: 0.5)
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
                                onRequestDelete: { ui.pendingDeleteTask = $0 },
                                onOpenInAIWorkbench: { openModelInAIWorkbench($0) }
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
                tint: DownloadContrastColor.dangerText(colorScheme),
                bg: Color.red.opacity(colorScheme == .dark ? 0.13 : 0.08),
                text: diskTask.errorMessage ?? L("磁盘空间不足，请清理后重试。"),
                primaryTitle: L("前往清理与升级"),
                primaryAction: { CleanerWindowController.shared.show() },
                secondaryTitle: nil,
                secondaryAction: nil,
                onDismiss: nil
            )
        } else if let socks = detectedSOCKS5Proxy {
            bannerStrip(
                symbol: "exclamationmark.triangle.fill",
                tint: DownloadContrastColor.warningText(colorScheme),
                bg: Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08),
                text: L("检测到仅配置了 SOCKS5 代理（%@），aria2c 暂不支持，已自动回退原生下载。", socks),
                primaryTitle: L("代理设置…"),
                primaryAction: { onOpenSettings(.downloadsProxy) },
                secondaryTitle: nil,
                secondaryAction: nil,
                onDismiss: nil
            )
        } else if showsAria2MissingBanner {
            bannerStrip(
                symbol: "bolt.circle",
                tint: DownloadContrastColor.downloadAccentText(colorScheme),
                bg: Color.cyan.opacity(colorScheme == .dark ? 0.12 : 0.07),
                text: L("当前使用原生单连接下载；安装 aria2 可开启多线程分片提速（推荐大模型下载）。"),
                primaryTitle: L("复制 brew install aria2"),
                primaryAction: {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("brew install aria2", forType: .string)
                    controller.showToast(L("已复制命令，请在终端粘贴执行"), symbol: "checkmark.circle.fill", tint: .green)
                },
                secondaryTitle: L("选择已有 aria2c…"),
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
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 12))
            }
            Button(primaryTitle, action: primaryAction)
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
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
            CleanerHeroStage(
                symbol: "arrow.down.circle.fill",
                tint: .cyan,
                title: L("轻量级共享下载中心"),
                subtitle: L("统一加速大模型分片、语音模型、应用更新与日常直链，空闲自动释放进程。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "bolt.fill", text: L("多线程分片提速")),
                    CleanerHeroHighlight(symbol: "arrow.clockwise.circle", text: L("断点续传")),
                    CleanerHeroHighlight(symbol: "cpu.fill", text: L("模型与更新共用")),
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
                    .foregroundStyle(.secondary)
                Text(ui.searchText.isEmpty ? L("当前分组暂无任务") : L("没有匹配的下载任务"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                Button(ui.searchText.isEmpty ? L("查看全部") : L("清除筛选")) {
                    if ui.searchText.isEmpty {
                        ui.selectedGroup = .all
                    } else {
                        ui.searchText = ""
                    }
                }
                .buttonStyle(.hoverLink)
                .font(.system(size: 12))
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
                IconBadge(symbol: icon.symbol, tint: icon.tint, size: 30)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(task.title)
                            .font(.system(size: 13, weight: .medium))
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
                                textColor: DownloadContrastColor.warningText(colorScheme),
                                bgTint: .orange
                            )
                        }

                        Spacer(minLength: 6)

                        if task.status == .active && task.bytesPerSec > 0 {
                            Text("\(CleanerByteFormatter.format(Int64(task.bytesPerSec)))/s")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                        } else if hovering || showAlwaysActions {
                            rowQuickActions(task)
                        }
                    }

                    DownloadSegmentedProgressBar(
                        fraction: task.progressFraction,
                        segments: segments,
                        fillTint: rowProgressTint(task),
                        height: 4,
                        isIndeterminate: (task.status == .active && task.totalBytes == 0) || task.status == .verifying || task.status == .importing,
                        palette: palette
                    )

                    HStack(spacing: 8) {
                        Text(rowMetaText(task))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(task.status == .failed ? DownloadContrastColor.dangerText(colorScheme) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }

                    if task.taskKind == .llmModel {
                        DownloadLLMStagePipeline(
                            task: task,
                            onRetryImport: {
                                Task { await controller.resumeTask(task.taskID) }
                            }
                        )
                        .padding(.top, 1)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 70)
            .background(
                ZStack(alignment: .leading) {
                    if isSelected {
                        Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: 2.5)
                    } else if hovering {
                        Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.032)
                    }
                }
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
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("暂停"))
                .accessibilityLabel(L("暂停"))
            } else if task.status == .paused {
                Button {
                    Task { await controller.resumeTask(task.taskID) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("继续"))
                .accessibilityLabel(L("继续"))
            } else if task.status == .failed {
                if task.errorCode == "insufficient_disk" {
                    Button(L("前往清理与升级")) {
                        CleanerWindowController.shared.show()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                Button {
                    Task { await controller.resumeTask(task.taskID) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("重试"))
                .accessibilityLabel(L("重试"))
            } else if task.status == .completed {
                if task.taskKind == .llmModel {
                    Button(L("在 AI 工作台试聊")) {
                        openModelInAIWorkbench(task)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                if !task.destinationPath.isEmpty {
                    Button {
                        revealInFinder(task)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("访达定位"))
                    .accessibilityLabel(L("访达定位"))
                }
            }

            Button {
                ui.selectedTaskID = task.taskID
                ui.isInspectorPresented = true
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(HoverIconStyle(size: .row))
            .help(L("详情"))
            .accessibilityLabel(L("详情"))

            Button {
                ui.pendingDeleteTask = task
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(HoverIconStyle(color: .red, size: .row))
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
        Button(L("查看详情")) {
            ui.selectedTaskID = task.taskID
            ui.isInspectorPresented = true
        }
        if !task.destinationPath.isEmpty {
            Button(L("访达定位")) { revealInFinder(task) }
        }
        if task.taskKind == .llmModel && task.status == .completed {
            Button(L("在 AI 工作台试聊")) { openModelInAIWorkbench(task) }
        }
        Divider()
        Button(L("删除任务…"), role: .destructive) { ui.pendingDeleteTask = task }
    }

    private func rowProgressTint(_ task: DownloadTaskRecord) -> Color {
        switch task.status {
        case .completed: .green
        case .importing: .purple
        case .paused: .secondary.opacity(0.45)
        case .failed: .red
        case .cancelled: .secondary.opacity(0.30)
        default: .accentColor
        }
    }

    private func rowMetaText(_ task: DownloadTaskRecord) -> String {
        let pct = String(format: "%.1f%%", task.progressFraction * 100.0)
        let sizeText = task.totalBytes > 0
            ? "\(CleanerByteFormatter.format(task.completedBytes)) / \(CleanerByteFormatter.format(task.totalBytes))"
            : CleanerByteFormatter.format(task.completedBytes)
        switch task.status {
        case .queued:
            return L("排队中")
        case .active:
            var parts = [sizeText, pct]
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
        case .importing:
            return "\(sizeText) · \(L("正在注册到本地 Ollama…"))"
        case .completed:
            let rel = DownloadFormatters.relativeTimeText(task.updatedAt)
            if task.verifiedSHA256 != nil {
                return "\(CleanerByteFormatter.format(max(task.totalBytes, task.completedBytes))) · \(L("SHA-256 已校验")) · \(rel)"
            }
            return "\(CleanerByteFormatter.format(max(task.totalBytes, task.completedBytes))) · \(rel)"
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

    private func openModelInAIWorkbench(_ task: DownloadTaskRecord) {
        if AIWorkbenchController.isInstantiated {
            AIWorkbenchController.shared.openInBenchmark(task.title)
        }
        AIWorkbenchWindowController.shared.show(domain: .localModels, segment: .benchmark)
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
        let urls = DownloadWorkbenchController.parseValidHTTPURLs(from: raw)
        guard !urls.isEmpty else { return }
        if urls.count == 1, let single = urls.first {
            controller.showToast(
                L("已粘贴链接，立即开始下载？"),
                symbol: "link",
                tint: .cyan,
                actionTitle: L("立即下载"),
                action: {
                    controller.addManualDownloads(urls: [single])
                }
            )
        } else {
            ui.newDownloadInitialURLs = urls.map(\.absoluteString)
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
                          let url = URL(dataRepresentation: data, relativeTo: nil),
                          url.pathExtension.lowercased() == "txt",
                          let text = try? String(contentsOf: url, encoding: .utf8) else { return }
                    Task { @MainActor in
                        let urls = DownloadWorkbenchController.parseValidHTTPURLs(from: text)
                        guard !urls.isEmpty else { return }
                        self.ui.newDownloadInitialURLs = urls.map(\.absoluteString)
                        self.ui.isNewDownloadPresented = true
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url, let s = url.scheme?.lowercased(), s == "http" || s == "https" else { return }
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
                        let urls = DownloadWorkbenchController.parseValidHTTPURLs(from: text)
                        guard !urls.isEmpty else { return }
                        self.ui.newDownloadInitialURLs = urls.map(\.absoluteString)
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
    @Environment(\.colorScheme) private var colorScheme

    private var statusDisplay: (dot: Color, text: String, spinning: Bool) {
        switch controller.engineState {
        case .aria2Running: (.green, L("aria2 运行中"), false)
        case .aria2Starting: (.blue, L("正在启动 aria2…"), true)
        case .nativeFallback: (.orange, L("原生回退模式"), false)
        case .idleStandby: (.secondary.opacity(0.6), L("空闲待命"), false)
        case .engineError: (.red, L("引擎异常"), false)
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
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }

            Text(active > 0 ? "↓ \(CleanerByteFormatter.format(Int64(max(0, speed))))/s" : L("无活跃下载"))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(active > 0 ? .primary : .secondary)

            Text(L("%ld 活跃 · %ld 连接", active, conns))
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Button {
                    controller.toggleSpeedLimit()
                } label: {
                    Label(
                        config.speedLimitEnabled ? "\(config.speedLimitMBps) MB/s" : L("限速"),
                        systemImage: "speedometer"
                    )
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .tint(config.speedLimitEnabled ? DownloadContrastColor.warningText(colorScheme) : nil)
                .help(config.speedLimitEnabled ? L("限速 %ld MB/s", config.speedLimitMBps) : L("限速"))

                Spacer(minLength: 2)

                if active > 0 {
                    Button {
                        Task { await controller.pauseAll() }
                    } label: {
                        Text(L("暂停全部"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else if paused > 0 {
                    Button {
                        Task { await controller.resumeAll() }
                    } label: {
                        Text(L("继续全部"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .help(diagnosticTooltip)
    }
}
