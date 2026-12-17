// SPDX-License-Identifier: MIT

import Foundation

enum MoleModuleParsers {
    private static let trailingSizeRegex = try! NSRegularExpression(
        pattern: "^(.+?)\\s{2,}(\\d+(?:\\.\\d+)?\\s*(?:TiB|GiB|MiB|KiB|TB|GB|MB|KB|B))\\s*$",
        options: [.caseInsensitive]
    )

    static func expandHomePath(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        if trimmed == "~" || trimmed == "$HOME" {
            return home
        }
        if trimmed.hasPrefix("~/") {
            return home + "/" + String(trimmed.dropFirst(2))
        }
        if trimmed.hasPrefix("$HOME/") {
            return home + "/" + String(trimmed.dropFirst(6))
        }
        return trimmed
    }

    static func abbreviateHomePath(
        _ path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let std = CleanerByteCalculator.standardizedPath(path)
        let home = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        if std == home { return "~" }
        if std.hasPrefix(home + "/") {
            return "~" + String(std.dropFirst(home.count))
        }
        return std
    }

    /// 过滤终端纯旋转动画帧，避免扫描时刷屏重绘。
    static func isSpinnerOnlyChunk(_ chunk: String) -> Bool {
        let spinnerChars = CharacterSet(charactersIn: "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⠖⠲⠴⠦")
        let cleaned = MoleOutputParser.stripANSI(chunk)
        let lines = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return true }
        for line in lines {
            guard let firstScalar = line.unicodeScalars.first, spinnerChars.contains(firstScalar) else {
                return false
            }
            let lower = line.lowercased()
            if !(lower.contains("scanning") || lower.contains("calculating") || lower.contains("analyzing")) {
                return false
            }
        }
        return true
    }

    /// 从 `mo clean --dry-run` 流式输出中提取实时扫描提示与累计发现字节数增量。
    static func parseCleanStreamUpdate(_ chunk: String) -> (sectionHint: String?, discoveredBytesDelta: Int64) {
        let cleaned = MoleOutputParser.stripANSI(chunk)
        var hint: String?
        var delta: Int64 = 0

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("➤") {
                let text = line.dropFirst(1).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    hint = String(text.prefix(80))
                }
                continue
            }
            if line.hasPrefix("○") && line.lowercased().contains("dry") {
                if let bytes = MoleOutputParser.parseFirstByteSize(line), bytes > 0 {
                    delta += bytes
                }
            }
        }
        if hint == nil {
            hint = parseCleanProgressHint(chunk)
        }
        return (hint, delta)
    }

    /// 从 `mo clean --dry-run` 流式输出中提取实时扫描提示。
    static func parseCleanProgressHint(_ chunk: String) -> String? {
        let cleaned = MoleOutputParser.stripANSI(chunk)
        for rawLine in cleaned.components(separatedBy: .newlines).reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            for prefix in ["==>", "➤", "▶", "▸", "◆", "⠖", "⠲", "⠴", "⠦"] {
                if line.hasPrefix(prefix) {
                    let text = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty && !text.lowercased().contains("dry run") {
                        return String(text.prefix(80))
                    }
                }
            }
            if line.hasPrefix("=== ") && line.hasSuffix(" ===") && line.count > 8 {
                return String(line.dropFirst(4).dropLast(4).trimmingCharacters(in: .whitespaces))
            }
            if line.lowercased().hasPrefix("scanning ") {
                return String(line.prefix(80))
            }
        }
        return nil
    }

    static func parseUninstallAppList(_ raw: String) -> [MoleInstalledApp] {
        let cleaned = MoleOutputParser.stripANSI(raw)
        guard let start = cleaned.firstIndex(of: "["),
              let end = cleaned.lastIndex(of: "]"),
              start <= end
        else { return [] }
        let jsonSlice = String(cleaned[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([MoleInstalledApp].self, from: data)
        else { return [] }

        return decoded
            .filter { app in
                let lowerBundle = app.bundleID.lowercased()
                let lowerPath = app.path.lowercased()
                if lowerBundle == "io.github.lingcore.winshun" { return false }
                if lowerPath.hasSuffix("/prismkit.app") || lowerPath.hasSuffix("/macshun.app") || lowerPath.hasSuffix("/winshun.app") {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    static func parseUninstallDryRun(
        _ raw: String,
        app: MoleInstalledApp,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> MoleUninstallPlan {
        let cleaned = MoleOutputParser.stripANSI(raw)
        var coreItems: [MoleUninstallFileItem] = []
        var personalItems: [MoleUninstallFileItem] = []
        var totalSizeText = app.sizeText == "--" ? L("未知大小") : app.sizeText
        var totalBytes: Int64 = 0
        var inPersonalSection = false
        var seenPaths: Set<String> = []

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let lower = line.lowercased()
            if lower.hasPrefix("personal data") {
                inPersonalSection = true
                continue
            }
            if lower.hasPrefix("files to be removed") {
                inPersonalSection = false
                continue
            }
            if line.hasPrefix("◎") && line.contains("·") {
                if let dotRange = line.range(of: "·", options: .backwards) {
                    let sizePart = String(line[dotRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let bytes = MoleOutputParser.parseFirstByteSize(sizePart) {
                        totalBytes = bytes
                        totalSizeText = sizePart
                    }
                }
                continue
            }

            let bulletPrefixes = ["✓ ", "• ", "* "]
            guard let matchedPrefix = bulletPrefixes.first(where: { line.hasPrefix($0) }) else {
                continue
            }
            let body = String(line.dropFirst(matchedPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }

            let rawPathPart: String
            let sizeText: String
            let estimatedBytes: Int64
            if let dotRange = body.range(of: " · ", options: .backwards) {
                let left = String(body[..<dotRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(body[dotRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = MoleOutputParser.parseFirstByteSize(right) {
                    rawPathPart = left
                    sizeText = right
                    estimatedBytes = parsed
                } else {
                    rawPathPart = body
                    sizeText = L("未知大小")
                    estimatedBytes = 0
                }
            } else {
                rawPathPart = body
                sizeText = L("未知大小")
                estimatedBytes = 0
            }

            let expandedPath = CleanerByteCalculator.standardizedPath(
                expandHomePath(rawPathPart, homeDirectory: homeDirectory)
            )
            guard !expandedPath.isEmpty, seenPaths.insert(expandedPath).inserted else { continue }

            let leaf = (expandedPath as NSString).lastPathComponent
            let title = leaf.isEmpty ? expandedPath : leaf
            let isBundle = expandedPath.lowercased().hasSuffix(".app")

            let item = MoleUninstallFileItem(
                id: expandedPath,
                title: title,
                displayPath: rawPathPart,
                path: expandedPath,
                sizeText: sizeText,
                estimatedBytes: estimatedBytes,
                isPersonalData: inPersonalSection,
                isAppBundle: isBundle
            )
            if inPersonalSection {
                personalItems.append(item)
            } else {
                coreItems.append(item)
            }
        }

        if totalBytes == 0 {
            let sum = (coreItems + personalItems).reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
            if sum > 0 {
                totalBytes = sum
                totalSizeText = CleanerByteFormatter.format(sum)
            }
        }

        return MoleUninstallPlan(
            app: app,
            totalSizeText: totalSizeText,
            totalBytes: totalBytes,
            coreItems: coreItems,
            personalDataItems: personalItems,
            rawOutput: cleaned
        )
    }

    static func parseInstallerDryRun(
        _ raw: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [MoleInstallerItem] {
        let cleaned = MoleOutputParser.stripANSI(raw)
        var debugPaths: [String] = []
        var summaryRows: [(name: String, sizeText: String, bytes: Int64, source: String)] = []

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("[DEBUG] Found installer:") {
                if let star = line.range(of: "*") {
                    let pathPart = String(line[star.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let expanded = CleanerByteCalculator.standardizedPath(
                        expandHomePath(pathPart, homeDirectory: homeDirectory)
                    )
                    if !expanded.isEmpty && !debugPaths.contains(expanded) {
                        debugPaths.append(expanded)
                    }
                }
                continue
            }

            if line.hasPrefix("[DEBUG]") || line.hasPrefix("○") || line.hasPrefix("=") {
                continue
            }

            if let pipeRange = line.range(of: " | ", options: .backwards) {
                let left = String(line[..<pipeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let source = String(line[pipeRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let nsLeft = left as NSString
                if let match = trailingSizeRegex.firstMatch(in: left, range: NSRange(location: 0, length: nsLeft.length)),
                   let nameRange = Range(match.range(at: 1), in: left),
                   let sizeRange = Range(match.range(at: 2), in: left)
                {
                    let name = String(left[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let sizeText = String(left[sizeRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let bytes = MoleOutputParser.parseFirstByteSize(sizeText) ?? 0
                    summaryRows.append((name, sizeText, bytes, source))
                }
            }
        }

        let fm = FileManager.default
        var usedSummaryIndices: Set<Int> = []
        var items: [MoleInstallerItem] = []

        for path in debugPaths {
            let fileName = (path as NSString).lastPathComponent
            var matchedIndex: Int?
            for (idx, row) in summaryRows.enumerated() where !usedSummaryIndices.contains(idx) {
                if row.name == fileName {
                    matchedIndex = idx
                    break
                }
            }

            let attrs = try? fm.attributesOfItem(atPath: path)
            let modifiedAt = attrs?[.modificationDate] as? Date
            let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

            let sourceLabel: String
            let sizeText: String
            let estimatedBytes: Int64
            if let idx = matchedIndex {
                usedSummaryIndices.insert(idx)
                let row = summaryRows[idx]
                sourceLabel = row.source
                estimatedBytes = row.bytes > 0 ? row.bytes : fileSize
                sizeText = row.bytes > 0 ? row.sizeText : CleanerByteFormatter.format(fileSize)
            } else {
                sourceLabel = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                estimatedBytes = fileSize
                sizeText = fileSize > 0 ? CleanerByteFormatter.format(fileSize) : L("未知大小")
            }

            items.append(MoleInstallerItem(
                id: path,
                name: fileName,
                path: path,
                sourceLabel: sourceLabel,
                sizeText: sizeText,
                estimatedBytes: estimatedBytes,
                modifiedAt: modifiedAt
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func parsePurgeDryRun(
        _ raw: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [MolePurgeItem] {
        let cleaned = MoleOutputParser.stripANSI(raw)
        let fm = FileManager.default
        var items: [MolePurgeItem] = []
        var seen: Set<String> = []

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("✓"), line.contains("[DRY RUN]") else { continue }

            var body = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = body.range(of: "[DRY RUN]") {
                body = String(body[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !body.isEmpty else { continue }

            let displayPath: String
            let sizeText: String
            let bytes: Int64
            if let comma = body.range(of: ", ", options: .backwards) {
                displayPath = String(body[..<comma.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let sizeCandidate = String(body[comma.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = MoleOutputParser.parseFirstByteSize(sizeCandidate) {
                    sizeText = sizeCandidate
                    bytes = parsed
                } else {
                    sizeText = L("未知大小")
                    bytes = 0
                }
            } else {
                displayPath = body
                sizeText = L("未知大小")
                bytes = 0
            }

            let fullPath = CleanerByteCalculator.standardizedPath(
                expandHomePath(displayPath, homeDirectory: homeDirectory)
            )
            guard !fullPath.isEmpty, seen.insert(fullPath).inserted else { continue }

            let artifactKind = (fullPath as NSString).lastPathComponent
            let parentPath = (fullPath as NSString).deletingLastPathComponent
            let parentName = (parentPath as NSString).lastPathComponent
            let grandparentName = ((parentPath as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let genericSubdirs: Set<String> = ["macos", "ios", "android", "web", "app", "client", "server", "frontend", "backend"]
            let projectName: String = {
                if genericSubdirs.contains(parentName.lowercased()), !grandparentName.isEmpty, grandparentName != "/" {
                    return "\(grandparentName)/\(parentName)"
                }
                return parentName.isEmpty ? displayPath : parentName
            }()
            let modifiedAt = (try? fm.attributesOfItem(atPath: fullPath)[.modificationDate]) as? Date

            items.append(MolePurgeItem(
                id: fullPath,
                projectName: projectName,
                artifactKind: artifactKind,
                displayPath: abbreviateHomePath(fullPath, homeDirectory: homeDirectory),
                path: fullPath,
                sizeText: sizeText,
                estimatedBytes: bytes,
                modifiedAt: modifiedAt
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.projectName.localizedStandardCompare(rhs.projectName) == .orderedAscending
        }
    }

    static func parseAnalyzeJSON(_ raw: String) -> MoleAnalyzeResult? {
        let cleaned = MoleOutputParser.stripANSI(raw)
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}"),
              start <= end
        else { return nil }
        let slice = String(cleaned[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MoleAnalyzeResult.self, from: data)
    }

    static func parseOptimizeDryRun(_ raw: String) -> MoleOptimizePreview {
        let cleaned = MoleOutputParser.stripANSI(raw)
        var systemSummary = ""
        var diagnosisLines: [String] = []
        var sections: [MoleOptimizeSection] = []
        var inDiagnosis = false
        var currentTitle: String?
        var currentItems: [String] = []

        func flushSection() {
            if let title = currentTitle, !currentItems.isEmpty {
                sections.append(MoleOptimizeSection(title: title, items: currentItems))
            }
            currentTitle = nil
            currentItems = []
        }

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()

            if line.hasPrefix("⚙") {
                let text = line.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                systemSummary = text
                continue
            }
            if lower == "performance diagnosis" {
                flushSection()
                inDiagnosis = true
                continue
            }
            if line.hasPrefix("➤") || line.hasPrefix("▶") || line.hasPrefix("▸") {
                inDiagnosis = false
                flushSection()
                let title = line.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    currentTitle = title
                }
                continue
            }
            if lower.contains("dry run") || lower == "optimize" || line.hasPrefix("=") {
                continue
            }

            if inDiagnosis {
                diagnosisLines.append(line)
            } else if currentTitle != nil {
                let trimmedItem = line
                    .trimmingCharacters(in: CharacterSet(charactersIn: "○✓•-* "))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedItem.isEmpty {
                    currentItems.append(trimmedItem)
                }
            }
        }
        flushSection()

        return MoleOptimizePreview(
            systemSummary: systemSummary,
            diagnosisLines: diagnosisLines,
            sections: sections,
            rawOutput: cleaned
        )
    }

    static func parseSlimDryRun(
        _ raw: String,
        appDirectories: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
    ) -> MoleSlimPreview {
        let cleaned = MoleOutputParser.stripANSI(raw)
        var apps: [MoleSlimApp] = []
        var skipped: [MoleSlimSkippedApp] = []
        var summaryTotal: Int64?

        // 预先构建可读目录内 .app 名称到完整路径索引，避免为每个应用反复全盘遍历
        let fm = FileManager.default
        var appPathByName: [String: String] = [:]
        for dir in appDirectories {
            guard let contents = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in contents where url.pathExtension.lowercased() == "app" {
                let stem = url.deletingPathExtension().lastPathComponent
                if appPathByName[stem.lowercased()] == nil {
                    appPathByName[stem.lowercased()] = url.path
                }
                if let bundle = Bundle(url: url) {
                    let display = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    if let display, !display.isEmpty, appPathByName[display.lowercased()] == nil {
                        appPathByName[display.lowercased()] = url.path
                    }
                }
            }
        }

        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()

            if line.hasPrefix("[DEBUG] slim: skipping ") {
                let rest = String(line.dropFirst("[DEBUG] slim: skipping ".count))
                if let openParen = rest.lastIndex(of: "("), rest.hasSuffix(")") {
                    let appPath = String(rest[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let reason = String(rest[rest.index(after: openParen)..<rest.index(before: rest.endIndex)])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let stem = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
                    skipped.append(MoleSlimSkippedApp(
                        name: stem.isEmpty ? appPath : stem,
                        path: appPath,
                        reason: reason
                    ))
                }
                continue
            }

            if line.hasPrefix("[DEBUG]") || line.hasPrefix("○") {
                continue
            }

            if lower.contains("of intel code") || (lower.contains("app") && lower.contains(",")) {
                if let bytes = MoleOutputParser.parseFirstByteSize(line) {
                    summaryTotal = bytes
                }
                continue
            }

            let nsLine = line as NSString
            if let match = trailingSizeRegex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
               let nameRange = Range(match.range(at: 1), in: line),
               let sizeRange = Range(match.range(at: 2), in: line)
            {
                let name = String(line[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let sizeText = String(line[sizeRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let bytes = MoleOutputParser.parseFirstByteSize(sizeText) ?? 0
                let resolvedPath = appPathByName[name.lowercased()] ?? "/Applications/\(name).app"
                apps.append(MoleSlimApp(
                    name: name,
                    appPath: resolvedPath,
                    sizeText: sizeText,
                    estimatedBytes: bytes
                ))
            }
        }

        let totalBytes = summaryTotal ?? apps.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
        return MoleSlimPreview(
            apps: apps,
            skippedApps: skipped,
            totalBytes: totalBytes,
            rawOutput: cleaned
        )
    }

    static func parseHistoryJSON(_ raw: String) -> [MoleHistorySession] {
        let cleaned = MoleOutputParser.stripANSI(raw)
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}"),
              start <= end
        else { return [] }
        let slice = String(cleaned[start...end])
        guard let data = slice.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(MoleHistoryResponse.self, from: data)
        else { return [] }
        return decoded.sessions
    }
}
