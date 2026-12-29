// SPDX-License-Identifier: MIT

import Foundation

enum AISessionSkillInstaller {
    static let cliRelativePath = ".local/bin/prism-sessions"
    static let skillRelativePaths = [
        ".agents/skills/ai-session-digest/SKILL.md",
        ".gemini/config/skills/ai-session-digest/SKILL.md",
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

    static func defaultAppExecutablePath() -> String {
        let installed = "/Applications/PrismKit.app/Contents/MacOS/PrismKit"
        let current = Bundle.main.executablePath ?? CommandLine.arguments.first ?? installed
        if current.contains(".app/Contents/MacOS/"), FileManager.default.isExecutableFile(atPath: current) {
            return current
        }
        if FileManager.default.isExecutableFile(atPath: installed) {
            return installed
        }
        return current
    }

    static func installCLI(
        executablePath: String = defaultAppExecutablePath(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL {
        let url = cliURL(homeDirectory: homeDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let escaped = executablePath.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/sh
        # Installed by PrismKit AI Sessions Hub
        exec '\(escaped)' --sessions-cli "$@"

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
        executablePath: String = defaultAppExecutablePath(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        _ = try installCLI(executablePath: executablePath, homeDirectory: homeDirectory)
        _ = try installSkill(homeDirectory: homeDirectory)
    }

    static let skillMarkdown = """
    ---
    name: ai-session-digest
    description: Search, inspect, and hand off cross-tool and cross-device AI coding sessions indexed by PrismKit AI Sessions Hub using 3-layer progressive disclosure (`digest` -> `outline` -> `excerpt`/`handoff`).
    ---

    # AI Session Digest (`prism-sessions`)

    Use the `prism-sessions` CLI (zero MCP schema overhead) to recall prior decisions, code edits, debugging trails, and cross-device work without loading full transcripts into context.

    ## 3-Layer Progressive Disclosure Workflow

    1. **L1 — Digest (Search & rank matches, ~140-char snippets)**
       ```bash
       prism-sessions digest "<keywords>" --limit 10 --json
       ```
       Optional filters: `--tool codex,claude`, `--node <node_id>`, `--project <name>`, `--days 7`, `--no-flush`.

    2. **L2 — Outline (Turn-by-turn previews & touched files)**
       ```bash
       prism-sessions outline "<global_id>" --json
       ```

    3. **L3 — Excerpt or Handoff (Exact turns or continuation brief)**
       ```bash
       prism-sessions excerpt "<global_id>" --from 1 --to 4 --max-chars 6000 --json
       prism-sessions handoff "<global_id>" --last-turns 4 --json
       ```

    ## Other Commands

    - `prism-sessions status --json` — index count, gateway port, and tool breakdown
    - `prism-sessions sync --json` — trigger immediate local + remote node sync
    - `prism-sessions install-cli` / `prism-sessions install-skill` — reinstall CLI wrapper or skill file
    """
}
