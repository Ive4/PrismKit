// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import PrismKit

struct AISessionCoreTests {
    private func makeTempDir(_ name: String = UUID().uuidString) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prism-aisessions-test-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Sanitizer

    @Test func sanitizerCollapsesSystemBase64AndRedactsSecrets() {
        let b64 = String(repeating: "A", count: 320)
        let input = """
        Hello <SYSTEM_MESSAGE>internal dump of 1234567890</SYSTEM_MESSAGE>
        Image: data:image/png;base64,\(b64)
        Raw: \(b64)
        OpenAI: sk-1234567890abcdefghijklmnop
        GitHub: ghp_123456789012345678901234
        FinePAT: github_pat_123456789012345678901234
        AWS: AKIAIOSFODNN7EXAMPLE
        Slack: xoxb-123456789012-123456789012
        Header: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9abc
        api_key="super_secret_value_123456789"
        password: another_secret_password_987
        """
        let out = AISessionSanitizer.sanitize(input, redactSecrets: true)
        #expect(out.contains("[Tool output collapsed:"))
        #expect(!out.contains("<SYSTEM_MESSAGE>"))
        #expect(!out.contains(b64))
        #expect(out.contains("sk-***REDACTED***"))
        #expect(out.contains("ghp_***REDACTED***"))
        #expect(out.contains("github_pat_***REDACTED***"))
        #expect(out.contains("AKIA***REDACTED***"))
        #expect(out.contains("xoxb-***REDACTED***"))
        #expect(out.contains("Bearer ***REDACTED***"))
        #expect(out.contains("api_key=\"***REDACTED***\""))
        #expect(out.contains("password: ***REDACTED***"))
    }

    @Test func sanitizerCollapsesMultiHundredLineOutput() {
        let manyLines = (1...250).map { "line \($0): diagnostic payload text" }.joined(separator: "\n")
        let out = AISessionSanitizer.sanitize(manyLines, redactSecrets: false)
        #expect(out.contains("[Tool output collapsed:"))
        #expect(out.count < manyLines.count)
    }

    // MARK: - Adapters (Fixtures)

    @Test func adaptersParseAntigravityClaudeCodexT3SQLiteAndCursorSQLite() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default

        // 1. Antigravity fixture
        let agFile = home.appendingPathComponent(".gemini/antigravity/brain/conv-1/.system_generated/logs/transcript.jsonl")
        try fm.createDirectory(at: agFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let agLines = [
            #"{"role":"user","timestamp":1766900000000,"cwd":"/tmp/demo-app","content":"Implement SQLite search"}"#,
            #"{"role":"assistant","timestamp":1766900005000,"content":"Working on FTS5 index","tool_calls":[{"name":"edit_file","arguments":{"Path":"Sources/App.swift"}}]}"#,
        ].joined(separator: "\n")
        try agLines.write(to: agFile, atomically: true, encoding: .utf8)

        // 2. Claude Code fixture
        let claudeFile = home.appendingPathComponent(".claude/projects/demo/claude-s1.jsonl")
        try fm.createDirectory(at: claudeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let claudeLines = [
            #"{"type":"user","sessionId":"claude-s1","cwd":"/tmp/demo-app","timestamp":"2026-12-28T08:00:00Z","message":{"role":"user","content":"Fix localization script"}}"#,
            #"{"type":"assistant","sessionId":"claude-s1","timestamp":"2026-12-28T08:00:10Z","message":{"role":"assistant","model":"claude-sonnet-4","content":[{"type":"text","text":"Updated L() wrapper."},{"type":"tool_use","name":"Edit","input":{"file_path":"Sources/UI.swift"}}]}}"#,
        ].joined(separator: "\n")
        try claudeLines.write(to: claudeFile, atomically: true, encoding: .utf8)

        // 3. Codex fixture
        let codexFile = home.appendingPathComponent(".codex/sessions/2026/12/rollout-1.jsonl")
        try fm.createDirectory(at: codexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codexLines = [
            #"{"type":"session_meta","timestamp":1766900100000,"payload":{"id":"codex-s1","cwd":"/tmp/demo-app","model":"gpt-5-codex","git":{"branch":"main"}}}"#,
            #"{"type":"response_item","timestamp":1766900101000,"payload":{"role":"user","content":"Build PrismSessionSync v1"}}"#,
            #"{"type":"response_item","timestamp":1766900104000,"payload":{"role":"assistant","content":"Implemented Ed25519 verification"}}"#,
        ].joined(separator: "\n")
        try codexLines.write(to: codexFile, atomically: true, encoding: .utf8)

        // 4. T3 Code SQLite fixture
        let t3DB = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
        try fm.createDirectory(at: t3DB.deletingLastPathComponent(), withIntermediateDirectories: true)
        try createSQLiteFixture(at: t3DB, sql: """
        CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, project_path TEXT, codex_session_id TEXT, created_at INTEGER, updated_at INTEGER);
        CREATE TABLE messages (id TEXT PRIMARY KEY, thread_id TEXT, role TEXT, content TEXT, created_at INTEGER);
        INSERT INTO threads VALUES ('t3-thread-1', 'T3: Sync Protocol Design', '/tmp/demo-app', 'codex-s1', 1766900102000, 1766900120000);
        INSERT INTO messages VALUES ('m1', 't3-thread-1', 'user', 'Build PrismSessionSync v1', 1766900102000);
        INSERT INTO messages VALUES ('m2', 't3-thread-1', 'assistant', 'Done with pairing ticket and nonces.', 1766900110000);
        """)

        // 5. Cursor state.vscdb fixture
        let cursorDB = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try fm.createDirectory(at: cursorDB.deletingLastPathComponent(), withIntermediateDirectories: true)
        let composerJSON = #"{"allComposers":[{"composerId":"cur-1","name":"Cursor refactor","lastUpdatedAt":1766900200000,"bubbles":[{"type":"user","text":"Refactor view"},{"type":"ai","text":"Split into smaller subviews"}]}]}"#
        let escapedComposer = composerJSON.replacingOccurrences(of: "'", with: "''")
        try createSQLiteFixture(at: cursorDB, sql: """
        CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO ItemTable VALUES ('composer.composerData', '\(escapedComposer)');
        """)

        let adapters = AISessionAdapters(homeDirectory: home, nodeID: "node-a", nodeName: "mbp-test")
        var cfg = AISessionConfig()
        cfg.deduplicateOrchestrators = true
        let result = adapters.scan(config: cfg, forceFullRescan: true)

        #expect(result.detectedTools["antigravity"] == true)
        #expect(result.detectedTools["claude"] == true)
        #expect(result.detectedTools["codex"] == true)
        #expect(result.detectedTools["t3code"] == true)
        #expect(result.detectedTools["cursor"] == true)

        let tools = Set(result.sessions.map(\.tool))
        #expect(tools.contains("antigravity"))
        #expect(tools.contains("claude"))
        #expect(tools.contains("codex"))
        #expect(tools.contains("cursor"))
        // T3Code should have merged into codex session with viaOrchestrator == "t3code"
        let codex = result.sessions.first { $0.tool == "codex" && $0.rawSessionID == "codex-s1" }
        #expect(codex != nil)
        #expect(codex?.viaOrchestrator == "t3code")
        #expect(codex?.title == "T3: Sync Protocol Design")
    }

    // MARK: - Deduplicator

    @Test func deduplicatorMergesByHeuristicWindowAndKeepsRicherTurns() {
        let orch = CanonicalSession(
            globalID: "n1:alma:alma-1",
            rawSessionID: "alma-1",
            nodeID: "n1",
            nodeName: "mac",
            platform: "macos",
            tool: "alma",
            projectPath: "/Users/me/Repo",
            title: "Orchestrated Title",
            models: ["claude-sonnet-4"],
            touchedFiles: ["a.swift"],
            startedAtMs: 1_766_900_000_000,
            updatedAtMs: 1_766_900_050_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_766_900_000_000, userText: "Fix   crash on   startup", assistantText: "Checking logs"),
            ]
        )
        let runner = CanonicalSession(
            globalID: "n1:claude:c-9",
            rawSessionID: "c-9",
            nodeID: "n1",
            nodeName: "mac",
            platform: "macos",
            tool: "claude",
            projectPath: "/Users/me/Repo/",
            title: "Raw title",
            models: ["claude-opus-4"],
            touchedFiles: ["b.swift"],
            startedAtMs: 1_766_900_008_000, // within 15s window
            updatedAtMs: 1_766_900_060_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_766_900_008_000, userText: "fix crash on startup", assistantText: "Found nil unwrap"),
                CanonicalTurn(turnIndex: 2, timestampMs: 1_766_900_020_000, userText: "Verify", assistantText: "Tests green"),
            ]
        )

        let merged = AISessionDeduplicator.deduplicate([orch, runner])
        #expect(merged.count == 1)
        let item = merged[0]
        #expect(item.tool == "claude")
        #expect(item.viaOrchestrator == "alma")
        #expect(item.title == "Orchestrated Title")
        #expect(item.turns.count == 2)
        #expect(Set(item.touchedFiles) == Set(["a.swift", "b.swift"]))
        #expect(Set(item.models) == Set(["claude-opus-4", "claude-sonnet-4"]))
    }

    // MARK: - Store FTS5 (CJK + English) & 3-Layer Disclosure

    @Test func storeFTS5SupportsCJKAndEnglishAndThreeLayerDisclosure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("hub.sqlite"))

        let session = CanonicalSession(
            globalID: "mbp:codex:s-100",
            rawSessionID: "s-100",
            nodeID: "mbp",
            nodeName: "mbp-m4pro",
            platform: "macos",
            tool: "codex",
            projectPath: "/code/PrismKit",
            gitBranch: "main",
            title: "跨设备会话同步协议设计",
            models: ["gpt-5-codex"],
            touchedFiles: ["Sources/AISessionStore.swift"],
            startedAtMs: 1_766_900_000_000,
            updatedAtMs: 1_766_900_600_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_766_900_000_000, userText: "请设计 Ed25519 签名验证与配对流程", assistantText: "已完成配对码与防重放 nonce 设计。", toolSummary: ["edit Sources/AISessionNodeClient.swift"]),
                CanonicalTurn(turnIndex: 2, timestampMs: 1_766_900_300_000, userText: "添加中文全文检索", assistantText: "通过 bigram 分词结合 SQLite FTS5 unicode61 实现。", toolSummary: ["run swift test -> exit 0"]),
            ]
        )
        try store.upsertSessions([session])

        let cjkHits = store.querySessions(AISessionQueryFilter(query: "全文检索"))
        #expect(cjkHits.count == 1)
        #expect(cjkHits.first?.globalID == "mbp:codex:s-100")

        let enHits = store.querySessions(AISessionQueryFilter(query: "Ed25519"))
        #expect(enHits.count == 1)

        let digest = store.buildDigest(filter: AISessionQueryFilter(query: "同步协议"))
        #expect(digest.ok)
        #expect(digest.items.count == 1)

        let outline = store.buildOutline(globalID: "mbp:codex:s-100")
        #expect(outline?.outline.count == 2)

        let excerpt = store.buildExcerpt(globalID: "mbp:codex:s-100", fromTurn: 2, toTurn: 2, maxChars: 1000)
        #expect(excerpt?.turns.count == 1)
        #expect(excerpt?.turns.first?.turnIndex == 2)

        let handoff = store.buildHandoff(globalID: "mbp:codex:s-100", lastTurns: 1)
        #expect(handoff?.contains("Session Handoff") == true)
        #expect(handoff?.contains("Turn 2") == true)
    }

    // MARK: - Ed25519 Pairing & Signed Request Verification

    @Test func ed25519PairingAndReplayProtection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("worker.sqlite"))
        let worker = AISessionWorkerServer(dataDirectory: dir.appendingPathComponent("worker"), store: store)
        let workerID = try worker.workerIdentity()
        let ticket = try worker.generatePairingTicket(port: 37225)
        #expect(worker.isPairingOpen())
        var closedMasterName: String?? = nil
        worker.onPairingClosed = { closedMasterName = $0 }
        let parsed = PrismSessionCrypto.parsePairingURI(ticket.uri)
        #expect(parsed?.fingerprint == workerID.fingerprint)
        #expect(parsed?.code == ticket.code)
        #expect(workerID.fingerprint.count == 32)

        let master = PrismNodeIdentity.generate(nodeName: "master-mac")
        let masterPriv = try master.signingKey()
        let tsMs: Int64 = 1_766_900_000_000
        let masterSig = try PrismSessionCrypto.sign(
            privateKey: masterPriv,
            message: PrismSessionCrypto.pairMessage(nodeID: workerID.nodeID, code: ticket.code, timestampMs: tsMs)
        )

        let pairReq = try JSONSerialization.data(withJSONObject: [
            "code": ticket.code,
            "master_id": master.nodeID,
            "master_name": master.nodeName,
            "master_pub_key": master.publicKeyBase64,
            "timestamp_ms": tsMs,
            "master_sig": masterSig,
        ])
        let resp = worker.handlePairExchange(body: pairReq, nowMs: tsMs)
        #expect(resp.status == 200)
        #expect((resp.json["ok"] as? Bool) == true)
        #expect(!worker.isPairingOpen())
        #expect(closedMasterName == .some(master.nodeName))

        let nodeSig = resp.json["node_sig"] as? String ?? ""
        let nodePub = resp.json["node_pub_key"] as? String ?? ""
        let ackOK = PrismSessionCrypto.verify(
            publicKeyBase64: nodePub,
            signatureBase64: nodeSig,
            message: PrismSessionCrypto.pairedAckMessage(masterID: master.nodeID, code: ticket.code, timestampMs: tsMs)
        )
        #expect(ackOK)

        // Ticket must be single-use
        let secondTry = worker.handlePairExchange(body: pairReq, nowMs: tsMs)
        #expect(secondTry.status == 403)

        // Signed request headers + nonce replay rejection
        let headers = try PrismSessionCrypto.signedHeaders(
            masterIdentity: master,
            method: "GET",
            requestTarget: "/v1/sessions/changes?since=0&limit=50",
            timestampMs: tsMs
        )
        #expect(worker.verifySignedRequest(method: "GET", requestTarget: "/v1/sessions/changes?since=0&limit=50", headers: headers, nowMs: tsMs))
        #expect(!worker.verifySignedRequest(method: "GET", requestTarget: "/v1/sessions/changes?since=0&limit=50", headers: headers, nowMs: tsMs))
        // Skewed timestamp rejected
        #expect(!worker.verifySignedRequest(method: "GET", requestTarget: "/v1/sessions/changes?since=0&limit=50", headers: headers, nowMs: tsMs + 120_000))
    }

    @Test func migratesPreV2SchemaWithoutLosingSessions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("hub.sqlite")
        let expectedID = "mac-1:codex:legacy-001"
        let sql = """
        CREATE TABLE sessions (
            global_id TEXT PRIMARY KEY,
            raw_session_id TEXT NOT NULL,
            node_id TEXT NOT NULL,
            node_name TEXT NOT NULL,
            platform TEXT NOT NULL,
            tool TEXT NOT NULL,
            via_orchestrator TEXT,
            project_path TEXT NOT NULL,
            project_name TEXT NOT NULL,
            git_branch TEXT NOT NULL,
            title TEXT NOT NULL,
            models_json TEXT NOT NULL,
            touched_files_json TEXT NOT NULL,
            started_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            turn_count INTEGER NOT NULL
        );

        CREATE INDEX idx_sessions_updated ON sessions(updated_at_ms DESC);
        CREATE INDEX idx_sessions_node ON sessions(node_id, updated_at_ms DESC);
        CREATE INDEX idx_sessions_tool ON sessions(tool, updated_at_ms DESC);
        CREATE INDEX idx_sessions_project ON sessions(project_name, updated_at_ms DESC);

        CREATE TABLE session_turns (
            global_id TEXT NOT NULL,
            turn_index INTEGER NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            user_text TEXT NOT NULL,
            assistant_text TEXT NOT NULL,
            tool_summary_json TEXT NOT NULL,
            PRIMARY KEY (global_id, turn_index),
            FOREIGN KEY (global_id) REFERENCES sessions(global_id) ON DELETE CASCADE
        );

        CREATE VIRTUAL TABLE sessions_fts USING fts5(
            global_id UNINDEXED,
            title,
            project_name,
            content,
            tokenize='unicode61'
        );

        CREATE TABLE scan_cursors (
            path TEXT PRIMARY KEY,
            mtime_ms INTEGER NOT NULL,
            size_bytes INTEGER NOT NULL,
            last_offset INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL
        );

        CREATE TABLE node_cursors (
            node_id TEXT PRIMARY KEY,
            last_cursor_ms INTEGER NOT NULL,
            last_synced_at_ms INTEGER NOT NULL,
            cached_session_count INTEGER NOT NULL
        );

        CREATE TABLE store_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        INSERT INTO sessions (
            global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
            project_path, project_name, git_branch, title, models_json, touched_files_json,
            started_at_ms, updated_at_ms, turn_count
        ) VALUES (
            '\(expectedID)', 'legacy-001', 'mac-1', 'MacBook', 'macos', 'codex', NULL,
            '/tmp/demo', 'demo', 'main', 'Legacy Session Title', '["gpt-5"]', '[]',
            1766900000000, 1766900001000, 1
        );

        INSERT INTO session_turns (
            global_id, turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
        ) VALUES (
            '\(expectedID)', 0, 1766900000500, 'hello legacy', 'hi there', '[]'
        );

        INSERT INTO sessions_fts (global_id, title, project_name, content)
        VALUES ('\(expectedID)', 'Legacy Session Title', 'demo', 'hello legacy hi there');
        """
        try createSQLiteFixture(at: dbURL, sql: sql)

        let store = try AISessionStore(databaseURL: dbURL)
        #expect(store.totalSessionCount() == 1)
        #expect(store.querySessions(AISessionQueryFilter()).map(\.globalID) == [expectedID])
        #expect(store.sessionDetail(globalID: expectedID)?.turns.count == 1)

        // Re-opening after migration must be idempotent.
        let reopened = try AISessionStore(databaseURL: dbURL)
        #expect(reopened.totalSessionCount() == 1)
        #expect(reopened.sessionDetail(globalID: expectedID)?.turns.count == 1)
    }

    @Test func healsLocallyAppendedUnhydratedRowsAndLoadsSnapshot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("hub.sqlite")
        let sessionID = "mac-1:codex:local-tail-001"
        let sql = """
        CREATE TABLE sessions (
            global_id TEXT PRIMARY KEY,
            raw_session_id TEXT NOT NULL,
            node_id TEXT NOT NULL,
            node_name TEXT NOT NULL,
            platform TEXT NOT NULL,
            tool TEXT NOT NULL,
            via_orchestrator TEXT,
            project_path TEXT NOT NULL,
            project_name TEXT NOT NULL,
            git_branch TEXT NOT NULL,
            title TEXT NOT NULL,
            models_json TEXT NOT NULL,
            touched_files_json TEXT NOT NULL,
            started_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            turn_count INTEGER NOT NULL,
            synced_at_ms INTEGER NOT NULL DEFAULT 0,
            origin_via_node_id TEXT NOT NULL DEFAULT '',
            turns_synced_ms INTEGER NOT NULL DEFAULT 0,
            turns_cursor INTEGER NOT NULL DEFAULT -1,
            turns_target_ms INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE session_turns (
            global_id TEXT NOT NULL,
            turn_index INTEGER NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            user_text TEXT NOT NULL,
            assistant_text TEXT NOT NULL,
            tool_summary_json TEXT NOT NULL,
            PRIMARY KEY (global_id, turn_index),
            FOREIGN KEY (global_id) REFERENCES sessions(global_id) ON DELETE CASCADE
        );
        CREATE VIRTUAL TABLE sessions_fts USING fts5(global_id UNINDEXED, title, project_name, content, tokenize='unicode61');
        CREATE TABLE scan_cursors (path TEXT PRIMARY KEY, mtime_ms INTEGER NOT NULL, size_bytes INTEGER NOT NULL, last_offset INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL, wal_mtime_ms INTEGER NOT NULL DEFAULT 0, wal_size_bytes INTEGER NOT NULL DEFAULT 0, file_inode INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE node_cursors (node_id TEXT PRIMARY KEY, last_cursor_ms INTEGER NOT NULL, last_cursor_id TEXT NOT NULL DEFAULT '', last_synced_at_ms INTEGER NOT NULL, cached_session_count INTEGER NOT NULL);
        CREATE TABLE store_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

        INSERT INTO sessions VALUES (
            '\(sessionID)', 'local-tail-001', 'mac-1', 'MacBook', 'macos', 'codex', NULL,
            '/tmp/demo', 'demo', 'main', 'Local Tail Session', '["gpt-5"]', '[]',
            1766900000000, 1766900005000, 2, 1766900001000, '', 1766900001000, -1, 0
        );
        INSERT INTO session_turns VALUES ('\(sessionID)', 0, 1766900000500, 'q1', 'a1', '[]');
        INSERT INTO session_turns VALUES ('\(sessionID)', 1, 1766900005000, 'q2', 'a2', '[]');
        INSERT INTO sessions_fts VALUES ('\(sessionID)', 'Local Tail Session', 'demo', 'q1 a1 q2 a2');
        """
        try createSQLiteFixture(at: dbURL, sql: sql)

        let store = try AISessionStore(databaseURL: dbURL)
        let snapshot = store.loadSessionDetailSnapshot(globalID: sessionID)
        #expect(snapshot.hydrated == true)
        #expect(snapshot.turnsCursor == -1)
        #expect(snapshot.session?.turns.count == 2)
        #expect(store.isSessionTurnsHydrated(globalID: sessionID).hydrated == true)
    }

    private func createSQLiteFixture(at url: URL, sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "Fixture", code: -1)
        }
        defer { sqlite3_close_v2(db) }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            if let err { sqlite3_free(err) }
            throw NSError(domain: "Fixture", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }
}
