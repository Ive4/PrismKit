// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 读写 ~/.config/mole/whitelist，直接复用 Mole 官方白名单格式。
struct MoleWhitelistStore: Sendable {
    static let moleDefaultPatterns: [String] = [
        "~/Library/Caches/ms-playwright",
        "~/Library/Caches/camoufox*",
        "~/Library/Caches/Cypress*",
        "~/.gradle/caches/*",
        "~/.gradle/daemon/*",
        "~/.ollama/models/*",
        "~/Library/Caches/com.nssurge.surge-mac/*",
        "~/Library/Application Support/com.nssurge.surge-mac/*",
        "~/Library/Caches/org.R-project.R/R/renv/*",
        "~/Library/Caches/JetBrains*",
        "~/Library/Caches/com.jetbrains.toolbox*",
        "~/Library/Caches/tealdeer/tldr-pages",
        "~/Library/Caches/tlrc",
        "~/Library/Application Support/JetBrains*",
        "~/Library/Caches/com.apple.finder",
        "~/Library/Mobile Documents*",
        "FINDER_METADATA",
        "DS_STORE",
    ]

    let fileURL: URL

    var exists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    init(fileURL: URL = MoleCLIBridge.defaultConfigDirectory()
        .appendingPathComponent("whitelist", isDirectory: false)) {
        self.fileURL = fileURL
    }

    func load() -> [String] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    func save(_ patterns: [String]) throws {
        let fm = FileManager.default
        var seen: Set<String> = []
        var cleaned: [String] = []
        for raw in patterns {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if seen.insert(trimmed).inserted {
                cleaned.append(trimmed)
            }
        }

        if cleaned.isEmpty {
            if fm.fileExists(atPath: fileURL.path) {
                try fm.removeItem(at: fileURL)
            }
            return
        }

        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var lines = [
            "# Mole Whitelist - Protected paths won't be deleted",
            "# mole_whitelist_format=2",
            "",
        ]
        lines.append(contentsOf: cleaned)
        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    @discardableResult
    func add(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [String] {
        let normalized = Self.normalizeForStorage(path, homeDirectory: homeDirectory)
        var current = exists ? load() : Self.moleDefaultPatterns
        guard !normalized.isEmpty else { return current }
        if !current.contains(normalized) {
            current.append(normalized)
            try save(current)
        }
        return current
    }

    @discardableResult
    func remove(_ path: String) throws -> [String] {
        let current = load().filter { $0 != path }
        try save(current)
        return current
    }

    @discardableResult
    func resetToDefaults() throws -> [String] {
        try save(Self.moleDefaultPatterns)
        return load()
    }

    static func normalizeForStorage(
        _ rawPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        var trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.hasPrefix("~/") || trimmed == "~" || trimmed.hasPrefix("$HOME") || !trimmed.hasPrefix("/") {
            return trimmed
        }
        let std = CleanerByteCalculator.standardizedPath(trimmed)
        let home = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        if std == home { return "~" }
        if std.hasPrefix(home + "/") {
            return "~" + String(std.dropFirst(home.count))
        }
        return std
    }

    static func matches(
        path: String,
        pattern: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        if matchesExpandedHome(path: path, pattern: pattern, homeDirectory: homeDirectory) {
            return true
        }
        if let realPtr = Darwin.realpath(homeDirectory.path, nil) {
            let realPath = String(cString: realPtr)
            Darwin.free(realPtr)
            if CleanerByteCalculator.standardizedPath(realPath) != CleanerByteCalculator.standardizedPath(homeDirectory.path) {
                return matchesExpandedHome(
                    path: path,
                    pattern: pattern,
                    homeDirectory: URL(fileURLWithPath: realPath, isDirectory: true)
                )
            }
        }
        return false
    }

    private static func matchesExpandedHome(
        path: String,
        pattern: String,
        homeDirectory: URL
    ) -> Bool {
        let stdPath = CleanerByteCalculator.standardizedPath(
            MoleModuleParsers.expandHomePath(path, homeDirectory: homeDirectory)
        )
        var expanded = MoleModuleParsers.expandHomePath(pattern, homeDirectory: homeDirectory)
        while expanded.count > 1, expanded.hasSuffix("/") {
            expanded.removeLast()
        }
        guard !expanded.isEmpty, expanded.hasPrefix("/") else { return false }

        if stdPath == expanded {
            return true
        }
        if expanded.hasSuffix("/*") {
            let prefix = String(expanded.dropLast(2))
            if stdPath == prefix || stdPath.hasPrefix(prefix + "/") {
                return true
            }
        } else if !expanded.contains("*"), stdPath.hasPrefix(expanded + "/") {
            return true
        }

        if expanded.contains("*") {
            if fnmatch(expanded, stdPath, 0) == 0 {
                return true
            }
            if fnmatch(expanded + "/*", stdPath, 0) == 0 {
                return true
            }
        }
        return false
    }

    static func isTrashProtected(
        in patterns: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let absTrash = homeDirectory.appendingPathComponent(".Trash").path
        let targets: Set<String> = [
            "~/.Trash",
            "~/.Trash/*",
            "$HOME/.Trash",
            "$HOME/.Trash/*",
            absTrash,
            absTrash + "/*",
        ]
        for raw in patterns {
            var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while trimmed.count > 1 && trimmed.hasSuffix("/") {
                trimmed.removeLast()
            }
            if targets.contains(trimmed) {
                return true
            }
        }
        return false
    }
}

/// 读写 ~/.config/mole/purge_paths，管理 `mo purge` 扫描的项目目录列表。
struct MolePurgePathsStore: Sendable {
    static let moleDefaultPaths: [String] = [
        "~/www",
        "~/dev",
        "~/Projects",
        "~/GitHub",
        "~/Code",
        "~/Workspace",
        "~/Repos",
        "~/Development",
        "~/Developer",
        "~/.codex/worktrees",
        "~/.claude/worktrees",
        "~/.t3/worktrees",
    ]

    let fileURL: URL

    var exists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    init(fileURL: URL = MoleCLIBridge.defaultConfigDirectory()
        .appendingPathComponent("purge_paths", isDirectory: false)) {
        self.fileURL = fileURL
    }

    func load() -> [String] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    func save(_ paths: [String]) throws {
        let fm = FileManager.default
        var seen: Set<String> = []
        var cleaned: [String] = []
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if seen.insert(trimmed).inserted {
                cleaned.append(trimmed)
            }
        }

        if cleaned.isEmpty {
            if fm.fileExists(atPath: fileURL.path) {
                try fm.removeItem(at: fileURL)
            }
            return
        }

        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lines = [
            "# Mole Purge Paths - Custom project directories",
            "# Add one path per line (supports ~ for home directory)",
            "",
        ]
        lines.append(contentsOf: cleaned)
        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    @discardableResult
    func add(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [String] {
        let normalized = MoleWhitelistStore.normalizeForStorage(path, homeDirectory: homeDirectory)
        var current = load()
        guard !normalized.isEmpty else { return current }
        if !current.contains(normalized) {
            current.append(normalized)
            try save(current)
        }
        return current
    }

    @discardableResult
    func remove(_ path: String) throws -> [String] {
        let current = load().filter { $0 != path }
        try save(current)
        return current
    }
}

enum MoleOutputParser {
    private static let ansiCSI = try! NSRegularExpression(pattern: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]")
    private static let ansiOSC = try! NSRegularExpression(pattern: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)")
    private static let ansiSingle = try! NSRegularExpression(pattern: "\u{001B}[@-_]")
    private static let sizeRegex = try! NSRegularExpression(
        pattern: "(\\d+(?:\\.\\d+)?)\\s*(TiB|GiB|MiB|KiB|TB|GB|MB|KB|B)\\b",
        options: [.caseInsensitive]
    )

    static func stripANSI(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: "\r", with: "\n")
        for regex in [ansiOSC, ansiCSI, ansiSingle] {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        return result
    }

    static func parseFirstByteSize(_ text: String) -> Int64? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = sizeRegex.matches(in: text, range: range)
        guard let first = matches.first,
              let numRange = Range(first.range(at: 1), in: text),
              let unitRange = Range(first.range(at: 2), in: text),
              let value = Double(text[numRange])
        else { return nil }
        return bytesFrom(value: value, unit: String(text[unitRange]))
    }

    static func parseByteSize(_ text: String) -> Int64? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = sizeRegex.matches(in: text, range: range)
        guard let last = matches.last,
              let numRange = Range(last.range(at: 1), in: text),
              let unitRange = Range(last.range(at: 2), in: text),
              let value = Double(text[numRange])
        else { return nil }
        return bytesFrom(value: value, unit: String(text[unitRange]))
    }

    private static func bytesFrom(value: Double, unit: String) -> Int64? {
        let multiplier: Double
        switch unit.lowercased() {
        case "tb", "tib": multiplier = 1_000_000_000_000
        case "gb", "gib": multiplier = 1_000_000_000
        case "mb", "mib": multiplier = 1_000_000
        case "kb", "kib": multiplier = 1_000
        case "b": multiplier = 1
        default: return nil
        }
        return Int64((value * multiplier).rounded())
    }

    /// 解析 Mole 导出的 ~/.config/mole/clean-list.txt 结构化预扫描清单与汇总体积。
    static func parseCleanListFileWithSummary(_ content: String) -> (items: [MolePreviewItem], summaryBytes: Int64?) {
        var currentSection = L("系统与缓存")
        var items: [MolePreviewItem] = []
        var summaryBytes: Int64?

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("===") && line.hasSuffix("===") && line.count > 6 {
                let inner = line.dropFirst(3).dropLast(3).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty {
                    currentSection = inner
                }
                continue
            }

            if line.hasPrefix("#") {
                if isSummaryLine(line.lowercased()), let bytes = parseFirstByteSize(line) {
                    summaryBytes = bytes
                }
                continue
            }

            let pathPart: String
            let commentPart: String
            if let range = line.range(of: "  # ") {
                pathPart = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                commentPart = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let range = line.range(of: " # ") {
                pathPart = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                commentPart = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                pathPart = line
                commentPart = ""
            }

            guard !pathPart.isEmpty else { continue }

            let lowerComment = commentPart.lowercased()
            let isDuplicate = lowerComment.contains("counted under")
            let bytes = parseFirstByteSize(commentPart) ?? 0
            if bytes == 0 && !lowerComment.contains("unknown") {
                continue
            }

            let sizeText: String = {
                let nsComment = commentPart as NSString
                let matches = sizeRegex.matches(
                    in: commentPart,
                    range: NSRange(location: 0, length: nsComment.length)
                )
                if let first = matches.first, let matchRange = Range(first.range, in: commentPart) {
                    return String(commentPart[matchRange])
                }
                return L("未知大小")
            }()

            let section = (pathPart.contains("/.Trash/") || pathPart.hasSuffix("/.Trash"))
                ? L("废纸篓（~/.Trash）")
                : currentSection

            let lastComponent = (pathPart as NSString).lastPathComponent
            let title = lastComponent.isEmpty ? pathPart : lastComponent

            items.append(MolePreviewItem(
                id: "\(items.count)-\(pathPart)",
                section: section,
                title: title,
                path: pathPart,
                sizeText: sizeText,
                estimatedBytes: bytes,
                isDuplicateUnderAncestor: isDuplicate
            ))
        }

        return (items, summaryBytes)
    }

    static func parseCleanListFile(_ content: String) -> [MolePreviewItem] {
        parseCleanListFileWithSummary(content).items
    }

    static func parseDryRunWithExportFile(stdout: String, cleanListURL: URL) -> MolePreviewResult {
        let stdoutParsed = parseDryRunDetails(stdout)
        if let listText = try? String(contentsOf: cleanListURL, encoding: .utf8) {
            let parsed = parseCleanListFileWithSummary(listText)
            if !parsed.items.isEmpty {
                let listNonDuplicateTotal = parsed.items
                    .filter { !$0.isDuplicateUnderAncestor }
                    .reduce(Int64(0)) { $0 + $1.estimatedBytes }
                let authoritativeTotal = parsed.summaryBytes ?? stdoutParsed.summaryBytes ?? listNonDuplicateTotal
                return MolePreviewResult(
                    items: parsed.items,
                    estimatedTotalBytes: authoritativeTotal,
                    rawOutput: stdoutParsed.result.rawOutput,
                    skippedSystemCount: stdoutParsed.result.skippedSystemCount
                )
            }
        }
        return stdoutParsed.result
    }

    static func parseDryRun(_ raw: String) -> MolePreviewResult {
        parseDryRunDetails(raw).result
    }

    private static func parseDryRunDetails(_ raw: String) -> (result: MolePreviewResult, summaryBytes: Int64?) {
        let cleaned = stripANSI(raw)
        var currentSection = L("系统与缓存")
        var items: [MolePreviewItem] = []
        var summaryBytes: Int64?
        var skippedSystemCount = 0

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let lower = line.lowercased()
            if (lower.contains("sudo") || lower.contains("administrator") || lower.contains("system cache") || lower.contains("system-level"))
                && (lower.contains("skip") || lower.contains("without") || lower.contains("requires") || lower.contains("need") || lower.contains("跳过"))
            {
                skippedSystemCount += 1
            }

            if isDiskStatusLine(lower) {
                continue
            }

            if isSummaryLine(lower), let bytes = parseFirstByteSize(line) {
                summaryBytes = bytes
                continue
            }

            if let header = extractSectionHeader(line) {
                currentSection = header
                continue
            }

            let nsLine = line as NSString
            let matches = sizeRegex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
            guard let match = matches.last,
                  let matchRange = Range(match.range, in: line),
                  let bytes = parseByteSize(String(line[matchRange]))
            else { continue }

            let sizeText = String(line[matchRange])
            var title = String(line[..<matchRange.lowerBound])
                .trimmingCharacters(in: CharacterSet(charactersIn: " •-*·•→|:：()[]\t"))
            if title.isEmpty {
                title = String(line[matchRange.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " •-*·•→|:：()[]\t"))
            }
            if title.isEmpty {
                title = line
            }
            guard bytes > 0 else { continue }

            items.append(MolePreviewItem(
                id: "\(items.count)-\(title)",
                section: currentSection,
                title: title,
                path: nil,
                sizeText: sizeText,
                estimatedBytes: bytes
            ))
        }

        let computedTotal = items.reduce(Int64(0)) { $0 + $1.estimatedBytes }
        let estimatedTotal = summaryBytes ?? computedTotal

        let result = MolePreviewResult(
            items: items,
            estimatedTotalBytes: estimatedTotal,
            rawOutput: cleaned,
            skippedSystemCount: skippedSystemCount
        )
        return (result, summaryBytes)
    }

    static func parseCleanSummary(_ raw: String) -> Int64 {
        let cleaned = stripANSI(raw)
        var best: Int64 = 0
        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            if isDiskStatusLine(lower) { continue }
            if isSummaryLine(lower), let bytes = parseFirstByteSize(line) {
                best = max(best, bytes)
            }
        }
        return best
    }

    private static func isDiskStatusLine(_ lower: String) -> Bool {
        lower.contains("free space")
            || lower.contains("disk still")
            || lower.contains("available")
            || lower.contains("capacity")
            || lower.contains("running in non-interactive")
            || lower.contains("| free space")
            || lower.hasPrefix("apple m")
            || lower.contains("arm64 |")
            || lower.contains("x86_64 |")
    }

    private static func isSummaryLine(_ lower: String) -> Bool {
        if isDiskStatusLine(lower) { return false }
        return lower.contains("potential space")
            || lower.contains("potential cleanup")
            || lower.contains("space freed")
            || lower.contains("total freed")
            || lower.contains("total space")
            || lower.contains("removed:")
            || lower.hasPrefix("removed ")
            || lower.hasPrefix("total")
            || lower.contains("可释放")
            || lower.contains("已释放")
            || lower.contains("总计")
    }

    private static func extractSectionHeader(_ line: String) -> String? {
        for prefix in ["==>", "▶", "▸", "◆", "→"] {
            if line.hasPrefix(prefix) {
                let title = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty && parseByteSize(title) == nil {
                    return title
                }
            }
        }
        return nil
    }
}

enum CleanerRemovalPolicy: Sendable {
    case standardCache
    case uninstallOrLeftover
    case explicitUserFile
}

/// 对用户逐项勾选后删除的路径做兜底安全校验，防止误删系统目录、用户核心数据、符号链接或 PrismKit 自身存储。
enum MoleSelectedPathGuard {
    private static let protectedPreferencePrefixes: [String] = [
        "com.apple.",
        "apple.",
        "group.com.apple.",
        "systemgroup.com.apple.",
        ".globalpreferences",
        "byhost",
        "loginwindow",
        "pbs.",
        "sharedfilelistd",
        "contextstoreagent",
        "localizationswitcherd",
        "diagnostics_agent",
        "familycircled",
    ]

    private static let protectedAppTokens: [String] = [
        "prismkit",
        "macshun",
        "winshun",
        "io.github.lingcore.winshun",
    ]

    private static let sensitiveHomeSubtrees: [String] = [
        ".ssh",
        ".gnupg",
        ".aws",
        ".kube",
        "Library/Keychains",
        "Library/Preferences",
        "Library/Mobile Documents",
        "Library/Application Support/MobileSync",
        "Library/Application Support/PrismKit",
        "Library/Application Support/MacShun",
        "Library/Application Support/WinShun",
        "Library/Caches/io.github.lingcore.winshun",
        "Library/Caches/PrismKit",
        "Library/Caches/MacShun",
    ]

    private static func resolvedPaths(
        _ path: String,
        homeDirectory: URL
    ) -> (standardized: String, effectivePath: String, canonicalPath: String, canonicalHome: String, canonicalParent: String, leaf: String)? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/") else { return nil }

        let standardizedURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        let standardized = trimTrailingSlash(standardizedURL.path)

        var st = stat()
        if lstat(standardized, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            return nil
        }

        let rawHome = trimTrailingSlash(homeDirectory.standardizedFileURL.path)
        let canonicalHome = trimTrailingSlash(homeDirectory.standardizedFileURL.resolvingSymlinksInPath().path)
        let canonicalParent = trimTrailingSlash(standardizedURL.deletingLastPathComponent().resolvingSymlinksInPath().path)
        let leaf = standardizedURL.lastPathComponent
        let canonicalPath = canonicalParent == "/" ? "/\(leaf)" : "\(canonicalParent)/\(leaf)"

        let effectivePath: String = {
            if standardized == rawHome { return canonicalHome }
            if standardized.hasPrefix(rawHome + "/") {
                return canonicalHome + String(standardized.dropFirst(rawHome.count))
            }
            return canonicalPath
        }()

        return (standardized, effectivePath, canonicalPath, canonicalHome, canonicalParent, leaf)
    }

    static func isSafeSelectedPath(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        guard let resolved = resolvedPaths(path, homeDirectory: homeDirectory) else { return false }
        let effectivePath = resolved.effectivePath
        let canonicalPath = resolved.canonicalPath
        let canonicalHome = resolved.canonicalHome

        // 1. 绝不允许删除系统核心根路径
        let exactSystemRoots: Set<String> = [
            "/", "/Users", "/Volumes", "/private", "/var", "/var/folders", "/private/var/folders",
        ]
        if exactSystemRoots.contains(effectivePath) || exactSystemRoots.contains(canonicalPath) {
            return false
        }
        let prefixSystemRoots = [
            "/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc",
            "/var/db", "/private/var/db", "/Library", "/Applications",
        ]
        for root in prefixSystemRoots {
            if matchesExactOrDescendant(canonicalPath, root: root) || matchesExactOrDescendant(effectivePath, root: root) {
                return false
            }
        }

        // 2. 绝不允许删除用户主目录根路径、关键容器根或个人资料目录
        let exactProtectedRelative = [
            "",
            "Library",
            "Library/Application Support",
            "Library/Caches",
            "Library/Logs",
            ".Trash",
        ]
        for rel in exactProtectedRelative {
            let full = rel.isEmpty ? canonicalHome : "\(canonicalHome)/\(rel)"
            if effectivePath == full {
                return false
            }
        }

        let prefixProtectedRelative = [
            "Desktop",
            "Documents",
            "Pictures",
            "Movies",
            "Music",
            "Public",
            ".ssh",
            ".gnupg",
            ".aws",
            ".kube",
            "Library/Keychains",
            "Library/Preferences",
            "Library/Mobile Documents",
            "Library/CloudStorage",
            "Library/Application Support/MobileSync",
            "Library/Application Support/PrismKit",
            "Library/Application Support/MacShun",
            "Library/Application Support/WinShun",
            "Library/Caches/io.github.lingcore.winshun",
            "Library/Caches/PrismKit",
            "Library/Caches/MacShun",
        ]
        for rel in prefixProtectedRelative {
            let full = "\(canonicalHome)/\(rel)"
            if matchesExactOrDescendant(effectivePath, root: full) {
                return false
            }
        }

        // 3. 仅允许主目录下或系统临时编译缓存目录 (/var/folders) 中的具体条目
        if effectivePath.hasPrefix(canonicalHome + "/") {
            return true
        }
        if canonicalPath.hasPrefix("/private/var/folders/") || canonicalPath.hasPrefix("/var/folders/") {
            return true
        }
        return false
    }

    /// 针对“应用卸载与卸载残留”场景扩充的安全守卫：
    /// 除标准缓存路径外，允许直接位于 ~/Library/Preferences 下的非苹果/非自身偏好条目，以及标准应用目录下的第三方 .app 包。
    static func isSafeUninstallPath(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        if isSafeSelectedPath(path, homeDirectory: homeDirectory) {
            return true
        }

        guard let resolved = resolvedPaths(path, homeDirectory: homeDirectory) else { return false }
        let lowerLeaf = resolved.leaf.lowercased()

        // 1. 允许直接位于 ~/Library/Preferences 下的非系统/非自身第三方配置文件或目录
        let canonicalPrefsDir = "\(resolved.canonicalHome)/Library/Preferences"
        if resolved.canonicalParent == canonicalPrefsDir || resolved.effectivePath == "\(canonicalPrefsDir)/\(resolved.leaf)" {
            guard !lowerLeaf.isEmpty, !lowerLeaf.hasPrefix(".") else { return false }
            if protectedPreferencePrefixes.contains(where: { lowerLeaf.hasPrefix($0) }) {
                return false
            }
            if protectedAppTokens.contains(where: { lowerLeaf.contains($0) }) {
                return false
            }
            return true
        }

        // 2. 允许标准应用目录下的非苹果/非自身 .app 包
        guard lowerLeaf.hasSuffix(".app"), lowerLeaf.count > 4 else { return false }
        if ["prismkit.app", "macshun.app", "winshun.app"].contains(lowerLeaf) {
            return false
        }

        let allowedAppParents: Set<String> = [
            "/Applications",
            "/Library/Input Methods",
            "\(resolved.canonicalHome)/Applications",
        ]
        guard allowedAppParents.contains(resolved.canonicalParent) else { return false }

        if let bundle = Bundle(path: resolved.standardized),
           let bundleID = bundle.bundleIdentifier?.lowercased(),
           bundleID.hasPrefix("com.apple.") || bundleID == "io.github.lingcore.winshun"
        {
            return false
        }
        return true
    }

    /// 针对“大文件 / 旧安装包”单文件显式清理的安全守卫：
    /// 严格要求目标为普通文件（非目录、非符号链接），且不得位于系统目录或钥匙串/偏好/凭据等敏感路径下。
    static func isSafeExplicitUserFilePath(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        guard let resolved = resolvedPaths(path, homeDirectory: homeDirectory) else { return false }

        var st = stat()
        guard Darwin.lstat(resolved.standardized, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG
        else { return false }

        let forbiddenSystemPrefixes = [
            "/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc",
            "/var/db", "/private/var/db", "/Library", "/Applications",
        ]
        for root in forbiddenSystemPrefixes {
            if matchesExactOrDescendant(resolved.canonicalPath, root: root)
                || matchesExactOrDescendant(resolved.effectivePath, root: root)
            {
                return false
            }
        }

        let userLibrary = "\(resolved.canonicalHome)/Library"
        let homebrewCache = "\(userLibrary)/Caches/Homebrew"
        if matchesExactOrDescendant(resolved.effectivePath, root: userLibrary)
            && !matchesExactOrDescendant(resolved.effectivePath, root: homebrewCache)
        {
            return false
        }

        for rel in sensitiveHomeSubtrees {
            let full = "\(resolved.canonicalHome)/\(rel)"
            if matchesExactOrDescendant(resolved.effectivePath, root: full) {
                return false
            }
        }

        let lowerLeaf = resolved.leaf.lowercased()
        let protectedHomeFiles: Set<String> = [
            ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile",
            ".gitconfig", ".npmrc", ".pypirc", ".netrc",
        ]
        if resolved.canonicalParent == resolved.canonicalHome && protectedHomeFiles.contains(lowerLeaf) {
            return false
        }

        if resolved.effectivePath.hasPrefix(resolved.canonicalHome + "/") {
            return true
        }
        if matchesExactOrDescendant(resolved.canonicalPath, root: "/Users/Shared") {
            return true
        }
        return false
    }

    private static func matchesExactOrDescendant(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

/// 通过外部子进程安装并调用开源 tw93/Mole CLI（不捆绑、不拷贝任何 GPL-3.0 源码）。
final class MoleCLIBridge: @unchecked Sendable {
    static let officialInstallScriptURL = URL(
        string: "https://raw.githubusercontent.com/tw93/mole/main/install.sh"
    )!

    private let activeProcesses = Locked<[String: Process]>([:])

    static func defaultInstallPrefix(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".local/bin", isDirectory: true)
    }

    static func defaultConfigDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".config/mole", isDirectory: true)
    }

    static func validateInstallScript(_ data: Data) -> Bool {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#!/bin/bash") || trimmed.hasPrefix("#!/usr/bin/env bash") else {
            return false
        }
        return trimmed.contains("Mole")
    }

    static func detectExecutable(
        customPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let fm = FileManager.default
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []

        if !trimmedCustom.isEmpty {
            let expanded: String
            if trimmedCustom == "~" {
                expanded = homeDirectory.path
            } else if trimmedCustom.hasPrefix("~/") {
                expanded = homeDirectory.appendingPathComponent(String(trimmedCustom.dropFirst(2))).path
            } else {
                expanded = trimmedCustom
            }
            candidates.append(expanded)
        }

        candidates.append(contentsOf: [
            homeDirectory.appendingPathComponent(".local/bin/mo").path,
            "/opt/homebrew/bin/mo",
            "/usr/local/bin/mo",
            homeDirectory.appendingPathComponent(".local/bin/mole").path,
            "/opt/homebrew/bin/mole",
            "/usr/local/bin/mole",
        ])

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    func probe(customPath: String) async -> MoleAvailability {
        guard let executable = Self.detectExecutable(customPath: customPath) else {
            return .notFound
        }
        do {
            let result = try await runProcess(
                executablePath: executable,
                arguments: ["--version"],
                taskKey: "probe-\(UUID().uuidString)",
                timeoutSeconds: 5,
                onLogLine: { _ in }
            )
            let cleaned = MoleOutputParser.stripANSI(result.output)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let versionLine = cleaned
                .components(separatedBy: .newlines)
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "CLI"
            return .available(path: executable, version: versionLine)
        } catch {
            return .available(path: executable, version: "CLI")
        }
    }

    func installMole(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        onStatus: @escaping @Sendable (String) -> Void,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> MoleAvailability {
        let fm = FileManager.default
        let prefixDir = Self.defaultInstallPrefix(homeDirectory: homeDirectory)
        let configDir = Self.defaultConfigDirectory(homeDirectory: homeDirectory)
        try fm.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)

        onStatus(L("正在从 GitHub 下载 Mole 安装脚本…"))
        try Task.checkCancellation()

        var request = URLRequest(url: Self.officialInstallScriptURL)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "PrismKit.MoleInstall",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: L("下载安装脚本失败（HTTP %ld）", http.statusCode)]
            )
        }
        guard Self.validateInstallScript(data) else {
            throw NSError(
                domain: "PrismKit.MoleInstall",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: L("下载到的安装脚本格式无效，请检查网络或代理设置")]
            )
        }

        let tempScript = fm.temporaryDirectory
            .appendingPathComponent("prismkit-mole-install-\(UUID().uuidString).sh", isDirectory: false)
        try data.write(to: tempScript, options: .atomic)
        defer { try? fm.removeItem(at: tempScript) }

        onStatus(L("正在安装 Mole 到 ~/.local/bin…"))
        try Task.checkCancellation()

        let result = try await runProcess(
            executablePath: "/bin/bash",
            arguments: [tempScript.path, "--prefix", prefixDir.path, "--config", configDir.path],
            homeDirectory: homeDirectory,
            extraPathPrefix: prefixDir.path,
            taskKey: "installMole",
            timeoutSeconds: 180,
            onLogLine: onLogLine
        )
        try Task.checkCancellation()

        guard result.exitCode == 0 else {
            throw NSError(
                domain: "PrismKit.MoleInstall",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: L("安装脚本退出（状态码 %ld），请展开日志查看详情", Int(result.exitCode))]
            )
        }

        let installedPath = prefixDir.appendingPathComponent("mo").path
        let availability = await probe(customPath: installedPath)
        if case .available = availability {
            return availability
        }
        if let fallback = Self.detectExecutable(customPath: "", homeDirectory: homeDirectory) {
            return await probe(customPath: fallback)
        }
        throw NSError(
            domain: "PrismKit.MoleInstall",
            code: -2,
            userInfo: [NSLocalizedDescriptionKey: L("安装脚本已执行，但未找到可执行的 mo 命令")]
        )
    }

    func runClean(
        executablePath: String,
        dryRun: Bool,
        taskKey: String = "clean",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> (exitCode: Int32, output: String) {
        let args = dryRun ? ["clean", "--dry-run"] : ["clean"]
        return try await runProcess(
            executablePath: executablePath,
            arguments: args,
            taskKey: taskKey,
            timeoutSeconds: 300,
            onLogLine: onLogLine
        )
    }

    func runUninstallList(
        executablePath: String,
        taskKey: String = "uninstallList",
        onLogLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> [MoleInstalledApp] {
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["uninstall", "--list"],
            taskKey: taskKey,
            timeoutSeconds: 60,
            onLogLine: onLogLine
        )
        return MoleModuleParsers.parseUninstallAppList(result.output)
    }

    func runUninstallDryRun(
        executablePath: String,
        app: MoleInstalledApp,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "uninstallPlan",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> MoleUninstallPlan {
        let targetName = app.uninstallName.isEmpty ? app.name : app.uninstallName
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["uninstall", "--dry-run", "--with-data", targetName],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 120,
            onLogLine: onLogLine
        )
        return MoleModuleParsers.parseUninstallDryRun(result.output, app: app, homeDirectory: homeDirectory)
    }

    func runInstallerDryRun(
        executablePath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "installer",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> [MoleInstallerItem] {
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["installer", "--dry-run", "--debug"],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 120,
            onLogLine: onLogLine
        )
        return MoleModuleParsers.parseInstallerDryRun(result.output, homeDirectory: homeDirectory)
    }

    func runPurgeDryRun(
        executablePath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "purge",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> [MolePurgeItem] {
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["purge", "--dry-run"],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 180,
            onLogLine: onLogLine
        )
        return MoleModuleParsers.parsePurgeDryRun(result.output, homeDirectory: homeDirectory)
    }

    func runAnalyze(
        executablePath: String,
        targetPath: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "analyze",
        onLogLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> MoleAnalyzeResult {
        var args = ["analyze", "--json"]
        if let targetPath, !targetPath.isEmpty {
            args.append(targetPath)
        }
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: args,
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 180,
            onLogLine: onLogLine
        )
        if let parsed = MoleModuleParsers.parseAnalyzeJSON(result.output) {
            return parsed
        }
        throw NSError(
            domain: "PrismKit.MoleAnalyze",
            code: Int(result.exitCode),
            userInfo: [NSLocalizedDescriptionKey: L("磁盘分析未能返回有效数据（状态码 %ld）", Int(result.exitCode))]
        )
    }

    func runOptimizeDryRun(
        executablePath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "optimize",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> MoleOptimizePreview {
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["optimize", "--dry-run"],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 120,
            onLogLine: onLogLine
        )
        return MoleModuleParsers.parseOptimizeDryRun(result.output)
    }

    func runSlimDryRun(
        executablePath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "slim",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> MoleSlimPreview {
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["slim", "--dry-run", "--debug"],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 180,
            onLogLine: onLogLine
        )
        return MoleModuleParsers.parseSlimDryRun(result.output)
    }

    func runHistory(
        executablePath: String,
        limit: Int = 50,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "history"
    ) async throws -> [MoleHistorySession] {
        let result = try await runProcess(
            executablePath: executablePath,
            arguments: ["history", "--json", "--limit", "\(max(1, min(200, limit)))"],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 30,
            onLogLine: { _ in }
        )
        return MoleModuleParsers.parseHistoryJSON(result.output)
    }

    func runUpdate(
        executablePath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "updateMole",
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> (exitCode: Int32, output: String) {
        try await runProcess(
            executablePath: executablePath,
            arguments: ["update"],
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: 180,
            onLogLine: onLogLine
        )
    }

    static let sudoWrapperScript = #"""
    set -e
    PROMPT_MSG="$1"
    MO_BIN="$2"
    shift 2
    if ! /usr/bin/sudo -n true 2>/dev/null; then
      PW=$(/usr/bin/osascript \
        -e 'on run argv' \
        -e 'display dialog (item 1 of argv) default answer "" with title "PrismKit" with icon caution with hidden answer' \
        -e 'return text returned of result' \
        -e 'end run' -- "$PROMPT_MSG" 2>/dev/null) || { echo "PRISMKIT_AUTH_CANCELED"; exit 125; }
      if [ -z "$PW" ]; then
        echo "PRISMKIT_AUTH_CANCELED"
        exit 125
      fi
      if ! printf '%s\n' "$PW" | /usr/bin/sudo -S -p '' -v >/dev/null 2>&1; then
        unset PW
        echo "PRISMKIT_AUTH_FAILED"
        exit 126
      fi
      unset PW
    fi
    exec "$MO_BIN" "$@"
    """#

    /// 以普通用户身份先获取 sudo 凭据再 `exec` 到 `mo`，避免直接以 root (`EUID=0`) 启动被 Mole 拒绝。
    func runPrivilegedMole(
        executablePath: String,
        arguments: [String],
        promptMessage: String = L("请输入管理员密码以继续"),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "privileged",
        timeoutSeconds: TimeInterval = 300,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> (exitCode: Int32, output: String) {
        let args = ["-c", Self.sudoWrapperScript, "--", promptMessage, executablePath] + arguments
        return try await runProcess(
            executablePath: "/bin/bash",
            arguments: args,
            homeDirectory: homeDirectory,
            taskKey: taskKey,
            timeoutSeconds: timeoutSeconds,
            onLogLine: onLogLine
        )
    }

    static func posixShellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func removePathsPrivileged(
        _ paths: [String],
        mode: CleanerDeletionMode,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws {
        let safePaths = paths
            .map { CleanerByteCalculator.standardizedPath($0) }
            .filter { MoleSelectedPathGuard.isSafeUninstallPath($0, homeDirectory: homeDirectory) }
        guard !safePaths.isEmpty else { return }

        let trashDir = homeDirectory.appendingPathComponent(".Trash", isDirectory: true).path
        var commands: [String] = []
        for path in safePaths {
            let quoted = posixShellQuote(path)
            if mode == .trash {
                let baseName = (path as NSString).lastPathComponent
                let destName = "\(baseName)-\(UUID().uuidString.prefix(8))"
                let destQuoted = posixShellQuote("\(trashDir)/\(destName)")
                commands.append("mv -f \(quoted) \(destQuoted)")
            } else {
                commands.append("rm -rf \(quoted)")
            }
        }
        let scriptCmd = commands.joined(separator: " && ")

        let result = try await MoleCLIBridge().runProcess(
            executablePath: "/usr/bin/osascript",
            arguments: [
                "-e", "on run argv",
                "-e", "do shell script (item 1 of argv) with administrator privileges",
                "-e", "end run",
                "--", scriptCmd,
            ],
            homeDirectory: homeDirectory,
            timeoutSeconds: 60,
            onLogLine: { _ in }
        )
        if result.exitCode != 0 {
            throw NSError(
                domain: "PrismKit.MolePrivilegedRemove",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: result.output.trimmingCharacters(in: .whitespacesAndNewlines)]
            )
        }
    }

    func cancel(taskKey: String) {
        let process = activeProcesses.update { map -> Process? in
            map.removeValue(forKey: taskKey)
        }
        if let process, process.isRunning {
            process.terminate()
        }
    }

    func cancel() {
        cancelAll()
    }

    func cancelAll() {
        let processes = activeProcesses.update { map -> [Process] in
            let list = Array(map.values)
            map.removeAll()
            return list
        }
        for process in processes where process.isRunning {
            process.terminate()
        }
    }

    static func removeSelectedItems(
        _ items: [MolePreviewItem],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        mode: CleanerDeletionMode = .permanent,
        allowAppBundle: Bool = false,
        policy: CleanerRemovalPolicy? = nil,
        onProgress: @escaping @Sendable (String, Int, Int, Int64) -> Void = { _, _, _, _ in }
    ) async -> CleanerRunReport {
        await FastFileRemover.removeSelectedItems(
            items,
            homeDirectory: homeDirectory,
            mode: mode,
            allowAppBundle: allowAppBundle,
            policy: policy,
            onProgress: onProgress
        )
    }

    func runProcess(
        executablePath: String,
        arguments: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraPathPrefix: String? = nil,
        taskKey: String = UUID().uuidString,
        timeoutSeconds: TimeInterval,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> (exitCode: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice

            var env = ProcessInfo.processInfo.environment
            let localBin = Self.defaultInstallPrefix(homeDirectory: homeDirectory).path
            var pathComponents = [localBin, "/opt/homebrew/bin", "/usr/local/bin"]
            if let extraPathPrefix, !extraPathPrefix.isEmpty {
                pathComponents.insert(extraPathPrefix, at: 0)
            }
            let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = pathComponents.joined(separator: ":") + ":" + basePath
            env["HOME"] = homeDirectory.path
            env["NO_COLOR"] = "1"
            env["TERM"] = "dumb"
            process.environment = env

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let buffer = Locked<Data>(Data())
            let finished = Locked<Bool>(false)

            let readHandle = pipe.fileHandleForReading
            readHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                buffer.update { $0.append(chunk) }
                if let text = String(data: chunk, encoding: .utf8) {
                    let clean = MoleOutputParser.stripANSI(text)
                    if !clean.isEmpty {
                        onLogLine(clean)
                    }
                }
            }

            let timeoutItem = DispatchWorkItem { [weak process] in
                if let process, process.isRunning {
                    process.terminate()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + timeoutSeconds,
                execute: timeoutItem
            )

            process.terminationHandler = { [weak self] proc in
                timeoutItem.cancel()
                readHandle.readabilityHandler = nil
                let remaining = readHandle.readDataToEndOfFile()
                if !remaining.isEmpty {
                    buffer.update { $0.append(remaining) }
                    if let text = String(data: remaining, encoding: .utf8) {
                        let clean = MoleOutputParser.stripANSI(text)
                        if !clean.isEmpty {
                            onLogLine(clean)
                        }
                    }
                }
                self?.activeProcesses.update { map in
                    if map[taskKey] === proc {
                        map.removeValue(forKey: taskKey)
                    }
                }
                let shouldResume = finished.update { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                guard shouldResume else { return }
                let fullOutput = String(data: buffer.get(), encoding: .utf8) ?? ""
                continuation.resume(returning: (proc.terminationStatus, fullOutput))
            }

            do {
                let displaced = activeProcesses.update { map -> Process? in
                    let previous = map[taskKey]
                    map[taskKey] = process
                    return previous
                }
                if let displaced, displaced !== process, displaced.isRunning {
                    displaced.terminate()
                }
                try process.run()
            } catch {
                timeoutItem.cancel()
                readHandle.readabilityHandler = nil
                activeProcesses.update { map in
                    if map[taskKey] === process {
                        map.removeValue(forKey: taskKey)
                    }
                }
                let shouldResume = finished.update { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
