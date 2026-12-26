// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
@testable import PrismKit

@Suite("C3 剪贴板存储")
@MainActor
struct ClipboardStoreTests {
    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MacShunTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func text(_ s: String) -> ClipboardCapture {
        ClipboardCapture(kind: .text, text: s, fingerprint: ClipboardStore.fingerprint([Data(s.utf8)]))
    }

    @Test func addDeduplicatesAndOrders() {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        let t0 = Date(timeIntervalSince1970: 1000)
        store.add(text("一"), maxItems: 10, now: t0)
        store.add(text("二"), maxItems: 10, now: t0.addingTimeInterval(1))
        store.add(text("一"), maxItems: 10, now: t0.addingTimeInterval(2))
        #expect(store.items.count == 2)
        #expect(store.sortedItems.map(\.text) == ["一", "二"])
    }

    @Test func trimKeepsPinned() {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        let t0 = Date(timeIntervalSince1970: 1000)
        store.add(text("固定"), maxItems: 3, now: t0)
        store.togglePin(store.items[0].id)
        for i in 1...5 {
            store.add(text("条目\(i)"), maxItems: 3, now: t0.addingTimeInterval(Double(i)))
        }
        #expect(store.items.count == 4)
        #expect(store.sortedItems.first?.text == "固定")
        #expect(store.sortedItems.dropFirst().map(\.text) == ["条目5", "条目4", "条目3"])
    }

    @Test func searchUsesPinyin() {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        store.add(text("剪贴板历史"), maxItems: 10)
        store.add(text("银行卡号 6222"), maxItems: 10)
        #expect(store.search("jtb").map(\.text) == ["剪贴板历史"])
        #expect(store.search("yhk").map(\.text) == ["银行卡号 6222"])
        #expect(store.search("").count == 2)
    }

    @Test func notesAreLocalSearchableAndSurviveDuplicateCopies() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        var fromEditor = text("Original 101")
        fromEditor.sourceApp = "com.apple.TextEdit"
        store.add(fromEditor, maxItems: 10)
        let item = try #require(store.items.first)
        store.setNote("  公司地址  ", for: item.id)
        #expect(store.search("gsdz").first?.id == item.id)
        #expect(store.search("Original").first?.note == "公司地址")

        fromEditor.sourceApp = "com.apple.Notes"
        store.add(fromEditor, maxItems: 10)
        store.saveNow()
        let reopened = ClipboardStore(directory: dir)
        #expect(reopened.search("地址", filter: .text, sourceApp: "com.apple.Notes").first?.id == item.id)
        #expect(reopened.search("gsdz", sourceApp: "com.apple.TextEdit").isEmpty)
        #expect(reopened.search("gsdz").first?.text == "Original 101")
        reopened.setNote(" ", for: item.id)
        #expect(reopened.search("gsdz").isEmpty)
        #expect(reopened.search("Original").first?.note == nil)
        reopened.saveNow()
    }

    @Test func resumingRecordingDoesNotBackfillPausedCopies() {
        let dir = tempDirectory()
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }
        let store = ClipboardStore(directory: dir)
        let watcher = ClipboardWatcher(store: store, pasteboard: board, config: ClipboardConfig.init)
        defer { watcher.stop(); store.saveNow() }

        watcher.start()
        board.clearContents()
        board.setString("before pause", forType: .string)
        watcher.recordPendingChange()
        watcher.stop()
        board.clearContents()
        board.setString("during pause", forType: .string)
        watcher.recordPendingChange()
        #expect(store.items.map(\.text) == ["before pause"])

        watcher.start()
        watcher.recordPendingChange()
        #expect(store.items.map(\.text) == ["before pause"])
        board.clearContents()
        board.setString("after resume", forType: .string)
        watcher.recordPendingChange()
        #expect(store.sortedItems.map(\.text) == ["after resume", "before pause"])
    }

    @Test func categoryFiltersComposeWithSearchAndKeepExplicitSelection() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        let link = "https://example.com/guide"
        store.add(text(link), maxItems: 10)
        store.togglePin(store.items[0].id)
        store.add(text("剪贴板使用说明"), maxItems: 10)
        store.add(text("请参阅 \(link)"), maxItems: 10)
        store.add(.init(kind: .image, fingerprint: "screenshot"), maxItems: 10)

        let model = ClipboardPanelModel(store: store)
        model.prepareForShow()
        model.filter = .links
        model.query = "guide"
        #expect(model.results.map(\.text) == [link])
        model.filter = .text
        #expect(model.results.map(\.text) == ["请参阅 \(link)"])
        model.query = "jtb"
        #expect(model.selectedItem?.text == "剪贴板使用说明")
        model.query = ""
        model.select(try #require(model.results.first(where: { $0.text == "剪贴板使用说明" })))
        let selectedID = model.selectedItem?.id
        store.add(text("新复制的条目"), maxItems: 10, now: Date().addingTimeInterval(1))
        model.refresh(keepingSelection: true)
        #expect(model.selectedItem?.id == selectedID)

        model.filter = .pinned
        #expect(model.results.map(\.text) == [link])
        #expect(!model.canClear)
        model.filter = .images
        #expect(model.results.map(\.kind) == [.image])
    }

    @Test func wordDeletionAndKeyRepeatKeepClipboardHistory() {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        store.add(text("first note"), maxItems: 10)
        store.add(text("second note"), maxItems: 10)
        let model = ClipboardPanelModel(store: store)
        model.query = "note"
        for modifiers: NSEvent.ModifierFlags in [.option, .control, [.option, .shift], .shift, []] {
            let handled = model.handleDeleteShortcut(KeyCode.forwardDelete, modifiers: modifiers, isRepeat: false)
            #expect(!handled)
        }
        #expect(store.items.count == 2)
        let handled = model.handleDeleteShortcut(KeyCode.backspace, modifiers: .command, isRepeat: false)
        #expect(handled && store.items.count == 1)
        model.refresh()
        let repeatHandled = model.handleDeleteShortcut(KeyCode.backspace, modifiers: .command, isRepeat: true)
        #expect(repeatHandled && store.items.count == 1)
    }

    @Test func persistsToDisk() {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        var capture = text("带格式")
        capture.extras = ["public.rtf": Data("{\\rtf1 x}".utf8)]
        store.add(capture, maxItems: 10)
        store.togglePin(store.items[0].id)
        store.saveNow()

        let reloaded = ClipboardStore(directory: dir)
        #expect(reloaded.items.count == 1)
        #expect(reloaded.items[0].pinned)
        #expect(reloaded.extraData(for: reloaded.items[0])["public.rtf"] == Data("{\\rtf1 x}".utf8))
    }

    @Test func copyingIdenticalTextUsesTheLatestFormatsAfterReload() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        var capture = text("Same words")
        capture.extras = ["public.html": Data("<b>Same words</b>".utf8)]
        store.add(capture, maxItems: 10)
        let id = try #require(store.items.first?.id)
        store.togglePin(id)
        store.saveNow()
        capture.extras = ["public.rtf": Data("second format".utf8)]
        store.add(capture, maxItems: 10)
        store.saveNow()
        let reopened = ClipboardStore(directory: dir)
        let item = try #require(reopened.items.first)
        #expect(reopened.items.count == 1 && item.id == id && item.pinned)
        #expect(reopened.extraData(for: item) == capture.extras)
        capture.extras = [:]
        reopened.add(capture, maxItems: 10)
        reopened.saveNow()
        #expect(ClipboardStore(directory: dir).items.first?.extraFiles.isEmpty == true)
    }

    @Test func deleteRemovesFiles() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        var capture = ClipboardCapture(kind: .image, png: Data([0x89, 0x50, 0x4E, 0x47]), fingerprint: "img")
        capture.imageSize = CGSize(width: 1, height: 1)
        store.add(capture, maxItems: 10)
        let url = try #require(store.imageURL(for: store.items[0]))
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.delete(store.items[0].id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.items.isEmpty)
    }
}

extension ClipboardStoreTests {
    @Test func cleansUpOrphanedFiles() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        var capture = ClipboardCapture(kind: .image, png: Data([1, 2, 3]), fingerprint: "img")
        capture.imageSize = CGSize(width: 1, height: 1)
        store.add(capture, maxItems: 10)
        store.saveNow()
        let blobs = dir.appendingPathComponent("blobs")
        let orphan = blobs.appendingPathComponent("orphan.png")
        try Data([9]).write(to: orphan)

        let reloaded = ClipboardStore(directory: dir)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        let image = try #require(reloaded.imageURL(for: reloaded.items[0]))
        #expect(FileManager.default.fileExists(atPath: image.path))
    }

    @Test func unreadableHistoryIsKept() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("history.json"))
        let blobs = dir.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        let attachment = blobs.appendingPathComponent("old-image.png")
        try Data([1, 2, 3]).write(to: attachment)
        let store = ClipboardStore(directory: dir)
        #expect(store.items.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("history-unreadable-") })
        _ = ClipboardStore(directory: dir)
        store.saveNow()
        _ = ClipboardStore(directory: dir)
        #expect(FileManager.default.fileExists(atPath: attachment.path))

    }

    /// 面板上的“全部清除”：点两下才清，固定的保留；中间打了字就不算
    @Test func clearAllNeedsTwoClicks() {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        store.add(text("固定"), maxItems: 10)
        store.togglePin(store.items[0].id)
        store.add(text("一"), maxItems: 10)
        store.add(text("二"), maxItems: 10)
        let model = ClipboardPanelModel(store: store)
        #expect(model.canClear)

        model.clearTapped()
        #expect(model.confirmingClear && store.items.count == 3)
        model.query = "y"
        #expect(!model.confirmingClear && !model.canClear)
        model.query = ""
        model.clearTapped()
        #expect(store.items.count == 3)

        model.clearTapped()
        #expect(!model.confirmingClear)
        #expect(store.items.map(\.text) == ["固定"])
        #expect(!model.canClear)
    }

    @Test func captureFallsThroughBlankTextAndPartialFileURLsToImage() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // 最小合法 1×1 PNG
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let png = try #require(rep.representation(using: .png, properties: [:]))

        // 空白字符串 + 图片：不应因为字符串为空白而丢掉后面的图片
        let blankAndImage = NSPasteboardItem()
        blankAndImage.setString("   \n\t ", forType: .string)
        blankAndImage.setData(png, forType: .png)
        board.clearContents()
        #expect(board.writeObjects([blankAndImage]))
        let first = try #require(ClipboardWatcher.capture(from: board, recordImages: true, sourceApp: "Preview"))
        #expect(first.kind == .image)
        #expect(first.sourceApp == "Preview")

        // 无效/混合文件 URL + 图片：文件列表解析失败时应继续回落到图片
        let brokenURLAndImage = NSPasteboardItem()
        brokenURLAndImage.setString("https://example.com/not-a-file", forType: .fileURL)
        brokenURLAndImage.setData(png, forType: .png)
        board.clearContents()
        #expect(board.writeObjects([brokenURLAndImage]))
        let second = try #require(ClipboardWatcher.capture(from: board, recordImages: true, sourceApp: "Safari"))
        #expect(second.kind == .image)
        #expect(second.sourceApp == "Safari")

        // 超过 2MB 上限的超大文本即便附带图片也不应降级误录成图片
        let oversizedTextAndImage = NSPasteboardItem()
        oversizedTextAndImage.setString(String(repeating: "A", count: ClipboardWatcher.maxTextBytes + 64), forType: .string)
        oversizedTextAndImage.setData(png, forType: .png)
        board.clearContents()
        #expect(board.writeObjects([oversizedTextAndImage]))
        #expect(ClipboardWatcher.capture(from: board, recordImages: true, sourceApp: "TextEdit") == nil)
    }

    @MainActor
    @Test func recognizedTextAndSortedCacheAndRemoveFilesCallback() async throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var removedURLs: [URL] = []
        let store = ClipboardStore(directory: dir, readImageText: { _ in "合同一号" })
        store.onRemoveFiles = { urls in removedURLs.append(contentsOf: urls) }

        var capture = ClipboardCapture(kind: .image, png: Data([0x89, 0x50, 0x4E, 0x47, 1]), fingerprint: "png-fp")
        capture.imageSize = CGSize(width: 20, height: 20)
        store.add(capture, maxItems: 10)
        let item = try #require(store.items.first)
        let recognized = await store.recognizedText(for: item.id, fingerprint: "png-fp")
        #expect(recognized == "合同一号")
        // 通过指纹也能命中同一条目的识别缓存
        let byFingerprint = await store.recognizedText(for: UUID(), fingerprint: "png-fp")
        #expect(byFingerprint == "合同一号")

        store.add(text("普通条目"), maxItems: 10)
        store.togglePin(item.id)
        #expect(store.sortedItems.first?.id == item.id)
        let imageURL = try #require(store.imageURL(for: item))
        store.delete(item.id)
        #expect(store.sortedItems.count == 1)
        #expect(removedURLs.contains(imageURL))
    }

    @Test func largeTextOffloadsToBlobAndSupportsSearchEditDeleteUndo() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)

        let prefix = String(repeating: "A", count: 500)
        let body = String(repeating: "long-body-segment-", count: 1_100)
        let fullText = "\(prefix)\nDEEP_NEEDLE_XYZ\n\(body)"
        #expect(fullText.utf8.count > ClipboardStore.largeTextOffloadThresholdBytes)

        store.add(text(fullText), maxItems: 10)
        let item = try #require(store.items.first)
        let firstBlobName = try #require(item.textFile)
        #expect(firstBlobName == "\(item.id.uuidString).txt")
        #expect(item.textByteCount == fullText.utf8.count)
        #expect((item.text?.count ?? 0) <= ClipboardStore.largeTextPreviewCharacters)
        #expect(store.fullText(for: item) == fullText)
        #expect(store.search("DEEP_NEEDLE_XYZ").map(\.id) == [item.id])

        let blobsDir = dir.appendingPathComponent("blobs", isDirectory: true)
        let firstBlobURL = blobsDir.appendingPathComponent(firstBlobName)
        #expect(FileManager.default.fileExists(atPath: firstBlobURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: firstBlobURL.path)
        #expect((attrs[.posixPermissions] as? Int).map { $0 & 0o777 } == 0o600)

        store.saveNow()
        let reopened = ClipboardStore(directory: dir)
        let loadedItem = try #require(reopened.items.first)
        #expect(loadedItem.textFile == firstBlobName)
        #expect(loadedItem.textByteCount == fullText.utf8.count)
        #expect(FileManager.default.fileExists(atPath: firstBlobURL.path))
        reopened.releaseTransientCaches()
        #expect(reopened.fullText(for: loadedItem) == fullText)
        #expect(reopened.search("DEEP_NEEDLE_XYZ").map(\.id) == [item.id])

        // 编辑为另一条 >4 KB 长文本时应写入新 blob，提交后清理旧 blob。
        let editedLarge = "\(prefix)\nEDITED_NEEDLE_999\n\(body)extra"
        #expect(reopened.updateText(editedLarge, for: item.id) == .updated)
        let afterLargeEdit = try #require(reopened.items.first)
        let secondBlobName = try #require(afterLargeEdit.textFile)
        #expect(secondBlobName != firstBlobName)
        #expect(reopened.fullText(for: afterLargeEdit) == editedLarge)
        reopened.saveNow()
        let secondBlobURL = blobsDir.appendingPathComponent(secondBlobName)
        #expect(!FileManager.default.fileExists(atPath: firstBlobURL.path))
        #expect(FileManager.default.fileExists(atPath: secondBlobURL.path))

        // 删除并撤销时应完整移除与恢复 .txt 正文 blob。
        reopened.delete(item.id)
        #expect(!FileManager.default.fileExists(atPath: secondBlobURL.path))
        #expect(reopened.undo() == 1)
        let restored = try #require(reopened.items.first)
        #expect(FileManager.default.fileExists(atPath: secondBlobURL.path))
        #expect(reopened.fullText(for: restored) == editedLarge)

        // 编辑回短文本（<=4 KB）时应内联并清理 blob。
        #expect(reopened.updateText("short text", for: item.id) == .updated)
        let shortItem = try #require(reopened.items.first)
        #expect(shortItem.textFile == nil)
        #expect(shortItem.textByteCount == nil)
        #expect(reopened.fullText(for: shortItem) == "short text")
        reopened.saveNow()
        #expect(!FileManager.default.fileExists(atPath: secondBlobURL.path))
    }

    @Test func legacyJSONMigratesToSQLiteAndPersistsIncrementally() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let group = ClipboardGroup(id: UUID(), name: "迁移组")
        let shortItem = ClipboardItem(
            id: UUID(), kind: .text, text: "legacy short", extraFiles: [:],
            imageFile: nil, imageWidth: nil, imageHeight: nil, fileURLs: nil,
            fingerprint: ClipboardStore.fingerprint([Data("legacy short".utf8)]),
            created: t0, lastUsed: t0, pinned: false, groupID: group.id
        )
        let legacyLarge = String(repeating: "L", count: 8_000) + "-LEGACY-END"
        let largeItem = ClipboardItem(
            id: UUID(), kind: .text, text: legacyLarge, extraFiles: [:],
            imageFile: nil, imageWidth: nil, imageHeight: nil, fileURLs: nil,
            fingerprint: ClipboardStore.fingerprint([Data(legacyLarge.utf8)]),
            created: t0, lastUsed: t0.addingTimeInterval(1), pinned: true
        )

        let historyURL = dir.appendingPathComponent("history.json")
        let groupsURL = dir.appendingPathComponent("groups.json")
        try encoder.encode([largeItem, shortItem]).write(to: historyURL)
        try encoder.encode([group]).write(to: groupsURL)

        let store = ClipboardStore(directory: dir)
        let sqliteURL = ClipboardSQLiteStore.sqliteURL(in: dir)
        #expect(FileManager.default.fileExists(atPath: sqliteURL.path))
        #expect(!FileManager.default.fileExists(atPath: historyURL.path))
        #expect(!FileManager.default.fileExists(atPath: groupsURL.path))
        #expect(store.groups == [group])

        let migratedLarge = try #require(store.items.first { $0.id == largeItem.id })
        #expect(migratedLarge.textFile == "\(largeItem.id.uuidString).txt")
        #expect(migratedLarge.textByteCount == legacyLarge.utf8.count)
        #expect((migratedLarge.text?.count ?? 0) <= ClipboardStore.largeTextPreviewCharacters)
        #expect(store.fullText(for: migratedLarge) == legacyLarge)

        // 增量新增、改备注、删除并重载核验。
        store.add(text("incremental new"), maxItems: 10, now: t0.addingTimeInterval(5))
        store.setNote("SQLite备注", for: migratedLarge.id)
        store.delete(shortItem.id)
        store.saveNow()

        let reopened = ClipboardStore(directory: dir)
        #expect(reopened.items.count == 2)
        #expect(!reopened.items.contains { $0.id == shortItem.id })
        #expect(reopened.items.first { $0.id == largeItem.id }?.note == "SQLite备注")
        #expect(reopened.items.contains { $0.text == "incremental new" })
        #expect(reopened.groups == [group])
    }

    @Test func backupRoundTripsSQLiteGroupsAndLargeTextBlobs() throws {
        let sourceDir = tempDirectory()
        let restoreDir = tempDirectory()
        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitSQLiteBackup-\(UUID().uuidString).zip")
        defer {
            try? FileManager.default.removeItem(at: sourceDir)
            try? FileManager.default.removeItem(at: restoreDir)
            try? FileManager.default.removeItem(at: zipURL)
        }

        let store = ClipboardStore(directory: sourceDir)
        let grp = try #require(store.addGroup("备份分组"))
        let largeText = String(repeating: "B", count: 6_000) + "-BACKUP-BLOB"
        store.add(text(largeText), maxItems: 10)
        store.add(text("short-in-backup"), maxItems: 10)
        let largeID = try #require(store.items.first { $0.textFile != nil }?.id)
        store.setGroup(grp.id, for: [largeID])
        store.saveNow()

        let exported = try ClipboardBackup.exportBackup(from: sourceDir, to: zipURL)
        #expect(exported.itemCount == 2)
        #expect(exported.groupCount == 1)
        #expect(exported.blobCount == 1)

        // 先在目标目录写入旧 SQLite 数据，确保还原时会清理旧 history.sqlite* 并迁移还原内容。
        let targetStore = ClipboardStore(directory: restoreDir)
        targetStore.add(text("stale-before-restore"), maxItems: 10)
        targetStore.saveNow()
        #expect(FileManager.default.fileExists(atPath: ClipboardSQLiteStore.sqliteURL(in: restoreDir).path))

        let restored = try ClipboardBackup.restoreBackup(from: zipURL, to: restoreDir)
        #expect(restored.itemCount == 2)
        #expect(restored.groupCount == 1)
        #expect(restored.blobCount == 1)

        targetStore.reloadFromDisk()
        #expect(FileManager.default.fileExists(atPath: ClipboardSQLiteStore.sqliteURL(in: restoreDir).path))
        #expect(targetStore.groups.map(\.name) == ["备份分组"])
        #expect(!targetStore.items.contains { $0.text == "stale-before-restore" })
        let restoredLarge = try #require(targetStore.items.first { $0.id == largeID })
        #expect(restoredLarge.groupID == grp.id)
        #expect(targetStore.fullText(for: restoredLarge) == largeText)
        #expect(targetStore.items.contains { $0.text == "short-in-backup" })
    }
}

@Suite("配置")
struct ConfigTests {
    @Test func missingKeysUseDefaults() throws {
        let config = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(config == AppConfig())
    }

    @Test func partialConfig() throws {
        let json = #"{"keyboard":{"layout":"mac","excludedApps":["a.b.c"],"systemShortcuts":false,"finderShortcuts":false,"ctrlAsCommand":true,"textNavigation":true,"chatScreenshot":true},"mouse":{"defaults":{"scrollLines":99}},"window":{"enabled":true}}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.keyboard.layout == .mac)
        #expect(config.clipboard == ClipboardConfig())
        #expect(config.fileSearch.contentEngine == .spotlight)
    }

    @Test func roundTrip() throws {
        var config = AppConfig()
        config.clipboard.maxItems = 500
        config.fileSearch.contentEngine = .local
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(AppConfig.self, from: data) == config)
    }
}
