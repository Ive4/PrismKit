// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class AIWorkbenchWindowController: NSObject, NSWindowDelegate {
    static let shared = AIWorkbenchWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitAIWorkbench")
    static let focusSearchNotification = Notification.Name("PrismKitAIWorkbenchFocusSearch")
    static let selectDomainNotification = Notification.Name("PrismKitAIWorkbenchSelectDomain")

    private var window: NSWindow?
    private var keyMonitor: Any?
    var onOpenSettings: (() -> Void)?
    var isVisible: Bool { window?.isVisible == true }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func show(
        domain: AIWorkbenchDomain? = nil,
        segment: AILocalModelsSegment? = nil,
        at pointer: CGPoint = NSEvent.mouseLocation
    ) {
        let controller = AIWorkbenchController.shared
        if let domain {
            NotificationCenter.default.post(name: Self.selectDomainNotification, object: domain)
        }
        if let segment {
            controller.selectSegmentByUser(segment)
        }
        controller.ensureStarted()

        var center = false
        if window == nil {
            let root = AIWorkbenchView(
                controller: controller,
                configStore: ConfigStore.shared,
                onOpenSettings: { [weak self] in self?.onOpenSettings?() }
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.title = L("AI 工作台")
            created.identifier = Self.windowID
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.minSize = NSSize(width: 880, height: 560)
            created.setFrameAutosaveName("AIWorkbenchWindow")
            center = !created.setFrameUsingName("AIWorkbenchWindow")
            if center {
                created.setContentSize(NSSize(width: 1040, height: 680))
            }
            window = created
            installKeyboardShortcuts(for: created)
        }

        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            WindowPlacement.place(window, on: WindowPlacement.pointerScreen(at: pointer), centered: center)
            Foreground.bring(window)
            controller.isWindowVisible = true
        }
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
                AIWorkbenchController.shared.cancelActiveGenerationIfRunning()
                return nil
            }
            guard flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            switch ch {
            case "1":
                NotificationCenter.default.post(name: Self.selectDomainNotification, object: AIWorkbenchDomain.localModels)
                return nil
            case "2":
                NotificationCenter.default.post(name: Self.selectDomainNotification, object: AIWorkbenchDomain.skills)
                return nil
            case "3":
                NotificationCenter.default.post(name: Self.selectDomainNotification, object: AIWorkbenchDomain.mcp)
                return nil
            case "4":
                NotificationCenter.default.post(name: Self.selectDomainNotification, object: AIWorkbenchDomain.agents)
                return nil
            case "5":
                NotificationCenter.default.post(name: Self.selectDomainNotification, object: AIWorkbenchDomain.memoryAndSessions)
                return nil
            case "f":
                NotificationCenter.default.post(name: Self.focusSearchNotification, object: nil)
                return nil
            case "r":
                Task { @MainActor in await AIWorkbenchController.shared.refreshAll() }
                return nil
            default:
                return event
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        AIWorkbenchController.shared.isWindowVisible = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
    }
}
