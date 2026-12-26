// SPDX-License-Identifier: MIT

import AppKit

/// 只在系统剪贴板仍保留本次复制的截图时支持 Ctrl+V。
struct CaptureClipboard {
    static let general = CaptureClipboard(pasteboard: .general)

    let pasteboard: NSPasteboard
    private let tracker: Tracker

    init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
        self.tracker = Tracker(
            pasteboard: pasteboard,
            monitorsChanges: pasteboard === NSPasteboard.general,
            lifecycleMonitor: nil
        )
    }

    init(
        pasteboard: NSPasteboard,
        monitorsChanges: Bool,
        lifecycleMonitor: SystemLifecycleMonitor? = nil
    ) {
        self.pasteboard = pasteboard
        self.tracker = Tracker(
            pasteboard: pasteboard,
            monitorsChanges: monitorsChanges,
            lifecycleMonitor: lifecycleMonitor
        )
    }

    func copy(_ png: Data) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return false }
        let changeCount = pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return false }
        tracker.markCopied(changeCount)
        return true
    }

    /// 告知截图剪贴板跟踪器当前是否有外部轮询（例如 `ClipboardWatcher`）接管 `NSPasteboard.general`。
    /// 外部轮询激活时不再启动冗余的 10 秒兜底定时器。
    func setExternalPasteboardPollingActive(_ active: Bool) {
        tracker.setExternalPasteboardPollingActive(active)
    }

    var isExternalPasteboardPollingActive: Bool {
        tracker.isExternalPasteboardPollingActive
    }

    var isFallbackTimerActive: Bool {
        tracker.isFallbackTimerActive
    }

    /// 供主线程调用（例如剪贴板监听或应用切换时）同步最新变化计数。
    func refreshIfNeeded() {
        tracker.refreshIfNeeded()
    }

    var containsScreenshot: Bool {
        tracker.containsScreenshot
    }

    private final class Tracker: @unchecked Sendable {
        let pasteboard: NSPasteboard
        let monitorsChanges: Bool
        let lifecycleMonitor: SystemLifecycleMonitor?
        let copiedChangeCount = Locked<Int?>(nil)
        private let externalPollingActive = Locked<Bool>(false)
        private var timer: Timer?
        private var lifecycleToken: UUID?
        private var asleep = false
        private var screenAsleep = false
        private var screenLocked = false
        private var sessionInactive = false
        private var paused: Bool { asleep || screenAsleep || screenLocked || sessionInactive }

        init(pasteboard: NSPasteboard, monitorsChanges: Bool, lifecycleMonitor: SystemLifecycleMonitor?) {
            self.pasteboard = pasteboard
            self.monitorsChanges = monitorsChanges
            self.lifecycleMonitor = lifecycleMonitor
        }

        deinit {
            let activeTimer = timer
            let token = lifecycleToken
            let injected = lifecycleMonitor
            if Thread.isMainThread {
                activeTimer?.invalidate()
                if let token {
                    MainActor.assumeIsolated {
                        (injected ?? SystemLifecycleMonitor.shared).removeObserver(token)
                    }
                }
            } else {
                if let activeTimer {
                    DispatchQueue.main.async { activeTimer.invalidate() }
                }
                if let token {
                    if let injected {
                        injected.removeObserver(token)
                    } else {
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                SystemLifecycleMonitor.shared.removeObserver(token)
                            }
                        }
                    }
                }
            }
        }

        var isExternalPasteboardPollingActive: Bool {
            externalPollingActive.get()
        }

        var isFallbackTimerActive: Bool {
            timer != nil
        }

        func setExternalPasteboardPollingActive(_ active: Bool) {
            externalPollingActive.set(active)
            let apply = { [weak self] in
                guard let self else { return }
                if active {
                    self.timer?.invalidate()
                    self.timer = nil
                } else {
                    self.scheduleTimer()
                }
            }
            if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        }

        func markCopied(_ changeCount: Int) {
            copiedChangeCount.set(changeCount)
            guard monitorsChanges else { return }
            let start = { [weak self] in
                guard let self, self.copiedChangeCount.get() != nil else { return }
                self.installObservers()
                self.scheduleTimer()
            }
            if Thread.isMainThread { start() } else { DispatchQueue.main.async(execute: start) }
        }

        private func scheduleTimer() {
            guard Thread.isMainThread,
                  monitorsChanges,
                  !externalPollingActive.get(),
                  !paused,
                  copiedChangeCount.get() != nil else { return }
            timer?.invalidate()
            // 仅在没有 ClipboardWatcher 等外部轮询接管时启 10s 低频兜底，减少常驻唤醒。
            let t = Timer(timeInterval: 10.0, repeats: true) { [weak self] _ in
                self?.refreshIfNeeded()
            }
            t.tolerance = 3.0
            RunLoop.main.add(t, forMode: .default)
            timer = t
        }

        private func handleLifecycleEvent(_ event: SystemLifecycleMonitor.Event) {
            switch event {
            case .willSleep:
                setLifecycleFlag { $0.asleep = true }
            case .didWake:
                setLifecycleFlag { $0.asleep = false }
            case .screensDidSleep:
                setLifecycleFlag { $0.screenAsleep = true }
            case .screensDidWake:
                setLifecycleFlag { $0.screenAsleep = false }
            case .sessionDidResignActive:
                setLifecycleFlag { $0.sessionInactive = true }
            case .sessionDidBecomeActive:
                setLifecycleFlag { $0.sessionInactive = false }
            case .screenLocked:
                setLifecycleFlag { $0.screenLocked = true }
            case .screenUnlocked:
                setLifecycleFlag { $0.screenLocked = false }
            case .lowPowerModeChanged, .powerSourceChanged:
                break
            }
        }

        private func setLifecycleFlag(_ update: (Tracker) -> Void) {
            let wasPaused = paused
            update(self)
            let nowPaused = paused
            guard wasPaused != nowPaused else { return }
            if nowPaused {
                timer?.invalidate()
                timer = nil
            } else {
                refreshIfNeeded()
                scheduleTimer()
            }
        }

        private func installObservers() {
            guard lifecycleToken == nil else { return }
            let injected = lifecycleMonitor
            MainActor.assumeIsolated {
                let monitor = injected ?? SystemLifecycleMonitor.shared
                lifecycleToken = monitor.addObserver { [weak self] event in
                    self?.handleLifecycleEvent(event)
                }
                asleep = monitor.asleep
                screenAsleep = monitor.screenAsleep
                screenLocked = monitor.screenLocked
                sessionInactive = monitor.sessionInactive
            }
        }

        private func removeObservers() {
            if let token = lifecycleToken {
                lifecycleToken = nil
                if let injected = lifecycleMonitor {
                    injected.removeObserver(token)
                } else if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        SystemLifecycleMonitor.shared.removeObserver(token)
                    }
                } else {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            SystemLifecycleMonitor.shared.removeObserver(token)
                        }
                    }
                }
            }
            asleep = false
            screenAsleep = false
            screenLocked = false
            sessionInactive = false
        }

        func refreshIfNeeded() {
            guard Thread.isMainThread, let copied = copiedChangeCount.get() else { return }
            if pasteboard.changeCount != copied {
                copiedChangeCount.set(nil)
                timer?.invalidate()
                timer = nil
                removeObservers()
            }
        }

        var containsScreenshot: Bool {
            guard let copied = copiedChangeCount.get() else { return false }
            if Thread.isMainThread {
                let matches = pasteboard.changeCount == copied
                if !matches {
                    copiedChangeCount.set(nil)
                    timer?.invalidate()
                    timer = nil
                    removeObservers()
                }
                return matches
            }
            // 事件拦截线程禁止调用 AppKit 的 NSPasteboard.changeCount，直接读取主线程维护的状态。
            return true
        }
    }
}
