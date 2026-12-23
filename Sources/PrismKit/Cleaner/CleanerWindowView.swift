// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct CleanerWindowView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @ObservedObject var appUpdateController: AppUpdateController = .shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    private var config: CleanerConfig { configStore.config.cleaner }

    static func selectionRequiresMole(
        _ selection: CleanerSidebarSelection,
        uninstallTab: CleanerUninstallTab
    ) -> Bool {
        _ = uninstallTab
        switch selection {
        case .smartScan, .module(.clean), .module(.analyze), .module(.slim):
            return true
        case .module(.uninstall), .module(.devCache), .module(.chat), .module(.largeFiles), .module(.purge), .module(.installer), .module(.appUpdate), .module(.optimize), .history, .whitelistAndSettings:
            return false
        }
    }

    private var currentSelectionRequiresMole: Bool {
        Self.selectionRequiresMole(controller.sidebarSelection, uninstallTab: controller.uninstallTab)
    }

    var body: some View {
        installedWorkspace
            .frame(minWidth: 840, idealWidth: 980, minHeight: 560, idealHeight: 660)
            .onAppear {
                controller.refreshEnvironmentIfNeeded(configStore: configStore)
                if controller.sidebarSelection == .module(.appUpdate) {
                    appUpdateController.refreshIfNeeded(configStore: configStore)
                }
            }
            .sheet(isPresented: $controller.isLogSheetPresented) {
                CleanerTerminalLogSheet(
                    cleanerLogStore: controller.logStore,
                    appUpdateLogStore: appUpdateController.logStore,
                    activeTab: $controller.activeLogTab,
                    isPresented: $controller.isLogSheetPresented
                )
            }
            .sheet(item: $controller.inspectedPathTarget) { target in
                CleanerPathInspectorSheet(target: target, controller: controller, isPresented: $controller.inspectedPathTarget)
            }
            .sheet(item: $appUpdateController.manualCaskPickerApp) { app in
                ManualCaskPickerSheet(app: app, controller: appUpdateController, configStore: configStore)
            }
    }

    // MARK: - 未安装 Mole 引导内容（仅在依赖 Mole 的模块内显示）

    private var onboardingContent: some View {
        Group {
            if case .installing(let status) = controller.phase {
                CleanerScanningStage(
                    symbol: "arrow.down.circle.fill",
                    tint: .mint,
                    title: L("正在安装 Mole 清理引擎"),
                    detail: status,
                    subtitle: L("从 GitHub 安装到 ~/.local/bin（GPL-3.0，无需密码），完成后自动扫描。"),
                    onStop: { controller.cancel(slot: .installMole) }
                )
            } else {
                CleanerHeroStage(
                    symbol: "sparkles.rectangle.stack.fill",
                    tint: .mint,
                    title: L("清理与升级"),
                    subtitle: L("清理缓存、卸载应用、释放空间（基于开源 tw93/Mole）"),
                    highlights: [
                        CleanerHeroHighlight(symbol: "sparkles", text: L("智能扫描")),
                        CleanerHeroHighlight(symbol: "trash.square.fill", text: L("应用卸载")),
                        CleanerHeroHighlight(symbol: "chart.pie.fill", text: L("空间透镜")),
                    ],
                    primaryTitle: L("一键下载并安装 Mole"),
                    primarySymbol: "arrow.down.circle.fill",
                    primaryAction: {
                        controller.installMoleAutomatically(configStore: configStore, autoScanAfterInstall: true)
                    },
                    secondaryTitle: L("选择已有 mo…"),
                    secondaryAction: {
                        CleanerFilePickers.chooseCustomMoleExecutable(configStore: configStore, controller: controller)
                    }
                ) {
                    VStack(spacing: 10) {
                        HStack(spacing: 14) {
                            Button(L("重新检测")) {
                                controller.probeMole(customPath: config.customMolePath)
                            }
                            .buttonStyle(.hoverLink)
                            .font(.system(size: 12))
                            .disabled(controller.moleProbing)

                            Button(L("打开 GitHub")) {
                                controller.openMoleGitHub()
                            }
                            .buttonStyle(.hoverLink)
                            .font(.system(size: 12))

                            Button(L("先使用应用升级（Brew / mise）")) {
                                controller.selectSidebar(.module(.appUpdate))
                            }
                            .buttonStyle(.hoverLink)
                            .font(.system(size: 12))

                            if controller.logStore.hasLogs {
                                Button(L("查看安装日志")) {
                                    controller.activeLogTab = .cleaner
                                    controller.isLogSheetPresented = true
                                }
                                .buttonStyle(.hoverLink)
                                .font(.system(size: 12))
                            }
                        }

                        Text(L("从 GitHub 安装到 ~/.local/bin（GPL-3.0，无需密码），完成后自动扫描。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 主双栏工作台（对齐 SettingsView 视觉体系）

    private var installedWorkspace: some View {
        let palette = SettingsPalette(colorScheme)
        return HStack(spacing: 0) {
            sidebar
                .frame(width: PrismLayout.sidebarWidth)
                .background {
                    VisualEffect(material: .sidebar).ignoresSafeArea()
                }
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.canvasBackground.ignoresSafeArea())
        }
    }

    private var sidebar: some View {
        let palette = SettingsPalette(colorScheme)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                IconBadge(symbol: "sparkles.rectangle.stack.fill", tint: .mint, size: PrismLayout.sidebarHeaderIconSize)
                VStack(alignment: .leading, spacing: 0.5) {
                    Text(L("清理与升级"))
                        .font(.system(size: 13.5, weight: .semibold))
                    if case .available(_, let version) = controller.moleAvailability {
                        Text(version)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(L("未安装 Mole"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, PrismLayout.trafficLightClearance)
            .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    sidebarSmartScanRow

                    ForEach(CleanerModuleGroup.allCases) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 1)

                            ForEach(group.modules) { module in
                                sidebarModuleRow(module)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 6) {
                if let disk = controller.diskSummary {
                    CleanerDiskMiniGauge(disk: disk)
                        .padding(.horizontal, 10)
                }

                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                VStack(alignment: .leading, spacing: 2) {
                    sidebarUtilityRow(
                        selection: .history,
                        symbol: "clock.arrow.circlepath",
                        title: L("清理记录"),
                        badgeText: config.recentRuns.isEmpty ? nil : "\(config.recentRuns.count)"
                    )

                    HStack(spacing: 4) {
                        sidebarUtilityRow(
                            selection: .whitelistAndSettings,
                            symbol: "shield.lefthalf.filled",
                            title: L("白名单与设置"),
                            badgeText: controller.whitelist.isEmpty ? nil : "\(controller.whitelist.count)"
                        )

                        Button {
                            controller.activeLogTab = (controller.sidebarSelection == .module(.appUpdate) ? .appUpdate : .cleaner)
                            controller.isLogSheetPresented = true
                        } label: {
                            HoverReader { hovering in
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: "terminal")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, height: 26)
                                    if controller.isAnyTaskRunning || appUpdateController.isBusy {
                                        Circle()
                                            .fill(controller.isAnyTaskRunning ? Color.mint : Color.blue)
                                            .frame(width: 6, height: 6)
                                            .offset(x: -3, y: 3)
                                    }
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.primary.opacity(hovering ? 0.065 : 0))
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .help(L("查看运行日志"))
                    }
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 10)
        }
    }

    private var sidebarSmartScanRow: some View {
        let isSelected = controller.sidebarSelection == .smartScan
        let isBusy = controller.isSmartScanBusy
        let badge: String? = {
            guard !isBusy else { return nil }
            if case .ready = controller.smartScanPhase, controller.smartCleanTotalBytes > 0 {
                return CleanerByteFormatter.format(controller.smartCleanTotalBytes)
            }
            return nil
        }()

        return PrismSidebarRow(
            symbol: "sparkles",
            tint: .mint,
            title: L("智能扫描"),
            isSelected: isSelected,
            action: { controller.selectSidebar(.smartScan) }
        ) { activeSelected in
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
            } else if let badge {
                sidebarBadgePill(badge, activeSelected: activeSelected)
            }
        }
    }

    private func sidebarModuleRow(_ module: CleanerModule) -> some View {
        let selection = CleanerSidebarSelection.module(module)
        let isSelected = controller.sidebarSelection == selection
        let isBusy = (module == .appUpdate) ? appUpdateController.isBusy : controller.isModuleBusy(module)
        let badge = isBusy ? nil : moduleBadge(for: module)

        return PrismSidebarRow(
            symbol: module.symbol,
            tint: module.tint,
            title: module.title,
            isSelected: isSelected,
            action: { controller.selectSidebar(selection) }
        ) { activeSelected in
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
            } else if let badge {
                sidebarBadgePill(badge, activeSelected: activeSelected)
            }
        }
    }

    private func sidebarBadgePill(_ text: String, activeSelected: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(activeSelected ? Color.white.opacity(0.92) : Color.secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(
                Capsule()
                    .fill(activeSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.08))
            )
            .lineLimit(1)
    }

    private func moduleBadge(for module: CleanerModule) -> String? {
        switch module {
        case .clean:
            if let preview = controller.molePreview, !preview.items.isEmpty {
                return CleanerByteFormatter.format(preview.estimatedTotalBytes)
            }
            return nil
        case .devCache:
            return controller.devCacheTotalBytes > 0
                ? CleanerByteFormatter.format(controller.devCacheTotalBytes)
                : nil
        case .chat:
            return controller.chatTotalBytes > 0
                ? CleanerByteFormatter.format(controller.chatTotalBytes)
                : nil
        case .largeFiles:
            return controller.largeFilesTotalBytes > 0
                ? CleanerByteFormatter.format(controller.largeFilesTotalBytes)
                : nil
        case .uninstall:
            switch controller.uninstallTab {
            case .homebrew:
                return appUpdateController.brewInstalled.isEmpty ? nil : "\(appUpdateController.brewInstalled.count)"
            case .leftovers:
                return controller.leftoverTotalBytes > 0
                    ? CleanerByteFormatter.format(controller.leftoverTotalBytes)
                    : nil
            case .installed:
                if controller.installedApps.isEmpty, controller.leftoverTotalBytes > 0 {
                    return CleanerByteFormatter.format(controller.leftoverTotalBytes)
                }
                return controller.installedApps.isEmpty ? nil : "\(controller.installedApps.count)"
            }
        case .installer:
            return controller.installerItems.isEmpty ? nil : "\(controller.installerItems.count)"
        case .appUpdate:
            return appUpdateController.unifiedUpdates.isEmpty ? nil : "\(appUpdateController.unifiedUpdates.count)"
        case .purge:
            if controller.purgeTab == .worktrees || controller.purgeItems.isEmpty {
                if controller.worktreeTotalBytes > 0 {
                    return CleanerByteFormatter.format(controller.worktreeTotalBytes)
                }
            }
            if !controller.purgeItems.isEmpty {
                let total = controller.purgeItems.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
                return CleanerByteFormatter.format(total)
            }
            return nil
        case .analyze:
            return nil
        case .optimize:
            guard let snapshot = controller.systemMaintenanceSnapshot else { return nil }
            if snapshot.reclaimableBytes > 0 {
                return CleanerByteFormatter.format(snapshot.reclaimableBytes)
            }
            if snapshot.orphanLaunchAgentCount > 0 {
                return L("%ld 孤儿", snapshot.orphanLaunchAgentCount)
            }
            return nil
        case .slim:
            if let preview = controller.slimPreview, !preview.apps.isEmpty {
                return CleanerByteFormatter.format(preview.totalBytes)
            }
            return nil
        }
    }

    private func sidebarUtilityRow(
        selection: CleanerSidebarSelection,
        symbol: String,
        title: String,
        badgeText: String?
    ) -> some View {
        let isSelected = controller.sidebarSelection == selection
        let activeSelected = isSelected && controlActiveState != .inactive
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)
        return Button {
            controller.selectSidebar(selection)
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5))
                        .frame(width: 16)
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let badgeText {
                        sidebarBadgePill(badgeText, activeSelected: activeSelected)
                    }
                }
                .foregroundStyle(activeSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(
                    shape.fill(
                        isSelected
                        ? (activeSelected ? Color.accentColor : Color.primary.opacity(0.12))
                        : (hovering ? Color.primary.opacity(0.055) : Color.clear)
                    )
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 右侧内容区与悬浮 Toast

    private var detailPane: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if !controller.hasFullDiskAccess {
                    fdaCompactStrip
                }

                activeModuleView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let notice = controller.notice {
                CleanerFloatingToast(
                    message: notice,
                    actionTitle: controller.lastAddedWhitelistPath != nil ? L("撤销") : nil,
                    action: controller.lastAddedWhitelistPath != nil ? { controller.undoLastWhitelistAdd() } : nil,
                    onDismiss: { controller.notice = nil }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, shouldRaiseToastAboveActionBar ? 58 : 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if controller.sidebarSelection == .module(.appUpdate), let updateNotice = appUpdateController.notice {
                CleanerFloatingToast(
                    message: updateNotice,
                    symbol: appUpdateController.noticeTint ? "exclamationmark.triangle.fill" : "info.circle.fill",
                    tint: appUpdateController.noticeTint ? .red : .blue,
                    lineLimit: 2,
                    onDismiss: { appUpdateController.notice = nil }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, shouldRaiseToastAboveActionBar ? 58 : 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: controller.notice)
        .animation(.easeOut(duration: 0.2), value: appUpdateController.notice)
    }

    private var fdaCompactStrip: some View {
        let isDark = colorScheme == .dark
        return HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text(L("未开启“完全磁盘访问权限”，将跳过 Safari、废纸篓等受保护目录。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            Button(L("前往授权")) {
                Permissions.openFullDiskAccessSettings()
            }
            .buttonStyle(.hoverLink)
            .font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(isDark ? 0.13 : 0.09))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.orange.opacity(0.22))
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var activeModuleView: some View {
        if !controller.isMoleInstalled && currentSelectionRequiresMole {
            onboardingContent
        } else {
            switch controller.sidebarSelection {
            case .smartScan:
                CleanerSmartScanView(configStore: configStore, controller: controller)
            case .module(.clean):
                CleanerCleanView(configStore: configStore, controller: controller)
            case .module(.devCache):
                CleanerDevCacheView(configStore: configStore, controller: controller)
            case .module(.chat):
                CleanerChatView(configStore: configStore, controller: controller)
            case .module(.largeFiles):
                CleanerLargeFilesView(configStore: configStore, controller: controller)
            case .module(.appUpdate):
                CleanerAppUpdateView(
                    configStore: configStore,
                    controller: appUpdateController,
                    onOpenSettings: { controller.selectSidebar(.whitelistAndSettings) },
                    onOpenLogs: {
                        controller.activeLogTab = .appUpdate
                        controller.isLogSheetPresented = true
                    },
                    onRequestUninstallBrew: { target in
                        controller.openUninstall(
                            forBrewTarget: target,
                            appUpdateController: appUpdateController,
                            configStore: configStore
                        )
                    }
                )
            case .module(.uninstall):
                CleanerUninstallView(
                    configStore: configStore,
                    controller: controller,
                    appUpdateController: appUpdateController
                )
            case .module(.installer):
                CleanerInstallerView(configStore: configStore, controller: controller)
            case .module(.purge):
                CleanerPurgeView(configStore: configStore, controller: controller)
            case .module(.analyze):
                CleanerAnalyzeView(configStore: configStore, controller: controller)
            case .module(.optimize):
                CleanerOptimizeView(configStore: configStore, controller: controller)
            case .module(.slim):
                CleanerSlimView(configStore: configStore, controller: controller)
            case .history:
                CleanerHistoryView(configStore: configStore, controller: controller)
            case .whitelistAndSettings:
                CleanerSettingsView(configStore: configStore, controller: controller, appUpdateController: appUpdateController)
            }
        }
    }

    private var shouldRaiseToastAboveActionBar: Bool {
        switch controller.sidebarSelection {
        case .smartScan:
            if case .ready = controller.smartScanPhase {
                return controller.smartTotalDiscoverableBytes > 0 || controller.smartTotalSelectedCount > 0
            }
            return false
        case .module(.clean):
            if case .ready = controller.phase {
                return !controller.sections.isEmpty
            }
            return false
        case .module(.devCache):
            if case .ready = controller.devCachePhase {
                return !controller.devCacheItems.isEmpty
            }
            return false
        case .module(.chat):
            if case .ready = controller.chatPhase {
                return !controller.chatItems.isEmpty
            }
            return false
        case .module(.largeFiles):
            if case .ready = controller.largeFilesPhase {
                return !controller.largeFileItems.isEmpty
            }
            return false
        case .module(.uninstall):
            switch controller.uninstallTab {
            case .leftovers:
                return controller.leftoverHasScanned && !controller.leftoverGroups.isEmpty && !controller.isLeftoverBusy
            case .homebrew:
                return controller.selectedBrewPackageForUninstall != nil && !controller.brewUninstallCleaning
            case .installed:
                return controller.uninstallPlan != nil && !controller.uninstallCleaning && !controller.uninstallLoadingPlan
            }
        case .module(.installer):
            return controller.installerHasScanned && !controller.installerItems.isEmpty && !controller.installerCleaning
        case .module(.appUpdate):
            switch appUpdateController.sidebarTab {
            case .updates:
                return appUpdateController.hasLoadedOnce
                    && !appUpdateController.filteredUnifiedUpdates.isEmpty
                    && !appUpdateController.isRefreshing
            case .migrate:
                return appUpdateController.migrateFilter == .convertible
                    && !appUpdateController.convertibleApps.isEmpty
                    && !appUpdateController.isMigrating
                    && !appUpdateController.isRefreshing
            case .homebrew, .mise:
                return false
            }
        case .module(.purge):
            if controller.purgeTab == .worktrees {
                return controller.worktreeHasScanned && !controller.worktreeItems.isEmpty && !controller.isWorktreeBusy
            }
            return controller.purgeHasScanned && !controller.purgeItems.isEmpty && !controller.purgeCleaning
        case .module(.optimize):
            return controller.systemMaintenanceSnapshot != nil
        case .module(.slim):
            return CleanerPlatform.isAppleSilicon && !(controller.slimPreview?.apps.isEmpty ?? true) && !controller.isSlimBusy
        default:
            return false
        }
    }
}
