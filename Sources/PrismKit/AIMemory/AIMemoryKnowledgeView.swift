// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum AIHubKnowledgeMode: String, Hashable {
    case browse
    case health
}

enum AIHubKnowledgeSmartFilter: String, CaseIterable, Identifiable {
    case unreviewed
    case lowConfidence
    case sourced
    case updatedThisWeek

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unreviewed: L("未审校")
        case .lowConfidence: L("低置信度")
        case .sourced: L("来自会话")
        case .updatedThisWeek: L("本周更新")
        }
    }
}

@MainActor
final class AIMemoryKnowledgeUIState: ObservableObject {
    @Published var mode: AIHubKnowledgeMode = .browse
    @Published var activeLayer: String = "wiki"
    @Published var activeFolder: String? = nil
    @Published var smartFilter: AIHubKnowledgeSmartFilter? = nil
    @Published var scrollTargetPath: String? = nil
    @Published var scrollRequestID: UUID = UUID()
    @Published var expandedLintGroups: Set<String> = ["broken_link", "hot_over_limit"]
    @Published var fixLogExpanded: Bool = true
    var searchDebounceTask: Task<Void, Never>?

    static func targetLayer(for path: String, resolvedLayer: String? = nil) -> String {
        if let resolvedLayer, !resolvedLayer.isEmpty {
            return resolvedLayer
        }
        return AIMemoryVaultEngine.classifyLayer(relativePath: path).rawValue
    }

    func prepareForNote(path: String, resolvedLayer: String? = nil) {
        mode = .browse
        smartFilter = nil
        activeFolder = nil
        activeLayer = Self.targetLayer(for: path, resolvedLayer: resolvedLayer)
        scrollTargetPath = path
        scrollRequestID = UUID()
    }
}

struct AIMemoryKnowledgeView: View {
    @ObservedObject var memoryController: AIMemoryController
    @ObservedObject var sessionController: AISessionController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIMemoryKnowledgeUIState
    let onOpenSession: (String) -> Void
    var onGoToDistill: (() -> Void)? = nil

    @FocusState private var searchFocused: Bool

    private var lintTotalCount: Int {
        guard let lint = memoryController.lintReport else { return 0 }
        return lint.unprocessedRaw.count
            + lint.brokenLinks.count
            + lint.orphanNotes.count
            + lint.unindexedWiki.count
            + lint.missingFrontmatter.count
            + lint.lowConfidence.count
            + (lint.hotLineCount > lint.hotMaxLines ? 1 : 0)
    }

    private var vaultBranch: String {
        if let branch = memoryController.diffReport?.branch, !branch.isEmpty {
            return branch
        }
        return "main"
    }

    private var subtitleText: String {
        let path = AIHubFormatter.abbreviatePath(memoryConfig.vaultPath)
        let notes = memoryController.status?.totalNotes ?? 0
        let indexed = (memoryController.status?.lastIndexedAtMs ?? 0) > 0
            ? L("索引于 %@", AIHubFormatter.clockString(fromMs: memoryController.status?.lastIndexedAtMs ?? 0))
            : L("尚未索引")
        return "\(path) · \(vaultBranch) · \(L("%ld 个词条", notes)) · \(indexed)"
    }

    private var layerOptions: [(id: String, label: String, symbol: String, guardText: String?)] {
        [
            ("wiki", "Wiki", "book.closed", nil),
            ("memory", "Memory", "person", nil),
            ("learning", "Learning", "calendar", L("仅保护不删")),
            ("raw", "Raw", "archivebox", L("严格只读")),
            ("templates", "Templates", "doc.text", nil),
        ]
    }

    private var displayedNotes: [AIMemoryNoteRecord] {
        let base = memoryController.searchResults
        if !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return base
        }
        if let smart = ui.smartFilter {
            let weekCutoffMs = Int64((Date().timeIntervalSince1970 - 7 * 86400) * 1000)
            return base.filter { note in
                switch smart {
                case .unreviewed:
                    return !note.reviewed && note.layer != "raw"
                case .lowConfidence:
                    return note.confidence.lowercased() == "low"
                case .sourced:
                    return !note.sources.isEmpty
                case .updatedThisWeek:
                    return note.mtimeMs >= weekCutoffMs
                }
            }
        }
        var notes = (ui.activeLayer == "all")
            ? base
            : base.filter { $0.layer == ui.activeLayer }
        if let folder = ui.activeFolder, ui.activeLayer == "wiki" {
            let prefix = "10-Wiki/\(folder)/"
            notes = notes.filter { $0.path.hasPrefix(prefix) }
        }
        if memoryController.loadedSearchLayer == ui.activeLayer,
           let selected = memoryController.selectedNote,
           selected.layer == ui.activeLayer {
            let matchesFolder: Bool
            if let folder = ui.activeFolder, ui.activeLayer == "wiki" {
                matchesFolder = selected.path.hasPrefix("10-Wiki/\(folder)/")
            } else {
                matchesFolder = true
            }
            if matchesFolder && !notes.contains(where: { $0.path == selected.path }) {
                notes.append(selected)
            }
        }
        return notes
    }

    private var wikiSubfolders: [(name: String, count: Int)] {
        guard ui.activeLayer == "wiki" else { return [] }
        var counts: [String: Int] = [:]
        for note in memoryController.searchResults where note.path.hasPrefix("10-Wiki/") {
            let rest = note.path.dropFirst("10-Wiki/".count)
            let parts = rest.split(separator: "/")
            if parts.count >= 2 {
                let folder = String(parts[0])
                counts[folder, default: 0] += 1
            }
        }
        return counts.keys.sorted().map { (name: $0, count: counts[$0] ?? 0) }
    }

    var body: some View {
        if memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            AIMemoryOnboardingView(
                pageTitle: L("知识库"),
                controller: memoryController,
                config: $memoryConfig
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                AIHubPageHeader(title: L("知识库"), subtitle: subtitleText) {
                    HStack(spacing: PrismSpacing.xSmall) {
                        AIHubSegmentedControl(
                            selection: $ui.mode,
                            options: [
                                AIHubSegmentOption(value: .browse, title: L("浏览")),
                                AIHubSegmentOption(
                                    value: .health,
                                    title: L("体检"),
                                    badgeCount: lintTotalCount > 0 ? lintTotalCount : nil,
                                    badgeIsWarning: true
                                ),
                            ]
                        )

                        Button {
                            Task { await memoryController.reindex(forceFull: false) }
                        } label: {
                            HStack(spacing: 5) {
                                if memoryController.isIndexing {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                Text(L("刷新索引"))
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .regular))
                        .disabled(memoryController.isIndexing)
                    }
                }

                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                if ui.mode == .health {
                    healthView
                } else {
                    browseView
                }
            }
            .background(PrismColors.surfaceBase)
            .onAppear {
                let hasQuery = !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                memoryController.selectedLayer = (hasQuery || ui.smartFilter != nil) ? "all" : ui.activeLayer
                Task {
                    await memoryController.runSearch()
                    if memoryController.lintReport == nil {
                        await memoryController.runLint()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.focusSearchNotification)) { _ in
                ui.mode = .browse
                searchFocused = true
            }
            .onChange(of: memoryController.searchQuery) {
                if !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ui.scrollTargetPath = nil
                }
                ui.searchDebounceTask?.cancel()
                ui.searchDebounceTask = Task {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard !Task.isCancelled else { return }
                    let hasQuery = !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    memoryController.selectedLayer = (hasQuery || ui.smartFilter != nil) ? "all" : ui.activeLayer
                    await memoryController.runSearch()
                }
            }
            .onChange(of: memoryController.isRunningAgent) { _, running in
                if !running && !memoryController.lastRunSucceeded && memoryController.lastAgentTask?.isHealthFixTask == true {
                    ui.fixLogExpanded = true
                }
            }
            .onDisappear {
                ui.searchDebounceTask?.cancel()
                ui.searchDebounceTask = nil
            }
        }
    }

    // MARK: - Browse Split View

    private var browseView: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                listHeader
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                noteList
            }
            .frame(width: 350)
            .background(PrismColors.surfaceCard)
            .overlay(alignment: .trailing) {
                Rectangle().fill(PrismColors.borderSubtle).frame(width: 0.5)
            }

            readerPane
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .background(PrismColors.surfaceBase)
        }
    }

    private var listHeader: some View {
        let layerCounts = memoryController.status?.countsByLayer ?? [:]
        return VStack(alignment: .leading, spacing: 8) {
            PrismSearchField(
                text: $memoryController.searchQuery,
                placeholder: L("搜索知识库（中英文）"),
                isLoading: memoryController.isIndexing || memoryController.isSearchingNotes,
                shortcutHint: "⌘F",
                onSubmit: {
                    ui.scrollTargetPath = nil
                    ui.searchDebounceTask?.cancel()
                    Task {
                        let hasQuery = !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        memoryController.selectedLayer = hasQuery ? "all" : ui.activeLayer
                        await memoryController.runSearch()
                    }
                },
                onClear: {
                    ui.scrollTargetPath = nil
                    ui.searchDebounceTask?.cancel()
                    memoryController.selectedLayer = ui.smartFilter != nil ? "all" : ui.activeLayer
                    Task { await memoryController.runSearch() }
                },
                focus: $searchFocused
            )

            ScrollViewReader { chipProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(layerOptions, id: \.id) { opt in
                            let selected = ui.smartFilter == nil && ui.activeLayer == opt.id
                            AIHubChipButton(
                                title: opt.label,
                                symbol: opt.symbol,
                                count: layerCounts[opt.id],
                                isSelected: selected
                            ) {
                                ui.scrollTargetPath = nil
                                ui.activeLayer = opt.id
                                ui.activeFolder = nil
                                ui.smartFilter = nil
                                memoryController.searchQuery = ""
                                memoryController.selectedLayer = opt.id
                                Task { await memoryController.runSearch() }
                            }
                            .id(opt.id)
                        }
                    }
                }
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        chipProxy.scrollTo(ui.activeLayer, anchor: .center)
                    }
                }
                .onChange(of: ui.activeLayer) { _, newLayer in
                    withAnimation(.easeInOut(duration: 0.18)) {
                        chipProxy.scrollTo(newLayer, anchor: .center)
                    }
                }
            }

            HStack(spacing: 5) {
                if ui.smartFilter == nil && ui.activeLayer == "wiki" && !wikiSubfolders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(wikiSubfolders, id: \.name) { folder in
                                AIHubSubChipButton(
                                    title: folder.name,
                                    count: folder.count,
                                    isSelected: ui.activeFolder == folder.name
                                ) {
                                    ui.scrollTargetPath = nil
                                    ui.activeFolder = (ui.activeFolder == folder.name) ? nil : folder.name
                                }
                            }
                        }
                    }
                } else {
                    Spacer(minLength: 0)
                }

                Button {
                    memoryController.multiHopEnabled.toggle()
                    ui.scrollTargetPath = nil
                    ui.searchDebounceTask?.cancel()
                    if !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await memoryController.runSearch() }
                    }
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 4) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L("多跳关联"))
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(
                            memoryController.multiHopEnabled
                                ? PrismColors.onActionPrimary
                                : (hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                        )
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    memoryController.multiHopEnabled
                                        ? PrismColors.actionPrimary
                                        : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                                )
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                }
                .buttonStyle(.plain)
                .help(L("启用两跳双链与实体桥接检索"))
                .fixedSize()

                Menu {
                    Button {
                        ui.scrollTargetPath = nil
                        ui.smartFilter = nil
                        memoryController.selectedLayer = ui.activeLayer
                        Task { await memoryController.runSearch() }
                    } label: {
                        HStack {
                            Text(L("不筛选"))
                            if ui.smartFilter == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(AIHubKnowledgeSmartFilter.allCases) { filter in
                        Button {
                            ui.scrollTargetPath = nil
                            ui.smartFilter = filter
                            memoryController.searchQuery = ""
                            memoryController.selectedLayer = "all"
                            Task { await memoryController.runSearch() }
                        } label: {
                            HStack {
                                Text(filter.title)
                                if ui.smartFilter == filter { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.system(size: 10, weight: .semibold))
                            Text(ui.smartFilter?.title ?? L("筛选"))
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(
                            ui.smartFilter != nil
                                ? PrismColors.onActionPrimary
                                : (hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                        )
                        .padding(.leading, 10)
                        .padding(.trailing, 7)
                        .frame(height: 24)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    ui.smartFilter != nil
                                        ? PrismColors.actionPrimary
                                        : (hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                                )
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var noteList: some View {
        let notes = displayedNotes
        let activeLayerMeta = layerOptions.first { $0.id == ui.activeLayer }
        let countLabel: String = {
            if !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return L("全库搜索 · %ld 条匹配", notes.count)
            }
            if let smart = ui.smartFilter {
                return "\(smart.title) · \(L("%ld 条", notes.count))"
            }
            let suffix = ui.activeFolder.map { "/\($0)" } ?? ""
            let layerLabel = activeLayerMeta?.label ?? AIMemoryLayer(rawValue: ui.activeLayer)?.displayLabel ?? ui.activeLayer
            var text = "\(layerLabel)\(suffix) · \(L("%ld 个词条", notes.count))"
            if let guardText = activeLayerMeta?.guardText {
                text += " · \(guardText)"
            }
            return text
        }()

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Text(countLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 4)

                    if memoryController.multiHopEnabled
                        && !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !memoryController.lastSearchActivatedTerms.isEmpty {
                        Text(L("激活词：%@", memoryController.lastSearchActivatedTerms.joined(separator: " · ")))
                            .font(PrismTypography.monospaced(10))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 4)
                    }

                    if notes.isEmpty {
                        AIHubEmptyState(
                            symbol: "magnifyingglass",
                            title: L("未找到匹配词条"),
                            subtitle: L("支持中英文，CJK 按二元组检索")
                        )
                        .frame(minHeight: 240)
                    } else {
                        ForEach(notes) { note in
                            noteRow(note)
                                .id(note.path)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .onAppear {
                scrollToTargetIfPresent(using: proxy, notes: notes)
            }
            .onChange(of: ui.scrollRequestID) {
                scrollToTargetIfPresent(using: proxy, notes: notes)
            }
            .onChange(of: memoryController.searchRevision) {
                scrollToTargetIfPresent(using: proxy, notes: notes)
            }
            .onChange(of: notes.map(\.path)) {
                scrollToTargetIfPresent(using: proxy, notes: notes)
            }
        }
    }

    private func scrollToTargetIfPresent(using proxy: ScrollViewProxy, notes: [AIMemoryNoteRecord]) {
        guard let target = ui.scrollTargetPath else { return }
        let hasQuery = !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let listReady = hasQuery || ui.smartFilter != nil || memoryController.loadedSearchLayer == ui.activeLayer
        guard listReady && notes.contains(where: { $0.path == target }) else { return }
        ui.scrollTargetPath = nil
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }

    private func openResolvedNote(path: String) {
        ui.searchDebounceTask?.cancel()
        ui.prepareForNote(path: path)
        memoryController.searchQuery = ""
        memoryController.selectedLayer = ui.activeLayer
        memoryController.beginNoteSelection(path: path)
        Task {
            let note = await memoryController.selectNote(path: path)
            let resolvedPath = note?.path ?? path
            let resolvedLayer = note?.layer ?? ui.activeLayer
            ui.activeLayer = resolvedLayer
            memoryController.selectedLayer = resolvedLayer
            ui.scrollTargetPath = resolvedPath
            ui.scrollRequestID = UUID()
            await memoryController.runSearch()
        }
    }

    private func noteRow(_ note: AIMemoryNoteRecord) -> some View {
        let isSelected = memoryController.selectedNote?.path == note.path
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            Task { await memoryController.selectNote(path: note.path) }
        } label: {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(note.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if note.reviewed {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.statusSafeText)
                                .help(L("已审校"))
                        }
                        if note.confidence.lowercased() == "low" {
                            PrismBadgePill(
                                text: L("低置信"),
                                textColor: PrismColors.statusCheckText,
                                bgTint: .orange,
                                density: .compact
                            )
                        }
                    }

                    Text(verbatim: note.path)
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !note.snippet.isEmpty {
                        Text(note.snippet)
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(2)
                    }

                    if !memoryController.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let topChunk = note.matchedChunks?.first {
                        HStack(spacing: 4) {
                            Text(verbatim: topChunk.headingPath.isEmpty
                                 ? "L\(topChunk.startLine)-L\(topChunk.endLine)"
                                 : "\(topChunk.headingPath) · L\(topChunk.startLine)-L\(topChunk.endLine)")
                                .font(PrismTypography.monospaced(9.5))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if topChunk.hop == 2 {
                                PrismBadgePill(
                                    text: L("2跳"),
                                    textColor: PrismColors.statusInfoText,
                                    bgTint: .blue,
                                    density: .compact
                                )
                                if let via = topChunk.viaTerms, !via.isEmpty {
                                    PrismBadgePill(
                                        text: L("经由 %@", via.prefix(2).joined(separator: ", ")),
                                        textColor: PrismColors.textSecondary,
                                        bgTint: .secondary,
                                        density: .compact
                                    )
                                }
                            }
                        }
                    }

                    HStack(spacing: 5) {
                        Text(AIHubFormatter.shortDateString(fromMs: note.mtimeMs))
                        Text("·")
                        Text(L("反链 %ld", note.incomingLinkCount))
                        if !note.sources.isEmpty {
                            Text("·")
                            Image(systemName: "bubble.left")
                                .font(.system(size: 9.5))
                            Text("\(note.sources.count)")
                        }
                    }
                    .font(PrismTypography.numbers(10.5, weight: .regular))
                    .foregroundStyle(PrismColors.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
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

    @ViewBuilder
    private var readerPane: some View {
        if let note = memoryController.selectedNote {
            let layerMeta = layerOptions.first { $0.id == note.layer }
            let links = memoryController.selectedNoteLinks
            let linkedSessions = note.sources.compactMap { src in
                sessionController.sessions.first { $0.globalID == src || $0.rawSessionID == src }
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: note.path.replacingOccurrences(of: "/", with: " / "))
                            .font(PrismTypography.monospaced(11))
                            .foregroundStyle(PrismColors.textTertiary)
                            .textSelection(.enabled)

                        Text(note.title)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)

                        HStack(spacing: 6) {
                            PrismBadgePill(
                                text: layerMeta?.label ?? AIMemoryLayer(rawValue: note.layer)?.displayLabel ?? note.layer,
                                textColor: PrismColors.statusNeutralText,
                                bgTint: .secondary
                            )
                            if !note.noteType.isEmpty {
                                PrismBadgePill(
                                    text: note.noteType,
                                    textColor: PrismColors.statusNeutralText,
                                    bgTint: .secondary
                                )
                            }
                            if !note.confidence.isEmpty {
                                PrismBadgePill(
                                    text: L("置信度 %@", note.confidence),
                                    textColor: note.confidence.lowercased() == "low" ? PrismColors.statusCheckText : PrismColors.statusInfoText,
                                    bgTint: note.confidence.lowercased() == "low" ? .orange : .blue
                                )
                            }
                            if note.reviewed {
                                PrismBadgePill(
                                    text: L("已审校 · 仅追加"),
                                    symbol: "checkmark.circle",
                                    textColor: PrismColors.statusSafeText,
                                    bgTint: .green
                                )
                            }
                            if let guardText = layerMeta?.guardText {
                                PrismBadgePill(
                                    text: guardText,
                                    symbol: "lock",
                                    textColor: PrismColors.statusCheckText,
                                    bgTint: .orange
                                )
                            }

                            Text(L("%ld 行 · %@ 更新", note.lineCount, AIHubFormatter.shortDateString(fromMs: note.mtimeMs)))
                                .font(PrismTypography.numbers(11.5, weight: .regular))
                                .foregroundStyle(PrismColors.textTertiary)

                            Spacer(minLength: 8)

                            if memoryController.isLoadingNote {
                                ProgressView()
                                    .controlSize(.mini)
                            }

                            Button {
                                let url = URL(fileURLWithPath: memoryConfig.vaultPath).appendingPathComponent(note.path)
                                _ = AIHubFormatter.openFile(url.path)
                            } label: {
                                Label(L("打开"), systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(.prism(.secondary, size: .small))

                            Button {
                                let url = URL(fileURLWithPath: memoryConfig.vaultPath).appendingPathComponent(note.path)
                                _ = AIHubFormatter.revealInFinder(url.path)
                            } label: {
                                Image(systemName: "folder")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.prism(.quiet, size: .small, width: .square))
                            .help(L("在访达显示"))
                            .accessibilityLabel(L("在访达显示"))
                        }
                    }

                    if let links, (!links.outgoing.isEmpty || !links.incoming.isEmpty || !links.broken.isEmpty || !note.sources.isEmpty) {
                        AIHubCard {
                            VStack(alignment: .leading, spacing: 8) {
                                linkRow(
                                    label: L("出链 %ld", links.outgoing.count),
                                    sourcePath: note.path,
                                    items: links.outgoing + links.broken.filter { b in
                                        !links.outgoing.contains { $0.rawTarget == b.rawTarget }
                                    }
                                )
                                linkRow(label: L("反链 %ld", links.incoming.count), sourcePath: note.path, items: links.incoming)

                                if !note.sources.isEmpty {
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(L("来源会话"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(PrismColors.textTertiary)
                                            .frame(width: 60, alignment: .leading)
                                            .padding(.top, 3)

                                        FlowChipWrap {
                                            ForEach(note.sources, id: \.self) { src in
                                                if let session = linkedSessions.first(where: { $0.globalID == src || $0.rawSessionID == src }) {
                                                    AIHubLinkChip(title: session.title.isEmpty ? src : session.title, tool: session.tool) {
                                                        onOpenSession(session.globalID)
                                                    }
                                                } else {
                                                    AIHubLinkChip(title: src, tool: nil) {
                                                        onOpenSession(src)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                    }

                    AIHubCard {
                        AISessionMarkdownView(
                            markdown: note.body ?? "",
                            onCopyCode: { code in
                                AIHubFormatter.copy(code)
                                memoryController.showToast(L("已复制代码"), symbol: "doc.on.doc")
                            }
                        )
                        .padding(20)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        } else if memoryController.isLoadingNote {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L("正在加载词条…"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            AIHubEmptyState(
                symbol: "doc.text",
                title: L("选择左侧词条"),
                subtitle: L("查看正文、双向链接与来源会话")
            )
        }
    }

    @ViewBuilder
    private func linkRow(label: String, sourcePath: String, items: [AIMemoryLinkInfo]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(PrismColors.textTertiary)
                .frame(width: 60, alignment: .leading)
                .padding(.top, 3)

            if items.isEmpty {
                Text(L("无"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.top, 2)
            } else {
                FlowChipWrap {
                    ForEach(items) { link in
                        let display = link.alias ?? URL(fileURLWithPath: link.target).deletingPathExtension().lastPathComponent
                        AIHubLinkChip(title: display, isBroken: !link.exists) {
                            if let resolved = link.resolvedPath, link.exists {
                                openResolvedNote(path: resolved)
                            } else if !link.exists && !memoryController.isRunningAgent {
                                let issue = AIMemoryLintIssue(
                                    id: "broken_link|\(sourcePath)|\(link.rawTarget)",
                                    category: AIMemoryLintFixCategory.brokenLink.rawValue,
                                    severity: "error",
                                    path: sourcePath,
                                    message: L("失效链接：%@", link.target),
                                    detail: link.rawTarget
                                )
                                ui.mode = .health
                                Task { await memoryController.runAgentFixBrokenLinks(issues: [issue]) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Health / Lint View

    private func matchingLintIssue(
        in lint: AIMemoryLintReport,
        category: AIMemoryLintFixCategory,
        path: String,
        severity: String,
        fallbackMessage: String,
        fallbackDetail: String = ""
    ) -> AIMemoryLintIssue {
        if let exact = lint.issues.first(where: { $0.category == category.rawValue && $0.path == path }) {
            return exact
        }
        return AIMemoryLintIssue(
            id: "\(category.rawValue)|\(path)",
            category: category.rawValue,
            severity: severity,
            path: path,
            message: fallbackMessage,
            detail: fallbackDetail
        )
    }

    private var healthView: some View {
        let lint = memoryController.lintReport
        let errorCount = (lint?.brokenLinks.count ?? 0) + ((lint?.hotLineCount ?? 0) > (lint?.hotMaxLines ?? 50) ? 1 : 0)
        let warnCount = (lint?.unprocessedRaw.count ?? 0) + (lint?.orphanNotes.count ?? 0) + (lint?.unindexedWiki.count ?? 0) + (lint?.missingFrontmatter.count ?? 0)
        let reviewCount = lint?.lowConfidence.count ?? 0
        let isFixTaskActive = memoryController.activeAgentTask?.isHealthFixTask == true
        let isFixTaskLast = memoryController.lastAgentTask?.isHealthFixTask == true
        let showRunningFixCard = memoryController.isRunningAgent && isFixTaskActive
        let showFinishedFixCard = !memoryController.isRunningAgent && isFixTaskLast && !memoryController.runnerLog.isEmpty

        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                AIHubCard {
                    HStack(spacing: 10) {
                        healthStatBox(value: errorCount, label: L("错误"), fill: errorCount > 0 ? PrismColors.statusDangerFill : PrismColors.fillSecondary, fg: errorCount > 0 ? PrismColors.statusDangerText : PrismColors.textPrimary)
                        healthStatBox(value: warnCount, label: L("提醒"), fill: warnCount > 0 ? PrismColors.statusCheckFill : PrismColors.fillSecondary, fg: warnCount > 0 ? PrismColors.statusCheckText : PrismColors.textPrimary)
                        healthStatBox(value: reviewCount, label: L("待复核"), fill: reviewCount > 0 ? PrismColors.statusInfoFill : PrismColors.fillSecondary, fg: reviewCount > 0 ? PrismColors.statusInfoText : PrismColors.textPrimary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("上次体检 %@", (lint?.checkedAtMs ?? 0) > 0 ? AIHubFormatter.clockString(fromMs: lint?.checkedAtMs ?? 0) : "—"))
                                .font(.system(size: 12))
                                .foregroundStyle(PrismColors.textPrimary)
                            Text("\(L("确定性规则 · 0 Token · prism-memory lint")) · \(memoryConfig.runnerDisplayLabel)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                        }
                        .padding(.leading, 6)

                        Spacer()

                        Button {
                            Task { await memoryController.runLint() }
                        } label: {
                            if memoryController.isLinting {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                                    Text(L("体检中…"))
                                }
                            } else {
                                Text(L("重新体检"))
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        .disabled(memoryController.isLinting || memoryController.isRunningAgent)

                        if lintTotalCount > 0 {
                            Button {
                                Task { await memoryController.runAgentFixAllHealthIssues() }
                            } label: {
                                if memoryController.isRunningAgent && memoryController.activeAgentTask == .fixLintIssues {
                                    HStack(spacing: 5) {
                                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                                        Text(L("处理中…"))
                                    }
                                } else {
                                    Label(L("AI 一键处理"), systemImage: "sparkles")
                                }
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                            .disabled(memoryController.isRunningAgent)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }

                if showRunningFixCard {
                    inlineFixStatusCard(isRunning: true)
                } else if showFinishedFixCard {
                    inlineFixStatusCard(isRunning: false)
                }

                AIHubCard {
                    if let lint {
                        lintGroup(
                            key: "broken_link",
                            title: L("失效双向链接"),
                            severity: .danger,
                            items: lint.brokenLinks.map { ($0.path, $0.message) },
                            headerActionTitle: lint.brokenLinks.isEmpty ? nil : L("AI 一键修复"),
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.brokenLinks.isEmpty ? nil : {
                                Task { await memoryController.runAgentFixBrokenLinks() }
                            },
                            rowActionTitle: lint.brokenLinks.isEmpty ? nil : L("AI 修复"),
                            rowActionDisabled: memoryController.isRunningAgent,
                            onRowAction: lint.brokenLinks.isEmpty ? nil : { idx in
                                guard lint.brokenLinks.indices.contains(idx) else { return }
                                let issue = lint.brokenLinks[idx]
                                Task { await memoryController.runAgentFixBrokenLinks(issues: [issue]) }
                            }
                        )
                        divider()
                        lintGroup(
                            key: "hot_over_limit",
                            title: L("hot.md 行数规范"),
                            severity: lint.hotLineCount > lint.hotMaxLines ? .danger : .safe,
                            trailingMeta: "\(lint.hotLineCount) / \(lint.hotMaxLines) \(L("行"))",
                            items: lint.hotLineCount > lint.hotMaxLines ? [("20-Memory/hot.md", L("超出上限 %ld 行", lint.hotLineCount - lint.hotMaxLines))] : [],
                            headerActionTitle: lint.hotLineCount > lint.hotMaxLines ? L("AI 一键精简") : nil,
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.hotLineCount > lint.hotMaxLines ? {
                                Task { await memoryController.runAgentFixGuardrails() }
                            } : nil
                        )
                        divider()
                        lintGroup(
                            key: "unprocessed_raw",
                            title: L("未摄入 00-Raw/"),
                            severity: .check,
                            items: lint.unprocessedRaw.map { ($0, L("待整理")) },
                            headerActionTitle: lint.unprocessedRaw.isEmpty ? nil : L("AI 一键摄入"),
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.unprocessedRaw.isEmpty ? nil : {
                                Task { await memoryController.runAgentFixLintIssues(category: .unprocessedRaw) }
                            },
                            rowActionTitle: lint.unprocessedRaw.isEmpty ? nil : L("AI 摄入"),
                            rowActionDisabled: memoryController.isRunningAgent,
                            onRowAction: lint.unprocessedRaw.isEmpty ? nil : { idx in
                                guard lint.unprocessedRaw.indices.contains(idx) else { return }
                                let path = lint.unprocessedRaw[idx]
                                let issue = matchingLintIssue(
                                    in: lint,
                                    category: .unprocessedRaw,
                                    path: path,
                                    severity: "warning",
                                    fallbackMessage: L("待整理")
                                )
                                Task { await memoryController.runAgentFixLintIssues(category: .unprocessedRaw, issues: [issue]) }
                            }
                        )
                        divider()
                        lintGroup(
                            key: "unindexed_wiki",
                            title: L("未收录到 index.md"),
                            severity: .check,
                            items: lint.unindexedWiki.map { ($0, L("缺少索引链接")) },
                            headerActionTitle: lint.unindexedWiki.isEmpty ? nil : L("AI 一键收录"),
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.unindexedWiki.isEmpty ? nil : {
                                Task { await memoryController.runAgentFixLintIssues(category: .unindexedWiki) }
                            },
                            rowActionTitle: lint.unindexedWiki.isEmpty ? nil : L("AI 收录"),
                            rowActionDisabled: memoryController.isRunningAgent,
                            onRowAction: lint.unindexedWiki.isEmpty ? nil : { idx in
                                guard lint.unindexedWiki.indices.contains(idx) else { return }
                                let path = lint.unindexedWiki[idx]
                                let issue = matchingLintIssue(
                                    in: lint,
                                    category: .unindexedWiki,
                                    path: path,
                                    severity: "warning",
                                    fallbackMessage: L("缺少索引链接")
                                )
                                Task { await memoryController.runAgentFixLintIssues(category: .unindexedWiki, issues: [issue]) }
                            }
                        )
                        divider()
                        lintGroup(
                            key: "orphan_notes",
                            title: L("孤立 Wiki 词条"),
                            severity: .check,
                            items: lint.orphanNotes.map { ($0, L("无反向链接")) },
                            headerActionTitle: lint.orphanNotes.isEmpty ? nil : L("AI 一键补链"),
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.orphanNotes.isEmpty ? nil : {
                                Task { await memoryController.runAgentFixLintIssues(category: .orphanNote) }
                            },
                            rowActionTitle: lint.orphanNotes.isEmpty ? nil : L("AI 补链"),
                            rowActionDisabled: memoryController.isRunningAgent,
                            onRowAction: lint.orphanNotes.isEmpty ? nil : { idx in
                                guard lint.orphanNotes.indices.contains(idx) else { return }
                                let path = lint.orphanNotes[idx]
                                let issue = matchingLintIssue(
                                    in: lint,
                                    category: .orphanNote,
                                    path: path,
                                    severity: "warning",
                                    fallbackMessage: L("无反向链接")
                                )
                                Task { await memoryController.runAgentFixLintIssues(category: .orphanNote, issues: [issue]) }
                            }
                        )
                        divider()
                        lintGroup(
                            key: "missing_fm",
                            title: L("Frontmatter 不完整"),
                            severity: .check,
                            items: lint.missingFrontmatter.map { ($0.path, $0.detail) },
                            headerActionTitle: lint.missingFrontmatter.isEmpty ? nil : L("AI 一键补全"),
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.missingFrontmatter.isEmpty ? nil : {
                                Task { await memoryController.runAgentFixLintIssues(category: .missingFrontmatter) }
                            },
                            rowActionTitle: lint.missingFrontmatter.isEmpty ? nil : L("AI 补全"),
                            rowActionDisabled: memoryController.isRunningAgent,
                            onRowAction: lint.missingFrontmatter.isEmpty ? nil : { idx in
                                guard lint.missingFrontmatter.indices.contains(idx) else { return }
                                let issue = lint.missingFrontmatter[idx]
                                Task { await memoryController.runAgentFixLintIssues(category: .missingFrontmatter, issues: [issue]) }
                            }
                        )
                        divider()
                        lintGroup(
                            key: "low_confidence",
                            title: L("低置信度待复核"),
                            severity: .info,
                            items: lint.lowConfidence.map { ($0, "confidence: low") },
                            headerActionTitle: lint.lowConfidence.isEmpty ? nil : L("AI 一键复核"),
                            headerActionDisabled: memoryController.isRunningAgent,
                            onHeaderAction: lint.lowConfidence.isEmpty ? nil : {
                                Task { await memoryController.runAgentFixLintIssues(category: .lowConfidence) }
                            },
                            rowActionTitle: lint.lowConfidence.isEmpty ? nil : L("AI 复核"),
                            rowActionDisabled: memoryController.isRunningAgent,
                            onRowAction: lint.lowConfidence.isEmpty ? nil : { idx in
                                guard lint.lowConfidence.indices.contains(idx) else { return }
                                let path = lint.lowConfidence[idx]
                                let issue = matchingLintIssue(
                                    in: lint,
                                    category: .lowConfidence,
                                    path: path,
                                    severity: "info",
                                    fallbackMessage: "confidence: low"
                                )
                                Task { await memoryController.runAgentFixLintIssues(category: .lowConfidence, issues: [issue]) }
                            }
                        )
                    } else {
                        Text(L("尚未生成体检结果"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textTertiary)
                            .padding(PrismSpacing.medium)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func inlineFixStatusCard(isRunning: Bool) -> some View {
        let taskKind = isRunning ? memoryController.activeAgentTask : memoryController.lastAgentTask
        let exitCode = memoryController.lastRunnerExitCode ?? 0
        let succeeded = memoryController.lastRunSucceeded
        let hasChanges = memoryController.diffReport?.changedFiles.isEmpty == false

        return AIHubCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if isRunning {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                        Text(L("AI 正在修复…"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                        if let taskKind {
                            PrismBadgePill(
                                text: taskKind.badgeTitle,
                                textColor: PrismColors.statusInfoText,
                                bgTint: .blue,
                                density: .compact
                            )
                        }
                        Text(memoryConfig.runnerDisplayLabel)
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                        Spacer()
                        Button {
                            memoryController.cancelAgentRun()
                        } label: {
                            Label(L("停止"), systemImage: "stop.fill")
                                .foregroundStyle(PrismColors.statusDangerText)
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    } else {
                        Button {
                            ui.fixLogExpanded.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: ui.fixLogExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(PrismColors.textTertiary)
                                if let taskKind {
                                    PrismBadgePill(
                                        text: taskKind.badgeTitle,
                                        textColor: PrismColors.statusNeutralText,
                                        bgTint: .secondary,
                                        density: .compact
                                    )
                                }
                                PrismBadgePill(
                                    text: succeeded ? L("完成") : (exitCode != 0 ? L("失败 · exit %ld", exitCode) : L("未完成")),
                                    textColor: succeeded ? PrismColors.statusSafeText : PrismColors.statusDangerText,
                                    bgTint: succeeded ? .green : .red,
                                    density: .compact
                                )
                                Text(memoryConfig.runnerDisplayLabel)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        if hasChanges, let onGoToDistill {
                            Button {
                                onGoToDistill()
                            } label: {
                                Label(L("去审阅并提交"), systemImage: "arrow.right.circle")
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                        }
                    }
                }

                if isRunning || ui.fixLogExpanded {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            Image(systemName: "terminal")
                                .font(.system(size: 10.5))
                            Text(verbatim: memoryConfig.commandPreview(vaultDisplay: AIHubFormatter.abbreviatePath(memoryConfig.vaultPath)))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                        }
                        .font(PrismTypography.monospaced(11))
                        .foregroundStyle(Color(nsColor: NSColor.hex(0x8F8B85)))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: NSColor.hex(0x1C1B1A)))

                        Rectangle().fill(Color(nsColor: NSColor.hex(0x2E2D2B))).frame(height: 0.5)

                        ScrollView(.vertical, showsIndicators: true) {
                            Text(
                                memoryController.runnerLog.isEmpty
                                    ? L("正在启动修复 Agent…")
                                    : memoryController.runnerLog
                            )
                                .font(PrismTypography.monospaced(11.5))
                                .foregroundStyle(Color(nsColor: NSColor.hex(0xD9D6D0)))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                        }
                        .frame(maxHeight: 200)
                        .background(Color(nsColor: NSColor.hex(0x171615)))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(nsColor: NSColor.hex(0x2E2D2B)), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private enum LintSeverity {
        case danger, check, info, safe

        var textColor: Color {
            switch self {
            case .danger: PrismColors.statusDangerText
            case .check: PrismColors.statusCheckText
            case .info: PrismColors.statusInfoText
            case .safe: PrismColors.statusSafeText
            }
        }

        var bgTint: Color {
            switch self {
            case .danger: .red
            case .check: .orange
            case .info: .blue
            case .safe: .green
            }
        }
    }

    private func healthStatBox(value: Int, label: String, fill: Color, fg: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("\(value)")
                .font(PrismTypography.numbers(20, weight: .semibold))
                .foregroundStyle(fg)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(PrismColors.textSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
    }

    private func divider() -> some View {
        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
    }

    private func lintGroup(
        key: String,
        title: String,
        severity: LintSeverity,
        trailingMeta: String? = nil,
        items: [(path: String, message: String)],
        headerActionTitle: String? = nil,
        headerActionDisabled: Bool = false,
        onHeaderAction: (() -> Void)? = nil,
        rowActionTitle: String? = nil,
        rowActionDisabled: Bool = false,
        onRowAction: ((Int) -> Void)? = nil
    ) -> some View {
        let isOpen = ui.expandedLintGroups.contains(key) && !items.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HoverReader { hovering in
                HStack(spacing: 10) {
                    Button {
                        guard !items.isEmpty else { return }
                        if ui.expandedLintGroups.contains(key) {
                            ui.expandedLintGroups.remove(key)
                        } else {
                            ui.expandedLintGroups.insert(key)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: items.isEmpty ? "checkmark.circle" : (isOpen ? "chevron.down" : "chevron.right"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(items.isEmpty ? PrismColors.statusSafeText : PrismColors.textTertiary)
                                .frame(width: 16)

                            Text(title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)

                            if let trailingMeta {
                                Text(trailingMeta)
                                    .font(PrismTypography.numbers(11.5, weight: .regular))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }

                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if let headerActionTitle, let onHeaderAction {
                        Button(action: onHeaderAction) {
                            Label(headerActionTitle, systemImage: "sparkles")
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        .disabled(headerActionDisabled)
                    }

                    PrismBadgePill(
                        text: items.isEmpty ? L("通过") : "\(items.count)",
                        textColor: items.isEmpty ? PrismColors.statusSafeText : severity.textColor,
                        bgTint: items.isEmpty ? .green : severity.bgTint,
                        monospacedDigits: !items.isEmpty
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(hovering && !items.isEmpty ? PrismColors.surfaceCardHover : Color.clear)
            }

            if isOpen {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.prefix(40).enumerated()), id: \.offset) { idx, item in
                        HStack(spacing: 10) {
                            Text(verbatim: item.path)
                                .font(PrismTypography.monospaced(11.5))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(item.message)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                            Spacer()
                            if let rowActionTitle, let onRowAction {
                                Button(action: { onRowAction(idx) }) {
                                    Label(rowActionTitle, systemImage: "sparkles")
                                }
                                .buttonStyle(.prism(.quiet, size: .small))
                                .disabled(rowActionDisabled)
                            }
                            AIHubCardLinkButton(title: L("打开")) {
                                openResolvedNote(path: item.path)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                }
                .padding(.leading, 36)
                .padding(.trailing, 16)
                .padding(.bottom, 10)
            }
        }
    }
}

// MARK: - Lightweight Wrapping Flow Layout (macOS 14+)

struct FlowChipWrap: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    init(spacing: CGFloat = 5) {
        self.horizontalSpacing = spacing
        self.verticalSpacing = spacing
    }

    init(horizontalSpacing: CGFloat = 5, verticalSpacing: CGFloat = 5) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width
        let maxWidth = proposedWidth ?? .greatestFiniteMagnitude
        let subProposal = ProposedViewSize(width: proposedWidth, height: nil)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxLineWidth: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let itemWidth = proposedWidth.map { min(raw.width, $0) } ?? raw.width
            if currentX > 0 && currentX + itemWidth > maxWidth + 0.5 {
                maxLineWidth = max(maxLineWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            currentX += itemWidth + horizontalSpacing
            lineHeight = max(lineHeight, raw.height)
        }
        maxLineWidth = max(maxLineWidth, max(0, currentX - horizontalSpacing))
        let finalWidth = proposedWidth.map { min(maxLineWidth, $0) } ?? maxLineWidth
        return CGSize(width: finalWidth, height: subviews.isEmpty ? 0 : currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = max(0, bounds.width)
        let subProposal = ProposedViewSize(width: maxWidth, height: nil)
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let placedSize = CGSize(width: min(raw.width, maxWidth), height: raw.height)
            if currentX > bounds.minX && currentX + placedSize.width > bounds.maxX + 0.5 {
                currentX = bounds.minX
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(placedSize))
            currentX += placedSize.width + horizontalSpacing
            lineHeight = max(lineHeight, placedSize.height)
        }
    }
}
