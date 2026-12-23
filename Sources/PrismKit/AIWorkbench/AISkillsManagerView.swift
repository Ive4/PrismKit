// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

private enum AISkillDrawerTab: String, CaseIterable, Identifiable {
    case preview
    case matrix
    case versions

    var id: Self { self }

    var title: String {
        switch self {
        case .preview: L("预览")
        case .matrix: L("部署矩阵")
        case .versions: L("版本")
        }
    }
}

@MainActor
private final class AISkillsUIState: ObservableObject {
    @Published var filter: AISkillFilterTab = .all
    @Published var searchText = ""
    @Published var drawerExpanded = false
    @Published var drawerTab: AISkillDrawerTab = .preview
    @Published var showOpenBotAgents = false
    @Published var isCreateSheetPresented = false
    @Published var isProjectsSheetPresented = false
    @Published var isAdoptAllConfirmPresented = false
    @Published var activeConflict: AISkillConflictItem?
    @Published var pendingForceSwitch: (skillID: String, targetRef: String, label: String)?
    @Published var pendingDeleteSkill: AISkillSummary?
    @Published var pendingDeleteUnmanaged: AIUnmanagedSkill?
    var discoverDebounceTask: Task<Void, Never>?
}

struct AISkillsManagerView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AISkillsUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var matrix: AISkillsMatrixResponse? { controller.skillsMatrix }

    private var enabledSkillAgents: [AISkillAgentInfo] {
        (matrix?.agents ?? []).filter { agent in
            if !agent.enabled { return false }
            if agent.kind == "openbot_agent" { return true }
            return true
        }
    }

    private func displayAgentsForSkill(_ skillID: String) -> [AISkillAgentInfo] {
        let all = matrix?.agents ?? []
        return all.filter { agent in
            if agent.kind == "openbot_agent" && !agent.enabled && !ui.showOpenBotAgents {
                let c = cellFor(skillID: skillID, agentID: agent.id)
                return c?.state.needsAttention == true
            }
            if agent.enabled {
                return true
            }
            // Keep disabled agents visible if they have conflict/drifted/broken alerts.
            let c = cellFor(skillID: skillID, agentID: agent.id)
            return c?.state.needsAttention == true
        }
    }

    private var filteredSkills: [AISkillSummary] {
        let all = matrix?.skills ?? []
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.filter { skill in
            if !q.isEmpty {
                let hit = skill.id.lowercased().contains(q)
                    || skill.name.lowercased().contains(q)
                    || skill.description.lowercased().contains(q)
                if !hit { return false }
            }
            switch ui.filter {
            case .all:
                return true
            case .deployed:
                return !skill.deployedAgents.isEmpty
            case .unmanaged:
                return false
            case .alerts:
                let hasConflict = controller.skillsConflicts.contains { $0.skillID == skill.id }
                return skill.hasRisk || hasConflict || skill.pausedHere || skill.updateAvailable || skill.hasLocalEdits
            case .discover:
                return false
            }
        }
    }

    private var filteredUnmanaged: [AIUnmanagedSkill] {
        let all = matrix?.unmanaged ?? []
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.filter { item in
            if !q.isEmpty {
                let hit = item.slug.lowercased().contains(q)
                    || item.name.lowercased().contains(q)
                    || item.description.lowercased().contains(q)
                    || item.agentName.lowercased().contains(q)
                if !hit { return false }
            }
            switch ui.filter {
            case .all, .unmanaged:
                return true
            case .deployed, .discover:
                return false
            case .alerts:
                return item.hasRisk
            }
        }
    }

    private var adoptAllStats: (writableCount: Int, readonlyCount: Int, skippedExistingCount: Int) {
        let all = matrix?.unmanaged ?? []
        var seen = Set<String>()
        var writable = 0
        var readonly = 0
        var skipped = 0
        let sorted = all.sorted { (!$0.readonlySource && $1.readonlySource) }
        for item in sorted {
            if !seen.insert(item.slug).inserted {
                skipped += 1
                continue
            }
            if item.existsInLibrary {
                skipped += 1
            } else if item.readonlySource {
                readonly += 1
            } else {
                writable += 1
            }
        }
        return (writable, readonly, skipped)
    }

    private static let discoverCategories = ["React", "Testing", "Design", "DevOps", "Review", "Docs", "Workflow", "Git"]

    private var hasStagedChanges: Bool {
        !controller.stagedSkillChanges.isEmpty
    }

    var body: some View {
        VStack(spacing: 12) {
            // 48pt Top bar
            HStack(spacing: 8) {
                PrismSegmentedControl(
                    items: AISkillFilterTab.allCases,
                    selection: $ui.filter,
                    title: { $0.title },
                    dotColor: { tab in
                        (tab == .alerts && controller.skillsHasAlert) ? .orange : nil
                    },
                    equalWidth: false
                )

                Spacer(minLength: 4)

                Button {
                    controller.openDomain(.agents)
                } label: {
                    Label(L("Agent 设置 (%ld)", controller.enabledAgentsCount), systemImage: "slider.horizontal.3")
                        .lineLimit(1)
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                if let m = matrix {
                    SettingsStatusPill(
                        text: L("%ld 个技能 · %ld 待纳管", m.skills.count, m.unmanaged.filter { !$0.existsInLibrary }.count),
                        symbol: "square.stack.3d.up.fill",
                        tint: .blue
                    )
                }

                Button {
                    if ui.filter == .discover {
                        Task { await controller.loadDiscoverSkills(reset: true, forceRefresh: true) }
                    } else {
                        Task { await controller.refreshSkills() }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .disabled(ui.filter == .discover ? controller.isLoadingDiscover : controller.isLoadingSkills)
                .help(L("刷新"))
                .accessibilityLabel(L("刷新"))
            }
            .frame(height: 36)
            .padding(.top, 12)
            .padding(.horizontal, PrismLayout.canvasPadding)

            // Main single card stage
            PrismStageCard {
                VStack(spacing: 0) {
                    if ui.filter == .discover {
                        discoverView
                    } else {
                        toolbar
                        Rectangle().fill(palette.divider).frame(height: 0.5)

                        if !controller.skillsConflicts.isEmpty {
                            conflictBanner
                            Rectangle().fill(palette.divider).frame(height: 0.5)
                        }

                        PrismInspectorSplit(
                            isPresented: Binding(
                                get: { ui.drawerExpanded && controller.selectedSkillID != nil },
                                set: { if !$0 { ui.drawerExpanded = false } }
                            )
                        ) {
                            mainList
                        } inspector: {
                            if let skillID = controller.selectedSkillID {
                                detailDrawer(skillID: skillID)
                            }
                        }

                        if hasStagedChanges {
                            PrismActionBar {
                                let count = controller.stagedSkillChanges.count
                                let deployCount = controller.stagedSkillChanges.values.filter(\.deploy).count
                                let removeCount = count - deployCount
                                Text(L("待应用 %ld 项变更（新增 %ld，移除 %ld）", count, deployCount, removeCount))
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                Spacer()
                                Button(L("放弃")) {
                                    controller.discardStagedSkillChanges()
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                                .disabled(controller.isApplyingSkills)
                                Button(L("应用部署变更")) {
                                    Task { await controller.applyStagedSkillChanges() }
                                }
                                .buttonStyle(.borderedProminent)
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                                .disabled(controller.isApplyingSkills)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.bottom, 18)
        }
        .sheet(isPresented: $ui.isCreateSheetPresented) {
            AISkillCreateImportSheet(controller: controller, isPresented: $ui.isCreateSheetPresented)
        }
        .sheet(isPresented: $ui.isProjectsSheetPresented) {
            AISkillProjectsSheet(controller: controller, isPresented: $ui.isProjectsSheetPresented)
        }
        .sheet(isPresented: Binding(
            get: { ui.activeConflict != nil },
            set: { if !$0 { ui.activeConflict = nil } }
        )) {
            if let conflict = ui.activeConflict {
                AISkillConflictResolveSheet(
                    controller: controller,
                    conflict: conflict,
                    onClose: { ui.activeConflict = nil }
                )
            }
        }
        .sheet(item: $ui.pendingDeleteSkill) { target in
            AISkillDeleteConfirmSheet(
                skill: target,
                onCancel: { ui.pendingDeleteSkill = nil },
                onConfirm: {
                    Task {
                        if await controller.deleteSkill(target) {
                            ui.pendingDeleteSkill = nil
                        }
                    }
                }
            )
        }
        .sheet(item: $ui.pendingDeleteUnmanaged) { target in
            AIUnmanagedSkillDeleteConfirmSheet(
                item: target,
                onCancel: { ui.pendingDeleteUnmanaged = nil },
                onConfirm: {
                    Task {
                        if await controller.deleteUnmanagedSkill(target) {
                            ui.pendingDeleteUnmanaged = nil
                        }
                    }
                }
            )
        }
        .confirmationDialog(
            L("确认一键纳管全部未纳管技能？"),
            isPresented: $ui.isAdoptAllConfirmPresented,
            titleVisibility: .visible
        ) {
            let stats = adoptAllStats
            Button(L("开始纳管（新增 %ld 项）", stats.writableCount + stats.readonlyCount)) {
                Task { await controller.adoptAllUnmanagedSkills() }
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let stats = adoptAllStats
            Text(L("将可写纳管 %ld 项（自动软链）、从只读库导入 %ld 项（绝不修改源目录），跳过已存在/重复 %ld 项，并自动剔除 .git 目录。", stats.writableCount, stats.readonlyCount, stats.skippedExistingCount))
        }
        .confirmationDialog(
            L("检测到本地修改，确认覆盖并切换版本？"),
            isPresented: Binding(
                get: { ui.pendingForceSwitch != nil },
                set: { if !$0 { ui.pendingForceSwitch = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = ui.pendingForceSwitch {
                Button(L("覆盖本地修改并切换"), role: .destructive) {
                    Task {
                        _ = await controller.switchSkillVersion(
                            id: pending.skillID,
                            targetRef: pending.targetRef,
                            forceReplaceEdits: true
                        )
                    }
                }
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            if let pending = ui.pendingForceSwitch {
                Text(L("将用远程版本 %@ 原子替换本地目录，本地未保存改动将被丢弃，且不留历史副本。", pending.label))
            }
        }
        .onChange(of: ui.filter) { _, newFilter in
            if newFilter == .discover && controller.discoverItems.isEmpty && !controller.isLoadingDiscover {
                Task { await controller.loadDiscoverSkills(reset: true) }
            }
        }
        .onChange(of: ui.drawerTab) { _, newTab in
            if newTab == .versions, let skillID = controller.selectedSkillID {
                Task { await controller.loadSkillVersions(id: skillID) }
            }
        }
        .onAppear {
            if controller.skillsMatrix == nil && !controller.isLoadingSkills {
                Task { await controller.refreshSkills() }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            PrismSearchField(text: $ui.searchText, placeholder: L("搜索技能名称、描述或来源…"))
                .frame(maxWidth: 280)

            Toggle(L("展开 OpenBot 智能体"), isOn: $ui.showOpenBotAgents)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 11.5))

            Spacer(minLength: 8)

            Menu(L("批量操作")) {
                Button(L("一键部署到已启用 Agent")) {
                    Task { await controller.deployAllSkillsToEnabledAgents() }
                }
                Divider()
                Button(L("一键纳管全部未纳管技能")) {
                    let totalAdoptable = adoptAllStats.writableCount + adoptAllStats.readonlyCount
                    if totalAdoptable > 1 {
                        ui.isAdoptAllConfirmPresented = true
                    } else {
                        Task { await controller.adoptAllUnmanagedSkills() }
                    }
                }
                Button(L("一键检查版本更新")) {
                    Task { await controller.checkSkillUpdates() }
                }
                Button(L("一键更新全部可升级技能")) {
                    Task { await controller.updateAllSkills() }
                }
                Divider()
                Button(L("一键修复全部冲突/断链")) {
                    Task { await controller.resolveAllSkillConflicts(onlyBroken: false) }
                }
                Button(L("仅修复失效软链")) {
                    Task { await controller.resolveAllSkillConflicts(onlyBroken: true) }
                }
                Divider()
                Button(L("一键全部启用")) {
                    Task { await controller.setAllSkillsPaused(false) }
                }
                Button(L("一键全部暂停")) {
                    Task { await controller.setAllSkillsPaused(true) }
                }
                Button(L("一键同步全部")) {
                    Task { await controller.syncAllSkills() }
                }
            }
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
            .disabled(controller.isApplyingSkills || controller.isCheckingSkillUpdates)

            Button(L("项目目录")) {
                ui.isProjectsSheetPresented = true
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)

            if hasStagedChanges {
                Button(L("新建/导入")) {
                    ui.isCreateSheetPresented = true
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            } else {
                Button(L("新建/导入")) {
                    ui.isCreateSheetPresented = true
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        .padding(.horizontal, 16)
    }

    private var conflictBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AIContrastColor.warningText(colorScheme))
            Text(L("检测到 %ld 处漂移、冲突或失效软链，点击右侧查看差异并裁决。", controller.skillsConflicts.count))
                .font(.system(size: 12))
                .foregroundStyle(AIContrastColor.warningText(colorScheme))
            Spacer()
            Menu(L("一键全部修复")) {
                Button(L("使用库版本修复全部")) {
                    Task { await controller.resolveAllSkillConflicts(onlyBroken: false) }
                }
                Button(L("仅修复失效软链")) {
                    Task { await controller.resolveAllSkillConflicts(onlyBroken: true) }
                }
            }
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
            .disabled(controller.isApplyingSkills)

            if let first = controller.skillsConflicts.first {
                Button(L("查看冲突 Diff")) {
                    ui.activeConflict = first
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08))
    }

    private var mainList: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if controller.isLoadingSkills && matrix == nil {
                    PrismSkeletonList(rowCount: 5)
                } else {
                    if ui.filter != .unmanaged {
                        if filteredSkills.isEmpty {
                            Text(L("中央库暂无匹配的 Skill。可从下方未纳管列表导入，或点击右上角新建。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(20)
                        } else {
                            ForEach(Array(filteredSkills.enumerated()), id: \.element.id) { idx, skill in
                                if idx > 0 { SettingsCardDivider() }
                                skillRow(skill)
                            }
                        }
                    }

                    if !filteredUnmanaged.isEmpty {
                        SettingsCardDivider()
                        let adoptableCount = adoptAllStats.writableCount + adoptAllStats.readonlyCount
                        HStack(spacing: 8) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text(L("未纳管与外部只读发现（%ld）", filteredUnmanaged.count))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            if adoptableCount > 0 {
                                Button(L("一键纳管全部 (%ld)", adoptableCount)) {
                                    if adoptableCount > 1 {
                                        ui.isAdoptAllConfirmPresented = true
                                    } else {
                                        Task { await controller.adoptAllUnmanagedSkills() }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                                .disabled(controller.isApplyingSkills)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(palette.nestedCardFill)

                        ForEach(Array(filteredUnmanaged.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            unmanagedRow(item)
                        }
                    }
                }
            }
        }
    }

    private func cellFor(skillID: String, agentID: String) -> AISkillMatrixCell? {
        matrix?.cells.first { $0.skillID == skillID && $0.agentID == agentID }
    }

    private func skillRow(_ skill: AISkillSummary) -> some View {
        let isSelected = controller.selectedSkillID == skill.id && ui.drawerExpanded
        let displayAgents = displayAgentsForSkill(skill.id)
        let isSwitching = controller.switchingSkillIDs.contains(skill.id)
        let isRowBusy = controller.busySkillRows.contains(skill.id)
        let writableEnabled = controller.enabledWritableSkillAgents
        let allWritableDeployed = !writableEnabled.isEmpty && writableEnabled.allSatisfy { ag in
            let st = cellFor(skillID: skill.id, agentID: ag.id)?.state
            return st == .linked || st == .copied || st == .drifted
        }

        // De-noised header: max 2 high-signal badges by priority.
        var headerBadges: [(text: String, symbol: String?, tint: Color)] = []
        if skill.hasRisk {
            headerBadges.append((L("%ld 风险", skill.riskFindings.count), "shield.lefthalf.filled", .orange))
        }
        if skill.updateAvailable {
            headerBadges.append((L("有更新"), nil, .blue))
        }
        if skill.pausedHere {
            headerBadges.append((L("本机暂停"), nil, .orange))
        }
        if skill.hasLocalEdits {
            headerBadges.append((L("本地已改"), nil, .orange))
        }
        if skill.localOnly {
            headerBadges.append((L("仅本机"), nil, .secondary))
        }

        var metaParts: [String] = []
        if skill.name != skill.id { metaParts.append(skill.id) }
        if let verBadge = skill.shortVersionBadge { metaParts.append(verBadge) }
        metaParts.append(skill.compactSizeLabel)
        let metaPrefix = metaParts.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    ui.drawerExpanded = true
                    Task {
                        await controller.loadSkillDetail(id: skill.id)
                        if ui.drawerTab == .versions {
                            await controller.loadSkillVersions(id: skill.id)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(skill.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            ForEach(Array(headerBadges.prefix(2).enumerated()), id: \.offset) { _, badge in
                                if let symbol = badge.symbol {
                                    PrismBadgePill(
                                        text: badge.text,
                                        symbol: symbol,
                                        textColor: AIContrastColor.warningText(colorScheme),
                                        bgTint: badge.tint,
                                        monospacedDigits: true
                                    )
                                } else {
                                    statusBadge(badge.text, tint: badge.tint)
                                }
                            }
                        }
                        HStack(spacing: 5) {
                            Text(metaPrefix)
                                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if !skill.description.isEmpty {
                                Text(verbatim: "·")
                                    .foregroundStyle(.tertiary)
                                Text(skill.description)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    if skill.updateAvailable {
                        if isSwitching {
                            ProgressView().controlSize(.mini)
                        } else {
                            Button(L("更新")) {
                                let target = skill.version?.latestCommit ?? skill.version?.branch ?? "main"
                                if skill.hasLocalEdits {
                                    ui.pendingForceSwitch = (skill.id, target, String(target.prefix(7)))
                                } else {
                                    Task {
                                        let outcome = await controller.switchSkillVersion(id: skill.id, targetRef: target, forceReplaceEdits: false)
                                        if outcome == .needsLocalEditsConfirmation {
                                            ui.pendingForceSwitch = (skill.id, target, String(target.prefix(7)))
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    }

                    Toggle("", isOn: Binding(
                        get: { !skill.pausedHere },
                        set: { enabled in
                            Task { await controller.setSkillPaused(skill, paused: !enabled) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help(skill.pausedHere ? L("恢复部署") : L("在本机暂停"))
                    .accessibilityLabel(skill.pausedHere ? L("恢复部署") : L("在本机暂停"))

                    Button {
                        ui.drawerExpanded = true
                        Task {
                            await controller.loadSkillDetail(id: skill.id)
                            if ui.drawerTab == .versions {
                                await controller.loadSkillVersions(id: skill.id)
                            }
                        }
                    } label: {
                        Text(L("详情"))
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)

                    Button {
                        ui.pendingDeleteSkill = skill
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                    .help(L("删除 Skill…"))
                    .accessibilityLabel(L("删除 Skill…"))
                }
            }

            // Interactive per-agent deployment capsules (click applies immediately)
            if writableEnabled.isEmpty && displayAgents.isEmpty {
                HStack(spacing: 6) {
                    Text(L("暂无已启用的可写 Skill Agent"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button(L("前往 Agent 设置")) {
                        controller.openDomain(.agents)
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 11, weight: .medium))
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(displayAgents) { agent in
                            let cell = cellFor(skillID: skill.id, agentID: agent.id)
                            agentCapsule(skillID: skill.id, agent: agent, cell: cell)
                        }

                        if !writableEnabled.isEmpty {
                            if isRowBusy {
                                ProgressView().controlSize(.mini)
                                    .padding(.horizontal, 6)
                            } else {
                                Button(allWritableDeployed ? L("全部取消") : L("一键全配")) {
                                    Task {
                                        if allWritableDeployed {
                                            await controller.undeploySkillFromEnabledAgents(skill)
                                        } else {
                                            await controller.deploySkillToEnabledAgents(skill)
                                        }
                                    }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .opacity(skill.pausedHere ? 0.60 : 1.0)
        .background(isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.clear)
    }

    private func agentCapsule(skillID: String, agent: AISkillAgentInfo, cell: AISkillMatrixCell?) -> some View {
        let state = cell?.state ?? .undeployed
        let cellKey = "\(skillID)|\(agent.id)"
        let isBusy = controller.busySkillCells.contains(cellKey)
        let currentlyDeployed = (state == .linked || state == .copied || state == .drifted)

        let (icon, fg, tint): (String, Color, Color) = {
            switch state {
            case .linked:
                return ("checkmark", AIContrastColor.successText(colorScheme), .green)
            case .copied:
                return ("doc.on.doc", AIContrastColor.tealText(colorScheme), .teal)
            case .drifted, .conflict, .broken:
                return ("exclamationmark.triangle.fill", AIContrastColor.warningText(colorScheme), .orange)
            case .readonlyBuiltin:
                return ("lock.fill", .secondary, .secondary)
            case .paused:
                return ("pause.fill", AIContrastColor.warningText(colorScheme), .orange)
            case .undeployed:
                return ("minus", .secondary, .secondary)
            }
        }()

        let disabled = isBusy || agent.isSSOT || agent.readonly || state == .readonlyBuiltin
        return PrismChipButton(
            title: agent.shortLabel,
            symbol: icon,
            size: .regular,
            tint: tint,
            textColor: fg,
            isSelected: state != .undeployed,
            isLoading: isBusy,
            helpText: cell?.detail ?? agent.skillsDir
        ) {
            if state == .conflict || state == .drifted || state == .broken,
               let conflict = controller.skillsConflicts.first(where: { $0.skillID == skillID && $0.agentID == agent.id }) {
                ui.activeConflict = conflict
            } else if !disabled {
                Task {
                    await controller.setSkillAgentDeployed(
                        skillID: skillID,
                        agentID: agent.id,
                        deploy: !currentlyDeployed
                    )
                }
            }
        }
        .disabled(disabled)
        .opacity(agent.enabled ? 1.0 : 0.72)
    }

    private func unmanagedRow(_ item: AIUnmanagedSkill) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                    statusBadge(item.agentName, tint: item.readonlySource ? .purple : .blue)
                    if item.existsInLibrary {
                        statusBadge(L("库中已存在"), tint: .secondary)
                    }
                    if item.hasRisk {
                        riskBadge(count: item.riskCount)
                    }
                }
                Text(item.description.isEmpty ? item.path : item.description)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if !item.readonlySource {
                Button(L("删除")) {
                    ui.pendingDeleteUnmanaged = item
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            Button(item.readonlySource ? L("导入中央库") : L("纳管到中央库")) {
                Task { await controller.adoptSkill(item, relink: !item.readonlySource) }
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func detailDrawer(skillID: String) -> some View {
        let detail = controller.selectedSkillDetail
        let skill = detail?.summary ?? matrix?.skills.first(where: { $0.id == skillID })
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(skill?.name ?? skillID)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    ui.drawerExpanded = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .accessibilityLabel(L("关闭"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            PrismSegmentedControl(
                items: AISkillDrawerTab.allCases,
                selection: $ui.drawerTab,
                title: { $0.title },
                equalWidth: true
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                if ui.drawerTab == .preview {
                    VStack(alignment: .leading, spacing: 10) {
                        if let skill {
                            Text("SHA-256: \(String(skill.sha256.prefix(16)))…")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if !skill.riskFindings.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L("静态安全提示（仅扫描，不执行）"))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                                    ForEach(skill.riskFindings) { f in
                                        Text("• \(f.rule) (\(f.file):\(f.line))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.10)))
                            }
                        }
                        if let md = detail?.skillMDRaw {
                            Text(verbatim: md)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(12)
                } else if ui.drawerTab == .matrix {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(matrix?.agents ?? []) { agent in
                            let cell = cellFor(skillID: skillID, agentID: agent.id)
                            let isDeployed = (cell?.state == .linked || cell?.state == .copied || cell?.state == .drifted)
                            let isWritable = !agent.isSSOT && !agent.readonly && cell?.state != .readonlyBuiltin
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(agent.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                    Text(cell?.state.rawValue ?? "undeployed")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isWritable {
                                    Menu(agent.mode.title) {
                                        Button(L("软链")) {
                                            Task { await controller.syncAllSkills(agentID: agent.id, mode: .symlink) }
                                        }
                                        Button(L("拷贝")) {
                                            Task { await controller.syncAllSkills(agentID: agent.id, mode: .copy) }
                                        }
                                    }
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                    .fixedSize()

                                    Toggle("", isOn: Binding(
                                        get: { isDeployed },
                                        set: { next in
                                            Task { await controller.setSkillAgentDeployed(skillID: skillID, agentID: agent.id, deploy: next) }
                                        }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .disabled(controller.isApplyingSkills)
                                }
                            }
                            .padding(.vertical, 3)
                            SettingsCardDivider()
                        }
                    }
                    .padding(12)
                } else {
                    versionsDrawerContent(skillID: skillID, skill: skill)
                }
            }

            if let path = skill?.path {
                Rectangle().fill(palette.divider).frame(height: 0.5)
                HStack {
                    Button(L("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Spacer()
                    if let skill {
                        Button(L("删除 Skill…"), role: .destructive) {
                            ui.pendingDeleteSkill = skill
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .padding(10)
            }
        }
        .background(palette.nestedCardFill)
    }

    private var discoverView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SettingsSegmentedControl(
                        items: AIDiscoverTab.allCases,
                        selection: Binding(
                            get: { controller.discoverTab },
                            set: { next in
                                controller.discoverTab = next
                                Task { await controller.loadDiscoverSkills(reset: true) }
                            }
                        ),
                        title: { $0.title },
                        equalWidth: false
                    )

                    PrismSearchField(
                        text: Binding(
                            get: { controller.discoverQuery },
                            set: { next in
                                controller.discoverQuery = next
                                ui.discoverDebounceTask?.cancel()
                                ui.discoverDebounceTask = Task {
                                    try? await Task.sleep(nanoseconds: 350_000_000)
                                    guard !Task.isCancelled else { return }
                                    await controller.loadDiscoverSkills(reset: true)
                                }
                            }
                        ),
                        placeholder: L("搜索 skills.sh（支持中文关键词，如 翻译/测试/设计）…"),
                        isLoading: controller.isLoadingDiscover
                    )
                    .frame(maxWidth: 360)

                    Spacer(minLength: 4)

                    if let expanded = controller.discoverExpandedQuery, !expanded.isEmpty {
                        statusBadge(L("已扩展：%@", expanded), tint: .blue)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.discoverCategories, id: \.self) { cat in
                            let active = controller.discoverQuery.caseInsensitiveCompare(cat) == .orderedSame
                            PrismChipButton(
                                title: cat,
                                size: .regular,
                                tint: .blue,
                                textColor: active ? AIContrastColor.primaryLinkText(colorScheme) : nil,
                                isSelected: active
                            ) {
                                ui.discoverDebounceTask?.cancel()
                                controller.discoverQuery = active ? "" : cat
                                Task { await controller.loadDiscoverSkills(reset: true) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let err = controller.discoverError {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                            Spacer()
                            Button(L("重试")) {
                                Task { await controller.loadDiscoverSkills(reset: true, forceRefresh: true) }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        .padding(14)
                        .background(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08))
                    }

                    if controller.isLoadingDiscover && controller.discoverItems.isEmpty {
                        PrismSkeletonList(rowCount: 5)
                    } else if controller.discoverItems.isEmpty {
                        Text(L("未找到匹配的远程技能，可换个关键词或点击上方分类。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else {
                        let items = controller.discoverItems
                        let triggerIdx = max(0, items.count - 4)
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            discoverRow(item)
                                .onAppear {
                                    if idx >= triggerIdx && controller.discoverHasMore && !controller.isLoadingMoreDiscover && !controller.isLoadingDiscover {
                                        Task { await controller.loadMoreDiscoverSkills() }
                                    }
                                }
                        }

                        if controller.discoverHasMore {
                            HStack {
                                Spacer()
                                if controller.isLoadingMoreDiscover {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button(L("加载更多")) {
                                        Task { await controller.loadMoreDiscoverSkills() }
                                    }
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                        }
                    }
                }
            }
        }
    }

    private func discoverRow(_ item: AIDiscoverSkillItem) -> some View {
        let isInstalling = controller.installingRemoteSkillKeys.contains(item.id)
        let installsText = AIHostBindingHelper.formatCompactCount(item.installs)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .semibold))
                    if item.isOfficial {
                        statusBadge(L("官方"), tint: .purple)
                    }
                    if item.installs < 100 {
                        statusBadge(L("谨慎 · 低安装量"), tint: .orange)
                    }
                }
                HStack(spacing: 8) {
                    Text(item.source)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(L("%@ 安装", installsText))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)

            if let url = URL(string: item.skillsShURL) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help("skills.sh")
                .accessibilityLabel("skills.sh")
            }

            if item.alreadyInstalled {
                PrismBadgePill(
                    text: L("已安装"),
                    symbol: "checkmark.circle.fill",
                    textColor: AIContrastColor.successText(colorScheme),
                    bgTint: .green,
                    density: .regular
                )
            } else if isInstalling {
                ProgressView().controlSize(.small)
                    .frame(width: 56)
            } else {
                Button(L("安装")) {
                    Task { await controller.installRemoteSkill(item) }
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func versionsDrawerContent(skillID: String, skill: AISkillSummary?) -> some View {
        let ver = skill?.version
        let hist = controller.selectedSkillVersions?.skillID == skillID ? controller.selectedSkillVersions : nil
        let isSwitching = controller.switchingSkillIDs.contains(skillID)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                if let repo = ver?.repo, !repo.isEmpty {
                    Text(L("来源仓库：%@", repo))
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(L("来源：本地创建或导入"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                if let sp = ver?.skillPath, !sp.isEmpty {
                    Text(L("子路径：%@", sp))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if let sha = ver?.installedCommit, !sha.isEmpty {
                    Text("Commit: \(String(sha.prefix(12)))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if let installedAt = ver?.installedAt, !installedAt.isEmpty {
                    Text(L("安装时间：%@", String(installedAt.prefix(19)).replacingOccurrences(of: "T", with: " ")))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(L("本地单版本存储 · 占用 %@（无 .git 冗余）", skill?.compactSizeLabel ?? "1 KB"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(AIContrastColor.tealText(colorScheme))
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.cardFill))

            HStack(spacing: 8) {
                Button(L("检查更新")) {
                    Task {
                        await controller.checkSkillUpdates(skillIDs: [skillID])
                        await controller.loadSkillVersions(id: skillID)
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isCheckingSkillUpdates || isSwitching)

                if skill?.updateAvailable == true {
                    Button(L("更新到最新")) {
                        let target = ver?.latestCommit ?? ver?.branch ?? "main"
                        if skill?.hasLocalEdits == true {
                            ui.pendingForceSwitch = (skillID, target, String(target.prefix(7)))
                        } else {
                            Task {
                                let outcome = await controller.switchSkillVersion(id: skillID, targetRef: target, forceReplaceEdits: false)
                                if outcome == .needsLocalEditsConfirmation {
                                    ui.pendingForceSwitch = (skillID, target, String(target.prefix(7)))
                                }
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(isSwitching)
                }
            }

            SettingsCardDivider()

            if controller.isLoadingSkillVersions {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在获取远程提交历史…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            } else if let hist {
                if let msg = hist.message, hist.commits.isEmpty {
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(hist.commits) { commit in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(commit.shortSHA)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                if commit.isCurrent {
                                    statusBadge(L("当前"), tint: .blue)
                                }
                                Spacer()
                                if !commit.isCurrent {
                                    Button(L("切换至此版本")) {
                                        if skill?.hasLocalEdits == true {
                                            ui.pendingForceSwitch = (skillID, commit.sha, commit.shortSHA)
                                        } else {
                                            Task {
                                                let outcome = await controller.switchSkillVersion(id: skillID, targetRef: commit.sha, forceReplaceEdits: false)
                                                if outcome == .needsLocalEditsConfirmation {
                                                    ui.pendingForceSwitch = (skillID, commit.sha, commit.shortSHA)
                                                }
                                            }
                                        }
                                    }
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                    .disabled(isSwitching)
                                }
                            }
                            Text(commit.message)
                                .font(.system(size: 11.5))
                                .lineLimit(2)
                            Text("\(commit.author) · \(String(commit.date.prefix(10)))")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        SettingsCardDivider()
                    }
                }
            }
        }
        .padding(12)
    }

    private func riskBadge(count: Int) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 9))
            Text(L("%ld 风险", count))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(AIContrastColor.warningText(colorScheme))
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.11)))
    }

    private func statusBadge(_ text: String, tint: Color) -> some View {
        let fg: Color = switch tint {
        case .purple: AIContrastColor.aiAccentText(colorScheme)
        case .blue: AIContrastColor.primaryLinkText(colorScheme)
        case .orange: AIContrastColor.warningText(colorScheme)
        default: .secondary
        }
        return PrismBadgePill(text: text, textColor: fg, bgTint: tint)
    }
}

@MainActor
private final class AISkillCreateImportState: ObservableObject {
    @Published var tab = 0 // 0 create, 1 import
    @Published var slug = ""
    @Published var name = ""
    @Published var description = ""
    @Published var body = ""
    @Published var importSource = ""
    @Published var importSubpath = ""
    @Published var isSubmitting = false
}

private struct AISkillCreateImportSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var st = AISkillCreateImportState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("新建或导入 Skill"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            Picker("", selection: $st.tab) {
                Text(L("新建技能")).tag(0)
                Text(L("导入（本地/GitHub）")).tag(1)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if st.tab == 0 {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L("目录标识（slug，如 my-helper）"), text: $st.slug)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    TextField(L("显示名称"), text: $st.name)
                        .textFieldStyle(.roundedBorder)
                    TextField(L("一句话描述"), text: $st.description)
                        .textFieldStyle(.roundedBorder)
                    TextEditor(text: $st.body)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 150)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.divider, lineWidth: 0.75))
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L("本地目录路径或 GitHub owner/repo"), text: $st.importSource)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    TextField(L("子路径（可选，如 skills/my-skill）"), text: $st.importSubpath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    TextField(L("覆盖 slug（可选）"), text: $st.slug)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
            }

            HStack {
                Spacer()
                Button(L("取消")) { isPresented = false }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(st.tab == 0 ? L("创建") : L("导入")) {
                    st.isSubmitting = true
                    Task {
                        let ok: Bool
                        if st.tab == 0 {
                            ok = await controller.createSkill(slug: st.slug, name: st.name, description: st.description, body: st.body)
                        } else {
                            ok = await controller.importSkill(
                                source: st.importSource,
                                slug: st.slug.isEmpty ? nil : st.slug,
                                subpath: st.importSubpath.isEmpty ? nil : st.importSubpath
                            )
                        }
                        st.isSubmitting = false
                        if ok { isPresented = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(st.isSubmitting || (st.tab == 0 ? st.slug.isEmpty : st.importSource.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(palette.canvasBackground)
    }
}

private struct AISkillConflictResolveSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    let conflict: AISkillConflictItem
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("冲突与差异裁决：%@", conflict.skillID))
                        .font(.headline)
                    Text("\(conflict.agentName) · \(conflict.targetPath)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: conflict.diff.isEmpty ? L("链接失效或内容缺失，可选择使用库版本重建。") : conflict.diff)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: 260)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))

            HStack(spacing: 8) {
                Button(L("保留本地")) {
                    Task {
                        await controller.resolveSkillConflict(conflict, resolution: .keepOwn)
                        onClose()
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                Button(L("回纳覆盖库")) {
                    Task {
                        await controller.resolveSkillConflict(conflict, resolution: .promoteToLibrary)
                        onClose()
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                Spacer()

                Button(L("使用库版本")) {
                    Task {
                        await controller.resolveSkillConflict(conflict, resolution: .useLibrary)
                        onClose()
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 640)
        .background(palette.canvasBackground)
    }
}

@MainActor
private final class AISkillProjectsState: ObservableObject {
    @Published var name = ""
    @Published var path = ""
    @Published var mode: AISkillDeployMode = .copy
}

private struct AISkillProjectsSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var st = AISkillProjectsState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("项目目录管理"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            ForEach(controller.skillsMatrix?.projects ?? []) { proj in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(proj.name).font(.system(size: 12.5, weight: .semibold))
                        Text(proj.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("移除")) {
                        Task { await controller.removeSkillProject(id: proj.id) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                SettingsCardDivider()
            }

            HStack(spacing: 8) {
                TextField(L("项目名称"), text: $st.name).textFieldStyle(.roundedBorder)
                TextField(L("项目根目录路径"), text: $st.path)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                Button(L("选择…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url {
                        st.path = url.path
                        if st.name.isEmpty { st.name = url.lastPathComponent }
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Button(L("添加")) {
                    Task {
                        await controller.addSkillProject(name: st.name, path: st.path, mode: st.mode)
                        st.name = ""
                        st.path = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(st.name.isEmpty || st.path.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(palette.canvasBackground)
    }
}

private struct AISkillDeleteConfirmSheet: View {
    let skill: AISkillSummary
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    .font(.system(size: 18))
                Text(L("确认删除 Skill"))
                    .font(.headline)
            }

            Text(L("将从中央库备份后删除「%@」，并自动清理各可写 Agent 中指向中央库的软链或同哈希副本。", skill.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !skill.deployedAgents.isEmpty {
                SettingsBanner(
                    tone: .warning,
                    symbol: "link",
                    title: L("将同时清理以下 Agent 部署"),
                    detail: skill.deployedAgents.joined(separator: "、")
                )
            }

            Text(L("安全说明：内容与中央库不同的本地修改目录、OpenBot 锁定技能及 Magpie/Claude 插件只读源不会被删除。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认删除"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(palette.canvasBackground)
    }
}

private struct AIUnmanagedSkillDeleteConfirmSheet: View {
    let item: AIUnmanagedSkill
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    .font(.system(size: 18))
                Text(L("确认删除未纳管 Skill"))
                    .font(.headline)
            }

            Text(L("将先备份到 data/backups/skills/，再从 %@ 中删除「%@」。", item.agentName, item.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(item.path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .truncationMode(.middle)

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认删除"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(palette.canvasBackground)
    }
}
