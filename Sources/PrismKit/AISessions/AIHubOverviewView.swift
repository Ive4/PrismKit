// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AIHubOverviewView: View {
    @ObservedObject var sessionController: AISessionController
    @Binding var sessionConfig: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    let onGoPage: (AIHubPage) -> Void
    let onGoToKnowledgeHealth: () -> Void
    let onOpenSession: (String) -> Void
    let onStartDistill: () -> Void
    var onOpenDistillDate: ((String) -> Void)? = nil

    private var vaultReady: Bool {
        !memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var enabledRemotes: [PairedSessionNode] {
        sessionConfig.pairedNodes.filter(\.enabled)
    }

    private var onlineRemoteCount: Int {
        enabledRemotes.filter { sessionController.nodeStates[$0.nodeID]?.online == true }.count
    }

    private var offlineRemotes: [PairedSessionNode] {
        enabledRemotes.filter { sessionController.nodeStates[$0.nodeID]?.connectionStatus == .offline }
    }

    private var lintErrorCount: Int {
        guard let lint = memoryController.lintReport else { return 0 }
        return lint.brokenLinks.count + (lint.hotLineCount > lint.hotMaxLines ? 1 : 0)
    }

    private var lintWarnCount: Int {
        guard let lint = memoryController.lintReport else { return 0 }
        return lint.unprocessedRaw.count + lint.orphanNotes.count + lint.unindexedWiki.count + lint.missingFrontmatter.count
    }

    private var hasReviewReady: Bool {
        !memoryController.isRunningAgent && (memoryController.diffReport?.changedFiles.isEmpty == false)
    }

    private var headerSubtitle: String {
        let host = AISessionAdapters.defaultLocalNodeName()
        return "\(AIHubFormatter.todayHeaderString()) · \(L("本机 %@", host)) · \(sessionConfig.roleMode.title)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHubPageHeader(title: L("概览"), subtitle: headerSubtitle) {
                HStack(spacing: PrismSpacing.xSmall) {
                    Button {
                        Task { await sessionController.syncAllNodes() }
                    } label: {
                        HStack(spacing: 5) {
                            if sessionController.isSyncing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Text(L("立即同步"))
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .regular))
                    .disabled(sessionController.isSyncing)

                    distillCTA
                }
            }

            GeometryReader { geo in
                let singleColumn = geo.size.width < 816
                let compactPipeline = geo.size.width < 880
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        bannersSection
                        pipelineCard(compact: compactPipeline)

                        if singleColumn {
                            VStack(alignment: .leading, spacing: 14) {
                                attentionCard
                                recentSessionsCard
                                devicesMiniCard
                                if vaultReady {
                                    lastRunCard
                                    activityCard
                                }
                            }
                        } else {
                            HStack(alignment: .top, spacing: 14) {
                                VStack(alignment: .leading, spacing: 14) {
                                    attentionCard
                                    recentSessionsCard
                                }
                                .frame(maxWidth: .infinity)

                                VStack(alignment: .leading, spacing: 14) {
                                    devicesMiniCard
                                    if vaultReady {
                                        lastRunCard
                                        activityCard
                                    }
                                }
                                .frame(width: min(480, max(300, (geo.size.width - 56) * 0.36)))
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 2)
                    .padding(.bottom, 28)
                }
            }
        }
        .background(PrismColors.surfaceBase)
    }

    @ViewBuilder
    private var distillCTA: some View {
        if !vaultReady {
            Button {
                onGoPage(.inbox)
            } label: {
                Label(L("连接 Vault"), systemImage: "book.closed")
            }
            .buttonStyle(.prism(.primary, size: .regular))
        } else if memoryController.isCommitting {
            Button {
                onGoPage(.distill)
            } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.7)
                    Text(L("提交中…"))
                }
            }
            .buttonStyle(.prism(.primary, size: .regular))
        } else if memoryController.isRunningAgent {
            Button {
                onGoPage(.distill)
            } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.7)
                    Text(L("整理中…"))
                }
            }
            .buttonStyle(.prism(.primary, size: .regular))
        } else if hasReviewReady {
            Button {
                onGoPage(.distill)
            } label: {
                Label(L("审阅并提交"), systemImage: "checkmark.circle")
            }
            .buttonStyle(.prism(.primary, size: .regular))
        } else {
            Button {
                onStartDistill()
            } label: {
                Label(L("今日整理"), systemImage: "sparkles")
            }
            .buttonStyle(.prism(.primary, size: .regular))
        }
    }

    @ViewBuilder
    private var bannersSection: some View {
        if !sessionController.gatewayRunning {
            AIHubBanner(
                tone: .check,
                symbol: "exclamationmark.triangle",
                title: L("本地检索网关未开启"),
                subtitle: L("Agent 调用 prism-sessions / prism-memory 时会回退为直接读库，跨设备实时查询不可用。")
            ) {
                Button(L("启动网关")) {
                    sessionController.setGatewayManuallyRunning(true)
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }
        }

        if let firstOffline = offlineRemotes.first {
            AIHubBanner(
                tone: .check,
                symbol: "server.rack",
                title: offlineRemotes.count == 1
                    ? L("%@ 当前离线", firstOffline.nodeName)
                    : L("%ld 台设备当前离线", offlineRemotes.count),
                subtitle: L("来自离线设备的会话显示为本地缓存，恢复连接后自动增量同步。")
            ) {
                Button(L("查看设备")) {
                    onGoPage(.devices)
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        }

        if !vaultReady {
            AIHubBanner(
                tone: .info,
                symbol: "book.closed",
                title: L("连接 LLM Wiki Vault 以启用记忆"),
                subtitle: L("会话已可检索；连接 Vault 后才能整理、检索知识库，并向 Agent 提供上下文。")
            ) {
                Button(L("连接 Vault")) {
                    onGoPage(.inbox)
                }
                .buttonStyle(.prism(.primary, size: .small))
            }
        } else if !memoryController.recentBacklogDays.isEmpty && !memoryController.isRunningAgent && !memoryController.backfillQueue.isRunning {
            let backlogDays = memoryController.recentBacklogDays
            let totalPending = backlogDays.reduce(0) { $0 + $1.undistilledSessions }
            let hasLate = backlogDays.contains { $0.lateSyncedSessions > 0 }
            let oldestKey = backlogDays.first?.dateKey
            AIHubBanner(
                tone: .info,
                symbol: "calendar.badge.clock",
                title: L("有 %ld 天历史会话待整理（共 %ld 条）", backlogDays.count, totalPending),
                subtitle: hasLate
                    ? L("包含离线期间或延迟同步的会话，可使用 %ld 线程并行补齐。", min(memoryConfig.batchConcurrency, max(1, backlogDays.count)))
                    : L("使用独立 Git Worktree 按天并行整理（默认 %ld 线程），避免多天内容混入同一篇日记。", min(memoryConfig.batchConcurrency, max(1, backlogDays.count)))
            ) {
                HStack(spacing: 6) {
                    Button(L("查看日历")) {
                        if let oldestKey, let onOpenDistillDate {
                            onOpenDistillDate(oldestKey)
                        } else {
                            onGoPage(.distill)
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Button(L("批量补齐")) {
                        memoryController.startBatchBackfill(
                            dates: backlogDays.map(\.dateKey),
                            pushAtEnd: memoryConfig.autoPushOnCommit
                        )
                        onGoPage(.distill)
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }
            }
        }
    }

    // MARK: - 5-Stage Interactive Pipeline Card

    private func pipelineCard(compact: Bool) -> some View {
        let enabledTools = sessionConfig.enabledTools.count
        let pendingInbox = memoryController.status?.pendingInboxCount ?? 0
        let totalNotes = memoryController.status?.totalNotes ?? 0
        let ctxChars = memoryController.contextPreview?.sections.reduce(0) { $0 + $1.charCount } ?? 0
        let hotLines = memoryController.status?.hotLineCount ?? 0
        let undistilled = memoryController.status?.undistilledSessionCount ?? 0
        let wmMs = memoryController.status?.lastDailyCursorMs ?? 0

        return AIHubCard {
            HStack(spacing: 0) {
                pipelineStage(
                    label: L("采集"),
                    symbol: "antenna.radiowaves.left.and.right",
                    value: "\(enabledTools)",
                    unit: L("个工具"),
                    subtitle: L("%ld/%ld 台设备在线", onlineRemoteCount + 1, enabledRemotes.count + 1),
                    isEnabled: true,
                    needsAttention: false
                ) {
                    onGoPage(.settings)
                }

                pipelineArrow(label: L("扫描"), active: true, compact: compact)

                pipelineStage(
                    label: L("会话"),
                    symbol: "bubble.left.and.text.bubble.right",
                    value: "\(sessionController.totalSessionCount)",
                    unit: L("条"),
                    subtitle: L("本机 %ld · 远端 %ld", sessionController.localSessionCount, max(0, sessionController.totalSessionCount - sessionController.localSessionCount)),
                    isEnabled: true,
                    needsAttention: false
                ) {
                    onGoPage(.sessions)
                }

                pipelineArrow(label: "propose", active: vaultReady, compact: compact)

                pipelineStage(
                    label: L("收件箱"),
                    symbol: "tray",
                    value: vaultReady ? "\(pendingInbox)" : "—",
                    unit: vaultReady ? L("条待处理") : "",
                    subtitle: vaultReady ? L("Agent 工作时投递") : L("未连接 Vault"),
                    isEnabled: vaultReady,
                    needsAttention: vaultReady && pendingInbox > 0
                ) {
                    onGoPage(.inbox)
                }

                pipelineArrow(label: L("整理"), active: vaultReady, compact: compact)

                pipelineStage(
                    label: L("知识库"),
                    symbol: "book.closed",
                    value: vaultReady ? "\(totalNotes)" : "—",
                    unit: vaultReady ? L("个词条") : "",
                    subtitle: vaultReady ? L("体检 %ld 错误 · %ld 提醒", lintErrorCount, lintWarnCount) : L("未连接 Vault"),
                    isEnabled: vaultReady,
                    needsAttention: false
                ) {
                    onGoPage(.knowledge)
                }

                pipelineArrow(label: "context", active: vaultReady, compact: compact)

                pipelineStage(
                    label: L("上下文"),
                    symbol: "square.3.layers.3d",
                    value: vaultReady ? AIHubFormatter.compactCount(ctxChars) : "—",
                    unit: vaultReady ? L("/ 6k 字符") : "",
                    subtitle: vaultReady ? "hot.md \(hotLines)/\(memoryConfig.hotMaxLines)" : L("未连接 Vault"),
                    isEnabled: vaultReady,
                    needsAttention: false
                ) {
                    onGoPage(.context)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: 8) {
                if !vaultReady {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("会话检索已就绪。连接 Vault 后，PrismKit 会在 Markdown 之上维护索引、收件箱与红线校验。"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                } else if memoryController.isCommitting {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                    Text(L("正在提交并推进水位线…"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    AIHubCardLinkButton(title: L("查看进度 ›")) {
                        onGoPage(.distill)
                    }
                } else if memoryController.isRunningAgent {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                    Text(L("正在执行记忆整理…"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    AIHubCardLinkButton(title: L("查看日志 ›")) {
                        onGoPage(.distill)
                    }
                } else if hasReviewReady {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.statusSafeText)
                    Text(L("整理完成：%ld 个文件待审阅。", memoryController.diffReport?.changedFiles.count ?? 0))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    AIHubCardLinkButton(title: L("去审阅 ›")) {
                        onGoPage(.distill)
                    }
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(wmMs > 0
                         ? L("自上次整理（%@）新增 %ld 条会话、%ld 条候选记忆、%ld 份 Raw 原料。", AIHubFormatter.shortDateString(fromMs: wmMs), undistilled, pendingInbox, memoryController.lintReport?.unprocessedRaw.count ?? 0)
                         : L("当前有 %ld 条会话、%ld 条候选记忆待整理。", undistilled, pendingInbox))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    AIHubCardLinkButton(title: L("运行今日整理 ›")) {
                        onStartDistill()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(PrismColors.surfaceBase)
        }
    }

    private func pipelineStage(
        label: String,
        symbol: String,
        value: String,
        unit: String,
        subtitle: String,
        isEnabled: Bool,
        needsAttention: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4.5) {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 14, height: 14)
                        Text(label)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .frame(height: 16, alignment: .leading)
                    .foregroundStyle(PrismColors.textTertiary)

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: value)
                            .font(PrismTypography.numbers(24, weight: .semibold))
                            .foregroundStyle(needsAttention ? PrismColors.statusCheckText : PrismColors.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if !unit.isEmpty {
                            Text(unit)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PrismColors.surfaceCardHover.opacity(hovering ? 1 : 0))
                )
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
    }

    private struct PipelineArrowShape: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let midY = rect.midY
            let tipX = rect.maxX - 1
            let head: CGFloat = 3.5
            path.move(to: CGPoint(x: rect.minX, y: midY))
            path.addLine(to: CGPoint(x: tipX, y: midY))
            path.move(to: CGPoint(x: tipX - head, y: midY - head))
            path.addLine(to: CGPoint(x: tipX, y: midY))
            path.addLine(to: CGPoint(x: tipX - head, y: midY + head))
            return path
        }
    }

    private func pipelineArrow(label: String, active: Bool, compact: Bool) -> some View {
        ZStack {
            PipelineArrowShape()
                .stroke(
                    PrismColors.borderStrong,
                    style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
                )
                .frame(maxWidth: compact ? 28 : 80)
                .frame(height: 10)
                .padding(.horizontal, compact ? 4 : 10)

            if !compact {
                Text(verbatim: label)
                    .font(PrismTypography.monospaced(9.5))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(y: -12)
            }
        }
        .frame(minWidth: compact ? 24 : 62, maxWidth: .infinity)
        .opacity(active ? 1 : 0.4)
    }

    // MARK: - Attention Card

    private struct AttentionRowItem: Identifiable {
        let id: String
        let icon: String
        let tone: Tone
        let title: String
        let subtitle: String
        let actionLabel: String
        let isPrimary: Bool
        let action: () -> Void

        enum Tone {
            case off, check, info, danger

            var fg: Color {
                switch self {
                case .off: PrismColors.textSecondary
                case .check: PrismColors.statusCheckText
                case .info: PrismColors.statusInfoText
                case .danger: PrismColors.statusDangerText
                }
            }

            var bg: Color {
                switch self {
                case .off: PrismColors.fillSecondary
                case .check: PrismColors.statusCheckFill
                case .info: PrismColors.statusInfoFill
                case .danger: PrismColors.statusDangerFill
                }
            }
        }
    }

    private var attentionItems: [AttentionRowItem] {
        var rows: [AttentionRowItem] = []
        if !sessionController.gatewayRunning {
            rows.append(AttentionRowItem(
                id: "gw",
                icon: "powerplug",
                tone: .off,
                title: L("本地检索网关未开启"),
                subtitle: L("CLI 与 Skill 回退为直接读库"),
                actionLabel: L("启动"),
                isPrimary: false,
                action: { sessionController.setGatewayManuallyRunning(true) }
            ))
        }
        if let firstOff = offlineRemotes.first {
            rows.append(AttentionRowItem(
                id: "offline",
                icon: "server.rack",
                tone: .check,
                title: L("%@ 当前离线", firstOff.nodeName),
                subtitle: L("%ld 条会话使用本地缓存", firstOff.cachedSessionCount),
                actionLabel: L("查看"),
                isPrimary: false,
                action: { onGoPage(.devices) }
            ))
        }
        if vaultReady {
            if let verify = memoryController.diffReport?.verifyReport, !verify.passed {
                let firstPath = verify.violations.first?.path ?? ""
                rows.append(AttentionRowItem(
                    id: "verify_failed",
                    icon: "exclamationmark.shield",
                    tone: .danger,
                    title: L("红线校验未通过（%ld 项违规）", verify.violations.count),
                    subtitle: firstPath.isEmpty ? L("点击用 AI 一键修复") : firstPath,
                    actionLabel: L("去修复"),
                    isPrimary: true,
                    action: { onGoPage(.distill) }
                ))
            }
            if hasReviewReady {
                rows.append(AttentionRowItem(
                    id: "review",
                    icon: "sparkles",
                    tone: .info,
                    title: L("整理完成，%ld 个文件待审阅", memoryController.diffReport?.changedFiles.count ?? 0),
                    subtitle: L("提交后推进水位线"),
                    actionLabel: L("审阅"),
                    isPrimary: true,
                    action: { onGoPage(.distill) }
                ))
            }
            let pending = memoryController.status?.pendingInboxCount ?? 0
            if pending > 0 {
                rows.append(AttentionRowItem(
                    id: "inbox",
                    icon: "tray",
                    tone: .check,
                    title: L("%ld 条候选记忆待处理", pending),
                    subtitle: L("整理前可编辑、合并或忽略"),
                    actionLabel: L("处理"),
                    isPrimary: false,
                    action: { onGoPage(.inbox) }
                ))
            }
            let undistilled = memoryController.status?.undistilledSessionCount ?? 0
            if !hasReviewReady && undistilled > 0 {
                rows.append(AttentionRowItem(
                    id: "undistilled",
                    icon: "bubble.left.and.text.bubble.right",
                    tone: .info,
                    title: L("%ld 条会话尚未整理", undistilled),
                    subtitle: L("使用 %@ 编译", memoryConfig.runnerDisplayLabel),
                    actionLabel: L("整理"),
                    isPrimary: false,
                    action: onStartDistill
                ))
            }
            if lintErrorCount > 0 {
                let firstBroken = memoryController.lintReport?.brokenLinks.first?.path ?? ""
                rows.append(AttentionRowItem(
                    id: "lint",
                    icon: "link",
                    tone: .danger,
                    title: L("%ld 项体检错误", lintErrorCount),
                    subtitle: firstBroken.isEmpty ? L("查看体检报告") : firstBroken,
                    actionLabel: L("查看"),
                    isPrimary: false,
                    action: onGoToKnowledgeHealth
                ))
            } else {
                let lint = memoryController.lintReport
                let warnTotal = (lint?.unprocessedRaw.count ?? 0)
                    + (lint?.orphanNotes.count ?? 0)
                    + (lint?.unindexedWiki.count ?? 0)
                    + (lint?.missingFrontmatter.count ?? 0)
                    + (lint?.lowConfidence.count ?? 0)
                if warnTotal > 0 {
                    rows.append(AttentionRowItem(
                        id: "lint_warn",
                        icon: "waveform.path.ecg",
                        tone: .check,
                        title: L("%ld 项体检提醒待处理", warnTotal),
                        subtitle: L("支持 AI 一键摄入、补链与规范修复"),
                        actionLabel: L("去处理"),
                        isPrimary: false,
                        action: onGoToKnowledgeHealth
                    ))
                }
            }
        } else {
            rows.append(AttentionRowItem(
                id: "vault",
                icon: "book.closed",
                tone: .info,
                title: L("尚未连接 LLM Wiki Vault"),
                subtitle: L("连接后启用收件箱、整理与知识库"),
                actionLabel: L("连接"),
                isPrimary: true,
                action: { onGoPage(.inbox) }
            ))
        }
        return rows
    }

    private var attentionCard: some View {
        let items = attentionItems
        return AIHubCard {
            AIHubCardHeader(title: L("需要处理"), subtitle: L("%ld 项", items.count))
            if items.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PrismColors.statusSafeText)
                    Text(L("一切就绪，暂无需要处理的事项"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(item.tone.fg)
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(item.tone.bg))

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                            Text(item.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        Button(item.actionLabel, action: item.action)
                            .buttonStyle(.prism(item.isPrimary ? .primary : .secondary, size: .small))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: - Recent Sessions Card

    private var recentSessionsCard: some View {
        let list = sessionController.recentSessions.isEmpty
            ? Array(sessionController.sessions.prefix(5))
            : Array(sessionController.recentSessions.prefix(5))
        return AIHubCard {
            AIHubCardHeader(title: L("最近会话")) {
                AIHubCardLinkButton(title: L("全部 %ld 条 ›", sessionController.totalSessionCount)) {
                    onGoPage(.sessions)
                }
            }

            if list.isEmpty {
                Text(L("暂无会话记录，点击「立即同步」开始扫描"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.globalID) { idx, session in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    let link = vaultReady ? memoryController.memoryLink(for: session) : nil
                    Button {
                        onOpenSession(session.globalID)
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 10) {
                                AIHubToolMark(tool: session.tool)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(session.title.isEmpty ? L("未命名会话") : session.title)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(PrismColors.textPrimary)
                                        .lineLimit(1)
                                    Text("\(session.nodeName.isEmpty ? L("本机") : session.nodeName) · \(session.projectName.isEmpty ? AISessionToolCatalog.displayName(for: session.tool) : session.projectName)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(PrismColors.textTertiary)
                                        .lineLimit(1)
                                }
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                                if let link {
                                    AIHubDistillStateDot(link: link)
                                }

                                Text(AIHubFormatter.shortDateString(fromMs: session.updatedAtMs))
                                    .font(PrismTypography.numbers(11, weight: .regular))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .frame(minWidth: 38, alignment: .trailing)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(hovering ? PrismColors.surfaceCardHover : Color.clear)
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Devices Mini Card

    private var devicesMiniCard: some View {
        AIHubCard {
            AIHubCardHeader(title: L("设备")) {
                AIHubCardLinkButton(title: L("管理 ›")) {
                    onGoPage(.devices)
                }
            }

            deviceMiniRow(
                platform: "macos",
                name: AISessionAdapters.defaultLocalNodeName(),
                isLocal: true,
                subtitle: L("%ld 条会话 · 本机索引", sessionController.localSessionCount),
                level: .ok
            )

            ForEach(sessionConfig.pairedNodes) { node in
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                let status = sessionController.nodeStates[node.nodeID]?.connectionStatus ?? .checking
                let subtitle: String = {
                    switch status {
                    case .online:
                        return L("%ld 条会话 · %@同步", node.cachedSessionCount, AIHubFormatter.relativeString(fromMs: node.lastSyncedAtMs ?? 0))
                    case .checking:
                        return L("检测中…")
                    case .offline:
                        return L("离线 · 使用缓存 (%ld 条)", node.cachedSessionCount)
                    }
                }()
                let level: AIHubStatusDot.Level = !node.enabled ? .off : (status == .online ? .ok : (status == .checking ? .off : .warn))
                deviceMiniRow(
                    platform: node.platform,
                    name: node.nodeName,
                    isLocal: false,
                    subtitle: subtitle,
                    level: level
                )
            }
        }
    }

    private func deviceMiniRow(platform: String, name: String, isLocal: Bool, subtitle: String, level: AIHubStatusDot.Level) -> some View {
        HStack(spacing: 10) {
            AIHubOSIconBox(symbol: AIHubFormatter.platformSymbol(platform), size: .small)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    if isLocal {
                        Text(L("本机"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            AIHubStatusDot(level: level)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Last Run Card

    private var lastRunCard: some View {
        AIHubCard {
            AIHubCardHeader(title: L("上次整理")) {
                AIHubCardLinkButton(title: L("记录 ›")) {
                    onGoPage(.distill)
                }
            }
            if let run = memoryController.recentRuns.first {
                VStack(alignment: .leading, spacing: 6) {
                    kvRow(L("时间"), "\(AIHubFormatter.shortDateString(fromMs: run.startedAtMs)) · \(run.kind == "weekly" ? L("每周") : L("每日"))")
                    kvRow(L("执行器"), "\(run.runner) · \(AIHubFormatter.formatDuration(Double(run.durationSec)))")
                    kvRow(L("写入"), L("%ld 个文件 · 归档 %ld 条收件箱", run.changedFileCount, run.appliedInboxCount))
                    kvRow(L("提交"), run.commitHash.isEmpty ? "—" : run.commitHash, mono: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                Text(L("尚无整理记录"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
    }

    private func kvRow(_ key: String, _ value: String, mono: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(key)
                .font(.system(size: 12))
                .foregroundStyle(PrismColors.textTertiary)
                .frame(width: 48, alignment: .leading)
            Text(verbatim: value)
                .font(mono ? PrismTypography.monospaced(11.5) : .system(size: 12))
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(1)
            Spacer()
        }
    }

    // MARK: - Memory Activity Card

    private var activityCard: some View {
        let items = memoryController.recentActivity
        return AIHubCard {
            AIHubCardHeader(title: L("记忆动态"), subtitle: "log.md")
            if items.isEmpty {
                Text(L("log.md 暂无近期记录"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.prefix(6).enumerated()), id: \.element.id) { idx, item in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(spacing: 0) {
                                Circle()
                                    .strokeBorder(PrismColors.textTertiary, lineWidth: 1.5)
                                    .background(Circle().fill(PrismColors.surfaceCard))
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 5)
                                if idx < min(items.count, 6) - 1 {
                                    Rectangle()
                                        .fill(PrismColors.borderSubtle)
                                        .frame(width: 1, height: 18)
                                }
                            }
                            Text(item.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(2)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: item.timestamp)
                                .font(PrismTypography.numbers(11, weight: .regular))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
        }
    }
}

struct AIHubDistillStateDot: View {
    let link: AISessionMemoryLink

    var body: some View {
        switch link.status {
        case .pending:
            HStack(spacing: 4) {
                Circle().fill(PrismColors.statusInfoText).frame(width: 6, height: 6)
                Text(L("未整理"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PrismColors.statusInfoText)
            }
        case .proposed:
            HStack(spacing: 4) {
                Circle().fill(PrismColors.statusCheckText).frame(width: 6, height: 6)
                Text(L("已提炼 %ld", max(1, link.inboxItemIDs.count)))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PrismColors.statusCheckText)
            }
        case .distilled:
            HStack(spacing: 4) {
                Circle().strokeBorder(PrismColors.textTertiary, lineWidth: 1).frame(width: 6, height: 6)
                Text(L("已整理"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)
            }
        }
    }
}
