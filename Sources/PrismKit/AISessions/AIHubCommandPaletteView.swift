// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AIHubPaletteEntry: Identifiable {
    enum Group: String {
        case sessions
        case notes
        case inbox
        case commands

        var title: String {
            switch self {
            case .sessions: L("会话")
            case .notes: L("知识库")
            case .inbox: L("收件箱")
            case .commands: L("命令")
            }
        }
    }

    let id: String
    let group: Group
    let symbol: String
    let label: String
    let hint: String
    let action: () -> Void
}

@MainActor
final class AIHubCommandPaletteUIState: ObservableObject {
    @Published var query: String = ""
    @Published var selectedIndex: Int = 0
    @Published var entries: [AIHubPaletteEntry] = []
    @Published var isSearching: Bool = false
    var searchTask: Task<Void, Never>?
    var keyMonitor: Any?

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

struct AIHubCommandPaletteView: View {
    @ObservedObject var sessionController: AISessionController
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    @Binding var isPresented: Bool
    let onGoPage: (AIHubPage) -> Void
    let onOpenSession: (String) -> Void
    let onOpenNote: (String) -> Void
    let onOpenInbox: (String) -> Void
    let onStartDistill: () -> Void
    let onNewInboxItem: () -> Void
    let onOpenPairDevice: () -> Void
    let onCopyContext: () -> Void

    @StateObject private var ui = AIHubCommandPaletteUIState()
    @FocusState private var inputFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    isPresented = false
                }

            paletteCard
                .padding(.top, 64)
                .padding(.horizontal, 20)
        }
        .onAppear {
            ui.query = ""
            ui.selectedIndex = 0
            rebuildEntries()
            inputFocused = true
            installKeyMonitor()
        }
        .onDisappear {
            ui.searchTask?.cancel()
            ui.searchTask = nil
            if let monitor = ui.keyMonitor {
                NSEvent.removeMonitor(monitor)
                ui.keyMonitor = nil
            }
        }
        .onChange(of: ui.query) {
            ui.selectedIndex = 0
            ui.searchTask?.cancel()
            ui.searchTask = Task {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                await rebuildEntriesAsync()
            }
        }
    }

    private var paletteCard: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)

                TextField(L("搜索会话、知识库词条、收件箱，或输入命令…"), text: $ui.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(PrismColors.textPrimary)
                    .focused($inputFocused)
                    .onSubmit {
                        runSelected()
                    }

                if ui.isSearching {
                    ProgressView().controlSize(.mini)
                }

                AIHubKeycap(label: "esc")
            }
            .padding(.horizontal, 14)
            .frame(height: 50)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    if ui.entries.isEmpty {
                        Text(L("没有匹配「%@」的会话、词条或命令", ui.query))
                            .font(.system(size: 12.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .padding(.vertical, 28)
                            .frame(maxWidth: .infinity)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(ui.entries.indices, id: \.self) { idx in
                                let entry = ui.entries[idx]
                                paletteGroupHeaderIfNeeded(at: idx)
                                paletteRow(entry, isSelected: idx == ui.selectedIndex) {
                                    ui.selectedIndex = idx
                                    runSelected()
                                }
                                .id(entry.id)
                            }
                        }
                        .padding(6)
                    }
                }
                .frame(maxHeight: 380)
                .onChange(of: ui.selectedIndex) { _, newIndex in
                    if ui.entries.indices.contains(newIndex) {
                        proxy.scrollTo(ui.entries[newIndex].id)
                    }
                }
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: 14) {
                HStack(spacing: 3) {
                    AIHubKeycap(label: "↑")
                    AIHubKeycap(label: "↓")
                    Text(L("选择"))
                }
                HStack(spacing: 3) {
                    AIHubKeycap(label: "↵")
                    Text(L("打开"))
                }
                Spacer()
                Text(L("会话与知识库共用一个索引入口"))
            }
            .font(.system(size: 11))
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(PrismColors.surfaceBase)
        }
        .frame(maxWidth: 620)
        .background(shape.fill(PrismColors.surfaceRaised))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 18, y: 6)
    }

    @ViewBuilder
    private func paletteGroupHeaderIfNeeded(at idx: Int) -> some View {
        let entry = ui.entries[idx]
        if idx == 0 || ui.entries[idx - 1].group != entry.group {
            Text(entry.group.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PrismColors.textTertiary)
                .padding(.horizontal, 10)
                .padding(.top, idx == 0 ? 6 : 10)
                .padding(.bottom, 3)
        }
    }

    private func paletteRow(_ entry: AIHubPaletteEntry, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 10) {
                    Image(systemName: entry.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .frame(width: 18)

                    Text(entry.label)
                        .font(.system(size: 13))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if !entry.hint.isEmpty {
                        Text(entry.hint)
                            .font(.system(size: 11))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 230, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(shape.fill(isSelected ? PrismColors.fillSecondary : (hovering ? PrismColors.surfaceCardHover : Color.clear)))
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }

    private func installKeyMonitor() {
        if let monitor = ui.keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        ui.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak ui] event in
            guard let ui else { return event }
            switch event.keyCode {
            case 125: // down arrow
                if !ui.entries.isEmpty {
                    ui.selectedIndex = min(ui.selectedIndex + 1, ui.entries.count - 1)
                }
                return nil
            case 126: // up arrow
                if !ui.entries.isEmpty {
                    ui.selectedIndex = max(ui.selectedIndex - 1, 0)
                }
                return nil
            case 53: // escape
                isPresented = false
                return nil
            default:
                return event
            }
        }
    }

    private func runSelected() {
        guard ui.entries.indices.contains(ui.selectedIndex) else { return }
        let entry = ui.entries[ui.selectedIndex]
        isPresented = false
        entry.action()
    }

    private func rebuildEntries() {
        let q = ui.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = q.lowercased()
        let matches: (String) -> Bool = { s in k.isEmpty || s.lowercased().contains(k) }

        let allCommands = makeCommands().filter { matches($0.label) || matches($0.hint) }
        let sessionItems = sessionController.sessions
            .filter { matches($0.title) || matches($0.projectName) || matches($0.tool) }
            .prefix(k.isEmpty ? 4 : 6)
            .map { s in
                AIHubPaletteEntry(
                    id: "sess:\(s.globalID)",
                    group: .sessions,
                    symbol: "bubble.left.and.text.bubble.right",
                    label: s.title.isEmpty ? L("未命名会话") : s.title,
                    hint: "\(AISessionToolCatalog.displayName(for: s.tool)) · \(AIHubFormatter.shortDateString(fromMs: s.updatedAtMs))",
                    action: { onOpenSession(s.globalID) }
                )
            }

        let vaultReady = !memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let noteItems = vaultReady
            ? memoryController.searchResults
                .filter { matches($0.title) || matches($0.path) || matches($0.snippet) }
                .prefix(k.isEmpty ? 3 : 6)
                .map { n in
                    AIHubPaletteEntry(
                        id: "note:\(n.path)",
                        group: .notes,
                        symbol: "doc.text",
                        label: n.title,
                        hint: n.path,
                        action: { onOpenNote(n.path) }
                    )
                }
            : []

        let inboxEntries = (vaultReady && !k.isEmpty)
            ? memoryController.inboxItems
                .filter { matches($0.title) || matches($0.content) }
                .prefix(4)
                .map { i in
                    AIHubPaletteEntry(
                        id: "inbox:\(i.id)",
                        group: .inbox,
                        symbol: "tray",
                        label: i.title,
                        hint: AIMemoryProposalKind(rawValue: i.kind)?.title ?? i.kind,
                        action: { onOpenInbox(i.id) }
                    )
                }
            : []

        ui.entries = k.isEmpty
            ? Array(allCommands.prefix(3)) + sessionItems + noteItems
            : sessionItems + noteItems + inboxEntries + allCommands
        if ui.selectedIndex >= ui.entries.count {
            ui.selectedIndex = max(0, ui.entries.count - 1)
        }
    }

    private func rebuildEntriesAsync() async {
        let q = ui.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            rebuildEntries()
            return
        }
        let vaultReady = !memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ui.isSearching = true

        let unified = await memoryController.searchUnified(
            query: q,
            sessionController: sessionController,
            limit: 6
        )
        guard !Task.isCancelled else { return }

        let k = q.lowercased()
        let sessionEntries = unified.sessions.map { s in
            AIHubPaletteEntry(
                id: "sess:\(s.globalID)",
                group: .sessions,
                symbol: "bubble.left.and.text.bubble.right",
                label: s.title.isEmpty ? L("未命名会话") : s.title,
                hint: "\(AISessionToolCatalog.displayName(for: s.tool)) · \(AIHubFormatter.shortDateString(fromMs: s.updatedAtMs))",
                action: { onOpenSession(s.globalID) }
            )
        }

        let noteEntries = vaultReady ? unified.notes.map { n in
            AIHubPaletteEntry(
                id: "note:\(n.path)",
                group: .notes,
                symbol: "doc.text",
                label: n.title,
                hint: n.path,
                action: { onOpenNote(n.path) }
            )
        } : []

        let inboxEntries = vaultReady ? unified.inboxItems.prefix(4).map { i in
            AIHubPaletteEntry(
                id: "inbox:\(i.id)",
                group: .inbox,
                symbol: "tray",
                label: i.title,
                hint: AIMemoryProposalKind(rawValue: i.kind)?.title ?? i.kind,
                action: { onOpenInbox(i.id) }
            )
        } : []

        let cmdEntries = makeCommands().filter {
            $0.label.lowercased().contains(k) || $0.hint.lowercased().contains(k)
        }

        ui.entries = sessionEntries + noteEntries + inboxEntries + cmdEntries
        ui.isSearching = false
        if ui.selectedIndex >= ui.entries.count {
            ui.selectedIndex = max(0, ui.entries.count - 1)
        }
    }

    private func makeCommands() -> [AIHubPaletteEntry] {
        var list: [AIHubPaletteEntry] = [
            AIHubPaletteEntry(id: "cmd:distill", group: .commands, symbol: "sparkles", label: L("运行今日整理"), hint: L("整理"), action: onStartDistill),
            AIHubPaletteEntry(id: "cmd:sync", group: .commands, symbol: "arrow.clockwise", label: L("立即同步全部设备"), hint: "⌘R", action: {
                Task { await sessionController.syncAllNodes() }
            }),
            AIHubPaletteEntry(id: "cmd:new-inbox", group: .commands, symbol: "plus", label: L("新建记忆条目"), hint: L("收件箱"), action: onNewInboxItem),
            AIHubPaletteEntry(id: "cmd:pair", group: .commands, symbol: "laptopcomputer.and.iphone", label: L("配对新设备"), hint: L("设备"), action: onOpenPairDevice),
            AIHubPaletteEntry(id: "cmd:copy-ctx", group: .commands, symbol: "square.3.layers.3d", label: L("复制当前上下文 Markdown"), hint: L("上下文"), action: onCopyContext),
            AIHubPaletteEntry(id: "cmd:settings", group: .commands, symbol: "gearshape", label: L("打开设置"), hint: "⌘,", action: { onGoPage(.settings) }),
        ]
        for page in AIHubPage.allCases where page != .settings {
            list.append(AIHubPaletteEntry(
                id: "nav:\(page.rawValue)",
                group: .commands,
                symbol: page.symbol,
                label: L("前往「%@」", page.title),
                hint: page.shortcutHint ?? "",
                action: { onGoPage(page) }
            ))
        }
        return list
    }
}
