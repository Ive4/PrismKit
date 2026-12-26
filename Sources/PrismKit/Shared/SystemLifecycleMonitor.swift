// SPDX-License-Identifier: MIT

import AppKit

/// 统一收敛系统睡眠/唤醒、息屏/亮屏、锁屏/解锁、会话切换、低电量模式与供电来源监听。
///
/// 仅在至少存在一个订阅者时注册系统观察者；订阅数归零时自动注销全部观察者并重置瞬态睡眠标记。
@MainActor
final class SystemLifecycleMonitor {
    enum Event: Equatable {
        case willSleep
        case didWake
        case screensDidSleep
        case screensDidWake
        case sessionDidResignActive
        case sessionDidBecomeActive
        case screenLocked
        case screenUnlocked
        case lowPowerModeChanged(Bool)
        case powerSourceChanged(onBattery: Bool)
    }

    static let shared = SystemLifecycleMonitor()

    private(set) var asleep = false
    private(set) var screenAsleep = false
    private(set) var screenLocked = false
    private(set) var sessionInactive = false
    private(set) var lowPowerMode: Bool
    private(set) var onBattery: Bool

    var isPaused: Bool {
        asleep || screenAsleep || screenLocked || sessionInactive
    }

    var subscriberCount: Int { handlers.count }
    var observersInstalled: Bool { isObservingSystem }

    private let workspaceCenter: NotificationCenter
    private let distributedCenter: NotificationCenter
    private let defaultCenter: NotificationCenter
    private let installsPowerSourceObserver: Bool
    private let lowPowerModeProvider: () -> Bool
    private let onBatteryProvider: () -> Bool

    private var handlers: [UUID: (Event) -> Void] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var defaultObservers: [NSObjectProtocol] = []
    private var powerSourceObserver: PowerSourceObserver?
    private var isObservingSystem = false

    init(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedCenter: NotificationCenter = DistributedNotificationCenter.default(),
        defaultCenter: NotificationCenter = .default,
        installsPowerSourceObserver: Bool = true,
        lowPowerModeProvider: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        onBatteryProvider: @escaping () -> Bool = { PowerSource.isOnBattery() }
    ) {
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter
        self.defaultCenter = defaultCenter
        self.installsPowerSourceObserver = installsPowerSourceObserver
        self.lowPowerModeProvider = lowPowerModeProvider
        self.onBatteryProvider = onBatteryProvider
        self.lowPowerMode = lowPowerModeProvider()
        self.onBattery = onBatteryProvider()
    }

    private final class ObserverBag: @unchecked Sendable {
        let workspaceCenter: NotificationCenter
        let distributedCenter: NotificationCenter
        let defaultCenter: NotificationCenter
        let workspaceObservers: [NSObjectProtocol]
        let distributedObservers: [NSObjectProtocol]
        let defaultObservers: [NSObjectProtocol]
        let powerSourceObserver: PowerSourceObserver?

        init(
            workspaceCenter: NotificationCenter,
            distributedCenter: NotificationCenter,
            defaultCenter: NotificationCenter,
            workspaceObservers: [NSObjectProtocol],
            distributedObservers: [NSObjectProtocol],
            defaultObservers: [NSObjectProtocol],
            powerSourceObserver: PowerSourceObserver?
        ) {
            self.workspaceCenter = workspaceCenter
            self.distributedCenter = distributedCenter
            self.defaultCenter = defaultCenter
            self.workspaceObservers = workspaceObservers
            self.distributedObservers = distributedObservers
            self.defaultObservers = defaultObservers
            self.powerSourceObserver = powerSourceObserver
        }

        func cleanup() {
            workspaceObservers.forEach { workspaceCenter.removeObserver($0) }
            distributedObservers.forEach { distributedCenter.removeObserver($0) }
            defaultObservers.forEach { defaultCenter.removeObserver($0) }
            powerSourceObserver?.stop()
        }
    }

    deinit {
        let bag = ObserverBag(
            workspaceCenter: workspaceCenter,
            distributedCenter: distributedCenter,
            defaultCenter: defaultCenter,
            workspaceObservers: workspaceObservers,
            distributedObservers: distributedObservers,
            defaultObservers: defaultObservers,
            powerSourceObserver: powerSourceObserver
        )
        if Thread.isMainThread {
            bag.cleanup()
        } else {
            DispatchQueue.main.async {
                bag.cleanup()
            }
        }
    }

    @discardableResult
    func addObserver(_ handler: @escaping (Event) -> Void) -> UUID {
        let token = UUID()
        handlers[token] = handler
        if handlers.count == 1 {
            refreshPowerState()
            installSystemObserversIfNeeded()
        }
        return token
    }

    /// 可在任意线程调用（含非主线程隔离的 `deinit`）。主线程上同步退订，其余线程异步切回主线程退订。
    nonisolated func removeObserver(_ token: UUID) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.removeObserverOnMain(token)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.removeObserverOnMain(token)
                }
            }
        }
    }

    private func removeObserverOnMain(_ token: UUID) {
        guard handlers.removeValue(forKey: token) != nil else { return }
        if handlers.isEmpty {
            removeSystemObservers()
        }
    }

    func handleEvent(_ event: Event) {
        switch event {
        case .willSleep:
            asleep = true
        case .didWake:
            asleep = false
        case .screensDidSleep:
            screenAsleep = true
        case .screensDidWake:
            screenAsleep = false
        case .sessionDidResignActive:
            sessionInactive = true
        case .sessionDidBecomeActive:
            sessionInactive = false
        case .screenLocked:
            screenLocked = true
        case .screenUnlocked:
            screenLocked = false
        case .lowPowerModeChanged(let enabled):
            lowPowerMode = enabled
        case .powerSourceChanged(let battery):
            onBattery = battery
        }
        let snapshot = Array(handlers)
        for (token, handler) in snapshot {
            guard handlers[token] != nil else { continue }
            handler(event)
        }
    }

    private func refreshPowerState() {
        lowPowerMode = lowPowerModeProvider()
        onBattery = onBatteryProvider()
    }

    private func installSystemObserversIfNeeded() {
        guard !isObservingSystem else { return }
        isObservingSystem = true

        observe(workspaceCenter, name: NSWorkspace.willSleepNotification, storage: &workspaceObservers) {
            $0.handleEvent(.willSleep)
        }
        observe(workspaceCenter, name: NSWorkspace.didWakeNotification, storage: &workspaceObservers) {
            $0.handleEvent(.didWake)
        }
        observe(workspaceCenter, name: NSWorkspace.screensDidSleepNotification, storage: &workspaceObservers) {
            $0.handleEvent(.screensDidSleep)
        }
        observe(workspaceCenter, name: NSWorkspace.screensDidWakeNotification, storage: &workspaceObservers) {
            $0.handleEvent(.screensDidWake)
        }
        observe(workspaceCenter, name: NSWorkspace.sessionDidResignActiveNotification, storage: &workspaceObservers) {
            $0.handleEvent(.sessionDidResignActive)
        }
        observe(workspaceCenter, name: NSWorkspace.sessionDidBecomeActiveNotification, storage: &workspaceObservers) {
            $0.handleEvent(.sessionDidBecomeActive)
        }

        observe(distributedCenter, name: NSNotification.Name("com.apple.screenIsLocked"), storage: &distributedObservers) {
            $0.handleEvent(.screenLocked)
        }
        observe(distributedCenter, name: NSNotification.Name("com.apple.screenIsUnlocked"), storage: &distributedObservers) {
            $0.handleEvent(.screenUnlocked)
        }

        observe(defaultCenter, name: .NSProcessInfoPowerStateDidChange, storage: &defaultObservers) { monitor in
            let nowLowPower = monitor.lowPowerModeProvider()
            guard nowLowPower != monitor.lowPowerMode else { return }
            monitor.handleEvent(.lowPowerModeChanged(nowLowPower))
        }

        if installsPowerSourceObserver && powerSourceObserver == nil {
            powerSourceObserver = PowerSourceObserver { [weak self] battery in
                MainActor.assumeIsolated {
                    guard let self, battery != self.onBattery else { return }
                    self.handleEvent(.powerSourceChanged(onBattery: battery))
                }
            }
        }
    }

    private func removeSystemObservers() {
        guard isObservingSystem else { return }
        isObservingSystem = false
        workspaceObservers.forEach { workspaceCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        distributedObservers.forEach { distributedCenter.removeObserver($0) }
        distributedObservers.removeAll()
        defaultObservers.forEach { defaultCenter.removeObserver($0) }
        defaultObservers.removeAll()
        powerSourceObserver?.stop()
        powerSourceObserver = nil
        asleep = false
        screenAsleep = false
        screenLocked = false
        sessionInactive = false
    }

    private func observe(
        _ center: NotificationCenter,
        name: Notification.Name,
        storage: inout [NSObjectProtocol],
        action: @escaping @MainActor (SystemLifecycleMonitor) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self)
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        action(self)
                    }
                }
            }
        }
        storage.append(token)
    }
}
