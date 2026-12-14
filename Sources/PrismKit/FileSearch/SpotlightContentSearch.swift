// SPDX-License-Identifier: MIT

import CoreServices
import Foundation

/// 系统聚焦（Spotlight / MDQuery）内容检索引擎（F2 轻量模式）。
/// 不维护本地内容数据库，也不拉起 PDF/OCR 子进程；仅对最终展示的轻量文档实时截取匹配行摘要。
final class SpotlightContentSearch {
    static let shared = SpotlightContentSearch()

    typealias QueryRunner = (_ expression: String, _ scopes: [String], _ maxCount: Int,
                             _ cancelled: Locked<Bool>, _ completion: @escaping ([String]) -> Void) -> Void

    private static let packageAncestorExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "xpc", "appex",
        "qlgenerator", "mdimporter", "xcodeproj", "xcworkspace",
    ]
    private static let windowsDriveHiddenFolders: Set<String> = [
        "windows", "program files", "program files (x86)", "programdata", "appdata",
        "$recycle.bin", "system volume information", "recovery", "$winreagent",
        "$sysreset", "perflogs", "config.msi", "msocache", "windows.old", "onedrivetemp",
    ]
    private static let maxLiveSnippets = 20
    private static let maxOfficeSnippetFileSize: Int64 = 8 << 20
    private static let queryTimeoutSeconds: TimeInterval = 8
    private static let snippetBudgetMilliseconds = 60

    private let queue = DispatchQueue(label: "PrismKit.SpotlightContentSearch", qos: .userInitiated)
    private let processQueue = DispatchQueue(label: "PrismKit.SpotlightContentSearch.process", qos: .userInitiated)
    private let customRunner: QueryRunner?

    /// 仅在 queue 上读写
    private var activeQuery: MDQuery?
    private var activeObserver: NSObjectProtocol?
    private var activeTimeout: DispatchWorkItem?
    private var activeToken: UInt64 = 0

    init(queryRunner: QueryRunner? = nil) {
        customRunner = queryRunner
    }

    deinit {
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        activeTimeout?.cancel()
        if let query = activeQuery {
            MDQueryStop(query)
        }
    }

    /// 立即中止尚未完成的聚焦查询（切换模式、关闭或退出前调用）。
    func cancelAll() {
        queue.async { [weak self] in
            self?.stopActiveQuery()
        }
    }

    func search(_ query: String, limit: Int = 30, roots: [String], explicitLocations: [String] = [],
                readsImages: Bool = true, within folder: String? = nil, options: FileSearchOptions = .init(),
                cancelled: Locked<Bool> = Locked(false), completion: @escaping ([ContentIndex.Hit]) -> Void) {
        let parsed = FileMatcher.Query(query)
        guard !cancelled.get(), !options.foldersOnly, limit > 0,
              let expression = Self.queryExpression(for: parsed.contentText, readsImages: readsImages) else {
            completion([])
            return
        }
        let directoryFilter = parsed.filters.isEmpty ? nil : parsed.directoryInput.map {
            ContentIndex.Scope(folder: $0.folder, recursive: false)
        }
        let withinScope = folder.map { ContentIndex.Scope(folder: $0, recursive: true) }
        if let directoryFilter, let withinScope,
           !SearchVolume.contains(directoryFilter.folder, under: withinScope.folder) {
            completion([])
            return
        }
        let scopeDirectories = Self.scopeDirectories(
            roots: roots,
            explicitLocations: explicitLocations,
            within: folder,
            directoryFilter: directoryFilter?.folder
        )
        guard !scopeDirectories.isEmpty else {
            completion([])
            return
        }
        let allowedRoots = (roots + explicitLocations).map { Self.standardizedPath($0) }
        let normalizedExplicit = explicitLocations.map { Self.standardizedPath($0) }
        let normalizedWithin = folder.map { Self.standardizedPath($0) }
        let maxRawCount = (options.hasFilters || !parsed.filters.isEmpty || options.order != .relevance)
            ? max(2_000, limit * 40)
            : max(1_000, limit * 20)
        let terms = parsed.contentText.split(whereSeparator: { $0.isWhitespace }).map(String.init)

        let runner = customRunner ?? { [weak self] expr, scopes, maxCount, flag, done in
            guard let self else { done([]); return }
            self.runMDQuery(expression: expr, scopes: scopes, maxCount: maxCount, cancelled: flag, completion: done)
        }

        runner(expression, scopeDirectories, maxRawCount, cancelled) { [weak self] rawPaths in
            guard let self, !cancelled.get() else { return }
            self.processQueue.async {
                guard !cancelled.get() else { return }
                let hits = Self.filterAndBuildHits(
                    rawPaths: rawPaths,
                    terms: terms,
                    parsed: parsed,
                    allowedRoots: allowedRoots,
                    explicitLocations: normalizedExplicit,
                    within: normalizedWithin,
                    withinScope: withinScope,
                    directoryFilter: directoryFilter,
                    readsImages: readsImages,
                    limit: limit,
                    options: options,
                    cancelled: cancelled
                )
                DispatchQueue.main.async {
                    if !cancelled.get() { completion(hits) }
                }
            }
        }
    }

    // MARK: - 构造查询表达式

    static func queryExpression(for rawQuery: String, readsImages: Bool) -> String? {
        guard ContentIndex.qualifies(rawQuery) else { return nil }
        func isASCIIAlnum(_ scalar: Unicode.Scalar) -> Bool {
            !ContentIndex.isCJK(scalar) && CharacterSet.alphanumerics.contains(scalar)
        }
        var clauses: [String] = []
        for term in rawQuery.split(whereSeparator: { $0.isWhitespace }) {
            let scalars = Array(term.unicodeScalars)
            let hasCJK = scalars.contains(where: ContentIndex.isCJK)
            guard hasCJK || scalars.filter(isASCIIAlnum).count >= 2 else { continue }
            var pattern = escapePredicateValue(String(term))
            if scalars.count >= 2, isASCIIAlnum(scalars[scalars.count - 1]), isASCIIAlnum(scalars[scalars.count - 2]) {
                pattern.append("*")
            }
            clauses.append("(kMDItemTextContent == \"\(pattern)\"cd)")
        }
        guard !clauses.isEmpty else { return nil }
        clauses.append("(kMDItemContentType != \"public.folder\")")
        if !readsImages {
            clauses.append("(kMDItemContentTypeTree != \"public.image\")")
        }
        return clauses.joined(separator: " && ")
    }

    private static func escapePredicateValue(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.count)
        for scalar in text.unicodeScalars where scalar.value != 0 {
            if scalar == "\\" || scalar == "\"" || scalar == "*" || scalar == "?" {
                escaped.append("\\")
            }
            escaped.unicodeScalars.append(scalar)
        }
        return escaped
    }

    // MARK: - MDQuery 执行

    private func runMDQuery(expression: String, scopes: [String], maxCount: Int,
                            cancelled: Locked<Bool>, completion: @escaping ([String]) -> Void) {
        queue.async { [weak self] in
            guard let self else { completion([]); return }
            self.stopActiveQuery()
            guard !cancelled.get(), !scopes.isEmpty,
                  let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil) else {
                completion([])
                return
            }
            self.activeToken &+= 1
            let token = self.activeToken
            self.activeQuery = query
            MDQuerySetSearchScope(query, scopes as CFArray, 0)
            MDQuerySetMaxCount(query, maxCount)

            self.activeObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name(kMDQueryDidFinishNotification as String),
                object: query,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    guard self.activeToken == token else { return }
                    let paths = Self.extractPaths(from: query, cancelled: cancelled)
                    self.stopActiveQuery()
                    completion(paths)
                }
            }

            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.activeToken == token else { return }
                Log.app.notice("Spotlight query timed out after \(Int(Self.queryTimeoutSeconds), privacy: .public)s")
                self.stopActiveQuery()
                completion([])
            }
            self.activeTimeout = timeout
            self.queue.asyncAfter(deadline: .now() + Self.queryTimeoutSeconds, execute: timeout)

            MDQuerySetDispatchQueue(query, self.queue)
            if !MDQueryExecute(query, 0) {
                self.stopActiveQuery()
                completion([])
            }
        }
    }

    private func stopActiveQuery() {
        activeToken &+= 1
        activeTimeout?.cancel()
        activeTimeout = nil
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
            activeObserver = nil
        }
        if let query = activeQuery {
            MDQueryStop(query)
            activeQuery = nil
        }
    }

    private static func extractPaths(from query: MDQuery, cancelled: Locked<Bool>) -> [String] {
        let count = MDQueryGetResultCount(query)
        guard count > 0, !cancelled.get() else { return [] }
        var paths: [String] = []
        paths.reserveCapacity(count)
        for index in 0 ..< count {
            if index.isMultiple(of: 64), cancelled.get() { return [] }
            guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if let path = MDItemCopyAttribute(item, kMDItemPath) as? String {
                paths.append(path)
            }
        }
        return paths
    }

    // MARK: - 范围与路径过滤

    static func scopeDirectories(roots: [String], explicitLocations: [String],
                                 within: String?, directoryFilter: String?) -> [String] {
        let candidates: [String]
        if let directoryFilter {
            candidates = [directoryFilter]
        } else if let within {
            candidates = [within]
        } else {
            let explicit = explicitLocations.map { standardizedPath($0) }
            candidates = (roots + explicit).filter { raw in
                let root = standardizedPath(raw)
                let isSystemRoot = root == "/Applications" || root.hasPrefix("/Applications/")
                    || root == "/System" || root.hasPrefix("/System/")
                guard isSystemRoot else { return true }
                return explicit.contains { SearchVolume.contains(root, under: $0) }
            }
        }

        var existing: [String] = []
        for raw in candidates {
            let path = standardizedPath(raw)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            existing.append(path)
        }
        let sorted = existing.sorted { $0.count < $1.count }
        var deduplicated: [String] = []
        for path in sorted where !deduplicated.contains(where: { SearchVolume.contains(path, under: $0) }) {
            deduplicated.append(path)
        }
        return deduplicated
    }

    static func isAllowedPath(_ path: String, within: String? = nil, explicitLocations: [String] = []) -> Bool {
        let home = FileIndex.home
        if SearchVolume.contains(path, under: home + "/.Trash")
            || path.contains("/.Trashes/") || path.hasSuffix("/.Trashes") {
            return false
        }
        let nsPath = path as NSString
        let fileName = nsPath.lastPathComponent
        guard !fileName.isEmpty, !fileName.hasPrefix("."), !fileName.hasPrefix("~$"),
              !fileName.contains(".min."), !ContentExtractor.isGeneratedFileName(fileName) else {
            return false
        }
        let lowerName = fileName.lowercased()
        guard !lowerName.hasSuffix(".log"), !lowerName.hasSuffix(".app") else {
            return false
        }

        let anchor = ([within].compactMap { $0 } + explicitLocations)
            .filter { SearchVolume.contains(path, under: $0) }
            .max { $0.count < $1.count }

        if SearchVolume.contains(path, under: home + "/Library"),
           anchor.map({ SearchVolume.contains($0, under: home + "/Library") }) != true {
            return false
        }
        if SearchVolume.contains(path, under: "/Applications") || SearchVolume.contains(path, under: "/System"),
           anchor.map({ SearchVolume.contains($0, under: "/Applications") || SearchVolume.contains($0, under: "/System") }) != true {
            return false
        }

        let parentFolder = nsPath.deletingLastPathComponent
        let inspectedPortion: String
        if let anchor, parentFolder == anchor {
            inspectedPortion = ""
        } else if let anchor, SearchVolume.contains(parentFolder, under: anchor) {
            inspectedPortion = String(parentFolder.dropFirst(anchor.count))
        } else {
            inspectedPortion = parentFolder
        }

        for component in inspectedPortion.split(separator: "/") {
            let part = String(component)
            if part.hasPrefix(".") || FileIndex.skippedForContent.contains(part) || part.lowercased().contains("cache") {
                return false
            }
            let ext = (part as NSString).pathExtension.lowercased()
            if !ext.isEmpty && packageAncestorExtensions.contains(ext) {
                return false
            }
        }

        if path.hasPrefix("/Volumes/") {
            let volumeParts = parentFolder.split(separator: "/").map(String.init)
            if volumeParts.count >= 3 {
                let driveTop = volumeParts[2]
                if driveTop.hasPrefix("$") || windowsDriveHiddenFolders.contains(driveTop.lowercased()) {
                    return false
                }
            }
            if volumeParts.dropFirst(2).contains(where: { $0.lowercased() == "appdata" }) {
                return false
            }
        }
        return true
    }

    // MARK: - 候选筛选、排序与按需摘要

    private struct Candidate {
        let path: String
        let name: String
        let metadata: FileSearchMetadata
        let isDataless: Bool
    }

    private static func filterAndBuildHits(rawPaths: [String], terms: [String], parsed: FileMatcher.Query,
                                           allowedRoots: [String], explicitLocations: [String], within: String?,
                                           withinScope: ContentIndex.Scope?, directoryFilter: ContentIndex.Scope?,
                                           readsImages: Bool, limit: Int, options: FileSearchOptions,
                                           cancelled: Locked<Bool>) -> [ContentIndex.Hit] {
        let since = options.modified.since(Date())
        let ranksByRelevance = options.order == .relevance
        var seen = Set<String>()
        var relevanceWinners: [Candidate] = []
        var best = BestFileResults(limit: limit, order: options.order)
        var candidatesByPath: [String: Candidate] = [:]

        for rawPath in rawPaths {
            if cancelled.get() { return [] }
            let path = standardizedPath(rawPath)
            guard seen.insert(path).inserted else { continue }
            guard withinScope?.contains(path) != false,
                  directoryFilter?.contains(path) != false,
                  withinScope != nil || allowedRoots.isEmpty || allowedRoots.contains(where: { SearchVolume.contains(path, under: $0) }) else {
                continue
            }
            guard isAllowedPath(path, within: within, explicitLocations: explicitLocations) else { continue }
            guard parsed.filters.accepts(fileAt: path),
                  readsImages || !FileSearchKind.images.accepts(path, isFolder: false),
                  options.acceptsKind(path, isFolder: false) else {
                continue
            }

            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            let mode = info.st_mode & S_IFMT
            let isRegular = mode == S_IFREG
            let isDirectory = mode == S_IFDIR
            guard isRegular || isDirectory else { continue }
            let name = (path as NSString).lastPathComponent
            if isDirectory {
                let ext = (name as NSString).pathExtension.lowercased()
                guard !ext.isEmpty, ext != "app",
                      (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) == true else {
                    continue
                }
            }

            let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            let metadata = FileSearchMetadata(modified: mtime, size: isRegular ? Int64(info.st_size) : nil)
            guard options.accepts(metadata, since: since), parsed.filters.accepts(metadata) else { continue }

            let candidate = Candidate(
                path: path,
                name: name,
                metadata: metadata,
                isDataless: (info.st_flags & 0x4000_0000) != 0
            )
            if ranksByRelevance {
                relevanceWinners.append(candidate)
                if relevanceWinners.count >= limit { break }
            } else {
                let row = FileSearchResult(path: path, name: name, isDirectory: false, score: 0, metadata: metadata)
                guard best.couldAccept(row) else { continue }
                candidatesByPath[path] = candidate
                best.add(row)
            }
        }

        let winners: [Candidate] = ranksByRelevance
            ? relevanceWinners
            : best.sorted().compactMap { candidatesByPath[$0.path] }

        let deadline = ContinuousClock.now + .milliseconds(snippetBudgetMilliseconds)
        var snippetsExtracted = 0
        var hits: [ContentIndex.Hit] = []
        hits.reserveCapacity(winners.count)
        for winner in winners {
            if cancelled.get() { return [] }
            var snippet: String? = nil
            if snippetsExtracted < maxLiveSnippets && ContinuousClock.now < deadline,
               !winner.isDataless,
               let kind = ContentExtractor.kind(ofFileNamed: winner.name),
               supportsLightweightSnippet(kind: kind, fileSize: winner.metadata.size) {
                snippetsExtracted += 1
                if let text = ContentExtractor.extract(path: winner.path, kind: kind) {
                    snippet = ContentIndex.matchingSnippet(in: text, terms: terms)
                }
            }
            hits.append(ContentIndex.Hit(
                path: winner.path,
                snippet: snippet,
                metadata: options.showsMetadata ? winner.metadata : nil
            ))
        }
        return hits
    }

    private static func supportsLightweightSnippet(kind: ContentExtractor.Kind, fileSize: Int64?) -> Bool {
        switch kind {
        case .text:
            return (fileSize ?? 0) <= Int64(ContentExtractor.Kind.text.maxFileSize)
        case .docx, .pptx, .xlsx:
            return (fileSize ?? 0) <= maxOfficeSnippetFileSize
        case .pdf, .image:
            return false
        }
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
