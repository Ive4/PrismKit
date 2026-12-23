// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerCleanView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if shouldShowBottomBar {
                bottomActionBar
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch controller.phase {
        case .idle, .installing:
            CleanerHeroStage(
                symbol: CleanerModule.clean.symbol,
                tint: .mint,
                title: L("系统垃圾"),
                subtitle: L("仅读取体积，不自动删文件；默认仅选中安全缓存并先移入废纸篓。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "shippingbox.fill", text: L("系统缓存")),
                    CleanerHeroHighlight(symbol: "safari.fill", text: L("浏览器缓存")),
                    CleanerHeroHighlight(symbol: "hammer.fill", text: L("开发构建缓存")),
                ],
                primaryTitle: L("开始扫描"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.startMoleDryRun() }
            ) {
                Text(CleanerFormatters.lastCleanedSummary(config: configStore.config.cleaner))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        case .scanning:
            CleanerScanningStage(
                symbol: CleanerModule.clean.symbol,
                tint: .mint,
                title: L("正在扫描系统垃圾…"),
                detail: controller.scanProgressDetail,
                subtitle: L("仅计算大小，不修改文件"),
                discoveredBytes: controller.scanDiscoveredBytes,
                onStop: { controller.cancel(slot: .clean) }
            )
        case .cleaning(let target, let completed, let total, let freed):
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在永久删除已选项目…"),
                tint: .mint,
                target: target,
                completed: completed,
                total: total,
                freedBytes: freed,
                onCancel: { controller.cancel(slot: .clean) }
            )
        case .completed(let report):
            CleanerCompletionStage(
                report: report,
                tint: .mint,
                primaryTitle: controller.sections.isEmpty ? L("完成") : L("返回列表"),
                primaryAction: { controller.returnToCategoryList() },
                secondaryTitle: L("重新扫描"),
                secondaryAction: { controller.startMoleDryRun() }
            )
        case .ready:
            if controller.sections.isEmpty {
                CleanerHeroStage(
                    symbol: "checkmark.circle.fill",
                    tint: .green,
                    title: L("未发现可清理项目"),
                    subtitle: L("系统很干净，可随时重新扫描。"),
                    primaryTitle: L("重新扫描"),
                    primarySymbol: "arrow.clockwise",
                    primaryAction: { controller.startMoleDryRun() }
                )
            } else {
                masterDetailReadyView
            }
        }
    }

    // MARK: - CleanMyMac 双栏 Master-Detail 视图

    private var masterDetailReadyView: some View {
        let palette = SettingsPalette(colorScheme)
        return HStack(spacing: 0) {
            categoryMasterColumn
                .frame(width: 222)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(width: 0.5)

            itemsDetailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var categoryMasterColumn: some View {
        let palette = SettingsPalette(colorScheme)
        let totalBytes = controller.molePreview?.estimatedTotalBytes ?? 0
        let allSelected = controller.cleanCategoryFilter == nil

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                controller.cleanCategoryFilter = nil
            } label: {
                HoverReader { hovering in
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(allSelected ? Color.white : Color.mint)
                            .frame(width: 16)
                        Text(L("全部分类"))
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer(minLength: 4)
                        Text(CleanerByteFormatter.format(totalBytes))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(allSelected ? Color.white.opacity(0.9) : Color.secondary)
                    }
                    .foregroundStyle(allSelected ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(allSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.05 : 0))
                    )
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 6)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(controller.sections) { section in
                        categoryMasterRow(section)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            if let preview = controller.molePreview, preview.skippedSystemCount > 0 {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                        Text(L("跳过 %ld 项系统缓存", preview.skippedSystemCount))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }

                    Button {
                        controller.requestPrivilegedSystemClean(configStore: configStore)
                    } label: {
                        HStack(spacing: 5) {
                            if controller.cleanSystemRunning {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L("正在清理系统缓存…"))
                            } else {
                                Text(L("授权清理系统缓存"))
                            }
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.cleanSystemRunning)
                }
                .padding(12)
            }
        }
    }

    private func categoryMasterRow(_ section: MolePreviewSection) -> some View {
        let isFocused = controller.cleanCategoryFilter == section.title
        let selectable = section.selectableItems.count
        let selectedInSection = controller.selectedCount(in: section)
        let checkSymbol: String = {
            if selectable == 0 { return "circle" }
            if selectedInSection >= selectable { return "checkmark.circle.fill" }
            if selectedInSection > 0 { return "minus.circle.fill" }
            return "circle"
        }()

        return HoverReader { hovering in
            HStack(spacing: 7) {
                Button {
                    controller.toggleSectionSelection(section)
                } label: {
                    Image(systemName: checkSymbol)
                        .font(.system(size: 13.5))
                        .foregroundStyle(isFocused
                            ? Color.white
                            : (selectedInSection > 0 ? Color.accentColor : Color.secondary))
                }
                .buttonStyle(.plain)
                .disabled(selectable == 0 || controller.isCleanBusy)

                Button {
                    controller.cleanCategoryFilter = section.title
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isFocused ? Color.white : recommendationTint(section.recommendation))
                            .frame(width: 14)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(section.displayTitle)
                                .font(.system(size: 12, weight: isFocused ? .semibold : .medium))
                                .lineLimit(1)
                            Text(section.recommendation.badgeTitle)
                                .font(.system(size: 9.5))
                                .foregroundStyle(isFocused ? Color.white.opacity(0.8) : Color.secondary)
                        }

                        Spacer(minLength: 4)

                        Text(CleanerByteFormatter.format(section.totalBytes))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(isFocused ? Color.white.opacity(0.9) : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(isFocused ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isFocused ? Color.accentColor : Color.primary.opacity(hovering ? 0.05 : 0))
            )
        }
    }

    private var itemsDetailColumn: some View {
        let groups = controller.cachedFilteredGroups
        let coveredIDs = controller.selectedCoveredIDs
        let activeSection = controller.cleanCategoryFilter.flatMap { title in
            controller.sections.first { $0.title == title }
        }

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(activeSection?.displayTitle ?? L("全部可清理项目"))
                            .font(.headline)
                        Text(activeSection?.subtitle ?? L("按分组聚合零散缓存，支持勾选与加入白名单。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        controller.startMoleDryRun()
                    } label: {
                        Label(L("重新扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isCleanBusy)
                }

                HStack(spacing: 8) {
                    CleanerSearchBar(text: $controller.cleanSearchText, placeholder: L("搜索缓存名称或路径…"))
                        .frame(maxWidth: 250)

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
                    .nativeButtonHover()
                    .controlSize(.small)

                    Button(L("取消当前")) {
                        controller.deselectAllInCurrentFilter()
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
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
                            .padding(.vertical, 32)
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 18)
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
                    .padding(.horizontal, 18)
                    .padding(.bottom, 20)
                }
            }
        }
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
            CleanerHoverRow(verticalPadding: 8) {
                Button {
                    controller.toggleGroupSelection(group)
                } label: {
                    Image(systemName: checkSymbol)
                        .font(.system(size: 15))
                        .foregroundStyle(selectedCount > 0 ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(selectableCount == 0 || controller.isCleanBusy)

                Button {
                    controller.toggleGroupExpanded(group.id)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)

                        VStack(alignment: .leading, spacing: 1.5) {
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
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } hoverActions: {
                if let rootPath = group.rootPath {
                    HStack(spacing: 2) {
                        Button {
                            controller.inspectPath(
                                title: group.title,
                                path: rootPath,
                                sizeText: CleanerByteFormatter.format(group.totalBytes),
                                categoryHint: group.subtitle,
                                contextSummary: L("系统垃圾扫描分组（包含 %ld 项）", group.items.count)
                            )
                        } label: {
                            Image(systemName: "questionmark.circle")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                        .help(L("查询用途与清理建议"))

                        Button {
                            controller.revealInFinder(rootPath)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(size: .row))
                        .help(L("在访达中显示"))

                        Button {
                            controller.addToWhitelist(rootPath)
                        } label: {
                            Image(systemName: "shield")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(color: .mint, size: .row))
                        .help(L("将整个分组加入白名单"))
                    }
                }
            } trailing: {
                Text(CleanerByteFormatter.format(group.totalBytes))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .contextMenu {
                Button(selectedCount == selectableCount ? L("取消勾选分组") : L("勾选分组")) {
                    controller.toggleGroupSelection(group)
                }
                if let rootPath = group.rootPath {
                    Button(L("查询用途与清理建议")) {
                        controller.inspectPath(
                            title: group.title,
                            path: rootPath,
                            sizeText: CleanerByteFormatter.format(group.totalBytes),
                            categoryHint: group.subtitle,
                            contextSummary: L("系统垃圾扫描分组（包含 %ld 项）", group.items.count)
                        )
                    }
                    Button(L("在访达中显示")) {
                        controller.revealInFinder(rootPath)
                    }
                    Button(L("将整个分组加入白名单")) {
                        controller.addToWhitelist(rootPath)
                    }
                }
            }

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

        return CleanerHoverRow(verticalPadding: indent ? 6 : 7.5) {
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
            .disabled(item.path == nil || controller.isCleanBusy)

            VStack(alignment: .leading, spacing: 1.5) {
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
        } hoverActions: {
            if let path = item.path {
                HStack(spacing: 2) {
                    Button {
                        controller.inspectPath(
                            title: item.title,
                            path: path,
                            sizeText: item.sizeText,
                            categoryHint: item.section,
                            contextSummary: L("系统垃圾扫描命中项目（所属分类：%@）", item.section)
                        )
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                    .help(L("查询用途与清理建议"))

                    Button {
                        controller.revealInFinder(path)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中显示"))

                    Button {
                        controller.addToWhitelist(path)
                    } label: {
                        Image(systemName: "shield")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .mint, size: .row))
                    .help(L("加入白名单"))
                }
            }
        } trailing: {
            Text(item.sizeText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            if item.path != nil {
                Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                    controller.toggleItem(item)
                }
            }
            if let path = item.path {
                Button(L("查询用途与清理建议")) {
                    controller.inspectPath(
                        title: item.title,
                        path: path,
                        sizeText: item.sizeText,
                        categoryHint: item.section,
                        contextSummary: L("系统垃圾扫描命中项目（所属分类：%@）", item.section)
                    )
                }
                Button(L("在访达中显示")) {
                    controller.revealInFinder(path)
                }
                Button(L("加入白名单")) {
                    controller.addToWhitelist(path)
                }
            }
        }
    }

    // MARK: - 底部操作栏

    private var shouldShowBottomBar: Bool {
        if controller.isCleanBusy { return false }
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

        return CleanerActionBar {
            HStack(spacing: 4) {
                ForEach(CleanerSelectionPreset.allCases) { preset in
                    let isActive = activePreset == preset
                    Button(preset.title) {
                        controller.applyPreset(preset)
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

            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isCleanBusy)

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
                .tint(mode == .permanent ? .orange : .mint)
                .nativeButtonHover()
                .disabled(controller.selectedCount == 0)
            }
        }
    }

    private func recommendationTint(_ level: CleanerRecommendationLevel) -> Color {
        switch level {
        case .recommended: .mint
        case .optional: .blue
        case .caution: .orange
        }
    }
}
