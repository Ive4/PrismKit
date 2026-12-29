// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionWorkbenchUIState: ObservableObject {
    enum MainMode {
        case sessions
        case memory
        case devices
        case settings
    }

    @Published var activeMode: MainMode = .sessions
    @Published var activeSettingsTab: AISessionInWindowSettingsTab = .sources
    @Published var isStatusButtonHovered = false
    @Published var isStatusCardHovered = false
    @Published var isStatusHoverVisible = false
    @Published var isStatusPinned = false
    @Published var renderMarkdown = true
    @Published var expandedTurnIndices: Set<Int> = []
    @Published var showAllFiles = false
    var searchDebounceTask: Task<Void, Never>?
    var statusHoverHideTask: Task<Void, Never>?

    var isStatusCardVisible: Bool {
        isStatusHoverVisible || isStatusPinned
    }

    func setStatusButtonHovered(_ hovering: Bool) {
        isStatusButtonHovered = hovering
        updateStatusHoverVisibility()
    }

    func setStatusCardHovered(_ hovering: Bool) {
        isStatusCardHovered = hovering
        updateStatusHoverVisibility()
    }

    func toggleStatusPinned() {
        isStatusPinned.toggle()
        if !isStatusPinned {
            updateStatusHoverVisibility()
        }
    }

    func dismissStatusPopover() {
        statusHoverHideTask?.cancel()
        statusHoverHideTask = nil
        isStatusPinned = false
        isStatusHoverVisible = false
        isStatusButtonHovered = false
        isStatusCardHovered = false
    }

    private func updateStatusHoverVisibility() {
        if isStatusButtonHovered || isStatusCardHovered {
            statusHoverHideTask?.cancel()
            statusHoverHideTask = nil
            isStatusHoverVisible = true
        } else {
            statusHoverHideTask?.cancel()
            statusHoverHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.isStatusButtonHovered && !self.isStatusCardHovered {
                    self.isStatusHoverVisible = false
                }
                self.statusHoverHideTask = nil
            }
        }
    }
}

@MainActor
private final class AISessionPairSheetState: ObservableObject {
    @Published var inputText = ""
    @Published var codeText = ""
    @Published var selectedNodeID: String?
    @Published var selectedNode: DiscoveredSessionNode?
    @Published var isPairing = false
    @Published var errorMessage: String?
    @Published var initializedFromPreselect = false
}

struct AISessionWorkbenchView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = AISessionWorkbenchUIState()
    @FocusState private var searchFocused: Bool

    private var availableProjects: [String] {
        controller.availableProjects
    }

    private var activeDetail: CanonicalSession? {
        if let detail = controller.selectedSessionDetail {
            return detail
        }
        guard let selectedID = controller.selectedSessionID else { return nil }
        return controller.sessions.first { $0.globalID == selectedID }
    }

    private enum GatewayStatusLevel {
        case ok
        case partial
        case stopped

        var dotColor: Color {
            switch self {
            case .ok: PrismColors.statusSafeText
            case .partial: PrismColors.statusCheckText
            case .stopped: PrismColors.textTertiary
            }
        }

        var haloColor: Color {
            switch self {
            case .ok: PrismColors.statusSafeFill
            case .partial: PrismColors.statusCheckFill
            case .stopped: PrismColors.fillSecondary
            }
        }
    }

    private var enabledPairedNodes: [PairedSessionNode] {
        config.pairedNodes.filter(\.enabled)
    }

    private var onlineEnabledNodeCount: Int {
        enabledPairedNodes.filter { controller.nodeStates[$0.nodeID]?.online == true }.count
    }

    private var remoteSessionCount: Int {
        max(0, controller.totalSessionCount - controller.localSessionCount)
    }

    private var gatewayAddress: String {
        let port = controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
        return "127.0.0.1:\(port)"
    }

    private var gatewayStatusLevel: GatewayStatusLevel {
        guard controller.gatewayRunning else { return .stopped }
        let hasOfflineEnabled = enabledPairedNodes.contains { controller.nodeStates[$0.nodeID]?.online != true }
        return hasOfflineEnabled ? .partial : .ok
    }

    private var gatewayStatusTitle: String {
        switch gatewayStatusLevel {
        case .ok: L("本地检索网关 · 运行中")
        case .partial: L("部分节点离线（使用本地缓存）")
        case .stopped: L("本地检索网关 · 未开启")
        }
    }

    private var lastSyncLabel: String {
        if controller.isSyncing {
            return L("同步中…")
        }
        guard let lastSyncAt = controller.lastSyncAt else {
            return L("尚未同步")
        }
        return AISessionDateFormatter.relativeString(from: lastSyncAt)
    }

    private var discoverySummaryText: String {
        if controller.isDiscoveryScanning {
            return L("扫描中 · 发现 %ld 台附近节点", controller.nearbyUnpairedNodes.count)
        }
        return L("已关闭 · 仅管理已注册")
    }

    private var boundInterfaceSummaryText: String {
        let trimmed = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return L("自动（全部网卡）")
        }
        if case .success(let info) = AISessionDiscovery.resolveInterface(named: trimmed, in: controller.availableInterfaces),
           let info {
            return "\(info.name) · \(info.ipv4)"
        }
        return L("%@ · 当前离线", trimmed)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: PrismLayout.sidebarWidth)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }

                mainContentArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if ui.isStatusPinned {
                Color.black.opacity(0.001)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        ui.dismissStatusPopover()
                    }
            }

            if ui.isStatusCardVisible {
                statusPopoverCard
                    .padding(.leading, 12)
                    .padding(.bottom, 50)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }

            if let toast = controller.toast {
                HStack {
                    Spacer(minLength: 0)
                    PrismFloatingToast(
                        message: toast.message,
                        symbol: toast.symbol,
                        tint: toast.isError ? .red : .green,
                        lineLimit: toast.isError ? 2 : 1,
                        onDismiss: { controller.toast = nil }
                    )
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 940, idealWidth: 1120, minHeight: 580, idealHeight: 720)
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .animation(PrismMotion.hover, value: ui.isStatusCardVisible)
        .onAppear {
            controller.refreshAvailableInterfaces()
            ui.renderMarkdown = config.defaultRenderMarkdown
            if let tab = controller.pendingOpenSettingsTab {
                ui.activeMode = .settings
                ui.activeSettingsTab = tab
                controller.pendingOpenSettingsTab = nil
            } else if controller.pendingOpenMemory {
                ui.activeMode = .memory
                controller.pendingOpenMemory = false
            } else if controller.pendingOpenDeviceManager {
                ui.activeMode = .devices
                controller.pendingOpenDeviceManager = false
            }
        }
        .onChange(of: controller.pendingOpenMemory) {
            if controller.pendingOpenMemory {
                ui.dismissStatusPopover()
                ui.activeMode = .memory
                controller.pendingOpenMemory = false
            }
        }
        .onChange(of: controller.pendingOpenDeviceManager) {
            if controller.pendingOpenDeviceManager {
                ui.activeMode = .devices
                controller.pendingOpenDeviceManager = false
            }
        }
        .onChange(of: controller.pendingOpenSettingsTab) {
            if let tab = controller.pendingOpenSettingsTab {
                ui.dismissStatusPopover()
                ui.activeMode = .settings
                ui.activeSettingsTab = tab
                controller.pendingOpenSettingsTab = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.toggleSettingsNotification)) { _ in
            ui.dismissStatusPopover()
            ui.activeMode = (ui.activeMode == .settings) ? .sessions : .settings
        }
        .onChange(of: config.defaultRenderMarkdown) {
            ui.renderMarkdown = config.defaultRenderMarkdown
        }
        .onChange(of: config.defaultExpandToolSummary) {
            ui.expandedTurnIndices = []
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.focusSearchNotification)) { _ in
            ui.activeMode = .sessions
            searchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.openSessionsNotification)) { _ in
            ui.dismissStatusPopover()
            ui.activeMode = .sessions
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.openMemoryNotification)) { _ in
            ui.dismissStatusPopover()
            ui.activeMode = .memory
        }
        .onChange(of: controller.selectedSessionID) {
            ui.expandedTurnIndices = []
            ui.showAllFiles = false
        }
        .onChange(of: controller.searchQuery) {
            ui.searchDebounceTask?.cancel()
            ui.searchDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                await controller.queryOnly()
            }
        }
        .onDisappear {
            ui.searchDebounceTask?.cancel()
            ui.searchDebounceTask = nil
            ui.statusHoverHideTask?.cancel()
            ui.statusHoverHideTask = nil
        }
    }

    @ViewBuilder
    private var mainContentArea: some View {
        switch ui.activeMode {
        case .sessions:
            HStack(spacing: 0) {
                sessionListColumn
                    .frame(width: 320)
                    .background(PrismColors.surfaceCard)
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 0.5)
                    }

                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .memory:
            AIMemoryWorkbenchView(
                controller: memoryController,
                config: $memoryConfig,
                onBackToSessions: { ui.activeMode = .sessions },
                onOpenMemorySettings: {
                    ui.activeSettingsTab = .memory
                    ui.activeMode = .settings
                },
                onOpenSession: { globalID in
                    ui.activeMode = .sessions
                    controller.selectSession(globalID)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PrismColors.surfaceBase)

        case .devices:
            AISessionDeviceManagerView(
                controller: controller,
                config: $config,
                onBackToSessions: { ui.activeMode = .sessions },
                onOpenNetworkSettings: {
                    ui.activeSettingsTab = .network
                    ui.activeMode = .settings
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PrismColors.surfaceBase)

        case .settings:
            AISessionInWindowSettingsView(
                controller: controller,
                config: $config,
                memoryController: memoryController,
                memoryConfig: $memoryConfig,
                selectedTab: $ui.activeSettingsTab,
                onBackToSessions: { ui.activeMode = .sessions },
                onOpenDevices: { ui.activeMode = .devices },
                onOpenHostSettings: onOpenSettings
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PrismColors.surfaceBase)
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            PrismBrandMark(
                title: L("AI 会话"),
                subtitle: sidebarSubtitle
            )
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.bottom, PrismSpacing.small)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    timeFilterSection
                    deviceFilterSection
                    toolFilterSection
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.bottom, PrismSpacing.small)
            }

            Spacer(minLength: 0)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            HStack(spacing: PrismSpacing.xxSmall) {
                statusDotButton

                Spacer()

                memoryToolbarButton

                deviceManagerToolbarButton

                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .row,
                    isLoading: controller.isSyncing,
                    helpText: L("立即同步")
                ) {
                    Task { await controller.syncAllNodes() }
                }
                .disabled(controller.isSyncing)

                settingsToolbarButton
            }
            .padding(.leading, PrismSpacing.small)
            .padding(.trailing, 10)
            .frame(height: 44)
        }
    }

    private var statusDotButton: some View {
        let level = gatewayStatusLevel
        let isOpen = ui.isStatusPinned
        return Button {
            ui.toggleStatusPinned()
        } label: {
            HoverReader { hovering in
                ZStack {
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill((hovering || isOpen) ? PrismColors.fillSecondary : Color.clear)
                    Circle()
                        .fill(level.haloColor)
                        .frame(width: 17, height: 17)
                    Circle()
                        .fill(level.dotColor)
                        .frame(width: 9, height: 9)
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            ui.setStatusButtonHovered(hovering)
        }
        .accessibilityLabel(L("系统与网关状态"))
    }

    private var memoryToolbarButton: some View {
        let isActive = ui.activeMode == .memory
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        let pendingCount = memoryController.status?.pendingInboxCount ?? 0
        let hasError = memoryController.status?.lintHealth == "error"
        return Button {
            ui.dismissStatusPopover()
            ui.activeMode = isActive ? .sessions : .memory
        } label: {
            HoverReader { hovering in
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        shape.fill(isActive || hovering ? PrismColors.fillSecondary : Color.clear)
                        shape.strokeBorder(isActive ? PrismColors.borderStrong : Color.clear, lineWidth: 1)
                            .allowsHitTesting(false)
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isActive || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                    }
                    .frame(width: 28, height: 28)

                    if hasError || pendingCount > 0 {
                        Circle()
                            .fill(hasError ? PrismColors.statusDangerText : PrismColors.statusCheckText)
                            .frame(width: 6, height: 6)
                            .overlay(
                                Circle()
                                    .strokeBorder(PrismColors.surfaceCard, lineWidth: 1.5)
                            )
                            .offset(x: -3, y: 3)
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(L("AI 记忆 (⌘2)"))
        .accessibilityLabel(L("AI 记忆 (⌘2)"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var deviceManagerToolbarButton: some View {
        let isActive = ui.activeMode == .devices
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            ui.dismissStatusPopover()
            ui.activeMode = isActive ? .sessions : .devices
        } label: {
            HoverReader { hovering in
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        shape.fill(isActive || hovering ? PrismColors.fillSecondary : Color.clear)
                        shape.strokeBorder(isActive ? PrismColors.borderStrong : Color.clear, lineWidth: 1)
                            .allowsHitTesting(false)
                        Image(systemName: "laptopcomputer.and.iphone")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isActive || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                    }
                    .frame(width: 28, height: 28)

                    if controller.isDiscoveryScanning {
                        Circle()
                            .fill(PrismColors.statusSafeText)
                            .frame(width: 6, height: 6)
                            .overlay(
                                Circle()
                                    .strokeBorder(PrismColors.surfaceCard, lineWidth: 1.5)
                            )
                            .offset(x: -3, y: 3)
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(L("设备管理"))
        .accessibilityLabel(L("设备管理"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var settingsToolbarButton: some View {
        let isActive = ui.activeMode == .settings
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            ui.dismissStatusPopover()
            ui.activeMode = isActive ? .sessions : .settings
        } label: {
            HoverReader { hovering in
                ZStack {
                    shape.fill(isActive || hovering ? PrismColors.fillSecondary : Color.clear)
                    shape.strokeBorder(isActive ? PrismColors.borderStrong : Color.clear, lineWidth: 1)
                        .allowsHitTesting(false)
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isActive || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(L("AI 会话设置 (⌘,)"))
        .accessibilityLabel(L("AI 会话设置 (⌘,)"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var statusPopoverCard: some View {
        let level = gatewayStatusLevel
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle()
                    .fill(level.dotColor)
                    .frame(width: 8, height: 8)
                Text(gatewayStatusTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(ui.isStatusPinned ? L("已固定") : L("悬停预览"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)
            }
            .padding(.bottom, 9)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text(L("网关地址"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textTertiary)
                    Spacer(minLength: 6)
                    HStack(spacing: 4) {
                        Text(verbatim: gatewayAddress)
                            .font(PrismTypography.monospaced(11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Button {
                            copyToPasteboard(gatewayAddress, toast: L("已复制网关地址"))
                        } label: {
                            HoverReader { hovering in
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                                    .frame(width: 22, height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                            .fill(hovering ? PrismColors.fillSecondary : Color.clear)
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                        .help(L("复制网关地址"))
                        .accessibilityLabel(L("复制网关地址"))
                    }
                }

                if let error = controller.gatewayError, !controller.gatewayRunning {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                statusPopoverRow(
                    label: L("设备在线"),
                    value: L("%ld / %ld 远端在线", onlineEnabledNodeCount, enabledPairedNodes.count),
                    monospaced: true
                )

                statusPopoverRow(
                    label: L("节点角色"),
                    value: config.roleMode.title,
                    monospaced: false
                )

                statusPopoverRow(
                    label: L("绑定网卡"),
                    value: boundInterfaceSummaryText,
                    monospaced: !config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )

                statusPopoverRow(
                    label: L("上次同步"),
                    value: lastSyncLabel,
                    monospaced: false
                )

                statusPopoverRow(
                    label: L("会话索引"),
                    value: L("本机 %ld · 远端 %ld", controller.localSessionCount, remoteSessionCount),
                    monospaced: true
                )
            }
            .padding(.vertical, 9)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("服务发现"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(discoverySummaryText)
                        .font(.system(size: 11))
                        .foregroundStyle(controller.isDiscoveryScanning ? PrismColors.statusSafeText : PrismColors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 6) {
                    Button(L("设备管理 ›")) {
                        ui.dismissStatusPopover()
                        ui.activeMode = .devices
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Button(L("设置 ›")) {
                        ui.dismissStatusPopover()
                        ui.activeMode = .settings
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            }
            .padding(.top, 9)
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .background(shape.fill(PrismColors.surfaceRaised))
        .overlay(
            shape.strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
        .onHover { hovering in
            ui.setStatusCardHovered(hovering)
        }
    }

    private func statusPopoverRow(label: String, value: String, monospaced: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(PrismColors.textTertiary)
            Spacer(minLength: 6)
            Text(value)
                .font(monospaced ? PrismTypography.numbers(11.5, weight: .medium) : .system(size: 11.5, weight: .medium))
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(1)
        }
    }

    private var sidebarSubtitle: String {
        if config.pairedNodes.isEmpty {
            return L("共 %ld 条会话", controller.totalSessionCount)
        }
        return L("%ld 台设备在线 · %ld 条会话", onlineEnabledNodeCount + 1, controller.totalSessionCount)
    }

    private var timeFilterSection: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxSmallPlus) {
            sectionLabel(L("时间范围"))
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)],
                spacing: 4
            ) {
                timePill(days: 0, title: L("全部"))
                timePill(days: 1, title: L("今日"))
                timePill(days: 7, title: L("近 7 天"))
                timePill(days: 30, title: L("近 30 天"))
            }
        }
    }

    private func timePill(days: Int, title: String) -> some View {
        let selected = ui.activeMode == .sessions && controller.selectedDaysFilter == days
        return Button {
            controller.selectedDaysFilter = days
            ui.activeMode = .sessions
            Task { await controller.queryOnly() }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? PrismColors.onActionPrimary : PrismColors.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(selected ? PrismColors.actionPrimary : PrismColors.fillSecondary)
                )
        }
        .buttonStyle(.plain)
    }

    private var deviceFilterSection: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
            sectionLabel(L("设备"))

            PrismSidebarRow(
                symbol: "square.stack.3d.up",
                tint: .secondary,
                title: L("全部设备"),
                isSelected: ui.activeMode == .sessions && controller.selectedNodeFilter == "all"
            ) {
                controller.selectedNodeFilter = "all"
                ui.activeMode = .sessions
                Task { await controller.queryOnly() }
            } trailing: { _ in
                countPill("\(controller.totalSessionCount)")
            }

            PrismSidebarRow(
                symbol: "laptopcomputer",
                tint: .secondary,
                title: L("本机"),
                isSelected: ui.activeMode == .sessions && controller.selectedNodeFilter == "local"
            ) {
                controller.selectedNodeFilter = "local"
                ui.activeMode = .sessions
                Task { await controller.queryOnly() }
            } trailing: { _ in
                HStack(spacing: 5) {
                    Circle()
                        .fill(PrismColors.statusSafeText)
                        .frame(width: 6, height: 6)
                    countPill("\(controller.localSessionCount)")
                }
            }

            ForEach(config.pairedNodes) { node in
                let runtime = controller.nodeStates[node.nodeID]
                let isOnline = runtime?.online == true
                let isNodeSyncing = runtime?.syncing == true
                PrismSidebarRow(
                    symbol: platformSymbol(node.platform),
                    tint: .secondary,
                    title: node.nodeName,
                    isSelected: ui.activeMode == .sessions && controller.selectedNodeFilter == node.nodeID
                ) {
                    controller.selectedNodeFilter = node.nodeID
                    ui.activeMode = .sessions
                    Task { await controller.queryOnly() }
                } trailing: { _ in
                    HStack(spacing: 5) {
                        if isNodeSyncing {
                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                        } else {
                            Circle()
                                .fill(!node.enabled
                                      ? PrismColors.textTertiary
                                      : (isOnline ? PrismColors.statusSafeText : PrismColors.statusCheckText))
                                .frame(width: 6, height: 6)
                        }
                        if node.cachedSessionCount > 0 {
                            countPill("\(node.cachedSessionCount)")
                        }
                    }
                }
            }
        }
    }

    private var toolFilterSection: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
            sectionLabel(L("AI 工具"))

            PrismSidebarRow(
                symbol: "sparkles",
                tint: .secondary,
                title: L("全部工具"),
                isSelected: ui.activeMode == .sessions && controller.selectedToolFilter == "all"
            ) {
                controller.selectedToolFilter = "all"
                ui.activeMode = .sessions
                Task { await controller.queryOnly() }
            } trailing: { _ in
                countPill("\(controller.totalSessionCount)")
            }

            let enabledToolIDs = Set(config.enabledTools.map { $0.lowercased() })
            ForEach(controller.toolStats.filter { enabledToolIDs.contains($0.tool.lowercased()) && ($0.detected || $0.sessionCount > 0) }) { stat in
                PrismSidebarRow(
                    symbol: AISessionToolCatalog.symbolName(for: stat.tool),
                    tint: .secondary,
                    title: stat.displayName,
                    isSelected: ui.activeMode == .sessions && controller.selectedToolFilter == stat.tool
                ) {
                    controller.selectedToolFilter = stat.tool
                    ui.activeMode = .sessions
                    Task { await controller.queryOnly() }
                } trailing: { _ in
                    countPill("\(stat.sessionCount)")
                }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(PrismTypography.metadata.weight(.semibold))
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.horizontal, PrismSpacing.xSmall)
            .padding(.bottom, PrismSpacing.xxxSmall)
    }

    private func countPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(PrismColors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(PrismColors.fillSecondary))
    }

    // MARK: - Middle Column (Search + Session Cards)

    private var sessionListColumn: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 12)

            VStack(spacing: PrismSpacing.xSmall) {
                PrismSearchField(
                    text: $controller.searchQuery,
                    placeholder: L("搜索会话、项目或代码片段…"),
                    isLoading: controller.isSyncing,
                    shortcutHint: "⌘F",
                    onSubmit: {
                        ui.searchDebounceTask?.cancel()
                        Task { await controller.queryOnly() }
                    },
                    onClear: {
                        ui.searchDebounceTask?.cancel()
                        Task { await controller.queryOnly() }
                    },
                    focus: $searchFocused
                )

                HStack(spacing: PrismSpacing.xSmall) {
                    Menu {
                        Button(L("全部项目")) {
                            controller.selectedProjectFilter = "all"
                            Task { await controller.queryOnly() }
                        }
                        if !availableProjects.isEmpty {
                            Divider()
                            ForEach(availableProjects, id: \.self) { project in
                                Button(project) {
                                    controller.selectedProjectFilter = project
                                    Task { await controller.queryOnly() }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .medium))
                            Text(controller.selectedProjectFilter == "all" ? L("全部项目") : controller.selectedProjectFilter)
                                .font(PrismTypography.metadataEmphasis)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(PrismColors.fillSecondary))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)

                    Text(L("%ld 条结果", controller.sessions.count))
                        .font(PrismTypography.numbers(11, weight: .medium))
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }
            .padding(.horizontal, PrismSpacing.small)
            .padding(.bottom, PrismSpacing.xSmall)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            if controller.sessions.isEmpty {
                emptyListState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 4) {
                        ForEach(controller.sessions, id: \.globalID) { session in
                            sessionCard(session)
                        }
                    }
                    .padding(PrismSpacing.xSmall)
                }
            }
        }
    }

    private func sessionCard(_ session: CanonicalSession) -> some View {
        let isSelected = controller.selectedSessionID == session.globalID
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            controller.selectSession(session.globalID)
        } label: {
            HoverReader { hovering in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(session.title.isEmpty ? L("未命名会话") : session.title)
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)

                        Text(AISessionDateFormatter.relativeString(fromMs: session.updatedAtMs))
                            .font(PrismTypography.numbers(10.5, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        toolCompositeBadge(session)
                        PrismBadgePill(
                            text: session.nodeName.isEmpty ? L("本机") : session.nodeName,
                            symbol: platformSymbol(session.platform),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                    }

                    HStack(spacing: 6) {
                        if !session.projectName.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10))
                                Text(session.projectName)
                                    .lineLimit(1)
                            }
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                        }

                        if !session.gitBranch.isEmpty {
                            let branch = session.gitBranch
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(.system(size: 9.5))
                                Text(branch)
                                    .lineLimit(1)
                            }
                            .font(PrismTypography.monospaced(10))
                            .foregroundStyle(PrismColors.textTertiary)
                        }

                        Spacer(minLength: 4)

                        Text(L("%ld 轮", session.turnCount))
                            .font(PrismTypography.numbers(10.5, weight: .medium))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    shape.fill(
                        isSelected
                            ? PrismColors.fillSecondary
                            : (hovering ? PrismColors.surfaceCardHover : Color.clear)
                    )
                )
                .overlay(
                    shape.strokeBorder(isSelected ? PrismColors.borderStrong : Color.clear, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }

    private func toolCompositeBadge(_ session: CanonicalSession) -> some View {
        let toolName = AISessionToolCatalog.displayName(for: session.tool)
        if let orchestrator = session.viaOrchestrator, !orchestrator.isEmpty,
           orchestrator.lowercased() != session.tool.lowercased() {
            let orchName = AISessionToolCatalog.displayName(for: orchestrator)
            return PrismBadgePill(
                text: "\(orchName) → \(toolName)",
                symbol: AISessionToolCatalog.symbolName(for: session.tool),
                textColor: PrismColors.statusInfoText,
                bgTint: .blue
            )
        }
        return PrismBadgePill(
            text: toolName,
            symbol: AISessionToolCatalog.symbolName(for: session.tool),
            textColor: PrismColors.statusNeutralText,
            bgTint: .secondary
        )
    }

    private var emptyListState: some View {
        VStack(spacing: PrismSpacing.xSmall) {
            Spacer()
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(PrismColors.textTertiary)
            Text(controller.searchQuery.isEmpty ? L("暂无可展示的 AI 会话") : L("未找到匹配的会话"))
                .font(PrismTypography.rowTitle)
                .foregroundStyle(PrismColors.textSecondary)
            Text(controller.searchQuery.isEmpty
                 ? L("点击左下角「立即同步」扫描本机与已关联节点")
                 : L("尝试调整关键词、时间范围或设备筛选"))
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let session = activeDetail {
            VStack(spacing: 0) {
                detailHeader(session)
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
                turnTimeline(session)
            }
        } else {
            VStack(spacing: PrismSpacing.xSmall) {
                Spacer()
                Image(systemName: "sidebar.left")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(L("选择一条会话查看完整对话与摘要"))
                    .font(PrismTypography.rowTitle)
                    .foregroundStyle(PrismColors.textSecondary)
                Text(L("支持一键导出整理版 Markdown 或跨机接力 Prompt"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ session: CanonicalSession) -> some View {
        VStack(alignment: .leading, spacing: PrismSpacing.small) {
            HStack(alignment: .top, spacing: PrismSpacing.small) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.title.isEmpty ? L("未命名会话") : session.title)
                        .font(PrismTypography.pageTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        toolCompositeBadge(session)
                        PrismBadgePill(
                            text: session.nodeName.isEmpty ? L("本机") : session.nodeName,
                            symbol: platformSymbol(session.platform),
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                        if !session.gitBranch.isEmpty {
                            let branch = session.gitBranch
                            PrismBadgePill(
                                text: branch,
                                symbol: "arrow.triangle.branch",
                                textColor: PrismColors.statusSafeText,
                                bgTint: .green
                            )
                        }
                        Text(L("%ld 轮对话 · 更新于 %@", session.turnCount, AISessionDateFormatter.fullString(fromMs: session.updatedAtMs)))
                            .font(PrismTypography.numbers(11, weight: .regular))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                Spacer(minLength: 8)
            }

            if !session.models.isEmpty || !session.projectPath.isEmpty {
                HStack(spacing: 12) {
                    if !session.projectPath.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textTertiary)
                            Text(verbatim: session.projectPath)
                                .font(PrismTypography.monospaced(11))
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }

                    if !session.models.isEmpty {
                        Spacer(minLength: 8)
                        Text(session.models.joined(separator: ", "))
                            .font(PrismTypography.monospaced(10.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }
            }

            if !session.touchedFiles.isEmpty {
                touchedFilesRow(session.touchedFiles)
            }

            HStack(spacing: PrismSpacing.xSmall) {
                Button {
                    let md = controller.exportMarkdown(for: session)
                    copyToPasteboard(md, toast: L("已复制整理版 Markdown"))
                } label: {
                    Label(L("复制整理 Markdown"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.prism(.primary, size: .small))

                Button {
                    let handoff = controller.exportHandoffMarkdown(for: session)
                    copyToPasteboard(handoff, toast: L("已复制跨机接力 Prompt"))
                } label: {
                    Label(handoffButtonTitle, systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.prism(.secondary, size: .small))

                Button {
                    revealInFinder(path: session.projectPath)
                } label: {
                    Label(L("在访达显示项目"), systemImage: "folder")
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(session.projectPath.isEmpty)

                Spacer()

                HStack(spacing: 2) {
                    Button {
                        ui.renderMarkdown = true
                    } label: {
                        Text("Markdown")
                            .font(.system(size: 11, weight: ui.renderMarkdown ? .semibold : .medium))
                            .foregroundStyle(ui.renderMarkdown ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(ui.renderMarkdown ? PrismColors.surfaceRaised : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        ui.renderMarkdown = false
                    } label: {
                        Text(L("原文"))
                            .font(.system(size: 11, weight: !ui.renderMarkdown ? .semibold : .medium))
                            .foregroundStyle(!ui.renderMarkdown ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(!ui.renderMarkdown ? PrismColors.surfaceRaised : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(2)
                .background(Capsule().fill(PrismColors.fillSecondary))
                .overlay(Capsule().strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            }
        }
        .padding(.horizontal, PrismLayout.canvasPadding)
        .padding(.top, 20)
        .padding(.bottom, PrismSpacing.small)
        .background(PrismColors.surfaceCard)
    }

    private func touchedFilesRow(_ files: [String]) -> some View {
        let limit = ui.showAllFiles ? files.count : 6
        let visible = Array(files.prefix(limit))
        let hiddenCount = max(0, files.count - visible.count)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Text(L("涉及文件"))
                    .font(PrismTypography.metadata.weight(.semibold))
                    .foregroundStyle(PrismColors.textTertiary)

                ForEach(visible, id: \.self) { file in
                    let name = (file as NSString).lastPathComponent
                    Text(verbatim: name.isEmpty ? file : name)
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                .fill(PrismColors.fillSecondary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        )
                        .help(file)
                }

                if hiddenCount > 0 {
                    Button {
                        ui.showAllFiles = true
                    } label: {
                        Text(L("展开其余 %ld 个", hiddenCount))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.statusInfoText)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func turnTimeline(_ session: CanonicalSession) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            if session.turns.isEmpty {
                VStack(spacing: PrismSpacing.xSmall) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("正在加载对话详情或该会话无文本回合"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else {
                LazyVStack(alignment: .leading, spacing: PrismSpacing.small) {
                    ForEach(session.turns, id: \.turnIndex) { turn in
                        turnCard(turn)
                    }
                }
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.vertical, PrismSpacing.medium)
            }
        }
    }

    private var handoffButtonTitle: String {
        config.handoffDefaultTurns == 0
            ? L("复制跨机接力（全部回合）")
            : L("复制跨机接力（近 %ld 轮）", config.handoffDefaultTurns)
    }

    private func turnCard(_ turn: CanonicalTurn) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        let isToolsExpanded = config.defaultExpandToolSummary
            ? !ui.expandedTurnIndices.contains(turn.turnIndex)
            : ui.expandedTurnIndices.contains(turn.turnIndex)

        return VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
            HStack(spacing: 6) {
                Text(L("第 %ld 轮", turn.turnIndex))
                    .font(PrismTypography.numbers(11, weight: .semibold))
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                if turn.timestampMs > 0 {
                    Text(AISessionDateFormatter.fullString(fromMs: turn.timestampMs))
                        .font(PrismTypography.numbers(10.5, weight: .regular))
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }

            if !turn.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L("用户"), systemImage: "person.circle.fill")
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    if ui.renderMarkdown {
                        AISessionMarkdownView(markdown: turn.userText) { code in
                            copyToPasteboard(code, toast: L("已复制代码块"))
                        }
                    } else {
                        Text(turn.userText)
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                )
            }

            if !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L("助手"), systemImage: "sparkles")
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.statusInfoText)
                    if ui.renderMarkdown {
                        AISessionMarkdownView(markdown: turn.assistantText) { code in
                            copyToPasteboard(code, toast: L("已复制代码块"))
                        }
                    } else {
                        Text(turn.assistantText)
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.top, 2)
            }

            if !turn.toolSummary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if ui.expandedTurnIndices.contains(turn.turnIndex) {
                            ui.expandedTurnIndices.remove(turn.turnIndex)
                        } else {
                            ui.expandedTurnIndices.insert(turn.turnIndex)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isToolsExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 10))
                            Text(L("工具调用摘要（%ld 项）", turn.toolSummary.count))
                                .font(PrismTypography.metadataEmphasis)
                        }
                        .foregroundStyle(PrismColors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(PrismColors.fillSecondary))
                    }
                    .buttonStyle(.plain)

                    if isToolsExpanded {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(turn.toolSummary.enumerated()), id: \.offset) { _, summary in
                                Text(verbatim: summary)
                                    .font(PrismTypography.monospaced(10.5))
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                            .fill(PrismColors.surfaceBase)
                                    )
                            }
                        }
                    }
                }
            }
        }
        .padding(PrismSpacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Helpers

    private func copyToPasteboard(_ content: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        controller.showToast(toast, symbol: "doc.on.doc")
    }

    private func revealInFinder(path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let url = URL(fileURLWithPath: trimmed)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            controller.showToast(L("项目路径在本机不存在"), symbol: "exclamationmark.triangle", isError: true)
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

// MARK: - Pair Node Sheet

struct AISessionPairNodeSheet: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    @Binding var isPresented: Bool
    var preselectedNode: DiscoveredSessionNode? = nil

    @StateObject private var state = AISessionPairSheetState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("关联远程设备节点"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("开启服务发现自动探测局域网 / Tailscale，或直接粘贴配对 URI"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer()
                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .toolbar,
                    helpText: L("重新探测附近节点")
                ) {
                    controller.triggerDiscoveryRescan()
                }
                .disabled(!controller.isDiscoveryScanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(L("附近节点发现"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            if controller.isDiscoveryScanning {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.7)
                            }
                            Spacer()
                            Toggle(isOn: Binding(
                                get: { controller.isDiscoveryScanning },
                                set: { controller.setDiscoveryScanning($0) }
                            )) {
                                Text(controller.isDiscoveryScanning ? L("正在扫描") : L("已关闭"))
                                    .font(PrismTypography.metadataEmphasis)
                                    .foregroundStyle(controller.isDiscoveryScanning ? PrismColors.statusSafeText : PrismColors.textTertiary)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(PrismColors.statusSafeText)
                        }

                        if !controller.isDiscoveryScanning {
                            Text(L("服务发现已关闭（不进行任何后台探测）。开启上方开关可自动发现局域网与 Tailscale 中的 PrismNode 节点，或直接在下方粘贴配对 URI。"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textTertiary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md).fill(PrismColors.fillSecondary))
                        } else if controller.discoveredNodes.isEmpty {
                            Text(L("正在扫描局域网 (Bonjour / UDP :37226) 与 Tailscale 在线节点…请确认目标设备已启动 PrismNode 或 PrismKit 工作节点。"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textTertiary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md).fill(PrismColors.fillSecondary))
                        } else {
                            VStack(spacing: 4) {
                                ForEach(controller.discoveredNodes) { node in
                                    discoveredRow(node)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("节点地址或配对 URI"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)

                        HStack(spacing: 8) {
                            TextField(L("prism-node://pair?... 或 100.x.y.z:37225"), text: $state.inputText)
                                .textFieldStyle(.roundedBorder)
                                .font(PrismTypography.monospaced(11.5))

                            Button(L("粘贴")) {
                                if let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                                    state.inputText = pasted
                                    state.selectedNode = nil
                                    state.selectedNodeID = nil
                                }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }

                        HStack(spacing: 8) {
                            Text(L("6 位配对码"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("URI 内已包含时可留空"), text: $state.codeText)
                                .textFieldStyle(.roundedBorder)
                                .font(PrismTypography.monospaced(12, weight: .semibold))
                                .frame(width: 180)
                            Spacer()
                        }
                    }

                    if let error = state.errorMessage {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("配对失败"),
                            detail: error
                        )
                    }
                }
                .padding(20)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack {
                Button(L("取消")) {
                    isPresented = false
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    submitPair()
                } label: {
                    HStack(spacing: 6) {
                        if state.isPairing {
                            ProgressView().controlSize(.mini)
                        }
                        Text(state.isPairing ? L("正在验证并配对…") : L("关联并开始同步"))
                    }
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(state.isPairing || state.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 500)
        .background(PrismColors.surfaceBase)
        .onAppear {
            if !state.initializedFromPreselect, let node = preselectedNode {
                state.initializedFromPreselect = true
                state.selectedNodeID = node.id
                state.selectedNode = node
                state.inputText = node.hostPort
            }
        }
    }

    private func isAlreadyPaired(_ node: DiscoveredSessionNode) -> Bool {
        if let nid = node.nodeID, config.pairedNodes.contains(where: { $0.nodeID == nid }) {
            return true
        }
        return config.pairedNodes.contains(where: { $0.hostPort == node.hostPort })
    }

    private func discoveredRow(_ node: DiscoveredSessionNode) -> some View {
        let isSelected = state.selectedNodeID == node.id
        let paired = isAlreadyPaired(node)
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            state.selectedNodeID = node.id
            state.selectedNode = node
            state.inputText = node.hostPort
            state.errorMessage = nil
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(node.pairingOpen ? PrismColors.statusSafeText : (node.online ? PrismColors.statusInfoText : PrismColors.textTertiary))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(node.nodeName)
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        PrismBadgePill(
                            text: node.source.displayLabel,
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary
                        )
                        if paired {
                            PrismBadgePill(
                                text: L("已关联"),
                                textColor: PrismColors.statusSafeText,
                                bgTint: .green
                            )
                        } else if node.pairingOpen {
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
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer()
                Text(node.online ? L("在线") : L("离线"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(node.online ? PrismColors.statusSafeText : PrismColors.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(shape.fill(isSelected ? PrismColors.fillSecondary : PrismColors.surfaceCard))
            .overlay(
                shape.strokeBorder(isSelected ? PrismColors.actionPrimary : PrismColors.borderSubtle, lineWidth: isSelected ? 1 : 0.5)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private func submitPair() {
        let rawInput = state.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = state.codeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawInput.isEmpty else { return }

        state.isPairing = true
        state.errorMessage = nil

        Task {
            do {
                if let node = state.selectedNode, node.hostPort == rawInput, code.count == 6 {
                    _ = try await controller.pairDiscoveredNode(node, code: code)
                } else {
                    _ = try await controller.pairNode(uriOrHostPort: rawInput, code: code.isEmpty ? nil : code)
                }
                isPresented = false
            } catch {
                state.errorMessage = error.localizedDescription
            }
            state.isPairing = false
        }
    }
}

// MARK: - Formatting Helper

private enum AISessionDateFormatter {
    private static let relative = Locked<RelativeDateTimeFormatter>({
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }())

    private static let full = Locked<DateFormatter>({
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }())

    static func relativeString(from date: Date) -> String {
        relative.withLock { $0.localizedString(for: date, relativeTo: Date()) }
    }

    static func relativeString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return relativeString(from: date)
    }

    static func fullString(fromMs ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return full.withLock { $0.string(from: date) }
    }
}
