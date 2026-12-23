// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIMemoryCoreUIState: ObservableObject {
    @Published var editingBlock: AICoreBlock?
    @Published var editContent = ""
    @Published var editLocked = false
    @Published var editPrivacy = "syncable"
    @Published var showAddBlock = false
    @Published var newLabel = ""
    @Published var newScopeKind = "global"
    @Published var newScopeKey = ""
    @Published var newContent = ""
}

@MainActor
private final class AIMemoryVaultUIState: ObservableObject {
    @Published var searchText = ""
    @Published var scopeFilter: String = ""
    @Published var kindFilter: String = ""
    @Published var asOfEnabled = false
    @Published var asOfDate = Date()
    @Published var isInspectorPresented = false
    @Published var inspectorTab: AIMemoryInspectorTab = .detail
    @Published var showAddSheet = false
    @Published var newTitle = ""
    @Published var newContent = ""
    @Published var newWhy = ""
    @Published var newKind = "decision"
    @Published var newScopeKind = "global"
    @Published var newScopeKey = ""
    @Published var newPinned = false
    @Published var newLocalOnly = false
    @Published var supersedeTarget: AIMemoryEntry?
    @Published var supersedeTitle = ""
    @Published var supersedeContent = ""
    @Published var supersedeWhy = ""
    @Published var pendingDeleteEntry: AIMemoryEntry?
    @Published var mergeTitle = ""
    @Published var mergeContent = ""
}

enum AIMemoryInspectorTab: String, CaseIterable, Identifiable, Sendable {
    case detail
    case evolution
    case conflict

    var id: Self { self }

    var title: String {
        switch self {
        case .detail: L("详情与依据")
        case .evolution: L("演化与关联")
        case .conflict: L("冲突裁决")
        }
    }
}

struct AIMemorySessionsView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var coreUI = AIMemoryCoreUIState()
    @StateObject private var vaultUI = AIMemoryVaultUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            topBar
                .frame(height: 36)
                .padding(.top, 12)
                .padding(.horizontal, PrismLayout.canvasPadding)

            PrismStageCard {
                switch controller.selectedMemorySegment {
                case .core:
                    AIMemoryCoreBlocksTabView(controller: controller, ui: coreUI, palette: palette)
                case .vault:
                    AIMemoryVaultTabView(controller: controller, ui: vaultUI, palette: palette)
                case .inbox:
                    AIMemoryInboxTabView(controller: controller, palette: palette)
                case .sessions:
                    AIMemorySessionsTabView(controller: controller, palette: palette)
                case .bridge:
                    AIMemoryBridgeTabView(controller: controller, palette: palette)
                }
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.bottom, 18)
        }
        .sheet(isPresented: $controller.isLanSyncSheetPresented) {
            AILanSyncDevicesSheet(controller: controller, isPresented: $controller.isLanSyncSheetPresented)
        }
        .sheet(item: $controller.pendingRulePreview) { preview in
            AIMemoryRuleDiffSheet(
                preview: preview,
                onCancel: { controller.pendingRulePreview = nil },
                onApply: { Task { await controller.applyRuleBridge(preview) } }
            )
        }
        .task {
            if controller.coreBlocksResponse == nil {
                await controller.refreshMemoryAndSessions()
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            PrismSegmentedControl(
                items: AIMemorySegment.allCases,
                selection: Binding(
                    get: { controller.selectedMemorySegment },
                    set: { controller.selectedMemorySegment = $0 }
                ),
                title: { seg in
                    if seg == .inbox && controller.memoryStagingPendingCount > 0 {
                        return "\(seg.title)(\(controller.memoryStagingPendingCount))"
                    }
                    return seg.title
                },
                dotColor: { seg in
                    if seg == .inbox && controller.memoryStagingPendingCount > 0 { return .orange }
                    if seg == .vault && controller.memoryConflictCount > 0 { return .red }
                    return nil
                },
                equalWidth: false
            )

            Spacer(minLength: 4)

            Button {
                controller.isLanSyncSheetPresented = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                    Text(lanSyncCapsuleTitle)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .buttonStyle(.bordered)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)

            Menu {
                Button(L("扫描已授权工具会话")) {
                    Task { await controller.scanAuthorizedSessions() }
                }
                Button(L("批量通过零风险提案（%ld）", controller.memoryStagingPendingCount)) {
                    Task { await controller.approveSafeStagingBatch() }
                }
                .disabled(controller.memoryStagingPendingCount == 0)
                Button(L("同步指令文件托管块…")) {
                    controller.selectedMemorySegment = .bridge
                    let paths = controller.ruleBridgeTargets.map(\.path)
                    Task { await controller.previewRuleBridge(paths: paths) }
                }
                Button(L("查看最近 30 天同步批次…")) {
                    controller.selectedMemorySegment = .inbox
                }
                Divider()
                Button(L("清空并重建会话索引缓存")) {
                    Task { await controller.rebuildSessionsCache() }
                }
            } label: {
                Text(L("一键处理"))
                    .font(.system(size: 12.5, weight: .medium))
            }
            .menuStyle(.borderedButton)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()

            primaryTopCTA
        }
    }

    private var lanSyncCapsuleTitle: String {
        if let st = controller.syncStatus, st.enabled {
            if controller.syncOnlinePeerCount > 0 {
                return L("局域网 · %ld 台在线", controller.syncOnlinePeerCount)
            }
            return L("局域网 · 零信任")
        }
        return L("局域网")
    }

    @ViewBuilder
    private var primaryTopCTA: some View {
        switch controller.selectedMemorySegment {
        case .core:
            Button(L("新增块")) {
                coreUI.newLabel = ""
                coreUI.newContent = ""
                coreUI.showAddBlock = true
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
        case .vault:
            Button(L("新增记忆")) {
                vaultUI.newTitle = ""
                vaultUI.newContent = ""
                vaultUI.newWhy = ""
                vaultUI.showAddSheet = true
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
        case .inbox:
            Button(L("批量通过零风险")) {
                Task { await controller.approveSafeStagingBatch() }
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
            .disabled(controller.memoryStagingPendingCount == 0)
        case .sessions:
            Button(L("立即扫描")) {
                Task { await controller.scanAuthorizedSessions() }
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
            .disabled(controller.isScanningSessions)
        case .bridge:
            Button(L("预览并写回…")) {
                let paths = controller.ruleBridgeTargets.map(\.path)
                Task { await controller.previewRuleBridge(paths: paths) }
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
            .disabled(controller.ruleBridgeTargets.isEmpty)
        }
    }
}

// MARK: - Tab 1: Core Blocks (8,192 B budget)

private struct AIMemoryCoreBlocksTabView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var ui: AIMemoryCoreUIState
    let palette: SettingsPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let resp = controller.coreBlocksResponse
        let used = resp?.usedBytes ?? 0
        let budget = resp?.budgetBytes ?? 8192
        let tokens = resp?.estimatedTokens ?? 0
        let ratio = budget > 0 ? Double(used) / Double(budget) : 0
        let barColor: Color = ratio > 1.0 ? .red : (ratio > 0.75 ? .orange : .green)
        let statusColor: Color = ratio > 1.0
            ? AIContrastColor.dangerText(colorScheme)
            : (ratio > 0.75 ? AIContrastColor.warningText(colorScheme) : AIContrastColor.successText(colorScheme))

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("常驻注入预算"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(L("%ld / %ld B · ~%ld tok", used, budget, tokens))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(statusColor)
                }
                ProgressView(value: min(1.0, max(0.0, ratio)), total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(barColor)
                if ratio > 0.75 {
                    Text(ratio > 1.0
                        ? L("已超出 8,192 B 常驻预算上限，请精简或转存至记忆库。")
                        : L("接近常驻预算上限，建议将长背景移入记忆库。"))
                        .font(.system(size: 11))
                        .foregroundStyle(statusColor)
                }
            }
            .padding(16)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    let blocks = resp?.blocks ?? []
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { idx, block in
                        if idx > 0 {
                            Rectangle().fill(palette.divider).frame(height: 0.5)
                        }
                        coreBlockRow(block)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(isPresented: $ui.showAddBlock) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("新增核心记忆块")).font(.headline)
                TextField(L("块标识（如 project_rules）"), text: $ui.newLabel)
                    .textFieldStyle(.roundedBorder)
                TextEditor(text: $ui.newContent)
                    .font(.system(size: 12))
                    .frame(minHeight: 120)
                HStack {
                    Spacer()
                    Button(L("取消")) { ui.showAddBlock = false }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("保存")) {
                        Task {
                            await controller.createCoreBlock(label: ui.newLabel, content: ui.newContent, scopeKind: ui.newScopeKind, scopeKey: ui.newScopeKey)
                            ui.showAddBlock = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(ui.newLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
        .sheet(item: $ui.editingBlock) { block in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("编辑核心块：%@", block.label)).font(.headline)
                    Spacer()
                    Text(L("%ld / %ld B", ui.editContent.utf8.count, block.byteLimit))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(ui.editContent.utf8.count > block.byteLimit ? AIContrastColor.dangerText(colorScheme) : .secondary)
                }
                TextEditor(text: $ui.editContent)
                    .font(.system(size: 12))
                    .frame(minHeight: 160)
                HStack {
                    Button(L("转存至记忆库")) {
                        Task {
                            await controller.deleteCoreBlock(id: block.id, promoteToTier1: true)
                            ui.editingBlock = nil
                        }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Spacer()
                    Button(L("取消")) { ui.editingBlock = nil }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("保存")) {
                        Task {
                            await controller.patchCoreBlock(id: block.id, patch: ["content": ui.editContent])
                            ui.editingBlock = nil
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 500)
        }
    }

    private func coreBlockRow(_ block: AICoreBlock) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(block.label)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(palette.nestedCardFill))
                Text(L("%ld / %ld B", block.byteLen, block.byteLimit))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Toggle(L("用户锁"), isOn: Binding(
                    get: { block.userLocked },
                    set: { val in Task { await controller.patchCoreBlock(id: block.id, patch: ["user_locked": val]) } }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(L("仅本机"), isOn: Binding(
                    get: { block.privacyTag == "local_only" },
                    set: { val in Task { await controller.patchCoreBlock(id: block.id, patch: ["privacy_tag": val ? "local_only" : "syncable"]) } }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                Button(L("编辑")) {
                    ui.editContent = block.content
                    ui.editingBlock = block
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            Text(block.content.isEmpty ? L("（尚未填写，点击「编辑」添加常驻偏好或红线）") : block.content)
                .font(.system(size: 12))
                .foregroundStyle(block.content.isEmpty ? .secondary : .primary)
                .lineLimit(2)
        }
        .padding(.vertical, 12)
    }
}

// MARK: - Tab 2: Bi-Temporal Vault + 340pt Inspector Drawer

private struct AIMemoryVaultTabView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var ui: AIMemoryVaultUIState
    let palette: SettingsPalette
    @Environment(\.colorScheme) private var colorScheme

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    var body: some View {
        PrismInspectorSplit(isPresented: $ui.isInspectorPresented) {
            VStack(spacing: 0) {
                if controller.memoryConflictCount > 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AIContrastColor.warningText(colorScheme))
                        Text(L("发现 %ld 条跨机并发冲突副本（未覆盖您的原文）", controller.memoryConflictCount))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AIContrastColor.warningText(colorScheme))
                        Spacer()
                        Button(L("查看并裁决")) {
                            if let first = controller.memoryConflicts.first {
                                Task { await controller.selectMemoryEntry(first.base.id) }
                                ui.inspectorTab = .conflict
                                ui.isInspectorPresented = true
                            }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    Rectangle().fill(palette.divider).frame(height: 0.5)
                }

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        PrismSearchField(text: $ui.searchText, placeholder: L("搜索记忆（支持中英文短词）…"))
                            .onSubmit { triggerSearch() }
                        Button(L("搜索")) { triggerSearch() }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        Toggle(L("历史回溯"), isOn: $ui.asOfEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: ui.asOfEnabled) { _, _ in triggerSearch() }
                        if ui.asOfEnabled {
                            DatePicker("", selection: $ui.asOfDate, displayedComponents: .date)
                                .labelsHidden()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                                .onChange(of: ui.asOfDate) { _, _ in triggerSearch() }
                        }
                    }

                    if ui.asOfEnabled {
                        HStack(spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(AIContrastColor.primaryLinkText(colorScheme))
                            Text(L("只读查看 %@ 有效的记忆快照", dateFormatter.string(from: ui.asOfDate)))
                                .font(.system(size: 11.5))
                                .foregroundStyle(AIContrastColor.primaryLinkText(colorScheme))
                            Spacer()
                            Button(L("回到今天")) {
                                ui.asOfEnabled = false
                                triggerSearch()
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Rectangle().fill(palette.divider).frame(height: 0.5)

                if controller.memoryEntries.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text(L("暂无匹配的长期记忆"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            ForEach(Array(controller.memoryEntries.enumerated()), id: \.element.id) { idx, entry in
                                if idx > 0 {
                                    Rectangle().fill(palette.divider).frame(height: 0.5)
                                }
                                memoryRow(entry)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        } inspector: {
            vaultInspector
        }
        .sheet(isPresented: $ui.showAddSheet) {
            addMemorySheet
        }
        .sheet(item: $ui.supersedeTarget) { old in
            supersedeSheet(old)
        }
        .sheet(item: $ui.pendingDeleteEntry) { entry in
            VStack(alignment: .leading, spacing: 12) {
                Text(L("确认删除记忆")).font(.headline)
                Text(L("将软删除「%@」并保留 90 天墓碑供离线设备对账。", entry.title))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("取消")) { ui.pendingDeleteEntry = nil }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("确认删除")) {
                        Task {
                            await controller.deleteMemoryEntry(id: entry.id)
                            ui.pendingDeleteEntry = nil
                            ui.isInspectorPresented = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 400)
        }
    }

    private func triggerSearch() {
        let asOf = ui.asOfEnabled ? dateFormatter.string(from: ui.asOfDate) : nil
        Task {
            await controller.searchMemoryVault(
                query: ui.searchText,
                scopeKind: ui.scopeFilter.isEmpty ? nil : ui.scopeFilter,
                kind: ui.kindFilter.isEmpty ? nil : ui.kindFilter,
                asOf: asOf
            )
        }
    }

    private func memoryRow(_ entry: AIMemoryEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.pinned ? "pin.fill" : "circle.fill")
                .font(.system(size: entry.pinned ? 11 : 6))
                .foregroundStyle(entry.pinned ? AIContrastColor.warningText(colorScheme) : .secondary.opacity(0.6))
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(entry.kind)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(palette.nestedCardFill))
                    if entry.hasConflict {
                        Text(L("冲突"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AIContrastColor.warningText(colorScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.2 : 0.12)))
                    }
                    if entry.hasContradiction {
                        Text(L("矛盾"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    }
                }
                Text("\(entry.scopeKind)\(entry.scopeKey.isEmpty ? "" : ":\(entry.scopeKey)") · \(entry.validFrom.prefix(10)) · \(L("热度 %ld", entry.accessCount))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Toggle(L("仅本机"), isOn: Binding(
                get: { entry.privacyTag == "local_only" },
                set: { val in Task { await controller.patchMemoryEntry(id: entry.id, patch: ["privacy_tag": val ? "local_only" : "syncable"]) } }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(ui.asOfEnabled)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await controller.selectMemoryEntry(entry.id) }
            ui.inspectorTab = entry.hasConflict ? .conflict : .detail
            ui.isInspectorPresented = true
        }
    }

    private var vaultInspector: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(controller.selectedMemoryDetail?.entry.title ?? L("记忆详情"))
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
                items: AIMemoryInspectorTab.allCases,
                selection: $ui.inspectorTab,
                title: { $0.title },
                equalWidth: true
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                if let detail = controller.selectedMemoryDetail {
                    VStack(alignment: .leading, spacing: 12) {
                        switch ui.inspectorTab {
                        case .detail:
                            Text(detail.entry.content)
                                .font(.system(size: 12.5))
                                .textSelection(.enabled)
                            if !detail.entry.why.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L("记忆依据 (why)")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    Text(detail.entry.why).font(.system(size: 12))
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                            }
                            HStack(spacing: 6) {
                                Button(detail.entry.pinned ? L("取消置顶") : L("置顶")) {
                                    Task { await controller.patchMemoryEntry(id: detail.entry.id, patch: ["pinned": !detail.entry.pinned]) }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                                Button(L("编辑演化")) {
                                    ui.supersedeTitle = detail.entry.title
                                    ui.supersedeContent = detail.entry.content
                                    ui.supersedeWhy = detail.entry.why
                                    ui.supersedeTarget = detail.entry
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                                Spacer()
                                Button(L("删除…")) {
                                    ui.pendingDeleteEntry = detail.entry
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        case .evolution:
                            ForEach(detail.evolutionChain) { item in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.system(size: 12, weight: .semibold))
                                    Text("\(item.validFrom.prefix(10)) → \(item.validUntil.map { String($0.prefix(10)) } ?? L("当前生效"))")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(item.content).font(.system(size: 11.5)).lineLimit(3)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                            }
                            if !detail.links.isEmpty {
                                Text(L("关联边")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                ForEach(detail.links) { link in
                                    Text("· \(link.relType) → \(link.dstID.prefix(8))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        case .conflict:
                            if let conflict = detail.conflicts.first {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(L("本机版本")).font(.system(size: 11, weight: .semibold))
                                    Text(detail.entry.content).font(.system(size: 12))
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                                    Text(L("对端冲突副本")).font(.system(size: 11, weight: .semibold))
                                    Text(conflict.content).font(.system(size: 12))
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                                    HStack(spacing: 6) {
                                        Button(L("保留本机")) {
                                            Task { await controller.resolveMemoryConflict(conflictID: conflict.id, action: "keep_local") }
                                        }
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                        Button(L("采用对端")) {
                                            Task { await controller.resolveMemoryConflict(conflictID: conflict.id, action: "accept_remote") }
                                        }
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                    }
                                    Button(L("合并为新版本")) {
                                        Task { await controller.resolveMemoryConflict(conflictID: conflict.id, action: "merge_as_supersede") }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                }
                            } else {
                                Text(L("当前条目无并发冲突副本。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(width: 340)
    }

    private var addMemorySheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("新增记忆")).font(.headline)
            TextField(L("标题"), text: $ui.newTitle).textFieldStyle(.roundedBorder)
            TextEditor(text: $ui.newContent).font(.system(size: 12)).frame(minHeight: 110)
            TextField(L("决策依据（why，可选）"), text: $ui.newWhy).textFieldStyle(.roundedBorder)
            HStack {
                Picker(L("类型"), selection: $ui.newKind) {
                    Text("decision").tag("decision")
                    Text("preference").tag("preference")
                    Text("pitfall").tag("pitfall")
                    Text("fact").tag("fact")
                    Text("procedure").tag("procedure")
                    Text("episode").tag("episode")
                }
                .controlSize(.regular)
                .frame(minHeight: 28)
                Picker(L("作用域"), selection: $ui.newScopeKind) {
                    Text("global").tag("global")
                    Text("project").tag("project")
                    Text("agent").tag("agent")
                    Text("site").tag("site")
                }
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            HStack {
                Toggle(L("置顶不衰减"), isOn: $ui.newPinned).toggleStyle(.switch).controlSize(.small)
                Toggle(L("仅本机（不同步）"), isOn: $ui.newLocalOnly).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Button(L("取消")) { ui.showAddSheet = false }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("保存")) {
                    Task {
                        let ok = await controller.createMemoryEntry(
                            title: ui.newTitle,
                            content: ui.newContent,
                            why: ui.newWhy,
                            kind: ui.newKind,
                            scopeKind: ui.newScopeKind,
                            scopeKey: ui.newScopeKey,
                            pinned: ui.newPinned,
                            privacyTag: ui.newLocalOnly ? "local_only" : "syncable"
                        )
                        if ok { ui.showAddSheet = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(ui.newTitle.trimmingCharacters(in: .whitespaces).isEmpty || ui.newContent.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private func supersedeSheet(_ old: AIMemoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("编辑并演化新版本")).font(.headline)
            Text(L("将创建新记录并将旧版本标记为已取代，完整保留历史演化链。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(L("标题"), text: $ui.supersedeTitle).textFieldStyle(.roundedBorder)
            TextEditor(text: $ui.supersedeContent).font(.system(size: 12)).frame(minHeight: 110)
            TextField(L("变更依据（why）"), text: $ui.supersedeWhy).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L("取消")) { ui.supersedeTarget = nil }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("创建新版本")) {
                    Task {
                        if await controller.supersedeMemoryEntry(oldID: old.id, title: ui.supersedeTitle, content: ui.supersedeContent, why: ui.supersedeWhy) {
                            ui.supersedeTarget = nil
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
