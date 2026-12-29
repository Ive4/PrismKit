// SPDX-License-Identifier: MIT

import Foundation

enum AIMemorySkillInstaller {
    static let cliRelativePath = ".local/bin/prism-memory"
    static let skillRelativePaths = [
        ".agents/skills/ai-memory-wiki/SKILL.md",
        ".gemini/config/skills/ai-memory-wiki/SKILL.md",
    ]

    static func cliURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory.appendingPathComponent(cliRelativePath)
    }

    static func skillURLs(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        skillRelativePaths.map { homeDirectory.appendingPathComponent($0) }
    }

    static func isCLIInstalled(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        FileManager.default.isExecutableFile(atPath: cliURL(homeDirectory: homeDirectory).path)
    }

    static func isSkillInstalled(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let fm = FileManager.default
        return skillURLs(homeDirectory: homeDirectory).allSatisfy { fm.fileExists(atPath: $0.path) }
    }

    static func skillDirectoryStatuses(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [AISkillDirectoryStatus] {
        buildDirectoryStatuses(
            skillName: "ai-memory-wiki",
            relativePaths: skillRelativePaths,
            expectedContent: skillMarkdown,
            homeDirectory: homeDirectory
        )
    }

    static func allSkillOverviews(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [AISkillInstallOverview] {
        let sessionDirs = buildDirectoryStatuses(
            skillName: "ai-session-digest",
            relativePaths: AISessionSkillInstaller.skillRelativePaths,
            expectedContent: AISessionSkillInstaller.skillMarkdown,
            homeDirectory: homeDirectory
        )
        let memoryDirs = skillDirectoryStatuses(homeDirectory: homeDirectory)
        return [
            AISkillInstallOverview(skillName: "ai-session-digest", directories: sessionDirs),
            AISkillInstallOverview(skillName: "ai-memory-wiki", directories: memoryDirs),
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

    static func installSkill(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [URL] {
        let fm = FileManager.default
        let urls = skillURLs(homeDirectory: homeDirectory)
        let content = skillMarkdown
        for url in urls {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        return urls
    }

    static func installAll(
        executablePath: String = AISessionSkillInstaller.defaultAppExecutablePath(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        _ = try installCLI(executablePath: executablePath, homeDirectory: homeDirectory)
        _ = try installSkill(homeDirectory: homeDirectory)
    }

    static let skillMarkdown = """
    ---
    name: ai-memory-wiki
    description: Read, search, stage proposals, lint, prepare daily/weekly distillation bundles, and enforce red-line guardrails on the local LLM Wiki Vault via the `prism-memory` CLI.
    ---

    # AI Memory & LLM Wiki (`prism-memory`)

    Use the `prism-memory` CLI (zero MCP schema overhead) to work with the local LLM Wiki Vault safely and with minimal tokens. The Vault's Markdown files remain the single source of truth; PrismKit manages the derived CJK FTS5 index, wikilink graph, Staging Inbox, session watermarks, deterministic linter, and Git guardrails.

    ## Progressive Disclosure Read Workflow

    1. **L0 — Context (profile, hot memory, project decisions, overview)**
       ```bash
       prism-memory context --project "<name>" --max-chars 6000 --json
       ```

    2. **L1 — Search (SQLite FTS5 + CJK bigrams)**
       ```bash
       prism-memory search "<keywords>" --layer wiki --limit 10 --json
       ```
       Optional filters: `--layer wiki|memory|learning|raw|templates|root`, `--type <note_type>`, `--tag <tag>`, `--reviewed true|false`.

    3. **L2/L3 — Exact Note & Wikilink Graph**
       ```bash
       prism-memory get "<path_or_alias>" --max-chars 20000 --json
       prism-memory links "<path_or_alias>" --json
       ```

    ## Frictionless Capture (Staging Inbox)

    Never mutate the Vault during routine coding tasks when capturing a quick fact, decision, or bug lesson. Stage it into the inbox instead:

    ```bash
    prism-memory propose --kind fact|decision|troubleshooting|idea|concept|entity --title "<title>" --content "<content>" --why "<reason>" --project "<name>" --session "<global_id>" --json
    ```

    Place `--` before positional arguments if a value starts with `-`.

    ## Daily & Weekly Compilation Workflow

    1. **Prepare deterministic bundle** (sessions since watermark + pending inbox + unprocessed `00-Raw/` + zero-token lint):
       ```bash
       prism-memory prepare-daily --json
       prism-memory prepare-weekly --days 7 --json
       ```
    2. **Drill down selectively** using `prism-sessions outline <global_id> --json` and `prism-sessions excerpt <global_id> --from 1 --to 6 --json`.
    3. **Compile edits in the Vault** following `<vault>/AGENTS.md`.
    4. **Enforce hard guardrails** (`00-Raw/` read-only, `Learning/` protected, `reviewed: true` append-only, `hot.md` line limit, `log.md` append-only):
       ```bash
       prism-memory verify-vault --json
       ```
    5. **Commit & advance watermark** only after verification passes:
       ```bash
       prism-memory commit-daily --mark-inbox-applied --message "daily: distill YYYY-MM-DD" --json
       ```
       Add `--push` only when syncing to remote.

    ## Maintenance Commands

    - `prism-memory status --json`
    - `prism-memory reindex [--full] --json`
    - `prism-memory lint --json`
    - `prism-memory inbox list [--status pending|applied|discarded|all] --json`
    - `prism-memory diff --json`
    - `prism-memory install-cli` / `prism-memory install-skill`
    """
}
