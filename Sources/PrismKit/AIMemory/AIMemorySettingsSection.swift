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
                subtitle: config.agentRunnerPreset.commandHint(transport: config.agentRunnerTransport)
            ) {
                Picker("", selection: $config.agentRunnerPreset) {
                    ForEach(AIMemoryRunnerPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
                .onChange(of: config.agentRunnerPreset) {
                    controller.applyConfig(config)
                }
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("接入协议"),
                subtitle: L("支持 CLI 与 ACP (Agent Client Protocol) 协议接入本机 Agent，零内置 API 费用")
            ) {
                AIHubSegmentedControl(
                    selection: Binding(
                        get: { config.agentRunnerTransport },
                        set: { transport in
                            config.agentRunnerTransport = transport
                            controller.applyConfig(config)
                        }
                    ),
                    options: AIMemoryRunnerTransport.allCases.map {
                        AIHubSegmentOption(value: $0, title: $0.title)
                    },
                    compact: true
                )
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            let models = controller.discoveredModels
            let thinkingOptions = controller.activeThinkingOptions(for: config)

            AIHubSettingRow(
                title: L("模型"),
                subtitle: L("留空使用执行器默认模型，按执行器分别记忆")
            ) {
                HStack(spacing: 6) {
                    TextField(L("默认（留空跟随执行器）"), text: Binding(
                        get: { config.agentModel },
                        set: { val in
                            config.agentModel = val
                            controller.applyConfig(config)
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(PrismTypography.monospaced(11.5))
                    .foregroundStyle(PrismColors.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(width: 170, height: 26)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                    .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))

                    if !models.isEmpty {
                        Menu {
                            Button {
                                config.agentModel = ""
                                controller.applyConfig(config)
                            } label: {
                                HStack {
                                    Text(L("默认（跟随执行器）"))
                                    if config.agentModel.isEmpty {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            Divider()
                            ForEach(models) { item in
                                Button {
                                    config.agentModel = item.id
                                    controller.applyConfig(config)
                                } label: {
                                    HStack {
                                        Text(verbatim: item.title)
                                        if config.agentModel == item.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text(L("选择"))
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    Button {
                        controller.refreshRunnerCatalog(force: true)
                    } label: {
                        if controller.isLoadingRunnerCatalog {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5))
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.isLoadingRunnerCatalog)
                    .help(L("刷新模型列表"))
                }
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("思考等级"),
                subtitle: config.agentRunnerPreset.thinkingHint(transport: config.agentRunnerTransport)
            ) {
                Picker("", selection: Binding(
                    get: { config.agentThinkingLevel },
                    set: { level in
                        config.agentThinkingLevel = level
                        controller.applyConfig(config)
                    }
                )) {
                    Text(L("默认（跟随执行器）")).tag("")
                    ForEach(thinkingOptions) { option in
                        Text(verbatim: option.title).tag(option.id)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            AIHubSettingRow(
                title: L("批量并发线程数"),
                subtitle: L("多日/多周补齐时使用独立 Git Worktree 并行处理（默认 4，1 为串行）")
            ) {
                HStack(spacing: 6) {
                    Button {
                        config.batchConcurrency = max(AIMemoryConfig.minBatchConcurrency, config.batchConcurrency - 1)
                        controller.applyConfig(config)
                    } label: {
                        Text("−")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)

                    Text("\(config.batchConcurrency)")
                        .font(PrismTypography.numbers(12.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .frame(minWidth: 22)

                    Button {
                        config.batchConcurrency = min(AIMemoryConfig.maxBatchConcurrency, config.batchConcurrency + 1)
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
                title: L("提交后默认推送远端"),
                subtitle: L("执行 git pull --rebase && git push")
            ) {
                Toggle("", isOn: $config.autoPushOnCommit)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                    .onChange(of: config.autoPushOnCommit) {
                        controller.applyConfig(config)
                    }
            }
        }
    }
}
