// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
@testable import PrismKit

@Suite("第二阶段系统增强与配置备份")
struct Stage2EnhancementsTests {
    // MARK: - InputSourceSwitcher.shortBadge

    @Test func testInputSourceShortBadges() {
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.keylayout.ABC", localizedName: "ABC") == "英")
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.keylayout.US", localizedName: "U.S.") == "英")
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.keylayout.British", localizedName: "British") == "英")
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.keylayout.Dvorak", localizedName: "Dvorak") == "英")

        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.inputmethod.SCIM.ITABC", localizedName: "简体拼音") == "拼")
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.inputmethod.SCIM.Shuangpin", localizedName: "双拼") == "双")
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.inputmethod.SCIM.WBX", localizedName: "五笔型") == "五")
        #expect(InputSourceSwitcher.shortBadge(for: "com.sogou.inputmethod.sogou", localizedName: "搜狗输入法") == "简")
        #expect(InputSourceSwitcher.shortBadge(for: "im.rime.inputmethod.Squirrel.Hans", localizedName: "鼠须管") == "简")
        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.inputmethod.TCIM.Cangjie", localizedName: "倉頡") == "繁")

        #expect(InputSourceSwitcher.shortBadge(for: "com.apple.keylayout.French", localizedName: "French - PC") == "Fren")
        #expect(InputSourceSwitcher.shortBadge(for: "com.custom.layout.DV", localizedName: nil) == "DV")
    }

    // MARK: - KeepAwakeManager

    @Test func testKeepAwakeAppActivationAndBatteryGuard() {
        let running: Set<String> = ["com.apple.Safari", "us.zoom.xos", "com.apple.Terminal"]
        let watched = ["com.obsproject.obs-studio", "us.zoom.xos", "com.apple.Terminal"]

        // 插电时匹配首个运行中的监听应用
        #expect(
            KeepAwakeManager.shouldActivateForApps(
                runningBundleIDs: running,
                watchedApps: watched,
                onBattery: false,
                stopOnBattery: true
            ) == "us.zoom.xos"
        )

        // 使用电池且开启电池保护时阻止激活
        #expect(
            KeepAwakeManager.shouldActivateForApps(
                runningBundleIDs: running,
                watchedApps: watched,
                onBattery: true,
                stopOnBattery: true
            ) == nil
        )

        // 使用电池但关闭电池保护时仍可激活
        #expect(
            KeepAwakeManager.shouldActivateForApps(
                runningBundleIDs: running,
                watchedApps: watched,
                onBattery: true,
                stopOnBattery: false
            ) == "us.zoom.xos"
        )

        // 无匹配应用或列表为空
        #expect(
            KeepAwakeManager.shouldActivateForApps(
                runningBundleIDs: ["com.apple.Safari"],
                watchedApps: watched,
                onBattery: false,
                stopOnBattery: true
            ) == nil
        )
        #expect(
            KeepAwakeManager.shouldActivateForApps(
                runningBundleIDs: running,
                watchedApps: [],
                onBattery: false,
                stopOnBattery: false
            ) == nil
        )

        #expect(KeepAwakeDuration.off.seconds == nil)
        #expect(KeepAwakeDuration.minutes15.seconds == 900)
        #expect(KeepAwakeDuration.minutes30.seconds == 1800)
        #expect(KeepAwakeDuration.hour1.seconds == 3600)
        #expect(KeepAwakeDuration.hours2.seconds == 7200)
        #expect(KeepAwakeDuration.indefinite.seconds == nil)
        #expect(KeepAwakeDuration.selectableCases == [.minutes15, .minutes30, .hour1, .hours2, .indefinite])
        #expect(KeepAwakeDuration.off.shortLabel == "")
        #expect(KeepAwakeDuration.minutes15.shortLabel == "15M")
        #expect(KeepAwakeDuration.minutes30.shortLabel == "30M")
        #expect(KeepAwakeDuration.hour1.shortLabel == "1H")
        #expect(KeepAwakeDuration.hours2.shortLabel == "2H")
        #expect(KeepAwakeDuration.indefinite.shortLabel == "∞")
    }

    @Test func testKeepAwakeCompactBadge() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(
            KeepAwakeManager.compactBadge(
                isActive: false,
                manualMode: .hour1,
                expiresAt: now.addingTimeInterval(3600),
                activeRuleAppName: nil,
                now: now
            ) == nil
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .hour1,
                expiresAt: now.addingTimeInterval(3600),
                activeRuleAppName: nil,
                now: now
            ) == "1H"
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .hour1,
                expiresAt: now.addingTimeInterval(3530),
                activeRuleAppName: nil,
                now: now
            ) == "59M"
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .hours2,
                expiresAt: now.addingTimeInterval(7200),
                activeRuleAppName: nil,
                now: now
            ) == "2H"
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .hours2,
                expiresAt: now.addingTimeInterval(5400),
                activeRuleAppName: nil,
                now: now
            ) == "1H30M"
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .minutes15,
                expiresAt: now.addingTimeInterval(45),
                activeRuleAppName: nil,
                now: now
            ) == "45S"
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .indefinite,
                expiresAt: nil,
                activeRuleAppName: nil,
                now: now
            ) == "∞"
        )
        #expect(
            KeepAwakeManager.compactBadge(
                isActive: true,
                manualMode: .off,
                expiresAt: nil,
                activeRuleAppName: "Zoom",
                now: now
            ) == L("自动")
        )
    }

    @Test @MainActor func testKeepAwakeSessionPersistenceAcrossRestart() {
        let suiteName = "PrismKitTests.KeepAwakePersistence.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { suite.removePersistentDomain(forName: suiteName) }

        // 1. Timed session survives prepareForQuit and resumes on restart
        let manager1 = KeepAwakeManager(defaults: suite, acquireAssertions: false)
        manager1.start(.hour1)
        #expect(KeepAwakeManager.hasPersistedSession(defaults: suite))
        manager1.prepareForQuit()
        #expect(KeepAwakeManager.hasPersistedSession(defaults: suite))

        let manager2 = KeepAwakeManager(defaults: suite, acquireAssertions: false)
        #expect(manager2.isActive)
        #expect(manager2.manualMode == .hour1)
        #expect(manager2.expiresAt != nil)
        #expect(manager2.compactBadge == "1H")

        // 2. Explicit off clears persisted session
        manager2.start(.off)
        #expect(!KeepAwakeManager.hasPersistedSession(defaults: suite))

        let manager3 = KeepAwakeManager(defaults: suite, acquireAssertions: false)
        #expect(!manager3.isActive)
        #expect(manager3.manualMode == .off)

        // 3. Expired session is discarded and cleared
        let now = Date()
        KeepAwakeManager.savePersistedSession(
            KeepAwakePersistedSession(mode: .minutes30, expiresAt: now.addingTimeInterval(-60)),
            defaults: suite
        )
        #expect(!KeepAwakeManager.hasPersistedSession(defaults: suite, now: now))
        let manager4 = KeepAwakeManager(defaults: suite, acquireAssertions: false, now: now)
        #expect(!manager4.isActive)
        #expect(suite.data(forKey: KeepAwakeManager.persistedSessionDefaultsKey) == nil)

        // 4. Indefinite session survives prepareForQuit and clears on stop()
        let manager5 = KeepAwakeManager(defaults: suite, acquireAssertions: false)
        manager5.start(.indefinite)
        manager5.prepareForQuit()
        #expect(KeepAwakeManager.hasPersistedSession(defaults: suite))

        let manager6 = KeepAwakeManager(defaults: suite, acquireAssertions: false)
        #expect(manager6.isActive)
        #expect(manager6.manualMode == .indefinite)
        #expect(manager6.expiresAt == nil)
        #expect(manager6.compactBadge == "∞")
        manager6.stop()
        #expect(!KeepAwakeManager.hasPersistedSession(defaults: suite))
    }

    // MARK: - QuitGuardState & QuitGuard

    @Test func testQuitGuardDoubleTap() {
        var state = QuitGuardState()
        let app = "com.apple.Safari"

        // 首次按下吞掉并提示，随后松键与重复按下静默吞掉
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: true, at: 10.0, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: false, at: 10.05, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowSilent)
        #expect(state.evaluate(bundleID: app, isRepeat: true, isKeyDown: true, at: 10.2, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowSilent)

        // 0.65 秒内再次非重复按下同应用放行并重置
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: true, at: 10.5, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: false, at: 10.55, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)

        // 重置后需要重新确认；超过 0.65 秒或切换应用也会重新要求确认
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: true, at: 12.0, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
        #expect(state.evaluate(bundleID: "com.google.Chrome", isRepeat: false, isKeyDown: true, at: 12.2, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
        #expect(state.evaluate(bundleID: "com.google.Chrome", isRepeat: false, isKeyDown: true, at: 13.0, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
    }

    @Test func testQuitGuardHold() {
        var state = QuitGuardState()
        let app = "com.apple.TextEdit"

        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: true, at: 20.0, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
        #expect(state.evaluate(bundleID: app, isRepeat: true, isKeyDown: true, at: 20.25, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowSilent)
        #expect(state.evaluate(bundleID: app, isRepeat: true, isKeyDown: true, at: 20.49, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowSilent)

        // 达到 0.50 秒后放行，继续按住的后续重复不再重复弹窗
        #expect(state.evaluate(bundleID: app, isRepeat: true, isKeyDown: true, at: 20.50, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)
        #expect(state.evaluate(bundleID: app, isRepeat: true, isKeyDown: true, at: 20.60, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowSilent)
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: false, at: 20.70, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)

        // 提前松手会清空 holdStart，下次需重新按满 0.5 秒
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: true, at: 30.0, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: false, at: 30.2, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowSilent)
        #expect(state.evaluate(bundleID: app, isRepeat: false, isKeyDown: true, at: 30.3, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .swallowWithHint)
    }

    @Test func testQuitGuardExclusionsAndDisabled() {
        var state = QuitGuardState()
        #expect(state.evaluate(bundleID: "com.apple.finder", isRepeat: false, isKeyDown: true, at: 1.0, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)
        #expect(state.evaluate(bundleID: "com.apple.loginwindow", isRepeat: false, isKeyDown: true, at: 1.0, mode: .hold, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)
        #expect(state.evaluate(bundleID: "io.self", isRepeat: false, isKeyDown: true, at: 1.0, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)
        #expect(state.evaluate(bundleID: "com.apple.dt.Xcode", isRepeat: false, isKeyDown: true, at: 1.0, mode: .doubleTap, excludedBundleIDs: ["com.apple.dt.Xcode"], ownBundleID: "io.self") == .allow)
        #expect(state.evaluate(bundleID: nil, isRepeat: false, isKeyDown: true, at: 1.0, mode: .doubleTap, excludedBundleIDs: [], ownBundleID: "io.self") == .allow)

        let guardWrapper = QuitGuard()
        var cfg = SystemEnhancementsConfig()
        cfg.quitGuardEnabled = false
        #expect(guardWrapper.evaluate(bundleID: "com.apple.Safari", isRepeat: false, isKeyDown: true, at: 1.0, config: cfg, ownBundleID: "io.self") == .allow)

        cfg.quitGuardEnabled = true
        cfg.quitGuardMode = .doubleTap
        #expect(guardWrapper.evaluate(bundleID: "com.apple.Safari", isRepeat: false, isKeyDown: true, at: 2.0, config: cfg, ownBundleID: "io.self") == .swallowWithHint)
    }

    // MARK: - EnhancementHUD Geometry

    @Test func testEnhancementHUDFrameClamping() {
        let visible = NSRect(x: 0, y: 40, width: 1440, height: 835)
        let size = NSSize(width: 120, height: 30)

        let centered = EnhancementHUD.targetFrame(size: size, anchor: nil, visibleFrame: visible)
        #expect(centered.midX == visible.midX)
        #expect(centered.maxY <= visible.maxY - 8)

        let clampedBottomRight = EnhancementHUD.targetFrame(
            size: size,
            anchor: NSPoint(x: 1500, y: 10),
            visibleFrame: visible
        )
        #expect(clampedBottomRight.maxX <= visible.maxX - 8)
        #expect(clampedBottomRight.minY >= visible.minY + 8)
    }

    // MARK: - ConfigBackup

    @Test func testConfigBackupRoundTripAndApply() throws {
        let sourceSuite = "PrismKitTests.ConfigBackup.Source.\(UUID().uuidString)"
        let targetSuite = "PrismKitTests.ConfigBackup.Target.\(UUID().uuidString)"
        let sourceDefaults = try #require(UserDefaults(suiteName: sourceSuite))
        let targetDefaults = try #require(UserDefaults(suiteName: targetSuite))
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
        }

        var pins = PinnedSearchFolders(defaults: sourceDefaults)
        pins.pin(PinnedSearchFolder(path: "/tmp/projects", name: "Projects"))

        var saved = SavedFileSearches(defaults: sourceDefaults)
        let added = saved.add(name: "Recent PDFs", folder: "/tmp/projects", options: FileSearchOptions(kind: .pdf, modified: .week))
        #expect(added)

        var config = AppConfig()
        config.capture.copyAtLogical1x = true
        config.capture.beautifierPreset = "sunset"
        config.enhancements.quitGuardEnabled = true
        config.enhancements.quitGuardMode = .hold
        config.enhancements.inputSourceIndicatorEnabled = true
        config.enhancements.keepAwakeApps = ["us.zoom.xos"]

        let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
        let data = try ConfigBackup.exportJSON(config: config, defaults: sourceDefaults, now: fixedDate, appVersion: "1.2.3")
        let imported = try ConfigBackup.importJSON(data)

        #expect(imported.schemaVersion == PrismKitConfigBackup.currentSchemaVersion)
        #expect(imported.appVersion == "1.2.3")
        #expect(imported.exportedAt == fixedDate)
        #expect(imported.config == config)
        #expect(imported.pinnedSearchFolders == [PinnedSearchFolder(path: "/tmp/projects", name: "Projects")])
        #expect(imported.savedFileSearches.map(\.name) == ["Recent PDFs"])

        let targetStore = ConfigStore(defaults: targetDefaults)
        ConfigBackup.apply(imported, to: targetStore, defaults: targetDefaults)

        #expect(targetStore.config == config)
        let reloadedStore = ConfigStore(defaults: targetDefaults)
        #expect(reloadedStore.config == config)
        #expect(PinnedSearchFolders(defaults: targetDefaults).folders == imported.pinnedSearchFolders)
        #expect(SavedFileSearches(defaults: targetDefaults).items == imported.savedFileSearches)

        let fileName = ConfigBackup.defaultFileName(date: fixedDate)
        #expect(fileName.hasPrefix("PrismKit-config-"))
        #expect(fileName.hasSuffix(".json"))
    }

    @Test func testConfigBackupRejectsMalformedAndUnsupportedJSON() {
        #expect(throws: ConfigBackup.BackupError.invalidFormat) {
            _ = try ConfigBackup.importJSON(Data("not json".utf8))
        }
        #expect(throws: ConfigBackup.BackupError.invalidFormat) {
            _ = try ConfigBackup.importJSON(Data("[]".utf8))
        }
        #expect(throws: ConfigBackup.BackupError.invalidFormat) {
            _ = try ConfigBackup.importJSON(Data(#"{"schemaVersion":1}"#.utf8))
        }
        #expect(throws: ConfigBackup.BackupError.unsupportedVersion(2)) {
            _ = try ConfigBackup.importJSON(
                Data(#"{"schemaVersion":2,"exportedAt":"2026-01-01T00:00:00Z","appVersion":"9.0","config":{},"pinnedSearchFolders":[],"savedFileSearches":[]}"#.utf8)
            )
        }
        #expect(throws: ConfigBackup.BackupError.unsupportedVersion(0)) {
            _ = try ConfigBackup.importJSON(
                Data(#"{"schemaVersion":0,"exportedAt":"2026-01-01T00:00:00Z","appVersion":"0.1","config":{},"pinnedSearchFolders":[],"savedFileSearches":[]}"#.utf8)
            )
        }
    }

    // MARK: - SystemLifecycleMonitor

    @MainActor
    @Test func testSystemLifecycleMonitorSubscriptionLifecycleAndState() {
        let workspaceCenter = NotificationCenter()
        let distributedCenter = NotificationCenter()
        let defaultCenter = NotificationCenter()
        var currentLowPower = false
        var currentOnBattery = false

        let monitor = SystemLifecycleMonitor(
            workspaceCenter: workspaceCenter,
            distributedCenter: distributedCenter,
            defaultCenter: defaultCenter,
            installsPowerSourceObserver: false,
            lowPowerModeProvider: { currentLowPower },
            onBatteryProvider: { currentOnBattery }
        )

        #expect(monitor.subscriberCount == 0)
        #expect(!monitor.observersInstalled)
        #expect(!monitor.isPaused)

        var receivedA: [SystemLifecycleMonitor.Event] = []
        let tokenA = monitor.addObserver { receivedA.append($0) }
        #expect(monitor.subscriberCount == 1)
        #expect(monitor.observersInstalled)

        var receivedB: [SystemLifecycleMonitor.Event] = []
        let tokenB = monitor.addObserver { receivedB.append($0) }
        #expect(monitor.subscriberCount == 2)
        #expect(monitor.observersInstalled)

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(monitor.asleep)
        #expect(monitor.isPaused)

        distributedCenter.post(name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(monitor.screenLocked)
        #expect(monitor.isPaused)

        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!monitor.asleep)
        #expect(monitor.isPaused)

        distributedCenter.post(name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(!monitor.screenLocked)
        #expect(!monitor.isPaused)

        currentLowPower = true
        defaultCenter.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(monitor.lowPowerMode)

        monitor.handleEvent(.powerSourceChanged(onBattery: true))
        #expect(monitor.onBattery)

        #expect(receivedA == [
            .willSleep,
            .screenLocked,
            .didWake,
            .screenUnlocked,
            .lowPowerModeChanged(true),
            .powerSourceChanged(onBattery: true),
        ])
        #expect(receivedB == receivedA)

        // 移除一个订阅者仍保持底层监听激活
        monitor.removeObserver(tokenA)
        #expect(monitor.subscriberCount == 1)
        #expect(monitor.observersInstalled)

        // 最后一个订阅者移除前处于锁屏态；归零后应自动注销并重置瞬态睡眠标记
        monitor.handleEvent(.screenLocked)
        #expect(monitor.isPaused)
        monitor.removeObserver(tokenB)
        #expect(monitor.subscriberCount == 0)
        #expect(!monitor.observersInstalled)
        #expect(!monitor.isPaused)

        // 再次订阅时会重新同步电源状态并恢复底层监听
        currentLowPower = false
        currentOnBattery = false
        let tokenC = monitor.addObserver { _ in }
        #expect(monitor.observersInstalled)
        #expect(!monitor.lowPowerMode)
        #expect(!monitor.onBattery)
        monitor.removeObserver(tokenC)
        #expect(!monitor.observersInstalled)
    }

    // MARK: - CaptureClipboard Fallback Timer Suppression

    @MainActor
    @Test func testCaptureClipboardSuppressesFallbackTimerWhenExternalPollingActive() throws {
        let pasteboardName = NSPasteboard.Name("PrismKitTests.CaptureClipboard.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: pasteboardName)
        defer { pasteboard.releaseGlobally() }

        let monitor = SystemLifecycleMonitor(
            workspaceCenter: NotificationCenter(),
            distributedCenter: NotificationCenter(),
            defaultCenter: NotificationCenter(),
            installsPowerSourceObserver: false,
            lowPowerModeProvider: { false },
            onBatteryProvider: { false }
        )

        let clipboard = CaptureClipboard(
            pasteboard: pasteboard,
            monitorsChanges: true,
            lifecycleMonitor: monitor
        )

        // 生成最小有效 PNG 数据
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let png = try #require(rep.representation(using: .png, properties: [:]))

        // 未启用外部轮询时：复制截图后应订阅生命周期并启动 10 秒兜底定时器
        #expect(clipboard.copy(png))
        #expect(clipboard.containsScreenshot)
        #expect(clipboard.isFallbackTimerActive)
        #expect(monitor.subscriberCount == 1)

        // 外部轮询接管后：立即取消兜底定时器，但继续跟踪截图与生命周期
        clipboard.setExternalPasteboardPollingActive(true)
        #expect(clipboard.isExternalPasteboardPollingActive)
        #expect(!clipboard.isFallbackTimerActive)
        #expect(monitor.subscriberCount == 1)

        // 外部轮询已激活时再次复制截图：不启动兜底定时器
        #expect(clipboard.copy(png))
        #expect(clipboard.containsScreenshot)
        #expect(!clipboard.isFallbackTimerActive)
        #expect(monitor.subscriberCount == 1)

        // 外部轮询停止且截图仍在剪贴板上：恢复兜底定时器
        clipboard.setExternalPasteboardPollingActive(false)
        #expect(clipboard.isFallbackTimerActive)

        // 剪贴板被覆盖后 refreshIfNeeded 清理定时器与生命周期订阅
        pasteboard.clearContents()
        pasteboard.setString("replaced", forType: .string)
        clipboard.refreshIfNeeded()
        #expect(!clipboard.containsScreenshot)
        #expect(!clipboard.isFallbackTimerActive)
        #expect(monitor.subscriberCount == 0)
        #expect(!monitor.observersInstalled)
    }

    // MARK: - MemoryReclaimer & TranslationController Idle TearDown

    @Suite("内存回收与翻译面板闲置销毁", .serialized)
    struct MemoryReclaimerAndTranslationTests {
        @MainActor
        @Test func testMemoryReclaimerCoalescesScheduledRelief() async throws {
            let previousAction = MemoryReclaimer.reliefAction
            MemoryReclaimer.cancelPendingRelief()
            var reliefCalls = 0
            MemoryReclaimer.reliefAction = { reliefCalls += 1 }
            defer {
                MemoryReclaimer.cancelPendingRelief()
                MemoryReclaimer.reliefAction = previousAction
            }

            MemoryReclaimer.scheduleRelief(delay: 0.05)
            MemoryReclaimer.scheduleRelief(delay: 0.05)
            MemoryReclaimer.scheduleRelief(delay: 0.05)
            #expect(MemoryReclaimer.hasPendingRelief)
            #expect(reliefCalls == 0)

            for _ in 0..<40 where MemoryReclaimer.hasPendingRelief {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            #expect(!MemoryReclaimer.hasPendingRelief)
            #expect(reliefCalls == 1)

            // reliefNow 立即执行并取消尚未触发的延迟任务
            MemoryReclaimer.scheduleRelief(delay: 10)
            #expect(MemoryReclaimer.hasPendingRelief)
            MemoryReclaimer.reliefNow()
            #expect(!MemoryReclaimer.hasPendingRelief)
            #expect(reliefCalls == 2)
        }

        @MainActor
        @Test func testTranslationControllerIdleTearDown() throws {
            let suite = "PrismKitTests.TranslationIdleTearDown.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let previousAction = MemoryReclaimer.reliefAction
            MemoryReclaimer.cancelPendingRelief()
            var reliefCalls = 0
            MemoryReclaimer.reliefAction = { reliefCalls += 1 }

            let store = ConfigStore(defaults: defaults)
            store.config.translation.enabled = true
            let controller = TranslationController(configStore: store)

            defer {
                controller.hide()
                controller.tearDownPanel()
                MemoryReclaimer.cancelPendingRelief()
                MemoryReclaimer.reliefAction = previousAction
                defaults.removePersistentDomain(forName: suite)
            }

            #expect(!controller.isPanelLoaded)
            #expect(!controller.hasScheduledIdleTearDown)

            controller.show(text: "")
            #expect(controller.isPanelLoaded)
            #expect(!controller.hasScheduledIdleTearDown)

            controller.hide()
            #expect(!controller.isVisible)
            #expect(controller.isPanelLoaded)
            #expect(controller.hasScheduledIdleTearDown)

            // 再次打开取消尚未执行的闲置回收
            controller.show(text: "")
            #expect(controller.isPanelLoaded)
            #expect(!controller.hasScheduledIdleTearDown)

            // 隐藏后触发闲置内存释放应销毁面板并预约内存回收
            controller.hide()
            #expect(controller.hasScheduledIdleTearDown)
            controller.releaseIdleMemory()
            #expect(!controller.isPanelLoaded)
            #expect(!controller.hasScheduledIdleTearDown)
            #expect(MemoryReclaimer.hasPendingRelief)
            MemoryReclaimer.reliefNow()
            #expect(reliefCalls == 1)
        }
    }
}
