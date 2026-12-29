// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AIMemorySettingsSection: View {
    @ObservedObject var controller: AIMemoryController
    @Binding var config: AIMemoryConfig
    var showRunnerCard: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            vaultCard
            if showRunnerCard {
                runnerCard
            }
        }
        .onAppear {
            controller.refreshInstallStatus()
        }
    }

    private var vaultCard: some View {
        AIHubCard {
            AIHubSettingRow(
                title: L("LLM Wiki Vault"),
                subtitle: config.vaultPath.isEmpty ? L("尚未配置") : AIHubFormatter.abbreviatePath(config.vaultPath),
                monospacedSubtitle: !config.vaultPath.isEmpty
            ) {
                HStack(spacing: 6) {
                    Button(L("自动探测")) {
                        let detected = AIMemoryConfig.detectDefaultVaultPath()
                        if !detected.isEmpty {
                            config.vaultPath = detected
                            controller.applyConfig(config)
                            controller.showToast(L("已定位 Vault 目录"))
                        } else {
                            controller.showToast(L("未找到默认 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
                        }
                    }
                    .buttonStyle(.prism(.quiet, size: .small))

                    Button(L("更改…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.allowsMultipleSelection = false
                        panel.prompt = L("选择 Vault")
                        if panel.runModal() == .OK, let url = panel.url {
                            config.vaultPath = url.path
                            controller.applyConfig(config)
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("本机身份"),
                subtitle: L("主力机负责每日与每周整理；辅助机只维护当日 daily")
            ) {
                AIHubSegmentedControl(
                    selection: Binding(
                        get: { config.deviceRole },
                        set: { role in
                            config.deviceRole = role
                            controller.applyConfig(config)
                        }
                    ),
                    options: [
                        AIHubSegmentOption(value: .primary, title: L("主力机")),
                        AIHubSegmentOption(value: .secondary, title: L("辅助机")),
                    ],
                    compact: true
                )
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("设备 ID"),
                subtitle: L("写入 daily 的 device_id")
            ) {
                TextField(AISessionAdapters.defaultLocalNodeName(), text: Binding(
                    get: { config.deviceID },
                    set: { id in
                        config.deviceID = id
                        controller.applyConfig(config)
                    }
                ))
                .textFieldStyle(.plain)
                .font(PrismTypography.monospaced(11.5))
                .foregroundStyle(PrismColors.textPrimary)
                .padding(.horizontal, 8)
                .frame(width: 150, height: 26)
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("hot.md 行数上限"),
                subtitle: L("超过上限时红线校验失败")
            ) {
                HStack(spacing: 6) {
                    Button {
                        config.hotMaxLines = max(10, config.hotMaxLines - 5)
                        controller.applyConfig(config)
                    } label: {
                        Text("−")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)

                    Text("\(config.hotMaxLines)")
                        .font(PrismTypography.numbers(12.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .frame(minWidth: 28)

                    Button {
                        config.hotMaxLines = min(500, config.hotMaxLines + 5)
                        controller.applyConfig(config)
                    } label: {
                        Text("+")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 3)
                .background(Capsule(style: .continuous).fill(PrismColors.surfaceBase))
                .overlay(Capsule(style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("启动时自动刷新索引"),
                subtitle: L("仅扫描变更过的 Markdown 文件，零修改 Vault 原文")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.autoIndexOnLaunch },
                    set: { on in
                        config.autoIndexOnLaunch = on
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }
        }
    }

    private var runnerCard: some View {
        AIHubCard {
            AIHubCardHeader(title: L("外部 Agent 编译执行器"))
            AIHubSettingRow(
                title: L("默认执行器"),
                subtitle: config.agentRunnerPreset.defaultCommandHint
            ) {
                Picker("", selection: $config.agentRunnerPreset) {
                    ForEach(AIMemoryRunnerPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("提交后默认推送远端"),
                subtitle: L("执行 git pull --rebase && git push")
            ) {
                Toggle("", isOn: $config.autoPushOnCommit)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
            }
        }
    }
}
