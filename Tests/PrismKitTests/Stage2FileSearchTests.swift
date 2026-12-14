// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
@testable import PrismKit

@Suite("第二阶段 文件搜索与计算器增强")
struct Stage2FileSearchTests {
    // MARK: - QuickCalculator 日期与周数

    @Test func testQuickCalculatorDateMathAndWeek() {
        let utc = TimeZone(secondsFromGMT: 0)!
        // 2026-04-13 09:20:00 UTC（星期一，ISO 第 16 周）
        let fixedNow = Date(timeIntervalSince1970: 1_776_072_000)

        let today = QuickCalculator.evaluate("today", now: fixedNow, timeZone: utc)
        #expect(today?.copyValue == "2026-04-13")

        let todayCN = QuickCalculator.evaluate("今天", now: fixedNow, timeZone: utc)
        #expect(todayCN?.copyValue == "2026-04-13")

        let week = QuickCalculator.evaluate("week", now: fixedNow, timeZone: utc)
        #expect(week?.copyValue == "16")
        let weekCN = QuickCalculator.evaluate("第几周", now: fixedNow, timeZone: utc)
        #expect(weekCN?.copyValue == "16")

        #expect(QuickCalculator.evaluate("today + 30d", now: fixedNow, timeZone: utc)?.copyValue == "2026-05-13")
        #expect(QuickCalculator.evaluate("today - 7d", now: fixedNow, timeZone: utc)?.copyValue == "2026-04-06")
        #expect(QuickCalculator.evaluate("2026-12-31 + 10d", now: fixedNow, timeZone: utc)?.copyValue == "2027-01-10")
        #expect(QuickCalculator.evaluate("2026-12-31 - today", now: fixedNow, timeZone: utc)?.copyValue == "262")
        #expect(QuickCalculator.evaluate("2026-12-31 - 2026-01-01", now: fixedNow, timeZone: utc)?.copyValue == "364")
        #expect(QuickCalculator.evaluate("2026-01-01 - 2026-12-31", now: fixedNow, timeZone: utc)?.copyValue == "-364")

        // 单独日期不应误判为算式（如 2026 - 12 - 31 = 1983）
        #expect(QuickCalculator.evaluate("2026-12-31", now: fixedNow, timeZone: utc) == nil)
        #expect(QuickCalculator.evaluate("2026-02-30 + 1d", now: fixedNow, timeZone: utc) == nil)
    }

    // MARK: - QuickCalculator 时区换算

    @Test func testQuickCalculatorTimezoneConversion() {
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-01-15 10:00:00 UTC（冬季，美东/美西均使用标准时）
        let winterNow = Date(timeIntervalSince1970: 1_768_471_200)

        let nowToUTC = QuickCalculator.evaluate("now to utc", now: winterNow, timeZone: shanghai)
        #expect(nowToUTC?.copyValue == "2026-01-15 10:00")
        #expect(nowToUTC?.title.contains("UTC") == true)

        let nowToPST = QuickCalculator.evaluate("now to pst", now: winterNow, timeZone: shanghai)
        #expect(nowToPST?.copyValue == "2026-01-15 02:00")

        let pstToCST = QuickCalculator.evaluate("14:00 pst to cst", now: winterNow, timeZone: shanghai)
        #expect(pstToCST?.copyValue == "06:00")
        #expect(pstToCST?.title.contains("CST") == true)

        let tokyoToNY = QuickCalculator.evaluate("9:30 tokyo to ny", now: winterNow, timeZone: shanghai)
        #expect(tokyoToNY?.copyValue == "19:30")
        #expect(tokyoToNY?.title.contains("ET") == true)

        let utcToBeijing = QuickCalculator.evaluate("10:00 utc to beijing", now: winterNow, timeZone: shanghai)
        #expect(utcToBeijing?.copyValue == "18:00")
    }

    // MARK: - QuickCalculator 颜色解析与预览

    @Test func testQuickCalculatorColorPreviewAndConversion() {
        let hex = QuickCalculator.evaluate("#3b82f6")
        #expect(hex?.colorPreview != nil)
        #expect(hex?.copyValue == "rgb(59, 130, 246)")
        #expect(hex?.subtitle.contains("#3B82F6") == true)
        #expect(hex?.subtitle.contains("hsl(217, 91%, 60%)") == true)

        let rgb = QuickCalculator.evaluate("rgb(59, 130, 246)")
        #expect(rgb?.colorPreview != nil)
        #expect(rgb?.copyValue == "#3B82F6")
        #expect(rgb?.subtitle.contains("rgb(59, 130, 246)") == true)
        #expect(rgb?.subtitle.contains("hsl(217, 91%, 60%)") == true)

        let hsl = QuickCalculator.evaluate("hsl(217, 91%, 60%)")
        #expect(hsl?.colorPreview != nil)
        #expect(hsl?.copyValue == "#3C83F6")
        #expect(QuickCalculator.evaluate("hsl(240, 100%, 50%)")?.copyValue == "#0000FF")

        let explicitHSL = QuickCalculator.evaluate("#3b82f6 to hsl")
        #expect(explicitHSL?.copyValue == "hsl(217, 91%, 60%)")
        #expect(explicitHSL?.colorPreview == hex?.colorPreview)
    }

    // MARK: - QuickCalculator 生成器与编解码

    @Test func testQuickCalculatorGeneratorsAndEncoders() {
        let uuid1 = QuickCalculator.evaluate("uuid")
        let uuid2 = QuickCalculator.evaluate("uuid")
        #expect(uuid1 != nil)
        #expect(UUID(uuidString: uuid1?.copyValue ?? "") != nil)
        #expect(uuid1?.copyValue != uuid2?.copyValue)

        let pwdDefault = QuickCalculator.evaluate("pwd")
        #expect(pwdDefault?.copyValue.count == 16)
        let pwd24 = QuickCalculator.evaluate("pwd 24")
        #expect(pwd24?.copyValue.count == 24)
        let pwdMinClamped = QuickCalculator.evaluate("pwd 3")
        #expect(pwdMinClamped?.copyValue.count == 8)
        let pwdMaxClamped = QuickCalculator.evaluate("pwd 128")
        #expect(pwdMaxClamped?.copyValue.count == 64)
        #expect(QuickCalculator.evaluate("pwd report") == nil)

        let encodedB64 = QuickCalculator.evaluate("b64 Hello, PrismKit!")
        #expect(encodedB64?.copyValue == "SGVsbG8sIFByaXNtS2l0IQ==")
        let decodedB64 = QuickCalculator.evaluate("unb64 SGVsbG8sIFByaXNtS2l0IQ==")
        #expect(decodedB64?.copyValue == "Hello, PrismKit!")
        #expect(QuickCalculator.evaluate("unb64 ***invalid***") == nil)
        #expect(QuickCalculator.evaluate("b64") == nil)

        let encodedURL = QuickCalculator.evaluate("url hello world&k=1")
        #expect(encodedURL?.copyValue == "hello%20world%26k%3D1")
        let decodedURL = QuickCalculator.evaluate("unurl hello%20world%26k%3D1")
        #expect(decodedURL?.copyValue == "hello world&k=1")
        #expect(QuickCalculator.evaluate("unurl %ZZ") == nil)
        #expect(QuickCalculator.evaluate("url") == nil)

        let ips = QuickCalculator.localIPv4Addresses()
        let ipResult = QuickCalculator.evaluate("ip")
        #expect(ipResult?.copyValue == ips.first?.address)
    }

    // MARK: - QuickCalculator 人民币大写与防误触

    @Test func testQuickCalculatorChineseCurrencyAndNoFalsePositives() {
        #expect(QuickCalculator.evaluate("0 大写")?.copyValue == "零元整")
        #expect(QuickCalculator.evaluate("rmb 0")?.copyValue == "零元整")
        #expect(QuickCalculator.evaluate("100.5 大写")?.copyValue == "壹佰元伍角")
        #expect(QuickCalculator.evaluate("100000000.01 大写")?.copyValue == "壹亿元零壹分")
        #expect(QuickCalculator.evaluate("12345.67 大写")?.copyValue == "壹万贰仟叁佰肆拾伍元陆角柒分")
        #expect(QuickCalculator.evaluate("rmb 12345.67")?.copyValue == "壹万贰仟叁佰肆拾伍元陆角柒分")
        #expect(QuickCalculator.evaluate("12,345.67 转大写")?.copyValue == "壹万贰仟叁佰肆拾伍元陆角柒分")
        #expect(QuickCalculator.evaluate("10.05 大写")?.copyValue == "壹拾元零伍分")
        #expect(QuickCalculator.evaluate("0.05 大写")?.copyValue == "伍分")
        #expect(QuickCalculator.evaluate("10001000 大写")?.copyValue == "壹仟万壹仟元整")
        #expect(QuickCalculator.evaluate("10000100 大写")?.copyValue == "壹仟万零壹佰元整")
        #expect(QuickCalculator.evaluate("100001000 大写")?.copyValue == "壹亿零壹仟元整")
        #expect(QuickCalculator.evaluate("101000 大写")?.copyValue == "壹拾万壹仟元整")

        // 普通数字与文件名不应误触发
        #expect(QuickCalculator.evaluate("2024") == nil)
        #expect(QuickCalculator.evaluate("report.pdf") == nil)
        #expect(QuickCalculator.evaluate("my-app") == nil)
        #expect(QuickCalculator.evaluate("2026-12-31.pdf") == nil)
    }

    // MARK: - OpenWindowSearch

    @Test func testOpenWindowSearchFilter() {
        let items = [
            OpenWindowItem(id: "100:0", pid: 100, appName: "Xcode", bundleID: "com.apple.dt.Xcode", windowTitle: "PrismKit — QuickCalculator.swift", appIcon: nil),
            OpenWindowItem(id: "200:0", pid: 200, appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "GitHub - LingCore/PrismKit", appIcon: nil),
            OpenWindowItem(id: "300:0", pid: 300, appName: "微信", bundleID: "com.tencent.xinWeChat", windowTitle: "产品需求讨论群", appIcon: nil),
            OpenWindowItem(id: "400:0", pid: 400, appName: "访达", bundleID: "com.apple.finder", windowTitle: "下载", appIcon: nil),
            OpenWindowItem(id: "500:0", pid: 500, appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "周报草稿", appIcon: nil),
            OpenWindowItem(id: "600:0", pid: 600, appName: "Terminal", bundleID: "com.apple.Terminal", windowTitle: "zsh — PrismKit", appIcon: nil),
        ]

        #expect(OpenWindowSearch.filter(items, query: "   ").isEmpty)
        #expect(OpenWindowSearch.filter(items, query: "github").map(\.id) == ["200:0"])
        #expect(OpenWindowSearch.filter(items, query: "xcode quick").map(\.id) == ["100:0"])
        #expect(OpenWindowSearch.filter(items, query: "cpxq").map(\.id) == ["300:0"])
        #expect(OpenWindowSearch.filter(items, query: "wx").map(\.id) == ["300:0"])
        #expect(OpenWindowSearch.filter(items, query: "prismkit", limit: 1).count == 1)
    }

    // MARK: - FileSearchAppLaunchers & SystemFeature & FileContextMenu

    @Test func testShellQuotedPathAndTargetDirectory() throws {
        #expect(FileSearchAppLaunchers.shellQuotedPath("/Users/ive4/report.pdf") == "'/Users/ive4/report.pdf'")
        #expect(FileSearchAppLaunchers.shellQuotedPath("/Users/ive4/My Project/a b.txt") == "'/Users/ive4/My Project/a b.txt'")
        #expect(FileSearchAppLaunchers.shellQuotedPath("/tmp/it's $HOME.txt") == "'/tmp/it'\\''s $HOME.txt'")
        #expect(FileSearchAppLaunchers.shellQuotedPath("") == "''")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prismkit-launcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("hello.swift")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        #expect(FileSearchAppLaunchers.targetDirectory(for: dir).standardizedFileURL == dir.standardizedFileURL)
        #expect(FileSearchAppLaunchers.targetDirectory(for: file).standardizedFileURL == dir.standardizedFileURL)
        #expect(!FileSearchAppLaunchers.availableTerminals().isEmpty)
    }

    @Test func testMenuBarSystemFeatureCatalogEntry() {
        let results = SystemFeature.search("隐藏菜单栏图标", browse: false)
        #expect(results.first?.title == "菜单栏")
        #expect(results.first?.destination == .pane("com.apple.ControlCenter-Settings.extension"))
        #expect(SystemFeature.search("hide menu bar icons", browse: false).first?.title == "菜单栏")
    }

    @MainActor @Test func testFileSearchModelOpenWindowsAndContextMenu() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prismkit-model-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FileSearchModel(index: FileIndex(mainRoots: []), contentIndex: ContentIndex(directory: dir))
        var focusedWindow: OpenWindowItem?
        model.onOpenWindow = { focusedWindow = $0 }
        model.isShown = true
        model.openWindowSnapshot = [
            OpenWindowItem(id: "99:0", pid: 99, appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Apple Developer", appIcon: nil),
        ]
        model.query = "developer"
        #expect(model.rows.contains {
            if case .openWindow(let item) = $0 { return item.id == "99:0" }
            return false
        })

        model.openSelected(reveal: false)
        #expect(focusedWindow?.id == "99:0")

        model.scope = .system
        #expect(!model.rows.contains {
            if case .openWindow = $0 { return true }
            return false
        })

        model.scope = .all
        model.searchOpenWindowsEnabled = false
        #expect(!model.rows.contains {
            if case .openWindow = $0 { return true }
            return false
        })

        let fileResult = FileSearchResult(path: "/tmp/demo.swift", name: "demo.swift", isDirectory: false, score: 1)
        let fileMenu = FileContextMenu.make(for: fileResult, searchInside: {}, preview: {}, perform: { _ in })
        #expect(fileMenu.item(withTitle: L("复制路径")) != nil)
        #expect(fileMenu.item(withTitle: L("复制 Shell 转义路径")) != nil)
        #expect(fileMenu.item(withTitle: L("在终端中打开")) != nil)
        #expect(fileMenu.item(withTitle: L("扫码传手机")) != nil)

        let folderResult = FileSearchResult(path: "/tmp", name: "tmp", isDirectory: true, score: 1, canSearchInside: true)
        let folderMenu = FileContextMenu.make(for: folderResult, searchInside: {}, preview: {}, perform: { _ in })
        #expect(folderMenu.item(withTitle: L("复制 Shell 转义路径")) != nil)
        #expect(folderMenu.item(withTitle: L("扫码传手机")) == nil)
    }

    @MainActor @Test func testMemoryPressureResponderThrottlingAndFileIndexIdleUnload() async throws {
        let responder = MemoryPressureResponder(warningThrottleInterval: 10)
        var events: [MemoryPressureResponder.Level] = []
        responder.start { level in
            events.append(level)
        }
        responder.handleEvent(level: .warning, now: 100)
        responder.handleEvent(level: .warning, now: 103)
        responder.handleEvent(level: .critical, now: 104)
        responder.handleEvent(level: .warning, now: 111)
        responder.stop()
        #expect(events == [.warning, .critical, .warning])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitIdleIndex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("hello".utf8).write(to: root.appendingPathComponent("sample.txt"))

        let index = FileIndex(mainRoots: [root.path], driveCache: nil)
        index.start()
        #expect(index.isStarted)
        index.releaseIdleMemory()
        #expect(!index.isStarted)
        index.rebuildOrStart()
        #expect(index.isStarted)
        index.stop()
    }
}
