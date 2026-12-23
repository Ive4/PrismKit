// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerDevCacheView: View {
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
        switch controller.devCachePhase {
        case .idle:
            CleanerHeroStage(
                symbol: CleanerModule.devCache.symbol,
                tint: .cyan,
                title: L("语言缓存"),
                subtitle: L("极速扫描 Rust、Go、Node.js、Python、Swift、Java 等 13 类编程语言与工具链的可重建缓存，默认仅勾选安全可再生项。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "gearshape.2.fill", text: "Rust / Go"),
                    CleanerHeroHighlight(symbol: "cube.box.fill", text: "Node.js / Python"),
                    CleanerHeroHighlight(symbol: "hammer.fill", text: "Swift / Java / C++"),
                ],
                primaryTitle: L("扫描语言缓存"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanDevCaches() }
            ) {
                Text(L("绝不涉及编译器工具链、可执行二进制与个人源码项目。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        case .scanning:
            CleanerScanningStage(
                symbol: CleanerModule.devCache.symbol,
                tint: .cyan,
                title: L("正在扫描编程语言缓存…"),
                detail: controller.devCacheProgressDetail,
                subtitle: L("仅统计磁盘占用，不修改任何文件"),
                discoveredBytes: controller.devCacheDiscoveredBytes,
                onStop: { controller.cancel(slot: .devCache) }
            )
        case .cleaning(let target, let completed, let total, let freed):
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在高速删除语言缓存…"),
                tint: .cyan,
                target: target,
                completed: completed,
                total: total,
                freedBytes: freed,
                onCancel: { controller.cancel(slot: .devCache) }
            )
        case .completed(let report):
            CleanerCompletionStage(
                report: report,
                tint: .cyan,
                primaryTitle: controller.devCacheItems.isEmpty ? L("完成") : L("返回列表"),
                primaryAction: { controller.returnToDevCacheList() },
                secondaryTitle: L("重新扫描"),
                secondaryAction: { controller.scanDevCaches() }
            )
        case .ready:
            if controller.devCacheItems.isEmpty {
                CleanerHeroStage(
                    symbol: "checkmark.circle.fill",
                    tint: .green,
                    title: L("未发现编程语言缓存"),
                    subtitle: L("常见开发工具链与语言缓存均为空或已在白名单中。"),
                    primaryTitle: L("重新扫描"),
                    primarySymbol: "arrow.clockwise",
                    primaryAction: { controller.scanDevCaches() }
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
            ecosystemMasterColumn
                .frame(width: 222)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(width: 0.5)

            itemsDetailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var ecosystemMasterColumn: some View {
        let palette = SettingsPalette(colorScheme)
        let summaries = controller.devCacheEcosystemSummaries
        let allFocused = controller.devCacheEcosystemFilter == nil

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                controller.devCacheEcosystemFilter = nil
            } label: {
                HoverReader { hovering in
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(allFocused ? Color.white : Color.cyan)
                            .frame(width: 16)
                        Text(L("全部语言"))
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer(minLength: 4)
                        Text(CleanerByteFormatter.format(controller.devCacheTotalBytes))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(allFocused ? Color.white.opacity(0.9) : Color.secondary)
                    }
                    .foregroundStyle(allFocused ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(allFocused ? Color.accentColor : Color.primary.opacity(hovering ? 0.05 : 0))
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
                    ForEach(summaries) { summary in
                        ecosystemMasterRow(summary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.mint)
                        .padding(.top, 1)
                    Text(L("仅扫描可重建缓存，不删除工具链与源码"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    controller.selectSidebar(.module(.purge))
                } label: {
                    HStack(spacing: 4) {
                        Text(controller.purgeTotalBytes > 0
                            ? L("项目 target / .build：%@", CleanerByteFormatter.format(controller.purgeTotalBytes))
                            : L("项目内 target / .build？查看构建产物"))
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                }
                .buttonStyle(.hoverLink)
            }
            .padding(12)
        }
    }

    private func ecosystemMasterRow(_ summary: DevCacheEcosystemSummary) -> some View {
        let isFocused = controller.devCacheEcosystemFilter == summary.ecosystem
        let totalCount = summary.items.count
        let selectedCount = controller.selectedDevCacheCount(in: summary)
        let checkSymbol: String = {
            if totalCount == 0 { return "circle" }
            if selectedCount >= totalCount { return "checkmark.circle.fill" }
            if selectedCount > 0 { return "minus.circle.fill" }
            return "circle"
        }()

        return HoverReader { hovering in
            HStack(spacing: 7) {
                Button {
                    controller.toggleDevCacheEcosystem(summary)
                } label: {
                    Image(systemName: checkSymbol)
                        .font(.system(size: 13.5))
                        .foregroundStyle(isFocused
                            ? Color.white
                            : (selectedCount > 0 ? Color.accentColor : Color.secondary))
                }
                .buttonStyle(.plain)
                .disabled(controller.isDevCacheBusy)

                Button {
                    controller.devCacheEcosystemFilter = summary.ecosystem
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: summary.ecosystem.symbol)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isFocused ? Color.white : summary.ecosystem.tint)
                            .frame(width: 15)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(summary.ecosystem.title)
                                .font(.system(size: 12, weight: isFocused ? .semibold : .medium))
                                .lineLimit(1)
                            Text(L("%ld 项", totalCount))
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(isFocused ? Color.white.opacity(0.8) : Color.secondary)
                        }

                        Spacer(minLength: 4)

                        Text(CleanerByteFormatter.format(summary.totalBytes))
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
        let items = controller.filteredDevCacheItems
        let activeEcosystem = controller.devCacheEcosystemFilter

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(activeEcosystem?.title ?? L("全部语言缓存"))
                            .font(.headline)
                        Text(activeEcosystem?.subtitle ?? L("仅清理可重建的下载与编译缓存；依赖仓库默认为按需勾选。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        controller.scanDevCaches()
                    } label: {
                        Label(L("重新扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isDevCacheBusy)
                }

                HStack(spacing: 8) {
                    CleanerSearchBar(text: $controller.devCacheSearchText, placeholder: L("搜索语言、缓存名称或路径…"))
                        .frame(maxWidth: 260)

                    Toggle(L("仅看已选"), isOn: $controller.devCacheOnlySelected)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))

                    Spacer()

                    Button(L("全选当前")) {
                        controller.selectAllDevCachesInCurrentFilter()
                    }
                    .nativeButtonHover()
                    .controlSize(.small)

                    Button(L("取消当前")) {
                        controller.deselectAllDevCachesInCurrentFilter()
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ScrollView(.vertical) {
                if items.isEmpty {
                    SettingsCard {
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                                Text(L("没有匹配的语言缓存"))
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
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { SettingsCardDivider() }
                                devCacheRow(item)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private func devCacheRow(_ item: DevCacheItem) -> some View {
        let isSelected = controller.selectedDevCacheIDs.contains(item.id)
        let recTint: Color = item.recommendation == .recommended ? .mint : .blue

        return CleanerHoverRow(verticalPadding: 8) {
            Button {
                controller.toggleDevCacheItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isDevCacheBusy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.recommendation.badgeTitle, tint: recTint)
                    if controller.devCacheEcosystemFilter == nil {
                        SettingsStatusPill(text: item.ecosystem.title, tint: item.ecosystem.tint)
                    }
                }
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
                        categoryHint: item.ecosystem.title,
                        contextSummary: item.subtitle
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
                controller.toggleDevCacheItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.title,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: item.ecosystem.title,
                    contextSummary: item.subtitle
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

    // MARK: - 底部操作栏

    private var shouldShowBottomBar: Bool {
        if controller.isDevCacheBusy { return false }
        if case .ready = controller.devCachePhase {
            return !controller.devCacheItems.isEmpty
        }
        return false
    }

    private var bottomActionBar: some View {
        let palette = SettingsPalette(colorScheme)
        let activePreset = controller.devCacheActivePreset
        let mode = configStore.config.cleaner.deletionMode
        let selectedCount = controller.selectedDevCacheItems.count
        let bytesText = CleanerByteFormatter.format(controller.selectedDevCacheBytes)

        return CleanerActionBar {
            HStack(spacing: 4) {
                ForEach(CleanerSelectionPreset.allCases) { preset in
                    let isActive = activePreset == preset
                    Button(preset.title) {
                        controller.applyDevCachePreset(preset)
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

            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isDevCacheBusy)

            Text(selectedCount > 0
                ? L("已选 %ld 项 · %@", selectedCount, bytesText)
                : L("未选择任何项目"))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingDevCacheConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selectedCount, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanDevCaches(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selectedCount > 0
                    ? CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)
                    : L("清理已选")) {
                    controller.requestCleanDevCaches(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .orange : .cyan)
                .nativeButtonHover()
                .disabled(selectedCount == 0)
            }
        }
    }
}
