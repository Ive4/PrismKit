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
}

struct AISessionDeviceManagerView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    let onBackToSessions: () -> Void
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = AISessionDeviceManagerUIState()

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                pageHeader
                    .padding(.bottom, PrismSpacing.xxSmall)

                registeredDevicesCard
                discoveryCard
                bindInterfaceCard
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
    }

    // MARK: - Borderless Header

    private var pageHeader: some View {
        HStack(alignment: .top, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(L("设备管理"))
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)

                Text(L("统一管理已注册节点与局域网 / Tailscale 服务发现（扫描默认关闭）"))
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
                            PrismBadgePill(
                                text: "\(info.name) · \(info.ipv4)",
                                textColor: info.isTailscale ? PrismColors.statusSafeText : PrismColors.statusInfoText,
                                bgTint: info.isTailscale ? .green : .blue,
                                monospacedDigits: true
                            )
                        } else {
                            PrismBadgePill(
                                text: L("%@ · 当前离线", trimmedBound),
                                textColor: PrismColors.statusCheckText,
                                bgTint: .orange
                            )
                        }
                    }
                }

                Text(verbatim: "127.0.0.1:\(port) · \(L("%ld 条本机会话", controller.localSessionCount))")
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button {
                onOpenSettings(.aiSessionsEnabled)
            } label: {
                HStack(spacing: 3) {
                    Text(L("切换角色"))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.prism(.quiet, size: .small))
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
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

    // MARK: - Card 3: Network Interface Binding (PrismNode-Style Radio Cards)

    private var bindInterfaceCard: some View {
        let trimmedBound = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        let ifaces = controller.availableInterfaces
        let selectedInfo = trimmedBound.isEmpty
            ? nil
            : ifaces.first(where: { $0.name.caseInsensitiveCompare(trimmedBound) == .orderedSame })
        let foundConfigured = trimmedBound.isEmpty || selectedInfo != nil
        let warningDetail: String? = {
            if config.roleMode == .workerNode, let err = controller.workerServerError, !trimmedBound.isEmpty {
                return err
            }
            if let info = selectedInfo {
                if !info.isUp {
                    return AISessionInterfaceBindError.interfaceDown(info.name).errorDescription
                }
                if info.isLinkLocal {
                    return AISessionInterfaceBindError.linkLocalOnly(info.name, info.ipv4).errorDescription
                }
            } else if !trimmedBound.isEmpty {
                return AISessionInterfaceBindError.notFound(trimmedBound).errorDescription
            }
            return nil
        }()

        return SettingsCard {
            cardHeaderRow {
                HStack(alignment: .top, spacing: PrismSpacing.xSmall) {
                    Image(systemName: "network")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(warningDetail != nil ? PrismColors.statusCheckText : PrismColors.textSecondary)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("绑定网卡"))
                            .font(PrismTypography.headline)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("指定监听、配对与服务发现使用的网卡（支持在多张 Tailscale / 局域网网卡间手动选择）"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } trailing: {
                Button {
                    controller.refreshAvailableInterfacesAndRebindIfNeeded()
                    controller.showToast(L("已刷新本机网卡列表"), symbol: "arrow.clockwise")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L("刷新网卡"))
                    }
                }
                .buttonStyle(.prism(.quiet, size: .small))
                .accessibilityLabel(L("刷新网卡列表"))
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 6) {
                bindInterfaceOptionRow(
                    selected: trimmedBound.isEmpty,
                    title: L("自动（全部网卡）"),
                    badgeText: "0.0.0.0",
                    badgeTextColor: PrismColors.statusNeutralText,
                    badgeBgTint: .secondary,
                    badgeMonospaced: true,
                    rightText: L("优先 Tailscale"),
                    rightMonospaced: false
                ) {
                    controller.selectBindInterface("")
                    if config.bindInterface != "" { config.bindInterface = "" }
                }

                ForEach(ifaces) { iface in
                    let badge = interfaceBadge(for: iface)
                    bindInterfaceOptionRow(
                        selected: !trimmedBound.isEmpty && trimmedBound.caseInsensitiveCompare(iface.name) == .orderedSame,
                        title: iface.titleLabel,
                        badgeText: badge.text,
                        badgeTextColor: badge.textColor,
                        badgeBgTint: badge.bgTint,
                        badgeMonospaced: false,
                        rightText: iface.ipv4,
                        rightMonospaced: true
                    ) {
                        controller.selectBindInterface(iface.name)
                        if config.bindInterface != iface.name { config.bindInterface = iface.name }
                    }
                }

                if !foundConfigured {
                    bindInterfaceOptionRow(
                        selected: true,
                        title: trimmedBound,
                        badgeText: L("当前离线"),
                        badgeTextColor: PrismColors.statusCheckText,
                        badgeBgTint: .orange,
                        badgeMonospaced: false,
                        rightText: L("未检测到"),
                        rightMonospaced: false
                    ) {
                        controller.selectBindInterface(trimmedBound)
                    }
                }

                if let warningDetail {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("当前绑定网卡未就绪"),
                        detail: warningDetail
                    )
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 12)
        }
    }

    private func interfaceBadge(for iface: AISessionNetworkInterface) -> (text: String, textColor: Color, bgTint: Color) {
        if iface.isTailscale && (!iface.isUp || iface.isLinkLocal) {
            return (L("Tailscale · 未连接"), PrismColors.statusCheckText, .orange)
        }
        if iface.isTailscale {
            return ("Tailscale", PrismColors.statusSafeText, .green)
        }
        if !iface.isUp {
            return (L("当前离线"), PrismColors.statusCheckText, .orange)
        }
        if iface.kind == .lan {
            return (L("局域网"), PrismColors.statusInfoText, .blue)
        }
        if iface.kind == .vpn {
            return ("VPN", PrismColors.statusNeutralText, .secondary)
        }
        return (L("其他"), PrismColors.statusNeutralText, .secondary)
    }

    private func bindInterfaceOptionRow(
        selected: Bool,
        title: String,
        badgeText: String,
        badgeTextColor: Color,
        badgeBgTint: Color,
        badgeMonospaced: Bool,
        rightText: String,
        rightMonospaced: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button(action: action) {
            HoverReader { hovering in
                let bg: Color = selected
                    ? PrismColors.fillSecondary
                    : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase)
                let border: Color = selected ? PrismColors.borderStrong : PrismColors.borderSubtle
                HStack(spacing: 0) {
                    radioIndicator(selected: selected)
                        .padding(.trailing, 10)

                    Text(title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)

                    if !badgeText.isEmpty {
                        if badgeMonospaced {
                            Text(verbatim: badgeText)
                                .font(PrismTypography.monospaced(10.5, weight: .medium))
                                .foregroundStyle(badgeTextColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                        .fill(PrismColors.statusNeutralFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                )
                                .padding(.leading, 8)
                        } else {
                            PrismBadgePill(
                                text: badgeText,
                                textColor: badgeTextColor,
                                bgTint: badgeBgTint
                            )
                            .padding(.leading, 8)
                        }
                    }

                    Spacer(minLength: 10)

                    if !rightText.isEmpty {
                        Text(verbatim: rightText)
                            .font(rightMonospaced ? PrismTypography.monospaced(11) : .system(size: 11))
                            .foregroundStyle(selected && rightMonospaced ? PrismColors.textPrimary : PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 40)
                .background(shape.fill(bg))
                .overlay(
                    shape.strokeBorder(border, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
                .animation(.easeOut(duration: 0.12), value: hovering)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func radioIndicator(selected: Bool) -> some View {
        ZStack {
            if selected {
                Circle()
                    .fill(PrismColors.actionPrimary)
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(PrismColors.onActionPrimary)
                    .frame(width: 6, height: 6)
            } else {
                Circle()
                    .fill(PrismColors.surfaceCard)
                    .frame(width: 16, height: 16)
                Circle()
                    .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                    .frame(width: 16, height: 16)
            }
        }
    }

    // MARK: - Card 4: Manual Pairing (Collapsed by Default)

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
