// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum AIHubSessionDetailTab: String, Hashable {
    case chat
    case outline
}

@MainActor
final class AIHubSessionsUIState: ObservableObject {
    @Published var detailTab: AIHubSessionDetailTab = .chat
    @Published var distillFilter: String = "all" // all | pending | proposed | distilled
    @Published var expandedTurnIndices: Set<Int> = []
    @Published var visibleTurnCount: Int = AISessionController.initialVisibleTurnWindow
    @Published var showAllFiles: Bool = false
    @Published var renderMarkdown: Bool = true
    @Published var outlineResponse: AISessionOutlineResponse? = nil
    @Published var isLoadingOutline: Bool = false
    @Published var isCopyingOutline: Bool = false
    var searchDebounceTask: Task<Void, Never>?
}

struct AIHubSessionsView: View {
    @ObservedObject var sessionController: AISessionController
    @Binding var sessionConfig: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIHubSessionsUIState
    let onOpenDistillSheet: (CanonicalSession, CanonicalTurn?) -> Void
    let onOpenInboxItem: (String) -> Void
    let onOpenNote: (String) -> Void
    let onGoToDevices: () -> Void

    @FocusState private var searchFocused: Bool

    private var vaultReady: Bool {
        !memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredSessions: [CanonicalSession] {
        guard vaultReady, ui.distillFilter != "all" else {
            return sessionController.sessions
        }
        return sessionController.sessions.filter { session in
            memoryController.memoryLink(for: session).status.rawValue == ui.distillFilter
        }
    }

    private var groupedSessions: [AISessionDayGroup] {
        guard vaultReady, ui.distillFilter != "all" else {
            return sessionController.groupedSessions
        }
        return AISessionController.groupSessionsByDay(filteredSessions)
    }

    private var activeDetail: CanonicalSession? {
        if let detail = sessionController.selectedSessionDetail {
            return detail
        }
        guard let selectedID = sessionController.selectedSessionID else { return nil }
        return sessionController.sessions.first { $0.globalID == selectedID }
    }

    private var offlineRemoteCount: Int {
        sessionConfig.pairedNodes.filter { $0.enabled && sessionController.nodeStates[$0.nodeID]?.connectionStatus == .offline }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            if !sessionController.gatewayRunning {
                AIHubBanner(
                    tone: .check,
                    symbol: "exclamationmark.triangle",
                    title: L("本地检索网关未开启"),
                    subtitle: L("Agent 调用 prism-sessions 时会回退为直接读库，跨设备实时查询不可用。")
                ) {
                    Button(L("启动网关")) {
                        sessionController.setGatewayManuallyRunning(true)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 6)
            } else if offlineRemoteCount > 0 {
                AIHubBanner(
                    tone: .check,
                    symbol: "server.rack",
                    title: L("%ld 台设备离线", offlineRemoteCount),
                    subtitle: L("来自离线设备的会话显示为本地缓存，恢复连接后自动增量同步。")
                ) {
                    Button(L("查看设备")) {
                        onGoToDevices()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 6)
            }

            HStack(spacing: 0) {
                sessionListColumn
                    .frame(width: 340)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(PrismColors.borderSubtle).frame(width: 0.5).ignoresSafeArea()
                    }

                detailPane
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase)
            }
        }
        .background(PrismColors.surfaceBase)
        .onAppear {
            ui.renderMarkdown = sessionConfig.defaultRenderMarkdown
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.focusSearchNotification)) { _ in
            searchFocused = true
        }
        .onChange(of: sessionController.selectedSessionID) {
            if !ui.expandedTurnIndices.isEmpty { ui.expandedTurnIndices = [] }
            if ui.visibleTurnCount != AISessionController.initialVisibleTurnWindow {
                ui.visibleTurnCount = AISessionController.initialVisibleTurnWindow
            }
            if ui.showAllFiles { ui.showAllFiles = false }
            if ui.outlineResponse != nil { ui.outlineResponse = nil }
            if ui.detailTab == .outline, let id = sessionController.selectedSessionID {
                loadOutline(for: id)
            }
        }
        .onChange(of: ui.detailTab) { _, tab in
            if tab == .outline, let id = sessionController.selectedSessionID {
                loadOutline(for: id)
            }
        }
        .onChange(of: sessionController.searchQuery) {
            ui.searchDebounceTask?.cancel()
            ui.searchDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                await sessionController.queryOnly()
            }
        }
        .onChange(of: sessionConfig.defaultRenderMarkdown) {
            ui.renderMarkdown = sessionConfig.defaultRenderMarkdown
        }
        .onDisappear {
            ui.searchDebounceTask?.cancel()
            ui.searchDebounceTask = nil
        }
    }

    // MARK: - List Column

    private var sessionListColumn: some View {
        let groups = groupedSessions
        let deviceCount = sessionConfig.pairedNodes.count + 1
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                PrismSearchField(
                    text: $sessionController.searchQuery,
                    placeholder: L("搜索会话、项目或代码片段"),
                    isLoading: sessionController.isSyncing || sessionController.isQuerying,
                    shortcutHint: "⌘F",
                    onSubmit: {
                        ui.searchDebounceTask?.cancel()
                        Task { await sessionController.queryOnly() }
                    },
                    onClear: {
                        ui.searchDebounceTask?.cancel()
                        Task { await sessionController.queryOnly() }
                    },
                    focus: $searchFocused
                )

                AIHubSegmentedControl(
                    selection: Binding(
                        get: { sessionController.selectedDaysFilter },
                        set: { days in
                            sessionController.selectedDaysFilter = days
                            Task { await sessionController.queryOnly() }
                        }
                    ),
                    options: [
                        AIHubSegmentOption(value: 0, title: L("全部")),
                        AIHubSegmentOption(value: 1, title: L("今天")),
                        AIHubSegmentOption(value: 7, title: L("7 天")),
                        AIHubSegmentOption(value: 30, title: L("30 天")),
                    ],
                    compact: true,
                    fillWidth: true
                )

                FlowChipWrap(horizontalSpacing: 5, verticalSpacing: 5) {
                    deviceFilterMenu
                    toolFilterMenu
                    projectFilterMenu
                    if vaultReady {
                        distillStatusFilterMenu
                    }
                }

                Text(L("%ld 条结果 · 跨 %ld 台设备", filteredSessions.count, deviceCount))
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 2)
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 8)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            if groups.isEmpty {
                AIHubEmptyState(
                    symbol: "magnifyingglass",
                    title: sessionController.searchQuery.isEmpty
                        ? L("当前筛选下没有会话")
                        : L("没有匹配「%@」的会话", sessionController.searchQuery),
                    subtitle: L("试试调整时间范围、设备或工具筛选")
                ) {
                    Button(L("清除筛选")) {
                        sessionController.searchQuery = ""
                        sessionController.selectedDaysFilter = 0
                        sessionController.selectedNodeFilter = "all"
                        sessionController.selectedToolFilter = "all"
                        sessionController.selectedProjectFilter = "all"
                        ui.distillFilter = "all"
                        Task { await sessionController.queryOnly() }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups, id: \.key) { group in
                            Section {
                                ForEach(group.items, id: \.globalID) { session in
                                    sessionRow(session)
                                }
                            } header: {
                                Text(group.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 10)
                                    .padding(.bottom, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(PrismColors.surfaceCard)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private var deviceFilterMenu: some View {
        let current = sessionController.selectedNodeFilter
        let label: String = {
            if current == "all" { return L("设备") }
            if current == "local" { return L("本机") }
            return sessionConfig.pairedNodes.first { $0.nodeID == current }?.nodeName ?? current
        }()
        return filterDropdownMenu(label: label, active: current != "all") {
            Button(L("全部设备")) {
                sessionController.selectedNodeFilter = "all"
                Task { await sessionController.queryOnly() }
            }
            Divider()
            Button(L("本机")) {
                sessionController.selectedNodeFilter = "local"
                Task { await sessionController.queryOnly() }
            }
            ForEach(sessionConfig.pairedNodes) { node in
                Button(node.nodeName) {
                    sessionController.selectedNodeFilter = node.nodeID
                    Task { await sessionController.queryOnly() }
                }
            }
        }
    }

    private var toolFilterMenu: some View {
        let current = sessionController.selectedToolFilter
        let label = current == "all" ? L("工具") : AISessionToolCatalog.displayName(for: current)
        let stats = sessionController.toolStats.filter { $0.sessionCount > 0 || $0.detected }
        return filterDropdownMenu(label: label, active: current != "all") {
            Button(L("全部工具")) {
                sessionController.selectedToolFilter = "all"
                Task { await sessionController.queryOnly() }
            }
            if !stats.isEmpty {
                Divider()
                ForEach(stats) { stat in
                    Button("\(stat.displayName) (\(stat.sessionCount))") {
                        sessionController.selectedToolFilter = stat.tool
                        Task { await sessionController.queryOnly() }
                    }
                }
            }
        }
    }

    private var projectFilterMenu: some View {
        let current = sessionController.selectedProjectFilter
        let label = current == "all" ? L("项目") : current
        return filterDropdownMenu(label: label, active: current != "all") {
            Button(L("全部项目")) {
                sessionController.selectedProjectFilter = "all"
                Task { await sessionController.queryOnly() }
            }
            if !sessionController.availableProjects.isEmpty {
                Divider()
                ForEach(sessionController.availableProjects, id: \.self) { proj in
                    Button(proj) {
                        sessionController.selectedProjectFilter = proj
                        Task { await sessionController.queryOnly() }
                    }
                }
            }
        }
    }

    private var distillStatusFilterMenu: some View {
        let current = ui.distillFilter
        let label: String = {
            switch current {
            case "pending": L("未整理")
            case "proposed": L("已提炼")
            case "distilled": L("已整理")
            default: L("状态")
            }
        }()
        return filterDropdownMenu(label: label, active: current != "all") {
            Button(L("全部状态")) { ui.distillFilter = "all" }
            Divider()
            Button(L("未整理")) { ui.distillFilter = "pending" }
            Button(L("已提炼到收件箱")) { ui.distillFilter = "proposed" }
            Button(L("已整理进知识库")) { ui.distillFilter = "distilled" }
        }
    }

    private func filterDropdownMenu<Items: View>(label: String, active: Bool, @ViewBuilder items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            HoverReader { hovering in
                HStack(spacing: 3) {
                    Text(label)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(
                    active
                        ? PrismColors.onActionPrimary
                        : (hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                )
                .padding(.leading, 10)
                .padding(.trailing, 7)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            active
                                ? PrismColors.actionPrimary
                                : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                        )
                )
                .contentShape(Capsule(style: .continuous))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func sessionRow(_ session: CanonicalSession) -> some View {
        let isSelected = sessionController.selectedSessionID == session.globalID
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        let isRemoteOffline = session.nodeID != "local"
            && session.nodeID != sessionController.localNodeID
            && !session.nodeID.isEmpty
            && sessionController.nodeStates[session.nodeID]?.connectionStatus == .offline
        let link = vaultReady ? memoryController.memoryLink(for: session) : nil

        return Button {
            sessionController.selectSession(session.globalID)
        } label: {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(session.title.isEmpty ? L("未命名会话") : session.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(AIHubFormatter.clockString(fromMs: session.updatedAtMs))
                            .font(PrismTypography.numbers(11, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                    }

                    if !session.projectName.isEmpty || !session.gitBranch.isEmpty {
                        Text(session.gitBranch.isEmpty ? session.projectName : "\(session.projectName) · \(session.gitBranch)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        AIHubToolMark(tool: session.tool, size: .small)
                        Text(AISessionToolCatalog.displayName(for: session.tool))
                            .lineLimit(1)
                        if let orch = session.viaOrchestrator, !orch.isEmpty, orch.lowercased() != session.tool.lowercased() {
                            Text(L("经 %@", AISessionToolCatalog.displayName(for: orch)))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                        }
                        Text("·")
                        Text(session.nodeName.isEmpty ? L("本机") : session.nodeName)
                            .lineLimit(1)
                        if isRemoteOffline {
                            PrismBadgePill(
                                text: L("缓存"),
                                textColor: PrismColors.statusNeutralText,
                                bgTint: .secondary
                            )
                        }
                        Spacer(minLength: 4)
                        if let link {
                            AIHubDistillStateDot(link: link)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    shape.fill(isSelected
                               ? PrismColors.fillSecondary
                               : (hovering ? PrismColors.surfaceCardHover : Color.clear))
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let session = activeDetail {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    detailHeader(session)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    Spacer().frame(height: 16)
                    if vaultReady {
                        memoryLinkBanner(session)
                            .padding(.horizontal, 28)
                            .padding(.bottom, 12)
                    }
                    if !session.touchedFiles.isEmpty {
                        touchedFilesRow(session.touchedFiles)
                            .padding(.horizontal, 28)
                            .padding(.bottom, 12)
                    }
                    if ui.detailTab == .outline {
                        outlineView(session)
                            .padding(.horizontal, 28)
                            .padding(.bottom, 32)
                    } else {
                        turnsTimelineContent(session)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        } else if sessionController.selectedSessionID != nil && sessionController.isLoadingSessionDetail {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L("正在加载会话详情…"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            AIHubEmptyState(
                symbol: "bubble.left.and.text.bubble.right",
                title: L("选择一条会话"),
                subtitle: L("查看完整对话、提炼记忆或复制跨机接力 Prompt")
            )
        }
    }

    private func detailHeader(_ session: CanonicalSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                Text(verbatim: session.projectName.isEmpty ? session.projectPath : session.projectName)
                    .truncationMode(.middle)
                if !session.gitBranch.isEmpty {
                    Text("/").opacity(0.5)
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10))
                    Text(verbatim: session.gitBranch)
                        .truncationMode(.middle)
                }
            }
            .font(PrismTypography.monospaced(11))
            .foregroundStyle(PrismColors.textTertiary)
            .lineLimit(1)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Text(session.title.isEmpty ? L("未命名会话") : session.title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(PrismColors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            FlowChipWrap(horizontalSpacing: 12, verticalSpacing: 4) {
                HStack(spacing: 4) {
                    AIHubToolMark(tool: session.tool, size: .small)
                    Text(AISessionToolCatalog.displayName(for: session.tool))
                        .lineLimit(1)
                    if let orch = session.viaOrchestrator, !orch.isEmpty, orch.lowercased() != session.tool.lowercased() {
                        Text(L("经 %@", AISessionToolCatalog.displayName(for: orch)))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: AIHubFormatter.platformSymbol(session.platform))
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(session.nodeName.isEmpty ? L("本机") : session.nodeName)
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left")
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("%ld 轮", session.turnCount))
                        .font(PrismTypography.numbers(12, weight: .regular))
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(AIHubFormatter.fullString(fromMs: session.updatedAtMs))
                        .lineLimit(1)
                }
                if !session.models.isEmpty {
                    Text(session.models.joined(separator: ", "))
                        .font(PrismTypography.monospaced(11))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(PrismColors.textSecondary)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if vaultReady {
                    Button {
                        onOpenDistillSheet(session, nil)
                    } label: {
                        Label(L("提炼到记忆"), systemImage: "sparkles")
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }

                Menu {
                    Text(L("跨机接力"))
                    Button(L("复制接力 Prompt（近 6 轮）")) {
                        let md = sessionController.exportHandoffMarkdown(for: session, lastTurns: 6)
                        AIHubFormatter.copy(md)
                        sessionController.showToast(L("已复制接力 Prompt · 近 6 轮"), symbol: "doc.on.doc")
                    }
                    Button(L("复制接力 Prompt（全部 %ld 轮）", session.turnCount)) {
                        let md = sessionController.exportHandoffMarkdown(for: session, lastTurns: 0)
                        AIHubFormatter.copy(md)
                        sessionController.showToast(L("已复制接力 Prompt · 全部回合"), symbol: "doc.on.doc")
                    }
                    Divider()
                    Button(L("复制 L2 大纲")) {
                        guard !ui.isCopyingOutline else { return }
                        ui.isCopyingOutline = true
                        Task {
                            defer { ui.isCopyingOutline = false }
                            if let outline = await sessionController.outline(for: session.globalID) {
                                let lines = outline.outline.map { "#\($0.turnIndex) \($0.userPreview) -> \($0.assistantPreview)" }
                                AIHubFormatter.copy(lines.joined(separator: "\n"))
                                sessionController.showToast(L("已复制 L2 大纲"), symbol: "doc.on.doc")
                            }
                        }
                    }
                    Button(L("复制 CLI 命令")) {
                        let cmd = "prism-sessions handoff \(session.globalID) --last-turns 6"
                        AIHubFormatter.copy(cmd)
                        sessionController.showToast(L("已复制 prism-sessions handoff 命令"), symbol: "terminal")
                    }
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 5) {
                            if ui.isCopyingOutline {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.7)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(L("接力"))
                                .font(.system(size: 12, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(PrismColors.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule(style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                        .overlay(Capsule(style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                        .contentShape(Capsule(style: .continuous))
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()

                Button {
                    let md = sessionController.exportMarkdown(for: session)
                    AIHubFormatter.copy(md)
                    sessionController.showToast(L("已复制整理版 Markdown"), symbol: "doc.on.doc")
                } label: {
                    Label("Markdown", systemImage: "doc.on.doc")
                }
                .buttonStyle(.prism(.quiet, size: .small))

                Button {
                    if !AIHubFormatter.revealInFinder(session.projectPath) {
                        sessionController.showToast(L("项目路径在本机不存在"), symbol: "exclamationmark.triangle", isError: true)
                    }
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .disabled(session.projectPath.isEmpty)
                .help(L("在访达显示项目"))
                .accessibilityLabel(L("在访达显示项目"))

                Spacer()

                AIHubSegmentedControl(
                    selection: $ui.detailTab,
                    options: [
                        AIHubSegmentOption(value: .chat, title: L("对话")),
                        AIHubSegmentOption(value: .outline, title: L("大纲")),
                    ],
                    compact: true
                )
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .background {
            ZStack {
                PrismColors.surfaceBase
                AIHubTitlebarDragArea()
            }
        }
    }

    @ViewBuilder
    private func memoryLinkBanner(_ session: CanonicalSession) -> some View {
        let link = memoryController.memoryLink(for: session)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 10) {
            switch link.status {
            case .pending:
                Image(systemName: "sparkles")
                    .font(.system(size: 13))
                    .foregroundStyle(PrismColors.statusInfoText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("尚未整理"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("下次「今日整理」时由 Agent 读取这条会话；也可以先手动提炼要点。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Button(L("提炼要点")) {
                    onOpenDistillSheet(session, nil)
                }
                .buttonStyle(.prism(.quiet, size: .small))

            case .proposed:
                Image(systemName: "tray")
                    .font(.system(size: 13))
                    .foregroundStyle(PrismColors.statusCheckText)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("已提炼 %ld 条到收件箱", link.inboxItemIDs.count))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    FlowChipWrap {
                        ForEach(link.inboxItemIDs, id: \.self) { itemID in
                            let itemTitle = memoryController.inboxItems.first { $0.id == itemID }?.title ?? itemID
                            AIHubLinkChip(title: itemTitle) {
                                onOpenInboxItem(itemID)
                            }
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            case .distilled:
                Image(systemName: "book.closed")
                    .font(.system(size: 13))
                    .foregroundStyle(PrismColors.statusSafeText)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("已整理进知识库"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    if !link.linkedNotePaths.isEmpty {
                        FlowChipWrap {
                            ForEach(Array(link.linkedNotePaths.enumerated()), id: \.element) { idx, path in
                                let title = idx < link.linkedNoteTitles.count ? link.linkedNoteTitles[idx] : path
                                AIHubLinkChip(title: title) {
                                    onOpenNote(path)
                                }
                            }
                        }
                    } else {
                        Text(L("已纳入日水位线整理范围"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5).allowsHitTesting(false))
    }

    private func touchedFilesRow(_ files: [String]) -> some View {
        let shown = ui.showAllFiles ? files : Array(files.prefix(3))
        return FlowChipWrap(spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                Text(L("涉及文件 %ld", files.count))
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.trailing, 4)

            ForEach(shown, id: \.self) { file in
                let short = AIHubFormatter.shortFilePath(file, maxComponents: 2)
                Text(verbatim: short.isEmpty ? file : short)
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(PrismColors.fillSecondary))
                    .help(file)
            }

            if files.count > 3 {
                AIHubCardLinkButton(title: ui.showAllFiles ? L("收起") : L("展开其余 %ld 个", files.count - 3)) {
                    ui.showAllFiles.toggle()
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func outlineView(_ session: CanonicalSession) -> some View {
        AIHubCard {
            AIHubCardHeader(
                title: L("L2 大纲"),
                subtitle: L("与 prism-sessions outline 输出一致 · %ld 轮", session.turnCount)
            )
            if ui.isLoadingOutline {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(L("正在生成大纲…"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .padding(16)
            } else if let outline = ui.outlineResponse, !outline.outline.isEmpty {
                ForEach(Array(outline.outline.enumerated()), id: \.element.id) { idx, row in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        Text(String(format: "%02d", row.turnIndex))
                            .font(PrismTypography.monospaced(11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.userPreview.isEmpty ? L("第 %ld 轮", row.turnIndex) : row.userPreview)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(2)
                            if !row.assistantPreview.isEmpty {
                                Text(row.assistantPreview)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        Text(L("%ld 工具", row.toolCount))
                            .font(.system(size: 11))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            } else {
                Text(L("暂无大纲数据"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(16)
            }
        }
    }

    @ViewBuilder
    private func turnsTimelineContent(_ session: CanonicalSession) -> some View {
        if session.turns.isEmpty {
            if sessionController.isLoadingSessionDetail {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L("正在加载会话详情…"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .padding(.horizontal, 28)
                .padding(.bottom, 32)
            } else {
                AIHubEmptyState(
                    symbol: "text.bubble",
                    title: L("正在加载对话详情或该会话无文本回合")
                )
                .frame(minHeight: 160)
                .padding(.horizontal, 28)
                .padding(.bottom, 32)
            }
        } else {
            let visibleTurns = Array(session.turns.prefix(ui.visibleTurnCount))
            let remaining = session.turns.count - visibleTurns.count
            ForEach(visibleTurns, id: \.turnIndex) { turn in
                let isToolsExpanded = sessionConfig.defaultExpandToolSummary
                    ? !ui.expandedTurnIndices.contains(turn.turnIndex)
                    : ui.expandedTurnIndices.contains(turn.turnIndex)
                AISessionTurnCardView(
                    session: session,
                    turn: turn,
                    renderMarkdown: ui.renderMarkdown,
                    renderedBlocks: sessionController.selectedSessionRenderedTurns[turn.turnIndex],
                    isToolsExpanded: isToolsExpanded,
                    vaultReady: vaultReady,
                    onCopyTurn: {
                        let text = "User:\n\(turn.userText)\n\nAssistant:\n\(turn.assistantText)"
                        AIHubFormatter.copy(text)
                        sessionController.showToast(L("已复制第 %ld 轮", turn.turnIndex), symbol: "doc.on.doc")
                    },
                    onDistillTurn: {
                        onOpenDistillSheet(session, turn)
                    },
                    onHandoffFromTurn: {
                        let tail = session.turns.filter { $0.turnIndex >= turn.turnIndex }
                        let lines = tail.map { "### Turn \($0.turnIndex)\nUser: \($0.userText)\n\nAssistant: \($0.assistantText)" }
                        AIHubFormatter.copy(lines.joined(separator: "\n\n---\n\n"))
                        sessionController.showToast(L("已复制从第 %ld 轮起的接力 Prompt", turn.turnIndex), symbol: "doc.on.doc")
                    },
                    onCopyCode: { code in
                        AIHubFormatter.copy(code)
                        sessionController.showToast(L("已复制代码块"), symbol: "doc.on.doc")
                    },
                    onToggleTools: {
                        if ui.expandedTurnIndices.contains(turn.turnIndex) {
                            ui.expandedTurnIndices.remove(turn.turnIndex)
                        } else {
                            ui.expandedTurnIndices.insert(turn.turnIndex)
                        }
                    }
                )
                .padding(.horizontal, 28)
                .padding(.bottom, remaining > 0 ? 10 : (turn.turnIndex == visibleTurns.last?.turnIndex ? 32 : 10))
            }

            if remaining > 0 {
                HStack(spacing: 8) {
                    Button(L("加载更多（剩余 %ld 轮）", remaining)) {
                        let nextCount = min(session.turns.count, ui.visibleTurnCount + AISessionController.initialVisibleTurnWindow)
                        ui.visibleTurnCount = nextCount
                        sessionController.ensureRenderedMarkdown(for: session.globalID, upToTurnCount: nextCount)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Button(L("显示全部")) {
                        let fullCount = session.turns.count
                        ui.visibleTurnCount = fullCount
                        sessionController.ensureRenderedMarkdown(for: session.globalID, upToTurnCount: fullCount)
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.top, 6)
                .padding(.bottom, 32)
                .onAppear {
                    let nextCount = min(session.turns.count, ui.visibleTurnCount + AISessionController.initialVisibleTurnWindow)
                    guard nextCount > ui.visibleTurnCount else { return }
                    sessionController.ensureRenderedMarkdown(for: session.globalID, upToTurnCount: nextCount)
                }
            }
        }
    }

    private func loadOutline(for globalID: String) {
        ui.isLoadingOutline = true
        Task {
            let res = await sessionController.outline(for: globalID)
            if sessionController.selectedSessionID == globalID {
                ui.outlineResponse = res
            }
            ui.isLoadingOutline = false
        }
    }
}

private struct AISessionTurnCardView: View {
    let session: CanonicalSession
    let turn: CanonicalTurn
    let renderMarkdown: Bool
    let renderedBlocks: [AISessionRenderedMarkdownBlock]?
    let isToolsExpanded: Bool
    let vaultReady: Bool
    let onCopyTurn: () -> Void
    let onDistillTurn: () -> Void
    let onHandoffFromTurn: () -> Void
    let onCopyCode: (String) -> Void
    let onToggleTools: () -> Void

    @StateObject private var hoverState = HoverState()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L("第 %ld 轮", turn.turnIndex))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textSecondary)
                if turn.timestampMs > 0 {
                    Text(AIHubFormatter.clockString(fromMs: turn.timestampMs))
                        .font(PrismTypography.numbers(11, weight: .regular))
                        .foregroundStyle(PrismColors.textTertiary)
                }
                Spacer()
                AISessionTurnCardActionsView(
                    hoverState: hoverState,
                    vaultReady: vaultReady,
                    onCopyTurn: onCopyTurn,
                    onDistillTurn: onDistillTurn,
                    onHandoffFromTurn: onHandoffFromTurn
                )
            }

            if !turn.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "person")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(PrismColors.fillSecondary))
                        .padding(.top, 1)
                    Text(turn.userText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
            }

            if !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PrismColors.onActionPrimary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(PrismColors.actionPrimary))
                        .padding(.top, 1)

                    Group {
                        if renderMarkdown {
                            AISessionMarkdownView(
                                markdown: turn.assistantText,
                                renderedBlocks: renderedBlocks,
                                onCopyCode: onCopyCode
                            )
                        } else {
                            Text(turn.assistantText)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
            }

            if !turn.toolSummary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: onToggleTools) {
                        HStack(spacing: 4) {
                            Image(systemName: isToolsExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text(L("%ld 个工具调用", turn.toolSummary.count))
                                .font(.system(size: 11.5))
                        }
                        .foregroundStyle(PrismColors.textTertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(PrismColors.fillSecondary.opacity(0.6)))
                    }
                    .buttonStyle(.plain)

                    if isToolsExpanded {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(turn.toolSummary.enumerated()), id: \.offset) { _, line in
                                Text(verbatim: line)
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                    }
                }
                .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5).allowsHitTesting(false))
        .onHover { inside in
            if hoverState.isHovered != inside {
                hoverState.isHovered = inside
            }
        }
    }
}

private struct AISessionTurnCardActionsView: View {
    @ObservedObject var hoverState: HoverState
    let vaultReady: Bool
    let onCopyTurn: () -> Void
    let onDistillTurn: () -> Void
    let onHandoffFromTurn: () -> Void

    private var visible: Bool {
        #if DEBUG
        if HoverState.previewAll { return true }
        #endif
        return hoverState.isHovered
    }

    var body: some View {
        HStack(spacing: 2) {
            iconButton(symbol: "doc.on.doc", help: L("复制本轮"), action: onCopyTurn)
            if vaultReady {
                iconButton(symbol: "sparkles", help: L("提炼此轮到记忆"), action: onDistillTurn)
            }
            iconButton(symbol: "arrow.triangle.2.circlepath", help: L("从这里接力"), action: onHandoffFromTurn)
        }
        .opacity(visible ? 1 : 0.001)
        .animation(.easeOut(duration: 0.12), value: visible)
    }

    private func iconButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HoverReader { hovering in
                Image(systemName: symbol)
                    .font(.system(size: 11.5))
                    .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                            .fill(hovering ? PrismColors.fillSecondaryHover : Color.clear)
                    )
            }
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
