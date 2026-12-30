// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum AIHubDistillMode: String, Hashable {
    case daily
    case weekly
}

@MainActor
final class AIMemoryDistillUIState: ObservableObject {
    @Published var mode: AIHubDistillMode = .daily
    @Published var expandedDiffFile: String? = nil
    @Published var logExpandedWhenDone: Bool = false
    @Published var commitMessage: String = ""
    @Published var pushAfterCommit: Bool = false
    @Published var elapsedSeconds: Int = 0
    @Published var lastRunSucceeded: Bool = false
    @Published var justCommittedHash: String? = nil
    @Published var calendarDaySessionsExpanded: Bool = false
    @Published var showEmptyWeeks: Bool = false
    var timerTask: Task<Void, Never>?
}

struct AIMemoryDistillView: View {
    @ObservedObject var memoryController: AIMemoryController
    @ObservedObject var sessionController: AISessionController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIMemoryDistillUIState
    let onGoToPendingSessions: () -> Void
    let onGoToInbox: () -> Void
    let onGoToKnowledgeHealth: () -> Void
    var onOpenRunnerSettings: (() -> Void)? = nil
    var onOpenSession: ((String) -> Void)? = nil
    var onOpenNote: ((String) -> Void)? = nil

    private enum Phase {
        case idle
        case running
        case review
        case committed
    }

    private var phase: Phase {
        if memoryController.isRunningAgent {
            return .running
        }
        if ui.justCommittedHash != nil {
            return .committed
        }
        if let diff = memoryController.diffReport, !diff.changedFiles.isEmpty {
            return .review
        }
        return .idle
    }

    private var isWeekly: Bool {
        ui.mode == .weekly
    }

    private var hasUncommittedChanges: Bool {
        memoryController.diffReport?.changedFiles.isEmpty == false
    }

    private var selectedCalendarDay: AIMemoryCalendarDaySummary? {
        guard let days = memoryController.calendarMonth?.days else { return nil }
        let targetKey = memoryController.selectedCalendarDate ?? AIMemoryController.todayDateKey()
        return days.first(where: { $0.dateKey == targetKey }) ?? days.first(where: \.isToday)
    }

    private var selectedWeeklySummary: AIMemoryWeeklySummary? {
        let targetKey = memoryController.selectedWeekKey ?? AIMemoryController.currentWeekKey()
        return memoryController.weeklySummaries.first(where: { $0.weekKey == targetKey })
            ?? memoryController.weeklySummaries.first(where: \.isCurrentWeek)
    }

    private func shortMonthDay(_ dateKey: String) -> String {
        let parts = dateKey.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return dateKey }
        return L("%ld月%ld日", m, d)
    }

    private var vaultBranch: String {
        let b = memoryController.diffReport?.branch ?? ""
        return b.isEmpty ? "main" : b
    }

    var body: some View {
        if memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            AIMemoryOnboardingView(
                pageTitle: L("整理"),
                controller: memoryController,
                config: $memoryConfig
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                AIHubPageHeader(
                    title: L("整理"),
                    subtitle: L("把会话和收件箱编译进知识库 · 支持 CLI 与 ACP 协议，零内置 API 费用")
                ) {
                    HStack(spacing: PrismSpacing.xSmall) {
                        AIHubSegmentedControl(
                            selection: $ui.mode,
                            options: [
                                AIHubSegmentOption(value: .daily, title: L("每日")),
                                AIHubSegmentOption(value: .weekly, title: L("每周")),
                            ]
                        )
                        .disabled(phase == .running || memoryController.isCommitting || memoryController.isDiscardingChanges)

                        primaryCTA
                    }
                }

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        watermarkCard
                        AIMemoryBackfillQueueBanner(
                            memoryController: memoryController,
                            hasUncommittedChanges: hasUncommittedChanges
                        )
                        if isWeekly {
                            AIMemoryWeeklyListCard(
                                memoryController: memoryController,
                                memoryConfig: $memoryConfig,
                                ui: ui,
                                hasUncommittedChanges: hasUncommittedChanges,
                                onOpenNote: { onOpenNote?($0) }
                            )
                        } else {
                            AIMemoryDistillCalendarCard(
                                memoryController: memoryController,
                                memoryConfig: $memoryConfig,
                                ui: ui,
                                hasUncommittedChanges: hasUncommittedChanges,
                                onOpenSession: { onOpenSession?($0) },
                                onOpenNote: { onOpenNote?($0) }
                            )
                        }
                        stepsPipeline
                        runHistoryCard
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 2)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(PrismColors.surfaceBase)
            .onAppear {
                ui.pushAfterCommit = memoryConfig.autoPushOnCommit
                memoryController.refreshRunnerCatalog(force: false)
                Task {
                    await memoryController.refreshDiffAndVerify()
                    await memoryController.refreshCalendarAndBacklog()
                    if memoryController.lintReport == nil {
                        await memoryController.runLint()
                    }
                }
            }
            .onChange(of: memoryController.isRunningAgent) { _, running in
                if running {
                    ui.justCommittedHash = nil
                    ui.elapsedSeconds = 0
                    startTimer()
                } else {
                    stopTimer()
                    ui.lastRunSucceeded = memoryController.lastRunSucceeded
                    if !memoryController.lastRunSucceeded {
                        ui.logExpandedWhenDone = true
                    }
                    Task { await memoryController.refreshDiffAndVerify() }
                }
            }
            .onDisappear {
                stopTimer()
            }
        }
    }

    @ViewBuilder
    private var primaryCTA: some View {
        if memoryController.backfillQueue.isRunning {
            Button {
                memoryController.cancelBatchBackfill()
            } label: {
                Label(L("停止补齐"), systemImage: "stop.fill")
            }
            .buttonStyle(.prism(.secondary, size: .regular))
        } else {
            switch phase {
            case .running:
                Button {
                    memoryController.cancelAgentRun()
                } label: {
                    Label(L("停止"), systemImage: "stop.fill")
                }
                .buttonStyle(.prism(.secondary, size: .regular))

            case .review:
                Button {
                    commitChanges()
                } label: {
                    HStack(spacing: 6) {
                        if memoryController.isCommitting {
                            ProgressView().controlSize(.mini)
                        }
                        Text(memoryController.isCommitting
                             ? (memoryController.isPushingCommit ? L("提交并推送中…") : L("正在提交…"))
                             : L("提交并推进水位线"))
                    }
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(memoryController.diffReport?.verifyReport.passed != true || memoryController.isCommitting || memoryController.isDiscardingChanges)

            case .committed:
                Button {
                    ui.justCommittedHash = nil
                } label: {
                    Label(L("今日已整理"), systemImage: "checkmark")
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .disabled(true)

            case .idle:
                if isWeekly, let week = selectedWeeklySummary {
                    let label = week.hasWeeklyNote
                        ? L("更新 %@ 周复盘", week.weekKey)
                        : L("生成 %@ 周复盘", week.weekKey)
                    Button {
                        ui.justCommittedHash = nil
                        Task { await memoryController.runAgentDistillation(weekly: true, targetWeek: week.weekKey) }
                    } label: {
                        Label(label, systemImage: "play.fill")
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                    .disabled(week.dailyNoteCount == 0 && week.totalSessions == 0)
                } else if !isWeekly, let day = selectedCalendarDay, day.undistilledSessions > 0, !day.isFuture {
                    let label: String = {
                        if day.isToday {
                            return L("运行今日整理")
                        }
                        let shortDate = shortMonthDay(day.dateKey)
                        return day.hasDailyNote ? L("增量补录 %@", shortDate) : L("整理 %@", shortDate)
                    }()
                    Button {
                        ui.justCommittedHash = nil
                        Task { await memoryController.runAgentDistillation(weekly: false, targetDate: day.dateKey) }
                    } label: {
                        Label(label, systemImage: "play.fill")
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                } else if !isWeekly, let day = selectedCalendarDay, day.state == .missingDaily, !day.isFuture {
                    Button {
                        ui.justCommittedHash = nil
                        Task {
                            await memoryController.runAgentDistillation(
                                weekly: false,
                                targetDate: day.dateKey,
                                includeAlreadyDistilled: true
                            )
                        }
                    } label: {
                        Label(L("补写 %@ Daily", shortMonthDay(day.dateKey)), systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                } else {
                    let totalPending = memoryController.status?.undistilledSessionCount ?? 0
                    let backlogDays = memoryController.recentBacklogDays
                    if !isWeekly && totalPending > 0 && backlogDays.count > 1 {
                        let workers = min(memoryConfig.batchConcurrency, backlogDays.count)
                        Button {
                            ui.justCommittedHash = nil
                            memoryController.startBatchBackfill(
                                dates: backlogDays.map(\.dateKey),
                                pushAtEnd: ui.pushAfterCommit
                            )
                        } label: {
                            Label(
                                workers > 1
                                    ? L("批量整理 (%ld天 · %ld线程)", backlogDays.count, workers)
                                    : L("逐日补齐 (%ld天)", backlogDays.count),
                                systemImage: "wand.and.stars"
                            )
                        }
                        .buttonStyle(.prism(.primary, size: .regular))
                    } else {
                        Button {
                            ui.justCommittedHash = nil
                            Task { await memoryController.runAgentDistillation(weekly: isWeekly, targetDate: nil) }
                        } label: {
                            Label(
                                isWeekly
                                    ? L("运行每周升维")
                                    : (totalPending > 0 ? L("运行全部待整理") : L("运行今日整理")),
                                systemImage: "play.fill"
                            )
                        }
                        .buttonStyle(.prism(.primary, size: .regular))
                    }
                }
            }
        }
    }

    // MARK: - Watermark & Runner Card

    private var watermarkCard: some View {
        let wmMs = memoryController.status?.lastDailyCursorMs ?? 0
        let wmText = wmMs > 0 ? AIHubFormatter.shortDateString(fromMs: wmMs) : L("尚未整理")
        let undistilled = memoryController.status?.undistilledSessionCount ?? 0
        let isDone = phase == .committed

        return AIHubCard {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("水位线"))
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(isDone ? L("刚刚") : wmText)
                        .font(PrismTypography.numbers(14, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                }

                ZStack {
                    if isDone {
                        Capsule(style: .continuous)
                            .fill(PrismColors.statusSafeText)
                            .frame(height: 4)
                    } else {
                        GeometryReader { geo in
                            Path { p in
                                p.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
                            }
                            .stroke(
                                PrismColors.statusInfoText.opacity(0.6),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 5])
                            )
                        }
                        .frame(height: 6)

                        Text(isWeekly ? L("近 7 天") : L("%ld 条会话待整理", undistilled))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PrismColors.statusInfoText)
                            .padding(.horizontal, 8)
                            .background(PrismColors.surfaceCard)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(L("现在"))
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(AIHubFormatter.clockString(fromMs: Int64(Date().timeIntervalSince1970 * 1000)))
                        .font(PrismTypography.numbers(14, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L("执行器"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)

                    Menu {
                        ForEach(AIMemoryRunnerPreset.allCases) { preset in
                            Button {
                                memoryConfig.agentRunnerPreset = preset
                                memoryController.applyConfig(memoryConfig)
                                memoryController.showToast(L("已切换整理执行器：%@", preset.title), symbol: "terminal")
                            } label: {
                                HStack {
                                    Text(preset.title)
                                    if memoryConfig.agentRunnerPreset == preset {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 5) {
                                Image(systemName: "terminal")
                                    .font(.system(size: 10.5))
                                Text(memoryConfig.agentRunnerPreset.title)
                                    .font(.system(size: 12, weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(PrismColors.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(Capsule(style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                            .contentShape(Capsule(style: .continuous))
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(memoryController.isRunningAgent)

                    AIHubSegmentedControl(
                        selection: Binding(
                            get: { memoryConfig.agentRunnerTransport },
                            set: { transport in
                                guard memoryConfig.agentRunnerTransport != transport else { return }
                                memoryConfig.agentRunnerTransport = transport
                                memoryController.applyConfig(memoryConfig)
                                memoryController.showToast(L("已切换接入协议：%@", transport.title), symbol: "bolt.horizontal")
                            }
                        ),
                        options: AIMemoryRunnerTransport.allCases.map {
                            AIHubSegmentOption(value: $0, title: $0.title)
                        },
                        compact: true
                    )
                    .disabled(memoryController.isRunningAgent)

                    let models = memoryController.discoveredModels
                    let activeModelTitle = models.first(where: { $0.id == memoryConfig.agentModel })?.title
                    let modelDisplayText = memoryConfig.agentModel.isEmpty
                        ? L("默认模型")
                        : (activeModelTitle ?? memoryConfig.agentModel)
                    let thinkingOptions = memoryController.activeThinkingOptions(for: memoryConfig)

                    Menu {
                        Button {
                            memoryConfig.agentModel = ""
                            memoryController.applyConfig(memoryConfig)
                            memoryController.showToast(L("已恢复默认模型"), symbol: "cpu")
                        } label: {
                            HStack {
                                Text(L("默认（跟随执行器）"))
                                if memoryConfig.agentModel.isEmpty {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        if memoryController.isLoadingRunnerCatalog && models.isEmpty {
                            Divider()
                            Button {} label: {
                                Text(L("正在拉取可用模型…"))
                            }
                            .disabled(true)
                        } else if !models.isEmpty {
                            Divider()
                            ForEach(models) { item in
                                Button {
                                    memoryConfig.agentModel = item.id
                                    memoryController.applyConfig(memoryConfig)
                                    memoryController.showToast(L("已切换模型：%@", item.title), symbol: "cpu")
                                } label: {
                                    HStack {
                                        Text(verbatim: item.title)
                                        if memoryConfig.agentModel == item.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } else {
                            Divider()
                            Button {} label: {
                                Text(
                                    memoryController.runnerCatalog?.cacheKey == memoryConfig.catalogCacheKey
                                        ? (memoryController.runnerCatalog?.errorMessage ?? L("暂无已拉取的模型"))
                                        : L("暂无已拉取的模型")
                                )
                            }
                            .disabled(true)
                        }

                        if !memoryConfig.agentModel.isEmpty
                            && !models.contains(where: { $0.id == memoryConfig.agentModel }) {
                            Divider()
                            Button {} label: {
                                HStack {
                                    Text(verbatim: memoryConfig.agentModel)
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        Divider()
                        Button {
                            memoryController.refreshRunnerCatalog(force: true)
                        } label: {
                            Label(L("刷新模型列表"), systemImage: "arrow.clockwise")
                        }

                        if let onOpenRunnerSettings {
                            Button {
                                onOpenRunnerSettings()
                            } label: {
                                Text(L("手动输入模型…"))
                            }
                        }
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 4) {
                                if memoryController.isLoadingRunnerCatalog {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "cpu")
                                        .font(.system(size: 10.5))
                                }
                                Text(modelDisplayText)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(memoryConfig.agentModel.isEmpty ? PrismColors.textSecondary : PrismColors.statusInfoText)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        memoryConfig.agentModel.isEmpty
                                            ? (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                                            : PrismColors.statusInfoText.opacity(hovering ? 0.18 : 0.12)
                                    )
                            )
                            .contentShape(Capsule(style: .continuous))
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(memoryController.isRunningAgent)

                    Menu {
                        Button {
                            memoryConfig.agentThinkingLevel = ""
                            memoryController.applyConfig(memoryConfig)
                            memoryController.showToast(L("已切换思考等级：%@", L("默认")), symbol: "sparkles")
                        } label: {
                            HStack {
                                Text(L("默认（跟随执行器）"))
                                if memoryConfig.effectiveThinkingLevel.isEmpty {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        Divider()

                        ForEach(thinkingOptions) { option in
                            Button {
                                memoryConfig.agentThinkingLevel = option.id
                                memoryController.applyConfig(memoryConfig)
                                memoryController.showToast(L("已切换思考等级：%@", option.title), symbol: "sparkles")
                            } label: {
                                HStack {
                                    Text(verbatim: option.title)
                                    if memoryConfig.effectiveThinkingLevel.caseInsensitiveCompare(option.id) == .orderedSame {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5))
                                Text(
                                    memoryConfig.effectiveThinkingLevel.isEmpty
                                        ? L("思考: 默认")
                                        : L("思考: %@", AIMemoryThinkingOption.displayTitle(for: memoryConfig.effectiveThinkingLevel))
                                )
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(memoryConfig.effectiveThinkingLevel.isEmpty ? PrismColors.textSecondary : PrismColors.statusInfoText)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        memoryConfig.effectiveThinkingLevel.isEmpty
                                            ? (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                                            : PrismColors.statusInfoText.opacity(hovering ? 0.18 : 0.12)
                                    )
                            )
                            .contentShape(Capsule(style: .continuous))
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(memoryController.isRunningAgent)

                    Spacer(minLength: 4)

                    Button {
                        memoryController.copyAgentPrompt(weekly: isWeekly)
                    } label: {
                        Label(L("复制指令手动运行"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }

                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.system(size: 10))
                        .foregroundStyle(PrismColors.textTertiary)

                    Text(verbatim: runnerCommandPreview)
                        .font(PrismTypography.monospaced(11))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if let activeSkill = memoryController.wikiSkillStatus.activeSkill {
                        Button {
                            onOpenRunnerSettings?()
                        } label: {
                            PrismBadgePill(
                                text: activeSkill.isCustom ? L("Skill: %@ (自定义)", activeSkill.name) : "Skill: \(activeSkill.name)",
                                textColor: PrismColors.statusSafeText,
                                bgTint: .green,
                                density: .compact
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(PrismColors.surfaceBase)
        }
    }

    private var runnerCommandPreview: String {
        memoryConfig.commandPreview(vaultDisplay: AIHubFormatter.abbreviatePath(memoryConfig.vaultPath))
    }

    // MARK: - 4-Step Pipeline

    private enum StepVisualState {
        case done, active, ready, wait
    }

    private func stepState(_ n: Int) -> StepVisualState {
        switch phase {
        case .committed:
            return .done
        case .review:
            return n <= 3 ? .done : .active
        case .running:
            if n == 1 { return .done }
            if n == 2 { return .active }
            return .wait
        case .idle:
            return n == 1 ? .ready : .wait
        }
    }

    private var stepsPipeline: some View {
        let verify = memoryController.diffReport?.verifyReport
        let passedCount = verify.map { v in
            let rules = ["raw_readonly", "learning_protected", "reviewed_append_only", "hot_line_limit", "log_append_only"]
            return rules.filter { r in !v.violations.contains { $0.rule == r } }.count
        } ?? 0

        return VStack(spacing: 10) {
            pipelineStep(
                number: 1,
                title: L("准备原料包"),
                subtitle: isWeekly ? "prism-memory prepare-weekly · \(L("确定性、0 Token"))" : "prism-memory prepare-daily · \(L("确定性、0 Token"))",
                badge: stepBadge(stepState(1)),
                isLast: false
            ) {
                bundleStepBody
            }

            pipelineStep(
                number: 2,
                title: L("Agent 编译"),
                subtitle: L("%@ 在 Vault 内编辑笔记 · 零内置 API 费用", memoryConfig.runnerDisplayLabel),
                badge: stepBadge(stepState(2)),
                isLast: false
            ) {
                agentStepBody
            }

            pipelineStep(
                number: 3,
                title: L("红线校验"),
                subtitle: L("prism-memory verify-vault · 任一失败则禁止提交"),
                badge: (stepState(3) == .done || phase == .review || verify?.passed == false) ? PrismBadgePill(
                    text: L("%ld/5 通过", passedCount),
                    textColor: (verify?.passed ?? (passedCount == 5)) ? PrismColors.statusSafeText : PrismColors.statusDangerText,
                    bgTint: (verify?.passed ?? (passedCount == 5)) ? .green : .red
                ) : nil,
                isLast: false
            ) {
                guardrailsGrid(verify: verify)
                if let violations = verify?.violations, !violations.isEmpty {
                    guardrailViolationsBox(violations: violations)
                }
            }

            pipelineStep(
                number: 4,
                title: L("审阅并提交"),
                subtitle: L("Git 提交后推进水位线，收件箱条目标记归档"),
                badge: stepBadge(stepState(4)),
                isLast: true
            ) {
                reviewStepBody
            }
        }
    }

    private func stepBadge(_ st: StepVisualState) -> PrismBadgePill? {
        switch st {
        case .done:
            return PrismBadgePill(text: L("完成"), textColor: PrismColors.statusSafeText, bgTint: .green)
        case .active:
            return PrismBadgePill(text: L("进行中"), textColor: PrismColors.statusInfoText, bgTint: .blue)
        case .ready:
            return PrismBadgePill(text: L("就绪"), textColor: PrismColors.statusNeutralText, bgTint: .secondary)
        case .wait:
            return nil
        }
    }

    private func pipelineStep<Body: View>(
        number: Int,
        title: String,
        subtitle: String,
        badge: PrismBadgePill?,
        isLast: Bool,
        @ViewBuilder content: () -> Body
    ) -> some View {
        let st = stepState(number)
        let cardShape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(st == .done ? PrismColors.statusSafeText : PrismColors.surfaceCard)
                        .frame(width: 24, height: 24)
                    Circle()
                        .strokeBorder(
                            st == .done ? PrismColors.statusSafeText : (st == .active ? PrismColors.actionPrimary : (st == .ready ? PrismColors.textSecondary : PrismColors.borderStrong)),
                            lineWidth: st == .active ? 1.5 : 1
                        )
                        .frame(width: 24, height: 24)

                    if st == .done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(PrismColors.surfaceCard)
                    } else if (st == .active && number == 2) || (number == 4 && memoryController.isCommitting) {
                        ProgressView().controlSize(.mini).scaleEffect(0.6)
                    } else {
                        Text("\(number)")
                            .font(PrismTypography.numbers(11.5, weight: .semibold))
                            .foregroundStyle(st == .wait ? PrismColors.textTertiary : PrismColors.textPrimary)
                    }
                }
                .padding(.top, 12)

                if !isLast {
                    Rectangle()
                        .fill(PrismColors.borderSubtle)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 4)
                }
            }
            .frame(width: 24)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(st == .wait ? PrismColors.textSecondary : PrismColors.textPrimary)
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                    Spacer()
                    if let badge {
                        badge
                    }
                }

                content()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardShape.fill(st == .wait ? Color.clear : PrismColors.surfaceCard))
            .overlay(
                cardShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
    }

    @ViewBuilder
    private var bundleStepBody: some View {
        let undistilled = memoryController.status?.undistilledSessionCount ?? 0
        let pendingInbox = memoryController.status?.pendingInboxCount ?? 0
        let rawCount = memoryController.lintReport?.unprocessedRaw.count ?? 0
        let errCount = memoryController.lintReport?.brokenLinks.count ?? 0
        let warnCount = (memoryController.lintReport?.orphanNotes.count ?? 0) + (memoryController.lintReport?.unindexedWiki.count ?? 0)

        if stepState(1) == .done {
            Text(isWeekly
                 ? L("近 7 天 Daily · 灵感种子 · log.md 最近行")
                 : L("%ld 条会话 · %ld 条收件箱 · %ld 份 Raw · 体检 %ld 项提醒", undistilled, pendingInbox, rawCount, errCount + warnCount))
                .font(.system(size: 12))
                .foregroundStyle(PrismColors.textSecondary)
        } else {
            VStack(spacing: 0) {
                if isWeekly {
                    if let week = selectedWeeklySummary {
                        bundleRow(
                            symbol: "calendar",
                            text: L("%@（%@ ~ %@）", week.weekKey, week.startDateKey, week.endDateKey),
                            trailing: week.dailyNoteCount > 0
                                ? L("%ld 篇 Daily 笔记", week.dailyNoteCount)
                                : L("无 Daily，按 %ld 条会话兜底", week.totalSessions),
                            action: nil
                        )
                    } else {
                        bundleRow(symbol: "calendar", text: L("近 7 天 Daily 笔记"), trailing: L("汇总周回顾"), action: nil)
                    }
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "sparkles", text: L("灵感种子"), trailing: L("从 Daily 的「想法」收集"), action: nil)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "doc.text", text: L("log.md 最近 40 行"), trailing: L("用于周回顾"), action: nil)
                } else if let day = selectedCalendarDay, !day.isToday, day.undistilledSessions > 0 {
                    let modeHint = day.hasDailyNote
                        ? L("增量合并到 %@.md", day.dateKey)
                        : L("新建 %@.md", day.dateKey)
                    bundleRow(
                        symbol: "calendar",
                        text: L("%@ · %ld 条未整理会话", day.dateKey, day.undistilledSessions),
                        trailing: modeHint,
                        action: onGoToPendingSessions
                    )
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "tray", text: L("%ld 条候选记忆", pendingInbox), trailing: L("整理前可编辑或忽略"), action: onGoToInbox)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "archivebox", text: L("%ld 份 00-Raw 原料", rawCount), trailing: L("只读摄入"), action: nil)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "waveform.path.ecg", text: L("体检 %ld 错误 · %ld 提醒", errCount, warnCount), trailing: L("随原料包交给 Agent 修复"), action: onGoToKnowledgeHealth)
                } else {
                    bundleRow(symbol: "bubble.left.and.text.bubble.right", text: L("%ld 条未整理会话", undistilled), trailing: L("按会话粒度追踪"), action: onGoToPendingSessions)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "tray", text: L("%ld 条候选记忆", pendingInbox), trailing: L("整理前可编辑或忽略"), action: onGoToInbox)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "archivebox", text: L("%ld 份 00-Raw 原料", rawCount), trailing: L("只读摄入"), action: nil)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    bundleRow(symbol: "waveform.path.ecg", text: L("体检 %ld 错误 · %ld 提醒", errCount, warnCount), trailing: L("随原料包交给 Agent 修复"), action: onGoToKnowledgeHealth)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
    }

    private func bundleRow(symbol: String, text: String, trailing: String, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12.5))
                .foregroundStyle(PrismColors.textTertiary)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(PrismColors.textPrimary)
            Text(trailing)
                .font(.system(size: 11.5))
                .foregroundStyle(PrismColors.textTertiary)
                .lineLimit(1)
            Spacer()
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PrismColors.textTertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PrismColors.surfaceBase)
        .contentShape(Rectangle())

        return Group {
            if let action {
                Button(action: action) {
                    content
                }
                .buttonStyle(.plain)
            } else {
                content
            }
        }
    }

    @ViewBuilder
    private var agentStepBody: some View {
        let st = stepState(2)
        if st == .wait {
            Text(L("Agent 先读 Vault 的 AGENTS.md，按需下钻 prism-sessions outline / excerpt，只在 Vault 内写入。"))
                .font(.system(size: 12))
                .foregroundStyle(PrismColors.textTertiary)
        } else if st == .active {
            darkTerminalLog
            HStack {
                Text(L("可以离开此页，完成后会通知你"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textTertiary)
                Spacer()
                Button {
                    memoryController.cancelAgentRun()
                } label: {
                    Label(L("停止"), systemImage: "stop.fill")
                        .foregroundStyle(PrismColors.statusDangerText)
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    ui.logExpandedWhenDone.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: ui.logExpandedWhenDone ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PrismColors.textTertiary)
                        Text(summaryLogLine)
                            .font(.system(size: 12))
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                }
                .buttonStyle(.plain)

                if ui.logExpandedWhenDone && !memoryController.runnerLog.isEmpty {
                    darkTerminalLog
                }
            }
        }
    }

    private var summaryLogLine: String {
        let exitCode = memoryController.lastRunnerExitCode ?? 0
        if memoryController.lastRunSucceeded {
            return L("完成 · exit 0 · 查看日志")
        }
        if exitCode != 0 {
            return L("失败 · 退出码 %ld · 查看日志", exitCode)
        }
        return L("未通过校验 · 查看日志")
    }

    private var darkTerminalLog: some View {
        let queue = memoryController.backfillQueue
        let workerKeys: [String] = {
            if queue.isRunning && queue.concurrency > 1 {
                return Array(Set(queue.activeDates + queue.failedDates.keys)).sorted()
            }
            if !queue.workerLogs.isEmpty {
                return queue.workerLogs.keys.sorted()
            }
            return []
        }()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 10.5))
                if !workerKeys.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(workerKeys, id: \.self) { key in
                                let isSel = (queue.selectedLogDate == key) || (queue.selectedLogDate == nil && workerKeys.first == key)
                                let shortKey = queue.isWeekly ? key : (key.count >= 5 ? String(key.suffix(5)) : key)
                                Button {
                                    memoryController.selectBackfillLogDate(key)
                                } label: {
                                    Text(verbatim: shortKey)
                                        .font(PrismTypography.monospaced(10.5))
                                        .foregroundStyle(isSel ? Color.white : Color(nsColor: NSColor.hex(0x8F8B85)))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(isSel ? Color(nsColor: NSColor.hex(0x3A3835)) : Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    Text(verbatim: runnerCommandPreview)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(verbatim: AIHubFormatter.formatTimer(ui.elapsedSeconds))
            }
            .font(PrismTypography.monospaced(11))
            .foregroundStyle(Color(nsColor: NSColor.hex(0x8F8B85)))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: NSColor.hex(0x1C1B1A)))

            Rectangle().fill(Color(nsColor: NSColor.hex(0x2E2D2B))).frame(height: 0.5)

            ScrollView(.vertical, showsIndicators: true) {
                Text(memoryController.runnerLog.isEmpty ? L("正在准备原料包并启动外部 Agent…") : memoryController.runnerLog)
                    .font(PrismTypography.monospaced(11.5))
                    .foregroundStyle(Color(nsColor: NSColor.hex(0xD9D6D0)))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .frame(maxHeight: 220)
            .background(Color(nsColor: NSColor.hex(0x171615)))
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: NSColor.hex(0x2E2D2B)), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private func guardrailsGrid(verify: AIMemoryVerifyReport?) -> some View {
        let rules: [(id: String, title: String, okSub: String)] = [
            ("raw_readonly", L("00-Raw/ 只读"), L("无改/删/重命名")),
            ("learning_protected", L("Learning/ 保护"), L("无删除或重命名")),
            ("reviewed_append_only", L("已审校仅追加"), L("仅追加无删改")),
            ("hot_line_limit", L("hot.md 行数"), L("%ld / %ld 行", verify?.hotLineCount ?? (memoryController.status?.hotLineCount ?? 0), memoryConfig.hotMaxLines)),
            ("log_append_only", L("log.md 仅追加"), L("仅追加无删改")),
        ]
        let isChecked = (stepState(3) == .done || phase == .review || verify != nil)

        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 6)], spacing: 6) {
            ForEach(rules, id: \.id) { rule in
                let violations = verify?.violations.filter { $0.rule == rule.id } ?? []
                let passed = violations.isEmpty
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: isChecked ? (passed ? "checkmark.circle.fill" : "xmark.octagon.fill") : "shield")
                        .font(.system(size: 13))
                        .foregroundStyle(isChecked ? (passed ? PrismColors.statusSafeText : PrismColors.statusDangerText) : PrismColors.textTertiary)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(rule.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(isChecked ? (passed ? rule.okSub : L("%ld 项违规", violations.count)) : L("等待校验"))
                            .font(.system(size: 11))
                            .foregroundStyle(isChecked && !passed ? PrismColors.statusDangerText : PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PrismColors.surfaceBase))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isChecked && !passed ? PrismColors.statusDangerText.opacity(0.4) : PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
            }
        }
    }

    private func guardrailRuleLabel(_ rule: String) -> String {
        switch rule {
        case "raw_readonly": return L("00-Raw/ 只读")
        case "learning_protected": return L("Learning/ 保护")
        case "reviewed_append_only": return L("已审校仅追加")
        case "hot_line_limit": return L("hot.md 行数")
        case "log_append_only": return L("log.md 仅追加")
        default: return rule
        }
    }

    private func guardrailViolationsBox(violations: [AIMemoryVerifyViolation]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(violations) { violation in
                    HStack(alignment: .top, spacing: 8) {
                        PrismBadgePill(
                            text: guardrailRuleLabel(violation.rule),
                            textColor: PrismColors.statusDangerText,
                            bgTint: .red,
                            density: .compact
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            if !violation.path.isEmpty {
                                Text(verbatim: violation.path)
                                    .font(PrismTypography.monospaced(11.5))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                            }
                            Text(violation.message)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }

            Rectangle()
                .fill(PrismColors.statusDangerText.opacity(0.2))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Button {
                    Task { await memoryController.runAgentFixGuardrails(violations: violations) }
                } label: {
                    if memoryController.isRunningAgent && memoryController.activeAgentTask == .fixGuardrails {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                            Text(L("修复中…"))
                        }
                    } else {
                        Label(L("AI 一键修复红线"), systemImage: "sparkles")
                    }
                }
                .buttonStyle(.prism(.primary, size: .small))
                .disabled(memoryController.isRunningAgent || memoryController.isCommitting || memoryController.isDiscardingChanges)

                Button {
                    Task { await memoryController.refreshDiffAndVerify() }
                } label: {
                    if memoryController.isRefreshingDiff {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                            Text(L("校验中…"))
                        }
                    } else {
                        Text(L("重新校验"))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(memoryController.isRefreshingDiff || memoryController.isCommitting || memoryController.isDiscardingChanges || memoryController.isRunningAgent)

                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PrismColors.statusDangerFill.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PrismColors.statusDangerText.opacity(0.35), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private var reviewStepBody: some View {
        if phase == .committed {
            AIHubAssistCard(
                tone: .safe,
                symbol: "checkmark.circle.fill",
                title: L("已提交 %@ · 水位线已推进", ui.justCommittedHash ?? "HEAD"),
                subtitle: ui.pushAfterCommit ? L("已推送到远端") : L("未推送（可在设置中开启自动推送）")
            ) {
                Button(L("完成")) {
                    ui.justCommittedHash = nil
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        } else if let diff = memoryController.diffReport, !diff.changedFiles.isEmpty {
            let fileDiffs = parseFileDiffs(diff.unifiedDiff, fallbackFiles: diff.changedFiles)
            VStack(spacing: 0) {
                ForEach(Array(fileDiffs.enumerated()), id: \.element.path) { idx, file in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    let isOpen = ui.expandedDiffFile == file.path
                    Button {
                        ui.expandedDiffFile = isOpen ? nil : file.path
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 8) {
                                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(PrismColors.textTertiary)
                                Text(verbatim: file.path)
                                    .font(PrismTypography.monospaced(11.5))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text("+\(file.additions)")
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.statusSafeText)
                                Text("−\(file.deletions)")
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.statusDangerText)
                                    .frame(minWidth: 26, alignment: .trailing)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceCard)
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)

                    if isOpen && !file.lines.isEmpty {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        ScrollView(.horizontal, showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(file.lines.prefix(200).enumerated()), id: \.offset) { _, line in
                                    Text(verbatim: line.isEmpty ? " " : line)
                                        .font(PrismTypography.monospaced(11))
                                        .foregroundStyle(diffLineColor(line))
                                        .padding(.horizontal, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(diffLineBG(line))
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .background(PrismColors.surfaceBase)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )

            HStack(spacing: 12) {
                TextField(L("提交说明（默认 %@: distill）", isWeekly ? "weekly" : "daily"), text: $ui.commitMessage)
                    .textFieldStyle(.plain)
                    .font(PrismTypography.body)
                    .foregroundStyle(PrismColors.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                    .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                    .disabled(memoryController.isCommitting || memoryController.isDiscardingChanges)

                HStack(spacing: 6) {
                    Toggle("", isOn: $ui.pushAfterCommit)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(PrismColors.statusSafeText)
                        .disabled(memoryController.isCommitting || memoryController.isDiscardingChanges)
                    Text(L("提交后推送到 %@", vaultBranch))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        await memoryController.discardVaultChanges()
                        ui.expandedDiffFile = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        if memoryController.isDiscardingChanges {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                        }
                        Text(memoryController.isDiscardingChanges ? L("正在放弃…") : L("放弃全部改动"))
                            .foregroundStyle(PrismColors.statusDangerText)
                    }
                }
                .buttonStyle(.prism(.quiet, size: .small))
                .disabled(memoryController.isCommitting || memoryController.isDiscardingChanges || memoryController.isRunningAgent)

                Spacer()

                Text(L("%ld 个文件", diff.changedFiles.count))
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textTertiary)

                if !diff.verifyReport.passed {
                    Button {
                        Task { await memoryController.runAgentFixGuardrails(violations: diff.verifyReport.violations) }
                    } label: {
                        Label(L("AI 一键修复红线"), systemImage: "sparkles")
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                    .disabled(memoryController.isRunningAgent || memoryController.isCommitting || memoryController.isDiscardingChanges)
                }

                Button {
                    commitChanges()
                } label: {
                    HStack(spacing: 6) {
                        if memoryController.isCommitting {
                            ProgressView().controlSize(.mini)
                        }
                        Text(memoryController.isCommitting
                             ? (memoryController.isPushingCommit ? L("提交并推送中…") : L("正在提交…"))
                             : L("提交并推进水位线"))
                    }
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(!diff.verifyReport.passed || memoryController.isCommitting || memoryController.isDiscardingChanges)
            }
        }
    }

    private var runHistoryCard: some View {
        let runs = memoryController.recentRuns
        let scheduleHint = memoryConfig.scheduledDistillEnabled
            ? memoryConfig.scheduleSummaryText
            : L("手动整理（可在设置中开启定时）")
        return AIHubCard {
            HStack(spacing: 8) {
                AIHubCardHeader(title: L("整理记录"), subtitle: scheduleHint)
                Spacer(minLength: 8)
                if let onOpenRunnerSettings {
                    Button(L("定时设置 ›")) {
                        onOpenRunnerSettings()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                    .padding(.trailing, 12)
                }
            }
            if runs.isEmpty {
                Text(L("暂无整理记录，点击上方「运行今日整理」开始第一次编译"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(runs.prefix(12).enumerated()), id: \.element.id) { idx, run in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    HStack(spacing: 10) {
                        Image(systemName: run.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(run.succeeded ? PrismColors.statusSafeText : PrismColors.statusDangerText)

                        Text(AIHubFormatter.shortDateString(fromMs: run.startedAtMs))
                            .font(PrismTypography.numbers(12, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .frame(minWidth: 72, alignment: .leading)

                        PrismBadgePill(
                            text: AIMemoryAgentTaskKind(rawValue: run.kind)?.badgeTitle ?? L("每日"),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )

                        Text("\(run.runner) · \(AIHubFormatter.formatDuration(Double(run.durationSec)))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        if run.succeeded {
                            Text(L("%ld 个文件 · 归档 %ld", run.changedFileCount, run.appliedInboxCount))
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textTertiary)
                            if !run.commitHash.isEmpty {
                                Text(verbatim: run.commitHash)
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                        } else {
                            Text(run.errorSummary.isEmpty ? L("退出码 %ld", run.exitCode) : run.errorSummary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.statusDangerText)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }
            }
        }
    }

    // MARK: - Helpers

    private func commitChanges() {
        guard !memoryController.isCommitting && !memoryController.isDiscardingChanges else { return }
        let fallbackMsg: String
        if isWeekly {
            if let targetWeek = memoryController.awaitingCommitTargetWeek, !targetWeek.isEmpty {
                fallbackMsg = "weekly: distill \(targetWeek)"
            } else {
                fallbackMsg = "weekly: distill"
            }
        } else if let targetDate = memoryController.awaitingCommitTargetDate, !targetDate.isEmpty {
            fallbackMsg = "daily: distill \(targetDate)"
        } else {
            fallbackMsg = "daily: distill"
        }
        let msg = ui.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let committed = await memoryController.commitDaily(
                message: msg.isEmpty ? fallbackMsg : msg,
                push: ui.pushAfterCommit,
                markInboxApplied: true
            )
            guard committed else { return }
            ui.commitMessage = ""
            if (memoryController.diffReport?.changedFiles.isEmpty) == true {
                ui.justCommittedHash = memoryController.lastCommittedHash.isEmpty ? "HEAD" : memoryController.lastCommittedHash
            }
        }
    }

    private func startTimer() {
        stopTimer()
        ui.timerTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                ui.elapsedSeconds += 1
            }
        }
    }

    private func stopTimer() {
        ui.timerTask?.cancel()
        ui.timerTask = nil
    }

    private struct ParsedFileDiff {
        let path: String
        var additions: Int
        var deletions: Int
        var lines: [String]
    }

    private func parseFileDiffs(_ unified: String, fallbackFiles: [String]) -> [ParsedFileDiff] {
        guard !unified.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fallbackFiles.map { ParsedFileDiff(path: $0, additions: 0, deletions: 0, lines: []) }
        }
        var results: [ParsedFileDiff] = []
        var current: ParsedFileDiff?
        for line in unified.components(separatedBy: "\n") {
            if line.hasPrefix("diff --git ") {
                if let c = current { results.append(c) }
                let parts = line.split(separator: " ")
                let path = parts.last.map { String($0).replacingOccurrences(of: "b/", with: "") } ?? "file"
                current = ParsedFileDiff(path: path, additions: 0, deletions: 0, lines: [])
                continue
            }
            if current == nil { continue }
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("index ") { continue }
            if line.hasPrefix("+") {
                current?.additions += 1
            } else if line.hasPrefix("-") {
                current?.deletions += 1
            }
            current?.lines.append(line)
        }
        if let c = current { results.append(c) }
        return results.isEmpty
            ? fallbackFiles.map { ParsedFileDiff(path: $0, additions: 0, deletions: 0, lines: []) }
            : results
    }

    private func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") { return PrismColors.statusSafeText }
        if line.hasPrefix("-") { return PrismColors.statusDangerText }
        if line.hasPrefix("@@") { return PrismColors.statusInfoText }
        return PrismColors.textSecondary
    }

    private func diffLineBG(_ line: String) -> Color {
        if line.hasPrefix("+") { return PrismColors.statusSafeFill.opacity(0.6) }
        if line.hasPrefix("-") { return PrismColors.statusDangerFill.opacity(0.6) }
        return Color.clear
    }
}
