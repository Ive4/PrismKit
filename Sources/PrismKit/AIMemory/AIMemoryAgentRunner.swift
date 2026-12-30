// SPDX-License-Identifier: MIT

import Foundation

final class AIMemoryAgentRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var currentProcess: Process?
    private var currentACPClient: AIMemoryACPClient?
    private var cancelled = false

    static let searchPATH: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.opencode/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.nvm/current/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.cargo/bin",
            "\(home)/.asdf/shims",
            "\(home)/.mise/shims",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        if let envPath = ProcessInfo.processInfo.environment["PATH"], !envPath.isEmpty {
            candidates.append(contentsOf: envPath.split(separator: ":").map(String.init))
        }
        var seen = Set<String>()
        var result: [String] = []
        for entry in candidates {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result.joined(separator: ":")
    }()

    static func splitShellArguments(_ command: String) -> [String] {
        var args: [String] = []
        var current = ""
        var hasToken = false
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        for ch in command {
            if escaped {
                current.append(ch)
                hasToken = true
                escaped = false
                continue
            }
            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                }
                hasToken = true
                continue
            }
            if inDoubleQuote {
                if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                } else {
                    current.append(ch)
                }
                hasToken = true
                continue
            }
            switch ch {
            case "\\":
                escaped = true
                hasToken = true
            case "'":
                inSingleQuote = true
                hasToken = true
            case "\"":
                inDoubleQuote = true
                hasToken = true
            case " ", "\t", "\n", "\r":
                if hasToken {
                    args.append(current)
                    current = ""
                    hasToken = false
                }
            default:
                current.append(ch)
                hasToken = true
            }
        }
        if escaped {
            current.append("\\")
            hasToken = true
        }
        if hasToken {
            args.append(current)
        }
        return args
    }

    static func resolveBinary(_ name: String) -> String? {
        let fm = FileManager.default
        if name.contains("/") && fm.isExecutableFile(atPath: name) {
            return name
        }
        for dir in searchPATH.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func buildPrompt(
        weekly: Bool,
        vaultPath: String,
        bundleMarkdown: String,
        activeSkill: AIWikiSkillSummary? = nil,
        skillContent: String = ""
    ) -> String {
        let modeName = weekly ? "weekly" : "daily"
        let trimmedContent = skillContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions: String
        if let activeSkill, !trimmedContent.isEmpty {
            instructions = """
            Execute the `\(modeName)` Vault distillation run using the active project Wiki Skill (`\(activeSkill.name)` at `\(activeSkill.absolutePath)`).
            1. Follow the workflow, conventions, and guardrails specified in the Active Wiki Skill below (along with `\(vaultPath)/AGENTS.md` if present).
            2. Review the \(modeName) bundle below (incremental sessions since watermark, pending Staging Inbox proposals, unprocessed inputs, and deterministic lint issues).
            3. Finish by running `prism-memory verify-vault --json` and report a concise summary. Do NOT run `git push` unless explicitly instructed.

            ## Active Wiki Skill (\(activeSkill.name))

            Path: `\(activeSkill.absolutePath)`

            \(trimmedContent)
            """
        } else {
            instructions = """
            Execute the `\(modeName)` Vault distillation run following the workflow defined in `\(vaultPath)/AGENTS.md` (no project Wiki Skill is currently synced into `\(vaultPath)/.agents/skills/`).
            1. Read `\(vaultPath)/AGENTS.md` and follow its compilation rules, directory layout, and red-line guardrails.
            2. Review the \(modeName) bundle below (incremental sessions since watermark, pending Staging Inbox proposals, unprocessed inputs, and deterministic lint issues).
            3. Finish by running `prism-memory verify-vault --json` and report a concise summary. Do NOT run `git push` unless explicitly instructed.
            """
        }

        return """
        # PrismKit AI Memory — \(modeName.uppercased()) Compilation Run

        \(instructions)

        ---

        \(bundleMarkdown)
        """
    }

    static func buildCopyableAgentPrompt(
        weekly: Bool,
        vaultPath: String,
        activeSkill: AIWikiSkillSummary? = nil
    ) -> String {
        let mode = weekly ? "weekly" : "daily"
        let prepCmd = weekly ? "prism-memory prepare-weekly --json" : "prism-memory prepare-daily --json"
        let skillInstruction: String
        if let activeSkill {
            skillInstruction = "2. Read and follow the project Wiki Skill `\(activeSkill.name)` (`\(activeSkill.absolutePath)`) and `\(vaultPath)/AGENTS.md` if present."
        } else {
            skillInstruction = "2. Read and follow the workflow defined in `\(vaultPath)/AGENTS.md` (sync a project Wiki Skill into `\(vaultPath)/.agents/skills/` in AI Memory Settings → Runner if desired)."
        }
        return """
        Run the PrismKit AI Memory `\(mode)` distillation workflow:
        1. Run `\(prepCmd)` to fetch the deterministic incremental bundle (sessions since watermark, pending inbox proposals, and lint issues).
        \(skillInstruction)
        3. For high-signal sessions, inspect selectively with `prism-sessions outline <global_id> --json` and `prism-sessions excerpt <global_id> --from 1 --to 6 --json`.
        4. Apply Vault updates directly on disk following the active skill/project rules.
        5. Verify guardrails with `prism-memory verify-vault --json`. Only after it passes, run `prism-memory commit-daily --mark-inbox-applied --json` (add `--push` if you want remote sync).
        """
    }

    private static func rankCandidateNotes(
        for issues: [AIMemoryLintIssue],
        existingNotes: [(path: String, title: String)],
        limit: Int = 250
    ) -> String {
        var tokenSet = Set<String>()
        var rawTargets: [String] = []
        let sepSet = CharacterSet(charactersIn: "/|#[](){}:.,;\"'` \t\r\n-_")
        for issue in issues {
            let raw = (issue.detail.isEmpty ? issue.message : issue.detail)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                rawTargets.append(raw.lowercased())
            }
            for part in raw.components(separatedBy: sepSet) {
                let tok = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if tok.count >= 2 {
                    tokenSet.insert(tok)
                }
            }
            let stem = URL(fileURLWithPath: issue.path).deletingPathExtension().lastPathComponent.lowercased()
            for part in stem.components(separatedBy: sepSet) {
                let tok = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if tok.count >= 2 {
                    tokenSet.insert(tok)
                }
            }
        }

        let rankedNotes: [(note: (path: String, title: String), score: Int)] = existingNotes.map { note in
            let lowerPath = note.path.lowercased()
            let lowerTitle = note.title.lowercased()
            let stem = URL(fileURLWithPath: note.path).deletingPathExtension().lastPathComponent.lowercased()
            var score = 0
            for raw in rawTargets {
                if stem == raw || lowerTitle == raw {
                    score += 10
                } else if lowerPath.contains(raw) || lowerTitle.contains(raw) {
                    score += 5
                }
            }
            for tok in tokenSet {
                if stem == tok || lowerTitle == tok {
                    score += 4
                } else if lowerPath.contains(tok) || lowerTitle.contains(tok) {
                    score += 1
                }
            }
            return (note, score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.note.path < rhs.note.path
        }

        return rankedNotes.prefix(limit).map { entry -> String in
            let note = entry.note
            if note.title.isEmpty {
                return "- `\(note.path)`"
            }
            return "- `\(note.path)` (\(note.title))"
        }.joined(separator: "\n")
    }

    static func buildBrokenLinksFixPrompt(
        vaultPath: String,
        issues: [AIMemoryLintIssue],
        existingNotes: [(path: String, title: String)],
        hotOverLimit: (lines: Int, max: Int)? = nil
    ) -> String {
        let issueLines = issues.enumerated().map { idx, issue -> String in
            let target = issue.detail.isEmpty ? issue.message : issue.detail
            if !issue.detail.isEmpty && !issue.message.isEmpty && issue.detail != issue.message {
                return "\(idx + 1). `\(issue.path)` -> `\(target)` (\(issue.message))"
            }
            return "\(idx + 1). `\(issue.path)` -> `\(target)`"
        }.joined(separator: "\n")

        let topNotes = rankCandidateNotes(for: issues, existingNotes: existingNotes, limit: 250)

        let hotSection: String
        if let hotOverLimit {
            hotSection = """

            ## Hot Memory Line Limit

            `20-Memory/hot.md` currently has **\(hotOverLimit.lines) lines**, exceeding the limit of **\(hotOverLimit.max) lines**.
            Trim `20-Memory/hot.md` down to `<= \(hotOverLimit.max)` lines by archiving completed or stale entries into `10-Wiki/` or `20-Memory/decisions.md` without losing knowledge.
            """
        } else {
            hotSection = ""
        }

        return """
        # PrismKit AI Memory — Broken Wikilinks Repair

        Vault path: `\(vaultPath)`

        ## Broken Links to Repair (\(issues.count))

        \(issueLines.isEmpty ? "(None)" : issueLines)

        ## Candidate Existing Notes (top \(min(250, existingNotes.count)) of \(existingNotes.count))

        \(topNotes.isEmpty ? "(No indexed notes)" : topNotes)
        \(hotSection)
        ## Strict Repair Rules

        1. **Protected files — NEVER edit or delete existing lines** in `00-Raw/`, `log.md`, or any note with `reviewed: true` in frontmatter.
           - If a broken link lives inside a protected file (`00-Raw/`, `log.md`, or `reviewed: true`), fix it from the **target side**: create the missing note under `10-Wiki/` with valid frontmatter (and add it to `10-Wiki/index.md` / `index.md`), OR add the missing target name to `aliases:` in an existing non-reviewed note.
        2. **Editable (non-reviewed) notes** may be fixed in one of three ways:
           - Update `[[target]]` to the exact path/stem/alias of the correct existing note listed above.
           - Create a concise stub note in `10-Wiki/` with valid YAML frontmatter if the concept deserves its own note (and index it).
           - Convert an obsolete placeholder wikilink to plain text if it was never meant to be a note link.
        3. **Vault guardrails**:
           - Do NOT delete or rename any file under `Learning/`.
           - Respect the `20-Memory/hot.md` line count limit.
           - Keep all edits minimal, focused, and accurate.
        4. **Verification**:
           - Finish by running `prism-memory lint --json` and `prism-memory verify-vault --json`.
           - Report a concise summary of every change made and any remaining issues.
           - Do NOT run `git commit` or `git push`.
        """
    }

    static func buildLintIssuesFixPrompt(
        vaultPath: String,
        issues: [AIMemoryLintIssue],
        existingNotes: [(path: String, title: String)],
        hotMaxLines: Int
    ) -> String {
        let grouped = Dictionary(grouping: issues, by: \.category)
        let orderedCategories: [AIMemoryLintFixCategory] = [
            .brokenLink,
            .hotOverLimit,
            .unprocessedRaw,
            .unindexedWiki,
            .orphanNote,
            .missingFrontmatter,
            .lowConfidence,
        ]

        var sections: [String] = []
        var presentCategories = Set<String>()
        for category in orderedCategories {
            guard let items = grouped[category.rawValue], !items.isEmpty else { continue }
            presentCategories.insert(category.rawValue)
            let lines = items.enumerated().map { idx, issue -> String in
                let detail = issue.detail.isEmpty ? issue.message : issue.detail
                if !issue.detail.isEmpty && !issue.message.isEmpty && issue.detail != issue.message {
                    return "\(idx + 1). `\(issue.path)` — \(detail) (\(issue.message))"
                }
                return "\(idx + 1). `\(issue.path)` — \(detail)"
            }.joined(separator: "\n")
            sections.append("### `\(category.rawValue)` (\(items.count))\n\n\(lines)")
        }

        for (rawCat, items) in grouped.sorted(by: { $0.key < $1.key }) where !presentCategories.contains(rawCat) {
            let lines = items.enumerated().map { idx, issue -> String in
                let detail = issue.detail.isEmpty ? issue.message : issue.detail
                return "\(idx + 1). `\(issue.path)` — \(detail)"
            }.joined(separator: "\n")
            sections.append("### `\(rawCat)` (\(items.count))\n\n\(lines)")
        }

        var ruleLines: [String] = []
        if presentCategories.contains(AIMemoryLintFixCategory.brokenLink.rawValue) {
            ruleLines.append("- **`broken_link`**: Match moved/renamed notes or aliases from the candidate list. NEVER edit or delete existing lines in `00-Raw/`, `log.md`, or `reviewed: true` notes (fix from the target side instead by creating the missing note in `10-Wiki/` + updating `index.md`, or adding an alias to a non-reviewed note). For editable non-reviewed notes, update the `[[target]]`, create a stub in `10-Wiki/` with valid frontmatter and index it, or convert obsolete placeholder wikilinks to plain text.")
        }
        if presentCategories.contains(AIMemoryLintFixCategory.hotOverLimit.rawValue) {
            ruleLines.append("- **`hot_over_limit`**: Condense `20-Memory/hot.md` strictly to `<= \(hotMaxLines)` lines by archiving completed or stale items into `10-Wiki/`, `20-Memory/decisions.md`, or a daily note while keeping active priorities intact.")
        }
        if presentCategories.contains(AIMemoryLintFixCategory.unprocessedRaw.rawValue) {
            ruleLines.append("- **`unprocessed_raw`**: Read each listed `00-Raw/` file strictly READ-ONLY (never modify, rename, or delete anything in `00-Raw/`). Create a structured source summary in `10-Wiki/sources/` referencing the raw file path in `sources:` frontmatter, index the new summary in `index.md`, and append a summary entry to `log.md`.")
        }
        if presentCategories.contains(AIMemoryLintFixCategory.unindexedWiki.rawValue) {
            ruleLines.append("- **`unindexed_wiki`**: Read `index.md` and each listed `10-Wiki/` note, then add categorized wikilinks for those notes inside `index.md`.")
        }
        if presentCategories.contains(AIMemoryLintFixCategory.orphanNote.rawValue) {
            ruleLines.append("- **`orphan_note`**: Weave meaningful bidirectional `[[...]]` links between each listed orphan `10-Wiki/` note and related notes (`index.md`, `10-Wiki/overview.md`, or semantically related non-`reviewed` notes). If touching a `reviewed: true` note, stay strictly append-only.")
        }
        if presentCategories.contains(AIMemoryLintFixCategory.missingFrontmatter.rawValue) {
            ruleLines.append("- **`missing_frontmatter`**: Add ONLY missing required YAML frontmatter keys (`type`, `tags`, `aliases`, `confidence`, `reviewed`, `created`, `updated`, `sources`; or `type`, `reviewed`, `updated` for `10-Wiki/overview.md`). Never delete or overwrite existing lines in `reviewed: true` notes.")
        }
        if presentCategories.contains(AIMemoryLintFixCategory.lowConfidence.rawValue) {
            ruleLines.append("- **`low_confidence`**: Inspect and verify uncertain claims against existing Vault notes and session history (`prism-memory search` / `prism-sessions`). Strengthen notes with supporting sources and upgrade `confidence` only when verified; otherwise document the remaining uncertainty clearly. Respect `reviewed: true` append-only.")
        }

        let needsCandidates = presentCategories.contains(AIMemoryLintFixCategory.brokenLink.rawValue)
            || presentCategories.contains(AIMemoryLintFixCategory.orphanNote.rawValue)
            || presentCategories.contains(AIMemoryLintFixCategory.unindexedWiki.rawValue)

        let candidateSection: String
        if needsCandidates {
            let linkIssues = issues.filter {
                $0.category == AIMemoryLintFixCategory.brokenLink.rawValue
                    || $0.category == AIMemoryLintFixCategory.orphanNote.rawValue
                    || $0.category == AIMemoryLintFixCategory.unindexedWiki.rawValue
            }
            let topNotes = rankCandidateNotes(for: linkIssues, existingNotes: existingNotes, limit: 250)
            candidateSection = """

            ## Candidate Existing Notes (top \(min(250, existingNotes.count)) of \(existingNotes.count))

            \(topNotes.isEmpty ? "(No indexed notes)" : topNotes)
            """
        } else {
            candidateSection = ""
        }

        return """
        # PrismKit AI Memory — Vault Lint Issues Repair

        Vault path: `\(vaultPath)`
        `20-Memory/hot.md` limit: **\(hotMaxLines)** lines

        ## Lint Issues to Handle (\(issues.count))

        \(sections.isEmpty ? "(None)" : sections.joined(separator: "\n\n"))
        \(candidateSection)

        ## Category-Specific Remediation Rules

        \(ruleLines.isEmpty ? "- Resolve each listed lint issue with minimal, accurate edits." : ruleLines.joined(separator: "\n"))

        ## Strict Red-Line Guardrails

        1. `00-Raw/` is strictly READ-ONLY — never edit, rename, or delete existing files there.
        2. `Learning/` is protected — never delete or rename any file under `Learning/`.
        3. `log.md` and notes with `reviewed: true` are strictly append-only — never edit or delete existing lines.
        4. Keep `20-Memory/hot.md` at `<= \(hotMaxLines)` lines.

        ## Verification

        1. Finish by running `prism-memory lint --json` and `prism-memory verify-vault --json`.
        2. Report a concise summary of every change made and any remaining issues.
        3. Do NOT run `git commit` or `git push`.
        """
    }

    static func buildGuardrailFixPrompt(
        vaultPath: String,
        verifyReport: AIMemoryVerifyReport,
        statusShort: String,
        diffExcerpt: String
    ) -> String {
        let violationLines = verifyReport.violations.enumerated().map { idx, v -> String in
            "\(idx + 1). `[\(v.rule)]` `\(v.path)`: \(v.message)"
        }.joined(separator: "\n")

        let maxDiffChars = 12_000
        let boundedDiff: String
        if diffExcerpt.count > maxDiffChars {
            boundedDiff = String(diffExcerpt.prefix(maxDiffChars)) + "\n\n... [diff truncated at \(maxDiffChars) chars]"
        } else {
            boundedDiff = diffExcerpt
        }

        let maxStatusChars = 4_000
        let boundedStatus: String
        if statusShort.count > maxStatusChars {
            boundedStatus = String(statusShort.prefix(maxStatusChars)) + "\n... [status truncated]"
        } else {
            boundedStatus = statusShort
        }

        return """
        # PrismKit AI Memory — Guardrail Violation Repair

        Vault path: `\(vaultPath)`
        `20-Memory/hot.md`: **\(verifyReport.hotLineCount) / \(verifyReport.hotMaxLines)** lines

        ## Violations (\(verifyReport.violations.count))

        \(violationLines.isEmpty ? "(None)" : violationLines)

        ## Rule-by-Rule Remediation

        - `hot_line_limit`: Trim `20-Memory/hot.md` to `<= \(verifyReport.hotMaxLines)` lines by moving completed or archival entries to `10-Wiki/` or `20-Memory/decisions.md` while keeping active priorities intact.
        - `raw_readonly`: Restore any modified, renamed, or deleted tracked file under `00-Raw/` from `HEAD` (e.g., `git checkout HEAD -- <path>`). Never edit or delete files in `00-Raw/`.
        - `learning_protected`: Restore any deleted or renamed file under `Learning/` from `HEAD`. Never remove or rename `Learning/` assets.
        - `reviewed_append_only`: For notes marked `reviewed: true` in `HEAD`, restore every deleted or modified original line verbatim so the diff only contains pure additions (append-only).
        - `log_append_only`: Restore every deleted or modified original line in `log.md` from `HEAD` so `log.md` remains strictly append-only; place new entries at the end.

        ## Current `git status --short`

        ```text
        \(boundedStatus.trimmingCharacters(in: .whitespacesAndNewlines))
        ```

        ## Current `git diff` Excerpt

        ```diff
        \(boundedDiff.trimmingCharacters(in: .whitespacesAndNewlines))
        ```

        ## Verification

        1. Apply the minimum edits needed to resolve every listed violation without losing intended new knowledge.
        2. Run `prism-memory verify-vault --json` and confirm `"passed": true`.
        3. Report a concise summary of what you restored or adjusted.
        4. Do NOT run `git commit` or `git push`.
        """
    }

    static func buildParallelWorkerAddendum(
        weekly: Bool,
        targetKey: String,
        isLatestInBatch: Bool
    ) -> String {
        let unitLabel = weekly ? "week" : "date"
        let hotRule = isLatestInBatch
            ? "- You may update `20-Memory/hot.md` if needed for the latest batch item (keep it within the configured line limit)."
            : "- Do NOT edit `20-Memory/hot.md` — this file is reserved for the latest \(unitLabel) in the parallel batch to avoid merge conflicts."
        return """

        ---

        ## Parallel Batch Worker Rules (\(targetKey))

        You are running inside an isolated Git worktree for `\(targetKey)` as part of a parallel batch compilation run.
        - Focus strictly on compiling `\(targetKey)`'s own \(weekly ? "weekly review" : "daily note"), any new `10-Wiki/` notes strictly derived from this \(unitLabel)'s sessions/bundle, and appending `\(targetKey)`'s entry to `log.md`.
        - Prefer creating new focused notes or making minimal targeted additions to shared index files; avoid rewriting unrelated existing sections.
        \(hotRule)
        - Do NOT run `git commit` or `git push` — PrismKit will verify, deterministically merge, and commit each completed \(unitLabel) sequentially.
        """
    }

    static func makeRunID(
        taskKind: AIMemoryAgentTaskKind,
        date: Date = Date(),
        qualifier: String? = nil
    ) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(taskKind.rawValue)-\(df.string(from: date))"
        guard let rawQualifier = qualifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQualifier.isEmpty else {
            return base
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = String(rawQualifier.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !sanitized.isEmpty else { return base }
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        return "\(base)-\(sanitized)-\(suffix)"
    }

    static func makeRunID(weekly: Bool, date: Date = Date()) -> String {
        makeRunID(taskKind: weekly ? .weekly : .daily, date: date)
    }

    static func saveRunRecord(
        _ record: AIMemoryRunRecord,
        runsDirectory: URL = AIMemoryConfigStore.defaultRunsDirectory
    ) throws {
        try FileManager.default.createDirectory(at: runsDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(record)
        let url = runsDirectory.appendingPathComponent("\(record.id).json")
        try data.write(to: url, options: .atomic)
    }

    static func loadRecentRuns(
        limit: Int = 20,
        runsDirectory: URL = AIMemoryConfigStore.defaultRunsDirectory
    ) -> [AIMemoryRunRecord] {
        let safeLimit = max(1, min(limit, 200))
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: runsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let decoder = JSONDecoder()
        var records: [AIMemoryRunRecord] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(AIMemoryRunRecord.self, from: data) else {
                continue
            }
            records.append(record)
        }
        records.sort { $0.startedAtMs > $1.startedAtMs }
        return Array(records.prefix(safeLimit))
    }

    static func loadRunLog(record: AIMemoryRunRecord) -> String {
        guard !record.logPath.isEmpty,
              let text = try? String(contentsOfFile: record.logPath, encoding: .utf8) else {
            return ""
        }
        return text
    }

    static func detectSilentFailureReason(in output: String) -> String? {
        let lower = output.lowercased()
        let patterns = [
            "no output produced",
            "headless mode cannot prompt for",
            "so it was auto-denied",
        ]
        for pattern in patterns where lower.contains(pattern) {
            return pattern
        }
        return nil
    }

    func cancel() {
        let (proc, acpClient): (Process?, AIMemoryACPClient?) = lock.withLock {
            cancelled = true
            return (currentProcess, currentACPClient)
        }
        acpClient?.cancel()
        proc?.terminate()
    }

    func run(
        config: AIMemoryConfig,
        weekly: Bool,
        vaultURL: URL,
        bundleMarkdown: String,
        onOutput: @escaping @Sendable (String) -> Void
    ) -> Int32 {
        let activeSkill = AIMemorySkillInstaller.resolveActiveWikiSkill(vaultURL: vaultURL, config: config)
        let skillContent = activeSkill.map { AIMemorySkillInstaller.readSkillContent(skill: $0) } ?? ""
        let prompt = Self.buildPrompt(
            weekly: weekly,
            vaultPath: vaultURL.path,
            bundleMarkdown: bundleMarkdown,
            activeSkill: activeSkill,
            skillContent: skillContent
        )
        return run(
            config: config,
            taskKind: weekly ? .weekly : .daily,
            vaultURL: vaultURL,
            prompt: prompt,
            extraEnv: [
                "PRISM_MEMORY_SKILL_PATH": activeSkill?.absolutePath ?? "",
                "PRISM_MEMORY_SKILL_NAME": activeSkill?.name ?? "",
            ],
            onOutput: onOutput
        )
    }

    static func buildCLIArguments(
        preset: AIMemoryRunnerPreset,
        vaultPath: String,
        taskKind: AIMemoryAgentTaskKind,
        model: String,
        thinkingLevel: String
    ) -> [String] {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEffort = preset.normalizedThinkingToken(thinkingLevel)
        let effort: String? = normalizedEffort.isEmpty ? nil : normalizedEffort

        switch preset {
        case .claude:
            var args: [String] = []
            if !trimmedModel.isEmpty {
                args += ["--model", trimmedModel]
            }
            if let effort {
                args += ["--effort", effort]
            }
            args += ["-p", "-", "--add-dir", vaultPath]
            return args

        case .codex:
            var args = ["exec"]
            if !trimmedModel.isEmpty {
                args += ["--model", trimmedModel]
            }
            if let effort {
                args += ["-c", "model_reasoning_effort=\"\(effort)\""]
            }
            args += ["-C", vaultPath, "-"]
            return args

        case .agy:
            // Flags MUST precede -p/--print (agy v1.6+ treats any token immediately after -p as the prompt).
            // Pipe the full bundle prompt via stdin to avoid OS ARG_MAX limits.
            var args = ["--dangerously-skip-permissions", "--add-dir", vaultPath]
            if !trimmedModel.isEmpty {
                args += ["--model", trimmedModel]
            }
            if let effort {
                args += ["--effort", effort]
            }
            args += ["-p", "Execute the PrismKit AI Memory (\(taskKind.rawValue)) instructions provided on stdin."]
            return args

        case .custom:
            return []
        }
    }

    static func renderCustomCommand(
        template: String,
        promptPath: String,
        vaultPath: String,
        model: String,
        thinkingLevel: String
    ) -> String {
        func shQuote(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEffort = AIMemoryRunnerPreset.custom.normalizedThinkingToken(thinkingLevel)
        let effort: String? = normalizedEffort.isEmpty ? nil : normalizedEffort
        return template
            .replacingOccurrences(of: "{prompt_file}", with: shQuote(promptPath))
            .replacingOccurrences(of: "{vault_path}", with: shQuote(vaultPath))
            .replacingOccurrences(of: "{model}", with: trimmedModel.isEmpty ? "" : shQuote(trimmedModel))
            .replacingOccurrences(of: "{thinking_level}", with: effort.map(shQuote) ?? "")
    }

    func run(
        config: AIMemoryConfig,
        taskKind: AIMemoryAgentTaskKind,
        vaultURL: URL,
        prompt: String,
        extraEnv: [String: String] = [:],
        runID: String? = nil,
        onOutput: @escaping @Sendable (String) -> Void
    ) -> Int32 {
        lock.withLock { cancelled = false }

        let model = config.agentModel
        let thinkingLevel = config.effectiveThinkingLevel
        let effortValue = config.thinkingCLIValue() ?? ""

        let runsDir = AIMemoryConfigStore.defaultRunsDirectory
        do {
            try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        } catch {
            onOutput("Failed to create runs directory: \(error.localizedDescription)\n")
            return 1
        }

        let modeName = taskKind.rawValue
        let resolvedRunID = runID ?? Self.makeRunID(taskKind: taskKind)
        let promptURL = runsDir.appendingPathComponent("\(resolvedRunID).md")
        do {
            try prompt.write(to: promptURL, atomically: true, encoding: .utf8)
        } catch {
            onOutput("Failed to write prompt file: \(error.localizedDescription)\n")
            return 1
        }

        if config.agentRunnerTransport == .acp {
            let spec: ACPCommandSpec
            switch AIMemoryACPClient.resolveCommand(config: config, vaultURL: vaultURL) {
            case .success(let resolved):
                spec = resolved
            case .failure(let err):
                onOutput("Error: \(err.localizedDescription)\n")
                return Int32(err.code)
            }

            let acpClient = AIMemoryACPClient()
            let alreadyCancelled: Bool = lock.withLock {
                if cancelled { return true }
                currentACPClient = acpClient
                return false
            }
            if alreadyCancelled {
                onOutput("[ACP] Cancelled before launch.\n")
                return 130
            }

            let code = acpClient.run(
                spec: spec,
                modeName: modeName,
                promptURL: promptURL,
                vaultURL: vaultURL,
                prompt: prompt,
                model: model,
                thinkingLevel: thinkingLevel,
                preset: config.agentRunnerPreset,
                extraEnv: extraEnv,
                onOutput: onOutput
            )
            lock.withLock {
                if currentACPClient === acpClient {
                    currentACPClient = nil
                }
            }
            return code
        }

        let proc = Process()
        proc.currentDirectoryURL = vaultURL
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.searchPATH
        env["PRISM_MEMORY_PROMPT_FILE"] = promptURL.path
        env["PRISM_MEMORY_VAULT"] = vaultURL.path
        env["PRISM_MEMORY_MODE"] = modeName
        env["PRISM_MEMORY_MODEL"] = model
        env["PRISM_MEMORY_THINKING_LEVEL"] = effortValue
        for (key, value) in extraEnv {
            env[key] = value
        }
        proc.environment = env

        var stdinData: Data? = nil

        switch config.agentRunnerPreset {
        case .claude:
            guard let bin = Self.resolveBinary("claude") else {
                onOutput("Error: `claude` CLI not found in PATH.\n")
                return 127
            }
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = Self.buildCLIArguments(
                preset: .claude,
                vaultPath: vaultURL.path,
                taskKind: taskKind,
                model: model,
                thinkingLevel: thinkingLevel
            )
            stdinData = Data(prompt.utf8)

        case .codex:
            guard let bin = Self.resolveBinary("codex") else {
                onOutput("Error: `codex` CLI not found in PATH.\n")
                return 127
            }
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = Self.buildCLIArguments(
                preset: .codex,
                vaultPath: vaultURL.path,
                taskKind: taskKind,
                model: model,
                thinkingLevel: thinkingLevel
            )
            stdinData = Data(prompt.utf8)

        case .agy:
            guard let bin = Self.resolveBinary("agy") else {
                onOutput("Error: `agy` CLI not found in PATH.\n")
                return 127
            }
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = Self.buildCLIArguments(
                preset: .agy,
                vaultPath: vaultURL.path,
                taskKind: taskKind,
                model: model,
                thinkingLevel: thinkingLevel
            )
            stdinData = Data(prompt.utf8)

        case .custom:
            let template = config.customRunnerCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !template.isEmpty else {
                onOutput("Error: custom runner command is empty. Configure it in AI Memory Settings.\n")
                return 2
            }
            let cmd = Self.renderCustomCommand(
                template: template,
                promptPath: promptURL.path,
                vaultPath: vaultURL.path,
                model: model,
                thinkingLevel: thinkingLevel
            )
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", cmd]
        }

        let outputPipe = Pipe()
        proc.standardOutput = outputPipe
        proc.standardError = outputPipe

        let stdinPipe = Pipe()
        if stdinData != nil {
            proc.standardInput = stdinPipe
        }

        let capturedOutput = Locked<String>("")
        let maxCapturedChars = 65_536

        let handle = outputPipe.fileHandleForReading
        handle.readabilityHandler = { fh in
            let chunk = fh.availableData
            if !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) {
                capturedOutput.update { buf in
                    buf += text
                    if buf.count > maxCapturedChars {
                        buf = String(buf.suffix(maxCapturedChars))
                    }
                }
                onOutput(text)
            }
        }

        let doneSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            handle.readabilityHandler = nil
            doneSem.signal()
        }

        var bannerParts = [modeName]
        if !model.isEmpty {
            bannerParts.append("model=\(model)")
        }
        if !effortValue.isEmpty {
            bannerParts.append("effort=\(effortValue)")
        }
        onOutput("[$] Starting \(config.agentRunnerPreset.rawValue) (\(bannerParts.joined(separator: ", "))) -> prompt: \(promptURL.path)\n\n")

        do {
            try proc.run()
        } catch {
            handle.readabilityHandler = nil
            onOutput("Failed to launch runner process: \(error.localizedDescription)\n")
            return 1
        }

        lock.withLock {
            currentProcess = proc
            if cancelled {
                proc.terminate()
            }
        }

        if let data = stdinData {
            DispatchQueue.global(qos: .utility).async {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
                try? stdinPipe.fileHandleForWriting.close()
            }
        }

        doneSem.wait()
        let remaining = handle.readDataToEndOfFile()
        if !remaining.isEmpty, let text = String(data: remaining, encoding: .utf8) {
            capturedOutput.update { buf in
                buf += text
                if buf.count > maxCapturedChars {
                    buf = String(buf.suffix(maxCapturedChars))
                }
            }
            onOutput(text)
        }

        var code = proc.terminationStatus
        if code == 0, let reason = Self.detectSilentFailureReason(in: capturedOutput.get()) {
            onOutput("\n[runner] Detected silent failure: \(reason)\n")
            code = 2
        }
        lock.withLock { currentProcess = nil }
        onOutput("\n[$] Process exited with code \(code)\n")
        return code
    }
}
