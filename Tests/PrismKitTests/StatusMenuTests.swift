// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
@testable import PrismKit

@Suite("菜单栏右键菜单")
@MainActor
struct StatusMenuTests {
    private func assertCleanSeparatorsAndAutoenable(in menu: NSMenu) {
        #expect(menu.autoenablesItems == false)
        let items = menu.items
        #expect(!items.isEmpty)
        #expect(items.first?.isSeparatorItem == false)
        #expect(items.last?.isSeparatorItem == false)

        for index in items.indices {
            if items[index].isSeparatorItem && index + 1 < items.count {
                #expect(items[index + 1].isSeparatorItem == false)
            }
            if items[index].isSectionHeader {
                #expect(index + 1 < items.count)
                #expect(items[index + 1].isSeparatorItem == false)
                #expect(items[index + 1].isSectionHeader == false)
            }
            if let submenu = items[index].submenu {
                assertCleanSeparatorsAndAutoenable(in: submenu)
            }
        }
    }

    private func titles(in menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    private func sectionHeaders(in menu: NSMenu) -> [String] {
        menu.items.filter(\.isSectionHeader).map(\.title)
    }

    private func item(titled title: String, in menu: NSMenu) -> NSMenuItem? {
        menu.items.first { !$0.isSeparatorItem && !$0.isSectionHeader && $0.title == title }
    }

    @Test func defaultLayoutHierarchyAndFooter() throws {
        let config = AppConfig()
        let snapshot = StatusMenu.ContextMenuSnapshot(config: config)
        let menu = StatusMenu.buildContextMenu(snapshot: snapshot, target: nil)

        assertCleanSeparatorsAndAutoenable(in: menu)

        #expect(sectionHeaders(in: menu) == [
            L("屏幕采集"),
            L("效率工具"),
            L("快捷控制"),
        ])

        #expect(item(titled: L("需要授予系统权限…"), in: menu) == nil)
        #expect(item(titled: L("停止录屏"), in: menu) == nil)
        #expect(item(titled: L("显示器"), in: menu) == nil)

        let actualTitles = titles(in: menu)
        #expect(actualTitles == [
            L("屏幕采集"),
            CaptureMode.image.title,
            L("录屏 / GIF"),
            L("屏幕工具"),
            L("效率工具"),
            L("剪贴板历史"),
            L("文件搜索"),
            L("翻译"),
            L("下载中心"),
            L("手机互传"),
            L("压缩与解压"),
            L("本地模型"),
            L("AI 会话汇聚"),
            L("快捷控制"),
            L("防休眠"),
            L("演示模式"),
            L("麦克风静音"),
            L("设置…"),
            L("监控与状态栏"),
            L("退出 PrismKit"),
        ])

        let settingsItem = try #require(item(titled: L("设置…"), in: menu))
        #expect(settingsItem.keyEquivalent == ",")
        #expect(settingsItem.submenu == nil)
        #expect(settingsItem.action != nil)

        let quitItem = try #require(item(titled: L("退出 PrismKit"), in: menu))
        #expect(quitItem.keyEquivalent == "q")

        let count = menu.items.count
        #expect(count >= 4)
        #expect(menu.items[count - 2].isSeparatorItem == true)
        #expect(menu.items[count - 1].title == L("退出 PrismKit"))

        let toolsMenu = try #require(item(titled: L("屏幕工具"), in: menu)?.submenu)
        #expect(sectionHeaders(in: toolsMenu) == [
            L("更多截图"),
            L("延时截图"),
            L("测量与贴图"),
        ])
        #expect(item(titled: L("录制全屏"), in: toolsMenu) != nil)

        let monitorMenu = try #require(item(titled: L("监控与状态栏"), in: menu)?.submenu)
        #expect(titles(in: monitorMenu) == [
            L("打开监控浮窗"),
            L("打开活动监视器"),
            L("监控设置…"),
            L("状态三合一设置…"),
        ])

        let dlSub = try #require(item(titled: L("下载中心"), in: menu)?.submenu)
        #expect(item(titled: L("打开下载中心…"), in: dlSub) != nil)
        #expect(item(titled: L("新建下载…"), in: dlSub) != nil)
        #expect(item(titled: L("下载工具设置…"), in: dlSub) != nil)
    }

    @Test func permissionBannerAppearsAtTopWhenNotAllGood() throws {
        let snapshot = StatusMenu.ContextMenuSnapshot(config: AppConfig(), allGood: false)
        let menu = StatusMenu.buildContextMenu(snapshot: snapshot, target: nil)

        assertCleanSeparatorsAndAutoenable(in: menu)
        let first = try #require(menu.items.first)
        #expect(first.title == L("需要授予系统权限…"))
        #expect(first.action == Selector(("menuOpenGeneralSettings")))
        #expect(first.isEnabled == true)
        #expect(menu.items[1].isSeparatorItem == true)
    }

    @Test func activeRecordingElevatesStopItemAndHidesStartEntries() throws {
        let recordingSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            recordingPhase: .recording
        )
        let recordingMenu = StatusMenu.buildContextMenu(snapshot: recordingSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: recordingMenu)

        let stopItem = try #require(recordingMenu.items.first)
        #expect(stopItem.title == L("停止录屏"))
        #expect(stopItem.isEnabled == true)
        #expect(stopItem.action == Selector(("menuStopRecording")))
        #expect(item(titled: L("录屏 / GIF"), in: recordingMenu) == nil)
        let toolsSub = try #require(item(titled: L("屏幕工具"), in: recordingMenu)?.submenu)
        #expect(item(titled: L("录制全屏"), in: toolsSub) == nil)

        let finalizingSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            recordingPhase: .finalizing
        )
        let finalizingMenu = StatusMenu.buildContextMenu(snapshot: finalizingSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: finalizingMenu)

        let savingItem = try #require(finalizingMenu.items.first)
        #expect(savingItem.title == L("正在保存录屏…"))
        #expect(savingItem.isEnabled == false)
    }

    @Test func disabledModulesAreOmittedAndFullscreenPromotesWithoutCapture() throws {
        var config = AppConfig()
        config.capture.enabled = false
        config.clipboard.enabled = false
        config.clipboard.phoneShareEnabled = false
        config.fileSearch.enabled = false
        config.translation.enabled = false
        config.downloads.enabled = false
        config.archive.enabled = false
        config.localModels.enabled = false
        config.aiSessions.enabled = false
        config.enhancements.presentationModeEnabled = false
        config.performance.enabled = false

        let recordOnlySnapshot = StatusMenu.ContextMenuSnapshot(config: config)
        let recordOnlyMenu = StatusMenu.buildContextMenu(snapshot: recordOnlySnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: recordOnlyMenu)

        #expect(sectionHeaders(in: recordOnlyMenu) == [L("屏幕采集"), L("快捷控制")])
        #expect(item(titled: L("屏幕工具"), in: recordOnlyMenu) == nil)
        #expect(item(titled: L("录屏 / GIF"), in: recordOnlyMenu) != nil)
        #expect(item(titled: L("录制全屏"), in: recordOnlyMenu) != nil)
        #expect(item(titled: L("演示模式"), in: recordOnlyMenu) == nil)

        let monitorMenu = try #require(item(titled: L("监控与状态栏"), in: recordOnlyMenu)?.submenu)
        #expect(item(titled: L("打开监控浮窗"), in: monitorMenu) == nil)
        #expect(item(titled: L("打开活动监视器"), in: monitorMenu) != nil)

        config.recording.enabled = false
        let minimalSnapshot = StatusMenu.ContextMenuSnapshot(config: config)
        let minimalMenu = StatusMenu.buildContextMenu(snapshot: minimalSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: minimalMenu)
        #expect(sectionHeaders(in: minimalMenu) == [L("快捷控制")])
    }

    @Test func activePinsShowCountBadgeAndToggleTitle() throws {
        let hiddenSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            pinCount: 3,
            arePinsHidden: false
        )
        let hiddenMenu = StatusMenu.buildContextMenu(snapshot: hiddenSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: hiddenMenu)
        let hideItem = try #require(item(titled: L("隐藏全部贴图"), in: hiddenMenu))
        #expect(hideItem.badge?.itemCount == 3)

        let shownSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            pinCount: 2,
            arePinsHidden: true
        )
        let shownMenu = StatusMenu.buildContextMenu(snapshot: shownSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: shownMenu)
        let showItem = try #require(item(titled: L("显示全部贴图"), in: shownMenu))
        #expect(showItem.badge?.itemCount == 2)
    }

    @Test func keepAwakeShowsBadgeStateAndAutoRuleRow() throws {
        let manualSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            keepAwakeActive: true,
            keepAwakeManualMode: .minutes30,
            keepAwakeRemaining: "25m"
        )
        let manualMenu = StatusMenu.buildContextMenu(snapshot: manualSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: manualMenu)

        let awakeItem = try #require(item(titled: L("防休眠"), in: manualMenu))
        #expect(awakeItem.state == .on)
        #expect(awakeItem.badge?.stringValue == "25m")
        let awakeSub = try #require(awakeItem.submenu)
        let thirtyMin = try #require(item(titled: KeepAwakeDuration.minutes30.title, in: awakeSub))
        #expect(thirtyMin.state == .on)
        let offItem = try #require(item(titled: KeepAwakeDuration.off.title, in: awakeSub))
        #expect(offItem.state == .off)

        let ruleSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            keepAwakeActive: true,
            keepAwakeManualMode: .off,
            keepAwakeRemaining: "∞",
            keepAwakeRuleAppName: "Xcode"
        )
        let ruleMenu = StatusMenu.buildContextMenu(snapshot: ruleSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: ruleMenu)
        let ruleAwake = try #require(item(titled: L("防休眠"), in: ruleMenu))
        let ruleSub = try #require(ruleAwake.submenu)
        let ruleRow = try #require(ruleSub.items.first)
        #expect(ruleRow.title == L("随「%@」自动保持", "Xcode"))
        #expect(ruleRow.isEnabled == false)
        let ruleOff = try #require(item(titled: KeepAwakeDuration.off.title, in: ruleSub))
        #expect(ruleOff.state == .off)
    }

    @Test func displaySubmenuMergesProfilesAndExternalSources() throws {
        var config = AppConfig()
        config.display.profiles = [
            DisplayProfile(name: "办公双屏", entries: []),
            DisplayProfile(name: "高刷单屏", entries: []),
        ]

        // 1 台外接显示器：信号源平铺在“切换信号源”分段下
        let singleSnapshot = StatusMenu.ContextMenuSnapshot(
            config: config,
            externalDisplays: [(id: 101, name: "Studio Display")]
        )
        let singleMenu = StatusMenu.buildContextMenu(snapshot: singleSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: singleMenu)

        let singleDisplaySub = try #require(item(titled: L("显示器"), in: singleMenu)?.submenu)
        #expect(sectionHeaders(in: singleDisplaySub) == [L("显示方案"), L("切换信号源")])
        #expect(item(titled: "办公双屏", in: singleDisplaySub)?.tag == 0)
        #expect(item(titled: "高刷单屏", in: singleDisplaySub)?.tag == 1)
        let usbC = try #require(item(titled: DisplayInputSource.usbC.title, in: singleDisplaySub))
        let usbCPayload = try #require(usbC.representedObject as? StatusMenu.InputSourceMenuPayload)
        #expect(usbCPayload.displayID == 101)
        #expect(usbCPayload.source == .usbC)
        #expect(item(titled: L("显示器设置…"), in: singleDisplaySub) != nil)

        // 2 台外接显示器：按显示器拆成二级子菜单
        let multiSnapshot = StatusMenu.ContextMenuSnapshot(
            config: config,
            externalDisplays: [
                (id: 201, name: "Dell U2723QE"),
                (id: 202, name: "LG UltraFine"),
            ]
        )
        let multiMenu = StatusMenu.buildContextMenu(snapshot: multiSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: multiMenu)

        let multiDisplaySub = try #require(item(titled: L("显示器"), in: multiMenu)?.submenu)
        let dellItem = try #require(item(titled: "Dell U2723QE", in: multiDisplaySub))
        let dellSub = try #require(dellItem.submenu)
        #expect(dellSub.items.count == DisplayInputSource.allCases.count)
        let lgItem = try #require(item(titled: "LG UltraFine", in: multiDisplaySub))
        #expect(lgItem.submenu?.items.count == DisplayInputSource.allCases.count)
    }

    @Test func integratedStatusTrioControlsAppearInMonitorSubmenu() throws {
        var config = AppConfig()
        config.statusTrio.enabled = true
        config.statusTrio.placement = .integratedWithMonitor

        let integratedSnapshot = StatusMenu.ContextMenuSnapshot(
            config: config,
            audioMuted: true,
            wifiAvailable: true,
            wifiPowerOn: true
        )
        let integratedMenu = StatusMenu.buildContextMenu(snapshot: integratedSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: integratedMenu)

        let monitorSub = try #require(item(titled: L("监控与状态栏"), in: integratedMenu)?.submenu)
        #expect(sectionHeaders(in: monitorSub) == [L("状态三合一")])
        #expect(item(titled: L("取消静音"), in: monitorSub) != nil)
        #expect(item(titled: L("关闭 Wi-Fi"), in: monitorSub) != nil)

        // 独立模式或关闭时不出现在监控子菜单内
        config.statusTrio.placement = .standalone
        let standaloneSnapshot = StatusMenu.ContextMenuSnapshot(
            config: config,
            audioMuted: true,
            wifiAvailable: true,
            wifiPowerOn: true
        )
        let standaloneMenu = StatusMenu.buildContextMenu(snapshot: standaloneSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: standaloneMenu)
        let standaloneMonitorSub = try #require(item(titled: L("监控与状态栏"), in: standaloneMenu)?.submenu)
        #expect(sectionHeaders(in: standaloneMonitorSub).isEmpty)
        #expect(item(titled: L("取消静音"), in: standaloneMonitorSub) == nil)
        #expect(item(titled: L("关闭 Wi-Fi"), in: standaloneMonitorSub) == nil)
    }

    @Test func downloadsSubmenuBadgesSpeedLimitAndTooltipSummaryWork() throws {
        var speedConfig = AppConfig()
        speedConfig.downloads.speedLimitEnabled = true
        speedConfig.downloads.speedLimitMBps = 12

        let activeSnapshot = StatusMenu.ContextMenuSnapshot(
            config: speedConfig,
            downloadEngineState: .aria2Running(version: "1.37.0"),
            downloadActiveCount: 2,
            downloadPausedCount: 1,
            downloadFailedCount: 1,
            downloadSpeedBytesPerSec: 12 * 1024 * 1024,
            downloadActiveConnections: 8,
            downloadActiveItems: [
                .init(title: "qwen3.5-9b-Q4_K_M.gguf", progressPercent: 42, etaText: "1m 10s"),
                .init(title: "sensevoice-small.tar.bz2", progressPercent: 67, etaText: "5s"),
            ]
        )
        let activeMenu = StatusMenu.buildContextMenu(snapshot: activeSnapshot, target: nil)
        assertCleanSeparatorsAndAutoenable(in: activeMenu)
        let dlItem = try #require(item(titled: L("下载中心"), in: activeMenu))
        #expect(dlItem.badge?.stringValue == L("%ld 进行中", 2))
        let dlSub = try #require(dlItem.submenu)
        #expect(item(titled: L("暂停全部"), in: dlSub)?.isEnabled == true)
        #expect(item(titled: L("继续全部"), in: dlSub)?.isEnabled == true)
        let limitItem = try #require(item(titled: L("限速模式（%ld MB/s）", 12), in: dlSub))
        #expect(limitItem.state == .on)

        let failedSnapshot = StatusMenu.ContextMenuSnapshot(
            config: AppConfig(),
            downloadEngineState: .nativeFallback(reason: nil),
            downloadActiveCount: 0,
            downloadPausedCount: 0,
            downloadFailedCount: 1
        )
        let failedMenu = StatusMenu.buildContextMenu(snapshot: failedSnapshot, target: nil)
        let failedItem = try #require(item(titled: L("下载中心"), in: failedMenu))
        #expect(failedItem.badge?.stringValue == L("%ld 失败", 1))
        let failedSub = try #require(failedItem.submenu)
        #expect(item(titled: L("暂停全部"), in: failedSub)?.isEnabled == false)
        #expect(item(titled: L("继续全部"), in: failedSub)?.isEnabled == false)

        let idleMenu = StatusMenu.buildContextMenu(snapshot: .init(config: AppConfig()), target: nil)
        let idleItem = try #require(item(titled: L("下载中心"), in: idleMenu))
        #expect(idleItem.badge == nil)

        #expect(StatusMenu.downloadToolTipLine(activeCount: 0, speedBytesPerSec: 1024, primaryTitle: "a.bin", primaryProgressPercent: 50) == nil)
        let tip = try #require(StatusMenu.downloadToolTipLine(
            activeCount: 2,
            speedBytesPerSec: 10 * 1024 * 1024,
            primaryTitle: "super-long-model-name-qwen3.5.gguf",
            primaryProgressPercent: 42
        ))
        #expect(tip.contains("…"))
        #expect(tip.contains("42%"))
        #expect(!tip.contains("\n"))
    }

    @Test func releaseIdleMemoryAndWorkerFrameDropMainLayerRenderer() throws {
        let suiteName = "PrismKit.StatusMenuTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            PerformanceMonitor.shared.stop()
        }

        let configStore = ConfigStore(defaults: defaults)
        let state = AppState()
        let statusMenu = StatusMenu(configStore: configStore, state: state, openSettings: { _ in })
        #expect(statusMenu.hasMainLayerRenderer)

        statusMenu.releaseIdleMemory()
        #expect(!statusMenu.hasMainLayerRenderer)

        // Worker 帧到达后也应释放主线程渲染器，仅保留 worker 侧 IOSurface 池。
        let statusMenu2 = StatusMenu(configStore: configStore, state: state, openSettings: { _ in })
        #expect(statusMenu2.hasMainLayerRenderer)

        let perfConfig = configStore.config.performance
        let scale = PerformanceMenuBarImage.backingScale()
        let tint = statusMenu2.currentMenuBarTint
        let needsAttention = !state.allGood
        let renderer = PerformanceMenuBarLayerRenderer()
        let brandCG = perfConfig.hideBrandIcon ? nil : BrandMark.menuBarCGImage(needsAttention: needsAttention)

        //  tint 不匹配时不应提前丢弃主线程渲染器。
        let wrongTint: PerformanceMenuBarImage.Tint = tint == .darkMenuBar ? .lightMenuBar : .darkMenuBar
        if let wrongUpdate = renderer.renderIncremental(
            snapshot: PerformanceSnapshot(cpu: 25),
            configuration: perfConfig,
            needsAttention: needsAttention,
            tint: wrongTint,
            scale: scale,
            brandCG: brandCG,
            emitStatic: true
        ) {
            statusMenu2.applyMenuBarFrame(PerformanceMonitor.MenuBarFrame(update: wrongUpdate))
            #expect(statusMenu2.hasMainLayerRenderer)
        }

        let matchingUpdate = try #require(renderer.renderIncremental(
            snapshot: PerformanceSnapshot(cpu: 25),
            configuration: perfConfig,
            needsAttention: needsAttention,
            tint: tint,
            scale: scale,
            brandCG: brandCG,
            emitStatic: true
        ))
        statusMenu2.applyMenuBarFrame(PerformanceMonitor.MenuBarFrame(update: matchingUpdate))
        #expect(!statusMenu2.hasMainLayerRenderer)
    }
}
