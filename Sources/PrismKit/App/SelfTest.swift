// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices

/// 真机自测：模拟真实的按键与点击，让它们经过本程序的事件拦截后检查最终效果
/// （测试窗口收到的按键、剪贴板内容、Finder 里的文件）。
///
/// 用 scripts/selftest.sh 运行。会弹出测试窗口、打开 Finder 窗口和聚焦搜索，并切换一次程序；
/// 运行期间不要操作键盘鼠标。不测 Win+L（会锁屏）。
@MainActor
final class SelfTest {
    nonisolated static var isRequested: Bool {
        CommandLine.arguments.contains("--self-test") || onlySearch || onlySystemSearch || onlyFileDialog || onlyKeyboard || onlyTerminal || onlyComposition
    }
    /// 只测文件搜索：scripts/selftest.sh search
    nonisolated static var onlySearch: Bool { CommandLine.arguments.contains("--self-test-search") }
    nonisolated static var onlySystemSearch: Bool { CommandLine.arguments.contains("--self-test-system-search") }

    nonisolated static var onlyFileDialog: Bool { CommandLine.arguments.contains("--self-test-file-dialog") }

    nonisolated static var onlyKeyboard: Bool { CommandLine.arguments.contains("--self-test-keyboard") }

    nonisolated static var onlyTerminal: Bool { CommandLine.arguments.contains("--self-test-terminal") }
    nonisolated static var onlyComposition: Bool { CommandLine.arguments.contains("--self-test-composition") }

    private enum Mod { case ctrl, command, alt, win, shift }

    private let config: AppConfig
    private let clipboard: ClipboardController
    /// 打开设置窗口，可以指定换到哪一页
    private let openSettings: (SettingsTab?) -> Void
    private let fileSearch: FileSearchController?
    private let mapper: KeyMapper
    private let source = CGEventSource(stateID: .hidSystemState)
    private let ownBundleID = Bundle.main.bundleIdentifier

    private var window: NSWindow!
    private var textView: NSTextView!
    private var monitor: Any?
    private var keyLog: [(code: UInt16, mods: NSEvent.ModifierFlags)] = []
    private var passed = 0
    private var failed = 0

    /// - Parameter layout: 事件拦截对当前键盘使用的布局，模拟按键要按同样的布局发出修饰键。
    init(config: AppConfig, layout: KeyboardLayoutKind, clipboard: ClipboardController,
         fileSearch: FileSearchController? = nil, openSettings: @escaping (SettingsTab?) -> Void) {
        var config = config
        config.keyboard.layout = layout
        self.config = config
        self.clipboard = clipboard
        self.fileSearch = fileSearch
        self.openSettings = openSettings
        mapper = KeyMapper(config: config.keyboard)
    }

    // MARK: - 流程

    func run() async {
        if Self.onlyComposition {
            await compositionTest()
            return finish()
        }
        if Self.onlyTerminal {
            await terminalPasteTest()
            return finish()
        }
        say("PrismKit 自测开始。键盘类型：\(config.keyboard.layout == .windows ? "Windows 键盘" : "Mac 键盘")")
        guard Permissions.accessibility else {
            fail("权限", "没有辅助功能权限")
            return finish()
        }
        if Self.onlyFileDialog {
            await fileDialogTest()
            return finish()
        }
        if Self.onlySystemSearch {
            await systemSearchTest()
            return finish()
        }
        if Self.onlySearch {
            let savedClipboard = NSPasteboard.general.string(forType: .string)
            await fileSearchTest()
            if let savedClipboard {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(savedClipboard, forType: .string)
            }
            try? FileManager.default.removeItem(at: clipboard.store.directory)
            return finish()
        }
        if Self.onlyKeyboard {
            // 保留所有剪贴板格式，包括图片和文件；键盘自测结束后原样恢复。
            let pasteboard = NSPasteboard.general
            let saved = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
            setUpWindow()
            if await ensureFocus() { await textTests() }
            else { fail("测试窗口", "无法聚焦，未发送测试按键") }
            if let monitor { NSEvent.removeMonitor(monitor) }
            window.orderOut(nil)
            pasteboard.clearContents()
            let items = saved.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
            try? FileManager.default.removeItem(at: clipboard.store.directory)
            return finish()
        }
        let savedClipboard = NSPasteboard.general.string(forType: .string)
        setUpWindow()
        if await ensureFocus() {
            await textTests()
            await clipboardPanelTest()
            await fileSearchTest()
            _ = await ensureFocus()
            await settingsWindowTest()
        } else {
            fail("测试窗口", "无法把测试窗口切到前台，没有继续，以免按键打到别的程序里")
        }

        if let monitor { NSEvent.removeMonitor(monitor) }
        window.orderOut(nil)
        if let savedClipboard {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(savedClipboard, forType: .string)
        }
        try? FileManager.default.removeItem(at: clipboard.store.directory)
        finish()
    }

    /// 使用当前架构的正式搜索面板走组字、刷新、上屏流程，可在 Rosetta 下复核 Intel 分支。
    private func compositionTest() async {
        say("— 搜索面板中文组字（\(UpdateFeed.runtimeArch)）")
        guard let fileSearch else { return fail("中文组字", "未初始化文件搜索") }
        defer {
            fileSearch.hide()
            clipboard.hide()
            try? FileManager.default.removeItem(at: clipboard.store.directory)
        }
        for history in [false, true] {
            let name = history ? "剪贴板搜索" : "文件搜索"
            if history { clipboard.show() } else { fileSearch.show() }
            guard await waitUntil(timeout: 4, {
                NSApp.keyWindow?.firstResponder is NSTextView
                    && (history ? self.clipboard.isVisible : fileSearch.isVisible)
            }), let panel = NSApp.keyWindow, let editor = panel.firstResponder as? NSTextView else {
                fail(name, "未取得搜索输入框")
                continue
            }
            let insertion = NSRange(location: NSNotFound, length: 0)
            editor.insertText("a", replacementRange: insertion)
            editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: insertion)
            let frame = panel.frame
            panel.setContentSize(NSSize(width: frame.width - 1, height: frame.height))
            if history {
                clipboard.store.add(ClipboardCapture(kind: .text, text: "a sample", fingerprint: UUID().uuidString), maxItems: 20)
            }
            await pause(200)
            let query = history ? clipboard.query : fileSearch.currentQuery
            check("\(name)：刷新期间保留组字和焦点", panel.firstResponder === editor
                  && editor.hasMarkedText() && editor.string == "azhong" && query == "a")
            editor.insertText("中", replacementRange: editor.markedRange())
            await pause(100)
            let committed = history ? clipboard.query : fileSearch.currentQuery
            check("\(name)：确认汉字后按已上屏内容搜索", !editor.hasMarkedText() && committed == "a中")
            panel.setFrame(frame, display: false)
            if history { clipboard.hide() } else { fileSearch.hide() }
        }
    }

    /// 在真实 Terminal 中读取原始 PTY 字节，不把待测文字当作命令执行。
    private func terminalPasteTest() async {
        say("— 终端粘贴原始字节")
        guard Permissions.accessibility else { return fail("终端粘贴", "缺少辅助功能权限") }
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("prismkit-terminal-\(UUID().uuidString)")
        let bytes = directory.appendingPathComponent("bytes")
        let ready = directory.appendingPathComponent("ready")
        let stop = directory.appendingPathComponent("stop")
        defer {
            try? Data().write(to: stop)
            pasteboard.clearContents()
            let items = saved.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
            try? FileManager.default.removeItem(at: clipboard.store.directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let reader = #"""
            import os, pathlib, select, sys, termios, tty
            root = pathlib.Path(sys.argv[1])
            old = termios.tcgetattr(0)
            try:
                tty.setraw(0)
                os.write(1, b'\x1b[?2004hPrismKit paste test: text is recorded, never executed.\r\n')
                with open(root / 'bytes', 'wb', buffering=0) as output:
                    (root / 'ready').touch()
                    while not (root / 'stop').exists():
                        if select.select([0], [], [], 0.05)[0]:
                            data = os.read(0, 65536)
                            if not data: break
                            output.write(data)
            finally:
                os.write(1, b'\x1b[?2004l\r\nPrismKit paste test complete.\r\n')
                termios.tcsetattr(0, termios.TCSANOW, old)
            """#
            try reader.write(to: directory.appendingPathComponent("reader.py"), atomically: true, encoding: .utf8)
            let command = directory.appendingPathComponent("Paste test.command")
            try "#!/bin/sh\nexec /usr/bin/python3 '\(directory.path)/reader.py' '\(directory.path)'\n"
                .write(to: command, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
            guard NSWorkspace.shared.open(command), await waitUntil(timeout: 8, {
                FileManager.default.fileExists(atPath: ready.path)
                    && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Terminal"
            }) else { return fail("终端测试窗口", "未进入原始字节读取器") }

            let terminalWindow = Self.focusedWindow()
            let samples = ["ls -l", "第一行中文\nPY\n", "printf '%s' \"a~b\"\n"]
            let option: Mod = mapper.altFlag == .maskAlternate ? .alt : .win
            for payload in (0..<3).flatMap({ _ in samples }) {
                for mode in 0..<4 {
                    let before = (try? Data(contentsOf: bytes).count) ?? 0
                    pasteboard.clearContents()
                    pasteboard.setString(payload, forType: .string)
                    switch mode {
                    case 0:
                        Synthetic.tap(KeyStroke(KeyCode.v, .maskCommand))
                    case 1:
                        await press(KeyCode.v, [.ctrl, .shift])
                    default:
                        clipboard.store.add(ClipboardCapture(kind: .text, text: payload,
                                            fingerprint: UUID().uuidString, sourceApp: "com.apple.Terminal"), maxItems: 200)
                        clipboard.show()
                        guard await waitUntil(timeout: 3, {
                            self.clipboard.visibleResults.first?.text == payload
                                && NSApp.keyWindow?.isKeyWindow == true
                                && NSApp.keyWindow?.firstResponder is NSTextView
                        }) else {
                            fail("历史面板就绪", "未取得文字输入焦点或待粘贴结果尚未显示")
                            continue
                        }
                        await pause(80)
                        if mode == 3 {
                            await press(KeyCode.one, [option])
                        } else {
                            await press(KeyCode.returnKey)
                        }
                    }
                    let expected = Data(("\u{1b}[200~" + payload.replacingOccurrences(of: "\n", with: "\r") + "\u{1b}[201~").utf8)
                    _ = await waitUntil(timeout: 3) { ((try? Data(contentsOf: bytes).count) ?? 0) >= before + expected.count }
                    await pause(100)
                    let received = (try? Data(contentsOf: bytes).dropFirst(before)) ?? Data().dropFirst(0)
                    let name = ["原生粘贴", "Ctrl+Shift+V", "历史回车粘贴", "历史数字键粘贴"][mode]
                    check("\(name)：\(payload.debugDescription)", Data(received) == expected,
                          "收到 \(String(decoding: received, as: UTF8.self).debugDescription)；历史面板仍显示：\(clipboard.isVisible)；前台：\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "无")")
                }
            }
            try Data().write(to: stop)
            await pause(200)
            // 只关闭本轮创建的窗口。终端若已自动关窗，不能再对用户原有窗口发送 ⌘W。
            if let close: AXUIElement = terminalWindow?.value(kAXCloseButtonAttribute) {
                AXUIElementPerformAction(close, kAXPressAction as CFString)
            }
            try? FileManager.default.removeItem(at: directory)
        } catch {
            fail("终端测试", error.localizedDescription)
        }
    }

    private func fileDialogTest() async {
        guard let fileSearch, let arg = CommandLine.arguments.firstIndex(of: "--self-test-file-dialog"),
              CommandLine.arguments.indices.contains(arg + 2),
              let front = NSRunningApplication.runningApplications(withBundleIdentifier: "io.lingcore.qa.dialogfixture").first else {
            return fail("对话框测试", "请运行 scripts/selftest-file-dialog.sh")
        }
        let query = URL(fileURLWithPath: CommandLine.arguments[arg + 1]).standardizedFileURL.path
        front.activate()
        guard await waitUntil(timeout: 3, { front.isActive && FileDialogTarget.focused() != nil }) else {
            return fail("对话框测试", "未找到测试应用的原生文件面板")
        }
        let pasteboardCount = NSPasteboard.general.changeCount
        if CommandLine.arguments.contains("--isolated-summon") {
            fileSearch.summon()
        } else {
            await tapControl()
            await tapControl()
        }
        defer { fileSearch.hide() }
        guard await waitUntil(timeout: 3, { fileSearch.isKey && NSApp.keyWindow?.firstResponder is NSTextView }),
              let field = NSApp.keyWindow?.firstResponder as? NSTextView else { return fail("输入", "未找到搜索输入框") }
        if CommandLine.arguments.contains("--from-finder") {
            check("无需输入关键词", field.string.isEmpty && fileSearch.currentQuery.isEmpty)
        } else {
            field.insertText(query, replacementRange: field.selectedRange())
            guard await waitUntil(timeout: 5, { fileSearch.visibleResults.first?.path == query }) else {
                return fail("结果", "测试输入是否到达：\(fileSearch.currentQuery == query)，匹配项：\(fileSearch.visibleResults.count)")
            }
        }
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        if CommandLine.arguments.contains("--from-finder") {
            _ = await waitUntil(timeout: 3) { !fileSearch.isVisible || fileSearch.finderAccessDenied }
            if fileSearch.finderAccessDenied {
                // 真机自测尊重现有自动化授权。确认仍在原位置并可继续输入后，走普通搜索回退。
                let acceptsInput = fileSearch.isKey && fileSearch.currentQuery.isEmpty && front.isActive
                check("访达未授权时保留原面板供搜索", acceptsInput)
                guard acceptsInput else { return }
                field.insertText(query, replacementRange: field.selectedRange())
                guard await waitUntil(timeout: 5, { fileSearch.visibleResults.first?.path == query }) else {
                    return fail("未授权时搜索目录", "找不到测试目录")
                }
                field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
        }
        let arrived = CommandLine.arguments[arg + 2]
        let returned = await waitUntil(timeout: 6) {
            FileManager.default.fileExists(atPath: arrived) && !fileSearch.isVisible && front.isActive && FileDialogTarget.focused() != nil
        }
        check("选中结果后返回原生文件面板", returned)
        check("保留剪贴板", NSPasteboard.general.changeCount == pasteboardCount)
        if returned, let target = FileDialogTarget.focused() {
            front.hide()
            defer { front.unhide() }
            guard await waitUntil(timeout: 2, { !front.isActive }) else { return fail("切换窗口", "测试面板仍在前台") }
            check("切走后停止对原面板的操作", await target.navigate(to: URL(fileURLWithPath: query)) == .interrupted)
        }
    }

    private func finish() {
        say("自测结束：通过 \(passed) 项，失败 \(failed) 项")
    }

    // MARK: - K1、K2：文字编辑

    private func textTests() async {
        say("— 键盘：文字编辑（K1、K2）")
        let text = "hello world foo\nsecond line here"

        await setText(text, caret: 3)
        await press(KeyCode.a, [.ctrl])
        expectKey("Ctrl+A → ⌘A", KeyCode.a, .command)
        check("Ctrl+A 全选", textView.selectedRange() == NSRange(location: 0, length: (text as NSString).length))

        NSPasteboard.general.clearContents()
        await press(KeyCode.c, [.ctrl])
        expectKey("Ctrl+C → ⌘C", KeyCode.c, .command)
        check("Ctrl+C 复制", NSPasteboard.general.string(forType: .string) == text,
              "剪贴板：\(NSPasteboard.general.string(forType: .string) ?? "空")")

        await setText("", caret: 0)
        await press(KeyCode.v, [.ctrl])
        expectKey("Ctrl+V → ⌘V", KeyCode.v, .command)
        check("Ctrl+V 粘贴", textView.string == text, "内容：\(textView.string.debugDescription)")
        await press(KeyCode.a, [.ctrl])
        await press(KeyCode.x, [.ctrl])
        expectKey("Ctrl+X → ⌘X", KeyCode.x, .command)
        check("Ctrl+X 剪切", textView.string.isEmpty && NSPasteboard.general.string(forType: .string) == text)
        await press(KeyCode.v, [.ctrl])
        check("剪切后 Ctrl+V 恢复文字", textView.string == text)

        await setText(text, caret: 7)
        await press(KeyCode.end)
        expectKey("End → ⌘→", KeyCode.rightArrow, .command)
        check("End 到行尾", caret == 15, "光标在 \(caret)")

        await press(KeyCode.home)
        expectKey("Home → ⌘←", KeyCode.leftArrow, .command)
        check("Home 到行首", caret == 0, "光标在 \(caret)")

        await setText(text, caret: 7)
        await press(KeyCode.end, [.shift])
        check("Shift+End 选到行尾", textView.selectedRange() == NSRange(location: 7, length: 8),
              "选区 \(textView.selectedRange())")

        await setText(text, caret: 7)
        await press(KeyCode.end, [.ctrl])
        expectKey("Ctrl+End → ⌘↓", KeyCode.downArrow, .command)
        check("Ctrl+End 到文末", caret == (text as NSString).length, "光标在 \(caret)")
        await press(KeyCode.home, [.ctrl])
        check("Ctrl+Home 到文首", caret == 0, "光标在 \(caret)")

        await setText(text, caret: 0)
        await press(KeyCode.rightArrow, [.ctrl])
        expectKey("Ctrl+→ → ⌥→", KeyCode.rightArrow, .option)
        check("Ctrl+→ 按词移动", caret == 5, "光标在 \(caret)")

        await setText(text, caret: 11)
        await press(KeyCode.backspace, [.ctrl])
        expectKey("Ctrl+Backspace → ⌥⌫", KeyCode.backspace, .option)
        let afterDelete = "hello  foo\nsecond line here"
        check("Ctrl+Backspace 删除一个词", textView.string == afterDelete, "内容：\(textView.string.debugDescription)")

        await press(KeyCode.z, [.ctrl])
        expectKey("Ctrl+Z → ⌘Z", KeyCode.z, .command)
        check("Ctrl+Z 撤销", textView.string == text, "内容：\(textView.string.debugDescription)")

        await press(KeyCode.y, [.ctrl])
        expectKey("Ctrl+Y → ⌘⇧Z", KeyCode.z, [.command, .shift])
        check("Ctrl+Y 重做", textView.string == afterDelete, "内容：\(textView.string.debugDescription)")

        await setText("abc", caret: 3)
        await press(KeyCode.h, [.ctrl])
        expectKey("Ctrl+H 保持原样", KeyCode.h, .control)
    }

    // MARK: - C1、C2：剪贴板历史

    private var clipboardEditor: NSTextView? {
        NSApp.windows.first { $0 is ClipboardPanel && $0.isKeyWindow }?.firstResponder as? NSTextView
    }

    private func clipboardPanelTest() async {
        say("— 剪贴板历史（C1、C2）")
        guard config.clipboard.enabled else { return say("跳过：剪贴板历史已关闭") }
        let store = clipboard.store
        for s in ["剪贴板历史记录", "银行卡号 6222 0000"] {
            store.add(ClipboardCapture(kind: .text, text: s, fingerprint: ClipboardStore.fingerprint([Data(s.utf8)])),
                      maxItems: 50)
        }
        await setText("", caret: 0)
        await press(KeyCode.v, [.win], settle: 600)
        check("Win+V 打开面板", clipboard.isVisible)
        guard clipboard.isVisible else { return }

        // 测试给编辑器已上屏的拼音，避免测试结果依赖运行者当前的输入法。
        guard let editor = clipboardEditor else { return fail("剪贴板搜索框取得焦点", "找不到文本编辑器") }
        editor.insertText("yhk", replacementRange: editor.selectedRange())
        await pause(300)
        let top = clipboard.visibleResults.first?.text ?? "无"
        check("拼音首字母 yhk 搜到“银行卡号”", top.hasPrefix("银行卡号"),
              "第一条：\(top)；当前输入法：\(FrontAppTracker.shared.inputSourceID.get() ?? "未知")")

        await press(KeyCode.returnKey, settle: 300)
        let pasted = await waitUntil(timeout: 2) { self.textView.string.contains("银行卡号") }
        check("Enter 粘贴到原来的窗口", pasted && !clipboard.isVisible, "测试窗口内容：\(textView.string.debugDescription)")

        // 不管键盘处于哪种模式，⌥V 都是 Win+V（键盘刚切换了模式时也能用）。
        _ = await ensureFocus()
        let option: Mod = mapper.altFlag == .maskAlternate ? .alt : .win
        await press(KeyCode.v, [option], settle: 600)
        check("⌥V 也能打开剪贴板历史", clipboard.isVisible)

        // “全部清除”只点一下（不真的清，免得清掉自己的历史）：等着确认；搜索框还在接收按键，一打字就取消
        let count = store.items.count
        postClick(at: clipboard.clearButtonPoint)
        let confirming = await waitUntil(timeout: 1) { self.clipboard.confirmingClear }
        if let editor = clipboardEditor {
            editor.insertText("y", replacementRange: editor.selectedRange())
        }
        check("点一下“全部清除”等着确认，搜索框照样能打字，一打字就取消", confirming && clipboard.query == "y"
                && !clipboard.confirmingClear && store.items.count == count && clipboard.isVisible,
              "等确认：\(confirming)，搜索框里：\(clipboard.query.debugDescription)，还在等确认：\(clipboard.confirmingClear)，"
                + "条数 \(count) → \(store.items.count)，面板开着：\(clipboard.isVisible)")
        if let editor = clipboardEditor {
            editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                                 replacementRange: editor.selectedRange())
            clipboard.close()
            clipboard.show()
            let fresh = await waitUntil(timeout: 2) {
                guard let editor = self.clipboardEditor else { return false }
                return editor.string.isEmpty && !editor.hasMarkedText() && self.clipboard.query.isEmpty
            }
            check("组字时关闭，重新打开后可以从头输入", fresh)
        }
        await press(KeyCode.escape, settle: 300)
        check("然后 Esc 照样关掉面板", !clipboard.isVisible)
        clipboard.hide()
    }

    // MARK: - F1：文件搜索

    /// 连按两下 Ctrl 打开；开着时再连按、按一下 Ctrl 接着 Ctrl+V 都不会关掉；粘贴“桌面/…”这样的路径能搜到；
    /// Ctrl+Enter 在访达中显示。测试文件放在桌面上（个人文件夹里会收录的位置），测完删掉。
    private func fileSearchTest() async {
        say("— 文件搜索（F1）")
        guard let fileSearch, config.fileSearch.enabled else { return say("跳过：文件搜索已关闭") }
        let fm = FileManager.default
        let rootName = "PrismKit自测-\(Int(Date().timeIntervalSince1970))"
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").appendingPathComponent(rootName)
        let file = root.appendingPathComponent("art/gpt/style_reference.png")
        let dotFolder = root.appendingPathComponent(".prismkit-" + UUID().uuidString)
        // 右键菜单测试用：一个同名文件夹（左键点它打开），一个要移到废纸篓的文件；还有一个用结果右边的“删除”删
        let folder = root.appendingPathComponent("art/gpt/style_reference")
        let junk = root.appendingPathComponent("art/gpt/style_reference \(rootName).txt")
        let junk2 = root.appendingPathComponent("art/gpt/style_reference \(rootName) 2.txt")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.createDirectory(at: dotFolder, withIntermediateDirectories: false)
            try Data().write(to: file)
            try Data().write(to: junk)
            try Data().write(to: junk2)
        } catch {
            return fail("文件搜索测试准备", error.localizedDescription)
        }
        var menus = 0
        /// 弹出菜单时（已经取消了）要做的事
        var onMenu: ((NSMenu) -> Void)?
        var menusClosed = 0
        let menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                  object: nil, queue: nil) { note in
            menus += 1
            guard let menu = note.object as? NSMenu else { return }
            guard let handle = onMenu else { return menu.cancelTrackingWithoutAnimation() }
            // 等菜单真的开始跟踪再关、再选里面的项
            DispatchQueue.main.async {
                handle(menu)
                menu.cancelTrackingWithoutAnimation()
            }
        }
        let menuEndObserver = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification,
                                                                     object: nil, queue: nil) { _ in menusClosed += 1 }
        defer {
            NotificationCenter.default.removeObserver(menuObserver)
            NotificationCenter.default.removeObserver(menuEndObserver)
            fileSearch.hide()
            closeFinderWindows { $0 == "gpt" || $0 == "style_reference" }
            try? fm.removeItem(at: root)
            for trashed in [junk, junk2] {
                try? fm.removeItem(at: fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash/\(trashed.lastPathComponent)"))
            }
        }

        await tapControl()
        await tapControl()
        let shown = await waitUntil(timeout: 2) { fileSearch.isVisible }
        check("连按两下 Ctrl 打开搜索框", shown)
        guard shown else { return }
        await pause(400)
        await tapControl()
        await tapControl()
        await pause(400)
        check("开着时再连按两下 Ctrl 不会关掉", fileSearch.isVisible)

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(dotFolder.lastPathComponent, forType: .string)
        await press(KeyCode.v, [.ctrl], settle: 200)
        _ = await waitUntil(timeout: 30) { !fileSearch.isKey || fileSearch.visibleResults.first?.path == dotFolder.path }
        let dotFound = fileSearch.isKey && fileSearch.visibleResults.first?.path == dotFolder.path
            && fileSearch.visibleResults.first?.isDirectory == true
        check("直接输入点号目录名，第一条就是该目录", dotFound)
        guard dotFound else { return }
        await press(KeyCode.a, [.command], settle: 100)

        let query = "桌面/\(rootName)/art/gpt/style_reference.png"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(query, forType: .string)
        // 按一下 Ctrl 马上接着 Ctrl+V：以前会被当成连按两下，把搜索框关掉
        await tapControl()
        await press(KeyCode.v, [.ctrl], settle: 300)
        check("按一下 Ctrl 接着 Ctrl+V 粘贴进去", fileSearch.isVisible && fileSearch.currentQuery == query,
              "显示：\(fileSearch.isVisible)，搜索框里：\(fileSearch.currentQuery.debugDescription)")
        let found = await waitUntil(timeout: 8) { fileSearch.visibleResults.first?.path == file.path }
        check("按“桌面/…”路径搜到文件", found,
              "第一条：\(fileSearch.visibleResults.first?.path ?? "无")，共 \(fileSearch.visibleResults.count) 条")
        guard found else { return }

        let downloads = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path
        let shownName = fm.displayName(atPath: downloads)
        let byShownName = await withCheckedContinuation { done in
            FileIndex.shared.search(shownName) { done.resume(returning: $0) }
        }
        check("按访达里显示的名字（\(shownName)）搜到个人文件夹里的“下载”", byShownName.first?.path == downloads,
              "第一条：\(byShownName.first?.path ?? "无")")

        // 在搜索框里按 Win+V：剪贴板面板叠在上面，搜索框不关；Esc 回到搜索框；选一条填进搜索框
        if config.clipboard.enabled {
            clipboard.store.add(ClipboardCapture(kind: .text, text: query, fingerprint: ClipboardStore.fingerprint([Data(query.utf8)])),
                                maxItems: 50)
            await press(KeyCode.v, [.win], settle: 500)
            check("在搜索框里按 Win+V：剪贴板面板打开，搜索框还在", clipboard.isVisible && fileSearch.isVisible,
                  "剪贴板面板：\(clipboard.isVisible)，搜索框：\(fileSearch.isVisible)")
            await press(KeyCode.escape, settle: 300)
            check("Esc 关掉剪贴板面板，回到搜索框", !clipboard.isVisible && fileSearch.isVisible && fileSearch.isKey,
                  "剪贴板面板：\(clipboard.isVisible)，搜索框：\(fileSearch.isVisible)，在接收按键：\(fileSearch.isKey)")
            await press(KeyCode.a, [.command], settle: 100)
            await press(KeyCode.backspace, settle: 300)
            await press(KeyCode.v, [.win], settle: 500)
            await press(KeyCode.returnKey, settle: 300)
            let filled = await waitUntil(timeout: 4) { fileSearch.visibleResults.first?.path == file.path }
            check("从剪贴板历史选的路径填进搜索框并搜到", filled && !clipboard.isVisible && fileSearch.isKey,
                  "搜索框里：\(fileSearch.currentQuery.debugDescription)，第一条：\(fileSearch.visibleResults.first?.path ?? "无")")

            // 剪贴板面板叠在上面时连按两下 Ctrl：剪贴板面板关掉，回到搜索框
            await press(KeyCode.v, [.win], settle: 500)
            await tapControl()
            await tapControl()
            let back = await waitUntil(timeout: 2) { !self.clipboard.isVisible && fileSearch.isVisible && fileSearch.isKey }
            check("剪贴板面板开着时连按两下 Ctrl：回到搜索框", back,
                  "剪贴板面板：\(clipboard.isVisible)，搜索框：\(fileSearch.isVisible)，在接收按键：\(fileSearch.isKey)")
        }

        // Alt+Enter（Windows 上是“属性”）不往搜索框里插换行
        let before = fileSearch.currentQuery
        await press(KeyCode.returnKey, [.alt], settle: 300)
        check("Alt+Enter 不往搜索框里插换行", fileSearch.currentQuery == before && fileSearch.isVisible,
              "搜索框里：\(fileSearch.currentQuery.debugDescription)")

        menus = 0
        await press(KeyCode.returnKey, [.ctrl], settle: 300)
        let revealed = await waitUntil(timeout: 4) {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppCatalog.finder && self.finderTitle() == "gpt"
        }
        check("Ctrl+Enter 在访达中显示", revealed && !fileSearch.isVisible && menus == 0,
              "访达窗口：\(finderTitle() ?? "无")，搜索框还开着：\(fileSearch.isVisible)，弹出菜单 \(menus) 次")

        // 右键菜单
        let menuQuery = "桌面/\(rootName)/art/gpt/style_reference"
        func search(_ expected: [URL]) async -> Bool {
            await tapControl()
            await tapControl()
            guard await waitUntil(timeout: 2, { fileSearch.isVisible }) else { return false }
            await pause(300)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(menuQuery, forType: .string)
            await press(KeyCode.a, [.command], settle: 100)
            await press(KeyCode.v, [.ctrl], settle: 300)
            return await waitUntil(timeout: 6) {
                Set(fileSearch.visibleResults.map(\.path)).isSuperset(of: expected.map(\.path))
            }
        }
        func row(_ url: URL) -> Int { fileSearch.visibleResults.firstIndex { $0.path == url.path } ?? -1 }
        /// 在这一条上点右键，选菜单里的某一项
        func rightClick(_ url: URL, choose title: String) async -> (titles: [String], selected: Int, visible: Bool, onTop: Bool) {
            var seen: (titles: [String], selected: Int, visible: Bool, onTop: Bool) = ([], -1, false, false)
            let closedBefore = menusClosed
            onMenu = { menu in
                seen = (menu.items.filter { !$0.isSeparatorItem }.map(\.title), fileSearch.selectedIndex, fileSearch.isVisible,
                        self.menuAbove(fileSearch.windowNumber))
                if let index = menu.items.firstIndex(where: { $0.title == title }) {
                    DispatchQueue.main.async { menu.performActionForItem(at: index) }
                }
            }
            defer { onMenu = nil }
            postRightClick(at: fileSearch.rowCenter(row(url)))
            // 菜单关掉了才算完，不然下一次点击会被还开着的菜单接走
            if !(await waitUntil(timeout: 2) { menusClosed > closedBefore }) { seen.titles.append("（菜单没关掉）") }
            await pause(200)
            return seen
        }
        guard await search([folder, file, junk]) else {
            return fail("右键菜单测试准备", "没搜到：\(fileSearch.visibleResults.map(\.name))")
        }
        let junkRow = row(junk), selectedBefore = fileSearch.selectedIndex
        let expected = [L("打开"), L("打开方式"), L("快速查看"), L("在访达中显示"), L("复制"), L("复制路径"), L("移到废纸篓")]
        let trashMenu = await rightClick(junk, choose: L("移到废纸篓"))
        check("在没选中的一条上点右键：弹出菜单，在搜索框上面，先选中这一条，搜索框不关",
              trashMenu.titles == expected && trashMenu.onTop && junkRow != selectedBefore && trashMenu.selected == junkRow && trashMenu.visible,
              "菜单：\(trashMenu.titles)，在上面：\(trashMenu.onTop)，选中第 \(selectedBefore) → \(trashMenu.selected) 条（点的第 \(junkRow) 条），"
                + "搜索框开着：\(trashMenu.visible)")
        let trashed = await waitUntil(timeout: 4) { !fm.fileExists(atPath: junk.path) && row(junk) < 0 }
        check("右键“移到废纸篓”：文件进了废纸篓，从结果里拿掉，搜索框不关", trashed && fileSearch.isVisible,
              "文件还在：\(fm.fileExists(atPath: junk.path))，结果里还有：\(row(junk) >= 0)，搜索框开着：\(fileSearch.isVisible)")

        NSPasteboard.general.clearContents()
        let fileRow = row(file)
        let copyMenu = await rightClick(file, choose: L("复制路径"))
        let copied = await waitUntil(timeout: 2) { NSPasteboard.general.string(forType: .string) == file.path }
        check("右键“复制路径”：完整路径放进剪贴板，搜索框关掉", copied && !fileSearch.isVisible,
              "剪贴板：\(NSPasteboard.general.string(forType: .string)?.debugDescription ?? "空")，搜索框开着：\(fileSearch.isVisible)，"
                + "点的第 \(fileRow) 条，菜单：\(copyMenu.titles)，结果：\(fileSearch.visibleResults.map(\.path))")

        // 结果右边的按钮：鼠标移上去才显示；删除点两下才删，双击不算；复制、定位做完关掉搜索框
        func hoverButton(_ button: FileRowButton, on url: URL) async -> CGPoint? {
            let index = row(url)
            guard index >= 0 else { return nil }
            postMouse(.mouseMoved, at: fileSearch.rowCenter(index))
            guard await waitUntil(timeout: 2, { fileSearch.buttonCenter(button, for: url.path) != nil }) else { return nil }
            return fileSearch.buttonCenter(button, for: url.path)
        }
        if await search([folder, file, junk2]), let delete = await hoverButton(.delete, on: junk2) {
            postClick(at: delete, clickState: 1)
            postClick(at: delete, clickState: 2)
            await pause(400)
            check("双击结果右边的“删除”：只变成“确定删除”，文件还在，搜索框不关",
                  fileSearch.confirmingDelete == junk2.path && fm.fileExists(atPath: junk2.path) && fileSearch.isVisible,
                  "等确认的：\(fileSearch.confirmingDelete ?? "无")，文件还在：\(fm.fileExists(atPath: junk2.path))，"
                    + "搜索框开着：\(fileSearch.isVisible)")
            // 过了双击时间再点才算确认
            await pause(UInt64(min(NSEvent.doubleClickInterval, 2) * 1000) + 150)
            postClick(at: fileSearch.buttonCenter(.delete, for: junk2.path) ?? delete, clickState: 1)
            let deleted = await waitUntil(timeout: 4) { !fm.fileExists(atPath: junk2.path) && row(junk2) < 0 }
            check("再点一下“确定删除”：移到废纸篓，从结果里拿掉，搜索框不关", deleted && fileSearch.isVisible,
                  "文件还在：\(fm.fileExists(atPath: junk2.path))，结果里还有：\(row(junk2) >= 0)，搜索框开着：\(fileSearch.isVisible)")

            NSPasteboard.general.clearContents()
            if let copy = await hoverButton(.copy, on: file) {
                // 鼠标在这一条的文字上（按钮显示着），再移到“复制”上：按钮底色变深
                let before = fileSearch.buttonFill(.copy, for: file.path)
                postMouse(.mouseMoved, at: copy)
                await pause(300)
                let after = fileSearch.buttonFill(.copy, for: file.path)
                func level(_ c: NSColor?) -> CGFloat { c.map { $0.redComponent + $0.greenComponent + $0.blueComponent } ?? -1 }
                check("鼠标停在结果右边的按钮上：底色变了", before != nil && after != nil && abs(level(after) - level(before)) > 0.04,
                      "停上去之前：\(before.map(String.init(describing:)) ?? "无")，之后：\(after.map(String.init(describing:)) ?? "无")")
                postClick(at: copy)
                let copied = await waitUntil(timeout: 2) {
                    (NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.path == file.path
                }
                check("点结果右边的“复制”：文件放进剪贴板，搜索框关掉", copied && !fileSearch.isVisible,
                      "剪贴板：\(NSPasteboard.general.types?.map(\.rawValue) ?? [])，搜索框开着：\(fileSearch.isVisible)")
            } else {
                fail("点结果右边的“复制”", "按钮没显示，结果：\(fileSearch.visibleResults.map(\.name))")
            }
        } else {
            fail("双击结果右边的“删除”", "没搜到或按钮没显示：\(fileSearch.visibleResults.map(\.name))")
        }
        closeFinderWindows { $0 == "gpt" }
        if await search([file]), let reveal = await hoverButton(.reveal, on: file) {
            postClick(at: reveal)
            let revealed = await waitUntil(timeout: 4) {
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppCatalog.finder && self.finderTitle() == "gpt"
            }
            check("点结果右边的“定位”：在访达中显示，搜索框关掉", revealed && !fileSearch.isVisible,
                  "访达窗口：\(finderTitle() ?? "无")，搜索框还开着：\(fileSearch.isVisible)")
        } else {
            fail("点结果右边的“定位”", "没搜到或按钮没显示：\(fileSearch.visibleResults.map(\.name))")
        }

        // 盖在结果上接右键的那层不能挡住左键
        if await search([folder, file]) {
            postClick(at: fileSearch.rowCenter(row(folder)))
            let opened = await waitUntil(timeout: 4) { self.finderTitle() == "style_reference" && !fileSearch.isVisible }
            check("左键点一条照常打开", opened, "访达窗口：\(finderTitle() ?? "无")，搜索框还开着：\(fileSearch.isVisible)")
        } else {
            fail("左键点一条照常打开", "没搜到：\(fileSearch.visibleResults.map(\.name))")
        }
    }

    /// 直接向本程序的字段编辑器输入，不碰系统剪贴板，也不向其他程序发送按键。
    private func systemSearchTest() async {
        guard let fileSearch, config.fileSearch.enabled else { return fail("系统功能搜索", "搜索未开启") }
        let previous = NSWorkspace.shared.frontmostApplication
        defer {
            fileSearch.hide()
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" {
                previous?.activate()
            }
        }
        fileSearch.show()
        guard await waitUntil(timeout: 3, { fileSearch.isKey && NSApp.keyWindow?.firstResponder is NSTextView }),
              let panel = NSApp.keyWindow as? FileSearchPanel, let editor = panel.firstResponder as? NSTextView else {
            return fail("系统功能搜索", "搜索框未获得焦点")
        }
        let query = "耳机连不上怎么办"
        editor.insertText(query, replacementRange: editor.selectedRange())
        guard await waitUntil(timeout: 2, { fileSearch.currentQuery == query }) else {
            return fail("输入口语搜索", "编辑器未提交查询")
        }
        guard panel.isKeyWindow, let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else {
            return fail("系统功能搜索", "面板已失焦")
        }
        panel.sendEvent(enter)
        let opened = await waitUntil(timeout: 6) {
            guard !fileSearch.isVisible, let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleIdentifier == "com.apple.systempreferences" else { return false }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            var window: CFTypeRef?
            guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &window) == .success,
                  let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
                  let title = FocusInspector.string(window as! AXUIElement, kAXTitleAttribute) else { return false }
            return title.localizedCaseInsensitiveContains("Bluetooth") || title.contains("蓝牙") || title.contains("藍牙")
        }
        check("输入口语并按回车打开系统蓝牙设置", opened)
    }

    /// 单独按一下 Ctrl
    private func tapControl() async {
        postModifier(KeyCode.control, .maskControl)
        await pause(40)
        postModifier(KeyCode.control, [])
        await pause(90)
    }

    // MARK: - 设置窗口

    /// 正在用别的程序（刚在 Finder 窗口里点过）时打开设置，窗口要到最前面，不能被挡住。
    /// macOS 14 起的协作式激活下，程序自己请求激活会被拒绝。
    private func settingsWindowTest() async {
        say("— 设置窗口")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PrismKit自测-设置-\(Int(Date().timeIntervalSince1970))")
        let file = root.appendingPathComponent("测试文件.txt")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data("PrismKit".utf8).write(to: file)
        defer {
            closeFinderWindows { $0 == root.lastPathComponent }
            try? fm.removeItem(at: root)
        }
        guard await revealInFinder(file),
              let finderWindow = finderWindows().first(where: { FocusInspector.string($0, kAXTitleAttribute) == root.lastPathComponent }),
              let frame = frame(of: finderWindow) else {
            return say("跳过：没能打开 Finder 窗口")
        }
        // 像用户一样在 Finder 窗口里点一下（点在文件列表的空白处）。
        postClick(at: CGPoint(x: frame.midX, y: frame.maxY - 40))
        await pause(800)

        openSettings(nil)
        let settingsWindow = { NSApp.keyWindow.flatMap { $0 !== self.window && $0.isVisible ? $0 : nil } }
        let ok = await waitUntil(timeout: 2) {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.ownBundleID && settingsWindow() != nil
        }
        check("正在用别的程序时，设置窗口到最前面", ok,
              "前台：\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")，本程序\(NSApp.isActive ? "已" : "未")激活")
        settingsWindow()?.close()
    }

    private static func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        return appElement.axElement(kAXFocusedWindowAttribute)
    }

    private func postMouse(_ type: CGEventType, at point: CGPoint, delta: CGVector = .zero) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.dy.rounded()))
        event.post(tap: .cghidEventTap)
    }

    private func revealInFinder(_ url: URL) async -> Bool {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return await waitUntil(timeout: 4) {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppCatalog.finder
                && FocusInspector().focusKind() == .browsing
        }
    }

    // MARK: - 模拟输入

    private func physical(_ mod: Mod) -> (key: CGKeyCode, flag: CGEventFlags) {
        switch mod {
        case .ctrl: return (KeyCode.control, .maskControl)
        case .command: return (KeyCode.command, .maskCommand)
        case .shift: return (KeyCode.shift, .maskShift)
        case .alt: return mapper.altFlag == .maskAlternate ? (KeyCode.option, .maskAlternate) : (KeyCode.command, .maskCommand)
        case .win: return mapper.winFlag == .maskCommand ? (KeyCode.command, .maskCommand) : (KeyCode.option, .maskAlternate)
        }
    }

    private func press(_ key: CGKeyCode, _ mods: [Mod] = [], settle: UInt64 = 250) async {
        keyLog.removeAll()
        var flags: CGEventFlags = []
        for mod in mods {
            let p = physical(mod)
            flags.insert(p.flag)
            postModifier(p.key, flags)
            await pause(15)
        }
        postKey(key, down: true, flags: flags)
        await pause(15)
        postKey(key, down: false, flags: flags)
        await pause(15)
        for mod in mods.reversed() {
            let p = physical(mod)
            flags.remove(p.flag)
            postModifier(p.key, flags)
            await pause(15)
        }
        await pause(settle)
    }

    private func postKey(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
        var f = flags
        if KeyCode.functionFlagKeys.contains(key) { f.insert(.maskSecondaryFn) }
        if KeyCode.arrows.contains(key) { f.insert(.maskNumericPad) }
        event.flags = f
        event.post(tap: .cghidEventTap)
    }

    private func postModifier(_ key: CGKeyCode, _ flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    /// clickState 是连点的第几下（双击的第二下是 2）
    private func postClick(at point: CGPoint, clickState: Int64? = nil) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { continue }
            if let clickState { event.setIntegerValueField(.mouseEventClickState, value: clickState) }
            event.post(tap: .cghidEventTap)
        }
    }

    /// 本程序的窗口里，排在这个窗口前面的有没有一个是弹出的菜单（窗口层级不低于它）
    private func menuAbove(_ windowNumber: Int) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
        guard let target = mine.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == windowNumber }) else { return false }
        let layer = mine[target][kCGWindowLayer as String] as? Int ?? 0
        return mine[..<target].contains { ($0[kCGWindowLayer as String] as? Int ?? 0) >= layer }
    }

    private func postRightClick(at point: CGPoint) {
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .right)?
                .post(tap: .cghidEventTap)
        }
    }

    // MARK: - 测试窗口

    private func setUpWindow() {
        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as? NSTextView
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 16)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "PrismKit 自测中，请不要操作键盘和鼠标"
        window.contentView = scroll
        window.isReleasedWhenClosed = false
        window.center()

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                self.keyLog.append((event.keyCode, event.modifierFlags.intersection([.command, .option, .control, .shift])))
            }
            return event
        }
    }

    /// 确保测试窗口在前台、文本框接收键盘输入。做不到就不发按键，免得打到别的程序里。
    private func ensureFocus() async -> Bool {
        if isFocused { return true }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        NSApp.activate()
        if await waitUntil(timeout: 0.5, { self.isFocused }) { return true }
        // macOS 14 起程序不能自己抢到前台（协作式激活），改用辅助功能接口把本程序设为前台。
        let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(me, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        return await waitUntil(timeout: 3) { self.isFocused }
    }

    /// 程序必须真正激活：只是窗口成为主窗口时，方向键已经能用，但 ⌘A、⌘C 这类菜单快捷键还不生效。
    private var isFocused: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ownBundleID
            && NSApp.isActive && window.isKeyWindow && window.firstResponder === textView
    }

    private var caret: Int { textView.selectedRange().location }

    private func setText(_ text: String, caret: Int) async {
        _ = await ensureFocus()
        textView.string = text
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: caret, length: 0))
        await pause(50)
    }

    // MARK: - Finder、聚焦搜索

    private func finderApplication() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: AppCatalog.finder).first else {
            return nil
        }
        return AXUIElementCreateApplication(app.processIdentifier)
    }

    private func finderTitle() -> String? {
        guard let app = finderApplication() else { return nil }
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID()
        else { return nil }
        return FocusInspector.string(window as! AXUIElement, kAXTitleAttribute)
    }

    private func finderWindows() -> [AXUIElement] {
        guard let app = finderApplication() else { return [] }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    /// 窗口在屏幕上的位置（左上角为原点，和 CGEvent 的坐标一致）。
    private func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private func finderWindowTitles() -> [String] {
        finderWindows().compactMap { FocusInspector.string($0, kAXTitleAttribute) }
    }

    private func closeFinderWindows(where shouldClose: (String) -> Bool) {
        for window in finderWindows() {
            guard let title = FocusInspector.string(window, kAXTitleAttribute), shouldClose(title) else { continue }
            var button: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
               let button, CFGetTypeID(button) == AXUIElementGetTypeID() {
                AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
            }
        }
    }

    private func spotlightVisible() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { info in
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            return (owner == "Spotlight" || owner == "聚焦") && layer > 0
        }
    }

    // MARK: - 结果

    private func expectKey(_ name: String, _ code: CGKeyCode, _ mods: NSEvent.ModifierFlags) {
        guard let first = keyLog.first else { return fail(name, "测试窗口没收到按键") }
        if first.code == UInt16(code) && first.mods == mods {
            pass(name)
        } else {
            fail(name, "收到键码 \(first.code)，修饰键 \(describe(first.mods))")
        }
    }

    private func describe(_ mods: NSEvent.ModifierFlags) -> String {
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        return s.isEmpty ? "无" : s
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        ok ? pass(name) : fail(name, detail)
    }

    private func pass(_ name: String) {
        passed += 1
        say("✅ \(name)")
    }

    private func fail(_ name: String, _ detail: String) {
        failed += 1
        say("❌ \(name)：\(detail)")
    }

    private func say(_ line: String) {
        print(line)
        fflush(stdout)
        Log.app.notice("自测：\(line, privacy: .public)")
    }

    private func pause(_ ms: UInt64) async {
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await pause(50)
        }
        return condition()
    }
}
