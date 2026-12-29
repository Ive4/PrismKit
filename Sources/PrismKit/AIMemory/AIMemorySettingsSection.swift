// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AIMemorySettingsSection: View {
    @ObservedObject var controller: AIMemoryController
    @Binding var config: AIMemoryConfig

    var body: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.medium) {
            vaultCard
            cliSkillCard
            runnerCard
        }
        .onAppear {
            controller.refreshInstallStatus()
        }
    }

    private var vaultCard: some View {
        SettingsCard(title: L("LLM Wiki 知识库")) {
            SettingsRow(
                symbol: "brain.head.profile",
                title: L("启用 AI 记忆系统"),
                subtitle: L("维护 Vault 派生 CJK FTS5 索引、暂存收件箱、会话蒸馏水位线与红线校验")
            ) {
                Toggle("", isOn: $config.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(PrismColors.statusSafeText)
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: PrismSpacing.small) {
                    Text(L("Vault 本地目录"))
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer()
                    Button(L("自动探测")) {
                        let detected = AIMemoryConfig.detectDefaultVaultPath()
                        if !detected.isEmpty {
                            config.vaultPath = detected
                            controller.showToast(L("已定位 Vault 目录"))
                        } else {
                            controller.showToast(L("未找到默认 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
                        }
                    }
                    .buttonStyle(.prism(.soft, size: .small))

                    Button(L("选择目录…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.allowsMultipleSelection = false
                        panel.prompt = L("选择 Vault")
                        if panel.runModal() == .OK, let url = panel.url {
                            config.vaultPath = url.path
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                TextField(L("例如 /Users/ive4/Documents/Ive4-Vualt"), text: $config.vaultPath)
                    .font(PrismTypography.monospaced(11.5))
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, PrismSpacing.small)
            .padding(.vertical, 10)

            SettingsCardDivider()

            SettingsRow(
                symbol: "desktopcomputer",
                title: L("当前设备角色"),
                subtitle: L("主力机写入 YYYY-MM-DD.md；辅助机写入带设备后缀文件避免 Git 冲突")
            ) {
                Picker("", selection: $config.deviceRole) {
                    ForEach(AIMemoryDeviceRole.allCases) { role in
                        Text(role.title).tag(role)
                    }
                }
                .labelsHidden()
                .frame(width: 175)
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "text.line.first.and.arrowtriangle.forward",
                title: L("hot.md 行数上限"),
                subtitle: L("超出该行数时体检与红线校验会拦截提交")
            ) {
                Stepper(
                    value: $config.hotMaxLines,
                    in: 10...500,
                    step: 5
                ) {
                    Text(L("%ld 行", config.hotMaxLines))
                        .font(PrismTypography.numbers(12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                }
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "arrow.triangle.2.circlepath",
                title: L("启动时自动增量索引"),
                subtitle: L("仅扫描变更过的 Markdown 文件，零修改 Vault 原文")
            ) {
                Toggle("", isOn: $config.autoIndexOnLaunch)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(PrismColors.statusSafeText)
            }
        }
    }

    private var cliSkillCard: some View {
        SettingsCard(title: L("统一 CLI 与 Skill 部署")) {
            SettingsRow(
                symbol: "terminal",
                title: "prism-memory CLI",
                subtitle: controller.cliInstalled ? L("已安装至 ~/.local/bin/prism-memory") : L("尚未安装")
            ) {
                Button(controller.cliInstalled ? L("重新安装") : L("安装 CLI")) {
                    controller.installCLI()
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "wand.and.stars",
                title: "ai-memory-wiki Skill",
                subtitle: controller.skillInstalled ? L("已部署至 ~/.agents/skills 与 ~/.gemini/config/skills") : L("尚未部署")
            ) {
                Button(controller.skillInstalled ? L("重新部署") : L("部署 Skill")) {
                    controller.installSkill()
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }
        }
    }

    private var runnerCard: some View {
        SettingsCard(title: L("外部 Agent 编译执行器")) {
            SettingsRow(
                symbol: "cpu",
                title: L("默认执行器"),
                subtitle: config.agentRunnerPreset.defaultCommandHint
            ) {
                Picker("", selection: $config.agentRunnerPreset) {
                    ForEach(AIMemoryRunnerPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
            }

            if config.agentRunnerPreset == .custom {
                SettingsCardDivider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("自定义命令模板"))
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    TextField(L("支持 {prompt_file} 与 {vault_path} 占位符"), text: $config.customRunnerCommand)
                        .font(PrismTypography.monospaced(11.5))
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.vertical, 10)
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "arrow.up.circle",
                title: L("提交后默认推送远端"),
                subtitle: L("执行 git pull --rebase origin main && git push origin main")
            ) {
                Toggle("", isOn: $config.autoPushOnCommit)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(PrismColors.statusSafeText)
            }
        }
    }
}
