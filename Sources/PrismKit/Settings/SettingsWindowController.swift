// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// 设置窗口的标识。标题会随语言变，找这个窗口时用它
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitSettings")

    /// macOS 系统权限弹窗（如本地网络、文件访问）对应的宿主进程，关闭后需把设置窗口带回前台。
    private static let systemPromptHosts: Set<String> = [
        "com.apple.UserNotificationCenter",
        "com.apple.coreservices.uiagent",
        "com.apple.SecurityAgent",
    ]

    private let configStore: ConfigStore
    private let state: AppState
    private let clipboardProvider: @MainActor () -> ClipboardController
    private let selection = SettingsSelection()
    private var window: NSWindow?
    private var occlusionObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastResignedKeyAt: Date?
    private var waitingForSystemPrompt = false
    private var keyMonitor: Any?
    var onVisibilityChanged: ((Bool) -> Void)?
    var isVisible: Bool { window?.isVisible == true }

    init(configStore: ConfigStore, state: AppState, clipboardProvider: @escaping @MainActor () -> ClipboardController) {
        self.configStore = configStore
        self.state = state
        self.clipboardProvider = clipboardProvider
        super.init()
    }

    deinit {
        tearDownWindowResources()
    }

    func showClipboardSync(at pointer: CGPoint = NSEvent.mouseLocation) {
        selection.clipboardSection = .sync
        show(tab: .clipboard, at: pointer)
    }

    func show(tab: SettingsTab, reveal item: SettingsItem.ID, at pointer: CGPoint = NSEvent.mouseLocation) {
        show(tab: tab, at: pointer)
        selection.reveal(item, in: tab)
    }

    func show(tab: SettingsTab? = nil, at pointer: CGPoint = NSEvent.mouseLocation) {
        state.refreshLoginItem()
        if let tab { selection.tab = tab }
        selection.windowVisible = true
        let screen = WindowPlacement.pointerScreen(at: pointer)
        var center = false
        if window == nil {
            let root = SettingsView(
                configStore: configStore, state: state,
                clipboardProvider: clipboardProvider, selection: selection
            )
            let host = NSHostingController(rootView: root.environmentObject(selection))
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = L("PrismKit 设置")
            window.identifier = SettingsWindowController.windowID
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = NSColor(PrismColors.surfaceBase)
            window.minSize = NSSize(width: 740, height: 540)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.delegate = self
            window.setFrameAutosaveName("SettingsWindow")
            center = !window.setFrameUsingName("SettingsWindow")
            // Resolve the SwiftUI size before positioning the window for its first presentation.
            if center {
                let fit = host.view.fittingSize
                window.setContentSize(NSSize(width: max(820, fit.width), height: max(660, fit.height)))
            }
            // 窗口关掉、被挡住或最小化时暂停依赖可见状态的界面更新。
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [selection] note in
                guard let window = note.object as? NSWindow else { return }
                let visible = window.occlusionState.contains(.visible)
                if selection.windowVisible != visible { selection.windowVisible = visible }
            }
            installSystemPromptRestoreObservers(for: window)
            self.window = window
            installKeyboardShortcuts(for: window)
        }
        if let window {
            MainActor.assumeIsolated {
                StandaloneWindowCoordinator.shared.register(window)
                if window.isMiniaturized { window.deminiaturize(nil) }
                WindowPlacement.place(window, on: screen, centered: center)
                Foreground.bring(window)
            }
            onVisibilityChanged?(true)
        }
    }

    private func installKeyboardShortcuts(for window: NSWindow) {
        let orderedTabs = SettingsGroup.allCases.flatMap(\.tabs)
        // ⌘F 聚焦搜索框，⌘1–⌘9 快速切页（正在录快捷键时不拦截，避免吞掉 Win+F / Alt+F 等组合键）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard !FrontAppTracker.shared.recordingShortcut.get(),
                  let window, event.window === window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let chars = event.charactersIgnoringModifiers?.lowercased()
            else { return event }

            if chars == "f", let field = SettingsSearchField.current {
                window.makeFirstResponder(field)
                return nil
            }
            if let digit = Int(chars), (1...min(orderedTabs.count, 9)).contains(digit) {
                self?.selection.tab = orderedTabs[digit - 1]
                return nil
            }
            return event
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        tearDownWindowResources()
        selection.windowVisible = false
        selection.clearSearch()
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
        MainActor.assumeIsolated {
            StandaloneWindowCoordinator.shared.unregister(closing)
        }
        onVisibilityChanged?(false)
        AppInfo.clearIconCache()
        if DisplayScalingModel.isInstantiated {
            DisplayScalingModel.shared.releaseIdleCache()
        }
        MemoryReclaimer.scheduleRelief()
    }

    private func installSystemPromptRestoreObservers(for window: NSWindow) {
        let nc = NotificationCenter.default
        windowObservers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.lastResignedKeyAt = nil
            self?.waitingForSystemPrompt = false
        })
        windowObservers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.lastResignedKeyAt = Date()
        })

        let ws = NSWorkspace.shared.notificationCenter
        // 菜单栏应用（LSUIElement）在系统权限弹窗关闭后，macOS 默认会把焦点交回上一个程序坞应用，
        // 导致设置窗口被盖在后面；识别到系统弹窗关闭后把设置窗口带回前台。
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self, weak window] note in
            guard let self, let window, window.isVisible, !window.isMiniaturized,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier
            else { return }
            if Self.systemPromptHosts.contains(bundleID) {
                let recentlyActive = window.isKeyWindow
                    || self.lastResignedKeyAt.map { Date().timeIntervalSince($0) < 2 } == true
                if recentlyActive {
                    self.waitingForSystemPrompt = true
                }
            } else if self.waitingForSystemPrompt, bundleID != Bundle.main.bundleIdentifier {
                self.waitingForSystemPrompt = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak window] in
                    guard let window, window.isVisible, !window.isMiniaturized else { return }
                    Foreground.bring(window)
                }
            }
        })
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self, weak window] note in
            guard let self, let window, self.waitingForSystemPrompt, window.isVisible, !window.isMiniaturized,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier,
                  Self.systemPromptHosts.contains(bundleID)
            else { return }
            self.waitingForSystemPrompt = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak window] in
                guard let window, window.isVisible, !window.isMiniaturized else { return }
                Foreground.bring(window)
            }
        })
    }

    private func tearDownWindowResources() {
        if let observer = occlusionObserver {
            NotificationCenter.default.removeObserver(observer)
            occlusionObserver = nil
        }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        waitingForSystemPrompt = false
        lastResignedKeyAt = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
