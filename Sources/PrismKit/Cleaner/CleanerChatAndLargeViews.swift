// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import SwiftUI

// MARK: - 聊天清理（chat）

struct CleanerChatView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch controller.chatPhase {
        case .idle:
            chatHeroStage
        case .scanning:
            CleanerScanningStage(
                symbol: CleanerModule.chat.symbol,
                tint: .green,
                title: L("正在扫描聊天软件缓存…"),
                detail: controller.chatProgressDetail,
                subtitle: L("仅扫描缓存、临时文件与媒体附件副本，绝不碰触聊天记录数据库与登录密钥"),
                discoveredBytes: controller.chatDiscoveredBytes,
                onStop: { controller.cancel(slot: .chat) }
            )
        case .cleaning(let target, let completed, let total, let freed):
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在高速清理聊天缓存…"),
                tint: .green,
                target: target,
                completed: completed,
                total: max(1, total),
                freedBytes: freed,
                onCancel: { controller.cancel(slot: .chat) }
            )
        case .completed(let report):
            CleanerCompletionStage(
                report: report,
                tint: .green,
                primaryTitle: controller.chatItems.isEmpty ? L("完成") : L("返回列表"),
                primaryAction: { controller.returnToChatList() },
                secondaryTitle: L("重新扫描"),
                secondaryAction: { controller.scanChatCaches(switchSidebar: false) }
            )
        case .ready:
            if controller.chatItems.isEmpty && controller.chatRestrictedApps.isEmpty {
                chatHeroStage
            } else {
                workspaceView
            }
        }
    }

    private var chatHeroStage: some View {
        CleanerHeroStage(
            symbol: CleanerModule.chat.symbol,
            tint: .green,
            title: L("聊天清理"),
            subtitle: L("专清微信、企业微信、QQ、钉钉、飞书等通讯软件的缓存与媒体副本，聊天记录与账号凭证严格保留。"),
            highlights: [
                CleanerHeroHighlight(symbol: "message.fill", text: L("微信 / 企微 / QQ")),
                CleanerHeroHighlight(symbol: "paperplane.fill", text: L("钉钉 / 飞书")),
                CleanerHeroHighlight(symbol: "lock.shield.fill", text: L("数据库绝不触碰")),
            ],
            primaryTitle: L("扫描聊天软件"),
            primarySymbol: "sparkle.magnifyingglass",
            primaryAction: { controller.scanChatCaches(switchSidebar: false) }
        )
    }

    private var workspaceView: some View {
        let palette = SettingsPalette(colorScheme)
        let summaries = controller.chatAppSummaries
        let filteredItems = controller.filteredChatItems

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CleanerModuleHeader(module: .chat, tint: .green)

                    Button {
                        controller.scanChatCaches(switchSidebar: false)
                    } label: {
                        Label(L("重新扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isChatBusy)
                }

                if !controller.chatRestrictedApps.isEmpty {
                    restrictedPermissionBanner
                }

                if !controller.chatItems.isEmpty {
                    HStack(spacing: 8) {
                        CleanerSearchBar(text: $controller.chatSearchText, placeholder: L("搜索软件名、分类或路径…"))
                            .frame(maxWidth: 320)

                        Toggle(L("仅看已选"), isOn: $controller.chatOnlySelected)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))

                        Spacer()

                        Button(L("推荐选项")) { controller.applyChatPreset(.recommended) }
                            .nativeButtonHover()
                            .controlSize(.small)
                        Button(L("全选当前")) { controller.selectAllChatInCurrentFilter() }
                            .nativeButtonHover()
                            .controlSize(.small)
                        Button(L("取消当前")) { controller.deselectAllChatInCurrentFilter() }
                            .nativeButtonHover()
                            .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if controller.chatItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "lock.shield")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text(L("暂未发现可读取的聊天软件缓存"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(L("请先授予「完全磁盘访问权限」后点击「重新扫描」，即可完整分析沙盒容器内的微信、企微、QQ 等缓存。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    chatSidebarColumn(summaries: summaries, palette: palette)
                        .frame(width: 236)

                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)

                    chatDetailColumn(items: filteredItems, palette: palette)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomBar
            }
        }
    }

    private var restrictedPermissionBanner: some View {
        let appNames = controller.chatRestrictedApps.map(\.title).joined(separator: "、")
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.lock.fill")
                .font(.system(size: 14))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(L("部分聊天软件容器受 macOS 隐私保护（%@）", appNames))
                    .font(.system(size: 12, weight: .semibold))
                Text(L("授权「完全磁盘访问权限」后即可扫描其沙盒内的缓存、图片与附件（仍不碰聊天数据库）。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button(L("授予完全磁盘访问权限")) {
                Permissions.openFullDiskAccessSettings()
            }
            .nativeButtonHover()
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        )
    }

    private func chatSidebarColumn(summaries: [ChatAppSummary], palette: SettingsPalette) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 3) {
                let allActive = controller.chatAppFilter == nil
                Button {
                    controller.chatAppFilter = nil
                } label: {
                    HStack(spacing: 9) {
                        IconBadge(symbol: "square.grid.2x2.fill", tint: .green, size: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("全部聊天软件"))
                                .font(.system(size: 12.5, weight: allActive ? .semibold : .medium))
                            Text(L("%ld 项可清理", controller.chatItems.count))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(CleanerByteFormatter.format(controller.chatTotalBytes))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(allActive ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                ForEach(summaries) { summary in
                    chatSummarySidebarRow(summary)
                }
            }
            .padding(10)
        }
        .background(palette.subSurfaceFill.opacity(0.35))
    }

    private func chatSummarySidebarRow(_ summary: ChatAppSummary) -> some View {
        let isFocused = controller.chatAppFilter == summary.app
        let selectedCount = controller.selectedChatCount(in: summary)
        let totalCount = summary.items.count
        let checkSymbol: String = {
            if totalCount > 0 && selectedCount == totalCount { return "checkmark.circle.fill" }
            if selectedCount > 0 { return "minus.circle.fill" }
            return "circle"
        }()

        return HStack(spacing: 8) {
            Button {
                controller.toggleChatApp(summary)
            } label: {
                Image(systemName: checkSymbol)
                    .font(.system(size: 14))
                    .foregroundStyle(selectedCount > 0 ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(totalCount == 0 || controller.isChatBusy)

            Button {
                controller.chatAppFilter = isFocused ? nil : summary.app
            } label: {
                HStack(spacing: 8) {
                    IconBadge(symbol: summary.app.symbol, tint: summary.app.tint, size: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(summary.app.title)
                                .font(.system(size: 12.5, weight: isFocused ? .semibold : .medium))
                                .lineLimit(1)
                            if controller.isChatAppRunning(summary.app) {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                    .help(L("应用运行中"))
                            }
                        }

                        if summary.isPermissionRestricted && summary.items.isEmpty {
                            Text(L("需完全磁盘权限"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        } else {
                            Text(CleanerByteFormatter.format(summary.totalBytes))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if summary.isPermissionRestricted {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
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

    private func chatDetailColumn(items: [ChatCacheItem], palette: SettingsPalette) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                if let app = controller.chatAppFilter {
                    chatAppContextHeader(app, palette: palette)
                }

                if items.isEmpty {
                    SettingsBanner(
                        tone: .success,
                        symbol: "checkmark.circle.fill",
                        title: L("当前筛选无匹配项目"),
                        detail: L("可切换左侧软件或清空搜索词，重新扫描以检查最新缓存。")
                    )
                } else {
                    SettingsCard {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { SettingsCardDivider() }
                                chatItemRow(item)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
    }

    private func chatAppContextHeader(_ app: ChatAppKind, palette: SettingsPalette) -> some View {
        let running = controller.isChatAppRunning(app)
        return HStack(spacing: 10) {
            IconBadge(symbol: app.symbol, tint: app.tint, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.title)
                        .font(.system(size: 13.5, weight: .semibold))
                    if running {
                        SettingsStatusPill(text: L("运行中"), tint: .orange)
                    }
                    SettingsStatusPill(text: L("数据库已保护"), tint: .mint)
                }
                Text(app.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if running {
                Button(L("退出应用")) {
                    controller.quitChatApp(app)
                }
                .nativeButtonHover()
                .controlSize(.small)
            }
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

    private func chatItemRow(_ item: ChatCacheItem) -> some View {
        let isSelected = controller.selectedChatItemIDs.contains(item.id)
        let catTint: Color = {
            switch item.category {
            case .cache: .green
            case .media: .blue
            case .files: .orange
            }
        }()

        return CleanerHoverRow(verticalPadding: 8) {
            Button {
                controller.toggleChatItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isChatBusy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.category.title, tint: catTint)
                    if item.recommendation == .recommended {
                        SettingsStatusPill(text: L("安全建议"), tint: .mint)
                    }
                    if controller.chatAppFilter == nil {
                        SettingsStatusPill(text: item.app.title, tint: item.app.tint)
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
                        categoryHint: "\(item.app.title) · \(item.category.title)",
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
                controller.toggleChatItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.title,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: "\(item.app.title) · \(item.category.title)",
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

    private var bottomBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedChatItems
        let bytesText = CleanerByteFormatter.format(controller.selectedChatBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isChatBusy)

            Text(selected.isEmpty
                ? L("未选择任何项目")
                : L("已选 %ld 项 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingChatConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanChat(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理已选") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanChat(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .orange : .green)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}

// MARK: - 大文件扫描（largeFiles）

struct CleanerLargeFilesView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch controller.largeFilesPhase {
        case .idle:
            largeFilesHeroStage
        case .scanning:
            CleanerScanningStage(
                symbol: CleanerModule.largeFiles.symbol,
                tint: .pink,
                title: L("正在扫描大文件…"),
                detail: controller.largeFileProgressDetail,
                subtitle: L("高速并发遍历主目录大体积文件，已跳过系统目录与开发构建依赖"),
                discoveredBytes: controller.largeFileDiscoveredBytes,
                onStop: { controller.cancel(slot: .largeFiles) }
            )
        case .cleaning(let target, let completed, let total, let freed):
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在永久删除所选大文件…"),
                tint: .pink,
                target: target,
                completed: completed,
                total: max(1, total),
                freedBytes: freed,
                onCancel: { controller.cancel(slot: .largeFiles) }
            )
        case .completed(let report):
            CleanerCompletionStage(
                report: report,
                tint: .pink,
                primaryTitle: controller.largeFileItems.isEmpty ? L("完成") : L("返回列表"),
                primaryAction: { controller.returnToLargeFilesList() },
                secondaryTitle: L("重新扫描"),
                secondaryAction: { controller.scanLargeFiles(switchSidebar: false) }
            )
        case .ready:
            if controller.largeFileItems.isEmpty {
                largeFilesHeroStage
            } else {
                listView
            }
        }
    }

    private var largeFilesHeroStage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                thresholdPicker
                Spacer()
            }
            .padding(.top, 18)

            CleanerHeroStage(
                symbol: CleanerModule.largeFiles.symbol,
                tint: .pink,
                title: L("大文件"),
                subtitle: L("并发定位下载、桌面、文稿与影片目录中的超大陈旧文件（默认不勾选，确认后再清理）。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "film.fill", text: L("视频 / 镜像安装包")),
                    CleanerHeroHighlight(symbol: "clock.arrow.circlepath", text: L("支持按最久未动排序")),
                    CleanerHeroHighlight(symbol: "questionmark.circle", text: L("随时查询文件用途")),
                ],
                primaryTitle: L("扫描大文件"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanLargeFiles(switchSidebar: false) }
            )
        }
    }

    private var thresholdPicker: some View {
        let palette = SettingsPalette(colorScheme)
        return HStack(spacing: 4) {
            Text(L("阈值"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.trailing, 2)
            ForEach(LargeFileSizeThreshold.allCases) { threshold in
                let isSelected = controller.largeFileThreshold == threshold
                Button(threshold.title) {
                    controller.setLargeFileThreshold(threshold)
                }
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(isSelected ? Color.pink : palette.subSurfaceFill)
                )
                .buttonStyle(.plain)
            }
        }
    }

    private var listView: some View {
        let palette = SettingsPalette(colorScheme)
        let filtered = controller.filteredLargeFileItems

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CleanerModuleHeader(module: .largeFiles, tint: .pink)

                    thresholdPicker

                    Button {
                        controller.scanLargeFiles(switchSidebar: false)
                    } label: {
                        Label(L("重新扫描"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isLargeFilesBusy)
                }

                categoryBar

                HStack(spacing: 8) {
                    CleanerSearchBar(text: $controller.largeFileSearchText, placeholder: L("搜索文件名或路径…"))
                        .frame(maxWidth: 300)

                    Picker("", selection: $controller.largeFileSortOrder) {
                        ForEach(LargeFileSortOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 150)

                    Toggle(L("仅看已选"), isOn: $controller.largeFileOnlySelected)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))

                    Spacer()

                    Button(L("全选当前")) { controller.selectAllLargeFiles() }
                        .nativeButtonHover()
                        .controlSize(.small)
                    Button(L("取消当前")) { controller.deselectAllLargeFiles() }
                        .nativeButtonHover()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if filtered.isEmpty {
                ScrollView(.vertical) {
                    SettingsBanner(
                        tone: .success,
                        symbol: "checkmark.circle.fill",
                        title: L("没有匹配的大文件"),
                        detail: L("可切换分类标签、调小体积阈值或清空搜索词。")
                    )
                    .padding(.horizontal, 22)
                    .padding(.top, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    SettingsCard {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { SettingsCardDivider() }
                                largeFileRow(item)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            bottomBar
        }
    }

    private var categoryBar: some View {
        let palette = SettingsPalette(colorScheme)
        let counts = controller.largeFileCategoryCounts

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(counts, id: \.category) { entry in
                    let isSelected = controller.largeFileCategoryFilter == entry.category
                    Button {
                        controller.largeFileCategoryFilter = entry.category
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: entry.category.symbol)
                                .font(.system(size: 10))
                                .foregroundStyle(isSelected ? Color.white : entry.category.tint)
                            Text("\(entry.category.title) (\(entry.count)) · \(CleanerByteFormatter.format(entry.bytes))")
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium).monospacedDigit())
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isSelected ? entry.category.tint : palette.subSurfaceFill)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func largeFileRow(_ item: LargeFileItem) -> some View {
        let isSelected = controller.selectedLargeFileIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleLargeFile(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isLargeFilesBusy)

            Image(nsImage: CleanerAppIconCache.shared.icon(forPath: item.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .cornerRadius(5)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.category.title, tint: item.category.tint)
                    if let days = item.ageDays {
                        Text(days == 0 ? L("今天") : L("%ld 天前", days))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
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
                        title: item.name,
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: item.category.title,
                        contextSummary: L("大文件扫描命中的独立文件（%@）", item.sizeText)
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
                .frame(minWidth: 68, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.toggleLargeFile(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.name,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: item.category.title,
                    contextSummary: L("大文件扫描命中的独立文件（%@）", item.sizeText)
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
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedLargeFiles
        let bytesText = CleanerByteFormatter.format(controller.selectedLargeFilesBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isLargeFilesBusy)

            Text(selected.isEmpty
                ? L("未选择任何大文件")
                : L("已选 %ld 个文件 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingLargeFilesConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanLargeFiles(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理已选") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanLargeFiles(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .orange : .pink)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}
