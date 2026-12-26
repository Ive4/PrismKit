// SPDX-License-Identifier: MIT

import CoreGraphics
import Testing
@testable import PrismKit

private let cmd = CGEventFlags.maskCommand
private let opt = CGEventFlags.maskAlternate
private let ctrl = CGEventFlags.maskControl
private let shift = CGEventFlags.maskShift

private func mapper(_ layout: KeyboardLayoutKind = .windows, _ edit: (inout KeyboardConfig) -> Void = { _ in }) -> KeyMapper {
    var config = KeyboardConfig()
    config.layout = layout
    edit(&config)
    return KeyMapper(config: config)
}

private func context(
    _ kind: AppKind = .normal,
    clipboard: Bool = true,
    openShortcut: WinShortcut? = nil,
    plainShortcut: WinShortcut? = nil,
    searchPanelActive: Bool = false,
    openSettingsShortcut: WinShortcut? = nil
) -> KeyContext {
    KeyContext(
        appKind: kind,
        clipboardEnabled: clipboard,
        clipboardOpenShortcut: openShortcut,
        clipboardPastePlainShortcut: plainShortcut,
        openSettingsShortcut: openSettingsShortcut,
        searchPanelActive: searchPanelActive
    )
}

@Suite("全局快捷键与原生按键透传")
struct KeyMapperTests {
    @Test(arguments: KeyboardLayoutKind.allCases)
    func windowsKeyRemappingIsRemovedAndNativeKeysPassThrough(layout: KeyboardLayoutKind) {
        let m = mapper(layout)
        for key in [KeyCode.a, KeyCode.c, KeyCode.v, KeyCode.x, KeyCode.z, KeyCode.y, KeyCode.s, KeyCode.f] {
            #expect(m.action(keyCode: key, flags: ctrl, context: context()) == .pass)
        }
        #expect(m.action(keyCode: KeyCode.home, flags: [], context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.end, flags: shift, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.leftArrow, flags: ctrl, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.tab, flags: opt, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.f4, flags: opt, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.e, flags: cmd, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.d, flags: cmd, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.l, flags: cmd, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.s, flags: cmd, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.space, flags: cmd, context: context()) == .pass)

        let finder = context(.finder)
        for key in [KeyCode.f2, KeyCode.returnKey, KeyCode.backspace, KeyCode.forwardDelete] {
            #expect(m.action(keyCode: key, flags: [], context: finder) == .pass)
        }
    }

    @Test(arguments: KeyboardLayoutKind.allCases)
    func clipboardHistoryUsesOptionVWithoutHijackingCommandV(layout: KeyboardLayoutKind) {
        let m = mapper(layout)
        #expect(m.action(keyCode: KeyCode.v, flags: opt, context: context()) == .command(.clipboardHistory))
        #expect(m.action(keyCode: KeyCode.v, flags: cmd, context: context()) == .pass)
        #expect(m.action(keyCode: KeyCode.v, flags: opt, context: context(clipboard: false)) == .pass)
    }

    @Test func captureShortcutsWorkAndRespectExclusions() {
        let m = mapper {
            $0.captureShortcut = WinShortcut(keyCode: KeyCode.f6, modifiers: [])
            $0.captureTextShortcut = WinShortcut(keyCode: KeyCode.f6, modifiers: .shift)
        }
        #expect(m.action(keyCode: KeyCode.f6, flags: [], context: context()) == .command(.capture(.image)))
        #expect(m.action(keyCode: KeyCode.f6, flags: shift, context: context()) == .command(.capture(.text)))

        let excluded = context(.excluded)
        #expect(m.action(keyCode: KeyCode.f6, flags: [], context: excluded) == .pass)
        #expect(m.action(keyCode: KeyCode.v, flags: opt, context: excluded) == .pass)
        #expect(m.action(keyCode: KeyCode.leftArrow, flags: cmd, context: excluded) == .pass)
    }

    @Test func shortcutTitlesUseWindowsNames() {
        #expect(WinShortcut(keyCode: KeyCode.t, modifiers: [.ctrl, .shift]).title == "Ctrl+Shift+T")
        #expect(WinShortcut(keyCode: KeyCode.tab, modifiers: .alt).title == "Alt+Tab")
        #expect(WinShortcut(keyCode: KeyCode.d, modifiers: .win).title == "Win+D")
        #expect(WinShortcut(keyCode: KeyCode.f5, modifiers: []).title == "F5")
    }

    @Test func winAndAltFollowTheKeyboardLayout() {
        #expect(WinShortcut.flags(for: [.win, .ctrl], layout: .windows) == [.maskCommand, .maskControl])
        #expect(WinShortcut.flags(for: .win, layout: .mac) == .maskAlternate)
        #expect(WinShortcut.flags(for: .alt, layout: .mac) == .maskCommand)
        #expect(WinShortcut.modifiers(of: [.maskCommand, .maskShift], layout: .windows) == [.win, .shift])
        #expect(WinShortcut.modifiers(of: .maskCommand, layout: .mac) == .alt)
    }

    @Test(arguments: KeyboardLayoutKind.allCases)
    func openSettingsShortcutWorksAndRespectsExclusions(layout: KeyboardLayoutKind) {
        let m = mapper(layout)
        let shortcut = WinShortcut(keyCode: KeyCode.comma, modifiers: [.ctrl, .alt])
        let flags: CGEventFlags = layout == .windows ? [ctrl, opt] : [ctrl, cmd]
        #expect(m.action(keyCode: KeyCode.comma, flags: flags, context: context(openSettingsShortcut: shortcut)) == .command(.openSettings))
        #expect(m.action(keyCode: KeyCode.comma, flags: flags, context: context(.excluded, openSettingsShortcut: shortcut)) == .pass)

        let bareKey = WinShortcut(keyCode: KeyCode.comma, modifiers: [])
        #expect(m.action(keyCode: KeyCode.comma, flags: [], context: context(openSettingsShortcut: bareKey)) == .pass)

        let fnKey = WinShortcut(keyCode: KeyCode.f8, modifiers: [])
        #expect(m.action(keyCode: KeyCode.f8, flags: [], context: context(openSettingsShortcut: fnKey)) == .command(.openSettings))
    }

    @Test func keyboardHotSnapshotAndShortcutGuards() {
        var config = AppConfig()
        let openShortcut = WinShortcut(keyCode: KeyCode.v, modifiers: [.ctrl, .alt])
        let captureShortcut = WinShortcut(keyCode: KeyCode.f6, modifiers: [])
        config.keyboard.captureShortcut = captureShortcut
        config.clipboard.openShortcut = openShortcut
        config.clipboard.excludedApps = ["com.example.secret", "com.example.secret"]
        config.enhancements.quitGuardEnabled = true
        config.enhancements.quitGuardMode = .hold
        config.enhancements.quitGuardExcludedApps = ["com.example.allow"]

        let hot = KeyboardHotSnapshot(config)
        #expect(hot.keyboard.captureShortcut == captureShortcut)
        #expect(hot.clipboardOpenShortcut == openShortcut)
        #expect(hot.clipboardExcludedApps == Set(["com.example.secret"]))
        #expect(hot.quitGuardConfig == QuitGuard.Config(config.enhancements))

        #expect(WinShortcut(keyCode: KeyCode.f1, modifiers: []).canBeGlobalHotkey(layout: .windows))
        #expect(!WinShortcut(keyCode: KeyCode.a, modifiers: []).canBeGlobalHotkey(layout: .windows))
        #expect(WinShortcut(keyCode: KeyCode.f12, modifiers: []).canStartCapture(layout: .windows))
        #expect(!WinShortcut(keyCode: KeyCode.four, modifiers: [.win, .shift]).canStartCapture(layout: .windows))
    }
}

@Suite("应用目录识别")
struct SpecialAppTests {
    @Test func remoteDesktopGetsEverything() {
        let m = mapper()
        let remote = context(.excluded)
        #expect(m.action(keyCode: KeyCode.c, flags: ctrl, context: remote) == .pass)
        #expect(m.action(keyCode: KeyCode.tab, flags: opt, context: remote) == .pass)
        #expect(m.action(keyCode: KeyCode.v, flags: opt, context: remote) == .pass)
        #expect(m.action(keyCode: KeyCode.e, flags: cmd, context: remote) == .pass)
    }

    @Test func appCatalog() {
        func kind(_ id: String?, _ name: String? = nil, excluded: [String] = []) -> AppKind {
            AppCatalog.kind(of: AppIdentity(bundleID: id, name: name), userExcluded: excluded)
        }
        #expect(kind("com.apple.finder") == .finder)
        #expect(kind("com.apple.Terminal") == .terminal)
        #expect(kind("com.googlecode.iterm2") == .terminal)
        #expect(kind("com.mitchellh.ghostty") == .terminal)
        #expect(kind("fun.tw93.kaku") == .terminal)
        #expect(kind("com.apple.Terminal", excluded: ["com.apple.Terminal"]) == .excluded)
        #expect(kind("com.youqu.todesk.mac") == .excluded)
        #expect(kind("com.netease.uuremote") == .excluded)
        #expect(kind("com.oray.sunlogin.macclient") == .excluded)
        #expect(kind("com.parallels.winapp.abc123.notepad") == .excluded)
        #expect(kind("com.unknown.remote", "向日葵远程控制") == .excluded)
        #expect(kind("com.example.app", "Windows App") == .excluded)
        #expect(kind("com.example.app", "Windows App Helper") == .normal)
        #expect(kind("com.example.app", excluded: ["com.example.app"]) == .excluded)
        #expect(kind("com.apple.TextEdit") == .normal)
        #expect(kind(nil) == .normal)
    }
}
