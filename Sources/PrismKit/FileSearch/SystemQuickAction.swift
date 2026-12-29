// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Foundation

/// 控制 Finder 是否在桌面渲染文件与磁盘图标。
enum DesktopIconsController {
    private static let finderDomain = "com.apple.finder" as CFString
    private static let createDesktopKey = "CreateDesktop" as CFString

    static var areIconsVisible: Bool {
        CFPreferencesAppSynchronize(finderDomain)
        if let value = CFPreferencesCopyAppValue(createDesktopKey, finderDomain) {
            if let boolVal = value as? Bool {
                return boolVal
            }
            if let numVal = value as? NSNumber {
                return numVal.boolValue
            }
        }
        return true
    }

    @MainActor
    @discardableResult
    static func setIconsVisible(_ visible: Bool) -> Bool {
        CFPreferencesSetAppValue(
            createDesktopKey,
            visible ? kCFBooleanTrue : kCFBooleanFalse,
            finderDomain
        )
        let synced = CFPreferencesAppSynchronize(finderDomain)
        restartFinder()
        return synced
    }

    @MainActor
    @discardableResult
    static func toggle() -> Bool {
        let next = !areIconsVisible
        _ = setIconsVisible(next)
        return next
    }

    @MainActor
    static func restartFinder() {
        let finders = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
        if finders.isEmpty {
            if let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
                NSWorkspace.shared.openApplication(at: finderURL, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        for app in finders {
            if !app.terminate() {
                app.forceTerminate()
            }
        }
    }
}

/// 文件搜索面板中可直接触发的系统与 PrismKit 快捷动作。
enum SystemQuickAction: String, CaseIterable, Hashable, Sendable {
    case lockScreen
    case toggleDarkMode
    case toggleDesktopIcons
    case emptyTrash
    case restartFinder
    case ejectExternalDrives
    case toggleKeepAwake
    case togglePresentationMode
    case toggleMicMute
    case togglePins
    case startScreenshot
    case startScrollCapture
    case startColorPicker
    case startRecording
    case startCaptureTranslate
    case openPhoneShare
    case openArchiveWorkbench
    case openLocalModelsWorkbench
    case openAISessionsWorkbench
}

@MainActor
struct SystemActionDependencies {
    var toggleKeepAwake: () -> Void
    var togglePresentationMode: () -> Void
    var toggleMicMute: () -> Void
    var togglePins: () -> Void
    var startScreenshot: () -> Void
    var startCaptureTranslate: () -> Void
    var openPhoneShare: () -> Void
    var openArchiveWorkbench: () -> Void = {}
    var openLocalModelsWorkbench: () -> Void = {}
    var openAISessionsWorkbench: () -> Void = {}
    var startScrollCapture: () -> Void = {}
    var startColorPicker: () -> Void = {}
    var startRecording: () -> Void = {}
}

@MainActor
enum SystemActionExecutor {
    static func execute(
        _ action: SystemQuickAction,
        dependencies: SystemActionDependencies?,
        beforeModal: (() -> Void)? = nil
    ) {
        switch action {
        case .lockScreen:
            beforeModal?()
            lockScreen()
        case .toggleDarkMode:
            beforeModal?()
            toggleDarkMode()
        case .toggleDesktopIcons:
            beforeModal?()
            let visible = DesktopIconsController.toggle()
            EnhancementHUD.shared.show(
                symbol: visible ? "rectangle.on.rectangle" : "rectangle.on.rectangle.slash",
                text: visible ? L("已显示桌面图标") : L("已隐藏桌面图标"),
                duration: 1.2
            )
        case .emptyTrash:
            beforeModal?()
            confirmAndEmptyTrash()
        case .restartFinder:
            beforeModal?()
            DesktopIconsController.restartFinder()
            EnhancementHUD.shared.show(symbol: "folder.badge.gearshape", text: L("已重启访达"), duration: 1.2)
        case .ejectExternalDrives:
            beforeModal?()
            ejectAllExternalDrives()
        case .toggleKeepAwake:
            beforeModal?()
            dependencies?.toggleKeepAwake()
        case .togglePresentationMode:
            beforeModal?()
            dependencies?.togglePresentationMode()
        case .toggleMicMute:
            beforeModal?()
            dependencies?.toggleMicMute()
        case .togglePins:
            beforeModal?()
            dependencies?.togglePins()
        case .startScreenshot:
            beforeModal?()
            dependencies?.startScreenshot()
        case .startScrollCapture:
            beforeModal?()
            dependencies?.startScrollCapture()
        case .startColorPicker:
            beforeModal?()
            dependencies?.startColorPicker()
        case .startRecording:
            beforeModal?()
            dependencies?.startRecording()
        case .startCaptureTranslate:
            beforeModal?()
            dependencies?.startCaptureTranslate()
        case .openPhoneShare:
            beforeModal?()
            dependencies?.openPhoneShare()
        case .openArchiveWorkbench:
            beforeModal?()
            dependencies?.openArchiveWorkbench()
        case .openLocalModelsWorkbench:
            beforeModal?()
            dependencies?.openLocalModelsWorkbench()
        case .openAISessionsWorkbench:
            beforeModal?()
            dependencies?.openAISessionsWorkbench()
        }
    }

    static func externalEjectableVolumes(fileManager: FileManager = .default) -> [URL] {
        let keys: [URLResourceKey] = [
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeIsLocalKey,
        ]
        guard let urls = fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }
        return urls.filter { url in
            let path = url.path
            if path == "/" || path.hasPrefix("/System/Volumes") {
                return false
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                return false
            }
            let isLocal = values.volumeIsLocal ?? true
            let isRemovable = values.volumeIsRemovable ?? false
            let isEjectable = values.volumeIsEjectable ?? false
            let isExternal = (values.volumeIsInternal == false)
            return isLocal && (isRemovable || isEjectable || isExternal)
        }
    }

    private static func ejectAllExternalDrives() {
        let volumes = externalEjectableVolumes()
        guard !volumes.isEmpty else {
            EnhancementHUD.shared.show(symbol: "eject", text: L("未发现可推出的外接磁盘"), duration: 1.2)
            return
        }
        var ejected = 0
        var failed = 0
        for url in volumes {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                ejected += 1
            } catch {
                Log.app.warning("SystemQuickAction: eject failed for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                failed += 1
            }
        }
        if failed == 0 {
            let text = "\(L("已推出外接磁盘")) · \(String(format: L("共推出 %ld 个卷宗"), ejected))"
            EnhancementHUD.shared.show(symbol: "eject.fill", text: text, duration: 1.5)
        } else if ejected > 0 {
            let text = "\(L("部分磁盘已推出")) · \(String(format: L("成功 %ld 个，失败 %ld 个"), ejected, failed))"
            EnhancementHUD.shared.show(symbol: "eject.fill", text: text, duration: 1.8)
        } else {
            NSSound.beep()
            EnhancementHUD.shared.show(symbol: "exclamationmark.triangle", text: L("无法推出外接磁盘"), duration: 1.5)
        }
    }

    private static func confirmAndEmptyTrash() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("确认清空废纸篓？")
        alert.informativeText = L("废纸篓中的项目将被永久删除，无法撤销。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("清空"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let source = "tell application \"Finder\" to empty trash"
            var errInfo: NSDictionary?
            let script = NSAppleScript(source: source)
            _ = script?.executeAndReturnError(&errInfo)
            DispatchQueue.main.async {
                if script != nil && errInfo == nil {
                    EnhancementHUD.shared.show(symbol: "trash", text: L("已清空废纸篓"), duration: 1.3)
                } else {
                    Log.app.warning("SystemQuickAction: empty trash failed: \(String(describing: errInfo), privacy: .public)")
                    NSSound.beep()
                }
            }
        }
    }

    private static func toggleDarkMode() {
        DispatchQueue.global(qos: .userInitiated).async {
            let source = "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"
            var errInfo: NSDictionary?
            let script = NSAppleScript(source: source)
            _ = script?.executeAndReturnError(&errInfo)
            let stateSource = "tell application \"System Events\" to tell appearance preferences to get dark mode"
            var stateErr: NSDictionary?
            let stateScript = NSAppleScript(source: stateSource)
            let darkDesc = stateScript?.executeAndReturnError(&stateErr)
            let darkVal = (stateScript != nil && stateErr == nil) ? darkDesc?.booleanValue : nil
            DispatchQueue.main.async {
                guard script != nil && errInfo == nil else {
                    Log.app.warning("SystemQuickAction: toggle dark mode failed: \(String(describing: errInfo), privacy: .public)")
                    NSSound.beep()
                    return
                }
                let isDark = darkVal ?? (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                EnhancementHUD.shared.show(
                    symbol: isDark ? "moon.fill" : "sun.max.fill",
                    text: isDark ? L("已切换至深色模式") : L("已切换至浅色模式"),
                    duration: 1.2
                )
            }
        }
    }

    private static func lockScreen() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            typealias LockFn = @convention(c) () -> Void
            let lock = unsafeBitCast(sym, to: LockFn.self)
            lock()
            return
        }
        Synthetic.afterModifiersReleased {
            Synthetic.tap(KeyStroke(KeyCode.q, [.maskControl, .maskCommand]))
        }
    }
}
