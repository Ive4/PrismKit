// SPDX-License-Identifier: MIT

import Foundation

struct AIMemoryParsedFrontmatter: Equatable, Sendable {
    var noteType: String = ""
    var tags: [String] = []
    var aliases: [String] = []
    var confidence: String = ""
    var reviewed: Bool = false
    var created: String = ""
    var updated: String = ""
    var sources: [String] = []
    var presentKeys: Set<String> = []
    var hasFrontmatter: Bool = false
    var body: String = ""
}

struct AIMemoryParsedWikilink: Equatable, Sendable {
    var rawTarget: String
    var target: String
    var alias: String?
}

struct AIMemoryGitResult: Equatable, Sendable {
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool = false
}

enum AIMemoryVaultEngine {
    // MARK: - Layer Classification & Helpers

    static func classifyLayer(relativePath: String) -> AIMemoryLayer {
        let normalized = normalizeRelativePath(relativePath)
        if normalized.hasPrefix("10-Wiki/") { return .wiki }
        if normalized.hasPrefix("20-Memory/") { return .memory }
        if normalized.hasPrefix("Learning/") { return .learning }
        if normalized.hasPrefix("00-Raw/") { return .raw }
        if normalized.hasPrefix("90-Templates/") { return .templates }
        return .root
    }

    static func normalizeRelativePath(_ path: String) -> String {
        var s = path.replacingOccurrences(of: "\\", with: "/")
        while s.hasPrefix("./") { s.removeFirst(2) }
        while s.hasPrefix("/") { s.removeFirst() }
        return s
    }

    static func exactLineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") && lines.last == "" {
            lines.removeLast()
        }
        return lines.count
    }

    static func hotLineCount(vaultURL: URL) -> Int {
        let hotURL = vaultURL.appendingPathComponent("20-Memory/hot.md")
        guard let text = try? String(contentsOf: hotURL, encoding: .utf8) else {
            return 0
        }
        return exactLineCount(text)
    }

    static func vaultExists(_ vaultPath: String) -> Bool {
        let trimmed = vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDir) && isDir.boolValue
    }

    static func isGitRepository(vaultURL: URL) -> Bool {
        let gitURL = vaultURL.appendingPathComponent(".git")
        return FileManager.default.fileExists(atPath: gitURL.path)
    }

    // MARK: - Frontmatter & Title Parsing

    static func parseFrontmatter(_ rawText: String) -> AIMemoryParsedFrontmatter {
        let text = rawText.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result = AIMemoryParsedFrontmatter()

        guard text.hasPrefix("---\n") || text == "---" else {
            result.body = text
            return result
        }

        let lines = text.components(separatedBy: "\n")
        guard lines.first == "---" else {
            result.body = text
            return result
        }

        var closingIndex: Int? = nil
        for idx in 1..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                closingIndex = idx
                break
            }
        }

        guard let endIdx = closingIndex else {
            result.body = text
            return result
        }

        result.hasFrontmatter = true
        let fmLines = lines[1..<endIdx]
        var activeListKey: String? = nil

        func appendListValue(_ value: String, to key: String) {
            let cleaned = stripQuotes(value.trimmingCharacters(in: .whitespaces))
            guard !cleaned.isEmpty else { return }
            switch key {
            case "tags": result.tags.append(cleaned)
            case "aliases": result.aliases.append(cleaned)
            case "sources": result.sources.append(cleaned)
            default: break
            }
        }

        for line in fmLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed == "-" {
                if let key = activeListKey {
                    let item = trimmed.count >= 2 ? String(trimmed.dropFirst(2)) : ""
                    appendListValue(item, to: key)
                }
                continue
            }
            guard let colonIdx = line.firstIndex(of: ":") else {
                activeListKey = nil
                continue
            }
            let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let rawVal = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            result.presentKeys.insert(key)

            if rawVal.isEmpty {
                activeListKey = (key == "tags" || key == "aliases" || key == "sources") ? key : nil
                continue
            }

            activeListKey = nil
            if rawVal.hasPrefix("[") && rawVal.hasSuffix("]") {
                let inner = rawVal.dropFirst().dropLast()
                for part in inner.split(separator: ",") {
                    appendListValue(String(part), to: key)
                }
                continue
            }

            let val = stripQuotes(rawVal)
            switch key {
            case "type":
                result.noteType = val
            case "confidence":
                result.confidence = val.lowercased()
            case "reviewed":
                result.reviewed = (val.lowercased() == "true" || val.lowercased() == "yes")
            case "created":
                result.created = val
            case "updated":
                result.updated = val
            case "tags":
                if !val.isEmpty { result.tags.append(val) }
            case "aliases":
                if !val.isEmpty { result.aliases.append(val) }
            case "sources":
                if !val.isEmpty { result.sources.append(val) }
            default:
                break
            }
        }

        if endIdx + 1 < lines.count {
            result.body = lines[(endIdx + 1)...].joined(separator: "\n")
                .trimmingCharacters(in: .newlines)
        } else {
            result.body = ""
        }
        return result
    }

    static func extractTitle(body: String, fallbackPath: String) -> String {
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let heading = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !heading.isEmpty { return heading }
            }
        }
        let filename = URL(fileURLWithPath: fallbackPath).lastPathComponent
        if filename.lowercased().hasSuffix(".md") {
            return String(filename.dropLast(3))
        }
        return filename
    }

    private static func stripQuotes(_ value: String) -> String {
        var s = value.trimmingCharacters(in: .whitespaces)
        if s.count >= 2 {
            if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
                s.removeFirst()
                s.removeLast()
            }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Wikilink Extraction & Resolution

    static func stripCodeBlocksAndInlineCode(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var filtered: [String] = []
        var inFence = false
        var fenceChar: Character = "`"

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inFence {
                if trimmed.hasPrefix("```") {
                    inFence = true
                    fenceChar = "`"
                    continue
                }
                if trimmed.hasPrefix("~~~") {
                    inFence = true
                    fenceChar = "~"
                    continue
                }
                filtered.append(stripInlineCodeSpans(line))
            } else {
                if (fenceChar == "`" && trimmed.hasPrefix("```")) ||
                    (fenceChar == "~" && trimmed.hasPrefix("~~~")) {
                    inFence = false
                }
            }
        }
        return filtered.joined(separator: "\n")
    }

    private static func stripInlineCodeSpans(_ line: String) -> String {
        var result = ""
        result.reserveCapacity(line.count)
        let chars = Array(line)
        var i = 0
        var inCode = false
        while i < chars.count {
            if chars[i] == "`" {
                inCode.toggle()
                i += 1
                continue
            }
            if !inCode {
                result.append(chars[i])
            }
            i += 1
        }
        return result
    }

    static func extractWikilinks(_ text: String) -> [AIMemoryParsedWikilink] {
        let cleaned = stripCodeBlocksAndInlineCode(text)
        guard let regex = try? NSRegularExpression(pattern: #"\[\[([^\[\]]+)\]\]"#) else {
            return []
        }
        let ns = cleaned as NSString
        let matches = regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var results: [AIMemoryParsedWikilink] = []

        for m in matches {
            guard m.numberOfRanges >= 2 else { continue }
            let rawInner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard !rawInner.isEmpty else { continue }

            // Handle escaped pipe `\|` inside Markdown tables first.
            let targetPart: String
            let aliasPart: String?
            if let escapedRange = rawInner.range(of: #"\|"#) {
                targetPart = String(rawInner[..<escapedRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let a = String(rawInner[escapedRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                aliasPart = a.isEmpty ? nil : a
            } else if let pipeIdx = rawInner.firstIndex(of: "|") {
                targetPart = String(rawInner[..<pipeIdx]).trimmingCharacters(in: .whitespaces)
                let a = String(rawInner[rawInner.index(after: pipeIdx)...]).trimmingCharacters(in: .whitespaces)
                aliasPart = a.isEmpty ? nil : a
            } else {
                targetPart = rawInner
                aliasPart = nil
            }

            // Strip `#heading` fragment before resolving note path.
            let baseTarget: String
            if let hashIdx = targetPart.firstIndex(of: "#") {
                baseTarget = String(targetPart[..<hashIdx]).trimmingCharacters(in: .whitespaces)
            } else {
                baseTarget = targetPart
            }
            guard !baseTarget.isEmpty else { continue }

            let dedupKey = "\(rawInner)"
            if seen.insert(dedupKey).inserted {
                results.append(AIMemoryParsedWikilink(
                    rawTarget: rawInner,
                    target: normalizeRelativePath(baseTarget),
                    alias: aliasPart
                ))
            }
        }
        return results
    }

    static func resolveWikilinkTarget(
        _ target: String,
        exactPaths: Set<String>,
        lowerPathMap: [String: String],
        lowerStemMap: [String: [String]],
        lowerAliasMap: [String: String]
    ) -> String? {
        let normalized = normalizeRelativePath(target)
        guard !normalized.isEmpty else { return nil }

        // 1. Exact relative path (with or without .md)
        if exactPaths.contains(normalized) { return normalized }
        if !normalized.lowercased().hasSuffix(".md") {
            let withMD = normalized + ".md"
            if exactPaths.contains(withMD) { return withMD }
        }

        // 2. Case-insensitive relative path match
        let lower = normalized.lowercased()
        if let hit = lowerPathMap[lower] { return hit }
        if !lower.hasSuffix(".md"), let hit = lowerPathMap[lower + ".md"] { return hit }

        // 3. Stem match (prefer exact filename stem, then alias)
        let stem = lower.hasSuffix(".md") ? String(lower.dropLast(3)) : lower
        let lastComponent = (stem as NSString).lastPathComponent
        if let hits = lowerStemMap[lastComponent], let first = hits.sorted().first {
            return first
        }
        if let hit = lowerAliasMap[lower] { return hit }
        if let hit = lowerAliasMap[lastComponent] { return hit }

        return nil
    }

    // MARK: - Vault Scanning

    static func listVaultRawFiles(vaultURL: URL) -> [String] {
        let rawRoot = vaultURL.appendingPathComponent("00-Raw", isDirectory: true)
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rawRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [String] = []
        let basePath = vaultURL.standardizedFileURL.path
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let stdPath = url.standardizedFileURL.path
            guard stdPath.hasPrefix(basePath + "/") else { continue }
            let rel = String(stdPath.dropFirst(basePath.count + 1))
            if rel.hasPrefix("00-Raw/assets/") { continue }
            results.append(normalizeRelativePath(rel))
        }
        return results.sorted()
    }

    // MARK: - Deterministic Linter (Zero LLM / Zero Tokens)

    static func runLint(
        vaultURL: URL,
        notes: [AIMemoryNoteRecord],
        linksBySource: [String: [AIMemoryLinkInfo]],
        incomingCounts: [String: Int],
        hotMaxLines: Int
    ) -> AIMemoryLintReport {
        let hotLines = hotLineCount(vaultURL: vaultURL)
        let notePaths = Set(notes.map(\.path))
        var issues: [AIMemoryLintIssue] = []

        // 1. Unprocessed 00-Raw/ files (referenced in any 10-Wiki/ note's `sources` frontmatter, or body of `10-Wiki/sources/`)
        let rawFiles = listVaultRawFiles(vaultURL: vaultURL)
        let wikiNotesForRaw = notes.filter { $0.path.hasPrefix("10-Wiki/") }
        var referencedCorpus = ""
        for note in wikiNotesForRaw {
            referencedCorpus += note.sources.joined(separator: "\n") + "\n"
            if note.path.hasPrefix("10-Wiki/sources/") {
                referencedCorpus += (note.body ?? "") + "\n"
            }
        }
        var unprocessedRaw: [String] = []
        for rawPath in rawFiles {
            let filename = URL(fileURLWithPath: rawPath).lastPathComponent
            if !referencedCorpus.contains(rawPath) && !referencedCorpus.contains(filename) {
                unprocessedRaw.append(rawPath)
                issues.append(AIMemoryLintIssue(
                    id: "raw:\(rawPath)",
                    category: "unprocessed_raw",
                    severity: "warning",
                    path: rawPath,
                    message: "Raw file not referenced by any 10-Wiki/sources/ summary",
                    detail: rawPath
                ))
            }
        }

        // 2. Broken wikilinks (skip templates)
        var brokenLinks: [AIMemoryLintIssue] = []
        for (sourcePath, links) in linksBySource.sorted(by: { $0.key < $1.key }) {
            if sourcePath.hasPrefix("90-Templates/") || sourcePath.hasPrefix("Learning/04-Learning-Templates/") {
                continue
            }
            for link in links where !link.exists {
                let issue = AIMemoryLintIssue(
                    id: "broken:\(sourcePath):\(link.rawTarget)",
                    category: "broken_link",
                    severity: "error",
                    path: sourcePath,
                    message: "Broken wikilink: [[\(link.target)]]",
                    detail: link.rawTarget
                )
                brokenLinks.append(issue)
                issues.append(issue)
            }
        }

        // 3. Orphan notes in 10-Wiki/ (exclude overview.md)
        var orphanNotes: [String] = []
        let wikiNotes = notes.filter { $0.layer == AIMemoryLayer.wiki.rawValue }.sorted { $0.path < $1.path }
        for note in wikiNotes {
            if note.path == "10-Wiki/overview.md" { continue }
            if (incomingCounts[note.path] ?? 0) == 0 {
                orphanNotes.append(note.path)
                issues.append(AIMemoryLintIssue(
                    id: "orphan:\(note.path)",
                    category: "orphan_note",
                    severity: "warning",
                    path: note.path,
                    message: "Wiki note has zero incoming links",
                    detail: note.title
                ))
            }
        }

        // 4. Unindexed 10-Wiki/ notes (not linked from index.md)
        let indexOutgoingResolved = Set((linksBySource["index.md"] ?? []).compactMap(\.resolvedPath))
        var unindexedWiki: [String] = []
        if notePaths.contains("index.md") {
            for note in wikiNotes {
                if !indexOutgoingResolved.contains(note.path) {
                    unindexedWiki.append(note.path)
                    issues.append(AIMemoryLintIssue(
                        id: "unindexed:\(note.path)",
                        category: "unindexed_wiki",
                        severity: "warning",
                        path: note.path,
                        message: "Wiki note is not linked from index.md",
                        detail: note.title
                    ))
                }
            }
        }

        // 5. Missing frontmatter fields in 10-Wiki/
        var missingFrontmatter: [AIMemoryLintIssue] = []
        let requiredWikiFields = ["type", "tags", "aliases", "confidence", "reviewed", "created", "updated", "sources"]
        let overviewFields = ["type", "reviewed", "updated"]
        for note in wikiNotes {
            let fullText = (try? String(contentsOf: vaultURL.appendingPathComponent(note.path), encoding: .utf8)) ?? ""
            let parsed = parseFrontmatter(fullText)
            let needed = (note.path == "10-Wiki/overview.md") ? overviewFields : requiredWikiFields
            let missing = needed.filter { !parsed.presentKeys.contains($0) }
            if !parsed.hasFrontmatter || !missing.isEmpty {
                let detail = parsed.hasFrontmatter ? "missing: \(missing.joined(separator: ", "))" : "missing frontmatter block"
                let issue = AIMemoryLintIssue(
                    id: "fm:\(note.path)",
                    category: "missing_frontmatter",
                    severity: "warning",
                    path: note.path,
                    message: "Wiki frontmatter incomplete",
                    detail: detail
                )
                missingFrontmatter.append(issue)
                issues.append(issue)
            }
        }

        // 6. Low confidence notes
        var lowConfidence: [String] = []
        for note in notes where note.confidence.lowercased() == "low" {
            lowConfidence.append(note.path)
            issues.append(AIMemoryLintIssue(
                id: "lowconf:\(note.path)",
                category: "low_confidence",
                severity: "info",
                path: note.path,
                message: "Note marked with confidence: low",
                detail: note.title
            ))
        }

        // 7. hot.md line count limit
        if hotLines > hotMaxLines {
            issues.append(AIMemoryLintIssue(
                id: "hot:limit",
                category: "hot_over_limit",
                severity: "error",
                path: "20-Memory/hot.md",
                message: "hot.md has \(hotLines) lines (limit: \(hotMaxLines))",
                detail: "\(hotLines)/\(hotMaxLines)"
            ))
        }

        let healthLevel: String
        if issues.contains(where: { $0.severity == "error" }) {
            healthLevel = "error"
        } else if issues.contains(where: { $0.severity == "warning" }) {
            healthLevel = "warning"
        } else {
            healthLevel = "ok"
        }

        return AIMemoryLintReport(
            ok: true,
            checkedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            vaultPath: vaultURL.path,
            noteCount: notes.count,
            hotLineCount: hotLines,
            hotMaxLines: hotMaxLines,
            unprocessedRaw: unprocessedRaw,
            brokenLinks: brokenLinks,
            orphanNotes: orphanNotes,
            unindexedWiki: unindexedWiki,
            missingFrontmatter: missingFrontmatter,
            lowConfidence: lowConfidence,
            issues: issues,
            healthLevel: healthLevel
        )
    }

    static func headCommitShortHash(vaultURL: URL) -> String {
        guard isGitRepository(vaultURL: vaultURL) else { return "" }
        let res = runGit(vaultURL: vaultURL, args: ["rev-parse", "--short", "HEAD"])
        guard res.exitCode == 0 else { return "" }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseRecentLogActivity(vaultURL: URL, limit: Int = 10) -> [AIMemoryActivityItem] {
        let safeLimit = max(1, min(limit, 100))
        let logURL = vaultURL.appendingPathComponent("log.md")
        guard let raw = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var parsed: [AIMemoryActivityItem] = []
        let tsRegex = try? NSRegularExpression(
            pattern: #"^(?:##+\s*|[-*]\s*)?(?:\[?(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?)\]?\s*(?:\*\*)?(?:[:|·—-]\s*)?|\*\*(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?)\*\*\s*(?:[:|·—-]\s*)?)(.+)$"#
        )

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "---", !trimmed.hasPrefix("# ") else { continue }
            var timestamp = ""
            var summary = trimmed

            if let tsRegex {
                let ns = trimmed as NSString
                if let m = tsRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                    let g1 = m.range(at: 1)
                    let g2 = m.range(at: 2)
                    let g3 = m.range(at: 3)
                    if g1.location != NSNotFound {
                        timestamp = ns.substring(with: g1)
                    } else if g2.location != NSNotFound {
                        timestamp = ns.substring(with: g2)
                    }
                    if g3.location != NSNotFound {
                        summary = ns.substring(with: g3).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
            if summary.hasPrefix("- ") || summary.hasPrefix("* ") {
                summary = String(summary.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if summary.hasPrefix("## ") {
                summary = String(summary.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
            summary = summary.replacingOccurrences(of: "**", with: "")
            guard !summary.isEmpty else { continue }
            parsed.append(AIMemoryActivityItem(id: "log-\(idx)-\(timestamp)", timestamp: timestamp, summary: summary))
        }

        return Array(parsed.reversed().prefix(safeLimit))
    }

    // MARK: - Git Helper

    static func runGit(vaultURL: URL, args: [String], timeoutSec: TimeInterval = 15) -> AIMemoryGitResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", vaultURL.path] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stdoutBox = Locked<Data>(Data())
        let stderrBox = Locked<Data>(Data())

        do {
            try proc.run()
        } catch {
            return AIMemoryGitResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let outGroup = DispatchGroup()
        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            outGroup.leave()
        }
        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            outGroup.leave()
        }

        let doneSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in doneSem.signal() }

        let waited = doneSem.wait(timeout: .now() + timeoutSec)
        var timedOut = false
        if waited == .timedOut {
            timedOut = true
            proc.terminate()
            _ = doneSem.wait(timeout: .now() + 2.0)
        }
        _ = outGroup.wait(timeout: .now() + 2.0)

        let outStr = String(data: stdoutBox.get(), encoding: .utf8) ?? ""
        let errStr = String(data: stderrBox.get(), encoding: .utf8) ?? ""
        return AIMemoryGitResult(exitCode: proc.terminationStatus, stdout: outStr, stderr: errStr, timedOut: timedOut)
    }

    private struct GitStatusEntry {
        var xy: String
        var path: String
        var oldPath: String?
    }

    private static func parsePorcelainZ(_ raw: String) -> [GitStatusEntry] {
        let parts = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var entries: [GitStatusEntry] = []
        var i = 0
        while i < parts.count {
            let entry = parts[i]
            guard entry.count >= 4 else { i += 1; continue }
            let xy = String(entry.prefix(2))
            let path = normalizeRelativePath(String(entry.dropFirst(3)))
            if xy.contains("R") || xy.contains("C") {
                let oldPath = (i + 1 < parts.count) ? normalizeRelativePath(parts[i + 1]) : nil
                entries.append(GitStatusEntry(xy: xy, path: path, oldPath: oldPath))
                i += 2
            } else {
                entries.append(GitStatusEntry(xy: xy, path: path, oldPath: nil))
                i += 1
            }
        }
        return entries
    }

    private static func diffHasDeletedNonEmptyLine(_ unifiedZeroDiff: String) -> Bool {
        var removed: [String] = []
        var added: [String] = []
        for line in unifiedZeroDiff.components(separatedBy: "\n") {
            if line.hasPrefix("-") && !line.hasPrefix("---") {
                let content = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { removed.append(content) }
            } else if line.hasPrefix("+") && !line.hasPrefix("+++") {
                let content = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { added.append(content) }
            }
        }
        guard !removed.isEmpty else { return false }
        // Tolerate EOF newline-only changes when appending to a file that lacked a trailing newline.
        var remainingAdded = added
        for line in removed {
            if let idx = remainingAdded.firstIndex(of: line) {
                remainingAdded.remove(at: idx)
            } else {
                return true
            }
        }
        return false
    }

    // MARK: - Hard Guardrail Verifier (`verify-vault`)

    static func verifyVault(vaultURL: URL, hotMaxLines: Int) -> AIMemoryVerifyReport {
        var violations: [AIMemoryVerifyViolation] = []
        let hotLines = hotLineCount(vaultURL: vaultURL)

        // Rule 4: 20-Memory/hot.md line count limit (always checked, even outside git)
        if hotLines > hotMaxLines {
            violations.append(AIMemoryVerifyViolation(
                rule: "hot_line_limit",
                path: "20-Memory/hot.md",
                message: "20-Memory/hot.md has \(hotLines) lines, exceeding limit of \(hotMaxLines)"
            ))
        }

        guard isGitRepository(vaultURL: vaultURL) else {
            return AIMemoryVerifyReport(
                ok: true,
                passed: violations.isEmpty,
                vaultPath: vaultURL.path,
                hotLineCount: hotLines,
                hotMaxLines: hotMaxLines,
                changedFiles: [],
                violations: violations
            )
        }

        let statusResult = runGit(vaultURL: vaultURL, args: ["status", "--porcelain=v1", "-z"])
        let entries = parsePorcelainZ(statusResult.stdout)
        let changedFiles = entries.map(\.path).sorted()
        let hasHead = runGit(vaultURL: vaultURL, args: ["rev-parse", "--verify", "HEAD"]).exitCode == 0

        for entry in entries {
            let x = entry.xy.first ?? " "
            let y = entry.xy.dropFirst().first ?? " "
            let isModified = (x == "M" || y == "M")
            let isDeleted = (x == "D" || y == "D")
            let isRenamed = (x == "R" || y == "R")
            let isUntracked = (x == "?" && y == "?")
            let checkPath = entry.oldPath ?? entry.path

            // Rule 1: 00-Raw/ strictly read-only for existing tracked files
            if !isUntracked && (checkPath.hasPrefix("00-Raw/") || entry.path.hasPrefix("00-Raw/")) {
                if isModified || isDeleted || isRenamed {
                    violations.append(AIMemoryVerifyViolation(
                        rule: "raw_readonly",
                        path: checkPath,
                        message: "00-Raw/ is strictly read-only: tracked file was modified, renamed, or deleted"
                    ))
                }
            }

            // Rule 2: Learning/ asset protection (no delete or rename)
            if !isUntracked && (checkPath.hasPrefix("Learning/") || entry.path.hasPrefix("Learning/")) {
                if isDeleted || isRenamed {
                    violations.append(AIMemoryVerifyViolation(
                        rule: "learning_protected",
                        path: checkPath,
                        message: "Learning/ is protected: file was deleted or renamed"
                    ))
                }
            }

            // Rule 5: log.md append-only
            if hasHead && !isUntracked && entry.path == "log.md" {
                if isDeleted || isRenamed {
                    violations.append(AIMemoryVerifyViolation(
                        rule: "log_append_only",
                        path: "log.md",
                        message: "log.md is append-only and cannot be deleted or renamed"
                    ))
                } else if isModified {
                    let diffRes = runGit(vaultURL: vaultURL, args: ["diff", "-U0", "--no-color", "HEAD", "--", "log.md"])
                    if diffHasDeletedNonEmptyLine(diffRes.stdout) {
                        violations.append(AIMemoryVerifyViolation(
                            rule: "log_append_only",
                            path: "log.md",
                            message: "log.md is append-only: existing lines were modified or deleted"
                        ))
                    }
                }
            }

            // Rule 3: reviewed: true append-only
            if hasHead && !isUntracked && (isModified || isDeleted || isRenamed) && checkPath.lowercased().hasSuffix(".md") {
                let headRes = runGit(vaultURL: vaultURL, args: ["show", "HEAD:\(checkPath)"])
                if headRes.exitCode == 0 {
                    let parsed = parseFrontmatter(headRes.stdout)
                    if parsed.reviewed {
                        if isDeleted || isRenamed {
                            violations.append(AIMemoryVerifyViolation(
                                rule: "reviewed_append_only",
                                path: checkPath,
                                message: "Note marked reviewed: true cannot be deleted or renamed"
                            ))
                        } else {
                            let diffRes = runGit(vaultURL: vaultURL, args: ["diff", "-U0", "--no-color", "HEAD", "--", entry.path])
                            if diffHasDeletedNonEmptyLine(diffRes.stdout) {
                                violations.append(AIMemoryVerifyViolation(
                                    rule: "reviewed_append_only",
                                    path: entry.path,
                                    message: "Note marked reviewed: true is append-only: existing lines were deleted or overwritten"
                                ))
                            }
                        }
                    }
                }
            }
        }

        return AIMemoryVerifyReport(
            ok: true,
            passed: violations.isEmpty,
            vaultPath: vaultURL.path,
            hotLineCount: hotLines,
            hotMaxLines: hotMaxLines,
            changedFiles: changedFiles,
            violations: violations
        )
    }

    // MARK: - Diff, Commit & Discard

    static func buildDiffReport(vaultURL: URL, hotMaxLines: Int) -> AIMemoryDiffReport {
        let verify = verifyVault(vaultURL: vaultURL, hotMaxLines: hotMaxLines)
        guard isGitRepository(vaultURL: vaultURL) else {
            return AIMemoryDiffReport(
                ok: true,
                vaultPath: vaultURL.path,
                isGitRepo: false,
                branch: "",
                statusShort: "",
                changedFiles: [],
                unifiedDiff: "",
                verifyReport: verify
            )
        }

        let branchRes = runGit(vaultURL: vaultURL, args: ["rev-parse", "--abbrev-ref", "HEAD"])
        let statusRes = runGit(vaultURL: vaultURL, args: ["status", "--short"])
        let diffRes = runGit(vaultURL: vaultURL, args: ["diff", "--no-color", "HEAD"])
        let diffText: String
        if diffRes.exitCode == 0 {
            diffText = diffRes.stdout
        } else {
            diffText = runGit(vaultURL: vaultURL, args: ["diff", "--no-color"]).stdout
        }

        return AIMemoryDiffReport(
            ok: true,
            vaultPath: vaultURL.path,
            isGitRepo: true,
            branch: branchRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            statusShort: statusRes.stdout,
            changedFiles: verify.changedFiles,
            unifiedDiff: diffText,
            verifyReport: verify
        )
    }

    static func commitChanges(
        vaultURL: URL,
        message: String,
        hotMaxLines: Int,
        push: Bool
    ) -> Result<String, NSError> {
        let verify = verifyVault(vaultURL: vaultURL, hotMaxLines: hotMaxLines)
        guard verify.passed else {
            let summary = verify.violations.map { "[\($0.rule)] \($0.path): \($0.message)" }.joined(separator: "; ")
            return .failure(NSError(
                domain: "AIMemoryVault",
                code: 409,
                userInfo: [NSLocalizedDescriptionKey: "Vault guardrail check failed: \(summary)"]
            ))
        }
        guard isGitRepository(vaultURL: vaultURL) else {
            return .success("Vault is not a git repository; watermark updated without git commit.")
        }

        let addRes = runGit(vaultURL: vaultURL, args: ["add", "-A"])
        guard addRes.exitCode == 0 else {
            return .failure(NSError(
                domain: "AIMemoryVault",
                code: Int(addRes.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "git add failed: \(addRes.stderr)"]
            ))
        }

        let stagedCheck = runGit(vaultURL: vaultURL, args: ["diff", "--cached", "--quiet"])
        var output = ""
        if stagedCheck.exitCode != 0 {
            let commitMsg = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "memory: daily wiki distillation"
                : message.trimmingCharacters(in: .whitespacesAndNewlines)
            let commitRes = runGit(vaultURL: vaultURL, args: ["commit", "-m", commitMsg])
            guard commitRes.exitCode == 0 else {
                return .failure(NSError(
                    domain: "AIMemoryVault",
                    code: Int(commitRes.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "git commit failed: \(commitRes.stderr)\(commitRes.stdout)"]
                ))
            }
            output = commitRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            output = "No staged changes to commit."
        }

        if push {
            let pullRes = runGit(vaultURL: vaultURL, args: ["pull", "--rebase", "origin", "main"], timeoutSec: 30)
            guard pullRes.exitCode == 0 else {
                return .failure(NSError(
                    domain: "AIMemoryVault",
                    code: Int(pullRes.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "git pull --rebase failed: \(pullRes.stderr)\(pullRes.stdout)"]
                ))
            }
            let pushRes = runGit(vaultURL: vaultURL, args: ["push", "origin", "main"], timeoutSec: 30)
            guard pushRes.exitCode == 0 else {
                return .failure(NSError(
                    domain: "AIMemoryVault",
                    code: Int(pushRes.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "git push failed: \(pushRes.stderr)\(pushRes.stdout)"]
                ))
            }
            output += "\nPushed to origin main."
        }

        return .success(output)
    }

    static func discardTrackedChanges(vaultURL: URL) -> Result<String, NSError> {
        guard isGitRepository(vaultURL: vaultURL) else {
            return .failure(NSError(
                domain: "AIMemoryVault",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Vault is not a git repository."]
            ))
        }
        // Only restore tracked files outside 00-Raw/ to avoid touching user raw drops.
        let statusRes = runGit(vaultURL: vaultURL, args: ["status", "--porcelain=v1", "-z"])
        let entries = parsePorcelainZ(statusRes.stdout)
        var restored = 0
        for entry in entries {
            let x = entry.xy.first ?? " "
            let y = entry.xy.dropFirst().first ?? " "
            if x == "?" && y == "?" { continue }
            let target = entry.oldPath ?? entry.path
            if target.hasPrefix("00-Raw/") { continue }
            _ = runGit(vaultURL: vaultURL, args: ["reset", "HEAD", "--", entry.path])
            let co = runGit(vaultURL: vaultURL, args: ["checkout", "--", target])
            if co.exitCode == 0 {
                restored += 1
            }
        }
        return .success("Restored \(restored) tracked file(s).")
    }

    // MARK: - Parallel Worktree Isolation & Deterministic Merge

    private static let worktreeLock = NSLock()

    struct WorktreeFileChange: Sendable {
        var path: String
        var data: Data
        var baseData: Data?
        var appendedLogLines: [String]?
    }

    struct WorktreeRename: Sendable {
        var oldPath: String
        var newPath: String
        var data: Data
        var baseData: Data?
    }

    struct WorktreeDelta: Sendable {
        var baseCommit: String
        var addedFiles: [WorktreeFileChange] = []
        var modifiedFiles: [WorktreeFileChange] = []
        var deletedFiles: [String] = []
        var renamedFiles: [WorktreeRename] = []

        var isEmpty: Bool {
            addedFiles.isEmpty && modifiedFiles.isEmpty && deletedFiles.isEmpty && renamedFiles.isEmpty
        }
    }

    enum WorktreeMergeResult: Equatable, Sendable {
        case merged(appliedPaths: [String])
        case conflict(paths: [String])
        case failed(message: String)
    }

    static func runGitRawData(vaultURL: URL, args: [String], timeoutSec: TimeInterval = 15) -> (exitCode: Int32, stdout: Data, stderr: String, timedOut: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", vaultURL.path] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stdoutBox = Locked<Data>(Data())
        let stderrBox = Locked<Data>(Data())

        do {
            try proc.run()
        } catch {
            return (-1, Data(), error.localizedDescription, false)
        }

        let outGroup = DispatchGroup()
        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            outGroup.leave()
        }
        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            outGroup.leave()
        }

        let doneSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in doneSem.signal() }

        let waited = doneSem.wait(timeout: .now() + timeoutSec)
        var timedOut = false
        if waited == .timedOut {
            timedOut = true
            proc.terminate()
            _ = doneSem.wait(timeout: .now() + 2.0)
        }
        _ = outGroup.wait(timeout: .now() + 2.0)

        let errStr = String(data: stderrBox.get(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, stdoutBox.get(), errStr, timedOut)
    }

    static func headCommitFullHash(vaultURL: URL) -> String? {
        guard isGitRepository(vaultURL: vaultURL) else { return nil }
        let res = runGit(vaultURL: vaultURL, args: ["rev-parse", "--verify", "HEAD"])
        guard res.exitCode == 0 else { return nil }
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func createDetachedWorktree(
        vaultURL: URL,
        worktreeURL: URL,
        baseCommit: String
    ) -> Result<Void, NSError> {
        worktreeLock.withLock {
            let fm = FileManager.default
            let parent = worktreeURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                return .failure(NSError(
                    domain: "AIMemoryVault",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to create worktree parent directory: \(error.localizedDescription)"]
                ))
            }
            if fm.fileExists(atPath: worktreeURL.path) {
                _ = runGit(vaultURL: vaultURL, args: ["worktree", "remove", "--force", worktreeURL.path])
                try? fm.removeItem(at: worktreeURL)
            }
            let res = runGit(vaultURL: vaultURL, args: ["worktree", "add", "--detach", worktreeURL.path, baseCommit], timeoutSec: 30)
            guard res.exitCode == 0 else {
                return .failure(NSError(
                    domain: "AIMemoryVault",
                    code: Int(res.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "git worktree add failed: \(res.stderr)\(res.stdout)"]
                ))
            }
            return .success(())
        }
    }

    static func removeWorktree(vaultURL: URL, worktreeURL: URL) {
        worktreeLock.withLock {
            _ = runGit(vaultURL: vaultURL, args: ["worktree", "remove", "--force", worktreeURL.path], timeoutSec: 20)
            if FileManager.default.fileExists(atPath: worktreeURL.path) {
                try? FileManager.default.removeItem(at: worktreeURL)
            }
            _ = runGit(vaultURL: vaultURL, args: ["worktree", "prune"], timeoutSec: 15)
        }
    }

    static func pruneStaleWorktrees(vaultURL: URL, worktreesRoot: URL) {
        worktreeLock.withLock {
            let fm = FileManager.default
            if let children = try? fm.contentsOfDirectory(at: worktreesRoot, includingPropertiesForKeys: nil) {
                for child in children {
                    _ = runGit(vaultURL: vaultURL, args: ["worktree", "remove", "--force", child.path], timeoutSec: 15)
                    try? fm.removeItem(at: child)
                }
            }
            _ = runGit(vaultURL: vaultURL, args: ["worktree", "prune"], timeoutSec: 15)
        }
    }

    private static func extractAppendedLogLines(from unifiedZeroDiff: String) -> [String] {
        var lines: [String] = []
        for rawLine in unifiedZeroDiff.components(separatedBy: "\n") {
            if rawLine.hasPrefix("+") && !rawLine.hasPrefix("+++") {
                lines.append(String(rawLine.dropFirst()))
            }
        }
        return lines
    }

    static func extractWorktreeDelta(worktreeURL: URL, baseCommit: String) -> WorktreeDelta {
        var delta = WorktreeDelta(baseCommit: baseCommit)
        let statusResult = runGit(vaultURL: worktreeURL, args: ["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        let entries = parsePorcelainZ(statusResult.stdout)

        for entry in entries {
            let x = entry.xy.first ?? " "
            let y = entry.xy.dropFirst().first ?? " "
            let isUntracked = (x == "?" && y == "?")
            let isAdded = (x == "A" || y == "A")
            let isDeleted = (x == "D" || y == "D")
            let isRenamed = (x == "R" || y == "R")

            if isRenamed, let oldPath = entry.oldPath {
                let targetURL = worktreeURL.appendingPathComponent(entry.path)
                guard let data = try? Data(contentsOf: targetURL) else { continue }
                let baseRes = runGitRawData(vaultURL: worktreeURL, args: ["show", "\(baseCommit):\(oldPath)"])
                let baseData = baseRes.exitCode == 0 ? baseRes.stdout : nil
                delta.renamedFiles.append(WorktreeRename(
                    oldPath: oldPath,
                    newPath: entry.path,
                    data: data,
                    baseData: baseData
                ))
            } else if isDeleted {
                delta.deletedFiles.append(entry.path)
            } else if isUntracked || isAdded {
                let targetURL = worktreeURL.appendingPathComponent(entry.path)
                guard let data = try? Data(contentsOf: targetURL) else { continue }
                delta.addedFiles.append(WorktreeFileChange(path: entry.path, data: data))
            } else {
                let targetURL = worktreeURL.appendingPathComponent(entry.path)
                guard let data = try? Data(contentsOf: targetURL) else { continue }
                let baseRes = runGitRawData(vaultURL: worktreeURL, args: ["show", "\(baseCommit):\(entry.path)"])
                let baseData = baseRes.exitCode == 0 ? baseRes.stdout : nil
                var appendedLogLines: [String]? = nil
                if entry.path == "log.md" {
                    let diffRes = runGit(vaultURL: worktreeURL, args: ["diff", "-U0", "--no-color", baseCommit, "--", "log.md"])
                    if diffRes.exitCode == 0 {
                        appendedLogLines = extractAppendedLogLines(from: diffRes.stdout)
                    }
                }
                delta.modifiedFiles.append(WorktreeFileChange(
                    path: entry.path,
                    data: data,
                    baseData: baseData,
                    appendedLogLines: appendedLogLines
                ))
            }
        }
        return delta
    }

    private static func runThreeWayMergeFile(currentData: Data, baseData: Data, otherData: Data) -> (clean: Bool, mergedData: Data?) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("prism-merge-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return (false, nil)
        }
        defer { try? fm.removeItem(at: tempDir) }

        let currentURL = tempDir.appendingPathComponent("current")
        let baseURL = tempDir.appendingPathComponent("base")
        let otherURL = tempDir.appendingPathComponent("other")
        do {
            try currentData.write(to: currentURL, options: .atomic)
            try baseData.write(to: baseURL, options: .atomic)
            try otherData.write(to: otherURL, options: .atomic)
        } catch {
            return (false, nil)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["merge-file", "-p", currentURL.path, baseURL.path, otherURL.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let outBox = Locked<Data>(Data())
        let group = DispatchGroup()
        do {
            try proc.run()
        } catch {
            return (false, nil)
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        proc.waitUntilExit()
        _ = group.wait(timeout: .now() + 2.0)

        if proc.terminationStatus == 0 {
            return (true, outBox.get())
        }
        return (false, nil)
    }

    private static func appendLogLines(to existingData: Data, newLines: [String]) -> Data {
        guard !newLines.isEmpty else { return existingData }
        let existingText = String(data: existingData, encoding: .utf8) ?? ""
        let trimmedNewBlock = newLines.joined(separator: "\n")
        if existingText.hasSuffix(trimmedNewBlock) || existingText.hasSuffix(trimmedNewBlock + "\n") {
            return existingData
        }
        var combined = existingText
        if !combined.isEmpty && !combined.hasSuffix("\n") {
            combined += "\n"
        }
        combined += trimmedNewBlock
        if !combined.hasSuffix("\n") {
            combined += "\n"
        }
        return Data(combined.utf8)
    }

    private static func isSafeRelativeVaultPath(_ relativePath: String) -> Bool {
        let normalized = normalizeRelativePath(relativePath)
        guard !normalized.isEmpty, !normalized.hasPrefix("/") else { return false }
        let parts = normalized.split(separator: "/")
        return !parts.contains("..") && !parts.contains(".")
    }

    static func mergeWorktreeDelta(
        _ delta: WorktreeDelta,
        into mainVaultURL: URL,
        allowHotUpdate: Bool
    ) -> WorktreeMergeResult {
        let fm = FileManager.default
        var appliedPaths: [String] = []
        var conflictedPaths: [String] = []
        var createdPaths: [URL] = []
        var backupDataByURL: [URL: Data] = [:]

        func backupIfNeeded(_ url: URL) {
            if backupDataByURL[url] == nil, fm.fileExists(atPath: url.path) {
                if let existing = try? Data(contentsOf: url) {
                    backupDataByURL[url] = existing
                }
            }
        }

        func rollback() {
            for created in createdPaths.reversed() {
                try? fm.removeItem(at: created)
            }
            for (url, originalData) in backupDataByURL {
                let parent = url.deletingLastPathComponent()
                try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try? originalData.write(to: url, options: .atomic)
            }
        }

        func writeFile(_ url: URL, data: Data, relPath: String) throws {
            let parent = url.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: url.path) {
                backupIfNeeded(url)
            } else {
                createdPaths.append(url)
            }
            try data.write(to: url, options: .atomic)
            appliedPaths.append(relPath)
        }

        do {
            // Added files
            for change in delta.addedFiles {
                guard isSafeRelativeVaultPath(change.path) else { continue }
                if change.path == "20-Memory/hot.md" && !allowHotUpdate { continue }
                let targetURL = mainVaultURL.appendingPathComponent(change.path)
                if !fm.fileExists(atPath: targetURL.path) {
                    try writeFile(targetURL, data: change.data, relPath: change.path)
                } else {
                    let currentData = (try? Data(contentsOf: targetURL)) ?? Data()
                    if currentData == change.data {
                        continue
                    }
                    let merged = runThreeWayMergeFile(currentData: currentData, baseData: Data(), otherData: change.data)
                    if merged.clean, let mergedData = merged.mergedData {
                        try writeFile(targetURL, data: mergedData, relPath: change.path)
                    } else {
                        conflictedPaths.append(change.path)
                    }
                }
            }

            // Modified files
            for change in delta.modifiedFiles {
                guard isSafeRelativeVaultPath(change.path) else { continue }
                if change.path == "20-Memory/hot.md" && !allowHotUpdate { continue }
                let targetURL = mainVaultURL.appendingPathComponent(change.path)

                // Rule B: log.md append-only deterministic merge
                if change.path == "log.md", let appended = change.appendedLogLines {
                    if fm.fileExists(atPath: targetURL.path) {
                        let currentData = (try? Data(contentsOf: targetURL)) ?? Data()
                        let updatedData = appendLogLines(to: currentData, newLines: appended)
                        if updatedData != currentData {
                            try writeFile(targetURL, data: updatedData, relPath: change.path)
                        }
                    } else {
                        try writeFile(targetURL, data: change.data, relPath: change.path)
                    }
                    continue
                }

                if !fm.fileExists(atPath: targetURL.path) {
                    try writeFile(targetURL, data: change.data, relPath: change.path)
                    continue
                }

                let currentData = (try? Data(contentsOf: targetURL)) ?? Data()
                if currentData == change.data {
                    continue
                }
                if let baseData = change.baseData, currentData == baseData {
                    try writeFile(targetURL, data: change.data, relPath: change.path)
                    continue
                }
                let baseForMerge = change.baseData ?? Data()
                let merged = runThreeWayMergeFile(currentData: currentData, baseData: baseForMerge, otherData: change.data)
                if merged.clean, let mergedData = merged.mergedData {
                    try writeFile(targetURL, data: mergedData, relPath: change.path)
                } else {
                    conflictedPaths.append(change.path)
                }
            }

            // Deleted files
            for path in delta.deletedFiles {
                guard isSafeRelativeVaultPath(path) else { continue }
                if path == "20-Memory/hot.md" && !allowHotUpdate { continue }
                let targetURL = mainVaultURL.appendingPathComponent(path)
                guard fm.fileExists(atPath: targetURL.path) else { continue }
                let baseRes = runGitRawData(vaultURL: mainVaultURL, args: ["show", "\(delta.baseCommit):\(path)"])
                let currentData = try? Data(contentsOf: targetURL)
                if baseRes.exitCode == 0, currentData == baseRes.stdout {
                    backupIfNeeded(targetURL)
                    try fm.removeItem(at: targetURL)
                    appliedPaths.append(path)
                } else {
                    conflictedPaths.append(path)
                }
            }

            // Renamed files
            for rename in delta.renamedFiles {
                guard isSafeRelativeVaultPath(rename.oldPath), isSafeRelativeVaultPath(rename.newPath) else { continue }
                let oldURL = mainVaultURL.appendingPathComponent(rename.oldPath)
                let newURL = mainVaultURL.appendingPathComponent(rename.newPath)
                let oldCurrent = try? Data(contentsOf: oldURL)
                let oldMatchesBase = (rename.baseData != nil && oldCurrent == rename.baseData)
                if oldMatchesBase && !fm.fileExists(atPath: newURL.path) {
                    backupIfNeeded(oldURL)
                    try fm.removeItem(at: oldURL)
                    try writeFile(newURL, data: rename.data, relPath: rename.newPath)
                    appliedPaths.append(rename.oldPath)
                } else {
                    conflictedPaths.append(rename.newPath)
                }
            }
        } catch {
            rollback()
            return .failed(message: error.localizedDescription)
        }

        if !conflictedPaths.isEmpty {
            rollback()
            return .conflict(paths: Array(Set(conflictedPaths)).sorted())
        }
        return .merged(appliedPaths: Array(Set(appliedPaths)).sorted())
    }
}
