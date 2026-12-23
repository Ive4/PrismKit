// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

/// 按 Windows 习惯理解的修饰键。
struct WinModifiers: OptionSet, Hashable {
    let rawValue: Int
    static let ctrl = WinModifiers(rawValue: 1 << 0)
    static let alt = WinModifiers(rawValue: 1 << 1)
    static let win = WinModifiers(rawValue: 1 << 2)
    static let shift = WinModifiers(rawValue: 1 << 3)
}

/// 需要程序自己完成的系统操作。
enum SystemCommand: Equatable {
    case clipboardHistory
    case pastePlainText
    case capture(CaptureMode)
    case startRecording
    case finishScrollingCapture, cancelScrollingCapture
    /// 连按两下 Ctrl：文件搜索（F1）
    case fileSearch
    /// 全局打开设置窗口
    case openSettings
    /// 全局打开系统清理工作台
    case openCleaner
    /// 全局打开压缩与解压工作台
    case openArchive
    /// 全局打开 AI 工作台
    case openAIWorkbench
    /// 全局打开下载中心
    case openDownloadWorkbench
    /// 全局切换默认麦克风静音
    case toggleMicrophoneMute
    /// 全局切换演示/会议模式
    case togglePresentationMode
    /// 全局隐藏/显示所有桌面贴图
    case toggleAllPins
    /// 全局打开独立翻译面板
    case openTranslation
    /// 全局划词翻译（读取当前选中文本并翻译）
    case translateSelection
    /// 防误触退出提示（由主线程展示 HUD）
    case quitGuardHint(appName: String, mode: QuitGuardMode)
    /// 外接显示器快捷键调光/调音量/静音
    case adjustExternalBrightness(displayID: CGDirectDisplayID, delta: Int)
    case adjustExternalVolume(displayID: CGDirectDisplayID, delta: Int)
    case toggleExternalMute(displayID: CGDirectDisplayID)
    /// 全局快捷短语自动展开
    case expandSnippet(itemID: UUID, triggerLength: Int)
    /// 语音输入法控制
    case voiceInputHoldStart
    case voiceInputHoldEnd
    case voiceInputToggle
    case voiceInputCancel
}

/// 对一次按键的处理结果。
enum KeyAction: Equatable {
    /// 原样放行
    case pass
    /// 执行系统操作，按键本身吞掉
    case command(SystemCommand)
}

/// 判断按键时需要的环境信息。
struct KeyContext {
    var appKind: AppKind
    var clipboardEnabled: Bool
    var clipboardOpenShortcut: WinShortcut? = nil
    var clipboardPastePlainShortcut: WinShortcut? = nil
    var openSettingsShortcut: WinShortcut? = nil
    var toggleMicMuteShortcut: WinShortcut? = nil
    var togglePresentationModeShortcut: WinShortcut? = nil
    var togglePinsShortcut: WinShortcut? = nil
    var translationEnabled: Bool = true
    var translationOpenShortcut: WinShortcut? = nil
    var translationSelectionShortcut: WinShortcut? = nil
    var translationCaptureShortcut: WinShortcut? = nil
    var captureEnabled: Bool = true
    var screenPinsEnabled: Bool = true
    var presentationModeEnabled: Bool = true
    var cleanerEnabled: Bool = true
    var openCleanerShortcut: WinShortcut? = nil
    var archiveEnabled: Bool = true
    var openArchiveShortcut: WinShortcut? = nil
    var aiCenterEnabled: Bool = true
    var openAIWorkbenchShortcut: WinShortcut? = nil
    var downloadsEnabled: Bool = true
    var openDownloadWorkbenchShortcut: WinShortcut? = nil
    var searchPanelActive = false
    var recordingEnabled: Bool = true
    var recordingShortcut: WinShortcut? = nil
    var scrollCaptureEnabled: Bool = true
    var scrollCaptureShortcut: WinShortcut? = nil
    var colorPickerShortcut: WinShortcut? = nil
    var voiceInputEnabled: Bool = true
    var voiceInputTriggerMode: VoiceTriggerMode = .holdModifier
    var voiceInputToggleShortcut: WinShortcut? = nil
}

/// 热键规则。只做判断，不碰系统事件，方便测试。
struct KeyMapper {
    var config: KeyboardConfig

    /// 实际按下的 Mac 修饰键对应哪种标识。
    var ctrlFlag: CGEventFlags { .maskControl }
    var altFlag: CGEventFlags { config.layout == .windows ? .maskAlternate : .maskCommand }
    var winFlag: CGEventFlags { config.layout == .windows ? .maskCommand : .maskAlternate }

    func modifiers(of flags: CGEventFlags) -> WinModifiers {
        var m: WinModifiers = []
        if flags.contains(ctrlFlag) { m.insert(.ctrl) }
        if flags.contains(altFlag) { m.insert(.alt) }
        if flags.contains(winFlag) { m.insert(.win) }
        if flags.contains(.maskShift) { m.insert(.shift) }
        return m
    }

    func action(keyCode: CGKeyCode, flags: CGEventFlags, context: KeyContext) -> KeyAction {
        guard context.appKind != .excluded else { return .pass }
        let mods = modifiers(of: flags)
        let shortcut = WinShortcut(keyCode: keyCode, modifiers: mods)
        if context.captureEnabled,
           config.captureShortcut == shortcut || config.captureTextShortcut == shortcut,
           shortcut.canStartCapture(layout: config.layout) {
            return .command(.capture(config.captureShortcut == shortcut ? .image : .text))
        }
        if context.captureEnabled && context.scrollCaptureEnabled,
           let scroll = context.scrollCaptureShortcut,
           scroll == shortcut, shortcut.canStartCapture(layout: config.layout) {
            return .command(.capture(.scroll))
        }
        if context.captureEnabled,
           let picker = context.colorPickerShortcut,
           picker == shortcut, shortcut.canStartCapture(layout: config.layout) {
            return .command(.capture(.colorPicker))
        }
        if context.recordingEnabled,
           let recording = context.recordingShortcut,
           recording == shortcut, shortcut.canBeGlobalHotkey(layout: config.layout) {
            return .command(.startRecording)
        }
        if context.voiceInputEnabled,
           context.voiceInputTriggerMode == .toggleShortcut,
           let voiceToggle = context.voiceInputToggleShortcut,
           voiceToggle == shortcut, voiceToggle.canBeGlobalHotkey(layout: config.layout) {
            return .command(.voiceInputToggle)
        }
        if context.clipboardEnabled {
            if let open = context.clipboardOpenShortcut {
                if open == shortcut, open.canBeGlobalHotkey(layout: config.layout) {
                    return .command(.clipboardHistory)
                }
            } else if keyCode == KeyCode.v, flags.intersection(.modifierKeys) == .maskAlternate {
                return .command(.clipboardHistory)
            }
        }
        if !context.searchPanelActive, let plain = context.clipboardPastePlainShortcut,
           plain == shortcut, plain.canBeGlobalHotkey(layout: config.layout) {
            return .command(.pastePlainText)
        }
        if let openSettings = context.openSettingsShortcut,
           openSettings == shortcut, openSettings.canBeGlobalHotkey(layout: config.layout) {
            return .command(.openSettings)
        }
        if context.cleanerEnabled, let openCleaner = context.openCleanerShortcut,
           openCleaner == shortcut, openCleaner.canBeGlobalHotkey(layout: config.layout) {
            return .command(.openCleaner)
        }
        if context.archiveEnabled, let openArchive = context.openArchiveShortcut,
           openArchive == shortcut, openArchive.canBeGlobalHotkey(layout: config.layout) {
            return .command(.openArchive)
        }
        if context.aiCenterEnabled, let openAI = context.openAIWorkbenchShortcut,
           openAI == shortcut, openAI.canBeGlobalHotkey(layout: config.layout) {
            return .command(.openAIWorkbench)
        }
        if context.downloadsEnabled, let openDL = context.openDownloadWorkbenchShortcut,
           openDL == shortcut, openDL.canBeGlobalHotkey(layout: config.layout) {
            return .command(.openDownloadWorkbench)
        }
        if let micMute = context.toggleMicMuteShortcut,
           micMute == shortcut, micMute.canBeGlobalHotkey(layout: config.layout) {
            return .command(.toggleMicrophoneMute)
        }
        if context.presentationModeEnabled, let presentation = context.togglePresentationModeShortcut,
           presentation == shortcut, presentation.canBeGlobalHotkey(layout: config.layout) {
            return .command(.togglePresentationMode)
        }
        if context.captureEnabled && context.screenPinsEnabled, let togglePins = context.togglePinsShortcut,
           togglePins == shortcut, togglePins.canBeGlobalHotkey(layout: config.layout) {
            return .command(.toggleAllPins)
        }
        if context.translationEnabled {
            if let openTrans = context.translationOpenShortcut,
               openTrans == shortcut, openTrans.canBeGlobalHotkey(layout: config.layout) {
                return .command(.openTranslation)
            }
            if let selTrans = context.translationSelectionShortcut,
               selTrans == shortcut, selTrans.canBeGlobalHotkey(layout: config.layout) {
                return .command(.translateSelection)
            }
            if context.captureEnabled, let capTrans = context.translationCaptureShortcut,
               capTrans == shortcut, capTrans.canBeGlobalHotkey(layout: config.layout) {
                return .command(.capture(.translate))
            }
        }
        return .pass
    }
}

/// 按 Windows 习惯记下的一组快捷键。不记 ⌘、⌥：同一个 Win 键在 Windows 键盘和 Mac 键盘上发出的不一样，
/// 按的时候再按现在这把键盘换成实际的键。
struct WinShortcut: Codable, Equatable {
    var keyCode: CGKeyCode
    var modifiers: Int

    init(keyCode: CGKeyCode, modifiers: WinModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.rawValue
    }

    var winModifiers: WinModifiers { WinModifiers(rawValue: modifiers) }

    /// 例如 “Ctrl+Shift+T”
    var title: String {
        let mods = winModifiers
        var parts: [String] = []
        if mods.contains(.ctrl) { parts.append("Ctrl") }
        if mods.contains(.win) { parts.append("Win") }
        if mods.contains(.alt) { parts.append("Alt") }
        if mods.contains(.shift) { parts.append("Shift") }
        parts.append(Self.keyName(keyCode))
        return parts.joined(separator: "+")
    }

    /// 按键的名字，以美式键盘为准
    static func keyName(_ code: CGKeyCode) -> String {
        if let name = names[code] { return name }
        return L("键 %ld", Int(code))
    }

    /// 按现在这把键盘的布局，把 Windows 习惯的修饰键换成实际要发出的修饰键
    static func flags(for modifiers: WinModifiers, layout: KeyboardLayoutKind) -> CGEventFlags {
        var config = KeyboardConfig()
        config.layout = layout
        let mapper = KeyMapper(config: config)
        var flags: CGEventFlags = []
        if modifiers.contains(.ctrl) { flags.insert(mapper.ctrlFlag) }
        if modifiers.contains(.alt) { flags.insert(mapper.altFlag) }
        if modifiers.contains(.win) { flags.insert(mapper.winFlag) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        return flags
    }

    /// 录快捷键时：实际按下的修饰键按现在这把键盘的布局记成 Windows 习惯的修饰键
    static func modifiers(of flags: CGEventFlags, layout: KeyboardLayoutKind) -> WinModifiers {
        var config = KeyboardConfig()
        config.layout = layout
        return KeyMapper(config: config).modifiers(of: flags)
    }

    private static let names: [CGKeyCode: String] = {
        var map: [CGKeyCode: String] = [
            KeyCode.returnKey: "Enter", KeyCode.keypadEnter: "Enter", KeyCode.tab: "Tab", KeyCode.space: "Space",
            KeyCode.backspace: "Backspace", KeyCode.forwardDelete: "Delete", KeyCode.escape: "Esc",
            KeyCode.home: "Home", KeyCode.end: "End", KeyCode.pageUp: "PageUp", KeyCode.pageDown: "PageDown",
            KeyCode.leftArrow: "←", KeyCode.rightArrow: "→", KeyCode.upArrow: "↑", KeyCode.downArrow: "↓",
            KeyCode.minus: "-", KeyCode.equal: "=", KeyCode.leftBracket: "[", KeyCode.rightBracket: "]",
            KeyCode.backslash: "\\", KeyCode.semicolon: ";", KeyCode.quote: "'", KeyCode.comma: ",",
            KeyCode.period: ".", KeyCode.slash: "/", KeyCode.grave: "`",
        ]
        let letters: [(CGKeyCode, String)] = [
            (KeyCode.a, "A"), (KeyCode.b, "B"), (KeyCode.c, "C"), (KeyCode.d, "D"), (KeyCode.e, "E"), (KeyCode.f, "F"),
            (KeyCode.g, "G"), (KeyCode.h, "H"), (KeyCode.i, "I"), (KeyCode.j, "J"), (KeyCode.k, "K"), (KeyCode.l, "L"),
            (KeyCode.m, "M"), (KeyCode.n, "N"), (KeyCode.o, "O"), (KeyCode.p, "P"), (KeyCode.q, "Q"), (KeyCode.r, "R"),
            (KeyCode.s, "S"), (KeyCode.t, "T"), (KeyCode.u, "U"), (KeyCode.v, "V"), (KeyCode.w, "W"), (KeyCode.x, "X"),
            (KeyCode.y, "Y"), (KeyCode.z, "Z"),
            (KeyCode.zero, "0"), (KeyCode.one, "1"), (KeyCode.two, "2"), (KeyCode.three, "3"), (KeyCode.four, "4"),
            (KeyCode.five, "5"), (KeyCode.six, "6"), (KeyCode.seven, "7"), (KeyCode.eight, "8"), (KeyCode.nine, "9"),
            (KeyCode.f1, "F1"), (KeyCode.f2, "F2"), (KeyCode.f3, "F3"), (KeyCode.f4, "F4"), (KeyCode.f5, "F5"),
            (KeyCode.f6, "F6"), (KeyCode.f7, "F7"), (KeyCode.f8, "F8"), (KeyCode.f9, "F9"), (KeyCode.f10, "F10"),
            (KeyCode.f11, "F11"), (KeyCode.f12, "F12"),
        ]
        for (code, name) in letters { map[code] = name }
        return map
    }()
}

extension WinShortcut {
    /// 全局剪贴板/纯文本粘贴热键：必须包含修饰键或是功能键，避免误占普通打字按键。
    func canBeGlobalHotkey(layout: KeyboardLayoutKind) -> Bool {
        let flags = Self.flags(for: winModifiers, layout: layout)
        let functions = [KeyCode.f1, KeyCode.f2, KeyCode.f3, KeyCode.f4, KeyCode.f5, KeyCode.f6,
                         KeyCode.f7, KeyCode.f8, KeyCode.f9, KeyCode.f10, KeyCode.f11, KeyCode.f12]
        if flags.subtracting(.maskShift).isEmpty { return functions.contains(keyCode) }
        return true
    }

    /// 截图是全局热键，不能占用普通打字、聊天应用的截图键或系统截图键。
    func canStartCapture(layout: KeyboardLayoutKind) -> Bool {
        let flags = Self.flags(for: winModifiers, layout: layout)
        let functions = [KeyCode.f1, KeyCode.f2, KeyCode.f3, KeyCode.f4, KeyCode.f5, KeyCode.f6,
                         KeyCode.f7, KeyCode.f8, KeyCode.f9, KeyCode.f10, KeyCode.f11, KeyCode.f12]
        if flags.subtracting(.maskShift).isEmpty { return functions.contains(keyCode) }
        if keyCode == KeyCode.a, flags == .maskAlternate || flags == [.maskControl, .maskAlternate]
            || flags == [.maskControl, .maskCommand] { return false }
        let screenKeys = [KeyCode.three, KeyCode.four, KeyCode.five, KeyCode.six]
        return !(screenKeys.contains(keyCode) && flags.subtracting(.maskControl) == [.maskCommand, .maskShift])
    }
}
