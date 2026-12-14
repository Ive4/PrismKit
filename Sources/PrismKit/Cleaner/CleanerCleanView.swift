// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerCleanView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if shouldShowBottomBar {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                bottomActionBar
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch controller.phase {
        case .idle, .installing:
            idleView
        case .scanning:
            scanningView
        case .cleaning(let target, let completed, let total, let freed):
            cleaningView(target: target, completed: completed, total: total, freedBytes: freed)
        case .completed(let report):
            completedView(report)
        case .ready:
            if controller.sections.isEmpty {
                emptyPreviewView
            } else {
                readyListView
            }
        }
    }

    private var idleView: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                CleanerModuleHeader(module: .clean, tint: .mint)
                CleanerDiskSummaryCard(controller: controller, config: configStore.config.cleaner)

                SettingsCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            IconBadge(symbol: "sparkles", tint: .mint, size: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L("扫描并清理缓存"))
                                    .font(.headline)
                                Text(L("仅读取体积，不自动删文件；默认仅选中安全缓存并先移入废纸篓。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: 10) {
                            Button(L("开始扫描")) {
                                controller.startMoleDryRun()
                            }
                            .buttonStyle(.borderedProminent)
                            .nativeButtonHover()

                            Text(CleanerFormatters.lastCleanedSummary(config: configStore.config.cleaner))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
    }

    private var emptyPreviewView: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                CleanerModuleHeader(module: .clean, tint: .mint)
                SettingsBanner(
                    tone: .success,
                    symbol: "checkmark.circle.fill",
                    title: L("未发现可清理项目"),
                    detail: L("系统很干净，可随时重新扫描。"),
                    primaryTitle: L("重新扫描"),
                    primaryAction: { controller.startMoleDryRun() }
                )
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
        }
    }

    private var scanningView: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text(L("正在扫描…"))
                .font(.headline)
            if !controller.scanProgressDetail.isEmpty {
                Text(controller.scanProgressDetail)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.mint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(L("仅计算大小，不修改文件"))
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(L("停止")) {
                controller.cancelAll()
            }
            .nativeButtonHover()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func cleaningView(target: String, completed: Int, total: Int, freedBytes: Int64) -> some View {
        VStack(spacing: 14) {
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(configStore.config.cleaner.deletionMode == .trash ? L("正在移入废纸篓…") : L("正在永久删除已选项目…"))
                        .font(.headline)
                    Spacer()
                    Text("\(completed) / \(max(1, total))")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: Double(completed), total: Double(max(1, total)))
                    .progressViewStyle(.linear)
                    .tint(.mint)
                HStack {
                    Text(target)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(L("已释放 %@", CleanerByteFormatter.format(freedBytes)))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.mint)
                }
            }
            .frame(maxWidth: 440)

            Button(L("停止")) {
                controller.cancelAll()
            }
            .nativeButtonHover()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func completedView(_ report: CleanerRunReport) -> some View {
        let modeHint = report.deletionMode == .trash
            ? L("已移入废纸篓（废纸篓内条目已永久清空）")
            : L("已永久删除")
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                CleanerModuleHeader(module: .clean, tint: .mint)
                SettingsBanner(
                    tone: report.failedItems.isEmpty ? .success : .warning,
                    symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    title: report.wasCancelled
                        ? L("已停止清理 · 已处理 %@", CleanerByteFormatter.format(report.freedBytes))
                        : L("清理完成 · 已处理 %@", CleanerByteFormatter.format(report.freedBytes)),
                    detail: L("已处理 %ld 项（%@），跳过 %ld 项。", report.removedItems, modeHint, report.failedItems.count),
                    primaryTitle: L("重新扫描"),
                    primaryAction: { controller.startMoleDryRun() },
                    secondaryTitle: controller.sections.isEmpty ? nil : L("返回列表"),
                    secondaryAction: controller.sections.isEmpty ? nil : { controller.returnToCategoryList() }
                )

                if !report.failedItems.isEmpty {
                    SettingsCard(title: L("未能清理或已跳过的条目（已保留在列表中）")) {
                        ForEach(Array(report.failedItems.prefix(60).enumerated()), id: \.offset) { idx, line in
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
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
    }

    // MARK: - 分组明细列表

    private var readyListView: some View {
        let groups = controller.filteredCleanGroups
        let coveredIDs = controller.selectedCoveredIDs

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    CleanerModuleHeader(module: .clean, tint: .mint)
                    Button {
                        controller.startMoleDryRun()
                    } label: {
                        Label(L("重新扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                    .disabled(controller.isBusy)
                }

                if let preview = controller.molePreview, preview.skippedSystemCount > 0 {
                    systemCacheBanner(count: preview.skippedSystemCount)
                }

                categoryChipStrip

                HStack(spacing: 8) {
                    CleanerSearchBar(text: $controller.cleanSearchText, placeholder: L("搜索缓存名称或路径…"))
                        .frame(maxWidth: 260)

                    Picker(L("排序"), selection: $controller.cleanSortOrder) {
                        ForEach(CleanerCleanSortOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()

                    Toggle(L("仅看已选"), isOn: $controller.cleanOnlySelected)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))

                    Spacer()

                    Button(L("全选当前")) {
                        controller.selectAllInCurrentFilter()
                    }
                    .controlSize(.small)
                    .nativeButtonHover()

                    Button(L("取消当前")) {
                        controller.deselectAllInCurrentFilter()
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 10)

            ScrollView(.vertical) {
                if groups.isEmpty {
                    SettingsCard {
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                                Text(L("没有匹配的清理项目"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 28)
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                } else {
                    SettingsCard {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                                if idx > 0 { SettingsCardDivider() }
                                if group.isExpandable {
                                    expandableGroupView(group, coveredIDs: coveredIDs)
                                } else if let onlyItem = group.items.first {
                                    singleItemRow(onlyItem, indent: false, coveredIDs: coveredIDs)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private func systemCacheBanner(count: Int) -> some View {
        SettingsBanner(
            tone: .info,
            symbol: "lock.rotation",
            title: L("已跳过 %ld 项系统级缓存", count),
            detail: L("需要管理员密码才能清理。"),
            primaryTitle: controller.cleanSystemRunning
                ? L("正在清理系统缓存…")
                : (controller.pendingSystemCleanConfirm ? L("确认授权清理") : L("授权清理系统缓存")),
            primaryAction: controller.cleanSystemRunning
                ? nil
                : { controller.requestPrivilegedSystemClean(configStore: configStore) }
        )
    }

    private var categoryChipStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                categoryChip(
                    id: nil,
                    title: L("全部分类"),
                    bytes: controller.molePreview?.estimatedTotalBytes ?? 0,
                    tint: .mint
                )
                ForEach(controller.sections) { section in
                    categoryChip(
                        id: section.id,
                        title: section.displayTitle,
                        bytes: section.totalBytes,
                        tint: recommendationTint(section.recommendation)
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func categoryChip(id: String?, title: String, bytes: Int64, tint: Color) -> some View {
        let isSelected = controller.cleanCategoryFilter == id
        let palette = SettingsPalette(colorScheme)
        return Button {
            controller.cleanCategoryFilter = id
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(isSelected ? Color.white : tint)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                Text(CleanerByteFormatter.format(bytes))
                    .font(.system(size: 10.5).monospacedDigit())
                    .opacity(isSelected ? 0.9 : 0.7)
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor : palette.subSurfaceFill)
            )
        }
        .buttonStyle(.plain)
    }

    private func expandableGroupView(_ group: CleanerItemGroup, coveredIDs: Set<String>) -> some View {
        let selectableCount = controller.selectableCount(in: group)
        let selectedCount = controller.selectedCount(in: group)
        let isExpanded = controller.expandedCleanGroupIDs.contains(group.id)
        let checkSymbol: String = {
            if selectableCount == 0 { return "circle" }
            if selectedCount == selectableCount { return "checkmark.circle.fill" }
            if selectedCount > 0 { return "minus.circle.fill" }
            return "circle"
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Button {
                    controller.toggleGroupSelection(group)
                } label: {
                    Image(systemName: checkSymbol)
                        .font(.system(size: 15))
                        .foregroundStyle(selectedCount > 0 ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(selectableCount == 0 || controller.isBusy)

                Button {
                    controller.toggleGroupExpanded(group.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(group.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                SettingsStatusPill(text: L("%ld 项", group.items.count))
                            }
                            if let subtitle = group.subtitle {
                                Text(subtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text(CleanerByteFormatter.format(group.totalBytes))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)

                if let rootPath = group.rootPath {
                    Button {
                        controller.revealInFinder(rootPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(HoverIconStyle())
                    .help(L("在访达中显示"))

                    Button {
                        controller.addToWhitelist(rootPath)
                    } label: {
                        Image(systemName: "shield")
                            .font(.system(size: 12))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(HoverIconStyle(color: .mint))
                    .help(L("将整个分组加入白名单"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8.5)

            if isExpanded {
                ForEach(group.items) { item in
                    SettingsCardDivider()
                    singleItemRow(item, indent: true, coveredIDs: coveredIDs)
                }
            }
        }
    }

    private func singleItemRow(_ item: MolePreviewItem, indent: Bool, coveredIDs: Set<String>) -> some View {
        let isSelected = controller.selectedItemIDs.contains(item.id)
        let isCovered = coveredIDs.contains(item.id) || (item.isDuplicateUnderAncestor && !isSelected)
        let displaySubtitle = item.path.map { MoleModuleParsers.abbreviateHomePath($0) }

        return HStack(spacing: 10) {
            if indent {
                Spacer().frame(width: 18)
            }

            Button {
                controller.toggleItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: indent ? 14 : 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(item.path == nil || controller.isBusy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: indent ? 12 : 12.5, weight: .medium))
                        .lineLimit(1)
                    if isCovered {
                        SettingsStatusPill(text: L("已计入父目录"))
                    }
                }
                if let displaySubtitle {
                    Text(displaySubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            Text(item.sizeText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)

            if let path = item.path {
                Button {
                    controller.revealInFinder(path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle())
                .help(L("在访达中显示"))

                Button {
                    controller.addToWhitelist(path)
                } label: {
                    Image(systemName: "shield")
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverIconStyle(color: .mint))
                .help(L("加入白名单"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, indent ? 6.5 : 8)
    }

    // MARK: - 底部操作栏

    private var shouldShowBottomBar: Bool {
        if controller.isBusy { return false }
        if case .ready = controller.phase {
            return !controller.sections.isEmpty
        }
        return false
    }

    private var bottomActionBar: some View {
        let palette = SettingsPalette(colorScheme)
        let activePreset = controller.activePreset
        let mode = configStore.config.cleaner.deletionMode
        let bytesText = CleanerByteFormatter.format(controller.selectedNonDuplicateBytes)

        return HStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(CleanerSelectionPreset.allCases) { preset in
                    let isActive = activePreset == preset
                    Button(preset.title) {
                        controller.applyPreset(preset)
                    }
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(isActive ? Color.accentColor.opacity(0.14) : palette.subSurfaceFill)
                    )
                    .buttonStyle(.plain)
                }
            }

            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isBusy)

            Text(controller.selectedCount > 0
                ? L("已选 %ld 项 · %@", controller.selectedCount, bytesText)
                : L("未选择任何项目"))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingCleanConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: controller.selectedCount, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(controller.selectedCount > 0
                    ? CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)
                    : L("清理已选")) {
                    controller.requestCleanSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .disabled(controller.selectedCount == 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(.bar)
    }

    private func recommendationTint(_ level: CleanerRecommendationLevel) -> Color {
        switch level {
        case .recommended: .mint
        case .optional: .blue
        case .caution: .orange
        }
    }
}
