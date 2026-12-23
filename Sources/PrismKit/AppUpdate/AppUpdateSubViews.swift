// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 1. 待升级中心（Homebrew + mise 统一视图）

struct AppUpdatesTabView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: AppUpdateController
    let onRequestUninstallBrew: (BrewUninstallTarget) -> Void

    var body: some View {
        VStack(spacing: 0) {
            contentStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controller.hasLoadedOnce && !controller.filteredUnifiedUpdates.isEmpty && !controller.isRefreshing {
                bottomActionBar
            }
        }
    }

    @ViewBuilder
    private var contentStage: some View {
        if controller.isRefreshing && !controller.hasLoadedOnce {
            CleanerScanningStage(
                symbol: "arrow.triangle.2.circlepath",
                tint: .blue,
                title: controller.isSyncingBrewIndex ? L("正在同步 Homebrew 索引…") : L("正在扫描可升级软件与工具…"),
                subtitle: L("同时检查 Homebrew Cask、Formula 与 mise 运行时"),
                onStop: { controller.cancel(slot: .refreshAll) }
            )
        } else if !controller.brewAvailability.isAvailable && !controller.miseAvailability.isAvailable && controller.hasLoadedOnce {
            CleanerHeroStage(
                symbol: "terminal.fill",
                tint: .orange,
                title: L("未检测到 Homebrew 或 mise"),
                subtitle: L("点击下方按钮一键安装 Homebrew 或 mise，也可在设置中指定已有路径。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "mug.fill", text: "brew.sh"),
                    CleanerHeroHighlight(symbol: "wrench.and.screwdriver.fill", text: "mise.jdx.dev"),
                ],
                primaryTitle: L("一键安装 Homebrew"),
                primarySymbol: "arrow.down.circle.fill",
                primaryDisabled: controller.isInstallingToolchain(.brew),
                primaryAction: { controller.installToolchain(.brew, configStore: configStore) },
                secondaryTitle: L("一键安装 mise"),
                secondaryAction: { controller.installToolchain(.mise, configStore: configStore) }
            ) {
                Button(L("重新检测")) {
                    controller.refreshAll(configStore: configStore)
                }
                .buttonStyle(.hoverLink)
                .font(.system(size: 12))
                .padding(.top, 2)
            }
        } else if controller.unifiedUpdates.isEmpty && controller.hasLoadedOnce {
            let orphanedCount = controller.orphanedBrewCasks.count
            let ignoredCount = configStore.config.appUpdate.ignoredCaskVersions.count
            let highlights: [CleanerHeroHighlight] = {
                var list: [CleanerHeroHighlight] = [
                    CleanerHeroHighlight(symbol: "shippingbox.fill", text: L("可转 Brew：%ld 项", controller.convertibleApps.count)),
                ]
                if orphanedCount > 0 {
                    list.append(CleanerHeroHighlight(symbol: "exclamationmark.triangle.fill", text: L("残留登记：%ld 项", orphanedCount)))
                }
                if ignoredCount > 0 {
                    list.append(CleanerHeroHighlight(symbol: "eye.slash", text: L("已忽略版本：%ld 项", ignoredCount)))
                }
                return list
            }()
            CleanerHeroStage(
                symbol: "checkmark.seal.fill",
                tint: .green,
                title: L("所有软件与工具均为最新版本"),
                subtitle: L("已检查 %ld 个 Homebrew 项目与 %ld 个 mise 工具，暂无待升级项。",
                            controller.brewInstalled.count, controller.miseTools.count),
                highlights: highlights,
                primaryTitle: L("同步索引并重检"),
                primarySymbol: "arrow.triangle.2.circlepath",
                primaryAction: { controller.runBrewUpdateAndRefresh(configStore: configStore) },
                secondaryTitle: orphanedCount > 0
                    ? L("查看残留登记 (%ld)", orphanedCount)
                    : (ignoredCount > 0
                        ? L("恢复已忽略版本 (%ld)", ignoredCount)
                        : (controller.convertibleApps.isEmpty ? nil : L("查看可转 Brew 应用"))),
                secondaryAction: orphanedCount > 0
                    ? {
                        controller.homebrewFilter = .missingApp
                        controller.sidebarTab = .homebrew
                    }
                    : (ignoredCount > 0
                        ? { controller.clearIgnoredCaskVersions(configStore: configStore) }
                        : (controller.convertibleApps.isEmpty ? nil : { controller.sidebarTab = .migrate }))
            )
        } else {
            let items = controller.filteredUnifiedUpdates
            if items.isEmpty {
                CleanerHeroStage(
                    symbol: "line.3.horizontal.decrease.circle",
                    tint: .secondary,
                    title: L("当前筛选下没有匹配项"),
                    subtitle: L("尝试切换来源分类或清空搜索关键词。"),
                    primaryTitle: L("显示全部"),
                    primarySymbol: "arrow.uturn.backward",
                    primaryAction: {
                        controller.updatesSourceFilter = .all
                        controller.updatesSearchText = ""
                    }
                )
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        if controller.isUpgrading {
                            inlineUpgradeQueueBanner
                        }

                        if let runningConfirm = controller.pendingRunningAppUpgradeConfirm {
                            runningAppUpgradeConfirmCard(runningConfirm)
                        }

                        if !controller.orphanedBrewCasks.isEmpty {
                            orphanedCasksNoticeCard(controller: controller)
                        }

                        if let summary = controller.lastUpgradeSummary, !controller.isUpgrading {
                            SettingsBanner(
                                tone: summary.failedItems.isEmpty && !summary.wasCancelled ? .success : .warning,
                                symbol: summary.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                title: L("上次升级 · 成功 %ld 项", summary.succeededCount),
                                detail: summary.failedItems.isEmpty
                                    ? L("所有选定项目均已完成更新")
                                    : L("失败 %ld 项：%@", summary.failedItems.count, summary.failedItems.joined(separator: ", "))
                            )
                        }

                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { SettingsCardDivider() }
                                    updateRow(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, PrismLayout.canvasPadding)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private var inlineUpgradeQueueBanner: some View {
        let activeCount = controller.activeUpgradeCount
        let queuedCount = controller.queuedUpgradeCount
        let runningCount = max(0, activeCount - queuedCount)
        return SettingsCard {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(queuedCount > 0
                    ? L("正在升级 %ld 项 · 排队 %ld 项（可继续浏览或加入其他应用）", runningCount, queuedCount)
                    : L("正在升级 %ld 项（可继续浏览或加入其他应用）", max(1, runningCount)))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(L("停止全部")) {
                    controller.cancelAllUpgrades()
                }
                .nativeButtonHover()
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
    }

    private func runningAppUpgradeConfirmCard(_ confirm: PendingRunningAppUpgradeConfirmation) -> some View {
        let remainingCount = max(0, confirm.items.count - confirm.runningItems.count)
        return SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(L("以下应用正在运行：%@", confirm.runningAppNames.joined(separator: "、")))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(2)
                    Spacer()
                }
                Text(L("建议先温和退出后再升级，避免文件被占用导致更新失败。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Spacer()
                    Button(L("取消")) {
                        controller.pendingRunningAppUpgradeConfirm = nil
                    }
                    .nativeButtonHover()
                    .controlSize(.small)

                    if remainingCount > 0 {
                        Button(L("跳过运行中，升级其余 (%ld)", remainingCount)) {
                            controller.confirmRunningAppUpgrade(quitRunning: false, skipRunning: true, configStore: configStore)
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                    }

                    Button(L("直接升级")) {
                        controller.confirmRunningAppUpgrade(quitRunning: false, skipRunning: false, configStore: configStore)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)

                    Button(L("退出并升级")) {
                        controller.confirmRunningAppUpgrade(quitRunning: true, skipRunning: false, configStore: configStore)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .nativeButtonHover()
                    .controlSize(.small)
                }
            }
            .padding(12)
        }
    }

    private func updateRow(_ item: UnifiedUpdateItem) -> some View {
        let isSelected = controller.selectedUpdateIDs.contains(item.id)
        let state = controller.upgradeState(for: item.id)
        let isActive = state?.isActive == true
        return CleanerHoverRow(verticalPadding: 8.5) {
            Button {
                controller.toggleUpdateSelection(item)
            } label: {
                Image(systemName: item.pinned ? "pin.circle.fill" : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 15.5))
                    .foregroundStyle(item.pinned ? Color.orange : (isSelected ? Color.accentColor : Color.secondary))
            }
            .buttonStyle(.plain)
            .disabled(item.pinned || isActive)

            if let appPath = item.appPath {
                CleanerAppIconView(appPath: appPath, size: 28)
            } else {
                IconBadge(
                    symbol: item.badgeText == "mise" ? "wrench.and.screwdriver.fill"
                        : (item.badgeText == "App Store" ? "bag.fill" : "terminal.fill"),
                    tint: item.tint,
                    size: 28
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.badgeText, tint: item.tint)
                    if item.autoUpdates {
                        SettingsStatusPill(text: L("自带更新"), tint: .secondary)
                    }
                    if item.pinned {
                        SettingsStatusPill(text: L("已锁定"), tint: .orange)
                    }
                }
                HStack(spacing: 6) {
                    Text(item.identifier)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if let detail = item.detail, !detail.isEmpty {
                        Text("· \(detail)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if case .brewFormula = item.source {
                        Text("· \(L("Homebrew 命令行工具（非桌面应用）"))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        } hoverActions: {
            HStack(spacing: 4) {
                if !item.pinned && !isActive {
                    Button(L("升级")) {
                        controller.upgradeSingle(item, configStore: configStore)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isScanningOrMaintaining)

                    if case .brewCask = item.source {
                        Button {
                            controller.ignoreCaskVersion(token: item.identifier, version: item.latestVersion, configStore: configStore)
                        } label: {
                            Image(systemName: "eye.slash")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(size: .row))
                        .help(L("忽略此版本"))
                    }
                }
                if let target = controller.brewUninstallTarget(for: item) {
                    Button {
                        onRequestUninstallBrew(target)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                    .help(L("前往应用卸载"))
                }
                if let appPath = item.appPath {
                    Button {
                        controller.revealInFinder(appPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中显示"))
                }
                if let homepage = item.homepage {
                    Button {
                        controller.openHomepage(homepage)
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                    .help(L("打开项目主页"))
                }
            }
        } trailing: {
            if let state {
                upgradeStateTrailing(item: item, state: state)
            } else {
                HStack(spacing: 5) {
                    Text(item.currentVersion)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(item.latestVersion)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.blue.opacity(0.08)))
            }
        }
    }

    @ViewBuilder
    private func upgradeStateTrailing(item: UnifiedUpdateItem, state: AppUpgradeItemState) -> some View {
        switch state {
        case .queued:
            HStack(spacing: 6) {
                SettingsStatusPill(text: L("排队中"), tint: .secondary)
                Button {
                    controller.cancelUpgradeItem(id: item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .secondary, size: .row))
                .help(L("移出队列"))
            }
        case .fetching:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L("预下载中…"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.blue)
                Button {
                    controller.cancelUpgradeItem(id: item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .secondary, size: .row))
                .help(L("取消升级"))
            }
        case .waitingAppQuit:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L("正在退出应用…"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.orange)
                Button {
                    controller.cancelUpgradeItem(id: item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .secondary, size: .row))
                .help(L("取消升级"))
            }
        case .installing(let stage):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(stage ?? L("升级中…"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.blue)
                Button {
                    controller.cancelUpgradeItem(id: item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .secondary, size: .row))
                .help(L("取消升级"))
            }
        case .failed(let message, let commandToCopy):
            HStack(spacing: 6) {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .trailing)
                    .help(message)
                Button(L("重试")) {
                    controller.retryUpgradeItem(item, configStore: configStore)
                }
                .nativeButtonHover()
                .controlSize(.small)
                .frame(minHeight: 24)
                .disabled(controller.isScanningOrMaintaining)
                if let commandToCopy {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(commandToCopy, forType: .string)
                        controller.showNotice(L("已复制升级命令：%@", commandToCopy))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("复制升级命令"))
                }
            }
        }
    }

    private var bottomActionBar: some View {
        let selectedCount = controller.selectedUpgradeItems.count
        let actionableCount = controller.actionableSelectedUpgradeItems.count
        return CleanerActionBar {
            Text(L("已选 %ld / %ld 项", selectedCount, controller.upgradeableUpdateIDs.count))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)

            Button(L("全选")) { controller.selectAllUpdates() }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            Button(L("取消全选")) { controller.deselectAllUpdates() }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

            Spacer()

            Button {
                controller.upgradeSelected(configStore: configStore)
            } label: {
                Label(
                    controller.isUpgrading
                        ? L("加入升级队列 (%ld)", actionableCount)
                        : (selectedCount == controller.upgradeableUpdateIDs.count
                            ? L("一键全部升级 (%ld)", selectedCount)
                            : L("升级所选 (%ld)", selectedCount)),
                    systemImage: "arrow.down.circle.fill"
                )
                .font(.system(size: 12.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .nativeButtonHover()
            .controlSize(.regular)
            .disabled(actionableCount == 0 || controller.isScanningOrMaintaining)
        }
    }
}

// MARK: - 2. 转为 Brew 管理视图

struct AppMigrateToBrewView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: AppUpdateController

    var body: some View {
        VStack(spacing: 0) {
            migrateContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controller.migrateFilter == .convertible && !controller.convertibleApps.isEmpty && !controller.isMigrating && !controller.isRefreshing {
                migrateBottomBar
            }
        }
    }

    @ViewBuilder
    private var migrateContent: some View {
        if controller.isMigrating {
            progressStage(
                title: L("正在将应用转为 Homebrew Cask 安装…"),
                tint: .orange,
                target: controller.migrationProgressText,
                completed: controller.migrationCompleted,
                total: controller.migrationTotal,
                subtitle: L("会先预下载并校验安装包，再把原应用移入废纸篓（保留数据，失败自动回滚）"),
                onCancel: { controller.cancel(slot: .migrate) }
            )
        } else if controller.isRefreshing && !controller.hasLoadedOnce {
            CleanerScanningStage(
                symbol: "shippingbox.fill",
                tint: .orange,
                title: L("正在扫描本机应用与 Homebrew Cask 目录…"),
                subtitle: L("对比 /Applications 与 ~/Applications 中的应用来源"),
                onStop: { controller.cancel(slot: .refreshAll) }
            )
        } else if !controller.brewAvailability.isAvailable && controller.hasLoadedOnce {
            CleanerHeroStage(
                symbol: "mug.fill",
                tint: .orange,
                title: L("需要先安装 Homebrew"),
                subtitle: L("一键安装 Homebrew 后即可自动匹配本机独立应用并转为 brew cask 管理。"),
                primaryTitle: L("一键安装 Homebrew"),
                primarySymbol: "arrow.down.circle.fill",
                primaryDisabled: controller.isInstallingToolchain(.brew),
                primaryAction: { controller.installToolchain(.brew, configStore: configStore) },
                secondaryTitle: L("重新检测"),
                secondaryAction: { controller.refreshAll(configStore: configStore) }
            )
        } else {
            let apps = controller.filteredLocalApps
            if apps.isEmpty {
                CleanerHeroStage(
                    symbol: controller.migrateFilter == .convertible ? "checkmark.seal.fill" : "app.dashed",
                    tint: controller.migrateFilter == .convertible ? .green : .secondary,
                    title: controller.migrateFilter == .convertible ? L("没有待转换的独立应用") : L("当前分类下没有匹配的应用"),
                    subtitle: controller.migrateFilter == .convertible
                        ? L("当前可匹配的应用已由 Homebrew 管理；如未匹配到个别应用，可切换到「未匹配」手动指定 Cask。")
                        : L("尝试切换顶部分类标签或清空搜索关键词。"),
                    primaryTitle: L("查看全部应用"),
                    primarySymbol: "square.grid.2x2",
                    primaryAction: {
                        controller.migrateFilter = .all
                        controller.migrateSearchText = ""
                    }
                )
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let confirm = controller.pendingMigrationConfirm {
                            singleMigrationConfirmCard(confirm)
                        }

                        if let summary = controller.lastMigrationSummary {
                            SettingsBanner(
                                tone: summary.failedItems.isEmpty && !summary.wasCancelled ? .success : .warning,
                                symbol: summary.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                title: L("转换完成 · 成功 %ld 个应用", summary.succeededCount),
                                detail: summary.failedItems.isEmpty
                                    ? L("已移交 Homebrew Cask 管理，原安装包已安全备份至废纸篓")
                                    : summary.failedItems.joined(separator: "；")
                            )
                        }

                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(apps.enumerated()), id: \.element.id) { idx, app in
                                    if idx > 0 { SettingsCardDivider() }
                                    appRow(app)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, PrismLayout.canvasPadding)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func singleMigrationConfirmCard(_ confirm: PendingMigrationConfirmation) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    CleanerAppIconView(appPath: confirm.app.path, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("确认将「%@」转为 brew install --cask %@？", confirm.app.name, confirm.match.entry.token))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("本地版本 %@ → Brew 最新版本 %@", confirm.app.displayVersion, confirm.match.entry.version))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if confirm.isDowngrade {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "arrow.down.circle.fill",
                        title: L("Brew 版本低于当前本地版本"),
                        detail: L("转换可能会将 %@ 从 %@ 降级到 %@，请确认后再继续。", confirm.app.name, confirm.app.displayVersion, confirm.match.entry.version)
                    )
                }

                if confirm.isRunning {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("该应用当前正在运行"),
                        detail: L("转换前会先尝试温和退出它；请确认已保存工作内容。")
                    )
                }

                Text(L("安全机制：PrismKit 会先预下载并校验安装包，再将原 .app 移入废纸篓（应用数据与设置会保留）；若安装失败将自动还原原应用。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Spacer()
                    Button(L("取消")) {
                        controller.pendingMigrationConfirm = nil
                    }
                    .nativeButtonHover()
                    .controlSize(.small)

                    Button(confirm.isRunning ? L("退出应用并转换") : L("确认转为 Brew")) {
                        controller.confirmAndRunSingleMigration(confirm, configStore: configStore)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .nativeButtonHover()
                    .controlSize(.small)
                }
            }
            .padding(14)
        }
    }

    private func appRow(_ app: DiscoveredLocalApp) -> some View {
        let isSelected = controller.selectedMigrateAppIDs.contains(app.id)
        return CleanerHoverRow(verticalPadding: 8.5) {
            if case .convertible = app.origin {
                Button {
                    controller.toggleMigrateSelection(app)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15.5))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }

            CleanerAppIconView(appPath: app.path, size: 28)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Text("v\(app.displayVersion)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)

                    originPill(for: app.origin)

                    if case .convertible(let match) = app.origin,
                       AppVersionComparator.isDowngrade(localVersion: app.version, targetVersion: match.entry.version) {
                        SettingsStatusPill(text: L("版本较旧"), tint: .orange)
                    }
                }

                originSubtitle(for: app)
            }
        } hoverActions: {
            HStack(spacing: 4) {
                switch app.origin {
                case .convertible(let match):
                    Button(L("转为 Brew")) {
                        controller.requestMigrateSingle(app, match: match)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isBusy)

                    Button {
                        controller.manualCaskPickerApp = app
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("更换匹配的 Cask"))

                case .unmatched, .appStore:
                    Button(L("指定 Cask…")) {
                        controller.manualCaskPickerApp = app
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isBusy || controller.catalogEntries.isEmpty)

                case .brewCask:
                    EmptyView()
                }

                Button {
                    controller.revealInFinder(app.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))
            }
        } trailing: {
            Text(app.sizeText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 58, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func originPill(for origin: AppInstallOrigin) -> some View {
        switch origin {
        case .convertible(let match):
            SettingsStatusPill(text: match.confidence.title, tint: match.confidence.tint)
        case .brewCask(let token, _, _):
            SettingsStatusPill(text: "Brew · \(token)", dotColor: .green, tint: .green)
        case .appStore:
            SettingsStatusPill(text: "App Store", tint: .blue)
        case .unmatched:
            SettingsStatusPill(text: L("独立安装"))
        }
    }

    @ViewBuilder
    private func originSubtitle(for app: DiscoveredLocalApp) -> some View {
        switch app.origin {
        case .convertible(let match):
            HStack(spacing: 5) {
                Text("brew install --cask \(match.entry.token)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.orange)
                Text("(\(match.entry.version))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                if let desc = match.entry.desc, !desc.isEmpty {
                    Text("· \(desc)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        case .brewCask(_, let autoUpdates, let version):
            Text("\(app.bundleID) · Brew \(version)\(autoUpdates ? " · \(L("自带更新"))" : "")")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .appStore:
            Text(L("%@ · 来自 Mac App Store，建议保留商店更新", app.bundleID))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .unmatched:
            Text("\(app.bundleID) · \(MoleModuleParsers.abbreviateHomePath(app.path))")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var migrateBottomBar: some View {
        let selectedCount = controller.selectedMigrateAppIDs.count
        return CleanerActionBar {
            Text(L("已选 %ld / %ld 个可转换应用", selectedCount, controller.convertibleApps.count))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)

            Button(L("全选")) { controller.selectAllConvertibleApps() }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            Button(L("取消全选")) { controller.deselectAllConvertibleApps() }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

            Spacer()

            if controller.pendingBatchMigrateConfirm {
                Text(L("将先预下载并备份原应用至废纸篓，确认执行？"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                Button(L("取消")) {
                    controller.pendingBatchMigrateConfirm = false
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Button(L("确认批量转换 (%ld)", selectedCount)) {
                    controller.migrateSelectedApps(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .nativeButtonHover()
                .controlSize(.regular)
            } else {
                Button {
                    controller.pendingBatchMigrateConfirm = true
                } label: {
                    Label(L("批量转为 Brew (%ld)", selectedCount), systemImage: "shippingbox.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .nativeButtonHover()
                .controlSize(.regular)
                .disabled(selectedCount == 0 || controller.isBusy)
            }
        }
    }
}

// MARK: - 3. Homebrew 全部已装包视图

struct AppHomebrewTabView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: AppUpdateController
    let onRequestUninstallBrew: (BrewUninstallTarget) -> Void

    var body: some View {
        Group {
            if !controller.brewAvailability.isAvailable {
                CleanerHeroStage(
                    symbol: "mug.fill",
                    tint: .brown,
                    title: L("未检测到 Homebrew"),
                    subtitle: L("安装 Homebrew 后可在此统一查看所有已装 Cask 与 Formula。"),
                    primaryTitle: L("一键安装 Homebrew"),
                    primarySymbol: "arrow.down.circle.fill",
                    primaryDisabled: controller.isInstallingToolchain(.brew),
                    primaryAction: { controller.installToolchain(.brew, configStore: configStore) },
                    secondaryTitle: L("重新检测"),
                    secondaryAction: { controller.refreshAll(configStore: configStore) }
                )
            } else {
                let packages = controller.filteredHomebrewPackages
                if packages.isEmpty {
                    CleanerHeroStage(
                        symbol: "mug",
                        tint: .secondary,
                        title: controller.brewInstalled.isEmpty ? L("暂无已安装的 Homebrew 包") : L("没有匹配的包"),
                        subtitle: L("点击刷新重新读取 brew info --installed。"),
                        primaryTitle: L("刷新"),
                        primarySymbol: "arrow.clockwise",
                        primaryAction: { controller.refreshAll(configStore: configStore) }
                    )
                } else {
                    let orphaned = controller.orphanedBrewCasks
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 12) {
                            if !orphaned.isEmpty {
                                orphanedCleanupCard(orphaned, controller: controller, configStore: configStore)
                            }

                            SettingsCard {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(packages.enumerated()), id: \.element.id) { idx, pkg in
                                        if idx > 0 { SettingsCardDivider() }
                                        brewPackageRow(pkg)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, PrismLayout.canvasPadding)
                        .padding(.top, 14)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
    }

    private func brewPackageRow(_ pkg: BrewInstalledPackage) -> some View {
        CleanerHoverRow(verticalPadding: 8) {
            if let appPath = pkg.appPaths.first {
                CleanerAppIconView(appPath: appPath, size: 26)
            } else {
                IconBadge(
                    symbol: pkg.kind == .cask ? "macwindow" : "terminal.fill",
                    tint: pkg.kind == .cask ? .blue : .orange,
                    size: 26
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pkg.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    SettingsStatusPill(text: pkg.kind.shortBadge, tint: pkg.kind == .cask ? .blue : .orange)
                    if pkg.isAppMissing {
                        SettingsStatusPill(text: L("应用已缺失"), dotColor: .orange, tint: .orange)
                    } else if pkg.outdated {
                        SettingsStatusPill(text: L("有更新"), dotColor: .blue, tint: .blue)
                    }
                    if pkg.pinned {
                        SettingsStatusPill(text: L("已锁定"), tint: .orange)
                    }
                    if pkg.autoUpdates {
                        SettingsStatusPill(text: L("自带更新"))
                    }
                }
                HStack(spacing: 6) {
                    Text(pkg.name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if pkg.isAppMissing {
                        Text("· \(L("本地 .app 已不存在，仅剩 Brew 登记"))")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else if let desc = pkg.desc, !desc.isEmpty {
                        Text("· \(desc)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
        } hoverActions: {
            HStack(spacing: 4) {
                if pkg.isAppMissing {
                    Button(L("移除登记")) {
                        onRequestUninstallBrew(BrewUninstallTarget(package: pkg))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                } else {
                    if pkg.kind == .formula {
                        Button(pkg.pinned ? L("解锁") : L("锁定")) {
                            controller.togglePinFormula(pkg, configStore: configStore)
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                        .disabled(controller.isBusy)
                    }
                    Button {
                        onRequestUninstallBrew(BrewUninstallTarget(package: pkg))
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                    .help(L("前往应用卸载"))
                }
                if let appPath = pkg.appPaths.first {
                    Button {
                        controller.revealInFinder(appPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中显示"))
                }
                if let homepage = pkg.homepage {
                    Button {
                        controller.openHomepage(homepage)
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                    .help(L("打开主页"))
                }
            }
        } trailing: {
            Text(pkg.installedVersion)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - 4. mise 工具链视图

struct AppMiseTabView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: AppUpdateController

    var body: some View {
        Group {
            if !controller.miseAvailability.isAvailable {
                CleanerHeroStage(
                    symbol: "wrench.and.screwdriver.fill",
                    tint: .purple,
                    title: L("未检测到 mise"),
                    subtitle: L("安装 mise（mise.jdx.dev）后，可在此查看与升级 Node、Go、Rust、Python 等开发工具。"),
                    primaryTitle: controller.isInstallingToolchain(.mise) ? L("正在安装 mise…") : L("一键安装 mise"),
                    primarySymbol: "arrow.down.circle.fill",
                    primaryDisabled: controller.isInstallingToolchain(.mise),
                    primaryAction: { controller.installToolchain(.mise, configStore: configStore) },
                    secondaryTitle: L("重新检测"),
                    secondaryAction: { controller.refreshAll(configStore: configStore) }
                )
            } else {
                let tools = controller.filteredMiseTools
                if tools.isEmpty {
                    CleanerHeroStage(
                        symbol: "wrench.and.screwdriver",
                        tint: .secondary,
                        title: controller.miseTools.isEmpty ? L("暂未安装任何 mise 工具") : L("没有匹配的 mise 工具"),
                        subtitle: L("可清除筛选条件或点击刷新。"),
                        primaryTitle: L("重置筛选"),
                        primarySymbol: "arrow.uturn.backward",
                        primaryAction: {
                            controller.miseOnlyOutdated = false
                            controller.miseSearchText = ""
                        }
                    )
                } else {
                    ScrollView(.vertical) {
                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(tools.enumerated()), id: \.element.id) { idx, tool in
                                    if idx > 0 { SettingsCardDivider() }
                                    miseRow(tool)
                                }
                            }
                        }
                        .padding(.horizontal, PrismLayout.canvasPadding)
                        .padding(.top, 14)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
    }

    private func miseRow(_ tool: MiseToolItem) -> some View {
        let includeBump = configStore.config.appUpdate.miseIncludeBump
        let targetVer = includeBump ? (tool.bumpVersion ?? tool.latestVersion) : tool.latestVersion

        return CleanerHoverRow(verticalPadding: 8) {
            IconBadge(
                symbol: "wrench.and.screwdriver.fill",
                tint: tool.broken ? .red : (tool.active ? .purple : .secondary),
                size: 26
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tool.name)
                        .font(.system(size: 13, weight: .semibold))
                    if let req = tool.requestedVersion, !req.isEmpty {
                        SettingsStatusPill(text: req, tint: .purple)
                    }
                    if tool.broken || !tool.installed {
                        SettingsStatusPill(text: L("已失效"), dotColor: .red, tint: .red)
                    } else if !tool.active {
                        SettingsStatusPill(text: L("未激活"))
                    }
                    if tool.isOutdated {
                        SettingsStatusPill(text: L("可升级"), dotColor: .blue, tint: .blue)
                    }
                }

                HStack(spacing: 6) {
                    Text(tool.sourceDisplay)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let path = tool.installPath {
                        Text("· \(MoleModuleParsers.abbreviateHomePath(path))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        } hoverActions: {
            HStack(spacing: 4) {
                let miseItemID = "mise:\(tool.name)"
                if let activeState = controller.upgradeState(for: miseItemID), activeState.isActive {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L("升级中…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.purple)
                    }
                } else if tool.isOutdated, let targetVer, !targetVer.isEmpty {
                    Button(L("升级到 %@", targetVer)) {
                        let item = UnifiedUpdateItem(
                            id: miseItemID,
                            source: .mise(name: tool.name, useBump: includeBump && tool.bumpVersion != nil),
                            title: tool.name,
                            identifier: "mise",
                            currentVersion: tool.version,
                            latestVersion: targetVer,
                            detail: tool.sourceDisplay,
                            badgeText: "mise",
                            tint: .purple,
                            pinned: false,
                            autoUpdates: false,
                            appPath: nil,
                            homepage: nil
                        )
                        controller.upgradeSingle(item, configStore: configStore)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isScanningOrMaintaining)
                }

                if let sourcePath = tool.sourcePath, !sourcePath.isEmpty {
                    Button {
                        controller.revealInFinder(sourcePath)
                    } label: {
                        Image(systemName: "doc.text")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中定位配置文件"))
                }
            }
        } trailing: {
            if tool.isOutdated, let targetVer, !targetVer.isEmpty {
                HStack(spacing: 4) {
                    Text(tool.version)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Text(targetVer)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.purple)
                }
            } else {
                Text(tool.version)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 共享 Brew 卸载与残留登记卡片

@MainActor
private func orphanedCasksNoticeCard(controller: AppUpdateController) -> some View {
    let orphaned = controller.orphanedBrewCasks
    let previewNames = orphaned.prefix(4).map(\.displayName).joined(separator: "、")
    let suffix = orphaned.count > 4 ? L(" 等") : ""
    return SettingsCard {
        HStack(spacing: 12) {
            IconBadge(symbol: "exclamationmark.triangle.fill", tint: .orange, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("检测到 %ld 个本地已删除应用的 Brew 残留登记", orphaned.count))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L("已自动跳过升级，避免重新安装：%@%@", previewNames, suffix))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button(L("查看并清理")) {
                controller.clearConfirmations()
                controller.homebrewFilter = .missingApp
                controller.sidebarTab = .homebrew
            }
            .nativeButtonHover()
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

@MainActor
private func orphanedCleanupCard(
    _ orphaned: [BrewInstalledPackage],
    controller: AppUpdateController,
    configStore: ConfigStore
) -> some View {
    let names = orphaned.prefix(5).map(\.displayName).joined(separator: "、")
    let suffix = orphaned.count > 5 ? L(" 等") : ""
    return SettingsCard {
        HStack(spacing: 12) {
            IconBadge(symbol: "exclamationmark.triangle.fill", tint: .orange, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("发现 %ld 个应用本体已缺失的 Cask 残留登记", orphaned.count))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L("这些应用已不在应用程序目录中，清理不会影响现存软件：%@%@", names, suffix))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if controller.pendingCleanAllOrphanedConfirm {
                Button(L("取消")) {
                    controller.pendingCleanAllOrphanedConfirm = false
                }
                .nativeButtonHover()
                .controlSize(.small)

                Button(L("确认清理 (%ld)", orphaned.count), role: .destructive) {
                    controller.confirmCleanAllOrphanedCasks(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
                .controlSize(.small)
                .disabled(controller.isBusy)
            } else {
                Button(L("清理全部残留 (%ld)", orphaned.count)) {
                    controller.clearConfirmations()
                    controller.pendingCleanAllOrphanedConfirm = true
                }
                .nativeButtonHover()
                .controlSize(.small)
                .disabled(controller.isBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - 共享进度卡片

private func progressStage(
    title: String,
    tint: Color,
    target: String,
    completed: Int,
    total: Int,
    subtitle: String,
    onCancel: @escaping () -> Void
) -> some View {
    VStack(spacing: 16) {
        Spacer()

        SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(title)
                        .font(.headline)
                    Spacer()
                    Text("\(completed) / \(max(1, total))")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: Double(completed), total: Double(max(1, total)))
                    .progressViewStyle(.linear)
                    .tint(tint)

                Text(target.isEmpty ? L("正在收尾…") : target)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .frame(maxWidth: 480)

        Button(L("停止"), action: onCancel)
            .nativeButtonHover()

        Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(24)
}

// MARK: - 手动选择 Cask 弹窗

@MainActor
private final class ManualCaskPickerUIState: ObservableObject {
    @Published var query = ""
}

struct ManualCaskPickerSheet: View {
    let app: DiscoveredLocalApp
    @ObservedObject var controller: AppUpdateController
    @ObservedObject var configStore: ConfigStore
    @StateObject private var uiState = ManualCaskPickerUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let results = controller.searchCatalog(query: uiState.query)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                CleanerAppIconView(appPath: app.path, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("为「%@」指定 Homebrew Cask", app.name))
                        .font(.headline)
                    Text(app.bundleID)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("关闭")) {
                    controller.manualCaskPickerApp = nil
                }
                .keyboardShortcut(.cancelAction)
                .nativeButtonHover()
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            CleanerSearchBar(text: $uiState.query, placeholder: L("输入 Cask 名称、token 或应用关键词…"))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .onAppear {
                    if uiState.query.isEmpty {
                        uiState.query = app.name
                    }
                }

            if results.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text(L("没有找到匹配的 Cask"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 { SettingsCardDivider() }
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.primaryName)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(entry.token)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.orange)
                                        Text(entry.version)
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    if let desc = entry.desc, !desc.isEmpty {
                                        Text(desc)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    if !entry.appBundleNames.isEmpty {
                                        Text(entry.appBundleNames.joined(separator: ", "))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer()
                                Button(L("关联")) {
                                    controller.assignManualCask(for: app, entry: entry, configStore: configStore)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                        }
                    }
                }
            }
        }
        .frame(width: 620, height: 460)
        .background(palette.canvasBackground)
    }
}
