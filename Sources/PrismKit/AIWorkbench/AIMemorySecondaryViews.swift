// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIMemoryInboxUIState: ObservableObject {
    @Published var sourceFilter = ""
    @Published var showBatches = true
    @Published var editingItem: AIMemoryStagingItem?
    @Published var editTitle = ""
    @Published var editContent = ""
}

@MainActor
private final class AIMemorySessionsUIState: ObservableObject {
    @Published var searchText = ""
    @Published var daysFilter = 0
    @Published var isInspectorPresented = false
    @Published var inspectorTab: AISessionInspectorTab = .excerpt
    @Published var pendingDisableTool: AISessionSource?
}

@MainActor
private final class AIMemoryBridgeUIState: ObservableObject {
    @Published var showPhase4 = false
}

enum AISessionInspectorTab: String, CaseIterable, Identifiable, Sendable {
    case excerpt
    case handoff

    var id: Self { self }

    var title: String {
        switch self {
        case .excerpt: L("摘录预览")
        case .handoff: L("交接包")
        }
    }
}

// MARK: - Tab 3: Staging Inbox + 30-Day Sync Batches

struct AIMemoryInboxTabView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AIMemoryInboxUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var filteredItems: [AIMemoryStagingItem] {
        if ui.sourceFilter.isEmpty { return controller.memoryStagingItems }
        return controller.memoryStagingItems.filter { $0.sourceKind == ui.sourceFilter }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach([("", L("全部")), ("mcp_propose", L("MCP 提案")), ("lan_sync", L("局域网同步")), ("llm_distill", L("闲时提炼"))], id: \.0) { pair in
                    PrismChipButton(
                        title: pair.1,
                        size: .regular,
                        tint: .accentColor,
                        isSelected: ui.sourceFilter == pair.0
                    ) {
                        ui.sourceFilter = pair.0
                    }
                }
                Spacer()
                Text(L("待审 %ld 条", filteredItems.count))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    if filteredItems.isEmpty {
                        Text(L("收件箱为空。所有来自 MCP、局域网或后台提炼的提案都会先在这里等待您审核。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(24)
                            .frame(maxWidth: .infinity)
                    } else {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Rectangle().fill(palette.divider).frame(height: 0.5)
                            }
                            stagingRow(item)
                        }
                    }

                    Rectangle().fill(palette.divider).frame(height: 0.5).padding(.top, 8)
                    DisclosureGroup(isExpanded: $ui.showBatches) {
                        if controller.memorySyncBatches.isEmpty {
                            Text(L("近 30 天暂无直接合并的同步批次。"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(controller.memorySyncBatches) { batch in
                                HStack(spacing: 8) {
                                    Text("#\(batch.batchID.prefix(6))")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(String(batch.fromPeer.prefix(8)))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(L("%ld 条", batch.itemCount))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if batch.rolledBackAt != nil {
                                        Text(L("已撤销"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Button(L("撤销此批次")) {
                                            Task { await controller.rollbackSyncBatch(batch.batchID) }
                                        }
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    } label: {
                        Text(L("最近 30 天同步批次（直接合并可回滚）"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.vertical, 12)
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(item: $ui.editingItem) { item in
            VStack(alignment: .leading, spacing: 10) {
                Text(L("编辑并批准提案")).font(.headline)
                TextField(L("标题"), text: $ui.editTitle).textFieldStyle(.roundedBorder)
                TextEditor(text: $ui.editContent).font(.system(size: 12)).frame(minHeight: 120)
                HStack {
                    Spacer()
                    Button(L("取消")) { ui.editingItem = nil }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("批准并入库")) {
                        Task {
                            await controller.decideStaging(id: item.stagingID, action: "edit_and_approve", editedTitle: ui.editTitle, editedContent: ui.editContent)
                            ui.editingItem = nil
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 480)
        }
    }

    private func stagingRow(_ item: AIMemoryStagingItem) -> some View {
        let risky = !item.riskFlags.isEmpty || item.lockedBlockConflict || item.clockDrift
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(stagingSourceBadge(item))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(item.sourceKind == "lan_sync" ? AIContrastColor.tealText(colorScheme) : AIContrastColor.primaryLinkText(colorScheme))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((item.sourceKind == "lan_sync" ? Color.teal : Color.blue).opacity(colorScheme == .dark ? 0.18 : 0.10)))
                Text(item.payloadTitle.isEmpty ? item.proposedOp : item.payloadTitle)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if risky {
                    Text(L("含风险提示"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                } else {
                    Text(L("零风险"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AIContrastColor.successText(colorScheme))
                }
            }
            if risky {
                HStack(spacing: 4) {
                    ForEach(item.riskFlags, id: \.self) { flag in
                        Text(flag)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.red.opacity(colorScheme == .dark ? 0.18 : 0.10)))
                    }
                }
            }
            Text(item.payloadContent)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(3)
            HStack(spacing: 8) {
                Spacer()
                Button(L("编辑")) {
                    ui.editTitle = item.payloadTitle
                    ui.editContent = item.payloadContent
                    ui.editingItem = item
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Button(L("拒绝")) {
                    Task { await controller.decideStaging(id: item.stagingID, action: "reject") }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Button(L("批准")) {
                    Task { await controller.decideStaging(id: item.stagingID, action: "approve") }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(.vertical, 10)
    }

    private func stagingSourceBadge(_ item: AIMemoryStagingItem) -> String {
        switch item.sourceKind {
        case "lan_sync":
            L("局域网 · %@", controller.syncPeerDisplayName(for: item.sourceRef))
        case "mcp_propose":
            L("MCP 提案")
        case "llm_distill":
            L("闲时提炼")
        default:
            item.sourceKind
        }
    }
}

// MARK: - Tab 4: Opt-In Cross-Tool Sessions + Context Handoff

struct AIMemorySessionsTabView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AIMemorySessionsUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var anySourceEnabled: Bool {
        controller.sessionSources.contains(where: \.enabled)
    }

    private var hasActiveFilter: Bool {
        !ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ui.daysFilter > 0
    }

    private var hasNeverScanned: Bool {
        controller.sessionSources.contains { src in
            src.enabled && (!src.isExportOnly || !src.exportPaths.isEmpty) && src.lastScanAt == nil
        }
    }

    private var onlyOpenBotWithoutPaths: Bool {
        let enabled = controller.sessionSources.filter(\.enabled)
        return !enabled.isEmpty && enabled.allSatisfy { $0.isExportOnly && $0.exportPaths.isEmpty }
    }

    private func triggerSessionSearch() {
        Task {
            await controller.searchSessions(
                query: ui.searchText,
                days: ui.daysFilter > 0 ? ui.daysFilter : nil
            )
        }
    }

    var body: some View {
        PrismInspectorSplit(isPresented: $ui.isInspectorPresented) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("数据源授权（默认全关，仅增量只读采集，严禁直读 openbot.db）："))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(controller.sessionSources) { src in
                                HStack(spacing: 4) {
                                    Toggle(src.displayName, isOn: Binding(
                                        get: { src.enabled },
                                        set: { val in
                                            if !val && src.indexedCount > 0 {
                                                ui.pendingDisableTool = src
                                            } else {
                                                Task { await controller.toggleSessionSource(toolID: src.toolID, enabled: val) }
                                            }
                                        }
                                    ))
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    if src.indexedCount > 0 {
                                        Text("\(src.indexedCount)")
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(palette.divider.opacity(0.6)))
                                    } else if !src.detected && !src.isExportOnly && src.indexedCount == 0 {
                                        Text(L("未检测到"))
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    if src.isExportOnly {
                                        Button(L("选择导出…")) {
                                            let panel = NSOpenPanel()
                                            panel.canChooseFiles = true
                                            panel.canChooseDirectories = true
                                            panel.allowsMultipleSelection = true
                                            if panel.runModal() == .OK {
                                                let paths = panel.urls.map(\.path)
                                                Task { await controller.toggleSessionSource(toolID: "openbot", enabled: true, exportPaths: paths) }
                                            }
                                        }
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                        if src.enabled && src.exportPaths.isEmpty {
                                            Text(L("请先选择导出文件"))
                                                .font(.system(size: 10))
                                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                                        }
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Rectangle().fill(palette.divider).frame(height: 0.5)

                HStack(spacing: 8) {
                    PrismSearchField(
                        text: $ui.searchText,
                        placeholder: L("搜索会话… 支持 @Claude @Codex @AGY"),
                        isLoading: controller.isScanningSessions,
                        onSubmit: { triggerSessionSearch() },
                        onClear: { triggerSessionSearch() }
                    )
                    .onChange(of: ui.searchText) { oldValue, newValue in
                        if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !oldValue.isEmpty {
                            triggerSessionSearch()
                        }
                    }
                    Button(L("搜索")) {
                        triggerSessionSearch()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Picker("", selection: $ui.daysFilter) {
                        Text(L("全部")).tag(0)
                        Text(L("今天")).tag(1)
                        Text(L("7 天")).tag(7)
                        Text(L("30 天")).tag(30)
                    }
                    .labelsHidden()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .fixedSize()
                    .onChange(of: ui.daysFilter) { _, _ in
                        triggerSessionSearch()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Rectangle().fill(palette.divider).frame(height: 0.5)

                if controller.isScanningSessions && controller.sessionHits.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Text(L("正在增量扫描已授权会话…"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !anySourceEnabled && controller.sessionHits.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "lock.shield")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text(L("所有外部会话源默认关闭。拨开上方任一工具开关即可开始本地只读检索，OpenBot 仅支持手动导出。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if anySourceEnabled && controller.sessionHits.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: hasActiveFilter ? "magnifyingglass" : "doc.text.magnifyingglass")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        if hasActiveFilter {
                            Text(L("当前筛选条件下暂无匹配会话"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(L("可尝试清空关键词或放宽时间范围后重试。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 36)
                            Button(L("清空筛选")) {
                                ui.searchText = ""
                                ui.daysFilter = 0
                                triggerSessionSearch()
                            }
                            .buttonStyle(.bordered)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        } else if onlyOpenBotWithoutPaths {
                            Text(L("尚未选择 OpenBot 导出文件"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(L("点击上方「选择导出…」选取 Markdown 或 JSON 导出文件，严禁直读 openbot.db。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 36)
                        } else {
                            Text(hasNeverScanned ? L("已授权工具尚未完成首次扫描") : L("已扫描已授权工具，暂未发现可索引会话"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(L("请确认对应工具在本机已有历史会话日志，或点击下方重新扫描。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 36)
                            Button(L("立即扫描")) {
                                Task { await controller.scanAuthorizedSessions() }
                            }
                            .buttonStyle(.bordered)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        if controller.isScanningSessions {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text(L("正在增量扫描已授权会话…"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            Rectangle().fill(palette.divider).frame(height: 0.5)
                        }
                        ScrollView(.vertical) {
                            VStack(spacing: 0) {
                                ForEach(Array(controller.sessionHits.enumerated()), id: \.element.id) { idx, hit in
                                    if idx > 0 {
                                        Rectangle().fill(palette.divider).frame(height: 0.5)
                                    }
                                    sessionRow(hit)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
        } inspector: {
            sessionInspector
        }
        .task {
            await controller.scanAuthorizedSessionsIfNeeded()
        }
        .sheet(item: $ui.pendingDisableTool) { src in
            VStack(alignment: .leading, spacing: 12) {
                Text(L("停止扫描 %@", src.displayName)).font(.headline)
                Text(L("原工具日志不会被修改。您可以选择保留或清空该工具的搜索缓存。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button(L("停止并清空缓存")) {
                        Task { await controller.toggleSessionSource(toolID: src.toolID, enabled: false, clearCache: true) }
                        ui.pendingDisableTool = nil
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Spacer()
                    Button(L("仅停止扫描")) {
                        Task { await controller.toggleSessionSource(toolID: src.toolID, enabled: false, clearCache: false) }
                        ui.pendingDisableTool = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 440)
        }
    }

    private func sessionRow(_ hit: AISessionSearchHit) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(hit.toolID)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(palette.nestedCardFill))
                    if !hit.project.isEmpty {
                        Text(hit.project)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.nestedCardFill))
                            .lineLimit(1)
                    }
                    Text(hit.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                }
                Text(hit.snippet)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(L("生成交接包")) {
                Task {
                    await controller.selectSession(hit.sessionID)
                    await controller.generateSessionHandoff(id: hit.sessionID)
                }
                ui.inspectorTab = .handoff
                ui.isInspectorPresented = true
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await controller.selectSession(hit.sessionID) }
            ui.inspectorTab = .excerpt
            ui.isInspectorPresented = true
        }
    }

    private var sessionInspector: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(controller.selectedSessionDetail?.title ?? L("会话详情"))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    ui.isInspectorPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            PrismSegmentedControl(
                items: AISessionInspectorTab.allCases,
                selection: $ui.inspectorTab,
                title: { $0.title },
                equalWidth: true
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if ui.inspectorTab == .excerpt, let detail = controller.selectedSessionDetail {
                        ForEach(detail.chunks) { chunk in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chunk.role).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                Text(chunk.content).font(.system(size: 12)).textSelection(.enabled)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                        }
                    } else if let h = controller.selectedSessionHandoff {
                        HStack {
                            Text(L("预算：%ld / 1,500 tok", h.tokenEstimate))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            Spacer()
                            Text(L("已脱敏"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(AIContrastColor.successText(colorScheme))
                        }
                        Text(verbatim: h.markdown)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                        HStack(spacing: 6) {
                            Button(L("复制交接包(MD)")) {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(h.markdown, forType: .string)
                                controller.showToast(L("已复制脱敏交接包"), symbol: "doc.on.doc", tint: .green)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                            Button(L("提炼决策进待审")) {
                                Task { await controller.promoteSessionToStaging(id: h.sessionID) }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    } else if let sid = controller.selectedSessionID {
                        Button(L("生成脱敏交接包")) {
                            Task { await controller.generateSessionHandoff(id: sid) }
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 340)
    }
}

// MARK: - Tab 5: Bridge & MCP + Collapsed Phase 4 Hint

struct AIMemoryBridgeTabView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AIMemoryBridgeUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("标准 Memory MCP 服务（prism-ai mcp-memory --stdio）"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(L("6 工具 3 层渐进式披露 · 按需拉起空闲 0 MB · 无需常开桌面端"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    ForEach(controller.memoryMCPTargets) { target in
                        HStack(spacing: 8) {
                            Text(target.name)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(target.configPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if target.readonly {
                                Button(L("复制配置片段")) {
                                    if let snip = controller.memoryMCPSnippets?.jsonSnippet {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(snip, forType: .string)
                                        controller.showToast(L("已复制脱敏 MCP 配置片段"), symbol: "doc.on.doc", tint: .green)
                                    }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            } else {
                                Text(target.installed ? L("已接入") : L("未接入"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(target.installed ? AIContrastColor.successText(colorScheme) : .secondary)
                                Button(target.installed ? L("移除…") : L("一键接入")) {
                                    Task { await controller.toggleMemoryMCPInstall(agentID: target.agentID, remove: target.installed) }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Rectangle().fill(palette.divider).frame(height: 0.5)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("指令文件定界托管块（仅读写 <!-- prism-ai:memory:begin/end -->）"))
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Toggle(L("附带决策依据（why）"), isOn: $controller.ruleIncludeWhy)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: controller.ruleIncludeWhy) { _, _ in
                                Task { await controller.refreshRuleBridgeTargets() }
                            }
                    }
                    ForEach(controller.ruleBridgeTargets) { target in
                        HStack(spacing: 8) {
                            Text(target.label)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(target.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if target.needsMigration {
                                Text(L("旧标记可迁移"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(AIContrastColor.warningText(colorScheme))
                            } else {
                                Text(target.status)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }

                Rectangle().fill(palette.divider).frame(height: 0.5)

                DisclosureGroup(isExpanded: $ui.showPhase4) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("默认全部关闭，不自动在后台建向量索引或提炼会话。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        if let hint = controller.phase4Hint,
                           (!hint.detectedEmbeddingModels.isEmpty || !hint.detectedDistillModels.isEmpty) {
                            Text(L("检测到可用候选模型：%@", (hint.detectedEmbeddingModels + hint.detectedDistillModels).joined(separator: ", ")))
                                .font(.system(size: 11.5))
                                .foregroundStyle(AIContrastColor.primaryLinkText(colorScheme))
                        }
                        if let wiki = controller.wikiBridgeStatus {
                            Text(L("Karpathy LLM Wiki 受护目录：%@", wiki.protectedRules.joined(separator: " · ")))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text(L("Phase 4 按需增强（默认关闭）"))
                        .font(.system(size: 12.5, weight: .semibold))
                }
            }
            .padding(16)
        }
    }
}

struct AIMemoryRuleDiffSheet: View {
    let preview: AIRuleBridgePreviewResponse
    let onCancel: () -> Void
    let onApply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("预览并写回托管记忆块")).font(.headline)
            Text(L("策略：自动生成 .bak.* 备份 → 同目录临时文件原子替换（区块外手写内容零改动）。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(preview.diffs) { d in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(d.path).font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                if d.needsMigration {
                                    Text(L("迁移 prismkit → prism-ai"))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                            Text(verbatim: d.diff.isEmpty ? L("无变更") : d.diff)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .frame(minHeight: 220, maxHeight: 360)
            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("备份并写入配置"), action: onApply)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 680)
    }
}
