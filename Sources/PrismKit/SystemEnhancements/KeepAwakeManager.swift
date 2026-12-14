// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Foundation
import IOKit.pwr_mgt

/// 亮屏保持时长档位。
enum KeepAwakeDuration: String, CaseIterable, Identifiable {
    case off
    case minutes15
    case minutes30
    case hour1
    case hours2
    case indefinite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: L("未开启")
        case .minutes15: L("15 分钟")
        case .minutes30: L("30 分钟")
        case .hour1: L("1 小时")
        case .hours2: L("2 小时")
        case .indefinite: L("一直保持")
        }
    }

    var seconds: TimeInterval? {
        switch self {
        case .off: nil
        case .minutes15: 15 * 60
        case .minutes30: 30 * 60
        case .hour1: 3600
        case .hours2: 2 * 3600
        case .indefinite: nil
        }
    }
}

/// 在 deinit 中安全释放 IOKit 电源断言，避免主线程隔离限制。
private final class PowerAssertionHolder {
    private var assertionID: IOPMAssertionID?

    var isHeld: Bool { assertionID != nil }

    func acquire() {
        guard assertionID == nil else { return }
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "PrismKit Keep Awake" as CFString,
            &id
        )
        if status == kIOReturnSuccess {
            assertionID = id
        } else {
            Log.app.error("创建防休眠断言失败：\(status, privacy: .public)")
        }
    }

    func release() {
        guard let id = assertionID else { return }
        assertionID = nil
        IOPMAssertionRelease(id)
    }

    deinit {
        release()
    }
}

/// 防休眠与亮屏保持管理：支持手动定时/常亮以及指定应用运行时自动保持亮屏。
/// 仅在激活期间或配置了监听应用时订阅电源/应用生命周期事件；定时结束后自动释放断言与计时器。
@MainActor
final class KeepAwakeManager: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = KeepAwakeManager()

    @Published private(set) var isActive: Bool = false
    @Published private(set) var duration: KeepAwakeDuration = .off
    @Published private(set) var manualMode: KeepAwakeDuration = .off
    @Published private(set) var expiresAt: Date?
    @Published private(set) var activeRuleAppName: String?

    private let assertion = PowerAssertionHolder()
    private var stopOnBattery = true
    private var watchApps: [String] = []

    private var powerObserver: PowerSourceObserver?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var timer: Timer?

    private init() {
        Self.isInstantiated = true
    }

    /// 供单元测试验证按应用自动触发亮屏与电池保护判定。
    nonisolated static func shouldActivateForApps(
        runningBundleIDs: Set<String>,
        watchedApps: [String],
        onBattery: Bool,
        stopOnBattery: Bool
    ) -> String? {
        if stopOnBattery && onBattery { return nil }
        return watchedApps.first { !$0.isEmpty && runningBundleIDs.contains($0) }
    }

    func start(_ duration: KeepAwakeDuration) {
        guard duration != .off else {
            cancelManualSession()
            syncState()
            return
        }

        manualMode = duration
        if let seconds = duration.seconds {
            expiresAt = Date().addingTimeInterval(seconds)
        } else {
            expiresAt = nil
        }
        syncState()
    }

    func stop() {
        cancelManualSession()
        assertion.release()
        stopPowerObserverIfNeeded(force: true)
        removeWorkspaceObservers()
        if isActive { isActive = false }
        if duration != .off { duration = .off }
        if activeRuleAppName != nil { activeRuleAppName = nil }
    }

    func configure(stopOnBattery: Bool, watchApps: [String]) {
        let wasStopOnBattery = self.stopOnBattery
        let cleanedApps = watchApps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.stopOnBattery = stopOnBattery
        self.watchApps = cleanedApps

        if !wasStopOnBattery && stopOnBattery && PowerSource.isOnBattery() {
            cancelManualSession()
        }
        syncState()
    }

    var remainingDescription: String? {
        guard isActive else { return nil }
        if manualMode == .indefinite || (manualMode == .off && activeRuleAppName != nil) {
            return "∞"
        }
        guard let expiresAt else { return nil }
        let remaining = max(0, expiresAt.timeIntervalSinceNow)
        if remaining < 60 {
            return "\(max(1, Int(ceil(remaining))))s"
        }
        let totalMinutes = Int(ceil(remaining / 60))
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let mins = totalMinutes % 60
            return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m"
        }
        return "\(totalMinutes)m"
    }

    private func cancelManualSession() {
        timer?.invalidate()
        timer = nil
        manualMode = .off
        expiresAt = nil
    }

    private func syncState() {
        // 检查定时会话是否已到期。
        if manualMode != .off, let expiresAt, expiresAt <= Date() {
            cancelManualSession()
        }

        let onBattery = PowerSource.isOnBattery()
        let runningIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        )
        let matchedBundleID = Self.shouldActivateForApps(
            runningBundleIDs: runningIDs,
            watchedApps: watchApps,
            onBattery: onBattery,
            stopOnBattery: stopOnBattery
        )
        let matchedAppName = matchedBundleID.map { AppInfo.name($0) }

        let nextActive = (manualMode != .off) || (matchedBundleID != nil)
        let nextDuration: KeepAwakeDuration = if manualMode != .off {
            manualMode
        } else if matchedBundleID != nil {
            .indefinite
        } else {
            .off
        }

        if nextActive {
            assertion.acquire()
        } else {
            assertion.release()
        }

        if isActive != nextActive { isActive = nextActive }
        if duration != nextDuration { duration = nextDuration }
        if activeRuleAppName != matchedAppName { activeRuleAppName = matchedAppName }

        updateWorkspaceObservers()
        updatePowerObserver()
        scheduleTimerIfNeeded()
    }

    private func updateWorkspaceObservers() {
        if watchApps.isEmpty {
            removeWorkspaceObservers()
            return
        }
        let center = NSWorkspace.shared.notificationCenter
        if launchObserver == nil {
            launchObserver = center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncState() }
            }
        }
        if terminateObserver == nil {
            terminateObserver = center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncState() }
            }
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let launchObserver {
            center.removeObserver(launchObserver)
            self.launchObserver = nil
        }
        if let terminateObserver {
            center.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
    }

    private func updatePowerObserver() {
        let needed = isActive || !watchApps.isEmpty
        guard needed else {
            stopPowerObserverIfNeeded(force: true)
            return
        }
        if powerObserver == nil {
            powerObserver = PowerSourceObserver { [weak self] onBattery in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if onBattery && self.stopOnBattery && self.manualMode != .off {
                        self.cancelManualSession()
                        EnhancementHUD.shared.show(
                            symbol: "battery.25",
                            text: L("已切换电池供电，防休眠已停止")
                        )
                    }
                    self.syncState()
                }
            }
        }
    }

    private func stopPowerObserverIfNeeded(force: Bool) {
        if force || (!isActive && watchApps.isEmpty) {
            powerObserver?.stop()
            powerObserver = nil
        }
    }

    private func scheduleTimerIfNeeded() {
        timer?.invalidate()
        timer = nil
        guard manualMode != .off, let expiresAt else { return }
        let remaining = expiresAt.timeIntervalSinceNow
        guard remaining > 0 else {
            cancelManualSession()
            syncState()
            return
        }
        // 仅在定时期间按最多 20 秒间隔唤醒，刷新倒计时文案并在到期时释放断言。
        let interval = min(20, max(0.25, remaining))
        let scheduled = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.objectWillChange.send()
                self.syncState()
            }
        }
        scheduled.tolerance = interval >= 10 ? 1.5 : 0.05
        RunLoop.main.add(scheduled, forMode: .common)
        timer = scheduled
    }
}
