// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerUninstallView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                CleanerModuleHeader(module: .uninstall, tint: .red)

                Picker("", selection: Binding(
                    get: { controller.uninstallTab },
                    set: { controller.setUninstallTab($0) }
                )) {
                    ForEach(CleanerUninstallTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
                .disabled(controller.uninstallCleaning || controller.isLeftoverBusy)

                if controller.uninstallTab == .installed {
                    if controller.uninstallLoadingList && !controller.installedApps.isEmpty {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(L("正在同步体积…"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        controller.loadInstalledApps(forceRefresh: true)
                    } label: {
                        Label(L("刷新列表"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.uninstallCleaning)
                } else {
                    Button {
                        controller.scanLeftovers()
                    } label: {
                        Label(controller.leftoverHasScanned ? L("重新扫描") : L("扫描残留"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isLeftoverBusy)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if controller.uninstallTab == .leftovers {
                leftoversWorkspace
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    appListColumn
                        .frame(width: 248)

                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)

                    VStack(spacing: 0) {
                        planDetailColumn
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if controller.uninstallPlan != nil && !controller.uninstallCleaning && !controller.uninstallLoadingPlan {
                            bottomActionBar
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 左侧应用列表

    private var appListColumn: some View {
        VStack(spacing: 0) {
            CleanerSearchBar(text: $controller.uninstallSearchText, placeholder: L("搜索应用或路径…"))
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

            if controller.uninstallLoadingList && controller.installedApps.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(L("正在读取已安装应用…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let apps = controller.filteredInstalledApps
                if apps.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "app.dashed")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text(controller.installedApps.isEmpty ? L("暂未读取到应用列表") : L("没有匹配的应用"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        if controller.installedApps.isEmpty {
                            Button(L("读取应用列表")) {
                                controller.loadInstalledApps(forceRefresh: true)
                            }
                            .controlSize(.small)
                            .nativeButtonHover()
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(apps) { app in
                                appRow(app)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 10)
                    }
                }
            }
        }
    }

    private func appRow(_ app: MoleInstalledApp) -> some View {
        let isSelected = controller.selectedAppForUninstall?.path == app.path
        return Button {
            controller.selectAppForUninstall(app)
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8.5) {
                    CleanerAppIconView(appPath: app.path, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(app.name)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if app.source.lowercased() == "homebrew" {
                                Text("Brew")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.white : Color.orange)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.white.opacity(0.22) : Color.orange.opacity(0.14))
                                    )
                            }
                        }
                        Text(app.bundleID == "unknown" ? app.path : app.bundleID)
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.84) : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    if app.sizeText != "--" && !app.sizeText.isEmpty {
                        Text(app.sizeText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                    }
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.05 : 0))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(controller.uninstallCleaning)
    }

    // MARK: - 右侧卸载详情

    @ViewBuilder
    private var planDetailColumn: some View {
        if controller.uninstallCleaning {
            CleanerScanningStage(
                symbol: CleanerModule.uninstall.symbol,
                tint: .red,
                title: L("正在卸载并清理关联文件…"),
                detail: controller.uninstallProgressText,
                subtitle: L("正在移除应用本体与残留配置"),
                onStop: { controller.cancel(slot: .uninstallClean) }
            )
        } else if controller.uninstallLoadingPlan {
            CleanerScanningStage(
                symbol: CleanerModule.uninstall.symbol,
                tint: .red,
                title: L("正在扫描 %@…", controller.selectedAppForUninstall?.name ?? ""),
                subtitle: L("仅预览，不修改文件"),
                onStop: { controller.cancel(slot: .uninstallPlan) }
            )
        } else if let plan = controller.uninstallPlan {
            uninstallPlanContent(plan)
        } else if let report = controller.lastUninstallReport {
            CleanerCompletionStage(
                report: report,
                tint: .red,
                primaryTitle: L("完成"),
                primaryAction: { controller.lastUninstallReport = nil }
            )
        } else {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "arrow.left.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(L("选择要卸载的应用"))
                    .font(.headline)
                Text(L("点击左侧应用即可预览关联缓存与配置，支持一键切换无需等待。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    private func uninstallPlanContent(_ plan: MoleUninstallPlan) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    HStack(spacing: 12) {
                        CleanerAppIconView(appPath: plan.app.path, size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(plan.app.name)
                                    .font(.headline)
                                if controller.isAppRunning(plan.app) {
                                    SettingsStatusPill(text: L("运行中"), tint: .orange)
                                }
                            }
                            Text(plan.app.path)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if controller.isAppRunning(plan.app) {
                            Button(L("退出应用")) {
                                controller.quitRunningApp(plan.app)
                            }
                            .controlSize(.small)
                            .nativeButtonHover()
                        }
                        SettingsStatusPill(
                            text: L("共 %@", plan.totalSizeText),
                            tint: .red
                        )
                    }
                    .padding(14)
                }

                if let report = controller.lastUninstallReport, !report.failedItems.isEmpty {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("部分条目未能移除（%ld 项）", report.failedItems.count),
                        detail: report.failedItems.prefix(3).joined(separator: "；")
                    )
                }

                if !plan.coreItems.isEmpty {
                    SettingsCard(title: L("应用本体与缓存（%ld 项）", plan.coreItems.count)) {
                        ForEach(Array(plan.coreItems.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            uninstallFileRow(item)
                        }
                    }
                }

                if !plan.personalDataItems.isEmpty {
                    SettingsCard(
                        title: L("个人数据与配置（%ld 项）", plan.personalDataItems.count),
                        headerTrailing: {
                            Toggle(
                                L("同时删除个人数据"),
                                isOn: Binding(
                                    get: { controller.includePersonalDataInUninstall },
                                    set: { controller.toggleIncludePersonalData($0) }
                                )
                            )
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))
                        },
                        footer: L("含 Application Support 等；重装保留设置请关闭。")
                    ) {
                        ForEach(Array(plan.personalDataItems.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            uninstallFileRow(item)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func uninstallFileRow(_ item: MoleUninstallFileItem) -> some View {
        let isSelected = controller.selectedUninstallFileIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleUninstallFile(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.uninstallCleaning)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if item.isAppBundle {
                        SettingsStatusPill(text: L("应用程序"), tint: .red)
                    } else if item.isPersonalData {
                        SettingsStatusPill(text: L("个人数据"), tint: .orange)
                    }
                }
                Text(item.displayPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: item.title,
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: controller.selectedAppForUninstall?.name ?? L("应用卸载"),
                        contextSummary: controller.selectedAppForUninstall.map { L("关联应用：%@", $0.name) }
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 11.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle(color: .blue))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle())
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
                controller.toggleUninstallFile(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.title,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: controller.selectedAppForUninstall?.name ?? L("应用卸载"),
                    contextSummary: controller.selectedAppForUninstall.map { L("关联应用：%@", $0.name) }
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(item.path)
            }
        }
    }

    // MARK: - 卸载残留（leftovers）

    @ViewBuilder
    private var leftoversWorkspace: some View {
        if controller.leftoverScanning {
            CleanerScanningStage(
                symbol: "tray.and.arrow.up",
                tint: .red,
                title: L("正在扫描已卸载软件残留…"),
                detail: controller.leftoverProgressDetail,
                subtitle: L("比对本机现存应用清单与 ~/Library、隐藏配置中的孤立残留"),
                discoveredBytes: controller.leftoverDiscoveredBytes,
                onStop: { controller.cancel(slot: .leftover) }
            )
        } else if controller.leftoverCleaning {
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在高速清理卸载残留…"),
                tint: .red,
                target: controller.leftoverCleanTarget,
                completed: controller.leftoverCleanCompleted,
                total: max(1, controller.leftoverCleanTotal),
                freedBytes: controller.leftoverCleanFreedBytes,
                onCancel: { controller.cancel(slot: .leftover) }
            )
        } else if !controller.leftoverHasScanned {
            CleanerHeroStage(
                symbol: "trash.slash",
                tint: .red,
                title: L("卸载残留"),
                subtitle: L("识别已经删除软件本体后遗留在系统支持、缓存、偏好与隐藏目录中的孤立文件（默认不勾选，确认后再清理）。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "folder.badge.minus", text: L("Application Support / 缓存")),
                    CleanerHeroHighlight(symbol: "doc.badge.gearshape", text: L("偏好 .plist / 容器 / 启动项")),
                    CleanerHeroHighlight(symbol: "questionmark.circle", text: L("一键查明未知路径用途")),
                ],
                primaryTitle: L("扫描卸载残留"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanLeftovers() }
            )
        } else if controller.leftoverGroups.isEmpty {
            if let report = controller.lastLeftoverReport {
                CleanerCompletionStage(
                    report: report,
                    tint: .red,
                    primaryTitle: L("完成"),
                    primaryAction: { controller.lastLeftoverReport = nil },
                    secondaryTitle: L("重新扫描"),
                    secondaryAction: { controller.scanLeftovers() }
                )
            } else {
                CleanerHeroStage(
                    symbol: "checkmark.circle.fill",
                    tint: .mint,
                    title: L("未发现卸载残留"),
                    subtitle: L("系统库目录与主目录隐藏配置均匹配现存软件或系统组件。"),
                    primaryTitle: L("重新扫描"),
                    primarySymbol: "arrow.clockwise",
                    primaryAction: { controller.scanLeftovers() }
                )
            }
        } else {
            let palette = SettingsPalette(colorScheme)
            let groups = controller.filteredLeftoverGroups

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    CleanerSearchBar(text: $controller.leftoverSearchText, placeholder: L("搜索残留软件名、Bundle ID 或路径…"))
                        .frame(maxWidth: 320)

                    Text(L("共 %ld 组 · %@", controller.leftoverGroups.count, CleanerByteFormatter.format(controller.leftoverTotalBytes)))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button(L("全选全部")) { controller.selectAllLeftovers() }
                        .controlSize(.small)
                        .nativeButtonHover()
                    Button(L("取消全选")) { controller.deselectAllLeftovers() }
                        .controlSize(.small)
                        .nativeButtonHover()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)

                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)

                HStack(spacing: 0) {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(groups) { group in
                                leftoverGroupRow(group)
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 248)
                    .background(palette.subSurfaceFill.opacity(0.35))

                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)

                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 12) {
                            if let report = controller.lastLeftoverReport {
                                SettingsBanner(
                                    tone: report.failedItems.isEmpty ? .success : .warning,
                                    symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                    title: L("卸载残留清理完成 · 已释放 %@", CleanerByteFormatter.format(report.freedBytes)),
                                    detail: L("共处理 %ld 项，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                                )
                            }

                            if let group = controller.selectedLeftoverGroup {
                                leftoverDetailHeader(group, palette: palette)

                                SettingsCard {
                                    LazyVStack(alignment: .leading, spacing: 0) {
                                        ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, item in
                                            if idx > 0 { SettingsCardDivider() }
                                            leftoverItemRow(item, group: group)
                                        }
                                    }
                                }
                            } else {
                                SettingsBanner(
                                    tone: .success,
                                    symbol: "checkmark.circle.fill",
                                    title: L("没有匹配的残留软件"),
                                    detail: L("请清空搜索关键字或点击右上角「重新扫描」。")
                                )
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                leftoverBottomActionBar
            }
        }
    }

    private func leftoverGroupRow(_ group: AppLeftoverGroup) -> some View {
        let isFocused = controller.selectedLeftoverGroupID == group.id
        let selectedCount = controller.selectedLeftoverCount(in: group)
        let totalCount = group.items.count
        let checkSymbol: String = {
            if totalCount > 0 && selectedCount == totalCount { return "checkmark.circle.fill" }
            if selectedCount > 0 { return "minus.circle.fill" }
            return "circle"
        }()

        return HStack(spacing: 8) {
            Button {
                controller.toggleLeftoverGroup(group)
            } label: {
                Image(systemName: checkSymbol)
                    .font(.system(size: 14))
                    .foregroundStyle(selectedCount > 0 ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isLeftoverBusy)

            Button {
                controller.selectedLeftoverGroupID = group.id
            } label: {
                HStack(spacing: 8) {
                    IconBadge(symbol: "app.dashed", tint: .red, size: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.displayName)
                            .font(.system(size: 12.5, weight: isFocused ? .semibold : .medium))
                            .lineLimit(1)
                        Text(L("%ld 项 · %@", group.items.count, CleanerByteFormatter.format(group.totalBytes)))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? Color.accentColor.opacity(0.14) : Color.clear)
        )
    }

    private func leftoverDetailHeader(_ group: AppLeftoverGroup, palette: SettingsPalette) -> some View {
        let selectedCount = controller.selectedLeftoverCount(in: group)
        let allSelected = !group.items.isEmpty && selectedCount == group.items.count

        return HStack(spacing: 10) {
            IconBadge(symbol: "app.dashed", tint: .red, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                    SettingsStatusPill(text: L("疑似已卸载残留"), tint: .red)
                }
                Text(L("共发现 %ld 个关联路径 · 合计 %@", group.items.count, CleanerByteFormatter.format(group.totalBytes)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(allSelected ? L("取消勾选本组") : L("勾选本组全部")) {
                controller.toggleLeftoverGroup(group)
            }
            .controlSize(.small)
            .nativeButtonHover()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.sidebarSeparator, lineWidth: 0.75)
        )
    }

    private func leftoverItemRow(_ item: AppLeftoverItem, group: AppLeftoverGroup) -> some View {
        let isSelected = controller.selectedLeftoverIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleLeftoverItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isLeftoverBusy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.location.title, tint: .red)
                }
                Text(item.displayPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: item.title,
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: "\(group.displayName) · \(item.location.title)",
                        contextSummary: L("卸载残留检测命中，未匹配到本机现存应用的独立文件或目录")
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 11.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle(color: .blue))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle())
                .help(L("在访达中显示"))

                Button {
                    controller.addToWhitelist(item.path)
                } label: {
                    Image(systemName: "shield")
                        .font(.system(size: 11.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle(color: .mint))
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
                controller.toggleLeftoverItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.title,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: "\(group.displayName) · \(item.location.title)",
                    contextSummary: L("卸载残留检测命中，未匹配到本机现存应用的独立文件或目录")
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

    private var leftoverBottomActionBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedLeftoverTargets
        let bytesText = CleanerByteFormatter.format(controller.selectedLeftoverBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isLeftoverBusy)

            Text(selected.isEmpty
                ? L("未选择任何残留项")
                : L("已选 %ld 项 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingLeftoverConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanLeftovers(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理残留") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanLeftovers(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }

    private var bottomActionBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedUninstallItems
        let bytesText = CleanerByteFormatter.format(controller.selectedUninstallBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.uninstallCleaning)

            Text(selected.isEmpty
                ? L("未选择要移除的项")
                : L("已选 %ld 项 · 预计释放 %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingUninstallConfirm {
                Button(L("确认卸载 %ld 项（%@）", selected.count, bytesText), role: .destructive) {
                    controller.confirmUninstallSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("卸载并清理") : L("卸载并清理（%@）", bytesText)) {
                    controller.requestUninstallSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .red : .accentColor)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}
