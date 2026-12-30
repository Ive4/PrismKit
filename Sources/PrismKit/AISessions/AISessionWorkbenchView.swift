// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class AIHubShellUIState: ObservableObject {
    @Published var activePage: AIHubPage = .overview
    @Published var activeSettingsSection: AIHubSettingsSection = .general
    @Published var isStatusPopoverOpen: Bool = false
    @Published var isCommandPalettePresented: Bool = false
    @Published var distillSheetTarget: AIHubDistillSheetTarget? = nil
    @Published var pairSheetTarget: AIHubPairSheetTarget? = nil
    @Published var hasInitializedLanding: Bool = false
}

struct AISessionWorkbenchView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = AIHubShellUIState()
    @StateObject private var sessionsUI = AIHubSessionsUIState()
    @StateObject private var inboxUI = AIMemoryInboxUIState()
    @StateObject private var knowledgeUI = AIMemoryKnowledgeUIState()
    @StateObject private var distillUI = AIMemoryDistillUIState()
    @StateObject private var contextUI = AIMemoryContextUIState()

    private var vaultReady: Bool {
        !memoryConfig.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var enabledRemotes: [PairedSessionNode] {
        config.pairedNodes.filter(\.enabled)
    }

    private var onlineRemoteCount: Int {
        enabledRemotes.filter { controller.nodeStates[$0.nodeID]?.online == true }.count
    }

    private var offlineRemoteCount: Int {
        enabledRemotes.filter { controller.nodeStates[$0.nodeID]?.connectionStatus == .offline }.count
    }

    private var remoteSessionCount: Int {
        max(0, controller.totalSessionCount - controller.localSessionCount)
    }

    private var gatewayAddress: String {
        let port = controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
        return "127.0.0.1:\(port)"
    }

    private var statusLevel: AIHubStatusDot.Level {
        guard controller.gatewayRunning else { return .off }
        return offlineRemoteCount > 0 ? .warn : .ok
    }

    private var statusTitle: String {
        if !controller.gatewayRunning { return L("检索网关未开启") }
        if offlineRemoteCount > 0 { return L("%ld 台设备离线", offlineRemoteCount) }
        return L("网关运行中")
    }

    private var statusSubtitle: String {
        if !controller.gatewayRunning { return L("CLI 将回退为直接读库") }
        if offlineRemoteCount > 0 { return L("离线设备使用本地缓存") }
        let syncText = controller.isSyncing
            ? L("同步中…")
            : (controller.lastSyncAt.map { AIHubFormatter.relativeString(from: $0) } ?? L("已就绪"))
        return "\(onlineRemoteCount + 1)/\(enabledRemotes.count + 1) \(L("在线")) · \(syncText)"
    }

    private var hasLintIssues: Bool {
        guard let lint = memoryController.lintReport else { return false }
        return !lint.brokenLinks.isEmpty
            || !lint.unprocessedRaw.isEmpty
            || !lint.orphanNotes.isEmpty
            || !lint.unindexedWiki.isEmpty
            || lint.hotLineCount > lint.hotMaxLines
    }

    private var hasDistillReviewReady: Bool {
        !memoryController.isRunningAgent && (memoryController.diffReport?.changedFiles.isEmpty == false)
    }

    private var activeToast: (message: String, symbol: String, isError: Bool, id: UUID, dismiss: () -> Void)? {
        if let t = memoryController.toast {
            return (t.message, t.symbol, t.isError, t.id, { memoryController.toast = nil })
        }
        if let t = controller.toast {
            return (t.message, t.symbol, t.isError, t.id, { controller.toast = nil })
        }
        return nil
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

                mainContent
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase.ignoresSafeArea())
            }

            if ui.isStatusPopoverOpen {
                Color.black.opacity(0.001)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        ui.isStatusPopoverOpen = false
                    }

                statusPopover
                    .padding(.leading, 10)
                    .padding(.bottom, 54)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }

            if ui.isCommandPalettePresented {
                AIHubCommandPaletteView(
                    sessionController: controller,
                    memoryController: memoryController,
                    memoryConfig: $memoryConfig,
                    isPresented: $ui.isCommandPalettePresented,
                    onGoPage: { go($0) },
                    onOpenSession: { openSession($0) },
                    onOpenNote: { openNote($0) },
                    onOpenInbox: { openInbox($0) },
                    onStartDistill: { startDistill() },
                    onNewInboxItem: {
                        go(.inbox)
                        inboxUI.beginNew(defaultProject: controller.availableProjects.first ?? "")
                    },
                    onOpenPairDevice: {
                        go(.devices)
                        ui.pairSheetTarget = AIHubPairSheetTarget(discoveredNode: nil)
                    },
                    onCopyContext: {
                        copyCurrentContext()
                    }
                )
                .transition(.opacity)
            }

            if let target = ui.distillSheetTarget {
                AIHubDistillToMemorySheet(
                    target: target,
                    isPresented: Binding(
                        get: { ui.distillSheetTarget != nil },
                        set: { if !$0 { ui.distillSheetTarget = nil } }
                    ),
                    onSubmit: { kind, title, content, why, project, targetPath, sessionID in
                        let ok = await memoryController.proposeItem(
                            kind: kind,
                            title: title,
                            content: content,
                            why: why,
                            project: project,
                            sessionGlobalID: sessionID,
                            targetPath: targetPath
                        )
                        if ok {
                            await memoryController.refreshSessionMemoryLinks(sessions: controller.sessions)
                        }
                        return ok
                    }
                )
                .transition(.opacity)
            }

            if let pairTarget = ui.pairSheetTarget {
                AIHubPairDeviceSheet(
                    controller: controller,
                    preselectedNode: pairTarget.discoveredNode,
                    isPresented: Binding(
                        get: { ui.pairSheetTarget != nil },
                        set: { if !$0 { ui.pairSheetTarget = nil } }
                    )
                )
                .transition(.opacity)
            }

            if let toast = activeToast {
                HStack {
                    Spacer(minLength: 0)
                    PrismFloatingToast(
                        message: toast.message,
                        symbol: toast.symbol,
                        tint: toast.isError ? .red : .green,
                        lineLimit: toast.isError ? 2 : 1,
                        onDismiss: toast.dismiss
                    )
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 980, idealWidth: 1320, minHeight: 640, idealHeight: 825)
        .animation(PrismMotion.toast, value: activeToast?.id)
        .animation(PrismMotion.hover, value: ui.isStatusPopoverOpen)
        .onAppear {
            Task { await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true) }
            if !ui.hasInitializedLanding {
                ui.hasInitializedLanding = true
                controller.refreshAvailableInterfaces()
                applyPendingOrLandingPage()
                Task {
                    await memoryController.refreshAll()
                    await memoryController.refreshSessionMemoryLinks(sessions: controller.sessions)
                }
            }
        }
        .onChange(of: controller.sessions) {
            guard vaultReady else { return }
            Task {
                await memoryController.refreshSessionMemoryLinks(sessions: controller.sessions)
            }
        }
        .onChange(of: controller.lastSyncAt) {
            guard vaultReady else { return }
            Task {
                await memoryController.refreshStatusAndInbox()
            }
        }
        .onChange(of: controller.pendingOpenMemory) {
            if controller.pendingOpenMemory {
                controller.pendingOpenMemory = false
                go(.inbox)
            }
        }
        .onChange(of: controller.pendingOpenDeviceManager) {
            if controller.pendingOpenDeviceManager {
                controller.pendingOpenDeviceManager = false
                go(.devices)
            }
        }
        .onChange(of: controller.pendingOpenSettingsTab) {
            if let tab = controller.pendingOpenSettingsTab {
                controller.pendingOpenSettingsTab = nil
                ui.activeSettingsSection = AIHubSettingsSection(legacyTab: tab)
                go(.settings)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.openPageNotification)) { note in
            if let raw = note.userInfo?["page"] as? String, let page = AIHubPage(rawValue: raw) {
                go(page)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.openSessionsNotification)) { _ in
            go(.sessions)
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.openMemoryNotification)) { _ in
            go(.inbox)
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.toggleSettingsNotification)) { _ in
            go(ui.activePage == .settings ? .overview : .settings)
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.toggleCommandPaletteNotification)) { _ in
            ui.isStatusPopoverOpen = false
            ui.distillSheetTarget = nil
            ui.pairSheetTarget = nil
            ui.isCommandPalettePresented.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: AISessionWindowController.dismissOverlayNotification)) { _ in
            if ui.isCommandPalettePresented {
                ui.isCommandPalettePresented = false
            } else if ui.distillSheetTarget != nil {
                ui.distillSheetTarget = nil
            } else if ui.pairSheetTarget != nil {
                ui.pairSheetTarget = nil
            } else if ui.isStatusPopoverOpen {
                ui.isStatusPopoverOpen = false
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHubTitlebarDragArea().frame(height: PrismLayout.trafficLightClearance)

            HStack(spacing: 10) {
                AIHubBrandIconView(variant: .color, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("AI 记忆"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("会话 · 知识 · 设备"))
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .background(AIHubTitlebarDragArea())

            Button {
                ui.isStatusPopoverOpen = false
                ui.isCommandPalettePresented = true
            } label: {
                HoverReader { hovering in
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(L("搜索或执行命令"))
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        AIHubKeycap(label: "⌘K")
                    }
                    .foregroundStyle(hovering ? PrismColors.textSecondary : PrismColors.textTertiary)
                    .padding(.leading, 10)
                    .padding(.trailing, 5)
                    .frame(height: 28)
                    .background(Capsule(style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                    .overlay(Capsule(style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5).allowsHitTesting(false))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    // Top group: Overview
                    navRow(.overview)

                    // Sessions group
                    VStack(alignment: .leading, spacing: 1) {
                        navGroupLabel(L("会话"))
                        navRow(.sessions)
                    }

                    // Memory group
                    VStack(alignment: .leading, spacing: 1) {
                        navGroupLabel(L("记忆"))
                        navRow(.inbox)
                        navRow(.knowledge)
                        navRow(.distill)
                        navRow(.context)
                    }

                    // Connections group
                    VStack(alignment: .leading, spacing: 1) {
                        navGroupLabel(L("连接"))
                        navRow(.devices)
                        navRow(.integrations)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 0)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            // Persistent Bottom Footer
            HStack(spacing: 2) {
                Button {
                    ui.isStatusPopoverOpen.toggle()
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 9) {
                            AIHubStatusDot(level: statusLevel)
                            VStack(alignment: .leading, spacing: 0.5) {
                                Text(statusTitle)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                Text(statusSubtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .lineLimit(1)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .fill((hovering || ui.isStatusPopoverOpen) ? PrismColors.surfaceCardHover : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)

                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .row,
                    isLoading: controller.isSyncing,
                    helpText: L("立即同步 (⌘R)")
                ) {
                    Task { await controller.syncAllNodes() }
                }
                .disabled(controller.isSyncing)

                footerSettingsButton
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
    }

    private func navGroupLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.horizontal, 8)
            .padding(.bottom, 3)
    }

    private func navRow(_ page: AIHubPage) -> some View {
        PrismSidebarRow(
            symbol: page.symbol,
            tint: .secondary,
            title: page.title,
            isSelected: ui.activePage == page
        ) {
            go(page)
        } trailing: { _ in
            navTrailing(for: page)
        }
        .help(page.shortcutHint.map { "\(page.title) (\($0))" } ?? page.title)
    }

    @ViewBuilder
    private func navTrailing(for page: AIHubPage) -> some View {
        switch page {
        case .sessions:
            if controller.totalSessionCount > 0 {
                Text("\(controller.totalSessionCount)")
                    .font(PrismTypography.numbers(11, weight: .medium))
                    .foregroundStyle(PrismColors.textTertiary)
            }
        case .inbox:
            if vaultReady, let pending = memoryController.status?.pendingInboxCount, pending > 0 {
                Text("\(pending)")
                    .font(PrismTypography.numbers(10.5, weight: .semibold))
                    .foregroundStyle(PrismColors.statusCheckText)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 18, minHeight: 17)
                    .background(Capsule(style: .continuous).fill(PrismColors.statusCheckFill))
            }
        case .knowledge:
            if vaultReady && hasLintIssues {
                Circle()
                    .fill(PrismColors.statusCheckText)
                    .frame(width: 7, height: 7)
            }
        case .distill:
            if vaultReady {
                if memoryController.isRunningAgent || memoryController.isCommitting || memoryController.isDiscardingChanges {
                    ProgressView().controlSize(.mini).scaleEffect(0.65)
                } else if hasDistillReviewReady {
                    Text(L("待提交"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PrismColors.statusInfoText)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 17)
                        .background(Capsule(style: .continuous).fill(PrismColors.statusInfoFill))
                } else if let undistilled = memoryController.status?.undistilledSessionCount, undistilled > 0 {
                    Text("\(undistilled)")
                        .font(PrismTypography.numbers(11, weight: .medium))
                        .foregroundStyle(PrismColors.textTertiary)
                }
            }
        case .devices:
            if offlineRemoteCount > 0 {
                Circle()
                    .fill(PrismColors.statusCheckText)
                    .frame(width: 7, height: 7)
            }
        case .integrations:
            if !controller.gatewayRunning {
                Circle()
                    .fill(PrismColors.textTertiary)
                    .frame(width: 7, height: 7)
            }
        default:
            EmptyView()
        }
    }

    private var footerSettingsButton: some View {
        let isActive = ui.activePage == .settings
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return Button {
            go(.settings)
        } label: {
            HoverReader { hovering in
                Image(systemName: "gearshape")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isActive || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(shape.fill(isActive ? PrismColors.fillSecondary : (hovering ? PrismColors.fillSecondaryHover : Color.clear)))
                    .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .help(L("设置 (⌘,)"))
        .accessibilityLabel(L("设置 (⌘,)"))
    }

    // MARK: - Status Popover

    private var statusPopover: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                AIHubStatusDot(level: statusLevel)
                Text(statusTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
            }

            VStack(spacing: 6) {
                popoverKV(L("检索网关"), controller.gatewayRunning ? gatewayAddress : L("未开启"), mono: true)
                popoverKV(L("本机角色"), config.roleMode.title)
                popoverKV(L("设备"), "\(onlineRemoteCount + 1) / \(enabledRemotes.count + 1) \(L("在线"))")
                popoverKV(L("会话索引"), L("本机 %ld · 远端 %ld", controller.localSessionCount, remoteSessionCount), mono: true)
                popoverKV(L("上次同步"), controller.isSyncing ? L("同步中…") : (controller.lastSyncAt.map { AIHubFormatter.relativeString(from: $0) } ?? L("尚未同步")))
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: 6) {
                if !controller.gatewayRunning {
                    Button(L("启动网关")) {
                        controller.setGatewayManuallyRunning(true)
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }
                Button(L("设备")) {
                    go(.devices)
                }
                .buttonStyle(.prism(.quiet, size: .small))

                Button(L("接入")) {
                    go(.integrations)
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 290)
        .background(shape.fill(PrismColors.surfaceRaised))
        .overlay(shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.5).allowsHitTesting(false))
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 5)
    }

    private func popoverKV(_ key: String, _ value: String, mono: Bool = false) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 12))
                .foregroundStyle(PrismColors.textTertiary)
            Spacer()
            Text(verbatim: value)
                .font(mono ? PrismTypography.monospaced(11.5) : .system(size: 12))
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(1)
        }
    }

    // MARK: - Main Content Router

    @ViewBuilder
    private var mainContent: some View {
        switch ui.activePage {
        case .overview:
            AIHubOverviewView(
                sessionController: controller,
                sessionConfig: $config,
                memoryController: memoryController,
                memoryConfig: $memoryConfig,
                onGoPage: { go($0) },
                onGoToKnowledgeHealth: {
                    knowledgeUI.mode = .health
                    go(.knowledge)
                },
                onOpenSession: { openSession($0) },
                onStartDistill: { startDistill() },
                onOpenDistillDate: { dateKey in
                    distillUI.mode = .daily
                    memoryController.selectCalendarDate(dateKey)
                    go(.distill)
                }
            )

        case .sessions:
            AIHubSessionsView(
                sessionController: controller,
                sessionConfig: $config,
                memoryController: memoryController,
                memoryConfig: $memoryConfig,
                ui: sessionsUI,
                onOpenDistillSheet: { session, turn in
                    ui.distillSheetTarget = AIHubDistillSheetTarget(session: session, turn: turn)
                },
                onOpenInboxItem: { openInbox($0) },
                onOpenNote: { openNote($0) },
                onGoToDevices: { go(.devices) }
            )

        case .inbox:
            AIMemoryInboxView(
                memoryController: memoryController,
                sessionController: controller,
                memoryConfig: $memoryConfig,
                ui: inboxUI,
                onOpenSession: { openSession($0) },
                onOpenNote: { openNote($0) }
            )

        case .knowledge:
            AIMemoryKnowledgeView(
                memoryController: memoryController,
                sessionController: controller,
                memoryConfig: $memoryConfig,
                ui: knowledgeUI,
                onOpenSession: { openSession($0) },
                onGoToDistill: { go(.distill) }
            )

        case .distill:
            AIMemoryDistillView(
                memoryController: memoryController,
                sessionController: controller,
                memoryConfig: $memoryConfig,
                ui: distillUI,
                onGoToPendingSessions: {
                    sessionsUI.distillFilter = "pending"
                    go(.sessions)
                },
                onGoToInbox: { go(.inbox) },
                onGoToKnowledgeHealth: {
                    knowledgeUI.mode = .health
                    go(.knowledge)
                },
                onOpenRunnerSettings: {
                    ui.activeSettingsSection = .runner
                    go(.settings)
                },
                onOpenSession: { openSession($0) },
                onOpenNote: { openNote($0) }
            )

        case .context:
            AIMemoryContextView(
                memoryController: memoryController,
                sessionController: controller,
                memoryConfig: $memoryConfig,
                ui: contextUI,
                onOpenNote: { openNote($0) }
            )

        case .devices:
            AISessionDeviceManagerView(
                controller: controller,
                config: $config,
                onOpenPairSheet: { node in
                    ui.pairSheetTarget = AIHubPairSheetTarget(discoveredNode: node)
                },
                onOpenNetworkSettings: {
                    ui.activeSettingsSection = .sync
                    go(.settings)
                },
                onViewDeviceSessions: { nodeID in
                    controller.selectedNodeFilter = nodeID
                    go(.sessions)
                    Task { await controller.queryOnly() }
                }
            )

        case .integrations:
            AIHubIntegrationsView(
                sessionController: controller,
                sessionConfig: $config,
                memoryController: memoryController,
                memoryConfig: $memoryConfig,
                onGoToDevices: { go(.devices) },
                onOpenRunnerSettings: {
                    ui.activeSettingsSection = .runner
                    go(.settings)
                }
            )

        case .settings:
            AISessionInWindowSettingsView(
                controller: controller,
                config: $config,
                memoryController: memoryController,
                memoryConfig: $memoryConfig,
                selectedSection: $ui.activeSettingsSection,
                onOpenHostSettings: onOpenSettings
            )
        }
    }

    // MARK: - Navigation Helpers

    private static let lastPageDefaultsKey = "io.github.lingcore.winshun.aiHub.lastPage"

    private func go(_ page: AIHubPage) {
        ui.isStatusPopoverOpen = false
        ui.activePage = page
        if page != .settings {
            UserDefaults.standard.set(page.rawValue, forKey: Self.lastPageDefaultsKey)
        }
    }

    private func openSession(_ globalID: String) {
        controller.selectSession(globalID)
        go(.sessions)
    }

    private func openNote(_ path: String) {
        let targetLayer = AIMemoryKnowledgeUIState.targetLayer(for: path)
        knowledgeUI.searchDebounceTask?.cancel()
        knowledgeUI.prepareForNote(path: path, resolvedLayer: targetLayer)
        memoryController.searchQuery = ""
        memoryController.selectedLayer = targetLayer
        memoryController.beginNoteSelection(path: path)
        let alreadyOnKnowledge = (ui.activePage == .knowledge)
        go(.knowledge)
        Task {
            let note = await memoryController.selectNote(path: path)
            let resolvedPath = note?.path ?? path
            let resolvedLayer = note?.layer ?? targetLayer
            let layerChanged = (knowledgeUI.activeLayer != resolvedLayer || memoryController.selectedLayer != resolvedLayer)
            if layerChanged {
                knowledgeUI.activeLayer = resolvedLayer
                memoryController.selectedLayer = resolvedLayer
            }
            knowledgeUI.scrollTargetPath = resolvedPath
            knowledgeUI.scrollRequestID = UUID()
            if alreadyOnKnowledge || layerChanged {
                await memoryController.runSearch()
            }
        }
    }

    private func openInbox(_ itemID: String) {
        if let item = memoryController.inboxItems.first(where: { $0.id == itemID }) {
            memoryController.inboxFilterStatus = item.status
            inboxUI.loadFromItem(item)
        } else {
            inboxUI.selectedID = itemID
        }
        go(.inbox)
    }

    private func startDistill() {
        guard vaultReady else {
            go(.inbox)
            return
        }
        go(.distill)
        if !memoryController.isRunningAgent {
            Task { await memoryController.runAgentDistillation(weekly: false) }
        }
    }

    private func copyCurrentContext() {
        let project = contextUI.selectedProject.isEmpty ? nil : contextUI.selectedProject
        Task {
            await memoryController.refreshContext(project: project, maxChars: contextUI.maxChars)
            let md = memoryController.contextPreview?.markdown ?? ""
            if !md.isEmpty {
                AIHubFormatter.copy(md)
                memoryController.showToast(L("已复制上下文 Markdown · %ld 字符", md.count), symbol: "doc.on.doc")
            }
        }
    }

    private func applyPendingOrLandingPage() {
        if let tab = controller.pendingOpenSettingsTab {
            ui.activeSettingsSection = AIHubSettingsSection(legacyTab: tab)
            ui.activePage = .settings
            controller.pendingOpenSettingsTab = nil
        } else if controller.pendingOpenMemory {
            ui.activePage = .inbox
            controller.pendingOpenMemory = false
        } else if controller.pendingOpenDeviceManager {
            ui.activePage = .devices
            controller.pendingOpenDeviceManager = false
        } else {
            switch memoryConfig.defaultLandingTab {
            case .overview:
                ui.activePage = .overview
            case .last:
                if let raw = UserDefaults.standard.string(forKey: Self.lastPageDefaultsKey),
                   let saved = AIHubPage(rawValue: raw),
                   saved != .settings {
                    ui.activePage = saved
                } else {
                    ui.activePage = .overview
                }
            case .sessions:
                ui.activePage = .sessions
            case .inbox:
                ui.activePage = .inbox
            }
        }
    }
}
