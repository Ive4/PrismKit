// SPDX-License-Identifier: MIT

import Foundation

enum AIMemoryCLI {
    static let cliFlag = "--memory-cli"

    private enum GatewayCallResult {
        case response(status: Int, data: Data)
        case unreachable
    }

    static func isInvocation(_ arguments: [String]) -> Bool {
        if arguments.contains(cliFlag) { return true }
        if let first = arguments.first, URL(fileURLWithPath: first).lastPathComponent == "prism-memory" {
            return true
        }
        return false
    }

    static func run(_ arguments: [String] = CommandLine.arguments) -> Never {
        let filtered = normalizeArguments(arguments)
        let exitCode = execute(
            args: filtered,
            writeStdout: { print($0) },
            writeStderr: { fputs($0 + "\n", stderr) }
        )
        exit(exitCode)
    }

    static func normalizeArguments(_ arguments: [String]) -> [String] {
        var rest = Array(arguments.dropFirst())
        if let idx = rest.firstIndex(of: cliFlag) {
            rest.remove(at: idx)
        }
        return rest
    }

    @discardableResult
    static func execute(
        args: [String],
        config: AIMemoryConfig = AIMemoryConfigStore.load(),
        sessionConfig: AISessionConfig = AISessionConfigStore.load(),
        store: AIMemoryStore? = nil,
        sessionStore: AISessionStore? = nil,
        useGateway: Bool = true,
        writeStdout: (String) -> Void,
        writeStderr: (String) -> Void
    ) -> Int32 {
        let wantsJSON = args.contains("--json")
        var cleanArgs: [String] = []
        var afterDoubleDash = false
        for a in args {
            if a == "--" && !afterDoubleDash {
                afterDoubleDash = true
                cleanArgs.append(a)
                continue
            }
            if !afterDoubleDash && a == "--json" {
                continue
            }
            cleanArgs.append(a)
        }

        let command = cleanArgs.first?.lowercased() ?? "help"
        let tail = Array(cleanArgs.dropFirst())
        let port = sessionConfig.gatewayPort

        func outputJSON(_ data: Data) {
            if let str = String(data: data, encoding: .utf8) {
                writeStdout(str)
            }
        }

        func outputEncodable<T: Encodable>(_ value: T) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(value) {
                outputJSON(data)
            }
        }

        func outputError(_ message: String, code: Int32 = 1) -> Int32 {
            if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": false, "error": message]) {
                outputJSON(data)
            } else {
                writeStderr(message)
            }
            return code
        }

        func handleGatewayError(status: Int, data: Data) -> Int32 {
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
                ?? "Gateway returned HTTP \(status)"
            if wantsJSON {
                outputJSON(data.isEmpty ? Data(#"{"ok":false,"error":"HTTP \#(status)"}"#.utf8) : data)
            } else {
                writeStderr(msg)
            }
            return 1
        }

        func openMemoryStore() -> AIMemoryStore? {
            if let store { return store }
            return try? AIMemoryStore(databaseURL: AIMemoryConfigStore.defaultDatabaseURL)
        }

        func openSessionStore() -> AISessionStore? {
            if let sessionStore { return sessionStore }
            let url = AISessionConfigStore.defaultDatabaseURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try? AISessionStore(databaseURL: url)
        }

        let envVaultPath = ProcessInfo.processInfo.environment["PRISM_MEMORY_VAULT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let overrideVaultURL: URL? = {
            guard !envVaultPath.isEmpty, AIMemoryVaultEngine.vaultExists(envVaultPath) else { return nil }
            return URL(fileURLWithPath: envVaultPath, isDirectory: true)
        }()
        let configuredVaultPath = config.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let pointsToAlternateVault: Bool = {
            guard let overrideVaultURL else { return false }
            guard !configuredVaultPath.isEmpty else { return true }
            let overrideStd = overrideVaultURL.resolvingSymlinksInPath().standardizedFileURL.path
            let configuredStd = URL(fileURLWithPath: configuredVaultPath, isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path
            return overrideStd != configuredStd
        }()
        let effectiveUseGateway = useGateway && !pointsToAlternateVault

        func requireVaultURL() -> URL? {
            if let overrideVaultURL { return overrideVaultURL }
            let path = configuredVaultPath
            guard !path.isEmpty, AIMemoryVaultEngine.vaultExists(path) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        func requestGateway(method: String, path: String, queryItems: [URLQueryItem] = [], body: Data? = nil, timeout: TimeInterval = 15) -> GatewayCallResult {
            guard effectiveUseGateway else { return .unreachable }
            return callGateway(port: port, method: method, path: path, queryItems: queryItems, body: body, timeout: timeout)
        }

        switch command {
        case "help", "-h", "--help":
            let text = """
            prism-memory — PrismKit AI Memory & LLM Wiki CLI

            Usage:
              prism-memory status [--json]
              prism-memory reindex [--full] [--json]
              prism-memory context [--project name] [--max-chars N] [--json]
              prism-memory search [query] [--layer wiki|memory|learning|raw|templates|root] [--type T] [--tag T] [--reviewed true|false] [--limit N] [--hops N] [--multi-hop] [--mode notes|passages|hybrid] [--passages] [--rerank [auto|off]] [--json]
              prism-memory get <path_or_alias> [--max-chars N] [--json]
              prism-memory links <path_or_alias> [--json]
              prism-memory propose [--kind K] [--title T] [--content C] [--why W] [--project P] [--session ID] [--tags a,b] [--target PATH] [--json]
              prism-memory inbox [list|update|discard|apply|mark-applied] [id] [--status pending|applied|discarded|all] [--json]
              prism-memory runs [--limit N] [--json]
              prism-memory lint [--json]
              prism-memory prepare-daily [--since MS|--days N|--date YYYY-MM-DD] [--limit N] [--json]
              prism-memory prepare-weekly [--days N|--week YYYY-Www] [--json]
              prism-memory verify-vault [--json]
              prism-memory diff [--json]
              prism-memory commit-daily [--message MSG] [--cursor MS] [--push] [--mark-inbox-applied] [--json]
              prism-memory install-cli [--json]
              prism-memory install-skill [--source owner/repo] [--skill NAME] [--custom PATH] [--json]
            """
            if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "help": text]) {
                outputJSON(data)
            } else {
                writeStdout(text)
            }
            return 0

        case "install-cli":
            do {
                let url = try AIMemorySkillInstaller.installCLI()
                if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "path": url.path]) {
                    outputJSON(data)
                } else {
                    writeStdout("Installed CLI: \(url.path)")
                }
                return 0
            } catch {
                return outputError("Failed to install CLI: \(error.localizedDescription)")
            }

        case "install-skill":
            guard let vaultURL = requireVaultURL() else {
                return outputError("Vault directory not found: \(config.vaultPath)")
            }
            let opts = parseOptions(tail, valueFlags: ["--source", "--skill", "--custom"])
            do {
                let summary: AIWikiSkillSummary
                if let customPath = opts.values["--custom"], !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let preferred = opts.values["--skill"] ?? ""
                    summary = try AIMemorySkillInstaller.importCustomWikiSkill(
                        vaultURL: vaultURL,
                        localPath: customPath,
                        preferredName: preferred
                    )
                } else {
                    let source = opts.values["--source"] ?? config.wikiSkillSource
                    let skillName = opts.values["--skill"] ?? config.wikiSkillName
                    summary = try AIMemorySkillInstaller.syncWikiSkill(
                        vaultURL: vaultURL,
                        source: source,
                        skillName: skillName
                    )
                }
                if wantsJSON {
                    outputEncodable(summary)
                } else {
                    writeStdout("Synced Wiki Skill to Vault: \(summary.absolutePath)")
                }
                return 0
            } catch {
                return outputError("Failed to sync Wiki Skill: \(error.localizedDescription)")
            }

        case "status":
            let gw = requestGateway(method: "GET", path: "/v1/memory/status")
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let s = try? JSONDecoder().decode(AIMemoryStatusSummary.self, from: data) {
                    writeStdout("Vault: \(s.vaultPath) (exists: \(s.vaultExists), git: \(s.isGitRepo))")
                    writeStdout("Notes: \(s.totalNotes) | Pending inbox: \(s.pendingInboxCount) | Undistilled sessions: \(s.undistilledSessionCount)")
                    writeStdout("hot.md: \(s.hotLineCount)/\(s.hotMaxLines) lines | Lint: \(s.lintHealth) (\(s.lintIssueCount) issue(s))")
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                let exists = AIMemoryVaultEngine.vaultExists(config.vaultPath)
                var isGit = false
                var hotLines = 0
                var lintHealth = "ok"
                var lintCount = 0
                var dirtyCount = 0
                if exists {
                    let url = URL(fileURLWithPath: config.vaultPath, isDirectory: true)
                    _ = try? mem.reindexVault(vaultURL: url, forceFull: false)
                    isGit = AIMemoryVaultEngine.isGitRepository(vaultURL: url)
                    let lint = mem.runLint(vaultURL: url, hotMaxLines: config.hotMaxLines)
                    hotLines = lint.hotLineCount
                    lintHealth = lint.healthLevel
                    lintCount = lint.issues.count
                    if isGit {
                        dirtyCount = AIMemoryVaultEngine.verifyVault(vaultURL: url, hotMaxLines: config.hotMaxLines).changedFiles.count
                    }
                }
                let summary = AIMemoryStatusSummary(
                    ok: true,
                    enabled: config.enabled,
                    vaultPath: config.vaultPath,
                    vaultExists: exists,
                    isGitRepo: isGit,
                    totalNotes: mem.totalNoteCount(),
                    countsByLayer: mem.countsByLayer(),
                    pendingInboxCount: mem.pendingInboxCount(),
                    undistilledSessionCount: mem.countUndistilledSessions(sessionStore: openSessionStore()),
                    lastDailyCursorMs: mem.lastDailyCursorMs(),
                    lastIndexedAtMs: mem.lastIndexedAtMs(),
                    lintHealth: lintHealth,
                    lintIssueCount: lintCount,
                    hotLineCount: hotLines,
                    hotMaxLines: config.hotMaxLines,
                    gitDirtyCount: dirtyCount
                )
                if wantsJSON {
                    outputEncodable(summary)
                } else {
                    writeStdout("Vault: \(summary.vaultPath) (exists: \(summary.vaultExists), git: \(summary.isGitRepo))")
                    writeStdout("Notes: \(summary.totalNotes) | Pending inbox: \(summary.pendingInboxCount) | Undistilled sessions: \(summary.undistilledSessionCount)")
                    writeStdout("hot.md: \(summary.hotLineCount)/\(summary.hotMaxLines) lines | Lint: \(summary.lintHealth) (\(summary.lintIssueCount) issue(s))")
                }
                return 0
            }

        case "reindex":
            let full = tail.contains("--full")
            let q: [URLQueryItem] = full ? [URLQueryItem(name: "full", value: "1")] : []
            let gw = requestGateway(method: "POST", path: "/v1/memory/reindex", queryItems: q, timeout: 60)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON { outputJSON(data) } else { writeStdout("Vault reindexed.") }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                do {
                    let res = try mem.reindexVault(vaultURL: vaultURL, forceFull: full)
                    let payload: [String: Any] = ["ok": true, "indexed": res.indexed, "removed": res.removed, "total": res.total]
                    if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: payload) {
                        outputJSON(data)
                    } else {
                        writeStdout("Reindexed \(res.indexed) updated, \(res.removed) removed, \(res.total) total notes.")
                    }
                    return 0
                } catch {
                    return outputError("Reindex failed: \(error.localizedDescription)")
                }
            }

        case "context":
            let opts = parseOptions(tail, valueFlags: ["--project", "--max-chars"])
            var q: [URLQueryItem] = []
            if let p = opts.values["--project"] { q.append(URLQueryItem(name: "project", value: p)) }
            if let m = opts.values["--max-chars"] { q.append(URLQueryItem(name: "max_chars", value: m)) }
            let maxChars = Int(opts.values["--max-chars"] ?? "8000") ?? 8000

            let gw = requestGateway(method: "GET", path: "/v1/memory/context", queryItems: q)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let resp = try? JSONDecoder().decode(AIMemoryContextResponse.self, from: data) {
                    writeStdout(resp.markdown)
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                let resp = mem.buildContext(vaultURL: vaultURL, config: config, project: opts.values["--project"], maxChars: maxChars)
                if wantsJSON { outputEncodable(resp) } else { writeStdout(resp.markdown) }
                return 0
            }

        case "search":
            var multiHopFlag = false
            var passagesFlag = false
            var rerankFlagValue: String? = nil
            var filteredTail: [String] = []
            var scanIdx = 0
            while scanIdx < tail.count {
                let arg = tail[scanIdx]
                if arg == "--" {
                    filteredTail.append(contentsOf: tail[scanIdx...])
                    break
                }
                if arg == "--multi-hop" {
                    multiHopFlag = true
                    scanIdx += 1
                    continue
                }
                if arg == "--passages" {
                    passagesFlag = true
                    scanIdx += 1
                    continue
                }
                if arg == "--rerank" {
                    if scanIdx + 1 < tail.count {
                        let next = tail[scanIdx + 1].lowercased()
                        if ["auto", "off", "true", "false", "1", "0", "yes", "no"].contains(next) {
                            rerankFlagValue = next
                            scanIdx += 2
                            continue
                        }
                    }
                    rerankFlagValue = "auto"
                    scanIdx += 1
                    continue
                }
                if arg.hasPrefix("--rerank=") {
                    rerankFlagValue = String(arg.dropFirst("--rerank=".count))
                    scanIdx += 1
                    continue
                }
                filteredTail.append(arg)
                scanIdx += 1
            }

            let opts = parseOptions(filteredTail, valueFlags: ["--layer", "--type", "--tag", "--reviewed", "--limit", "--hops", "--mode", "--rerank"])
            let queryText = opts.positionals.joined(separator: " ")
            let limit = Int(opts.values["--limit"] ?? "20") ?? 20
            let explicitHops: Int? = {
                if multiHopFlag { return 2 }
                if let raw = opts.values["--hops"], let parsed = Int(raw) {
                    return max(1, min(parsed, 2))
                }
                return nil
            }()
            let effectiveLocalHops = explicitHops ?? config.defaultSearchHops
            let mode = opts.values["--mode"].map(AIMemoryStore.normalizeSearchMode) ?? (passagesFlag ? "passages" : "notes")
            let rerank = AIMemoryStore.normalizeRerankMode(opts.values["--rerank"] ?? rerankFlagValue)
            let reviewed: Bool? = opts.values["--reviewed"].flatMap { v in
                switch v.lowercased() {
                case "true", "1", "yes": return true
                case "false", "0", "no": return false
                default: return nil
                }
            }
            var q: [URLQueryItem] = [
                URLQueryItem(name: "q", value: queryText),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "mode", value: mode),
                URLQueryItem(name: "rerank", value: rerank)
            ]
            if let explicitHops {
                q.append(URLQueryItem(name: "hops", value: String(explicitHops)))
            }
            if let l = opts.values["--layer"] { q.append(URLQueryItem(name: "layer", value: l)) }
            if let t = opts.values["--type"] { q.append(URLQueryItem(name: "type", value: t)) }
            if let tg = opts.values["--tag"] { q.append(URLQueryItem(name: "tag", value: tg)) }
            if let rv = opts.values["--reviewed"] { q.append(URLQueryItem(name: "reviewed", value: rv)) }

            func printSearchText(_ resp: AIMemorySearchResponse) {
                var header = "Found \(resp.totalMatched) note(s)"
                if let h = resp.hops, h >= 2 { header += " (hops=\(h), mode=\(resp.mode ?? mode))" }
                writeStdout(header + ":")
                if let terms = resp.activatedTerms, !terms.isEmpty {
                    writeStdout("Activated terms: \(terms.joined(separator: ", "))")
                }
                if (passagesFlag || mode == "passages"), let passages = resp.passages {
                    for p in passages {
                        let loc = p.headingPath.isEmpty ? "L\(p.startLine)-L\(p.endLine)" : "\(p.headingPath) · L\(p.startLine)-L\(p.endLine)"
                        let via = (p.viaTerms?.isEmpty == false) ? " via \(p.viaTerms!.joined(separator: ","))" : ""
                        writeStdout("- [hop=\(p.hop)\(via)] \(p.path) [\(loc)] score=\(String(format: "%.3f", p.score)) — \(p.snippet)")
                    }
                    return
                }
                for n in resp.items {
                    let hopBadge = (n.matchedChunks?.first?.hop == 2)
                        ? " [hop=2\((n.matchedChunks?.first?.viaTerms?.isEmpty == false) ? " via \(n.matchedChunks!.first!.viaTerms!.joined(separator: ","))" : "")]"
                        : ""
                    writeStdout("- [\(n.layer)]\(hopBadge) \(n.path) — \(n.title) (\(n.incomingLinkCount) in / \(n.outgoingLinkCount) out)")
                }
            }

            let gw = requestGateway(method: "GET", path: "/v1/memory/search", queryItems: q)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let resp = try? JSONDecoder().decode(AIMemorySearchResponse.self, from: data) {
                    printSearchText(resp)
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                if let vaultURL = requireVaultURL() { _ = try? mem.reindexVault(vaultURL: vaultURL, forceFull: false) }
                let resp = mem.searchNotes(
                    query: queryText,
                    layer: opts.values["--layer"],
                    noteType: opts.values["--type"],
                    tag: opts.values["--tag"],
                    reviewed: reviewed,
                    limit: limit,
                    hops: effectiveLocalHops,
                    mode: mode,
                    rerank: rerank,
                    rerankSettings: AIMemoryRerankSettings.fromConfig(config)
                )
                if wantsJSON {
                    outputEncodable(resp)
                } else {
                    printSearchText(resp)
                }
                return 0
            }

        case "get":
            let opts = parseOptions(tail, valueFlags: ["--max-chars"])
            guard let ref = opts.positionals.first, !ref.isEmpty else {
                return outputError("Usage: prism-memory get <path_or_alias> [--max-chars N] [--json]")
            }
            let maxChars = Int(opts.values["--max-chars"] ?? "20000") ?? 20_000
            let gw = requestGateway(method: "GET", path: "/v1/memory/get", queryItems: [
                URLQueryItem(name: "ref", value: ref),
                URLQueryItem(name: "max_chars", value: String(maxChars)),
            ])
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let note = try? JSONDecoder().decode(AIMemoryNoteRecord.self, from: data) {
                    writeStdout("# \(note.title) (`\(note.path)`)\n\n\(note.body ?? "")")
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                if let vaultURL = requireVaultURL() { _ = try? mem.reindexVault(vaultURL: vaultURL, forceFull: false) }
                guard let note = mem.getNote(ref: ref, maxChars: maxChars) else {
                    return outputError("Note not found: \(ref)")
                }
                if wantsJSON {
                    outputEncodable(note)
                } else {
                    writeStdout("# \(note.title) (`\(note.path)`)\n\n\(note.body ?? "")")
                }
                return 0
            }

        case "links":
            guard let ref = tail.first, !ref.isEmpty else {
                return outputError("Usage: prism-memory links <path_or_alias> [--json]")
            }
            let gw = requestGateway(method: "GET", path: "/v1/memory/links", queryItems: [URLQueryItem(name: "ref", value: ref)])
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let l = try? JSONDecoder().decode(AIMemoryLinksResponse.self, from: data) {
                    writeStdout("Links for \(l.path) — \(l.title)")
                    writeStdout("Outgoing (\(l.outgoing.count)), Incoming (\(l.incoming.count)), Broken (\(l.broken.count))")
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                if let vaultURL = requireVaultURL() { _ = try? mem.reindexVault(vaultURL: vaultURL, forceFull: false) }
                guard let links = mem.getLinks(ref: ref) else {
                    return outputError("Note not found: \(ref)")
                }
                if wantsJSON {
                    outputEncodable(links)
                } else {
                    writeStdout("Links for \(links.path) — \(links.title)")
                    writeStdout("Outgoing (\(links.outgoing.count)), Incoming (\(links.incoming.count)), Broken (\(links.broken.count))")
                }
                return 0
            }

        case "propose":
            let opts = parseOptions(tail, valueFlags: ["--kind", "--title", "--content", "--why", "--project", "--session", "--tags", "--target"])
            let kind = opts.values["--kind"] ?? "fact"
            let title = opts.values["--title"] ?? (opts.positionals.first ?? "")
            let content = opts.values["--content"] ?? (opts.positionals.count > 1 ? opts.positionals[1] : "")
            let why = opts.values["--why"] ?? ""
            let project = opts.values["--project"] ?? ""
            let session = opts.values["--session"] ?? ""
            let targetPath = opts.values["--target"] ?? ""
            let tags = (opts.values["--tags"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !title.isEmpty && !content.isEmpty else {
                return outputError("Usage: prism-memory propose --kind fact --title <title> --content <content> [--why W] [--project P] [--session ID] [--tags a,b] [--target PATH] [--json]")
            }
            let bodyObj: [String: Any] = [
                "kind": kind,
                "title": title,
                "content": content,
                "why": why,
                "project": project,
                "session_global_id": session,
                "tags": tags,
                "target_path": targetPath,
            ]
            let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj)
            let gw = requestGateway(method: "POST", path: "/v1/memory/propose", body: bodyData)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON { outputJSON(data) } else { writeStdout("Staged proposal: \(title)") }
                return 0
            case .unreachable:
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                do {
                    let item = try mem.propose(kind: kind, title: title, content: content, why: why, project: project, sessionGlobalID: session, tags: tags, targetPath: targetPath)
                    if wantsJSON { outputEncodable(item) } else { writeStdout("Staged proposal [\(item.id)]: \(item.title)") }
                    return 0
                } catch {
                    return outputError("Failed to stage proposal: \(error.localizedDescription)")
                }
            }

        case "inbox":
            let sub = tail.first?.lowercased() ?? "list"
            let rest = tail.isEmpty ? [] : Array(tail.dropFirst())
            switch sub {
            case "list", "ls":
                let opts = parseOptions(rest, valueFlags: ["--status", "--limit"])
                let statusFilter = opts.values["--status"] ?? "pending"
                let limit = Int(opts.values["--limit"] ?? "100") ?? 100
                let gw = requestGateway(method: "GET", path: "/v1/memory/inbox", queryItems: [
                    URLQueryItem(name: "status", value: statusFilter),
                    URLQueryItem(name: "limit", value: String(limit)),
                ])
                switch gw {
                case .response(let status, let data):
                    guard status == 200 else { return handleGatewayError(status: status, data: data) }
                    outputJSON(data)
                    return 0
                case .unreachable:
                    guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                    let items = mem.listInbox(status: statusFilter, limit: limit)
                    if wantsJSON {
                        let payload = InboxListPayload(ok: true, items: items)
                        outputEncodable(payload)
                    } else {
                        writeStdout("Inbox (\(statusFilter)): \(items.count) item(s)")
                        for i in items { writeStdout("- [\(i.kind)] \(i.title) (\(i.id))") }
                    }
                    return 0
                }

            case "update":
                let opts = parseOptions(rest, valueFlags: ["--kind", "--title", "--content", "--why", "--project", "--target"])
                guard let id = opts.positionals.first, !id.isEmpty else {
                    return outputError("Usage: prism-memory inbox update <id> [--kind K] [--title T] [--content C] [--why W] [--project P] [--target PATH] [--json]")
                }
                var payload: [String: Any] = ["id": id]
                if let v = opts.values["--kind"] { payload["kind"] = v }
                if let v = opts.values["--title"] { payload["title"] = v }
                if let v = opts.values["--content"] { payload["content"] = v }
                if let v = opts.values["--why"] { payload["why"] = v }
                if let v = opts.values["--project"] { payload["project"] = v }
                if let v = opts.values["--target"] { payload["target_path"] = v }
                let bodyData = try? JSONSerialization.data(withJSONObject: payload)
                let gw = requestGateway(method: "POST", path: "/v1/memory/inbox/update", body: bodyData)
                switch gw {
                case .response(let status, let data):
                    guard status == 200 else { return handleGatewayError(status: status, data: data) }
                    if wantsJSON { outputJSON(data) } else { writeStdout("Updated inbox item: \(id)") }
                    return 0
                case .unreachable:
                    guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                    guard let updated = mem.updateInboxItem(
                        id: id,
                        kind: opts.values["--kind"],
                        title: opts.values["--title"],
                        content: opts.values["--content"],
                        why: opts.values["--why"],
                        project: opts.values["--project"],
                        targetPath: opts.values["--target"]
                    ) else {
                        return outputError("Inbox item not found: \(id)")
                    }
                    if wantsJSON { outputEncodable(updated) } else { writeStdout("Updated inbox item [\(updated.id)]: \(updated.title)") }
                    return 0
                }

            case "discard", "apply":
                guard let id = rest.first, !id.isEmpty else {
                    return outputError("Usage: prism-memory inbox \(sub) <id> [--json]")
                }
                let targetStatus: AIMemoryInboxStatus = (sub == "apply") ? .applied : .discarded
                let bodyData = try? JSONSerialization.data(withJSONObject: ["id": id, "status": targetStatus.rawValue])
                let gw = requestGateway(method: "POST", path: "/v1/memory/inbox/status", body: bodyData)
                switch gw {
                case .response(let status, let data):
                    guard status == 200 else { return handleGatewayError(status: status, data: data) }
                    if wantsJSON { outputJSON(data) } else { writeStdout("Updated \(id) -> \(targetStatus.rawValue)") }
                    return 0
                case .unreachable:
                    guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                    guard mem.updateInboxStatus(id: id, status: targetStatus) else {
                        return outputError("Inbox item not found: \(id)")
                    }
                    if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "id": id, "status": targetStatus.rawValue]) {
                        outputJSON(data)
                    } else {
                        writeStdout("Updated \(id) -> \(targetStatus.rawValue)")
                    }
                    return 0
                }

            case "mark-applied":
                let gw = requestGateway(method: "POST", path: "/v1/memory/inbox/mark-applied")
                switch gw {
                case .response(let status, let data):
                    guard status == 200 else { return handleGatewayError(status: status, data: data) }
                    outputJSON(data)
                    return 0
                case .unreachable:
                    guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                    let count = mem.markPendingInboxApplied()
                    if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "count": count]) {
                        outputJSON(data)
                    } else {
                        writeStdout("Marked \(count) pending item(s) as applied.")
                    }
                    return 0
                }

            default:
                return outputError("Unknown inbox subcommand: \(sub)")
            }

        case "runs":
            let opts = parseOptions(tail, valueFlags: ["--limit"])
            let limit = Int(opts.values["--limit"] ?? "20") ?? 20
            let gw = requestGateway(method: "GET", path: "/v1/memory/runs", queryItems: [
                URLQueryItem(name: "limit", value: String(limit)),
            ])
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let payload = try? JSONDecoder().decode(RunsListPayload.self, from: data) {
                    writeStdout("Runs: \(payload.runs.count)")
                    for r in payload.runs {
                        let flag = r.succeeded ? "OK" : "FAIL"
                        writeStdout("- [\(flag)] \(r.id) (\(r.kind), \(r.runner), \(r.durationSec)s, files: \(r.changedFileCount), commit: \(r.commitHash.isEmpty ? "-" : r.commitHash))")
                    }
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                let runs = AIMemoryAgentRunner.loadRecentRuns(limit: limit)
                if wantsJSON {
                    outputEncodable(RunsListPayload(ok: true, runs: runs))
                } else {
                    writeStdout("Runs: \(runs.count)")
                    for r in runs {
                        let flag = r.succeeded ? "OK" : "FAIL"
                        writeStdout("- [\(flag)] \(r.id) (\(r.kind), \(r.runner), \(r.durationSec)s, files: \(r.changedFileCount), commit: \(r.commitHash.isEmpty ? "-" : r.commitHash))")
                    }
                }
                return 0
            }

        case "lint":
            let gw = requestGateway(method: "GET", path: "/v1/memory/lint", timeout: 30)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let r = try? JSONDecoder().decode(AIMemoryLintReport.self, from: data) {
                    writeStdout("Lint health: \(r.healthLevel) | Notes: \(r.noteCount) | hot.md: \(r.hotLineCount)/\(r.hotMaxLines)")
                    writeStdout("Raw: \(r.unprocessedRaw.count) | Broken links: \(r.brokenLinks.count) | Orphans: \(r.orphanNotes.count) | Unindexed: \(r.unindexedWiki.count) | Missing FM: \(r.missingFrontmatter.count)")
                    for issue in r.issues { writeStdout("- [\(issue.severity)] \(issue.path): \(issue.message)") }
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                _ = try? mem.reindexVault(vaultURL: vaultURL, forceFull: false)
                let report = mem.runLint(vaultURL: vaultURL, hotMaxLines: config.hotMaxLines)
                if wantsJSON {
                    outputEncodable(report)
                } else {
                    writeStdout("Lint health: \(report.healthLevel) | Notes: \(report.noteCount) | hot.md: \(report.hotLineCount)/\(report.hotMaxLines)")
                    writeStdout("Raw: \(report.unprocessedRaw.count) | Broken links: \(report.brokenLinks.count) | Orphans: \(report.orphanNotes.count) | Unindexed: \(report.unindexedWiki.count) | Missing FM: \(report.missingFrontmatter.count)")
                    for issue in report.issues { writeStdout("- [\(issue.severity)] \(issue.path): \(issue.message)") }
                }
                return 0
            }

        case "prepare-daily":
            let opts = parseOptions(tail, valueFlags: ["--since", "--days", "--date", "--limit"])
            var q: [URLQueryItem] = []
            if let s = opts.values["--since"] { q.append(URLQueryItem(name: "since", value: s)) }
            if let d = opts.values["--days"] { q.append(URLQueryItem(name: "days", value: d)) }
            if let date = opts.values["--date"] { q.append(URLQueryItem(name: "date", value: date)) }
            if let l = opts.values["--limit"] { q.append(URLQueryItem(name: "limit", value: l)) }

            let gw = requestGateway(method: "GET", path: "/v1/memory/prepare-daily", queryItems: q, timeout: 30)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let b = try? JSONDecoder().decode(AIMemoryDailyBundle.self, from: data) {
                    writeStdout(b.markdownBrief)
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                _ = try? mem.reindexVault(vaultURL: vaultURL, forceFull: false)
                let bundle = mem.buildDailyBundle(
                    vaultURL: vaultURL,
                    config: config,
                    sessionStore: openSessionStore(),
                    sinceCursorMs: opts.values["--since"].flatMap(Int64.init),
                    days: opts.values["--days"].flatMap(Int.init),
                    targetDate: opts.values["--date"],
                    maxSessions: Int(opts.values["--limit"] ?? "50") ?? 50
                )
                if wantsJSON { outputEncodable(bundle) } else { writeStdout(bundle.markdownBrief) }
                return 0
            }

        case "prepare-weekly":
            let opts = parseOptions(tail, valueFlags: ["--days", "--week"])
            let days = Int(opts.values["--days"] ?? "7") ?? 7
            var q = [URLQueryItem(name: "days", value: String(days))]
            if let week = opts.values["--week"] { q.append(URLQueryItem(name: "week", value: week)) }
            let gw = requestGateway(method: "GET", path: "/v1/memory/prepare-weekly", queryItems: q, timeout: 30)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let b = try? JSONDecoder().decode(AIMemoryWeeklyBundle.self, from: data) {
                    writeStdout(b.markdownBrief)
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                _ = try? mem.reindexVault(vaultURL: vaultURL, forceFull: false)
                let bundle = mem.buildWeeklyBundle(
                    vaultURL: vaultURL,
                    config: config,
                    days: days,
                    targetWeek: opts.values["--week"],
                    sessionStore: openSessionStore()
                )
                if wantsJSON { outputEncodable(bundle) } else { writeStdout(bundle.markdownBrief) }
                return 0
            }

        case "verify-vault":
            let gw = requestGateway(method: "GET", path: "/v1/memory/verify", timeout: 20)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let r = try? JSONDecoder().decode(AIMemoryVerifyReport.self, from: data) {
                    writeStdout(r.passed ? "PASS: All vault guardrails satisfied." : "FAIL: \(r.violations.count) violation(s) found.")
                    for v in r.violations { writeStdout("- [\(v.rule)] \(v.path): \(v.message)") }
                    return r.passed ? 0 : 1
                }
                if let r = try? JSONDecoder().decode(AIMemoryVerifyReport.self, from: data), !r.passed { return 1 }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                let report = AIMemoryVaultEngine.verifyVault(vaultURL: vaultURL, hotMaxLines: config.hotMaxLines)
                if wantsJSON {
                    outputEncodable(report)
                } else {
                    writeStdout(report.passed ? "PASS: All vault guardrails satisfied." : "FAIL: \(report.violations.count) violation(s) found.")
                    for v in report.violations { writeStdout("- [\(v.rule)] \(v.path): \(v.message)") }
                }
                return report.passed ? 0 : 1
            }

        case "diff":
            let gw = requestGateway(method: "GET", path: "/v1/memory/diff", timeout: 20)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let r = try? JSONDecoder().decode(AIMemoryDiffReport.self, from: data) {
                    writeStdout(r.unifiedDiff.isEmpty ? "(no diff)" : r.unifiedDiff)
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                let report = AIMemoryVaultEngine.buildDiffReport(vaultURL: vaultURL, hotMaxLines: config.hotMaxLines)
                if wantsJSON { outputEncodable(report) } else { writeStdout(report.unifiedDiff.isEmpty ? "(no diff)" : report.unifiedDiff) }
                return 0
            }

        case "commit-daily":
            let opts = parseOptions(tail, valueFlags: ["--message", "--cursor"])
            let push = tail.contains("--push")
            let markApplied = tail.contains("--mark-inbox-applied")
            let msg = opts.values["--message"] ?? ""
            let cursor = opts.values["--cursor"].flatMap(Int64.init)
            var payload: [String: Any] = [
                "message": msg,
                "push": push,
                "mark_inbox_applied": markApplied,
            ]
            if let cursor { payload["cursor_ms"] = cursor }
            let bodyData = try? JSONSerialization.data(withJSONObject: payload)
            let gw = requestGateway(method: "POST", path: "/v1/memory/commit-daily", body: bodyData, timeout: 60)
            switch gw {
            case .response(let status, let data):
                guard status == 200 else { return handleGatewayError(status: status, data: data) }
                if wantsJSON { outputJSON(data) } else { writeStdout("Committed daily distillation.") }
                return 0
            case .unreachable:
                guard let vaultURL = requireVaultURL() else { return outputError("Vault directory not found: \(config.vaultPath)") }
                guard let mem = openMemoryStore() else { return outputError("Failed to open memory database.") }
                switch AIMemoryVaultEngine.commitChanges(vaultURL: vaultURL, message: msg, hotMaxLines: config.hotMaxLines, push: push) {
                case .success(let summary):
                    if let cursor {
                        mem.setLastDailyCursorMs(cursor)
                    } else {
                        mem.setLastDailyCursorMs(Int64(Date().timeIntervalSince1970 * 1000))
                    }
                    let appliedCount = markApplied ? mem.markPendingInboxApplied() : 0
                    if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: [
                        "ok": true,
                        "summary": summary,
                        "applied_inbox": appliedCount,
                    ]) {
                        outputJSON(data)
                    } else {
                        writeStdout(summary)
                        if appliedCount > 0 { writeStdout("Marked \(appliedCount) inbox item(s) applied.") }
                    }
                    return 0
                case .failure(let err):
                    return outputError(err.localizedDescription)
                }
            }

        default:
            return outputError("Unknown command: \(command). Run `prism-memory help`.")
        }
    }

    private struct InboxListPayload: Codable {
        var ok: Bool
        var items: [AIMemoryInboxItem]
    }

    private struct RunsListPayload: Codable {
        var ok: Bool
        var runs: [AIMemoryRunRecord]
    }

    private struct ParsedOptions {
        var values: [String: String] = [:]
        var positionals: [String] = []
    }

    private static func parseOptions(_ args: [String], valueFlags: Set<String>) -> ParsedOptions {
        var out = ParsedOptions()
        var i = 0
        var literalOnly = false
        while i < args.count {
            let a = args[i]
            if a == "--" && !literalOnly {
                literalOnly = true
                i += 1
                continue
            }
            if !literalOnly && valueFlags.contains(a) && i + 1 < args.count {
                out.values[a] = args[i + 1]
                i += 2
                continue
            }
            if !literalOnly, let eqIdx = a.firstIndex(of: "=") {
                let flag = String(a[..<eqIdx])
                if valueFlags.contains(flag) {
                    out.values[flag] = String(a[a.index(after: eqIdx)...])
                    i += 1
                    continue
                }
            }
            out.positionals.append(a)
            i += 1
        }
        return out
    }

    private static func callGateway(
        port: Int,
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data?,
        timeout: TimeInterval
    ) -> GatewayCallResult {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = port
        comps.path = path
        if !queryItems.isEmpty { comps.queryItems = queryItems }
        guard let url = comps.url else { return .unreachable }

        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let sem = DispatchSemaphore(value: 0)
        let box = Locked<GatewayCallResult>(.unreachable)
        let task = URLSession.shared.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            if error != nil {
                box.set(.unreachable)
                return
            }
            if let http = response as? HTTPURLResponse {
                box.set(.response(status: http.statusCode, data: data ?? Data()))
            } else {
                box.set(.unreachable)
            }
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1.0) == .timedOut {
            task.cancel()
            return .unreachable
        }
        return box.get()
    }
}
