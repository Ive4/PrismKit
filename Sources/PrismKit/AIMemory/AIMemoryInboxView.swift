// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class AIMemoryInboxUIState: ObservableObject {
    enum ActiveAction: Equatable {
        case create
        case save
        case discard
        case apply
        case reopen
    }

    @Published var selectedID: String? = nil
    @Published var isCreatingNew: Bool = false
    @Published var draftKind: AIMemoryProposalKind = .fact
    @Published var draftTitle: String = ""
    @Published var draftContent: String = ""
    @Published var draftWhy: String = ""
    @Published var draftProject: String = ""
    @Published var draftTargetPath: String = ""
    @Published var activeAction: ActiveAction? = nil
    var isSaving: Bool { activeAction != nil }
    var loadedItemID: String? = nil

    func loadFromItem(_ item: AIMemoryInboxItem) {
        loadedItemID = item.id
        isCreatingNew = false
        selectedID = item.id
        draftKind = AIMemoryProposalKind(rawValue: item.kind) ?? .fact
        draftTitle = item.title
        draftContent = item.content
        draftWhy = item.why
        draftProject = item.project
        draftTargetPath = item.targetPath
    }

    func beginNew(defaultProject: String) {
        loadedItemID = nil
        isCreatingNew = true
        draftKind = .fact
        draftTitle = ""
        draftContent = ""
        draftWhy = ""
        draftProject = defaultProject
        draftTargetPath = ""
    }
}

struct AIMemoryInboxView: View {
    @ObservedObject var memoryController: AIMemoryController
    @ObservedObject var sessionController: AISessionController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIMemoryInboxUIState
    let onOpenSession: (String) -> Void
    let onOpenNote: (String) -> Void

    private var filteredItems: [AIMemoryInboxItem] {
        memoryController.inboxItems
    }

    private var selectedItem: AIMemoryInboxItem? {
        guard !ui.isCreatingNew, let id = ui.selectedID else { return nil }
        return filteredItems.first { $0.id == id }
    }

    var body: some View {
        if memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            AIMemoryOnboardingView(
                pageTitle: L("收件箱"),
                controller: memoryController,
                config: $memoryConfig
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                AIHubPageHeader(
                    title: L("收件箱"),
                    subtitle: L("Agent 工作时通过 prism-memory propose 暂存的候选记忆 · 待处理条目在下次整理时编译入库")
                ) {
                    HStack(spacing: PrismSpacing.xSmall) {
                        AIHubSegmentedControl(
                            selection: Binding(
                                get: { memoryController.inboxFilterStatus },
                                set: { status in
                                    memoryController.inboxFilterStatus = status
                                    ui.isCreatingNew = false
                                    Task {
                                        await memoryController.refreshStatusAndInbox()
                                        syncSelectionAfterLoad()
                                    }
                                }
                            ),
                            options: [
                                AIHubSegmentOption(
                                    value: "pending",
                                    title: L("待处理"),
                                    badgeCount: memoryController.status?.pendingInboxCount
                                ),
                                AIHubSegmentOption(value: "applied", title: L("已归档")),
                                AIHubSegmentOption(value: "discarded", title: L("已忽略")),
                                AIHubSegmentOption(value: "all", title: L("全部")),
                            ]
                        )

                        Button {
                            ui.beginNew(defaultProject: sessionController.availableProjects.first ?? "")
                        } label: {
                            Label(L("新建"), systemImage: "plus")
                        }
                        .buttonStyle(.prism(.secondary, size: .regular))
                    }
                }

                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                HStack(spacing: 0) {
                    queueListColumn
                        .frame(width: 340)
                        .background(PrismColors.surfaceCard)
                        .overlay(alignment: .trailing) {
                            Rectangle().fill(PrismColors.borderSubtle).frame(width: 0.5)
                        }

                    editorPane
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .background(PrismColors.surfaceBase)
                }
            }
            .background(PrismColors.surfaceBase)
            .onAppear {
                Task {
                    await memoryController.refreshStatusAndInbox()
                    syncSelectionAfterLoad()
                }
            }
            .onChange(of: memoryController.inboxItems) {
                if !ui.isCreatingNew {
                    syncSelectionAfterLoad()
                }
            }
        }
    }

    private func syncSelectionAfterLoad() {
        if let id = ui.selectedID, let match = filteredItems.first(where: { $0.id == id }) {
            if ui.loadedItemID != match.id {
                ui.loadFromItem(match)
            }
        } else if let first = filteredItems.first {
            ui.loadFromItem(first)
        } else {
            ui.selectedID = nil
            ui.loadedItemID = nil
        }
    }

    // MARK: - Left Queue List

    private var queueListColumn: some View {
        Group {
            if filteredItems.isEmpty {
                AIHubEmptyState(
                    symbol: "tray",
                    title: memoryController.inboxFilterStatus == "pending" ? L("收件箱已清空") : L("没有条目"),
                    subtitle: memoryController.inboxFilterStatus == "pending" ? L("Agent 在工作中调用 prism-memory propose 时会出现在这里") : ""
                )
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 2) {
                        ForEach(filteredItems) { item in
                            inboxRow(item)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private func inboxRow(_ item: AIMemoryInboxItem) -> some View {
        let isSelected = !ui.isCreatingNew && ui.selectedID == item.id
        let kindTitle = AIMemoryProposalKind(rawValue: item.kind)?.title ?? item.kind
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            ui.loadFromItem(item)
        } label: {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        PrismBadgePill(
                            text: kindTitle,
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                        if !item.similarNotePath.isEmpty {
                            PrismBadgePill(
                                text: L("可合并"),
                                textColor: PrismColors.statusInfoText,
                                bgTint: .blue
                            )
                        }
                        Spacer()
                        Text(AIHubFormatter.shortDateString(fromMs: item.createdAtMs))
                            .font(PrismTypography.numbers(11, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                    }

                    Text(item.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(item.status == "discarded" ? PrismColors.textTertiary : (item.status == "applied" ? PrismColors.textSecondary : PrismColors.textPrimary))
                        .strikethrough(item.status == "discarded")
                        .lineLimit(1)

                    if !item.content.isEmpty {
                        Text(item.content)
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 5) {
                        AIHubToolMark(tool: item.sessionGlobalID.isEmpty ? "manual" : inferredTool(for: item.sessionGlobalID), size: .small)
                        if !item.project.isEmpty {
                            Text(item.project)
                                .lineLimit(1)
                        } else {
                            Text(L("通用"))
                        }
                        if !item.targetPath.isEmpty {
                            Text(verbatim: "→ \((item.targetPath as NSString).lastPathComponent)")
                                .font(PrismTypography.monospaced(10.5))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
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

    // MARK: - Right Inline Editor

    @ViewBuilder
    private var editorPane: some View {
        if ui.isCreatingNew || selectedItem != nil {
            let isNew = ui.isCreatingNew
            let item = selectedItem
            let statusObj = item.flatMap { AIMemoryInboxStatus(rawValue: $0.status) } ?? .pending
            let sourceSession = item.flatMap { it in
                it.sessionGlobalID.isEmpty ? nil : sessionController.sessions.first { $0.globalID == it.sessionGlobalID }
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(isNew
                             ? L("新建候选记忆")
                             : AIHubFormatter.fullString(fromMs: item?.createdAtMs ?? 0))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                        Spacer()
                        if !isNew {
                            PrismBadgePill(
                                text: statusObj.title,
                                textColor: statusObj == .pending ? PrismColors.statusCheckText : (statusObj == .applied ? PrismColors.statusSafeText : PrismColors.statusNeutralText),
                                bgTint: statusObj == .pending ? .orange : (statusObj == .applied ? .green : .secondary)
                            )
                        }
                    }

                    TextField(L("一句话标题，例如：SQLite FTS5 中文 bigram 约定"), text: $ui.draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .padding(.bottom, 4)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        }

                    FlowChipWrap(spacing: 5) {
                        ForEach(AIMemoryProposalKind.allCases) { kind in
                            AIHubChipButton(
                                title: kind.title,
                                isSelected: ui.draftKind == kind
                            ) {
                                ui.draftKind = kind
                            }
                        }
                    }

                    TextEditor(text: $ui.draftContent)
                        .font(PrismTypography.body)
                        .foregroundStyle(PrismColors.textPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 120)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
                        .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))

                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("原因 / 出处"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("为什么值得记住"), text: $ui.draftWhy)
                                .textFieldStyle(.plain)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
                                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("项目"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("项目名（可选）"), text: $ui.draftProject)
                                .textFieldStyle(.plain)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
                                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                        }
                        .frame(width: 140)

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("建议目标"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("自动（由整理 Agent 决定）"), text: $ui.draftTargetPath)
                                .textFieldStyle(.plain)
                                .font(PrismTypography.monospaced(11.5))
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
                                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                        }
                        .frame(maxWidth: .infinity)
                    }

                    if let item, !item.similarNotePath.isEmpty {
                        AIHubAssistCard(
                            tone: .info,
                            symbol: "link",
                            title: L("知识库中已有相似词条"),
                            subtitle: L("整理时可合并到「%@」，而不是新建词条。", item.similarNoteTitle.isEmpty ? item.similarNotePath : item.similarNoteTitle)
                        ) {
                            Button(L("打开词条")) {
                                onOpenNote(item.similarNotePath)
                            }
                            .buttonStyle(.prism(.quiet, size: .small))
                        }
                    }

                    if let item, !item.sessionGlobalID.isEmpty {
                        Button {
                            onOpenSession(item.sessionGlobalID)
                        } label: {
                            HoverReader { hovering in
                                HStack(spacing: 10) {
                                    AIHubToolMark(tool: sourceSession?.tool ?? inferredTool(for: item.sessionGlobalID), size: .small)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(sourceSession?.title ?? item.sessionGlobalID)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(PrismColors.textPrimary)
                                            .lineLimit(1)
                                        Text(sourceSession != nil
                                             ? L("来源会话 · %@ · %@", sourceSession!.nodeName.isEmpty ? L("本机") : sourceSession!.nodeName, AIHubFormatter.shortDateString(fromMs: sourceSession!.updatedAtMs))
                                             : L("来源会话 · 点击跳转到会话详情"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(PrismColors.textTertiary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(PrismColors.textTertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceCard)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                        .allowsHitTesting(false)
                                )
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if !isNew && statusObj == .applied {
                        AIHubAssistCard(
                            tone: .safe,
                            symbol: "checkmark.circle.fill",
                            title: L("已在整理中编译入库"),
                            subtitle: item?.targetPath.isEmpty == false ? L("目标 %@", item!.targetPath) : L("已标记为归档状态")
                        )
                    }

                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        .padding(.top, 4)

                    HStack(spacing: 8) {
                        Spacer()
                        if isNew {
                            Button(L("取消")) {
                                ui.isCreatingNew = false
                                syncSelectionAfterLoad()
                            }
                            .buttonStyle(.prism(.quiet, size: .regular))
                            .disabled(ui.activeAction != nil)

                            Button {
                                createProposal()
                            } label: {
                                HStack(spacing: 5) {
                                    if ui.activeAction == .create {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(ui.activeAction == .create ? L("加入中…") : L("加入收件箱"))
                                }
                            }
                            .buttonStyle(.prism(.primary, size: .regular))
                            .disabled(ui.activeAction != nil || ui.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else if let item, statusObj == .pending {
                            Button {
                                setInboxStatus(id: item.id, status: .discarded, action: .discard)
                            } label: {
                                HStack(spacing: 5) {
                                    if ui.activeAction == .discard {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(ui.activeAction == .discard ? L("处理中…") : L("忽略"))
                                }
                            }
                            .buttonStyle(.prism(.quiet, size: .regular))
                            .disabled(ui.activeAction != nil)

                            Button {
                                setInboxStatus(id: item.id, status: .applied, action: .apply)
                            } label: {
                                HStack(spacing: 5) {
                                    if ui.activeAction == .apply {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(ui.activeAction == .apply ? L("处理中…") : L("标记已归档"))
                                }
                            }
                            .buttonStyle(.prism(.secondary, size: .regular))
                            .disabled(ui.activeAction != nil)

                            Button {
                                saveChanges(item: item)
                            } label: {
                                HStack(spacing: 5) {
                                    if ui.activeAction == .save {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(ui.activeAction == .save ? L("保存中…") : L("保存修改"))
                                }
                            }
                            .buttonStyle(.prism(.primary, size: .regular))
                            .disabled(ui.activeAction != nil || ui.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else if let item {
                            Button {
                                setInboxStatus(id: item.id, status: .pending, action: .reopen)
                            } label: {
                                HStack(spacing: 5) {
                                    if ui.activeAction == .reopen {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(ui.activeAction == .reopen ? L("处理中…") : L("恢复为待处理"))
                                }
                            }
                            .buttonStyle(.prism(.secondary, size: .regular))
                            .disabled(ui.activeAction != nil)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            AIHubEmptyState(
                symbol: "tray",
                title: L("选择一条候选记忆"),
                subtitle: L("编辑、合并或忽略；待处理条目会在下次整理时交给 Agent")
            )
        }
    }

    private func inferredTool(for globalID: String) -> String {
        let parts = globalID.split(separator: ":")
        if parts.count >= 2 {
            return String(parts[1])
        }
        return "claude"
    }

    private func createProposal() {
        let title = ui.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, ui.activeAction == nil else { return }
        ui.activeAction = .create
        Task {
            defer { ui.activeAction = nil }
            let ok = await memoryController.proposeItem(
                kind: ui.draftKind,
                title: title,
                content: ui.draftContent.trimmingCharacters(in: .whitespacesAndNewlines),
                why: ui.draftWhy.trimmingCharacters(in: .whitespacesAndNewlines),
                project: ui.draftProject.trimmingCharacters(in: .whitespacesAndNewlines),
                sessionGlobalID: "",
                targetPath: ui.draftTargetPath.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if ok {
                ui.isCreatingNew = false
                memoryController.inboxFilterStatus = "pending"
                await memoryController.refreshStatusAndInbox()
                if let first = memoryController.inboxItems.first {
                    ui.loadFromItem(first)
                }
            }
        }
    }

    private func setInboxStatus(id: String, status: AIMemoryInboxStatus, action: AIMemoryInboxUIState.ActiveAction) {
        guard ui.activeAction == nil else { return }
        ui.activeAction = action
        Task {
            defer { ui.activeAction = nil }
            await memoryController.updateInboxStatus(id: id, status: status)
            syncSelectionAfterLoad()
        }
    }

    private func saveChanges(item: AIMemoryInboxItem) {
        let title = ui.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, ui.activeAction == nil else { return }
        ui.activeAction = .save
        Task {
            defer { ui.activeAction = nil }
            _ = await memoryController.updateInboxItem(
                id: item.id,
                kind: ui.draftKind,
                title: title,
                content: ui.draftContent.trimmingCharacters(in: .whitespacesAndNewlines),
                why: ui.draftWhy.trimmingCharacters(in: .whitespacesAndNewlines),
                project: ui.draftProject.trimmingCharacters(in: .whitespacesAndNewlines),
                targetPath: ui.draftTargetPath.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}
