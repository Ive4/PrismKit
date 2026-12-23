// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics

/// 纯状态机：保护长按修饰键语音输入，在按下其他键或组合修饰键时及时取消以免把快捷键当成听写。
struct VoiceHoldGuard: Equatable {
    enum Action: Equatable {
        case none
        case scheduleStart(token: UInt64)
        case emitStart
        case emitEnd
        case emitCancel
    }

    private(set) var keyCode: CGKeyCode?
    private(set) var started = false
    private(set) var token: UInt64 = 0

    mutating func handleTargetModifierDown(_ targetKeyCode: CGKeyCode, otherModifiersPresent: Bool) -> Action {
        if otherModifiersPresent {
            return handleOtherModifierOrKey()
        }
        guard keyCode == nil else { return .none }
        keyCode = targetKeyCode
        started = false
        token &+= 1
        return .scheduleStart(token: token)
    }

    mutating func handleTimerFired(expectedToken: UInt64, targetKeyCode: CGKeyCode) -> Action {
        guard token == expectedToken, keyCode == targetKeyCode, !started else {
            return .none
        }
        started = true
        return .emitStart
    }

    mutating func handleTargetModifierUp() -> Action {
        guard keyCode != nil else { return .none }
        let wasStarted = started
        keyCode = nil
        started = false
        token &+= 1
        return wasStarted ? .emitEnd : .none
    }

    mutating func handleOtherModifierOrKey() -> Action {
        guard keyCode != nil else { return .none }
        let wasStarted = started
        keyCode = nil
        started = false
        token &+= 1
        return wasStarted ? .emitCancel : .none
    }

    mutating func reset(emitEndIfStarted: Bool) -> Action {
        let wasStarted = started
        keyCode = nil
        started = false
        token &+= 1
        if wasStarted && emitEndIfStarted {
            return .emitEnd
        }
        return .none
    }
}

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
    /// 语音输入：长按修饰键计时与组合键防误触（EventTap 线程与延迟回调共用，须加锁保护）
    private struct VoiceHoldState {
        var guardState = VoiceHoldGuard()
        var timer: DispatchWorkItem?
    }
    private let voiceHoldState = Locked(VoiceHoldState())
    /// 语音输入：双击修饰键检测
    private var voiceDoubleTapKey: VoiceModifierKey?
    private var voiceDoubleTapState: (phase: Int, firstDown: TimeInterval, firstUp: TimeInterval, secondDown: TimeInterval) = (0, 0, 0, 0)
    /// 最近一次同步到 environment.keyboardLayout 的值，避免每次按键都获取写锁。
    private var lastPublishedLayout: KeyboardLayoutKind?
    /// 防误触退出守卫（拦截单次 ⌘Q）。
    private let quitGuard = QuitGuard()
    /// 全局快捷短语触发词滚动缓冲。
    private var snippetBuffer = SnippetTriggerBuffer()
    private var lastSnippetFrontBundleID: String?

    /// 滚轮缩放或鼠标按键打断连按 Ctrl，避免 Ctrl+滚轮误呼出文件搜索。
    func cancelDoubleControl() {
        _ = doubleControl.feed(.other, at: 0)
        cancelVoiceHoldAndDoubleTap()
        snippetBuffer.reset()
    }

    private func cancelVoiceHoldAndDoubleTap(emitEndIfStarted: Bool = true) {
        let action = voiceHoldState.update { state -> VoiceHoldGuard.Action in
            state.timer?.cancel()
            state.timer = nil
            return state.guardState.reset(emitEndIfStarted: emitEndIfStarted)
        }
        if action == .emitEnd {
            DispatchQueue.main.async { [onCommand] in onCommand(.voiceInputHoldEnd) }
        }
        voiceDoubleTapState = (0, 0, 0, 0)
    }

    private func handleOtherKeyOrModifierForVoiceHold() {
        let action = voiceHoldState.update { state -> VoiceHoldGuard.Action in
            let result = state.guardState.handleOtherModifierOrKey()
            state.timer?.cancel()
            state.timer = nil
            return result
        }
        if action == .emitCancel {
            DispatchQueue.main.async { [onCommand] in onCommand(.voiceInputCancel) }
        }
    }

    private func watchVoiceModifier(_ event: CGEvent, appConfig: AppConfig) {
        let cfg = appConfig.voiceInput
        guard cfg.enabled else {
            cancelVoiceHoldAndDoubleTap()
            return
        }
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let now = ProcessInfo.processInfo.systemUptime

        switch cfg.triggerMode {
        case .holdModifier:
            let target = cfg.holdModifier
            guard keyCode == target.keyCode else {
                // 按下其他修饰键时取消计时或静默中止已启动的录音，避免 ⌘⇧4 / ⌘⌥I 误变听写。
                handleOtherKeyOrModifierForVoiceHold()
                return
            }
            let others = event.flags.intersection(target.otherModifierFlags)
            let isDown = event.flags.contains(target.flag)
            if isDown {
                var scheduledWork: DispatchWorkItem?
                var immediateAction: VoiceHoldGuard.Action = .none
                voiceHoldState.update { state in
                    let result = state.guardState.handleTargetModifierDown(
                        target.keyCode,
                        otherModifiersPresent: !others.isEmpty
                    )
                    switch result {
                    case .scheduleStart(let expectedToken):
                        let work = DispatchWorkItem { [weak self, onCommand] in
                            guard let self else { return }
                            let fire = self.voiceHoldState.update { inner -> VoiceHoldGuard.Action in
                                let action = inner.guardState.handleTimerFired(
                                    expectedToken: expectedToken,
                                    targetKeyCode: target.keyCode
                                )
                                if action == .emitStart {
                                    inner.timer = nil
                                }
                                return action
                            }
                            if fire == .emitStart {
                                DispatchQueue.main.async { onCommand(.voiceInputHoldStart) }
                            }
                        }
                        state.timer?.cancel()
                        state.timer = work
                        scheduledWork = work
                    case .emitCancel:
                        state.timer?.cancel()
                        state.timer = nil
                        immediateAction = .emitCancel
                    default:
                        break
                    }
                }
                if immediateAction == .emitCancel {
                    DispatchQueue.main.async { [onCommand] in onCommand(.voiceInputCancel) }
                } else if let scheduledWork {
                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.16, execute: scheduledWork)
                }
            } else {
                let action = voiceHoldState.update { state -> VoiceHoldGuard.Action in
                    state.timer?.cancel()
                    state.timer = nil
                    return state.guardState.handleTargetModifierUp()
                }
                if action == .emitEnd {
                    DispatchQueue.main.async { [onCommand] in onCommand(.voiceInputHoldEnd) }
                }
            }

        case .doubleTapModifier:
            let target = cfg.doubleTapModifier
            if voiceDoubleTapKey != target {
                voiceDoubleTapKey = target
                voiceDoubleTapState = (0, 0, 0, 0)
            }
            guard keyCode == target.keyCode else {
                voiceDoubleTapState = (0, 0, 0, 0)
                return
            }
            let down = event.flags.contains(target.flag)
            let others = event.flags.intersection(target.otherModifierFlags)
            guard others.isEmpty else {
                voiceDoubleTapState = (0, 0, 0, 0)
                return
            }
            let maxPress: TimeInterval = 0.35
            let maxGap: TimeInterval = 0.4
            switch (voiceDoubleTapState.phase, down) {
            case (0, true):
                voiceDoubleTapState = (1, now, 0, 0)
            case (1, false):
                if now - voiceDoubleTapState.firstDown <= maxPress {
                    voiceDoubleTapState = (2, voiceDoubleTapState.firstDown, now, 0)
                } else {
                    voiceDoubleTapState = (0, 0, 0, 0)
                }
            case (2, true):
                if now - voiceDoubleTapState.firstUp <= maxGap {
                    voiceDoubleTapState = (3, voiceDoubleTapState.firstDown, voiceDoubleTapState.firstUp, now)
                } else {
                    voiceDoubleTapState = (1, now, 0, 0)
                }
            case (3, false):
                let hit = (now - voiceDoubleTapState.secondDown) <= maxPress
                voiceDoubleTapState = (0, 0, 0, 0)
                if hit && AppCatalog.kind(of: environment.current.get(), userExcluded: []) != .excluded {
                    DispatchQueue.main.async { [onCommand] in onCommand(.voiceInputToggle) }
                }
            default:
                voiceDoubleTapState = down ? (1, now, 0, 0) : (0, 0, 0, 0)
            }

        case .toggleShortcut:
            break
        }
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
            if !environment.captureActive.get() {
                watchDoubleControl(event, appConfig: appConfig)
                watchVoiceModifier(event, appConfig: appConfig)
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isDown = type == .keyDown
        if isDown {
            _ = doubleControl.feed(.other, at: 0)
            voiceDoubleTapState = (0, 0, 0, 0)
        }

        // 录音、识别或切窗提示激活时，无修饰 Esc 立即取消。
        if isDown,
           environment.voiceInputActive.get(),
           keyCode == KeyCode.escape,
           event.flags.intersection(.modifierKeys).isEmpty {
            cancelVoiceHoldAndDoubleTap(emitEndIfStarted: false)
            DispatchQueue.main.async { [onCommand] in onCommand(.voiceInputCancel) }
            return nil
        }

        if isDown {
            handleOtherKeyOrModifierForVoiceHold()
        }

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
        } else if appConfig.display.keyboardBrightnessControlEnabled,
                  !searchPanelActive,
                  frontAppKind != .excluded,
                  (keyCode == KeyCode.f14 || keyCode == KeyCode.f15),
                  let externalDisplayID = externalDisplayUnderPoint(event.location),
                  event.flags.intersection(.modifierKeys).isEmpty
                      || event.flags.intersection(.modifierKeys) == [.maskAlternate, .maskShift] {
            let fine = event.flags.intersection(.modifierKeys) == [.maskAlternate, .maskShift]
            let step = fine ? MediaKeyDecoder.fineStep : MediaKeyDecoder.normalStep
            let delta = keyCode == KeyCode.f15 ? step : -step
            action = .command(.adjustExternalBrightness(displayID: externalDisplayID, delta: delta))
        } else {
            let context = KeyContext(
                appKind: frontAppKind,
                clipboardEnabled: appConfig.clipboard.enabled,
                clipboardOpenShortcut: appConfig.clipboard.openShortcut,
                clipboardPastePlainShortcut: appConfig.clipboard.pastePlainShortcut,
                openSettingsShortcut: appConfig.general.openSettingsShortcut,
                toggleMicMuteShortcut: appConfig.enhancements.toggleMicMuteShortcut,
                togglePresentationModeShortcut: appConfig.enhancements.togglePresentationModeShortcut,
                togglePinsShortcut: appConfig.capture.togglePinsShortcut,
                translationEnabled: appConfig.translation.enabled,
                translationOpenShortcut: appConfig.translation.openShortcut,
                translationSelectionShortcut: appConfig.translation.selectionShortcut,
                translationCaptureShortcut: appConfig.translation.captureShortcut,
                captureEnabled: appConfig.capture.enabled,
                screenPinsEnabled: appConfig.capture.enableScreenPins,
                presentationModeEnabled: appConfig.enhancements.presentationModeEnabled,
                cleanerEnabled: appConfig.cleaner.enabled,
                openCleanerShortcut: appConfig.cleaner.openShortcut,
                archiveEnabled: appConfig.archive.enabled,
                openArchiveShortcut: appConfig.archive.openShortcut,
                aiCenterEnabled: appConfig.aiCenter.enabled,
                openAIWorkbenchShortcut: appConfig.aiCenter.openShortcut,
                downloadsEnabled: appConfig.downloads.enabled,
                openDownloadWorkbenchShortcut: appConfig.downloads.openShortcut,
                searchPanelActive: searchPanelActive,
                recordingEnabled: appConfig.recording.enabled,
                recordingShortcut: appConfig.recording.shortcut,
                scrollCaptureEnabled: appConfig.capture.enableScrollingCapture,
                scrollCaptureShortcut: appConfig.capture.scrollCaptureShortcut,
                colorPickerShortcut: appConfig.capture.colorPickerShortcut,
                voiceInputEnabled: appConfig.voiceInput.enabled,
                voiceInputTriggerMode: appConfig.voiceInput.triggerMode,
                voiceInputToggleShortcut: appConfig.voiceInput.toggleShortcut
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
            if !isRepeat {
                feedSnippetTrigger(
                    keyCode: keyCode,
                    event: event,
                    mods: mods,
                    frontApp: frontApp,
                    frontAppKind: frontAppKind,
                    searchPanelActive: searchPanelActive,
                    clipboardConfig: appConfig.clipboard
                )
            }
            return Unmanaged.passUnretained(event)

        case .command(let command):
            snippetBuffer.reset()
            activeKeys[keyCode] = action
            let allowRepeat: Bool = if case .adjustExternalBrightness = command { true } else { false }
            if !isRepeat || allowRepeat {
                DispatchQueue.main.async { [onCommand] in onCommand(command) }
            }
            return nil
        }
    }

    func handleSystemDefined(event: CGEvent) -> Unmanaged<CGEvent>? {
        let appConfig = config.get()
        let displayCfg = appConfig.display
        guard displayCfg.keyboardBrightnessControlEnabled || displayCfg.keyboardVolumeControlEnabled else {
            return Unmanaged.passUnretained(event)
        }
        guard !environment.recordingShortcut.get(),
              !environment.captureActive.get(),
              AppCatalog.kind(of: environment.current.get(), userExcluded: []) != .excluded else {
            return Unmanaged.passUnretained(event)
        }
        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              let mediaAction = MediaKeyDecoder.decode(
                  subtype: nsEvent.subtype.rawValue,
                  data1: nsEvent.data1,
                  flags: event.flags
              ) else {
            return Unmanaged.passUnretained(event)
        }
        guard let displayID = externalDisplayUnderPoint(event.location) else {
            return Unmanaged.passUnretained(event)
        }
        switch mediaAction {
        case .brightness(let delta):
            guard displayCfg.keyboardBrightnessControlEnabled else {
                return Unmanaged.passUnretained(event)
            }
            DispatchQueue.main.async { [onCommand] in
                onCommand(.adjustExternalBrightness(displayID: displayID, delta: delta))
            }
            return nil
        case .volume(let delta):
            guard displayCfg.keyboardVolumeControlEnabled,
                  DisplayExternalController.externalDDCVolumeDisplays.get().contains(displayID) else {
                return Unmanaged.passUnretained(event)
            }
            DispatchQueue.main.async { [onCommand] in
                onCommand(.adjustExternalVolume(displayID: displayID, delta: delta))
            }
            return nil
        case .muteToggle:
            guard displayCfg.keyboardVolumeControlEnabled,
                  DisplayExternalController.externalDDCVolumeDisplays.get().contains(displayID) else {
                return Unmanaged.passUnretained(event)
            }
            DispatchQueue.main.async { [onCommand] in
                onCommand(.toggleExternalMute(displayID: displayID))
            }
            return nil
        }
    }

    private func externalDisplayUnderPoint(_ point: CGPoint) -> CGDirectDisplayID? {
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &displayID, &count) == .success,
              count > 0,
              CGDisplayIsBuiltin(displayID) == 0 else {
            return nil
        }
        return displayID
    }

    private func feedSnippetTrigger(
        keyCode: CGKeyCode,
        event: CGEvent,
        mods: CGEventFlags,
        frontApp: AppIdentity,
        frontAppKind: AppKind,
        searchPanelActive: Bool,
        clipboardConfig: ClipboardConfig
    ) {
        if lastSnippetFrontBundleID != frontApp.bundleID {
            lastSnippetFrontBundleID = frontApp.bundleID
            snippetBuffer.reset()
        }
        guard clipboardConfig.enabled,
              clipboardConfig.enableGlobalSnippetExpansion,
              !searchPanelActive,
              frontAppKind != .excluded,
              !(frontApp.bundleID.map { clipboardConfig.excludedApps.contains($0) } ?? false) else {
            snippetBuffer.reset()
            return
        }
        if keyCode == KeyCode.backspace && mods.isEmpty {
            snippetBuffer.backspace()
            return
        }
        let resetKeys: Set<CGKeyCode> = [
            KeyCode.returnKey, KeyCode.keypadEnter, KeyCode.tab, KeyCode.escape,
            KeyCode.home, KeyCode.end, KeyCode.pageUp, KeyCode.pageDown,
            KeyCode.forwardDelete, KeyCode.leftArrow, KeyCode.rightArrow,
            KeyCode.upArrow, KeyCode.downArrow,
        ]
        guard !resetKeys.contains(keyCode), mods.subtracting(.maskShift).isEmpty else {
            snippetBuffer.reset()
            return
        }
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
        guard length > 0 else { return }
        let chars = String(utf16CodeUnits: buffer, count: length)
        let snapshot = SnippetTriggerRegistry.shared.get()
        if let match = snippetBuffer.append(chars, snapshot: snapshot) {
            DispatchQueue.main.async { [onCommand] in
                onCommand(.expandSnippet(itemID: match.itemID, triggerLength: match.trigger.count))
            }
        }
    }

    /// 拦截被系统暂停后调用：之前记下的按键状态已经不可靠，清空。
    func reset(proxy: CGEventTapProxy) {
        cancelDoubleControl()
        snippetBuffer.reset()
        quitGuard.reset()
        activeKeys.removeAll()
    }
}
