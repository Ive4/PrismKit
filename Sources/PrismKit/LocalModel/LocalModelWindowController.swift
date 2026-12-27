// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class LocalModelWindowController: NSObject, NSWindowDelegate {
    static let shared = LocalModelWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitLocalModelWorkbench")
    static let focusSearchNotification = Notification.Name("PrismKitLocalModelFocusSearch")
    static let closeInspectorNotification = Notification.Name("PrismKitLocalModelCloseInspector")

    private var window: NSWindow?
    private var keyMonitor: Any?
    var onOpenSettings: ((SettingsItem.ID?) -> Void)?
    var isVisible: Bool { window?.isVisible == true }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func show(
        section: LocalModelWorkbenchSection? = nil,
        at pointer: CGPoint = NSEvent.mouseLocation
    ) {
        let controller = LocalModelController.shared
        if let section {
            controller.selectedSection = section
        }
        controller.ensureInitializedAndRefresh()

        var center = false
        if window == nil {
            let root = LocalModelWorkbenchView(
                controller: controller,
                configStore: ConfigStore.shared,
                onOpenSettings: { [weak self] item in self?.onOpenSettings?(item) }
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.identifier = Self.windowID
            created.setFrameAutosaveName("LocalModelWorkbenchWindow")
            created.title = L("本地模型")
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.backgroundColor = NSColor(PrismColors.surfaceBase)
            created.minSize = NSSize(width: 880, height: 560)
            center = !created.setFrameUsingName("LocalModelWorkbenchWindow")
            if center {
                created.setContentSize(NSSize(width: 1040, height: 680))
            }
            created.isReleasedWhenClosed = false
            created.delegate = self
            window = created
            installKeyboardShortcuts(for: created)
        }

        guard let window else { return }
        StandaloneWindowCoordinator.shared.register(window)
        if window.isMiniaturized { window.deminiaturize(nil) }
        WindowPlacement.place(window, on: WindowPlacement.pointerScreen(at: pointer), centered: center)
        Foreground.bring(window)
    }

    func closeIfVisible() {
        window?.close()
    }

    private func installKeyboardShortcuts(for window: NSWindow) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            if flags.isEmpty && event.keyCode == 53 {
                NotificationCenter.default.post(name: Self.closeInspectorNotification, object: nil)
                return nil
            }
            guard flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            switch ch {
            case "f":
                NotificationCenter.default.post(name: Self.focusSearchNotification, object: nil)
                return nil
            case ".":
                NotificationCenter.default.post(name: Self.closeInspectorNotification, object: nil)
                return nil
            case "1":
                LocalModelController.shared.selectedSection = .installed
                return nil
            case "2":
                LocalModelController.shared.selectedSection = .explore
                return nil
            case "3":
                LocalModelController.shared.selectedSection = .discovery
                return nil
            case "4":
                LocalModelController.shared.selectedSection = .benchmark
                return nil
            default:
                return event
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
        StandaloneWindowCoordinator.shared.unregister(closing)
        MemoryReclaimer.scheduleRelief()
    }
}
