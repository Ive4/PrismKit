// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var state: AppState
    let clipboardProvider: @MainActor () -> ClipboardController
    @ObservedObject var selection: SettingsSelection
    @Environment(\.colorScheme) private var colorScheme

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
        let palette = SettingsPalette(colorScheme)
        // 不用 NavigationSplitView：改用双栏容器配极细分隔线，保证全高度玻璃侧栏与自定义卡片画布无缝衔接。
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)
                .background {
                    VisualEffect(material: .sidebar).ignoresSafeArea()
                }
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }

            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 740, idealWidth: 820, minHeight: 540, idealHeight: 660)
    }

    private var sidebar: some View {
        let palette = SettingsPalette(colorScheme)
        return VStack(alignment: .leading, spacing: 0) {
            SettingsSearchField(
                selection: selection,
                onMove: { selection.moveSearchSelection($0, count: searchResults.count) },
                onSubmit: { openSelectedSearchResult() },
                onCancel: { selection.clearSearch() }
            )
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)

            if selection.query.trimmingCharacters(in: .whitespaces).isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(SettingsGroup.allCases) { group in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 2)

                                ForEach(group.tabs) { tab in
                                    sidebarButton(tab)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
            } else {
                SettingsSearchResults(selection: selection, results: searchResults) {
                    selection.open($0)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 6) {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                if !state.allGood {
                    Button {
                        selection.reveal(.grantAll, in: .general)
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                                Text(L("部分权限未开启"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.orange.opacity(hovering ? 0.18 : 0.12))
                            )
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                }

                SidebarVersion(updater: Updater.shared, ink: .secondary) {
                    selection.reveal(.version, in: .general)
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 10)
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
            tint: tab.tint,
            title: tab.title,
            isSelected: selected,
            action: { selection.tab = tab }
        ) { activeSelected in
            if tab == .clipboard,
               configStore.config.clipboard.enabled,
               state.pasteboardAccess == .allowed,
               configStore.config.clipboard.sync.enabled {
                ClipboardSyncBadgeDot(activeSelected: activeSelected, sync: clipboardProvider().sync)
            } else if let badge = sidebarBadge(for: tab) {
                Circle()
                    .fill(badge.color.gradient)
                    .frame(width: 7, height: 7)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(activeSelected ? 0.8 : 0), lineWidth: 1)
                    )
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
        case .voiceInput:
            VoiceInputSettingsView(
                config: $configStore.config.voiceInput,
                controller: VoiceInputController.shared,
                state: state,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .voiceInputToggle)
            )
        case .aiCenter:
            AICenterSettingsView(
                config: $configStore.config.aiCenter,
                controller: AIWorkbenchController.shared,
                configStore: configStore,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openAIWorkbench)
            )
        case .downloads:
            DownloadSettingsView(
                config: $configStore.config.downloads,
                controller: DownloadWorkbenchController.shared,
                configStore: configStore,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openDownloadWorkbench)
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
                cleanerEnabled: configStore.config.cleaner.enabled,
                statusTrioConfig: $configStore.config.statusTrio,
                onOpenCleanerSettings: { selection.reveal(.cleanerEnabled, in: .cleaner) },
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
        case .cleaner:
            CleanerSettingsPageView(
                config: $configStore.config.cleaner,
                controller: CleanerController.shared,
                appUpdateConfig: $configStore.config.appUpdate,
                appUpdateController: AppUpdateController.shared,
                otherShortcuts: configStore.config.otherGlobalShortcuts(excluding: .openCleaner)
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

    private func sidebarBadge(for tab: SettingsTab) -> SidebarRow.Badge? {
        switch tab {
        case .general where !state.allGood:
            return .init(color: .orange, help: L("需要授权"))
        case .clipboard where configStore.config.clipboard.enabled && state.pasteboardAccess != .allowed:
            return .init(color: .orange, help: L("需要授权"))
        case .battery where configStore.config.charging.mode != .system:
            return .init(color: .green, help: configStore.config.charging.mode.title)
        case .downloads where DownloadWorkbenchController.isInstantiated && DownloadWorkbenchController.shared.failedCount > 0:
            return .init(color: .orange, help: L("%ld 失败", DownloadWorkbenchController.shared.failedCount))
        case .downloads where DownloadWorkbenchController.isInstantiated && DownloadWorkbenchController.shared.activeCount > 0:
            return .init(color: .blue, help: L("%ld 进行中", DownloadWorkbenchController.shared.activeCount))
        default:
            return nil
        }
    }
}

/// 侧栏最下面的版本号，有新版本时跟着提示。点一下到“通用”里的更新
private struct SidebarVersion: View {
    @ObservedObject var updater: Updater
    let ink: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 5) {
                    Text(L("PrismKit %@", AppVersion.display))
                        .foregroundStyle(ink)
                    Spacer(minLength: 4)
                    if let release = updater.available {
                        Text(L("· 有新版本 %@", release.version))
                            .foregroundStyle(.tint)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.065 : 0))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(L("检查更新"))
    }
}

private struct ClipboardSyncBadgeDot: View {
    let activeSelected: Bool
    @ObservedObject var sync: ClipboardSyncService

    private var badge: SidebarRow.Badge? {
        let count = sync.connectedPeers.count
        if sync.isPaused {
            return .init(color: .orange, help: L("已暂停共享"))
        }
        if count > 0 {
            return .init(color: .green, help: L("已连接 %ld 台设备", count))
        }
        return nil
    }

    var body: some View {
        if let badge {
            Circle()
                .fill(badge.color.gradient)
                .frame(width: 7, height: 7)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(activeSelected ? 0.8 : 0), lineWidth: 1)
                )
                .help(badge.help)
        }
    }
}

private struct SidebarRow: View {
    struct Badge {
        let color: Color
        let help: String
    }

    let tab: SettingsTab
    let selected: Bool
    let badge: Badge?

    var body: some View {
        HStack(spacing: 9) {
            IconBadge(symbol: tab.symbol, tint: tab.tint, size: 22)
            Text(tab.title)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .lineLimit(1)
            Spacer(minLength: 0)
            if let badge {
                Circle()
                    .fill(badge.color.gradient)
                    .frame(width: 7, height: 7)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(selected ? 0.8 : 0), lineWidth: 1)
                    )
                    .help(badge.help)
            }
        }
    }
}
