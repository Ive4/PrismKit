// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionWorkbenchUIState: ObservableObject {
    @Published var isPairSheetPresented = false
    @Published var expandedTurnIndices: Set<Int> = []
    @Published var showAllFiles = false
}

@MainActor
private final class AISessionPairSheetState: ObservableObject {
    @Published var inputText = ""
    @Published var codeText = ""
    @Published var selectedPeerID: String?
    @Published var isPairing = false
    @Published var errorMessage: String?
}

struct AISessionWorkbenchView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = AISessionWorkbenchUIState()
    @FocusState private var searchFocused: Bool

    private var availableProjects: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for session in controller.sessions {
            let name = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, seen.insert(name).inserted {
                result.append(name)
            }
        }
        return result.sorted()
    }

    private var activeDetail: CanonicalSession? {
        if let detail = controller.selectedSessionDetail {
            return detail
        }
        guard let selectedID = controller.selectedSessionID else { return nil }
        return controller.sessions.first { $0.globalID == selectedID }
    }

    private var onlineNodeCount: Int {
        config.pairedNodes.filter { controller.nodeStates[$0.nodeID]?.online == true }.count
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: PrismLayout.sidebarWidth)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }

                HStack(spacing: 0) {
                    sessionListColumn
                        .frame(width: 320)
                        .background(PrismColors.surfaceCard)
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(PrismColors.borderSubtle)
                                .frame(width: 0.5)
                        }

                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(PrismColors.surfaceBase)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let toast = controller.toast {
                PrismFloatingToast(
                    message: toast.message,
                    symbol: toast.symbol,
                    tint: toast.isError ? .red : .green,
                    lineLimit: toast.isError ? 2 : 1,
                    onDismiss: { controller.toast = nil }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 940, idealWidth: 1120, minHeight: 580, idealHeight: 720)
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .sheet(isPresented: $ui.isPairSheetPresented) {
            AISessionPairNodeSheet(
                controller: controller,
                config: $config,
                isPresented: $ui.isPairSheetPresented
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.focusSearchNotification)) { _ in
            searchFocused = true
        }
        .onChange(of: controller.selectedSessionID) {
            ui.expandedTurnIndices = []
            ui.showAllFiles = false
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            PrismBrandMark(
                title: L("AI 会话"),
                subtitle: sidebarSubtitle
            )
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.bottom, PrismSpacing.small)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    timeFilterSection
                    deviceFilterSection
                    toolFilterSection
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.bottom, PrismSpacing.small)
            }

            Spacer(minLength: PrismSpacing.xSmall)

            sidebarStatusPod
                .padding(.horizontal, PrismSpacing.small)
                .padding(.bottom, PrismSpacing.xSmall)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)
                .padding(.horizontal, PrismSpacing.small)

            HStack(spacing: PrismSpacing.xSmall) {
                PrismIconButton(
                    symbol: "plus.circle",
                    size: .toolbar,
                    helpText: L("关联节点")
                ) {
                    ui.isPairSheetPresented = true
                    Task { await controller.refreshTailscalePeers() }
                }

                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .toolbar,
                    isLoading: controller.isSyncing,
                    helpText: L("立即同步")
                ) {
                    Task { await controller.syncAllNodes() }
                }
                .disabled(controller.isSyncing)

                Spacer()

                PrismIconButton(
                    symbol: "gearshape",
                    size: .toolbar,
                    helpText: L("打开设置")
                ) {
                    onOpenSettings(nil)
                }
            }
            .padding(.horizontal, PrismSpacing.small)
            .padding(.vertical, PrismSpacing.xSmall)
        }
    }

    private var sidebarSubtitle: String {
        if config.pairedNodes.isEmpty {
            return L("共 %ld 条会话", controller.totalSessionCount)
        }
        return L("%ld 台设备在线 · %ld 条会话", onlineNodeCount + 1, controller.totalSessionCount)
    }

    private var timeFilterSection: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxSmallPlus) {
            sectionLabel(L("时间范围"))
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)],
                spacing: 4
            ) {
                timePill(days: 0, title: L("全部"))
                timePill(days: 1, title: L("今日"))
                timePill(days: 7, title: L("近 7 天"))
                timePill(days: 30, title: L("近 30 天"))
            }
        }
    }

    private func timePill(days: Int, title: String) -> some View {
        let selected = controller.selectedDaysFilter == days
        return Button {
            controller.selectedDaysFilter = days
            Task { await controller.refreshLocalAndQuery() }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? PrismColors.onActionPrimary : PrismColors.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(selected ? PrismColors.actionPrimary : PrismColors.fillSecondary)
                )
        }
        .buttonStyle(.plain)
    }

    private var deviceFilterSection: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
            HStack {
                sectionLabel(L("设备"))
                Spacer()
                Button {
                    ui.isPairSheetPresented = true
                    Task { await controller.refreshTailscalePeers() }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textTertiary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(L("关联节点"))
            }

            PrismSidebarRow(
                symbol: "square.stack.3d.up",
                tint: .secondary,
                title: L("全部设备"),
                isSelected: controller.selectedNodeFilter == "all"
            ) {
                controller.selectedNodeFilter = "all"
                Task { await controller.refreshLocalAndQuery() }
            } trailing: { _ in
                countPill("\(controller.totalSessionCount)")
            }

            PrismSidebarRow(
                symbol: "laptopcomputer",
                tint: .secondary,
                title: L("本机"),
                isSelected: controller.selectedNodeFilter == "local"
            ) {
                controller.selectedNodeFilter = "local"
                Task { await controller.refreshLocalAndQuery() }
            } trailing: { _ in
                Circle()
                    .fill(PrismColors.statusSafeText)
                    .frame(width: 6, height: 6)
            }

            ForEach(config.pairedNodes) { node in
                let runtime = controller.nodeStates[node.nodeID]
                let isOnline = runtime?.online == true
                let isNodeSyncing = runtime?.syncing == true
                PrismSidebarRow(
                    symbol: platformSymbol(node.platform),
                    tint: .secondary,
                    title: node.nodeName,
                    isSelected: controller.selectedNodeFilter == node.nodeID
                ) {
                    controller.selectedNodeFilter = node.nodeID
                    Task { await controller.refreshLocalAndQuery() }
                } trailing: { _ in
                    HStack(spacing: 5) {
                        if isNodeSyncing {
                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                        } else {
                            Circle()
                                .fill(isOnline ? PrismColors.statusSafeText : PrismColors.statusCheckText)
                                .frame(width: 6, height: 6)
                        }
                        if node.cachedSessionCount > 0 {
                            countPill("\(node.cachedSessionCount)")
                        }
                    }
                }
            }
        }
    }

    private var toolFilterSection: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
            sectionLabel(L("AI 工具"))

            PrismSidebarRow(
                symbol: "sparkles",
                tint: .secondary,
                title: L("全部工具"),
                isSelected: controller.selectedToolFilter == "all"
            ) {
                controller.selectedToolFilter = "all"
                Task { await controller.refreshLocalAndQuery() }
            } trailing: { _ in
                countPill("\(controller.totalSessionCount)")
            }

            ForEach(controller.toolStats.filter { $0.detected || $0.sessionCount > 0 }) { stat in
                PrismSidebarRow(
                    symbol: AISessionToolCatalog.symbolName(for: stat.tool),
                    tint: .secondary,
                    title: stat.displayName,
                    isSelected: controller.selectedToolFilter == stat.tool
                ) {
                    controller.selectedToolFilter = stat.tool
                    Task { await controller.refreshLocalAndQuery() }
                } trailing: { _ in
                    countPill("\(stat.sessionCount)")
                }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(PrismTypography.metadata.weight(.semibold))
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.horizontal, PrismSpacing.xSmall)
            .padding(.bottom, PrismSpacing.xxxSmall)
    }

    private func countPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(PrismColors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(PrismColors.fillSecondary))
    }

    private var sidebarStatusPod: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(controller.gatewayRunning ? PrismColors.statusSafeText : PrismColors.textTertiary)
                    .frame(width: 7, height: 7)
                Text(controller.gatewayRunning
                     ? "127.0.0.1:\(controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort)"
                     : L("网关未开启"))
                    .font(PrismTypography.monospaced(11, weight: .medium))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            if let error = controller.gatewayError, !controller.gatewayRunning {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(PrismColors.statusDangerText)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Button {
                    ui.isPairSheetPresented = true
                    Task { await controller.refreshTailscalePeers() }
                } label: {
                    Text(L("关联节点"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.prism(.secondary, size: .small))

                Button {
                    Task { await controller.syncAllNodes() }
                } label: {
                    Text(controller.isSyncing ? L("同步中…") : L("立即同步"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.prism(.soft, size: .small))
                .disabled(controller.isSyncing)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Middle Column (Search + Session Cards)

    private var sessionListColumn: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 12)

            VStack(spacing: PrismSpacing.xSmall) {
                PrismSearchField(
                    text: $controller.searchQuery,
                    placeholder: L("搜索会话、项目或代码片段…"),
                    isLoading: controller.isSyncing,
                    shortcutHint: "⌘F",
                    onSubmit: { Task { await controller.refreshLocalAndQuery() } },
                    onClear: { Task { await controller.refreshLocalAndQuery() } },
                    focus: $searchFocused
                )

                HStack(spacing: PrismSpacing.xSmall) {
                    Menu {
                        Button(L("全部项目")) {
                            controller.selectedProjectFilter = "all"
                            Task { await controller.refreshLocalAndQuery() }
                        }
                        if !availableProjects.isEmpty {
                            Divider()
                            ForEach(availableProjects, id: \.self) { project in
                                Button(project) {
                                    controller.selectedProjectFilter = project
                                    Task { await controller.refreshLocalAndQuery() }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .medium))
                            Text(controller.selectedProjectFilter == "all" ? L("全部项目") : controller.selectedProjectFilter)
                                .font(PrismTypography.metadataEmphasis)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(PrismColors.fillSecondary))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)

                    Text(L("%ld 条结果", controller.sessions.count))
                        .font(PrismTypography.numbers(11, weight: .medium))
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }
            .padding(.horizontal, PrismSpacing.small)
            .padding(.bottom, PrismSpacing.xSmall)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            if controller.sessions.isEmpty {
                emptyListState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 4) {
                        ForEach(controller.sessions, id: \.globalID) { session in
                            sessionCard(session)
                        }
                    }
                    .padding(PrismSpacing.xSmall)
                }
            }
        }
    }

    private func sessionCard(_ session: CanonicalSession) -> some View {
        let isSelected = controller.selectedSessionID == session.globalID
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            controller.selectSession(session.globalID)
        } label: {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(session.title.isEmpty ? L("未命名会话") : session.title)
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)

                        Text(AISessionDateFormatter.relativeString(fromMs: session.updatedAtMs))
                            .font(PrismTypography.numbers(10.5, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        toolCompositeBadge(session)
                        PrismBadgePill(
                            text: session.nodeName.isEmpty ? L("本机") : session.nodeName,
                            symbol: platformSymbol(session.platform),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                    }

                    HStack(spacing: 6) {
                        if !session.projectName.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10))
                                Text(session.projectName)
                                    .lineLimit(1)
                            }
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                        }

                        if !session.gitBranch.isEmpty {
                            let branch = session.gitBranch
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(.system(size: 9.5))
                                Text(branch)
                                    .lineLimit(1)
                            }
                            .font(PrismTypography.monospaced(10))
                            .foregroundStyle(PrismColors.textTertiary)
                        }

                        Spacer(minLength: 4)

                        Text(L("%ld 轮", session.turnCount))
                            .font(PrismTypography.numbers(10.5, weight: .medium))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    shape.fill(
                        isSelected
                            ? PrismColors.fillSecondary
                            : (hovering ? PrismColors.surfaceCardHover : Color.clear)
                    )
                )
                .overlay(
                    shape.strokeBorder(isSelected ? PrismColors.borderStrong : Color.clear, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }

    private func toolCompositeBadge(_ session: CanonicalSession) -> some View {
        let toolName = AISessionToolCatalog.displayName(for: session.tool)
        if let orchestrator = session.viaOrchestrator, !orchestrator.isEmpty {
            let orchName = AISessionToolCatalog.displayName(for: orchestrator)
            return PrismBadgePill(
                text: "\(orchName) → \(toolName)",
                symbol: AISessionToolCatalog.symbolName(for: session.tool),
                textColor: PrismColors.statusInfoText,
                bgTint: .blue
            )
        }
        return PrismBadgePill(
            text: toolName,
            symbol: AISessionToolCatalog.symbolName(for: session.tool),
            textColor: PrismColors.statusNeutralText,
            bgTint: .secondary
        )
    }

    private var emptyListState: some View {
        VStack(spacing: PrismSpacing.xSmall) {
            Spacer()
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(PrismColors.textTertiary)
            Text(controller.searchQuery.isEmpty ? L("暂无可展示的 AI 会话") : L("未找到匹配的会话"))
                .font(PrismTypography.rowTitle)
                .foregroundStyle(PrismColors.textSecondary)
            Text(controller.searchQuery.isEmpty
                 ? L("点击左下角「立即同步」扫描本机与已关联节点")
                 : L("尝试调整关键词、时间范围或设备筛选"))
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let session = activeDetail {
            VStack(spacing: 0) {
                detailHeader(session)
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
                turnTimeline(session)
            }
        } else {
            VStack(spacing: PrismSpacing.xSmall) {
                Spacer()
                Image(systemName: "sidebar.left")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(L("选择一条会话查看完整对话与摘要"))
                    .font(PrismTypography.rowTitle)
                    .foregroundStyle(PrismColors.textSecondary)
                Text(L("支持一键导出整理版 Markdown 或跨机接力 Prompt"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ session: CanonicalSession) -> some View {
        VStack(alignment: .leading, spacing: PrismSpacing.small) {
            HStack(alignment: .top, spacing: PrismSpacing.small) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.title.isEmpty ? L("未命名会话") : session.title)
                        .font(PrismTypography.pageTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        toolCompositeBadge(session)
                        PrismBadgePill(
                            text: session.nodeName.isEmpty ? L("本机") : session.nodeName,
                            symbol: platformSymbol(session.platform),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                        if !session.gitBranch.isEmpty {
                            let branch = session.gitBranch
                            PrismBadgePill(
                                text: branch,
                                symbol: "arrow.triangle.branch",
                                textColor: PrismColors.statusSafeText,
                                bgTint: .green
                            )
                        }
                        Text(L("%ld 轮对话 · 更新于 %@", session.turnCount, AISessionDateFormatter.fullString(fromMs: session.updatedAtMs)))
                            .font(PrismTypography.numbers(11, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                Spacer(minLength: 8)
            }

            if !session.models.isEmpty || !session.projectPath.isEmpty {
                HStack(spacing: 12) {
                    if !session.projectPath.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textTertiary)
                            Text(verbatim: session.projectPath)
                                .font(PrismTypography.monospaced(11))
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }

                    if !session.models.isEmpty {
                        Spacer(minLength: 8)
                        Text(session.models.joined(separator: ", "))
                            .font(PrismTypography.monospaced(10.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }
            }

            if !session.touchedFiles.isEmpty {
                touchedFilesRow(session.touchedFiles)
            }

            HStack(spacing: PrismSpacing.xSmall) {
                Button {
                    let md = controller.exportMarkdown(for: session)
                    copyToPasteboard(md, toast: L("已复制整理版 Markdown"))
                } label: {
                    Label(L("复制整理 Markdown"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.prism(.primary, size: .small))

                Button {
                    let handoff = controller.exportHandoffMarkdown(for: session, lastTurns: 5)
                    copyToPasteboard(handoff, toast: L("已复制跨机接力 Prompt"))
                } label: {
                    Label(L("复制跨机接力 Prompt"), systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.prism(.secondary, size: .small))

                Button {
                    revealInFinder(path: session.projectPath)
                } label: {
                    Label(L("在访达显示项目"), systemImage: "folder")
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(session.projectPath.isEmpty)

                Spacer()
            }
        }
        .padding(.horizontal, PrismLayout.canvasPadding)
        .padding(.top, 20)
        .padding(.bottom, PrismSpacing.small)
        .background(PrismColors.surfaceCard)
    }

    private func touchedFilesRow(_ files: [String]) -> some View {
        let limit = ui.showAllFiles ? files.count : 6
        let visible = Array(files.prefix(limit))
        let hiddenCount = max(0, files.count - visible.count)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Text(L("涉及文件"))
                    .font(PrismTypography.metadata.weight(.semibold))
                    .foregroundStyle(PrismColors.textTertiary)

                ForEach(visible, id: \.self) { file in
                    let name = (file as NSString).lastPathComponent
                    Text(verbatim: name.isEmpty ? file : name)
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                .fill(PrismColors.fillSecondary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        )
                        .help(file)
                }

                if hiddenCount > 0 {
                    Button {
                        ui.showAllFiles = true
                    } label: {
                        Text(L("展开其余 %ld 个", hiddenCount))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.statusInfoText)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func turnTimeline(_ session: CanonicalSession) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            if session.turns.isEmpty {
                VStack(spacing: PrismSpacing.xSmall) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("正在加载对话详情或该会话无文本回合"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else {
                LazyVStack(alignment: .leading, spacing: PrismSpacing.small) {
                    ForEach(session.turns, id: \.turnIndex) { turn in
                        turnCard(turn)
                    }
                }
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.vertical, PrismSpacing.medium)
            }
        }
    }

    private func turnCard(_ turn: CanonicalTurn) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        let isToolsExpanded = ui.expandedTurnIndices.contains(turn.turnIndex)

        return VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
            HStack(spacing: 6) {
                Text(L("第 %ld 轮", turn.turnIndex))
                    .font(PrismTypography.numbers(11, weight: .semibold))
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                if turn.timestampMs > 0 {
                    Text(AISessionDateFormatter.fullString(fromMs: turn.timestampMs))
                        .font(PrismTypography.numbers(10.5, weight: .regular))
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }

            if !turn.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(L("用户"), systemImage: "person.circle.fill")
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    Text(turn.userText)
                        .font(PrismTypography.body)
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                )
            }

            if !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(L("助手"), systemImage: "sparkles")
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.statusInfoText)
                    Text(turn.assistantText)
                        .font(PrismTypography.body)
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 2)
                .padding(.top, 2)
            }

            if !turn.toolSummary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if isToolsExpanded {
                            ui.expandedTurnIndices.remove(turn.turnIndex)
                        } else {
                            ui.expandedTurnIndices.insert(turn.turnIndex)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isToolsExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 10))
                            Text(L("工具调用摘要（%ld 项）", turn.toolSummary.count))
                                .font(PrismTypography.metadataEmphasis)
                        }
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(PrismColors.fillSecondary))
                    }
                    .buttonStyle(.plain)

                    if isToolsExpanded {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(turn.toolSummary.enumerated()), id: \.offset) { _, summary in
                                Text(verbatim: summary)
                                    .font(PrismTypography.monospaced(10.5))
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                            .fill(PrismColors.surfaceBase)
                                    )
                            }
                        }
                    }
                }
            }
        }
        .padding(PrismSpacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Helpers

    private func copyToPasteboard(_ content: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        controller.toast = AISessionToast(message: toast, symbol: "doc.on.doc", isError: false)
    }

    private func revealInFinder(path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let url = URL(fileURLWithPath: trimmed)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            controller.toast = AISessionToast(message: L("项目路径在本机不存在"), symbol: "exclamationmark.triangle", isError: true)
        }
    }

    private func platformSymbol(_ platform: String) -> String {
        switch platform.lowercased() {
        case "windows": return "pc"
        case "linux": return "server.rack"
        default: return "laptopcomputer"
        }
    }
}

// MARK: - Pair Node Sheet

struct AISessionPairNodeSheet: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    @Binding var isPresented: Bool

    @StateObject private var state = AISessionPairSheetState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("关联远程设备节点"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("通过 Tailscale 自动发现或粘贴配对 URI（Ed25519 双向验签）"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer()
                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .toolbar,
                    helpText: L("刷新 Tailscale 节点")
                ) {
                    Task { await controller.refreshTailscalePeers() }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L("Tailscale 自动发现"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            Spacer()
                            SettingsStatusPill(
                                text: controller.tailscaleAvailable ? L("Tailscale 已就绪") : L("未检测到 Tailscale"),
                                dotColor: controller.tailscaleAvailable ? .green : .orange,
                                tint: controller.tailscaleAvailable ? PrismColors.statusSafeText : PrismColors.statusCheckText
                            )
                        }

                        if controller.tailscalePeers.isEmpty {
                            Text(controller.tailscaleAvailable
                                 ? L("未发现其他 Tailscale 在线节点，也可手动填写地址或粘贴配对 URI。")
                                 : L("当前未检测到 Tailscale CLI，请启动 Tailscale 或直接填写地址与配对 URI。"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textTertiary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md).fill(PrismColors.fillSecondary))
                        } else {
                            VStack(spacing: 4) {
                                ForEach(controller.tailscalePeers) { peer in
                                    peerRow(peer)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("节点地址或配对 URI"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)

                        HStack(spacing: 8) {
                            TextField(L("prism-node://pair?... 或 100.x.y.z:37225"), text: $state.inputText)
                                .textFieldStyle(.roundedBorder)
                                .font(PrismTypography.monospaced(11.5))

                            Button(L("粘贴")) {
                                if let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                                    state.inputText = pasted
                                }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }

                        HStack(spacing: 8) {
                            Text(L("6 位配对码"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("URI 内已包含时可留空"), text: $state.codeText)
                                .textFieldStyle(.roundedBorder)
                                .font(PrismTypography.monospaced(12, weight: .semibold))
                                .frame(width: 180)
                            Spacer()
                        }
                    }

                    if let error = state.errorMessage {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("配对失败"),
                            detail: error
                        )
                    }
                }
                .padding(20)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack {
                Button(L("取消")) {
                    isPresented = false
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    submitPair()
                } label: {
                    HStack(spacing: 6) {
                        if state.isPairing {
                            ProgressView().controlSize(.mini)
                        }
                        Text(state.isPairing ? L("正在验证并配对…") : L("关联并开始同步"))
                    }
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(state.isPairing || state.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 470)
        .background(PrismColors.surfaceBase)
    }

    private func peerRow(_ peer: TailscaleDiscoveredPeer) -> some View {
        let isSelected = state.selectedPeerID == peer.id
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            state.selectedPeerID = peer.id
            state.inputText = peer.suggestedHostPort
            state.errorMessage = nil
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(peer.online ? PrismColors.statusSafeText : PrismColors.textTertiary)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.hostName)
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(verbatim: "\(peer.suggestedHostPort) · \(peer.os)")
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer()
                Text(peer.online ? L("在线") : L("离线"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(peer.online ? PrismColors.statusSafeText : PrismColors.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(shape.fill(isSelected ? PrismColors.fillSecondary : PrismColors.surfaceCard))
            .overlay(
                shape.strokeBorder(isSelected ? PrismColors.actionPrimary : PrismColors.borderSubtle, lineWidth: isSelected ? 1 : 0.5)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private func submitPair() {
        let rawInput = state.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = state.codeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawInput.isEmpty else { return }

        state.isPairing = true
        state.errorMessage = nil

        Task {
            do {
                let paired = try await controller.pairNode(uriOrHostPort: rawInput, code: code.isEmpty ? nil : code)
                if !config.pairedNodes.contains(where: { $0.nodeID == paired.nodeID }) {
                    config.pairedNodes.append(paired)
                }
                controller.toast = AISessionToast(
                    message: L("已关联节点 %@", paired.nodeName),
                    symbol: "checkmark.circle.fill",
                    isError: false
                )
                isPresented = false
                await controller.syncNode(paired)
            } catch {
                state.errorMessage = error.localizedDescription
            }
            state.isPairing = false
        }
    }
}

// MARK: - Formatting Helper

private enum AISessionDateFormatter {
    private static let relative = Locked<RelativeDateTimeFormatter>({
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }())

    private static let full = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }())

    static func relativeString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return relative.withLock { $0.localizedString(for: date, relativeTo: Date()) }
    }

    static func fullString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return full.withLock { $0.string(from: date) }
    }
}
