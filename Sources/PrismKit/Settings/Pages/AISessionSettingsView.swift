// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AISessionSettingsView: View {
    @Binding var config: AISessionConfig
    @ObservedObject var controller: AISessionShellController
    let otherShortcuts: [WinShortcut]

    private var gatewayAddressText: String {
        let port = controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
        return "http://127.0.0.1:\(port)"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    headerView
                        .padding(.bottom, PrismSpacing.xxSmall)
                        .settingsAnchor(.aiSessionsEnabled)

                    if let error = controller.lastError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("核心服务状态异常"),
                            detail: error,
                            secondaryTitle: L("关闭"),
                            secondaryAction: { controller.lastError = nil }
                        )
                    } else if config.enabled && !controller.helperAvailable {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "shippingbox",
                            title: L("未检测到内嵌 PrismNode 核心程序"),
                            detail: L("当前为纯 Swift 开发构建或未打包 Helpers。请使用含 Go 工具链的环境运行 scripts/build-app.sh 重新打包。"),
                            secondaryTitle: L("重新检测"),
                            secondaryAction: { controller.refreshInstallStatus() }
                        )
                    }

                    generalRoleCard
                        .disabled(!config.enabled)

                    daemonStatusCard
                        .disabled(!config.enabled)
                        .settingsAnchor(.aiSessionsSkillGateway)

                    actionsAndToolsCard
                        .disabled(!config.enabled)
                        .settingsAnchor(.aiSessionsNodes)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, PrismSpacing.large)
                .padding(.top, 20)
                .padding(.bottom, PrismSpacing.large)
                .frame(maxWidth: .infinity)
            }

            if let toast = controller.toast {
                PrismFloatingToast(
                    message: toast.message,
                    symbol: toast.symbol,
                    tint: toast.isError ? .red : .green,
                    lineLimit: toast.isError ? 2 : 1,
                    onDismiss: { controller.toast = nil }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .background(PrismColors.surfaceBase.ignoresSafeArea())
        .tint(PrismColors.textPrimary)
        .onAppear {
            controller.refreshInstallStatus()
            if config.enabled {
                controller.applyConfig(config)
                controller.startIfNeeded()
                Task { await controller.refreshStatus() }
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(L("AI 会话与跨设备记忆"))
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(L("由统一 PrismNode 核心引擎驱动，跨 Mac / Windows / Linux 汇聚 AI 编程会话并提供本地三层检索网关与 Skill CLI"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: PrismSpacing.medium)

            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(PrismColors.statusSafeText)
                .accessibilityLabel(L("启用 AI 会话中心"))
                .onChange(of: config.enabled) {
                    controller.applyConfig(config)
                }
        }
        .padding(.vertical, PrismSpacing.xxSmall)
    }

    // MARK: - Card 1: General & Role Mode

    private var generalRoleCard: some View {
        SettingsCard(title: L("总开关与角色模式")) {
            SettingsRow(
                symbol: "bubble.left.and.text.bubble.right.fill",
                symbolColor: .blue,
                title: L("AI 会话工作台"),
                subtitle: L("启动跨平台 PrismNode 桌面工作台，管理多设备节点、检索对话与导出接力 Prompt")
            ) {
                Button(L("打开工作台")) {
                    controller.openWorkbench()
                }
                .buttonStyle(.prism(.primary, size: .small))
            }

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "network.badge.shield.half.filled",
                symbolColor: .purple,
                title: L("节点角色"),
                subtitle: config.roleMode.summary,
                selection: $config.roleMode
            ) {
                Text(L("子节点（Node）")).tag(AISessionRoleMode.node)
                Text(L("主控中心（Master）")).tag(AISessionRoleMode.master)
                Text(L("多主控枢纽（Multi-Master）")).tag(AISessionRoleMode.multiMaster)
            }
            .onChange(of: config.roleMode) {
                controller.applyConfig(config)
            }

            SettingsCardDivider()

            SettingsShortcutRow(
                symbol: "keyboard",
                title: L("打开 AI 会话工作台快捷键"),
                subtitle: L("可选，自动检测全应用快捷键冲突"),
                shortcut: $config.openShortcut
            ) { value in
                if otherShortcuts.contains(value) {
                    return L("该快捷键已被其他功能占用，请换一组快捷键。")
                }
                if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                    return L("请使用带修饰键的组合或功能键。")
                }
                return nil
            }
            .settingsAnchor(.aiSessionsShortcut)
        }
    }

    // MARK: - Card 2: Live PrismNode Daemon Status

    private var daemonStatusCard: some View {
        SettingsCard(
            title: L("PrismNode 核心服务状态"),
            headerTrailing: {
                Button(L("刷新状态")) {
                    Task { await controller.refreshStatus() }
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        ) {
            SettingsRow(
                symbol: "bolt.horizontal.circle.fill",
                symbolColor: controller.daemonRunning ? .green : .secondary,
                title: L("后台核心服务"),
                subtitle: daemonSummarySubtitle
            ) {
                HStack(spacing: 8) {
                    SettingsStatusPill(
                        text: controller.daemonRunning ? L("运行中") : L("已停止"),
                        dotColor: controller.daemonRunning ? .green : .secondary,
                        tint: controller.daemonRunning ? PrismColors.statusSafeText : PrismColors.statusNeutralText
                    )
                    Button(L("重启核心服务")) {
                        controller.restartDaemon()
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }

            if config.roleMode != .node {
                SettingsCardDivider()

                SettingsRow(
                    symbol: "network",
                    symbolColor: controller.daemonRunning ? .green : .secondary,
                    title: L("本地检索网关"),
                    subtitle: gatewayAddressText
                ) {
                    HStack(spacing: 8) {
                        Button(L("复制地址")) {
                            copyString(gatewayAddressText, toast: L("已复制网关地址"))
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "number",
                    symbolColor: .secondary,
                    title: L("网关监听端口"),
                    subtitle: L("默认 %ld", AISessionConfig.defaultGatewayPort)
                ) {
                    TextField(String(AISessionConfig.defaultGatewayPort), value: $config.gatewayPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .font(PrismTypography.monospaced(12))
                        .frame(width: 90)
                        .onSubmit {
                            config = config.clampedPorts()
                            controller.applyConfig(config)
                        }
                        .onChange(of: config.gatewayPort) {
                            if (1024...65535).contains(config.gatewayPort) {
                                controller.applyConfig(config)
                            }
                        }
                }
            }

            if config.roleMode != .master {
                SettingsCardDivider()

                SettingsRow(
                    symbol: "antenna.radiowaves.left.and.right",
                    symbolColor: .secondary,
                    title: L("节点同步端口"),
                    subtitle: L("默认 %ld", AISessionConfig.defaultWorkerPort)
                ) {
                    TextField(String(AISessionConfig.defaultWorkerPort), value: $config.workerPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .font(PrismTypography.monospaced(12))
                        .frame(width: 90)
                        .onSubmit {
                            config = config.clampedPorts()
                            controller.applyConfig(config)
                        }
                        .onChange(of: config.workerPort) {
                            if (1024...65535).contains(config.workerPort) {
                                controller.applyConfig(config)
                            }
                        }
                }
            }

            if !controller.toolStats.isEmpty {
                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 6) {
                    Text(L("已索引工具会话分布"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)

                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 6
                    ) {
                        ForEach(controller.toolStats) { stat in
                            HStack(spacing: 6) {
                                Text(stat.displayName)
                                    .font(PrismTypography.callout)
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(verbatim: "\(stat.sessionCount)")
                                    .font(PrismTypography.monospaced(11, weight: .medium))
                                    .foregroundStyle(PrismColors.textSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
                        }
                    }
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, PrismSpacing.small)
            }
        }
    }

    private var daemonSummarySubtitle: String {
        if !controller.daemonRunning {
            return L("开启后自动托管本地 PrismNode 引擎，退出 PrismKit 时同步关闭")
        }
        if config.roleMode == .node {
            return L("节点服务运行中 · 端口 %ld", config.workerPort)
        }
        return L("%ld 条会话 · %ld 台已关联节点", controller.sessionCount, controller.pairedNodeCount)
    }

    // MARK: - Card 3: Quick Actions, CLI & Data Directory

    private var actionsAndToolsCard: some View {
        SettingsCard(title: L("同步、CLI 与数据管理")) {
            SettingsRow(
                symbol: "arrow.triangle.2.circlepath",
                symbolColor: .blue,
                title: L("同步会话数据"),
                subtitle: L("立即扫描本机 AI 编程会话并拉取已关联远端节点的增量更新")
            ) {
                Button(controller.isSyncing ? L("正在同步节点…") : L("立即同步")) {
                    Task { await controller.syncNow() }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(controller.isSyncing || config.roleMode == .node)
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "terminal.fill",
                symbolColor: (controller.cliInstalled && controller.skillInstalled) ? .green : .orange,
                title: L("prism-sessions CLI 与 Skill"),
                subtitle: L("CLI：%@ · Skill：%@",
                            controller.cliInstalled ? L("已安装") : L("未安装"),
                            controller.skillInstalled ? L("已安装") : L("未安装"))
            ) {
                Button(L("安装 CLI 与 Skill")) {
                    controller.installCLIAndSkill()
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "folder.fill",
                symbolColor: .teal,
                title: L("PrismNode 数据目录"),
                subtitle: "~/Library/Application Support/PrismNode"
            ) {
                Button(L("打开数据目录")) {
                    controller.openDataDirectory()
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L("常用命令示例"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                commandCopyRow("prism-sessions digest --days 7")
                commandCopyRow("prism-sessions search \"SwiftUI\" --json")
                commandCopyRow("prism-sessions handoff <global_id> --last-turns 5")
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)
        }
    }

    private func commandCopyRow(_ command: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: command)
                .font(PrismTypography.monospaced(11))
                .foregroundStyle(PrismColors.textPrimary)
                .textSelection(.enabled)
                .lineLimit(1)
            Spacer()
            Button {
                copyString(command, toast: L("已复制命令"))
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("复制命令"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
    }

    private func copyString(_ value: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        controller.showToast(toast, symbol: "doc.on.doc")
    }
}
