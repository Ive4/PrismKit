// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import Network
import SQLite3
import Testing
@testable import PrismKit

struct AISessionComprehensiveTests {
    private func makeTempDir(_ name: String = UUID().uuidString) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prism-aisessions-comp-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func createSQLite(at url: URL, sql: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "Fixture", code: -1)
        }
        defer { sqlite3_close_v2(db) }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "sqlite error"
            if let err { sqlite3_free(err) }
            throw NSError(domain: "Fixture", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    // MARK: - 1. Sanitizer & Cleaners

    @Test func sanitizerHandlesAllSecretTypesPEMAndCleaners() {
        let sample = """
        bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.abcdefgh
        google=AIzaSyA123456789012345678901234567890123
        gitlab=glpat-1234567890abcdefghij
        hf=hf_1234567890abcdefghij123
        npm=npm_1234567890abcdefghij123
        secret=base64/token+value==12345
        -----BEGIN RSA PRIVATE KEY-----
        MIIEowIBAAKCAQEA0123456789abcdef
        -----END RSA PRIVATE KEY-----
        """
        let out = AISessionSanitizer.sanitize(sample, redactSecrets: true)
        #expect(out.contains("Bearer ***REDACTED***"))
        #expect(out.contains("AIza***REDACTED***"))
        #expect(out.contains("glpat-***REDACTED***"))
        #expect(out.contains("hf_***REDACTED***"))
        #expect(out.contains("npm_***REDACTED***"))
        #expect(out.contains("secret=***REDACTED***"))
        #expect(out.contains("[PRIVATE KEY ***REDACTED***]"))
        #expect(!out.contains("MIIEowIBAAKCAQEA"))
        #expect(!out.contains("SyA1234567890"))

        let wrapped = """
        <USER_REQUEST>
        修复 AI 会话全部 bug
        </USER_REQUEST>
        <ADDITIONAL_METADATA>
        The current local time is: 2026-12-29T09:00:00+08:00.
        </ADDITIONAL_METADATA>
        <USER_SETTINGS_CHANGE>
        model switched
        </USER_SETTINGS_CHANGE>
        """
        #expect(AISessionSanitizer.cleanAntigravityUserInput(wrapped) == "修复 AI 会话全部 bug")
        #expect(AISessionSanitizer.unquoteJSONString(#""/Users/dev/PrismKit""#) == "/Users/dev/PrismKit")
        #expect(AISessionSanitizer.unquoteJSONString("/Users/dev/Plain") == "/Users/dev/Plain")
    }

    // MARK: - 2. Real-World Adapters

    @Test func realWorldAntigravityT3V2AlmaCodexCursorAiderCustomAndExclusion() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default

        // 1. Antigravity: <USER_REQUEST>, Active Workspaces, JSON-quoted Path, tool-only ghost skipped
        let agGood = home.appendingPathComponent(".gemini/antigravity/brain/ag-good/.system_generated/logs/transcript.jsonl")
        try fm.createDirectory(at: agGood.deletingLastPathComponent(), withIntermediateDirectories: true)
        let agGoodText = [
            #"{"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-28T08:00:00Z","content":"<USER_REQUEST>\n实现跨设备同步\n</USER_REQUEST>\n<ADDITIONAL_METADATA>time</ADDITIONAL_METADATA>"}"#,
            #"{"type":"SYSTEM_MESSAGE","source":"SYSTEM_SDK","created_at":"2026-12-28T08:00:01Z","content":"Active Workspaces:\n- /Users/dev/PrismKit\n"}"#,
            #"{"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-28T08:00:05Z","model":"gemini-neon","content":"已完成实现","tool_calls":[{"name":"read_file","args":{"Path":"\"/Users/dev/PrismKit/Sources/A.swift\""}}]}"#,
        ].joined(separator: "\n")
        try agGoodText.write(to: agGood, atomically: true, encoding: .utf8)

        let agGhost = home.appendingPathComponent(".gemini/antigravity/brain/ag-ghost/.system_generated/logs/transcript.jsonl")
        try fm.createDirectory(at: agGhost.deletingLastPathComponent(), withIntermediateDirectories: true)
        let agGhostText = [
            #"{"type":"SYSTEM_MESSAGE","source":"SYSTEM","created_at":"2026-12-28T08:00:00Z","content":"swarm task"}"#,
            #"{"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-28T08:00:02Z","tool_calls":[{"name":"read_file","args":{"Path":"\"/tmp/x.txt\""}}]}"#,
        ].joined(separator: "\n")
        try agGhostText.write(to: agGhost, atomically: true, encoding: .utf8)

        // 2. Codex: boilerplate stripped + event_msg non-duplication
        let codexFile = home.appendingPathComponent(".codex/sessions/2026/12/rollout-real.jsonl")
        try fm.createDirectory(at: codexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codexText = [
            #"{"type":"session_meta","timestamp_ms":1798444800000,"payload":{"id":"codex-real-1","cwd":"/Users/dev/PrismKit","git":{"branch":"main"},"model":"gpt-5.3-codex"}}"#,
            ##"{"type":"response_item","timestamp_ms":1798444801000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions for repo"},{"type":"input_text","text":"<environment_context>cwd</environment_context>"}]}}"##,
            #"{"type":"response_item","timestamp_ms":1798444802000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"修复搜索排序"}]}}"#,
            #"{"type":"event_msg","timestamp_ms":1798444802100,"payload":{"type":"user_message","message":"修复搜索排序"}}"#,
            #"{"type":"response_item","timestamp_ms":1798444805000,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"已修复 FTS5 排序权重"}]}}"#,
            #"{"type":"event_msg","timestamp_ms":1798444805100,"payload":{"type":"agent_message","message":"已修复 FTS5 排序权重"}}"#,
        ].joined(separator: "\n")
        try codexText.write(to: codexFile, atomically: true, encoding: .utf8)

        // 3. T3 Code v2 schema + junk tables + deleted thread + native provider link to codex-real-1
        let t3DB = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
        try createSQLite(at: t3DB, sql: """
        CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT);
        CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT);
        CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, deleted_at TEXT, payload_json TEXT);
        CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT, role TEXT, created_at TEXT, payload_json TEXT, search_text TEXT);
        CREATE TABLE auth_sessions (session_id TEXT PRIMARY KEY, subject TEXT, client_label TEXT);
        CREATE TABLE orchestration_events (sequence INTEGER PRIMARY KEY, stream_id TEXT, payload_json TEXT);
        INSERT INTO projection_projects VALUES ('p1', '/Users/dev/PrismKit');
        INSERT INTO orchestration_v2_projection_provider_threads VALUES ('provider-thread:provider:codex:native-thread:codex-real-1', 't3-linked', 'codex');
        INSERT INTO orchestration_v2_projection_threads VALUES ('t3-linked', 'p1', 'T3: Search Ranking Fix', '2026-12-28T08:00:02Z', '2026-12-28T08:00:10Z', NULL, '{"modelSelection":{"model":"gpt-5.3-codex"}}');
        INSERT INTO orchestration_v2_projection_threads VALUES ('t3-standalone', 'p1', 'T3 Standalone Thread', '2026-12-28T09:00:00Z', '2026-12-28T09:00:10Z', NULL, '{"modelSelection":{"model":"gemini-4-neon"}}');
        INSERT INTO orchestration_v2_projection_threads VALUES ('t3-deleted', 'p1', 'Deleted Thread', '2026-12-28T09:00:00Z', '2026-12-28T09:00:10Z', '2026-12-28T10:00:00Z', '{}');
        INSERT INTO orchestration_v2_projection_messages VALUES ('m1', 't3-linked', 'user', '2026-12-28T08:00:02Z', '{"role":"user","text":"修复搜索排序"}', NULL);
        INSERT INTO orchestration_v2_projection_messages VALUES ('m2', 't3-standalone', 'user', '2026-12-28T09:00:00Z', '{"role":"user","text":"独立会话内容"}', NULL);
        INSERT INTO orchestration_v2_projection_messages VALUES ('m3', 't3-standalone', 'assistant', '2026-12-28T09:00:05Z', '{"role":"assistant","text":"收到并完成"}', NULL);
        INSERT INTO orchestration_v2_projection_messages VALUES ('m4', 't3-deleted', 'user', '2026-12-28T09:00:00Z', '{"role":"user","text":"should skip"}', NULL);
        INSERT INTO auth_sessions VALUES ('auth-1', 'desktop', 'should ignore');
        """)

        // 4. Alma DB: workspaces join, parts without "type", 0-turn ghost skipped, credentials.json skipped
        let almaDir = home.appendingPathComponent("Library/Application Support/Alma")
        let almaDB = almaDir.appendingPathComponent("chat_threads.db")
        try createSQLite(at: almaDB, sql: """
        CREATE TABLE workspaces (id TEXT PRIMARY KEY, path TEXT, worktree_branch TEXT);
        CREATE TABLE chat_threads (id TEXT PRIMARY KEY, title TEXT, workspace_id TEXT, is_incognito INTEGER, created_at TEXT, updated_at TEXT);
        CREATE TABLE chat_messages (id TEXT PRIMARY KEY, thread_id TEXT, message TEXT, timestamp TEXT);
        CREATE TABLE messages_fts (message_id TEXT, thread_id TEXT, content TEXT);
        CREATE TABLE activity_events (id TEXT PRIMARY KEY, session_id TEXT, data TEXT);
        INSERT INTO workspaces VALUES ('ws1', '/Users/dev/AlmaProj', 'feat/alma');
        INSERT INTO chat_threads VALUES ('alma-real', 'Alma Real Chat', 'ws1', 0, '2026-12-28T10:00:00Z', '2026-12-28T10:05:00Z');
        INSERT INTO chat_threads VALUES ('alma-empty', 'general', NULL, 0, '2026-12-28T10:00:00Z', '2026-12-28T10:00:00Z');
        INSERT INTO chat_messages VALUES ('am1', 'alma-real', '{"role":"user","parts":[{"text":"测试无type字段消息"}]}', '2026-12-28T10:00:00Z');
        INSERT INTO chat_messages VALUES ('am2', 'alma-real', '{"role":"assistant","parts":[{"type":"step-start"},{"type":"reasoning","text":"secret thought"},{"type":"tool-ReadVeryLongToolNameThatShouldBePreviewedNicelyWithoutOverflowingAnything","toolCallId":"1","input":{"path":"/tmp/foo.swift"}},{"type":"text","text":"Alma 最终回答"}]}', '2026-12-28T10:01:00Z');
        INSERT INTO messages_fts VALUES ('am1', 'alma-real', 'duplicate fts row');
        """)
        let credsFile = almaDir.appendingPathComponent("credentials.json")
        try #"{"id":"creds","messages":[{"role":"user","text":"top secret"}]}"#.write(to: credsFile, atomically: true, encoding: .utf8)

        // 5. Cursor state.vscdb with `conversation` key
        let cursorDB = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        let compJSON = #"{"allComposers":[{"composerId":"cur-conv-1","name":"Cursor Conv","conversation":[{"role":"user","text":"Hello Cursor"},{"role":"assistant","text":"Hi there"}]}]}"#
        try createSQLite(at: cursorDB, sql: """
        CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO ItemTable VALUES ('composer.composerData', '\(compJSON.replacingOccurrences(of: "'", with: "''"))');
        """)

        // 6. Aider multiline + custom dir auto-scanned + excluded path boundary check
        let customDir = home.appendingPathComponent("custom-logs")
        let aiderFile = customDir.appendingPathComponent(".aider.chat.history.md")
        try fm.createDirectory(at: customDir, withIntermediateDirectories: true)
        let aiderContent = """
        # aider chat started at 2026-12-28 11:00:00
        #### First line of question
        #### Second line of question
        Here is the assistant answer.
        """
        try aiderContent.write(to: aiderFile, atomically: true, encoding: .utf8)

        let customNote = customDir.appendingPathComponent("custom-chat.md")
        try "Custom note transcript".write(to: customNote, atomically: true, encoding: .utf8)

        // Excluded boundary: `/tmp/secret` must NOT exclude `/tmp/secret-public`
        let excl1 = home.appendingPathComponent(".claude/projects/p1/s-excl.jsonl")
        let excl2 = home.appendingPathComponent(".claude/projects/p2/s-keep.jsonl")
        try fm.createDirectory(at: excl1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: excl2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"type":"user","sessionId":"s-excl","cwd":"/tmp/secret/sub","message":{"role":"user","content":"hidden"}}"#.write(to: excl1, atomically: true, encoding: .utf8)
        try #"{"type":"user","sessionId":"s-keep","cwd":"/tmp/secret-public","message":{"role":"user","content":"visible"}}"#.write(to: excl2, atomically: true, encoding: .utf8)

        var cfg = AISessionConfig()
        cfg.deduplicateOrchestrators = true
        cfg.excludedPathPrefixes = ["/tmp/secret"]
        cfg.customSources = [AISessionCustomSource(name: "Custom", directoryPath: customDir.path, enabled: true)]
        // Notice: "custom" is NOT in defaultEnabledTools — enabled customSource must still scan it!
        #expect(!cfg.enabledTools.contains("custom"))

        let adapters = AISessionAdapters(homeDirectory: home, nodeID: "node-real", nodeName: "mbp")
        let result = adapters.scan(config: cfg, forceFullRescan: true)

        // Antigravity assertions
        let ag = result.sessions.first { $0.tool == "antigravity" }
        #expect(ag?.rawSessionID == "ag-good")
        #expect(ag?.title == "实现跨设备同步")
        #expect(ag?.projectPath == "/Users/dev/PrismKit")
        #expect(ag?.touchedFiles == ["/Users/dev/PrismKit/Sources/A.swift"])
        #expect(result.sessions.filter { $0.tool == "antigravity" }.count == 1)

        // Codex + T3 linked dedup
        let codex = result.sessions.first { $0.tool == "codex" && $0.rawSessionID == "codex-real-1" }
        #expect(codex != nil)
        #expect(codex?.viaOrchestrator == "t3code")
        #expect(codex?.title == "T3: Search Ranking Fix")
        #expect(codex?.turns.count == 1)
        #expect(codex?.turns.first?.userText == "修复搜索排序")

        // T3 standalone (no self-orchestrator badge, modelSelection extracted, deleted skipped)
        let t3s = result.sessions.filter { $0.tool == "t3code" }
        #expect(t3s.count == 1)
        #expect(t3s.first?.rawSessionID == "t3-standalone")
        #expect(t3s.first?.viaOrchestrator == nil)
        #expect(t3s.first?.models == ["gemini-4-neon"])
        #expect(t3s.first?.projectPath == "/Users/dev/PrismKit")

        // Alma (0-turn ghost skipped, credentials skipped, workspace joined, no self-orchestrator badge)
        let almas = result.sessions.filter { $0.tool == "alma" }
        #expect(almas.count == 1)
        #expect(almas.first?.rawSessionID == "alma-real")
        #expect(almas.first?.viaOrchestrator == nil)
        #expect(almas.first?.projectPath == "/Users/dev/AlmaProj")
        #expect(almas.first?.gitBranch == "feat/alma")
        #expect(almas.first?.turns.first?.userText == "测试无type字段消息")
        #expect(almas.first?.turns.first?.assistantText == "Alma 最终回答")

        // Cursor conversation format
        let cursor = result.sessions.first { $0.tool == "cursor" }
        #expect(cursor?.rawSessionID == "cur-conv-1")
        #expect(cursor?.turns.first?.userText == "Hello Cursor")

        // Aider + Custom auto-scanned
        let aider = result.sessions.first { $0.tool == "aider" }
        #expect(aider?.turns.first?.userText.contains("Second line") == true)
        #expect(result.sessions.contains { $0.tool == "custom" && $0.rawSessionID == "custom-chat" })

        // Excluded boundary check
        #expect(!result.sessions.contains { $0.rawSessionID == "s-excl" })
        #expect(result.sessions.contains { $0.rawSessionID == "s-keep" })
    }

    @Test func timestampParserHandlesAllFormats() {
        #expect(AISessionAdapters.parseTimestampMs(1_766_900_000) == 1_766_900_000_000)
        #expect(AISessionAdapters.parseTimestampMs(1_766_900_000_000) == 1_766_900_000_000)
        #expect(AISessionAdapters.parseTimestampMs(1_766_900_000_000_000) == 1_766_900_000_000)
        #expect(AISessionAdapters.parseTimestampMs(1_766_900_000_000_000_000) == 1_766_900_000_000)
        #expect(AISessionAdapters.parseTimestampMs("2026-12-28 08:00:00") > 0)
        #expect(AISessionAdapters.parseTimestampMs("2026-12-28T08:00:00.123Z") > 0)
    }

    // MARK: - 3. Store FTS5, Unicode Crash Guard, Ties & Meta

    @Test func storeHandlesUnicodeSnippetSummaryUpsertSingleCJKWildcardsAndTies() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("hub.sqlite"))

        // Unicode case-folding stress (Turkish dotted İ and German ß/ẞ)
        let unicodeSession = CanonicalSession(
            globalID: "n1:codex:u1",
            rawSessionID: "u1",
            nodeID: "n1",
            nodeName: "mac",
            platform: "macos",
            tool: "codex",
            projectPath: "/code/App_100%",
            title: "İstanbul Straße 锁测试",
            startedAtMs: 1000,
            updatedAtMs: 5000,
            turns: [
                CanonicalTurn(
                    turnIndex: 1,
                    timestampMs: 5000,
                    userText: "İstanbul İİİ Straße prism-sessions --days 100% foo_bar",
                    assistantText: "使用锁机制避免竞态",
                    toolSummary: [String(repeating: "t", count: 800)]
                ),
            ]
        )
        try store.upsertSessions([unicodeSession])

        // Summary-only update must NOT wipe turns or FTS index
        var summary = unicodeSession.summaryOnly
        summary.title = "İstanbul Straße 锁测试 (renamed)"
        summary.turnCount = 0
        try store.upsertSessions([summary])

        let afterSummary = store.sessionDetail(globalID: "n1:codex:u1")
        #expect(afterSummary?.turns.count == 1)
        #expect(afterSummary?.turnCount == 1)
        #expect(store.querySessions(AISessionQueryFilter(query: "竞态")).count == 1)

        // Single-char CJK and mixed query
        #expect(store.querySessions(AISessionQueryFilter(query: "锁")).count == 1)
        #expect(store.querySessions(AISessionQueryFilter(query: "Straße 锁")).count == 1)

        // Unicode snippet extraction must NOT crash
        let uniDigest = store.buildDigest(filter: AISessionQueryFilter(query: "straße"))
        #expect(uniDigest.items.count == 1)

        // Wildcard escaping & punctuation
        #expect(store.querySessions(AISessionQueryFilter(query: "100%")).count == 1)
        #expect(store.querySessions(AISessionQueryFilter(query: "foo_bar")).count == 1)
        #expect(store.querySessions(AISessionQueryFilter(query: "--days")).count == 1)

        // buildExcerpt respects maxChars including large toolSummary
        let exc = store.buildExcerpt(globalID: "n1:codex:u1", fromTurn: 1, toTurn: 1, maxChars: 240)
        #expect(exc?.truncated == true)
        if let t = exc?.turns.first {
            let totalCost = t.userText.count + t.assistantText.count + t.toolSummary.joined(separator: " ").count
            #expect(totalCost <= 260)
        }

        // Timestamp-tie pagination: 5 sessions sharing updatedAtMs = 9999, limit = 2 -> zero skipped!
        var ties: [CanonicalSession] = []
        for i in 1...5 {
            ties.append(CanonicalSession(
                globalID: "n1:codex:tie-\(i)",
                rawSessionID: "tie-\(i)",
                nodeID: "n1",
                nodeName: "mac",
                platform: "macos",
                tool: "codex",
                title: "Tie \(i)",
                startedAtMs: 9000,
                updatedAtMs: 9999,
                turns: [CanonicalTurn(turnIndex: 1, timestampMs: 9999, userText: "tie \(i)", assistantText: "ok")]
            ))
        }
        try store.upsertSessions(ties)
        let page = store.changedSessions(sinceCursorMs: 5000, limit: 2, nodeID: "n1")
        #expect(page.sessions.count == 5)
        #expect(page.hasMore == false)
        #expect(page.nextCursorMs == 9999)

        // Accurate totalMatched in digest even when limit < total
        let capped = store.buildDigest(filter: AISessionQueryFilter(query: "", limit: 2))
        #expect(capped.items.count == 2)
        #expect(capped.totalMatched == 6)

        // Meta persistence
        store.setMeta("parser_version", value: "2")
        #expect(store.getMeta("parser_version") == "2")
    }

    // MARK: - 4. Worker Security & Node ID / URI Parsing

    @Test func workerSecurityAndPairingURIParsing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("worker.sqlite"))
        let worker = AISessionWorkerServer(dataDirectory: dir, store: store)
        let workerID = try worker.workerIdentity()
        let ticket = try worker.generatePairingTicket(port: 37225)
        let master = PrismNodeIdentity.generate(nodeName: "hub")
        let masterPriv = try master.signingKey()
        let tsMs: Int64 = 1_766_900_000_000
        let sig = try PrismSessionCrypto.sign(
            privateKey: masterPriv,
            message: PrismSessionCrypto.pairMessage(nodeID: workerID.nodeID, code: ticket.code, timestampMs: tsMs)
        )

        // master_id mismatch rejected with 400
        let badIDReq = try JSONSerialization.data(withJSONObject: [
            "code": ticket.code,
            "master_id": "deadbeefdeadbeef",
            "master_name": "hub",
            "master_pub_key": master.publicKeyBase64,
            "timestamp_ms": tsMs,
            "master_sig": sig,
        ])
        #expect(worker.handlePairExchange(body: badIDReq, nowMs: tsMs).status == 400)

        // Short nonce rejected
        let shortNonceHeaders = try PrismSessionCrypto.signedHeaders(
            masterIdentity: master,
            method: "GET",
            requestTarget: "/v1/sessions/changes",
            timestampMs: tsMs,
            nonce: "short"
        )
        #expect(!worker.verifySignedRequest(method: "GET", requestTarget: "/v1/sessions/changes", headers: shortNonceHeaders, nowMs: tsMs))

        // URI parsing: http:// prefix and bare IPv6
        let parsedHTTP = PrismSessionCrypto.parsePairingURI("http://100.64.1.5:37225/")
        #expect(parsedHTTP?.hostPort == "100.64.1.5:37225")
        let parsedV6 = PrismSessionCrypto.parsePairingURI("fd7a:115c:a1e0::1")
        #expect(parsedV6?.hostPort == "[fd7a:115c:a1e0::1]:37225")

        // Source IP allowlist
        #expect(AISessionWorkerServer.isAllowedSourceEndpoint(.hostPort(host: .ipv4(.loopback), port: 1234), allowLAN: false))
        #expect(AISessionWorkerServer.isAllowedSourceEndpoint(.hostPort(host: "100.64.10.2", port: 1234), allowLAN: false))
        #expect(!AISessionWorkerServer.isAllowedSourceEndpoint(.hostPort(host: "192.168.1.5", port: 1234), allowLAN: false))
        #expect(AISessionWorkerServer.isAllowedSourceEndpoint(.hostPort(host: "192.168.1.5", port: 1234), allowLAN: true))
        #expect(!AISessionWorkerServer.isAllowedSourceEndpoint(.hostPort(host: "8.8.8.8", port: 1234), allowLAN: true))
    }

    // MARK: - 5. Controller, Local Filter & CLI Text vs JSON

    @Test @MainActor func controllerLocalNodeFilterAndCLITextJSON() async throws {
        let dir = try makeTempDir()
        let home = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: home)
        }
        let agFile = home.appendingPathComponent(".gemini/antigravity/brain/local-1/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: agFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try [
            #"{"type":"USER_INPUT","created_at":"2026-12-28T08:00:00Z","content":"<USER_REQUEST>\n测试本机筛选\n</USER_REQUEST>"}"#,
            #"{"type":"SYSTEM_MESSAGE","source":"SYSTEM_SDK","created_at":"2026-12-28T08:00:01Z","content":"Active Workspaces:\n- /Users/dev/DemoApp\n"}"#,
            #"{"type":"PLANNER_RESPONSE","created_at":"2026-12-28T08:00:03Z","content":"已完成本机筛选验证"}"#,
        ].joined(separator: "\n").write(to: agFile, atomically: true, encoding: .utf8)

        var cfg = AISessionConfig()
        cfg.gatewayAutoStart = false
        cfg.gatewayPort = 65529
        let controller = AISessionController(config: cfg, dataDirectory: dir, homeDirectory: home)
        await controller.refreshLocalAndQuery()

        #expect(controller.localSessionCount == 1)
        #expect(controller.totalSessionCount == 1)
        #expect(controller.availableProjects == ["DemoApp"])
        // localNodeID must equal worker identity fingerprint (32-hex)
        #expect(controller.localNodeID.count == 32)

        controller.selectedNodeFilter = "local"
        await controller.queryOnly()
        #expect(controller.sessions.count == 1)
        #expect(controller.sessions.first?.nodeID == controller.localNodeID)

        // CLI: --key=value, --last alias, text vs --json
        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("hub.sqlite"))
        var out: [String] = []
        var err: [String] = []
        let rcStatus = AISessionCLI.execute(args: ["status"], config: cfg, store: store, localNodeID: controller.localNodeID, writeStdout: { out.append($0) }, writeStderr: { err.append($0) })
        #expect(rcStatus == 0)
        #expect(out.joined().contains("Total sessions: 1"))

        out.removeAll(); err.removeAll()
        let gid = controller.sessions[0].globalID
        let rcHandoff = AISessionCLI.execute(args: ["handoff", gid, "--last=1"], config: cfg, store: store, localNodeID: controller.localNodeID, writeStdout: { out.append($0) }, writeStderr: { err.append($0) })
        #expect(rcHandoff == 0)
        #expect(out.joined().contains("# Session Handoff:"))

        out.removeAll(); err.removeAll()
        let rcDigest = AISessionCLI.execute(args: ["digest", "--node=local", "--no-flush", "--json"], config: cfg, store: store, localNodeID: controller.localNodeID, writeStdout: { out.append($0) }, writeStderr: { err.append($0) })
        #expect(rcDigest == 0)
        let decoded = try JSONDecoder().decode(AISessionDigestResponse.self, from: Data(out.joined().utf8))
        #expect(decoded.totalMatched == 1)
    }

    // MARK: - 6. Live Gateway HTTP & CLI Propagation

    @Test func gatewayHTTPBlocksCrossOriginAndCLIRespects404() async throws {
        final class StubDelegate: AISessionGatewayDelegate, @unchecked Sendable {
            func sessionsGatewayStatus() -> [String: Any] { ["enabled": true, "totalSessionCount": 1, "countsByTool": ["codex": 1]] }
            func sessionsGatewaySync(quickFlush: Bool, forceFullRescan: Bool) async -> Bool { true }
            func sessionsGatewayDigest(filter: AISessionQueryFilter, quickFlush: Bool) async -> AISessionDigestResponse {
                AISessionDigestResponse(ok: true, query: filter.query, totalMatched: 0, flushedNodes: false, items: [])
            }
            func sessionsGatewayOutline(globalID: String) async -> AISessionOutlineResponse? {
                guard globalID == "hit" else { return nil }
                return AISessionOutlineResponse(
                    ok: true, globalID: "hit", nodeID: "n1", nodeName: "mac", tool: "codex",
                    viaOrchestrator: nil, projectName: "Demo", projectPath: "/Demo", gitBranch: "main",
                    title: "Hit Title", models: [], touchedFiles: [], startedAtMs: 1000, updatedAtMs: 2000,
                    turnCount: 1, outline: [AISessionOutlineTurn(turnIndex: 1, timestampMs: 1000, userPreview: "hi", assistantPreview: "hello", toolCount: 0, approxChars: 7)]
                )
            }
            func sessionsGatewayExcerpt(globalID: String, fromTurn: Int, toTurn: Int, maxChars: Int) async -> AISessionExcerptResponse? { nil }
            func sessionsGatewayHandoff(globalID: String, lastTurns: Int) async -> String? { nil }
        }

        let port = try AISessionE2EHarness.findFreeLoopbackPort()
        let gw = AISessionGatewayServer()
        let delegate = StubDelegate()
        gw.delegate = delegate
        try gw.start(port: port)
        defer { gw.stop() }

        // Cross-origin POST must return 403
        var postReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/sessions/sync")!)
        postReq.httpMethod = "POST"
        postReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        let (_, postResp) = try await URLSession.shared.data(for: postReq)
        #expect((postResp as? HTTPURLResponse)?.statusCode == 403)

        var cfg = AISessionConfig()
        cfg.gatewayPort = port
        var out: [String] = []
        var err: [String] = []

        // Live gateway outline without --json emits human text
        let okCode = AISessionCLI.execute(args: ["outline", "hit"], config: cfg, store: nil, writeStdout: { out.append($0) }, writeStderr: { err.append($0) })
        #expect(okCode == 0)
        #expect(out.joined().contains("Hit Title"))
        #expect(!out.joined().trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"))

        // Live gateway 404 propagates as exit code 1 (does NOT silently fall back)
        out.removeAll(); err.removeAll()
        let missCode = AISessionCLI.execute(args: ["outline", "missing-id"], config: cfg, store: nil, writeStdout: { out.append($0) }, writeStderr: { err.append($0) })
        #expect(missCode == 1)
        #expect(err.joined().contains("Session not found"))
    }
}
