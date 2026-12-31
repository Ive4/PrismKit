// SPDX-License-Identifier: MIT

import SwiftUI

struct AIMemoryDistillCalendarCard: View {
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIMemoryDistillUIState
    let hasUncommittedChanges: Bool
    let onOpenSession: (String) -> Void
    let onOpenNote: (String) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 7)

    private var weekdayLabels: [String] {
        [L("一"), L("二"), L("三"), L("四"), L("五"), L("六"), L("日")]
    }

    private var year: Int {
        memoryController.displayedCalendarYear
    }

    private var month: Int {
        memoryController.displayedCalendarMonth
    }

    private var monthSummary: AIMemoryCalendarMonthSummary? {
        guard let m = memoryController.calendarMonth, m.year == year, m.month == month else {
            return nil
        }
        return m
    }

    private var days: [AIMemoryCalendarDaySummary] {
        if let summary = monthSummary {
            return summary.days
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        let cal = Calendar.current
        guard let firstDate = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstDate) else {
            return []
        }
        let todayKey = AIMemoryController.todayDateKey()
        return range.map { day in
            let dateKey = String(format: "%04d-%02d-%02d", year, month, day)
            return AIMemoryCalendarDaySummary(
                dateKey: dateKey,
                totalSessions: 0,
                distilledSessions: 0,
                undistilledSessions: 0,
                lateSyncedSessions: 0,
                hasDailyNote: false,
                dailyNotePath: nil,
                deviceBreakdown: [:],
                toolBreakdown: [:],
                state: .empty,
                isToday: dateKey == todayKey,
                isFuture: dateKey > todayKey
            )
        }
    }

    private var pendingDayKeys: [String] {
        monthSummary?.pendingDayKeys ?? []
    }

    private var missingDailyDayKeys: [String] {
        monthSummary?.missingDailyDayKeys ?? []
    }

    private var backfillableDayKeys: [String] {
        monthSummary?.backfillableDayKeys ?? []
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
        let missingCount = missingDailyDayKeys.count
        if total == 0 {
            return L("本月暂无有效会话")
        }
        if pendingCount == 0 && missingCount == 0 {
            return L("本月 %ld 条会话 · 已全部整理", total)
        }
        if pendingCount == 0 {
            return L("本月 %ld 条会话 · %ld 天缺每日复盘", total, missingCount)
        }
        if missingCount == 0 {
            return L("本月 %ld 条会话 · %ld 天待整理", total, pendingCount)
        }
        return L("本月 %ld 条会话 · %ld 待整理 · %ld 缺复盘", total, pendingCount, missingCount)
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
                .foregroundStyle(backfillableDayKeys.isEmpty && (monthSummary?.totalSessionsInMonth ?? 0) > 0
                                 ? PrismColors.statusSafeText
                                 : PrismColors.textSecondary)
                .lineLimit(1)

            if memoryController.isLoadingCalendar {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
            }

            Spacer(minLength: 8)

            if memoryController.backfillQueue.isRunning && !memoryController.backfillQueue.isWeekly {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                    Text(memoryController.backfillQueue.concurrency > 1
                         ? L("并行补齐 %ld/%ld（%ld线程）", memoryController.backfillQueue.finishedCount, memoryController.backfillQueue.totalCount, memoryController.backfillQueue.concurrency)
                         : L("补齐中 %ld/%ld", memoryController.backfillQueue.finishedCount, memoryController.backfillQueue.totalCount))
                        .font(PrismTypography.numbers(11.5, weight: .medium))
                        .foregroundStyle(PrismColors.statusInfoText)
                    Button(L("停止")) {
                        memoryController.cancelBatchBackfill()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            } else if !backfillableDayKeys.isEmpty {
                HStack(spacing: 6) {
                    if backfillableDayKeys.count > 1 {
                        AIMemoryConcurrencyMenuPill(
                            memoryController: memoryController,
                            memoryConfig: $memoryConfig,
                            disabled: memoryController.isRunningAgent || memoryController.backfillQueue.isRunning
                        )
                    }
                    Button {
                        memoryController.startBatchBackfill(dates: backfillableDayKeys, pushAtEnd: ui.pushAfterCommit)
                    } label: {
                        Label(
                            backfillableDayKeys.count > 1 && memoryConfig.batchConcurrency > 1
                                ? L("批量补齐 (%ld天 · %ld线程)", backfillableDayKeys.count, min(memoryConfig.batchConcurrency, backfillableDayKeys.count))
                                : L("逐日补齐 (%ld天)", backfillableDayKeys.count),
                            systemImage: "wand.and.stars"
                        )
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(memoryController.isRunningAgent || memoryController.backfillQueue.isRunning || memoryController.isCommitting || memoryController.isDiscardingChanges || hasUncommittedChanges)
                    .help(hasUncommittedChanges ? L("请先提交或放弃当前未提交改动") : L("使用独立 Git Worktree 批量整理并自动合并提交"))
                }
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
        let isBatchCurrent = memoryController.backfillQueue.isDateActive(day.dateKey)
        let isBatchFailed = !memoryController.backfillQueue.isRunning && memoryController.backfillQueue.isDateFailed(day.dateKey)
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)

        let baseFill: Color = {
            if isBatchCurrent { return PrismColors.statusInfoFill }
            if isBatchFailed { return PrismColors.statusDangerFill.opacity(0.6) }
            if isSelected { return PrismColors.statusInfoFill.opacity(0.65) }
            switch day.state {
            case .distilled: return PrismColors.statusSafeFill.opacity(0.35)
            case .partial: return PrismColors.statusCheckFill.opacity(0.45)
            case .missingDaily: return PrismColors.statusCheckFill.opacity(0.28)
            case .pending: return PrismColors.statusInfoFill.opacity(0.30)
            case .empty: return PrismColors.surfaceBase
            }
        }()

        let borderColor: Color = {
            if isBatchCurrent { return PrismColors.statusInfoText }
            if isBatchFailed { return PrismColors.statusDangerText }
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
                        } else if day.state == .missingDaily {
                            Circle()
                                .strokeBorder(PrismColors.statusCheckText, lineWidth: 1.5)
                                .frame(width: 6, height: 6)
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
                                .foregroundStyle(
                                    day.state == .distilled
                                        ? PrismColors.statusSafeText
                                        : (day.state == .missingDaily ? PrismColors.statusCheckText : PrismColors.textSecondary)
                                )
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
        case .missingDaily: return PrismColors.statusCheckText
        case .pending: return PrismColors.statusInfoText
        case .empty: return nil
        }
    }

    private var legendRow: some View {
        HStack(spacing: 10) {
            legendItem(color: PrismColors.statusSafeText, label: L("已整理"))
            legendItem(color: PrismColors.statusCheckText, label: L("部分·迟到待补"))
            legendItem(color: PrismColors.statusCheckText, label: L("缺复盘"), hollow: true)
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
                    .disabled(memoryController.isRunningAgent || memoryController.backfillQueue.isRunning || memoryController.isCommitting || memoryController.isDiscardingChanges || hasUncommittedChanges)
                } else if day.state == .missingDaily && !day.isFuture {
                    Button {
                        Task {
                            await memoryController.runAgentDistillation(
                                weekly: false,
                                targetDate: day.dateKey,
                                includeAlreadyDistilled: true
                            )
                        }
                    } label: {
                        Label(L("补写此日 Daily（%ld 条）", day.totalSessions), systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(memoryController.isRunningAgent || memoryController.backfillQueue.isRunning || memoryController.isCommitting || memoryController.isDiscardingChanges || hasUncommittedChanges)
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
        case .missingDaily:
            PrismBadgePill(text: L("缺每日复盘"), textColor: PrismColors.statusCheckText, bgTint: .orange)
        case .pending:
            PrismBadgePill(text: L("%ld 条待整理", day.undistilledSessions), textColor: PrismColors.statusInfoText, bgTint: .blue)
        case .empty:
            PrismBadgePill(text: L("无会话"), textColor: PrismColors.statusNeutralText, bgTint: .secondary)
        }
    }
}

struct AIMemoryWeeklyListCard: View {
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIMemoryDistillUIState
    let hasUncommittedChanges: Bool
    let onOpenNote: (String) -> Void

    private var allWeeks: [AIMemoryWeeklySummary] {
        memoryController.weeklySummaries
    }

    private var activeWeekKey: String {
        memoryController.selectedWeekKey ?? AIMemoryController.currentWeekKey()
    }

    private var visibleWeeks: [AIMemoryWeeklySummary] {
        if ui.showEmptyWeeks {
            return allWeeks
        }
        return allWeeks.filter { $0.state != .empty || $0.isCurrentWeek }
    }

    private var emptyWeekCount: Int {
        allWeeks.filter { $0.state == .empty && !$0.isCurrentWeek }.count
    }

    private var completedCount: Int {
        allWeeks.filter { $0.state == .completed }.count
    }

    private var backfillableWeeksChronological: [String] {
        allWeeks
            .filter { !$0.hasWeeklyNote && ($0.dailyNoteCount > 0 || $0.totalSessions > 0) }
            .map(\.weekKey)
            .sorted()
    }

    private var headerSubtitle: String {
        if allWeeks.isEmpty {
            return L("近 12 周暂无数据")
        }
        let pendingCount = backfillableWeeksChronological.count
        if pendingCount == 0 {
            return completedCount > 0
                ? L("近 12 周 · 已生成 %ld 周（全部覆盖）", completedCount)
                : L("近 12 周暂无待生成周报")
        }
        return L("近 12 周 · 已生成 %ld 周 · %ld 周待补", completedCount, pendingCount)
    }

    var body: some View {
        AIHubCard {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("周复盘清单"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(backfillableWeeksChronological.isEmpty && completedCount > 0
                                         ? PrismColors.statusSafeText
                                         : PrismColors.textSecondary)
                }

                Spacer(minLength: 8)

                if emptyWeekCount > 0 {
                    Button(ui.showEmptyWeeks ? L("隐藏空周") : L("显示空周 (%ld)", emptyWeekCount)) {
                        ui.showEmptyWeeks.toggle()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }

                if memoryController.backfillQueue.isRunning && memoryController.backfillQueue.isWeekly {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                        Text(memoryController.backfillQueue.concurrency > 1
                             ? L("并行补齐 %ld/%ld（%ld线程）", memoryController.backfillQueue.finishedCount, memoryController.backfillQueue.totalCount, memoryController.backfillQueue.concurrency)
                             : L("补齐中 %ld/%ld", memoryController.backfillQueue.finishedCount, memoryController.backfillQueue.totalCount))
                            .font(PrismTypography.numbers(11.5, weight: .medium))
                            .foregroundStyle(PrismColors.statusInfoText)
                        Button(L("停止")) {
                            memoryController.cancelBatchBackfill()
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }
                } else if !backfillableWeeksChronological.isEmpty {
                    HStack(spacing: 6) {
                        if backfillableWeeksChronological.count > 1 {
                            AIMemoryConcurrencyMenuPill(
                                memoryController: memoryController,
                                memoryConfig: $memoryConfig,
                                disabled: memoryController.isRunningAgent || memoryController.backfillQueue.isRunning
                            )
                        }
                        Button {
                            memoryController.startWeeklyBatchBackfill(
                                weeks: backfillableWeeksChronological,
                                pushAtEnd: ui.pushAfterCommit
                            )
                        } label: {
                            Label(
                                backfillableWeeksChronological.count > 1 && memoryConfig.batchConcurrency > 1
                                    ? L("批量补齐 (%ld周 · %ld线程)", backfillableWeeksChronological.count, min(memoryConfig.batchConcurrency, backfillableWeeksChronological.count))
                                    : L("逐周补齐 (%ld周)", backfillableWeeksChronological.count),
                                systemImage: "wand.and.stars"
                            )
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        .disabled(memoryController.isRunningAgent || memoryController.backfillQueue.isRunning || memoryController.isCommitting || memoryController.isDiscardingChanges || hasUncommittedChanges)
                        .help(hasUncommittedChanges ? L("请先提交或放弃当前未提交改动") : L("使用独立 Git Worktree 批量生成周复盘并自动合并提交"))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            if visibleWeeks.isEmpty {
                Text(L("近 12 周暂无会话或 Daily 笔记"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visibleWeeks.enumerated()), id: \.element.id) { idx, week in
                        if idx > 0 {
                            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        }
                        weekRow(week)
                    }
                }
            }
        }
    }

    private func shortRange(start: String, end: String) -> String {
        let s = start.count >= 5 ? String(start.suffix(5)) : start
        let e = end.count >= 5 ? String(end.suffix(5)) : end
        return "\(s) ~ \(e)"
    }

    private func weekRow(_ week: AIMemoryWeeklySummary) -> some View {
        let isSelected = (week.weekKey == activeWeekKey)
        let isBatchCurrent = (memoryController.backfillQueue.isWeekly && memoryController.backfillQueue.isDateActive(week.weekKey))

        return HoverReader { hovering in
            HStack(spacing: 10) {
                Group {
                    if isBatchCurrent {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.6)
                    } else if week.state == .empty {
                        Circle()
                            .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                    } else {
                        Circle()
                            .fill(weekDotColor(week.state))
                    }
                }
                .frame(width: 8, height: 8)

                Text(verbatim: week.weekKey)
                    .font(PrismTypography.numbers(12.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .frame(width: 68, alignment: .leading)

                if week.isCurrentWeek {
                    PrismBadgePill(text: L("本周"), textColor: PrismColors.statusInfoText, bgTint: .blue, density: .compact)
                }

                Text(verbatim: shortRange(start: week.startDateKey, end: week.endDateKey))
                    .font(PrismTypography.numbers(11.5))
                    .foregroundStyle(PrismColors.textTertiary)
                    .frame(minWidth: 96, alignment: .leading)

                Text(L("%ld 篇 Daily", week.dailyNoteCount))
                    .font(.system(size: 11.5))
                    .foregroundStyle(week.dailyNoteCount > 0 ? PrismColors.textSecondary : PrismColors.textTertiary)

                Text(L("%ld 条会话", week.totalSessions))
                    .font(.system(size: 11.5))
                    .foregroundStyle(week.totalSessions > 0 ? PrismColors.textSecondary : PrismColors.textTertiary)

                if week.state == .sessionsOnly {
                    PrismBadgePill(text: L("按会话兜底"), textColor: PrismColors.statusCheckText, bgTint: .orange, density: .compact)
                }

                Spacer(minLength: 8)

                if let notePath = week.weeklyNotePath {
                    Button(L("打开周报 ›")) {
                        onOpenNote(notePath)
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                } else if week.dailyNoteCount > 0 || week.totalSessions > 0 {
                    Button(L("生成周报")) {
                        memoryController.selectWeek(week.weekKey)
                        Task { await memoryController.runAgentDistillation(weekly: true, targetWeek: week.weekKey) }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(memoryController.isRunningAgent || memoryController.backfillQueue.isRunning || memoryController.isCommitting || memoryController.isDiscardingChanges || hasUncommittedChanges)
                } else {
                    Text(L("无数据"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                isBatchCurrent
                    ? PrismColors.statusInfoFill
                    : (isSelected ? PrismColors.statusInfoFill.opacity(0.45) : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceCard))
            )
            .contentShape(Rectangle())
            .onTapGesture {
                memoryController.selectWeek(week.weekKey)
            }
        }
    }

    private func weekDotColor(_ state: AIMemoryWeekDistillState) -> Color {
        switch state {
        case .completed: return PrismColors.statusSafeText
        case .ready: return PrismColors.statusInfoText
        case .sessionsOnly: return PrismColors.statusCheckText
        case .empty: return PrismColors.borderStrong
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
        let activeCount = max(queue.activeDates.count, queue.currentDate == nil ? 0 : 1)

        return AIHubCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(queue.concurrency > 1
                         ? (queue.isWeekly
                            ? L("正在并行补齐周复盘（%ld 线程）· 已完成 %ld/%ld · 进行中 %ld", queue.concurrency, done, total, activeCount)
                            : L("正在并行补齐（%ld 线程）· 已完成 %ld/%ld · 进行中 %ld", queue.concurrency, done, total, activeCount))
                         : (queue.isWeekly
                            ? L("正在逐周补齐 · 第 %ld/%ld 周（%@）", min(done + 1, total), total, queue.currentDate ?? "")
                            : L("正在逐日补齐 · 第 %ld/%ld 天（%@）", min(done + 1, total), total, queue.currentDate ?? "")))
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
        let failedCount = queue.failedCount
        return AIHubCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(failedCount > 1
                             ? L("批量补齐已完成 %ld/%ld · %ld 项失败", queue.completedDates.count, queue.totalCount, failedCount)
                             : (queue.isWeekly
                                ? L("逐周补齐已暂停于 %@", failedDate)
                                : L("逐日补齐已暂停于 %@", failedDate)))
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
                            Label(
                                failedCount > 1
                                    ? L("重试失败项 (%ld)", failedCount)
                                    : (queue.isWeekly ? L("从该周继续补齐") : L("从该日继续补齐")),
                                systemImage: "play.fill"
                            )
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                        .disabled(memoryController.isRunningAgent || memoryController.isCommitting || memoryController.isDiscardingChanges || hasUncommittedChanges)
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
                    let isFailed = queue.isDateFailed(dateKey)
                    let isCurrent = queue.isDateActive(dateKey)
                    let isSelectedLog = (queue.selectedLogDate == dateKey)
                    let shortLabel = queue.isWeekly
                        ? dateKey
                        : (dateKey.count >= 5 ? String(dateKey.suffix(5)) : dateKey)

                    Button {
                        memoryController.selectBackfillLogDate(dateKey)
                    } label: {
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
                                .font(PrismTypography.numbers(11, weight: (isCurrent || isFailed || isSelectedLog) ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? PrismColors.statusInfoText : (isFailed ? PrismColors.statusDangerText : PrismColors.textSecondary))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isCurrent ? PrismColors.statusInfoFill : (isDone ? PrismColors.statusSafeFill : (isFailed ? PrismColors.statusDangerFill : PrismColors.fillSecondary)))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(isSelectedLog ? PrismColors.actionPrimary.opacity(0.6) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(L("点击查看 %@ 的执行日志", dateKey))
                }
            }
        }
    }
}

struct AIMemoryConcurrencyMenuPill: View {
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    var disabled: Bool = false

    private let presets = [1, 2, 4, 6, 8]

    var body: some View {
        Menu {
            ForEach(presets, id: \.self) { count in
                Button {
                    memoryConfig.batchConcurrency = count
                    memoryController.applyConfig(memoryConfig)
                } label: {
                    HStack {
                        Text(count == 1 ? L("1 线程（串行）") : L("%ld 线程（并行）", count))
                        if memoryConfig.batchConcurrency == count {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HoverReader { hovering in
                HStack(spacing: 4) {
                    Image(systemName: "bolt.horizontal")
                        .font(.system(size: 10))
                    Text(L("%ld线程", memoryConfig.batchConcurrency))
                        .font(PrismTypography.numbers(11.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(PrismColors.textPrimary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Capsule(style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                .contentShape(Capsule(style: .continuous))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(disabled)
        .help(L("设置多日/多周批量补齐的并发线程数（默认 4）"))
    }
}
