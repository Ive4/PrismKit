// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerUninstallView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    CleanerModuleHeader(module: .uninstall, tint: .red)
                    Button {
                        controller.loadInstalledApps()
                    } label: {
                        Label(L("刷新列表"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isBusy)
                }

                CleanerSearchBar(text: $controller.uninstallSearchText, placeholder: L("搜索应用名称、Bundle ID 或路径…"))
                    .frame(maxWidth: 320)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            HStack(spacing: 0) {
                appListColumn
                    .frame(width: 268)

                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(width: 0.5)

                VStack(spacing: 0) {
                    planDetailColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if controller.uninstallPlan != nil && !controller.uninstallCleaning && !controller.uninstallLoadingPlan {
                        Rectangle()
                            .fill(palette.sidebarSeparator)
                            .frame(height: 0.5)
                        bottomActionBar
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var appListColumn: some View {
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
                            controller.loadInstalledApps()
                        }
                        .controlSize(.small)
                        .nativeButtonHover()
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(apps) { app in
                            appRow(app)
                        }
                    }
                    .padding(10)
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
                HStack(spacing: 9) {
                    CleanerAppIconView(appPath: app.path, size: 24)
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(app.name)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if app.source.lowercased() == "homebrew" {
                                Text("Brew")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.white : Color.orange)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.white.opacity(0.22) : Color.orange.opacity(0.14))
                                    )
                            }
                        }
                        Text(app.bundleID == "unknown" ? app.path : app.bundleID)
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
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
        .disabled(controller.isBusy)
    }

    @ViewBuilder
    private var planDetailColumn: some View {
        if controller.uninstallCleaning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                    .controlSize(.large)
                Text(L("正在卸载并清理关联文件…"))
                    .font(.headline)
                if !controller.uninstallProgressText.isEmpty {
                    Text(controller.uninstallProgressText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else if controller.uninstallLoadingPlan {
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                    .controlSize(.large)
                Text(L("正在扫描 %@…", controller.selectedAppForUninstall?.name ?? ""))
                    .font(.system(size: 13, weight: .medium))
                Text(L("仅预览，不修改文件"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else if let plan = controller.uninstallPlan {
            uninstallPlanContent(plan)
        } else {
            VStack(spacing: 12) {
                Spacer()
                if let report = controller.lastUninstallReport {
                    SettingsBanner(
                        tone: report.failedItems.isEmpty ? .success : .warning,
                        symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        title: L("卸载清理完成 · 已处理 %@", CleanerByteFormatter.format(report.freedBytes)),
                        detail: L("共处理 %ld 个条目，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                    )
                    .frame(maxWidth: 460)
                } else {
                    Image(systemName: "arrow.left.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(L("选择要卸载的应用"))
                        .font(.headline)
                    Text(L("点击左侧应用即可预览关联缓存与配置。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }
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
                        CleanerAppIconView(appPath: plan.app.path, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plan.app.name)
                                .font(.headline)
                            Text(plan.app.path)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        SettingsStatusPill(
                            text: L("共 %@", plan.totalSizeText),
                            tint: .red
                        )
                    }
                    .padding(14)
                }

                if controller.isAppRunning(plan.app) {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("%@ 正在运行", plan.app.name),
                        detail: L("建议先退出再卸载。"),
                        primaryTitle: L("退出应用"),
                        primaryAction: { controller.quitRunningApp(plan.app) }
                    )
                }

                if let report = controller.lastUninstallReport, !report.failedItems.isEmpty {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("部分条目未能移除（%ld 项）", report.failedItems.count),
                        detail: report.failedItems.prefix(3).joined(separator: "；")
                    )
                }

                SettingsCard {
                    SettingsToggleRow(
                        symbol: "person.crop.circle.badge.minus",
                        symbolColor: .orange,
                        title: L("同时删除个人数据与配置"),
                        subtitle: L("含 Application Support 等；重装保留设置请关闭"),
                        isOn: Binding(
                            get: { controller.includePersonalDataInUninstall },
                            set: { controller.toggleIncludePersonalData($0) }
                        )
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
                    SettingsCard(title: L("个人数据与配置（%ld 项）", plan.personalDataItems.count)) {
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
        return HStack(spacing: 10) {
            Button {
                controller.toggleUninstallFile(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isBusy)

            VStack(alignment: .leading, spacing: 2) {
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

            Spacer(minLength: 8)

            Text(item.sizeText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                controller.revealInFinder(item.path)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(HoverIconStyle())
            .help(L("在访达中显示"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var bottomActionBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedUninstallItems
        let bytesText = CleanerByteFormatter.format(controller.selectedUninstallBytes)

        return HStack(spacing: 10) {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isBusy)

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
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
