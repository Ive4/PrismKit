// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var state: AppState
    let clipboardProvider: @MainActor () -> ClipboardController
    @ObservedObject var selection: SettingsSelection

    static let sidebarWidth: CGFloat = PrismLayout.sidebarWidth

    init(
        configStore: ConfigStore,
        state: AppState,
        clipboardProvider: @escaping @MainActor () -> ClipboardController,
        selection: SettingsSelection
    ) {
        self.configStore = configStore
        self.state = state
        self.clipboardProvider = clipboardProvider
        self.selection = selection
    }

    var body: some View {
        // 对标 Purge：纯色 surfaceCard 侧栏 + 1pt borderSubtle 细线 + surfaceBase 主画布。
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)
                .background(PrismColors.surfaceCard.ignoresSafeArea())

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(width: 1)
                .frame(maxHeight: .infinity)
                .ignoresSafeArea()

            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PrismColors.surfaceBase.ignoresSafeArea())
        }
        .tint(PrismColors.textPrimary)
        .frame(minWidth: 740, idealWidth: 860, minHeight: 540, idealHeight: 680)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            PrismBrandMark(title: "PrismKit")
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.bottom, PrismSpacing.small)

            SettingsSearchField(
                selection: selection,
                onMove: { selection.moveSearchSelection($0, count: searchResults.count) },
                onSubmit: { openSelectedSearchResult() },
                onCancel: { selection.clearSearch() }
            )
            .padding(.horizontal, PrismSpacing.small)
            .padding(.bottom, PrismSpacing.small)

            if selection.query.trimmingCharacters(in: .whitespaces).isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: PrismSpacing.small) {
                        ForEach(SettingsGroup.allCases) { group in
                            VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                                Text(group.title)
                                    .font(PrismTypography.metadata.weight(.semibold))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .padding(.horizontal, PrismSpacing.xSmall)
                                    .padding(.bottom, PrismSpacing.xxxSmall)
                                    .accessibilityAddTraits(.isHeader)

                                ForEach(group.tabs) { tab in
                                    sidebarButton(tab)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, PrismSpacing.small)
                    .padding(.bottom, PrismSpacing.small)
                }
            } else {
                SettingsSearchResults(selection: selection, results: searchResults) {
                    selection.open($0)
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.bottom, PrismSpacing.xSmall)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: PrismSpacing.xSmall) {
                if !state.allGood {
                    Button {
                        selection.reveal(.grantAll, in: .general)
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: PrismSpacing.xxSmallPlus) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(PrismColors.statusCheckText)
                                Text(L("部分权限未开启"))
                                    .font(PrismTypography.callout.weight(.medium))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                            .padding(.horizontal, PrismSpacing.small)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                                    .fill(hovering ? PrismColors.statusCheckFill.opacity(0.9) : PrismColors.statusCheckFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                                    .strokeBorder(PrismColors.statusCheckText.opacity(0.22), lineWidth: 0.5)
                            )
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                }

                SidebarVersion(updater: Updater.shared) {
                    selection.reveal(.version, in: .general)
                }
            }
            .padding(.horizontal, PrismSpacing.small)
            .padding(.bottom, PrismSpacing.small)
        }
    }

    private var searchResults: [SettingsItem] {
        Array(SettingsItem.search(selection.query).prefix(14))
    }

    private func openSelectedSearchResult() {
        guard !searchResults.isEmpty else { return }
        let idx = min(max(selection.selectedSearchIndex, 0), searchResults.count - 1)
        selection.open(searchResults[idx])
    }

    private func sidebarButton(_ tab: SettingsTab) -> some View {
        let selected = selection.tab == tab
        return PrismSidebarRow(
            symbol: tab.symbol,
            customIcon: tab == .aiSessions ? AnyView(AIHubBrandIconView(variant: .mono, size: 17, fallbackSymbol: tab.symbol)) : nil,
            tint: tab.tint,
            title: tab.title,
            isSelected: selected,
            action: { selection.tab = tab }
        ) { _ in
            if tab == .clipboard,
               configStore.config.clipboard.enabled,
               state.pasteboardAccess == .allowed,
               configStore.config.clipboard.sync.enabled {
                ClipboardSyncBadgeDot(sync: clipboardProvider().sync)
            } else if let badge = sidebarBadge(for: tab) {
                Circle()
                    .fill(badge.color)
                    .frame(width: 6, height: 6)
                    .help(badge.help)
            }
        }
    }

    @ViewBuilder
    private var page: some View {
        switch selection.tab {
        case .capture:
            CaptureSettingsView(
                keyboard: $configStore.config.keyboard,
                capture: $configStore.config.capture,
                translationEnabled: configStore.config.translation.enabled,
                translationCaptureShortcut: $configStore.config.translation.captureShortcut,
                otherShortcuts: { configStore.config.otherGlobalShortcuts(excluding: $0) }
            )
        case .recording:
            RecordingSettingsView(
                recording: $configStore.config.recording,
                otherShortcuts: { configStore.config.otherGlobalShortcuts(excluding: $0) }
            )
        case .clipboard:
            let clipboard = clipboardProvider()
            ClipboardSettingsView(
                config: $configStore.config.clipboard,
                store: clipboard.store,
                sync: clipboard.sync,
                state: state,
                otherShortcuts: { configStore.config.otherGlobalShortcuts(excluding: $0) },
                onCopyInviteCode: { clipboard.copySensitiveTextLocally($0) }
            )
        case .fileSearch:
            FileSearchSettingsView(
                config: $configStore.config.fileSearch,
                translationEnabled: configStore.config.translation.enabled,
                translationSearchEnabled: $configStore.config.translation.searchPrefixEnabled,
                index: FileIndex.shared,
                contentIndex: ContentIndex.shared
            )
        case .translation:
            TranslationSettingsView(
                config: $configStore.config.translation,
                otherShortcuts: { configStore.config.otherGlobalShortcuts(excluding: $0) }
            )
        case .archive:
            ArchiveSettingsPageView(
                config: $configStore.config.archive,
                controller: ArchiveController.shared,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openArchive)
            )
        case .inputSource:
            InputSourceSettingsView(
                config: $configStore.config.enhancements,
                inputSwitcher: InputSourceSwitcher.shared,
                state: state
            )
        case .downloads:
            DownloadSettingsView(
                config: $configStore.config.downloads,
                controller: DownloadWorkbenchController.shared,
                configStore: configStore,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openDownloadWorkbench)
            )
        case .localModels:
            LocalModelSettingsView(
                config: $configStore.config.localModels,
                controller: LocalModelController.shared,
                configStore: configStore,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openLocalModels)
            )
        case .aiSessions:
            AISessionSettingsView(
                config: $configStore.config.aiSessions,
                controller: AISessionController.shared,
                configStore: configStore,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openAISessions)
            )
        case .display:
            DisplaySettingsView(model: DisplayScalingModel.shared, config: $configStore.config.display)
        case .microphone:
            MicrophoneSettingsView(
                config: $configStore.config.enhancements,
                micLocker: MicrophoneLocker.shared,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .toggleMicMute)
            )
        case .performance:
            PerformanceSettings(
                config: $configStore.config.performance,
                monitor: PerformanceMonitor.shared,
                menuBarIconHidden: $configStore.config.general.hideMenuBarIcon,
                statusTrioConfig: $configStore.config.statusTrio,
                onOpenStatusTrioSettings: { selection.tab = .statusTrio },
                windowVisible: selection.windowVisible
            )
        case .battery:
            BatteryChargingSettingsView(
                config: $configStore.config.charging,
                configStore: configStore,
                manager: ChargingManager.shared,
                windowVisible: selection.windowVisible
            )
        case .statusTrio:
            StatusTrioSettingsView(
                config: $configStore.config.statusTrio,
                service: StatusTrioService.shared,
                menuBarIconHidden: $configStore.config.general.hideMenuBarIcon,
                performanceConfig: configStore.config.performance,
                onOpenPerformanceSettings: { selection.tab = .performance },
                windowVisible: selection.windowVisible
            )
        case .keepAwake:
            KeepAwakeSettingsView(
                config: $configStore.config.enhancements,
                keepAwake: KeepAwakeManager.shared
            )
        case .presentationMode:
            PresentationModeSettingsView(
                config: $configStore.config.enhancements,
                presentation: PresentationModeManager.shared,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .togglePresentationMode)
            )
        case .quitGuard:
            QuitGuardSettingsView(
                config: $configStore.config.enhancements,
                state: state
            )
        case .general:
            GeneralSettingsView(
                state: state,
                general: $configStore.config.general,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openSettings),
                update: $configStore.config.update,
                updater: Updater.shared,
                configStore: configStore
            )
        }
    }

    private func sidebarBadge(for tab: SettingsTab) -> SidebarBadge? {
        switch tab {
        case .general where !state.allGood:
            return .init(color: PrismColors.statusCheckText, help: L("需要授权"))
        case .clipboard where configStore.config.clipboard.enabled && state.pasteboardAccess != .allowed:
            return .init(color: PrismColors.statusCheckText, help: L("需要授权"))
        case .battery where configStore.config.charging.mode != .system:
            return .init(color: PrismColors.statusSafeText, help: configStore.config.charging.mode.title)
        case .downloads where DownloadWorkbenchController.isInstantiated && DownloadWorkbenchController.shared.failedCount > 0:
            return .init(color: PrismColors.statusCheckText, help: L("%ld 失败", DownloadWorkbenchController.shared.failedCount))
        case .downloads where DownloadWorkbenchController.isInstantiated && DownloadWorkbenchController.shared.activeCount > 0:
            return .init(color: PrismColors.statusInfoText, help: L("%ld 进行中", DownloadWorkbenchController.shared.activeCount))
        case .localModels where LocalModelController.isInstantiated && !LocalModelController.shared.runningWorkers.isEmpty:
            return .init(color: PrismColors.statusSafeText, help: L("模型常驻内存中"))
        case .localModels where LocalModelController.isInstantiated && LocalModelController.shared.hasActiveDownloads:
            return .init(color: PrismColors.statusInfoText, help: L("模型下载中"))
        case .aiSessions where AISessionController.isInstantiated && AISessionController.shared.isSyncing:
            return .init(color: PrismColors.statusInfoText, help: L("正在同步节点…"))
        case .aiSessions where AISessionController.isInstantiated && AISessionController.shared.gatewayRunning:
            return .init(color: PrismColors.statusSafeText, help: L("本地检索网关运行中"))
        case .aiSessions where AISessionController.isInstantiated && AISessionController.shared.nodeStates.values.contains(where: \.online):
            return .init(color: PrismColors.statusSafeText, help: L("有在线节点"))
        default:
            return nil
        }
    }
}

private struct SidebarBadge {
    let color: Color
    let help: String
}

/// 侧栏底部摘要卡片（对齐 Purge `SidebarSummaryView` 风格），显示当前版本与更新提示。
private struct SidebarVersion: View {
    @ObservedObject var updater: Updater
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: PrismSpacing.xxSmallPlus) {
                    Text(L("PrismKit %@", AppVersion.display))
                        .font(PrismTypography.callout.weight(.medium).monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer(minLength: 4)
                    if let release = updater.available {
                        Text(L("· 有新版本 %@", release.version))
                            .font(PrismTypography.metadataEmphasis.monospacedDigit())
                            .foregroundStyle(PrismColors.statusSafeText)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        .fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(L("检查更新"))
    }
}

private struct ClipboardSyncBadgeDot: View {
    @ObservedObject var sync: ClipboardSyncService

    private var badge: SidebarBadge? {
        let count = sync.connectedPeers.count
        if sync.isPaused {
            return .init(color: PrismColors.statusCheckText, help: L("已暂停共享"))
        }
        if count > 0 {
            return .init(color: PrismColors.statusSafeText, help: L("已连接 %ld 台设备", count))
        }
        return nil
    }

    var body: some View {
        if let badge {
            Circle()
                .fill(badge.color)
                .frame(width: 6, height: 6)
                .help(badge.help)
        }
    }
}
