// SPDX-License-Identifier: MIT

import Foundation

final class AIMemoryAgentRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var currentProcess: Process?
    private var cancelled = false

    static let searchPATH: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.nvm/current/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ].joined(separator: ":")
    }()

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
        bundleMarkdown: String
    ) -> String {
        let modeName = weekly ? "weekly" : "daily"
        let instructions: String
        if weekly {
            instructions = """
            Execute the `weekly` LLM Wiki synthesis protocol defined in `\(vaultPath)/AGENTS.md`:
            1. Read `AGENTS.md`, `index.md`, `10-Wiki/overview.md`, and `20-Memory/profile.md`.
            2. Review the weekly bundle below (past daily notes, `#idea/seed` items, pending Staging Inbox, recent log entries, and deterministic lint issues).
            3. Synthesize recurring themes into `10-Wiki/syntheses/` or `10-Wiki/concepts/`, promote mature ideas with `#idea/promoted`, update `10-Wiki/overview.md` and `index.md`, prune completed items from `20-Memory/hot.md` (strictly <= 50 lines), and append a `weekly` entry to `log.md`.
            4. Respect ALL red lines: NEVER modify `00-Raw/`, NEVER delete/rename `Learning/`, append-only on `reviewed: true` notes and `log.md`.
            5. Finish by running `prism-memory verify-vault --json` and report a concise summary. Do NOT run `git push` unless explicitly instructed.
            """
        } else {
            instructions = """
            Execute the `daily` LLM Wiki distillation protocol defined in `\(vaultPath)/AGENTS.md`:
            1. Read `AGENTS.md`, `index.md`, `10-Wiki/overview.md`, `20-Memory/profile.md`, and `20-Memory/hot.md`.
            2. Review the daily bundle below (new cross-tool sessions since watermark, pending Staging Inbox items, unprocessed `00-Raw/` files, and deterministic lint issues).
            3. For high-signal troubleshooting or architecture sessions, drill down selectively using `prism-sessions outline <global_id> --json` and `prism-sessions excerpt <global_id> --from 1 --to 6 --json`.
            4. Distill directly to disk:
               - Write/update the target daily note (`20-Memory/daily/YYYY-MM-DD*.md`).
               - Compile reusable knowledge/troubleshooting into `10-Wiki/` and update `index.md`.
               - Route durable preferences/decisions into `20-Memory/profile.md` / `20-Memory/decisions.md`.
               - Roll `20-Memory/hot.md` (strictly <= 50 lines).
               - Append a `daily` entry to `log.md`.
            5. Respect ALL red lines: NEVER modify `00-Raw/`, NEVER delete/rename `Learning/`, append-only on `reviewed: true` notes and `log.md`.
            6. Finish by running `prism-memory verify-vault --json` and report a concise summary. Do NOT run `git push` unless explicitly instructed.
            """
        }

        return """
        # PrismKit AI Memory — \(modeName.uppercased()) Compilation Run

        \(instructions)

        ---

        \(bundleMarkdown)
        """
    }

    static func buildCopyableAgentPrompt(weekly: Bool, vaultPath: String) -> String {
        let mode = weekly ? "weekly" : "daily"
        let prepCmd = weekly ? "prism-memory prepare-weekly --json" : "prism-memory prepare-daily --json"
        return """
        Run the PrismKit AI Memory `\(mode)` distillation workflow:
        1. Run `\(prepCmd)` to fetch the deterministic incremental bundle (sessions since watermark, pending inbox proposals, unprocessed `00-Raw/`, and zero-token lint issues).
        2. Read `\(vaultPath)/AGENTS.md`, `index.md`, `10-Wiki/overview.md`, `20-Memory/profile.md`, and `20-Memory/hot.md`.
        3. For high-signal sessions, inspect selectively with `prism-sessions outline <global_id> --json` and `prism-sessions excerpt <global_id> --from 1 --to 6 --json`.
        4. Compile updates into `20-Memory/daily/`, `10-Wiki/`, `20-Memory/profile.md` / `decisions.md` / `hot.md` (<= 50 lines), `index.md`, and append to `log.md`. Respect all safety red lines (`00-Raw/` read-only, `Learning/` protected, `reviewed: true` and `log.md` append-only).
        5. Verify guardrails with `prism-memory verify-vault --json`. Only after it passes, run `prism-memory commit-daily --mark-inbox-applied --json` (add `--push` if you want remote sync).
        """
    }

    static func makeRunID(weekly: Bool, date: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let modeName = weekly ? "weekly" : "daily"
        return "\(modeName)-\(df.string(from: date))"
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

    func cancel() {
        lock.withLock {
            cancelled = true
            currentProcess?.terminate()
        }
    }

    func run(
        config: AIMemoryConfig,
        weekly: Bool,
        vaultURL: URL,
        bundleMarkdown: String,
        onOutput: @escaping @Sendable (String) -> Void
    ) -> Int32 {
        lock.withLock { cancelled = false }

        let prompt = Self.buildPrompt(weekly: weekly, vaultPath: vaultURL.path, bundleMarkdown: bundleMarkdown)
        let runsDir = AIMemoryConfigStore.defaultRunsDirectory
        do {
            try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        } catch {
            onOutput("Failed to create runs directory: \(error.localizedDescription)\n")
            return 1
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let modeName = weekly ? "weekly" : "daily"
        let promptURL = runsDir.appendingPathComponent("\(modeName)-\(df.string(from: Date())).md")
        do {
            try prompt.write(to: promptURL, atomically: true, encoding: .utf8)
        } catch {
            onOutput("Failed to write prompt file: \(error.localizedDescription)\n")
            return 1
        }

        let proc = Process()
        proc.currentDirectoryURL = vaultURL
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.searchPATH
        env["PRISM_MEMORY_PROMPT_FILE"] = promptURL.path
        env["PRISM_MEMORY_VAULT"] = vaultURL.path
        env["PRISM_MEMORY_MODE"] = modeName
        proc.environment = env

        var stdinData: Data? = nil

        switch config.agentRunnerPreset {
        case .claude:
            guard let bin = Self.resolveBinary("claude") else {
                onOutput("Error: `claude` CLI not found in PATH.\n")
                return 127
            }
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["-p", "-", "--add-dir", vaultURL.path]
            stdinData = Data(prompt.utf8)

        case .codex:
            guard let bin = Self.resolveBinary("codex") else {
                onOutput("Error: `codex` CLI not found in PATH.\n")
                return 127
            }
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["exec", "-C", vaultURL.path, "-"]
            stdinData = Data(prompt.utf8)

        case .gemini:
            guard let bin = Self.resolveBinary("gemini") else {
                onOutput("Error: `gemini` CLI not found in PATH.\n")
                return 127
            }
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["-p", prompt]

        case .custom:
            let template = config.customRunnerCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !template.isEmpty else {
                onOutput("Error: custom runner command is empty. Configure it in AI Memory Settings.\n")
                return 2
            }
            let escapedPromptPath = "'" + promptURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let escapedVaultPath = "'" + vaultURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let cmd = template
                .replacingOccurrences(of: "{prompt_file}", with: escapedPromptPath)
                .replacingOccurrences(of: "{vault_path}", with: escapedVaultPath)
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

        let handle = outputPipe.fileHandleForReading
        handle.readabilityHandler = { fh in
            let chunk = fh.availableData
            if !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) {
                onOutput(text)
            }
        }

        let doneSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            handle.readabilityHandler = nil
            doneSem.signal()
        }

        onOutput("[$] Starting \(config.agentRunnerPreset.rawValue) (\(modeName)) -> prompt: \(promptURL.path)\n\n")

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
            onOutput(text)
        }

        let code = proc.terminationStatus
        lock.withLock { currentProcess = nil }
        onOutput("\n[$] Process exited with code \(code)\n")
        return code
    }
}
