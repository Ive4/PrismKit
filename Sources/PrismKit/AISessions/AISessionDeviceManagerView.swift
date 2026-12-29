// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionDeviceManagerUIState: ObservableObject {
    @Published var expandedDiscoveryID: String? = nil
    @Published var discoveryCodeDraft: String = ""
    @Published var discoveryPairingID: String? = nil
    @Published var discoveryError: String? = nil
    @Published var isManualExpanded: Bool = false
    @Published var manualURI: String = ""
    @Published var manualCode: String = ""
    @Published var isManualPairing: Bool = false
    @Published var manualError: String? = nil
    @Published var workerPairError: String? = nil
}

struct AISessionDeviceManagerView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    let onBackToSessions: () -> Void
    let onOpenNetworkSettings: () -> Void

    @StateObject private var ui = AISessionDeviceManagerUIState()

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                pageHeader
                    .padding(.bottom, PrismSpacing.xxSmall)

                registeredDevicesCard
                discoveryCard
                manualPairingCard
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, PrismSpacing.xLarge)
            .padding(.top, PrismSpacing.large)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity)
        }
        .background(PrismColors.surfaceBase)
        .onAppear {
            controller.refreshAvailableInterfaces()
        }
        .onChange(of: config.roleMode) {
            ui.workerPairError = nil
        }
    }

    // MARK: - Borderless Header

    private var pageHeader: some View {
        HStack(alignment: .top, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(L("设备管理"))
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)

                Text(L("专注已注册节点与服务发现配对；节点角色与绑定网卡统一收口至「设置 → 同步与网络」"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: PrismSpacing.small)

            HStack(spacing: PrismSpacing.xSmall) {
                Button(action: onBackToSessions) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L("返回会话"))
                    }
                }
                .buttonStyle(.prism(.quiet, size: .regular))

                Button {
                    Task { await controller.syncAllNodes() }
                } label: {
                    HStack(spacing: 5) {
                        if controller.isSyncing {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(L("同步全部"))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .disabled(controller.isSyncing)
            }
        }
    }

    // MARK: - Card 1: This Mac & Registered Devices

    private var registeredDevicesCard: some View {
        SettingsCard {
            cardHeaderRow {
                Text(L("本机与已注册设备"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                PrismBadgePill(
                    text: L("%ld 台", config.pairedNodes.count + 1),
                    textColor: PrismColors.statusNeutralText,
                    bgTint: .secondary,
                    monospacedDigits: true
                )
            }

            SettingsCardDivider()

            localDeviceRow

            if config.roleMode == .workerNode {
                localWorkerStrip
            }

            ForEach(config.pairedNodes) { node in
                SettingsCardDivider()
                registeredNodeRow(node)
            }
        }
    }

    private var localDeviceRow: some View {
        let port = controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
        let roleIsMaster = config.roleMode == .masterHub
        let trimmedBound = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: PrismSpacing.small) {
            deviceIconBox(symbol: "laptopcomputer")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(AISessionAdapters.defaultLocalNodeName())
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)

                    PrismBadgePill(
                        text: L("本机"),
                        textColor: PrismColors.statusNeutralText,
                        bgTint: .secondary
                    )

                    PrismBadgePill(
                        text: config.roleMode.title,
                        textColor: roleIsMaster ? PrismColors.statusSafeText : PrismColors.statusInfoText,
                        bgTint: roleIsMaster ? .green : .blue
                    )

                    if !trimmedBound.isEmpty {
                        let resolved = AISessionDiscovery.resolveInterface(named: trimmedBound, in: controller.availableInterfaces)
                        if case .success(let info) = resolved, let info {
                            let isDegraded = !info.isUp || info.isLinkLocal
                            PrismBadgePill(
                                text: "\(info.name) · \(info.ipv4)",
                                textColor: isDegraded
                                    ? PrismColors.statusCheckText
                                    : (info.isTailscale ? PrismColors.statusSafeText : PrismColors.statusInfoText),
                                bgTint: isDegraded ? .orange : (info.isTailscale ? .green : .blue),
                                monospacedDigits: true
                            )
                        } else {
                            PrismBadgePill(
                                text: L("%@ · 当前离线", trimmedBound),
                                textColor: PrismColors.statusCheckText,
                                bgTint: .orange
                            )
                        }
                    } else {
                        PrismBadgePill(
                            text: L("自动（全部网卡）"),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                    }

                    PrismBadgePill(
                        text: syncIntervalLabel,
                        textColor: PrismColors.statusNeutralText,
                        bgTint: .secondary
                    )
                }

                Text(verbatim: "127.0.0.1:\(port) · \(L("%ld 条本机会话", controller.localSessionCount))")
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button(L("角色与网络 ›")) {
                onOpenNetworkSettings()
            }
            .buttonStyle(.prism(.quiet, size: .small))
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
    }

    private var syncIntervalLabel: String {
        switch config.autoSyncIntervalMinutes {
        case 0: return L("仅手动")
        case 5: return L("5 分钟")
        case 15: return L("15 分钟")
        case 30: return L("30 分钟")
        case 60: return L("60 分钟")
        default: return L("%ld 分钟", config.autoSyncIntervalMinutes)
        }
    }

    private var localWorkerStrip: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text(L("工作节点模式已开启"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text("·")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("监听端口"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.textSecondary)
                    Text(verbatim: ":\(config.workerPort)")
                        .font(PrismTypography.monospaced(11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)

                    if let pairCode = controller.activeWorkerPairCode, !pairCode.isEmpty {
                        Text("·")
                            .font(.system(size: 12))
                            .foregroundStyle(PrismColors.textTertiary)
                        Text(L("当前配对码"))
                            .font(.system(size: 12))
                            .foregroundStyle(PrismColors.textSecondary)
                        Text(verbatim: pairCode)
                            .font(PrismTypography.monospaced(12, weight: .bold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                    }
                }
                .lineLimit(1)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Button(L("生成 5 分钟配对码")) {
                        do {
                            ui.workerPairError = nil
                            try controller.generateWorkerPairingTicket()
                        } catch {
                            ui.workerPairError = error.localizedDescription
                        }
                    }
                    .buttonStyle(.prism(.primary, size: .small))

                    if let pairURI = controller.activeWorkerPairURI, !pairURI.isEmpty {
                        Button(L("复制 URI")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(pairURI, forType: .string)
                            controller.showToast(L("已复制配对 URI"), symbol: "doc.on.doc")
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
            }

            if let error = ui.workerPairError {
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("生成配对码失败"),
                    detail: error
                )
            }
        }
        .padding(.horizontal, PrismSpacing.small)
        .padding(.vertical, 9)
        .background(shape.fill(PrismColors.surfaceBase))
        .overlay(
            shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .padding(.leading, 62)
        .padding(.trailing, PrismSpacing.medium)
        .padding(.bottom, PrismSpacing.small)
    }

    private func registeredNodeRow(_ node: PairedSessionNode) -> some View {
        let runtime = controller.nodeStates[node.nodeID]
        let isOnline = runtime?.online == true
        let isNodeSyncing = runtime?.syncing == true
        let statusPill = nodeStatusBadge(enabled: node.enabled, online: isOnline)
        let lastSyncText = AISessionDeviceDateFormatter.relativeString(fromMs: node.lastSyncedAtMs)

        return HStack(spacing: PrismSpacing.small) {
            deviceIconBox(symbol: platformSymbol(node.platform))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(node.nodeName)
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)

                    PrismBadgePill(
                        text: statusPill.text,
                        textColor: statusPill.textColor,
                        bgTint: statusPill.bgTint
                    )
                }

                Text(verbatim: "\(node.hostPort) · \(L("%ld 条缓存", node.cachedSessionCount)) · \(L("上次同步 %@", lastSyncText))")
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: PrismSpacing.xSmall) {
                Button {
                    Task { await controller.syncNode(node) }
                } label: {
                    HStack(spacing: 4) {
                        if isNodeSyncing {
                            ProgressView().controlSize(.mini)
                        }
                        Text(L("同步"))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(!node.enabled || isNodeSyncing)

                Toggle("", isOn: Binding(
                    get: { node.enabled },
                    set: { controller.setNodeEnabled(node.nodeID, enabled: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
                .help(node.enabled ? L("暂停同步") : L("启用同步"))
                .accessibilityLabel(L("启用或暂停同步"))

                Button(L("解除关联")) {
                    controller.removePairedNode(node.nodeID)
                }
                .buttonStyle(QuietDestructiveButtonStyle())
            }
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
    }

    private func nodeStatusBadge(enabled: Bool, online: Bool) -> (text: String, textColor: Color, bgTint: Color) {
        if !enabled {
            return (L("已暂停"), PrismColors.statusNeutralText, .secondary)
        }
        if online {
            return (L("在线"), PrismColors.statusSafeText, .green)
        }
        return (L("离线缓存"), PrismColors.statusCheckText, .orange)
    }

    // MARK: - Card 2: Service Discovery (Bluetooth-Style Toggle)

    private var discoveryCard: some View {
        let nearby = controller.nearbyUnpairedNodes
        return SettingsCard {
            cardHeaderRow {
                HStack(spacing: PrismSpacing.xSmall) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(controller.isDiscoveryScanning ? PrismColors.statusSafeText : PrismColors.textSecondary)
                    Text(L("服务发现"))
                        .font(PrismTypography.headline)
                        .foregroundStyle(PrismColors.textPrimary)
                }
            } trailing: {
                HStack(spacing: 10) {
                    if controller.isDiscoveryScanning {
                        Button {
                            controller.triggerDiscoveryRescan()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(L("重新探测"))
                            }
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }

                    Text(controller.isDiscoveryScanning ? L("正在扫描") : L("已关闭"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(controller.isDiscoveryScanning ? PrismColors.statusSafeText : PrismColors.textTertiary)

                    Toggle("", isOn: Binding(
                        get: { controller.isDiscoveryScanning },
                        set: { enabled in
                            controller.setDiscoveryScanning(enabled)
                            if !enabled {
                                ui.expandedDiscoveryID = nil
                                ui.discoveryCodeDraft = ""
                                ui.discoveryError = nil
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                    .accessibilityLabel(L("开启服务发现扫描"))
                }
            }

            SettingsCardDivider()

            if !controller.isDiscoveryScanning {
                HStack(spacing: PrismSpacing.small) {
                    deviceIconBox(symbol: "antenna.radiowaves.left.and.right", tint: PrismColors.textTertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("已关闭服务发现，不进行任何后台探测"))
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("仅管理上方已注册设备。开启右上角开关后，将自动扫描局域网（Bonjour / UDP :37226）与 Tailscale 在线节点。"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, 20)
            } else if nearby.isEmpty {
                HStack(spacing: PrismSpacing.small) {
                    deviceIconBox(symbol: "antenna.radiowaves.left.and.right", tint: PrismColors.textSecondary)
                    ProgressView()
                        .controlSize(.mini)
                    Text(L("正在探测附近节点，请确认目标设备已启动 PrismNode…"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, 20)
            } else {
                ForEach(Array(nearby.enumerated()), id: \.element.id) { index, node in
                    if index > 0 {
                        SettingsCardDivider()
                    }
                    discoveredNodeRow(node)
                }
            }
        }
    }

    private func discoveredNodeRow(_ node: DiscoveredSessionNode) -> some View {
        let isExpanded = ui.expandedDiscoveryID == node.id
        let isPairingThis = ui.discoveryPairingID == node.id
        let codeDigits = ui.discoveryCodeDraft

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PrismSpacing.small) {
                deviceIconBox(symbol: platformSymbol(node.platform))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(node.nodeName)
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)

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

                        if node.source == .lan && !node.allowLAN {
                            PrismBadgePill(
                                text: L("需开启局域网访问"),
                                textColor: PrismColors.statusCheckText,
                                bgTint: .orange
                            )
                        }
                    }

                    Text(verbatim: "\(node.hostPort) · \(node.platform)")
                        .font(PrismTypography.monospaced(11))
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                Button(isExpanded ? L("收起") : L("配对")) {
                    if isExpanded {
                        ui.expandedDiscoveryID = nil
                        ui.discoveryCodeDraft = ""
                        ui.discoveryError = nil
                    } else {
                        ui.expandedDiscoveryID = node.id
                        ui.discoveryCodeDraft = ""
                        ui.discoveryError = nil
                    }
                }
                .buttonStyle(.prism(isExpanded ? .secondary : .primary, size: .small))
                .disabled(isPairingThis)
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)

            if isExpanded {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
                    HStack(spacing: 10) {
                        Text(L("输入目标设备显示的 6 位配对码"))
                            .font(PrismTypography.callout.weight(.medium))
                            .foregroundStyle(PrismColors.textSecondary)

                        TextField("000000", text: Binding(
                            get: { ui.discoveryCodeDraft },
                            set: { raw in
                                let digits = raw.filter(\.isNumber)
                                ui.discoveryCodeDraft = String(digits.prefix(6))
                                ui.discoveryError = nil
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(PrismTypography.monospaced(13, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .multilineTextAlignment(.center)
                        .frame(width: 116, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(PrismColors.surfaceCard)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                        )
                        .onSubmit {
                            submitDiscoveryPair(node)
                        }

                        Button {
                            submitDiscoveryPair(node)
                        } label: {
                            HStack(spacing: 5) {
                                if isPairingThis {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L("确认配对"))
                            }
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                        .disabled(isPairingThis || codeDigits.count != 6)

                        Spacer(minLength: 0)
                    }

                    if let error = ui.discoveryError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("配对失败"),
                            detail: error
                        )
                    }
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.vertical, 10)
                .background(shape.fill(PrismColors.surfaceBase))
                .overlay(
                    shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .padding(.leading, 62)
                .padding(.trailing, PrismSpacing.medium)
                .padding(.bottom, PrismSpacing.small)
            }
        }
    }

    private func submitDiscoveryPair(_ node: DiscoveredSessionNode) {
        let code = ui.discoveryCodeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6 else {
            ui.discoveryError = L("请输入 6 位数字配对码")
            return
        }
        ui.discoveryPairingID = node.id
        ui.discoveryError = nil

        Task {
            do {
                _ = try await controller.pairDiscoveredNode(node, code: code)
                ui.expandedDiscoveryID = nil
                ui.discoveryCodeDraft = ""
                ui.discoveryError = nil
            } catch {
                ui.discoveryError = error.localizedDescription
            }
            ui.discoveryPairingID = nil
        }
    }

    // MARK: - Card 3: Manual Pairing (Collapsed by Default)

    private var manualPairingCard: some View {
        SettingsCard {
            Button {
                ui.isManualExpanded.toggle()
            } label: {
                cardHeaderRow {
                    Text(L("手动关联（通过配对 URI 或 IP 地址）"))
                        .font(PrismTypography.headline)
                        .foregroundStyle(PrismColors.textPrimary)
                } trailing: {
                    Image(systemName: ui.isManualExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismColors.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("手动关联（通过配对 URI 或 IP 地址）"))

            if ui.isManualExpanded {
                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: PrismSpacing.xSmall) {
                        TextField(L("prism-node://pair?... 或 100.x.y.z:37225"), text: $ui.manualURI)
                            .textFieldStyle(.plain)
                            .font(PrismTypography.monospaced(12))
                            .foregroundStyle(PrismColors.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                    .fill(PrismColors.surfaceBase)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                    .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                            )

                        Button(L("粘贴")) {
                            if let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                                ui.manualURI = pasted
                                ui.manualError = nil
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }

                    HStack(spacing: PrismSpacing.xSmall) {
                        Text(L("6 位配对码"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)

                        TextField(L("可留空"), text: Binding(
                            get: { ui.manualCode },
                            set: { raw in
                                let digits = raw.filter(\.isNumber)
                                ui.manualCode = String(digits.prefix(6))
                                ui.manualError = nil
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(PrismTypography.monospaced(13, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .multilineTextAlignment(.center)
                        .frame(width: 116, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(PrismColors.surfaceBase)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                        )

                        Spacer(minLength: PrismSpacing.xSmall)

                        Button {
                            submitManualPair()
                        } label: {
                            HStack(spacing: 5) {
                                if ui.isManualPairing {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L("关联并开始同步"))
                            }
                        }
                        .buttonStyle(.prism(.primary, size: .regular))
                        .disabled(ui.isManualPairing || ui.manualURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let error = ui.manualError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("配对失败"),
                            detail: error
                        )
                    }
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, 14)
            }
        }
    }

    private func submitManualPair() {
        let uriOrHost = ui.manualURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = ui.manualCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !uriOrHost.isEmpty else { return }

        ui.isManualPairing = true
        ui.manualError = nil

        Task {
            do {
                _ = try await controller.pairNode(uriOrHostPort: uriOrHost, code: code.isEmpty ? nil : code)
                ui.manualURI = ""
                ui.manualCode = ""
                ui.manualError = nil
                ui.isManualExpanded = false
            } catch {
                ui.manualError = error.localizedDescription
            }
            ui.isManualPairing = false
        }
    }

    // MARK: - Helpers

    private func cardHeaderRow<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: PrismSpacing.small) {
            leading()
            Spacer(minLength: PrismSpacing.small)
            trailing()
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
    }

    private func deviceIconBox(symbol: String, tint: Color = PrismColors.textPrimary) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 34, height: 34)
            .background(shape.fill(PrismColors.fillSecondary))
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
    }

    private func platformSymbol(_ platform: String) -> String {
        switch platform.lowercased() {
        case "windows": return "pc"
        case "linux": return "server.rack"
        default: return "laptopcomputer"
        }
    }
}

// MARK: - Quiet Destructive Pill Button (Zero @State)

private struct QuietDestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hovering in
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PrismColors.statusDangerText)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    (hovering || configuration.isPressed) ? PrismColors.statusDangerFill : Color.clear,
                    in: Capsule(style: .continuous)
                )
                .contentShape(Capsule(style: .continuous))
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

// MARK: - Relative Date Formatting Helper

private enum AISessionDeviceDateFormatter {
    private static let relative = Locked<RelativeDateTimeFormatter>({
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }())

    static func relativeString(fromMs ms: Int64?) -> String {
        guard let ms, ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return relative.withLock { $0.localizedString(for: date, relativeTo: Date()) }
    }
}
