// SPDX-License-Identifier: MIT

import SwiftUI

// MARK: - 旧安装包清理（installer）

struct CleanerInstallerView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    var body: some View {
        VStack(spacing: 0) {
            if controller.installerHasScanned || controller.installerScanning || controller.installerCleaning {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        CleanerModuleHeader(module: .installer, tint: .orange)

                        if controller.installerScanning && !controller.installerItems.isEmpty {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(L("正在深度校验…"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            controller.scanInstallers()
                        } label: {
                            Label(controller.installerHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                        .disabled(controller.installerCleaning)
                    }

                    if controller.installerHasScanned && !controller.installerItems.isEmpty {
                        HStack(spacing: 8) {
                            CleanerSearchBar(text: $controller.installerSearchText, placeholder: L("搜索安装包文件名或目录…"))
                                .frame(maxWidth: 280)
                            Spacer()
                            Button(L("全选")) { controller.selectAllInstallers() }
                                .nativeButtonHover()
                                .controlSize(.small)
                            Button(L("取消全选")) { controller.deselectAllInstallers() }
                                .nativeButtonHover()
                                .controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 10)
            }

            installerBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controller.installerHasScanned && !controller.installerItems.isEmpty && !controller.installerCleaning {
                bottomBar
            }
        }
    }

    @ViewBuilder
    private var installerBody: some View {
        if controller.installerCleaning {
            CleanerCleaningStage(
                title: L("正在清理已选安装包…"),
                tint: .orange,
                target: "",
                completed: 0,
                total: max(1, controller.selectedInstallers.count),
                freedBytes: 0,
                onCancel: { controller.cancel(slot: .installer) }
            )
        } else if controller.installerScanning && controller.installerItems.isEmpty {
            CleanerScanningStage(
                symbol: CleanerModule.installer.symbol,
                tint: .orange,
                title: L("正在扫描旧安装包…"),
                subtitle: L("正在查找下载、桌面等处的安装包"),
                onStop: { controller.cancel(slot: .installer) }
            )
        } else if !controller.installerHasScanned {
            if let report = controller.lastInstallerReport {
                CleanerCompletionStage(
                    report: report,
                    tint: .orange,
                    primaryTitle: L("完成"),
                    primaryAction: { controller.lastInstallerReport = nil },
                    secondaryTitle: L("重新扫描"),
                    secondaryAction: { controller.scanInstallers() }
                )
            } else {
                CleanerHeroStage(
                    symbol: CleanerModule.installer.symbol,
                    tint: .orange,
                    title: L("旧安装包"),
                    subtitle: L("扫描下载、桌面等处的 .dmg / .pkg / .iso / .xip / .zip 安装包。"),
                    highlights: [
                        CleanerHeroHighlight(symbol: "arrow.down.doc.fill", text: ".dmg / .pkg"),
                        CleanerHeroHighlight(symbol: "opticaldisc.fill", text: ".iso / .xip"),
                    ],
                    primaryTitle: L("扫描旧安装包"),
                    primarySymbol: "sparkle.magnifyingglass",
                    primaryAction: { controller.scanInstallers() }
                )
            }
        } else {
            let items = controller.filteredInstallerItems
            if items.isEmpty {
                if let report = controller.lastInstallerReport {
                    CleanerCompletionStage(
                        report: report,
                        tint: .orange,
                        primaryTitle: L("完成"),
                        primaryAction: { controller.lastInstallerReport = nil },
                        secondaryTitle: L("重新扫描"),
                        secondaryAction: { controller.scanInstallers() }
                    )
                } else {
                    CleanerHeroStage(
                        symbol: "checkmark.circle.fill",
                        tint: .green,
                        title: controller.installerItems.isEmpty ? L("未发现旧安装包") : L("没有匹配项"),
                        subtitle: L("已扫描下载、桌面等常见目录。"),
                        primaryTitle: L("重新扫描"),
                        primarySymbol: "arrow.clockwise",
                        primaryAction: { controller.scanInstallers() }
                    )
                }
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let report = controller.lastInstallerReport {
                            SettingsBanner(
                                tone: report.failedItems.isEmpty ? .success : .warning,
                                symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                title: L("旧安装包清理完成 · 已处理 %@", CleanerByteFormatter.format(report.freedBytes)),
                                detail: L("共处理 %ld 个文件，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                            )
                        }

                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { SettingsCardDivider() }
                                    installerRow(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func installerRow(_ item: MoleInstallerItem) -> some View {
        let isSelected = controller.selectedInstallerIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleInstallerItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.sourceLabel, tint: .orange)
                }
                HStack(spacing: 6) {
                    Text(MoleModuleParsers.abbreviateHomePath(item.path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let modified = item.modifiedAt {
                        Text("· \(CleanerFormatters.shortDate(modified))")
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: item.name,
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: "\(L("安装包")) · \(item.sourceLabel)",
                        contextSummary: L("已发现的磁盘镜像或安装包，完成安装后可安全删除")
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))
            }
        } trailing: {
            Text(item.sizeText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.toggleInstallerItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.name,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: "\(L("安装包")) · \(item.sourceLabel)",
                    contextSummary: L("已发现的磁盘镜像或安装包，完成安装后可安全删除")
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(item.path)
            }
        }
    }

    private var bottomBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedInstallers
        let bytesText = CleanerByteFormatter.format(controller.selectedInstallerBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.installerCleaning)

            Text(selected.isEmpty
                ? L("未选择任何安装包")
                : L("已选 %ld 个 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            if controller.pendingInstallerConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanInstallers(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理已选") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanInstallers(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}

// MARK: - 项目构建产物（purge）

struct CleanerPurgeView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CleanerModuleHeader(module: .purge, tint: controller.purgeTab == .worktrees ? .purple : .indigo)

                    Picker("", selection: Binding(
                        get: { controller.purgeTab },
                        set: { controller.setPurgeTab($0) }
                    )) {
                        ForEach(CleanerPurgeTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    .disabled(controller.isPurgeBusy || controller.isWorktreeBusy)

                    Button {
                        controller.purgePathsExpanded.toggle()
                    } label: {
                        Label(L("扫描目录"), systemImage: "folder.badge.gearshape")
                            .font(.system(size: 12))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)

                    if controller.purgeTab == .artifacts {
                        Button {
                            controller.scanPurge()
                        } label: {
                            Label(controller.purgeHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                        .disabled(controller.isPurgeBusy)
                    } else {
                        Button {
                            controller.scanWorktrees()
                        } label: {
                            Label(controller.worktreeHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                        .disabled(controller.isWorktreeBusy)
                    }
                }

                if controller.purgeTab == .artifacts && controller.purgeHasScanned && !controller.purgeItems.isEmpty {
                    purgeEcosystemBar

                    HStack(spacing: 8) {
                        CleanerSearchBar(text: $controller.purgeSearchText, placeholder: L("搜索项目名、语言或产物类型（如 target / node_modules）…"))
                            .frame(maxWidth: 320)

                        Toggle(L("仅看已选"), isOn: $controller.purgeOnlySelected)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))

                        Spacer()
                        Button(L("全选当前")) { controller.selectAllPurge() }
                            .nativeButtonHover()
                            .controlSize(.small)
                        Button(L("取消当前")) { controller.deselectAllPurge() }
                            .nativeButtonHover()
                            .controlSize(.small)
                    }
                } else if controller.purgeTab == .worktrees && controller.worktreeHasScanned && !controller.worktreeItems.isEmpty {
                    HStack(spacing: 8) {
                        CleanerSearchBar(text: $controller.worktreeSearchText, placeholder: L("搜索仓库名、分支名或 Worktree 路径…"))
                            .frame(maxWidth: 320)

                        Text(L("共 %ld 个 · 占 %@", controller.worktreeItems.count, CleanerByteFormatter.format(controller.worktreeTotalBytes)))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button(L("全选当前")) { controller.selectAllWorktrees() }
                            .nativeButtonHover()
                            .controlSize(.small)
                        Button(L("取消当前")) { controller.deselectAllWorktrees() }
                            .nativeButtonHover()
                            .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if controller.purgeTab == .worktrees {
                worktreeBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if controller.worktreeHasScanned && !controller.worktreeItems.isEmpty && !controller.isWorktreeBusy {
                    worktreeBottomBar
                }
            } else {
                purgeBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if controller.purgeHasScanned && !controller.purgeItems.isEmpty && !controller.isPurgeBusy {
                    bottomBar
                }
            }
        }
    }

    private var purgeEcosystemBar: some View {
        let palette = SettingsPalette(colorScheme)
        let counts = controller.purgeEcosystemCounts
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let allActive = controller.purgeEcosystemFilter == nil
                Button {
                    controller.purgeEcosystemFilter = nil
                } label: {
                    Text(L("全部 · %@", CleanerByteFormatter.format(controller.purgeTotalBytes)))
                        .font(.system(size: 11, weight: allActive ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(allActive ? Color.white : Color.primary)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(allActive ? Color.indigo : palette.subSurfaceFill)
                        )
                }
                .buttonStyle(.plain)

                ForEach(counts, id: \.ecosystem) { entry in
                    let isSelected = controller.purgeEcosystemFilter == entry.ecosystem
                    Button {
                        controller.purgeEcosystemFilter = isSelected ? nil : entry.ecosystem
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: entry.ecosystem.symbol)
                                .font(.system(size: 10))
                                .foregroundStyle(isSelected ? Color.white : entry.ecosystem.tint)
                            Text("\(entry.ecosystem.title) · \(CleanerByteFormatter.format(entry.bytes))")
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium).monospacedDigit())
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isSelected ? entry.ecosystem.tint : palette.subSurfaceFill)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    @ViewBuilder
    private var purgeBody: some View {
        if controller.purgeScanning {
            CleanerScanningStage(
                symbol: CleanerModule.purge.symbol,
                tint: .indigo,
                title: L("正在扫描项目构建产物…"),
                detail: controller.purgeProgressDetail,
                subtitle: L("识别 Rust target、Worktree、Swift .build 与前端产物，不改源码"),
                discoveredBytes: controller.purgeDiscoveredBytes,
                onStop: { controller.cancel(slot: .purge) }
            )
        } else if controller.purgeCleaning {
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在永久删除所选构建产物…"),
                tint: .indigo,
                target: controller.purgeCleanTarget,
                completed: controller.purgeCleanCompleted,
                total: max(1, controller.purgeCleanTotal),
                freedBytes: controller.purgeCleanFreedBytes,
                onCancel: { controller.cancel(slot: .purge) }
            )
        } else if !controller.purgeHasScanned && !controller.purgePathsExpanded {
            CleanerHeroStage(
                symbol: CleanerModule.purge.symbol,
                tint: .indigo,
                title: L("构建产物"),
                subtitle: L("扫描 Rust target、Worktree、.build、node_modules 等项目产物（默认不勾选）。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "gearshape.2.fill", text: "Rust target / Worktree"),
                    CleanerHeroHighlight(symbol: "swift", text: ".build / DerivedData"),
                    CleanerHeroHighlight(symbol: "shippingbox", text: "node_modules / dist"),
                ],
                primaryTitle: L("扫描项目构建产物"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanPurge() },
                secondaryTitle: L("扫描目录"),
                secondaryAction: { controller.purgePathsExpanded = true }
            )
        } else {
            let items = controller.filteredPurgeItems
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if controller.purgePathsExpanded {
                        purgePathsEditorCard
                    }

                    if let report = controller.lastPurgeReport {
                        SettingsBanner(
                            tone: report.failedItems.isEmpty ? .success : .warning,
                            symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            title: L("构建产物清理完成 · 已处理 %@", CleanerByteFormatter.format(report.freedBytes)),
                            detail: L("共处理 %ld 个目录，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                        )
                    }

                    if !controller.purgeHasScanned {
                        EmptyView()
                    } else if items.isEmpty {
                        SettingsBanner(
                            tone: .success,
                            symbol: "checkmark.circle.fill",
                            title: controller.purgeItems.isEmpty ? L("未发现构建产物") : L("没有匹配项"),
                            detail: L("可在「扫描目录」调整代码路径。")
                        )
                    } else {
                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { SettingsCardDivider() }
                                    purgeRow(item)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
    }

    private var purgePathsEditorCard: some View {
        SettingsCard(
            title: L("项目扫描目录（~/.config/mole/purge_paths）"),
            headerTrailing: {
                HStack(spacing: 8) {
                    if !controller.isUsingDefaultPurgePaths {
                        Button(L("恢复默认")) { controller.resetPurgePathsToDefaults() }
                            .controlSize(.small)
                            .buttonStyle(.hoverLink)
                    }
                    Button(L("添加目录…")) { CleanerFilePickers.choosePurgeDirectory(controller: controller) }
                        .nativeButtonHover()
                        .controlSize(.small)
                }
            },
            optionalFooter: controller.isUsingDefaultPurgePaths
                ? L("添加自定义目录后按自定义列表扫描。")
                : nil
        ) {
            let paths = controller.effectivePurgePathsDisplay
            ForEach(Array(paths.enumerated()), id: \.offset) { idx, dir in
                if idx > 0 { SettingsCardDivider() }
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.indigo)
                    Text(dir)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if !controller.isUsingDefaultPurgePaths {
                        Button {
                            controller.removePurgePath(dir)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(color: .red, size: .row))
                        .help(L("移除"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
        }
    }

    private func purgeRow(_ item: MolePurgeItem) -> some View {
        let isSelected = controller.selectedPurgeIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.togglePurgeItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.projectName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.ecosystem.title, tint: item.ecosystem.tint)
                    SettingsStatusPill(text: item.artifactKind, tint: .indigo)
                    if item.isWorktree {
                        SettingsStatusPill(text: "Worktree", tint: .purple)
                    }
                }
                HStack(spacing: 6) {
                    Text(item.displayPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let days = item.ageDays {
                        Text(days == 0 ? L("· 今天") : L("· %ld 天前", days))
                            .font(.system(size: 10.5).monospacedDigit())
                    }
                }
                .foregroundStyle(.secondary)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: "\(item.projectName) / \(item.artifactKind)",
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: "\(item.ecosystem.title) · \(item.artifactKind)",
                        contextSummary: item.isWorktree
                            ? L("Git Worktree 隔离环境中的构建缓存或依赖目录")
                            : L("项目本地构建产物或依赖目录，清理后可在项目内重新生成")
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))

                Button {
                    controller.addToWhitelist(item.path)
                } label: {
                    Image(systemName: "shield")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .mint, size: .row))
                .help(L("加入白名单"))
            }
        } trailing: {
            Text(item.sizeText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.togglePurgeItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: "\(item.projectName) / \(item.artifactKind)",
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: "\(item.ecosystem.title) · \(item.artifactKind)",
                    contextSummary: item.isWorktree
                        ? L("Git Worktree 隔离环境中的构建缓存或依赖目录")
                        : L("项目本地构建产物或依赖目录，清理后可在项目内重新生成")
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(item.path)
            }
            Button(L("加入白名单")) {
                controller.addToWhitelist(item.path)
            }
        }
    }

    private var bottomBar: some View {
        let palette = SettingsPalette(colorScheme)
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedPurgeTargets
        let bytesText = CleanerByteFormatter.format(controller.selectedPurgeBytes)
        let staleIDs = controller.purgeStaleItemIDs
        let worktreeIDs = controller.purgeWorktreeItemIDs

        return CleanerActionBar {
            if !staleIDs.isEmpty || !worktreeIDs.isEmpty {
                HStack(spacing: 4) {
                    if !staleIDs.isEmpty {
                        let isActive = controller.selectedPurgeIDs == staleIDs
                        Button(L("闲置 ≥7 天")) {
                            controller.selectStalePurgeItems()
                        }
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isActive ? Color.accentColor.opacity(0.14) : palette.subSurfaceFill)
                        )
                        .buttonStyle(.plain)
                    }

                    if !worktreeIDs.isEmpty {
                        let isActive = controller.selectedPurgeIDs == worktreeIDs
                        Button("Worktree") {
                            controller.selectWorktreePurgeItems()
                        }
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isActive ? Color.accentColor.opacity(0.14) : palette.subSurfaceFill)
                        )
                        .buttonStyle(.plain)
                    }
                }
            }

            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isPurgeBusy)

            Text(selected.isEmpty
                ? L("未选择任何构建产物")
                : L("已选 %ld 项 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingPurgeConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanPurge(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理已选") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanPurge(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .orange : .indigo)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }

    // MARK: - Git Worktree 检查（worktrees）

    @ViewBuilder
    private var worktreeBody: some View {
        if controller.worktreeScanning {
            CleanerScanningStage(
                symbol: "arrow.triangle.branch",
                tint: .purple,
                title: L("正在扫描 Git Worktree…"),
                detail: controller.worktreeProgressDetail,
                subtitle: L("正反向追踪仓库与工作树状态，通过 merge-base 与 git cherry 判断合并情况"),
                discoveredBytes: controller.worktreeDiscoveredBytes,
                onStop: { controller.cancel(slot: .worktree) }
            )
        } else if controller.worktreeCleaning {
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓并 prune…")
                    : L("正在移除所选 Worktree 并 prune…"),
                tint: .purple,
                target: controller.worktreeCleanTarget,
                completed: controller.worktreeCleanCompleted,
                total: max(1, controller.worktreeCleanTotal),
                freedBytes: controller.worktreeCleanFreedBytes,
                onCancel: { controller.cancel(slot: .worktree) }
            )
        } else if !controller.worktreeHasScanned && !controller.purgePathsExpanded {
            CleanerHeroStage(
                symbol: "arrow.triangle.branch",
                tint: .purple,
                title: "Git Worktree",
                subtitle: L("扫描代码已合并回主分支且无未提交改动的冗余 Worktree，或主仓库已清理后的失效登记。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "checkmark.seal.fill", text: L("识别 Merge 与 Squash 合并")),
                    CleanerHeroHighlight(symbol: "exclamationmark.triangle", text: L("未提交改动与未合并默认不勾选")),
                    CleanerHeroHighlight(symbol: "arrow.triangle.2.circlepath", text: L("清理后自动 git worktree prune")),
                ],
                primaryTitle: L("扫描 Git Worktree"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanWorktrees() },
                secondaryTitle: L("扫描目录"),
                secondaryAction: { controller.purgePathsExpanded = true }
            )
        } else {
            let items = controller.filteredWorktreeItems
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if controller.purgePathsExpanded {
                        purgePathsEditorCard
                    }

                    if let report = controller.lastWorktreeReport {
                        SettingsBanner(
                            tone: report.failedItems.isEmpty ? .success : .warning,
                            symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            title: L("Worktree 清理完成 · 已释放 %@", CleanerByteFormatter.format(report.freedBytes)),
                            detail: L("共处理 %ld 个 Worktree，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                        )
                    }

                    if !controller.worktreeHasScanned {
                        EmptyView()
                    } else if items.isEmpty {
                        SettingsBanner(
                            tone: .success,
                            symbol: "checkmark.circle.fill",
                            title: controller.worktreeItems.isEmpty ? L("未发现冗余 Git Worktree") : L("没有匹配的 Worktree"),
                            detail: L("可在「扫描目录」调整代码路径后重新扫描。")
                        )
                    } else {
                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { SettingsCardDivider() }
                                    worktreeRow(item)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
    }

    private func worktreeRow(_ item: GitWorktreeItem) -> some View {
        let isSelected = controller.selectedWorktreeIDs.contains(item.id)
        let ageDays = item.modifiedAt.map { Int(max(0, Date().timeIntervalSince($0)) / 86_400) }

        return CleanerHoverRow(verticalPadding: 8) {
            Button {
                controller.toggleWorktreeItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isWorktreeBusy)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text("\(item.repoName) / \(item.worktreeName)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.status.title, tint: item.status.tint)
                    SettingsStatusPill(text: "\(item.branchName) → \(item.baseBranchName)", tint: .indigo)
                    if item.dirtyFileCount > 0 {
                        SettingsStatusPill(text: L("%ld 处未提交改动", item.dirtyFileCount), tint: .orange)
                    }
                    if item.aheadCommitCount > 0 {
                        SettingsStatusPill(text: L("%ld 个领先提交", item.aheadCommitCount), tint: .blue)
                    }
                }

                HStack(spacing: 6) {
                    Text(item.displayPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !item.headShortSHA.isEmpty {
                        Text("· \(item.headShortSHA)")
                            .font(.system(size: 10.5, design: .monospaced))
                    }
                    if let days = ageDays {
                        Text(days == 0 ? L("· 今天") : L("· %ld 天前", days))
                            .font(.system(size: 10.5).monospacedDigit())
                    }
                }
                .foregroundStyle(.secondary)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: "\(item.repoName) / \(item.worktreeName)",
                        path: item.worktreePath,
                        sizeText: item.sizeText,
                        categoryHint: "Git Worktree · \(item.status.title)",
                        contextSummary: L("所属仓库：%@ · 分支：%@（相对基线 %@）", item.repoName, item.branchName, item.baseBranchName)
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.worktreePath)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))
            }
        } trailing: {
            Text(item.sizeText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.toggleWorktreeItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: "\(item.repoName) / \(item.worktreeName)",
                    path: item.worktreePath,
                    sizeText: item.sizeText,
                    categoryHint: "Git Worktree · \(item.status.title)",
                    contextSummary: L("所属仓库：%@ · 分支：%@（相对基线 %@）", item.repoName, item.branchName, item.baseBranchName)
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(item.worktreePath)
            }
        }
    }

    private var worktreeBottomBar: some View {
        let palette = SettingsPalette(colorScheme)
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedWorktreeTargets
        let bytesText = CleanerByteFormatter.format(controller.selectedWorktreeBytes)
        let safeIDs = controller.worktreeSafeItemIDs

        return CleanerActionBar {
            if !safeIDs.isEmpty {
                let isActive = controller.selectedWorktreeIDs == safeIDs
                Button(L("可安全清理 · %@", CleanerByteFormatter.format(controller.worktreeSafeTotalBytes))) {
                    controller.selectSafeWorktrees()
                }
                .font(.system(size: 11.5, weight: isActive ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(isActive ? Color.accentColor.opacity(0.14) : palette.subSurfaceFill)
                )
                .buttonStyle(.plain)
            }

            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isWorktreeBusy)

            Text(selected.isEmpty
                ? L("未选择任何 Worktree")
                : L("已选 %ld 项 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingWorktreeConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanWorktrees(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理已选") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanWorktrees(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .orange : .purple)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}

// MARK: - 系统维护优化（optimize）

struct CleanerOptimizeView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    var body: some View {
        CleanerSystemMaintenanceView(configStore: configStore, controller: controller)
    }
}

// MARK: - 通用应用瘦身（slim）

struct CleanerSlimView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    var body: some View {
        VStack(spacing: 0) {
            if CleanerPlatform.isAppleSilicon && (controller.slimHasScanned || controller.slimScanning || controller.slimRunning) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        CleanerModuleHeader(module: .slim, tint: .purple)
                        Button {
                            controller.scanSlim()
                        } label: {
                            Label(controller.slimHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                        .disabled(controller.isSlimBusy)
                    }

                    if let preview = controller.slimPreview,
                       !preview.apps.isEmpty,
                       !controller.slimRunning,
                       !controller.slimScanning
                    {
                        HStack(spacing: 8) {
                            SettingsStatusPill(
                                text: L("共 %ld 个可瘦身 · 可省 %@", preview.apps.count, CleanerByteFormatter.format(preview.totalBytes)),
                                tint: .purple
                            )
                            Spacer()
                            Button(L("全选")) { controller.selectAllSlimApps() }
                                .nativeButtonHover()
                                .controlSize(.small)
                            Button(L("取消全选")) { controller.deselectAllSlimApps() }
                                .nativeButtonHover()
                                .controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 10)
            }

            slimBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if CleanerPlatform.isAppleSilicon,
               let preview = controller.slimPreview,
               !preview.apps.isEmpty,
               !controller.isSlimBusy
            {
                bottomBar
            }
        }
    }

    @ViewBuilder
    private var slimBody: some View {
        if !CleanerPlatform.isAppleSilicon {
            CleanerHeroStage(
                symbol: "cpu",
                tint: .purple,
                title: L("仅支持 Apple Silicon Mac"),
                subtitle: L("Intel Mac 需要运行其中的 Intel 代码。"),
                primaryTitle: L("返回智能扫描"),
                primarySymbol: "sparkles",
                primaryAction: { controller.selectSidebar(.smartScan) }
            )
        } else if controller.slimScanning {
            CleanerScanningStage(
                symbol: CleanerModule.slim.symbol,
                tint: .purple,
                title: L("正在扫描通用应用…"),
                subtitle: L("检查内含冗余 Intel 架构切片的通用应用"),
                onStop: { controller.cancel(slot: .slim) }
            )
        } else if controller.slimRunning {
            CleanerCleaningStage(
                title: L("正在为 %@ 瘦身…", controller.slimProgressTarget),
                tint: .purple,
                target: controller.slimProgressStage,
                completed: controller.slimCompletedCount,
                total: max(1, controller.slimTotalCount),
                freedBytes: 0,
                onCancel: { controller.cancel(slot: .slim) }
            )
        } else if controller.slimPreview == nil && controller.lastSlimReport == nil {
            CleanerHeroStage(
                symbol: CleanerModule.slim.symbol,
                tint: .purple,
                title: L("应用瘦身"),
                subtitle: L("移除通用应用中的 Intel 代码，校验签名后将原应用保留至废纸篓。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "cpu", text: L("仅保留 arm64")),
                    CleanerHeroHighlight(symbol: "checkmark.shield", text: L("签名与安全性校验")),
                ],
                primaryTitle: L("扫描通用应用"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanSlim() }
            )
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if let report = controller.lastSlimReport {
                        SettingsBanner(
                            tone: report.failures.isEmpty ? .success : .warning,
                            symbol: report.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            title: report.wasCancelled
                                ? L("已停止瘦身 · 已释放 %@", CleanerByteFormatter.format(report.savedBytes))
                                : L("瘦身完成 · 已释放 %@", CleanerByteFormatter.format(report.savedBytes)),
                            detail: L("已优化 %ld 个应用（原应用已移入废纸篓），跳过 %ld 个。", report.slimmedApps, report.failures.count)
                        )

                        if !report.failures.isEmpty {
                            SettingsCard(title: L("未完成或已跳过的项目")) {
                                ForEach(Array(report.failures.enumerated()), id: \.offset) { idx, line in
                                    if idx > 0 { SettingsCardDivider() }
                                    Text(line)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                }
                            }
                        }
                    }

                    if let preview = controller.slimPreview {
                        if preview.apps.isEmpty {
                            SettingsBanner(
                                tone: .success,
                                symbol: "checkmark.circle.fill",
                                title: L("未发现可瘦身的通用应用")
                            )
                        } else {
                            SettingsCard {
                                ForEach(Array(preview.apps.enumerated()), id: \.element.id) { idx, app in
                                    if idx > 0 { SettingsCardDivider() }
                                    slimAppRow(app)
                                }
                            }
                        }

                        if !preview.skippedApps.isEmpty {
                            SettingsCard(
                                title: L("已跳过（%ld 个）", preview.skippedApps.count),
                                headerTrailing: {
                                    Button(controller.slimShowSkipped ? L("收起") : L("展开详情")) {
                                        controller.slimShowSkipped.toggle()
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.hoverLink)
                                }
                            ) {
                                if controller.slimShowSkipped {
                                    ForEach(Array(preview.skippedApps.enumerated()), id: \.element.id) { idx, skipped in
                                        if idx > 0 { SettingsCardDivider() }
                                        HStack(spacing: 10) {
                                            Text(skipped.name)
                                                .font(.system(size: 12, weight: .medium))
                                            Spacer()
                                            Text(skipped.reason)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                    }
                                } else {
                                    Text(L("含纯 Apple Silicon、App Store 或未签名的应用"))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
    }

    private func slimAppRow(_ app: MoleSlimApp) -> some View {
        let isSelected = controller.selectedSlimAppIDs.contains(app.id)
        let isRunning = controller.isSlimAppRunning(app)

        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleSlimApp(app)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            CleanerAppIconView(appPath: app.appPath, size: 24)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if isRunning {
                        SettingsStatusPill(text: L("运行中"), tint: .orange)
                    }
                }
                Text(app.appPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } hoverActions: {
            HStack(spacing: 3) {
                if isRunning {
                    Button(L("退出")) {
                        controller.quitSlimApp(app)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                }
                Button {
                    controller.whitelistSlimApp(app)
                } label: {
                    Image(systemName: "shield")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .mint, size: .row))
                .help(L("加入白名单"))
            }
        } trailing: {
            Text(app.sizeText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.purple)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.toggleSlimApp(app)
            }
            if isRunning {
                Button(L("退出应用")) {
                    controller.quitSlimApp(app)
                }
            }
            Button(L("加入白名单")) {
                controller.whitelistSlimApp(app)
            }
        }
    }

    private var bottomBar: some View {
        let selected = controller.selectedSlimApps
        let bytesText = CleanerByteFormatter.format(controller.selectedSlimBytes)

        return CleanerActionBar {
            Text(selected.isEmpty
                ? L("未选择应用")
                : L("已选 %ld 个 · 预计可省 %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            if controller.pendingSlimConfirm {
                Button(L("确认瘦身 %ld 个应用（%@）", selected.count, bytesText), role: .destructive) {
                    controller.confirmSlimSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("一键瘦身") : L("一键瘦身（%@）", bytesText)) {
                    controller.requestSlimSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}

// MARK: - 清理记录（history）

struct CleanerHistoryView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    var body: some View {
        let localRuns = configStore.config.cleaner.recentRuns
        let moleSessions = controller.moleHistorySessions.filter {
            controller.historyShowDryRuns || !$0.isDryRun
        }

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    IconBadge(symbol: "clock.arrow.circlepath", tint: .blue, size: 34)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(L("清理记录"))
                            .font(.title3.weight(.semibold))
                        Text(CleanerFormatters.lastCleanedSummary(config: configStore.config.cleaner))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(L("包含预扫描记录"), isOn: $controller.historyShowDryRuns)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                    Button {
                        controller.loadHistory()
                    } label: {
                        Label(L("刷新"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.historyLoading)
                }

                SettingsCard(title: L("PrismKit 清理记录（%ld 条）", localRuns.count)) {
                    if localRuns.isEmpty {
                        Text(L("暂无通过 PrismKit 执行的清理记录"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(14)
                    } else {
                        ForEach(Array(localRuns.enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 { SettingsCardDivider() }
                            HStack(spacing: 10) {
                                Image(systemName: entry.deletionMode == .trash ? "trash" : "flame")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(entry.deletionMode == .trash ? Color.mint : Color.orange)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.summary)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text("\(CleanerFormatters.shortDate(entry.date)) · \(entry.deletionMode.title)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if entry.freedBytes > 0 {
                                    Text(CleanerByteFormatter.format(entry.freedBytes))
                                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.mint)
                                }
                                if entry.failedCount > 0 {
                                    SettingsStatusPill(text: L("跳过 %ld", entry.failedCount), tint: .orange)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                }

                SettingsCard(title: L("Mole 操作日志（mo history · %ld 条）", moleSessions.count)) {
                    if controller.historyLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L("正在读取 Mole 历史记录…")).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .padding(14)
                    } else if moleSessions.isEmpty {
                        Text(L("暂无符合条件的 Mole 操作记录"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(14)
                    } else {
                        ForEach(Array(moleSessions.enumerated()), id: \.element.id) { idx, session in
                            if idx > 0 { SettingsCardDivider() }
                            HStack(spacing: 10) {
                                SettingsStatusPill(
                                    text: session.command,
                                    tint: session.isDryRun ? .secondary : .blue
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.startedAt)
                                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    if let actions = session.actions {
                                        Text(L("条目 %ld · 删除 %ld · 移入废纸篓 %ld · 跳过 %ld", session.items, actions.removed, actions.trashed, actions.skipped))
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(session.size)
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
            .padding(22)
        }
    }
}

// MARK: - 白名单与设置

struct CleanerSettingsView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @ObservedObject var appUpdateController: AppUpdateController = .shared

    private var config: CleanerConfig { configStore.config.cleaner }

    private var brewSubtitle: String {
        if appUpdateController.isProbingToolchains {
            return L("正在检测 Homebrew…")
        }
        switch appUpdateController.brewAvailability {
        case .available(let path, let version):
            return "\(path) · \(version)"
        case .notFound:
            return L("未检测到 Homebrew，留空路径将自动探测常见安装目录")
        }
    }

    private var miseSubtitle: String {
        if appUpdateController.isProbingToolchains {
            return L("正在检测 mise…")
        }
        switch appUpdateController.miseAvailability {
        case .available(let path, let version):
            return "\(path) · \(version)"
        case .notFound:
            return L("未检测到 mise，如已安装可在下方手动指定二进制路径")
        }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    IconBadge(symbol: "shield.lefthalf.filled", tint: .mint, size: 34)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(L("白名单与设置"))
                            .font(.title3.weight(.semibold))
                        Text(L("管理 Mole 引擎、Homebrew / mise 升级策略、安全删除与保护白名单"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("查看运行日志")) {
                        controller.activeLogTab = .cleaner
                        controller.isLogSheetPresented = true
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                }

                SettingsCard(title: L("Mole 工具状态")) {
                    if case .available(let path, let version) = controller.moleAvailability {
                        SettingsRow(
                            symbol: "terminal.fill",
                            symbolColor: .green,
                            title: L("Mole CLI"),
                            subtitle: "\(path) · \(version)"
                        ) {
                            HStack(spacing: 8) {
                                SettingsStatusPill(text: L("已安装"), dotColor: .green, tint: .green)
                                Button(controller.updatingMole ? L("更新中…") : L("检查并更新")) {
                                    controller.updateMole(configStore: configStore)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                                .disabled(controller.updatingMole)

                                Button(L("重新检测")) {
                                    controller.probeMole(customPath: config.customMolePath)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                        }
                    } else {
                        SettingsRow(
                            symbol: "terminal.fill",
                            symbolColor: .secondary,
                            title: L("Mole CLI"),
                            subtitle: L("尚未安装 Mole，打开清理与升级工作台可一键自动部署到 ~/.local/bin")
                        ) {
                            HStack(spacing: 8) {
                                SettingsStatusPill(text: L("未安装"))
                                Button(L("一键安装")) {
                                    controller.installMoleAutomatically(configStore: configStore, autoScanAfterInstall: false)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)

                                Button(L("重新检测")) {
                                    controller.probeMole(customPath: config.customMolePath)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "folder.badge.plus",
                        title: L("自定义 mo 路径"),
                        subtitle: config.customMolePath.isEmpty ? L("使用默认路径探测（~/.local/bin/mo 等）") : config.customMolePath
                    ) {
                        HStack(spacing: 8) {
                            Button(L("选择…")) {
                                CleanerFilePickers.chooseCustomMoleExecutable(configStore: configStore, controller: controller)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)

                            if !config.customMolePath.isEmpty {
                                Button(L("清除")) {
                                    configStore.config.cleaner.customMolePath = ""
                                    controller.probeMole(customPath: "")
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                        }
                    }
                }

                SettingsCard(title: L("应用升级策略与工具链")) {
                    SettingsToggleRow(
                        symbol: "sparkles",
                        symbolColor: .blue,
                        title: L("包含自带更新的 Cask (--greedy)"),
                        subtitle: L("同时检测声明了 auto_updates 或 latest 的桌面应用更新"),
                        isOn: Binding(
                            get: { configStore.config.appUpdate.includeGreedyCasks },
                            set: { configStore.config.appUpdate.includeGreedyCasks = $0 }
                        )
                    )

                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "arrow.up.right.circle",
                        symbolColor: .purple,
                        title: L("检测 mise 跨主版本更新 (--bump)"),
                        subtitle: L("对比全局最新主版本，而不局限于 mise.toml 指定的版本范围"),
                        isOn: Binding(
                            get: { configStore.config.appUpdate.miseIncludeBump },
                            set: { configStore.config.appUpdate.miseIncludeBump = $0 }
                        )
                    )

                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "arrow.triangle.2.circlepath",
                        symbolColor: .orange,
                        title: L("打开工作台时自动同步 Brew 索引"),
                        subtitle: L("刷新前先执行 brew update；关闭可让启动扫描更快"),
                        isOn: Binding(
                            get: { configStore.config.appUpdate.syncBrewBeforeCheck },
                            set: { configStore.config.appUpdate.syncBrewBeforeCheck = $0 }
                        )
                    )

                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "mug.fill",
                        symbolColor: appUpdateController.brewAvailability.isAvailable ? .green : .secondary,
                        title: "Homebrew (brew)",
                        subtitle: brewSubtitle
                    ) {
                        HStack(spacing: 6) {
                            if appUpdateController.brewAvailability.isAvailable {
                                SettingsStatusPill(text: L("已就绪"), dotColor: .green, tint: .green)
                            } else if appUpdateController.isInstallingToolchain(.brew) {
                                ProgressView().controlSize(.mini)
                            } else {
                                SettingsStatusPill(text: L("未安装"))
                                Button(L("一键安装")) {
                                    appUpdateController.installToolchain(.brew, configStore: configStore)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                            if !configStore.config.appUpdate.customBrewPath.isEmpty {
                                Button(L("清除")) {
                                    configStore.config.appUpdate.customBrewPath = ""
                                    appUpdateController.probeToolchains(configStore: configStore)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                            Button(L("选择…")) {
                                CleanerFilePickers.chooseCustomBrewExecutable(configStore: configStore, controller: appUpdateController)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "wrench.and.screwdriver.fill",
                        symbolColor: appUpdateController.miseAvailability.isAvailable ? .green : .secondary,
                        title: "mise",
                        subtitle: miseSubtitle
                    ) {
                        HStack(spacing: 6) {
                            if appUpdateController.miseAvailability.isAvailable {
                                SettingsStatusPill(text: L("已就绪"), dotColor: .green, tint: .green)
                            } else if appUpdateController.isInstallingToolchain(.mise) {
                                ProgressView().controlSize(.mini)
                            } else {
                                SettingsStatusPill(text: L("未安装"))
                                Button(L("一键安装")) {
                                    appUpdateController.installToolchain(.mise, configStore: configStore)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                            if !configStore.config.appUpdate.customMisePath.isEmpty {
                                Button(L("清除")) {
                                    configStore.config.appUpdate.customMisePath = ""
                                    appUpdateController.probeToolchains(configStore: configStore)
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }
                            Button(L("选择…")) {
                                CleanerFilePickers.chooseCustomMiseExecutable(configStore: configStore, controller: appUpdateController)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                    }
                }

                SettingsCard(
                    title: L("删除安全策略"),
                    footer: config.deletionMode.subtitle
                ) {
                    SettingsPickerRow(
                        symbol: config.deletionMode == .trash ? "trash" : "flame",
                        symbolColor: config.deletionMode == .trash ? .mint : .orange,
                        title: L("默认清理方式"),
                        subtitle: L("对缓存、卸载、安装包、构建产物与磁盘分析生效"),
                        selection: Binding(
                            get: { configStore.config.cleaner.deletionMode },
                            set: { configStore.config.cleaner.deletionMode = $0 }
                        )
                    ) {
                        ForEach(CleanerDeletionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }

                SettingsCard(
                    title: L("Mole 保护白名单"),
                    headerTrailing: {
                        Button(L("恢复默认规则")) {
                            controller.resetWhitelistToDefaults()
                        }
                        .controlSize(.small)
                        .buttonStyle(.hoverLink)
                    },
                    footer: L("规则保存在 ~/.config/mole/whitelist，与命令行版共用。")
                ) {
                    SettingsToggleRow(
                        symbol: "trash.slash",
                        title: L("保护废纸篓（不自动清空 ~/.Trash）"),
                        subtitle: L("跳过废纸篓中的文件"),
                        isOn: Binding(
                            get: { controller.isTrashProtected },
                            set: { controller.setTrashProtected($0) }
                        )
                    )

                    SettingsCardDivider()

                    ForEach(controller.whitelist, id: \.self) { path in
                        HStack(spacing: 10) {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 13))
                                .foregroundStyle(.mint)
                                .frame(width: 20)
                            Text(path)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                controller.removeFromWhitelist(path)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(HoverIconStyle(color: .red, size: .row))
                            .help(L("移除"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        SettingsCardDivider()
                    }

                    SettingsRow(
                        symbol: "shield",
                        title: L("受保护路径列表"),
                        subtitle: controller.whitelist.isEmpty ? L("使用 Mole 内置默认保护规则") : L("共 %ld 条规则", controller.whitelist.count)
                    ) {
                        HStack(spacing: 8) {
                            Button(L("在访达中显示")) {
                                controller.revealWhitelistInFinder()
                            }
                            .nativeButtonHover()
                            .controlSize(.small)

                            Button(L("添加保护路径…")) {
                                CleanerFilePickers.chooseWhitelistPath(controller: controller)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                    }
                }

                SettingsCard(
                    title: L("项目产物扫描目录"),
                    footer: L("保存在 ~/.config/mole/purge_paths，与命令行版共用。")
                ) {
                    let paths = controller.effectivePurgePathsDisplay
                    ForEach(Array(paths.enumerated()), id: \.offset) { idx, path in
                        if idx > 0 { SettingsCardDivider() }
                        HStack(spacing: 10) {
                            Image(systemName: "folder")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.indigo)
                                .frame(width: 20)
                            Text(path)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if !controller.isUsingDefaultPurgePaths {
                                Button {
                                    controller.removePurgePath(path)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .font(.system(size: 13, weight: .medium))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(HoverIconStyle(color: .red, size: .row))
                                .help(L("移除"))
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                    }

                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "hammer",
                        title: L("扫描目录管理"),
                        subtitle: controller.isUsingDefaultPurgePaths ? L("当前使用 Mole 默认项目目录") : L("共 %ld 个自定义目录", controller.purgePaths.count)
                    ) {
                        HStack(spacing: 8) {
                            Button(L("在访达中显示")) {
                                controller.revealPurgePathsInFinder()
                            }
                            .nativeButtonHover()
                            .controlSize(.small)

                            if !controller.isUsingDefaultPurgePaths {
                                Button(L("恢复默认")) {
                                    controller.resetPurgePathsToDefaults()
                                }
                                .nativeButtonHover()
                                .controlSize(.small)
                            }

                            Button(L("添加目录…")) {
                                CleanerFilePickers.choosePurgeDirectory(controller: controller)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(22)
        }
        .onAppear {
            appUpdateController.probeToolchains(configStore: configStore)
        }
    }
}
