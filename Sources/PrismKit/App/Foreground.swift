// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices

/// 统一托管所有独立窗口的可见性与激活策略。
///
/// 菜单栏应用在 `.accessory` 模式下打开独立窗口时，切到其他应用或关闭系统对话框后极易被系统
/// 连带隐藏或压回后台。有独立窗口打开期间临时切到 `.regular`，全部关闭后再恢复 `.accessory`。
@MainActor
final class StandaloneWindowCoordinator {
    static let shared = StandaloneWindowCoordinator()

    private let windows = NSHashTable<NSWindow>.weakObjects()
    private weak var lastPresentedWindow: NSWindow?
    private var pendingSync: DispatchWorkItem?

    var activeWindows: [NSWindow] {
        windows.allObjects
    }

    func register(_ window: NSWindow) {
        pendingSync?.cancel()
        pendingSync = nil
        window.hidesOnDeactivate = false
        window.canHide = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        windows.add(window)
        lastPresentedWindow = window
        syncActivationPolicy()
    }

    func markPresented(_ window: NSWindow) {
        guard windows.contains(window) else { return }
        lastPresentedWindow = window
        syncActivationPolicy()
    }

    func unregister(_ window: NSWindow) {
        windows.remove(window)
        if lastPresentedWindow === window {
            lastPresentedWindow = windows.allObjects.first
        }
        pendingSync?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingSync = nil
                self?.syncActivationPolicy()
            }
        }
        pendingSync = work
        DispatchQueue.main.async(execute: work)
    }

    func syncActivationPolicy() {
        guard !SelfTest.isRequested, NSApp != nil else { return }
        let desired: NSApplication.ActivationPolicy = activeWindows.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    @discardableResult
    func restoreOpenWindows() -> Bool {
        let open = activeWindows
        guard !open.isEmpty else { return false }
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        let target: NSWindow = {
            if let last = lastPresentedWindow, open.contains(where: { $0 === last }) {
                return last
            }
            return open[0]
        }()
        for win in open where win !== target {
            if win.isVisible && !win.isMiniaturized {
                win.orderFrontRegardless()
            }
        }
        if target.isMiniaturized {
            target.deminiaturize(nil)
        }
        Foreground.bring(target)
        return true
    }
}

/// 把本程序的窗口带到最前面。
///
/// macOS 14 起是“协作式激活”：程序只能请求激活，系统觉得不该切时就不切。菜单栏程序从自己的菜单里
/// 打开窗口，常常因此被挡在别的程序的窗口后面。先正常请求；没成功时用辅助功能接口把本程序设为前台
/// （本程序本来就需要辅助功能权限）。
enum Foreground {
    @MainActor
    static func bring(_ window: NSWindow) {
        StandaloneWindowCoordinator.shared.markPresented(window)
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // 即使没能激活，窗口也先摆到最上面，不会被挡住。
        window.orderFrontRegardless()
        StandaloneWindowCoordinator.shared.syncActivationPolicy()
        // 菜单关闭、激活请求生效都要一点时间，稍后再看。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard window.isVisible, !NSApp.isActive else { return }
            let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            let result = AXUIElementSetAttributeValue(me, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            if result != .success { Log.app.error("无法把窗口切到前台：\(result.rawValue)") }
            window.makeKeyAndOrderFront(nil)
        }
    }
}
