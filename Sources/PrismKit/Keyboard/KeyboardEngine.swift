// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics

/// 在事件拦截线程上处理全局热键与双击 Ctrl，其余按键原样透传。
final class KeyboardEngine {
    private let config: Locked<AppConfig>
    private let environment: FrontAppTracker
    private let onCommand: (SystemCommand) -> Void
    let devices = InputDeviceMonitor.keyboards()

    /// 检测到常规复制/剪切快捷键时在主线程触发，让剪贴板监听在低频轮询下也能及时捕获连续复制。
    var onCopyOrCut: (() -> Void)?

    /// 按下时做出的决定，松开时照着做。键是物理键码。
    private var activeKeys: [CGKeyCode: KeyAction] = [:]
    /// 连按两下 Ctrl 呼出文件搜索（F1）
    private var doubleControl = DoubleTapDetector()
    /// 最近一次同步到 environment.keyboardLayout 的值，避免每次按键都获取写锁。
    private var lastPublishedLayout: KeyboardLayoutKind?
    /// 防误触退出守卫（拦截单次 ⌘Q）。
    private let quitGuard = QuitGuard()

    /// 滚轮缩放或鼠标按键打断连按 Ctrl，避免 Ctrl+滚轮误呼出文件搜索。
    func cancelDoubleControl() {
        _ = doubleControl.feed(.other, at: 0)
    }

    init(config: Locked<AppConfig>, environment: FrontAppTracker, onCommand: @escaping (SystemCommand) -> Void) {
        self.config = config
        self.environment = environment
        self.onCommand = onCommand
    }

    /// 只看不改：连按两下 Ctrl 时通知主线程打开文件搜索。远程桌面、虚拟机里不响应，Ctrl 留给里面的系统。
    private func watchDoubleControl(_ event: CGEvent, appConfig: AppConfig) {
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == KeyCode.control || keyCode == KeyCode.rightControl else {
            _ = doubleControl.feed(.other, at: 0)
            return
        }
        guard appConfig.fileSearch.enabled else {
            _ = doubleControl.feed(.other, at: 0)
            return
        }
        let down = event.flags.contains(.maskControl)
        let now = ProcessInfo.processInfo.systemUptime
        // 按着 Ctrl 点了鼠标（Mac 上的右键）：不算单按一下 Ctrl，免得连着两次 Ctrl+点击打开搜索
        if !down, let start = doubleControl.pressStart {
            let sinceClick = min(
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown),
                min(
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .rightMouseDown),
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .otherMouseDown)
                )
            )
            if sinceClick < now - start {
                _ = doubleControl.feed(.other, at: 0)
                return
            }
        }
        let input = DoubleTapDetector.Input.control(down: down, flags: event.flags)
        guard doubleControl.feed(input, at: now) else { return }
        guard AppCatalog.kind(of: environment.current.get(), userExcluded: []) != .excluded else { return }
        DispatchQueue.main.async { [onCommand] in onCommand(.fileSearch) }
    }

    /// 当前这把键盘的布局（任何线程都可以调用，自测与鼠标侧键用）。
    func currentLayout() -> KeyboardLayoutKind {
        config.get().keyboard.layout(for: devices.activeDevice)
    }

    func handle(type: CGEventType, event: CGEvent, proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let appConfig = config.get()
        var cfg = appConfig.keyboard
        let device = devices.activeDevice
        let layout = cfg.layout(for: device)
        if lastPublishedLayout != layout {
            lastPublishedLayout = layout
            environment.keyboardLayout.set(layout)
        }
        // 设置里正在录快捷键：原样放行，录下实际按的键（也不算连按 Ctrl）
        if environment.recordingShortcut.get() {
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            if !environment.captureActive.get() { watchDoubleControl(event, appConfig: appConfig) }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isDown = type == .keyDown
        if isDown { _ = doubleControl.feed(.other, at: 0) }

        if !isDown {
            if keyCode == KeyCode.q, appConfig.enhancements.quitGuardEnabled {
                let frontApp = environment.current.get()
                let outcome = quitGuard.evaluate(
                    bundleID: frontApp.bundleID,
                    isRepeat: false,
                    isKeyDown: false,
                    at: ProcessInfo.processInfo.systemUptime,
                    config: appConfig.enhancements
                )
                activeKeys.removeValue(forKey: keyCode)
                if outcome != .allow { return nil }
                return Unmanaged.passUnretained(event)
            }
            guard let action = activeKeys.removeValue(forKey: keyCode), action != .pass else {
                return Unmanaged.passUnretained(event)
            }
            return nil
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // 选区面板处理自己的键；热键本身的松键仍由上面的 !isDown 配对。
        if environment.captureActive.get() {
            if isRepeat, let previous = activeKeys[keyCode], previous != .pass { return nil }
            return Unmanaged.passUnretained(event)
        }

        let clipboardPanelActive = environment.clipboardPanelActive.get()
        // 历史面板里 F3 留给选中的图片，即使用户把 F3 录成了全局截图键。
        if clipboardPanelActive, keyCode == KeyCode.f3,
           event.flags.intersection(.modifierKeys).isEmpty {
            return Unmanaged.passUnretained(event)
        }

        let fileSearchPanelActive = environment.fileSearchPanelActive.get()
        let searchPanelActive = clipboardPanelActive || fileSearchPanelActive
        let frontApp = environment.current.get()
        let frontAppKind = searchPanelActive ? .normal : AppCatalog.kind(of: frontApp, userExcluded: [])

        // 防误触退出：必须先于 isRepeat 短路判断，以便长按模式感知持续按住时间。
        if keyCode == KeyCode.q,
           !searchPanelActive,
           appConfig.enhancements.quitGuardEnabled,
           frontAppKind != .excluded,
           event.flags.intersection(.modifierKeys) == .maskCommand {
            let outcome = quitGuard.evaluate(
                bundleID: frontApp.bundleID,
                isRepeat: isRepeat,
                isKeyDown: true,
                at: ProcessInfo.processInfo.systemUptime,
                config: appConfig.enhancements
            )
            switch outcome {
            case .allow:
                activeKeys[keyCode] = .pass
                if isRepeat {
                    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
                }
                return Unmanaged.passUnretained(event)
            case .swallowWithHint:
                let cmd = SystemCommand.quitGuardHint(appName: frontApp.name ?? "", mode: appConfig.enhancements.quitGuardMode)
                activeKeys[keyCode] = .command(cmd)
                DispatchQueue.main.async { [onCommand] in onCommand(cmd) }
                return nil
            case .swallowSilent:
                let cmd = SystemCommand.quitGuardHint(appName: frontApp.name ?? "", mode: appConfig.enhancements.quitGuardMode)
                activeKeys[keyCode] = .command(cmd)
                return nil
            }
        }

        cfg.layout = layout
        let mapper = KeyMapper(config: cfg)
        let action: KeyAction
        if isRepeat, let previous = activeKeys[keyCode] {
            action = previous
        } else if environment.scrollingCaptureActive.get(), event.flags.intersection(.modifierKeys).isEmpty,
                  [KeyCode.returnKey, KeyCode.keypadEnter, KeyCode.escape].contains(keyCode) {
            // 接住完整的按下/松开，避免结束长截图的回车同时发到下面的聊天窗口。
            action = .command(keyCode == KeyCode.escape ? .cancelScrollingCapture : .finishScrollingCapture)
        } else {
            let context = KeyContext(
                appKind: frontAppKind,
                clipboardEnabled: appConfig.clipboard.enabled,
                clipboardOpenShortcut: appConfig.clipboard.openShortcut,
                clipboardPastePlainShortcut: appConfig.clipboard.pastePlainShortcut,
                openSettingsShortcut: appConfig.general.openSettingsShortcut,
                toggleMicMuteShortcut: appConfig.enhancements.toggleMicMuteShortcut,
                togglePinsShortcut: appConfig.capture.togglePinsShortcut,
                translationEnabled: appConfig.translation.enabled,
                translationOpenShortcut: appConfig.translation.openShortcut,
                translationSelectionShortcut: appConfig.translation.selectionShortcut,
                searchPanelActive: searchPanelActive
            )
            action = mapper.action(keyCode: keyCode, flags: event.flags, context: context)
        }

        switch action {
        case .pass:
            activeKeys[keyCode] = .pass
            let mods = event.flags.intersection(.modifierKeys)
            let isCopyOrCut = (keyCode == KeyCode.c && (mods == .maskCommand || mods == [.maskCommand, .maskShift]))
                || (keyCode == KeyCode.x && mods == .maskCommand)
            if isCopyOrCut {
                DispatchQueue.main.async { [weak self] in
                    self?.onCopyOrCut?()
                }
            }
            return Unmanaged.passUnretained(event)

        case .command(let command):
            activeKeys[keyCode] = action
            if !isRepeat {
                DispatchQueue.main.async { [onCommand] in onCommand(command) }
            }
            return nil
        }
    }

    /// 拦截被系统暂停后调用：之前记下的按键状态已经不可靠，清空。
    func reset(proxy: CGEventTapProxy) {
        cancelDoubleControl()
        quitGuard.reset()
        activeKeys.removeAll()
    }
}
