// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerSmartScanView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch controller.smartScanPhase {
        case .idle:
            idleView
        case .scanning:
            scanningView
        case .ready:
            readyView
        case .cleaning(let target, let completed, let total, let freed):
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在高速清理已选项目…"),
                tint: .mint,
                target: target,
                completed: completed,
                total: total,
                freedBytes: freed,
                onCancel: { controller.cancelSmartScan() }
            )
        case .completed(let report):
            CleanerCompletionStage(
                report: report,
                tint: .mint,
                primaryTitle: L("返回总览"),
                primaryAction: { controller.returnToSmartOverview() },
                secondaryTitle: L("重新扫描"),
                secondaryAction: { controller.startSmartScan() }
            )
        }
    }

    // MARK: - 引导页

    private var idleView: some View {
        CleanerHeroStage(
            symbol: "sparkles",
            tint: .mint,
            title: L("智能扫描"),
            subtitle: L("一次扫描系统垃圾、语言缓存、旧安装包与维护项，安全释放 Mac 存储空间。"),
            highlights: [
                CleanerHeroHighlight(symbol: "bubbles.and.sparkles.fill", text: L("系统垃圾")),
                CleanerHeroHighlight(symbol: CleanerModule.devCache.symbol, text: L("语言缓存")),
                CleanerHeroHighlight(symbol: "shippingbox.fill", text: L("旧安装包")),
                CleanerHeroHighlight(symbol: "wand.and.stars", text: L("系统维护")),
            ],
            primaryTitle: L("开始扫描"),
            primarySymbol: "play.fill",
            primaryAction: { controller.startSmartScan() }
        ) {
            if let disk = controller.diskSummary {
                HStack(spacing: 8) {
                    Text(L("%@ 可用 %@", disk.volumeName, CleanerByteFormatter.format(disk.availableBytes)))
                    Text("·")
                    Text(CleanerFormatters.lastCleanedSummary(config: configStore.config.cleaner))
                }
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - 扫描态

    private var scanningView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 18)

            CleanerScanningStage(
                symbol: "sparkles",
                tint: .mint,
                title: L("正在全面扫描你的 Mac…"),
                detail: controller.scanProgressDetail,
                subtitle: L("仅分析体积与状态，不会修改任何文件"),
                discoveredBytes: controller.scanDiscoveredBytes + controller.devCacheDiscoveredBytes + controller.selectedInstallerBytes,
                onStop: { controller.cancelSmartScan() }
            )
            .frame(maxHeight: 260)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ],
                spacing: 12
            ) {
                scanStepCard(
                    title: L("系统垃圾"),
                    symbol: CleanerModule.clean.symbol,
                    tint: .mint,
                    state: controller.smartCleanState,
                    detail: controller.smartCleanState == .done
                        ? CleanerByteFormatter.format(controller.molePreview?.estimatedTotalBytes ?? 0)
                        : L("检查系统、应用与浏览器缓存")
                )
                scanStepCard(
                    title: CleanerModule.devCache.title,
                    symbol: CleanerModule.devCache.symbol,
                    tint: .cyan,
                    state: controller.smartDevCacheState,
                    detail: controller.smartDevCacheState == .done
                        ? CleanerByteFormatter.format(controller.devCacheTotalBytes)
                        : (controller.devCacheProgressDetail.isEmpty
                            ? L("检索 Rust、Go、Node、Python 等缓存")
                            : controller.devCacheProgressDetail)
                )
                scanStepCard(
                    title: L("旧安装包"),
                    symbol: CleanerModule.installer.symbol,
                    tint: .orange,
                    state: controller.smartInstallerState,
                    detail: controller.smartInstallerState == .done
                        ? L("%ld 个（%@）", controller.installerItems.count, CleanerByteFormatter.format(controller.selectedInstallerBytes))
                        : L("检索残留安装包")
                )
                scanStepCard(
                    title: L("系统维护"),
                    symbol: CleanerModule.optimize.symbol,
                    tint: .teal,
                    state: controller.smartOptimizeState,
                    detail: controller.smartOptimizeState == .done
                        ? optimizeScanDoneDetail
                        : L("检查 Siri 占用、系统缓存与后台启动项")
                )
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 24)

            Spacer(minLength: 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scanStepCard(
        title: String,
        symbol: String,
        tint: Color,
        state: CleanerSubScanState,
        detail: String
    ) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    IconBadge(symbol: symbol, tint: tint, size: 26)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    switch state {
                    case .idle:
                        Image(systemName: "clock")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    case .scanning:
                        ProgressView()
                            .controlSize(.small)
                    case .done:
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.green)
                    case .failed:
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.orange)
                    }
                }
                Text(detail)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 扫描结果 Bento 总览

    private var readyView: some View {
        let palette = SettingsPalette(colorScheme)
        let bytesText = CleanerByteFormatter.format(controller.smartCleanTotalBytes)

        return VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Color.mint.opacity(palette.isDark ? 0.25 : 0.14))
                                .frame(width: 54, height: 54)
                                .blur(radius: 10)
                            IconBadge(symbol: "sparkles", tint: .mint, size: 42)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(controller.smartCleanTotalBytes > 0
                                ? L("可安全释放 %@", bytesText)
                                : L("你的 Mac 状态良好"))
                                .font(.title2.weight(.semibold).monospacedDigit())
                            Text(L("共发现 %@ 可清理内容 · 默认仅勾选安全重建项", CleanerByteFormatter.format(controller.smartTotalDiscoverableBytes)))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            controller.startSmartScan()
                        } label: {
                            Label(L("重新扫描"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                        ],
                        spacing: 12
                    ) {
                        bentoCleanCard
                        bentoDevCacheCard
                        bentoInstallerCard
                        bentoOptimizeCard
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("更多专项工具"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                            spacing: 10
                        ) {
                            quickModuleChip(.chat)
                            quickModuleChip(.largeFiles)
                            quickModuleChip(.purge)
                            quickModuleChip(.uninstall)
                            quickModuleChip(.analyze)
                            if CleanerPlatform.isAppleSilicon {
                                quickModuleChip(.slim)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }

            if controller.smartTotalDiscoverableBytes > 0 || controller.smartTotalSelectedCount > 0 {
                bottomActionBar
            }
        }
    }

    private var bentoCleanCard: some View {
        let count = controller.selectedCount
        let bytes = controller.selectedNonDuplicateBytes
        let canToggle = count > 0

        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    IconBadge(symbol: CleanerModule.clean.symbol, tint: .mint, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(CleanerModule.clean.title)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("推荐 %ld 项", count))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $controller.smartIncludeClean)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(!canToggle)
                }

                Text(CleanerByteFormatter.format(bytes))
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(canToggle ? .primary : .secondary)

                Text(L("系统、应用与浏览器缓存，删除后自动按需重建。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button {
                    controller.selectSidebar(.module(.clean))
                } label: {
                    HStack(spacing: 4) {
                        Text(L("查看详情"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.hoverLink)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        }
    }

    private var bentoDevCacheCard: some View {
        let count = controller.selectedDevCacheItems.count
        let bytes = controller.selectedDevCacheBytes
        let canToggle = count > 0
        let topEcosystems = controller.devCacheEcosystemSummaries
            .prefix(3)
            .map(\.ecosystem.title)
            .joined(separator: L("、"))

        return SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    IconBadge(symbol: CleanerModule.devCache.symbol, tint: .cyan, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(CleanerModule.devCache.title)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("已选 %ld 项", count))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $controller.smartIncludeDevCaches)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(!canToggle)
                }

                Text(CleanerByteFormatter.format(bytes))
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(canToggle ? .primary : .secondary)

                Text(topEcosystems.isEmpty
                    ? L("常见编程语言与开发工具链的可重建缓存。")
                    : L("涵盖 %@ 等语言与工具链可重建缓存。", topEcosystems))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button {
                    controller.selectSidebar(.module(.devCache))
                } label: {
                    HStack(spacing: 4) {
                        Text(L("查看详情"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.hoverLink)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        }
    }

    private var bentoInstallerCard: some View {
        let count = controller.selectedInstallers.count
        let bytes = controller.selectedInstallerBytes
        let canToggle = count > 0

        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    IconBadge(symbol: CleanerModule.installer.symbol, tint: .orange, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(CleanerModule.installer.title)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("已选 %ld 个", count))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $controller.smartIncludeInstallers)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(!canToggle)
                }

                Text(CleanerByteFormatter.format(bytes))
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(canToggle ? .primary : .secondary)

                Text(L("下载与桌面残留的 .dmg、.pkg 与映像安装包。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button {
                    controller.selectSidebar(.module(.installer))
                } label: {
                    HStack(spacing: 4) {
                        Text(L("查看详情"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.hoverLink)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        }
    }

    private var optimizeScanDoneDetail: String {
        if let snapshot = controller.systemMaintenanceSnapshot {
            if snapshot.reclaimableBytes > 0 {
                return L("可释 %@", CleanerByteFormatter.format(snapshot.reclaimableBytes))
            }
            if snapshot.orphanLaunchAgentCount > 0 {
                return L("%ld 个孤儿项", snapshot.orphanLaunchAgentCount)
            }
            return L("%ld 项可免密维护", snapshot.passwordlessAvailableCount)
        }
        return L("%ld 项可免密维护", MaintenanceTaskID.passwordlessTasks.count)
    }

    private var bentoOptimizeCard: some View {
        let snapshot = controller.systemMaintenanceSnapshot
        let orphanCount = snapshot?.orphanLaunchAgentCount ?? 0
        let reclaimable = snapshot?.reclaimableBytes ?? 0
        let siriRSS = snapshot?.siri.totalProcessRSSBytes ?? 0
        let freeCount = snapshot?.passwordlessAvailableCount ?? MaintenanceTaskID.passwordlessTasks.count

        let pillText: String = {
            if orphanCount > 0 { return L("%ld 个孤儿项", orphanCount) }
            if freeCount > 0 { return L("免密可用") }
            return L("状态良好")
        }()
        let pillTint: Color = orphanCount > 0 ? .orange : (freeCount > 0 ? .green : .teal)
        let pillTextColor: Color = orphanCount > 0
            ? MaintenanceContrastColor.warningText(colorScheme)
            : (freeCount > 0
                ? MaintenanceContrastColor.successText(colorScheme)
                : MaintenanceContrastColor.tealText(colorScheme))

        return SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    IconBadge(symbol: CleanerModule.optimize.symbol, tint: .teal, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(CleanerModule.optimize.title)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("%ld 项免密修复", freeCount))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(pillText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(pillTextColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(pillTint.opacity(colorScheme == .dark ? 0.20 : 0.12))
                        )
                }

                Text(reclaimable > 0
                    ? CleanerByteFormatter.format(reclaimable)
                    : (snapshot != nil ? L("就绪") : L("待体检")))
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(snapshot != nil ? .primary : .secondary)

                Text(L("纯原生体检（无需 Mole）：Siri 常驻 %@ · %ld 项免密修复 · %ld 个孤儿启动项。", CleanerByteFormatter.format(siriRSS), freeCount, orphanCount))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button {
                    controller.selectSidebar(.module(.optimize))
                } label: {
                    HStack(spacing: 4) {
                        Text(L("前往系统维护"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.hoverLink)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        }
    }

    private func quickModuleChip(_ module: CleanerModule) -> some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            controller.selectSidebar(.module(module))
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8) {
                    IconBadge(symbol: module.symbol, tint: module.tint, size: 22)
                    Text(module.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 2)
                    if module == .chat && controller.chatTotalBytes > 0 {
                        Text(CleanerByteFormatter.format(controller.chatTotalBytes))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(PrismContrastColor.success(colorScheme))
                    } else if module == .largeFiles && controller.largeFilesTotalBytes > 0 {
                        Text(CleanerByteFormatter.format(controller.largeFilesTotalBytes))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(PrismContrastColor.purple(colorScheme))
                    } else if module == .purge && controller.purgeTotalBytes > 0 {
                        Text(CleanerByteFormatter.format(controller.purgeTotalBytes))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(PrismContrastColor.accentBlue(colorScheme))
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(shape.fill(hovering ? palette.subSurfaceFill : palette.cardFill))
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [palette.cardBorderTop, palette.cardBorderBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    private var bottomActionBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let bytesText = CleanerByteFormatter.format(controller.smartCleanTotalBytes)
        let totalCount = controller.smartTotalSelectedCount

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isSmartScanBusy)

            Text(totalCount > 0
                ? L("已选 %ld 项 · %@", totalCount, bytesText)
                : L("未选择任何项目"))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingSmartCleanConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: totalCount, bytesText: bytesText), role: .destructive) {
                    controller.confirmSmartClean(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(totalCount > 0
                    ? L("一键清理（%@）", bytesText)
                    : L("一键清理")) {
                    controller.requestSmartClean(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.mint)
                .nativeButtonHover()
                .disabled(totalCount == 0)
            }
        }
    }
}
