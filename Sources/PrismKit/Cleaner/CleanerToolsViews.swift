// SPDX-License-Identifier: MIT

import SwiftUI

// MARK: - 旧安装包清理（installer）

struct CleanerInstallerView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CleanerModuleHeader(module: .installer, tint: .orange)
                    Button {
                        controller.scanInstallers()
                    } label: {
                        Label(controller.installerHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isBusy)
                }

                if controller.installerHasScanned && !controller.installerItems.isEmpty {
                    HStack(spacing: 8) {
                        CleanerSearchBar(text: $controller.installerSearchText, placeholder: L("搜索安装包文件名或目录…"))
                            .frame(maxWidth: 280)
                        Spacer()
                        Button(L("全选")) { controller.selectAllInstallers() }
                            .controlSize(.small)
                            .nativeButtonHover()
                        Button(L("取消全选")) { controller.deselectAllInstallers() }
                            .controlSize(.small)
                            .nativeButtonHover()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 10)

            installerBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controller.installerHasScanned && !controller.installerItems.isEmpty && !controller.isBusy {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                bottomBar
            }
        }
    }

    @ViewBuilder
    private var installerBody: some View {
        if controller.installerScanning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView().controlSize(.large)
                Text(L("正在扫描旧安装包…")).font(.headline)
                Button(L("停止")) { controller.cancelAll() }.nativeButtonHover()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if controller.installerCleaning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView().controlSize(.large)
                Text(L("正在清理已选安装包…")).font(.headline)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let items = controller.filteredInstallerItems
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if let report = controller.lastInstallerReport {
                        SettingsBanner(
                            tone: report.failedItems.isEmpty ? .success : .warning,
                            symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            title: L("旧安装包清理完成 · 已处理 %@", CleanerByteFormatter.format(report.freedBytes)),
                            detail: L("共处理 %ld 个文件，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                        )
                    }

                    if !controller.installerHasScanned {
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L("扫描下载、桌面等处的 .dmg / .pkg / .iso / .xip / .zip 安装包。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Button(L("扫描旧安装包")) { controller.scanInstallers() }
                                    .buttonStyle(.borderedProminent)
                                    .nativeButtonHover()
                            }
                            .padding(16)
                        }
                    } else if items.isEmpty {
                        SettingsBanner(
                            tone: .success,
                            symbol: "checkmark.circle.fill",
                            title: controller.installerItems.isEmpty ? L("未发现旧安装包") : L("没有匹配项")
                        )
                    } else {
                        SettingsCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { SettingsCardDivider() }
                                    installerRow(item)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
    }

    private func installerRow(_ item: MoleInstallerItem) -> some View {
        let isSelected = controller.selectedInstallerIDs.contains(item.id)
        return HStack(spacing: 10) {
            Button {
                controller.toggleInstallerItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.sourceLabel, tint: .orange)
                }
                HStack(spacing: 8) {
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

    private var bottomBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedInstallers
        let bytesText = CleanerByteFormatter.format(controller.selectedInstallerBytes)

        return HStack(spacing: 10) {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isBusy)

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
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(.bar)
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
                    CleanerModuleHeader(module: .purge, tint: .indigo)

                    Button {
                        controller.purgePathsExpanded.toggle()
                    } label: {
                        Label(L("扫描目录"), systemImage: "folder.badge.gearshape")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .nativeButtonHover()

                    Button {
                        controller.scanPurge()
                    } label: {
                        Label(controller.purgeHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isBusy)
                }

                if controller.purgeHasScanned && !controller.purgeItems.isEmpty {
                    HStack(spacing: 8) {
                        CleanerSearchBar(text: $controller.purgeSearchText, placeholder: L("搜索项目名或产物类型（如 node_modules / .build）…"))
                            .frame(maxWidth: 310)
                        Spacer()
                        Button(L("全选")) { controller.selectAllPurge() }
                            .controlSize(.small)
                            .nativeButtonHover()
                        Button(L("取消全选")) { controller.deselectAllPurge() }
                            .controlSize(.small)
                            .nativeButtonHover()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 10)

            purgeBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if controller.purgeHasScanned && !controller.purgeItems.isEmpty && !controller.isBusy {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                bottomBar
            }
        }
    }

    @ViewBuilder
    private var purgeBody: some View {
        if controller.purgeScanning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView().controlSize(.large)
                Text(L("正在扫描项目构建产物…")).font(.headline)
                Text(L("仅统计缓存，不改源码")).font(.callout).foregroundStyle(.secondary)
                Button(L("停止")) { controller.cancelAll() }.nativeButtonHover()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if controller.purgeCleaning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView().controlSize(.large)
                Text(L("正在清理所选构建产物…")).font(.headline)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L("扫描 node_modules、target、.build、dist 等产物（默认不勾选）。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Button(L("扫描项目构建产物")) { controller.scanPurge() }
                                    .buttonStyle(.borderedProminent)
                                    .nativeButtonHover()
                            }
                            .padding(16)
                        }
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
                .padding(.horizontal, 24)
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
                        .controlSize(.small)
                        .nativeButtonHover()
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
                                .font(.body)
                        }
                        .buttonStyle(HoverIconStyle(color: .red))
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
        return HStack(spacing: 10) {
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
                    SettingsStatusPill(text: item.artifactKind, tint: .indigo)
                }
                HStack(spacing: 8) {
                    Text(item.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let modified = item.modifiedAt {
                        Text("· \(CleanerFormatters.shortDate(modified))")
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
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

    private var bottomBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedPurgeTargets
        let bytesText = CleanerByteFormatter.format(controller.selectedPurgeBytes)

        return HStack(spacing: 10) {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isBusy)

            Text(selected.isEmpty
                ? L("未选择任何构建产物")
                : L("已选 %ld 项 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)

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
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(.bar)
    }
}

// MARK: - 系统维护优化（optimize）

struct CleanerOptimizeView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    CleanerModuleHeader(module: .optimize, tint: .teal)
                    Button {
                        controller.scanOptimize()
                    } label: {
                        Label(controller.optimizePreview == nil ? L("预览优化项") : L("刷新预览"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isBusy)
                }

                if controller.optimizeScanning {
                    SettingsCard {
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            Text(L("正在生成优化预览…"))
                                .font(.system(size: 13))
                            Spacer()
                            Button(L("停止")) { controller.cancelAll() }.nativeButtonHover()
                        }
                        .padding(16)
                    }
                } else if controller.optimizeRunning {
                    SettingsCard {
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("正在执行系统优化…"))
                                    .font(.system(size: 13, weight: .medium))
                                if !controller.optimizeProgressDetail.isEmpty {
                                    Text(controller.optimizeProgressDetail)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .padding(16)
                    }
                } else if let preview = controller.optimizePreview {
                    if let finished = controller.optimizeFinishedMessage {
                        SettingsBanner(
                            tone: .success,
                            symbol: "checkmark.circle.fill",
                            title: finished,
                            detail: L("详情可在「终端日志」查看。")
                        )
                    }

                    if !preview.systemSummary.isEmpty || !preview.diagnosisLines.isEmpty {
                        SettingsCard(title: L("系统体检摘要")) {
                            VStack(alignment: .leading, spacing: 6) {
                                if !preview.systemSummary.isEmpty {
                                    Text(preview.systemSummary)
                                        .font(.system(size: 12.5, weight: .medium))
                                }
                                ForEach(preview.diagnosisLines, id: \.self) { line in
                                    Text(line)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(14)
                        }
                    }

                    SettingsCard(title: L("将执行的维护项目（%ld 组）", preview.sections.count)) {
                        ForEach(Array(preview.sections.enumerated()), id: \.element.id) { idx, section in
                            if idx > 0 { SettingsCardDivider() }
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "wrench.and.screwdriver.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.teal)
                                    .frame(width: 18)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(section.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    ForEach(section.items, id: \.self) { item in
                                        Text("• \(item)")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                        }
                    }

                    SettingsBanner(
                        tone: .info,
                        symbol: "lock.shield.fill",
                        title: L("需要管理员授权"),
                        detail: L("执行时会弹出系统密码框，不会保存密码。"),
                        primaryTitle: controller.pendingOptimizeConfirm ? L("确认授权并执行") : L("授权并执行优化"),
                        primaryAction: { controller.requestRunOptimize(configStore: configStore) }
                    )
                } else {
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L("刷新缩略图、图标与 DNS 缓存，优化应用状态。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button(L("预览系统优化项")) { controller.scanOptimize() }
                                .buttonStyle(.borderedProminent)
                                .nativeButtonHover()
                        }
                        .padding(16)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
    }
}

// MARK: - 通用应用瘦身（slim）

struct CleanerSlimView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CleanerModuleHeader(module: .slim, tint: .purple)
                    if CleanerPlatform.isAppleSilicon {
                        Button {
                            controller.scanSlim()
                        } label: {
                            Label(controller.slimHasScanned ? L("重新扫描") : L("开始扫描"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .nativeButtonHover()
                        .disabled(controller.isBusy)
                    }
                }

                if CleanerPlatform.isAppleSilicon,
                   let preview = controller.slimPreview,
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
                            .controlSize(.small)
                            .nativeButtonHover()
                        Button(L("取消全选")) { controller.deselectAllSlimApps() }
                            .controlSize(.small)
                            .nativeButtonHover()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 10)

            slimBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if CleanerPlatform.isAppleSilicon,
               let preview = controller.slimPreview,
               !preview.apps.isEmpty,
               !controller.isBusy
            {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                bottomBar
            }
        }
    }

    @ViewBuilder
    private var slimBody: some View {
        if !CleanerPlatform.isAppleSilicon {
            ScrollView(.vertical) {
                SettingsBanner(
                    tone: .info,
                    symbol: "cpu",
                    title: L("仅支持 Apple Silicon Mac"),
                    detail: L("Intel Mac 需要运行其中的 Intel 代码。")
                )
                .padding(.horizontal, 24)
                .padding(.top, 4)
            }
        } else if controller.slimScanning {
            VStack(spacing: 12) {
                Spacer()
                ProgressView().controlSize(.large)
                Text(L("正在扫描通用应用…")).font(.headline)
                Button(L("停止")) { controller.cancelAll() }.nativeButtonHover()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if controller.slimRunning {
            VStack(spacing: 14) {
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L("正在为 %@ 瘦身…", controller.slimProgressTarget))
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Text("\(controller.slimCompletedCount) / \(max(1, controller.slimTotalCount))")
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(
                        value: Double(controller.slimCompletedCount),
                        total: Double(max(1, controller.slimTotalCount))
                    )
                    .progressViewStyle(.linear)
                    .tint(.purple)
                    if !controller.slimProgressStage.isEmpty {
                        Text(controller.slimProgressStage)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 420)

                Button(L("停止")) { controller.cancelAll() }
                    .nativeButtonHover()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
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
                    } else {
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L("移除通用应用中的 Intel 代码，校验签名后将原应用保留至废纸篓。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Button(L("扫描通用应用")) { controller.scanSlim() }
                                    .buttonStyle(.borderedProminent)
                                    .nativeButtonHover()
                            }
                            .padding(16)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
    }

    private func slimAppRow(_ app: MoleSlimApp) -> some View {
        let isSelected = controller.selectedSlimAppIDs.contains(app.id)
        let isRunning = controller.isSlimAppRunning(app)

        return HStack(spacing: 10) {
            Button {
                controller.toggleSlimApp(app)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            CleanerAppIconView(appPath: app.appPath, size: 24)

            VStack(alignment: .leading, spacing: 2) {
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

            Spacer(minLength: 8)

            if isRunning {
                Button(L("退出")) {
                    controller.quitSlimApp(app)
                }
                .controlSize(.small)
                .nativeButtonHover()
            }

            Text(app.sizeText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.purple)

            Button {
                controller.whitelistSlimApp(app)
            } label: {
                Image(systemName: "shield")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(HoverIconStyle(color: .mint))
            .help(L("加入白名单"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var bottomBar: some View {
        let selected = controller.selectedSlimApps
        let bytesText = CleanerByteFormatter.format(controller.selectedSlimBytes)

        return HStack(spacing: 10) {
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
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(.bar)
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
                    IconBadge(symbol: "clock.arrow.circlepath", tint: .blue, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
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
                    .controlSize(.small)
                    .nativeButtonHover()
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
            .padding(24)
        }
    }
}

// MARK: - 白名单与设置

struct CleanerSettingsView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    private var config: CleanerConfig { configStore.config.cleaner }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(L("白名单与设置"))
                        .font(.title3.weight(.semibold))
                    Spacer()
                    if !controller.sections.isEmpty {
                        Button(L("返回清理列表")) {
                            controller.returnToCategoryList()
                        }
                        .controlSize(.small)
                        .nativeButtonHover()
                    }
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
                                .controlSize(.small)
                                .nativeButtonHover()
                                .disabled(controller.isBusy)

                                Button(L("重新检测")) {
                                    controller.probeMole(customPath: config.customMolePath)
                                }
                                .controlSize(.small)
                                .nativeButtonHover()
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
                            .controlSize(.small)
                            .nativeButtonHover()

                            if !config.customMolePath.isEmpty {
                                Button(L("清除")) {
                                    configStore.config.cleaner.customMolePath = ""
                                    controller.probeMole(customPath: "")
                                }
                                .controlSize(.small)
                                .nativeButtonHover()
                            }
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
                                    .font(.body)
                            }
                            .buttonStyle(HoverIconStyle(color: .red))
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
                            .controlSize(.small)
                            .nativeButtonHover()

                            Button(L("添加保护路径…")) {
                                CleanerFilePickers.chooseWhitelistPath(controller: controller)
                            }
                            .controlSize(.small)
                            .nativeButtonHover()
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
                                        .font(.body)
                                }
                                .buttonStyle(HoverIconStyle(color: .red))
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
                            .controlSize(.small)
                            .nativeButtonHover()

                            if !controller.isUsingDefaultPurgePaths {
                                Button(L("恢复默认")) {
                                    controller.resetPurgePathsToDefaults()
                                }
                                .controlSize(.small)
                                .nativeButtonHover()
                            }

                            Button(L("添加目录…")) {
                                CleanerFilePickers.choosePurgeDirectory(controller: controller)
                            }
                            .controlSize(.small)
                            .nativeButtonHover()
                        }
                    }
                }
            }
            .padding(24)
        }
    }
}

// MARK: - 终端日志

struct CleanerTerminalLogView: View {
    @ObservedObject var controller: CleanerController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Mole 终端日志"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button(L("复制日志")) {
                    controller.copyTerminalLog()
                }
                .controlSize(.small)
                .nativeButtonHover()

                Button(L("清空")) {
                    controller.clearTerminalLog()
                    controller.selectSidebar(.module(.clean))
                }
                .controlSize(.small)
                .nativeButtonHover()

                if !controller.sections.isEmpty {
                    Button(L("返回清理列表")) {
                        controller.returnToCategoryList()
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)

            SettingsCard {
                ScrollView {
                    Text(verbatim: controller.moleLiveLog)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(14)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }
}
