// SPDX-License-Identifier: MIT

import Foundation

struct AIParsedSkillSource: Equatable, Sendable {
    var raw: String
    var cloneURL: String
    var displaySource: String
    var ref: String
    var subpath: String
    var isLocal: Bool
    var repoName: String
}

private struct AIWikiSkillProvenance: Codable {
    var source: String
    var skillName: String
    var commitHash: String
    var isCustom: Bool?
    var syncedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case source
        case skillName = "skill_name"
        case commitHash = "commit_hash"
        case isCustom = "is_custom"
        case syncedAtMs = "synced_at_ms"
    }
}

enum AIMemorySkillInstaller {
    static let cliRelativePath = ".local/bin/prism-memory"
    static let vaultSkillsRelativeDir = ".agents/skills"
    static let provenanceFileName = ".prism-skill.json"
    static let maxSkillContentChars = 24_000

    static func cliURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory.appendingPathComponent(cliRelativePath)
    }

    static func isCLIInstalled(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        FileManager.default.isExecutableFile(atPath: cliURL(homeDirectory: homeDirectory).path)
    }

    /// Global skills managed by PrismKit. Project-scoped Wiki Skills live inside `<vault>/.agents/skills/`.
    static func allSkillOverviews(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [AISkillInstallOverview] {
        let sessionDirs = buildDirectoryStatuses(
            skillName: "ai-session-digest",
            relativePaths: AISessionSkillInstaller.skillRelativePaths,
            expectedContent: AISessionSkillInstaller.skillMarkdown,
            homeDirectory: homeDirectory
        )
        return [
            AISkillInstallOverview(skillName: "ai-session-digest", directories: sessionDirs),
        ]
    }

    static func cliStatuses(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        version: String = AppVersion.current
    ) -> [AICLIInstallStatus] {
        let sessionsURL = AISessionSkillInstaller.cliURL(homeDirectory: homeDirectory)
        let memoryURL = cliURL(homeDirectory: homeDirectory)
        let fm = FileManager.default
        return [
            AICLIInstallStatus(
                name: "prism-sessions",
                path: sessionsURL.path,
                installed: fm.isExecutableFile(atPath: sessionsURL.path),
                version: version
            ),
            AICLIInstallStatus(
                name: "prism-memory",
                path: memoryURL.path,
                installed: fm.isExecutableFile(atPath: memoryURL.path),
                version: version
            ),
        ]
    }

    private static func buildDirectoryStatuses(
        skillName: String,
        relativePaths: [String],
        expectedContent: String,
        homeDirectory: URL
    ) -> [AISkillDirectoryStatus] {
        let fm = FileManager.default
        return relativePaths.map { rel in
            let url = homeDirectory.appendingPathComponent(rel)
            let installed = fm.fileExists(atPath: url.path)
            let upToDate: Bool
            if installed, let existing = try? String(contentsOf: url, encoding: .utf8) {
                upToDate = existing == expectedContent
            } else {
                upToDate = false
            }
            let displayDir = "~/" + rel.components(separatedBy: "/").prefix(while: { $0 != skillName }).joined(separator: "/")
            return AISkillDirectoryStatus(
                skillName: skillName,
                directoryPath: url.path,
                displayDir: displayDir,
                installed: installed,
                upToDate: upToDate
            )
        }
    }

    static func installCLI(
        executablePath: String = AISessionSkillInstaller.defaultAppExecutablePath(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL {
        let url = cliURL(homeDirectory: homeDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let escaped = executablePath.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/sh
        # Installed by PrismKit AI Memory Hub
        exec '\(escaped)' --memory-cli "$@"

        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    static func installAll(
        executablePath: String = AISessionSkillInstaller.defaultAppExecutablePath(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        _ = try installCLI(executablePath: executablePath, homeDirectory: homeDirectory)
    }

    // MARK: - Project-Scoped Wiki Skill Manager

    static func vaultSkillsDirectory(vaultURL: URL) -> URL {
        vaultURL.appendingPathComponent(vaultSkillsRelativeDir, isDirectory: true)
    }

    static func expandTilde(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return (trimmed as NSString).expandingTildeInPath
    }

    static func isValidSkillName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return false }
        if trimmed.hasPrefix(".") || trimmed.contains("..") { return false }
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\0"]
        if trimmed.contains(where: { forbidden.contains($0) || $0.isNewline }) { return false }
        return true
    }

    static func parseSkillSource(_ rawSource: String) throws -> AIParsedSkillSource {
        let raw = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = raw.isEmpty ? AIMemoryConfig.defaultWikiSkillSource : raw
        if effective.hasPrefix("-") {
            throw makeError(code: 400, message: L("无效的 Skill 仓库来源：%@", effective))
        }

        // file:// URL
        if effective.lowercased().hasPrefix("file://"), let url = URL(string: effective) {
            let path = url.path
            let repoName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return AIParsedSkillSource(
                raw: effective,
                cloneURL: effective,
                displaySource: path,
                ref: "",
                subpath: "",
                isLocal: true,
                repoName: repoName
            )
        }

        // Local filesystem path
        let expanded = expandTilde(effective)
        if expanded.hasPrefix("/") || expanded.hasPrefix("./") || expanded.hasPrefix("../") {
            let std = URL(fileURLWithPath: expanded).standardizedFileURL
            return AIParsedSkillSource(
                raw: effective,
                cloneURL: std.path,
                displaySource: effective,
                ref: "",
                subpath: "",
                isLocal: true,
                repoName: std.deletingPathExtension().lastPathComponent
            )
        }

        // Check if it's an existing local directory (relative or absolute without leading slash)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
            let std = URL(fileURLWithPath: expanded).standardizedFileURL
            return AIParsedSkillSource(
                raw: effective,
                cloneURL: std.path,
                displaySource: effective,
                ref: "",
                subpath: "",
                isLocal: true,
                repoName: std.deletingPathExtension().lastPathComponent
            )
        }

        // GitHub / HTTP(S) URL
        if effective.lowercased().hasPrefix("https://") || effective.lowercased().hasPrefix("http://") {
            guard let url = URL(string: effective), let host = url.host else {
                throw makeError(code: 400, message: L("无效的仓库 URL：%@", effective))
            }
            let scheme = url.scheme ?? "https"
            let parts = url.path.split(separator: "/").map(String.init)
            if parts.count >= 4 && parts[2] == "tree" {
                let owner = parts[0]
                var repo = parts[1]
                if repo.hasSuffix(".git") { repo.removeLast(4) }
                let ref = parts[3]
                let subpath = parts.dropFirst(4).joined(separator: "/")
                let cloneURL = "\(scheme)://\(host)/\(owner)/\(repo).git"
                return AIParsedSkillSource(
                    raw: effective,
                    cloneURL: cloneURL,
                    displaySource: "\(owner)/\(repo)@\(ref)",
                    ref: ref,
                    subpath: subpath,
                    isLocal: false,
                    repoName: repo
                )
            }
            let repoName = URL(fileURLWithPath: url.path).deletingPathExtension().lastPathComponent
            var cloneURL = effective
            if host.lowercased() == "github.com", parts.count == 2, !cloneURL.hasSuffix(".git") {
                cloneURL += ".git"
            }
            return AIParsedSkillSource(
                raw: effective,
                cloneURL: cloneURL,
                displaySource: host.lowercased() == "github.com" && parts.count == 2
                    ? "\(parts[0])/\(parts[1].replacingOccurrences(of: ".git", with: ""))"
                    : effective,
                ref: "",
                subpath: "",
                isLocal: false,
                repoName: repoName
            )
        }

        // SSH git URL
        if effective.hasPrefix("git@") || effective.lowercased().hasPrefix("ssh://") {
            let repoName = URL(fileURLWithPath: effective).deletingPathExtension().lastPathComponent
            return AIParsedSkillSource(
                raw: effective,
                cloneURL: effective,
                displaySource: effective,
                ref: "",
                subpath: "",
                isLocal: false,
                repoName: repoName
            )
        }

        // Shorthand: owner/repo or owner/repo@ref
        let atSplit = effective.split(separator: "@", maxSplits: 1).map(String.init)
        let slug = atSplit[0]
        let ref = atSplit.count > 1 ? atSplit[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let slugParts = slug.split(separator: "/").map(String.init)
        guard slugParts.count == 2,
              !slugParts[0].isEmpty,
              !slugParts[1].isEmpty,
              !slugParts[0].contains(".."),
              !slugParts[1].contains("..") else {
            throw makeError(code: 400, message: L("无效的 Skill 仓库来源，支持 owner/repo、owner/repo@ref、GitHub URL 或本地路径：%@", effective))
        }
        let owner = slugParts[0]
        var repo = slugParts[1]
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        let display = ref.isEmpty ? "\(owner)/\(repo)" : "\(owner)/\(repo)@\(ref)"
        return AIParsedSkillSource(
            raw: effective,
            cloneURL: "https://github.com/\(owner)/\(repo).git",
            displaySource: display,
            ref: ref,
            subpath: "",
            isLocal: false,
            repoName: repo
        )
    }

    static func parseSkillFrontmatter(_ markdown: String) -> (name: String, description: String) {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.hasPrefix("---\n") else { return ("", "") }
        let lines = normalized.components(separatedBy: "\n")
        var endIdx: Int?
        for i in 1..<lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                endIdx = i
                break
            }
        }
        guard let end = endIdx else { return ("", "") }

        func leadingIndent(_ s: String) -> Int {
            var count = 0
            for ch in s {
                if ch == " " { count += 1 }
                else if ch == "\t" { count += 2 }
                else { break }
            }
            return count
        }

        func isBlockScalarIndicator(_ val: String) -> Bool {
            guard let first = val.first, first == ">" || first == "|" else { return false }
            let rest = val.dropFirst()
            return rest.allSatisfy { $0 == "-" || $0 == "+" || $0.isNumber }
        }

        var name = ""
        var desc = ""
        var idx = 1
        while idx < end {
            let rawLine = lines[idx]
            let indent = leadingIndent(rawLine)
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || indent > 0 {
                idx += 1
                continue
            }
            guard let colon = trimmed.firstIndex(of: ":") else {
                idx += 1
                continue
            }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if isBlockScalarIndicator(value) {
                let isFolded = value.hasPrefix(">")
                var blockLines: [String] = []
                idx += 1
                while idx < end {
                    let subRaw = lines[idx]
                    let subTrim = subRaw.trimmingCharacters(in: .whitespaces)
                    if subTrim.isEmpty {
                        blockLines.append("")
                        idx += 1
                        continue
                    }
                    if leadingIndent(subRaw) <= indent {
                        break
                    }
                    blockLines.append(subTrim)
                    idx += 1
                }
                while blockLines.first == "" { blockLines.removeFirst() }
                while blockLines.last == "" { blockLines.removeLast() }
                if isFolded {
                    var paragraphs: [String] = []
                    var current: [String] = []
                    for bl in blockLines {
                        if bl.isEmpty {
                            if !current.isEmpty {
                                paragraphs.append(current.joined(separator: " "))
                                current.removeAll()
                            }
                        } else {
                            current.append(bl)
                        }
                    }
                    if !current.isEmpty {
                        paragraphs.append(current.joined(separator: " "))
                    }
                    value = paragraphs.joined(separator: "\n")
                } else {
                    value = blockLines.joined(separator: "\n")
                }
                if key == "name" && name.isEmpty {
                    name = value.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if key == "description" && desc.isEmpty {
                    desc = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                continue
            }
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")), value.count >= 2 {
                value.removeFirst()
                value.removeLast()
            }
            if key == "name" && name.isEmpty {
                name = value
            } else if key == "description" && desc.isEmpty {
                desc = value
            }
            idx += 1
        }
        return (name, desc)
    }

    static func discoverRepoSkills(source rawSource: String) throws -> [AIWikiSkillSummary] {
        let parsed = try parseSkillSource(rawSource)
        return try withPreparedSourceRoot(parsed) { rootURL, commitHash in
            scanSkillsInRepo(rootURL: rootURL, parsed: parsed, commitHash: commitHash)
        }
    }

    @discardableResult
    static func syncWikiSkill(
        vaultURL: URL,
        source rawSource: String,
        skillName rawSkillName: String
    ) throws -> AIWikiSkillSummary {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: vaultURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw makeError(code: 404, message: L("Vault 目录不存在：%@", vaultURL.path))
        }

        let parsed = try parseSkillSource(rawSource)
        let requestedName = rawSkillName.trimmingCharacters(in: .whitespacesAndNewlines)

        return try withPreparedSourceRoot(parsed) { rootURL, commitHash in
            let discovered = scanSkillsInRepo(rootURL: rootURL, parsed: parsed, commitHash: commitHash)
            guard !discovered.isEmpty else {
                throw makeError(code: 404, message: L("仓库 %@ 中未找到任何 SKILL.md", parsed.displaySource))
            }

            let selected = try selectSkill(
                from: discovered,
                requestedName: requestedName,
                subpath: parsed.subpath,
                displaySource: parsed.displaySource
            )

            let resolvedName = isValidSkillName(selected.name)
                ? selected.name
                : (isValidSkillName(requestedName) ? requestedName : AIMemoryConfig.defaultWikiSkillName)
            guard isValidSkillName(resolvedName) else {
                throw makeError(code: 400, message: L("非法的 Skill 名称：%@", resolvedName))
            }

            let srcDirURL = URL(fileURLWithPath: selected.absolutePath, isDirectory: true).deletingLastPathComponent()
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let provenance = AIWikiSkillProvenance(
                source: parsed.displaySource,
                skillName: resolvedName,
                commitHash: commitHash,
                isCustom: false,
                syncedAtMs: nowMs
            )

            let destSkillMD = try installSkillDirectoryAtomically(
                from: srcDirURL,
                toVaultURL: vaultURL,
                skillName: resolvedName,
                provenance: provenance
            )

            return AIWikiSkillSummary(
                name: resolvedName,
                description: selected.description,
                relativePath: "\(vaultSkillsRelativeDir)/\(resolvedName)/SKILL.md",
                absolutePath: destSkillMD.path,
                source: parsed.displaySource,
                commitHash: commitHash,
                isCustom: false,
                updatedAtMs: nowMs
            )
        }
    }

    @discardableResult
    static func importCustomWikiSkill(
        vaultURL: URL,
        localPath rawLocalPath: String,
        preferredName: String = ""
    ) throws -> AIWikiSkillSummary {
        let fm = FileManager.default
        var vaultIsDir: ObjCBool = false
        guard fm.fileExists(atPath: vaultURL.path, isDirectory: &vaultIsDir), vaultIsDir.boolValue else {
            throw makeError(code: 404, message: L("Vault 目录不存在：%@", vaultURL.path))
        }

        let resolvedLocal = resolveLocalURL(rawLocalPath, vaultURL: vaultURL)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedLocal.path, isDirectory: &isDir) else {
            throw makeError(code: 404, message: L("自定义 Skill 路径不存在：%@", resolvedLocal.path))
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sourceLabel = "custom:\(resolvedLocal.path)"

        if isDir.boolValue {
            let skillMD = resolvedLocal.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: skillMD.path) else {
                throw makeError(code: 400, message: L("所选目录中未找到 SKILL.md：%@", resolvedLocal.path))
            }
            let text = (try? String(contentsOf: skillMD, encoding: .utf8)) ?? ""
            let meta = parseSkillFrontmatter(text)
            let candidate = preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (meta.name.isEmpty ? resolvedLocal.lastPathComponent : meta.name)
                : preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = sanitizeSkillName(candidate)
            guard isValidSkillName(resolvedName) else {
                throw makeError(code: 400, message: L("无法生成合法的 Skill 目录名：%@", candidate))
            }
            let provenance = AIWikiSkillProvenance(
                source: sourceLabel,
                skillName: resolvedName,
                commitHash: "",
                isCustom: true,
                syncedAtMs: nowMs
            )
            let destSkillMD = try installSkillDirectoryAtomically(
                from: resolvedLocal,
                toVaultURL: vaultURL,
                skillName: resolvedName,
                provenance: provenance
            )
            return AIWikiSkillSummary(
                name: resolvedName,
                description: meta.description,
                relativePath: "\(vaultSkillsRelativeDir)/\(resolvedName)/SKILL.md",
                absolutePath: destSkillMD.path,
                source: sourceLabel,
                commitHash: "",
                isCustom: true,
                updatedAtMs: nowMs
            )
        }

        // Single markdown file
        let text = try String(contentsOf: resolvedLocal, encoding: .utf8)
        let meta = parseSkillFrontmatter(text)
        let stem = resolvedLocal.deletingPathExtension().lastPathComponent
        let candidate: String
        if !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidate = preferredName
        } else if !meta.name.isEmpty {
            candidate = meta.name
        } else if stem.uppercased() != "SKILL" && !stem.isEmpty {
            candidate = stem
        } else {
            candidate = "custom-wiki-skill"
        }
        let resolvedName = sanitizeSkillName(candidate)
        guard isValidSkillName(resolvedName) else {
            throw makeError(code: 400, message: L("无法生成合法的 Skill 目录名：%@", candidate))
        }

        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("prism-custom-skill-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingRoot) }
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        try text.write(to: stagingRoot.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let provenance = AIWikiSkillProvenance(
            source: sourceLabel,
            skillName: resolvedName,
            commitHash: "",
            isCustom: true,
            syncedAtMs: nowMs
        )
        let destSkillMD = try installSkillDirectoryAtomically(
            from: stagingRoot,
            toVaultURL: vaultURL,
            skillName: resolvedName,
            provenance: provenance
        )
        return AIWikiSkillSummary(
            name: resolvedName,
            description: meta.description,
            relativePath: "\(vaultSkillsRelativeDir)/\(resolvedName)/SKILL.md",
            absolutePath: destSkillMD.path,
            source: sourceLabel,
            commitHash: "",
            isCustom: true,
            updatedAtMs: nowMs
        )
    }

    static func listVaultSkills(vaultURL: URL) -> [AIWikiSkillSummary] {
        let fm = FileManager.default
        let skillsDir = vaultSkillsDirectory(vaultURL: vaultURL)
        guard let entries = try? fm.contentsOfDirectory(
            at: skillsDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [AIWikiSkillSummary] = []
        for dirURL in entries {
            let folderName = dirURL.lastPathComponent
            if folderName.hasPrefix(".") || folderName.hasPrefix(".staging-") { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let skillMD = dirURL.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: skillMD.path) else { continue }
            let text = (try? String(contentsOf: skillMD, encoding: .utf8)) ?? ""
            let meta = parseSkillFrontmatter(text)
            let prov = loadProvenance(skillDirURL: dirURL)
            let mtimeMs: Int64
            if let prov, prov.syncedAtMs > 0 {
                mtimeMs = prov.syncedAtMs
            } else if let attrs = try? fm.attributesOfItem(atPath: skillMD.path),
                      let date = attrs[.modificationDate] as? Date {
                mtimeMs = Int64(date.timeIntervalSince1970 * 1000)
            } else {
                mtimeMs = 0
            }
            let displayName = meta.name.isEmpty ? folderName : meta.name
            let source = prov?.source ?? ""
            let isCustom = (prov?.isCustom ?? false) || source.hasPrefix("custom:")
            results.append(AIWikiSkillSummary(
                name: displayName,
                description: meta.description,
                relativePath: "\(vaultSkillsRelativeDir)/\(folderName)/SKILL.md",
                absolutePath: skillMD.path,
                source: source,
                commitHash: prov?.commitHash ?? "",
                isCustom: isCustom,
                updatedAtMs: mtimeMs
            ))
        }
        results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return results
    }

    static func wikiSkillStatus(vaultURL: URL?, config: AIMemoryConfig) -> AIWikiSkillStatus {
        let configuredSource = config.wikiSkillSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AIMemoryConfig.defaultWikiSkillSource
            : config.wikiSkillSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuredName = config.wikiSkillName.trimmingCharacters(in: .whitespacesAndNewlines)
        let customPath = config.wikiSkillCustomPath.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let vaultURL, AIMemoryVaultEngine.vaultExists(vaultURL.path) else {
            return AIWikiSkillStatus.empty(
                configuredSource: configuredSource,
                configuredName: configuredName,
                customPath: customPath
            )
        }

        let vaultSkills = listVaultSkills(vaultURL: vaultURL)
        var errorMessage = ""
        let active = resolveActiveWikiSkill(
            vaultURL: vaultURL,
            config: config,
            vaultSkills: vaultSkills,
            errorOut: &errorMessage
        )

        return AIWikiSkillStatus(
            vaultConfigured: true,
            installed: active != nil,
            activeSkill: active,
            vaultSkills: vaultSkills,
            configuredSource: configuredSource,
            configuredName: configuredName,
            customPath: customPath,
            errorMessage: errorMessage
        )
    }

    static func resolveActiveWikiSkill(vaultURL: URL, config: AIMemoryConfig) -> AIWikiSkillSummary? {
        var unused = ""
        return resolveActiveWikiSkill(
            vaultURL: vaultURL,
            config: config,
            vaultSkills: listVaultSkills(vaultURL: vaultURL),
            errorOut: &unused
        )
    }

    private static func resolveActiveWikiSkill(
        vaultURL: URL,
        config: AIMemoryConfig,
        vaultSkills: [AIWikiSkillSummary],
        errorOut: inout String
    ) -> AIWikiSkillSummary? {
        let fm = FileManager.default
        let customRaw = config.wikiSkillCustomPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customRaw.isEmpty {
            let resolved = resolveLocalURL(customRaw, vaultURL: vaultURL)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
                errorOut = L("自定义 Wiki Skill 路径不存在：%@", customRaw)
                return nil
            }
            let skillURL = isDir.boolValue ? resolved.appendingPathComponent("SKILL.md") : resolved
            guard fm.fileExists(atPath: skillURL.path) else {
                errorOut = L("自定义目录中未找到 SKILL.md：%@", customRaw)
                return nil
            }
            let text = (try? String(contentsOf: skillURL, encoding: .utf8)) ?? ""
            let meta = parseSkillFrontmatter(text)
            let fallbackName = isDir.boolValue ? resolved.lastPathComponent : resolved.deletingPathExtension().lastPathComponent
            let name = meta.name.isEmpty ? (fallbackName.uppercased() == "SKILL" ? "custom-wiki-skill" : fallbackName) : meta.name
            let mtimeMs: Int64
            if let attrs = try? fm.attributesOfItem(atPath: skillURL.path),
               let date = attrs[.modificationDate] as? Date {
                mtimeMs = Int64(date.timeIntervalSince1970 * 1000)
            } else {
                mtimeMs = 0
            }
            let relPath: String
            let vaultPrefix = vaultURL.standardizedFileURL.path + "/"
            let stdPath = skillURL.standardizedFileURL.path
            if stdPath.hasPrefix(vaultPrefix) {
                relPath = String(stdPath.dropFirst(vaultPrefix.count))
            } else {
                relPath = customRaw
            }
            return AIWikiSkillSummary(
                name: name,
                description: meta.description,
                relativePath: relPath,
                absolutePath: skillURL.path,
                source: "custom",
                commitHash: "",
                isCustom: true,
                updatedAtMs: mtimeMs
            )
        }

        let requestedName = config.wikiSkillName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedName.isEmpty {
            let lower = requestedName.lowercased()
            if let matched = vaultSkills.first(where: { item in
                let folder = URL(fileURLWithPath: item.absolutePath).deletingLastPathComponent().lastPathComponent.lowercased()
                return item.name.lowercased() == lower || folder == lower
            }) {
                return matched
            }
            if lower == "ai-memory-wiki",
               let legacyFallback = vaultSkills.first(where: { item in
                   let folder = URL(fileURLWithPath: item.absolutePath).deletingLastPathComponent().lastPathComponent.lowercased()
                   return item.name.lowercased() == AIMemoryConfig.defaultWikiSkillName || folder == AIMemoryConfig.defaultWikiSkillName
               }) {
                return legacyFallback
            }
            return nil
        }

        if let preferred = vaultSkills.first(where: {
            let n = $0.name.lowercased()
            return n.contains("wiki") || n.contains("memory")
        }) {
            return preferred
        }
        return vaultSkills.first
    }

    static func readSkillContent(skill: AIWikiSkillSummary, maxChars: Int = maxSkillContentChars) -> String {
        guard let text = try? String(contentsOfFile: skill.absolutePath, encoding: .utf8) else {
            return ""
        }
        if text.count <= maxChars {
            return text
        }
        return String(text.prefix(maxChars)) + "\n\n... [truncated at \(maxChars) chars; full file at \(skill.absolutePath)]"
    }

    // MARK: - Internal Helpers

    private static func resolveLocalURL(_ raw: String, vaultURL: URL) -> URL {
        let expanded = expandTilde(raw)
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return vaultURL.appendingPathComponent(expanded).standardizedFileURL
    }

    private static func sanitizeSkillName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidSkillName(trimmed) { return trimmed }
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\0"]
        var cleaned = String(trimmed.map { forbidden.contains($0) || $0.isNewline ? "-" : $0 })
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.replacingOccurrences(of: "..", with: "-")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
        return cleaned.isEmpty ? "custom-wiki-skill" : String(cleaned.prefix(64))
    }

    private static func withPreparedSourceRoot<T>(
        _ parsed: AIParsedSkillSource,
        body: (URL, String) throws -> T
    ) throws -> T {
        let fm = FileManager.default
        if parsed.isLocal {
            let localURL = URL(fileURLWithPath: parsed.cloneURL.replacingOccurrences(of: "file://", with: ""), isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: localURL.path, isDirectory: &isDir), isDir.boolValue else {
                throw makeError(code: 404, message: L("本地仓库目录不存在：%@", localURL.path))
            }
            let hasGit = fm.fileExists(atPath: localURL.appendingPathComponent(".git").path)
            if hasGit && !parsed.ref.isEmpty {
                let tmp = fm.temporaryDirectory.appendingPathComponent("prism-skill-repo-\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: tmp) }
                try cloneRepository(parsed: parsed, destination: tmp)
                let commit = readGitHeadShort(repoURL: tmp)
                return try body(tmp, commit)
            }
            let commit = hasGit ? readGitHeadShort(repoURL: localURL) : ""
            return try body(localURL, commit)
        }

        let tmp = fm.temporaryDirectory.appendingPathComponent("prism-skill-repo-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try cloneRepository(parsed: parsed, destination: tmp)
        let commit = readGitHeadShort(repoURL: tmp)
        return try body(tmp, commit)
    }

    private static func cloneRepository(parsed: AIParsedSkillSource, destination: URL) throws {
        var args = ["clone", "--depth", "1"]
        if !parsed.ref.isEmpty {
            guard !parsed.ref.hasPrefix("-") else {
                throw makeError(code: 400, message: L("非法的分支/标签名：%@", parsed.ref))
            }
            args.append(contentsOf: ["--branch", parsed.ref])
        }
        args.append(contentsOf: ["--", parsed.cloneURL, destination.path])

        let result = runGitCommand(args: args, cwd: nil, timeoutSec: 30)
        if result.timedOut {
            throw makeError(code: 504, message: L("拉取仓库超时（30s）：%@", parsed.displaySource))
        }
        if result.exitCode != 0 {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = detail.isEmpty ? "exit \(result.exitCode)" : detail
            throw makeError(code: 502, message: L("拉取仓库 %@ 失败：%@", parsed.displaySource, msg))
        }
    }

    private static func readGitHeadShort(repoURL: URL) -> String {
        let res = runGitCommand(args: ["rev-parse", "--short", "HEAD"], cwd: repoURL, timeoutSec: 10)
        guard res.exitCode == 0 else { return "" }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func runGitCommand(args: [String], cwd: URL?, timeoutSec: TimeInterval) -> AIMemoryGitResult {
        guard let gitBin = AIMemoryAgentRunner.resolveBinary("git") else {
            return AIMemoryGitResult(exitCode: 127, stdout: "", stderr: "git binary not found")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: gitBin)
        proc.arguments = args
        if let cwd { proc.currentDirectoryURL = cwd }

        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }

        do {
            try proc.run()
        } catch {
            return AIMemoryGitResult(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }

        let outBox = Locked(Data())
        let errBox = Locked(Data())
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            outBox.set(data)
            ioGroup.leave()
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            errBox.set(data)
            ioGroup.leave()
        }

        let waitRes = done.wait(timeout: .now() + timeoutSec)
        if waitRes == .timedOut {
            proc.terminate()
            _ = ioGroup.wait(timeout: .now() + 2)
            return AIMemoryGitResult(exitCode: -1, stdout: "", stderr: "git command timed out", timedOut: true)
        }

        _ = ioGroup.wait(timeout: .now() + 5)
        let outData = outBox.get()
        let errData = errBox.get()
        return AIMemoryGitResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private static func scanSkillsInRepo(
        rootURL: URL,
        parsed: AIParsedSkillSource,
        commitHash: String
    ) -> [AIWikiSkillSummary] {
        let fm = FileManager.default
        var found: [AIWikiSkillSummary] = []
        var seenDirs = Set<String>()
        let skippedDirs: Set<String> = [".git", ".agents", ".github", "node_modules", ".DS_Store"]

        func considerDir(_ dirURL: URL, relativePrefix: String) {
            let stdPath = dirURL.standardizedFileURL.path
            guard !seenDirs.contains(stdPath) else { return }
            let skillMD = dirURL.appendingPathComponent("SKILL.md")
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: skillMD.path, isDirectory: &isDir), !isDir.boolValue else { return }
            seenDirs.insert(stdPath)
            let text = (try? String(contentsOf: skillMD, encoding: .utf8)) ?? ""
            let meta = parseSkillFrontmatter(text)
            let fallbackName = relativePrefix.isEmpty
                ? (parsed.repoName.isEmpty ? AIMemoryConfig.defaultWikiSkillName : parsed.repoName)
                : dirURL.lastPathComponent
            let name = meta.name.isEmpty ? fallbackName : meta.name
            let relPath = relativePrefix.isEmpty ? "SKILL.md" : "\(relativePrefix)/SKILL.md"
            found.append(AIWikiSkillSummary(
                name: name,
                description: meta.description,
                relativePath: relPath,
                absolutePath: skillMD.path,
                source: parsed.displaySource,
                commitHash: commitHash,
                isCustom: false,
                updatedAtMs: 0
            ))
        }

        // 1. <root>/skills/<dir>/SKILL.md
        let skillsSubdir = rootURL.appendingPathComponent("skills", isDirectory: true)
        if let children = try? fm.contentsOfDirectory(at: skillsSubdir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for child in children where !skippedDirs.contains(child.lastPathComponent) {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue {
                    considerDir(child, relativePrefix: "skills/\(child.lastPathComponent)")
                }
            }
        }

        // 2. <root>/<dir>/SKILL.md
        if let children = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for child in children where !skippedDirs.contains(child.lastPathComponent) && child.lastPathComponent != "skills" {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue {
                    considerDir(child, relativePrefix: child.lastPathComponent)
                }
            }
        }

        // 3. <root>/SKILL.md
        considerDir(rootURL, relativePrefix: "")

        found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return found
    }

    private static func selectSkill(
        from discovered: [AIWikiSkillSummary],
        requestedName: String,
        subpath: String,
        displaySource: String
    ) throws -> AIWikiSkillSummary {
        let cleanSubpath = subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !cleanSubpath.isEmpty {
            let targetMD = "\(cleanSubpath)/SKILL.md"
            if let match = discovered.first(where: { $0.relativePath == targetMD || $0.relativePath == cleanSubpath }) {
                return match
            }
        }

        if !requestedName.isEmpty {
            let lower = requestedName.lowercased()
            if let exact = discovered.first(where: { item in
                let folder = URL(fileURLWithPath: item.absolutePath).deletingLastPathComponent().lastPathComponent.lowercased()
                return item.name.lowercased() == lower || folder == lower
            }) {
                return exact
            }
            if lower == "ai-memory-wiki" {
                if let fallback = discovered.first(where: { item in
                    let folder = URL(fileURLWithPath: item.absolutePath).deletingLastPathComponent().lastPathComponent.lowercased()
                    return item.name.lowercased() == AIMemoryConfig.defaultWikiSkillName || folder == AIMemoryConfig.defaultWikiSkillName
                }) {
                    return fallback
                }
                if let preferred = discovered.first(where: {
                    let n = $0.name.lowercased()
                    return n.contains("wiki") || n.contains("memory")
                }) {
                    return preferred
                }
            }
            let names = discovered.map(\.name).joined(separator: ", ")
            throw makeError(code: 404, message: L("在 %@ 中未找到 Skill「%@」。发现的 Skill：%@", displaySource, requestedName, names))
        }

        if discovered.count == 1 {
            return discovered[0]
        }
        if let preferred = discovered.first(where: {
            let n = $0.name.lowercased()
            return n.contains("wiki") || n.contains("memory")
        }) {
            return preferred
        }
        let names = discovered.map(\.name).joined(separator: ", ")
        throw makeError(code: 400, message: L("仓库 %@ 包含多个 Skill，请指定 Skill 名称：%@", displaySource, names))
    }

    private static func installSkillDirectoryAtomically(
        from sourceDir: URL,
        toVaultURL vaultURL: URL,
        skillName: String,
        provenance: AIWikiSkillProvenance
    ) throws -> URL {
        let fm = FileManager.default
        let skillsRoot = vaultSkillsDirectory(vaultURL: vaultURL)
        try fm.createDirectory(at: skillsRoot, withIntermediateDirectories: true)

        let stagingDir = skillsRoot.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let targetDir = skillsRoot.appendingPathComponent(skillName, isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            try copyDirectorySafely(from: sourceDir, to: stagingDir, sourceRoot: sourceDir)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let provData = try encoder.encode(provenance)
            try provData.write(to: stagingDir.appendingPathComponent(provenanceFileName), options: .atomic)

            if fm.fileExists(atPath: targetDir.path) {
                try fm.removeItem(at: targetDir)
            }
            try fm.moveItem(at: stagingDir, to: targetDir)
        } catch {
            try? fm.removeItem(at: stagingDir)
            throw error
        }
        return targetDir.appendingPathComponent("SKILL.md")
    }

    private static func copyDirectorySafely(from srcDir: URL, to dstDir: URL, sourceRoot: URL) throws {
        let fm = FileManager.default
        let stdRoot = sourceRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let entries = try fm.contentsOfDirectory(
            at: srcDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: []
        )

        for entry in entries {
            let name = entry.lastPathComponent
            if name == ".git" || name == ".DS_Store" || name == provenanceFileName { continue }
            let destEntry = dstDir.appendingPathComponent(name)
            let values = try entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true {
                let resolved = entry.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved == stdRoot || resolved.hasPrefix(stdRoot + "/") else {
                    throw makeError(code: 400, message: L("拒绝复制越界符号链接：%@", name))
                }
            }
            if values.isDirectory == true {
                try fm.createDirectory(at: destEntry, withIntermediateDirectories: true)
                try copyDirectorySafely(from: entry, to: destEntry, sourceRoot: sourceRoot)
            } else {
                try fm.copyItem(at: entry, to: destEntry)
            }
        }
    }

    private static func loadProvenance(skillDirURL: URL) -> AIWikiSkillProvenance? {
        let url = skillDirURL.appendingPathComponent(provenanceFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AIWikiSkillProvenance.self, from: data)
    }

    private static func makeError(code: Int, message: String) -> NSError {
        NSError(domain: "AIMemoryWikiSkill", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
