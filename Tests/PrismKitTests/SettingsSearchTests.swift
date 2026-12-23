// SPDX-License-Identifier: MIT

import Testing
@testable import PrismKit

@Suite("设置搜索")
struct SettingsSearchTests {
    private func first(_ query: String) -> SettingsItem.ID? {
        SettingsItem.search(query).first?.id
    }

    private func finds(_ query: String, _ id: SettingsItem.ID) -> Bool {
        SettingsItem.search(query).contains { $0.id == id }
    }

    @Test func chineseTitle() {
        #expect(first("显示器缩放") == .displayScale)
        #expect(finds("刷新率", .refreshRate))
    }

    @Test func pinyinAndInitials() {
        #expect(finds("suof", .displayScale))
        #expect(finds("xsqsf", .displayScale))
        #expect(finds("dlsz", .launchAtLogin))
    }

    @Test func keywords() {
        #expect(finds("截图", .captureShortcuts))
        #expect(finds("退出", .quitApp))
        #expect(finds("开机", .launchAtLogin))
        #expect(finds("Option+V", .clipboardEnabled))
        #expect(finds("⌘V", .clipboardEnabled))
        #expect(finds("language", .language))
        #expect(finds("更新", .version))
        #expect(finds("update", .autoUpdate))
        #expect(finds("版本", .version))
    }

    @Test func titlesComeFirst() {
        // 标题里有的排在只是关键词里有的前面
        #expect(first("剪贴板历史") == .clipboardEnabled)
    }

    @Test func performanceReadings() {
        #expect(first("监控") == .performanceEnabled)
        #expect(finds("性能监控", .performanceEnabled))
        #expect(finds("排序", .performanceEnabled))
        #expect(first("CPU") == .cpuUsage)
        #expect(first("GPU") == .gpuUsage)
        #expect(first("内存") == .memoryUsage)
        #expect(finds("温度", .chipTemperature))
        #expect(finds("网速", .networkSpeed))
        #expect(finds("network", .networkSpeed))
        #expect(finds("隐藏菜单栏图标", .hideMenuBarIcon))
        #expect(SettingsItem.search("隐藏菜单栏中的 Mac顺 图标").isEmpty)
        #expect(finds("ram", .memoryUsage))
        #expect(finds("菜单栏", .performanceEnabled))
        #expect(first("刷新间隔") == .performanceRefreshInterval)
        #expect(finds("refresh", .performanceRefreshInterval))
    }

    @Test func contentEngineSearchTerms() {
        #expect(first("检索方式") == .contentEngine)
        #expect(finds("聚焦", .contentEngine))
        #expect(finds("spotlight", .contentEngine))
        #expect(finds("轻量", .contentEngine))
    }

    @Test func noMatch() {
        #expect(SettingsItem.search("zzzzqqq").isEmpty)
        #expect(SettingsItem.search("  ").isEmpty)
    }

    @Test func idsAreUnique() {
        #expect(Set(SettingsItem.all.map(\.id)).count == SettingsItem.all.count)
    }

    @Test func menuBarHidingAndRemovedGleaning() {
        #expect(first("隐藏菜单栏图标") == .hideMenuBarIcon)
        #expect(finds("任务栏", .hideMenuBarIcon))
        #expect(finds("隐藏任务栏", .hideMenuBarIcon))
        #expect(finds("打开设置快捷键", .openSettingsShortcut))
        #expect(finds("hide menu bar", .hideMenuBarIcon))
        #expect(SettingsItem.search("拾穗计划").isEmpty)
        #expect(SettingsItem.search("贴靠助手").isEmpty)
        #expect(SettingsItem.search("指针速度").isEmpty)
        #expect(SettingsItem.search("鼠标侧键").isEmpty)
    }

    @Test func groupsCoverAllSettingsTabs() {
        let grouped = SettingsGroup.allCases.flatMap(\.tabs)
        #expect(SettingsGroup.allCases.count == 3)
        #expect(SettingsTab.settings.count == 20)
        #expect(grouped == SettingsTab.settings)
        #expect(Set(grouped) == Set(SettingsTab.settings))
    }

    @Test func splitSystemTabsSearchTargets() {
        #expect(finds("输入法", .autoSwitchInputSource))
        #expect(SettingsItem.all.first { $0.id == .autoSwitchInputSource }?.tab == .inputSource)
        #expect(finds("输入法浮标", .inputSourceIndicator))
        #expect(SettingsItem.all.first { $0.id == .inputSourceIndicator }?.tab == .inputSource)

        #expect(finds("麦克风", .lockMicrophone))
        #expect(SettingsItem.all.first { $0.id == .lockMicrophone }?.tab == .microphone)
        #expect(finds("闭麦", .toggleMicMute))
        #expect(SettingsItem.all.first { $0.id == .toggleMicMute }?.tab == .microphone)

        #expect(first("防休眠") == .keepAwake)
        #expect(SettingsItem.all.first { $0.id == .keepAwake }?.tab == .keepAwake)

        #expect(finds("演示模式", .presentationMode))
        #expect(SettingsItem.all.first { $0.id == .presentationMode }?.tab == .presentationMode)
        #expect(SettingsItem.all.first { $0.id == .presentationModeShortcut }?.tab == .presentationMode)

        #expect(finds("系统清理", .cleanerEnabled))
        #expect(finds("清理与升级", .cleanerEnabled))
        #expect(SettingsItem.all.first { $0.id == .cleanerEnabled }?.tab == .cleaner)
        #expect(SettingsItem.all.first { $0.id == .cleanerShortcut }?.tab == .cleaner)
        #expect(SettingsItem.all.first { $0.id == .cleanerDeletionMode }?.tab == .cleaner)
        #expect(SettingsItem.all.first { $0.id == .cleanerEngine }?.tab == .cleaner)

        #expect(first("防误触") == .quitGuard)
        #expect(SettingsItem.all.first { $0.id == .quitGuard }?.tab == .quitGuard)
    }

    @Test func otherGlobalShortcutsExcludesRequestedSlot() {
        var config = AppConfig()
        let capture = WinShortcut(keyCode: KeyCode.a, modifiers: [.ctrl, .alt])
        let scroll = WinShortcut(keyCode: KeyCode.l, modifiers: [.ctrl, .alt])
        let colorPicker = WinShortcut(keyCode: KeyCode.k, modifiers: [.ctrl, .alt])
        let recording = WinShortcut(keyCode: KeyCode.r, modifiers: [.ctrl, .alt])
        let micMute = WinShortcut(keyCode: KeyCode.m, modifiers: [.ctrl, .alt])
        let settings = WinShortcut(keyCode: KeyCode.comma, modifiers: [.ctrl, .alt])
        let cleaner = WinShortcut(keyCode: KeyCode.f, modifiers: [.ctrl, .alt])
        config.keyboard.captureShortcut = capture
        config.capture.scrollCaptureShortcut = scroll
        config.capture.colorPickerShortcut = colorPicker
        config.recording.shortcut = recording
        config.enhancements.toggleMicMuteShortcut = micMute
        config.general.openSettingsShortcut = settings
        config.cleaner.openShortcut = cleaner

        let excludingOpenSettings = config.otherGlobalShortcuts(excluding: .openSettings)
        #expect(excludingOpenSettings.contains(capture))
        #expect(excludingOpenSettings.contains(scroll))
        #expect(excludingOpenSettings.contains(colorPicker))
        #expect(excludingOpenSettings.contains(recording))
        #expect(excludingOpenSettings.contains(micMute))
        #expect(excludingOpenSettings.contains(cleaner))
        #expect(!excludingOpenSettings.contains(settings))

        let excludingMicMute = config.otherGlobalShortcuts(excluding: .toggleMicMute)
        #expect(excludingMicMute.contains(capture))
        #expect(excludingMicMute.contains(scroll))
        #expect(excludingMicMute.contains(colorPicker))
        #expect(excludingMicMute.contains(recording))
        #expect(excludingMicMute.contains(settings))
        #expect(excludingMicMute.contains(cleaner))
        #expect(!excludingMicMute.contains(micMute))

        let excludingOpenCleaner = config.otherGlobalShortcuts(excluding: .openCleaner)
        #expect(excludingOpenCleaner.contains(capture))
        #expect(excludingOpenCleaner.contains(scroll))
        #expect(excludingOpenCleaner.contains(colorPicker))
        #expect(excludingOpenCleaner.contains(recording))
        #expect(excludingOpenCleaner.contains(micMute))
        #expect(excludingOpenCleaner.contains(settings))
        #expect(!excludingOpenCleaner.contains(cleaner))

        let excludingRecording = config.otherGlobalShortcuts(excluding: .startRecording)
        #expect(excludingRecording.contains(capture))
        #expect(excludingRecording.contains(scroll))
        #expect(excludingRecording.contains(colorPicker))
        #expect(excludingRecording.contains(settings))
        #expect(!excludingRecording.contains(recording))

        let excludingScroll = config.otherGlobalShortcuts(excluding: .captureScroll)
        #expect(excludingScroll.contains(capture))
        #expect(excludingScroll.contains(colorPicker))
        #expect(excludingScroll.contains(recording))
        #expect(!excludingScroll.contains(scroll))

        let excludingColorPicker = config.otherGlobalShortcuts(excluding: .captureColorPicker)
        #expect(excludingColorPicker.contains(capture))
        #expect(excludingColorPicker.contains(scroll))
        #expect(excludingColorPicker.contains(recording))
        #expect(!excludingColorPicker.contains(colorPicker))
    }

    @Test func clipboardSectionMapping() {
        #expect(SettingsItem.clipboardSection(for: .clipboardSyncEnabled) == .sync)
        #expect(SettingsItem.clipboardSection(for: .clipboardSyncDevices) == .sync)
        #expect(SettingsItem.clipboardSection(for: .clipboardSyncAutoWrite) == .sync)
        #expect(SettingsItem.clipboardSection(for: .clipboardSyncFiles) == .sync)
        #expect(SettingsItem.clipboardSection(for: .clipboardSyncManualPeers) == .sync)
        #expect(SettingsItem.clipboardSection(for: .clipboardEnabled) == .history)
        #expect(SettingsItem.clipboardSection(for: .clearHistory) == .history)
        #expect(SettingsItem.clipboardSection(for: .clipboardPhoneShare) == .history)
        #expect(SettingsItem.clipboardSection(for: .clipboardHoverPreview) == .history)
        #expect(SettingsItem.clipboardSection(for: .clipboardDefaultFilter) == .history)
        #expect(SettingsItem.clipboardSection(for: .clipboardBatchSeparator) == .history)
        #expect(SettingsItem.clipboardSection(for: .displayScale) == nil)
    }

    @Test func newFeatureDiscoverySearchTargets() {
        #expect(SettingsItem.search("系统清理").contains { $0.tab == .cleaner })
        #expect(SettingsItem.search("清理与升级").contains { $0.tab == .cleaner })
        #expect(SettingsItem.search("应用升级").contains { $0.tab == .cleaner })
        #expect(SettingsItem.search("mise").contains { $0.tab == .cleaner })
        #expect(SettingsItem.search("Homebrew").contains { $0.tab == .cleaner })
        #expect(SettingsItem.search("演示模式").contains { $0.tab == .presentationMode })
        #expect(SettingsItem.search("手机互传").contains { $0.id == .clipboardPhoneShare && $0.tab == .clipboard })
        #expect(SettingsItem.search("悬停预览").contains { $0.id == .clipboardHoverPreview && $0.tab == .clipboard })
        #expect(SettingsItem.search("一键抠图").contains { $0.tab == .capture })
        #expect(SettingsItem.search("长截图").contains { $0.tab == .capture })
        #expect(SettingsItem.search("滚动长截图快捷键").contains { $0.id == .captureScrollShortcut && $0.tab == .capture })
        #expect(SettingsItem.search("屏幕取色快捷键").contains { $0.id == .captureColorShortcut && $0.tab == .capture })
        #expect(SettingsItem.search("选区录屏").contains { $0.id == .recordingEnabled && $0.tab == .recording })
        #expect(SettingsItem.search("录屏").contains { $0.id == .recordingEnabled && $0.tab == .recording })
        #expect(SettingsItem.search("辅助打码").contains { $0.tab == .capture })
        #expect(SettingsItem.search("对话框").contains { $0.tab == .fileSearch })
        #expect(SettingsItem.search("快捷动作").contains { $0.tab == .fileSearch })
        #expect(SettingsItem.search("监听端口").contains { $0.tab == .performance })
        #expect(SettingsItem.search("Status Trio").contains { $0.tab == .statusTrio })
        #expect(SettingsItem.search("状态三合一").contains { $0.id == .statusTrioEnabled && $0.tab == .statusTrio })
        #expect(SettingsItem.search("融入监控").contains { $0.id == .statusTrioPlacement && $0.tab == .statusTrio })
        #expect(SettingsItem.search("控制浮窗").contains { $0.id == .statusTrioPopoverEnabled && $0.tab == .statusTrio })
        #expect(SettingsItem.search("滚轮调节音量").contains { $0.id == .statusTrioScrollVolume && $0.tab == .statusTrio })
        #expect(SettingsItem.search("充电模式").contains { $0.id == .chargingMode && $0.tab == .battery })
        #expect(SettingsItem.search("AI 工作台").contains { $0.tab == .aiCenter })
        #expect(SettingsItem.search("Ollama").contains { $0.id == .aiCenterEngine && $0.tab == .aiCenter })
        #expect(SettingsItem.search("hf-mirror").contains { $0.id == .aiCenterMirrors && $0.tab == .aiCenter })
        #expect(SettingsItem.search("下载工具").contains { $0.id == .downloadsEnabled && $0.tab == .downloads })
        #expect(SettingsItem.search("aria2").contains { $0.id == .downloadsEngine && $0.tab == .downloads })
        #expect(SettingsItem.search("默认下载目录").contains { $0.id == .downloadsDirectory && $0.tab == .downloads })
        #expect(SettingsItem.search("代理模式").contains { $0.id == .downloadsProxy && $0.tab == .downloads })
        #expect(SettingsItem.search("剪贴板链接").contains { $0.id == .downloadsClipboard && $0.tab == .downloads })
        #expect(SettingsItem.search("下载中心快捷键").contains { $0.id == .downloadsShortcut && $0.tab == .downloads })
        let dlShortcut = WinShortcut(keyCode: KeyCode.d, modifiers: [.ctrl, .alt])
        var dlKB = KeyboardConfig()
        dlKB.layout = .windows
        let dlMapper = KeyMapper(config: dlKB)
        let dlCtx = KeyContext(
            appKind: .normal,
            clipboardEnabled: true,
            downloadsEnabled: true,
            openDownloadWorkbenchShortcut: dlShortcut
        )
        #expect(dlMapper.action(keyCode: KeyCode.d, flags: [.maskControl, .maskAlternate], context: dlCtx) == .command(.openDownloadWorkbench))
        #expect(SettingsItem.search("AlDente").contains { $0.id == .chargingMode && $0.tab == .battery })
        #expect(SettingsItem.search("航行模式").contains { $0.id == .chargingSailing && $0.tab == .battery })
        #expect(SettingsItem.search("高温暂停").contains { $0.id == .chargingHeatProtection && $0.tab == .battery })
    }

    @Test func selectionMoveAndOpenSwitchesSection() {
        let selection = SettingsSelection()
        selection.moveSearchSelection(1, count: 3)
        #expect(selection.selectedSearchIndex == 1)
        selection.moveSearchSelection(-1, count: 3)
        #expect(selection.selectedSearchIndex == 0)
        selection.moveSearchSelection(-1, count: 3)
        #expect(selection.selectedSearchIndex == 2)
        selection.moveSearchSelection(1, count: 3)
        #expect(selection.selectedSearchIndex == 0)

        let syncItem = SettingsItem.all.first { $0.id == .clipboardSyncDevices }
        #expect(syncItem != nil)
        if let syncItem {
            selection.open(syncItem)
            #expect(selection.tab == .clipboard)
            #expect(selection.clipboardSection == .sync)
            #expect(selection.opened == .clipboardSyncDevices)
            #expect(selection.highlight == .clipboardSyncDevices)
        }
    }
}
