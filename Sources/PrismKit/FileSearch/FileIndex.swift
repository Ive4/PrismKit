// SPDX-License-Identifier: MIT

import AppKit
import Combine
import CoreServices
import IOKit
import IOKit.storage

/// 一个文件或文件夹。扫描时先这样拿到，再存进 FolderEntries；测试打分时也用它。
struct FileEntry {
    let name: String
    let isDirectory: Bool
    /// 应用程序（.app）等“包”：在访达里看起来是一个文件，不索引里面的内容
    let isPackage: Bool
    /// 访达里显示的名字和文件名不一样时（应用程序的中文名，例如 Notes.app 显示成“备忘录”）
    let displayName: String?

    init(name: String, isDirectory: Bool, isPackage: Bool, displayName: String? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.displayName = displayName
    }
}

/// 一个文件夹里的文件名，紧凑存放：名字、小写后的名字、拼音都放在一块连续的字节里，每个文件只另占一个 24 字节的 Item。
/// 每个文件各用一个 String 和几个数组时，光对象头就要几百字节（实测 43 万个文件占了 150 MB）。
struct FolderEntries: Equatable {
    struct Item: Equatable {
        var nameStart: UInt32
        var lowerStart: UInt32
        var pinyinStart: UInt32
        var nameLength: UInt16
        var lowerLength: UInt16
        /// 去掉扩展名后的长度（字节）
        var stemLength: UInt16
        /// 逐字拼音的长度。名字全是 ASCII 时为 0，不按拼音搜
        var pinyinLength: UInt16
        var flags: UInt8
    }

    static let directoryFlag: UInt8 = 1
    static let packageFlag: UInt8 = 2
    /// 下一个 Item 是这个文件在访达里显示的名字
    static let hasDisplayNameFlag: UInt8 = 4
    /// 这个 Item 是上一个文件的显示名字，不单独算一个文件
    static let displayNameFlag: UInt8 = 8
    /// 初扫时允许进入的真实文件夹；增量更新沿用同一决定。
    static let traversableFlag: UInt8 = 16

    private(set) var bytes: [UInt8] = []
    private(set) var items: [Item] = []
    /// 文件和文件夹的个数（不算显示名字）
    private(set) var count = 0

    private(set) var namePairs: UInt64 = 0
    private(set) var hasPronunciations = false
    /// 读取索引时的目录标记，只用于判断是否要再列一次，不参与名称结果比较。
    var directoryFingerprint = 0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.count == rhs.count && lhs.items == rhs.items && lhs.bytes == rhs.bytes
    }

    /// 两个相邻字节散列为一位。缺位可确定排除，碰撞仍交由完整匹配核实。
    static func pairMask(_ bytes: [UInt8]) -> UInt64 {
        var mask: UInt64 = 0
        for i in bytes.indices.dropFirst() {
            let pair = UInt32(bytes[i - 1]) << 8 | UInt32(bytes[i])
            mask |= 1 << ((pair &* 2_654_435_761) >> 26)
        }
        return mask
    }

    static func mightMatch(_ term: FileMatcher.Term, namePairs: UInt64, hasPronunciations: Bool) -> Bool {
        if !hasPronunciations && !term.isASCII { return false }
        if hasPronunciations && (term.isASCII || term.pronunciation != nil) { return true }
        return namePairs & term.namePairs == term.namePairs
    }

    func mightMatch(_ term: FileMatcher.Term) -> Bool {
        Self.mightMatch(term, namePairs: namePairs, hasPronunciations: hasPronunciations)
    }

    struct SerializedFields {
        let bytes: [UInt8]
        let items: [Item]
        let count: Int
        let namePairs: UInt64
        let hasPronunciations: Bool
    }

    init() {}

    init(_ entries: [FileEntry]) {
        entries.forEach { append($0) }
    }

    init(bytes: [UInt8], items: [Item], count: Int, namePairs: UInt64, hasPronunciations: Bool, directoryFingerprint: Int = 0) {
        self.bytes = bytes
        self.items = items
        self.count = count
        self.namePairs = namePairs
        self.hasPronunciations = hasPronunciations
        self.directoryFingerprint = directoryFingerprint
    }

    init(restoring fields: SerializedFields) {
        bytes = fields.bytes
        items = fields.items
        count = fields.count
        namePairs = fields.namePairs
        hasPronunciations = fields.hasPronunciations
    }

    func serializedFields() -> SerializedFields {
        SerializedFields(bytes: bytes, items: items, count: count, namePairs: namePairs, hasPronunciations: hasPronunciations)
    }

    mutating func reserveCapacity(_ count: Int) {
        items.reserveCapacity(count)
    }

    mutating func append(_ entry: FileEntry, mayDescend: Bool = true) {
        var flags: UInt8 = 0
        if entry.isDirectory { flags |= Self.directoryFlag }
        if entry.isPackage { flags |= Self.packageFlag }
        if entry.isDirectory && !entry.isPackage && mayDescend { flags |= Self.traversableFlag }
        if entry.displayName != nil { flags |= Self.hasDisplayNameFlag }
        items.append(store(entry.name, flags: flags))
        count += 1
        if let display = entry.displayName { items.append(store(display, flags: Self.displayNameFlag)) }
    }

    /// 存完以后去掉多预留的空间（数组按两倍增长，最多会空一半）。
    /// Array(bytes) 和 Array(bytes[...]) 都会直接共用原来的存储，从指针复制才会建一个刚好大小的新数组
    mutating func compact() {
        if bytes.capacity > bytes.count + 64 { bytes = bytes.withUnsafeBufferPointer { Array($0) } }
        if items.capacity > items.count + 4 { items = items.withUnsafeBufferPointer { Array($0) } }
    }

    static func name(at index: Int, bytes: UnsafeBufferPointer<UInt8>, items: UnsafeBufferPointer<Item>) -> String {
        let item = items[index]
        let start = Int(item.nameStart)
        return String(decoding: bytes[start ..< start + Int(item.nameLength)], as: UTF8.self)
    }

    static func displayName(at index: Int, bytes: UnsafeBufferPointer<UInt8>, items: UnsafeBufferPointer<Item>) -> String? {
        items[index].flags & hasDisplayNameFlag != 0 ? name(at: index + 1, bytes: bytes, items: items) : nil
    }

    /// 直接比较扫描时存好的小写字节，包含访达显示名。
    static func hasFullName(_ name: FileMatcher.Term, at index: Int,
                            bytes: UnsafeBufferPointer<UInt8>, items: UnsafeBufferPointer<Item>) -> Bool {
        func equals(_ item: Item) -> Bool {
            guard Int(item.lowerLength) == name.bytes.count else { return false }
            let start = Int(item.lowerStart)
            return bytes[start ..< start + name.bytes.count].elementsEqual(name.bytes)
        }
        let item = items[index]
        if equals(item) || (item.flags & hasDisplayNameFlag != 0 && equals(items[index + 1])) { return true }
        // 访达通常省略 .app；这个显示名没有重复存进索引。
        guard item.flags & packageFlag != 0, Int(item.stemLength) == name.bytes.count,
              Int(item.lowerLength) == name.bytes.count + 4 else { return false }
        let start = Int(item.lowerStart), stemEnd = start + name.bytes.count
        return bytes[stemEnd ..< stemEnd + 4].elementsEqual(".app".utf8) && bytes[start ..< stemEnd].elementsEqual(name.bytes)
    }

    func name(at index: Int) -> String {
        bytes.withUnsafeBufferPointer { bytesBuffer in
            items.withUnsafeBufferPointer { itemsBuffer in
                Self.name(at: index, bytes: bytesBuffer, items: itemsBuffer)
            }
        }
    }

    func displayName(at index: Int) -> String? {
        bytes.withUnsafeBufferPointer { bytesBuffer in
            items.withUnsafeBufferPointer { itemsBuffer in
                Self.displayName(at: index, bytes: bytesBuffer, items: itemsBuffer)
            }
        }
    }

    /// 直接比较扫描时存好的小写字节，包含访达显示名。
    func hasFullName(_ name: FileMatcher.Term, at index: Int) -> Bool {
        bytes.withUnsafeBufferPointer { bytesBuffer in
            items.withUnsafeBufferPointer { itemsBuffer in
                Self.hasFullName(name, at: index, bytes: bytesBuffer, items: itemsBuffer)
            }
        }
    }

    func isDirectory(at index: Int) -> Bool { items[index].flags & Self.directoryFlag != 0 }

    func isTraversable(at index: Int) -> Bool { items[index].flags & Self.traversableFlag != 0 }

    /// 外接盘没有单独的访达显示名。逐字节比较，大小写或 Unicode 拼写变化也要重新收录。
    func matchesDriveEntry(_ entry: FileEntry, at index: Int, mayDescend: Bool) -> Bool {
        guard index < items.count else { return false }
        let item = items[index]
        let flags = (entry.isDirectory ? Self.directoryFlag : 0) | (entry.isPackage ? Self.packageFlag : 0)
            | (mayDescend ? Self.traversableFlag : 0)
        let start = Int(item.nameStart)
        return item.flags == flags && bytes[start..<start + Int(item.nameLength)].elementsEqual(entry.name.utf8)
    }

    /// 这个名字是不是允许扫描的子文件夹
    func containsFolder(named name: String) -> Bool {
        index(ofName: name, requiring: Self.traversableFlag) != nil
    }

    /// 精确比较磁盘名字的原始字节，跳过仅用于搜索的访达显示名。
    func index(ofName name: String, requiring flags: UInt8 = 0) -> Int? {
        let target = Array(name.utf8)
        var i = 0
        while i < items.count {
            let item = items[i]
            if item.flags & flags == flags, Int(item.nameLength) == target.count {
                let start = Int(item.nameStart)
                if bytes[start ..< start + target.count].elementsEqual(target) { return i }
            }
            i += item.flags & Self.hasDisplayNameFlag != 0 ? 2 : 1
        }
        return nil
    }

    /// 每个文件（不含显示名字）的位置
    var indices: some Sequence<Int> {
        items.indices.lazy.filter { items[$0].flags & Self.displayNameFlag == 0 }
    }

    /// 零拷贝匹配核心，供 `FolderEntries` 与 `PartitionArena` 共用同一份打分和过滤逻辑。
    static func forEachMatch(
        _ terms: [FileMatcher.Term],
        bytes: UnsafeBufferPointer<UInt8>,
        items: UnsafeBufferPointer<Item>,
        namePairs: UInt64,
        hasPronunciations: Bool,
        depth: Int,
        folderTerms: [Bool] = [],
        filters: FileSearchFilters = .init(),
        allowEmpty: Bool = false,
        checkBloom: Bool = false,
        cancelCheckInterval: Int = 512,
        isCancelled: () -> Bool = { false },
        _ body: (Int, Double) -> Void
    ) {
        if checkBloom && folderTerms.isEmpty && filters.suffixes.isEmpty && terms.count == 1
            && !mightMatch(terms[0], namePairs: namePairs, hasPronunciations: hasPronunciations) {
            return
        }
        // 单独输入点号时只列点号开头的名字，避免把所有带扩展名的文件都列出来。
        let dotNamesOnly = terms.count == 1 && terms[0].bytes == [0x2E]
        let step = max(1, cancelCheckInterval)
        var i = 0
        // 调用方在目录之间检查取消；大目录或带元数据筛选时按更小步长检查。
        var nextCheck = step
        while i < items.count {
            if i >= nextCheck {
                if isCancelled() { return }
                nextCheck = i + step
            }
            let hasDisplay = items[i].flags & hasDisplayNameFlag != 0
            let index = i
            let item = items[index]
            let display = hasDisplay ? items[index + 1] : nil
            i += hasDisplay ? 2 : 1
            if dotNamesOnly && (item.nameLength == 0 || bytes[Int(item.nameStart)] != 0x2E) { continue }
            if !filters.isEmpty {
                func lower(_ value: Item) -> UnsafeBufferPointer<UInt8> {
                    let start = Int(value.lowerStart)
                    return UnsafeBufferPointer(rebasing: bytes[start ..< start + Int(value.lowerLength)])
                }
                guard filters.accepts(lower(item), display: display.map(lower),
                                      isDirectory: item.flags & directoryFlag != 0) else { continue }
            }
            if terms.isEmpty && (allowEmpty || !filters.isEmpty) { body(index, 1); continue }
            let score = FileMatcher.score(query: terms, item: item, display: display, in: bytes, depth: depth,
                                          folderTerms: folderTerms, matchedExtension: !filters.suffixes.isEmpty)
            if score > 0 { body(index, score) }
        }
    }

    /// 和查询匹配的文件，回调位置和得分。
    func forEachMatch(_ terms: [FileMatcher.Term], depth: Int, folderTerms: [Bool] = [], filters: FileSearchFilters = .init(), allowEmpty: Bool = false,
                      cancelCheckInterval: Int = 512, isCancelled: () -> Bool = { false }, _ body: (Int, Double) -> Void) {
        bytes.withUnsafeBufferPointer { bytesBuffer in
            items.withUnsafeBufferPointer { itemsBuffer in
                Self.forEachMatch(
                    terms,
                    bytes: bytesBuffer,
                    items: itemsBuffer,
                    namePairs: namePairs,
                    hasPronunciations: hasPronunciations,
                    depth: depth,
                    folderTerms: folderTerms,
                    filters: filters,
                    allowEmpty: allowEmpty,
                    cancelCheckInterval: cancelCheckInterval,
                    isCancelled: isCancelled,
                    body
                )
            }
        }
    }

    private mutating func store(_ text: String, flags: UInt8) -> Item {
        let limit = Int(UInt16.max)
        let name = Array(text.utf8.prefix(limit))
        let nameStart = bytes.count
        bytes.append(contentsOf: name)
        // 小写、合成形式（NFC）：名字可能是分解形式存的（“デ” 存成 “テ” 加浊点），输入法打出来的是合成形式
        let lower = Array(Self.matchForm(text, isASCII: !name.contains(where: { $0 >= 0x80 })).utf8.prefix(limit))
        namePairs |= Self.pairMask(lower)
        var lowerStart = nameStart
        if lower != name {
            lowerStart = bytes.count
            bytes.append(contentsOf: lower)
        }
        var stem = lower.count
        if let dot = lower.lastIndex(of: 0x2E), dot > 0 { stem = dot }
        var pinyinStart = 0, pinyinLength = 0
        if name.contains(where: { $0 >= 0x80 }) {
            hasPronunciations = true
            let pinyin = Self.encodePinyin(text).prefix(limit)
            pinyinStart = bytes.count
            pinyinLength = pinyin.count
            bytes.append(contentsOf: pinyin)
        }
        return Item(nameStart: UInt32(nameStart), lowerStart: UInt32(lowerStart), pinyinStart: UInt32(pinyinStart),
                    nameLength: UInt16(name.count), lowerLength: UInt16(lower.count), stemLength: UInt16(stem),
                    pinyinLength: UInt16(pinyinLength), flags: flags)
    }

    /// 比较用的形式：小写，非 ASCII 的再转成合成形式（NFC）
    static func matchForm(_ text: String, isASCII: Bool) -> String {
        isASCII ? text.lowercased() : text.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// 逐字的拼音，字之间用 0 隔开：汉字是拼音，ASCII 字符是它自己（小写），其他字符记成 0xFF（对不上任何 ASCII 查询）。
    static func encodePinyin(_ text: String) -> [UInt8] {
        let chars = Array(text.prefix(PinyinIndex.maxIndexedCharacters)).filter { !$0.isWhitespace }
        var out: [UInt8] = []
        for (position, syllable) in Pinyin.syllables(of: chars).enumerated() {
            if position > 0 { out.append(0) }
            if syllable.utf8.allSatisfy({ $0 < 0x80 }) {
                out.append(contentsOf: syllable.utf8)
            } else {
                out.append(0xFF)
            }
        }
        return out
    }
}

/// 一条搜索结果。
struct FileSearchResult: Identifiable, Equatable {
    enum NameRank: Int { case partial, exact, exactInFinder }

    let path: String
    /// 显示的名字（应用程序用访达里的名字）
    let name: String
    let isDirectory: Bool
    let score: Double
    /// 按内容搜到的：匹配处附近的一段文字
    var snippet: String? = nil
    /// 是否由正文搜索引擎命中（系统聚焦轻量模式下部分二进制格式不提取摘要，仍需归入正文结果区）
    var isContentMatch = false

    var nameRank: NameRank = .partial
    var canSearchInside = false
    var metadata: FileSearchMetadata? = nil
    var isHomophone = false

    var id: String { path }
    var fileURL: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }
}

/// 打分和排序。纯函数，方便测试。
enum FileMatcher {
    /// 一个搜索词和一个名字的匹配程度，0 表示不匹配。
    /// 全名一样 > 去掉扩展名后一样 > 开头一样 > 某个词的开头 > 名字里包含 > 拼音或首字母。
    static func score(term: Term, lower: UnsafeBufferPointer<UInt8>, stemLength: Int,
                      pinyin: UnsafeBufferPointer<UInt8>) -> Double {
        if lower.count == term.bytes.count && lower.elementsEqual(term.bytes) { return 100 }
        if let position = find(term.bytes, in: lower) {
            if position == 0 { return term.bytes.count == stemLength ? 95 : 80 }
            return isWordStart(lower, at: position) ? 60 : 40
        }
        if let pronunciation = term.pronunciation, !pinyin.isEmpty {
            var offset = 0
            while offset <= pinyin.count - pronunciation.count {
                let end = offset + pronunciation.count
                if (end == pinyin.count || pinyin[end] == 0), pinyin[offset..<end].elementsEqual(pronunciation) { return 28 }
                repeat { offset += 1 } while offset < pinyin.count && pinyin[offset - 1] != 0
            }
        } else if term.isASCII, !pinyin.isEmpty, PinyinIndex.syllableMatch(term.bytes, encoded: pinyin) {
            return 30
        }
        return 0
    }

    /// 文件名和显示的名字，取匹配得好的那个。
    private static func score(term: Term, item: FolderEntries.Item, display: FolderEntries.Item?,
                              in buffer: UnsafeBufferPointer<UInt8>) -> Double {
        func one(_ item: FolderEntries.Item) -> Double {
            let lower = UnsafeBufferPointer(rebasing: buffer[Int(item.lowerStart) ..< Int(item.lowerStart) + Int(item.lowerLength)])
            let pinyin = UnsafeBufferPointer(rebasing: buffer[Int(item.pinyinStart) ..< Int(item.pinyinStart) + Int(item.pinyinLength)])
            return score(term: term, lower: lower, stemLength: Int(item.stemLength), pinyin: pinyin)
        }
        let byName = one(item)
        guard let display else { return byName }
        return max(byName, one(display))
    }

    /// 整个查询（空格分开的几个词都要匹配）的得分，再加上类型、长度、深度的微调。0 表示不匹配。
    static func score(query terms: [Term], item: FolderEntries.Item, display: FolderEntries.Item?,
                      in buffer: UnsafeBufferPointer<UInt8>, depth: Int, folderTerms: [Bool], matchedExtension: Bool) -> Double {
        var total = 0.0
        var matchedName = matchedExtension
        for (i, term) in terms.enumerated() {
            let byName = score(term: term, item: item, display: display, in: buffer)
            if byName > 0 {
                matchedName = true
                total += byName
            } else if !folderTerms.isEmpty && folderTerms[i] {
                total += 15
            } else {
                return 0
            }
        }
        guard matchedName else { return 0 }
        let lower = UnsafeBufferPointer(rebasing: buffer[Int(item.lowerStart) ..< Int(item.lowerStart) + Int(item.lowerLength)])
        if item.flags & FolderEntries.packageFlag != 0 && lower.count > 4 && lower.suffix(4).elementsEqual(".app".utf8) {
            total += 8
        } else if item.flags & FolderEntries.directoryFlag != 0 {
            total += 2
        }
        // 名字的字数：数一下不是 UTF-8 后续字节的字节
        let characters = lower.reduce(0) { $1 & 0xC0 == 0x80 ? $0 : $0 + 1 }
        total -= Double(min(characters, 80)) * 0.05
        total -= Double(min(depth, 12)) * 0.4
        return total
    }

    /// 测试用：给一个文件打分
    static func score(query terms: [Term], entry: FileEntry, depth: Int) -> Double {
        let folder = FolderEntries([entry])
        var result = 0.0
        folder.forEachMatch(terms, depth: depth) { _, score in result = score }
        return result
    }

    struct Term {
        let text: String
        private(set) var bytes: [UInt8]
        let isASCII: Bool
        let namePairs: UInt64
        private(set) var pronunciation: [UInt8]?

        init(_ text: String, pronunciation: [UInt8]? = nil) {
            self.text = FolderEntries.matchForm(text, isASCII: text.utf8.allSatisfy { $0 < 0x80 })
            bytes = Array(self.text.utf8)
            namePairs = FolderEntries.pairMask(bytes)
            isASCII = bytes.allSatisfy { $0 < 0x80 }
            self.pronunciation = pronunciation
        }

        func workerCopy() -> Self {
            var copy = self
            copy.bytes = bytes.withUnsafeBufferPointer { Array($0) }
            copy.pronunciation = pronunciation?.withUnsafeBufferPointer { Array($0) }
            return copy
        }
    }

    static func terms(of query: String) -> [Term] {
        query.split(whereSeparator: { $0.isWhitespace }).map { Term(String($0)) }
    }

    /// 一次搜索。查询里带 /（或 Windows 的 \）就当成路径，例如 “art/gpt/style_reference.png”：
    /// 最后一段按名字搜，前面的文件夹对上得越多排得越前，对不上也照样列出名字对上的文件。
    /// 文件夹可以写访达里显示的名字（“桌面/…”）或 Windows 的叫法（“文档”“视频”）；“~/” 是个人文件夹；
    /// Windows 的盘符（“D:\”）去掉，旧硬盘上的路径照样找得到；两边的引号（Windows“复制为路径”会带上）和 file:// 去掉。
    struct Query {
        struct DirectoryInput {
            let folder: String
            /// 末尾的 / 明确要求列出子项。否则最后一段是本层的文件名。
            let listsChildren: Bool
        }

        let filters: FileSearchFilters
        let contentText: String
        let fullName: Term
        let isPlainName: Bool
        private let isLiteral: Bool
        let directoryInput: DirectoryInput?
        let terms: [Term]
        /// 路径里的文件夹，一段一段（比较用的形式），每段是能对上的写法（本来的、对应的真名）
        let folders: [Set<String>]
        /// 写的是完整路径（/ 开头）：存在的话直接放在最前面，没收录的位置（例如“资源库”里）也能打开
        let absolutePath: String?
        /// 带 / 但不像完整路径时，也可能是名字里的 /（访达把名字里的 : 显示成 /，例如“AC/DC”）：
        /// 整个查询再按名字搜一遍，取好的那个
        let nameTerms: [Term]?

        init(_ query: String) {
            var text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var literal = false
            // 只移除成对的外层引号，保留文件名末尾真正的撇号。
            if let first = text.first, let last = text.last, text.count >= 2,
               ["\"": "\"", "'": "'", "“": "”", "‘": "’"][String(first)] == String(last) {
                text = String(text.dropFirst().dropLast())
                literal = true
            }
            isPlainName = !text.contains("/") && !text.contains("\\")
            isLiteral = literal
            if isPlainName {
                let parsed = FileSearchFilters.parse(text, literal: literal)
                filters = parsed.filters
                contentText = parsed.words
                fullName = Term(parsed.words)
                directoryInput = nil
                (terms, folders, absolutePath, nameTerms) = (FileMatcher.terms(of: parsed.words), [], nil, nil)
                return
            }
            var endsInSlash = text.hasSuffix("/")
            if text.hasPrefix("file://"), let url = URL(string: text), url.isFileURL {
                text = url.path
                literal = true
                endsInSlash = url.hasDirectoryPath
            }
            let nativePath = text.hasPrefix("/") || text.hasPrefix("~/")
            if text.contains("/") {
                // Mac 的路径：\ 是终端里的转义（“My\ Project”）
                text = text.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            } else {
                // Windows 的路径；\\服务器\共享 是网络上的共享文件夹，接上以后在 /Volumes/共享 里
                text = text.replacingOccurrences(of: "\\", with: "/")
                if text.hasPrefix("//") {
                    let parts = text.split(separator: "/", omittingEmptySubsequences: true)
                    text = parts.count >= 2 ? "/Volumes/" + parts.dropFirst().joined(separator: "/") : text
                }
            }
            let looksAbsolute = text.hasPrefix("/") || text.hasPrefix("~")
            if text == "~" || text.hasPrefix("~/") { text = NSHomeDirectory() + text.dropFirst() }
            let chars = Array(text.prefix(3))
            if chars.count >= 2, chars[0].isASCII, chars[0].isLetter, chars[1] == ":", chars.count == 2 || chars[2] == "/" {
                text.removeFirst(2)
            }
            // 一段一段，去掉每段两边的空格（“桌面 / 塔防游戏”）和 “.”，“..” 回到上一层
            var parts: [String] = []
            for raw in text.split(separator: "/") {
                let part = raw.trimmingCharacters(in: .whitespaces)
                if part == ".." { _ = parts.popLast() } else if !part.isEmpty && part != "." { parts.append(part) }
            }
            let absolute = text.hasPrefix("/") ? "/" + parts.joined(separator: "/") : nil
            let parsed = FileSearchFilters.parse(parts.last ?? "", literal: literal || endsInSlash)
            filters = parsed.filters
            contentText = filters.isEmpty ? query : parsed.words
            absolutePath = filters.isEmpty ? absolute.flatMap { $0.count > 1 ? $0 : nil } : nil
            fullName = Term(parsed.words)
            if nativePath, let absolute {
                let folder = endsInSlash ? absolute : (absolute as NSString).deletingLastPathComponent
                directoryInput = DirectoryInput(folder: folder, listsChildren: endsInSlash)
            } else {
                directoryInput = nil
            }
            nameTerms = !filters.isEmpty || looksAbsolute || query.contains("\\") ? nil : FileMatcher.terms(of: text.replacingOccurrences(of: "/", with: ":"))
            terms = FileMatcher.terms(of: parsed.words)
            folders = parts.dropLast().map { part in
                let form = FolderEntries.matchForm(part, isASCII: part.utf8.allSatisfy { $0 < 0x80 })
                return Set([form] + (FileMatcher.folderAliases[form].map { [$0] } ?? []))
            }
        }

        func withHomophones() -> Self? {
            guard isPlainName, !isLiteral, terms.flatMap({ $0.text.filter(Pinyin.isHan) }).count >= 2 else { return nil }
            let spoken = terms.map { term -> Term in
                guard term.text.contains(where: Pinyin.isHan) else { return term }
                let encoded = FolderEntries.encodePinyin(term.text)
                guard !encoded.isEmpty, !encoded.contains(0xFF) else { return term }
                return Term(term.text, pronunciation: encoded)
            }
            guard spoken.contains(where: { $0.pronunciation != nil }) else { return nil }
            return Self(copying: self, terms: spoken)
        }

        /// 各个工作线程反复读取词的字节，独立存储避免在每条记录上争用同一引用计数。
        func workerCopy() -> Self {
            Self(copying: self, terms: terms.map { $0.workerCopy() })
        }

        private init(copying query: Self, terms: [Term]) {
            filters = query.filters
            contentText = query.contentText
            fullName = query.fullName
            isPlainName = query.isPlainName
            isLiteral = query.isLiteral
            directoryInput = query.directoryInput
            self.terms = terms
            folders = query.folders
            absolutePath = query.absolutePath
            nameTerms = query.nameTerms
        }

        /// 按文件所在的文件夹加的分：写的那几段连着对上，正好是这个文件夹 40、在它下面更深的地方 30；
        /// 没有连着对上时，对上几段给几分（最多 20）。没写文件夹时 0。
        func folderBonus(_ folder: String) -> Double {
            guard !folders.isEmpty else { return 0 }
            let parts = FolderEntries.matchForm(folder, isASCII: folder.utf8.allSatisfy { $0 < 0x80 })
                .split(separator: "/").map(String.init)
            let n = folders.count
            if parts.count >= n {
                for end in stride(from: parts.count, through: n, by: -1)
                where (0 ..< n).allSatisfy({ folders[$0].contains(parts[end - n + $0]) }) {
                    return end == parts.count ? 40 : 30
                }
            }
            let matched = folders.filter { forms in parts.contains { forms.contains($0) } }.count
            return 20 * Double(matched) / Double(n)
        }
    }

    /// 前一个字符是分隔符，这里算一个词的开头（“my-report” 里的 “report”）。
    private static func isWordStart(_ name: UnsafeBufferPointer<UInt8>, at position: Int) -> Bool {
        let previous = name[position - 1]
        if previous == 0x20 || previous == 0x2D || previous == 0x5F || previous == 0x2E || previous == 0x28 || previous == 0x5B {
            return true   // 空格 - _ . ( [
        }
        // 中文标点：U+3000–303F（、。「」【】《》）是 E3 80 xx，全角的 ！（）＿－ 等是 EF BC 81–8F
        guard position >= 3 else { return false }
        let lead = (name[position - 3], name[position - 2])
        return lead == (0xE3, 0x80) || (lead == (0xEF, 0xBC) && (0x81...0x8F).contains(previous))
    }

    /// 子串第一次出现的位置。
    static func find(_ needle: [UInt8], in haystack: UnsafeBufferPointer<UInt8>) -> Int? {
        let n = needle.count, h = haystack.count
        guard n > 0, n <= h else { return n == 0 ? 0 : nil }
        let first = needle[0]
        var i = 0
        while i <= h - n {
            if haystack[i] == first {
                var j = 1
                while j < n && haystack[i + j] == needle[j] { j += 1 }
                if j == n { return i }
            }
            i += 1
        }
        return nil
    }

    static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        haystack.withUnsafeBufferPointer { find(needle, in: $0) }
    }
}

/// 文件名索引（F1）：第一次扫描一遍，之后用 FSEvents 跟着文件变化更新。只存在内存里，不联网。
///
/// 搜索范围：个人文件夹（不含“资源库”）、应用程序、系统自带的应用程序、共享文件夹，以及外接硬盘。
/// 点号开头的用户文件也按名称收录；跳过系统杂项、应用包内部及工具缓存。
/// 外接硬盘可能很大、读起来很慢（例如 macOS 只读挂载的 NTFS 盘），放在第二轮后台扫，不耽误搜索。
/// NTFS 驱动（FSKit）查每个文件的属性很慢，而且一次只处理一个，所以外接硬盘只读目录（readdir），
/// 只给文件夹查隐藏标记，几块盘一起用几个线程扫：实测 6 万个文件从 10 秒降到 0.5 秒。
///
/// queue 合并扫描结果、处理 FSEvents。搜索在独立队列读取快照，状态在主线程发布。
final class FileIndex: ObservableObject {
    private static var sharedCreated = false
    static let shared: FileIndex = {
        sharedCreated = true
        return FileIndex(mainCache: LocalIndexCache(), idleUnloadInterval: 600)
    }()
    static var isSharedInstantiated: Bool { sharedCreated }

    @Published private(set) var fileCount = 0
    /// 第一轮（个人文件夹、应用程序）还没扫完
    @Published private(set) var isIndexing = false
    /// 正在从本地磁盘快照恢复主盘索引（几乎瞬间完成，UI 不显示“正在建立索引”等待提示）
    @Published private(set) var isRestoringMainCache = false
    /// 第二轮：正在扫描外接硬盘
    @Published private(set) var isScanningDrives = false
    @Published private(set) var lastIndexed: Date?
    /// 没有权限读的文件夹（例如用户在系统询问时点了“不允许”的“桌面”）
    @Published private(set) var deniedFolders: [String] = []
    @Published private(set) var locationStatuses: [UUID: FileSearchLocationStatus] = [:]

    /// 是否包括外接硬盘。改了之后要重新建立索引才生效。只在主线程上改。
    var includeExternalDrives = true

    /// 文件内容索引（F2）。扫描完、文件有变化时，把要读内容的文件交给它。只在 queue 上读写，用 setContentIndex 设置
    private var contentIndex: ContentIndex?
    /// 这次要扫描的位置（包括还没扫到的外接硬盘），只在 queue 上读写
    private var plannedRoots: [String] = []

    private let queue: DispatchQueue
    private let scanQueue = DispatchQueue(label: "PrismKit.FileIndex.scan", qos: .utility)
    private let watchQueue = DispatchQueue(label: "PrismKit.FileIndex.watches", qos: .utility)
    private let driveQueue = DispatchQueue(label: "PrismKit.FileIndex.drives", qos: .background)
    private let driveCacheQueue = DispatchQueue(label: "PrismKit.FileIndex.driveCache", qos: .background)
    private let networkQueue = DispatchQueue(label: "PrismKit.FileIndex.network", qos: .utility, attributes: .concurrent)
    private let temporaryNetworkSearchQueue = DispatchQueue(label: "PrismKit.FileIndex.networkSearch", qos: .utility)

    /// 以下只在 queue 上读写
    /// 文件夹路径 → 里面的文件
    private var folders = IndexedFolders()
    /// 这次扫描的位置（判断 FSEvents 的变化在不在范围里时用）
    private var scannedRoots: [String] = []
    /// 第几次建立索引。重新建立后，上一次还没扫完的结果作废
    private var activeGeneration = 0
    /// 正在扫描、还没并进索引的位置。这期间这些位置下的变化先记下来，扫完再处理，免得漏掉或被扫描结果盖掉
    private var pendingRoots: [String] = []
    private var deferredChanges: [String: Bool] = [:]
    private var pendingLocalChanges: [String: Bool] = [:]
    private var pendingLocalFlushWork: DispatchWorkItem?
    private var pendingDriveChanges = FileIndexChanges()
    private var driveIdentities: [String: DriveIdentity] = [:]
    private var dirtyDriveRoots: Set<String> = []
    private var driveCacheFlushWork: DispatchWorkItem?
    /// 外接盘增量变更后延迟落盘，避免频繁重写大卷缓存；未落盘前依赖上次快照的 eventID 重放。
    private static let driveCacheFlushDebounce: TimeInterval = 60.0
    /// 主盘快照持久化状态（仅在 queue 上读写）。
    private var mainSnapshotDirty = false
    private var mainCacheRoots: [String] = []
    private var mainDeniedFolders: [String] = []
    private var mainDeniedPaths: [String] = []
    private var appliedLocalMaxEventID: UInt64 = 0
    private var pendingLocalMinEventID: UInt64?
    private var pendingLocalMaxEventID: UInt64 = 0
    private var mainCacheFlushWork: DispatchWorkItem?
    private static let mainCacheFlushDebounce: TimeInterval = 300.0
    private let mainCacheClearEpoch = Locked(0)
    private var mainReconciling = false
    /// 后台收起面板时合并本地目录事件：仅本地内容索引开启时每 15 秒同步一次，纯文件名/Spotlight 模式等到下次打开面板再冲刷，减少后台唤醒。
    private static let backgroundLocalDebounce: TimeInterval = 15.0
    /// 搜索面板是否处于显示状态（主线程写，索引队列读）。
    private let isPanelActive = Locked(false)
    /// 是否正在使用本地 SQLite 内容索引（queue 上读写）。
    private let hasLocalContentIndex = Locked(false)
    /// 睡眠、息屏或锁屏时暂存本地目录变化，醒来后统一合并刷新。
    private let isBackgroundPaused = Locked(false)
    /// 搜索只读一次快照，避免匹配和后台索引更新互相占住队列。
    private let searchQueue = DispatchQueue(label: "PrismKit.FileIndex.search", qos: .userInitiated)
    /// 仅在 searchQueue 上缓存已读过的直系子项。事件发布新快照时也会重新核对。
    private var recentListings: [String: (stamp: DirectoryStamp, indexed: FolderEntries, listing: FolderEntries)] = [:]
    private var finderTitleMatches: (title: String, setID: UUID, revisions: [UInt64], paths: [[String]])?
    /// 查询先看到了索引之外的变化。文件事件到达后要核对已经显示的结果。
    private let pendingRecentFolders = Locked(Set<String>())

    /// 文件名查询读取最近发布的完整批次。文件系统事件可能花几秒读盘，不能占住查询入口。
    private struct SearchSnapshot {
        var generation = 0
        var localRoots: [String] = []
        var folders = IndexedFolders()
        var network: [UUID: NetworkSearchSnapshot] = [:]
        var routes: [(location: FileSearchLocation, mounted: String?)] = []
        var failedShares: Set<UUID> = []
    }
    private let searchable = Locked(SearchSnapshot())

    /// Stream 持有回调上下文。晚到的回调通过弱引用访问索引，关停后不会访问已释放的对象。
    private final class WatchContext {
        weak var index: FileIndex?
        init(_ index: FileIndex) { self.index = index }
    }

    /// 只在 watchQueue 上启动、冲刷及关闭，回调由索引队列处理。
    private var localStreams: [FSEventStreamRef] = []
    private var externalStreamsByRoot: [String: FSEventStreamRef] = [:]

    /// 以下只在主线程上读写
    private var generation = 0
    private var started = false
    var isStarted: Bool { started }
    private let idleUnloadInterval: TimeInterval?
    private var idleUnloadWork: DispatchWorkItem?
    private var asleep = false
    private var screenAsleep = false
    private var screenLocked = false
    private var suspended: Bool { asleep || screenAsleep || screenLocked }
    private var activeDriveScans = 0
    private let driveRootTokens = Locked<(next: Int, byRoot: [String: Int])>((0, [:]))
    private var volumeObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    /// 这次扫描的外接硬盘
    private var currentDrives: [String] = []
    private var indexedLocations: [FileSearchLocation] = []
    private var networkPaths: [UUID: String] = [:]
    private var networkJobs: [UUID: Locked<Bool>] = [:]
    private var networkPoll: Timer?

    private let mainRoots: [String]
    private let recentFolders: [String]
    private let externalRoots: () -> [String]
    private let mountedVolumes: () -> [SearchVolume]
    private let driveCache: DriveIndexCache?
    private let driveIdentity: (String) -> DriveIdentity?
    private let mainCache: LocalIndexCache?
    private let mainIdentity: (String) -> LocalIndexIdentity

    init(mainRoots: [String] = FileIndex.defaultRoots, mountedVolumes: @escaping () -> [SearchVolume] = SearchVolume.mounted,
         externalRoots: @escaping () -> [String] = FileIndex.driveRoots,
         recentFolders: [String] = FileIndex.defaultRecentFolders,
         indexQueue: DispatchQueue = DispatchQueue(label: "PrismKit.FileIndex", qos: .utility),
         driveCache: DriveIndexCache? = DriveIndexCache(),
         driveIdentity: @escaping (String) -> DriveIdentity? = DriveIdentity.current(for:),
         mainCache: LocalIndexCache? = nil,
         mainIdentity: @escaping (String) -> LocalIndexIdentity = LocalIndexIdentity.current(for:),
         idleUnloadInterval: TimeInterval? = nil) {
        queue = indexQueue
        self.externalRoots = externalRoots
        self.mainRoots = mainRoots
        self.recentFolders = recentFolders
        self.mountedVolumes = mountedVolumes
        self.driveCache = driveCache
        self.driveIdentity = driveIdentity
        self.mainCache = mainCache
        self.mainIdentity = mainIdentity
        self.idleUnloadInterval = idleUnloadInterval
    }

    deinit {
        idleUnloadWork?.cancel()
        volumeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        networkPoll?.invalidate()
        networkJobs.values.forEach { $0.set(true) }
        let existing = localStreams + Array(externalStreamsByRoot.values)
        if !existing.isEmpty {
            watchQueue.async {
                for stream in existing {
                    FSEventStreamStop(stream)
                    FSEventStreamInvalidate(stream)
                    FSEventStreamRelease(stream)
                }
            }
        }
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    private static let defaultRecentFolders = ["Desktop", "Documents", "Downloads"].map { home + "/" + $0 }

    /// 第一轮扫描的位置。Safari 的真身在 Cryptexes 里，“应用程序”里只有一个带隐藏标记的替身
    private static let defaultRoots = [
        home, "/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications", "/Users/Shared",
    ]

    /// 判断挂载点是不是虚拟磁盘映像（.dmg 等）：安装包挂载时不该触发整盘扫描。
    private static func isDiskImage(mountPath: String) -> Bool {
        var info = statfs()
        guard statfs(mountPath, &info) == 0 else { return false }
        let device = withUnsafePointer(to: info.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard device.hasPrefix("/dev/") else { return false }
        let bsdName = String(device.dropFirst(5))
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return false }
        var service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        while service != 0 {
            let current = service
            if IOObjectConformsTo(current, "IOHDIXHDDrive") != 0
                || IOObjectConformsTo(current, "AppleDiskImageDevice") != 0 {
                IOObjectRelease(current)
                return true
            }
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard status == KERN_SUCCESS else { break }
            service = parent
        }
        return false
    }

    /// 外接硬盘（本地的、在访达里能看到的，不含系统盘和临时挂载的 .dmg 映像）
    private static func driveRoots() -> [String] {
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsLocalKey, .volumeIsBrowsableKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let local = Set(SearchVolume.mounted().lazy.filter(\.isLocal).map(\.path))
        return volumes.compactMap { volume in
            guard local.contains(volume.path), let values = try? volume.resourceValues(forKeys: Set(keys)),
                  values.volumeIsRootFileSystem != true, values.volumeIsLocal == true, values.volumeIsBrowsable == true,
                  volume.path.hasPrefix("/Volumes/"), !Self.isDiskImage(mountPath: volume.path)
            else { return nil }
            return volume.path
        }.sorted()
    }

    func setIndexedLocations(_ locations: [FileSearchLocation]) {
        guard indexedLocations != locations else { return }
        let localsChanged = indexedLocations.filter { $0.share == nil } != locations.filter { $0.share == nil }
        indexedLocations = locations
        guard started else { return }
        if localsChanged { rebuild() }
        pollNetworkLocations()
    }

    func makeLocation(for path: String) -> FileSearchLocation? {
        FileSearchLocation(path: path, mounts: mountedVolumes())
    }

    /// 开始建立索引并跟踪变化。已经开始过就不再重复。只在主线程上调用。
    func start(ignoreDriveCache: Bool = false) {
        idleUnloadWork?.cancel()
        idleUnloadWork = nil
        guard !started else { return }
        started = true
        asleep = false
        screenAsleep = false
        screenLocked = false
        isBackgroundPaused.set(false)
        rebuild(ignoreDriveCache: ignoreDriveCache)
        pollNetworkLocations()
        // 接上或拔掉外接硬盘时只增量增删变化的那块盘，不重扫整个个人文件夹。
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            self.volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.started else { return }
                self.pollNetworkLocations()
                if self.includeExternalDrives || self.indexedLocations.contains(where: { $0.share == nil && $0.path.hasPrefix("/Volumes/") }) {
                    self.reconcileDrives()
                }
            })
        }
        volumeObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setSuspendedFlag { $0.asleep = true }
        })
        volumeObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setSuspendedFlag { $0.asleep = false }
        })
        volumeObservers.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setSuspendedFlag { $0.screenAsleep = true }
        })
        volumeObservers.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setSuspendedFlag { $0.screenAsleep = false }
        })
        let distributed = DistributedNotificationCenter.default()
        distributedObservers.append(distributed.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.setSuspendedFlag { $0.screenLocked = true }
        })
        distributedObservers.append(distributed.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.setSuspendedFlag { $0.screenLocked = false }
        })
    }

    private func setSuspendedFlag(_ update: (FileIndex) -> Void) {
        guard started else { return }
        let wasSuspended = suspended
        update(self)
        let nowSuspended = suspended
        guard wasSuspended != nowSuspended else { return }
        isBackgroundPaused.set(nowSuspended)
        if nowSuspended {
            networkPoll?.invalidate()
            networkPoll = nil
        } else {
            flushPendingLocalChanges()
            pollNetworkLocations()
            if includeExternalDrives || indexedLocations.contains(where: { $0.share == nil && $0.path.hasPrefix("/Volumes/") }) {
                reconcileDrives()
            }
        }
    }

    /// 面板打开时立即冲刷 FSEvents 与合并中的本地变化；收起后清理瞬态查询缓存并在闲置后按需卸载索引，降低常驻内存与 CPU 唤醒。
    func setPanelVisible(_ visible: Bool) {
        let changed = isPanelActive.update { old in
            guard old != visible else { return false }
            old = visible
            return true
        }
        idleUnloadWork?.cancel()
        idleUnloadWork = nil
        if visible {
            guard changed, started else { return }
            watchQueue.async {
                for stream in self.localStreams { FSEventStreamFlushAsync(stream) }
            }
            flushPendingLocalChanges()
        } else if changed {
            releaseTransientSearchCaches()
            if let interval = idleUnloadInterval, interval > 0, started {
                let gen = generation
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.isPanelActive.get(), self.generation == gen else { return }
                    self.stop(clearDriveCache: false)
                    self.contentIndex?.releaseSearchMemory()
                }
                idleUnloadWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
            }
        }
    }

    /// 清理搜索队列里的目录瞬态缓存，不停止主索引。
    func releaseTransientSearchCaches() {
        searchQueue.async {
            self.recentListings.removeAll()
            self.finderTitleMatches = nil
            self.pendingRecentFolders.set([])
        }
    }

    /// 闲置或内存紧张时若搜索框未打开，卸载内存索引（保留外接盘磁盘缓存以便下次按需重建）。
    func releaseIdleMemory() {
        releaseTransientSearchCaches()
        guard started, !isPanelActive.get() else { return }
        stop(clearDriveCache: false)
    }

    private func flushPendingLocalChanges() {
        let gen = generation
        queue.async {
            guard self.activeGeneration == gen else { return }
            self.applyPendingLocalChanges()
        }
    }

    /// 停止并清空，释放内存。关闭文件搜索时可一并清理磁盘缓存；闲置卸载默认保留主盘与外接盘缓存以便秒级恢复。
    func stop(clearDriveCache: Bool = false, clearMainCache: Bool = false) {
        idleUnloadWork?.cancel()
        idleUnloadWork = nil
        if clearDriveCache { self.clearDriveCache() }
        if clearMainCache { self.clearMainCache() }
        guard started else { return }
        started = false
        asleep = false
        screenAsleep = false
        screenLocked = false
        isBackgroundPaused.set(false)
        activeDriveScans = 0
        generation += 1
        let gen = generation
        searchable.set(SearchSnapshot(generation: gen))
        searchQueue.async {
            self.recentListings.removeAll()
            self.finderTitleMatches = nil
            self.pendingRecentFolders.set([])
        }
        watchQueue.async { self.stopWatching() }
        volumeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        volumeObservers = []
        distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        distributedObservers = []
        networkPoll?.invalidate()
        networkPoll = nil
        networkJobs.values.forEach { $0.set(true) }
        networkJobs.removeAll()
        networkPaths = [:]
        locationStatuses = [:]
        let identity = mainIdentity(mainRoots.first ?? Self.home)
        queue.async {
            self.activeGeneration = gen
            if !clearMainCache, let cache = self.mainCache, self.mainSnapshotDirty, !self.mainCacheRoots.isEmpty {
                let subset = self.extractMainFolders()
                let eventID = self.safeMainSnapshotEventID()
                let roots = self.mainCacheRoots
                let denied = self.mainDeniedFolders
                let deniedPaths = self.mainDeniedPaths
                let clearEpoch = self.mainCacheClearEpoch.get()
                self.enqueueMainCacheSave(
                    cache: cache, roots: roots, identity: identity, eventID: eventID,
                    folders: subset, deniedFolders: denied, deniedPaths: deniedPaths, clearEpoch: clearEpoch
                )
            }
            self.folders = IndexedFolders()
            self.scannedRoots = []
            self.pendingRoots = []
            self.deferredChanges = [:]
            self.pendingLocalFlushWork?.cancel()
            self.pendingLocalFlushWork = nil
            self.pendingLocalChanges = [:]
            self.pendingDriveChanges = FileIndexChanges()
            self.driveIdentities = [:]
            self.dirtyDriveRoots = []
            self.driveCacheFlushWork?.cancel()
            self.driveCacheFlushWork = nil
            self.mainSnapshotDirty = false
            self.mainCacheFlushWork?.cancel()
            self.mainCacheFlushWork = nil
            self.mainCacheRoots = []
            self.mainDeniedFolders = []
            self.mainDeniedPaths = []
            self.pendingLocalMinEventID = nil
            self.pendingLocalMaxEventID = 0
            self.appliedLocalMaxEventID = 0
            self.mainReconciling = false
            self.plannedRoots = []
            malloc_zone_pressure_relief(nil, 0)
        }
        fileCount = 0
        isIndexing = false
        isRestoringMainCache = false
        isScanningDrives = false
        lastIndexed = nil
        deniedFolders = []
    }

    /// 清理所有外接硬盘磁盘缓存文件。
    func clearDriveCache() {
        guard let cache = driveCache else { return }
        driveCacheQueue.async { cache.clearAll() }
    }

    /// 清理本机主盘磁盘快照文件。
    func clearMainCache() {
        mainCacheClearEpoch.update { $0 &+= 1 }
        guard let cache = mainCache else { return }
        driveCacheQueue.async { cache.clear() }
    }

    /// 退出前取消延迟落盘并把较小的脏外接盘及本机主盘快照快速落盘；超大外接盘依赖已落盘快照 + 下次启动 FSEvents 追赶，不阻塞退出。
    func prepareForQuit() {
        let driveCache = self.driveCache
        let mainCache = self.mainCache
        guard driveCache != nil || mainCache != nil else { return }
        let deadline = Date().addingTimeInterval(0.6)
        var driveSnapshots: [(root: String, identity: DriveIdentity, folders: [String: FolderEntries])] = []
        var mainSnapshot: (roots: [String], eventID: UInt64, folders: [String: FolderEntries], denied: [String], deniedPaths: [String])?
        queue.sync {
            self.driveCacheFlushWork?.cancel()
            self.driveCacheFlushWork = nil
            self.mainCacheFlushWork?.cancel()
            self.mainCacheFlushWork = nil
            if driveCache != nil {
                let dirty = self.dirtyDriveRoots
                self.dirtyDriveRoots.removeAll()
                for root in dirty {
                    guard let identity = self.driveIdentities[root] else { continue }
                    let subset = self.extractDriveFolders(under: root)
                    // 超过 5 万文件的大盘不在退出主线程同步重写，避免卡住退出；已有磁盘快照会在下次启动由 FSEvents 补齐增量。
                    let count = subset.values.reduce(0) { $0 + $1.count }
                    if count <= 50_000 {
                        driveSnapshots.append((root, identity, subset))
                    }
                }
            }
            if mainCache != nil, self.mainSnapshotDirty, !self.mainCacheRoots.isEmpty {
                let subset = self.extractMainFolders()
                let eventID = self.safeMainSnapshotEventID()
                mainSnapshot = (self.mainCacheRoots, eventID, subset, self.mainDeniedFolders, self.mainDeniedPaths)
                self.mainSnapshotDirty = false
            }
        }
        guard !driveSnapshots.isEmpty || mainSnapshot != nil else { return }
        let eventIDs = watchQueue.sync { self.latestExternalEventIDs() }
        let fallbackEventID = FSEventsGetCurrentEventId()
        let group = DispatchGroup()
        if let cache = driveCache {
            for item in driveSnapshots {
                group.enter()
                let eventID = eventIDs[item.root] ?? fallbackEventID
                driveCacheQueue.async {
                    cache.save(root: item.root, identity: item.identity, eventID: eventID, folders: item.folders)
                    group.leave()
                }
            }
        }
        if let cache = mainCache, let main = mainSnapshot {
            let identity = mainIdentity(mainRoots.first ?? Self.home)
            let clearEpoch = mainCacheClearEpoch.get()
            group.enter()
            driveCacheQueue.async {
                cache.save(
                    roots: main.roots, identity: identity, eventID: main.eventID,
                    folders: main.folders, deniedFolders: main.denied, deniedPaths: main.deniedPaths,
                    isCancelled: { self.mainCacheClearEpoch.get() != clearEpoch }
                )
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow))
    }

    private func assignDriveToken(for roots: [String]) -> Int {
        driveRootTokens.update { state in
            state.next &+= 1
            let token = state.next
            for root in roots { state.byRoot[root] = token }
            return token
        }
    }

    private func revokeDriveTokens(under removedRoots: [String]) {
        guard !removedRoots.isEmpty else { return }
        driveRootTokens.update { state in
            for key in Array(state.byRoot.keys) where removedRoots.contains(where: { SearchVolume.contains(key, under: $0) }) {
                state.byRoot.removeValue(forKey: key)
            }
        }
    }

    private func activeDriveRoots(_ roots: [String], token: Int) -> [String] {
        driveRootTokens.withLock { state in
            roots.filter { state.byRoot[$0] == token }
        }
    }

    /// 接上或拔掉外接硬盘时只增删对应外接盘，不重扫个人文件夹和应用程序。
    private func reconcileDrives() {
        let newVolumes = includeExternalDrives ? externalRoots() : []
        let locals = indexedLocations.filter { $0.share == nil }
        let configured = Self.uniquePaths(self.mainRoots + locals.map(\.path))
        let mountedExplicit = configured.filter { path in
            newVolumes.contains { SearchVolume.contains(path, under: $0) }
                || (path.hasPrefix("/Volumes/") && FileManager.default.fileExists(atPath: path))
        }
        let allNewDrives = Self.uniquePaths(newVolumes + mountedExplicit)
        guard allNewDrives != currentDrives else { return }
        // 主盘初扫还没完成时直接重扫，保持状态简单一致。
        guard !isIndexing, lastIndexed != nil else { rebuild(); return }
        let oldDrives = currentDrives
        currentDrives = allNewDrives
        func isVolumePath(_ path: String) -> Bool {
            path.hasPrefix("/Volumes/") || newVolumes.contains { SearchVolume.contains(path, under: $0) }
        }
        let addedRoots = allNewDrives.filter { !oldDrives.contains($0) }
        let removedRoots = oldDrives.filter { !allNewDrives.contains($0) }
        let addedLocations = locals.filter { loc in addedRoots.contains { SearchVolume.contains(loc.path, under: $0) } }
        let removedLocations = locals.filter { loc in removedRoots.contains { SearchVolume.contains(loc.path, under: $0) } }
        revokeDriveTokens(under: removedRoots)
        let driveToken = addedRoots.isEmpty ? 0 : assignDriveToken(for: addedRoots)
        let gen = generation
        let mainRoots = configured.filter { !isVolumePath($0) }
        let allRoots = Self.uniquePaths(mainRoots + allNewDrives)
        searchable.update {
            $0.localRoots = allRoots
        }
        if !removedLocations.isEmpty { updateLocalStatuses(removedLocations, available: []) }
        if !addedLocations.isEmpty { updateLocalStatuses(addedLocations, available: nil) }
        if !addedRoots.isEmpty {
            activeDriveScans += 1
            isScanningDrives = true
        }
        queue.async {
            guard self.activeGeneration == gen else { return }
            self.plannedRoots = allRoots
            self.contentIndex?.setSearchRoots(allRoots)
            if !removedRoots.isEmpty {
                self.scannedRoots.removeAll { r in removedRoots.contains { SearchVolume.contains(r, under: $0) } }
                self.pendingRoots.removeAll { r in removedRoots.contains { SearchVolume.contains(r, under: $0) } }
                for root in removedRoots {
                    self.driveIdentities[root] = nil
                    self.dirtyDriveRoots.remove(root)
                }
                let removedFolders = self.folders.paths { pathBytes in
                    let folder = String(decoding: pathBytes, as: UTF8.self)
                    return removedRoots.contains { SearchVolume.contains(folder, under: $0) }
                }
                for folder in removedFolders { self.folders[folder] = nil }
                let removedAny = !removedFolders.isEmpty
                if removedAny { self.publishCount() }
            }
            if !addedRoots.isEmpty {
                self.pendingRoots.append(contentsOf: addedRoots.filter { !self.pendingRoots.contains($0) })
            }
            let watchExternal = allNewDrives.filter { $0.hasPrefix("/Volumes/") }
            let unvisited = Set(self.folders.paths { pathBytes in
                let path = String(decoding: pathBytes, as: UTF8.self)
                return addedRoots.contains { SearchVolume.contains(path, under: $0) }
            })
            self.watchQueue.async {
                guard self.isCurrentScan(gen) else { return }
                self.restartExternalWatching(watchExternal)
                guard !addedRoots.isEmpty else { return }
                self.driveQueue.async {
                    self.scanDrives(addedRoots, unvisited: unvisited, locations: addedLocations, generation: gen, driveToken: driveToken, useCache: true)
                }
            }
        }
    }

    /// 若尚未启动则按需启动并建立索引，否则重建现有索引。
    func rebuildOrStart(ignoreDriveCache: Bool = false) {
        if !started {
            start(ignoreDriveCache: ignoreDriveCache)
        } else {
            rebuild(ignoreDriveCache: ignoreDriveCache)
        }
    }

    /// 重新扫描一遍：先恢复主盘磁盘快照（若有）或并行扫盘，再在后台加载/扫描外接硬盘。只在主线程上调用。
    /// `ignoreDriveCache` 为 true 时（用户手动点“重新建立索引”）同时跳过主盘与外接盘缓存，强制全盘重扫并刷新磁盘缓存。
    func rebuild(ignoreDriveCache: Bool = false) {
        generation += 1
        let gen = generation
        let locals = indexedLocations.filter { $0.share == nil }
        let configured = Self.uniquePaths(self.mainRoots + locals.map(\.path))
        let volumes = includeExternalDrives ? externalRoots() : []
        func onDrive(_ path: String) -> Bool {
            path.hasPrefix("/Volumes/") || volumes.contains { SearchVolume.contains(path, under: $0) }
        }
        let mainRoots = configured.filter { !onDrive($0) }
        let mountedExplicit = configured.filter { path in
            volumes.contains { SearchVolume.contains(path, under: $0) }
                || (path.hasPrefix("/Volumes/") && FileManager.default.fileExists(atPath: path))
        }
        let drives = Self.uniquePaths(volumes + mountedExplicit)
        let mainLocations = locals.filter { !onDrive($0.path) }
        let driveLocations = locals.filter { onDrive($0.path) }
        searchable.update {
            $0.generation = gen
            $0.localRoots = Self.uniquePaths(mainRoots + drives)
        }
        currentDrives = drives
        driveRootTokens.update { $0.byRoot.removeAll() }
        let driveToken = drives.isEmpty ? 0 : assignDriveToken(for: drives)
        updateLocalStatuses(locals, available: nil)
        let isFirstScan = lastIndexed == nil
        let sortedMainRoots = Self.uniquePaths(mainRoots).sorted()
        let useMainCache = !ignoreDriveCache && isFirstScan && !sortedMainRoots.isEmpty && mainCache?.hasSnapshot() == true
        isIndexing = true
        isRestoringMainCache = useMainCache
        activeDriveScans = drives.isEmpty ? 0 : 1
        isScanningDrives = !drives.isEmpty
        let keepDrives = includeExternalDrives
        queue.async {
            self.activeGeneration = gen
            let roots = mainRoots + drives
            let retired = self.plannedRoots.filter { old in !roots.contains { SearchVolume.contains(old, under: $0) } }
            self.plannedRoots = roots
            self.pendingRoots = roots
            self.deferredChanges = [:]
            self.pendingLocalFlushWork?.cancel()
            self.pendingLocalFlushWork = nil
            self.pendingLocalChanges = [:]
            self.pendingLocalMinEventID = nil
            self.pendingLocalMaxEventID = 0
            self.pendingDriveChanges = FileIndexChanges()
            self.mainCacheFlushWork?.cancel()
            self.mainCacheFlushWork = nil
            self.mainSnapshotDirty = false
            self.mainReconciling = false
            self.contentIndex?.setSearchRoots(roots)
            if !retired.isEmpty {
                let toRemove = self.folders.paths { pathBytes in
                    let folder = String(decoding: pathBytes, as: UTF8.self)
                    return !roots.contains { SearchVolume.contains(folder, under: $0) }
                }
                for folder in toRemove { self.folders[folder] = nil }
                self.publishCount()
            }
            // 关掉了“包括外接硬盘”时，内容索引里外接硬盘上的文件也去掉；只是拔掉了的留着，插回来不用重新读
            self.contentIndex?.prune(keeping: configured + (keepDrives ? ["/Volumes"] : []))
        }
        let workQoS: DispatchQoS = useMainCache ? .userInitiated : .utility
        scanQueue.async(qos: workQoS) {
            let begin = Date()
            let cancelled = { !self.isCurrentScan(gen) }
            if useMainCache, let cache = self.mainCache,
               let snapshot = cache.load(expectedRoots: sortedMainRoots, isCancelled: cancelled) {
                guard !cancelled() else { return }
                let currentIdentity = self.mainIdentity(mainRoots.first ?? Self.home)
                let currentEventID = FSEventsGetCurrentEventId()
                let resumableID = currentIdentity.resumableEventID(from: snapshot.header, currentEventID: currentEventID)
                let needsFullReconcile = (resumableID == nil) || (snapshot.header.preferredLanguage != currentIdentity.preferredLanguage)
                var unvisitedDrives = Set<String>()
                self.queue.sync {
                    guard self.isCurrentScan(gen) else { return }
                    let drivePaths = self.folders.paths { pathBytes in
                        let path = String(decoding: pathBytes, as: UTF8.self)
                        return drives.contains { SearchVolume.contains(path, under: $0) }
                    }
                    unvisitedDrives.formUnion(drivePaths)
                    self.folders = IndexedFolders(snapshot.folders)
                    self.scannedRoots = mainRoots
                    self.pendingRoots.removeAll { mainRoots.contains($0) }
                    self.mainCacheRoots = sortedMainRoots
                    self.mainDeniedFolders = snapshot.header.deniedFolders
                    self.mainDeniedPaths = snapshot.header.deniedPaths
                    self.appliedLocalMaxEventID = snapshot.header.eventID
                    self.pendingLocalMinEventID = nil
                    self.pendingLocalMaxEventID = 0
                    self.mainSnapshotDirty = false
                    let available = Set(mainLocations.lazy.map(\.path).filter { snapshot.folders[$0] != nil })
                    self.publishCount { _ in
                        self.isIndexing = false
                        self.isRestoringMainCache = false
                        self.lastIndexed = Date()
                        self.deniedFolders = snapshot.header.deniedFolders
                        self.updateLocalStatuses(mainLocations, available: available)
                    }
                    self.contentIndex?.syncIfEmpty(folders: snapshot.folders)
                    malloc_zone_pressure_relief(nil, 0)
                }
                guard !cancelled() else { return }
                let localSince = (needsFullReconcile ? nil : resumableID) ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
                self.watchQueue.sync {
                    guard self.isCurrentScan(gen) else { return }
                    self.restartWatching(mainRoots + drives, localSinceWhen: localSince)
                }
                Log.app.notice("文件索引：从缓存恢复 \(snapshot.header.fileCount, privacy: .public) 个（全量核对：\(needsFullReconcile, privacy: .public)），用时 \(Date().timeIntervalSince(begin), format: .fixed(precision: 2), privacy: .public) 秒")
                if !drives.isEmpty {
                    self.driveQueue.async {
                        self.scanDrives(drives, unvisited: unvisitedDrives, locations: driveLocations, generation: gen, driveToken: driveToken, useCache: true)
                    }
                }
                if needsFullReconcile {
                    self.reconcileMainRootsInBackground(mainRoots: mainRoots, mainLocations: mainLocations, generation: gen)
                } else {
                    self.verifySystemAndDeniedAfterRestore(
                        mainRoots: mainRoots,
                        deniedPaths: snapshot.header.deniedPaths,
                        generation: gen
                    )
                }
                return
            }

            if useMainCache {
                DispatchQueue.main.async {
                    guard self.generation == gen else { return }
                    self.isRestoringMainCache = false
                }
            }

            let scanStartEventID = FSEventsGetCurrentEventId()
            self.watchQueue.sync {
                if self.isCurrentScan(gen) { self.restartWatching(mainRoots + drives) }
            }

            let threads = Self.localScanThreads
            let outcome = Self.scanLocalPrimary(mainRoots, threads: threads, isCancelled: cancelled) { batch in
                if isFirstScan {
                    self.queue.sync {
                        guard self.isCurrentScan(gen) else { return }
                        self.folders.merge(batch)
                        self.publishCount()
                    }
                }
            }
            guard !cancelled() else { return }
            Log.app.notice("文件索引：第一轮 \(outcome.primary.values.reduce(0) { $0 + $1.count }, privacy: .public) 个，用时 \(Date().timeIntervalSince(begin), format: .fixed(precision: 2), privacy: .public) 秒")

            var unvisitedDrives = Set<String>()
            self.queue.sync {
                guard self.isCurrentScan(gen) else { return }
                if !isFirstScan {
                    self.folders.merge(outcome.primary)
                }
                let drivePaths = self.folders.paths { pathBytes in
                    let path = String(decoding: pathBytes, as: UTF8.self)
                    return drives.contains { SearchVolume.contains(path, under: $0) }
                }
                unvisitedDrives.formUnion(drivePaths)
                self.scannedRoots = mainRoots
                self.mainCacheRoots = sortedMainRoots
                self.mainDeniedFolders = outcome.deniedFolders
                self.mainDeniedPaths = outcome.deniedPaths
                self.appliedLocalMaxEventID = max(self.appliedLocalMaxEventID, scanStartEventID)
                let available = Set(mainLocations.lazy.map(\.path).filter { outcome.primary[$0] != nil })
                self.publishCount { _ in
                    self.isIndexing = false
                    self.isRestoringMainCache = false
                    self.lastIndexed = Date()
                    self.deniedFolders = outcome.deniedFolders
                    self.updateLocalStatuses(mainLocations, available: available)
                }
                self.sendContent(outcome.primary, scopes: mainRoots.map { ContentIndex.Scope(folder: $0, recursive: true) })
            }
            guard !cancelled() else { return }

            if !drives.isEmpty {
                self.driveQueue.async {
                    self.scanDrives(drives, unvisited: unvisitedDrives, locations: driveLocations, generation: gen, driveToken: driveToken, useCache: !ignoreDriveCache)
                }
            }

            let explicitRoots = Set(Self.uniquePaths(mainRoots))
            let deferredResult: [String: FolderEntries] = outcome.deferredRoots.isEmpty ? [:] : Self.scanLocalDeferred(
                outcome.deferredRoots, explicitRoots: explicitRoots, threads: threads, isCancelled: cancelled
            ) { batch in
                self.queue.sync {
                    guard self.isCurrentScan(gen) else { return }
                    self.folders.merge(batch)
                    self.publishCount()
                }
            }
            guard !cancelled() else { return }

            let visitedPaths = Set(outcome.primary.keys).union(deferredResult.keys)
            let identity = self.mainIdentity(mainRoots.first ?? Self.home)
            self.queue.async {
                guard self.isCurrentScan(gen) else { return }
                var pruned = false
                if !isFirstScan {
                    let toPrune = self.folders.paths { pathBytes in
                        let path = String(decoding: pathBytes, as: UTF8.self)
                        return !visitedPaths.contains(path) && !drives.contains { SearchVolume.contains(path, under: $0) }
                    }
                    for path in toPrune {
                        self.folders[path] = nil
                        pruned = true
                    }
                }
                if pruned { self.publishCount() }
                self.finishedScanning(mainRoots)
                let latestApplied = self.safeMainSnapshotEventID()
                if let cache = self.mainCache, !sortedMainRoots.isEmpty {
                    let subset = self.extractMainFolders()
                    let clearEpoch = self.mainCacheClearEpoch.get()
                    self.mainSnapshotDirty = false
                    self.enqueueMainCacheSave(
                        cache: cache, roots: sortedMainRoots, identity: identity,
                        eventID: max(scanStartEventID, latestApplied),
                        folders: subset, deniedFolders: outcome.deniedFolders,
                        deniedPaths: outcome.deniedPaths, clearEpoch: clearEpoch
                    )
                }
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    private static func uniquePaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    private func updateLocalStatuses(_ locals: [FileSearchLocation], available: Set<String>?) {
        var statuses = locationStatuses.filter { id, _ in indexedLocations.contains { $0.id == id } }
        for location in locals {
            statuses[location.id] = available.map { $0.contains(location.path) ? .ready : .unavailable } ?? .indexing
        }
        if locationStatuses != statuses { locationStatuses = statuses }
    }

    /// SMB changes are reconciled off the local scan queue. A stalled share keeps at most one scan in flight.
    func pollNetworkLocations(forceRefresh: Bool = false) {
        guard started, !suspended else { return }
        let locations = indexedLocations.filter { $0.share != nil }
        if locations.isEmpty {
            networkPoll?.invalidate()
            networkPoll = nil
        } else if networkPoll == nil {
            let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
                self?.pollNetworkLocations()
            }
            timer.tolerance = 30
            RunLoop.main.add(timer, forMode: .default)
            networkPoll = timer
        }
        let mounts = locations.isEmpty ? [] : mountedVolumes()
        let routes = locations.map { (location: $0, mounted: $0.mountedPath(in: mounts)) }
        let paths = Dictionary(routes.compactMap { route in route.mounted.map { (route.location.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        for id in networkJobs.keys where networkPaths[id] != paths[id] { networkJobs[id]?.set(true) }
        var statuses = locationStatuses.filter { id, _ in indexedLocations.contains { $0.id == id } }
        for location in locations {
            let id = location.id
            if paths[id] == nil { statuses[id] = .offline }
            else if paths[id] != networkPaths[id] { statuses[id] = .indexing }
        }
        networkPaths = paths
        if statuses != locationStatuses { locationStatuses = statuses }
        let removed = searchable.update { state in
            state.routes = routes
            let stale = state.network.keys.filter { state.network[$0]?.root != paths[$0] }
            for id in stale { state.network[id] = nil }
            state.failedShares.formIntersection(Set(paths.keys))
            return !stale.isEmpty
        }
        if removed { queue.async { self.publishCount() } }
        for route in routes {
            guard let path = route.mounted, networkJobs[route.location.id] == nil else { continue }
            startNetworkScan(id: route.location.id, path: path, forceRefresh: forceRefresh)
        }
    }

    private func startNetworkScan(id: UUID, path: String, forceRefresh: Bool = false) {
        let cancelled = Locked(false)
        networkJobs[id] = cancelled
        if locationStatuses[id] != .ready { locationStatuses[id] = .indexing }
        let previous = forceRefresh ? nil : searchable.update { $0.network[id] }
        networkQueue.async {
            let snapshot = NetworkSearchSnapshot.read(path, reusing: previous, cancelled: { cancelled.get() })
            DispatchQueue.main.async {
                self.networkJobs[id] = nil
                guard self.started else { return }
                guard !cancelled.get(), self.networkPaths[id] == path else {
                    if !self.suspended, let replacement = self.networkPaths[id] { self.startNetworkScan(id: id, path: replacement) }
                    return
                }
                self.locationStatuses[id] = snapshot == nil ? .offline : .ready
                self.searchable.update { state in
                    state.network[id] = snapshot
                    if snapshot == nil { state.failedShares.insert(id) }
                    else { state.failedShares.remove(id) }
                }
                self.queue.async { self.publishCount() }
            }
        }
    }

    func isFolderIndexed(_ path: String, completion: @escaping (Bool) -> Void) {
        let snapshot = searchable.get()
        let indexed = snapshot.folders[path] != nil || snapshot.network.values.contains { $0.folders[path] != nil }
            || snapshot.routes.contains { route in
                SearchVolume.contains(path, under: route.location.path)
                    || route.mounted.map { SearchVolume.contains(path, under: $0) } == true
            }
        DispatchQueue.main.async { completion(indexed) }
    }

    func activePath(for location: FileSearchLocation) -> String {
        networkPaths[location.id] ?? location.path
    }

    func resolvedLocationPath(_ path: String) -> String {
        guard let location = indexedLocations.filter({ networkPaths[$0.id] != nil && SearchVolume.contains(path, under: $0.path) })
            .max(by: { $0.path.count < $1.path.count }) else { return path }
        return activePath(for: location) + path.dropFirst(location.path.count)
    }

    private func isCurrentScan(_ gen: Int) -> Bool {
        searchable.update { $0.generation == gen }
    }

    /// 第二轮：外接硬盘优先从本地磁盘缓存秒级恢复并由 FSEvents 追赶增量；无缓存或强制重建时再多线程扫盘并落盘。
    private func scanDrives(_ drives: [String], unvisited: Set<String>, locations: [FileSearchLocation],
                            generation gen: Int, driveToken: Int, useCache: Bool) {
        let begin = Date()
        var remaining = unvisited
        let isStillActive: () -> Bool = {
            self.isCurrentScan(gen) && !self.activeDriveRoots(drives, token: driveToken).isEmpty
        }

        var identities: [String: DriveIdentity] = [:]
        var cachedRoots: [String] = []
        var resumeEvents: [String: FSEventStreamEventId] = [:]
        var toScan: [String] = []
        var scanStartEventIDs: [String: FSEventStreamEventId] = [:]

        for root in drives {
            guard isStillActive() else { break }
            let identity = driveIdentity(root)
            if let identity { identities[root] = identity }
            if useCache, let cache = driveCache, let identity {
                let loadBegin = Date()
                if let snapshot = cache.load(root: root, identity: identity, isCancelled: { !isStillActive() }) {
                    cachedRoots.append(root)
                    if let eventID = identity.resumableEventID(from: snapshot.header, currentEventID: FSEventsGetCurrentEventId()) {
                        resumeEvents[root] = eventID
                    }
                    self.queue.sync {
                        guard self.isCurrentScan(gen) else { return }
                        let allowed = self.activeDriveRoots([root], token: driveToken).filter { self.plannedRoots.contains($0) }
                        guard !allowed.isEmpty else { return }
                        self.driveIdentities[root] = identity
                        // 从缓存恢复时直接合并文件名索引，不触发 ContentIndex 全盘 lstat（增量变动由 FSEvents 同步）。
                        self.mergeDriveBatch(snapshot.folders, allowedRoots: allowed, remaining: &remaining, syncContent: false)
                    }
                    Log.app.notice("文件索引：外接硬盘从缓存恢复 \(root, privacy: .public)（\(snapshot.header.fileCount, privacy: .public) 个），用时 \(Date().timeIntervalSince(loadBegin), format: .fixed(precision: 2), privacy: .public) 秒")
                    continue
                }
            }
            scanStartEventIDs[root] = FSEventsGetCurrentEventId()
            toScan.append(root)
        }

        // 已从缓存恢复的外接盘若具备连续的 FSEvents 断点，按各自的 eventID 重启监听以追赶退出期间的变动。
        if !resumeEvents.isEmpty && isStillActive() {
            watchQueue.sync {
                guard self.isCurrentScan(gen) else { return }
                for (root, sinceWhen) in resumeEvents where root.hasPrefix("/Volumes/") {
                    self.restartExternalStream(for: root, sinceWhen: sinceWhen)
                }
            }
        }

        if !toScan.isEmpty && isStillActive() {
            Self.scanTreesInParallel(toScan, threads: 4, previous: { path in
                self.searchable.update { $0.folders[path] }
            }, isCancelled: { !isStillActive() }) { batch in
                // 等这一批并入后才继续读盘，限制排队的批次，同时保留独立的查询队列。
                self.queue.sync {
                    guard self.isCurrentScan(gen) else { return }
                    let allowed = self.activeDriveRoots(toScan, token: driveToken).filter { self.plannedRoots.contains($0) }
                    guard !allowed.isEmpty else { return }
                    self.mergeDriveBatch(batch, allowedRoots: allowed, remaining: &remaining)
                }
            }
        }
        // 等待扫描期间或历史重放中已发生的文件事件送达索引队列，再合并其最终状态。
        let latestEvents = watchQueue.sync { () -> [String: FSEventStreamEventId] in
            self.flushWatchedChanges(gen)
            return self.latestExternalEventIDs()
        }
        queue.async {
            guard self.isCurrentScan(gen) else { return }
            let stillPlanned = self.activeDriveRoots(drives, token: driveToken).filter { self.plannedRoots.contains($0) }
            for root in stillPlanned {
                if !self.scannedRoots.contains(root) { self.scannedRoots.append(root) }
                if let identity = identities[root] { self.driveIdentities[root] = identity }
            }
            self.applyPendingDriveChanges()
            if !stillPlanned.isEmpty {
                let scannedNow = stillPlanned.filter { toScan.contains($0) }
                let validRemaining = remaining.filter { path in stillPlanned.contains { SearchVolume.contains(path, under: $0) } }
                self.finishDriveScan(stillPlanned, remaining: validRemaining, pruneContentRoots: scannedNow)
                self.finishedScanning(stillPlanned)
                for root in scannedNow {
                    guard let identity = identities[root] else { continue }
                    let eventID = max(scanStartEventIDs[root] ?? 0, latestEvents[root] ?? 0)
                    let subset = self.extractDriveFolders(under: root)
                    self.enqueueDriveCacheSave(root: root, identity: identity, eventID: eventID, folders: subset, generation: gen)
                }
            }
            let count = self.folders.fileCount
            Log.app.notice("文件索引：外接硬盘就绪（缓存 \(cachedRoots.count, privacy: .public) 块、扫描 \(toScan.count, privacy: .public) 块），共 \(count, privacy: .public) 个，用时 \(Date().timeIntervalSince(begin), format: .fixed(precision: 1), privacy: .public) 秒")
            malloc_zone_pressure_relief(nil, 0)
            let activeLocations = locations.filter { loc in stillPlanned.contains { SearchVolume.contains(loc.path, under: $0) } }
            let available = Set(activeLocations.lazy.map(\.path).filter { self.folders[$0] != nil })
            self.publishCount { _ in
                self.activeDriveScans = max(0, self.activeDriveScans - 1)
                self.isScanningDrives = self.activeDriveScans > 0
                if !activeLocations.isEmpty { self.updateLocalStatuses(activeLocations, available: available) }
            }
        }
    }

    private func mergeDriveBatch(_ batch: [String: FolderEntries], allowedRoots: [String]? = nil, remaining: inout Set<String>,
                                 syncContent: Bool = true) {
        let roots = allowedRoots ?? plannedRoots
        var changed = false
        var accepted: [String: FolderEntries] = [:]
        for (path, entries) in batch {
            guard roots.contains(where: { SearchVolume.contains(path, under: $0) }) else { continue }
            remaining.remove(path)
            accepted[path] = entries
            if folders[path] != entries {
                folders[path] = entries
                changed = true
            }
        }
        if changed { publishCount() }
        if syncContent, !accepted.isEmpty { contentIndex?.sync(folders: accepted) }
    }

    private func finishDriveScan(_ roots: [String], remaining: Set<String>, pruneContentRoots: [String]? = nil) {
        for path in remaining { folders[path] = nil }
        if !remaining.isEmpty { publishCount() }
        let contentRoots = pruneContentRoots ?? roots
        if !contentRoots.isEmpty {
            contentIndex?.removeMissing(in: folders, scopes: contentRoots.map { .init(folder: $0, recursive: true) })
        }
    }

    /// 提取单个外接卷下已收录的所有目录（仅在 queue 上调用）。
    private func extractDriveFolders(under root: String) -> [String: FolderEntries] {
        var result: [String: FolderEntries] = [:]
        for (path, entries) in folders where SearchVolume.contains(path, under: root) {
            result[path] = entries
        }
        return result
    }

    private func enqueueDriveCacheSave(root: String, identity: DriveIdentity, eventID: UInt64,
                                       folders: [String: FolderEntries], generation gen: Int) {
        guard let cache = driveCache else { return }
        driveCacheQueue.async {
            let begin = Date()
            if cache.save(root: root, identity: identity, eventID: eventID, folders: folders, isCancelled: { !self.isCurrentScan(gen) }) {
                Log.app.notice("文件索引：已保存外接盘缓存 \(root, privacy: .public)（\(folders.count, privacy: .public) 目录），用时 \(Date().timeIntervalSince(begin), format: .fixed(precision: 2), privacy: .public) 秒")
            }
        }
    }

    /// 标记外接盘发生增量变更，防抖后在后台刷新磁盘缓存（仅在 queue 上调用）。
    private func markDriveDirty(for folder: String) {
        guard driveCache != nil else { return }
        guard let root = driveIdentities.keys.filter({ SearchVolume.contains(folder, under: $0) }).max(by: { $0.count < $1.count }) else {
            return
        }
        dirtyDriveRoots.insert(root)
        guard driveCacheFlushWork == nil else { return }
        let gen = activeGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeGeneration == gen else { return }
            self.driveCacheFlushWork = nil
            guard !self.isBackgroundPaused.get() else { return }
            let roots = self.dirtyDriveRoots
            self.dirtyDriveRoots.removeAll()
            guard !roots.isEmpty else { return }
            let payloads: [(String, DriveIdentity, [String: FolderEntries])] = roots.compactMap { root in
                guard let identity = self.driveIdentities[root] else { return nil }
                return (root, identity, self.extractDriveFolders(under: root))
            }
            guard !payloads.isEmpty else { return }
            self.watchQueue.async {
                let latestEvents = self.latestExternalEventIDs()
                let fallback = FSEventsGetCurrentEventId()
                for (root, identity, subset) in payloads {
                    self.enqueueDriveCacheSave(root: root, identity: identity, eventID: latestEvents[root] ?? fallback,
                                               folders: subset, generation: gen)
                }
            }
        }
        driveCacheFlushWork = work
        queue.asyncAfter(deadline: .now() + Self.driveCacheFlushDebounce, execute: work)
    }

    /// MustScanSubDirs 已在索引队列上执行。单个遍历器分批更新，查询始终使用最近发布的快照。
    private func rescanDriveSubtree(_ root: String, isCancelled: () -> Bool) {
        var remaining = Set(folders.paths { pathBytes in
            let path = String(decoding: pathBytes, as: UTF8.self)
            return SearchVolume.contains(path, under: root)
        })
        // 显式收录的位置可能位于这个卷的包或不自动进入的目录中。
        let roots = [root] + scannedRoots.filter { $0 != root && SearchVolume.contains($0, under: root) }
        Self.scanTreesInParallel(roots, threads: 1, previous: { self.folders[$0] }, isCancelled: isCancelled) { batch in
            self.mergeDriveBatch(batch, remaining: &remaining)
        }
        guard !isCancelled() else { return }
        finishDriveScan([root], remaining: remaining)
        let gen = activeGeneration
        watchQueue.async {
            self.flushWatchedChanges(gen)
            self.queue.async { if self.isCurrentScan(gen) { self.applyPendingDriveChanges() } }
        }
    }

    /// 当前允许搜索的本地根目录快照（供系统聚焦轻量模式限定范围）。
    var localSearchRoots: [String] {
        let roots = searchable.get().localRoots
        return roots.isEmpty ? mainRoots : roots
    }

    /// 接上或断开内容索引。接上时把已经扫到的文件都交给它。哪个线程都可以调用。
    func setContentIndex(_ index: ContentIndex?) {
        queue.async {
            guard self.contentIndex !== index else { return }
            self.contentIndex = index
            self.hasLocalContentIndex.set(index != nil)
            guard let index else { return }
            index.setSearchRoots(self.plannedRoots)
            if !self.scannedRoots.isEmpty {
                self.sendContent(self.folders, scopes: self.scannedRoots.map { ContentIndex.Scope(folder: $0, recursive: true) })
            }
        }
    }

    /// 内容索引不读的文件夹：程序的依赖包，成千上万个 json、txt，都不是用户自己的文件
    static let skippedForContent: Set<String> = [
        "node_modules", "site-packages", "dist-packages", "__pycache__", "bower_components", "Pods", "DerivedData",
        // 编译、打包、测试覆盖率生成的文件，和第三方依赖
        "dist", "build", "coverage", "vendor", "venv", "target", "Carthage",
        // 装在个人文件夹里的 Python 发行版、第三方源码
        "anaconda3", "miniconda3", "miniforge3", "third_party",
    ]

    /// 这些位置只按名字搜，不读内容
    private static let systemContentRoots = ["/Applications", "/System"]

    /// 把这些文件夹里要读内容的文件交给内容索引（在 queue 上）。
    private func sendContent<S: Sequence>(_ folders: S, scopes: [ContentIndex.Scope]) where S.Element == (key: String, value: FolderEntries) {
        guard let contentIndex else { return }
        contentIndex.sync(folders: folders)
        if !scopes.isEmpty { contentIndex.removeMissing(in: self.folders, scopes: scopes) }
    }

    static func indexesContents(in folder: String) -> Bool {
        guard !systemContentRoots.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) else { return false }
        return !folder.split(separator: "/").contains { part in
            part.hasPrefix(".") || skippedForContent.contains(String(part)) || part.lowercased().contains("cache")
        }
    }

    private static func collectContentFiles(_ folder: String, _ entries: FolderEntries, into files: inout [String]) {
        forEachContentName(in: folder, entries: entries) { name, _ in
            files.append(folder == "/" ? "/" + name : folder + "/" + name)
        }
    }

    static func forEachContentName(in folder: String, entries: FolderEntries, _ body: (String, ContentExtractor.Kind) throws -> Void) rethrows {
        guard indexesContents(in: folder) else { return }
        for index in entries.indices where !entries.isDirectory(at: index) {
            let name = entries.name(at: index)
            if !name.hasPrefix("."), let kind = ContentExtractor.kind(ofFileNamed: name) { try body(name, kind) }
        }
    }

    private func publishSearchSnapshot() {
        searchable.update { state in
            if state.generation == activeGeneration { state.folders = folders }
        }
    }

    /// 在 queue 上数一下总数，回到主线程更新界面。
    private func publishCount(then: @escaping (Int) -> Void = { _ in }) {
        var networkFolders = Set<String>()
        let networkCount = searchable.get().network.values.reduce(0) { total, snapshot in
            total + snapshot.folders.reduce(0) { $0 + (networkFolders.insert($1.key).inserted ? $1.value.count : 0) }
        }
        let count = folders.fileCount + networkCount
        publishSearchSnapshot()
        let gen = activeGeneration
        DispatchQueue.main.async {
            guard self.generation == gen else { return }
            self.fileCount = count
            then(count)
        }
    }

    /// 空访达窗口有时只有标题。保留所有同名目录；有歧义时不指定排序优先位置。
    private func foldersWithFinderTitle(_ title: String, in snapshot: SearchSnapshot,
                                        isCancelled: () -> Bool) -> [String] {
        let folders = snapshot.folders
        let previous = finderTitleMatches.flatMap { $0.title == title && $0.setID == folders.directorySetID ? $0 : nil }
        var paths = previous?.paths ?? Array(repeating: [], count: folders.partitions.count)
        let suffixBytes = Array(("/" + title).utf8)
        // 文件内容变化不改变目录位置；目录被增删时也只核对相应分区。
        for i in folders.partitions.indices where previous?.revisions[i] != folders.pathRevisions[i] {
            var matches: [String] = []
            let completed = folders.partitions[i].forEachLivePath { offset, pathBytes in
                if offset.isMultiple(of: 256), isCancelled() { return false }
                if pathBytes.count >= suffixBytes.count,
                   pathBytes.suffix(suffixBytes.count).elementsEqual(suffixBytes) {
                    matches.append(String(decoding: pathBytes, as: UTF8.self))
                }
                return true
            }
            if !completed { return [] }
            paths[i] = matches
        }
        finderTitleMatches = (title, folders.directorySetID, folders.pathRevisions, paths)
        return paths.flatMap { $0 }
    }

    /// 受关注的访达目录可能比快照更新，甚至初扫还没发布。只在配置范围内沿可进入的目录查找。
    private func canReadFinderFolder(_ path: String, in snapshot: SearchSnapshot, isCancelled: () -> Bool) -> Bool {
        guard let root = snapshot.localRoots.filter({ SearchVolume.contains(path, under: $0) }).max(by: { $0.count < $1.count })
        else { return false }
        var folder = path
        while folder != root && snapshot.folders[folder] == nil {
            guard !isCancelled(), FileSearchDirectory.mayReadNewFolder(folder) else { return false }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return true
    }

    /// 常用目录和呼出面板时的访达目录都只核对直接子项。只读取收录范围内的本地目录，
    /// 并将改动用于本次查询；主索引和全文更新继续由文件事件维护。
    private func withRecentListings(_ snapshot: SearchSnapshot, finderPaths: [String], within requested: String?,
                                    isCancelled: () -> Bool) -> IndexedFolders {
        var paths = Set(recentFolders.filter { snapshot.folders[$0] != nil })
        if !finderPaths.isEmpty {
            let mounts = mountedVolumes()
            let remote = mounts.filter { !$0.isLocal }
            for finder in finderPaths {
                if isCancelled() { return snapshot.folders }
                if let requested, requested != finder { continue }
                if remote.contains(where: { $0.contains(finder) }) { continue }
                guard canReadFinderFolder(finder, in: snapshot, isCancelled: isCancelled) else { continue }
                paths.insert(finder)
            }
            pendingRecentFolders.update { $0.formIntersection(paths) }
        }
        // 切换搜索上下文时释放旧列表。待核对标记独立于缓存，索引事件仍能刷新结果。
        for old in recentListings.keys where !paths.contains(old) {
            recentListings.removeValue(forKey: old)
        }
        var current = snapshot.folders
        for path in paths {
            if isCancelled() { break }
            if let requested, requested != path { continue }
            guard let stamp = DirectoryStamp(path: path) else {
                recentListings[path] = nil
                continue
            }
            let indexed = snapshot.folders[path] ?? FolderEntries()
            if finderPaths.count > 1 && !recentFolders.contains(path),
               indexed.directoryFingerprint != 0 && indexed.directoryFingerprint == stamp.hashValue {
                recentListings[path] = nil
                continue
            }
            let listing: FolderEntries
            if let cached = recentListings[path], cached.stamp == stamp, cached.indexed == indexed {
                listing = cached.listing
            } else {
                guard let entries = autoreleasepool(invoking: { FileSearchDirectory.read(path, isCancelled: isCancelled)?.entries }),
                      !isCancelled(), DirectoryStamp(path: path) == stamp else { continue }
                listing = entries == indexed ? indexed : entries
                // 变化再多也逐个核对；只留少量访达目录的完整列表供连续输入复用。
                if recentFolders.contains(path) || recentListings[path] != nil || recentListings.count < recentFolders.count + 4 {
                    recentListings[path] = (stamp, indexed, listing)
                }
            }
            // 在记录待核对目录的同时确认它仍然是刚读过的状态，避免错过并行发布的文件事件。
            if listing != indexed, pendingRecentFolders.update({ pending in
                guard DirectoryStamp(path: path) == stamp else { return false }
                pending.insert(path)
                return true
            }) {
                current[path] = listing
            }
        }
        return current
    }

    /// 搜索，结果在主线程上回调。boosts：常打开的文件加的分（见 OpenHistory）
    func search(_ query: String, limit: Int = 60, boosts: [String: Double] = [:],
                isCancelled: @escaping () -> Bool = { false }, completion: @escaping ([FileSearchResult]) -> Void) {
        searchPage(FileMatcher.Query(query), limit: limit, boosts: boosts, isCancelled: isCancelled) {
            completion($0.results)
        }
    }

    func searchPage(_ query: FileMatcher.Query, limit: Int = 60, boosts: [String: Double] = [:],
                    preferredFolder: String? = nil, finderTitle: String? = nil, within: FileSearchFolder? = nil, options: FileSearchOptions = .init(),
                    isCancelled: @escaping () -> Bool = { false },
                    completion: @escaping (FileNameSearch.Page) -> Void) {
        guard limit > 0, !query.terms.isEmpty || !query.filters.isEmpty || query.directoryInput != nil || within != nil || options.hasFilters else {
            completion(.init(results: []))
            return
        }
        let snapshot = searchable.get()
        let requested = within?.path ?? query.directoryInput?.folder
        let route = requested.flatMap { path in
            snapshot.routes.filter { route in
                SearchVolume.contains(path, under: route.location.path) ||
                    route.mounted.map { SearchVolume.contains(path, under: $0) } == true
            }.max { $0.location.path.count < $1.location.path.count }
        }
        var effectiveFolder = within
        if let route {
            guard let mounted = route.mounted, snapshot.network[route.location.id] != nil else {
                let status: FileNameSearch.DirectoryStatus = route.mounted == nil || snapshot.failedShares.contains(route.location.id)
                    ? .offline : .indexing
                DispatchQueue.main.async { if !isCancelled() { completion(.init(results: [], directory: status)) } }
                return
            }
            if let within, mounted != route.location.path, SearchVolume.contains(within.path, under: route.location.path) {
                effectiveFolder = FileSearchFolder(path: mounted + within.path.dropFirst(route.location.path.count))
            }
        }
        let folder = effectiveFolder
        let isTemporaryNetworkSearch = route == nil && requested.map { path in
            mountedVolumes().contains { !$0.isLocal && $0.contains(path) }
        } == true
        let worker = isTemporaryNetworkSearch ? temporaryNetworkSearchQueue : searchQueue
        worker.async {
            guard !isCancelled() else { return }
            var finderPaths = preferredFolder.map { [$0] } ?? []
            var folders = snapshot.folders
            if route == nil && !isTemporaryNetworkSearch {
                if preferredFolder == nil, let finderTitle, requested == nil {
                    finderPaths = self.foldersWithFinderTitle(finderTitle, in: snapshot, isCancelled: isCancelled)
                }
                folders = self.withRecentListings(snapshot, finderPaths: finderPaths, within: requested, isCancelled: isCancelled)
            }
            let preferred = finderPaths.count == 1 ? finderPaths.first : nil
            let search = FileNameSearch(query: query, limit: limit, boosts: boosts, preferredFolder: preferred,
                                        within: folder, options: options, network: Array(snapshot.network.values))
            guard let page = search.run(in: folders, isCancelled: isCancelled) else { return }
            DispatchQueue.main.async { if !isCancelled() { completion(page) } }
        }
    }

    /// 写的是完整路径而且存在：放在最前面。索引里已经搜到的（大小写可能和写的不一样）拿出来，用索引里的写法。
    static func existingFile(_ path: String, among matches: inout [FileSearchResult]) -> FileSearchResult? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        var foundIndex = matches.firstIndex { $0.path == path }
        if foundIndex == nil, !matches.isEmpty,
           (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == false {
            let key = FolderEntries.matchForm(path, isASCII: false)
            foundIndex = matches.firstIndex { FolderEntries.matchForm($0.path, isASCII: false) == key }
        }
        if let i = foundIndex {
            let found = matches.remove(at: i)
            return FileSearchResult(path: found.path, name: found.name, isDirectory: found.isDirectory, score: 1000, canSearchInside: found.canSearchInside)
        }
        return FileSearchResult(path: path, name: (path as NSString).lastPathComponent,
                                isDirectory: isDirectory.boolValue, score: 1000)
    }

    // MARK: - 扫描（不碰索引数据，哪个队列都可以）

    /// 几个线程一起扫这些位置（外接硬盘）。每个线程攒够一批（或达到时间上限）就交给 onBatch，可能在不同线程上调用。
    static func scanTreesInParallel(_ roots: [String], threads: Int,
                                    previous: (String) -> FolderEntries? = { _ in nil }, isCancelled: () -> Bool,
                                    onBatch: @escaping ([String: FolderEntries]) -> Void) {
        let condition = NSCondition()
        let explicitRoots = Set(roots)
        var pending = roots
        var busy = 0
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            var local: [String: FolderEntries] = [:]
            var entryCount = 0
            var lastFlush = Date()
            while !isCancelled() {
                if !local.isEmpty && (local.count >= 256 || entryCount >= 8192 || Date().timeIntervalSince(lastFlush) > 0.5) {
                    onBatch(local)
                    local = [:]
                    entryCount = 0
                    lastFlush = Date()
                }
                condition.lock()
                while pending.isEmpty && busy > 0 && !isCancelled() {
                    condition.wait(until: Date().addingTimeInterval(0.05))
                }
                guard !isCancelled(), let folder = pending.popLast() else {
                    condition.broadcast()
                    condition.unlock()
                    break
                }
                busy += 1
                condition.unlock()
                let listed = autoreleasepool {
                    FileSearchDirectory.readDrive(folder, reusing: previous(folder), recordStamp: true, isCancelled: isCancelled)
                }
                if let listed {
                    local[folder] = listed.entries
                    entryCount += listed.entries.count
                }
                condition.lock()
                if let listed {
                    // 单独收录的子根已在初始队列中，包括不从父根自动进入的目录。
                    if explicitRoots.count == 1 { pending.append(contentsOf: listed.subfolders) }
                    else { pending.append(contentsOf: listed.subfolders.lazy.filter { !explicitRoots.contains($0) }) }
                }
                busy -= 1
                if !pending.isEmpty || busy == 0 { condition.broadcast() }
                condition.unlock()
            }
            if !isCancelled(), !local.isEmpty { onBatch(local) }
        }
    }

    static func scanTree(_ root: String, into result: inout [String: FolderEntries], denied: inout [String], isCancelled: () -> Bool) {
        var unusedPaths: [String] = []
        var stack = [root]
        while !isCancelled(), let folder = stack.popLast() {
            guard let listing = readLocalFolder(folder, denied: &denied, deniedPaths: &unusedPaths, isCancelled: isCancelled) else { continue }
            result[folder] = listing.entries
            stack.append(contentsOf: listing.subfolders)
        }
    }

    private static var localScanThreads: Int {
        min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    private struct LocalScanOutcome {
        let primary: [String: FolderEntries]
        let deferredRoots: [String]
        let deniedFolders: [String]
        let deniedPaths: [String]
    }

    private static func readLocalFolder(_ folder: String, denied: inout [String], deniedPaths: inout [String], isCancelled: () -> Bool) -> FileSearchDirectory? {
        let listing = autoreleasepool { FileSearchDirectory.read(folder, recordStamp: true, isCancelled: isCancelled) }
        if listing == nil, !isCancelled(), (folder as NSString).deletingLastPathComponent == home {
            denied.append(FileManager.default.displayName(atPath: folder))
            deniedPaths.append(folder)
        }
        return listing
    }

    private static func isDeferredLocalFolder(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix(".") || skippedForContent.contains(name)
    }

    /// 第一阶段并行扫描主盘常用目录（先同步读完顶层再多线程并发下钻），并收集点号目录和依赖缓存留在第二阶段后台补齐。
    private static func scanLocalPrimary(_ roots: [String], threads: Int, isCancelled: () -> Bool,
                                         onBatch: @escaping ([String: FolderEntries]) -> Void) -> LocalScanOutcome {
        let explicitRoots = Set(uniquePaths(roots))
        var primary: [String: FolderEntries] = [:]
        var level0Batch: [String: FolderEntries] = [:]
        var firstPhaseQueue: [String] = []
        var deferredRoots: [String] = []
        var deniedFolders: [String] = []
        var deniedPaths: [String] = []

        for root in uniquePaths(roots) {
            guard !isCancelled() else {
                return LocalScanOutcome(primary: primary, deferredRoots: [], deniedFolders: [], deniedPaths: [])
            }
            guard let listed = readLocalFolder(root, denied: &deniedFolders, deniedPaths: &deniedPaths, isCancelled: isCancelled) else { continue }
            level0Batch[root] = listed.entries
            primary[root] = listed.entries
            for child in listed.subfolders where !explicitRoots.contains(child) {
                if isDeferredLocalFolder(child) {
                    deferredRoots.append(child)
                } else {
                    firstPhaseQueue.append(child)
                }
            }
        }
        if !level0Batch.isEmpty && !isCancelled() {
            onBatch(level0Batch)
        }
        guard !firstPhaseQueue.isEmpty, !isCancelled() else {
            return LocalScanOutcome(primary: primary, deferredRoots: deferredRoots, deniedFolders: deniedFolders, deniedPaths: deniedPaths)
        }

        let workerCount = max(1, min(threads, firstPhaseQueue.count))
        let condition = NSCondition()
        var pending = Array(firstPhaseQueue.reversed())
        var busy = 0
        var workerDeferred: [String] = []
        var workerDeniedFolders: [String] = []
        var workerDeniedPaths: [String] = []
        let mergeLock = NSLock()

        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            var local: [String: FolderEntries] = [:]
            var entryCount = 0
            var lastPublish = ContinuousClock.now
            var localDeferred: [String] = []
            var localDeniedFolders: [String] = []
            var localDeniedPaths: [String] = []

            func flushLocal() {
                guard !local.isEmpty, !isCancelled() else { return }
                let batch = local
                local = [:]
                entryCount = 0
                lastPublish = .now
                mergeLock.lock()
                primary.merge(batch) { _, new in new }
                mergeLock.unlock()
                onBatch(batch)
            }

            while !isCancelled() {
                if !local.isEmpty && (local.count >= 128 || entryCount >= 4096 || lastPublish.duration(to: .now) >= .milliseconds(150)) {
                    flushLocal()
                }
                condition.lock()
                while pending.isEmpty && busy > 0 && !isCancelled() {
                    condition.wait(until: Date().addingTimeInterval(0.05))
                }
                guard !isCancelled(), let folder = pending.popLast() else {
                    condition.broadcast()
                    condition.unlock()
                    break
                }
                busy += 1
                condition.unlock()

                let listed = readLocalFolder(folder, denied: &localDeniedFolders, deniedPaths: &localDeniedPaths, isCancelled: isCancelled)
                if let listed {
                    local[folder] = listed.entries
                    entryCount += listed.entries.count
                }

                var nextPrimary: [String] = []
                if let listed {
                    for child in listed.subfolders where !explicitRoots.contains(child) {
                        if isDeferredLocalFolder(child) {
                            localDeferred.append(child)
                        } else {
                            nextPrimary.append(child)
                        }
                    }
                }

                condition.lock()
                if !nextPrimary.isEmpty {
                    pending.append(contentsOf: nextPrimary)
                }
                busy -= 1
                if !pending.isEmpty || busy == 0 { condition.broadcast() }
                condition.unlock()
            }

            if !isCancelled() {
                flushLocal()
                if !localDeferred.isEmpty || !localDeniedFolders.isEmpty || !localDeniedPaths.isEmpty {
                    mergeLock.lock()
                    workerDeferred.append(contentsOf: localDeferred)
                    workerDeniedFolders.append(contentsOf: localDeniedFolders)
                    workerDeniedPaths.append(contentsOf: localDeniedPaths)
                    mergeLock.unlock()
                }
            }
        }

        return LocalScanOutcome(
            primary: primary,
            deferredRoots: deferredRoots + workerDeferred,
            deniedFolders: deniedFolders + workerDeniedFolders,
            deniedPaths: deniedPaths + workerDeniedPaths
        )
    }

    /// 第二阶段后台并行补齐点号隐藏目录与构建依赖缓存。
    @discardableResult
    private static func scanLocalDeferred(_ deferredRoots: [String], explicitRoots: Set<String>, threads: Int,
                                          isCancelled: () -> Bool, onBatch: @escaping ([String: FolderEntries]) -> Void) -> [String: FolderEntries] {
        guard !deferredRoots.isEmpty, !isCancelled() else { return [:] }
        var collected: [String: FolderEntries] = [:]
        let workerCount = max(1, min(threads, deferredRoots.count))
        let condition = NSCondition()
        var pending = Array(deferredRoots.reversed())
        var busy = 0
        let mergeLock = NSLock()

        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            var local: [String: FolderEntries] = [:]
            var entryCount = 0
            var lastPublish = ContinuousClock.now
            var unusedDenied: [String] = []
            var unusedPaths: [String] = []

            func flushLocal() {
                guard !local.isEmpty, !isCancelled() else { return }
                let batch = local
                local = [:]
                entryCount = 0
                lastPublish = .now
                mergeLock.lock()
                collected.merge(batch) { _, new in new }
                mergeLock.unlock()
                onBatch(batch)
            }

            while !isCancelled() {
                if !local.isEmpty && (local.count >= 128 || entryCount >= 4096 || lastPublish.duration(to: .now) >= .milliseconds(150)) {
                    flushLocal()
                }
                condition.lock()
                while pending.isEmpty && busy > 0 && !isCancelled() {
                    condition.wait(until: Date().addingTimeInterval(0.05))
                }
                guard !isCancelled(), let folder = pending.popLast() else {
                    condition.broadcast()
                    condition.unlock()
                    break
                }
                busy += 1
                condition.unlock()

                let listed = readLocalFolder(folder, denied: &unusedDenied, deniedPaths: &unusedPaths, isCancelled: isCancelled)
                if let listed {
                    local[folder] = listed.entries
                    entryCount += listed.entries.count
                }

                condition.lock()
                if let listed {
                    for child in listed.subfolders where !explicitRoots.contains(child) {
                        pending.append(child)
                    }
                }
                busy -= 1
                if !pending.isEmpty || busy == 0 { condition.broadcast() }
                condition.unlock()
            }

            if !isCancelled() {
                flushLocal()
            }
        }

        return collected
    }

    // MARK: - 主盘磁盘快照维护

    private func extractMainFolders() -> [String: FolderEntries] {
        var result: [String: FolderEntries] = [:]
        for (path, entries) in folders where !path.hasPrefix("/Volumes/") && mainCacheRoots.contains(where: { SearchVolume.contains(path, under: $0) }) {
            result[path] = entries
        }
        return result
    }

    private func safeMainSnapshotEventID() -> UInt64 {
        if let pendingMin = pendingLocalMinEventID {
            let safePending = pendingMin > 1 ? pendingMin - 1 : pendingMin
            return min(appliedLocalMaxEventID, safePending)
        }
        return appliedLocalMaxEventID
    }

    private func enqueueMainCacheSave(cache: LocalIndexCache, roots: [String], identity: LocalIndexIdentity,
                                      eventID: UInt64, folders: [String: FolderEntries],
                                      deniedFolders: [String], deniedPaths: [String], clearEpoch: Int) {
        driveCacheQueue.async {
            let begin = Date()
            let ok = cache.save(
                roots: roots, identity: identity, eventID: eventID, folders: folders,
                deniedFolders: deniedFolders, deniedPaths: deniedPaths,
                isCancelled: { self.mainCacheClearEpoch.get() != clearEpoch }
            )
            if ok {
                Log.app.notice("文件索引：已保存主盘快照（\(folders.count, privacy: .public) 目录），用时 \(Date().timeIntervalSince(begin), format: .fixed(precision: 2), privacy: .public) 秒")
            }
        }
    }

    private func markMainDirty() {
        guard mainCache != nil, !mainCacheRoots.isEmpty else { return }
        mainSnapshotDirty = true
        guard mainCacheFlushWork == nil else { return }
        let gen = activeGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeGeneration == gen else { return }
            self.mainCacheFlushWork = nil
            guard self.mainSnapshotDirty, !self.isBackgroundPaused.get(),
                  let cache = self.mainCache, !self.mainCacheRoots.isEmpty else { return }
            let subset = self.extractMainFolders()
            let eventID = self.safeMainSnapshotEventID()
            let roots = self.mainCacheRoots
            let denied = self.mainDeniedFolders
            let deniedPaths = self.mainDeniedPaths
            let clearEpoch = self.mainCacheClearEpoch.get()
            let identity = self.mainIdentity(roots.first ?? Self.home)
            self.mainSnapshotDirty = false
            self.enqueueMainCacheSave(
                cache: cache, roots: roots, identity: identity, eventID: eventID,
                folders: subset, deniedFolders: denied, deniedPaths: deniedPaths, clearEpoch: clearEpoch
            )
        }
        mainCacheFlushWork = work
        queue.asyncAfter(deadline: .now() + Self.mainCacheFlushDebounce, execute: work)
    }

    private func verifySystemAndDeniedAfterRestore(mainRoots: [String], deniedPaths: [String], generation gen: Int) {
        let systemRoots = mainRoots.filter { $0.hasPrefix("/System/") }
        guard !systemRoots.isEmpty || !deniedPaths.isEmpty else { return }
        scanQueue.async {
            guard self.isCurrentScan(gen) else { return }
            let cancelled = { !self.isCurrentScan(gen) }
            var systemUpdates: [String: FolderEntries] = [:]
            for root in systemRoots {
                guard !cancelled() else { return }
                var unusedDenied: [String] = [], unusedPaths: [String] = []
                if let listed = Self.readLocalFolder(root, denied: &unusedDenied, deniedPaths: &unusedPaths, isCancelled: cancelled) {
                    systemUpdates[root] = listed.entries
                }
            }
            var recovered: [String: FolderEntries] = [:]
            var recoveredPaths = Set<String>()
            for path in deniedPaths {
                guard !cancelled() else { return }
                var unusedDenied: [String] = []
                if FileSearchDirectory.read(path, recordStamp: true, isCancelled: cancelled) != nil {
                    recoveredPaths.insert(path)
                    Self.scanTree(path, into: &recovered, denied: &unusedDenied, isCancelled: cancelled)
                }
            }
            guard !cancelled(), !systemUpdates.isEmpty || !recovered.isEmpty else { return }
            self.queue.async {
                guard self.isCurrentScan(gen) else { return }
                var changed = false
                for (path, entries) in systemUpdates where self.folders[path] != entries {
                    self.folders[path] = entries
                    changed = true
                }
                if !recovered.isEmpty {
                    self.folders.merge(recovered)
                    changed = true
                }
                if !recoveredPaths.isEmpty {
                    let remainingPairs = zip(self.mainDeniedFolders, self.mainDeniedPaths).filter { !recoveredPaths.contains($0.1) }
                    self.mainDeniedFolders = remainingPairs.map(\.0)
                    self.mainDeniedPaths = remainingPairs.map(\.1)
                    let updatedDenied = self.mainDeniedFolders
                    DispatchQueue.main.async {
                        guard self.generation == gen else { return }
                        self.deniedFolders = updatedDenied
                    }
                }
                if changed {
                    self.publishCount()
                    self.markMainDirty()
                }
            }
        }
    }

    /// 当 FSEvents 断点无效、语言切换、事件回绕或收录祖先目录触发重扫时，在后台静默核对主盘差异，同时保留已恢复索引立即可搜。
    private func reconcileMainRootsInBackground(mainRoots: [String], mainLocations: [FileSearchLocation], generation gen: Int) {
        queue.async {
            guard self.isCurrentScan(gen), !self.mainReconciling else { return }
            self.mainReconciling = true
            let sortedRoots = Self.uniquePaths(mainRoots).sorted()
            let scanStartEventID = FSEventsGetCurrentEventId()
            self.scanQueue.async {
                defer {
                    self.queue.async {
                        if self.isCurrentScan(gen) { self.mainReconciling = false }
                    }
                }
                let cancelled = { !self.isCurrentScan(gen) }
                let threads = Self.localScanThreads
                let outcome = Self.scanLocalPrimary(mainRoots, threads: threads, isCancelled: cancelled) { batch in
                    self.queue.sync {
                        guard self.isCurrentScan(gen) else { return }
                        var changed = false
                        for (path, entries) in batch where self.folders[path] != entries {
                            self.folders[path] = entries
                            changed = true
                        }
                        if changed { self.publishCount() }
                    }
                }
                guard !cancelled() else { return }

                let explicitRoots = Set(Self.uniquePaths(mainRoots))
                let deferredResult: [String: FolderEntries] = outcome.deferredRoots.isEmpty ? [:] : Self.scanLocalDeferred(
                    outcome.deferredRoots, explicitRoots: explicitRoots, threads: threads, isCancelled: cancelled
                ) { batch in
                    self.queue.sync {
                        guard self.isCurrentScan(gen) else { return }
                        var changed = false
                        for (path, entries) in batch where self.folders[path] != entries {
                            self.folders[path] = entries
                            changed = true
                        }
                        if changed { self.publishCount() }
                    }
                }
                guard !cancelled() else { return }

                let visited = Set(outcome.primary.keys).union(deferredResult.keys)
                let identity = self.mainIdentity(mainRoots.first ?? Self.home)
                self.queue.async {
                    guard self.isCurrentScan(gen) else { return }
                    var changed = false
                    let toRemove = self.folders.paths { pathBytes in
                        let path = String(decoding: pathBytes, as: UTF8.self)
                        return !visited.contains(path) && mainRoots.contains { SearchVolume.contains(path, under: $0) }
                    }
                    for path in toRemove {
                        self.folders[path] = nil
                        changed = true
                    }
                    self.mainCacheRoots = sortedRoots
                    self.mainDeniedFolders = outcome.deniedFolders
                    self.mainDeniedPaths = outcome.deniedPaths
                    self.appliedLocalMaxEventID = max(self.appliedLocalMaxEventID, scanStartEventID)
                    let available = Set(mainLocations.lazy.map(\.path).filter { self.folders[$0] != nil })
                    if changed {
                        self.publishCount { _ in
                            self.deniedFolders = outcome.deniedFolders
                            self.updateLocalStatuses(mainLocations, available: available)
                        }
                    } else {
                        DispatchQueue.main.async {
                            guard self.generation == gen else { return }
                            self.deniedFolders = outcome.deniedFolders
                            self.updateLocalStatuses(mainLocations, available: available)
                        }
                    }
                    self.sendContent(outcome.primary, scopes: mainRoots.map { ContentIndex.Scope(folder: $0, recursive: true) })
                    if let cache = self.mainCache, !sortedRoots.isEmpty {
                        let subset = self.extractMainFolders()
                        let clearEpoch = self.mainCacheClearEpoch.get()
                        self.mainSnapshotDirty = false
                        self.enqueueMainCacheSave(
                            cache: cache, roots: sortedRoots, identity: identity,
                            eventID: max(scanStartEventID, self.safeMainSnapshotEventID()),
                            folders: subset, deniedFolders: outcome.deniedFolders,
                            deniedPaths: outcome.deniedPaths, clearEpoch: clearEpoch
                        )
                    }
                }
            }
        }
    }

    // MARK: - 跟踪变化

    private func flushWatchedChanges(_ gen: Int) {
        guard isCurrentScan(gen) else { return }
        for stream in localStreams { FSEventStreamFlushSync(stream) }
        for stream in externalStreamsByRoot.values { FSEventStreamFlushSync(stream) }
    }

    /// 读取当前各外接卷 FSEvents 流已经处理到的最新 eventID（仅在 watchQueue 上调用）。
    private func latestExternalEventIDs() -> [String: FSEventStreamEventId] {
        var result: [String: FSEventStreamEventId] = [:]
        for (root, stream) in externalStreamsByRoot {
            let latest = FSEventStreamGetLatestEventId(stream)
            if latest != FSEventStreamEventId(kFSEventStreamEventIdSinceNow) {
                result[root] = latest
            }
        }
        return result
    }

    private func stopStream(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private func stopStreams(_ list: inout [FSEventStreamRef]) {
        for stream in list { stopStream(stream) }
        list.removeAll()
    }

    private func stopExternalStreams() {
        for stream in externalStreamsByRoot.values { stopStream(stream) }
        externalStreamsByRoot.removeAll()
    }

    private func stopWatching() {
        stopStreams(&localStreams)
        stopExternalStreams()
    }

    private func restartExternalStream(for root: String, sinceWhen: FSEventStreamEventId) {
        if let existing = externalStreamsByRoot.removeValue(forKey: root) {
            stopStream(existing)
        }
        if let stream = startWatching([root], fileEvents: true, latency: 1, sinceWhen: sinceWhen)
            ?? startWatching([root], fileEvents: false, latency: 1, sinceWhen: sinceWhen) {
            externalStreamsByRoot[root] = stream
        } else {
            Log.app.error("文件索引：无法跟踪外接盘变化：\(root, privacy: .public)")
        }
    }

    private func restartExternalWatching(_ external: [String]) {
        stopExternalStreams()
        for root in external {
            restartExternalStream(for: root, sinceWhen: FSEventStreamEventId(kFSEventStreamEventIdSinceNow))
        }
    }

    private func restartWatching(_ roots: [String], localSinceWhen: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)) {
        stopWatching()
        let external = roots.filter { $0.hasPrefix("/Volumes/") }
        // 主盘仍按目录合并通知。缩短这条流的等待，让已经打开的面板更快刷新。
        let directories = roots.filter { !$0.hasPrefix("/Volumes/") }
        restartExternalWatching(external)
        if !directories.isEmpty {
            // 3 秒事件合并进一步降低常驻 fseventsd 唤醒；打开搜索面板时会主动冲刷且优先核对最近/访达目录。
            if let stream = startWatching(directories, fileEvents: false, latency: 3.0, sinceWhen: localSinceWhen) {
                localStreams.append(stream)
            } else {
                Log.app.error("文件索引：无法跟踪文件变化")
            }
        }
    }

    private func startWatching(_ roots: [String], fileEvents: Bool, latency: TimeInterval,
                               sinceWhen: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)) -> FSEventStreamRef? {
        let owner = WatchContext(self)
        defer { withExtendedLifetime(owner) {} }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(owner).toOpaque(),
            retain: { info in
                if let info { _ = Unmanaged<WatchContext>.fromOpaque(info).retain() }
                return info
            },
            release: { info in
                if let info { Unmanaged<WatchContext>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, eventIds in
            guard let info, let index = Unmanaged<WatchContext>.fromOpaque(info).takeUnretainedValue().index else { return }
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var changes = FileIndexChanges()
            var minEventID: UInt64?
            var maxEventID: UInt64 = 0
            let sinceNow = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
            let itemCount = min(count, list.count)
            for i in 0..<itemCount {
                changes.record(list[i], flags: flags[i])
                let eid = eventIds[i]
                if eid != sinceNow && eid > 0 {
                    if let currentMin = minEventID {
                        if eid < currentMin { minEventID = eid }
                    } else {
                        minEventID = eid
                    }
                    if eid > maxEventID { maxEventID = eid }
                }
            }
            if !changes.files.isEmpty || list.first?.hasPrefix("/Volumes/") == true {
                index.enqueueDriveChanges(changes)
            } else {
                index.enqueueLocalChanges(changes, minEventID: minEventID, maxEventID: maxEventID)
            }
        }
        var flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        if fileEvents { flags |= UInt32(kFSEventStreamCreateFlagFileEvents) }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, roots as CFArray,
            sinceWhen, latency, FSEventStreamCreateFlags(flags)
        ) else { return nil }
        if !fileEvents && roots.contains(Self.home) {
            let excluded = [Self.home + "/Library", Self.home + "/.Trash", Self.home + "/.cache"]
                .filter { excl in !roots.contains { SearchVolume.contains($0, under: excl) } }
            if !excluded.isEmpty {
                FSEventStreamSetExclusionPaths(stream, excluded as CFArray)
            }
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return stream
    }

    private func enqueueLocalChanges(_ batch: FileIndexChanges, minEventID: UInt64?, maxEventID: UInt64) {
        if batch.eventIDsWrapped {
            let gen = activeGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                let locations = self.indexedLocations.filter { $0.share == nil && !$0.path.hasPrefix("/Volumes/") }
                let unique = Self.uniquePaths(self.mainRoots.filter { !$0.hasPrefix("/Volumes/") } + locations.map(\.path))
                if !unique.isEmpty {
                    self.reconcileMainRootsInBackground(mainRoots: unique, mainLocations: locations, generation: gen)
                }
            }
        }
        let directories = batch.directories
        if !directories.isEmpty {
            for (folder, recursive) in directories {
                pendingLocalChanges[folder] = (pendingLocalChanges[folder] ?? false) || recursive
            }
            if let minEventID {
                if let current = pendingLocalMinEventID {
                    pendingLocalMinEventID = min(current, minEventID)
                } else {
                    pendingLocalMinEventID = minEventID
                }
            }
            if maxEventID > pendingLocalMaxEventID {
                pendingLocalMaxEventID = maxEventID
            }
        } else if pendingLocalChanges.isEmpty && maxEventID > appliedLocalMaxEventID {
            appliedLocalMaxEventID = maxEventID
        }

        if isBackgroundPaused.get() && !batch.historyDone {
            pendingLocalFlushWork?.cancel()
            pendingLocalFlushWork = nil
            return
        }
        if batch.historyDone || isPanelActive.get() {
            applyPendingLocalChanges(advanceEventIDTo: maxEventID)
            return
        }
        // Spotlight/纯文件名模式在面板关闭时不定时冲刷，等到下次呼出面板时一次性同步；若累积过多待处理目录则先合并避免字典膨胀。
        guard hasLocalContentIndex.get() || pendingLocalChanges.count >= 512 else {
            pendingLocalFlushWork?.cancel()
            pendingLocalFlushWork = nil
            return
        }
        guard pendingLocalFlushWork == nil else { return }
        let gen = activeGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeGeneration == gen else { return }
            self.pendingLocalFlushWork = nil
            guard !self.isBackgroundPaused.get() else { return }
            self.applyPendingLocalChanges()
        }
        pendingLocalFlushWork = work
        queue.asyncAfter(deadline: .now() + Self.backgroundLocalDebounce, execute: work)
    }

    private func applyPendingLocalChanges(advanceEventIDTo eventID: UInt64 = 0) {
        pendingLocalFlushWork?.cancel()
        pendingLocalFlushWork = nil
        let changes = pendingLocalChanges
        let maxPending = pendingLocalMaxEventID
        pendingLocalChanges = [:]
        pendingLocalMinEventID = nil
        pendingLocalMaxEventID = 0
        if !changes.isEmpty { apply(changes) }
        let target = max(eventID, maxPending)
        if target > appliedLocalMaxEventID {
            appliedLocalMaxEventID = target
        }
    }

    /// 本程序自己动了这个文件夹里的文件（右键“移到废纸篓”）：马上重新列出来，不等 FSEvents。
    func refresh(folder: String) {
        queue.async { self.apply([folder: false]) }
    }

    /// 使用从第一条通知算起的固定窗口；连续写入也不会一直推迟搜索结果更新。
    private func enqueueDriveChanges(_ batch: FileIndexChanges) {
        let schedule = pendingDriveChanges.isEmpty
        pendingDriveChanges.merge(batch)
        guard schedule, !pendingDriveChanges.isEmpty else { return }
        let gen = activeGeneration
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
            guard self.activeGeneration == gen else { return }
            self.applyPendingDriveChanges()
        }
    }

    private func applyPendingDriveChanges() {
        let changes = pendingDriveChanges
        pendingDriveChanges = FileIndexChanges()
        if !changes.isEmpty { applyDriveChanges(changes) }
    }

    private func applyDriveChanges(_ batch: FileIndexChanges) {
        let gen = activeGeneration
        var modifiedContent: [String] = []
        var changes = batch.directories
        var probes: [String: Int] = [:]
        for (path, change) in batch.files {
            guard isCurrentScan(gen) else { return }
            let folder = (path as NSString).deletingLastPathComponent
            guard changes[folder] == nil else { continue }
            if pendingRoots.contains(where: { SearchVolume.contains(folder, under: $0) }) {
                // 初扫结果可能尚未发布。扫完后按该目录的最终状态核对。
                if deferredChanges[folder] == nil { deferredChanges[folder] = false }
                continue
            }
            guard let entries = folders[folder] else {
                if isIndexed(folder) { changes[folder] = false }
                continue
            }
            let name = (path as NSString).lastPathComponent
            if change == .checkName {
                // 原子保存也会产生改名事件。少量路径直接核实；批量变动只列一次父目录。
                probes[folder, default: 0] += 1
                if probes[folder, default: 0] > 8 || !FileSearchDirectory.matchesDriveFile(at: path, name: name, in: entries) {
                    changes[folder] = false
                    continue
                }
            }
            if contentIndex != nil, !name.hasPrefix("."), ContentExtractor.kind(ofFileNamed: name) != nil,
               Self.indexesContents(in: folder), FileSearchDirectory.includesDriveFile(name, in: folder) {
                modifiedContent.append(path)
            }
        }

        // 单文件通知不描述目录的完整内容。随后目录核对的 present 只能包含实际列到的文件。
        if !modifiedContent.isEmpty { contentIndex?.sync(files: modifiedContent, scopes: []) }
        if !changes.isEmpty { apply(changes) }
    }

    private func apply(_ changes: [String: Bool]) {
        let gen = activeGeneration
        let cancelled = { !self.isCurrentScan(gen) }
        var touched = false
        var mainTouched = false
        var contentFiles: [String] = []
        var contentScopes: [ContentIndex.Scope] = []
        for (folder, recursive) in changes {
            guard !cancelled() else { return }
            if pendingRoots.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) {
                deferredChanges[folder] = (deferredChanges[folder] ?? false) || recursive
                continue
            }
            if !isIndexed(folder) {
                if recursive && !folder.hasPrefix("/Volumes/") {
                    let localRoots = scannedRoots.filter { !$0.hasPrefix("/Volumes/") && SearchVolume.contains($0, under: folder) }
                    if !localRoots.isEmpty {
                        let genSnapshot = gen
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == genSnapshot else { return }
                            let locations = self.indexedLocations.filter { $0.share == nil && !$0.path.hasPrefix("/Volumes/") }
                            self.reconcileMainRootsInBackground(mainRoots: localRoots, mainLocations: locations, generation: genSnapshot)
                        }
                    }
                }
                continue
            }
            // 在目录事件上核销查询提前显示的变化。创建和删除可能被合并，最终快照数量不变。
            let hadPendingRecent = pendingRecentFolders.update { $0.remove(folder) } != nil
            if hadPendingRecent { touched = true }
            if recursive, folder.hasPrefix("/Volumes/") {
                // 外接盘卸载时仅清内存目录，不触发内容索引删库，重新接回时保留正文索引。
                if !mountedVolumes().contains(where: { $0.contains(folder) }) {
                    if folders[folder] != nil { touched = true }
                    removeSubtree(folder)
                } else {
                    rescanDriveSubtree(folder, isCancelled: cancelled)
                    markDriveDirty(for: folder)
                }
                continue
            }
            // 不收录正文的目录（点号工具目录、缓存目录等）在只改写已有文件内容时目录元数据不变，
            // 先做一次 lstat 核对指纹，一致则直接跳过整个 contentsOfDirectory 枚举。
            if !recursive, !hadPendingRecent, !Self.indexesContents(in: folder),
               let existing = folders[folder], existing.directoryFingerprint != 0,
               let stamp = DirectoryStamp(path: folder), stamp.hashValue == existing.directoryFingerprint {
                continue
            }
            // 主盘沿用整树替换
            let nestedRoots = recursive ? scannedRoots.filter { $0 != folder && SearchVolume.contains($0, under: folder) } : []
            if recursive {
                touched = true
                if !folder.hasPrefix("/Volumes/") { mainTouched = true }
                removeSubtree(folder)
                for nested in nestedRoots { removeSubtree(nested) }
            }
            guard let listed = autoreleasepool(invoking: { FileSearchDirectory.read(folder, recordStamp: true, isCancelled: cancelled) }) else {
                if cancelled() { return }
                if folders[folder] != nil {
                    touched = true
                    if folder.hasPrefix("/Volumes/") { markDriveDirty(for: folder) }
                    else { mainTouched = true }
                }
                removeSubtree(folder)   // 文件夹被删了，或外接卷已弹出
                if !folder.hasPrefix("/Volumes/") || mountedVolumes().contains(where: { $0.contains(folder) }) {
                    contentScopes.append(ContentIndex.Scope(folder: folder, recursive: true))
                }
                continue
            }
            // 消失的子文件夹（被删除、改名或移走）：和原来列着的子文件夹比
            let current = Set(listed.subfolders)
            var gone: [String] = []
            if let old = folders[folder] {
                for index in old.indices where old.isTraversable(at: index) {
                    let name = old.name(at: index)
                    let child = folder == "/" ? "/" + name : folder + "/" + name
                    if !current.contains(child) && folders[child] != nil {
                        removeSubtree(child)
                        gone.append(child)
                    }
                }
            }
            // 只改正文时仍同步内容；通常不必刷新文件名。
            if folders[folder] != listed.entries {
                touched = true
                folders[folder] = listed.entries
                if folder.hasPrefix("/Volumes/") { markDriveDirty(for: folder) }
                else { mainTouched = true }
            }
            if contentIndex != nil { Self.collectContentFiles(folder, listed.entries, into: &contentFiles) }
            contentScopes.append(ContentIndex.Scope(folder: folder, recursive: recursive))
            var denied: [String] = []
            for sub in listed.subfolders + nestedRoots where folders[sub] == nil {
                var scanned: [String: FolderEntries] = [:]
                Self.scanTree(sub, into: &scanned, denied: &denied, isCancelled: cancelled)
                guard !cancelled() else { return }
                if !scanned.isEmpty {
                    touched = true
                    if folder.hasPrefix("/Volumes/") { markDriveDirty(for: folder) }
                    else { mainTouched = true }
                }
                folders.merge(scanned)
                if contentIndex != nil {
                    for (path, entries) in scanned { Self.collectContentFiles(path, entries, into: &contentFiles) }
                }
                if !recursive { contentScopes.append(ContentIndex.Scope(folder: sub, recursive: true)) }
            }
            if !recursive { contentScopes += gone.map { ContentIndex.Scope(folder: $0, recursive: true) } }
        }
        if mainTouched { markMainDirty() }
        if touched { publishCount() }
        // 只收名称的位置经常有日志和缓存写入，不能因此让全文索引逐条检查已有文档。
        let scopes = contentScopes.filter { Self.indexesContents(in: $0.folder) }
        if !scopes.isEmpty { contentIndex?.sync(files: contentFiles, scopes: scopes) }
    }

    /// 这个文件夹在索引范围里吗：是扫描根目录，或者上一级扫描时明确允许进入。
    /// 上一级也是新的时不用管：处理上一级时会把它整个扫一遍。
    private func isIndexed(_ folder: String) -> Bool {
        if scannedRoots.contains(folder) { return true }
        guard scannedRoots.contains(where: { folder.hasPrefix($0 + "/") }) else { return false }
        let parent = (folder as NSString).deletingLastPathComponent
        return folders[parent]?.containsFolder(named: (folder as NSString).lastPathComponent) == true
    }

    /// 这些位置扫完、并进索引了：处理扫描期间记下来的变化。
    private func finishedScanning(_ roots: [String]) {
        pendingRoots.removeAll { roots.contains($0) }
        let changes = deferredChanges.filter { change in roots.contains { change.key == $0 || change.key.hasPrefix($0 + "/") } }
        guard !changes.isEmpty else { return }
        changes.keys.forEach { deferredChanges[$0] = nil }
        apply(changes)
    }

    /// 去掉这个文件夹和它下面所有的文件夹（按列着的子文件夹往下找，不用把所有文件夹比一遍）。
    private func removeSubtree(_ folder: String) {
        guard let entries = folders[folder] else { return }
        folders[folder] = nil
        for index in entries.indices where entries.isTraversable(at: index) {
            let name = entries.name(at: index)
            removeSubtree(folder == "/" ? "/" + name : folder + "/" + name)
        }
    }
}
