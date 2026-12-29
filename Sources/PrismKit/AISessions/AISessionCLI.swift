// SPDX-License-Identifier: MIT

import Foundation

enum AISessionCLI {
    static let cliFlag = "--sessions-cli"

    private enum GatewayCallResult {
        case response(status: Int, data: Data)
        case unreachable
    }

    static func isInvocation(_ arguments: [String]) -> Bool {
        if arguments.contains(cliFlag) { return true }
        if let first = arguments.first, URL(fileURLWithPath: first).lastPathComponent == "prism-sessions" {
            return true
        }
        return false
    }

    static func run(_ arguments: [String] = CommandLine.arguments) -> Never {
        let filtered = normalizeArguments(arguments)
        let exitCode = execute(args: filtered, writeStdout: { print($0) }, writeStderr: { fputs($0 + "\n", stderr) })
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
        config: AISessionConfig = AISessionConfigStore.load(),
        store: AISessionStore? = nil,
        localNodeID: String = AISessionAdapters.resolveLocalNodeID(),
        writeStdout: (String) -> Void,
        writeStderr: (String) -> Void
    ) -> Int32 {
        let wantsJSON = args.contains("--json")
        let cleanArgs = args.filter { $0 != "--json" }
        let command = cleanArgs.first?.lowercased() ?? "help"
        let tail = Array(cleanArgs.dropFirst())

        func outputJSON(_ data: Data) {
            if let str = String(data: data, encoding: .utf8) {
                writeStdout(str)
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

        switch command {
        case "help", "-h", "--help":
            let text = """
            prism-sessions — PrismKit AI Sessions Hub CLI

            Usage:
              prism-sessions status [--json]
              prism-sessions sync [--full] [--json]
              prism-sessions digest [query] [--tool csv] [--node id|local] [--project name] [--days N|--since today|7d|30d] [--limit N] [--no-flush] [--json]
              prism-sessions search [query] [--tool csv] [--node id|local] [--project name] [--days N|--since today|7d|30d] [--limit N] [--no-flush] [--json]
              prism-sessions outline <global_id> [--json]
              prism-sessions excerpt <global_id> [--from N] [--to N] [--max-chars N] [--json]
              prism-sessions handoff <global_id> [--last-turns N|--last N] [--json]
              prism-sessions install-cli [--json]
              prism-sessions install-skill [--json]
            """
            if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "help": text]) {
                outputJSON(data)
            } else {
                writeStdout(text)
            }
            return 0

        case "install-cli":
            do {
                let url = try AISessionSkillInstaller.installCLI()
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
            do {
                let urls = try AISessionSkillInstaller.installSkill()
                if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "paths": urls.map(\.path)]) {
                    outputJSON(data)
                } else {
                    writeStdout("Installed Skill:\n" + urls.map(\.path).joined(separator: "\n"))
                }
                return 0
            } catch {
                return outputError("Failed to install skill: \(error.localizedDescription)")
            }

        case "status":
            switch requestGateway(port: config.gatewayPort, method: "GET", target: "/v1/sessions/status", timeout: 5.0) {
            case .response(let status, let data):
                if !(200..<300).contains(status) { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    writeStdout(formatStatusText(obj))
                } else {
                    outputJSON(data)
                }
                return 0
            case .unreachable:
                break
            }
            guard let resolvedStore = store ?? (try? AISessionStore()) else {
                return outputError("Unable to open session store.")
            }
            let counts = resolvedStore.countsByTool()
            let total = resolvedStore.totalSessionCount()
            let payload: [String: Any] = [
                "ok": true,
                "gatewayRunning": false,
                "gatewayPort": config.gatewayPort,
                "localNodeID": localNodeID,
                "totalSessionCount": total,
                "countsByTool": counts,
                "mode": "direct_fallback",
            ]
            if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: payload) {
                outputJSON(data)
            } else {
                writeStdout(formatStatusText(payload))
            }
            return 0

        case "sync":
            let opts = parseOptions(tail)
            let fullScan = opts.flags.contains("full")
            let syncTarget = fullScan ? "/v1/sessions/sync?full=1" : "/v1/sessions/sync"
            switch requestGateway(port: config.gatewayPort, method: "POST", target: syncTarget, timeout: 20.0) {
            case .response(let status, let data):
                if !(200..<300).contains(status) { return handleGatewayError(status: status, data: data) }
                if wantsJSON {
                    outputJSON(data)
                } else {
                    writeStdout(fullScan ? "Full sync completed via gateway." : "Sync completed via gateway.")
                }
                return 0
            case .unreachable:
                break
            }
            guard let resolvedStore = store ?? (try? AISessionStore()) else {
                return outputError("Unable to open session store.")
            }
            let adapters = AISessionAdapters(nodeID: localNodeID)
            if fullScan {
                resolvedStore.clearScanCursors()
            }
            let existingCursors = fullScan ? [:] : resolvedStore.allScanCursors()
            let result = adapters.scan(config: config, existingCursors: existingCursors, forceFullRescan: fullScan)
            do {
                try resolvedStore.upsertSessions(result.sessions)
                if fullScan {
                    try resolvedStore.pruneSessions(nodeID: localNodeID, keepingGlobalIDs: Set(result.sessions.map(\.globalID)))
                    resolvedStore.setMeta("parser_version", value: AISessionAdapters.parserVersion)
                }
                resolvedStore.saveScanCursors(result.updatedCursors)
                if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "scanned": result.sessions.count, "full": fullScan, "mode": "direct_fallback"]) {
                    outputJSON(data)
                } else {
                    writeStdout("Synced \(result.sessions.count) sessions (direct fallback).")
                }
                return 0
            } catch {
                return outputError("Sync failed: \(error.localizedDescription)")
            }

        case "digest", "search":
            let opts = parseOptions(tail)
            let query = opts.positionals.joined(separator: " ")
            let tool = (opts.values["tool"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ",")
            let rawNode = opts.values["node"] ?? ""
            let node = rawNode == "local" ? localNodeID : rawNode
            let project = opts.values["project"] ?? ""
            let days: Int
            if let explicitDays = opts.values["days"], let parsedDays = Int(explicitDays) {
                days = parsedDays
            } else if let sinceVal = opts.values["since"] {
                days = parseSinceDays(sinceVal)
            } else {
                days = 0
            }
            let limit = Int(opts.values["limit"] ?? "20") ?? 20
            let noFlush = opts.flags.contains("no-flush")

            var comps = URLComponents()
            comps.path = "/v1/sessions/\(command)"
            var items: [URLQueryItem] = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "days", value: String(days)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
            if !tool.isEmpty { items.append(URLQueryItem(name: "tool", value: tool)) }
            if !node.isEmpty { items.append(URLQueryItem(name: "node", value: node)) }
            if !project.isEmpty { items.append(URLQueryItem(name: "project", value: project)) }
            if noFlush { items.append(URLQueryItem(name: "no_flush", value: "1")) }
            comps.queryItems = items

            if let target = comps.string {
                switch requestGateway(port: config.gatewayPort, method: "GET", target: target, timeout: 10.0) {
                case .response(let status, let data):
                    if !(200..<300).contains(status) { return handleGatewayError(status: status, data: data) }
                    if wantsJSON {
                        outputJSON(data)
                    } else if let resp = try? JSONDecoder().decode(AISessionDigestResponse.self, from: data) {
                        writeStdout(formatDigestText(resp))
                    } else {
                        outputJSON(data)
                    }
                    return 0
                case .unreachable:
                    break
                }
            }
            guard let resolvedStore = store ?? (try? AISessionStore()) else {
                return outputError("Unable to open session store.")
            }
            var flushed = false
            if !noFlush {
                let adapters = AISessionAdapters(nodeID: localNodeID)
                let scan = adapters.scan(config: config, existingCursors: resolvedStore.allScanCursors())
                if !scan.sessions.isEmpty {
                    try? resolvedStore.upsertSessions(scan.sessions)
                }
                if !scan.updatedCursors.isEmpty {
                    resolvedStore.saveScanCursors(scan.updatedCursors)
                }
                flushed = true
            }
            let filter = AISessionQueryFilter(
                query: query,
                nodeID: node.isEmpty ? nil : node,
                tools: tool.split(separator: ",").map(String.init),
                project: project.isEmpty ? nil : project,
                days: days,
                limit: limit
            )
            let digest = resolvedStore.buildDigest(filter: filter, flushedNodes: flushed)
            if wantsJSON, let data = try? JSONEncoder().encode(digest) {
                outputJSON(data)
            } else {
                writeStdout(formatDigestText(digest))
            }
            return 0

        case "outline":
            let opts = parseOptions(tail)
            guard let id = opts.positionals.first, !id.isEmpty else {
                return outputError("Usage: prism-sessions outline <global_id> [--json]", code: 2)
            }
            var comps = URLComponents()
            comps.path = "/v1/sessions/outline"
            comps.queryItems = [URLQueryItem(name: "id", value: id)]
            if let target = comps.string {
                switch requestGateway(port: config.gatewayPort, method: "GET", target: target, timeout: 10.0) {
                case .response(let status, let data):
                    if !(200..<300).contains(status) { return handleGatewayError(status: status, data: data) }
                    if wantsJSON {
                        outputJSON(data)
                    } else if let outline = try? JSONDecoder().decode(AISessionOutlineResponse.self, from: data) {
                        writeStdout(formatOutlineText(outline))
                    } else {
                        outputJSON(data)
                    }
                    return 0
                case .unreachable:
                    break
                }
            }
            guard let resolvedStore = store ?? (try? AISessionStore()),
                  let outline = resolvedStore.buildOutline(globalID: id) else {
                return outputError("Session not found: \(id)")
            }
            if wantsJSON, let data = try? JSONEncoder().encode(outline) {
                outputJSON(data)
            } else {
                writeStdout(formatOutlineText(outline))
            }
            return 0

        case "excerpt":
            let opts = parseOptions(tail)
            guard let id = opts.positionals.first, !id.isEmpty else {
                return outputError("Usage: prism-sessions excerpt <global_id> [--from N] [--to N] [--max-chars N] [--json]", code: 2)
            }
            let fromTurn = Int(opts.values["from"] ?? "1") ?? 1
            let toTurn = Int(opts.values["to"] ?? String(fromTurn + 3)) ?? (fromTurn + 3)
            let maxChars = Int(opts.values["max-chars"] ?? opts.values["max_chars"] ?? "6000") ?? 6000
            var comps = URLComponents()
            comps.path = "/v1/sessions/excerpt"
            comps.queryItems = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "from", value: String(fromTurn)),
                URLQueryItem(name: "to", value: String(toTurn)),
                URLQueryItem(name: "max_chars", value: String(maxChars)),
            ]
            if let target = comps.string {
                switch requestGateway(port: config.gatewayPort, method: "GET", target: target, timeout: 10.0) {
                case .response(let status, let data):
                    if !(200..<300).contains(status) { return handleGatewayError(status: status, data: data) }
                    if wantsJSON {
                        outputJSON(data)
                    } else if let excerpt = try? JSONDecoder().decode(AISessionExcerptResponse.self, from: data) {
                        writeStdout(formatExcerptText(excerpt))
                    } else {
                        outputJSON(data)
                    }
                    return 0
                case .unreachable:
                    break
                }
            }
            guard let resolvedStore = store ?? (try? AISessionStore()),
                  let excerpt = resolvedStore.buildExcerpt(globalID: id, fromTurn: fromTurn, toTurn: toTurn, maxChars: maxChars) else {
                return outputError("Session not found: \(id)")
            }
            if wantsJSON, let data = try? JSONEncoder().encode(excerpt) {
                outputJSON(data)
            } else {
                writeStdout(formatExcerptText(excerpt))
            }
            return 0

        case "handoff":
            let opts = parseOptions(tail)
            guard let id = opts.positionals.first, !id.isEmpty else {
                return outputError("Usage: prism-sessions handoff <global_id> [--last-turns N|--last N] [--json]", code: 2)
            }
            let lastTurns = Int(opts.values["last-turns"] ?? opts.values["last_turns"] ?? opts.values["last"] ?? "4") ?? 4
            var comps = URLComponents()
            comps.path = "/v1/sessions/handoff"
            comps.queryItems = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "last_turns", value: String(lastTurns)),
            ]
            if let target = comps.string {
                switch requestGateway(port: config.gatewayPort, method: "GET", target: target, timeout: 10.0) {
                case .response(let status, let data):
                    if !(200..<300).contains(status) { return handleGatewayError(status: status, data: data) }
                    if wantsJSON {
                        outputJSON(data)
                    } else if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                              let md = obj["markdown"] as? String {
                        writeStdout(md)
                    } else {
                        outputJSON(data)
                    }
                    return 0
                case .unreachable:
                    break
                }
            }
            guard let resolvedStore = store ?? (try? AISessionStore()),
                  let markdown = resolvedStore.buildHandoff(globalID: id, lastTurns: lastTurns) else {
                return outputError("Session not found: \(id)")
            }
            if wantsJSON, let data = try? JSONSerialization.data(withJSONObject: ["ok": true, "global_id": id, "markdown": markdown]) {
                outputJSON(data)
            } else {
                writeStdout(markdown)
            }
            return 0

        default:
            return outputError("Unknown command: \(command). Run 'prism-sessions help'.", code: 2)
        }
    }

    private static func requestGateway(port: Int, method: String, target: String, timeout: TimeInterval = 10.0) -> GatewayCallResult {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(target)") else { return .unreachable }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout

        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let sem = DispatchSemaphore(value: 0)
        var result: GatewayCallResult = .unreachable
        let task = session.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            guard error == nil, let http = response as? HTTPURLResponse else {
                return
            }
            result = .response(status: http.statusCode, data: data ?? Data())
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1.0) == .timedOut {
            task.cancel()
            return .unreachable
        }
        return result
    }

    private static func parseOptions(_ args: [String]) -> (positionals: [String], values: [String: String], flags: Set<String>) {
        var positionals: [String] = []
        var values: [String: String] = [:]
        var flags = Set<String>()
        let booleanFlags: Set<String> = ["no-flush", "json", "full"]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                let rawKey = String(arg.dropFirst(2))
                if let eq = rawKey.firstIndex(of: "=") {
                    let key = String(rawKey[..<eq])
                    let val = String(rawKey[rawKey.index(after: eq)...])
                    values[key] = val
                    i += 1
                    continue
                }
                if booleanFlags.contains(rawKey) {
                    flags.insert(rawKey)
                    i += 1
                    continue
                }
                if i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                    values[rawKey] = args[i + 1]
                    i += 2
                    continue
                }
                flags.insert(rawKey)
                i += 1
            } else {
                positionals.append(arg)
                i += 1
            }
        }
        return (positionals, values, flags)
    }

    private static func parseSinceDays(_ raw: String) -> Int {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "today", "1d": return 1
        case "yesterday", "2d": return 2
        case "week", "7d": return 7
        case "month", "30d": return 30
        case "all", "0", "0d": return 0
        default:
            let stripped = lower.hasSuffix("d") ? String(lower.dropLast()) : lower
            return max(0, Int(stripped) ?? 0)
        }
    }

    private static func formatStatusText(_ obj: [String: Any]) -> String {
        let total = (obj["totalSessionCount"] as? Int) ?? 0
        let port = (obj["gatewayPort"] as? Int) ?? AISessionConfig.defaultGatewayPort
        let gwRunning = (obj["mode"] as? String) != "direct_fallback"
        let counts = (obj["countsByTool"] as? [String: Int]) ?? [:]
        var lines: [String] = []
        lines.append("PrismKit AI Sessions Hub (\(gwRunning ? "gateway 127.0.0.1:\(port)" : "direct fallback"))")
        lines.append("Total sessions: \(total)")
        if !counts.isEmpty {
            let breakdown = counts.sorted { $0.value > $1.value }.map { "  \($0.key): \($0.value)" }
            lines.append(contentsOf: breakdown)
        }
        return lines.joined(separator: "\n")
    }

    private static func formatDigestText(_ digest: AISessionDigestResponse) -> String {
        guard !digest.items.isEmpty else { return "No matching sessions." }
        let header = digest.totalMatched > digest.items.count
            ? "Showing \(digest.items.count) of \(digest.totalMatched) matching sessions:\n"
            : ""
        return header + digest.items.map { item in
            let proj = item.projectName.isEmpty ? "" : " {\(item.projectName)}"
            return "[\(item.tool)@\(item.nodeName)]\(proj) \(item.title) (\(item.turnCount)t) id=\(item.globalID)\n  \(item.snippet)"
        }.joined(separator: "\n")
    }

    private static func formatOutlineText(_ outline: AISessionOutlineResponse) -> String {
        var header = "\(outline.title) (\(outline.tool) @ \(outline.nodeName))"
        if !outline.projectName.isEmpty { header += " [\(outline.projectName)]" }
        let lines = outline.outline.map { "#\($0.turnIndex) U: \($0.userPreview) | A: \($0.assistantPreview)" }
        return header + "\n" + lines.joined(separator: "\n")
    }

    private static func formatExcerptText(_ excerpt: AISessionExcerptResponse) -> String {
        let header = "# \(excerpt.title) (\(excerpt.tool) @ \(excerpt.nodeName)) [turns \(excerpt.fromTurn)-\(excerpt.toTurn)\(excerpt.truncated ? ", truncated" : "")]"
        let blocks = excerpt.turns.map { t in
            var parts = ["## Turn \(t.turnIndex)"]
            if !t.userText.isEmpty { parts.append("User: \(t.userText)") }
            if !t.assistantText.isEmpty { parts.append("Assistant: \(t.assistantText)") }
            if !t.toolSummary.isEmpty { parts.append("Tools: \(t.toolSummary.joined(separator: "; "))") }
            return parts.joined(separator: "\n")
        }
        return header + "\n\n" + blocks.joined(separator: "\n---\n")
    }
}
