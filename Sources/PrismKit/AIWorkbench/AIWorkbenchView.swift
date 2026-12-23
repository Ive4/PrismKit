// SPDX-License-Identifier: MIT

import SwiftUI

@MainActor
private final class AIWorkbenchUIState: ObservableObject {
    @Published var selectedDomain: AIWorkbenchDomain = .localModels
    @Published var isLogSheetPresented = false
    @Published var isLanSyncDevicesPresented = false
}

struct AIWorkbenchView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let onOpenSettings: () -> Void

    @StateObject private var ui = AIWorkbenchUIState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sidebar(palette: palette)
                    .frame(width: PrismLayout.sidebarWidth)
                    .background { VisualEffect(material: .sidebar).ignoresSafeArea() }
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(palette.sidebarSeparator)
                            .frame(width: 0.5)
                            .ignoresSafeArea()
                    }

                detailPane(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvasBackground.ignoresSafeArea())
            }

            if let toast = controller.toast {
                CleanerFloatingToast(
                    message: toast.message,
                    actionTitle: toast.actionTitle,
                    action: toast.action,
                    symbol: toast.symbol,
                    tint: toast.tint,
                    lineLimit: toast.isError ? 2 : 1,
                    onDismiss: { controller.toast = nil }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 880, idealWidth: 1040, minHeight: 560, idealHeight: 680)
        .animation(.easeOut(duration: 0.2), value: controller.toast?.id)
        .sheet(isPresented: $ui.isLogSheetPresented) {
            AITerminalLogSheet(controller: controller, isPresented: $ui.isLogSheetPresented)
        }
        .sheet(isPresented: $ui.isLanSyncDevicesPresented) {
            AILanSyncDevicesSheet(controller: controller, isPresented: $ui.isLanSyncDevicesPresented)
        }
        .onReceive(NotificationCenter.default.publisher(for: AIWorkbenchWindowController.selectDomainNotification)) { note in
            if let domain = note.object as? AIWorkbenchDomain {
                ui.selectedDomain = domain
            }
        }
    }

    private func sidebar(palette: SettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            HStack(spacing: 9) {
                IconBadge(symbol: "cpu.fill", tint: .purple, size: PrismLayout.sidebarHeaderIconSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("AI 工作台"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(controller.sidebarSubtitle)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("工作区"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                    ForEach(AIWorkbenchDomain.allCases) { domain in
                        sidebarRow(domain)
                    }
                }
                .padding(.horizontal, 10)
            }

            Spacer(minLength: 8)

            AISidebarStatusPod(
                controller: controller,
                palette: palette,
                onTapActiveDownload: {
                    ui.selectedDomain = .localModels
                    controller.selectedSegment = .explore
                },
                onOpenLogs: {
                    ui.isLogSheetPresented = true
                },
                onTapMemoryAlert: {
                    ui.selectedDomain = .memoryAndSessions
                    controller.selectedMemorySegment = controller.memoryStagingPendingCount > 0 ? .inbox : .vault
                },
                onTapLanSync: {
                    ui.isLanSyncDevicesPresented = true
                }
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            HStack {
                Button {
                    ui.isLogSheetPresented = true
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .help(L("查看诊断日志"))
                .accessibilityLabel(L("查看诊断日志"))

                Spacer()

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .help(L("AI 中心设置"))
                .accessibilityLabel(L("AI 中心设置"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func sidebarRow(_ domain: AIWorkbenchDomain) -> some View {
        let isSelected = ui.selectedDomain == domain
        return PrismSidebarRow(
            symbol: domain.symbol,
            tint: domain.tint,
            title: domain.title,
            isSelected: isSelected,
            action: { ui.selectedDomain = domain }
        ) { activeSelected in
            if domain == .localModels, controller.hubManagedCount > 0 {
                sidebarCountPill("\(controller.hubManagedCount)", activeSelected: activeSelected)
            } else if domain == .skills {
                HStack(spacing: 4) {
                    if controller.skillsHasAlert {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                    }
                    if controller.skillsBadgeCount > 0 {
                        sidebarCountPill("\(controller.skillsBadgeCount)", activeSelected: activeSelected)
                    }
                }
            } else if domain == .mcp {
                HStack(spacing: 4) {
                    if controller.mcpHasAlert {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                    }
                    if controller.mcpBadgeCount > 0 {
                        sidebarCountPill("\(controller.mcpBadgeCount)", activeSelected: activeSelected)
                    }
                }
            } else if domain == .agents {
                if controller.enabledAgentsCount > 0 {
                    sidebarCountPill("\(controller.enabledAgentsCount)", activeSelected: activeSelected)
                }
            } else if domain == .memoryAndSessions {
                HStack(spacing: 4) {
                    if controller.memoryHasAlert {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                    }
                    if controller.memoryStagingPendingCount > 0 {
                        sidebarCountPill("\(controller.memoryStagingPendingCount)", activeSelected: activeSelected)
                    }
                }
            } else if domain.isPlannedPlaceholder {
                Text(L("规划中"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(activeSelected ? Color.white.opacity(0.9) : Color.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(activeSelected ? Color.white.opacity(0.20) : Color.primary.opacity(0.06))
                    )
            }
        }
    }

    private func sidebarCountPill(_ text: String, activeSelected: Bool) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(activeSelected ? Color.white.opacity(0.9) : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                Capsule().fill(activeSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07))
            )
    }

    @ViewBuilder
    private func detailPane(palette: SettingsPalette) -> some View {
        switch ui.selectedDomain {
        case .localModels:
            AILocalModelsHostView(
                controller: controller,
                configStore: configStore,
                palette: palette,
                onOpenLogs: { ui.isLogSheetPresented = true }
            )
        case .skills:
            AISkillsManagerView(controller: controller, palette: palette)
        case .mcp:
            AIMCPManagerView(controller: controller, palette: palette)
        case .agents:
            AIAgentsSettingsView(controller: controller, palette: palette)
        case .memoryAndSessions:
            AIMemorySessionsView(controller: controller, palette: palette)
        }
    }
}

private struct AILocalModelsHostView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let palette: SettingsPalette
    let onOpenLogs: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            // 48pt single-row top bar
            HStack(spacing: 10) {
                PrismSegmentedControl(
                    items: AILocalModelsSegment.allCases,
                    selection: Binding(
                        get: { controller.selectedSegment },
                        set: { controller.selectSegmentByUser($0) }
                    ),
                    title: { $0.shortTitle },
                    dotColor: { seg in
                        if seg == .explore && controller.hasActiveDownloads { return .blue }
                        if seg == .unmanaged && controller.hubUnmanagedCount > 0 { return .orange }
                        if seg == .health && controller.hubHealthIssueCount > 0 { return .red }
                        return nil
                    },
                    equalWidth: false
                )

                Spacer(minLength: 8)

                Menu {
                    Button(L("一键扫描全机模型")) {
                        Task { await controller.scanModelHubWithToast() }
                    }
                    Button(L("一键纳管未纳管模型（%ld）", controller.hubUnmanagedCount)) {
                        Task { await controller.adoptAllUnmanaged() }
                    }
                    .disabled(controller.hubUnmanagedCount == 0)
                    Button(L("一键去重省空间（预览…）")) {
                        Task { await controller.openDedupePreview() }
                    }
                    Button(L("一键清理残余分片")) {
                        Task { await controller.cleanupHubPartials() }
                    }
                    Divider()
                    Button(L("一键全部卸载常驻显存")) {
                        Task { await controller.unloadAllModels() }
                    }
                    .disabled(controller.runningModels.isEmpty)
                    Divider()
                    Button(L("中央库存储位置与迁移…")) {
                        controller.isStorageSheetPresented = true
                    }
                    Button(L("自定义扫描目录…")) {
                        controller.isScanRootsSheetPresented = true
                    }
                } label: {
                    Text(L("一键处理"))
                        .font(.system(size: 12.5, weight: .medium))
                }
                .menuStyle(.borderedButton)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .fixedSize()

                SettingsStatusPill(
                    text: L("%ld GB", controller.totalMemoryGB),
                    symbol: "memorychip",
                    tint: .secondary
                )

                Button {
                    Task { await controller.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .disabled(controller.isRefreshing)
                .help(L("重新检测"))
                .accessibilityLabel(L("重新检测"))
            }
            .frame(height: 36)
            .padding(.top, 12)
            .padding(.horizontal, PrismLayout.canvasPadding)

            // Single primary card stage (no nested thick card-in-card borders)
            PrismStageCard {
                switch controller.unifiedStatus {
                case .coreUnavailable(let reason, let isMissing):
                    coreUnavailableView(reason: reason, isMissing: isMissing)
                default:
                    switch controller.selectedSegment {
                    case .hub:
                        AIModelHubManagedView(controller: controller, configStore: configStore, palette: palette)
                    case .unmanaged:
                        AIModelHubUnmanagedView(controller: controller, palette: palette)
                    case .health:
                        AIModelHubHealthView(controller: controller, palette: palette)
                    case .explore:
                        AIModelExploreView(controller: controller, configStore: configStore, palette: palette)
                    case .benchmark:
                        if case .ollamaNotInstalled = controller.unifiedStatus {
                            ollamaNotInstalledView
                        } else {
                            AIQuickBenchmarkView(controller: controller, palette: palette)
                        }
                    }
                }
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.bottom, 18)
        }
        .sheet(item: $controller.pendingDedupePreview) { preview in
            AIDedupePreviewSheet(
                preview: preview,
                onCancel: { controller.pendingDedupePreview = nil },
                onConfirm: { Task { await controller.confirmApplyDedupe(planID: preview.planID) } }
            )
        }
        .sheet(item: $controller.pendingHubDelete) { pending in
            AIModelHubDeleteConfirmSheet(
                pending: pending,
                onCancel: { controller.pendingHubDelete = nil },
                onConfirm: { unlinkOnly in Task { await controller.confirmDeleteHubAsset(pending, unlinkOnly: unlinkOnly) } }
            )
        }
        .sheet(isPresented: $controller.isStorageSheetPresented) {
            AIModelHubStorageSheet(controller: controller, isPresented: $controller.isStorageSheetPresented)
        }
        .sheet(isPresented: $controller.isScanRootsSheetPresented) {
            AIModelHubScanRootsSheet(controller: controller, isPresented: $controller.isScanRootsSheetPresented)
        }
        .sheet(item: $controller.pendingCrossVolumeAdopt) { pending in
            AICrossVolumeAdoptSheet(
                pending: pending,
                onCancel: { controller.pendingCrossVolumeAdopt = nil },
                onConfirm: {
                    controller.pendingCrossVolumeAdopt = nil
                    Task { await controller.adoptHubAssets(paths: pending.paths, mode: pending.mode, allowCrossVolumeCopy: true) }
                }
            )
        }
    }

    private func coreUnavailableView(reason: String, isMissing: Bool) -> some View {
        CleanerHeroStage(
            symbol: "exclamationmark.triangle.fill",
            tint: .red,
            title: L("AI 核心引擎未就绪"),
            subtitle: reason,
            highlights: [],
            primaryTitle: isMissing ? L("修复核心组件…") : L("重启核心引擎"),
            primarySymbol: "arrow.clockwise",
            primaryAction: {
                if isMissing {
                    onOpenLogs()
                } else {
                    controller.restartCoreEngine()
                }
            },
            secondaryTitle: L("查看诊断日志"),
            secondaryAction: onOpenLogs
        )
    }

    private var ollamaNotInstalledView: some View {
        CleanerHeroStage(
            symbol: "cpu.fill",
            tint: .purple,
            title: L("尚未检测到 Ollama CLI"),
            subtitle: L("PrismKit 轻量托管本机 Ollama，不打包多余推理引擎、主包体零膨胀。请先安装 Homebrew 版 Ollama 或选择已有路径。"),
            highlights: [
                CleanerHeroHighlight(symbol: "shippingbox", text: L("零包体膨胀")),
                CleanerHeroHighlight(symbol: "arrow.down.circle", text: L("多源模型下载")),
                CleanerHeroHighlight(symbol: "memorychip", text: L("一键显存回收")),
            ],
            primaryTitle: L("复制 brew install ollama"),
            primarySymbol: "doc.on.doc",
            primaryAction: {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString("brew install ollama", forType: .string)
                controller.showToast(L("已复制命令，请在终端粘贴执行"), symbol: "checkmark.circle.fill", tint: .green)
            },
            secondaryTitle: L("选择已有 ollama…"),
            secondaryAction: {
                let panel = NSOpenPanel()
                panel.title = L("选择 ollama 可执行文件")
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.showsHiddenFiles = true
                panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
                if panel.runModal() == .OK, let url = panel.url {
                    configStore.config.aiCenter.customOllamaPath = url.path
                    Task {
                        await controller.pushRuntimeConfigToCore()
                        await controller.refreshAll()
                    }
                }
            },
            footer: {
                VStack(spacing: 6) {
                    Text(L("提示：建议仅安装 Homebrew 版 ollama CLI，避免与官方 Ollama.app 争抢 11434 端口。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Button(L("打开 Ollama 官网")) {
                            if let url = URL(string: "https://ollama.com/download") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.hoverLink)
                        .font(.system(size: 12))

                        Button(L("重新检测")) {
                            Task { await controller.refreshAll() }
                        }
                        .buttonStyle(.hoverLink)
                        .font(.system(size: 12))
                    }
                }
            }
        )
    }
}
