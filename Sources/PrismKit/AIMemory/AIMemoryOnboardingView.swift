// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIMemoryOnboardingUIState: ObservableObject {
    @Published var selectedPath: String = ""
    @Published var detectedCandidates: [String] = []
    @Published var initialized = false
}

struct AIMemoryOnboardingView: View {
    let pageTitle: String
    @ObservedObject var controller: AIMemoryController
    @Binding var config: AIMemoryConfig

    @StateObject private var ui = AIMemoryOnboardingUIState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHubPageHeader(
                title: pageTitle,
                subtitle: L("需要先连接 LLM Wiki Vault")
            )

            Spacer()

            HStack {
                Spacer()
                onboardingCard
                    .frame(maxWidth: 520)
                Spacer()
            }
            .padding(.horizontal, 28)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PrismColors.surfaceBase)
        .onAppear {
            guard !ui.initialized else { return }
            ui.initialized = true
            let detected = detectCandidates()
            ui.detectedCandidates = detected
            ui.selectedPath = detected.first ?? ""
        }
    }

    private var onboardingCard: some View {
        AIHubCard {
            VStack(alignment: .leading, spacing: PrismSpacing.small) {
                AIHubOSIconBox(symbol: "book.closed", size: .large, tint: PrismColors.textSecondary)

                Text(L("连接你的 LLM Wiki Vault"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .padding(.top, 2)

                Text(L("PrismKit 在 Vault 之上维护全文索引、收件箱、水位线和红线校验。Markdown 文件仍是唯一事实来源。"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !ui.detectedCandidates.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(ui.detectedCandidates.enumerated()), id: \.element) { idx, path in
                            if idx > 0 {
                                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                            }
                            candidateRow(path: path, isRecommended: idx == 0)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
                }

                HStack(spacing: PrismSpacing.small) {
                    Text(L("本机身份"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)

                    AIHubSegmentedControl(
                        selection: $config.deviceRole,
                        options: [
                            AIHubSegmentOption(value: .primary, title: L("主力机 · 每日与每周整理")),
                            AIHubSegmentOption(value: .secondary, title: L("辅助机 · 仅当日 daily")),
                        ],
                        compact: true
                    )
                }
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "lock")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                        Text(L("00-Raw/ 只读、Learning/ 受保护，整理后自动校验 5 条红线"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                        Text(L("整理复用本机已登录的 Claude Code / Codex / Antigravity (agy)，零内置 API 费用"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                }
                .padding(.top, 2)

                HStack(spacing: PrismSpacing.xSmall) {
                    Spacer()
                    Button(L("选择其他文件夹…")) {
                        pickFolder()
                    }
                    .buttonStyle(.prism(.secondary, size: .regular))

                    Button(L("使用此 Vault")) {
                        connectSelectedVault()
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                    .disabled(ui.selectedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 6)
            }
            .padding(24)
        }
    }

    private func candidateRow(path: String, isRecommended: Bool) -> some View {
        let selected = ui.selectedPath == path
        let hasAgents = FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent("AGENTS.md"))
        let hasGit = FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))
        return Button {
            ui.selectedPath = path
        } label: {
            HStack(spacing: 12) {
                radioDot(selected: selected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: AIHubFormatter.abbreviatePath(path))
                        .font(PrismTypography.monospaced(11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(candidateSubtitle(hasAgents: hasAgents, hasGit: hasGit))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if isRecommended {
                    PrismBadgePill(
                        text: L("推荐"),
                        textColor: PrismColors.statusSafeText,
                        bgTint: .green,
                        density: .compact
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(selected ? PrismColors.surfaceCard : PrismColors.surfaceBase)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func candidateSubtitle(hasAgents: Bool, hasGit: Bool) -> String {
        var parts: [String] = []
        parts.append(hasAgents ? L("检测到 AGENTS.md") : L("未检测到 AGENTS.md"))
        parts.append(hasGit ? L("Git 仓库") : L("普通目录"))
        return parts.joined(separator: " · ")
    }

    private func radioDot(selected: Bool) -> some View {
        ZStack {
            Circle()
                .strokeBorder(selected ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1.5)
                .frame(width: 15, height: 15)
            if selected {
                Circle()
                    .fill(PrismColors.actionPrimary)
                    .frame(width: 7, height: 7)
            }
        }
    }

    private func detectCandidates() -> [String] {
        var candidates: [String] = []
        let fm = FileManager.default
        let primary = AIMemoryConfig.detectDefaultVaultPath()
        if !primary.isEmpty, fm.fileExists(atPath: primary) {
            candidates.append(primary)
        }
        let tolaria = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/com.tolaria.app/vaults.json")
        if let data = try? Data(contentsOf: tolaria),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let vaults = obj["vaults"] as? [[String: Any]] {
            for entry in vaults {
                if let path = entry["path"] as? String, !path.isEmpty, fm.fileExists(atPath: path), !candidates.contains(path) {
                    candidates.append(path)
                }
            }
        }
        return candidates
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("选择 Vault")
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path
            if !ui.detectedCandidates.contains(path) {
                ui.detectedCandidates.insert(path, at: 0)
            }
            ui.selectedPath = path
        }
    }

    private func connectSelectedVault() {
        let path = ui.selectedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        config.vaultPath = path
        config.enabled = true
        controller.applyConfig(config)
        Task {
            await controller.reindex(forceFull: false)
        }
    }
}
