// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum AIMemoryWorkbenchTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case inbox
    case search
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: L("概览与健康")
        case .inbox: L("收件箱")
        case .search: L("知识库检索")
        case .review: L("变更与红线")
        }
    }
}

@MainActor
private final class AIMemoryWorkbenchUIState: ObservableObject {
    @Published var activeTab: AIMemoryWorkbenchTab = .overview
    @Published var proposalKind: AIMemoryProposalKind = .fact
    @Published var proposalTitle: String = ""
    @Published var proposalContent: String = ""
    @Published var proposalWhy: String = ""
    @Published var isAddingProposal = false
    @Published var commitMessage: String = ""
    @Published var pushAfterCommit = false
    @Published var expandedLintSections: Set<String> = ["broken_link", "hot_over_limit"]
    var searchDebounceTask: Task<Void, Never>?
}

struct AIMemoryWorkbenchView: View {
    @ObservedObject var controller: AIMemoryController
    @Binding var config: AIMemoryConfig
    let onBackToSessions: () -> Void
    let onOpenMemorySettings: () -> Void
    let onOpenSession: (String) -> Void

    @StateObject private var ui = AIMemoryWorkbenchUIState()
    @Namespace private var tabNamespace

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                headerArea
                    .padding(.horizontal, PrismSpacing.xLarge)
                    .padding(.top, PrismSpacing.large)
                    .padding(.bottom, PrismSpacing.small)

                tabBar
                    .padding(.horizontal, PrismSpacing.xLarge)
                    .padding(.bottom, PrismSpacing.small)

                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                Group {
                    switch ui.activeTab {
                    case .overview:
                        overviewTab
                    case .inbox:
                        inboxTab
                    case .search:
                        searchTab
                    case .review:
                        reviewTab
                    }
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
        .background(PrismColors.surfaceBase)
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .onAppear {
            ui.pushAfterCommit = config.autoPushOnCommit
            controller.startIfNeeded()
            Task { await controller.refreshAll() }
        }
        .onChange(of: controller.searchQuery) {
            ui.searchDebounceTask?.cancel()
            ui.searchDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                await controller.runSearch()
            }
        }
        .onChange(of: controller.selectedLayer) {
            Task { await controller.runSearch() }
        }
        .onChange(of: controller.inboxFilterStatus) {
            Task { await controller.refreshStatusAndInbox() }
        }
        .onDisappear {
            ui.searchDebounceTask?.cancel()
            ui.searchDebounceTask = nil
        }
    }

    // MARK: - Header & Tabs

    private var headerArea: some View {
        HStack(alignment: .top, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                HStack(spacing: 8) {
                    Text(L("AI 记忆"))
                        .font(PrismTypography.pageTitle)
                        .foregroundStyle(PrismColors.textPrimary)

                    if let status = controller.status {
                        let health = status.lintHealth
                        PrismBadgePill(
                            text: health == "error" ? L("需修复") : (health == "warning" ? L("有提醒") : L("健康")),
                            textColor: health == "error" ? PrismColors.statusDangerText : (health == "warning" ? PrismColors.statusCheckText : PrismColors.statusSafeText),
                            bgTint: health == "error" ? .red : (health == "warning" ? .orange : .green),
                            density: .compact
                        )
                    }
                }

                Text(config.vaultPath.isEmpty ? L("尚未配置 LLM Wiki Vault 路径") : config.vaultPath)
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)

            Spacer(minLength: PrismSpacing.small)

            HStack(spacing: PrismSpacing.xSmall) {
                Button(action: onBackToSessions) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L("返回会话"))
                    }
                }
                .buttonStyle(.prism(.quiet, size: .regular))

                Button(action: onOpenMemorySettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.prism(.quiet, size: .regular, width: .square))
                .help(L("记忆设置"))
                .accessibilityLabel(L("记忆设置"))

                Button {
                    Task { await controller.reindex(forceFull: false) }
                } label: {
                    HStack(spacing: 5) {
                        if controller.isIndexing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(L("刷新索引"))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .disabled(controller.isIndexing)

                Button {
                    ui.activeTab = .overview
                    Task { await controller.runAgentDistillation(weekly: false) }
                } label: {
                    HStack(spacing: 5) {
                        if controller.isRunningAgent {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(L("今日整理"))
                    }
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(controller.isRunningAgent || config.vaultPath.isEmpty)
            }
        }
    }

    private var tabBar: some View {
        let trackShape = Capsule(style: .continuous)
        return HStack(spacing: 2) {
            ForEach(AIMemoryWorkbenchTab.allCases) { tab in
                let isSelected = ui.activeTab == tab
                Button {
                    withAnimation(PrismMotion.segment) {
                        ui.activeTab = tab
                    }
                    if tab == .review {
                        Task { await controller.refreshDiffAndVerify() }
                    } else if tab == .search {
                        Task { await controller.runSearch() }
                    }
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            if tab == .inbox, let count = controller.status?.pendingInboxCount, count > 0 {
                                Text("\(count)")
                                    .font(PrismTypography.numbers(10, weight: .semibold))
                                    .foregroundStyle(PrismColors.statusCheckText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(PrismColors.statusCheckFill))
                            }
                            if tab == .review, let dirty = controller.status?.gitDirtyCount, dirty > 0 {
                                Text("\(dirty)")
                                    .font(PrismTypography.numbers(10, weight: .semibold))
                                    .foregroundStyle(PrismColors.statusInfoText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(PrismColors.statusInfoFill))
                            }
                        }
                        .foregroundStyle(isSelected || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                trackShape
                                    .fill(PrismColors.surfaceRaised)
                                    .overlay(
                                        trackShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                            .allowsHitTesting(false)
                                    )
                                    .matchedGeometryEffect(id: "aiMemoryTab", in: tabNamespace)
                            }
                        }
                        .contentShape(trackShape)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(trackShape.fill(PrismColors.fillSecondary))
        .overlay(
            trackShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Tab 1: Overview & Health

    private var overviewTab: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                kpiStrip
                agentRunnerCard
                lintHealthCard
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(.horizontal, PrismSpacing.xLarge)
            .padding(.vertical, PrismSpacing.large)
            .frame(maxWidth: .infinity)
        }
    }

    private var kpiStrip: some View {
        let s = controller.status
        return HStack(spacing: PrismSpacing.small) {
            kpiCard(
                label: L("Vault 词条"),
                value: "\(s?.totalNotes ?? 0)",
                detail: L("Wiki %ld · 记忆 %ld", s?.countsByLayer["wiki"] ?? 0, s?.countsByLayer["memory"] ?? 0),
                tint: PrismColors.textPrimary
            )
            kpiCard(
                label: L("待编译收件箱"),
                value: "\(s?.pendingInboxCount ?? 0)",
                detail: L("AI propose 暂存"),
                tint: (s?.pendingInboxCount ?? 0) > 0 ? PrismColors.statusCheckText : PrismColors.textPrimary
            )
            kpiCard(
                label: L("未整理会话"),
                value: "\(s?.undistilledSessionCount ?? 0)",
                detail: L("自上次水位线起"),
                tint: (s?.undistilledSessionCount ?? 0) > 0 ? PrismColors.statusInfoText : PrismColors.textPrimary
            )
            kpiCard(
                label: L("hot.md 行数"),
                value: "\(s?.hotLineCount ?? 0)/\(config.hotMaxLines)",
                detail: (s?.hotLineCount ?? 0) > config.hotMaxLines ? L("超出上限") : L("符合精简规范"),
                tint: (s?.hotLineCount ?? 0) > config.hotMaxLines ? PrismColors.statusDangerText : PrismColors.statusSafeText
            )
        }
    }

    private func kpiCard(label: String, value: String, detail: String, tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textSecondary)
            Text(value)
                .font(PrismTypography.numbers(22, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
            Text(detail)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5).allowsHitTesting(false))
    }

    private var agentRunnerCard: some View {
        SettingsCard(title: L("外部 Agent 记忆整理")) {
            VStack(alignment: .leading, spacing: PrismSpacing.small) {
                HStack(spacing: PrismSpacing.small) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("编译执行器（零内置 API 费用）"))
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("复用本机已登录 CLI（Claude Code / Codex / Gemini），仅消费 PrismKit 浓缩原料包"))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Picker("", selection: $config.agentRunnerPreset) {
                        ForEach(AIMemoryRunnerPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 148)
                }

                HStack(spacing: PrismSpacing.xSmall) {
                    Button {
                        Task { await controller.runAgentDistillation(weekly: false) }
                    } label: {
                        Label(L("运行今日整理"), systemImage: "play.fill")
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                    .disabled(controller.isRunningAgent || config.vaultPath.isEmpty)

                    Button {
                        Task { await controller.runAgentDistillation(weekly: true) }
                    } label: {
                        Label(L("运行每周升维"), systemImage: "calendar")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(controller.isRunningAgent || config.vaultPath.isEmpty)

                    Button {
                        controller.copyAgentPrompt(weekly: false)
                    } label: {
                        Label(L("复制反重力指令"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.prism(.soft, size: .small))

                    if controller.isRunningAgent {
                        Spacer(minLength: 0)
                        Button {
                            controller.cancelAgentRun()
                        } label: {
                            Label(L("停止"), systemImage: "stop.fill")
                        }
                        .buttonStyle(.prism(.destructive, size: .small))
                    } else if let code = controller.lastRunnerExitCode {
                        Spacer(minLength: 0)
                        PrismBadgePill(
                            text: code == 0 ? L("已完成") : L("退出码 %ld", code),
                            textColor: code == 0 ? PrismColors.statusSafeText : PrismColors.statusDangerText,
                            bgTint: code == 0 ? .green : .red,
                            density: .compact
                        )
                    }
                }

                if !controller.runnerLog.isEmpty || controller.isRunningAgent {
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(controller.runnerLog.isEmpty ? L("正在准备原料包并启动外部 Agent…") : controller.runnerLog)
                            .font(PrismTypography.monospaced(11))
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 180)
                    .background(
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .fill(PrismColors.surfaceBase)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
                }
            }
            .padding(PrismSpacing.small)
        }
    }

    private var lintHealthCard: some View {
        let lint = controller.lintReport
        return SettingsCard(title: L("Vault 确定性体检（0 Token）")) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: PrismSpacing.small) {
                    Text(L("机械规则巡检：未摄入原料、断链、孤立页、未入索引、Frontmatter 缺字段与 hot.md 行数"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    Button(L("重新体检")) {
                        Task { await controller.runLint() }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.vertical, 10)

                SettingsCardDivider()

                if let lint {
                    lintRow(title: L("未摄入 00-Raw/"), count: lint.unprocessedRaw.count, severity: lint.unprocessedRaw.isEmpty ? "ok" : "warning", items: lint.unprocessedRaw, sectionKey: "raw")
                    SettingsCardDivider()
                    lintRow(title: L("失效双向链接"), count: lint.brokenLinks.count, severity: lint.brokenLinks.isEmpty ? "ok" : "error", items: lint.brokenLinks.map { "\($0.path) — \($0.message)" }, sectionKey: "broken_link")
                    SettingsCardDivider()
                    lintRow(title: L("孤立 Wiki 词条"), count: lint.orphanNotes.count, severity: lint.orphanNotes.isEmpty ? "ok" : "warning", items: lint.orphanNotes, sectionKey: "orphan")
                    SettingsCardDivider()
                    lintRow(title: L("未收录到 index.md"), count: lint.unindexedWiki.count, severity: lint.unindexedWiki.isEmpty ? "ok" : "warning", items: lint.unindexedWiki, sectionKey: "unindexed")
                    SettingsCardDivider()
                    lintRow(title: L("Frontmatter 不完整"), count: lint.missingFrontmatter.count, severity: lint.missingFrontmatter.isEmpty ? "ok" : "warning", items: lint.missingFrontmatter.map { "\($0.path) (\($0.detail))" }, sectionKey: "fm")
                    SettingsCardDivider()
                    lintRow(title: L("低置信度待复核"), count: lint.lowConfidence.count, severity: "info", items: lint.lowConfidence, sectionKey: "lowconf")
                } else {
                    Text(L("尚未生成体检结果"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textTertiary)
                        .padding(PrismSpacing.small)
                }
            }
        }
    }

    private func lintRow(title: String, count: Int, severity: String, items: [String], sectionKey: String) -> some View {
        let isExpanded = ui.expandedLintSections.contains(sectionKey) && !items.isEmpty
        let badgeColor: Color = severity == "error" ? PrismColors.statusDangerText : (severity == "warning" ? PrismColors.statusCheckText : (severity == "info" ? PrismColors.statusInfoText : PrismColors.statusSafeText))
        let bgTint: Color = severity == "error" ? .red : (severity == "warning" ? .orange : (severity == "info" ? .blue : .green))
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                guard !items.isEmpty else { return }
                if ui.expandedLintSections.contains(sectionKey) {
                    ui.expandedLintSections.remove(sectionKey)
                } else {
                    ui.expandedLintSections.insert(sectionKey)
                }
            } label: {
                HStack(spacing: PrismSpacing.small) {
                    Image(systemName: items.isEmpty ? "checkmark.circle" : (isExpanded ? "chevron.down" : "chevron.right"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(items.isEmpty ? PrismColors.statusSafeText : PrismColors.textTertiary)
                        .frame(width: 14)
                    Text(title)
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer()
                    PrismBadgePill(
                        text: "\(count)",
                        textColor: badgeColor,
                        bgTint: bgTint,
                        density: .compact,
                        monospacedDigits: true
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(items.prefix(30), id: \.self) { line in
                        Text(line)
                            .font(PrismTypography.monospaced(11))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(2)
                    }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, 9)
    }

    // MARK: - Tab 2: Staging Inbox

    private var inboxTab: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                SettingsCard(title: L("新增暂存条目")) {
                    VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
                        HStack(spacing: PrismSpacing.xSmall) {
                            Picker("", selection: $ui.proposalKind) {
                                ForEach(AIMemoryProposalKind.allCases) { k in
                                    Text(k.title).tag(k)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 120)

                            TextField(L("标题（例如：SQLite FTS5 中文 bigram 约定）"), text: $ui.proposalTitle)
                                .textFieldStyle(.roundedBorder)
                        }
                        TextField(L("正文内容…"), text: $ui.proposalContent, axis: .vertical)
                            .lineLimit(2...5)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: PrismSpacing.xSmall) {
                            TextField(L("原因/出处（可选）"), text: $ui.proposalWhy)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                guard !ui.isAddingProposal else { return }
                                ui.isAddingProposal = true
                                Task {
                                    let ok = await controller.proposeItem(
                                        kind: ui.proposalKind,
                                        title: ui.proposalTitle,
                                        content: ui.proposalContent,
                                        why: ui.proposalWhy
                                    )
                                    if ok {
                                        ui.proposalTitle = ""
                                        ui.proposalContent = ""
                                        ui.proposalWhy = ""
                                    }
                                    ui.isAddingProposal = false
                                }
                            } label: {
                                Text(L("加入收件箱"))
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                            .disabled(ui.isAddingProposal || ui.proposalTitle.trimmingCharacters(in: .whitespaces).isEmpty || ui.proposalContent.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    .padding(PrismSpacing.small)
                }

                HStack(spacing: PrismSpacing.xSmall) {
                    Text(L("暂存队列"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer()
                    Picker("", selection: $controller.inboxFilterStatus) {
                        Text(L("待处理")).tag("pending")
                        Text(L("已归档")).tag("applied")
                        Text(L("已忽略")).tag("discarded")
                        Text(L("全部")).tag("all")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }

                if controller.inboxItems.isEmpty {
                    SettingsCard {
                        Text(L("当前筛选下暂无收件箱条目。其他 AI 工具在干活时可调用 `prism-memory propose` 零摩擦投递。"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                            .padding(PrismSpacing.medium)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ForEach(controller.inboxItems) { item in
                        inboxItemCard(item)
                    }
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(.horizontal, PrismSpacing.xLarge)
            .padding(.vertical, PrismSpacing.large)
            .frame(maxWidth: .infinity)
        }
    }

    private func inboxItemCard(_ item: AIMemoryInboxItem) -> some View {
        let kindTitle = AIMemoryProposalKind(rawValue: item.kind)?.title ?? item.kind
        let statusObj = AIMemoryInboxStatus(rawValue: item.status) ?? .pending
        return SettingsCard {
            VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
                HStack(spacing: 6) {
                    PrismBadgePill(
                        text: kindTitle,
                        textColor: PrismColors.statusInfoText,
                        bgTint: .blue,
                        density: .compact
                    )
                    Text(item.title)
                        .font(PrismTypography.headline)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    PrismBadgePill(
                        text: statusObj.title,
                        textColor: statusObj == .pending ? PrismColors.statusCheckText : (statusObj == .applied ? PrismColors.statusSafeText : PrismColors.statusNeutralText),
                        bgTint: statusObj == .pending ? .orange : (statusObj == .applied ? .green : .secondary),
                        density: .compact
                    )
                }

                Text(item.content)
                    .font(PrismTypography.body)
                    .foregroundStyle(PrismColors.textPrimary)
                    .textSelection(.enabled)

                if !item.why.isEmpty || !item.project.isEmpty || !item.sessionGlobalID.isEmpty {
                    HStack(spacing: 10) {
                        if !item.why.isEmpty {
                            Text(L("原因：%@", item.why))
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                        if !item.project.isEmpty {
                            Text(L("项目：%@", item.project))
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        if !item.sessionGlobalID.isEmpty {
                            Button {
                                onOpenSession(item.sessionGlobalID)
                            } label: {
                                Label(L("关联会话"), systemImage: "arrow.up.right.square")
                                    .font(PrismTypography.metadata)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(PrismColors.statusInfoText)
                        }
                    }
                }

                HStack(spacing: PrismSpacing.xSmall) {
                    Spacer()
                    if statusObj != .applied {
                        Button(L("标记已归档")) {
                            Task { await controller.updateInboxStatus(id: item.id, status: .applied) }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                    if statusObj != .discarded {
                        Button(L("忽略")) {
                            Task { await controller.updateInboxStatus(id: item.id, status: .discarded) }
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    } else {
                        Button(L("重新打开")) {
                            Task { await controller.updateInboxStatus(id: item.id, status: .pending) }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
            }
            .padding(PrismSpacing.small)
        }
    }

    // MARK: - Tab 3: Knowledge Search & Markdown Preview

    private var searchTab: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
                PrismSearchField(
                    text: $controller.searchQuery,
                    placeholder: L("搜索 Vault（支持中英文）")
                )
                .padding(.horizontal, 12)
                .padding(.top, 12)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        layerChip(id: "all", label: L("全部"))
                        layerChip(id: "wiki", label: "Wiki")
                        layerChip(id: "memory", label: "Memory")
                        layerChip(id: "learning", label: "Learning")
                        layerChip(id: "raw", label: "Raw")
                    }
                    .padding(.horizontal, 12)
                }

                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 4) {
                        ForEach(controller.searchResults) { note in
                            noteListRow(note)
                        }
                        if controller.searchResults.isEmpty {
                            Text(L("未找到匹配词条"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textTertiary)
                                .padding(.vertical, 24)
                        }
                    }
                    .padding(8)
                }
            }
            .frame(width: 310)
            .background(PrismColors.surfaceCard)
            .overlay(alignment: .trailing) {
                Rectangle().fill(PrismColors.borderSubtle).frame(width: 0.5)
            }

            noteDetailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PrismColors.surfaceBase)
        }
    }

    private func layerChip(id: String, label: String) -> some View {
        let selected = controller.selectedLayer == id
        return Button {
            controller.selectedLayer = id
        } label: {
            Text(label)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? PrismColors.onActionPrimary : PrismColors.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(selected ? PrismColors.actionPrimary : PrismColors.fillSecondary))
        }
        .buttonStyle(.plain)
    }

    private func noteListRow(_ note: AIMemoryNoteRecord) -> some View {
        let selected = controller.selectedNote?.path == note.path
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            Task { await controller.selectNote(path: note.path) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(note.title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    if note.reviewed {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(PrismColors.statusSafeText)
                    }
                }
                Text(note.path)
                    .font(PrismTypography.monospaced(10))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
                Text(note.snippet)
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(shape.fill(selected ? PrismColors.fillSecondary : Color.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var noteDetailPane: some View {
        if let note = controller.selectedNote {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    HStack(alignment: .top, spacing: PrismSpacing.small) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.title)
                                .font(PrismTypography.title)
                                .foregroundStyle(PrismColors.textPrimary)
                            Text(note.path)
                                .font(PrismTypography.monospaced(11))
                                .foregroundStyle(PrismColors.textSecondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Button(L("在访达中显示")) {
                                let url = URL(fileURLWithPath: config.vaultPath).appendingPathComponent(note.path)
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            .buttonStyle(.prism(.secondary, size: .small))

                            Button(L("默认应用打开")) {
                                let url = URL(fileURLWithPath: config.vaultPath).appendingPathComponent(note.path)
                                NSWorkspace.shared.open(url)
                            }
                            .buttonStyle(.prism(.soft, size: .small))
                        }
                    }

                    HStack(spacing: 6) {
                        PrismBadgePill(text: note.layer, textColor: PrismColors.statusNeutralText, bgTint: .secondary, density: .compact)
                        if !note.confidence.isEmpty {
                            PrismBadgePill(text: note.confidence, textColor: note.confidence == "low" ? PrismColors.statusCheckText : PrismColors.statusInfoText, bgTint: note.confidence == "low" ? .orange : .blue, density: .compact)
                        }
                        if note.reviewed {
                            PrismBadgePill(text: L("已审校 · 仅追加"), textColor: PrismColors.statusSafeText, bgTint: .green, density: .compact)
                        }
                        PrismBadgePill(
                            text: L("%ld 行", note.lineCount),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary,
                            density: .compact,
                            monospacedDigits: true
                        )
                    }

                    if let links = controller.selectedNoteLinks, (!links.outgoing.isEmpty || !links.incoming.isEmpty) {
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 8) {
                                if !links.outgoing.isEmpty {
                                    linkChipGroup(label: L("出链 (%ld)", links.outgoing.count), links: links.outgoing)
                                }
                                if !links.incoming.isEmpty {
                                    linkChipGroup(label: L("反链 (%ld)", links.incoming.count), links: links.incoming)
                                }
                            }
                            .padding(PrismSpacing.small)
                        }
                    }

                    SettingsCard {
                        AISessionMarkdownView(
                            markdown: note.body ?? "",
                            onCopyCode: { code in
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                                controller.showToast(L("已复制代码"), symbol: "doc.on.doc")
                            }
                        )
                        .padding(PrismSpacing.medium)
                    }
                }
                .padding(PrismSpacing.large)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(L("选择左侧词条查看正文与双向链接"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func linkChipGroup(label: String, links: [AIMemoryLinkInfo]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(PrismTypography.metadataEmphasis)
                .foregroundStyle(PrismColors.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(links) { link in
                        Button {
                            if let resolved = link.resolvedPath, link.exists {
                                Task { await controller.selectNote(path: resolved) }
                            }
                        } label: {
                            Text(link.alias ?? URL(fileURLWithPath: link.target).deletingPathExtension().lastPathComponent)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(link.exists ? PrismColors.statusInfoText : PrismColors.statusDangerText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(link.exists ? PrismColors.statusInfoFill : PrismColors.statusDangerFill))
                        }
                        .buttonStyle(.plain)
                        .disabled(!link.exists)
                    }
                }
            }
        }
    }

    // MARK: - Tab 4: Diff & Guardrail Review

    private var reviewTab: some View {
        let diff = controller.diffReport
        let verify = diff?.verifyReport
        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                SettingsCard(title: L("红线硬校验（5 条）")) {
                    VStack(alignment: .leading, spacing: 0) {
                        guardrailRow(rule: "raw_readonly", title: L("00-Raw/ 严格只读（禁止改/删/重命名）"), violations: verify?.violations ?? [])
                        SettingsCardDivider()
                        guardrailRow(rule: "learning_protected", title: L("Learning/ 资产保护（禁止删除或重命名）"), violations: verify?.violations ?? [])
                        SettingsCardDivider()
                        guardrailRow(rule: "reviewed_append_only", title: L("reviewed: true 笔记仅追加不删改"), violations: verify?.violations ?? [])
                        SettingsCardDivider()
                        guardrailRow(rule: "hot_line_limit", title: L("hot.md 不超过 %ld 行（当前 %ld 行）", config.hotMaxLines, verify?.hotLineCount ?? 0), violations: verify?.violations ?? [])
                        SettingsCardDivider()
                        guardrailRow(rule: "log_append_only", title: L("log.md 仅追加记录"), violations: verify?.violations ?? [])
                    }
                }

                SettingsCard(title: L("提交与水位线")) {
                    VStack(alignment: .leading, spacing: PrismSpacing.small) {
                        HStack(spacing: PrismSpacing.xSmall) {
                            TextField(L("提交说明（默认 memory: daily wiki distillation）"), text: $ui.commitMessage)
                                .textFieldStyle(.roundedBorder)

                            Toggle(L("提交后推送"), isOn: $ui.pushAfterCommit)
                                .toggleStyle(.switch)
                                .tint(PrismColors.statusSafeText)
                        }

                        HStack(spacing: PrismSpacing.xSmall) {
                            Button(L("刷新变更")) {
                                Task { await controller.refreshDiffAndVerify() }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))

                            Button(L("放弃未提交改动")) {
                                Task { await controller.discardVaultChanges() }
                            }
                            .buttonStyle(.prism(.destructive, size: .small))
                            .disabled(diff?.changedFiles.isEmpty ?? true)

                            Spacer()

                            Button(L("校验并提交推进水位线")) {
                                Task {
                                    await controller.commitDaily(
                                        message: ui.commitMessage,
                                        push: ui.pushAfterCommit,
                                        markInboxApplied: true
                                    )
                                    ui.commitMessage = ""
                                }
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                            .disabled(verify?.passed != true)
                        }
                    }
                    .padding(PrismSpacing.small)
                }

                SettingsCard(title: L("Git Diff 预览（%ld 个变更文件）", diff?.changedFiles.count ?? 0)) {
                    let text = diff?.unifiedDiff ?? ""
                    if text.isEmpty {
                        Text(diff?.changedFiles.isEmpty == false ? (diff?.statusShort ?? "") : L("工作区干净，暂无未提交变更"))
                            .font(PrismTypography.monospaced(11))
                            .foregroundStyle(PrismColors.textSecondary)
                            .padding(PrismSpacing.small)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(text.components(separatedBy: "\n").prefix(600).enumerated()), id: \.offset) { _, line in
                                    Text(line.isEmpty ? " " : line)
                                        .font(PrismTypography.monospaced(11))
                                        .foregroundStyle(diffLineColor(line))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .background(diffLineBackground(line))
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .background(PrismColors.surfaceBase)
                    }
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(.horizontal, PrismSpacing.xLarge)
            .padding(.vertical, PrismSpacing.large)
            .frame(maxWidth: .infinity)
        }
    }

    private func guardrailRow(rule: String, title: String, violations: [AIMemoryVerifyViolation]) -> some View {
        let matched = violations.filter { $0.rule == rule }
        let passed = matched.isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: PrismSpacing.small) {
                Image(systemName: passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(passed ? PrismColors.statusSafeText : PrismColors.statusDangerText)
                Text(title)
                    .font(PrismTypography.rowTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Spacer()
                PrismBadgePill(
                    text: passed ? L("通过") : L("%ld 项违规", matched.count),
                    textColor: passed ? PrismColors.statusSafeText : PrismColors.statusDangerText,
                    bgTint: passed ? .green : .red,
                    density: .compact
                )
            }
            if !passed {
                ForEach(matched) { v in
                    Text("\(v.path) — \(v.message)")
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .padding(.leading, 22)
                }
            }
        }
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, 9)
    }

    private func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return PrismColors.statusSafeText }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return PrismColors.statusDangerText }
        if line.hasPrefix("@@") { return PrismColors.statusInfoText }
        return PrismColors.textPrimary
    }

    private func diffLineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return PrismColors.statusSafeFill.opacity(0.6) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return PrismColors.statusDangerFill.opacity(0.6) }
        return Color.clear
    }
}
