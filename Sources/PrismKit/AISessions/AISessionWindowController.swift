// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class AISessionWindowController: NSObject, NSWindowDelegate {
    static let shared = AISessionWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitAISessionWorkbench")
    static let focusSearchNotification = Notification.Name("PrismKitAISessionFocusSearch")
    static let syncNowNotification = Notification.Name("PrismKitAISessionSyncNow")
    static let toggleSettingsNotification = Notification.Name("PrismKitAISessionToggleSettings")
    static let openMemoryNotification = Notification.Name("PrismKitAISessionOpenMemory")
    static let openSessionsNotification = Notification.Name("PrismKitAISessionOpenSessions")

    private var window: NSWindow?
    private var keyMonitor: Any?
    private var fallbackConfig = AISessionConfigStore.load()
    private var fallbackMemoryConfig = AIMemoryConfigStore.load()
    var onOpenSettings: ((SettingsItem.ID?) -> Void)?
    var configBindingProvider: (() -> Binding<AISessionConfig>)?
    var memoryConfigBindingProvider: (() -> Binding<AIMemoryConfig>)?
    var isVisible: Bool { window?.isVisible == true }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func show(at pointer: CGPoint = NSEvent.mouseLocation) {
        let controller = AISessionController.shared
        let didExist = window != nil
        controller.startIfNeeded()
        controller.refreshInstallStatus()

        let configBinding: Binding<AISessionConfig>
        if let provided = configBindingProvider?() {
            configBinding = provided
        } else {
            configBinding = Binding(
                get: { [weak self] in self?.fallbackConfig ?? AISessionConfig() },
                set: { [weak self] newValue in
                    self?.fallbackConfig = newValue
                    controller.applyConfig(newValue)
                }
            )
        }

        let memoryController = AIMemoryController.shared
        memoryController.startIfNeeded()
        memoryController.refreshInstallStatus()
        let memoryConfigBinding: Binding<AIMemoryConfig>
        if let providedMem = memoryConfigBindingProvider?() {
            memoryConfigBinding = providedMem
        } else {
            memoryConfigBinding = Binding(
                get: { [weak self] in self?.fallbackMemoryConfig ?? AIMemoryConfig() },
                set: { [weak self] newValue in
                    self?.fallbackMemoryConfig = newValue
                    memoryController.applyConfig(newValue)
                }
            )
        }

        var center = false
        if window == nil {
            let root = AISessionWorkbenchView(
                controller: controller,
                config: configBinding,
                memoryController: memoryController,
                memoryConfig: memoryConfigBinding,
                onOpenSettings: { [weak self] item in self?.onOpenSettings?(item) }
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.identifier = Self.windowID
            created.setFrameAutosaveName("AISessionWorkbenchWindow")
            created.title = L("AI 会话")
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.backgroundColor = NSColor(PrismColors.surfaceBase)
            created.minSize = NSSize(width: 940, height: 580)
            center = !created.setFrameUsingName("AISessionWorkbenchWindow")
            if center {
                created.setContentSize(NSSize(width: 1120, height: 720))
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

        if didExist {
            Task {
                await controller.refreshLocalAndQuery()
            }
        }
    }

    func showDeviceManager(at pointer: CGPoint = NSEvent.mouseLocation) {
        AISessionController.shared.pendingOpenDeviceManager = true
        show(at: pointer)
    }

    func showMemory(at pointer: CGPoint = NSEvent.mouseLocation) {
        AISessionController.shared.pendingOpenMemory = true
        show(at: pointer)
    }

    func showSettings(tab: AISessionInWindowSettingsTab = .sources, at pointer: CGPoint = NSEvent.mouseLocation) {
        AISessionController.shared.pendingOpenSettingsTab = tab
        show(at: pointer)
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
            guard flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            switch ch {
            case "f":
                NotificationCenter.default.post(name: Self.focusSearchNotification, object: nil)
                return nil
            case "r":
                guard !AISessionController.shared.isSyncing else { return nil }
                NotificationCenter.default.post(name: Self.syncNowNotification, object: nil)
                Task { @MainActor in
                    await AISessionController.shared.syncAllNodes()
                }
                return nil
            case "w":
                window.performClose(nil)
                return nil
            case ",":
                NotificationCenter.default.post(name: Self.toggleSettingsNotification, object: nil)
                return nil
            case "1":
                NotificationCenter.default.post(name: Self.openSessionsNotification, object: nil)
                return nil
            case "2":
                NotificationCenter.default.post(name: Self.openMemoryNotification, object: nil)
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
