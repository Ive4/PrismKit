// SPDX-License-Identifier: MIT

import SwiftUI

struct AIMemoryDistillCalendarCard: View {
    @ObservedObject var memoryController: AIMemoryController
    @ObservedObject var ui: AIMemoryDistillUIState
    let hasUncommittedChanges: Bool
    let onOpenSession: (String) -> Void
    let onOpenNote: (String) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 7)

    private var weekdayLabels: [String] {
        [L("一"), L("二"), L("三"), L("四"), L("五"), L("六"), L("日")]
    }

    private var monthSummary: AIMemoryCalendarMonthSummary? {
        memoryController.calendarMonth
    }

    private var year: Int {
        monthSummary?.year ?? memoryController.displayedCalendarYear
    }

    private var month: Int {
        monthSummary?.month ?? memoryController.displayedCalendarMonth
    }

    private var days: [AIMemoryCalendarDaySummary] {
        monthSummary?.days ?? []
    }

    private var pendingDayKeys: [String] {
        monthSummary?.pendingDayKeys ?? []
    }

    private var isViewingCurrentMonth: Bool {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        return comps.year == year && comps.month == month
    }

    private var activeDateKey: String {
        memoryController.selectedCalendarDate ?? AIMemoryController.todayDateKey()
    }

    private var selectedDay: AIMemoryCalendarDaySummary? {
        if let exact = days.first(where: { $0.dateKey == activeDateKey }) {
            return exact
        }
        if let today = days.first(where: \.isToday) {
            return today
        }
        return nil
    }

    private var leadingBlankSlots: Int {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        let cal = Calendar.current
        guard let firstDate = cal.date(from: comps) else { return 0 }
        let weekday = cal.component(.weekday, from: firstDate)
        return (weekday + 5) % 7
    }

    private var monthSubtitle: String {
        let total = monthSummary?.totalSessionsInMonth ?? 0
        let pendingCount = pendingDayKeys.count
        if total == 0 {
            return L("本月暂无有效会话")
        }
        if pendingCount == 0 {
            return L("本月 %ld 条会话 · 已全部整理", total)
        }
        return L("本月 %ld 条会话 · %ld 天待整理", total, pendingCount)
    }

    var body: some View {
        AIHubCard {
            calendarHeader
            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
            VStack(spacing: 8) {
                weekdayHeaderRow
                monthGrid
                legendRow
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if let day = selectedDay {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                selectedDayDetailStrip(day)
            }
        }
    }

    // MARK: - Header

    private var calendarHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Button {
                    memoryController.shiftCalendarMonth(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("上个月"))

                Text(L("%ld 年 %ld 月", year, month))
                    .font(PrismTypography.numbers(13.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .frame(minWidth: 96, alignment: .center)

                Button {
                    memoryController.shiftCalendarMonth(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("下个月"))
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))

            if !isViewingCurrentMonth || memoryController.selectedCalendarDate != AIMemoryController.todayDateKey() {
                Button(L("今天")) {
                    memoryController.jumpCalendarToToday()
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            Text(monthSubtitle)
                .font(.system(size: 12))
                .foregroundStyle(pendingDayKeys.isEmpty && (monthSummary?.totalSessionsInMonth ?? 0) > 0
                                 ? PrismColors.statusSafeText
                                 : PrismColors.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if memoryController.backfillQueue.isRunning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                    Text(L("补齐中 %ld/%ld", memoryController.backfillQueue.finishedCount, memoryController.backfillQueue.totalCount))
                        .font(PrismTypography.numbers(11.5, weight: .medium))
                        .foregroundStyle(PrismColors.statusInfoText)
                    Button(L("停止")) {
                        memoryController.cancelBatchBackfill()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            } else if !pendingDayKeys.isEmpty {
                Button {
                    memoryController.startBatchBackfill(dates: pendingDayKeys, pushAtEnd: ui.pushAfterCommit)
                } label: {
                    Label(L("逐日补齐 (%ld天)", pendingDayKeys.count), systemImage: "wand.and.stars")
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(memoryController.isRunningAgent || hasUncommittedChanges)
                .help(hasUncommittedChanges ? L("请先提交或放弃当前未提交改动") : L("按日期从旧到新逐日整理并提交"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Grid

    private var weekdayHeaderRow: some View {
        LazyVGrid(columns: columns, spacing: 5) {
            ForEach(Array(weekdayLabels.enumerated()), id: \.offset) { _, label in
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
            }
        }
    }

    private var monthGrid: some View {
        LazyVGrid(columns: columns, spacing: 5) {
            ForEach(0..<leadingBlankSlots, id: \.self) { _ in
                Color.clear
                    .frame(height: 50)
            }
            ForEach(days) { day in
                dayCell(day)
            }
        }
    }

    private func dayNumber(from dateKey: String) -> String {
        if let last = dateKey.split(separator: "-").last, let num = Int(last) {
            return "\(num)"
        }
        return dateKey
    }

    private func dayCell(_ day: AIMemoryCalendarDaySummary) -> some View {
        let isSelected = (day.dateKey == activeDateKey)
        let isBatchCurrent = (memoryController.backfillQueue.isRunning && memoryController.backfillQueue.currentDate == day.dateKey)
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)

        let baseFill: Color = {
            if isBatchCurrent { return PrismColors.statusInfoFill }
            if isSelected { return PrismColors.statusInfoFill.opacity(0.65) }
            switch day.state {
            case .distilled: return PrismColors.statusSafeFill.opacity(0.35)
            case .partial: return PrismColors.statusCheckFill.opacity(0.45)
            case .pending: return PrismColors.statusInfoFill.opacity(0.30)
            case .empty: return PrismColors.surfaceBase
            }
        }()

        let borderColor: Color = {
            if isBatchCurrent { return PrismColors.statusInfoText }
            if isSelected { return PrismColors.actionPrimary }
            return PrismColors.borderSubtle
        }()

        return Button {
            ui.calendarDaySessionsExpanded = false
            memoryController.selectCalendarDate(day.dateKey)
        } label: {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(dayNumber(from: day.dateKey))
                            .font(PrismTypography.numbers(11.5, weight: day.isToday || isSelected ? .semibold : .medium))
                            .foregroundStyle(day.isToday ? PrismColors.onActionPrimary : PrismColors.textPrimary)
                            .padding(.horizontal, day.isToday ? 5 : 0)
                            .frame(minWidth: day.isToday ? 18 : nil, minHeight: day.isToday ? 16 : nil)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(day.isToday ? PrismColors.actionPrimary : Color.clear)
                            )

                        Spacer(minLength: 2)

                        if isBatchCurrent {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.55)
                                .frame(width: 10, height: 10)
                        } else if let dotColor = stateDotColor(day.state) {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6, height: 6)
                        }
                    }

                    Spacer(minLength: 0)

                    if day.totalSessions > 0 {
                        if day.state == .partial {
                            HStack(spacing: 2) {
                                Text("\(day.totalSessions)")
                                    .foregroundStyle(PrismColors.textSecondary)
                                Text("+\(day.undistilledSessions)")
                                    .foregroundStyle(PrismColors.statusCheckText)
                            }
                            .font(PrismTypography.numbers(10.5, weight: .semibold))
                            .lineLimit(1)
                        } else {
                            Text(L("%ld 条", day.totalSessions))
                                .font(PrismTypography.numbers(10.5, weight: .medium))
                                .foregroundStyle(day.state == .distilled ? PrismColors.statusSafeText : PrismColors.textSecondary)
                                .lineLimit(1)
                        }
                    } else if day.hasDailyNote {
                        Text(L("日记"))
                            .font(.system(size: 10))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    } else {
                        Text(" ")
                            .font(.system(size: 10))
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: .topLeading)
                .background(shape.fill(hovering && !isSelected && !day.isFuture ? PrismColors.surfaceCardHover : baseFill))
                .overlay(
                    shape.strokeBorder(borderColor, lineWidth: (isSelected || isBatchCurrent) ? 1.5 : 0.5)
                        .allowsHitTesting(false)
                )
            }
        }
        .buttonStyle(.plain)
        .disabled(day.isFuture)
        .opacity(day.isFuture ? 0.38 : 1)
    }

    private func stateDotColor(_ state: AIMemoryDayDistillState) -> Color? {
        switch state {
        case .distilled: return PrismColors.statusSafeText
        case .partial: return PrismColors.statusCheckText
        case .pending: return PrismColors.statusInfoText
        case .empty: return nil
        }
    }

    private var legendRow: some View {
        HStack(spacing: 12) {
            legendItem(color: PrismColors.statusSafeText, label: L("已整理"))
            legendItem(color: PrismColors.statusCheckText, label: L("部分·迟到待补"))
            legendItem(color: PrismColors.statusInfoText, label: L("待整理"))
            legendItem(color: PrismColors.borderStrong, label: L("无会话"), hollow: true)
            Spacer()
            Text(L("点击日期查看并定向整理"))
                .font(.system(size: 11))
                .foregroundStyle(PrismColors.textTertiary)
        }
        .padding(.top, 2)
    }

    private func legendItem(color: Color, label: String, hollow: Bool = false) -> some View {
        HStack(spacing: 4) {
            if hollow {
                Circle()
                    .strokeBorder(color, lineWidth: 1)
                    .frame(width: 6, height: 6)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(PrismColors.textTertiary)
        }
    }

    // MARK: - Selected Day Detail Strip

    private func selectedDayDetailStrip(_ day: AIMemoryCalendarDaySummary) -> some View {
        let entries = memoryController.selectedDayEntries
        let shownEntries = ui.calendarDaySessionsExpanded ? entries : Array(entries.prefix(5))
        let deviceText = day.deviceBreakdown
            .sorted { $0.value > $1.value }
            .map { "\($0.key) \($0.value)" }
            .joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: day.dateKey)
                    .font(PrismTypography.numbers(13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)

                statusBadge(for: day)

                if !deviceText.isEmpty {
                    Text(verbatim: deviceText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if let notePath = day.dailyNotePath {
                    Button {
                        onOpenNote(notePath)
                    } label: {
                        Text(L("打开 Daily ›"))
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }

                if day.undistilledSessions > 0 && !day.isFuture {
                    Button {
                        Task { await memoryController.runAgentDistillation(weekly: false, targetDate: day.dateKey) }
                    } label: {
                        Label(
                            day.hasDailyNote
                                ? L("增量补录（%ld 条）", day.undistilledSessions)
                                : L("整理此日（%ld 条）", day.undistilledSessions),
                            systemImage: "sparkles"
                        )
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(memoryController.isRunningAgent || memoryController.backfillQueue.isRunning || hasUncommittedChanges)
                }
            }

            if entries.isEmpty {
                Text(day.hasDailyNote
                     ? L("当天无有效会话记录，但已存在 Daily 笔记。")
                     : L("当天无有效会话记录（可能为休眠/关机日）。"))
                    .font(.system(size: 12))
                    .foregroundStyle(PrismColors.textTertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shownEntries.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        }
                        Button {
                            onOpenSession(item.entry.globalID)
                        } label: {
                            HoverReader { hovering in
                                HStack(spacing: 8) {
                                    AIHubToolMark(tool: item.entry.tool, size: .mini)
                                    Text(item.entry.title.isEmpty ? L("未命名会话") : item.entry.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(PrismColors.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    if !item.entry.nodeName.isEmpty {
                                        Text(verbatim: item.entry.nodeName)
                                            .font(.system(size: 11))
                                            .foregroundStyle(PrismColors.textTertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    PrismBadgePill(
                                        text: item.distilled ? L("已整理") : L("待整理"),
                                        textColor: item.distilled ? PrismColors.statusSafeText : PrismColors.statusInfoText,
                                        bgTint: item.distilled ? .green : .blue,
                                        density: .compact
                                    )
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase)
                                .contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )

                if entries.count > 5 {
                    Button {
                        ui.calendarDaySessionsExpanded.toggle()
                    } label: {
                        Text(ui.calendarDaySessionsExpanded
                             ? L("收起会话列表")
                             : L("展开全部 %ld 条会话", entries.count))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(PrismColors.surfaceBase.opacity(0.6))
    }

    @ViewBuilder
    private func statusBadge(for day: AIMemoryCalendarDaySummary) -> some View {
        switch day.state {
        case .distilled:
            PrismBadgePill(text: L("已整理"), textColor: PrismColors.statusSafeText, bgTint: .green)
        case .partial:
            if day.lateSyncedSessions > 0 {
                PrismBadgePill(text: L("含 %ld 条迟到同步", day.lateSyncedSessions), textColor: PrismColors.statusCheckText, bgTint: .orange)
            } else {
                PrismBadgePill(text: L("待补 %ld 条", day.undistilledSessions), textColor: PrismColors.statusCheckText, bgTint: .orange)
            }
        case .pending:
            PrismBadgePill(text: L("%ld 条待整理", day.undistilledSessions), textColor: PrismColors.statusInfoText, bgTint: .blue)
        case .empty:
            PrismBadgePill(text: L("无会话"), textColor: PrismColors.statusNeutralText, bgTint: .secondary)
        }
    }
}

struct AIMemoryBackfillQueueBanner: View {
    @ObservedObject var memoryController: AIMemoryController
    let hasUncommittedChanges: Bool

    private var queue: AIMemoryBackfillQueueState {
        memoryController.backfillQueue
    }

    var body: some View {
        if queue.isRunning {
            runningCard
        } else if let failedDate = queue.failedDate {
            pausedCard(failedDate: failedDate)
        }
    }

    private var runningCard: some View {
        let total = max(1, queue.totalCount)
        let done = queue.finishedCount
        let progress = Double(done) / Double(total)

        return AIHubCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(L("正在逐日补齐 · 第 %ld/%ld 天（%@）", min(done + 1, total), total, queue.currentDate ?? ""))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer()
                    Button {
                        memoryController.cancelBatchBackfill()
                    } label: {
                        Label(L("停止补齐"), systemImage: "stop.fill")
                            .foregroundStyle(PrismColors.statusDangerText)
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }

                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(PrismColors.statusInfoText)

                dateChipsRow
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func pausedCard(failedDate: String) -> some View {
        AIHubCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("逐日补齐已暂停于 %@", failedDate))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                        if !queue.failureReason.isEmpty {
                            Text(queue.failureReason)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Button(L("清除状态")) {
                            memoryController.clearBackfillQueueStatus()
                        }
                        .buttonStyle(.prism(.quiet, size: .small))

                        Button {
                            memoryController.resumeBatchBackfillFromFailure()
                        } label: {
                            Label(L("从该日继续补齐"), systemImage: "play.fill")
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                        .disabled(memoryController.isRunningAgent || hasUncommittedChanges)
                    }
                }

                dateChipsRow
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var dateChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(queue.dates, id: \.self) { dateKey in
                    let isDone = queue.completedDates.contains(dateKey)
                    let isSkipped = queue.skippedDates.contains(dateKey)
                    let isFailed = (queue.failedDate == dateKey)
                    let isCurrent = (queue.isRunning && queue.currentDate == dateKey)
                    let shortLabel = dateKey.count >= 5 ? String(dateKey.suffix(5)) : dateKey

                    HStack(spacing: 4) {
                        if isDone {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(PrismColors.statusSafeText)
                        } else if isFailed {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(PrismColors.statusDangerText)
                        } else if isCurrent {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.55)
                                .frame(width: 10, height: 10)
                        } else if isSkipped {
                            Image(systemName: "forward.circle")
                                .font(.system(size: 10))
                                .foregroundStyle(PrismColors.textTertiary)
                        } else {
                            Image(systemName: "circle")
                                .font(.system(size: 10))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        Text(verbatim: shortLabel)
                            .font(PrismTypography.numbers(11, weight: isCurrent || isFailed ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? PrismColors.statusInfoText : (isFailed ? PrismColors.statusDangerText : PrismColors.textSecondary))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isCurrent ? PrismColors.statusInfoFill : (isDone ? PrismColors.statusSafeFill : (isFailed ? PrismColors.statusDangerFill : PrismColors.fillSecondary)))
                    )
                }
            }
        }
    }
}
