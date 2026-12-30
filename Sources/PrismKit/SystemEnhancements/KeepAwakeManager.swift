// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Foundation
import IOKit.pwr_mgt

/// 亮屏保持时长档位。
enum KeepAwakeDuration: String, Codable, CaseIterable, Identifiable {
    case off
    case minutes15
    case minutes30
    case hour1
    case hours2
    case indefinite

    static let selectableCases: [KeepAwakeDuration] = [
        .minutes15,
        .minutes30,
        .hour1,
        .hours2,
        .indefinite,
    ]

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

    var shortLabel: String {
        switch self {
        case .off: ""
        case .minutes15: "15M"
        case .minutes30: "30M"
        case .hour1: "1H"
        case .hours2: "2H"
        case .indefinite: "∞"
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

struct KeepAwakePersistedSession: Codable, Equatable {
    let mode: KeepAwakeDuration
    let expiresAt: Date?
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

    nonisolated static let persistedSessionDefaultsKey = "prismkit.keepAwake.manualSession.v1"

    private let defaults: UserDefaults?
    private let acquireAssertions: Bool
    private let assertion = PowerAssertionHolder()
    private var stopOnBattery = true
    private var watchApps: [String] = []

    private var powerObserver: PowerSourceObserver?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var timer: Timer?

    private convenience init() {
        self.init(defaults: .standard, isShared: true, acquireAssertions: true)
    }

    init(
        defaults: UserDefaults? = nil,
        isShared: Bool = false,
        acquireAssertions: Bool = true,
        now: Date = Date()
    ) {
        self.defaults = defaults
        self.acquireAssertions = acquireAssertions
        if isShared {
            Self.isInstantiated = true
        }
        restorePersistedSession(now: now)
    }

    nonisolated static func savePersistedSession(
        _ session: KeepAwakePersistedSession,
        defaults: UserDefaults = .standard
    ) {
        if session.mode == .off {
            clearPersistedSession(defaults: defaults)
            return
        }
        if let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: persistedSessionDefaultsKey)
        }
    }

    nonisolated static func clearPersistedSession(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: persistedSessionDefaultsKey)
    }

    nonisolated static func loadValidPersistedSession(
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> KeepAwakePersistedSession? {
        guard let data = defaults.data(forKey: persistedSessionDefaultsKey) else { return nil }
        guard let session = try? JSONDecoder().decode(KeepAwakePersistedSession.self, from: data),
              session.mode != .off else {
            clearPersistedSession(defaults: defaults)
            return nil
        }
        if session.mode == .indefinite {
            return KeepAwakePersistedSession(mode: .indefinite, expiresAt: nil)
        }
        guard let expiresAt = session.expiresAt, expiresAt > now else {
            clearPersistedSession(defaults: defaults)
            return nil
        }
        return session
    }

    nonisolated static func hasPersistedSession(
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> Bool {
        loadValidPersistedSession(defaults: defaults, now: now) != nil
    }

    private func restorePersistedSession(now: Date = Date()) {
        guard let defaults,
              let session = Self.loadValidPersistedSession(defaults: defaults, now: now) else {
            return
        }
        manualMode = session.mode
        expiresAt = session.expiresAt
        syncState()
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

    func start(_ duration: KeepAwakeDuration, persist: Bool = true) {
        guard duration != .off else {
            cancelManualSession(clearPersisted: persist)
            syncState()
            return
        }

        manualMode = duration
        if let seconds = duration.seconds {
            expiresAt = Date().addingTimeInterval(seconds)
        } else {
            expiresAt = nil
        }
        if persist, let defaults {
            Self.savePersistedSession(
                KeepAwakePersistedSession(mode: duration, expiresAt: expiresAt),
                defaults: defaults
            )
        }
        syncState()
    }

    func stop() {
        cancelManualSession(clearPersisted: true)
        assertion.release()
        stopPowerObserverIfNeeded(force: true)
        removeWorkspaceObservers()
        if isActive { isActive = false }
        if duration != .off { duration = .off }
        if activeRuleAppName != nil { activeRuleAppName = nil }
    }

    /// 应用退出前释放电源断言与监听，但保留已持久化的手动防休眠会话以便重启后继续。
    func prepareForQuit() {
        timer?.invalidate()
        timer = nil
        assertion.release()
        stopPowerObserverIfNeeded(force: true)
        removeWorkspaceObservers()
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

    nonisolated static func compactBadge(
        isActive: Bool,
        manualMode: KeepAwakeDuration,
        expiresAt: Date?,
        activeRuleAppName: String?,
        now: Date = Date()
    ) -> String? {
        guard isActive else { return nil }
        if manualMode == .indefinite {
            return "∞"
        }
        if manualMode == .off && activeRuleAppName != nil {
            return L("自动")
        }
        if let expiresAt {
            let remaining = max(0, expiresAt.timeIntervalSince(now))
            if remaining < 60 {
                return "\(max(1, Int(ceil(remaining))))S"
            }
            let totalMinutes = Int(ceil(remaining / 60))
            if totalMinutes >= 60 {
                let hours = totalMinutes / 60
                let mins = totalMinutes % 60
                return mins == 0 ? "\(hours)H" : "\(hours)H\(mins)M"
            }
            return "\(totalMinutes)M"
        }
        return manualMode.shortLabel.isEmpty ? "∞" : manualMode.shortLabel
    }

    var compactBadge: String? {
        Self.compactBadge(
            isActive: isActive,
            manualMode: manualMode,
            expiresAt: expiresAt,
            activeRuleAppName: activeRuleAppName
        )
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

    private func cancelManualSession(clearPersisted: Bool = true) {
        timer?.invalidate()
        timer = nil
        manualMode = .off
        expiresAt = nil
        if clearPersisted, let defaults {
            Self.clearPersistedSession(defaults: defaults)
        }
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
            if acquireAssertions {
                assertion.acquire()
            }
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
