// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AISessionSettingsView: View {
    @Binding var config: AISessionConfig
    @ObservedObject var controller: AISessionController
    @ObservedObject var configStore: ConfigStore
    let otherShortcuts: [WinShortcut]

    @EnvironmentObject private var selection: SettingsSelection

    private var activeGatewayPort: Int {
        controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
    }

    private var onlineRemoteCount: Int {
        config.pairedNodes.filter { $0.enabled && controller.nodeStates[$0.nodeID]?.online == true }.count
    }

    private var bindInterfaceSummary: (text: String, isWarning: Bool) {
        let trimmed = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (L("自动"), false)
        }
        switch AISessionDiscovery.resolveInterface(named: trimmed, in: controller.availableInterfaces) {
        case .success(let info?):
            return (info.name, false)
        case .success(nil):
            return (L("自动"), false)
        case .failure:
            return (L("%@ · 当前离线", trimmed), true)
        }
    }

    private var memoryStatusSnapshot: (vaultConfigured: Bool, totalNotes: Int, pendingInbox: Int, undistilled: Int) {
        guard AIMemoryController.isInstantiated else {
            let cfg = configStore.config.aiMemory
            return (!cfg.vaultPath.isEmpty, 0, 0, 0)
        }
        let m = AIMemoryController.shared
        return (
            !configStore.config.aiMemory.vaultPath.isEmpty,
            m.status?.totalNotes ?? 0,
            m.status?.pendingInboxCount ?? 0,
            m.status?.undistilledSessionCount ?? 0
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                        headerView
                            .padding(.bottom, PrismSpacing.xxSmall)
                            .settingsAnchor(.aiSessionsEnabled)

                        VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                            quickEntryCard
                            systemIntegrationCard
                            overviewCard
                        }
                        .disabled(!config.enabled)
                        .opacity(config.enabled ? 1 : 0.45)
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(.horizontal, PrismSpacing.large)
                    .padding(.top, 20)
                    .padding(.bottom, PrismSpacing.large)
                    .frame(maxWidth: .infinity)
                }
                .onAppear {
                    reveal(proxy)
                    if config.enabled {
                        controller.refreshAvailableInterfaces()
                    }
                }
                .onChange(of: selection.highlight) {
                    reveal(proxy)
                }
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
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(L("AI 记忆"))
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(L("系统级入口与全局热键；会话、知识、设备与详细配置统一收口至 AI 记忆独立窗口"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: PrismSpacing.medium)

            HStack(spacing: PrismSpacing.xSmall) {
                Text(config.enabled ? L("已启用") : L("已停用"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)

                Toggle("", isOn: $config.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(PrismColors.statusSafeText)
                    .accessibilityLabel(L("启用 AI 记忆"))
                    .onChange(of: config.enabled) {
                        controller.applyConfig(config)
                    }
            }
        }
        .padding(.vertical, PrismSpacing.xxSmall)
    }

    // MARK: - Card 1: Quick Entry

    private var quickEntryCard: some View {
        SettingsCard(title: L("快捷入口")) {
            SettingsRow(
                customIcon: AnyView(AIHubBrandIconView(variant: .mono, size: 17)),
                title: L("AI 记忆"),
                subtitle: L("统一管理跨设备会话、收件箱、LLM Wiki 知识库、记忆整理与设备同步")
            ) {
                HStack(spacing: PrismSpacing.xSmall) {
                    Button(L("收件箱")) {
                        AISessionWindowController.shared.showPage(.inbox)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Button(L("设备")) {
                        AISessionWindowController.shared.showPage(.devices)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Button(L("打开 AI 记忆")) {
                        AISessionWindowController.shared.showPage(.overview)
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }
            }
        }
    }

    // MARK: - Card 2: System Integration

    private var systemIntegrationCard: some View {
        SettingsCard(title: L("系统集成")) {
            SettingsShortcutRow(
                symbol: "keyboard",
                title: L("打开 AI 记忆快捷键"),
                subtitle: L("全局热键，保留在此处以统一检测与截图、翻译、下载等功能的冲突"),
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

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "menubar.rectangle",
                title: L("在菜单栏显示 AI 记忆子菜单"),
                subtitle: L("快速打开概览、全部会话、收件箱、知识库与整理"),
                isOn: $config.showInMenuBar
            )
            .onChange(of: config.showInMenuBar) {
                controller.applyConfig(config)
            }
        }
    }

    // MARK: - Card 3: Read-Only Status Overview

    private var overviewCard: some View {
        let iface = bindInterfaceSummary
        let mem = memoryStatusSnapshot

        return SettingsCard(
            title: L("当前状态概览"),
            headerTrailing: {
                PrismBadgePill(
                    text: L("只读"),
                    textColor: PrismColors.statusNeutralText,
                    bgTint: .secondary
                )
            }
        ) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: PrismSpacing.xSmall),
                    GridItem(.flexible(), spacing: PrismSpacing.xSmall),
                ],
                spacing: PrismSpacing.xSmall
            ) {
                overviewTile(label: L("本地检索网关")) {
                    HStack(spacing: PrismSpacing.xxSmallPlus) {
                        Circle()
                            .fill(controller.gatewayRunning ? PrismColors.statusSafeText : PrismColors.textTertiary)
                            .frame(width: 7, height: 7)
                        Text(controller.gatewayRunning ? L("运行中 · :%ld", activeGatewayPort) : L("未运行"))
                            .font(PrismTypography.monospaced(12, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                    }
                }
                .settingsAnchor(.aiSessionsSkillGateway)

                overviewTile(label: L("节点角色 / 网卡")) {
                    HStack(spacing: PrismSpacing.xxSmall) {
                        Text(config.roleMode.title)
                            .font(PrismTypography.callout.weight(.medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Text(verbatim: "·")
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textTertiary)
                        Text(iface.text)
                            .font(PrismTypography.monospaced(11.5, weight: .regular))
                            .foregroundStyle(iface.isWarning ? PrismColors.statusCheckText : PrismColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .settingsAnchor(.aiSessionsBindInterface)

                overviewTile(label: L("已索引会话")) {
                    Text(L("%ld 条（%ld 个工具）", controller.totalSessionCount, config.enabledTools.count))
                        .font(PrismTypography.numbers(12, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                }

                overviewTile(label: L("远端节点在线")) {
                    Text(L("%ld / %ld 台", onlineRemoteCount, config.pairedNodes.count))
                        .font(PrismTypography.numbers(12, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                }
                .settingsAnchor(.aiSessionsNodes)

                overviewTile(label: L("LLM Wiki 知识库")) {
                    Text(mem.vaultConfigured
                         ? L("%ld 个词条", mem.totalNotes)
                         : L("未连接 Vault"))
                        .font(PrismTypography.numbers(12, weight: .medium))
                        .foregroundStyle(mem.vaultConfigured ? PrismColors.textPrimary : PrismColors.textTertiary)
                        .lineLimit(1)
                }

                overviewTile(label: L("待整理 / 收件箱")) {
                    Text(mem.vaultConfigured
                         ? L("%ld 会话 · %ld 收件箱", mem.undistilled, mem.pendingInbox)
                         : "—")
                        .font(PrismTypography.numbers(12, weight: .medium))
                        .foregroundStyle(mem.pendingInbox > 0 ? PrismColors.statusCheckText : PrismColors.textPrimary)
                        .lineLimit(1)
                }
            }
            .padding(PrismSpacing.medium)

            SettingsCardDivider()

            HStack(alignment: .center, spacing: PrismSpacing.small) {
                Text(L("采集工具、脱敏去重、排除路径、同步网络、记忆知识库、整理执行器与阅读导出设置均位于 AI 记忆独立窗口。"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: PrismSpacing.xSmall)

                Button(L("打开 AI 记忆设置 ›")) {
                    AISessionWindowController.shared.showPage(.settings)
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .fixedSize()
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)
            .settingsAnchor(.aiSessionsToolsPrivacy)
        }
    }

    private func overviewTile<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)

        return VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
            Text(label)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .lineLimit(1)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, 10)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Helpers

    private func reveal(_ proxy: ScrollViewProxy) {
        guard let id = selection.highlight else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.easeInOut(duration: 0.28)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }
}
