// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 独立“系统清理”窗口控制器：与设置窗口分离，支持按分类与明细自由勾选清理。
@MainActor
final class CleanerWindowController: NSObject, NSWindowDelegate {
    static let shared = CleanerWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitCleaner")

    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }

    func show(section: CleanerSidebarSelection? = nil, at pointer: CGPoint = NSEvent.mouseLocation) {
        let controller = CleanerController.shared
        controller.refreshEnvironment(configStore: ConfigStore.shared)
        if let section {
            controller.selectSidebar(section)
        }

        var center = false
        if window == nil {
            let root = CleanerWindowView(
                configStore: ConfigStore.shared,
                controller: controller
            )
            let host = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: host)
            window.title = L("系统清理")
            window.identifier = Self.windowID
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.minSize = NSSize(width: 820, height: 540)
            window.setFrameAutosaveName("CleanerWindow")
            center = !window.setFrameUsingName("CleanerWindow")
            if center {
                window.setContentSize(NSSize(width: 940, height: 640))
            }
            self.window = window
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

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        let c = CleanerController.shared
        if case .scanning = c.phase {
            c.cancelAll()
        } else if c.installerScanning || c.purgeScanning || c.analyzeScanning || c.optimizeScanning || c.slimScanning || c.uninstallLoadingList || c.uninstallLoadingPlan {
            c.cancelAll()
        }
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
        c.releaseUIStateIfIdle()
    }
}
