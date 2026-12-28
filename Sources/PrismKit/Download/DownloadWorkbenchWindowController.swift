// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class DownloadWorkbenchWindowController: NSObject, NSWindowDelegate {
    static let shared = DownloadWorkbenchWindowController()
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitDownloadWorkbench")
    static let selectTaskNotification = Notification.Name("PrismKitDownloadSelectTask")
    static let openNewDownloadNotification = Notification.Name("PrismKitDownloadOpenNew")
    static let openTorrentsNotification = Notification.Name("PrismKitDownloadOpenTorrents")
    static let focusSearchNotification = Notification.Name("PrismKitDownloadFocusSearch")
    static let selectGroupNotification = Notification.Name("PrismKitDownloadSelectGroup")
    static let closeInspectorNotification = Notification.Name("PrismKitDownloadCloseInspector")
    static let pasteURLNotification = Notification.Name("PrismKitDownloadPasteURL")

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
        selectedTaskID: UUID? = nil,
        openNewDownload: Bool = false,
        initialURLs: [String] = [],
        torrentFiles: [URL] = [],
        at pointer: CGPoint = NSEvent.mouseLocation
    ) {
        let controller = DownloadWorkbenchController.shared
        controller.refreshEngineStatus()

        var center = false
        if window == nil {
            let root = DownloadWorkbenchView(
                controller: controller,
                configStore: ConfigStore.shared,
                onOpenSettings: { [weak self] item in self?.onOpenSettings?(item) }
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.identifier = Self.windowID
            created.setFrameAutosaveName("DownloadWorkbenchWindowV2")
            created.title = L("下载中心")
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.backgroundColor = NSColor(PrismColors.surfaceBase)
            created.minSize = NSSize(width: 920, height: 580)
            center = !created.setFrameUsingName("DownloadWorkbenchWindowV2")
            if center {
                let visibleFrame = WindowPlacement.pointerScreen(at: pointer)?.visibleFrame ?? NSScreen.main?.visibleFrame
                let defaultW: CGFloat = visibleFrame.map { min(1200, max(920, $0.width - 80)) } ?? 1200
                let defaultH: CGFloat = visibleFrame.map { min(740, max(580, $0.height - 80)) } ?? 740
                created.setContentSize(NSSize(width: defaultW, height: defaultH))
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
        controller.setWindowVisible(true)

        if let selectedTaskID {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.selectTaskNotification, object: selectedTaskID)
            }
        }
        if openNewDownload || !initialURLs.isEmpty {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.openNewDownloadNotification, object: initialURLs)
            }
        }
        if !torrentFiles.isEmpty {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.openTorrentsNotification, object: torrentFiles)
            }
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
                NotificationCenter.default.post(name: Self.closeInspectorNotification, object: nil)
                return nil
            }
            guard flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            switch ch {
            case "n":
                NotificationCenter.default.post(name: Self.openNewDownloadNotification, object: [String]())
                return nil
            case "f":
                NotificationCenter.default.post(name: Self.focusSearchNotification, object: nil)
                return nil
            case "v":
                if window.firstResponder is NSTextView {
                    return event
                }
                NotificationCenter.default.post(name: Self.pasteURLNotification, object: nil)
                return nil
            case ".":
                NotificationCenter.default.post(name: Self.closeInspectorNotification, object: nil)
                return nil
            case "1":
                NotificationCenter.default.post(name: Self.selectGroupNotification, object: DownloadSidebarGroup.all)
                return nil
            case "2":
                NotificationCenter.default.post(name: Self.selectGroupNotification, object: DownloadSidebarGroup.active)
                return nil
            case "3":
                NotificationCenter.default.post(name: Self.selectGroupNotification, object: DownloadSidebarGroup.completed)
                return nil
            case "4":
                NotificationCenter.default.post(name: Self.selectGroupNotification, object: DownloadSidebarGroup.failed)
                return nil
            default:
                return event
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        DownloadWorkbenchController.shared.checkClipboardOnAppActivate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        DownloadWorkbenchController.shared.setWindowVisible(false)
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
