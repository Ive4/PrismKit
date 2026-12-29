// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionSettingsUIState: ObservableObject {
    @Published var isPairSheetPresented = false
    @Published var preselectedDiscoveredNode: DiscoveredSessionNode? = nil
    @Published var newExcludedPath = ""
    @Published var statusError: String?
}

struct AISessionSettingsView: View {
    @Binding var config: AISessionConfig
    @ObservedObject var controller: AISessionController
    @ObservedObject var configStore: ConfigStore
    let otherShortcuts: [WinShortcut]

    @StateObject private var ui = AISessionSettingsUIState()

    private static let defaultTools: [String] = [
        "antigravity", "claude", "codex", "t3code", "alma",
        "gemini", "opencode", "cursor", "windsurf", "pi",
        "amp", "hermes", "aider",
    ]

    private var allToolIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for id in Self.defaultTools where seen.insert(id).inserted {
            result.append(id)
        }
        for stat in controller.toolStats where seen.insert(stat.tool).inserted && stat.tool != "custom" {
            result.append(stat.tool)
        }
        return result
    }

    private var gatewayAddressText: String {
        let port = controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
        return "http://127.0.0.1:\(port)"
    }

    private static let relativeDateFormatter = Locked<RelativeDateTimeFormatter>({
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }())

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    headerView
                        .padding(.bottom, PrismSpacing.xxSmall)
                        .settingsAnchor(.aiSessionsEnabled)

                    if let error = ui.statusError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("操作失败"),
                            detail: error,
                            secondaryTitle: L("关闭"),
                            secondaryAction: { ui.statusError = nil }
                        )
                    }

                    generalRoleCard
                        .disabled(!config.enabled)

                    gatewayAndSkillCard
                        .disabled(!config.enabled)
                        .settingsAnchor(.aiSessionsSkillGateway)

                    multiNodeCard
                        .disabled(!config.enabled)
                        .settingsAnchor(.aiSessionsNodes)

                    sourcesAndPrivacyCard
                        .disabled(!config.enabled)
                        .settingsAnchor(.aiSessionsToolsPrivacy)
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
        .sheet(isPresented: $ui.isPairSheetPresented) {
            AISessionPairNodeSheet(
                controller: controller,
                config: $config,
                isPresented: $ui.isPairSheetPresented,
                preselectedNode: ui.preselectedDiscoveredNode
            )
        }
        .onAppear {
            if config.enabled {
                controller.startIfNeeded()
            }
            controller.refreshAvailableInterfaces()
            controller.refreshInstallStatus()
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(L("AI 会话与跨设备记忆"))
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(L("统一聚合本机与 Tailscale 多设备 AI 编程会话，提供本地三层检索网关与 Skill CLI"))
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
                subtitle: L("跨工具检索对话、导出 Markdown 与生成接力 Prompt")
            ) {
                Button(L("打开工作台")) {
                    AISessionWindowController.shared.show()
                }
                .buttonStyle(.prism(.primary, size: .small))
            }

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "network.badge.shield.half.filled",
                symbolColor: .purple,
                title: L("节点角色"),
                subtitle: config.roleMode == .masterHub
                    ? L("主控枢纽：汇聚本机与其他已配对节点的会话并提供 FTS5 检索")
                    : L("子节点：作为受控端点向主控 Mac 提供加密只读同步"),
                selection: $config.roleMode
            ) {
                Text(L("主控枢纽（Master Hub）")).tag(AISessionRoleMode.masterHub)
                Text(L("从属子节点（Worker Node）")).tag(AISessionRoleMode.workerNode)
            }
            .onChange(of: config.roleMode) {
                controller.applyConfig(config)
            }

            if config.roleMode == .workerNode {
                SettingsCardDivider()

                SettingsRow(
                    symbol: "qrcode",
                    symbolColor: controller.workerServerError != nil ? .red : (controller.workerServerRunning ? .green : .orange),
                    title: L("生成 5 分钟配对码"),
                    subtitle: workerPairingSubtitle
                ) {
                    Button(L("生成 5 分钟配对码")) {
                        do {
                            try controller.generateWorkerPairingTicket()
                            ui.statusError = nil
                        } catch {
                            ui.statusError = error.localizedDescription
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                if let code = controller.activeWorkerPairCode, let uri = controller.activeWorkerPairURI {
                    SettingsCardDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Text(L("配对码"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            Text(verbatim: code)
                                .font(PrismTypography.monospaced(18, weight: .bold))
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
                            Spacer()
                            Button(L("复制配对 URI")) {
                                copyString(uri, toast: L("已复制配对 URI"))
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }

                        Text(verbatim: uri)
                            .font(PrismTypography.monospaced(10.5))
                            .foregroundStyle(PrismColors.textSecondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, PrismSpacing.medium)
                    .padding(.vertical, PrismSpacing.small)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "number",
                    symbolColor: .secondary,
                    title: L("子节点监听端口"),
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

    // MARK: - Card 2: Gateway & Skill CLI

    private var gatewayAndSkillCard: some View {
        SettingsCard(title: L("LLM Skill 接口与本地网关")) {
            SettingsRow(
                symbol: "network",
                symbolColor: controller.gatewayRunning ? .green : .secondary,
                title: L("本地检索网关"),
                subtitle: controller.gatewayRunning
                    ? gatewayAddressText
                    : (controller.gatewayError ?? L("仅监听 127.0.0.1，供本地 CLI 与 Skill 零开销查询"))
            ) {
                HStack(spacing: 8) {
                    SettingsStatusPill(
                        text: controller.gatewayRunning ? L("运行中") : L("未启动"),
                        dotColor: controller.gatewayRunning ? .green : .secondary,
                        tint: controller.gatewayRunning ? PrismColors.statusSafeText : PrismColors.statusNeutralText
                    )
                    Button(L("复制地址")) {
                        copyString(gatewayAddressText, toast: L("已复制网关地址"))
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "power.circle",
                symbolColor: .blue,
                title: L("随 PrismKit 自动启动本地网关"),
                subtitle: L("开启后 CLI 与 AI Agent 可直接通过本地 HTTP 检索会话"),
                isOn: $config.gatewayAutoStart
            )
            .onChange(of: config.gatewayAutoStart) {
                controller.applyConfig(config)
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

            SettingsCardDivider()

            SettingsRow(
                symbol: "terminal.fill",
                symbolColor: (controller.cliInstalled && controller.skillInstalled) ? .green : .orange,
                title: L("prism-sessions CLI 与 Skill"),
                subtitle: L("CLI：%@ · Skill：%@",
                            controller.cliInstalled ? L("已安装") : L("未安装"),
                            controller.skillInstalled ? L("已安装") : L("未安装"))
            ) {
                HStack(spacing: 6) {
                    Button(L("一键部署")) {
                        do {
                            try controller.installCLIAndSkill()
                            ui.statusError = nil
                            controller.showToast(L("CLI 与 Skill 已部署完成"), symbol: "checkmark.circle.fill")
                        } catch {
                            ui.statusError = error.localizedDescription
                        }
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }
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

    private var workerPairingSubtitle: String {
        if let err = controller.workerServerError {
            return err
        }
        if controller.workerServerRunning {
            let trimmedBound = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedBound.isEmpty, let addr = controller.workerBoundAddress {
                return L("Worker 监听 %@ · 供主控 Mac 配对验证", addr)
            }
            return L("Worker 监听端口 %ld · 供主控 Mac 配对验证", config.workerPort)
        }
        return L("开启子节点监听后可生成一次性 Ed25519 配对票据")
    }

    private var bindInterfaceRow: some View {
        let trimmedBound = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: Result<AISessionNetworkInterface?, AISessionInterfaceBindError> = trimmedBound.isEmpty
            ? .success(nil)
            : AISessionDiscovery.resolveInterface(named: trimmedBound, in: controller.availableInterfaces)
        let isUnavailable: Bool = {
            if case .failure = resolved { return true }
            return false
        }()
        let subtitle: String = {
            if trimmedBound.isEmpty {
                return L("自动（全部网卡） · 默认优先 Tailscale")
            }
            switch resolved {
            case .success(let info?):
                return L("已绑定 %@ (%@)", info.name, info.ipv4)
            case .success(nil):
                return L("自动（全部网卡） · 默认优先 Tailscale")
            case .failure(let error):
                return error.localizedDescription
            }
        }()
        return SettingsRow(
            symbol: "network",
            symbolColor: isUnavailable ? .orange : (trimmedBound.isEmpty ? .secondary : .green),
            title: L("绑定网卡"),
            subtitle: subtitle
        ) {
            Button(L("在设备管理中设置…")) {
                AISessionWindowController.shared.showDeviceManager()
            }
            .buttonStyle(.prism(.secondary, size: .small))
        }
        .settingsAnchor(.aiSessionsBindInterface)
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

    // MARK: - Card 3: Tailscale Multi-Node Management

    private var multiNodeCard: some View {
        SettingsCard(
            title: L("多机节点与服务发现"),
            headerTrailing: {
                Button(L("关联子节点…")) {
                    ui.preselectedDiscoveredNode = nil
                    ui.isPairSheetPresented = true
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }
        ) {
            SettingsToggleRow(
                symbol: "antenna.radiowaves.left.and.right",
                symbolColor: controller.isDiscoveryScanning ? .green : .secondary,
                title: L("开启服务发现扫描"),
                subtitle: L("关闭时仅管理已注册节点；开启时自动探测局域网与 Tailscale 节点"),
                isOn: Binding(
                    get: { controller.isDiscoveryScanning },
                    set: { controller.setDiscoveryScanning($0) }
                )
            )

            if controller.isDiscoveryScanning {
                SettingsCardDivider()

                let unpaired = controller.nearbyUnpairedNodes
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                            Text(unpaired.isEmpty ? L("正在探测附近节点…") : L("发现 %ld 台可配对节点", unpaired.count))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                        Spacer()
                        Button(L("重新探测")) {
                            controller.triggerDiscoveryRescan()
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }

                    ForEach(unpaired) { node in
                        HStack(spacing: 10) {
                            Image(systemName: platformSymbol(node.platform))
                                .font(.system(size: 12))
                                .foregroundStyle(PrismColors.textSecondary)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(node.nodeName)
                                        .font(PrismTypography.callout.weight(.medium))
                                        .foregroundStyle(PrismColors.textPrimary)
                                    PrismBadgePill(
                                        text: node.source.displayLabel,
                                        textColor: PrismColors.statusNeutralText,
                                        bgTint: .secondary
                                    )
                                    if node.pairingOpen {
                                        PrismBadgePill(
                                            text: L("等待配对"),
                                            textColor: PrismColors.statusSafeText,
                                            bgTint: .green
                                        )
                                    }
                                }
                                Text(verbatim: node.hostPort)
                                    .font(PrismTypography.monospaced(10.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                            Spacer()
                            Button(L("配对…")) {
                                ui.preselectedDiscoveredNode = node
                                ui.isPairSheetPresented = true
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
                    }
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, PrismSpacing.small)
            }

            SettingsCardDivider()

            bindInterfaceRow

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "arrow.triangle.2.circlepath",
                symbolColor: .secondary,
                title: L("多节点同步策略"),
                subtitle: config.syncMode == .incrementalMirror
                    ? L("增量镜像：离线时仍可检索本地缓存会话")
                    : L("实时查询：按需向在线节点拉取摘要"),
                selection: $config.syncMode
            ) {
                Text(L("增量镜像（推荐）")).tag(AISessionSyncMode.incrementalMirror)
                Text(L("仅实时查询")).tag(AISessionSyncMode.liveQueryOnly)
            }
            .onChange(of: config.syncMode) {
                controller.applyConfig(config)
            }

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "clock.arrow.circlepath",
                symbolColor: .secondary,
                title: L("自动同步间隔"),
                selection: $config.autoSyncIntervalMinutes
            ) {
                Text(L("5 分钟")).tag(5)
                Text(L("15 分钟")).tag(15)
                Text(L("30 分钟")).tag(30)
                Text(L("60 分钟")).tag(60)
                Text(L("仅手动")).tag(0)
            }
            .onChange(of: config.autoSyncIntervalMinutes) {
                controller.applyConfig(config)
            }

            SettingsCardDivider()

            if config.pairedNodes.isEmpty {
                SettingsRow(
                    symbol: "desktopcomputer",
                    title: L("暂无已关联节点"),
                    subtitle: L("在其他 Mac、Windows 或 Linux 上运行 prism-node pair 获取配对码")
                ) {
                    Button(L("关联子节点…")) {
                        ui.preselectedDiscoveredNode = nil
                        ui.isPairSheetPresented = true
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            } else {
                ForEach(Array(config.pairedNodes.enumerated()), id: \.element.id) { index, node in
                    if index > 0 { SettingsCardDivider() }
                    pairedNodeRow(node)
                }
            }
        }
    }

    private func pairedNodeRow(_ node: PairedSessionNode) -> some View {
        let runtime = controller.nodeStates[node.nodeID]
        let isOnline = runtime?.online == true
        let isSyncing = runtime?.syncing == true
        let statusText: String = {
            if isSyncing { return L("同步中…") }
            if isOnline { return L("在线") }
            return L("离线缓存")
        }()
        let lastSyncText: String = {
            guard let ms = node.lastSyncedAtMs, ms > 0 else { return L("尚未同步") }
            let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
            let rel = Self.relativeDateFormatter.withLock { $0.localizedString(for: date, relativeTo: Date()) }
            return L("上次同步 %@", rel)
        }()

        return SettingsRow(
            symbol: platformSymbol(node.platform),
            symbolColor: isOnline ? .green : .orange,
            title: "\(node.nodeName) (\(node.platform))",
            subtitle: "\(node.hostPort) · \(L("%ld 条缓存", node.cachedSessionCount)) · \(lastSyncText)"
        ) {
            HStack(spacing: 6) {
                SettingsStatusPill(
                    text: statusText,
                    dotColor: isOnline ? .green : .orange,
                    tint: isOnline ? PrismColors.statusSafeText : PrismColors.statusCheckText
                )

                Button(L("同步")) {
                    Task { await controller.syncNode(node) }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(isSyncing)

                Button {
                    controller.removePairedNode(node.nodeID)
                } label: {
                    Image(systemName: "link.badge.minus")
                        .font(.system(size: 11))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("解除关联"))
                .accessibilityLabel(L("解除关联"))
            }
        }
    }

    // MARK: - Card 4: Data Sources & Privacy Redaction

    private var sourcesAndPrivacyCard: some View {
        SettingsCard(title: L("采集数据源与隐私脱敏")) {
            SettingsToggleRow(
                symbol: "square.stack.3d.down.right",
                symbolColor: .teal,
                title: L("编排器会话自动去重"),
                subtitle: L("自动合并 T3 Code / Alma 与底层 Codex / Claude 重复会话，保留更完整回合"),
                isOn: $config.deduplicateOrchestrators
            )
            .onChange(of: config.deduplicateOrchestrators) {
                controller.applyConfig(config)
            }

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "lock.shield.fill",
                symbolColor: .green,
                title: L("自动脱敏 API Key 与密钥"),
                subtitle: L("入库与同步前自动遮蔽 sk-、ghp_、AKIA、Bearer Token 与常见密码字段"),
                isOn: $config.redactSecrets
            )
            .onChange(of: config.redactSecrets) {
                controller.applyConfig(config)
            }

            SettingsCardDivider()

            SettingsRow(
                symbol: "arrow.triangle.2.circlepath.circle",
                symbolColor: .blue,
                title: L("重建本地索引"),
                subtitle: L("强制重新扫描本机全部会话并清理失效缓存")
            ) {
                Button(controller.isSyncing ? L("同步中…") : L("重建本地索引")) {
                    Task { await controller.refreshLocalAndQuery(forceFullRescan: true) }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(controller.isSyncing)
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 8) {
                Text(L("已启用的 AI 编程工具"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 6
                ) {
                    ForEach(allToolIDs, id: \.self) { toolID in
                        toolToggleChip(toolID)
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("自定义会话目录"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    Button(L("选择目录…")) {
                        pickDirectory { path in
                            let name = (path as NSString).lastPathComponent
                            let source = AISessionCustomSource(
                                id: UUID().uuidString,
                                name: name.isEmpty ? path : name,
                                directoryPath: path,
                                enabled: true
                            )
                            config.customSources.append(source)
                            controller.applyConfig(config)
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                if config.customSources.isEmpty {
                    Text(L("尚未添加额外目录（用于 Aider 等自定义位置日志）"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                } else {
                    ForEach(Array(config.customSources.enumerated()), id: \.element.id) { index, source in
                        HStack(spacing: 8) {
                            Toggle("", isOn: $config.customSources[index].enabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .onChange(of: config.customSources[index].enabled) {
                                    controller.applyConfig(config)
                                }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.name)
                                    .font(PrismTypography.callout.weight(.medium))
                                    .foregroundStyle(PrismColors.textPrimary)
                                Text(verbatim: source.directoryPath)
                                    .font(PrismTypography.monospaced(10.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                config.customSources.removeAll { $0.id == source.id }
                                controller.applyConfig(config)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .buttonStyle(.prism(.quiet, size: .small, width: .square))
                            .help(L("移除"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 8) {
                Text(L("排除路径前缀"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                HStack(spacing: 8) {
                    TextField(L("例如 /Users/name/private-repo"), text: $ui.newExcludedPath)
                        .textFieldStyle(.roundedBorder)
                        .font(PrismTypography.monospaced(11.5))

                    Button(L("添加")) {
                        let trimmed = ui.newExcludedPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !config.excludedPathPrefixes.contains(trimmed) else { return }
                        config.excludedPathPrefixes.append(trimmed)
                        ui.newExcludedPath = ""
                        controller.applyConfig(config)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(ui.newExcludedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(L("浏览…")) {
                        pickDirectory { path in
                            if !config.excludedPathPrefixes.contains(path) {
                                config.excludedPathPrefixes.append(path)
                                controller.applyConfig(config)
                            }
                        }
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }

                if !config.excludedPathPrefixes.isEmpty {
                    ForEach(config.excludedPathPrefixes, id: \.self) { prefix in
                        HStack(spacing: 8) {
                            Image(systemName: "nosign")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PrismColors.textTertiary)
                            Text(verbatim: prefix)
                                .font(PrismTypography.monospaced(10.5))
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                config.excludedPathPrefixes.removeAll { $0 == prefix }
                                controller.applyConfig(config)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .buttonStyle(.prism(.quiet, size: .small, width: .square))
                            .help(L("移除"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)
        }
    }

    private func toolToggleChip(_ toolID: String) -> some View {
        let stat = controller.toolStats.first { $0.tool == toolID }
        let isEnabled = config.enabledTools.contains(toolID)
        let title = stat?.displayName ?? AISessionToolCatalog.displayName(for: toolID)
        let count = stat?.sessionCount ?? 0

        return HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { config.enabledTools.contains(toolID) },
                set: { enabled in
                    if enabled {
                        if !config.enabledTools.contains(toolID) {
                            config.enabledTools.append(toolID)
                        }
                    } else {
                        config.enabledTools.removeAll { $0 == toolID }
                    }
                    controller.applyConfig(config)
                }
            )) {
                HStack(spacing: 6) {
                    Image(systemName: AISessionToolCatalog.symbolName(for: toolID))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isEnabled ? PrismColors.textPrimary : PrismColors.textTertiary)
                        .frame(width: 14)
                    Text(title)
                        .font(PrismTypography.callout)
                        .foregroundStyle(isEnabled ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .lineLimit(1)
                }
            }
            .toggleStyle(.checkbox)

            Spacer(minLength: 4)

            if count > 0 {
                Text("\(count)")
                    .font(PrismTypography.numbers(10.5, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: PrismRadius.sm).fill(PrismColors.fillSecondary))
    }

    // MARK: - Helpers

    private func copyString(_ value: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        controller.showToast(toast, symbol: "doc.on.doc")
    }

    private func pickDirectory(onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            onPick(url.path)
        }
    }

    private func platformSymbol(_ platform: String) -> String {
        switch platform.lowercased() {
        case "windows": return "pc"
        case "linux": return "server.rack"
        default: return "laptopcomputer"
        }
    }
}
