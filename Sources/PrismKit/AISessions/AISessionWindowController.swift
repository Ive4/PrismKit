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
    static let openPageNotification = Notification.Name("PrismKitAIHubOpenPage")
    static let toggleCommandPaletteNotification = Notification.Name("PrismKitAIHubToggleCommandPalette")
    static let dismissOverlayNotification = Notification.Name("PrismKitAIHubDismissOverlay")

    private static let frameAutosaveName = "AIHubWorkbenchWindowV2"
    static let minWindowSize = NSSize(width: 980, height: 640)

    static func defaultContentSize(for visibleFrame: CGRect?) -> NSSize {
        let targetAspect: CGFloat = 1.6
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return NSSize(width: 1320, height: 825)
        }
        let maxW = max(minWindowSize.width, floor(visibleFrame.width - 120))
        let maxH = max(minWindowSize.height, floor(visibleFrame.height - 88))
        var width = min(maxW, min(1360, max(1080, round(visibleFrame.width * 0.82))))
        var height = round(width / targetAspect)
        if height > maxH {
            height = maxH
            width = min(maxW, max(minWindowSize.width, round(height * targetAspect)))
        }
        height = max(minWindowSize.height, min(850, height))
        width = max(minWindowSize.width, min(maxW, width))
        return NSSize(width: width, height: height)
    }

    private var window: NSWindow?
    private var keyMonitor: Any?
    private let fallbackHolder = AIHubFallbackConfigHolder()
    var onOpenSettings: ((SettingsItem.ID?) -> Void)?
    var configStoreProvider: (() -> ConfigStore?)?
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

        let memoryController = AIMemoryController.shared
        memoryController.startIfNeeded()
        memoryController.refreshInstallStatus()

        var center = false
        if window == nil {
            let rootView: AnyView
            if let configStore = configStoreProvider?() {
                rootView = AnyView(
                    AIHubStoreRootView(
                        configStore: configStore,
                        controller: controller,
                        memoryController: memoryController,
                        onOpenSettings: { [weak self] item in self?.onOpenSettings?(item) }
                    )
                )
            } else if configBindingProvider != nil || memoryConfigBindingProvider != nil {
                let configBinding = configBindingProvider?() ?? Binding(
                    get: { [weak self] in self?.fallbackHolder.aiSessions ?? AISessionConfig() },
                    set: { [weak self] newValue in
                        self?.fallbackHolder.aiSessions = newValue
                        controller.applyConfig(newValue)
                    }
                )
                let memoryConfigBinding = memoryConfigBindingProvider?() ?? Binding(
                    get: { [weak self] in self?.fallbackHolder.aiMemory ?? AIMemoryConfig() },
                    set: { [weak self] newValue in
                        self?.fallbackHolder.aiMemory = newValue
                        memoryController.applyConfig(newValue)
                    }
                )
                rootView = AnyView(
                    AISessionWorkbenchView(
                        controller: controller,
                        config: configBinding,
                        memoryController: memoryController,
                        memoryConfig: memoryConfigBinding,
                        onOpenSettings: { [weak self] item in self?.onOpenSettings?(item) }
                    )
                )
            } else {
                rootView = AnyView(
                    AIHubFallbackRootView(
                        holder: fallbackHolder,
                        controller: controller,
                        memoryController: memoryController,
                        onOpenSettings: { [weak self] item in self?.onOpenSettings?(item) }
                    )
                )
            }
            let host = NSHostingController(rootView: rootView)
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.identifier = Self.windowID
            created.title = L("AI 记忆")
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.collectionBehavior.insert(.fullScreenPrimary)
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.backgroundColor = NSColor(PrismColors.surfaceBase)
            created.minSize = Self.minWindowSize
            let restored = created.setFrameUsingName(Self.frameAutosaveName)
            center = !restored
            if center {
                let visibleFrame = WindowPlacement.pointerScreen(at: pointer)?.visibleFrame ?? NSScreen.main?.visibleFrame
                created.setContentSize(Self.defaultContentSize(for: visibleFrame))
            }
            created.setFrameAutosaveName(Self.frameAutosaveName)
            created.isReleasedWhenClosed = false
            created.delegate = self
            window = created
            installKeyboardShortcuts(for: created)
        }

        guard let window else { return }
        StandaloneWindowCoordinator.shared.register(window)
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.styleMask.contains(.fullScreen) {
            WindowPlacement.place(window, on: WindowPlacement.pointerScreen(at: pointer), centered: center)
        }
        Foreground.bring(window)
        controller.setWindowVisible(true)

        if didExist {
            Task {
                await controller.refreshLocalAndQuery()
                await memoryController.refreshStatusAndInbox()
            }
        }
    }

    func showPage(_ page: AIHubPage, at pointer: CGPoint = NSEvent.mouseLocation) {
        let alreadyVisible = window != nil
        show(at: pointer)
        if alreadyVisible {
            NotificationCenter.default.post(
                name: Self.openPageNotification,
                object: nil,
                userInfo: ["page": page.rawValue]
            )
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": page.rawValue]
                )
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
            if flags.isEmpty && event.keyCode == 53 {
                NotificationCenter.default.post(name: Self.dismissOverlayNotification, object: nil)
                return event
            }
            if flags == [.control, .command], event.charactersIgnoringModifiers?.lowercased() == "f" {
                window.toggleFullScreen(nil)
                return nil
            }
            guard flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            switch ch {
            case "k":
                NotificationCenter.default.post(name: Self.toggleCommandPaletteNotification, object: nil)
                return nil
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
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": AIHubPage.overview.rawValue]
                )
                return nil
            case "2":
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": AIHubPage.sessions.rawValue]
                )
                return nil
            case "3":
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": AIHubPage.inbox.rawValue]
                )
                return nil
            case "4":
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": AIHubPage.knowledge.rawValue]
                )
                return nil
            case "5":
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": AIHubPage.distill.rawValue]
                )
                return nil
            case "6":
                NotificationCenter.default.post(
                    name: Self.openPageNotification,
                    object: nil,
                    userInfo: ["page": AIHubPage.context.rawValue]
                )
                return nil
            default:
                return event
            }
        }
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        if AISessionController.isInstantiated {
            AISessionController.shared.setWindowVisible(false)
        }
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

@MainActor
private final class AIHubFallbackConfigHolder: ObservableObject {
    @Published var aiSessions: AISessionConfig = AISessionConfigStore.load()
    @Published var aiMemory: AIMemoryConfig = AIMemoryConfigStore.load()
}

private struct AIHubStoreRootView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: AISessionController
    @ObservedObject var memoryController: AIMemoryController
    let onOpenSettings: (SettingsItem.ID?) -> Void

    var body: some View {
        AISessionWorkbenchView(
            controller: controller,
            config: $configStore.config.aiSessions,
            memoryController: memoryController,
            memoryConfig: $configStore.config.aiMemory,
            onOpenSettings: onOpenSettings
        )
    }
}

private struct AIHubFallbackRootView: View {
    @ObservedObject var holder: AIHubFallbackConfigHolder
    @ObservedObject var controller: AISessionController
    @ObservedObject var memoryController: AIMemoryController
    let onOpenSettings: (SettingsItem.ID?) -> Void

    var body: some View {
        AISessionWorkbenchView(
            controller: controller,
            config: $holder.aiSessions,
            memoryController: memoryController,
            memoryConfig: $holder.aiMemory,
            onOpenSettings: onOpenSettings
        )
    }
}
