// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - 浅深色高对比色彩令牌（全量小号文字对比度 >= 4.5:1）

enum MaintenanceContrastColor {
    static func tealText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.369, green: 0.918, blue: 0.831)
            : Color(red: 0.000, green: 0.400, blue: 0.400)
    }

    static func actionBlueText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.400, green: 0.700, blue: 1.000)
            : Color(red: 0.000, green: 0.333, blue: 0.722)
    }

    static func successText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.361, green: 0.878, blue: 0.510)
            : Color(red: 0.078, green: 0.447, blue: 0.188)
    }

    static func warningText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 1.000, green: 0.722, blue: 0.302)
            : Color(red: 0.604, green: 0.271, blue: 0.000)
    }

    static func dangerText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 1.000, green: 0.455, blue: 0.420)
            : Color(red: 0.741, green: 0.114, blue: 0.078)
    }

    static func indigoText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.647, green: 0.651, blue: 1.000)
            : Color(red: 0.227, green: 0.204, blue: 0.722)
    }

    static func neutralText(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.820, green: 0.820, blue: 0.839)
            : Color(red: 0.290, green: 0.290, blue: 0.310)
    }
}

// MARK: - 分段与状态对象（全程禁用 @State 宏）

enum SystemMaintenanceTab: String, CaseIterable, Identifiable {
    case overview
    case siri
    case caches
    case assets
    case launchAgents

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: L("总览")
        case .siri: L("Siri 与模型")
        case .caches: L("缓存与修复")
        case .assets: L("系统大资产")
        case .launchAgents: L("后台启动项")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .siri: "waveform.circle.fill"
        case .caches: "wrench.and.screwdriver.fill"
        case .assets: "internaldrive.fill"
        case .launchAgents: "gearshape.2.fill"
        }
    }
}

enum LaunchAgentFilter: String, CaseIterable, Identifiable {
    case all
    case orphan
    case running
    case disabled

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .orphan: L("孤儿启动项")
        case .running: L("运行中")
        case .disabled: L("已停用")
        }
    }
}

@MainActor
final class SystemMaintenanceUIState: ObservableObject {
    @Published var selectedTab: SystemMaintenanceTab = .overview
    @Published var activePresetID: String?
    @Published var selectedCacheIDs: Set<String> = []
    @Published var includeAerialWallpaper = false
    @Published var includeSiriSilenceInBatch = false
    @Published var includeSiriUserCacheInBatch = false
    @Published var includeSiriProcessTrimInBatch = false
    @Published var selectedSystemModelIDs: Set<String> = []

    var currentPlan: SystemMaintenanceBatchPlan {
        SystemMaintenanceBatchPlan(
            selectedCacheIDs: Set(selectedCacheIDs.compactMap(MaintenanceTaskID.init(rawValue:))),
            includeAerialWallpaper: includeAerialWallpaper,
            includeSiriSilence: includeSiriSilenceInBatch,
            includeSiriUserCache: includeSiriUserCacheInBatch,
            includeSiriProcessTrim: includeSiriProcessTrimInBatch,
            selectedSystemModelIDs: selectedSystemModelIDs
        )
    }

    func applyPlan(_ plan: SystemMaintenanceBatchPlan, presetID: String?) {
        activePresetID = presetID
        selectedCacheIDs = Set(plan.selectedCacheIDs.map(\.rawValue))
        includeAerialWallpaper = plan.includeAerialWallpaper
        includeSiriSilenceInBatch = plan.includeSiriSilence
        includeSiriUserCacheInBatch = plan.includeSiriUserCache
        includeSiriProcessTrimInBatch = plan.includeSiriProcessTrim
        selectedSystemModelIDs = plan.selectedSystemModelIDs
    }

    func clearSelection() {
        applyPlan(.empty, presetID: nil)
    }

    func markCustomSelection() {
        activePresetID = nil
    }
}

@MainActor
final class SiriControlUIState: ObservableObject {
    @Published var showProcessList = false
    @Published var showRecoveryCommands = false
    @Published var copiedRecoveryCommands = false
    @Published var showModelDeleteConfirmSheet = false
}

@MainActor
final class LaunchAgentFilterUIState: ObservableObject {
    @Published var filter: LaunchAgentFilter = .all
    @Published var searchText = ""
    @Published var pendingTrashTargetID: String?
}

@MainActor
final class MaintenanceReportUIState: ObservableObject {
    @Published var isReportExpanded = false
    @Published var copiedReportSummary = false
}

// MARK: - 原生系统维护与 Siri 控制中心主视图

struct CleanerSystemMaintenanceView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController

    @StateObject private var uiState = SystemMaintenanceUIState()
    @StateObject private var siriState = SiriControlUIState()
    @StateObject private var agentState = LaunchAgentFilterUIState()
    @StateObject private var reportState = MaintenanceReportUIState()

    @Namespace private var tabNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let snapshot = controller.systemMaintenanceSnapshot {
                readyView(snapshot: snapshot)
            } else if controller.optimizeScanning {
                firstScanView
            } else {
                idleView
            }
        }
        .sheet(isPresented: $siriState.showModelDeleteConfirmSheet) {
            if let snapshot = controller.systemMaintenanceSnapshot {
                confirmModelDeleteSheet(snapshot: snapshot)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { agentState.pendingTrashTargetID != nil },
                set: { if !$0 { agentState.pendingTrashTargetID = nil } }
            )
        ) {
            if let targetID = agentState.pendingTrashTargetID,
               let item = controller.systemMaintenanceSnapshot?.launchAgents.first(where: { $0.id == targetID })
            {
                confirmTrashLaunchAgentSheet(item: item)
            }
        }
    }

    // MARK: - 空态与首次体检态

    private var idleView: some View {
        CleanerHeroStage(
            symbol: CleanerModule.optimize.symbol,
            tint: .teal,
            title: L("系统维护"),
            subtitle: L("纯原生 Swift 探测 Siri 状态、系统缓存、隐藏大资产与第三方启动项，无需安装 Mole。"),
            highlights: [
                CleanerHeroHighlight(symbol: "waveform.circle.fill", text: L("Siri 与模型控制")),
                CleanerHeroHighlight(symbol: "checkmark.shield.fill", text: L("免密缓存修复")),
                CleanerHeroHighlight(symbol: "internaldrive.fill", text: L("系统大资产审计")),
                CleanerHeroHighlight(symbol: "gearshape.2.fill", text: L("孤儿启动项管理")),
            ],
            primaryTitle: L("开始原生体检"),
            primarySymbol: "play.fill",
            primaryAction: { controller.scanOptimize(switchSidebar: false) }
        ) {
            Text(L("体检过程完全只读，通常在 1.5 秒内完成。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    private var firstScanView: some View {
        let steps = [
            L("SIP 与 Siri"),
            L("AssetsV2 模型"),
            L("快照与内存压力"),
            L("第三方启动项"),
        ]
        return VStack(spacing: 14) {
            CleanerScanningStage(
                symbol: CleanerModule.optimize.symbol,
                tint: .teal,
                title: L("正在执行原生系统体检…"),
                detail: controller.systemMaintenanceScanStep,
                subtitle: L("体检过程完全只读，通常在 1.5 秒内完成。"),
                onStop: { controller.cancel(slot: .optimize) }
            )
            .frame(maxHeight: 280)

            HStack(spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, label in
                    if idx > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    let isActive = controller.systemMaintenanceScanStep == label
                    Text(label)
                        .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? MaintenanceContrastColor.tealText(colorScheme) : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(isActive ? Color.teal.opacity(colorScheme == .dark ? 0.22 : 0.12) : Color.clear)
                        )
                }
            }
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 就绪态主工作台

    private func readyView(snapshot: SystemMaintenanceSnapshot) -> some View {
        VStack(spacing: 0) {
            headerSection(snapshot: snapshot)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    switch uiState.selectedTab {
                    case .overview:
                        overviewTabContent(snapshot: snapshot)
                    case .siri:
                        siriTabContent(snapshot: snapshot)
                    case .caches:
                        cachesTabContent(snapshot: snapshot)
                    case .assets:
                        assetsTabContent(snapshot: snapshot)
                    case .launchAgents:
                        launchAgentsTabContent(snapshot: snapshot)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }

            stickyActionBar(snapshot: snapshot)
        }
    }

    private func headerSection(snapshot: SystemMaintenanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                CleanerModuleHeader(module: .optimize, tint: .teal)

                if controller.optimizeScanning {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L("正在刷新体检…"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(relativeCheckedText(snapshot.scannedAt))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    controller.scanOptimize(switchSidebar: false)
                } label: {
                    Label(L("重新体检"), systemImage: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.small)
                .disabled(controller.optimizeScanning || controller.optimizeRunning)
            }

            // 3 大场景预设胶囊（仅修改勾选，绝不静默执行）
            HStack(spacing: 8) {
                Text(L("快速场景"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SystemMaintenancePreset.allCases) { preset in
                            presetPill(preset, snapshot: snapshot)
                        }
                    }
                }
            }

            // 5 分段标签（单行自适应，守卫 Liquid Glass）
            segmentedTabBar(snapshot: snapshot)
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private func presetPill(
        _ preset: SystemMaintenancePreset,
        snapshot: SystemMaintenanceSnapshot
    ) -> some View {
        let palette = SettingsPalette(colorScheme)
        let isActive = uiState.activePresetID == preset.rawValue
        let baseTint: Color = {
            switch preset {
            case .dailyNoPassword: .green
            case .networkAndLag: .blue
            case .siriSilenceAndTrim: .teal
            }
        }()
        let textColor: Color = {
            switch preset {
            case .dailyNoPassword: MaintenanceContrastColor.successText(colorScheme)
            case .networkAndLag: MaintenanceContrastColor.actionBlueText(colorScheme)
            case .siriSilenceAndTrim: MaintenanceContrastColor.tealText(colorScheme)
            }
        }()

        return Button {
            if isActive {
                uiState.clearSelection()
            } else {
                let plan = SystemMaintenanceBatchPlan.presetSelection(for: preset, snapshot: snapshot)
                uiState.applyPlan(plan, presetID: preset.rawValue)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: preset.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(preset.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? textColor : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isActive
                        ? baseTint.opacity(colorScheme == .dark ? 0.22 : 0.14)
                        : palette.subSurfaceFill)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? baseTint.opacity(0.6) : palette.segmentedTrackBorder,
                        lineWidth: isActive ? 1 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(controller.optimizeRunning)
        .accessibilityLabel(preset.title)
    }

    private func segmentedTabBar(snapshot: SystemMaintenanceSnapshot) -> some View {
        let palette = SettingsPalette(colorScheme)
        return ViewThatFits(in: .horizontal) {
            tabBarContent(snapshot: snapshot, palette: palette, compact: false)
            tabBarContent(snapshot: snapshot, palette: palette, compact: true)
        }
    }

    private func tabBarContent(
        snapshot: SystemMaintenanceSnapshot,
        palette: SettingsPalette,
        compact: Bool
    ) -> some View {
        SettingsGlassGroup(spacing: 4) {
            HStack(spacing: 3) {
                ForEach(SystemMaintenanceTab.allCases) { tab in
                    let selected = uiState.selectedTab == tab
                    let orphanCount = tab == .launchAgents ? snapshot.orphanLaunchAgentCount : 0
                    let dotColor = tabDotColor(tab, snapshot: snapshot)

                    Button {
                        if reduceMotion {
                            uiState.selectedTab = tab
                        } else {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                uiState.selectedTab = tab
                            }
                        }
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 4) {
                                if !compact {
                                    Image(systemName: tab.symbol)
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                Text(tab.title)
                                    .font(.system(size: compact ? 11.5 : 12, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                if !compact && orphanCount > 0 {
                                    Text("\(orphanCount)")
                                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(MaintenanceContrastColor.dangerText(colorScheme))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 0.5)
                                        .background(
                                            Capsule()
                                                .fill(Color.red.opacity(colorScheme == .dark ? 0.24 : 0.12))
                                        )
                                } else if let dotColor {
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .foregroundStyle(selected ? .primary : (hovering ? .primary : .secondary))
                            .padding(.horizontal, compact ? 8 : 10)
                            .padding(.vertical, 5.5)
                            .frame(maxWidth: .infinity)
                            .contentShape(Capsule())
                            .modifier(
                                SettingsGlassPillModifier(
                                    selected: selected,
                                    shape: Capsule(),
                                    tint: palette.segmentedPillTint,
                                    id: "maintenanceTabPill",
                                    namespace: tabNamespace
                                )
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                }
            }
        }
        .padding(3)
        .background(Capsule().fill(palette.segmentedTrackFill))
        .overlay(Capsule().strokeBorder(palette.segmentedTrackBorder, lineWidth: 0.5))
    }

    private func tabDotColor(_ tab: SystemMaintenanceTab, snapshot: SystemMaintenanceSnapshot) -> Color? {
        switch tab {
        case .overview:
            return nil
        case .siri:
            return (uiState.includeSiriSilenceInBatch || uiState.includeSiriUserCacheInBatch || uiState.includeSiriProcessTrimInBatch || !uiState.selectedSystemModelIDs.isEmpty)
                ? .blue : nil
        case .caches:
            return uiState.selectedCacheIDs.isEmpty ? nil : .blue
        case .assets:
            return uiState.includeAerialWallpaper ? .blue : nil
        case .launchAgents:
            return snapshot.orphanLaunchAgentCount > 0 ? .orange : nil
        }
    }

    // MARK: - 分段 1：总览（2×2 Bento）

    private func overviewTabContent(snapshot: SystemMaintenanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let report = controller.systemMaintenanceLastReport {
                reportBannerSection(report: report)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ],
                spacing: 12
            ) {
                overviewCard(
                    tab: .siri,
                    title: L("Siri 与语音模型"),
                    badgeText: snapshot.siri.sipEnabled ? L("受 SIP 保护") : L("SIP 已关闭"),
                    badgeTint: snapshot.siri.sipEnabled ? .secondary : .orange,
                    badgeTextColor: snapshot.siri.sipEnabled
                        ? MaintenanceContrastColor.neutralText(colorScheme)
                        : MaintenanceContrastColor.warningText(colorScheme),
                    headline: snapshot.siri.isSilenced ? L("已静默关闭") : L("已开启"),
                    detail: L("进程 %ld 个（%@ RSS）· 用户缓存 %@ · 系统模型 %@", snapshot.siri.processes.count, CleanerByteFormatter.format(snapshot.siri.totalProcessRSSBytes), CleanerByteFormatter.format(snapshot.siri.userCacheTotalBytes), CleanerByteFormatter.format(snapshot.siri.systemModelsTotalBytes))
                )

                overviewCard(
                    tab: .caches,
                    title: L("缓存与卡顿修复"),
                    badgeText: L("免密可用"),
                    badgeTint: .green,
                    badgeTextColor: MaintenanceContrastColor.successText(colorScheme),
                    headline: L("%ld 项免密", snapshot.passwordlessAvailableCount),
                    detail: L("快照 %ld 个 · Spotlight %@ · 内存压力 %@", snapshot.caches.timeMachineSnapshots.count, snapshot.caches.spotlightStatus.isEnabled ? L("已启用") : L("已停用"), snapshot.caches.memoryPressure.level.title)
                )

                overviewCard(
                    tab: .assets,
                    title: L("隐藏系统大资产"),
                    badgeText: snapshot.assets.systemUpdates.hasNotableLeftovers ? L("发现残留更新包") : L("无明显残留"),
                    badgeTint: snapshot.assets.systemUpdates.hasNotableLeftovers ? .orange : .green,
                    badgeTextColor: snapshot.assets.systemUpdates.hasNotableLeftovers
                        ? MaintenanceContrastColor.warningText(colorScheme)
                        : MaintenanceContrastColor.successText(colorScheme),
                    headline: CleanerByteFormatter.format(snapshot.assets.aerialWallpaper.bytes),
                    detail: L("航拍壁纸 %@ · 更新 %@ · 可清除 %@", CleanerByteFormatter.format(snapshot.assets.aerialWallpaper.bytes), CleanerByteFormatter.format(snapshot.assets.systemUpdates.bytes), CleanerByteFormatter.format(snapshot.assets.tempAndAPFS.purgeableBytes))
                )

                overviewCard(
                    tab: .launchAgents,
                    title: L("第三方后台启动项"),
                    badgeText: snapshot.orphanLaunchAgentCount > 0
                        ? L("%ld 个孤儿项", snapshot.orphanLaunchAgentCount)
                        : L("无孤儿"),
                    badgeTint: snapshot.orphanLaunchAgentCount > 0 ? .red : .green,
                    badgeTextColor: snapshot.orphanLaunchAgentCount > 0
                        ? MaintenanceContrastColor.dangerText(colorScheme)
                        : MaintenanceContrastColor.successText(colorScheme),
                    headline: L("%ld 项", snapshot.launchAgents.count),
                    detail: L("运行中 %ld · 孤儿启动项 %ld · 已屏蔽 Apple 系统项", snapshot.launchAgents.filter(\.isRunning).count, snapshot.orphanLaunchAgentCount)
                )
            }
        }
    }

    private func overviewCard(
        tab: SystemMaintenanceTab,
        title: String,
        badgeText: String,
        badgeTint: Color,
        badgeTextColor: Color,
        headline: String,
        detail: String
    ) -> some View {
        Button {
            uiState.selectedTab = tab
        } label: {
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        IconBadge(symbol: tab.symbol, tint: .teal, size: 28)
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(badgeText)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(badgeTextColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule()
                                    .fill(badgeTint == .secondary
                                        ? SettingsPalette(colorScheme).subSurfaceFill
                                        : badgeTint.opacity(colorScheme == .dark ? 0.20 : 0.12))
                            )
                            .fixedSize()
                    }

                    Text(headline)
                        .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.primary)

                    Text(detail)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)

                    HStack(spacing: 4) {
                        Spacer()
                        Text(L("管理"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MaintenanceContrastColor.actionBlueText(colorScheme))
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - 分段 2：Siri 与 Apple 语音/智能模型控制中心

    private func siriTabContent(snapshot: SystemMaintenanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            siriHealthCard(snapshot: snapshot)
            siriControlsCard(snapshot: snapshot)
            siriModelsCard(snapshot: snapshot)
        }
    }

    private func siriHealthCard(snapshot: SystemMaintenanceSnapshot) -> some View {
        let palette = SettingsPalette(colorScheme)
        let siri = snapshot.siri

        return SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    // 列 1：Siri 状态
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Siri 总开关"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(siri.isSilenced ? L("已静默关闭") : L("已开启"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(siri.isSilenced
                                ? MaintenanceContrastColor.neutralText(colorScheme)
                                : MaintenanceContrastColor.tealText(colorScheme))
                        Text(siri.preferences.appleIntelligenceOptInSummary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    Rectangle().fill(palette.divider).frame(width: 0.5)

                    // 列 2：进程与内存
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("运行中进程"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(L("%ld 个 · %@ RSS", siri.processes.count, CleanerByteFormatter.format(siri.totalProcessRSSBytes)))
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                siriState.showProcessList.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(siriState.showProcessList ? L("收起明细") : L("明细"))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .rotationEffect(.degrees(siriState.showProcessList ? 90 : 0))
                            }
                            .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.hoverLink)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    Rectangle().fill(palette.divider).frame(width: 0.5)

                    // 列 3：SIP 状态
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("SIP 状态"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Image(systemName: siri.sipEnabled ? "shield.lefthalf.filled" : "lock.open.fill")
                                .font(.system(size: 11.5))
                            Text(siri.sipEnabled ? L("受 SIP 保护") : L("SIP 已关闭 · 可深度清理"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(siri.sipEnabled
                            ? MaintenanceContrastColor.neutralText(colorScheme)
                            : MaintenanceContrastColor.warningText(colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(siri.sipEnabled
                                    ? palette.subSurfaceFill
                                    : Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.12))
                        )
                        .help(siri.sipEnabled
                            ? L("SIP 已开启，PrismKit 不会尝试绕过保护删除 /System/Library/AssetsV2")
                            : L("SIP 已关闭，可按需勾选非共享模型并在二次确认后删除"))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }

                if let release = controller.lastSiriProcessRelease {
                    SettingsCardDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MaintenanceContrastColor.successText(colorScheme))
                        Text(L("进程 %ld → %ld · 常驻内存 %@ → %@（已回收 %@）", release.beforeCount, release.afterCount, CleanerByteFormatter.format(release.beforeRSSBytes), CleanerByteFormatter.format(release.afterRSSBytes), CleanerByteFormatter.format(release.reclaimedBytes)))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        Text(L("仅温和退出当前用户可恢复进程，未改动系统只读 plist。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.green.opacity(colorScheme == .dark ? 0.14 : 0.08))
                }

                if siriState.showProcessList {
                    SettingsCardDivider()
                    VStack(alignment: .leading, spacing: 4) {
                        if siri.processes.isEmpty {
                            Text(L("当前无运行中的 Siri 或语音相关进程"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(siri.processes) { proc in
                                HStack(spacing: 8) {
                                    Text(proc.name)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .lineLimit(1)
                                    Text("PID \(proc.pid)")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(CleanerByteFormatter.format(proc.rssBytes))
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(MaintenanceContrastColor.tealText(colorScheme))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.nestedCardFill)
                }
            }
        }
    }

    private func siriControlsCard(snapshot: SystemMaintenanceSnapshot) -> some View {
        let siri = snapshot.siri
        return SettingsCard(
            title: L("Siri 开关与用户态控制"),
            headerTrailing: {
                statusBadge(
                    text: L("无需密码"),
                    symbol: "checkmark.shield.fill",
                    tint: .green,
                    textColor: MaintenanceContrastColor.successText(colorScheme)
                )
            }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                if uiState.includeSiriSilenceInBatch {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MaintenanceContrastColor.actionBlueText(colorScheme))
                        Text(L("批处理已勾选：执行底栏主按钮时将关闭以下全部 Siri 开关。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.blue.opacity(colorScheme == .dark ? 0.14 : 0.07))
                    SettingsCardDivider()
                }

                // 快捷操作行
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        siriQuickActionButtons(siri: siri)
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        siriQuickActionButtons(siri: siri)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let notice = controller.lastSiriLocaleReleaseNotice, !notice.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(notice)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }

                SettingsCardDivider()

                ForEach(Array(SiriPreferenceToggleKey.allCases.enumerated()), id: \.element.id) { idx, key in
                    if idx > 0 { SettingsCardDivider() }
                    let subtitle: String? = key == .suggestionsAnalytics
                        ? L("键入以使用 Siri：%@", siri.preferences.typeToSiriEnabled ? L("已开启") : L("已关闭"))
                        : nil
                    SettingsToggleRow(
                        symbol: key.symbol,
                        symbolColor: siri.preferences.value(for: key) ? .teal : .secondary,
                        title: key.title,
                        subtitle: subtitle,
                        isOn: Binding(
                            get: { siri.preferences.value(for: key) },
                            set: { controller.setSiriPreference(key, enabled: $0) }
                        )
                    )
                    .disabled(controller.siriActionBusy || controller.optimizeRunning)
                }

                SettingsCardDivider()

                // 用户态缓存批处理勾选行
                HStack(spacing: 10) {
                    checkboxButton(
                        checked: uiState.includeSiriUserCacheInBatch,
                        disabled: controller.optimizeRunning,
                        label: L("用户态 Siri 与语音缓存")
                    ) {
                        uiState.includeSiriUserCacheInBatch.toggle()
                        uiState.markCustomSelection()
                    }

                    Image(systemName: "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.teal)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("用户态 Siri 与语音缓存"))
                            .font(.system(size: 13, weight: .medium))
                        Text("~/Library/Assistant · com.apple.siri.inference · com.apple.{Siri,assistant,speech}*")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)

                    Text(CleanerByteFormatter.format(siri.userCacheTotalBytes))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 64, alignment: .trailing)

                    Button {
                        let target = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Assistant").path
                        revealInFinder(path: target)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中显示"))
                    .accessibilityLabel(L("在访达中显示"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    @ViewBuilder
    private func siriQuickActionButtons(siri: SiriControlSnapshot) -> some View {
        Button {
            controller.silenceSiriAndReleaseProcesses(configStore: configStore)
        } label: {
            Label(L("彻底静默并释放空转进程"), systemImage: "moon.zzz.fill")
                .font(.system(size: 11.5))
        }
        .buttonStyle(.bordered)
        .nativeButtonHover()
        .controlSize(.small)
        .disabled(controller.siriActionBusy || controller.optimizeRunning)

        Button {
            controller.clearSiriUserCaches(configStore: configStore)
        } label: {
            Label(
                L("清理用户态缓存") + " (\(CleanerByteFormatter.format(siri.userCacheTotalBytes)))",
                systemImage: "trash"
            )
            .font(.system(size: 11.5).monospacedDigit())
        }
        .buttonStyle(.bordered)
        .nativeButtonHover()
        .controlSize(.small)
        .disabled(controller.siriActionBusy || controller.optimizeRunning)

        if siri.reservedLocales.isSupportedOS {
            Button {
                controller.releaseIdleSpeechLocales(configStore: configStore)
            } label: {
                Label(L("释放空闲语音预约"), systemImage: "waveform.slash")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .nativeButtonHover()
            .controlSize(.small)
            .disabled(controller.siriActionBusy || controller.optimizeRunning)
        }

        Button {
            controller.restoreSiriDefaults()
        } label: {
            Label(L("恢复默认"), systemImage: "arrow.uturn.backward")
                .font(.system(size: 11.5))
        }
        .buttonStyle(.hoverLink)
        .disabled(controller.siriActionBusy || controller.optimizeRunning)
    }

    private func siriModelsCard(snapshot: SystemMaintenanceSnapshot) -> some View {
        let palette = SettingsPalette(colorScheme)
        let siri = snapshot.siri
        let total = siri.systemModelsTotalBytes

        return SettingsCard(title: L("系统级 MobileAsset / UAF 模型")) {
            VStack(alignment: .leading, spacing: 0) {
                // 横向体积占比条
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L("模型分类占比"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(L("总计 %@", CleanerByteFormatter.format(total)))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }

                    if total > 0 {
                        modelStackedBar(models: siri.systemModels, total: total)
                    } else {
                        Capsule()
                            .fill(palette.subSurfaceFill)
                            .frame(height: 10)
                    }

                    modelCategoryLegend(models: siri.systemModels)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

                SettingsCardDivider()

                if siri.sipEnabled {
                    sipEnabledBannerAndLinks(models: siri.systemModels, palette: palette)
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.open.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MaintenanceContrastColor.warningText(colorScheme))
                            .padding(.top, 1)
                        Text(L("检测到 SIP 已关闭，已解锁按项勾选清理。共享语音识别模型默认未勾选；执行删除前仍需二次确认与 1 次管理员授权。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10))
                }

                SettingsCardDivider()

                if siri.systemModels.isEmpty {
                    Text(L("未在 /System/Library/AssetsV2 中检测到受管 Siri / UAF 模型目录。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(14)
                } else {
                    ForEach(Array(siri.systemModels.enumerated()), id: \.element.id) { idx, model in
                        if idx > 0 { SettingsCardDivider() }
                        modelRow(model, sipEnabled: siri.sipEnabled)
                    }
                }
            }
        }
    }

    private func modelStackedBar(models: [SiriSystemModelAsset], total: Int64) -> some View {
        let grouped = groupedModelBytes(models: models)
        return GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(grouped.enumerated()), id: \.offset) { _, pair in
                    let fraction = Double(pair.bytes) / Double(max(1, total))
                    Rectangle()
                        .fill(pair.color)
                        .frame(width: max(4, (geo.size.width - CGFloat(max(0, grouped.count - 1) * 2)) * fraction))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
    }

    private func modelCategoryLegend(models: [SiriSystemModelAsset]) -> some View {
        let grouped = groupedModelBytes(models: models)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ForEach(Array(grouped.enumerated()), id: \.offset) { _, pair in
                    legendChip(label: pair.label, bytes: pair.bytes, color: pair.color)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], alignment: .leading, spacing: 4) {
                ForEach(Array(grouped.enumerated()), id: \.offset) { _, pair in
                    legendChip(label: pair.label, bytes: pair.bytes, color: pair.color)
                }
            }
        }
    }

    private func legendChip(label: String, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(CleanerByteFormatter.format(bytes))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func groupedModelBytes(models: [SiriSystemModelAsset]) -> [(label: String, bytes: Int64, color: Color)] {
        let siriCore = models.filter { $0.category == .siriCore || $0.category == .siriVoice }.reduce(Int64(0)) { $0 + $1.bytes }
        let shared = models.filter { $0.category == .sharedDependency }.reduce(Int64(0)) { $0 + $1.bytes }
        let lang = models.filter { $0.category == .systemLanguage || $0.category == .searchSuggestions || $0.category == .safetyGuardrail }.reduce(Int64(0)) { $0 + $1.bytes }
        let other = models.filter { $0.category == .appleIntelligence || $0.category == .accessibility || $0.category == .translation }.reduce(Int64(0)) { $0 + $1.bytes }
        var buckets: [(String, Int64, Color)] = []
        if siriCore > 0 { buckets.append((L("Siri 核心"), siriCore, .teal)) }
        if shared > 0 { buckets.append((L("共享依赖"), shared, .orange)) }
        if lang > 0 { buckets.append((L("语言与安全"), lang, .indigo)) }
        if other > 0 { buckets.append((L("其他模型"), other, .blue)) }
        return buckets
    }

    private func modelRow(_ model: SiriSystemModelAsset, sipEnabled: Bool) -> some View {
        let isSelected = uiState.selectedSystemModelIDs.contains(model.id)
        let catTextColor: Color = model.isSharedSpeechDependency
            ? MaintenanceContrastColor.warningText(colorScheme)
            : (model.category == .siriCore || model.category == .siriVoice
                ? MaintenanceContrastColor.tealText(colorScheme)
                : MaintenanceContrastColor.indigoText(colorScheme))
        let catTint: Color = model.isSharedSpeechDependency
            ? .orange
            : ((model.category == .siriCore || model.category == .siriVoice) ? .teal : .indigo)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                if sipEnabled {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                        .accessibilityLabel(L("受 SIP 保护"))
                } else {
                    checkboxButton(
                        checked: isSelected,
                        disabled: controller.optimizeRunning,
                        label: model.displayName
                    ) {
                        if isSelected {
                            uiState.selectedSystemModelIDs.remove(model.id)
                        } else {
                            uiState.selectedSystemModelIDs.insert(model.id)
                        }
                        uiState.markCustomSelection()
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.displayName)
                            .font(.system(size: 12.5, weight: .medium))
                        statusBadge(text: model.category.title, symbol: nil, tint: catTint, textColor: catTextColor)
                        if model.isRestrictedFlagSet {
                            statusBadge(
                                text: "UF_RESTRICTED",
                                symbol: "lock.fill",
                                tint: .secondary,
                                textColor: MaintenanceContrastColor.neutralText(colorScheme)
                            )
                        }
                        if let warning = model.dependencyWarning {
                            statusBadge(
                                text: warning,
                                symbol: "exclamationmark.triangle.fill",
                                tint: .orange,
                                textColor: MaintenanceContrastColor.warningText(colorScheme)
                            )
                        }
                    }

                    Text(model.directoryName)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                Text(CleanerByteFormatter.format(model.bytes))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(minWidth: 68, alignment: .trailing)
            }

            if !sipEnabled && isSelected && model.isSharedSpeechDependency {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(L("警告：删除此项后，PrismKit 苹果语音输入与系统听写将无法离线工作。"))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(MaintenanceContrastColor.dangerText(colorScheme))
                .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func sipEnabledBannerAndLinks(
        models: [SiriSystemModelAsset],
        palette: SettingsPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 13))
                    .foregroundStyle(MaintenanceContrastColor.neutralText(colorScheme))
                    .padding(.top, 1)
                Text(L("当前系统已开启 SIP，PrismKit 无法也不尝试绕过保护直接删除 /System/Library/AssetsV2。可通过下方官方系统页面管理或参考恢复模式命令。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    systemSettingsDeepLinks()
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    systemSettingsDeepLinks()
                }
            }

            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    siriState.showRecoveryCommands.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(siriState.showRecoveryCommands ? 90 : 0))
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11.5))
                    Text(L("恢复模式手动清理参考命令"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(MaintenanceContrastColor.actionBlueText(colorScheme))
            }
            .buttonStyle(.plain)

            if siriState.showRecoveryCommands {
                let commands = SiriControlService.buildRecoveryCommands(for: models)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MaintenanceContrastColor.warningText(colorScheme))
                            .padding(.top, 1)
                        Text(L("高风险操作：仅在 macOS 恢复模式终端可执行。删除 UAF_Speech_AutomaticSpeechRecognition 会导致系统听写与 PrismKit Apple 语音输入失效。"))
                            .font(.system(size: 11))
                            .foregroundStyle(MaintenanceContrastColor.dangerText(colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(commands, forType: .string)
                            siriState.copiedRecoveryCommands = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                siriState.copiedRecoveryCommands = false
                            }
                        } label: {
                            Label(
                                siriState.copiedRecoveryCommands ? L("已复制") : L("一键复制"),
                                systemImage: siriState.copiedRecoveryCommands ? "checkmark" : "doc.on.doc"
                            )
                            .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .nativeButtonHover()
                        .controlSize(.small)
                        .frame(minHeight: 24)
                    }

                    Text(commands)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.nestedCardFill)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func systemSettingsDeepLinks() -> some View {
        Button {
            SiriControlService.openAppleIntelligenceAndSiriSettings()
        } label: {
            Label(L("Apple 智能与 Siri"), systemImage: "arrow.up.forward.square")
                .font(.system(size: 11.5))
        }
        .buttonStyle(.bordered)
        .nativeButtonHover()
        .controlSize(.small)

        Button {
            SiriControlService.openSpokenContentSettings()
        } label: {
            Label(L("辅助功能 > 朗读内容"), systemImage: "arrow.up.forward.square")
                .font(.system(size: 11.5))
        }
        .buttonStyle(.bordered)
        .nativeButtonHover()
        .controlSize(.small)

        Button {
            SiriControlService.openStorageSettings()
        } label: {
            Label(L("通用 > 储存空间"), systemImage: "arrow.up.forward.square")
                .font(.system(size: 11.5))
        }
        .buttonStyle(.bordered)
        .nativeButtonHover()
        .controlSize(.small)
    }

    // MARK: - 分段 3：原生系统缓存与卡顿修复

    private func cachesTabContent(snapshot: SystemMaintenanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let report = controller.systemMaintenanceLastReport {
                reportBannerSection(report: report)
            }

            SettingsCard(
                title: L("免密即时维护（4 项）"),
                headerTrailing: {
                    statusBadge(
                        text: L("无需密码"),
                        symbol: "checkmark.shield.fill",
                        tint: .green,
                        textColor: MaintenanceContrastColor.successText(colorScheme)
                    )
                }
            ) {
                ForEach(Array(MaintenanceTaskID.passwordlessTasks.enumerated()), id: \.element.id) { idx, taskID in
                    if idx > 0 { SettingsCardDivider() }
                    cacheTaskRow(taskID: taskID, snapshot: snapshot)
                }
            }

            SettingsCard(
                title: L("按需提权维护（5 项）"),
                headerTrailing: {
                    statusBadge(
                        text: L("勾选时仅需 1 次管理员授权"),
                        symbol: "lock.shield.fill",
                        tint: .orange,
                        textColor: MaintenanceContrastColor.warningText(colorScheme)
                    )
                }
            ) {
                ForEach(Array(MaintenanceTaskID.elevatedTasks.enumerated()), id: \.element.id) { idx, taskID in
                    if idx > 0 { SettingsCardDivider() }
                    cacheTaskRow(taskID: taskID, snapshot: snapshot)
                }
            }
        }
    }

    private func cacheTaskRow(taskID: MaintenanceTaskID, snapshot: SystemMaintenanceSnapshot) -> some View {
        let descriptor = snapshot.caches.descriptor(for: taskID)
        let isSelected = uiState.selectedCacheIDs.contains(taskID.rawValue) && !descriptor.isDisabled
        let status = controller.systemMaintenanceTaskStatuses[taskID.rawValue]
        let message = controller.systemMaintenanceTaskMessages[taskID.rawValue]
        let pressure = snapshot.caches.memoryPressure

        return HStack(alignment: .center, spacing: 10) {
            checkboxButton(
                checked: isSelected,
                disabled: descriptor.isDisabled || controller.optimizeRunning,
                label: taskID.title
            ) {
                if isSelected {
                    uiState.selectedCacheIDs.remove(taskID.rawValue)
                } else {
                    uiState.selectedCacheIDs.insert(taskID.rawValue)
                }
                uiState.markCustomSelection()
            }

            Image(systemName: taskID.symbol)
                .font(.system(size: 14))
                .foregroundStyle(descriptor.isDisabled ? Color.secondary : (taskID.requiresElevation ? Color.orange : Color.teal))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(taskID.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(descriptor.isDisabled ? .secondary : .primary)

                    if let badge = descriptor.badgeText {
                        let isZeroTM = (taskID == .timeMachineSnapshots && descriptor.isDisabled)
                        statusBadge(
                            text: badge,
                            symbol: isZeroTM ? "tray.full" : nil,
                            tint: isZeroTM ? .secondary : (taskID == .dnsCache && snapshot.caches.mDNSResponderRunning ? .green : .teal),
                            textColor: isZeroTM
                                ? MaintenanceContrastColor.neutralText(colorScheme)
                                : (taskID == .dnsCache && snapshot.caches.mDNSResponderRunning
                                    ? MaintenanceContrastColor.successText(colorScheme)
                                    : MaintenanceContrastColor.tealText(colorScheme))
                        )
                    }

                    if taskID.highCPUWarning {
                        statusBadge(
                            text: L("重建期间短时高 CPU"),
                            symbol: "exclamationmark.triangle.fill",
                            tint: .orange,
                            textColor: MaintenanceContrastColor.warningText(colorScheme)
                        )
                    }
                }

                Text(taskID.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if taskID == .inactiveMemory {
                    let levelColor: Color = pressure.level == .critical
                        ? MaintenanceContrastColor.dangerText(colorScheme)
                        : (pressure.level == .warning
                            ? MaintenanceContrastColor.warningText(colorScheme)
                            : MaintenanceContrastColor.successText(colorScheme))
                    HStack(spacing: 6) {
                        Text(L("压力：%@", pressure.level.title))
                            .foregroundStyle(levelColor)
                        Text("·").foregroundStyle(.secondary)
                        Text(L("压缩 %@", CleanerByteFormatter.format(pressure.compressedBytes)))
                            .foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                        Text("Swap \(CleanerByteFormatter.format(pressure.swapUsedBytes))")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                }

                if let message, !message.isEmpty, (status == .failed || status == .skipped) {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(status == .failed
                            ? MaintenanceContrastColor.dangerText(colorScheme)
                            : MaintenanceContrastColor.warningText(colorScheme))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if let status {
                taskStatusBadge(status)
            }

            Button(L("运行")) {
                controller.runSingleMaintenanceTask(taskID, configStore: configStore)
            }
            .buttonStyle(.bordered)
            .nativeButtonHover()
            .controlSize(.small)
            .help(taskID.commandSummary)
            .disabled(descriptor.isDisabled || controller.optimizeRunning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
    }

    // MARK: - 分段 4：隐藏系统大资产透视与清理

    private func assetsTabContent(snapshot: SystemMaintenanceSnapshot) -> some View {
        let palette = SettingsPalette(colorScheme)
        let assets = snapshot.assets
        let aerial = assets.aerialWallpaper
        let updates = assets.systemUpdates
        let fonts = assets.fontsAndDictionaries
        let apfs = assets.tempAndAPFS

        return VStack(alignment: .leading, spacing: 14) {
            // 卡片 1：航拍动态壁纸
            SettingsCard(
                title: L("macOS 航拍动态壁纸缓存"),
                headerTrailing: {
                    statusBadge(
                        text: L("需管理员授权"),
                        symbol: "lock.shield.fill",
                        tint: .orange,
                        textColor: MaintenanceContrastColor.warningText(colorScheme)
                    )
                }
            ) {
                HStack(spacing: 10) {
                    checkboxButton(
                        checked: uiState.includeAerialWallpaper && aerial.isCleanable,
                        disabled: !aerial.isCleanable || controller.optimizeRunning,
                        label: L("macOS 航拍动态壁纸缓存")
                    ) {
                        uiState.includeAerialWallpaper.toggle()
                        uiState.markCustomSelection()
                    }

                    Image(systemName: "play.rectangle.on.rectangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.teal)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(aerial.isCleanable
                                ? L("%ld 段 4K 视频 · %@", aerial.videoCount, CleanerByteFormatter.format(aerial.bytes))
                                : L("暂无缓存"))
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                        }
                        Text(L("删除后系统锁屏与屏保仍可正常运行，需要动态航拍壁纸时会按需重新下载。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Button {
                        revealInFinder(path: aerial.directoryPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中显示"))
                    .accessibilityLabel(L("在访达中显示"))

                    Button(L("清理")) {
                        controller.runCleanAerialWallpaper(configStore: configStore)
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(!aerial.isCleanable || controller.optimizeRunning)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            // 卡片 2：系统更新残留审计（只读）
            SettingsCard(
                title: L("系统更新残留审计"),
                footer: L("只读审计更新残留文件，避免误删正在等待重启安装的 macOS 增量更新。")
            ) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.indigo)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(L("/Library/Updates · %ld 项 · %@", updates.itemCount, CleanerByteFormatter.format(updates.bytes)))
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                            statusBadge(
                                text: updates.hasNotableLeftovers ? L("发现残留更新包") : L("无明显残留"),
                                symbol: nil,
                                tint: updates.hasNotableLeftovers ? .orange : .green,
                                textColor: updates.hasNotableLeftovers
                                    ? MaintenanceContrastColor.warningText(colorScheme)
                                    : MaintenanceContrastColor.successText(colorScheme)
                            )
                        }
                        Text(updates.directoryPath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Button {
                        revealInFinder(path: updates.directoryPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(size: .row))
                    .help(L("在访达中显示"))
                    .accessibilityLabel(L("在访达中显示"))

                    Button {
                        SystemMaintenanceService.openSoftwareUpdateSettings()
                    } label: {
                        Label(L("打开软件更新"), systemImage: "arrow.up.forward.square")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            // 卡片 3：系统下载字体与词典数据包（只读）
            SettingsCard(
                title: L("系统下载字体与词典数据包"),
                footer: L("以上数据由 macOS 原生管理，请通过“字体册”或“词典”偏好设置停用或移除不需要的语种包。")
            ) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "textformat")
                            .font(.system(size: 14))
                            .foregroundStyle(.indigo)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("系统扩展字体包"))
                                .font(.system(size: 13, weight: .medium))
                            Text("com_apple_MobileAsset_Font8")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(CleanerByteFormatter.format(fonts.fontsBytes))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                        Button(L("打开字体册")) {
                            SystemMaintenanceService.openFontBook()
                        }
                        .buttonStyle(.bordered)
                        .nativeButtonHover()
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    SettingsCardDivider()

                    HStack(spacing: 10) {
                        Image(systemName: "book.closed.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.indigo)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("系统词典数据包"))
                                .font(.system(size: 13, weight: .medium))
                            Text("DictionaryServices_dictionary3macOS")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(CleanerByteFormatter.format(fonts.dictionariesBytes))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                        Button(L("打开词典")) {
                            SystemMaintenanceService.openDictionary()
                        }
                        .buttonStyle(.bordered)
                        .nativeButtonHover()
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            // 卡片 4：临时工作区与 APFS 可清除空间
            SettingsCard(title: L("临时工作区与 APFS 可清除空间")) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.gearshape")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(apfs.varFoldersPath)
                                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            Text(L("包含活跃进程的临时缓存与沙盒套接字，系统重启会自动轮转，不建议强行删除。"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Text(CleanerByteFormatter.format(apfs.varFoldersBytes))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    SettingsCardDivider()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L("APFS 宗卷实时概览（%@）", apfs.volumeName))
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text(L("总容量 %@", CleanerByteFormatter.format(apfs.totalBytes)))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        GeometryReader { geo in
                            let total = Double(max(1, apfs.totalBytes))
                            let usedW = geo.size.width * (Double(apfs.usedBytes) / total)
                            let purgeW = geo.size.width * (Double(apfs.purgeableBytes) / total)
                            ZStack(alignment: .leading) {
                                Capsule().fill(palette.subSurfaceFill)
                                HStack(spacing: 0) {
                                    Rectangle().fill(Color.indigo).frame(width: max(0, usedW))
                                    Rectangle().fill(Color.teal).frame(width: max(0, purgeW))
                                    Spacer(minLength: 0)
                                }
                                .clipShape(Capsule())
                            }
                        }
                        .frame(height: 10)

                        HStack(spacing: 14) {
                            legendChip(label: L("已占用"), bytes: apfs.usedBytes, color: .indigo)
                            legendChip(label: L("可清除"), bytes: apfs.purgeableBytes, color: .teal)
                            legendChip(label: L("真实可用"), bytes: apfs.availableBytes, color: .secondary.opacity(0.45))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }
        }
    }

    // MARK: - 分段 5：第三方后台启动项与孤儿启动项

    private func launchAgentsTabContent(snapshot: SystemMaintenanceSnapshot) -> some View {
        let allItems = snapshot.launchAgents
        let orphanCount = allItems.filter(\.isOrphan).count
        let runningCount = allItems.filter(\.isRunning).count
        let disabledCount = allItems.filter(\.isDisabled).count

        let filtered = allItems.filter { item in
            switch agentState.filter {
            case .all: break
            case .orphan: guard item.isOrphan else { return false }
            case .running: guard item.isRunning else { return false }
            case .disabled: guard item.isDisabled else { return false }
            }
            let query = agentState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !query.isEmpty else { return true }
            return item.label.lowercased().contains(query)
                || item.plistPath.lowercased().contains(query)
                || (item.executablePath?.lowercased().contains(query) ?? false)
        }

        return VStack(alignment: .leading, spacing: 12) {
            // 工具行：过滤胶囊 + 搜索
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterPill(.all, count: allItems.count, highlightDanger: false)
                        filterPill(.orphan, count: orphanCount, highlightDanger: orphanCount > 0)
                        filterPill(.running, count: runningCount, highlightDanger: false)
                        filterPill(.disabled, count: disabledCount, highlightDanger: false)
                    }
                }
                CleanerSearchBar(text: $agentState.searchText, placeholder: L("搜索 Label、应用名或路径…"))
                    .frame(minWidth: 160, maxWidth: 240)
            }

            // 强制安全守卫横幅
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(MaintenanceContrastColor.successText(colorScheme))
                Text(L("已自动隐藏全部 Apple 系统守护进程（com.apple.* 与 /System/Library/*），仅展示第三方启动项。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.green.opacity(colorScheme == .dark ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.28), lineWidth: 0.5)
            )

            SettingsCard {
                if filtered.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(MaintenanceContrastColor.successText(colorScheme))
                        Text(agentState.filter == .orphan ? L("未发现孤儿启动项") : L("没有匹配的启动项"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                } else {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { SettingsCardDivider() }
                        launchAgentRow(item)
                    }
                }
            }
        }
    }

    private func filterPill(
        _ filter: LaunchAgentFilter,
        count: Int,
        highlightDanger: Bool
    ) -> some View {
        let palette = SettingsPalette(colorScheme)
        let isSelected = agentState.filter == filter
        let tint: Color = highlightDanger ? .red : .blue
        let textColor: Color = highlightDanger
            ? MaintenanceContrastColor.dangerText(colorScheme)
            : (isSelected ? MaintenanceContrastColor.actionBlueText(colorScheme) : .primary)

        return Button {
            agentState.filter = filter
        } label: {
            Text("\(filter.title) (\(count))")
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(textColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill((isSelected || highlightDanger)
                            ? tint.opacity(colorScheme == .dark ? 0.22 : 0.12)
                            : palette.subSurfaceFill)
                )
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func launchAgentRow(_ item: LaunchAgentItem) -> some View {
        let busy = controller.launchAgentBusyIDs.contains(item.id)
        let statusSymbol = item.isOrphan
            ? "exclamationmark.triangle.fill"
            : (item.isRunning ? "play.circle.fill" : "pause.circle.fill")
        let statusColor: Color = item.isOrphan
            ? MaintenanceContrastColor.dangerText(colorScheme)
            : (item.isRunning ? MaintenanceContrastColor.successText(colorScheme) : .secondary)

        return CleanerHoverRow {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: statusSymbol)
                    .font(.system(size: 14))
                    .foregroundStyle(statusColor)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.label)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        statusBadge(
                            text: item.scope.shortTitle,
                            symbol: item.scope.symbol,
                            tint: item.scope.requiresElevation ? .indigo : .blue,
                            textColor: item.scope.requiresElevation
                                ? MaintenanceContrastColor.indigoText(colorScheme)
                                : MaintenanceContrastColor.actionBlueText(colorScheme)
                        )
                        .help(item.scope.requiresElevation ? L("启停需 1 次管理员授权") : L("用户域免密启停"))

                        if item.isOrphan {
                            statusBadge(
                                text: L("孤儿启动项 · 应用已不存在"),
                                symbol: "exclamationmark.triangle.fill",
                                tint: .red,
                                textColor: MaintenanceContrastColor.dangerText(colorScheme)
                            )
                        }
                    }

                    HStack(spacing: 6) {
                        if item.isRunning, let pid = item.pid {
                            Text(L("运行中 · PID %ld · %@ RSS", pid, CleanerByteFormatter.format(item.rssBytes)))
                                .foregroundStyle(MaintenanceContrastColor.successText(colorScheme))
                        } else if item.isDisabled {
                            Text(L("已停用"))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L("未运行"))
                                .foregroundStyle(.secondary)
                        }
                        if item.runAtLoad {
                            Text("RunAtLoad")
                                .foregroundStyle(.secondary)
                        }
                        if item.keepAlive {
                            Text("KeepAlive")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 11).monospacedDigit())

                    if let exec = item.executablePath {
                        Text(item.isOrphan ? "\(exec) \(L("（路径不存在）"))" : exec)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(item.isOrphan
                                ? MaintenanceContrastColor.dangerText(colorScheme)
                                : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        } trailing: {
            HStack(spacing: 6) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { !item.isDisabled },
                            set: { controller.toggleLaunchAgent(item, enabled: $0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(item.isOrphan && item.isDisabled)
                    .help(item.isOrphan && item.isDisabled
                        ? L("该孤儿启动项的可执行文件已不存在，请直接移入废纸篓")
                        : (item.scope.requiresElevation ? L("启停需 1 次管理员授权") : L("用户域免密启停")))
                    .accessibilityLabel(item.label)
                }

                Button {
                    revealInFinder(path: item.plistPath)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))
                .accessibilityLabel(L("在访达中显示"))

                Button {
                    agentState.pendingTrashTargetID = item.id
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .red, size: .row))
                .help(L("移入废纸篓"))
                .accessibilityLabel(L("移入废纸篓"))
                .disabled(busy)
            }
        }
    }

    // MARK: - 执行报告 Banner 与可折叠明细

    private func reportBannerSection(report: SystemMaintenanceRunReport) -> some View {
        let palette = SettingsPalette(colorScheme)
        let allOK = report.failedCount == 0 && report.skippedCount == 0
        var subParts: [String] = []
        if report.totalFreedBytes > 0 {
            subParts.append(L("已释放磁盘 %@", CleanerByteFormatter.format(report.totalFreedBytes)))
        }
        if report.totalReclaimedMemoryBytes > 0 {
            subParts.append(L("回收内存 %@", CleanerByteFormatter.format(report.totalReclaimedMemoryBytes)))
        }
        let detail = allOK
            ? (subParts.isEmpty ? L("全部所选维护项均已完成。") : subParts.joined(separator: " · "))
            : L("失败项已安全保留，未影响其余已完成项目。")

        return VStack(alignment: .leading, spacing: 8) {
            SettingsBanner(
                tone: allOK ? .success : .warning,
                symbol: allOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                title: allOK
                    ? L("系统维护完成 · 成功 %ld 项", report.succeededCount)
                    : L("部分完成 · 成功 %ld / 跳过 %ld / 失败 %ld", report.succeededCount, report.skippedCount, report.failedCount),
                detail: detail,
                secondaryTitle: reportState.isReportExpanded ? L("收起明细") : L("查看报告明细"),
                secondaryAction: {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        reportState.isReportExpanded.toggle()
                    }
                }
            )

            if reportState.isReportExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(report.steps.enumerated()), id: \.element.id) { idx, step in
                        if idx > 0 {
                            Rectangle().fill(palette.divider).frame(height: 0.5).padding(.horizontal, 12)
                        }
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: stepSymbol(step.status))
                                .font(.system(size: 12.5))
                                .foregroundStyle(stepColor(step.status))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(.system(size: 12, weight: .medium))
                                if !step.detailMessage.isEmpty {
                                    Text(step.detailMessage)
                                        .font(.system(size: 11))
                                        .foregroundStyle(step.status == .failed
                                            ? MaintenanceContrastColor.dangerText(colorScheme)
                                            : .secondary)
                                }
                            }
                            Spacer()
                            if step.freedBytes > 0 {
                                Text(CleanerByteFormatter.format(step.freedBytes))
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .foregroundStyle(MaintenanceContrastColor.successText(colorScheme))
                            } else if step.reclaimedMemoryBytes > 0 {
                                Text(CleanerByteFormatter.format(step.reclaimedMemoryBytes))
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .foregroundStyle(MaintenanceContrastColor.tealText(colorScheme))
                            }
                            Text(String(format: "%.1fs", step.durationSeconds))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }

                    Rectangle().fill(palette.divider).frame(height: 0.5)

                    HStack(spacing: 10) {
                        Button {
                            let summaryText = buildReportSummaryText(report)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summaryText, forType: .string)
                            reportState.copiedReportSummary = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                reportState.copiedReportSummary = false
                            }
                        } label: {
                            Label(
                                reportState.copiedReportSummary ? L("已复制") : L("复制报告摘要"),
                                systemImage: reportState.copiedReportSummary ? "checkmark" : "doc.on.doc"
                            )
                            .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .nativeButtonHover()
                        .controlSize(.small)

                        Button {
                            controller.activeLogTab = .cleaner
                            controller.isLogSheetPresented = true
                        } label: {
                            Label(L("查看运行日志"), systemImage: "terminal.fill")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.hoverLink)

                        Spacer()

                        Button(L("清除报告")) {
                            controller.clearMaintenanceReport()
                            reportState.isReportExpanded = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.nestedCardFill)
                )
            }
        }
    }

    // MARK: - 底部 Sticky CleanerActionBar（唯一主 CTA）

    private func stickyActionBar(snapshot: SystemMaintenanceSnapshot) -> some View {
        let plan = uiState.currentPlan
        let selectedCount = plan.selectedCount(snapshot: snapshot)
        let needsElevation = selectedCount > 0 && plan.requiresElevation(snapshot: snapshot)
        let reclaimBytes = plan.estimatedReclaimBytes(snapshot: snapshot)

        return CleanerActionBar {
            if selectedCount == 0 {
                HStack(spacing: 5) {
                    Image(systemName: "circle.dashed")
                        .font(.system(size: 12))
                    Text(L("未选择维护项"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
            } else if needsElevation {
                statusBadge(
                    text: L("需 1 次管理员授权"),
                    symbol: "lock.shield.fill",
                    tint: .orange,
                    textColor: MaintenanceContrastColor.warningText(colorScheme)
                )
                .help(L("全部提权项将合并为单次系统授权执行，不会保存密码"))
            } else {
                statusBadge(
                    text: L("无需密码"),
                    symbol: "checkmark.shield.fill",
                    tint: .green,
                    textColor: MaintenanceContrastColor.successText(colorScheme)
                )
                .help(L("仅执行用户态免密操作，绝不弹出系统密码框"))
            }

            if selectedCount > 0 {
                Text(reclaimBytes > 0
                    ? L("已选 %ld 项 · 预计释放 %@", selectedCount, CleanerByteFormatter.format(reclaimBytes))
                    : L("已选 %ld 项", selectedCount))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Button(L("清空")) {
                    uiState.clearSelection()
                }
                .buttonStyle(.hoverLink)
                .font(.system(size: 11.5))
                .disabled(controller.optimizeRunning)
            }

            Spacer(minLength: 8)

            if controller.optimizeRunning {
                ProgressView().controlSize(.mini)
                Text(L("执行中 %ld/%ld…", controller.systemMaintenanceCompletedSteps, controller.systemMaintenanceTotalSteps))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                Button(L("停止")) {
                    controller.cancel(slot: .optimize)
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)
            } else {
                Button(selectedCount > 0 ? "\(L("执行选中维护项")) (\(selectedCount))" : L("执行选中维护项")) {
                    if !snapshot.siri.sipEnabled && !uiState.selectedSystemModelIDs.isEmpty {
                        siriState.showModelDeleteConfirmSheet = true
                    } else {
                        controller.runSystemMaintenanceBatch(plan: plan, configStore: configStore)
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .disabled(selectedCount == 0)
            }
        }
    }

    // MARK: - 二次确认 Sheets

    private func confirmModelDeleteSheet(snapshot: SystemMaintenanceSnapshot) -> some View {
        let palette = SettingsPalette(colorScheme)
        let selectedModels = snapshot.siri.systemModels.filter { uiState.selectedSystemModelIDs.contains($0.id) }
        let totalBytes = selectedModels.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        let hitsSharedSpeech = selectedModels.contains(where: \.isSharedSpeechDependency)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(symbol: "exclamationmark.triangle.fill", tint: .red, size: 34)
                Text(L("确认永久删除 %ld 个系统模型（%@）", selectedModels.count, CleanerByteFormatter.format(totalBytes)))
                    .font(.headline.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(selectedModels) { model in
                        Text(model.path)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 160)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.nestedCardFill)
            )

            if hitsSharedSpeech {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                    Text(L("警告：删除此项后，PrismKit 苹果语音输入与系统听写将无法离线工作。"))
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(MaintenanceContrastColor.dangerText(colorScheme))
            }

            Text(L("移除后将重启 mobileassetd 服务以刷新系统资源索引，且不可从废纸篓恢复。"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("取消")) {
                    siriState.showModelDeleteConfirmSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button(
                    L("授权并永久删除（%@）", CleanerByteFormatter.format(totalBytes)),
                    role: .destructive
                ) {
                    siriState.showModelDeleteConfirmSheet = false
                    controller.runSystemMaintenanceBatch(plan: uiState.currentPlan, configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
                .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func confirmTrashLaunchAgentSheet(item: LaunchAgentItem) -> some View {
        let palette = SettingsPalette(colorScheme)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(symbol: "trash.fill", tint: .red, size: 34)
                Text(L("移入废纸篓确认"))
                    .font(.headline)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(item.label)
                    .font(.system(size: 13, weight: .semibold))
                Text(item.scope.fullPathLabel + (item.scope.requiresElevation ? " · \(L("需 1 次管理员授权"))" : ""))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(item.plistPath)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                if item.isOrphan, let exec = item.executablePath {
                    Text("\(exec) \(L("（路径不存在）"))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MaintenanceContrastColor.dangerText(colorScheme))
                        .textSelection(.enabled)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.nestedCardFill)
            )

            Text(L("将先执行 launchctl bootout 停止后台任务，再把配置文件移入废纸篓（可随时从废纸篓还原）。"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("取消")) {
                    agentState.pendingTrashTargetID = nil
                }
                .keyboardShortcut(.cancelAction)

                Button(L("停止并移入废纸篓"), role: .destructive) {
                    agentState.pendingTrashTargetID = nil
                    controller.trashLaunchAgent(item, configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
                .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    // MARK: - 小组件与辅助函数

    private func checkboxButton(
        checked: Bool,
        disabled: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(checked ? Color.accentColor : Color.secondary.opacity(0.6))
                .opacity(disabled ? 0.4 : 1)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func statusBadge(
        text: String,
        symbol: String?,
        tint: Color,
        textColor: Color
    ) -> some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(tint == .secondary
                    ? SettingsPalette(colorScheme).subSurfaceFill
                    : tint.opacity(colorScheme == .dark ? 0.20 : 0.12))
        )
        .fixedSize()
    }

    @ViewBuilder
    private func taskStatusBadge(_ status: MaintenanceTaskRunStatus) -> some View {
        switch status {
        case .pending:
            Text(L("待执行"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L("运行中"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MaintenanceContrastColor.actionBlueText(colorScheme))
            }
        case .succeeded:
            statusBadge(
                text: L("已完成"),
                symbol: "checkmark.circle.fill",
                tint: .green,
                textColor: MaintenanceContrastColor.successText(colorScheme)
            )
        case .skipped:
            statusBadge(
                text: L("已跳过"),
                symbol: "minus.circle.fill",
                tint: .orange,
                textColor: MaintenanceContrastColor.warningText(colorScheme)
            )
        case .failed:
            statusBadge(
                text: L("失败"),
                symbol: "exclamationmark.circle.fill",
                tint: .red,
                textColor: MaintenanceContrastColor.dangerText(colorScheme)
            )
        }
    }

    private func stepSymbol(_ status: MaintenanceTaskRunStatus) -> String {
        switch status {
        case .succeeded: "checkmark.circle.fill"
        case .skipped: "minus.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .pending: "circle.dashed"
        }
    }

    private func stepColor(_ status: MaintenanceTaskRunStatus) -> Color {
        switch status {
        case .succeeded: MaintenanceContrastColor.successText(colorScheme)
        case .skipped: MaintenanceContrastColor.neutralText(colorScheme)
        case .failed: MaintenanceContrastColor.dangerText(colorScheme)
        case .running: MaintenanceContrastColor.actionBlueText(colorScheme)
        case .pending: .secondary
        }
    }

    private func relativeCheckedText(_ date: Date) -> String {
        let elapsed = Int(max(0, Date().timeIntervalSince(date)))
        if elapsed < 45 {
            return L("刚刚")
        }
        let minutes = max(1, elapsed / 60)
        return L("%ld 分钟前", minutes)
    }

    private func buildReportSummaryText(_ report: SystemMaintenanceRunReport) -> String {
        let allOK = report.failedCount == 0 && report.skippedCount == 0
        var lines: [String] = [
            allOK
                ? L("系统维护完成 · 成功 %ld 项", report.succeededCount)
                : L("部分完成 · 成功 %ld / 跳过 %ld / 失败 %ld", report.succeededCount, report.skippedCount, report.failedCount),
        ]
        if report.totalFreedBytes > 0 {
            lines.append(L("已释放磁盘 %@", CleanerByteFormatter.format(report.totalFreedBytes)))
        }
        if report.totalReclaimedMemoryBytes > 0 {
            lines.append(L("回收内存 %@", CleanerByteFormatter.format(report.totalReclaimedMemoryBytes)))
        }
        for step in report.steps {
            let statusWord: String = {
                switch step.status {
                case .succeeded: L("已完成")
                case .skipped: L("已跳过")
                case .failed: L("失败")
                case .running: L("运行中")
                case .pending: L("待执行")
                }
            }()
            lines.append("- [\(statusWord)] \(step.title) (\(String(format: "%.1fs", step.durationSeconds)))")
        }
        return lines.joined(separator: "\n")
    }

    private func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let parent = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
        }
    }
}
