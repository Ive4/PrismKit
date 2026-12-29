// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import SQLite3

// MARK: - Scan Result

struct AISessionScanResult: Sendable {
    var sessions: [CanonicalSession]
    var updatedCursors: [AISessionScanCursor]
    var detectedTools: [String: Bool]
    var tailAppends: [AISessionTailAppend] = []
}

// MARK: - Tool Adapters (Strictly Read-Only)

final class AISessionAdapters: @unchecked Sendable {
    static let parserVersion = "2"

    private static let isoFracFormatter = Locked<ISO8601DateFormatter>({
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }())
    private static let isoFormatter = Locked<ISO8601DateFormatter>(ISO8601DateFormatter())
    private static let sqliteDateFormatter = Locked<DateFormatter>({
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }())

    private static let almaIgnoredJSONNames: Set<String> = [
        "credentials.json",
        "tool-cookies.json",
        "window-state.json",
        "context-limits.json",
        "reported-context-windows.json",
        "settings.json",
        "config.json",
        "cursor.json",
        "recent-texts.json",
        "legion.json",
        "storage.json",
    ]

    private static let codexBoilerplatePrefixes: [String] = [
        "# agents.md instructions",
        "<environment_context>",
        "<instructions>",
        "<permissions instructions>",
        "<openbot_saved_memories>",
        "<openbot_section_teammates>",
        "<collaboration_mode>",
    ]

    let homeDirectory: URL
    let nodeID: String
    let nodeName: String
    let platform: String

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        nodeID: String = AISessionAdapters.defaultLocalNodeID(),
        nodeName: String = AISessionAdapters.defaultLocalNodeName(),
        platform: String = "macos"
    ) {
        self.homeDirectory = homeDirectory
        self.nodeID = nodeID
        self.nodeName = nodeName
        self.platform = platform
    }

    static func defaultLocalNodeName() -> String {
        let host = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "mac-local" : cleaned
    }

    static func defaultLocalNodeID() -> String {
        let raw = defaultLocalNodeName().lowercased()
        let digest = SHA256.hash(data: Data(("prism-local-node:" + raw).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func resolveLocalNodeID(dataDirectory: URL = AISessionConfigStore.defaultDataDirectory) -> String {
        let identityURL = dataDirectory.appendingPathComponent("worker_identity.json")
        if let identity = try? PrismNodeIdentity.loadOrCreate(at: identityURL), !identity.nodeID.isEmpty {
            return identity.nodeID
        }
        return defaultLocalNodeID()
    }

    func detectAvailableTools(config: AISessionConfig) -> [String: Bool] {
        let fm = FileManager.default
        var map: [String: Bool] = [:]
        map["antigravity"] = fm.fileExists(atPath: antigravityBrainDir.path)
        map["claude"] = fm.fileExists(atPath: claudeProjectsDir.path)
        map["codex"] = fm.fileExists(atPath: codexSessionsDir.path) || fm.fileExists(atPath: codexArchivedDir.path)
        map["t3code"] = t3CodeDatabaseURL() != nil
        map["alma"] = almaDirectories.contains { fm.fileExists(atPath: $0.path) }
        map["gemini"] = fm.fileExists(atPath: geminiTmpDir.path)
        map["opencode"] = fm.fileExists(atPath: opencodeStorageDir.path)
        map["cursor"] = fm.fileExists(atPath: cursorUserDir.path)
        map["windsurf"] = fm.fileExists(atPath: windsurfUserDir.path)
        map["pi"] = fm.fileExists(atPath: piSessionsDir.path)
        map["amp"] = fm.fileExists(atPath: ampThreadsDir.path)
        map["hermes"] = fm.fileExists(atPath: hermesSessionsDir.path)
        map["aider"] = config.customSources.contains { source in
            source.enabled && containsAiderHistory(in: URL(fileURLWithPath: source.directoryPath))
        }
        map["custom"] = config.customSources.contains { $0.enabled && fm.fileExists(atPath: $0.directoryPath) }
        return map
    }

    func watchedRootPaths(config: AISessionConfig) -> [String] {
        let enabledSet = Set(config.enabledTools.map { $0.lowercased() })
        var candidates: [URL] = []

        if enabledSet.contains("antigravity") { candidates.append(antigravityBrainDir) }
        if enabledSet.contains("claude") { candidates.append(claudeProjectsDir) }
        if enabledSet.contains("codex") {
            candidates.append(codexSessionsDir)
            candidates.append(codexArchivedDir)
        }
        if enabledSet.contains("t3code") {
            candidates.append(homeDirectory.appendingPathComponent(".t3/userdata"))
        }
        if enabledSet.contains("alma") { candidates.append(contentsOf: almaDirectories) }
        if enabledSet.contains("gemini") { candidates.append(geminiTmpDir) }
        if enabledSet.contains("opencode") { candidates.append(opencodeStorageDir) }
        if enabledSet.contains("cursor") { candidates.append(cursorUserDir) }
        if enabledSet.contains("windsurf") { candidates.append(windsurfUserDir) }
        if enabledSet.contains("pi") { candidates.append(piSessionsDir) }
        if enabledSet.contains("amp") { candidates.append(ampThreadsDir) }
        if enabledSet.contains("hermes") { candidates.append(hermesSessionsDir) }

        let hasCustomOrAider = enabledSet.contains("aider") || enabledSet.contains("custom")
            || config.customSources.contains(where: \.enabled)
        if hasCustomOrAider {
            for source in config.customSources where source.enabled {
                candidates.append(URL(fileURLWithPath: source.directoryPath))
            }
        }

        let fm = FileManager.default
        var seen = Set<String>()
        var result: [String] = []
        for url in candidates {
            let path = AISessionFileWatcher.canonicalPath(url.path)
            guard fm.fileExists(atPath: path), seen.insert(path).inserted else { continue }
            result.append(path)
        }
        return result.sorted()
    }

    func scan(
        config: AISessionConfig,
        existingCursors: [String: AISessionScanCursor] = [:],
        forceFullRescan: Bool = false
    ) -> AISessionScanResult {
        scanIncremental(
            config: config,
            existingCursors: existingCursors,
            dirtyPaths: nil,
            store: nil,
            forceFullRescan: forceFullRescan
        )
    }

    func scanIncremental(
        config: AISessionConfig,
        existingCursors: [String: AISessionScanCursor],
        dirtyPaths: Set<String>?,
        store: AISessionStore?,
        forceFullRescan: Bool
    ) -> AISessionScanResult {
        let enabledSet = Set(config.enabledTools.map { $0.lowercased() })
        let excludedPrefixes = config.excludedPathPrefixes
            .map { Self.normalizePath($0) }
            .filter { !$0.isEmpty }
        let redact = config.redactSecrets
        let detected = detectAvailableTools(config: config)

        if !forceFullRescan, let dirtyPaths, dirtyPaths.isEmpty {
            return AISessionScanResult(
                sessions: [],
                updatedCursors: [],
                detectedTools: detected,
                tailAppends: []
            )
        }

        let dirtyFilter: DirtyPathFilter? = (!forceFullRescan) ? dirtyPaths.map { DirtyPathFilter(rawPaths: $0) } : nil

        var collected: [CanonicalSession] = []
        var tailAppends: [AISessionTailAppend] = []
        var updatedCursors: [AISessionScanCursor] = []
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        func cursorCheck(
            _ url: URL,
            prefetched: (mtimeMs: Int64, sizeBytes: Int64)? = nil,
            checkWAL: Bool = false,
            includeInode: Bool = false
        ) -> (skip: Bool, meta: ScannedFileMeta) {
            let mtimeMs: Int64
            let size: Int64
            if let prefetched {
                mtimeMs = prefetched.mtimeMs
                size = prefetched.sizeBytes
            } else {
                guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else {
                    return (true, ScannedFileMeta(url: url, mtimeMs: 0, sizeBytes: 0, walMtimeMs: 0, walSizeBytes: 0, fileInode: 0))
                }
                mtimeMs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                size = Int64(vals.fileSize ?? 0)
            }

            var walMtimeMs: Int64 = 0
            var walSizeBytes: Int64 = 0
            if checkWAL {
                let wal = Self.statWALSidecar(for: url)
                walMtimeMs = wal.mtimeMs
                walSizeBytes = wal.sizeBytes
            }

            let inode: UInt64 = includeInode ? Self.fileInode(atPath: url.path) : 0
            let meta = ScannedFileMeta(
                url: url,
                mtimeMs: mtimeMs,
                sizeBytes: size,
                walMtimeMs: walMtimeMs,
                walSizeBytes: walSizeBytes,
                fileInode: inode
            )

            if !forceFullRescan, let cur = existingCursors[url.path] {
                let mainUnchanged = cur.mtimeMs == mtimeMs && cur.sizeBytes == size
                let walUnchanged = !checkWAL || (cur.walMtimeMs == walMtimeMs && cur.walSizeBytes == walSizeBytes)
                if mainUnchanged && walUnchanged {
                    return (true, meta)
                }
            }
            return (false, meta)
        }

        func recordCursor(_ meta: ScannedFileMeta, lastOffset: Int64? = nil) {
            updatedCursors.append(AISessionScanCursor(
                path: meta.url.path,
                mtimeMs: meta.mtimeMs,
                sizeBytes: meta.sizeBytes,
                lastOffset: lastOffset ?? meta.sizeBytes,
                updatedAtMs: nowMs,
                walMtimeMs: meta.walMtimeMs,
                walSizeBytes: meta.walSizeBytes,
                fileInode: meta.fileInode
            ))
        }

        func shouldKeepProjectPath(_ projectPath: String) -> Bool {
            let normProject = Self.normalizePath(projectPath)
            if !normProject.isEmpty {
                for prefix in excludedPrefixes {
                    if normProject == prefix || normProject.hasPrefix(prefix + "/") { return false }
                }
            }
            return true
        }

        func shouldKeepSession(_ session: CanonicalSession) -> Bool {
            guard !session.rawSessionID.isEmpty else { return false }
            return shouldKeepProjectPath(session.projectPath)
        }

        func watermarksForDB(_ dbURL: URL, tool: String, meta: ScannedFileMeta) -> [String: Int64] {
            guard !forceFullRescan,
                  let store,
                  let cur = existingCursors[dbURL.path],
                  cur.mtimeMs > 0 else {
                return [:]
            }
            // Fall back to full DB parse if WAL shrunk or reset (checkpoint/replace).
            if meta.walSizeBytes < cur.walSizeBytes {
                return [:]
            }
            return store.sessionWatermarks(nodeID: nodeID, tool: tool)
        }

        func handleJSONLWithTailAppend(
            meta: ScannedFileMeta,
            tool: String,
            fullParse: () -> CanonicalSession?
        ) {
            if !forceFullRescan,
               let store,
               let cur = existingCursors[meta.url.path],
               cur.lastOffset > 0,
               meta.sizeBytes > cur.lastOffset,
               cur.fileInode != 0,
               cur.fileInode == meta.fileInode {
                switch attemptJSONLTailAppend(
                    meta: meta,
                    tool: tool,
                    cursor: cur,
                    store: store,
                    redactSecrets: redact
                ) {
                case .appended(let append, let newOffset):
                    if shouldKeepProjectPath(append.projectPath) {
                        tailAppends.append(append)
                    }
                    recordCursor(meta, lastOffset: newOffset)
                    return
                case .advanceOnly(let newOffset):
                    recordCursor(meta, lastOffset: newOffset)
                    return
                case .partialOnly:
                    // Do not advance offset or mtime/size past an incomplete trailing line.
                    return
                case .fallbackToFull:
                    break
                }
            }

            if let session = fullParse(), shouldKeepSession(session) {
                collected.append(session)
            }
            let completeOffset = Self.lastCompleteLineOffset(at: meta.url, fileSize: meta.sizeBytes)
            recordCursor(meta, lastOffset: completeOffset)
        }

        // 1. Antigravity (Layer 2: direct 1-level lookup, never recurse into scratch/artifacts)
        if enabledSet.contains("antigravity"),
           dirtyFilter?.hasPotentialMatch(under: antigravityBrainDir) ?? true {
            let files = findAntigravityTranscripts(dirtyFilter: dirtyFilter)
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes), includeInode: true)
                if check.skip { continue }
                handleJSONLWithTailAppend(meta: check.meta, tool: "antigravity") {
                    parseAntigravityTranscript(at: item.url, redactSecrets: redact)
                }
            }
        }

        // 2. Claude Code
        if enabledSet.contains("claude"),
           dirtyFilter?.hasPotentialMatch(under: claudeProjectsDir) ?? true {
            let files = findFilesWithMeta(in: claudeProjectsDir, maxDepth: 4) { $0.pathExtension.lowercased() == "jsonl" }
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes), includeInode: true)
                if check.skip { continue }
                handleJSONLWithTailAppend(meta: check.meta, tool: "claude") {
                    parseClaudeJSONL(at: item.url, redactSecrets: redact)
                }
            }
        }

        // 3. Codex
        if enabledSet.contains("codex") {
            let codexRoots = [codexSessionsDir, codexArchivedDir]
            for root in codexRoots where dirtyFilter?.hasPotentialMatch(under: root) ?? true {
                let files = findFilesWithMeta(in: root, maxDepth: 6) { $0.pathExtension.lowercased() == "jsonl" }
                for item in files {
                    if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                    let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes), includeInode: true)
                    if check.skip { continue }
                    handleJSONLWithTailAppend(meta: check.meta, tool: "codex") {
                        parseCodexJSONL(at: item.url, redactSecrets: redact)
                    }
                }
            }
        }

        // 4. T3 Code (SQLite strictly read-only + WAL check + watermark)
        if enabledSet.contains("t3code"), let dbURL = t3CodeDatabaseURL(),
           dirtyFilter?.matches(dbURL) ?? true {
            let check = cursorCheck(dbURL, checkWAL: true)
            if !check.skip {
                let wm = watermarksForDB(dbURL, tool: "t3code", meta: check.meta)
                let sessions = parseOrchestratorSQLite(at: dbURL, tool: "t3code", redactSecrets: redact, existingWatermarks: wm)
                    .filter(shouldKeepSession)
                collected.append(contentsOf: sessions)
                recordCursor(check.meta)
            }
        }

        // 5. Alma / Herdr (Layer 2: single directory walk per root for both DBs & JSON/JSONL)
        if enabledSet.contains("alma") {
            let skipDirs: Set<String> = ["embedding-models", "node_modules", ".alma-snapshots", ".cache", "Cache", "GPUCache", "Code Cache"]
            let maxJSONBytes: Int64 = 8 * 1024 * 1024
            for dir in almaDirectories where dirtyFilter?.hasPotentialMatch(under: dir) ?? true {
                let (dbItems, jsonItems) = findAlmaFilesSinglePass(in: dir, maxDepth: 5, skipDirNames: skipDirs, maxJSONBytes: maxJSONBytes)
                for item in dbItems {
                    if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                    let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes), checkWAL: true)
                    if check.skip { continue }
                    let wm = watermarksForDB(item.url, tool: "alma", meta: check.meta)
                    let parsed = parseOrchestratorSQLite(at: item.url, tool: "alma", redactSecrets: redact, existingWatermarks: wm)
                        .filter(shouldKeepSession)
                    collected.append(contentsOf: parsed)
                    recordCursor(check.meta)
                }

                for item in jsonItems {
                    if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                    let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                    if check.skip { continue }
                    let parsed = parseGenericJSONOrJSONL(at: item.url, tool: "alma", redactSecrets: redact).filter(shouldKeepSession)
                    collected.append(contentsOf: parsed)
                    recordCursor(check.meta)
                }
            }
        }

        // 6. Gemini CLI
        if enabledSet.contains("gemini"),
           dirtyFilter?.hasPotentialMatch(under: geminiTmpDir) ?? true {
            let files = findFilesWithMeta(in: geminiTmpDir, maxDepth: 4) { url in
                url.path.contains("/chats/") && url.lastPathComponent.hasPrefix("session-") && url.pathExtension.lowercased() == "json"
            }
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                if check.skip { continue }
                if let session = parseGeminiSessionJSON(at: item.url, redactSecrets: redact), shouldKeepSession(session) {
                    collected.append(session)
                }
                recordCursor(check.meta)
            }
        }

        // 7. OpenCode
        if enabledSet.contains("opencode"),
           dirtyFilter?.hasPotentialMatch(under: opencodeStorageDir) ?? true {
            let files = findFilesWithMeta(in: opencodeStorageDir, maxDepth: 5) { url in
                let ext = url.pathExtension.lowercased()
                return ext == "json" || ext == "jsonl"
            }
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                if check.skip { continue }
                let parsed = parseGenericJSONOrJSONL(at: item.url, tool: "opencode", redactSecrets: redact).filter(shouldKeepSession)
                collected.append(contentsOf: parsed)
                recordCursor(check.meta)
            }
        }

        // 8. Cursor
        if enabledSet.contains("cursor"),
           dirtyFilter?.hasPotentialMatch(under: cursorUserDir) ?? true {
            for dbURL in vscodeStateDatabases(under: cursorUserDir) {
                if let dirtyFilter, !dirtyFilter.matches(dbURL) { continue }
                let check = cursorCheck(dbURL, checkWAL: true)
                if check.skip { continue }
                let wm = watermarksForDB(dbURL, tool: "cursor", meta: check.meta)
                let parsed = parseVSCodeStateDB(at: dbURL, tool: "cursor", redactSecrets: redact, existingWatermarks: wm)
                    .filter(shouldKeepSession)
                collected.append(contentsOf: parsed)
                recordCursor(check.meta)
            }
        }

        // 9. Windsurf
        if enabledSet.contains("windsurf"),
           dirtyFilter?.hasPotentialMatch(under: windsurfUserDir) ?? true {
            for dbURL in vscodeStateDatabases(under: windsurfUserDir) {
                if let dirtyFilter, !dirtyFilter.matches(dbURL) { continue }
                let check = cursorCheck(dbURL, checkWAL: true)
                if check.skip { continue }
                let wm = watermarksForDB(dbURL, tool: "windsurf", meta: check.meta)
                let parsed = parseVSCodeStateDB(at: dbURL, tool: "windsurf", redactSecrets: redact, existingWatermarks: wm)
                    .filter(shouldKeepSession)
                collected.append(contentsOf: parsed)
                recordCursor(check.meta)
            }
        }

        // 10. Pi
        if enabledSet.contains("pi"),
           dirtyFilter?.hasPotentialMatch(under: piSessionsDir) ?? true {
            let files = findFilesWithMeta(in: piSessionsDir, maxDepth: 5) { $0.pathExtension.lowercased() == "jsonl" }
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes), includeInode: true)
                if check.skip { continue }
                handleJSONLWithTailAppend(meta: check.meta, tool: "pi") {
                    parseClaudeJSONL(at: item.url, toolOverride: "pi", redactSecrets: redact)
                }
            }
        }

        // 11. Amp
        if enabledSet.contains("amp"),
           dirtyFilter?.hasPotentialMatch(under: ampThreadsDir) ?? true {
            let files = findFilesWithMeta(in: ampThreadsDir, maxDepth: 5) { url in
                let ext = url.pathExtension.lowercased()
                return ext == "json" || ext == "jsonl"
            }
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                if check.skip { continue }
                let parsed = parseGenericJSONOrJSONL(at: item.url, tool: "amp", redactSecrets: redact).filter(shouldKeepSession)
                collected.append(contentsOf: parsed)
                recordCursor(check.meta)
            }
        }

        // 12. Hermes
        if enabledSet.contains("hermes"),
           dirtyFilter?.hasPotentialMatch(under: hermesSessionsDir) ?? true {
            let files = findFilesWithMeta(in: hermesSessionsDir, maxDepth: 5) { url in
                let ext = url.pathExtension.lowercased()
                return ext == "json" || ext == "jsonl" || ext == "md"
            }
            for item in files {
                if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                if check.skip { continue }
                let parsed = parseGenericJSONOrJSONL(at: item.url, tool: "hermes", redactSecrets: redact).filter(shouldKeepSession)
                collected.append(contentsOf: parsed)
                recordCursor(check.meta)
            }
        }

        // 13. Aider & 14. Custom directories
        for source in config.customSources where source.enabled {
            let root = URL(fileURLWithPath: source.directoryPath)
            guard dirtyFilter?.hasPotentialMatch(under: root) ?? true else { continue }
            if enabledSet.contains("aider") {
                let aiderFiles = findFilesWithMeta(in: root, maxDepth: 3) { url in
                    url.lastPathComponent == ".aider.chat.history.md" || url.lastPathComponent == ".aider.chat.history.jsonl"
                }
                for item in aiderFiles {
                    if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                    let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                    if check.skip { continue }
                    if let session = parseAiderHistory(at: item.url, redactSecrets: redact), shouldKeepSession(session) {
                        collected.append(session)
                    }
                    recordCursor(check.meta)
                }
            }
            if enabledSet.contains("custom") || !config.customSources.filter(\.enabled).isEmpty {
                let customFiles = findFilesWithMeta(in: root, maxDepth: 4) { url in
                    let ext = url.pathExtension.lowercased()
                    let name = url.lastPathComponent
                    return (ext == "json" || ext == "jsonl" || ext == "md") && !name.hasPrefix(".aider.")
                }
                for item in customFiles {
                    if let dirtyFilter, !dirtyFilter.matches(item.url) { continue }
                    let check = cursorCheck(item.url, prefetched: (item.mtimeMs, item.sizeBytes))
                    if check.skip { continue }
                    let parsed = parseGenericJSONOrJSONL(at: item.url, tool: "custom", redactSecrets: redact).filter(shouldKeepSession)
                    collected.append(contentsOf: parsed)
                    recordCursor(check.meta)
                }
            }
        }

        let finalSessions: [CanonicalSession]
        if config.deduplicateOrchestrators {
            if store != nil {
                // Keep explicit |child: hints intact so caller can run reconcileIncremental against store candidates.
                finalSessions = collected
            } else {
                finalSessions = AISessionDeduplicator.deduplicate(collected)
            }
        } else {
            finalSessions = collected.map { session in
                var copy = session
                if let range = copy.rawSessionID.range(of: "|child:") {
                    copy.rawSessionID = String(copy.rawSessionID[..<range.lowerBound])
                }
                return copy
            }
        }

        return AISessionScanResult(
            sessions: finalSessions,
            updatedCursors: updatedCursors,
            detectedTools: detected,
            tailAppends: tailAppends
        )
    }

    // MARK: - Tool Paths

    private var antigravityBrainDir: URL { homeDirectory.appendingPathComponent(".gemini/antigravity/brain") }
    private var claudeProjectsDir: URL { homeDirectory.appendingPathComponent(".claude/projects") }
    private var codexSessionsDir: URL { homeDirectory.appendingPathComponent(".codex/sessions") }
    private var codexArchivedDir: URL { homeDirectory.appendingPathComponent(".codex/archived_sessions") }
    private var geminiTmpDir: URL { homeDirectory.appendingPathComponent(".gemini/tmp") }
    private var opencodeStorageDir: URL { homeDirectory.appendingPathComponent(".local/share/opencode/storage") }
    private var cursorUserDir: URL { homeDirectory.appendingPathComponent("Library/Application Support/Cursor/User") }
    private var windsurfUserDir: URL { homeDirectory.appendingPathComponent("Library/Application Support/Windsurf/User") }
    private var piSessionsDir: URL { homeDirectory.appendingPathComponent(".pi/agent/sessions") }
    private var ampThreadsDir: URL { homeDirectory.appendingPathComponent(".local/share/amp/threads") }
    private var hermesSessionsDir: URL { homeDirectory.appendingPathComponent(".hermes/sessions") }

    private var almaDirectories: [URL] {
        let candidates = [
            homeDirectory.appendingPathComponent("Library/Application Support/Alma"),
            homeDirectory.appendingPathComponent("Library/Application Support/alma"),
            homeDirectory.appendingPathComponent(".alma"),
            homeDirectory.appendingPathComponent(".herdr"),
        ]
        var seen = Set<String>()
        var unique: [URL] = []
        for url in candidates {
            let key = url.resolvingSymlinksInPath().path.lowercased()
            if seen.insert(key).inserted {
                unique.append(url)
            }
        }
        return unique
    }

    private func t3CodeDatabaseURL() -> URL? {
        let fm = FileManager.default
        let candidates = [
            homeDirectory.appendingPathComponent(".t3/userdata/statev2.sqlite"),
            homeDirectory.appendingPathComponent(".t3/userdata/state.sqlite"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    private func vscodeStateDatabases(under userDir: URL) -> [URL] {
        let fm = FileManager.default
        var dbs: [URL] = []
        let globalDB = userDir.appendingPathComponent("globalStorage/state.vscdb")
        if fm.fileExists(atPath: globalDB.path) { dbs.append(globalDB) }
        let wsRoot = userDir.appendingPathComponent("workspaceStorage")
        if let children = try? fm.contentsOfDirectory(at: wsRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for child in children {
                let db = child.appendingPathComponent("state.vscdb")
                if fm.fileExists(atPath: db.path) { dbs.append(db) }
            }
        }
        return dbs
    }

    private func containsAiderHistory(in root: URL) -> Bool {
        !findFiles(in: root, maxDepth: 2) {
            $0.lastPathComponent == ".aider.chat.history.md" || $0.lastPathComponent == ".aider.chat.history.jsonl"
        }.isEmpty
    }

    // MARK: - Antigravity Parser

    func parseAntigravityTranscript(at url: URL, redactSecrets: Bool) -> CanonicalSession? {
        guard let lines = readLines(at: url), !lines.isEmpty else { return nil }
        // Path: .../.gemini/antigravity/brain/<convID>/.system_generated/logs/transcript.jsonl
        let rawID = url.deletingLastPathComponent() // logs
            .deletingLastPathComponent() // .system_generated
            .deletingLastPathComponent() // <convID>
            .lastPathComponent
        guard !rawID.isEmpty else { return nil }

        var turns: [CanonicalTurn] = []
        var models = Set<String>()
        var files = Set<String>()
        var projectPath = ""
        var gitBranch = ""
        var startedAtMs: Int64 = 0
        var updatedAtMs: Int64 = 0
        var title = ""

        var currentUser = ""
        var currentAssistant: [String] = []
        var currentTools: [String] = []
        var currentTs: Int64 = 0

        func flushTurn() {
            let assistantJoined = currentAssistant.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentUser.isEmpty || !assistantJoined.isEmpty || !currentTools.isEmpty else { return }
            let cappedTools: [String]
            if currentTools.count > 40 {
                cappedTools = Array(currentTools.prefix(40)).map { AISessionSanitizer.sanitize($0, redactSecrets: redactSecrets, maxLines: 4, maxChars: 240) }
                    + ["... (+\(currentTools.count - 40) more)"]
            } else {
                cappedTools = currentTools.map { AISessionSanitizer.sanitize($0, redactSecrets: redactSecrets, maxLines: 4, maxChars: 240) }
            }
            turns.append(CanonicalTurn(
                turnIndex: turns.count + 1,
                timestampMs: currentTs > 0 ? currentTs : updatedAtMs,
                userText: AISessionSanitizer.sanitize(currentUser, redactSecrets: redactSecrets),
                assistantText: AISessionSanitizer.sanitize(assistantJoined, redactSecrets: redactSecrets),
                toolSummary: cappedTools
            ))
            currentUser = ""
            currentAssistant.removeAll(keepingCapacity: true)
            currentTools.removeAll(keepingCapacity: true)
        }

        for line in lines {
            guard let obj = parseJSONObject(line) else { continue }
            let ts = Self.parseTimestampMs(obj["timestamp_ms"] ?? obj["timestamp"] ?? obj["ts"] ?? obj["created_at"])
            if ts > 0 {
                if startedAtMs == 0 || ts < startedAtMs { startedAtMs = ts }
                if ts > updatedAtMs { updatedAtMs = ts }
            }
            if let cwd = obj["cwd"] as? String ?? obj["workspace"] as? String ?? obj["project_path"] as? String,
               projectPath.isEmpty, !cwd.isEmpty {
                projectPath = cwd
            }
            if let branch = obj["git_branch"] as? String ?? obj["branch"] as? String, gitBranch.isEmpty, !branch.isEmpty {
                gitBranch = branch
            }
            if let model = obj["model"] as? String, !model.isEmpty {
                models.insert(model)
            }
            if let t = obj["title"] as? String, title.isEmpty, !t.isEmpty {
                title = t
            }

            let rawRole = ((obj["role"] as? String) ?? "").lowercased()
            let rawType = ((obj["type"] as? String) ?? "").lowercased()
            let rawSource = ((obj["source"] as? String) ?? "").lowercased()
            if rawType == "system_message" || rawSource == "system" || rawSource == "system_sdk" {
                if projectPath.isEmpty,
                   let sysContent = obj["content"] as? String,
                   let extracted = Self.extractAntigravityWorkspacePath(from: sysContent) {
                    projectPath = extracted
                }
                continue
            }
            if rawType == "generic" {
                continue
            }
            let role = !rawRole.isEmpty ? rawRole : (!rawType.isEmpty ? rawType : ((obj["sender"] as? String) ?? "").lowercased())
            let rawContent = Self.extractTextContent(obj["content"] ?? obj["text"] ?? obj["message"])

            if role == "user" || role == "human" || role == "user_message" || role == "user_input" {
                let cleaned = AISessionSanitizer.cleanAntigravityUserInput(rawContent)
                if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty {
                    flushTurn()
                }
                currentUser = cleaned
                currentTs = ts
                if title.isEmpty && !cleaned.isEmpty {
                    title = AISessionSanitizer.previewText(cleaned, maxChars: 80)
                }
            } else if role == "assistant" || role == "model" || role == "assistant_message" || role == "planner_response" {
                if !rawContent.isEmpty { currentAssistant.append(rawContent) }
                if currentTs == 0 { currentTs = ts }
                Self.extractToolCalls(from: obj, into: &currentTools, files: &files, cwdFallback: &projectPath)
            } else if role == "tool" || role == "tool_call" || role == "tool_result" {
                let name = (obj["tool_name"] as? String) ?? (obj["name"] as? String) ?? "tool"
                let summary = Self.compactToolSummary(name: name, args: obj["arguments"] ?? obj["args"] ?? obj["input"], files: &files, cwdFallback: &projectPath)
                currentTools.append(summary)
            }
        }
        flushTurn()
        guard turns.contains(where: { !$0.userText.isEmpty || !$0.assistantText.isEmpty }) else { return nil }
        if title.isEmpty {
            if let firstAsst = turns.first(where: { !$0.assistantText.isEmpty })?.assistantText {
                title = AISessionSanitizer.previewText(firstAsst, maxChars: 80)
            } else {
                title = rawID
            }
        }
        let fileMtime = Self.fileMtimeMs(url)
        if startedAtMs == 0 { startedAtMs = fileMtime }
        if updatedAtMs == 0 { updatedAtMs = max(startedAtMs, fileMtime) }

        let session = CanonicalSession(
            globalID: "\(nodeID):antigravity:\(rawID)",
            rawSessionID: rawID,
            nodeID: nodeID,
            nodeName: nodeName,
            platform: platform,
            tool: "antigravity",
            projectPath: projectPath,
            gitBranch: gitBranch,
            title: title,
            models: Array(models).sorted(),
            touchedFiles: Array(files).sorted(),
            startedAtMs: startedAtMs,
            updatedAtMs: updatedAtMs,
            turns: turns
        )
        return AISessionSanitizer.sanitizeSession(session, redactSecrets: redactSecrets)
    }

    // MARK: - Claude Code / Pi JSONL Parser

    func parseClaudeJSONL(at url: URL, toolOverride: String = "claude", redactSecrets: Bool) -> CanonicalSession? {
        guard let lines = readLines(at: url), !lines.isEmpty else { return nil }
        var rawID = url.deletingPathExtension().lastPathComponent
        var projectPath = ""
        var gitBranch = ""
        var title = ""
        var models = Set<String>()
        var files = Set<String>()
        var startedAtMs: Int64 = 0
        var updatedAtMs: Int64 = 0
        var turns: [CanonicalTurn] = []
        var viaOrch: String?

        var currentUser = ""
        var currentAssistant: [String] = []
        var currentTools: [String] = []
        var currentTs: Int64 = 0

        func flush() {
            let assistantJoined = currentAssistant.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentUser.isEmpty || !assistantJoined.isEmpty || !currentTools.isEmpty else { return }
            turns.append(CanonicalTurn(
                turnIndex: turns.count + 1,
                timestampMs: currentTs > 0 ? currentTs : updatedAtMs,
                userText: AISessionSanitizer.sanitize(currentUser, redactSecrets: redactSecrets),
                assistantText: AISessionSanitizer.sanitize(assistantJoined, redactSecrets: redactSecrets),
                toolSummary: currentTools.map { AISessionSanitizer.sanitize($0, redactSecrets: redactSecrets, maxLines: 4, maxChars: 240) }
            ))
            currentUser = ""
            currentAssistant.removeAll(keepingCapacity: true)
            currentTools.removeAll(keepingCapacity: true)
        }

        for line in lines {
            guard let obj = parseJSONObject(line) else { continue }
            if let sid = obj["sessionId"] as? String ?? obj["session_id"] as? String, !sid.isEmpty {
                rawID = sid
            }
            if let cwd = obj["cwd"] as? String, projectPath.isEmpty, !cwd.isEmpty {
                projectPath = cwd
            }
            if let branch = obj["gitBranch"] as? String ?? obj["git_branch"] as? String, gitBranch.isEmpty, !branch.isEmpty {
                gitBranch = branch
            }
            if let orch = obj["via_orchestrator"] as? String, !orch.isEmpty {
                viaOrch = orch.lowercased()
            }
            if let summaryTitle = obj["summary"] as? String, title.isEmpty, !summaryTitle.isEmpty {
                title = summaryTitle
            }
            let ts = Self.parseTimestampMs(obj["timestamp"] ?? obj["ts"])
            if ts > 0 {
                if startedAtMs == 0 || ts < startedAtMs { startedAtMs = ts }
                if ts > updatedAtMs { updatedAtMs = ts }
            }

            let entryType = ((obj["type"] as? String) ?? "").lowercased()
            let message = obj["message"] as? [String: Any]
            let role = ((message?["role"] as? String) ?? (obj["role"] as? String) ?? entryType).lowercased()

            if let model = (message?["model"] as? String) ?? (obj["model"] as? String), !model.isEmpty {
                models.insert(model)
            }

            let contentSource = message?["content"] ?? obj["content"] ?? obj["text"]

            if role == "user" || role == "human" {
                let text = Self.extractTextContent(contentSource)
                if !text.isEmpty {
                    if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty {
                        flush()
                    }
                    currentUser = text
                    currentTs = ts
                    if title.isEmpty {
                        title = AISessionSanitizer.previewText(text, maxChars: 80)
                    }
                }
            } else if role == "assistant" {
                let (text, tools) = Self.extractRichAssistantContent(contentSource, files: &files)
                if !text.isEmpty { currentAssistant.append(text) }
                currentTools.append(contentsOf: tools)
                if currentTs == 0 { currentTs = ts }
            } else if entryType == "session_meta" || entryType == "header" {
                if let cwd = obj["cwd"] as? String, projectPath.isEmpty { projectPath = cwd }
            }
        }
        flush()
        guard !turns.isEmpty else { return nil }
        let fileMtime = Self.fileMtimeMs(url)
        if startedAtMs == 0 { startedAtMs = fileMtime }
        if updatedAtMs == 0 { updatedAtMs = max(startedAtMs, fileMtime) }

        let session = CanonicalSession(
            globalID: "\(nodeID):\(toolOverride):\(rawID)",
            rawSessionID: rawID,
            nodeID: nodeID,
            nodeName: nodeName,
            platform: platform,
            tool: toolOverride,
            viaOrchestrator: viaOrch,
            projectPath: projectPath,
            gitBranch: gitBranch,
            title: title.isEmpty ? rawID : title,
            models: Array(models).sorted(),
            touchedFiles: Array(files).sorted(),
            startedAtMs: startedAtMs,
            updatedAtMs: updatedAtMs,
            turns: turns
        )
        return AISessionSanitizer.sanitizeSession(session, redactSecrets: redactSecrets)
    }

    // MARK: - Codex JSONL Parser

    func parseCodexJSONL(at url: URL, redactSecrets: Bool) -> CanonicalSession? {
        guard let lines = readLines(at: url), !lines.isEmpty else { return nil }
        var rawID = url.deletingPathExtension().lastPathComponent
        var projectPath = ""
        var gitBranch = ""
        var title = ""
        var models = Set<String>()
        var files = Set<String>()
        var startedAtMs: Int64 = 0
        var updatedAtMs: Int64 = 0
        var turns: [CanonicalTurn] = []

        var currentUser = ""
        var currentAssistant: [String] = []
        var currentTools: [String] = []
        var currentTs: Int64 = 0
        var sawResponseItemMessage = false
        var lastEventUser = ""
        var lastEventAssistant = ""

        func flush() {
            let assistantJoined = currentAssistant.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentUser.isEmpty || !assistantJoined.isEmpty || !currentTools.isEmpty else { return }
            turns.append(CanonicalTurn(
                turnIndex: turns.count + 1,
                timestampMs: currentTs > 0 ? currentTs : updatedAtMs,
                userText: AISessionSanitizer.sanitize(currentUser, redactSecrets: redactSecrets),
                assistantText: AISessionSanitizer.sanitize(assistantJoined, redactSecrets: redactSecrets),
                toolSummary: currentTools.map { AISessionSanitizer.sanitize($0, redactSecrets: redactSecrets, maxLines: 4, maxChars: 240) }
            ))
            currentUser = ""
            currentAssistant.removeAll(keepingCapacity: true)
            currentTools.removeAll(keepingCapacity: true)
        }

        for line in lines {
            guard let obj = parseJSONObject(line) else { continue }
            let ts = Self.parseTimestampMs(obj["timestamp_ms"] ?? obj["timestamp"] ?? obj["ts"])
            if ts > 0 {
                if startedAtMs == 0 || ts < startedAtMs { startedAtMs = ts }
                if ts > updatedAtMs { updatedAtMs = ts }
            }

            let entryType = ((obj["type"] as? String) ?? "").lowercased()
            let payload = obj["payload"] as? [String: Any] ?? obj

            if entryType == "session_meta" || entryType == "session" {
                if let sid = payload["id"] as? String ?? payload["session_id"] as? String, !sid.isEmpty {
                    rawID = sid
                }
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    projectPath = cwd
                }
                if let git = payload["git"] as? [String: Any], let branch = git["branch"] as? String, !branch.isEmpty {
                    gitBranch = branch
                }
                if let model = payload["model"] as? String, !model.isEmpty {
                    models.insert(model)
                }
                continue
            }

            if entryType == "turn_context" {
                if let cwd = payload["cwd"] as? String, projectPath.isEmpty, !cwd.isEmpty { projectPath = cwd }
                if let model = payload["model"] as? String, !model.isEmpty { models.insert(model) }
                continue
            }

            if let model = payload["model"] as? String, !model.isEmpty {
                models.insert(model)
            }

            let payloadType = ((payload["type"] as? String) ?? entryType).lowercased()
            let role = ((payload["role"] as? String) ?? "").lowercased()

            if payloadType == "function_call" || payloadType == "local_shell_call" || payloadType == "custom_tool_call" {
                let name = (payload["name"] as? String) ?? payloadType
                let args = payload["arguments"] ?? payload["action"] ?? payload["input"]
                currentTools.append(Self.compactToolSummary(name: name, args: args, files: &files))
                continue
            }

            if entryType == "event_msg" && (payloadType == "user_message" || payloadType == "agent_message") {
                if sawResponseItemMessage { continue }
                let text = Self.stripCodexBoilerplate(payload["content"] ?? payload["message"] ?? payload["text"])
                guard !text.isEmpty else { continue }
                if payloadType == "user_message" {
                    if text == lastEventUser { continue }
                    lastEventUser = text
                    if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty { flush() }
                    currentUser = text
                    currentTs = ts
                    if title.isEmpty { title = AISessionSanitizer.previewText(text, maxChars: 80) }
                } else {
                    if text == lastEventAssistant { continue }
                    lastEventAssistant = text
                    currentAssistant.append(text)
                    if currentTs == 0 { currentTs = ts }
                }
                continue
            }

            if role == "user" || payloadType == "user_message" {
                if entryType == "response_item" { sawResponseItemMessage = true }
                let text = Self.stripCodexBoilerplate(payload["content"] ?? payload["message"] ?? payload["text"])
                if !text.isEmpty {
                    if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty {
                        flush()
                    }
                    currentUser = text
                    currentTs = ts
                    if title.isEmpty { title = AISessionSanitizer.previewText(text, maxChars: 80) }
                }
            } else if role == "assistant" || payloadType == "agent_message" {
                if entryType == "response_item" { sawResponseItemMessage = true }
                let text = Self.stripCodexBoilerplate(payload["content"] ?? payload["message"] ?? payload["text"])
                if !text.isEmpty { currentAssistant.append(text) }
                if currentTs == 0 { currentTs = ts }
            }
        }
        flush()
        guard !turns.isEmpty else { return nil }
        if title.isEmpty, let firstAsst = turns.first(where: { !$0.assistantText.isEmpty })?.assistantText {
            title = AISessionSanitizer.previewText(firstAsst, maxChars: 80)
        }
        let fileMtime = Self.fileMtimeMs(url)
        if startedAtMs == 0 { startedAtMs = fileMtime }
        if updatedAtMs == 0 { updatedAtMs = max(startedAtMs, fileMtime) }

        let session = CanonicalSession(
            globalID: "\(nodeID):codex:\(rawID)",
            rawSessionID: rawID,
            nodeID: nodeID,
            nodeName: nodeName,
            platform: platform,
            tool: "codex",
            projectPath: projectPath,
            gitBranch: gitBranch,
            title: title.isEmpty ? rawID : title,
            models: Array(models).sorted(),
            touchedFiles: Array(files).sorted(),
            startedAtMs: startedAtMs,
            updatedAtMs: updatedAtMs,
            turns: turns
        )
        return AISessionSanitizer.sanitizeSession(session, redactSecrets: redactSecrets)
    }

    // MARK: - T3 Code / Alma SQLite Parser (Strictly Read-Only + Dynamic Schema Inspection)

    func parseT3CodeSQLite(at url: URL, redactSecrets: Bool) -> [CanonicalSession] {
        parseOrchestratorSQLite(at: url, tool: "t3code", redactSecrets: redactSecrets)
    }

    func parseOrchestratorSQLite(
        at url: URL,
        tool: String,
        redactSecrets: Bool,
        existingWatermarks: [String: Int64] = [:]
    ) -> [CanonicalSession] {
        withReadOnlySQLite(at: url) { db in
            let tables = inspectTables(db)
            let tableLookup = Dictionary(uniqueKeysWithValues: tables.keys.map { ($0.lowercased(), $0) })

            var threadsByID: [String: (title: String, projectPath: String, gitBranch: String, model: String, childID: String?, startedAt: Int64, updatedAt: Int64)] = [:]
            var turnsByThread: [String: [(role: String, text: String, ts: Int64, toolSummary: [String])]] = [:]
            var filesByThread: [String: Set<String>] = [:]
            var projectsByID: [String: String] = [:]
            var workspacesByID: [String: (path: String, branch: String)] = [:]
            var providerByThread: [String: (providerSessionID: String, model: String)] = [:]
            var providerNativeByThread: [String: String] = [:]

            // Pass 1: lookup tables (projects, Alma workspaces, v2 provider sessions/threads)
            if let projTable = tableLookup["projection_projects"], let cols = tables[projTable] {
                if let pidCol = firstColumn(cols, matching: ["project_id", "id"]),
                   let rootCol = firstColumn(cols, matching: ["workspace_root", "project_path", "path"]) {
                    queryRows(db, sql: "SELECT \"\(pidCol)\", \"\(rootCol)\" FROM \"\(projTable)\" LIMIT 2000;") { row in
                        guard row.count >= 2, !row[0].isEmpty, !row[1].isEmpty else { return }
                        projectsByID[row[0]] = row[1]
                    }
                }
            }
            if let wsTable = tableLookup["workspaces"], let cols = tables[wsTable] {
                if let idCol = firstColumn(cols, matching: ["id", "workspace_id"]),
                   let pathCol = firstColumn(cols, matching: ["path", "workspace_root", "project_path"]) {
                    let branchCol = firstColumn(cols, matching: ["worktree_branch", "git_branch", "branch"])
                    let selectCols = [idCol, pathCol, branchCol].compactMap { $0 }
                    let selectSQL = selectCols.map { "\"\($0)\"" }.joined(separator: ", ")
                    queryRows(db, sql: "SELECT \(selectSQL) FROM \"\(wsTable)\" LIMIT 2000;") { row in
                        let dict = Dictionary(uniqueKeysWithValues: zip(selectCols, row))
                        let wid = dict[idCol] ?? ""
                        let wpath = dict[pathCol] ?? ""
                        let wbranch = branchCol.flatMap { dict[$0] } ?? ""
                        guard !wid.isEmpty, !wpath.isEmpty else { return }
                        workspacesByID[wid] = (wpath, wbranch)
                    }
                }
            }
            if let psTable = tableLookup["orchestration_v2_projection_provider_sessions"], let cols = tables[psTable] {
                if let tidCol = firstColumn(cols, matching: ["thread_id"]),
                   let psidCol = firstColumn(cols, matching: ["provider_session_id", "id"]) {
                    let modelCol = firstColumn(cols, matching: ["model"])
                    let selectCols = [tidCol, psidCol, modelCol].compactMap { $0 }
                    let selectSQL = selectCols.map { "\"\($0)\"" }.joined(separator: ", ")
                    queryRows(db, sql: "SELECT \(selectSQL) FROM \"\(psTable)\" LIMIT 5000;") { row in
                        let dict = Dictionary(uniqueKeysWithValues: zip(selectCols, row))
                        let tid = dict[tidCol] ?? ""
                        let psid = dict[psidCol] ?? ""
                        let model = modelCol.flatMap { dict[$0] } ?? ""
                        guard !tid.isEmpty else { return }
                        providerByThread[tid] = (psid, model)
                    }
                }
            }
            if let ptTable = tableLookup["orchestration_v2_projection_provider_threads"], let cols = tables[ptTable] {
                if let tidCol = firstColumn(cols, matching: ["thread_id"]),
                   let ptidCol = firstColumn(cols, matching: ["provider_thread_id", "id"]) {
                    queryRows(db, sql: "SELECT \"\(tidCol)\", \"\(ptidCol)\" FROM \"\(ptTable)\" LIMIT 10000;") { row in
                        guard row.count >= 2 else { return }
                        let tid = row[0]
                        let ptid = row[1]
                        guard !tid.isEmpty, let nativeID = Self.extractNativeThreadID(from: ptid) else { return }
                        if providerNativeByThread[tid] == nil {
                            providerNativeByThread[tid] = nativeID
                        }
                    }
                }
            }

            // Pass 2: pick FIRST matching thread table by priority
            let threadPriority = [
                "orchestration_v2_projection_threads",
                "chat_threads",
                "threads",
                "projection_threads",
                "sessions",
                "conversations",
                "chats",
            ]
            if let threadTableName = threadPriority.compactMap({ tableLookup[$0] }).first,
               let cols = tables[threadTableName] {
                let idCol = firstColumn(cols, matching: ["id", "thread_id", "session_id"])
                let titleCol = firstColumn(cols, matching: ["title", "name", "summary"])
                let projIDCol = firstColumn(cols, matching: ["project_id"])
                let wsIDCol = firstColumn(cols, matching: ["workspace_id"])
                let projCol = firstColumn(cols, matching: ["project_path", "workspace_path", "workspace_root", "cwd", "project", "directory"])
                let branchCol = firstColumn(cols, matching: ["git_branch", "branch"])
                let modelCol = firstColumn(cols, matching: ["model"])
                let childCol = firstColumn(cols, matching: ["provider_session_id", "child_session_id", "external_session_id", "codex_session_id", "claude_session_id", "active_provider_thread_id"])
                let createdCol = firstColumn(cols, matching: ["created_at_ms", "created_at", "started_at"])
                let updatedCol = firstColumn(cols, matching: ["updated_at_ms", "updated_at", "last_active_at"])
                let deletedCol = firstColumn(cols, matching: ["deleted_at"])
                let incognitoCol = firstColumn(cols, matching: ["is_incognito"])
                let payloadCol = firstColumn(cols, matching: ["payload_json", "metadata"])

                if let idCol {
                    let activeCols = [idCol, titleCol, projIDCol, wsIDCol, projCol, branchCol, modelCol, childCol, createdCol, updatedCol, deletedCol, incognitoCol, payloadCol].compactMap { $0 }
                    let selectSQL = activeCols.map { "\"\($0)\"" }.joined(separator: ", ")
                    queryRows(db, sql: "SELECT \(selectSQL) FROM \"\(threadTableName)\" LIMIT 10000;") { row in
                        let dict = Dictionary(uniqueKeysWithValues: zip(activeCols, row))
                        let id = dict[idCol] ?? ""
                        guard !id.isEmpty else { return }
                        if let deletedCol, let del = dict[deletedCol], !del.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return
                        }
                        if let incognitoCol, let inc = dict[incognitoCol], inc == "1" || inc.lowercased() == "true" {
                            return
                        }
                        let title = titleCol.flatMap { dict[$0] } ?? ""
                        var proj = projCol.flatMap { dict[$0] } ?? ""
                        var branch = branchCol.flatMap { dict[$0] } ?? ""
                        if proj.isEmpty, let projIDCol, let pid = dict[projIDCol], let mapped = projectsByID[pid] {
                            proj = mapped
                        }
                        if let wsIDCol, let wid = dict[wsIDCol], let ws = workspacesByID[wid] {
                            if proj.isEmpty { proj = ws.path }
                            if branch.isEmpty { branch = ws.branch }
                        }
                        var model = modelCol.flatMap { dict[$0] } ?? ""
                        var child = childCol.flatMap { dict[$0] }.flatMap { raw -> String? in
                            guard !raw.isEmpty else { return nil }
                            if let native = Self.extractNativeThreadID(from: raw) { return native }
                            if raw.lowercased().hasPrefix("provider-thread:") { return nil }
                            return raw
                        }

                        if let payloadCol, let rawPayload = dict[payloadCol],
                           rawPayload.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
                           let pobj = parseJSONObject(rawPayload) {
                            if proj.isEmpty {
                                proj = (pobj["worktreePath"] as? String)
                                    ?? (pobj["workspace_root"] as? String)
                                    ?? (pobj["projectPath"] as? String)
                                    ?? (pobj["project_path"] as? String)
                                    ?? (pobj["cwd"] as? String)
                                    ?? ""
                            }
                            if branch.isEmpty {
                                branch = (pobj["branch"] as? String) ?? (pobj["gitBranch"] as? String) ?? ""
                            }
                            if model.isEmpty {
                                model = (pobj["model"] as? String)
                                    ?? ((pobj["modelSelection"] as? [String: Any])?["model"] as? String)
                                    ?? ""
                            }
                        }
                        if (child == nil || child?.isEmpty == true), let nativeID = providerNativeByThread[id] {
                            child = nativeID
                        }
                        if let ps = providerByThread[id] {
                            if (child == nil || child?.isEmpty == true), !ps.providerSessionID.isEmpty,
                               !ps.providerSessionID.lowercased().hasPrefix("provider-session:") {
                                child = ps.providerSessionID
                            }
                            if model.isEmpty && !ps.model.isEmpty {
                                model = ps.model
                            }
                        }
                        let created = createdCol.flatMap { dict[$0] }.map { Self.parseTimestampMs($0) } ?? 0
                        let updated = updatedCol.flatMap { dict[$0] }.map { Self.parseTimestampMs($0) } ?? created
                        if updatedCol != nil, updated > 0,
                           let watermark = existingWatermarks["\(nodeID):\(tool):\(id)"],
                           updated <= watermark {
                            return
                        }
                        threadsByID[id] = (title, proj, branch, model, child, created, updated)
                    }
                }
            }

            // Pass 3: pick FIRST matching message table by priority
            let messagePriority = [
                "orchestration_v2_projection_messages",
                "chat_messages",
                "messages",
                "thread_messages",
                "turns",
            ]
            if let messageTableName = messagePriority.compactMap({ tableLookup[$0] }).first,
               let cols = tables[messageTableName] {
                let threadCol = firstColumn(cols, matching: ["thread_id", "session_id", "conversation_id", "stream_id"])
                let roleCol = firstColumn(cols, matching: ["role", "sender", "type"])
                let textCol = firstColumn(cols, matching: ["content", "text", "body", "message", "payload_json", "payload"])
                let fallbackSearchCol = firstColumn(cols, matching: ["search_text"])
                let tsCol = firstColumn(cols, matching: ["timestamp_ms", "timestamp", "created_at", "ts", "occurred_at", "updated_at"])
                if let threadCol, let textCol {
                    let activeCols = [threadCol, roleCol, textCol, fallbackSearchCol, tsCol].compactMap { $0 }
                    let selectSQL = activeCols.map { "\"\($0)\"" }.joined(separator: ", ")
                    queryRows(db, sql: "SELECT \(selectSQL) FROM \"\(messageTableName)\" ORDER BY rowid ASC LIMIT 50000;") { row in
                        let dict = Dictionary(uniqueKeysWithValues: zip(activeCols, row))
                        let tid = dict[threadCol] ?? ""
                        let rawText = dict[textCol] ?? ""
                        let fallbackSearch = fallbackSearchCol.flatMap { dict[$0] } ?? ""
                        guard !tid.isEmpty, (!rawText.isEmpty || !fallbackSearch.isEmpty) else { return }
                        guard threadsByID[tid] != nil else { return }

                        var role = (roleCol.flatMap { dict[$0] } ?? "user").lowercased()
                        var text = rawText
                        var toolSummaries: [String] = []
                        var msgFiles = Set<String>()

                        if rawText.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
                           let obj = parseJSONObject(rawText) {
                            if let r = obj["role"] as? String { role = r.lowercased() }
                            if let t = obj["title"] as? String, !t.isEmpty, threadsByID[tid]?.title.isEmpty != false {
                                let existing = threadsByID[tid] ?? ("", "", "", "", nil, 0, 0)
                                threadsByID[tid] = (t, existing.projectPath, existing.gitBranch, existing.model, existing.childID, existing.startedAt, existing.updatedAt)
                            }
                            if let p = obj["project_path"] as? String ?? obj["cwd"] as? String ?? obj["worktreePath"] as? String, !p.isEmpty {
                                let existing = threadsByID[tid] ?? ("", "", "", "", nil, 0, 0)
                                if existing.projectPath.isEmpty {
                                    threadsByID[tid] = (existing.title, p, existing.gitBranch, existing.model, existing.childID, existing.startedAt, existing.updatedAt)
                                }
                            }
                            if let child = obj["child_session_id"] as? String ?? obj["codex_session_id"] as? String ?? obj["claude_session_id"] as? String ?? obj["provider_session_id"] as? String, !child.isEmpty {
                                let existing = threadsByID[tid] ?? ("", "", "", "", nil, 0, 0)
                                threadsByID[tid] = (existing.title, existing.projectPath, existing.gitBranch, existing.model, child, existing.startedAt, existing.updatedAt)
                            }
                            let extractedParts = Self.extractRichAssistantContent(obj["parts"] ?? obj["content"] ?? obj["text"] ?? obj["message"], files: &msgFiles)
                            if !extractedParts.text.isEmpty || !extractedParts.tools.isEmpty {
                                text = extractedParts.text
                                toolSummaries.append(contentsOf: extractedParts.tools)
                            } else {
                                text = ""
                            }
                            Self.extractToolCalls(from: obj, into: &toolSummaries, files: &msgFiles)
                        }
                        if text.isEmpty && toolSummaries.isEmpty && !fallbackSearch.isEmpty {
                            text = fallbackSearch
                        }
                        guard !text.isEmpty || !toolSummaries.isEmpty else { return }

                        if !msgFiles.isEmpty {
                            filesByThread[tid, default: []].formUnion(msgFiles)
                        }
                        let ts = tsCol.flatMap { dict[$0] }.map { Self.parseTimestampMs($0) } ?? 0
                        turnsByThread[tid, default: []].append((role, text, ts, toolSummaries))
                    }
                }
            }

            var results: [CanonicalSession] = []
            let fallbackTs = Self.fileMtimeMs(url)
            for (tid, meta) in threadsByID {
                let rawMessages = turnsByThread[tid] ?? []
                let sorted = rawMessages.enumerated().sorted { a, b in
                    let ta = a.element.ts > 0 ? a.element.ts : Int64.max
                    let tb = b.element.ts > 0 ? b.element.ts : Int64.max
                    if ta != tb { return ta < tb }
                    return a.offset < b.offset
                }.map(\.element)

                let turns = Self.pairMessagesIntoTurns(sorted, redactSecrets: redactSecrets)
                guard !turns.isEmpty else { continue }
                let started = meta.startedAt > 0 ? meta.startedAt : (turns.first?.timestampMs ?? fallbackTs)
                let updated = meta.updatedAt > 0 ? meta.updatedAt : (turns.last?.timestampMs ?? started)
                let fallbackTitle = turns.first?.userText.isEmpty == false ? (turns.first?.userText ?? tid) : (turns.first?.assistantText ?? tid)
                let finalTitle = meta.title.isEmpty ? AISessionSanitizer.previewText(fallbackTitle, maxChars: 80) : meta.title

                var session = CanonicalSession(
                    globalID: "\(nodeID):\(tool):\(tid)",
                    rawSessionID: tid,
                    nodeID: nodeID,
                    nodeName: nodeName,
                    platform: platform,
                    tool: tool,
                    viaOrchestrator: nil,
                    projectPath: meta.projectPath,
                    gitBranch: meta.gitBranch,
                    title: finalTitle,
                    models: meta.model.isEmpty ? [] : [meta.model],
                    touchedFiles: Array(filesByThread[tid] ?? []).sorted(),
                    startedAtMs: started,
                    updatedAtMs: updated,
                    turns: turns
                )
                if let child = meta.childID, !child.isEmpty {
                    session.rawSessionID = "\(tid)|child:\(child)"
                }
                results.append(AISessionSanitizer.sanitizeSession(session, redactSecrets: redactSecrets))
            }
            return results
        } ?? []
    }

    // MARK: - Cursor & Windsurf state.vscdb Parser (Strictly Read-Only)

    func parseVSCodeStateDB(
        at url: URL,
        tool: String,
        redactSecrets: Bool,
        existingWatermarks: [String: Int64] = [:]
    ) -> [CanonicalSession] {
        withReadOnlySQLite(at: url) { db in
            let tables = inspectTables(db)
            let fallbackTs = Self.fileMtimeMs(url)
            var sessions: [CanonicalSession] = []

            if tables["ItemTable"] != nil {
                let sql = """
                SELECT key, value FROM ItemTable
                WHERE key IN ('composer.composerData', 'workbench.panel.aichat.view.aichat.chatdata', 'aiService.prompts')
                   OR key LIKE '%composer%'
                   OR key LIKE '%chatdata%'
                LIMIT 200;
                """
                queryRows(db, sql: sql) { row in
                    guard row.count >= 2 else { return }
                    let key = row[0]
                    let value = row[1]
                    guard let json = try? JSONSerialization.jsonObject(with: Data(value.utf8)) else { return }
                    let parsed = Self.extractVSCodeSessions(
                        from: json,
                        key: key,
                        nodeID: nodeID,
                        nodeName: nodeName,
                        platform: platform,
                        tool: tool,
                        fallbackTs: fallbackTs,
                        redactSecrets: redactSecrets
                    )
                    sessions.append(contentsOf: parsed)
                }
            }

            if tables["cursorDiskKV"] != nil {
                var composerMeta: [String: (title: String, ts: Int64, bubbles: [String])] = [:]
                var bubbleByID: [String: (role: String, text: String, ts: Int64)] = [:]

                queryRows(db, sql: "SELECT key, value FROM cursorDiskKV WHERE key LIKE 'composerData:%' LIMIT 500;") { row in
                    guard row.count >= 2, let obj = parseJSONObject(row[1]) else { return }
                    let cid = String(row[0].dropFirst("composerData:".count))
                    let title = (obj["name"] as? String) ?? (obj["title"] as? String) ?? cid
                    let ts = Self.parseTimestampMs(obj["createdAt"] ?? obj["lastUpdatedAt"])
                    let headers = (obj["fullConversationHeadersOnly"] as? [[String: Any]]) ?? []
                    let bubbleIDs = headers.compactMap { $0["bubbleId"] as? String }
                    composerMeta[cid] = (title, ts, bubbleIDs)
                }
                if !composerMeta.isEmpty {
                    queryRows(db, sql: "SELECT key, value FROM cursorDiskKV WHERE key LIKE 'bubbleId:%' ORDER BY rowid DESC LIMIT 20000;") { row in
                        guard row.count >= 2, let obj = parseJSONObject(row[1]) else { return }
                        let bid = String(row[0].split(separator: ":").last ?? "")
                        let typeVal = (obj["type"] as? Int) ?? 0
                        let role = (typeVal == 1 || (obj["role"] as? String)?.lowercased() == "user") ? "user" : "assistant"
                        let text = Self.extractTextContent(obj["text"] ?? obj["content"])
                        let ts = Self.parseTimestampMs(obj["createdAt"] ?? obj["timestamp"])
                        if !bid.isEmpty && !text.isEmpty {
                            bubbleByID[bid] = (role, text, ts)
                        }
                    }
                    for (cid, meta) in composerMeta {
                        let globalID = "\(nodeID):\(tool):\(cid)"
                        let msgs = meta.bubbles.compactMap { bid -> (role: String, text: String, ts: Int64, toolSummary: [String])? in
                            guard let b = bubbleByID[bid] else { return nil }
                            return (b.role, b.text, b.ts, [])
                        }
                        let turns = Self.pairMessagesIntoTurns(msgs, redactSecrets: redactSecrets)
                        guard !turns.isEmpty else { continue }
                        let started = meta.ts > 0 ? meta.ts : (turns.first?.timestampMs ?? fallbackTs)
                        let updated = turns.last?.timestampMs ?? started
                        if updated > 0, let wm = existingWatermarks[globalID], updated <= wm {
                            continue
                        }
                        sessions.append(AISessionSanitizer.sanitizeSession(CanonicalSession(
                            globalID: globalID,
                            rawSessionID: cid,
                            nodeID: nodeID,
                            nodeName: nodeName,
                            platform: platform,
                            tool: tool,
                            title: meta.title,
                            startedAtMs: started,
                            updatedAtMs: updated,
                            turns: turns
                        ), redactSecrets: redactSecrets))
                    }
                }
            }
            if !existingWatermarks.isEmpty {
                return sessions.filter { s in
                    guard s.updatedAtMs > 0, let wm = existingWatermarks[s.globalID] else { return true }
                    return s.updatedAtMs > wm
                }
            }
            return sessions
        } ?? []
    }

    // MARK: - Gemini CLI Parser

    func parseGeminiSessionJSON(at url: URL, redactSecrets: Bool) -> CanonicalSession? {
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let rawID = (obj["sessionId"] as? String) ?? (obj["id"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let projectPath = (obj["projectPath"] as? String) ?? (obj["cwd"] as? String) ?? ""
        let rawMsgs = (obj["messages"] as? [[String: Any]]) ?? []
        var msgs: [(role: String, text: String, ts: Int64, toolSummary: [String])] = []
        var models = Set<String>()
        for m in rawMsgs {
            let role = ((m["type"] as? String) ?? (m["role"] as? String) ?? "user").lowercased()
            let text = Self.extractTextContent(m["content"] ?? m["text"])
            let ts = Self.parseTimestampMs(m["timestamp"] ?? m["createdAt"])
            if let model = m["model"] as? String, !model.isEmpty { models.insert(model) }
            if !text.isEmpty {
                msgs.append((role == "gemini" ? "assistant" : role, text, ts, []))
            }
        }
        let turns = Self.pairMessagesIntoTurns(msgs, redactSecrets: redactSecrets)
        guard !turns.isEmpty else { return nil }
        let fileTs = Self.fileMtimeMs(url)
        let started = Self.parseTimestampMs(obj["startTime"]) > 0 ? Self.parseTimestampMs(obj["startTime"]) : (turns.first?.timestampMs ?? fileTs)
        let updated = Self.parseTimestampMs(obj["lastUpdated"]) > 0 ? Self.parseTimestampMs(obj["lastUpdated"]) : (turns.last?.timestampMs ?? started)
        let title = (obj["title"] as? String) ?? AISessionSanitizer.previewText(turns.first?.userText ?? rawID, maxChars: 80)

        return AISessionSanitizer.sanitizeSession(CanonicalSession(
            globalID: "\(nodeID):gemini:\(rawID)",
            rawSessionID: rawID,
            nodeID: nodeID,
            nodeName: nodeName,
            platform: platform,
            tool: "gemini",
            projectPath: projectPath,
            title: title,
            models: Array(models).sorted(),
            startedAtMs: started,
            updatedAtMs: updated,
            turns: turns
        ), redactSecrets: redactSecrets)
    }

    // MARK: - Aider Parser

    func parseAiderHistory(at url: URL, redactSecrets: Bool) -> CanonicalSession? {
        let projectDir = url.deletingLastPathComponent().path
        let rawID = SHA256.hash(data: Data(url.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        if url.pathExtension.lowercased() == "jsonl" {
            if var s = parseClaudeJSONL(at: url, toolOverride: "aider", redactSecrets: redactSecrets) {
                if s.projectPath.isEmpty { s.projectPath = projectDir; s.projectName = CanonicalSession.inferProjectName(from: projectDir) }
                return s
            }
            return nil
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var msgs: [(role: String, text: String, ts: Int64, toolSummary: [String])] = []
        var activeRole: String?
        var buf: [String] = []
        var ts = Self.fileMtimeMs(url)

        func flushBuf() {
            guard let role = activeRole else { return }
            let joined = buf.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { msgs.append((role, joined, ts, [])) }
            buf.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if line.hasPrefix("# aider chat started") {
                flushBuf()
                activeRole = nil
                if let atRange = line.range(of: " at ") {
                    let parsed = Self.parseTimestampMs(String(line[atRange.upperBound...]).trimmingCharacters(in: .whitespaces))
                    if parsed > 0 { ts = parsed }
                }
                continue
            }
            if line.hasPrefix("#### ") {
                let first = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if activeRole == "user" {
                    if !first.isEmpty { buf.append(first) }
                } else {
                    flushBuf()
                    activeRole = "user"
                    if !first.isEmpty { buf.append(first) }
                }
            } else if activeRole == "user" {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix(">") {
                    continue
                }
                if trimmed.isEmpty {
                    continue
                }
                flushBuf()
                activeRole = "assistant"
                buf.append(line)
            } else if activeRole == "assistant" {
                buf.append(line)
            }
        }
        flushBuf()
        let turns = Self.pairMessagesIntoTurns(msgs, redactSecrets: redactSecrets)
        guard !turns.isEmpty else { return nil }
        return AISessionSanitizer.sanitizeSession(CanonicalSession(
            globalID: "\(nodeID):aider:\(rawID)",
            rawSessionID: rawID,
            nodeID: nodeID,
            nodeName: nodeName,
            platform: platform,
            tool: "aider",
            projectPath: projectDir,
            title: AISessionSanitizer.previewText(turns.first?.userText ?? "Aider Session", maxChars: 80),
            startedAtMs: ts,
            updatedAtMs: ts,
            turns: turns
        ), redactSecrets: redactSecrets)
    }

    // MARK: - Generic JSON / JSONL / MD Parser (Alma, OpenCode, Amp, Hermes, Custom)

    func parseGenericJSONOrJSONL(at url: URL, tool: String, redactSecrets: Bool) -> [CanonicalSession] {
        let ext = url.pathExtension.lowercased()
        let fallbackTs = Self.fileMtimeMs(url)
        if ext == "jsonl" {
            if let s = parseClaudeJSONL(at: url, toolOverride: tool, redactSecrets: redactSecrets) {
                return [s]
            }
            return []
        }
        if ext == "json" {
            guard let data = try? Data(contentsOf: url),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return []
            }
            let rawID = (obj["id"] as? String) ?? (obj["session_id"] as? String) ?? url.deletingPathExtension().lastPathComponent
            let title = (obj["title"] as? String) ?? (obj["name"] as? String) ?? rawID
            let projectPath = (obj["project_path"] as? String) ?? (obj["cwd"] as? String) ?? (obj["directory"] as? String) ?? ""
            let branch = (obj["git_branch"] as? String) ?? (obj["branch"] as? String) ?? ""
            let rawMsgs = (obj["messages"] as? [[String: Any]]) ?? (obj["turns"] as? [[String: Any]]) ?? []
            var msgs: [(role: String, text: String, ts: Int64, toolSummary: [String])] = []
            var models = Set<String>()
            for m in rawMsgs {
                if let model = m["model"] as? String, !model.isEmpty { models.insert(model) }
                let role = ((m["role"] as? String) ?? (m["sender"] as? String) ?? "user").lowercased()
                let text = Self.extractTextContent(m["content"] ?? m["text"] ?? m["user_text"])
                let ts = Self.parseTimestampMs(m["timestamp"] ?? m["ts"] ?? m["created_at"])
                if !text.isEmpty {
                    msgs.append((role, text, ts, []))
                }
                if let assistant = m["assistant_text"] as? String, !assistant.isEmpty {
                    msgs.append(("assistant", assistant, ts, (m["tool_summary"] as? [String]) ?? []))
                }
            }
            let turns = Self.pairMessagesIntoTurns(msgs, redactSecrets: redactSecrets)
            guard !turns.isEmpty else { return [] }
            let started = Self.parseTimestampMs(obj["created_at"] ?? obj["started_at_ms"])
            let updated = Self.parseTimestampMs(obj["updated_at"] ?? obj["updated_at_ms"])
            return [AISessionSanitizer.sanitizeSession(CanonicalSession(
                globalID: "\(nodeID):\(tool):\(rawID)",
                rawSessionID: rawID,
                nodeID: nodeID,
                nodeName: nodeName,
                platform: platform,
                tool: tool,
                viaOrchestrator: nil,
                projectPath: projectPath,
                gitBranch: branch,
                title: title,
                models: Array(models).sorted(),
                startedAtMs: started > 0 ? started : fallbackTs,
                updatedAtMs: updated > 0 ? updated : fallbackTs,
                turns: turns
            ), redactSecrets: redactSecrets)]
        }
        if ext == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return []
            }
            let rawID = url.deletingPathExtension().lastPathComponent
            let turn = CanonicalTurn(
                turnIndex: 1,
                timestampMs: fallbackTs,
                userText: AISessionSanitizer.sanitize(text, redactSecrets: redactSecrets),
                assistantText: "",
                toolSummary: []
            )
            return [AISessionSanitizer.sanitizeSession(CanonicalSession(
                globalID: "\(nodeID):\(tool):\(rawID)",
                rawSessionID: rawID,
                nodeID: nodeID,
                nodeName: nodeName,
                platform: platform,
                tool: tool,
                projectPath: url.deletingLastPathComponent().path,
                title: rawID,
                startedAtMs: fallbackTs,
                updatedAtMs: fallbackTs,
                turns: [turn]
            ), redactSecrets: redactSecrets)]
        }
        return []
    }

    // MARK: - Read-Only SQLite Helper

    private func probeSQLiteReadable(_ db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        return rc == SQLITE_ROW || rc == SQLITE_DONE
    }

    private func withReadOnlySQLite<T>(at url: URL, _ body: (OpaquePointer) -> T) -> T? {
        var db: OpaquePointer?
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let opened = db {
            sqlite3_busy_timeout(opened, 1500)
            if probeSQLiteReadable(opened) {
                defer { sqlite3_close_v2(opened) }
                return body(opened)
            }
            sqlite3_close_v2(opened)
            db = nil
        }
        if let opened = db { sqlite3_close_v2(opened); db = nil }

        // Fallback 1: immutable URI
        let encoded = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
        let uri = "file://\(encoded)?immutable=1"
        if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let opened = db {
            if probeSQLiteReadable(opened) {
                defer { sqlite3_close_v2(opened) }
                return body(opened)
            }
            sqlite3_close_v2(opened)
            db = nil
        }
        if let opened = db { sqlite3_close_v2(opened); db = nil }

        // Fallback 2: temp copy
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("prismkit-ro-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }
            let tempDB = tempDir.appendingPathComponent(url.lastPathComponent)
            try fm.copyItem(at: url, to: tempDB)
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: url.path + suffix)
                if fm.fileExists(atPath: sidecar.path) {
                    try? fm.copyItem(at: sidecar, to: URL(fileURLWithPath: tempDB.path + suffix))
                }
            }
            if sqlite3_open_v2(tempDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let opened = db {
                defer { sqlite3_close_v2(opened) }
                return body(opened)
            }
            if let opened = db { sqlite3_close_v2(opened) }
        } catch {
            return nil
        }
        return nil
    }

    private func inspectTables(_ db: OpaquePointer) -> [String: [String]] {
        var names: [String] = []
        queryRows(db, sql: "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';") { row in
            if let name = row.first, !name.isEmpty { names.append(name) }
        }
        var result: [String: [String]] = [:]
        for name in names {
            var cols: [String] = []
            queryRows(db, sql: "PRAGMA table_info(\"\(name)\");") { row in
                if row.count >= 2 { cols.append(row[1]) }
            }
            result[name] = cols
        }
        return result
    }

    private func queryRows(_ db: OpaquePointer, sql: String, onRow: ([String]) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        let colCount = Int(sqlite3_column_count(stmt))
        while sqlite3_step(stmt) == SQLITE_ROW {
            var values: [String] = []
            values.reserveCapacity(colCount)
            for i in 0..<Int32(colCount) {
                if sqlite3_column_type(stmt, i) == SQLITE_NULL {
                    values.append("")
                } else if let text = sqlite3_column_text(stmt, i) {
                    values.append(String(cString: text))
                } else {
                    values.append(String(sqlite3_column_int64(stmt, i)))
                }
            }
            onRow(values)
        }
    }

    private func firstColumn(_ cols: [String], matching candidates: [String]) -> String? {
        let lowerMap = Dictionary(uniqueKeysWithValues: cols.map { ($0.lowercased(), $0) })
        for candidate in candidates {
            if let exact = lowerMap[candidate] { return exact }
        }
        return nil
    }

    // MARK: - Filesystem & Parsing Helpers

    private struct PrefetchedFile {
        var url: URL
        var mtimeMs: Int64
        var sizeBytes: Int64
    }

    private struct ScannedFileMeta {
        var url: URL
        var mtimeMs: Int64
        var sizeBytes: Int64
        var walMtimeMs: Int64
        var walSizeBytes: Int64
        var fileInode: UInt64
    }

    private struct DirtyPathFilter {
        let exactFiles: Set<String>
        let dirtyDirs: [String]

        init(rawPaths: Set<String>) {
            let fm = FileManager.default
            var files = Set<String>()
            var dirs: [String] = []
            for raw in rawPaths {
                let canonical = AISessionFileWatcher.canonicalPath(raw)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue {
                    dirs.append(canonical)
                } else {
                    files.insert(canonical)
                    if canonical.hasSuffix("-wal") || canonical.hasSuffix("-shm") {
                        files.insert(String(canonical.dropLast(4)))
                    }
                }
            }
            self.exactFiles = files
            self.dirtyDirs = dirs
        }

        func hasPotentialMatch(under root: URL) -> Bool {
            let rootPath = AISessionFileWatcher.canonicalPath(root.path)
            if exactFiles.contains(where: { $0 == rootPath || $0.hasPrefix(rootPath + "/") }) {
                return true
            }
            if dirtyDirs.contains(where: { dir in
                dir == rootPath || dir.hasPrefix(rootPath + "/") || rootPath.hasPrefix(dir + "/")
            }) {
                return true
            }
            return false
        }

        func matches(_ url: URL) -> Bool {
            let path = AISessionFileWatcher.canonicalPath(url.path)
            if exactFiles.contains(path) { return true }
            return dirtyDirs.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }

    private enum TailAppendOutcome {
        case appended(AISessionTailAppend, newOffset: Int64)
        case advanceOnly(newOffset: Int64)
        case partialOnly
        case fallbackToFull
    }

    private static func statWALSidecar(for url: URL) -> (mtimeMs: Int64, sizeBytes: Int64) {
        var st = stat()
        let walPath = url.path + "-wal"
        guard stat(walPath, &st) == 0 else { return (0, 0) }
        let mtimeMs = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000
        return (mtimeMs, Int64(st.st_size))
    }

    private static func fileInode(atPath path: String) -> UInt64 {
        var st = stat()
        guard stat(path, &st) == 0 else { return 0 }
        return UInt64(st.st_ino)
    }

    private static func lastCompleteLineOffset(at url: URL, fileSize: Int64) -> Int64 {
        guard fileSize > 0, let handle = try? FileHandle(forReadingFrom: url) else { return fileSize }
        defer { try? handle.close() }
        // Scan backwards in 8KB chunks to find the final newline byte without reading whole huge files.
        let chunkSize: Int64 = 8192
        var remaining = fileSize
        while remaining > 0 {
            let readLen = min(chunkSize, remaining)
            let start = remaining - readLen
            do {
                try handle.seek(toOffset: UInt64(start))
                guard let chunk = try handle.read(upToCount: Int(readLen)), !chunk.isEmpty else { break }
                if let nlIdx = chunk.lastIndex(of: 0x0A) {
                    return start + Int64(chunk.distance(from: chunk.startIndex, to: nlIdx)) + 1
                }
            } catch {
                break
            }
            remaining = start
        }
        return 0
    }

    private func resolveTailSessionGlobalID(meta: ScannedFileMeta, tool: String) -> String {
        switch tool {
        case "antigravity":
            let rawID = meta.url.deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .lastPathComponent
            return "\(nodeID):antigravity:\(rawID)"
        case "codex":
            var rawID = meta.url.deletingPathExtension().lastPathComponent
            if let handle = try? FileHandle(forReadingFrom: meta.url) {
                defer { try? handle.close() }
                if let head = try? handle.read(upToCount: 4096),
                   let nl = head.firstIndex(of: 0x0A),
                   let line = String(data: head[head.startIndex..<nl], encoding: .utf8),
                   let obj = parseJSONObject(line) {
                    let entryType = ((obj["type"] as? String) ?? "").lowercased()
                    let payload = (obj["payload"] as? [String: Any]) ?? obj
                    if entryType == "session_meta" || entryType == "session",
                       let sid = (payload["id"] as? String) ?? (payload["session_id"] as? String),
                       !sid.isEmpty {
                        rawID = sid
                    }
                }
            }
            return "\(nodeID):codex:\(rawID)"
        default:
            let rawID = meta.url.deletingPathExtension().lastPathComponent
            return "\(nodeID):\(tool):\(rawID)"
        }
    }

    private func attemptJSONLTailAppend(
        meta: ScannedFileMeta,
        tool: String,
        cursor: AISessionScanCursor,
        store: AISessionStore,
        redactSecrets: Bool
    ) -> TailAppendOutcome {
        let globalID = resolveTailSessionGlobalID(meta: meta, tool: tool)
        guard let existing = store.sessionSummaryForTailAppend(globalID: globalID) else {
            return .fallbackToFull
        }

        guard let handle = try? FileHandle(forReadingFrom: meta.url) else {
            return .fallbackToFull
        }
        defer { try? handle.close() }

        let tailData: Data
        do {
            try handle.seek(toOffset: UInt64(cursor.lastOffset))
            tailData = (try handle.readToEnd()) ?? Data()
        } catch {
            return .fallbackToFull
        }

        guard !tailData.isEmpty else {
            return .advanceOnly(newOffset: cursor.lastOffset)
        }
        guard let lastNL = tailData.lastIndex(of: 0x0A) else {
            return .partialOnly
        }

        let completeSlice = tailData[tailData.startIndex...lastNL]
        let newOffset = cursor.lastOffset + Int64(tailData.distance(from: tailData.startIndex, to: lastNL) + 1)

        guard let completeText = String(data: completeSlice, encoding: .utf8) else {
            return .fallbackToFull
        }
        let lines = completeText.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else {
            return .advanceOnly(newOffset: newOffset)
        }

        var objects: [[String: Any]] = []
        objects.reserveCapacity(lines.count)
        for line in lines {
            guard let obj = parseJSONObject(line) else {
                return .fallbackToFull
            }
            objects.append(obj)
        }

        let parsed = parseAppendedObjects(
            objects,
            tool: tool,
            startTurnIndex: existing.turnCount + 1,
            fallbackTs: meta.mtimeMs,
            redactSecrets: redactSecrets
        )

        guard !parsed.turns.isEmpty else {
            return .advanceOnly(newOffset: newOffset)
        }

        let mergedProjectPath = existing.projectPath.isEmpty ? parsed.projectPath : existing.projectPath
        let mergedProjectName = !existing.projectName.isEmpty
            ? existing.projectName
            : CanonicalSession.inferProjectName(from: mergedProjectPath)
        let mergedTitle = existing.title.isEmpty ? parsed.title : existing.title
        let mergedBranch = existing.gitBranch.isEmpty ? parsed.gitBranch : existing.gitBranch
        let mergedModels = Array(Set(existing.models).union(parsed.models)).sorted()
        let mergedFiles = Array(Set(existing.touchedFiles).union(parsed.touchedFiles)).sorted()
        let updatedAtMs = max(existing.updatedAtMs, parsed.updatedAtMs > 0 ? parsed.updatedAtMs : meta.mtimeMs)

        let append = AISessionTailAppend(
            globalID: existing.globalID,
            newTurns: parsed.turns,
            updatedAtMs: updatedAtMs,
            turnCount: existing.turnCount + parsed.turns.count,
            models: mergedModels,
            touchedFiles: mergedFiles,
            title: mergedTitle,
            gitBranch: mergedBranch,
            projectPath: mergedProjectPath,
            projectName: mergedProjectName
        )
        return .appended(append, newOffset: newOffset)
    }

    private func parseAppendedObjects(
        _ objects: [[String: Any]],
        tool: String,
        startTurnIndex: Int,
        fallbackTs: Int64,
        redactSecrets: Bool
    ) -> (turns: [CanonicalTurn], updatedAtMs: Int64, models: Set<String>, touchedFiles: Set<String>, title: String, gitBranch: String, projectPath: String) {
        var turns: [CanonicalTurn] = []
        var models = Set<String>()
        var files = Set<String>()
        var projectPath = ""
        var gitBranch = ""
        var title = ""
        var updatedAtMs: Int64 = 0

        var currentUser = ""
        var currentAssistant: [String] = []
        var currentTools: [String] = []
        var currentTs: Int64 = 0

        func flush() {
            let assistantJoined = currentAssistant.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentUser.isEmpty || !assistantJoined.isEmpty || !currentTools.isEmpty else { return }
            let cappedTools: [String]
            if tool == "antigravity" && currentTools.count > 40 {
                cappedTools = Array(currentTools.prefix(40)).map { AISessionSanitizer.sanitize($0, redactSecrets: redactSecrets, maxLines: 4, maxChars: 240) }
                    + ["... (+\(currentTools.count - 40) more)"]
            } else {
                cappedTools = currentTools.map { AISessionSanitizer.sanitize($0, redactSecrets: redactSecrets, maxLines: 4, maxChars: 240) }
            }
            turns.append(CanonicalTurn(
                turnIndex: startTurnIndex + turns.count,
                timestampMs: currentTs > 0 ? currentTs : (updatedAtMs > 0 ? updatedAtMs : fallbackTs),
                userText: AISessionSanitizer.sanitize(currentUser, redactSecrets: redactSecrets),
                assistantText: AISessionSanitizer.sanitize(assistantJoined, redactSecrets: redactSecrets),
                toolSummary: cappedTools
            ))
            currentUser = ""
            currentAssistant.removeAll(keepingCapacity: true)
            currentTools.removeAll(keepingCapacity: true)
        }

        switch tool {
        case "antigravity":
            for obj in objects {
                let ts = Self.parseTimestampMs(obj["timestamp_ms"] ?? obj["timestamp"] ?? obj["ts"] ?? obj["created_at"])
                if ts > updatedAtMs { updatedAtMs = ts }
                if let cwd = obj["cwd"] as? String ?? obj["workspace"] as? String ?? obj["project_path"] as? String,
                   projectPath.isEmpty, !cwd.isEmpty { projectPath = cwd }
                if let branch = obj["git_branch"] as? String ?? obj["branch"] as? String,
                   gitBranch.isEmpty, !branch.isEmpty { gitBranch = branch }
                if let model = obj["model"] as? String, !model.isEmpty { models.insert(model) }
                if let t = obj["title"] as? String, title.isEmpty, !t.isEmpty { title = t }

                let rawRole = ((obj["role"] as? String) ?? "").lowercased()
                let rawType = ((obj["type"] as? String) ?? "").lowercased()
                let rawSource = ((obj["source"] as? String) ?? "").lowercased()
                if rawType == "system_message" || rawSource == "system" || rawSource == "system_sdk" {
                    if projectPath.isEmpty,
                       let sysContent = obj["content"] as? String,
                       let extracted = Self.extractAntigravityWorkspacePath(from: sysContent) {
                        projectPath = extracted
                    }
                    continue
                }
                if rawType == "generic" { continue }
                let role = !rawRole.isEmpty ? rawRole : (!rawType.isEmpty ? rawType : ((obj["sender"] as? String) ?? "").lowercased())
                let rawContent = Self.extractTextContent(obj["content"] ?? obj["text"] ?? obj["message"])

                if role == "user" || role == "human" || role == "user_message" || role == "user_input" {
                    let cleaned = AISessionSanitizer.cleanAntigravityUserInput(rawContent)
                    if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty { flush() }
                    currentUser = cleaned
                    currentTs = ts
                    if title.isEmpty && !cleaned.isEmpty { title = AISessionSanitizer.previewText(cleaned, maxChars: 80) }
                } else if role == "assistant" || role == "model" || role == "assistant_message" || role == "planner_response" {
                    if !rawContent.isEmpty { currentAssistant.append(rawContent) }
                    if currentTs == 0 { currentTs = ts }
                    Self.extractToolCalls(from: obj, into: &currentTools, files: &files, cwdFallback: &projectPath)
                } else if role == "tool" || role == "tool_call" || role == "tool_result" {
                    let name = (obj["tool_name"] as? String) ?? (obj["name"] as? String) ?? "tool"
                    currentTools.append(Self.compactToolSummary(name: name, args: obj["arguments"] ?? obj["args"] ?? obj["input"], files: &files, cwdFallback: &projectPath))
                }
            }
        case "codex":
            var sawResponseItemMessage = false
            var lastEventUser = ""
            var lastEventAssistant = ""
            for obj in objects {
                let ts = Self.parseTimestampMs(obj["timestamp_ms"] ?? obj["timestamp"] ?? obj["ts"])
                if ts > updatedAtMs { updatedAtMs = ts }
                let entryType = ((obj["type"] as? String) ?? "").lowercased()
                let payload = obj["payload"] as? [String: Any] ?? obj
                if entryType == "session_meta" || entryType == "session" {
                    if let cwd = payload["cwd"] as? String, !cwd.isEmpty { projectPath = cwd }
                    if let git = payload["git"] as? [String: Any], let branch = git["branch"] as? String, !branch.isEmpty { gitBranch = branch }
                    if let model = payload["model"] as? String, !model.isEmpty { models.insert(model) }
                    continue
                }
                if entryType == "turn_context" {
                    if let cwd = payload["cwd"] as? String, projectPath.isEmpty, !cwd.isEmpty { projectPath = cwd }
                    if let model = payload["model"] as? String, !model.isEmpty { models.insert(model) }
                    continue
                }
                if let model = payload["model"] as? String, !model.isEmpty { models.insert(model) }
                let payloadType = ((payload["type"] as? String) ?? entryType).lowercased()
                let role = ((payload["role"] as? String) ?? "").lowercased()
                if payloadType == "function_call" || payloadType == "local_shell_call" || payloadType == "custom_tool_call" {
                    let name = (payload["name"] as? String) ?? payloadType
                    currentTools.append(Self.compactToolSummary(name: name, args: payload["arguments"] ?? payload["action"] ?? payload["input"], files: &files))
                    continue
                }
                if entryType == "event_msg" && (payloadType == "user_message" || payloadType == "agent_message") {
                    if sawResponseItemMessage { continue }
                    let text = Self.stripCodexBoilerplate(payload["content"] ?? payload["message"] ?? payload["text"])
                    guard !text.isEmpty else { continue }
                    if payloadType == "user_message" {
                        if text == lastEventUser { continue }
                        lastEventUser = text
                        if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty { flush() }
                        currentUser = text
                        currentTs = ts
                        if title.isEmpty { title = AISessionSanitizer.previewText(text, maxChars: 80) }
                    } else {
                        if text == lastEventAssistant { continue }
                        lastEventAssistant = text
                        currentAssistant.append(text)
                        if currentTs == 0 { currentTs = ts }
                    }
                    continue
                }
                if role == "user" || payloadType == "user_message" {
                    if entryType == "response_item" { sawResponseItemMessage = true }
                    let text = Self.stripCodexBoilerplate(payload["content"] ?? payload["message"] ?? payload["text"])
                    if !text.isEmpty {
                        if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty { flush() }
                        currentUser = text
                        currentTs = ts
                        if title.isEmpty { title = AISessionSanitizer.previewText(text, maxChars: 80) }
                    }
                } else if role == "assistant" || payloadType == "agent_message" {
                    if entryType == "response_item" { sawResponseItemMessage = true }
                    let text = Self.stripCodexBoilerplate(payload["content"] ?? payload["message"] ?? payload["text"])
                    if !text.isEmpty { currentAssistant.append(text) }
                    if currentTs == 0 { currentTs = ts }
                }
            }
        default: // claude, pi
            for obj in objects {
                if let cwd = obj["cwd"] as? String, projectPath.isEmpty, !cwd.isEmpty { projectPath = cwd }
                if let branch = obj["gitBranch"] as? String ?? obj["git_branch"] as? String, gitBranch.isEmpty, !branch.isEmpty { gitBranch = branch }
                if let summaryTitle = obj["summary"] as? String, title.isEmpty, !summaryTitle.isEmpty { title = summaryTitle }
                let ts = Self.parseTimestampMs(obj["timestamp"] ?? obj["ts"])
                if ts > updatedAtMs { updatedAtMs = ts }
                let entryType = ((obj["type"] as? String) ?? "").lowercased()
                let message = obj["message"] as? [String: Any]
                let role = ((message?["role"] as? String) ?? (obj["role"] as? String) ?? entryType).lowercased()
                if let model = (message?["model"] as? String) ?? (obj["model"] as? String), !model.isEmpty { models.insert(model) }
                let contentSource = message?["content"] ?? obj["content"] ?? obj["text"]
                if role == "user" || role == "human" {
                    let text = Self.extractTextContent(contentSource)
                    if !text.isEmpty {
                        if !currentUser.isEmpty || !currentAssistant.isEmpty || !currentTools.isEmpty { flush() }
                        currentUser = text
                        currentTs = ts
                        if title.isEmpty { title = AISessionSanitizer.previewText(text, maxChars: 80) }
                    }
                } else if role == "assistant" {
                    let (text, tools) = Self.extractRichAssistantContent(contentSource, files: &files)
                    if !text.isEmpty { currentAssistant.append(text) }
                    currentTools.append(contentsOf: tools)
                    if currentTs == 0 { currentTs = ts }
                }
            }
        }
        flush()
        return (turns, updatedAtMs, models, files, title, gitBranch, projectPath)
    }

    private func findAntigravityTranscripts(dirtyFilter: DirtyPathFilter?) -> [PrefetchedFile] {
        let fm = FileManager.default
        let brainPath = AISessionFileWatcher.canonicalPath(antigravityBrainDir.path)
        guard fm.fileExists(atPath: brainPath) else { return [] }

        // Fast path: if dirtyFilter only contains specific files under brainDir (no whole-dir dirty), check them directly.
        if let dirtyFilter,
           !dirtyFilter.dirtyDirs.contains(where: { $0 == brainPath || brainPath.hasPrefix($0 + "/") }) {
            var convIDs = Set<String>()
            let prefix = brainPath + "/"
            for file in dirtyFilter.exactFiles where file.hasPrefix(prefix) {
                let rel = file.dropFirst(prefix.count)
                if let slash = rel.firstIndex(of: "/") {
                    convIDs.insert(String(rel[..<slash]))
                }
            }
            for dir in dirtyFilter.dirtyDirs where dir.hasPrefix(prefix) {
                let rel = dir.dropFirst(prefix.count)
                if let slash = rel.firstIndex(of: "/") {
                    convIDs.insert(String(rel[..<slash]))
                } else if !rel.isEmpty {
                    convIDs.insert(String(rel))
                }
            }
            var found: [PrefetchedFile] = []
            for convID in convIDs where !convID.hasPrefix(".") {
                let transcript = antigravityBrainDir
                    .appendingPathComponent(convID, isDirectory: true)
                    .appendingPathComponent(".system_generated/logs/transcript.jsonl")
                if let vals = try? transcript.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                   vals.isRegularFile == true {
                    let mtimeMs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                    let size = Int64(vals.fileSize ?? 0)
                    found.append(PrefetchedFile(url: transcript, mtimeMs: mtimeMs, sizeBytes: size))
                }
            }
            return found
        }

        // Standard Layer 2 lookup: enumerate 1-level subdirs only; never recurse into scratch/artifacts/screenshots.
        guard let children = try? fm.contentsOfDirectory(
            at: antigravityBrainDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found: [PrefetchedFile] = []
        for child in children {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let transcript = child.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if let vals = try? transcript.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
               vals.isRegularFile == true {
                let mtimeMs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                let size = Int64(vals.fileSize ?? 0)
                found.append(PrefetchedFile(url: transcript, mtimeMs: mtimeMs, sizeBytes: size))
            }
        }
        return found
    }

    private func findAlmaFilesSinglePass(
        in root: URL,
        maxDepth: Int,
        skipDirNames: Set<String>,
        maxJSONBytes: Int64
    ) -> (dbs: [PrefetchedFile], jsonFiles: [PrefetchedFile]) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return ([], []) }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else { return ([], []) }

        var dbs: [PrefetchedFile] = []
        var jsonFiles: [PrefetchedFile] = []

        for case let url as URL in enumerator {
            if enumerator.level > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]) else {
                continue
            }
            if !skipDirNames.isEmpty, vals.isDirectory == true, skipDirNames.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            guard vals.isRegularFile == true else { continue }

            let ext = url.pathExtension.lowercased()
            let mtimeMs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
            let size = Int64(vals.fileSize ?? 0)

            if ext == "db" || ext == "sqlite" || ext == "sqlite3" {
                dbs.append(PrefetchedFile(url: url, mtimeMs: mtimeMs, sizeBytes: size))
            } else if ext == "jsonl" || ext == "json" {
                if Self.almaIgnoredJSONNames.contains(url.lastPathComponent.lowercased()) {
                    continue
                }
                if ext == "json" && size > maxJSONBytes {
                    continue
                }
                jsonFiles.append(PrefetchedFile(url: url, mtimeMs: mtimeMs, sizeBytes: size))
            }
        }
        return (dbs, jsonFiles)
    }

    private func findFiles(in root: URL, maxDepth: Int, skipDirNames: Set<String> = [], predicate: (URL) -> Bool) -> [URL] {
        findFilesWithMeta(in: root, maxDepth: maxDepth, skipDirNames: skipDirNames, predicate: predicate).map(\.url)
    }

    private func findFilesWithMeta(in root: URL, maxDepth: Int, skipDirNames: Set<String> = [], predicate: (URL) -> Bool) -> [PrefetchedFile] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        var found: [PrefetchedFile] = []
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }

        for case let url as URL in enumerator {
            if enumerator.level > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]) else {
                continue
            }
            if !skipDirNames.isEmpty, vals.isDirectory == true, skipDirNames.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            if vals.isRegularFile == true, predicate(url) {
                let mtimeMs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                let size = Int64(vals.fileSize ?? 0)
                found.append(PrefetchedFile(url: url, mtimeMs: mtimeMs, sizeBytes: size))
            }
        }
        return found
    }

    private func readLines(at url: URL) -> [String]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map(String.init)
    }

    private func parseJSONObject(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path.lowercased()
    }

    private static func fileMtimeMs(_ url: URL) -> Int64 {
        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
            return Int64(Date().timeIntervalSince1970 * 1000)
        }
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    private static func normalizeEpochMs(_ raw: Double) -> Int64 {
        guard raw > 0 else { return 0 }
        if raw > 100_000_000_000_000_000 { // nanoseconds
            return Int64(raw / 1_000_000)
        }
        if raw > 100_000_000_000_000 { // microseconds
            return Int64(raw / 1_000)
        }
        if raw > 10_000_000_000 { // milliseconds
            return Int64(raw)
        }
        return Int64(raw * 1000) // seconds
    }

    static func parseTimestampMs(_ value: Any?) -> Int64 {
        guard let value else { return 0 }
        if let n = value as? Int64 { return normalizeEpochMs(Double(n)) }
        if let n = value as? Int { return normalizeEpochMs(Double(n)) }
        if let d = value as? Double { return normalizeEpochMs(d) }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return 0 }
            if let num = Double(trimmed), num > 0 {
                return normalizeEpochMs(num)
            }
            if let dt = isoFracFormatter.withLock({ $0.date(from: trimmed) }) {
                return Int64(dt.timeIntervalSince1970 * 1000)
            }
            if let dt = isoFormatter.withLock({ $0.date(from: trimmed) }) {
                return Int64(dt.timeIntervalSince1970 * 1000)
            }
            if let dt = sqliteDateFormatter.withLock({ $0.date(from: trimmed) }) {
                return Int64(dt.timeIntervalSince1970 * 1000)
            }
        }
        return 0
    }

    private static func extractAntigravityWorkspacePath(from content: String) -> String? {
        guard let range = content.range(of: "Active Workspaces:") else { return nil }
        let tail = content[range.upperBound...]
        for rawLine in tail.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("- /") {
                let path = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { return path }
            } else if !line.hasPrefix("-") {
                break
            }
        }
        return nil
    }

    private static func extractNativeThreadID(from raw: String) -> String? {
        guard let range = raw.range(of: "native-thread:") else { return nil }
        let suffix = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let decoded = suffix.removingPercentEncoding ?? suffix
        guard !decoded.isEmpty else { return nil }
        let lower = decoded.lowercased()
        if lower.hasPrefix("pending") { return nil }
        return decoded
    }

    private static func isCodexBoilerplate(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        return codexBoilerplatePrefixes.contains { lower.hasPrefix($0) }
    }

    private static func stripCodexBoilerplate(_ raw: Any?) -> String {
        guard let raw else { return "" }
        if let s = raw as? String {
            return isCodexBoilerplate(s) ? "" : s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let arr = raw as? [[String: Any]] {
            let kept = arr.compactMap { item -> String? in
                if let type = item["type"] as? String, type == "tool_use" || type == "tool_result" {
                    return nil
                }
                guard let text = (item["text"] as? String) ?? (item["content"] as? String) else { return nil }
                return isCodexBoilerplate(text) ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let fallback = extractTextContent(raw)
        return isCodexBoilerplate(fallback) ? "" : fallback.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractTextContent(_ raw: Any?) -> String {
        guard let raw else { return "" }
        if let s = raw as? String { return s }
        if let arr = raw as? [[String: Any]] {
            return arr.compactMap { item -> String? in
                if let type = item["type"] as? String, type == "tool_use" || type == "tool_result" {
                    return nil
                }
                return (item["text"] as? String) ?? (item["content"] as? String)
            }.joined(separator: "\n")
        }
        if let dict = raw as? [String: Any] {
            if let text = dict["text"] as? String { return text }
            if let content = dict["content"] { return extractTextContent(content) }
        }
        return ""
    }

    private static func extractRichAssistantContent(_ raw: Any?, files: inout Set<String>) -> (text: String, tools: [String]) {
        guard let raw else { return ("", []) }
        if let s = raw as? String { return (s, []) }
        guard let arr = raw as? [[String: Any]] else {
            return (extractTextContent(raw), [])
        }
        var texts: [String] = []
        var tools: [String] = []
        for item in arr {
            let type = ((item["type"] as? String) ?? "").lowercased()
            if type == "reasoning" || type == "step-start" || type == "step-finish" {
                continue
            }
            if (type == "text" || type.isEmpty), let text = item["text"] as? String, !text.isEmpty {
                texts.append(text)
            } else if type == "tool_use" || type == "tool_call" || type.hasPrefix("tool-") {
                let rawName = (item["toolName"] as? String) ?? (item["name"] as? String) ?? type
                let name = AISessionSanitizer.previewText(rawName, maxChars: 60)
                tools.append(compactToolSummary(name: name, args: item["input"] ?? item["arguments"] ?? item["args"], files: &files))
            }
        }
        return (texts.joined(separator: "\n"), tools)
    }

    private static func extractToolCalls(from obj: [String: Any], into tools: inout [String], files: inout Set<String>) {
        var dummy = ""
        extractToolCalls(from: obj, into: &tools, files: &files, cwdFallback: &dummy)
    }

    private static func extractToolCalls(from obj: [String: Any], into tools: inout [String], files: inout Set<String>, cwdFallback: inout String) {
        if let calls = obj["tool_calls"] as? [[String: Any]] {
            for call in calls {
                let fn = call["function"] as? [String: Any]
                let name = (fn?["name"] as? String) ?? (call["name"] as? String) ?? "tool"
                let args = fn?["arguments"] ?? call["arguments"] ?? call["args"] ?? call["input"]
                tools.append(compactToolSummary(name: name, args: args, files: &files, cwdFallback: &cwdFallback))
            }
        }
    }

    private static func compactToolSummary(name: String, args: Any?, files: inout Set<String>) -> String {
        var dummy = ""
        return compactToolSummary(name: name, args: args, files: &files, cwdFallback: &dummy)
    }

    private static func compactToolSummary(name: String, args: Any?, files: inout Set<String>, cwdFallback: inout String) -> String {
        let lowerName = name.lowercased()
        var detail = ""
        let dict: [String: Any]?
        if let d = args as? [String: Any] {
            dict = d
        } else if let s = args as? String, let data = s.data(using: .utf8),
                  let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            dict = d
        } else {
            dict = nil
        }

        if let dict {
            if cwdFallback.isEmpty {
                for cwdKey in ["cwd", "Cwd"] {
                    if let rawCwd = dict[cwdKey] as? String {
                        let cleaned = AISessionSanitizer.unquoteJSONString(rawCwd)
                        if cleaned.hasPrefix("/") {
                            cwdFallback = cleaned
                            break
                        }
                    }
                }
            }
            for key in ["file_path", "path", "Path", "TargetFile", "AbsolutePath", "file"] {
                if let rawPath = dict[key] as? String {
                    let p = AISessionSanitizer.unquoteJSONString(rawPath)
                    if !p.isEmpty {
                        files.insert(p)
                        detail = p
                        break
                    }
                }
            }
            if detail.isEmpty {
                for key in ["command", "CommandLine", "cmd", "query", "pattern"] {
                    if let rawCmd = dict[key] as? String {
                        let c = AISessionSanitizer.unquoteJSONString(rawCmd)
                        if !c.isEmpty {
                            detail = AISessionSanitizer.previewText(c, maxChars: 80)
                            break
                        }
                    }
                }
            }
        } else if let raw = args as? String {
            let s = AISessionSanitizer.unquoteJSONString(raw)
            if !s.isEmpty {
                detail = AISessionSanitizer.previewText(s, maxChars: 80)
            }
        }

        if detail.isEmpty { return lowerName }
        return "\(lowerName) \(detail)"
    }

    private static func pairMessagesIntoTurns(
        _ messages: [(role: String, text: String, ts: Int64, toolSummary: [String])],
        redactSecrets: Bool
    ) -> [CanonicalTurn] {
        var turns: [CanonicalTurn] = []
        var curUser = ""
        var curAssistant: [String] = []
        var curTools: [String] = []
        var curTs: Int64 = 0

        func flush() {
            let assistant = curAssistant.joined(separator: "\n\n")
            guard !curUser.isEmpty || !assistant.isEmpty || !curTools.isEmpty else { return }
            turns.append(CanonicalTurn(
                turnIndex: turns.count + 1,
                timestampMs: curTs,
                userText: AISessionSanitizer.sanitize(curUser, redactSecrets: redactSecrets),
                assistantText: AISessionSanitizer.sanitize(assistant, redactSecrets: redactSecrets),
                toolSummary: curTools
            ))
            curUser = ""
            curAssistant.removeAll(keepingCapacity: true)
            curTools.removeAll(keepingCapacity: true)
        }

        for m in messages {
            let role = m.role.lowercased()
            if role == "user" || role == "human" {
                if !curUser.isEmpty || !curAssistant.isEmpty || !curTools.isEmpty { flush() }
                curUser = m.text
                curTs = m.ts
                curTools.append(contentsOf: m.toolSummary)
            } else {
                if !m.text.isEmpty { curAssistant.append(m.text) }
                curTools.append(contentsOf: m.toolSummary)
                if curTs == 0 { curTs = m.ts }
            }
        }
        flush()
        return turns
    }

    private static func extractVSCodeSessions(
        from json: Any,
        key: String,
        nodeID: String,
        nodeName: String,
        platform: String,
        tool: String,
        fallbackTs: Int64,
        redactSecrets: Bool
    ) -> [CanonicalSession] {
        var out: [CanonicalSession] = []
        let dict = json as? [String: Any]
        let list: [[String: Any]]
        if let tabs = dict?["tabs"] as? [[String: Any]] {
            list = tabs
        } else if let composers = dict?["allComposers"] as? [[String: Any]] {
            list = composers
        } else if let arr = json as? [[String: Any]] {
            list = arr
        } else {
            return []
        }

        for (index, item) in list.enumerated() {
            let rawID = (item["composerId"] as? String) ?? (item["tabId"] as? String) ?? (item["id"] as? String) ?? "\(key)-\(index)"
            let title = (item["name"] as? String) ?? (item["chatTitle"] as? String) ?? (item["title"] as? String) ?? ""
            let ts = parseTimestampMs(item["lastUpdatedAt"] ?? item["createdAt"] ?? item["timestamp"])
            var msgs: [(role: String, text: String, ts: Int64, toolSummary: [String])] = []

            if let bubbles = (item["bubbles"] as? [[String: Any]]) ?? (item["conversation"] as? [[String: Any]]) {
                for b in bubbles {
                    let role = ((b["type"] as? String) ?? (b["role"] as? String) ?? "user").lowercased()
                    let text = extractTextContent(b["text"] ?? b["content"])
                    let bubbleTs = parseTimestampMs(b["timestamp_ms"] ?? b["timestamp"] ?? b["createdAt"])
                    if !text.isEmpty { msgs.append((role, text, bubbleTs > 0 ? bubbleTs : ts, [])) }
                }
            } else if let text = item["text"] as? String, !text.isEmpty {
                msgs.append(("user", text, ts, []))
            }

            let turns = pairMessagesIntoTurns(msgs, redactSecrets: redactSecrets)
            guard !turns.isEmpty || !title.isEmpty else { continue }
            let effTs = ts > 0 ? ts : fallbackTs
            out.append(AISessionSanitizer.sanitizeSession(CanonicalSession(
                globalID: "\(nodeID):\(tool):\(rawID)",
                rawSessionID: rawID,
                nodeID: nodeID,
                nodeName: nodeName,
                platform: platform,
                tool: tool,
                title: title.isEmpty ? rawID : title,
                startedAtMs: effTs,
                updatedAtMs: effTs,
                turns: turns
            ), redactSecrets: redactSecrets))
        }
        return out
    }
}

// MARK: - Orchestrator Deduplicator

enum AISessionDeduplicator {
    private static let orchestratorTools: Set<String> = ["t3code", "alma"]
    private static let runnerTools: Set<String> = ["codex", "claude", "antigravity"]

    /// Merges orchestrator sessions (`t3code`/`alma`) with underlying runner sessions (`codex`/`claude`/`antigravity`)
    /// on the same `nodeID` via explicit child session ID OR `(normalizedProjectPath, firstPromptHash, |ΔstartedAtMs| <= 15_000)`.
    static func deduplicate(_ sessions: [CanonicalSession]) -> [CanonicalSession] {
        deduplicateWithAbsorbed(sessions).sessions
    }

    static func deduplicateWithAbsorbed(_ sessions: [CanonicalSession]) -> (sessions: [CanonicalSession], absorbedGlobalIDs: Set<String>) {
        guard sessions.count > 1 else {
            let cleaned = sessions.map { session -> CanonicalSession in
                var copy = session
                if let baseID = stripChildHint(from: copy.rawSessionID) {
                    copy.rawSessionID = baseID
                }
                return copy
            }
            return (cleaned, [])
        }

        var orchestrators: [CanonicalSession] = []
        var runners: [CanonicalSession] = []
        var others: [CanonicalSession] = []

        for s in sessions {
            if orchestratorTools.contains(s.tool) {
                orchestrators.append(s)
            } else if runnerTools.contains(s.tool) {
                runners.append(s)
            } else {
                others.append(s)
            }
        }

        var consumedOrchIndices = Set<Int>()
        var absorbedGlobalIDs = Set<String>()
        var mergedRunners = runners

        for (orchIdx, orch) in orchestrators.enumerated() {
            let explicitChild = extractChildHint(from: orch.rawSessionID)
            let orchProject = AISessionAdapters.normalizePath(orch.projectPath)
            let orchPromptHash = firstPromptHash(of: orch)

            guard let matchIdx = mergedRunners.firstIndex(where: { runner in
                guard runner.nodeID == orch.nodeID else { return false }
                if let explicitChild, !explicitChild.isEmpty {
                    if runner.rawSessionID == explicitChild || runner.globalID == explicitChild {
                        return true
                    }
                }
                let runnerProject = AISessionAdapters.normalizePath(runner.projectPath)
                let runnerPromptHash = firstPromptHash(of: runner)
                guard !orchProject.isEmpty, orchProject == runnerProject,
                      !orchPromptHash.isEmpty, orchPromptHash == runnerPromptHash else {
                    return false
                }
                return abs(orch.startedAtMs - runner.startedAtMs) <= 15_000
            }) else {
                continue
            }

            consumedOrchIndices.insert(orchIdx)
            absorbedGlobalIDs.insert(orch.globalID)
            mergedRunners[matchIdx] = merge(orchestrator: orch, runner: mergedRunners[matchIdx])
        }

        var output = others
        output.append(contentsOf: mergedRunners)
        for (idx, orch) in orchestrators.enumerated() where !consumedOrchIndices.contains(idx) {
            var cleaned = orch
            if let baseID = stripChildHint(from: cleaned.rawSessionID) {
                cleaned.rawSessionID = baseID
            }
            output.append(cleaned)
        }
        return (output, absorbedGlobalIDs)
    }

    private static func merge(orchestrator: CanonicalSession, runner: CanonicalSession) -> CanonicalSession {
        var merged = runner
        merged.viaOrchestrator = orchestrator.tool

        // Keep richer turns
        let orchChars = orchestrator.turns.reduce(0) { $0 + $1.userText.count + $1.assistantText.count }
        let runnerChars = runner.turns.reduce(0) { $0 + $1.userText.count + $1.assistantText.count }
        if orchestrator.turns.count > runner.turns.count || (orchestrator.turns.count == runner.turns.count && orchChars > runnerChars) {
            merged.turns = orchestrator.turns
            merged.turnCount = max(orchestrator.turnCount, orchestrator.turns.count)
        } else {
            merged.turnCount = max(runner.turnCount, runner.turns.count)
        }

        // Prefer orchestrator title when non-empty
        let orchTitle = orchestrator.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !orchTitle.isEmpty {
            merged.title = orchTitle
        }

        merged.touchedFiles = Array(Set(runner.touchedFiles).union(orchestrator.touchedFiles)).sorted()
        merged.models = Array(Set(runner.models).union(orchestrator.models)).sorted()
        if merged.gitBranch.isEmpty { merged.gitBranch = orchestrator.gitBranch }
        if merged.startedAtMs == 0 || (orchestrator.startedAtMs > 0 && orchestrator.startedAtMs < merged.startedAtMs) {
            merged.startedAtMs = orchestrator.startedAtMs
        }
        merged.updatedAtMs = max(runner.updatedAtMs, orchestrator.updatedAtMs)
        return merged
    }

    private static func extractChildHint(from rawID: String) -> String? {
        guard let range = rawID.range(of: "|child:") else { return nil }
        return String(rawID[range.upperBound...])
    }

    private static func stripChildHint(from rawID: String) -> String? {
        guard let range = rawID.range(of: "|child:") else { return nil }
        return String(rawID[..<range.lowerBound])
    }

    static func reconcileIncremental(
        scanned: [CanonicalSession],
        existingCandidates: [AISessionDedupCandidate]
    ) -> (
        sessionsToUpsert: [CanonicalSession],
        absorbedGlobalIDs: Set<String>,
        orchestratorTagsToUpdate: [(globalID: String, viaOrchestrator: String)]
    ) {
        var orchestrators: [CanonicalSession] = []
        var runners: [CanonicalSession] = []
        var others: [CanonicalSession] = []

        for s in scanned {
            if orchestratorTools.contains(s.tool) {
                orchestrators.append(s)
            } else if runnerTools.contains(s.tool) {
                runners.append(s)
            } else {
                others.append(s)
            }
        }

        let existingRunners = existingCandidates.filter { runnerTools.contains($0.tool) }
        let existingOrchs = existingCandidates.filter { orchestratorTools.contains($0.tool) }

        var consumedOrchIndices = Set<Int>()
        var absorbedGlobalIDs = Set<String>()
        var tagUpdates: [(globalID: String, viaOrchestrator: String)] = []
        var seenTagUpdateIDs = Set<String>()
        var mergedRunners = runners

        for (orchIdx, orch) in orchestrators.enumerated() {
            let explicitChild = extractChildHint(from: orch.rawSessionID)
            let orchProject = AISessionAdapters.normalizePath(orch.projectPath)
            let orchPromptHash = firstPromptHash(of: orch)

            // 1. Try matching against runners in the current scanned batch.
            if let matchIdx = mergedRunners.firstIndex(where: { runner in
                guard runner.nodeID == orch.nodeID else { return false }
                if let explicitChild, !explicitChild.isEmpty {
                    if runner.rawSessionID == explicitChild || runner.globalID == explicitChild {
                        return true
                    }
                }
                let runnerProject = AISessionAdapters.normalizePath(runner.projectPath)
                let runnerPromptHash = firstPromptHash(of: runner)
                guard !orchProject.isEmpty, orchProject == runnerProject,
                      !orchPromptHash.isEmpty, orchPromptHash == runnerPromptHash else {
                    return false
                }
                return abs(orch.startedAtMs - runner.startedAtMs) <= 15_000
            }) {
                consumedOrchIndices.insert(orchIdx)
                absorbedGlobalIDs.insert(orch.globalID)
                mergedRunners[matchIdx] = merge(orchestrator: orch, runner: mergedRunners[matchIdx])
                continue
            }

            // 2. Otherwise try matching against existing runner candidates in the store (no turn loading).
            if let matchedCandidate = existingRunners.first(where: { cand in
                guard cand.nodeID == orch.nodeID else { return false }
                if let explicitChild, !explicitChild.isEmpty {
                    if cand.rawSessionID == explicitChild || cand.globalID == explicitChild {
                        return true
                    }
                }
                let candProject = AISessionAdapters.normalizePath(cand.projectPath)
                let candPromptHash = firstPromptHash(ofText: cand.firstUserText)
                guard !orchProject.isEmpty, orchProject == candProject,
                      !orchPromptHash.isEmpty, orchPromptHash == candPromptHash else {
                    return false
                }
                return abs(orch.startedAtMs - cand.startedAtMs) <= 15_000
            }) {
                consumedOrchIndices.insert(orchIdx)
                absorbedGlobalIDs.insert(orch.globalID)
                if matchedCandidate.viaOrchestrator != orch.tool,
                   seenTagUpdateIDs.insert(matchedCandidate.globalID).inserted {
                    tagUpdates.append((globalID: matchedCandidate.globalID, viaOrchestrator: orch.tool))
                }
            }
        }

        // 3. Match newly scanned runners (without orchestrator tag yet) against existing orchestrator candidates.
        for i in mergedRunners.indices where mergedRunners[i].viaOrchestrator == nil {
            let runner = mergedRunners[i]
            let runnerProject = AISessionAdapters.normalizePath(runner.projectPath)
            let runnerPromptHash = firstPromptHash(of: runner)
            guard !runnerProject.isEmpty, !runnerPromptHash.isEmpty else { continue }
            if let matchedOrch = existingOrchs.first(where: { orch in
                guard orch.nodeID == runner.nodeID else { return false }
                let orchProject = AISessionAdapters.normalizePath(orch.projectPath)
                let orchPromptHash = firstPromptHash(ofText: orch.firstUserText)
                guard !orchProject.isEmpty, orchProject == runnerProject,
                      !orchPromptHash.isEmpty, orchPromptHash == runnerPromptHash else {
                    return false
                }
                return abs(orch.startedAtMs - runner.startedAtMs) <= 15_000
            }) {
                mergedRunners[i].viaOrchestrator = matchedOrch.tool
                absorbedGlobalIDs.insert(matchedOrch.globalID)
            }
        }

        var output = others
        output.append(contentsOf: mergedRunners)
        for (idx, orch) in orchestrators.enumerated() where !consumedOrchIndices.contains(idx) {
            var cleaned = orch
            if let baseID = stripChildHint(from: cleaned.rawSessionID) {
                cleaned.rawSessionID = baseID
            }
            output.append(cleaned)
        }
        return (output, absorbedGlobalIDs, tagUpdates)
    }

    private static func firstPromptHash(of session: CanonicalSession) -> String {
        guard let firstUser = session.turns.first(where: { !$0.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.userText else {
            return ""
        }
        return firstPromptHash(ofText: firstUser)
    }

    private static func firstPromptHash(ofText text: String) -> String {
        let normalized = text
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !normalized.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
