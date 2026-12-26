// SPDX-License-Identifier: MIT

import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// 备注标签颜色（7 色可选，适配浅色和深色外观）。
enum ClipboardNoteColor: String, Codable, CaseIterable, Hashable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .secondary
        }
    }

    var title: String {
        switch self {
        case .red: L("红色")
        case .orange: L("橙色")
        case .yellow: L("黄色")
        case .green: L("绿色")
        case .blue: L("蓝色")
        case .purple: L("紫色")
        case .gray: L("灰色")
        }
    }
}

/// 用户自定义的剪贴板分组。分组内的条目不受数量上限和过期天数限制。
struct ClipboardGroup: Codable, Identifiable, Equatable, Hashable {
    var id: UUID
    var name: String
}

/// 剪贴板历史里的一条。
struct ClipboardItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case text
        case image
        case files
    }

    private static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp",
    ]

    var id: UUID
    var kind: Kind
    /// 纯文字内容。图片条目为 nil；正文外置到 `textFile` 时仅保留前 256 字符预览。
    var text: String?
    /// 超过 4 KB 的纯文本正文单独存放在 `blobs/<id>.txt` 中；兼容旧历史默认为 nil。
    var textFile: String? = nil
    /// 文本外置时的原始 UTF-8 字节数；兼容旧历史默认为 nil。
    var textByteCount: Int? = nil
    /// nil 还没识别；空串表示成功识别但没有文字。旧版历史没有这一项。
    var imageText: String?
    /// 其他格式的数据文件（例如带格式的 RTF、HTML），键是剪贴板类型，值是文件名。
    var extraFiles: [String: String]
    /// 原始 PNG、动图 GIF，或等待后台转存的 TIFF。
    var imageFile: String?
    var imageWidth: Int?
    var imageHeight: Int?
    /// 本机文件引用。旧历史没有这一项。
    var fileURLs: [URL]?
    /// 内容的指纹，用来去重。
    var fingerprint: String
    /// TIFF 转为 PNG 后，仍可从原剪贴板数据直接去重。
    var tiffFingerprint: String?
    var created: Date
    var lastUsed: Date
    var pinned: Bool
    /// 从哪个应用复制的
    var sourceApp: String?
    var note: String?
    /// 备注颜色标签（nil 为普通加粗）。
    var noteColor: ClipboardNoteColor?
    /// 是否遮住内容（录屏/演示保护；列表与预览显示圆点，搜索不匹配正文，粘贴照常）。
    var masked: Bool?
    /// 所属自定义分组 ID（nil 表示未分组）。
    var groupID: UUID?
    /// 固定或分组内的手动排序号（越小越靠前；nil 按 lastUsed 降序）。
    var manualOrder: Int?
    /// 最近一次从历史粘贴的时间（用于“粘贴后保持位置”的已粘贴标记及防过期计算）。
    var lastPasted: Date?
    /// 全局快捷短语触发词（如 `;mail`），为空时仅在剪贴板面板中粘贴。
    var snippetTrigger: String? = nil
    /// 跨设备同步来源（本机记录为 nil，兼容旧历史文件）。
    var sourceDeviceID: String?
    var sourceDeviceName: String?
    var sourcePlatform: SyncPlatform?
    /// 尚未落盘的远端文件清单（拉取完成后写入 fileURLs 并置空）。
    var remoteFiles: RemoteFileInfo?

    var isMasked: Bool { masked == true }
    var isProtected: Bool { pinned || groupID != nil }
    var isAnimatedImage: Bool { imageFile?.lowercased().hasSuffix(".gif") == true }
    var effectiveActivityDate: Date { max(lastUsed, lastPasted ?? .distantPast) }

    var isPendingRemoteFiles: Bool {
        kind == .files && (fileURLs == nil || fileURLs?.isEmpty == true) && remoteFiles != nil
    }

    /// 是否为全部指向本机图片文件的条目（如微信/QQ/访达里复制的图片文件）。
    var isImageFilesOnly: Bool {
        guard kind == .files, !isPendingRemoteFiles, let urls = fileURLs, !urls.isEmpty else { return false }
        return urls.allSatisfy { !$0.hasDirectoryPath && Self.imageFileExtensions.contains($0.pathExtension.lowercased()) }
    }

    var fileNames: [String] {
        if let fileURLs, !fileURLs.isEmpty {
            return fileURLs.map { $0.lastPathComponent.isEmpty ? $0.path : $0.lastPathComponent }
        }
        return remoteFiles?.topLevelNames ?? []
    }

    var fileCount: Int {
        if let fileURLs, !fileURLs.isEmpty { return fileURLs.count }
        return remoteFiles?.topLevelNames.count ?? 0
    }

    var isWebLink: Bool {
        guard kind == .text, textFile == nil, let text, text.utf8.count <= 4096 else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: \.isWhitespace), let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return false }
        return url.host?.isEmpty == false
    }

    var colorInfo: ClipboardColorInfo? {
        guard kind == .text, textFile == nil, !isMasked, let text else { return nil }
        return ClipboardColorInfo.parse(text)
    }

    var hasFormattedExtras: Bool {
        kind == .text && !extraFiles.isEmpty
    }
}

enum ClipboardFilter: String, CaseIterable {
    case all, text, links, images, files, pinned

    var title: String {
        switch self {
        case .all: L("全部")
        case .text: L("文字")
        case .links: L("链接")
        case .images: L("图片")
        case .files: L("文件")
        case .pinned: L("已固定")
        }
    }

    func includes(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all: true
        case .text: item.kind == .text && !item.isWebLink
        case .links: item.isWebLink
        case .images: item.kind == .image || item.isImageFilesOnly
        case .files: item.kind == .files
        case .pinned: item.pinned
        }
    }
}

/// 从剪贴板读出来、还没存盘的内容。
struct ClipboardCapture {
    var kind: ClipboardItem.Kind
    var text: String?
    /// 剪贴板类型 → 数据
    var extras: [String: Data] = [:]
    var png: Data?
    var tiff: Data?
    var gif: Data? = nil
    var imageSize: CGSize?
    var fileURLs: [URL]?
    var fingerprint: String
    var sourceApp: String?
    var sourceDeviceID: String?
    var sourceDeviceName: String?
    var sourcePlatform: SyncPlatform?
    var remoteFiles: RemoteFileInfo?
}

/// 剪贴板历史的存储。内容只保存在本机（C5）：
/// ~/Library/Application Support/PrismKit/Clipboard/ 下面 `history.sqlite`（WAL 增量存储）与 `blobs/` 数据文件。
/// 首次启动自动兼容迁移旧版 `history.json` / `groups.json`。只在主线程上使用。
@MainActor
final class ClipboardStore: ObservableObject {
    enum TextEditResult: Equatable {
        case updated
        case unchanged
        case empty
        case duplicate
        case unsupported
    }

    private struct UndoRecord {
        let item: ClipboardItem
        let textData: Data?
        let imageData: Data?
        let extraData: [String: Data]
        let byteSize: Int
    }

    private struct UndoEntry {
        let records: [UndoRecord]
        let deletedGroup: ClipboardGroup?
        let deletedGroupIndex: Int?
        let byteSize: Int
    }

    static let largeTextOffloadThresholdBytes = 4096
    static let largeTextPreviewCharacters = 256
    private static let maxTextCacheBytes = 4 * 1024 * 1024
    private static let maxUndoDepth = 10
    private static let maxUndoBytes = 48 * 1024 * 1024
    private static let undoIdleExpiry: TimeInterval = 300
    /// 保留重复项模式下，同内容 0.5 秒内的连续写剪贴板仍视为同一次复制去抖。
    static let duplicateDebounceInterval: TimeInterval = 0.5

    @Published private(set) var items: [ClipboardItem] = [] {
        didSet {
            cachedSortedItems = nil
            publishSnippetTriggers()
        }
    }
    @Published private(set) var groups: [ClipboardGroup] = []
    @Published private(set) var canUndo = false

    let directory: URL
    var onRemoveFiles: (([URL]) -> Void)?
    var onSnippetTriggersChanged: (([SnippetTriggerEntry]) -> Void)?
    private var cachedSortedItems: [ClipboardItem]?
    private var indexes: [UUID: [UInt8]] = [:]
    private var sourceIndexes: [String: [UInt8]] = [:]
    private let textCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.totalCostLimit = maxTextCacheBytes
        return cache
    }()
    private var undoStack: [UndoEntry] = []
    private var undoExpiryWork: DispatchWorkItem?
    private var saveScheduled = false
    private var dirtyItemIDs = Set<UUID>()
    private var deletedItemIDs = Set<UUID>()
    private var groupsDirty = false
    private var replacedFiles = Set<String>()
    private var recognizesImages = false
    private var recognizing = false
    private var failedImages: Set<UUID> = []
    private var pendingReads: [UUID: Task<String?, Never>] = [:]
    private let ocrQueue = DispatchQueue(label: "PrismKit.ClipboardImageText", qos: .utility)
    private let saveQueue = DispatchQueue(label: "PrismKit.ClipboardStore.save", qos: .utility)
    private var maxUnpinnedItems: Int? {
        didSet { if maxUnpinnedItems != oldValue { cachedSortedItems = nil } }
    }
    private var archivingTIFF = false
    private var failedArchives = Set<UUID>()
    private let readImageText: @Sendable (URL) -> String?

    private var sqliteFile: URL { ClipboardSQLiteStore.sqliteURL(in: directory) }
    private var historyFile: URL { directory.appendingPathComponent("history.json") }
    private var groupsFile: URL { directory.appendingPathComponent("groups.json") }
    private var blobDirectory: URL { directory.appendingPathComponent("blobs", isDirectory: true) }

    init(directory: URL? = nil,
         readImageText: @escaping @Sendable (URL) -> String? = { ContentExtractor.extractImageText(at: $0, requireTextSize: false) }) {
        self.readImageText = readImageText
        if let directory {
            self.directory = directory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = support.appendingPathComponent("PrismKit/Clipboard", isDirectory: true)
        }
        load()
        archiveNextTIFF()
    }

    deinit {
        undoExpiryWork?.cancel()
    }

    /// 面板隐藏或系统内存紧张时清理可重建的检索、排序与大文本缓存。
    func releaseTransientCaches() {
        indexes.removeAll()
        sourceIndexes.removeAll()
        textCache.removeAllObjects()
        cachedSortedItems = nil
    }

    /// 读取条目的完整纯文本（小文本直接返回 `item.text`，外置大文本从 `blobs/` 读取并走有界 LRU 缓存）。
    func fullText(for item: ClipboardItem) -> String? {
        guard let textFile = item.textFile else { return item.text }
        let key = textFile as NSString
        if let cached = textCache.object(forKey: key) {
            return cached as String
        }
        let url = blobDirectory.appendingPathComponent(textFile)
        guard let data = try? Data(contentsOf: url),
              let full = String(data: data, encoding: .utf8) else {
            return item.text
        }
        textCache.setObject(full as NSString, forKey: key, cost: data.count)
        return full
    }

    private func markItemDirty(_ id: UUID) {
        deletedItemIDs.remove(id)
        dirtyItemIDs.insert(id)
    }

    private func markItemDeleted(_ id: UUID) {
        dirtyItemIDs.remove(id)
        deletedItemIDs.insert(id)
    }

    private func markGroupsDirty() {
        groupsDirty = true
    }

    private func clearDirtyTracking() {
        dirtyItemIDs.removeAll()
        deletedItemIDs.removeAll()
        groupsDirty = false
    }

    /// 释放撤销栈中的离屏文本与二进制快照（支持定时过期或低内存触发）。
    func clearUndoStack() {
        undoExpiryWork?.cancel()
        undoExpiryWork = nil
        guard !undoStack.isEmpty else { return }
        undoStack.removeAll()
        canUndo = false
    }

    private func scheduleUndoExpiry() {
        undoExpiryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.clearUndoStack()
        }
        undoExpiryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoIdleExpiry, execute: work)
    }

    // MARK: - 读取

    private static func comparePinned(_ a: ClipboardItem, _ b: ClipboardItem) -> Bool {
        switch (a.manualOrder, b.manualOrder) {
        case let (oa?, ob?) where oa != ob: return oa < ob
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.lastUsed > b.lastUsed
        }
    }

    /// 排序：固定的在前（支持手动顺序），其余按最近使用时间。
    var sortedItems: [ClipboardItem] {
        if let cachedSortedItems { return cachedSortedItems }
        let sorted = items.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            if a.pinned { return Self.comparePinned(a, b) }
            return a.lastUsed > b.lastUsed
        }
        let result: [ClipboardItem]
        if let limit = maxUnpinnedItems, sorted.count > limit {
            var kept: [ClipboardItem] = []
            kept.reserveCapacity(sorted.count)
            var unpinnedCount = 0
            for item in sorted {
                if item.isProtected {
                    kept.append(item)
                } else if unpinnedCount < limit {
                    kept.append(item)
                    unpinnedCount += 1
                }
            }
            result = kept
        } else {
            result = sorted
        }
        cachedSortedItems = result
        return result
    }

    func group(for id: UUID?) -> ClipboardGroup? {
        guard let id else { return nil }
        return groups.first { $0.id == id }
    }

    func itemCount(inGroup id: UUID) -> Int {
        items.reduce(0) { $0 + ($1.groupID == id ? 1 : 0) }
    }

    func search(
        _ query: String,
        filter: ClipboardFilter = .all,
        groupID: UUID? = nil,
        sourceApp: String? = nil
    ) -> [ClipboardItem] {
        let base: [ClipboardItem]
        if let groupID {
            base = items
                .filter { $0.groupID == groupID && (sourceApp == nil || $0.sourceApp == sourceApp) }
                .sorted(by: Self.comparePinned)
        } else {
            base = sortedItems.filter { filter.includes($0) && (sourceApp == nil || $0.sourceApp == sourceApp) }
        }

        let normalized = query.replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return base }

        // 拆词：支持 `@应用名` 行内来源过滤（如 `@wx 合同`）与多词 AND 匹配。
        var contentTokens: [String] = []
        var sourceTokens: [String] = []
        for rawToken in normalized.split(whereSeparator: \.isWhitespace) {
            let token = String(rawToken)
            if token.hasPrefix("@"), token.count > 1 {
                sourceTokens.append(String(token.dropFirst()))
            } else {
                contentTokens.append(token)
            }
        }
        guard !contentTokens.isEmpty || !sourceTokens.isEmpty else { return base }

        let contentQueries = contentTokens.map { ($0, PinyinIndex.Query($0)) }
        let sourceQueries = sourceTokens.map { ($0, PinyinIndex.Query($0)) }

        return base.filter { item in
            if !sourceQueries.isEmpty {
                let sourceText = sourceSearchText(for: item)
                guard !sourceText.isEmpty else { return false }
                for (_, term) in sourceQueries {
                    if !matchesSource(sourceText, query: term) { return false }
                }
            }
            guard !contentQueries.isEmpty else { return true }
            guard let text = searchableText(for: item), !text.isEmpty else { return false }
            for (raw, term) in contentQueries {
                if item.kind == .image && !item.isMasked && text.localizedCaseInsensitiveContains(raw) {
                    continue
                }
                if term.matchesOriginal(text) { continue }
                guard term.asciiBytes != nil else { return false }
                let encoded = encodedSyllables(for: item, text: text)
                if !PinyinIndex.matchesEncoded(term, encoded: encoded) {
                    return false
                }
            }
            return true
        }
    }

    private func searchableText(for item: ClipboardItem) -> String? {
        // 被遮住的条目仅允许按备注与来源查找，避免搜索泄露内容。
        let content: String?
        if item.isMasked {
            content = nil
        } else if item.kind == .files {
            content = item.fileNames.joined(separator: "\n")
        } else if item.kind == .text {
            content = fullText(for: item)
        } else {
            content = item.imageText ?? item.text
        }
        let groupName = group(for: item.groupID)?.name
        let trigger = item.isMasked ? nil : item.snippetTrigger
        let parts = [item.note, trigger, groupName, item.sourceDeviceName, content].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func sourceSearchText(for item: ClipboardItem) -> String {
        var parts: [String] = []
        if let app = item.sourceApp {
            let display = AppInfo.name(app)
            if !display.isEmpty { parts.append(display) }
            parts.append(app)
        }
        if let device = item.sourceDeviceName, !device.isEmpty {
            parts.append(device)
        }
        return parts.joined(separator: " ")
    }

    private func matchesSource(_ sourceText: String, query: PinyinIndex.Query) -> Bool {
        if query.matchesOriginal(sourceText) { return true }
        guard query.asciiBytes != nil else { return false }
        let encoded: [UInt8]
        if let cached = sourceIndexes[sourceText] {
            encoded = cached
        } else {
            encoded = PinyinIndex.encodeSyllables(sourceText)
            if sourceIndexes.count > 256 { sourceIndexes.removeAll(keepingCapacity: true) }
            sourceIndexes[sourceText] = encoded
        }
        return PinyinIndex.matchesEncoded(query, encoded: encoded)
    }

    private func encodedSyllables(for item: ClipboardItem, text: String) -> [UInt8] {
        if let cached = indexes[item.id] { return cached }
        let encoded = PinyinIndex.encodeSyllables(text)
        indexes[item.id] = encoded
        return encoded
    }

    func imageURL(for item: ClipboardItem) -> URL? {
        guard var file = item.imageFile else { return nil }
        if file.hasSuffix(".tiff"), let current = items.first(where: { $0.id == item.id || $0.tiffFingerprint == item.fingerprint }),
           let currentFile = current.imageFile { file = currentFile }
        return blobDirectory.appendingPathComponent(file)
    }

    func extraData(for item: ClipboardItem) -> [String: Data] {
        var result: [String: Data] = [:]
        for (type, file) in item.extraFiles {
            if let data = try? Data(contentsOf: blobDirectory.appendingPathComponent(file)) {
                result[type] = data
            }
        }
        return result
    }

    // MARK: - 修改

    /// 记录一条新内容。默认去重并置顶；开启 `keepDuplicates` 后每次复制单独成条（0.5 秒内防抖）。
    func add(
        _ capture: ClipboardCapture,
        maxItems: Int,
        maxDays: Int = 0,
        keepDuplicates: Bool = false,
        now: Date = Date()
    ) {
        if maxUnpinnedItems != maxItems || maxDays > 0 { trim(maxItems: maxItems, maxDays: maxDays, now: now) }

        let duplicateIndex: Int?
        if keepDuplicates {
            // 仅和最新一条在 0.5 秒内防抖（避免程序单次复制写入两次剪贴板）。
            if let latestIndex = items.indices.max(by: { items[$0].lastUsed < items[$1].lastUsed }) {
                let latest = items[latestIndex]
                let sameContent = latest.fingerprint == capture.fingerprint || latest.tiffFingerprint == capture.fingerprint
                let withinWindow = abs(now.timeIntervalSince(latest.lastUsed)) <= Self.duplicateDebounceInterval
                duplicateIndex = (sameContent && withinWindow) ? latestIndex : nil
            } else {
                duplicateIndex = nil
            }
        } else {
            duplicateIndex = items.firstIndex(where: { $0.fingerprint == capture.fingerprint || $0.tiffFingerprint == capture.fingerprint })
        }

        if let i = duplicateIndex {
            if capture.kind == .text, !capture.extras.isEmpty || !items[i].extraFiles.isEmpty {
                do {
                    // 先写新附件，等清单原子替换后再移除旧文件，中途退出仍可读回原记录。
                    let files = try writeExtras(capture.extras, prefix: UUID())
                    replacedFiles.formUnion(items[i].extraFiles.values)
                    items[i].extraFiles = files
                } catch {
                    Log.clipboard.error("保存剪贴板格式失败：\(error.localizedDescription, privacy: .public)")
                    return
                }
            }
            items[i].sourceApp = capture.sourceApp
            items[i].sourceDeviceID = capture.sourceDeviceID
            items[i].sourceDeviceName = capture.sourceDeviceName
            items[i].sourcePlatform = capture.sourcePlatform
            if capture.kind == .files {
                if let urls = capture.fileURLs, !urls.isEmpty {
                    items[i].fileURLs = urls
                    items[i].remoteFiles = nil
                } else if let remote = capture.remoteFiles {
                    items[i].remoteFiles = remote
                }
            }
            items[i].lastUsed = now
            indexes[items[i].id] = nil
            markItemDirty(items[i].id)
            scheduleSave()
            return
        }

        let id = UUID()
        var item = ClipboardItem(
            id: id, kind: capture.kind, text: capture.text, textFile: nil, textByteCount: nil, extraFiles: [:],
            imageFile: nil, imageWidth: nil, imageHeight: nil, fileURLs: capture.fileURLs,
            fingerprint: capture.fingerprint, created: now, lastUsed: now,
            pinned: false, sourceApp: capture.sourceApp,
            sourceDeviceID: capture.sourceDeviceID,
            sourceDeviceName: capture.sourceDeviceName,
            sourcePlatform: capture.sourcePlatform,
            remoteFiles: capture.remoteFiles
        )
        do {
            if capture.kind == .text, let full = capture.text, full.utf8.count > Self.largeTextOffloadThresholdBytes {
                let name = id.uuidString + ".txt"
                try Self.writeTextBlob(full, name: name, in: blobDirectory)
                item.text = String(full.prefix(Self.largeTextPreviewCharacters))
                item.textFile = name
                item.textByteCount = full.utf8.count
                textCache.setObject(full as NSString, forKey: name as NSString, cost: full.utf8.count)
            }
            if let gif = capture.gif {
                try createPrivateDirectory(blobDirectory)
                let name = id.uuidString + ".gif"
                try gif.write(to: blobDirectory.appendingPathComponent(name), options: .atomic)
                item.imageFile = name
                item.imageWidth = capture.imageSize.map { Int($0.width) }
                item.imageHeight = capture.imageSize.map { Int($0.height) }
            } else if let data = capture.png ?? capture.tiff {
                try createPrivateDirectory(blobDirectory)
                let name = id.uuidString + (capture.png != nil ? ".png" : ".tiff")
                try data.write(to: blobDirectory.appendingPathComponent(name), options: .atomic)
                item.imageFile = name
                item.imageWidth = capture.imageSize.map { Int($0.width) }
                item.imageHeight = capture.imageSize.map { Int($0.height) }
            }
            item.extraFiles = try writeExtras(capture.extras, prefix: id)
        } catch {
            Log.clipboard.error("保存剪贴板内容失败：\(error.localizedDescription, privacy: .public)")
            removeFiles(of: item)
            return
        }

        items.append(item)
        markItemDirty(item.id)
        trim(maxItems: maxItems, maxDays: maxDays, now: now)
        scheduleSave()
        indexNextImage()
        if capture.tiff != nil { archiveNextTIFF() }
    }

    private func needsArchiving(_ item: ClipboardItem) -> Bool {
        item.imageFile?.hasSuffix(".tiff") == true && !failedArchives.contains(item.id)
    }

    /// 先让原始 TIFF 可用，串行无损转存 PNG，避免快速复制时同时展开多张大图。
    private func archiveNextTIFF() {
        guard !archivingTIFF,
              let item = items.first(where: needsArchiving),
              let raw = imageURL(for: item) else { return }
        archivingTIFF = true
        let png = raw.deletingPathExtension().appendingPathExtension("png")
        Task {
            let fingerprint = await Task.detached(priority: .utility) { () -> String? in
                guard let data = try? Data(contentsOf: raw, options: .mappedIfSafe),
                      let encoded = ClipboardImage.png(fromTIFF: data) else { return nil }
                do {
                    try encoded.write(to: png, options: .atomic)
                    return Self.fingerprint([Data("image".utf8), encoded])
                } catch { return nil }
            }.value
            defer {
                archivingTIFF = false
                if let limit = maxUnpinnedItems { trim(maxItems: limit) }
                archiveNextTIFF()
                indexNextImage()
            }
            guard let i = items.firstIndex(where: { $0.id == item.id }) else {
                try? FileManager.default.removeItem(at: png)
                return
            }
            guard let fingerprint else {
                failedArchives.insert(item.id)
                return  // 原文件继续支持预览、粘贴；下次启动再尝试。
            }
            let current = items[i]
            // 先提交新清单，再删除旧文件；退出后可从任一已提交的清单恢复。
            replacedFiles.insert(raw.lastPathComponent)
            if let j = items.firstIndex(where: { $0.id != current.id && $0.fingerprint == fingerprint }) {
                var existing = items[j]
                if current.lastUsed > existing.lastUsed {
                    existing.lastUsed = current.lastUsed
                    existing.sourceApp = current.sourceApp
                }
                existing.tiffFingerprint = current.fingerprint
                existing.pinned = existing.pinned || current.pinned
                if existing.groupID == nil { existing.groupID = current.groupID }
                if existing.imageText == nil, let recognized = current.imageText {
                    existing.imageText = recognized
                    indexes[existing.id] = nil
                }
                if let note = current.note, note != existing.note {
                    existing.note = [existing.note, note].compactMap { $0 }.joined(separator: " / ")
                    indexes[existing.id] = nil
                }
                items[j] = existing
                items.remove(at: i)
                indexes[current.id] = nil
                markItemDirty(existing.id)
                markItemDeleted(current.id)
                try? FileManager.default.removeItem(at: png)
            } else {
                var archived = current
                archived.imageFile = png.lastPathComponent
                archived.tiffFingerprint = current.fingerprint
                archived.fingerprint = fingerprint
                items[i] = archived
                markItemDirty(archived.id)
            }
            scheduleSave()
        }
    }

    private func writeExtras(_ extras: [String: Data], prefix: UUID) throws -> [String: String] {
        guard !extras.isEmpty else { return [:] }
        try createPrivateDirectory(blobDirectory)
        var files: [String: String] = [:]
        do {
            for (offset, pair) in extras.enumerated() {
                let name = "\(prefix.uuidString)-\(offset).dat"
                try pair.value.write(to: blobDirectory.appendingPathComponent(name), options: .atomic)
                files[pair.key] = name
            }
            return files
        } catch {
            for name in files.values { try? FileManager.default.removeItem(at: blobDirectory.appendingPathComponent(name)) }
            throw error
        }
    }

    func setImageRecognition(enabled: Bool) {
        guard recognizesImages != enabled else { return }
        recognizesImages = enabled
        failedImages.removeAll()
        indexNextImage()
    }

    /// 一次只解码一张。每次从当前历史选取，排队期间被清除、去重或淘汰的图片不会再被添加。
    private func indexNextImage() {
        guard recognizesImages, !recognizing,
              let item = items.last(where: {
                  $0.kind == .image && $0.imageText == nil && $0.imageFile != nil && !failedImages.contains($0.id)
                      && !needsArchiving($0)
              }) else { return }
        recognizing = true
        Task { [weak self] in
            guard let self else { return }
            _ = await recognizedText(for: item.id)
            recognizing = false
            indexNextImage()
        }
    }

    /// 显式取字与后台索引共用一个串行解码队列；同一条图片只读一次。
    func recognizedText(for id: UUID, fingerprint: String? = nil) async -> String? {
        guard let item = items.first(where: {
            $0.kind == .image && ($0.id == id || (fingerprint != nil && ($0.fingerprint == fingerprint || $0.tiffFingerprint == fingerprint)))
        }) else { return nil }
        let resolvedID = item.id
        if let text = item.imageText { return text }
        if let task = pendingReads[resolvedID] { return await task.value }
        if resolvedID != id, let task = pendingReads[id] { return await task.value }
        guard let url = imageURL(for: item) else { return nil }
        let originalFingerprint = item.fingerprint
        let task = Task { [readImageText, ocrQueue] () -> String? in
            let text: String? = await withCheckedContinuation { continuation in
                ocrQueue.async { continuation.resume(returning: readImageText(url)) }
            }
            pendingReads[resolvedID] = nil
            if replacedFiles.contains(url.lastPathComponent) { scheduleSave() }
            guard let i = items.firstIndex(where: { $0.id == resolvedID || $0.tiffFingerprint == originalFingerprint }) else { return nil }
            let targetID = items[i].id
            if recognizesImages {
                if let text {
                    indexes[targetID] = nil
                    items[i].imageText = text
                    markItemDirty(targetID)
                    scheduleSave()
                } else { failedImages.insert(targetID) }
            }
            return text
        }
        pendingReads[resolvedID] = task
        return await task.value
    }

    func markUsed(_ ids: [UUID], keepPlace: Bool = false, now: Date = Date()) {
        let ids = Set(ids)
        var updated = items
        var changed = false
        for index in updated.indices where ids.contains(updated[index].id) {
            var itemChanged = false
            if updated[index].lastPasted != now {
                updated[index].lastPasted = now
                itemChanged = true
            }
            if !keepPlace && updated[index].lastUsed != now {
                updated[index].lastUsed = now
                itemChanged = true
            }
            if itemChanged {
                markItemDirty(updated[index].id)
                changed = true
            }
        }
        guard changed else { return }
        items = updated
        scheduleSave()
    }

    func setNote(_ text: String, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let note = line.isEmpty ? nil : String(line.prefix(80))
        let nextColor = note == nil ? nil : items[index].noteColor
        guard items[index].note != note || items[index].noteColor != nextColor else { return }
        indexes[id] = nil
        items[index].note = note
        items[index].noteColor = nextColor
        markItemDirty(id)
        scheduleSave()
    }

    func setNote(_ text: String, color: ClipboardNoteColor?, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let note = line.isEmpty ? nil : String(line.prefix(80))
        let nextColor = note == nil ? nil : color
        guard items[index].note != note || items[index].noteColor != nextColor else { return }
        indexes[id] = nil
        items[index].note = note
        items[index].noteColor = nextColor
        markItemDirty(id)
        scheduleSave()
    }

    func setMasked(_ masked: Bool, for ids: [UUID]) {
        let idSet = Set(ids)
        var updated = items
        var changed = false
        for i in updated.indices where idSet.contains(updated[i].id) {
            let next: Bool? = masked ? true : nil
            if updated[i].masked != next {
                updated[i].masked = next
                indexes[updated[i].id] = nil
                markItemDirty(updated[i].id)
                changed = true
            }
        }
        guard changed else { return }
        items = updated
        scheduleSave()
    }

    func toggleMasked(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        setMasked(!item.isMasked, for: [id])
    }

    /// 原地修改纯文本条目的文字内容（清除富格式附件，保留原位置、备注与分组）。
    @discardableResult
    func updateText(_ edited: String, for id: UUID, allowDuplicate: Bool = false) -> TextEditResult {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return .unsupported }
        let current = items[index]
        guard current.kind == .text, !current.isMasked else { return .unsupported }
        guard edited.contains(where: { !$0.isWhitespace && !$0.isNewline }) else { return .empty }
        guard edited.utf8.count <= ClipboardWatcher.maxTextBytes else { return .unsupported }
        let currentFullText = fullText(for: current)
        if currentFullText == edited && current.extraFiles.isEmpty { return .unchanged }
        let fp = Self.fingerprint([Data("text".utf8), Data(edited.utf8)])
        if !allowDuplicate, items.contains(where: { $0.id != id && $0.fingerprint == fp }) {
            return .duplicate
        }
        let nextText: String
        let nextTextFile: String?
        let nextTextByteCount: Int?
        if edited.utf8.count > Self.largeTextOffloadThresholdBytes {
            let name = current.textFile == nil
                ? "\(id.uuidString).txt"
                : "\(id.uuidString)-\(UUID().uuidString.prefix(8)).txt"
            do {
                try Self.writeTextBlob(edited, name: name, in: blobDirectory)
            } catch {
                Log.clipboard.error("保存修改后的大文本失败：\(error.localizedDescription, privacy: .public)")
                return .unsupported
            }
            nextText = String(edited.prefix(Self.largeTextPreviewCharacters))
            nextTextFile = name
            nextTextByteCount = edited.utf8.count
            textCache.setObject(edited as NSString, forKey: name as NSString, cost: edited.utf8.count)
        } else {
            nextText = edited
            nextTextFile = nil
            nextTextByteCount = nil
        }
        if let oldTextFile = current.textFile {
            replacedFiles.insert(oldTextFile)
            textCache.removeObject(forKey: oldTextFile as NSString)
        }
        replacedFiles.formUnion(current.extraFiles.values)
        items[index].text = nextText
        items[index].textFile = nextTextFile
        items[index].textByteCount = nextTextByteCount
        items[index].extraFiles = [:]
        items[index].fingerprint = fp
        indexes[id] = nil
        markItemDirty(id)
        scheduleSave()
        return .updated
    }

    /// 远端文件拉取完成后，将历史中的待接收条目更新为真实的本机文件引用。
    func completeRemoteFiles(transferID: UUID, localURLs: [URL]) {
        guard !localURLs.isEmpty,
              let index = items.firstIndex(where: { $0.remoteFiles?.transferID == transferID })
        else { return }
        items[index].fileURLs = localURLs
        items[index].remoteFiles = nil
        let paths = Data(localURLs.map(\.path).joined(separator: "\0").utf8)
        items[index].fingerprint = Self.fingerprint([Data("files".utf8), paths])
        indexes[items[index].id] = nil
        markItemDirty(items[index].id)
        scheduleSave()
    }

    var snippetTriggerEntries: [SnippetTriggerEntry] {
        items.compactMap { item in
            guard item.kind == .text,
                  !item.isMasked,
                  item.isProtected,
                  let trigger = item.snippetTrigger,
                  !trigger.isEmpty,
                  let text = fullText(for: item),
                  !text.isEmpty else {
                return nil
            }
            return SnippetTriggerEntry(itemID: item.id, trigger: trigger, text: text)
        }
    }

    private func publishSnippetTriggers() {
        onSnippetTriggersChanged?(snippetTriggerEntries)
    }

    @discardableResult
    func setSnippetTrigger(_ raw: String, for id: UUID) -> Result<String?, SnippetTriggerValidator.ValidationError> {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].kind == .text,
              !items[index].isMasked else {
            return .success(nil)
        }
        let existing = items.compactMap { $0.id == id ? nil : $0.snippetTrigger }
        switch SnippetTriggerValidator.validate(raw, existing: existing) {
        case .failure(let err):
            return .failure(err)
        case .success(let validated):
            if validated.isEmpty {
                if items[index].snippetTrigger != nil {
                    items[index].snippetTrigger = nil
                    indexes[id] = nil
                    markItemDirty(id)
                    scheduleSave()
                }
                return .success(nil)
            }
            var changed = false
            if items[index].snippetTrigger != validated {
                items[index].snippetTrigger = validated
                changed = true
            }
            if !items[index].isProtected {
                items[index].pinned = true
                changed = true
            }
            if changed {
                indexes[id] = nil
                markItemDirty(id)
                scheduleSave()
            }
            return .success(validated)
        }
    }

    func togglePin(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].pinned.toggle()
        if !items[i].pinned && items[i].groupID == nil {
            items[i].manualOrder = nil
        }
        markItemDirty(id)
        scheduleSave()
    }

    // MARK: - 分组与手动排序

    @discardableResult
    func addGroup(_ name: String) -> ClipboardGroup? {
        let cleaned = name.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let finalName = uniqueGroupName(String(cleaned.prefix(32)))
        let group = ClipboardGroup(id: UUID(), name: finalName)
        groups.append(group)
        markGroupsDirty()
        scheduleSave()
        return group
    }

    func uniqueGroupName(_ base: String) -> String {
        let existing = Set(groups.map { $0.name.lowercased() })
        if !existing.contains(base.lowercased()) { return base }
        var n = 2
        while existing.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    func renameGroup(_ id: UUID, to name: String) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = name.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let trimmed = String(cleaned.prefix(32))
        guard groups[index].name != trimmed else { return }
        groups[index].name = trimmed
        for item in items where item.groupID == id {
            indexes[item.id] = nil
        }
        markGroupsDirty()
        scheduleSave()
    }

    func setGroup(_ groupID: UUID?, for ids: [UUID]) {
        if let groupID, !groups.contains(where: { $0.id == groupID }) { return }
        let idSet = Set(ids)
        var updated = items
        var changed = false
        let minOrder = groupID.flatMap { gid in
            updated.filter { $0.groupID == gid }.compactMap(\.manualOrder).min()
        } ?? 0
        var nextOrder = minOrder - 1
        for i in updated.indices where idSet.contains(updated[i].id) {
            if updated[i].groupID != groupID {
                updated[i].groupID = groupID
                updated[i].manualOrder = groupID != nil ? nextOrder : (updated[i].pinned ? updated[i].manualOrder : nil)
                nextOrder -= 1
                indexes[updated[i].id] = nil
                markItemDirty(updated[i].id)
                changed = true
            }
        }
        guard changed else { return }
        items = updated
        scheduleSave()
    }

    /// 删除自定义分组。`deleteItems == false` 时将条目移出分组；为 true 时连同条目删除（支持 `undo()` 恢复）。
    func deleteGroup(_ id: UUID, deleteItems: Bool = false) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        let removedGroup = groups.remove(at: index)
        markGroupsDirty()
        if deleteItems {
            let groupItems = items.filter { $0.groupID == id }
            recordUndo(items: groupItems, deletedGroup: removedGroup, deletedGroupIndex: index)
            for item in groupItems {
                indexes[item.id] = nil
                markItemDeleted(item.id)
                removeFiles(of: item)
            }
            items.removeAll { $0.groupID == id }
        } else {
            var updated = items
            for i in updated.indices where updated[i].groupID == id {
                updated[i].groupID = nil
                if !updated[i].pinned { updated[i].manualOrder = nil }
                indexes[updated[i].id] = nil
                markItemDirty(updated[i].id)
            }
            items = updated
            recordUndo(items: [], deletedGroup: removedGroup, deletedGroupIndex: index)
        }
        scheduleSave()
    }

    /// 在「已固定」或自定义分组中调整单个条目的上下顺序（`delta == -1` 上移，`+1` 下移）。
    @discardableResult
    func moveItem(_ id: UUID, delta: Int, groupID: UUID?) -> Bool {
        guard delta == -1 || delta == 1 else { return false }
        let subset: [ClipboardItem]
        if let groupID {
            subset = items.filter { $0.groupID == groupID }.sorted(by: Self.comparePinned)
        } else {
            subset = items.filter(\.pinned).sorted(by: Self.comparePinned)
        }
        guard let pos = subset.firstIndex(where: { $0.id == id }) else { return false }
        let target = pos + delta
        guard subset.indices.contains(target) else { return false }
        var reordered = subset
        reordered.swapAt(pos, target)
        var orderMap: [UUID: Int] = [:]
        for (idx, item) in reordered.enumerated() {
            orderMap[item.id] = idx
        }
        var updated = items
        for i in updated.indices {
            if let ord = orderMap[updated[i].id] {
                updated[i].manualOrder = ord
                markItemDirty(updated[i].id)
            }
        }
        items = updated
        scheduleSave()
        return true
    }

    // MARK: - 删除与撤销

    func delete(_ id: UUID) {
        deleteItems([id])
    }

    func deleteItems(_ ids: [UUID]) {
        let idSet = Set(ids)
        let removed = items.filter { idSet.contains($0.id) }
        guard !removed.isEmpty else { return }
        recordUndo(items: removed)
        items.removeAll { idSet.contains($0.id) }
        for item in removed {
            indexes[item.id] = nil
            markItemDeleted(item.id)
            removeFiles(of: item)
        }
        scheduleSave()
    }

    /// 清空历史，固定和分组里的条目保留。支持 `undo()` 恢复。
    func clearUnpinned() {
        let removed = items.filter { !$0.isProtected }
        guard !removed.isEmpty else { return }
        recordUndo(items: removed)
        for item in removed {
            markItemDeleted(item.id)
            removeFiles(of: item)
        }
        items.removeAll { !$0.isProtected }
        indexes = indexes.filter { id, _ in items.contains { $0.id == id } }
        scheduleSave()
    }

    /// 撤销最近一次删除操作，返回恢复的条目数（或分组恢复时至少返回 1）。
    @discardableResult
    func undo() -> Int {
        guard let entry = undoStack.popLast() else { return 0 }
        canUndo = !undoStack.isEmpty
        if undoStack.isEmpty {
            undoExpiryWork?.cancel()
            undoExpiryWork = nil
        }

        var restoredSomething = 0
        if let group = entry.deletedGroup, !groups.contains(where: { $0.id == group.id }) {
            let idx = min(entry.deletedGroupIndex ?? groups.count, groups.count)
            groups.insert(group, at: idx)
            markGroupsDirty()
            restoredSomething = max(restoredSomething, 1)
        }

        let existingIDs = Set(items.map(\.id))
        var restoredCount = 0
        for record in entry.records where !existingIDs.contains(record.item.id) {
            var item = record.item
            if let textFile = item.textFile {
                guard let textData = record.textData,
                      let full = String(data: textData, encoding: .utf8) else {
                    Log.clipboard.error("撤销恢复剪贴板大文本失败：缺少正文快照")
                    continue
                }
                do {
                    try Self.writeTextBlob(full, name: textFile, in: blobDirectory)
                    textCache.setObject(full as NSString, forKey: textFile as NSString, cost: textData.count)
                } catch {
                    Log.clipboard.error("撤销恢复剪贴板大文本失败：\(error.localizedDescription, privacy: .public)")
                    continue
                }
            }
            if let imageFile = item.imageFile, let imageData = record.imageData {
                do {
                    try createPrivateDirectory(blobDirectory)
                    try imageData.write(to: blobDirectory.appendingPathComponent(imageFile), options: .atomic)
                } catch {
                    Log.clipboard.error("撤销恢复剪贴板图片失败：\(error.localizedDescription, privacy: .public)")
                    if let textFile = item.textFile {
                        try? FileManager.default.removeItem(at: blobDirectory.appendingPathComponent(textFile))
                        textCache.removeObject(forKey: textFile as NSString)
                    }
                    continue
                }
            }
            if !record.extraData.isEmpty {
                do {
                    try createPrivateDirectory(blobDirectory)
                    for (type, data) in record.extraData {
                        if let file = item.extraFiles[type] {
                            try data.write(to: blobDirectory.appendingPathComponent(file), options: .atomic)
                        }
                    }
                } catch {
                    item.extraFiles = [:]
                }
            }
            items.append(item)
            markItemDirty(item.id)
            restoredCount += 1
        }
        if restoredCount > 0 || restoredSomething > 0 {
            scheduleSave()
            indexNextImage()
        }
        return max(restoredCount, restoredSomething)
    }

    private func recordUndo(items removed: [ClipboardItem], deletedGroup: ClipboardGroup? = nil, deletedGroupIndex: Int? = nil) {
        var totalBytes = 0
        var records: [UndoRecord] = []
        records.reserveCapacity(removed.count)
        for item in removed {
            var textData: Data?
            var imageData: Data?
            var extras: [String: Data] = [:]
            var bytes = 256 + (item.text?.utf8.count ?? 0)
            if let textFile = item.textFile,
               let data = try? Data(contentsOf: blobDirectory.appendingPathComponent(textFile)),
               totalBytes + bytes + data.count <= Self.maxUndoBytes {
                textData = data
                bytes += data.count
            }
            if let url = imageURL(for: item),
               let data = try? Data(contentsOf: url),
               totalBytes + bytes + data.count <= Self.maxUndoBytes {
                imageData = data
                bytes += data.count
            }
            for (type, file) in item.extraFiles {
                if let data = try? Data(contentsOf: blobDirectory.appendingPathComponent(file)),
                   totalBytes + bytes + data.count <= Self.maxUndoBytes {
                    extras[type] = data
                    bytes += data.count
                }
            }
            totalBytes += bytes
            records.append(UndoRecord(item: item, textData: textData, imageData: imageData, extraData: extras, byteSize: bytes))
        }
        undoStack.append(UndoEntry(
            records: records,
            deletedGroup: deletedGroup,
            deletedGroupIndex: deletedGroupIndex,
            byteSize: totalBytes
        ))
        while undoStack.count > Self.maxUndoDepth || undoStack.reduce(0, { $0 + $1.byteSize }) > Self.maxUndoBytes {
            if undoStack.count <= 1 { break }
            undoStack.removeFirst()
        }
        canUndo = !undoStack.isEmpty
        scheduleUndoExpiry()
    }

    /// 超出数量或保留天数时删掉最久没用的（固定与分组内的条目不删）。
    func trim(maxItems: Int, maxDays: Int = 0, now: Date = Date()) {
        maxUnpinnedItems = maxItems
        let unprotected = items.filter { !$0.isProtected }.sorted { $0.lastUsed > $1.lastUsed }
        var removing = Set<UUID>()

        if maxDays > 0 {
            let cutoff = now.addingTimeInterval(-TimeInterval(maxDays) * 86_400)
            for item in unprotected where item.effectiveActivityDate < cutoff {
                removing.insert(item.id)
            }
        }

        let surviving = unprotected.filter { !removing.contains($0.id) }
        if surviving.count > maxItems {
            // TIFF 完成转码后可能与旧 PNG 合并。先隐藏超限的旧条目，确认去重后再释放文件。
            let recent = surviving.prefix(maxItems)
            var keeping = Set(recent.map(\.id))
            if recent.contains(where: needsArchiving) {
                keeping.formUnion(surviving.lazy.filter { !self.needsArchiving($0) }.prefix(maxItems).map(\.id))
            }
            for item in surviving where !keeping.contains(item.id) {
                removing.insert(item.id)
            }
        }

        guard !removing.isEmpty else { return }
        for item in items where removing.contains(item.id) {
            removeFiles(of: item)
            indexes[item.id] = nil
            markItemDeleted(item.id)
        }
        items.removeAll { removing.contains($0.id) }
        scheduleSave()
    }

    private func removeFiles(of item: ClipboardItem) {
        failedArchives.remove(item.id)
        failedImages.remove(item.id)
        var files = Array(item.extraFiles.values)
        if let image = item.imageFile { files.append(image) }
        if let textFile = item.textFile {
            files.append(textFile)
            textCache.removeObject(forKey: textFile as NSString)
        }
        var removedURLs: [URL] = []
        for file in files {
            let url = blobDirectory.appendingPathComponent(file)
            removedURLs.append(url)
            try? FileManager.default.removeItem(at: url)
        }
        if !removedURLs.isEmpty { onRemoveFiles?(removedURLs) }
    }

    // MARK: - 存盘与重载

    /// 从磁盘重新加载（还原备份后调用）。
    func reloadFromDisk() {
        saveScheduled = false
        saveQueue.sync {}
        clearDirtyTracking()
        undoExpiryWork?.cancel()
        undoExpiryWork = nil
        undoStack.removeAll()
        canUndo = false
        indexes.removeAll()
        sourceIndexes.removeAll()
        textCache.removeAllObjects()
        failedArchives.removeAll()
        failedImages.removeAll()
        replacedFiles.removeAll()
        items = []
        groups = []
        load()
        archiveNextTIFF()
        indexNextImage()
    }

    private func load() {
        let fm = FileManager.default
        let hasLegacyJSON = fm.fileExists(atPath: historyFile.path)
        let hasSQLite = fm.fileExists(atPath: sqliteFile.path)

        if hasLegacyJSON && !hasSQLite {
            loadAndMigrateLegacyJSON()
            return
        }

        guard hasSQLite else {
            // 兼容仅有 groups.json 的旧目录。
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let groupData = try? Data(contentsOf: groupsFile),
               let decodedGroups = try? decoder.decode([ClipboardGroup].self, from: groupData) {
                groups = decodedGroups
                if !decodedGroups.isEmpty { markGroupsDirty() }
            }
            return
        }

        do {
            let loaded = try ClipboardSQLiteStore.loadAll(at: sqliteFile)
            groups = loaded.groups
            items = loaded.items
            clearDirtyTracking()
            removeUnreferencedFiles()
        } catch {
            // 读不了的 SQLite 文件改名留着，不要被下次保存覆盖；数据文件也先不删。
            Log.clipboard.error("读取剪贴板数据库失败：\(error.localizedDescription, privacy: .public)")
            moveCorruptSQLiteAside()
        }
    }

    private func loadAndMigrateLegacyJSON() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var decodedGroups: [ClipboardGroup] = []
        if let groupData = try? Data(contentsOf: groupsFile),
           let parsedGroups = try? decoder.decode([ClipboardGroup].self, from: groupData) {
            decodedGroups = parsedGroups
        }

        guard let data = try? Data(contentsOf: historyFile) else { return }
        var decodedItems: [ClipboardItem]
        do {
            decodedItems = try decoder.decode([ClipboardItem].self, from: data)
        } catch {
            // 读不了的历史文件改名留着，不要被下次保存覆盖；数据文件也先不删。
            Log.clipboard.error("读取剪贴板历史失败：\(error.localizedDescription, privacy: .public)")
            let stamp = UUID().uuidString
            let aside = directory.appendingPathComponent("history-unreadable-\(stamp).json")
            try? FileManager.default.moveItem(at: historyFile, to: aside)
            groups = decodedGroups
            return
        }

        // 迁移旧版 JSON 中的 >4 KB 长文本到 `blobs/<id>.txt`。
        for i in decodedItems.indices {
            if decodedItems[i].kind == .text,
               decodedItems[i].textFile == nil,
               let full = decodedItems[i].text,
               full.utf8.count > Self.largeTextOffloadThresholdBytes {
                let name = decodedItems[i].id.uuidString + ".txt"
                do {
                    try Self.writeTextBlob(full, name: name, in: blobDirectory)
                    decodedItems[i].text = String(full.prefix(Self.largeTextPreviewCharacters))
                    decodedItems[i].textFile = name
                    decodedItems[i].textByteCount = full.utf8.count
                } catch {
                    Log.clipboard.error("迁移剪贴板大文本失败：\(error.localizedDescription, privacy: .public)")
                }
            }
        }

        groups = decodedGroups
        items = decodedItems
        do {
            let sorted = decodedItems.sorted { $0.lastUsed > $1.lastUsed }
            try ClipboardSQLiteStore.replaceAll(items: sorted, groups: decodedGroups, at: sqliteFile)
            clearDirtyTracking()
            try? FileManager.default.removeItem(at: historyFile)
            try? FileManager.default.removeItem(at: groupsFile)
        } catch {
            Log.clipboard.error("迁移剪贴板历史到 SQLite 失败：\(error.localizedDescription, privacy: .public)")
            for item in decodedItems { markItemDirty(item.id) }
            if !decodedGroups.isEmpty { markGroupsDirty() }
        }
        removeUnreferencedFiles()
    }

    private func moveCorruptSQLiteAside() {
        let fm = FileManager.default
        let stamp = UUID().uuidString
        for companion in ClipboardSQLiteStore.companionFiles(in: directory) where fm.fileExists(atPath: companion.path) {
            let suffix = companion.lastPathComponent.replacingOccurrences(of: "history.", with: "")
            let aside = directory.appendingPathComponent("history-unreadable-\(stamp).\(suffix)")
            try? fm.moveItem(at: companion, to: aside)
        }
    }

    /// 删掉历史记录里没有引用的数据文件（例如上次保存历史之前程序退出了）。
    private func removeUnreferencedFiles() {
        // 旧清单无法解析时，不知道哪些附件仍被它引用。兼容已经留存的 unreadable 清单。
        guard let manifests = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              !manifests.contains(where: {
                  $0.hasPrefix("history-unreadable-") && ($0.hasSuffix(".json") || $0.hasSuffix(".sqlite"))
              }),
              let files = try? FileManager.default.contentsOfDirectory(atPath: blobDirectory.path) else { return }
        var referenced = Set<String>()
        for item in items {
            referenced.formUnion(item.extraFiles.values)
            if let image = item.imageFile { referenced.insert(image) }
            if let textFile = item.textFile { referenced.insert(textFile) }
        }
        for file in files where !referenced.contains(file) {
            try? FileManager.default.removeItem(at: blobDirectory.appendingPathComponent(file))
        }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.saveScheduled else { return }
            self.saveScheduled = false
            self.enqueueSave(sync: false)
        }
    }

    func saveNow() {
        saveScheduled = false
        enqueueSave(sync: true)
    }

    private func enqueueSave(sync: Bool) {
        let upsertIDs = dirtyItemIDs
        let removeIDs = deletedItemIDs
        let writeGroups = groupsDirty
        let readingTIFFs = Set(pendingReads.keys.map { $0.uuidString + ".tiff" })
        let removable = replacedFiles.subtracting(readingTIFFs)

        let hasWork = !upsertIDs.isEmpty || !removeIDs.isEmpty || writeGroups || !removable.isEmpty
        guard hasWork else { return }

        let upserts = items.filter { upsertIDs.contains($0.id) }
        let deletes = Array(removeIDs)
        let groupsSnapshot: [ClipboardGroup]? = writeGroups ? groups : nil

        dirtyItemIDs.removeAll()
        deletedItemIDs.removeAll()
        groupsDirty = false
        replacedFiles.subtract(removable)

        let dbURL = sqliteFile
        let blobs = blobDirectory
        let writeBlock: @Sendable () -> Bool = {
            do {
                if !upserts.isEmpty || !deletes.isEmpty || groupsSnapshot != nil {
                    try ClipboardSQLiteStore.applyChanges(
                        upserts: upserts,
                        deletes: deletes,
                        groups: groupsSnapshot,
                        at: dbURL
                    )
                }
                for name in removable {
                    try? FileManager.default.removeItem(at: blobs.appendingPathComponent(name))
                }
                return true
            } catch {
                Log.clipboard.error("保存剪贴板历史失败：\(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        if sync {
            let ok = saveQueue.sync(execute: writeBlock)
            if !ok {
                restoreDirty(upsertIDs: upsertIDs, removeIDs: removeIDs, writeGroups: writeGroups, removable: removable)
            }
        } else {
            saveQueue.async { [weak self] in
                let ok = writeBlock()
                if !ok {
                    Task { @MainActor [weak self] in
                        self?.restoreDirty(upsertIDs: upsertIDs, removeIDs: removeIDs, writeGroups: writeGroups, removable: removable)
                    }
                }
            }
        }
    }

    private func restoreDirty(
        upsertIDs: Set<UUID>,
        removeIDs: Set<UUID>,
        writeGroups: Bool,
        removable: Set<String>
    ) {
        let liveIDs = Set(items.map(\.id))
        for id in upsertIDs where !deletedItemIDs.contains(id) && liveIDs.contains(id) {
            dirtyItemIDs.insert(id)
        }
        for id in removeIDs where !dirtyItemIDs.contains(id) && !liveIDs.contains(id) {
            deletedItemIDs.insert(id)
        }
        if writeGroups { groupsDirty = true }
        if !removable.isEmpty { replacedFiles.formUnion(removable) }
    }

    private nonisolated static func writeTextBlob(_ text: String, name: String, in blobDirectory: URL) throws {
        try createPrivateDirectory(blobDirectory)
        let url = blobDirectory.appendingPathComponent(name)
        let data = Data(text.utf8)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 目录只允许当前用户读写。
    private func createPrivateDirectory(_ url: URL) throws {
        try Self.createPrivateDirectory(url)
    }

    private nonisolated static func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    }

    nonisolated static func fingerprint(_ parts: [Data]) -> String {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
