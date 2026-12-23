// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 独立“系统清理”窗口控制器：与设置窗口分离，提供智能扫描、分类清理与全模块工作台。
@MainActor
final class CleanerWindowController: NSObject, NSWindowDelegate {
    static let shared = CleanerWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitCleaner")

    private var window: NSWindow?
    private var keyMonitor: Any?
    var isVisible: Bool { window?.isVisible == true }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func show(
        section: CleanerSidebarSelection? = nil,
        appUpdateTab: AppUpdateSidebarTab? = nil,
        at pointer: CGPoint = NSEvent.mouseLocation
    ) {
        let controller = CleanerController.shared
        controller.cancelIdleRelease()
        controller.refreshEnvironmentIfNeeded(configStore: ConfigStore.shared)
        if let appUpdateTab {
            AppUpdateController.shared.sidebarTab = appUpdateTab
            controller.selectSidebar(section ?? .module(.appUpdate))
        } else if let section {
            controller.selectSidebar(section)
        } else if controller.sidebarSelection == .module(.appUpdate) {
            AppUpdateController.shared.refreshIfNeeded(configStore: ConfigStore.shared)
        }

        var center = false
        if window == nil {
            let root = CleanerWindowView(
                configStore: ConfigStore.shared,
                controller: controller
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = L("清理与升级")
            window.identifier = Self.windowID
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.minSize = NSSize(width: 840, height: 560)
            window.setFrameAutosaveName("CleanerWindow")
            center = !window.setFrameUsingName("CleanerWindow")
            if center {
                window.setContentSize(NSSize(width: 980, height: 660))
            }
            self.window = window
            installKeyboardShortcuts(for: window)
        }

        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            WindowPlacement.place(window, on: WindowPlacement.pointerScreen(at: pointer), centered: center)
            Foreground.bring(window)
        }
    }

    func closeIfVisible() {
        window?.close()
    }

    private func installKeyboardShortcuts(for window: NSWindow) {
        tearDownKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let controller = CleanerController.shared

            if flags.isEmpty && event.keyCode == 53 {
                let appUpdate = AppUpdateController.shared
                let hadPending = controller.pendingCleanConfirm
                    || controller.pendingDevCacheConfirm
                    || controller.pendingChatConfirm
                    || controller.pendingLargeFilesConfirm
                    || controller.pendingSmartCleanConfirm
                    || controller.pendingUninstallConfirm
                    || controller.pendingBrewUninstallConfirm
                    || controller.pendingLeftoverConfirm
                    || controller.pendingInstallerConfirm
                    || controller.pendingPurgeConfirm
                    || controller.pendingWorktreeConfirm
                    || controller.pendingAnalyzeTrashPath != nil
                    || controller.pendingSlimConfirm
                    || appUpdate.pendingMigrationConfirm != nil
                    || appUpdate.pendingBatchMigrateConfirm
                    || appUpdate.pendingUpgradeAllConfirm
                    || appUpdate.pendingCleanAllOrphanedConfirm
                if hadPending {
                    controller.clearAllConfirmations()
                    appUpdate.clearConfirmations()
                    return nil
                }
                return event
            }

            guard flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }

            if let digit = Int(chars), (0...9).contains(digit) {
                if digit == 1 {
                    controller.selectSidebar(.smartScan)
                } else {
                    let modules = CleanerModule.allCases
                    let idx = digit == 0 ? 8 : (digit - 2)
                    if idx < modules.count {
                        controller.selectSidebar(.module(modules[idx]))
                    }
                }
                return nil
            }

            if chars == "r" {
                Self.triggerRescanForCurrentSelection(controller)
                return nil
            }

            if chars == "f", controller.sidebarSelection == .module(.appUpdate) {
                NotificationCenter.default.post(name: AppUpdateController.focusSearchNotification, object: nil)
                return nil
            }

            return event
        }
    }

    private static func triggerRescanForCurrentSelection(_ controller: CleanerController) {
        switch controller.sidebarSelection {
        case .smartScan:
            if !controller.isSmartScanBusy { controller.startSmartScan() }
        case .module(.clean):
            if !controller.isCleanBusy { controller.startMoleDryRun() }
        case .module(.devCache):
            if !controller.isDevCacheBusy { controller.scanDevCaches() }
        case .module(.chat):
            if !controller.isChatBusy { controller.scanChatCaches(switchSidebar: false) }
        case .module(.largeFiles):
            if !controller.isLargeFilesBusy { controller.scanLargeFiles(switchSidebar: false) }
        case .module(.uninstall):
            switch controller.uninstallTab {
            case .leftovers:
                if !controller.isLeftoverBusy { controller.scanLeftovers() }
            case .homebrew:
                if !AppUpdateController.shared.isBusy {
                    AppUpdateController.shared.refreshAll(configStore: ConfigStore.shared, syncBrewIndex: false)
                }
            case .installed:
                if !controller.isUninstallBusy {
                    controller.loadInstalledApps(forceRefresh: true)
                }
            }
        case .module(.installer):
            if !controller.isInstallerBusy { controller.scanInstallers() }
        case .module(.appUpdate):
            if !AppUpdateController.shared.isBusy {
                AppUpdateController.shared.refreshAll(configStore: ConfigStore.shared, syncBrewIndex: false)
            }
        case .module(.purge):
            if controller.purgeTab == .worktrees {
                if !controller.isWorktreeBusy { controller.scanWorktrees() }
            } else if !controller.isPurgeBusy {
                controller.scanPurge()
            }
        case .module(.analyze):
            if let current = controller.analyzeResult, !current.overview {
                controller.runAnalyze(path: current.path, bypassCache: true)
            } else {
                controller.runAnalyzeOverview(bypassCache: true)
            }
        case .module(.optimize):
            if !controller.isOptimizeBusy { controller.scanOptimize() }
        case .module(.slim):
            if CleanerPlatform.isAppleSilicon && !controller.isSlimBusy { controller.scanSlim() }
        case .history:
            if !controller.historyLoading { controller.loadHistory() }
        case .whitelistAndSettings:
            break
        }
    }

    private func tearDownKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        tearDownKeyboardMonitor()
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
        CleanerController.shared.scheduleIdleRelease()
    }
}
