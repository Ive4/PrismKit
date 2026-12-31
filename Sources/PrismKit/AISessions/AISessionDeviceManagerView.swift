// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionDeviceManagerUIState: ObservableObject {
    @Published var workerPairError: String? = nil
}

struct AISessionDeviceManagerView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    let onOpenPairSheet: (DiscoveredSessionNode?) -> Void
    let onOpenNetworkSettings: () -> Void
    let onViewDeviceSessions: (String) -> Void

    @StateObject private var ui = AISessionDeviceManagerUIState()

    private var offlineRemoteCount: Int {
        config.pairedNodes.filter { $0.enabled && controller.nodeStates[$0.nodeID]?.connectionStatus == .offline }.count
    }

    private var firstOfflineNode: PairedSessionNode? {
        config.pairedNodes.first { $0.enabled && controller.nodeStates[$0.nodeID]?.connectionStatus == .offline }
    }

    private var boundInterfaceSummary: String {
        let trimmed = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L("自动（全部网卡）") }
        if case .success(let info) = AISessionDiscovery.resolveInterface(named: trimmed, in: controller.availableInterfaces),
           let info {
            return "\(info.name) · \(info.ipv4)"
        }
        return L("%@ · 当前离线", trimmed)
    }

    private var activeGatewayPort: Int {
        controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHubPageHeader(
                title: L("设备"),
                subtitle: L("PrismSessionSync v1 · Ed25519 签名请求 · Tailscale / 局域网直连")
            ) {
                Button {
                    onOpenPairSheet(nil)
                } label: {
                    Label(L("配对新设备"), systemImage: "plus")
                }
                .buttonStyle(.prism(.primary, size: .regular))
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    if let firstOff = firstOfflineNode {
                        AIHubBanner(
                            tone: .check,
                            symbol: "exclamationmark.triangle",
                            title: offlineRemoteCount == 1
                                ? L("%@ 当前离线", firstOff.nodeName)
                                : L("%ld 台设备当前离线", offlineRemoteCount),
                            subtitle: L("离线设备的会话显示为本地缓存，恢复连接后自动增量同步。")
                        )
                    }

                    localRoleCard
                    pairedDevicesCard
                    discoveryCard
                }
                .padding(.horizontal, 28)
                .padding(.top, 2)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(PrismColors.surfaceBase)
        .onAppear {
            controller.refreshAvailableInterfaces()
            Task { await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true) }
        }
        .onChange(of: config.roleMode) {
            ui.workerPairError = nil
        }
    }

    // MARK: - Local Role Card

    private var localRoleCard: some View {
        let localName = AISessionAdapters.defaultLocalNodeName()
        return AIHubCard {
            AIHubCardHeader(title: L("本机角色"), subtitle: localName)

            HStack(spacing: 8) {
                roleOptionCard(
                    role: .workerNode,
                    title: L("节点"),
                    subtitle: L("只被主控拉取；不汇聚、不开本地网关")
                )
                roleOptionCard(
                    role: .masterHub,
                    title: L("主控"),
                    subtitle: L("汇聚所有节点的会话，提供本地检索网关")
                )
                roleOptionCard(
                    role: .multiMaster,
                    title: L("多主"),
                    subtitle: L("既被拉取也主动拉取，适合两台主力机互备")
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if config.roleMode == .multiMaster {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                AIHubSettingRow(
                    title: L("转发远端会话"),
                    subtitle: L("把从其他设备收到的会话再提供给对端；按上一跳过滤，不会回声")
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.relayRemoteSessions },
                        set: { newValue in
                            config.relayRemoteSessions = newValue
                            controller.applyConfig(config)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                }
            }

            if config.roleMode == .workerNode || config.roleMode == .multiMaster {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                workerPairingStrip
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
            AIHubSettingRow(
                title: L("端口与网卡"),
                subtitle: L("节点 :%ld · 网关 127.0.0.1:%ld · 绑定 %@", config.workerPort, activeGatewayPort, boundInterfaceSummary),
                monospacedSubtitle: true
            ) {
                Button(L("更改 ›")) {
                    onOpenNetworkSettings()
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        }
    }

    private func roleOptionCard(role: AISessionRoleMode, title: String, subtitle: String) -> some View {
        let selected = config.roleMode == role
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            guard config.roleMode != role else { return }
            config.roleMode = role
            ui.workerPairError = nil
            controller.applyConfig(config)
            controller.showToast(L("本机角色已切换为「%@」", title), symbol: "network")
        } label: {
            HoverReader { hovering in
                HStack(alignment: .top, spacing: 9) {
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
                    .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(PrismColors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(shape.fill(selected ? PrismColors.surfaceCard : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase)))
                .overlay(
                    shape.strokeBorder(selected ? PrismColors.actionPrimary : (hovering ? PrismColors.borderStrong : PrismColors.borderSubtle), lineWidth: selected ? 1.25 : 0.75)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var workerPairingStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("允许其他主控配对本机"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                    if let code = controller.activeWorkerPairCode, !code.isEmpty {
                        HStack(spacing: 6) {
                            Text(L("当前 6 位配对码"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textSecondary)
                            Text(verbatim: code)
                                .font(PrismTypography.monospaced(13, weight: .bold))
                                .tracking(2)
                                .foregroundStyle(PrismColors.textPrimary)
                                .textSelection(.enabled)
                            PrismBadgePill(
                                text: L("5 分钟有效"),
                                textColor: PrismColors.statusSafeText,
                                bgTint: .green
                            )
                        }
                    } else {
                        Text(L("生成 5 分钟有效的 6 位配对码与 Ed25519 配对 URI"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if let uri = controller.activeWorkerPairURI, !uri.isEmpty {
                    Button(L("复制 URI")) {
                        AIHubFormatter.copy(uri)
                        controller.showToast(L("已复制配对 URI"), symbol: "doc.on.doc")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                Button(controller.activeWorkerPairCode == nil ? L("生成配对码") : L("重新生成")) {
                    do {
                        ui.workerPairError = nil
                        try controller.generateWorkerPairingTicket()
                    } catch {
                        ui.workerPairError = error.localizedDescription
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            if let err = ui.workerPairError, !err.isEmpty {
                AIHubBanner(tone: .check, symbol: "exclamationmark.triangle", title: L("生成配对码失败"), subtitle: err)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Paired Devices Card

    private var pairedDevicesCard: some View {
        let syncLabel: String = {
            switch config.autoSyncIntervalMinutes {
            case 0: return L("仅手动")
            default: return L("每 %ld 分钟", config.autoSyncIntervalMinutes)
            }
        }()
        return AIHubCard {
            AIHubCardHeader(
                title: L("已配对"),
                subtitle: L("%ld 台 · %@ · %@", config.pairedNodes.count, config.syncMode.title, syncLabel)
            ) {
                Button {
                    Task { await controller.syncAllNodes() }
                } label: {
                    HStack(spacing: 4) {
                        if controller.isSyncing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(L("全部同步"))
                    }
                }
                .buttonStyle(.prism(.quiet, size: .small))
                .disabled(controller.isSyncing)
            }

            if config.pairedNodes.isEmpty {
                AIHubEmptyState(
                    symbol: "laptopcomputer.and.iphone",
                    title: L("尚未配对远端设备"),
                    subtitle: L("点击右上角「配对新设备」，或开启下方附近设备扫描")
                )
                .frame(minHeight: 140)
            } else {
                ForEach(Array(config.pairedNodes.enumerated()), id: \.element.nodeID) { idx, node in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    pairedDeviceRow(node)
                }
            }
        }
    }

    private func pairedDeviceRow(_ node: PairedSessionNode) -> some View {
        let runtime = controller.nodeStates[node.nodeID]
        let status = runtime?.connectionStatus ?? .checking
        let syncing = runtime?.syncing == true
        let statusText: String = {
            if !node.enabled { return L("已暂停") }
            switch status {
            case .online: return L("在线")
            case .checking: return L("检测中…")
            case .offline: return L("离线缓存")
            }
        }()
        let statusTextColor: Color = (!node.enabled || status != .online) ? PrismColors.statusNeutralText : PrismColors.statusSafeText
        let statusBgTint: Color = (!node.enabled || status != .online) ? .secondary : .green
        let lastSync = AIHubFormatter.relativeString(fromMs: node.lastSyncedAtMs ?? 0)
        return HStack(spacing: 14) {
            AIHubOSIconBox(symbol: AIHubFormatter.platformSymbol(node.platform))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(node.nodeName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    PrismBadgePill(
                        text: statusText,
                        symbol: "circle.fill",
                        textColor: statusTextColor,
                        bgTint: statusBgTint
                    )
                }
                Text(verbatim: "\(AIHubFormatter.platformLabel(node.platform)) · \(node.hostPort)")
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if node.enabled, !syncing, let err = runtime?.lastError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .lineLimit(2)
                        .help(err)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .opacity(node.enabled ? 1 : 0.55)

            VStack(alignment: .trailing, spacing: 1) {
                Text("\(node.cachedSessionCount)")
                    .font(PrismTypography.numbers(12.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                Text(L("条会话"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(PrismColors.textTertiary)
            }
            .frame(minWidth: 56, alignment: .trailing)
            .opacity(node.enabled ? 1 : 0.55)

            VStack(alignment: .trailing, spacing: 1) {
                let syncLabelText: String = {
                    guard syncing else { return lastSync }
                    switch runtime?.syncPhase {
                    case "summaries":
                        let count = runtime?.syncedCount ?? 0
                        return count > 0 ? L("同步索引 %ld…", count) : L("同步索引…")
                    case "turns":
                        let rem = runtime?.pendingTurns ?? 0
                        return rem > 0 ? L("补全内容 · 剩 %ld…", rem) : L("补全内容…")
                    default:
                        return L("同步中…")
                    }
                }()
                HStack(spacing: 4) {
                    if syncing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                    }
                    Text(syncLabelText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                }
                Text(L("上次同步"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(PrismColors.textTertiary)
            }
            .frame(minWidth: 68, alignment: .trailing)
            .opacity(node.enabled ? 1 : 0.55)

            Toggle("", isOn: Binding(
                get: { node.enabled },
                set: { controller.setNodeEnabled(node.nodeID, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(PrismColors.statusSafeText)
            .help(node.enabled ? L("暂停同步") : L("启用同步"))

            Menu {
                Button(L("立即同步此设备")) {
                    Task { await controller.syncNode(node) }
                }
                .disabled(!node.enabled || syncing)

                Button(L("只看此设备的会话")) {
                    onViewDeviceSessions(node.nodeID)
                }

                Button(L("复制指纹")) {
                    AIHubFormatter.copy(node.fingerprint)
                    controller.showToast(L("已复制指纹"), symbol: "doc.on.doc")
                }

                Divider()

                Button(role: .destructive) {
                    controller.removePairedNode(node.nodeID)
                } label: {
                    Text(L("取消配对…"))
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismColors.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26)
            .accessibilityLabel(L("更多操作"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    // MARK: - Opt-in Nearby Discovery Card

    private var discoveryCard: some View {
        let scanning = controller.isDiscoveryScanning
        let nearby = controller.nearbyUnpairedNodes
        return AIHubCard {
            AIHubCardHeader(
                title: L("附近设备"),
                subtitle: scanning
                    ? L("正在局域网广播并探测 Tailscale 节点…")
                    : L("扫描关闭时不打开 UDP 端口，也不探测 Tailscale"),
                showBottomDivider: scanning
            ) {
                HStack(spacing: 8) {
                    if scanning {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                    }
                    Text(L("扫描"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                    Toggle("", isOn: Binding(
                        get: { controller.isDiscoveryScanning },
                        set: { controller.setDiscoveryScanning($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                }
            }

            if scanning {
                if nearby.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.mini)
                        Text(L("正在探测附近节点，请确认对方设备已启动 PrismKit 或 prism-node…"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                        Spacer()
                        Button(L("重新探测")) {
                            controller.triggerDiscoveryRescan()
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else {
                    ForEach(Array(nearby.enumerated()), id: \.element.id) { idx, node in
                        if idx > 0 {
                            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        }
                        HStack(spacing: 14) {
                            AIHubOSIconBox(symbol: AIHubFormatter.platformSymbol(node.platform))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(node.nodeName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(PrismColors.textPrimary)
                                Text(verbatim: "\(node.hostPort) · \(node.source.displayLabel)")
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            if node.pairingOpen {
                                Button(L("配对")) {
                                    onOpenPairSheet(node)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            } else {
                                Text(L("对方未开启配对"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                }
            }
        }
    }
}
