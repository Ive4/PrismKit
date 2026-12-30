// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class AIMemoryContextUIState: ObservableObject {
    @Published var selectedProject: String = ""
    @Published var maxChars: Int = 6000
    @Published var response: AIMemoryContextResponse? = nil
    @Published var isLoading: Bool = false
}

struct AIMemoryContextView: View {
    @ObservedObject var memoryController: AIMemoryController
    @ObservedObject var sessionController: AISessionController
    @Binding var memoryConfig: AIMemoryConfig
    @ObservedObject var ui: AIMemoryContextUIState
    let onOpenNote: (String) -> Void

    private static let chartPalette: [Color] = [
        PrismColors.Chart.blue,
        PrismColors.Chart.sky,
        PrismColors.Chart.amber,
        PrismColors.Chart.green,
        PrismColors.Chart.purple,
    ]

    private var sections: [AIMemoryContextSection] {
        memoryController.contextPreview?.sections ?? ui.response?.sections ?? []
    }

    private var totalChars: Int {
        sections.reduce(0) { $0 + $1.charCount }
    }

    private var projectOptions: [String] {
        var set = Set(sessionController.availableProjects)
        if !ui.selectedProject.isEmpty {
            set.insert(ui.selectedProject)
        }
        return set.sorted()
    }

    var body: some View {
        if memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            AIMemoryOnboardingView(
                pageTitle: L("上下文"),
                controller: memoryController,
                config: $memoryConfig
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                AIHubPageHeader(
                    title: L("上下文"),
                    subtitle: L("Agent 调用 prism-memory context 时读到的 L0 记忆 · 也是 ai-memory-wiki Skill 的第一步")
                ) {
                    HStack(spacing: PrismSpacing.xSmall) {
                        Menu {
                            Button {
                                ui.selectedProject = ""
                                reloadContext()
                            } label: {
                                HStack {
                                    Text(L("不指定项目"))
                                    if ui.selectedProject.isEmpty { Image(systemName: "checkmark") }
                                }
                            }
                            if !projectOptions.isEmpty {
                                Divider()
                                ForEach(projectOptions, id: \.self) { proj in
                                    Button {
                                        ui.selectedProject = proj
                                        reloadContext()
                                    } label: {
                                        HStack {
                                            Text(proj)
                                            if ui.selectedProject == proj { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            }
                        } label: {
                            HoverReader { hovering in
                                HStack(spacing: 5) {
                                    if ui.isLoading {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                    } else {
                                        Image(systemName: "folder")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    Text(ui.selectedProject.isEmpty ? L("项目：全部") : L("项目：%@", ui.selectedProject))
                                        .font(.system(size: 12, weight: .medium))
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Capsule(style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                        .allowsHitTesting(false)
                                )
                                .contentShape(Capsule(style: .continuous))
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()

                        Button {
                            let md = memoryController.contextPreview?.markdown ?? ui.response?.markdown ?? ""
                            AIHubFormatter.copy(md)
                            memoryController.showToast(L("已复制上下文 Markdown · %ld 字符", md.count), symbol: "doc.on.doc")
                        } label: {
                            Label(L("复制 Markdown"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.prism(.secondary, size: .regular))
                        .disabled((memoryController.contextPreview?.markdown ?? ui.response?.markdown ?? "").isEmpty)
                    }
                }

                GeometryReader { geo in
                    let stacked = geo.size.width < 816
                    ScrollView(.vertical, showsIndicators: true) {
                        Group {
                            if stacked {
                                VStack(alignment: .leading, spacing: 14) {
                                    leftColumn
                                    previewCard
                                }
                            } else {
                                HStack(alignment: .top, spacing: 14) {
                                    leftColumn
                                        .frame(width: min(440, max(330, (geo.size.width - 56) * 0.30)))
                                    previewCard
                                        .frame(maxWidth: .infinity)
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
            .onAppear {
                if ui.selectedProject.isEmpty, let first = sessionController.availableProjects.first {
                    ui.selectedProject = first
                }
                reloadContext()
            }
        }
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            budgetCard
            hotMeterCard
            consumersCard
        }
    }

    private var budgetCard: some View {
        let budget = max(1, ui.maxChars)
        return AIHubCard {
            AIHubCardHeader(title: L("字符预算"), subtitle: "--max-chars \(ui.maxChars)")

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: totalChars.formatted())
                        .font(PrismTypography.numbers(26, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("/ %@ 字符", ui.maxChars.formatted()))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textTertiary)
                }

                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(sections.enumerated()), id: \.element.id) { idx, sec in
                            let ratio = min(1.0, CGFloat(sec.charCount) / CGFloat(budget))
                            Rectangle()
                                .fill(Self.chartPalette[idx % Self.chartPalette.count])
                                .frame(width: max(sec.charCount == 0 ? 0 : 3, geo.size.width * ratio))
                        }
                        Spacer(minLength: 0)
                    }
                }
                .frame(height: 10)
                .background(Capsule(style: .continuous).fill(PrismColors.Chart.track))
                .clipShape(Capsule(style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            if sections.isEmpty {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                Text(ui.isLoading ? L("正在组装 L0 上下文…") : L("暂无可组装的上下文分节"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(sections.enumerated()), id: \.element.id) { idx, sec in
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Self.chartPalette[idx % Self.chartPalette.count])
                            .frame(width: 9, height: 9)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(sec.title)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                if sec.truncated {
                                    PrismBadgePill(
                                        text: L("已截断"),
                                        textColor: PrismColors.statusCheckText,
                                        bgTint: .orange,
                                        density: .compact
                                    )
                                }
                            }
                            Text(verbatim: sec.path)
                                .font(PrismTypography.monospaced(10.5))
                                .foregroundStyle(PrismColors.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        Text(verbatim: sec.charCount.formatted())
                            .font(PrismTypography.numbers(11.5, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var hotMeterCard: some View {
        let hotLines = ui.response?.hotLineCount ?? memoryController.status?.hotLineCount ?? 0
        let maxLines = ui.response?.hotMaxLines ?? memoryConfig.hotMaxLines
        let ratio = min(1.0, Double(hotLines) / Double(max(1, maxLines)))
        let over = hotLines > maxLines
        return AIHubCard {
            AIHubCardHeader(title: "hot.md") {
                HStack(spacing: 8) {
                    if over {
                        Button {
                            Task { await memoryController.runAgentFixGuardrails() }
                        } label: {
                            if memoryController.isRunningAgent && memoryController.activeAgentTask == .fixGuardrails {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                                    Text(L("精简中…"))
                                }
                            } else {
                                Label(L("AI 一键精简"), systemImage: "sparkles")
                            }
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                        .disabled(memoryController.isRunningAgent || memoryController.isCommitting || memoryController.isDiscardingChanges)
                    }
                    AIHubCardLinkButton(title: L("打开 ›")) {
                        onOpenNote("20-Memory/hot.md")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("%ld / %ld 行", hotLines, maxLines))
                        .font(PrismTypography.numbers(12, weight: .medium))
                        .foregroundStyle(over ? PrismColors.statusDangerText : PrismColors.textPrimary)
                    Spacer()
                    Text(L("上限可在设置中调整"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textTertiary)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(PrismColors.Chart.track)
                        Capsule(style: .continuous)
                            .fill(over ? PrismColors.statusDangerText : PrismColors.textPrimary)
                            .frame(width: max(0, geo.size.width * ratio))
                    }
                }
                .frame(height: 6)

                Text(L("已完成的事项应移出到 Wiki 或 decisions.md；整理时 Agent 会自动精简，超出上限则红线校验失败。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var consumersCard: some View {
        AIHubCard {
            AIHubCardHeader(title: L("读取方"))
            let activeWiki = memoryController.wikiSkillStatus.activeSkill
            HStack(spacing: 10) {
                AIHubOSIconBox(symbol: "sparkles", size: .small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: activeWiki?.name ?? L("Wiki 整理 Skill（项目级）"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(verbatim: activeWiki?.relativePath ?? L("未同步 · 整理时回退至 Vault AGENTS.md"))
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                PrismBadgePill(
                    text: activeWiki != nil ? (activeWiki?.isCustom == true ? L("自定义") : L("已同步")) : L("未同步"),
                    textColor: activeWiki != nil ? PrismColors.statusSafeText : PrismColors.statusCheckText,
                    bgTint: activeWiki != nil ? .green : .orange,
                    density: .compact
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: 10) {
                AIHubOSIconBox(symbol: "terminal", size: .small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "prism-memory context")
                        .font(PrismTypography.monospaced(11.5))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(verbatim: "~/.local/bin/prism-memory")
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                PrismBadgePill(
                    text: memoryController.cliInstalled ? L("已安装") : L("未安装"),
                    textColor: memoryController.cliInstalled ? PrismColors.statusSafeText : PrismColors.statusCheckText,
                    bgTint: memoryController.cliInstalled ? .green : .orange,
                    density: .compact
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
    }

    private var previewCard: some View {
        AIHubCard {
            AIHubCardHeader(title: L("Agent 将读到"), subtitle: L("按顺序拼接 · Markdown")) {
                if ui.isLoading && !sections.isEmpty {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            if sections.isEmpty {
                AIHubEmptyState(
                    symbol: "square.3.layers.3d",
                    title: ui.isLoading ? L("正在加载预览…") : L("暂无上下文内容"),
                    subtitle: L("确认 Vault 已连接并刷新索引后重试")
                )
                .frame(minHeight: 320)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { idx, sec in
                        if idx > 0 {
                            Rectangle()
                                .fill(PrismColors.borderSubtle)
                                .frame(height: 0.5)
                                .padding(.horizontal, 20)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 7) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Self.chartPalette[idx % Self.chartPalette.count])
                                    .frame(width: 9, height: 9)
                                Text(sec.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(PrismColors.textTertiary)
                                Spacer()
                                Text(verbatim: sec.path)
                                    .font(PrismTypography.monospaced(10))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }

                            AISessionMarkdownView(
                                markdown: sec.content,
                                onCopyCode: { code in
                                    AIHubFormatter.copy(code)
                                    memoryController.showToast(L("已复制代码"), symbol: "doc.on.doc")
                                }
                            )
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                    }
                }
            }
        }
    }

    private func reloadContext() {
        ui.isLoading = true
        let project = ui.selectedProject.isEmpty ? nil : ui.selectedProject
        let maxChars = ui.maxChars
        memoryController.contextProject = ui.selectedProject
        Task {
            await memoryController.refreshContext(project: project, maxChars: maxChars)
            ui.response = memoryController.contextPreview
            ui.isLoading = false
        }
    }
}
