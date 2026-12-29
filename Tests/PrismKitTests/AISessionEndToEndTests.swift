// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import SQLite3
import Testing
import XCTest
@testable import PrismKit

enum AISessionE2EHarness {
    static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PrismKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Repo root
    }

    static var prismNodeBinaryURL: URL {
        repoRootURL.appendingPathComponent("clients/prism-node/dist/prism-node-darwin-arm64")
    }

    static var hasPrismNodeBinary: Bool {
        FileManager.default.isExecutableFile(atPath: prismNodeBinaryURL.path)
    }

    static func findFreeLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "AISessionEndToEndTests", code: -100, userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }
        defer { close(fd) }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0 else {
            throw NSError(domain: "AISessionEndToEndTests", code: -101, userInfo: [NSLocalizedDescriptionKey: "bind(127.0.0.1:0) failed"])
        }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRC = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        guard nameRC == 0 else {
            throw NSError(domain: "AISessionEndToEndTests", code: -102, userInfo: [NSLocalizedDescriptionKey: "getsockname() failed"])
        }
        return Int(UInt16(bigEndian: bound.sin_port))
    }

    static func createSQLiteDatabase(at url: URL, sql: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            let msg = db.flatMap { sqlite3_errmsg($0).map { String(cString: $0) } } ?? "sqlite3_open_v2 failed"
            if let db { sqlite3_close_v2(db) }
            throw NSError(domain: "AISessionEndToEndTests", code: -103, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close_v2(db) }

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let text = errMsg.map { String(cString: $0) } ?? "sqlite3_exec failed (\(rc))"
            if let errMsg { sqlite3_free(errMsg) }
            throw NSError(domain: "AISessionEndToEndTests", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: text])
        }
    }

    static func runCommand(executable: URL, arguments: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, out, err)
    }

    static func extractPairingURI(from output: String) -> String? {
        for token in output.split(whereSeparator: { $0.isWhitespace }) {
            let s = String(token)
            if s.hasPrefix("prism-node://pair?") {
                return s
            }
        }
        return nil
    }

    static func runFullCrossLanguageFlow() async throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("prism-aisessions-e2e-\(UUID().uuidString)", isDirectory: true)
        let homeDir = rootDir.appendingPathComponent("home", isDirectory: true)
        let nodeDataDir = rootDir.appendingPathComponent("node-data", isDirectory: true)
        let masterDataDir = rootDir.appendingPathComponent("master-data", isDirectory: true)
        let hubDB = rootDir.appendingPathComponent("hub/hub.sqlite")
        try fm.createDirectory(at: homeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: nodeDataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: masterDataDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rootDir) }

        let leakedSecret = "sk-proj-1234567890abcdefghijklmnop"

        // 1. Antigravity transcript fixture (includes fake secret to verify redaction)
        let agFile = homeDir.appendingPathComponent(".gemini/antigravity/brain/ag-1/.system_generated/logs/transcript.jsonl")
        try fm.createDirectory(at: agFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let agJSONL = [
            #"{"type":"USER_INPUT","timestamp_ms":1798444800000,"cwd":"/tmp/ag-demo","content":"Audit API credentials in config"}"#,
            #"{"type":"PLANNER_RESPONSE","timestamp_ms":1798444803000,"content":"Found credential \#(leakedSecret) in env file and rotated it."}"#,
        ].joined(separator: "\n") + "\n"
        try agJSONL.write(to: agFile, atomically: true, encoding: .utf8)

        // 2. Claude Code JSONL fixture (includes CJK + English + touched file; 2026-12-28T08:00:05Z == 1798444805000)
        let claudeFile = homeDir.appendingPathComponent(".claude/projects/-tmp-demo/claude-1.jsonl")
        try fm.createDirectory(at: claudeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let claudeJSONL = [
            #"{"type":"user","sessionId":"claude-1","cwd":"/tmp/demo","gitBranch":"main","timestamp":"2026-12-28T08:00:00Z","message":{"role":"user","content":"实现跨设备会话全文检索"}}"#,
            #"{"type":"assistant","sessionId":"claude-1","timestamp":"2026-12-28T08:00:05Z","message":{"role":"assistant","model":"claude-sonnet-4","content":[{"type":"text","text":"已完成 SQLite FTS5 中文分词检索支持。"},{"type":"tool_use","name":"Edit","input":{"file_path":"Sources/PrismKit/AISessions/AISessionStore.swift"}}]}}"#,
        ].joined(separator: "\n") + "\n"
        try claudeJSONL.write(to: claudeFile, atomically: true, encoding: .utf8)

        // 3. Matching T3 Code SQLite + Codex JSONL (same project path, same first prompt, timestamps within 15s)
        let sharedPrompt = "Implement PrismSessionSync Ed25519 pairing handshake"
        let codexFile = homeDir.appendingPathComponent(".codex/sessions/2026/12/28/rollout-codex-1.jsonl")
        try fm.createDirectory(at: codexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codexInitialLines = [
            #"{"type":"session_meta","timestamp_ms":1798444810000,"payload":{"id":"codex-e2e-1","cwd":"/Users/dev/PrismKit","git":{"branch":"feat/session-sync"},"model":"gpt-5.3-codex"}}"#,
            #"{"type":"response_item","timestamp_ms":1798444811000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\#(sharedPrompt)"}]}}"#,
            #"{"type":"response_item","timestamp_ms":1798444816000,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Implemented Ed25519 pairing ticket exchange, request signing, and nonce replay cache."}]}}"#,
        ].joined(separator: "\n") + "\n"
        try codexInitialLines.write(to: codexFile, atomically: true, encoding: .utf8)

        let t3DB = homeDir.appendingPathComponent(".t3/userdata/statev2.sqlite")
        try createSQLiteDatabase(at: t3DB, sql: """
        PRAGMA journal_mode = DELETE;
        CREATE TABLE threads (
            id TEXT PRIMARY KEY,
            title TEXT,
            project_path TEXT,
            git_branch TEXT,
            created_at_ms INTEGER,
            updated_at_ms INTEGER
        );
        CREATE TABLE messages (
            id INTEGER PRIMARY KEY,
            thread_id TEXT,
            role TEXT,
            content TEXT,
            created_at_ms INTEGER
        );
        INSERT INTO threads VALUES (
            't3-thread-1',
            'T3: Ed25519 Pairing Handshake',
            '/Users/dev/PrismKit/',
            'feat/session-sync',
            1798444814000,
            1798444818000
        );
        INSERT INTO messages VALUES (1, 't3-thread-1', 'user', '\(sharedPrompt)', 1798444814000);
        INSERT INTO messages VALUES (2, 't3-thread-1', 'assistant', 'Completed.', 1798444818000);
        """)

        // 4. Cursor state.vscdb real SQLite DB
        let cursorDB = homeDir.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        let composerPayload = #"{"allComposers":[{"composerId":"cursor-e2e-1","name":"Cursor Workbench Polish","updated_at_ms":1798444820000,"conversation":[{"role":"user","timestamp_ms":1798444819000,"text":"Polish workbench split view"},{"role":"assistant","timestamp_ms":1798444820000,"text":"Refined three-column workbench layout."}]}]}"#
        let escapedPayload = composerPayload.replacingOccurrences(of: "'", with: "''")
        try createSQLiteDatabase(at: cursorDB, sql: """
        PRAGMA journal_mode = DELETE;
        CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO ItemTable VALUES ('composer.composerData', '\(escapedPayload)');
        """)

        // 5. Spawn real compiled Go prism-node server on 127.0.0.1:<free_port>
        let port = try findFreeLoopbackPort()
        let hostPort = "127.0.0.1:\(port)"
        let binaryURL = prismNodeBinaryURL

        let serverOutURL = rootDir.appendingPathComponent("prism-node-stdout.log")
        let serverErrURL = rootDir.appendingPathComponent("prism-node-stderr.log")
        fm.createFile(atPath: serverOutURL.path, contents: nil)
        fm.createFile(atPath: serverErrURL.path, contents: nil)
        let serverOutHandle = try FileHandle(forWritingTo: serverOutURL)
        let serverErrHandle = try FileHandle(forWritingTo: serverErrURL)
        defer {
            try? serverOutHandle.close()
            try? serverErrHandle.close()
        }

        let serverProc = Process()
        serverProc.executableURL = binaryURL
        serverProc.arguments = [
            "serve",
            "--listen", hostPort,
            "--data-dir", nodeDataDir.path,
            "--home-dir", homeDir.path,
        ]
        serverProc.standardOutput = serverOutHandle
        serverProc.standardError = serverErrHandle
        try serverProc.run()
        defer {
            if serverProc.isRunning {
                serverProc.terminate()
                serverProc.waitUntilExit()
            }
        }

        let client = AISessionNodeClient(dataDirectory: masterDataDir)

        // Wait up to 5s wall-clock until live Go HTTP server answers /v1/health
        let probeCfg = URLSessionConfiguration.ephemeral
        probeCfg.connectionProxyDictionary = [:]
        probeCfg.timeoutIntervalForRequest = 0.5
        probeCfg.timeoutIntervalForResource = 0.5
        let probeSession = URLSession(configuration: probeCfg)
        defer { probeSession.invalidateAndCancel() }
        let healthURL = try XCTUnwrap(URL(string: "http://\(hostPort)/v1/health"))

        var healthReady = false
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if !serverProc.isRunning { break }
            if let (data, resp) = try? await probeSession.data(from: healthURL),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               (obj["ok"] as? Bool) == true {
                healthReady = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard healthReady else {
            let errText = (try? String(contentsOf: serverErrURL, encoding: .utf8)) ?? ""
            let outText = (try? String(contentsOf: serverOutURL, encoding: .utf8)) ?? ""
            XCTFail("prism-node failed to become healthy on \(hostPort) (running=\(serverProc.isRunning), status=\(serverProc.isRunning ? -1 : serverProc.terminationStatus)). stdout: \(outText) stderr: \(errText)")
            return
        }

        // 6. Generate pairing ticket via prism-node CLI and parse prism-node://pair?... URI
        let pairRun = try runCommand(
            executable: binaryURL,
            arguments: [
                "pair",
                "--data-dir", nodeDataDir.path,
                "--port", String(port),
                "--host", "127.0.0.1",
            ]
        )
        XCTAssertEqual(pairRun.exitCode, 0, "prism-node pair failed: \(pairRun.stderr)")
        guard let pairURI = extractPairingURI(from: pairRun.stdout) else {
            XCTFail("Failed to locate prism-node://pair URI in output:\n\(pairRun.stdout)")
            return
        }
        let parsedURI = PrismSessionCrypto.parsePairingURI(pairURI)
        XCTAssertEqual(parsedURI?.hostPort, hostPort)
        XCTAssertEqual(parsedURI?.code?.count, 6)

        // 7. Pair Swift AISessionNodeClient against live Go server
        let pairedNode = try await client.pairNode(uriOrHostPort: pairURI)
        XCTAssertEqual(pairedNode.hostPort, hostPort)
        XCTAssertEqual(pairedNode.fingerprint.count, 32)
        XCTAssertEqual(pairedNode.fingerprint, parsedURI?.fingerprint)

        // (a) Re-using the consumed pairing code must fail with 401 or 403
        let secondClient = AISessionNodeClient(dataDirectory: rootDir.appendingPathComponent("second-master", isDirectory: true))
        do {
            _ = try await secondClient.pairNode(uriOrHostPort: pairURI)
            XCTFail("Expected second pairing attempt with consumed ticket to fail")
        } catch let err as NSError {
            XCTAssertTrue(err.code == 401 || err.code == 403, "Expected HTTP 401/403 on consumed ticket, got \(err.code): \(err)")
        }

        // (b) Ed25519 signed fetchChanges(since: 0) returns deduplicated & redacted sessions
        let initial = try await client.fetchChanges(from: pairedNode, sinceCursorMs: 0, limit: 50)
        XCTAssertFalse(initial.hasMore)
        XCTAssertEqual(initial.sessions.count, 4, "Expected 4 sessions (Antigravity, Claude, Codex+T3 deduped, Cursor), got tools: \(initial.sessions.map(\.tool))")
        XCTAssertGreaterThan(initial.nextCursorMs, 0)

        let toolsReturned = Set(initial.sessions.map(\.tool))
        XCTAssertEqual(toolsReturned, Set(["antigravity", "claude", "codex", "cursor"]))

        guard let codexComposite = initial.sessions.first(where: { $0.tool == "codex" }) else {
            XCTFail("Missing deduplicated codex session")
            return
        }
        XCTAssertEqual(codexComposite.rawSessionID, "codex-e2e-1")
        XCTAssertEqual(codexComposite.viaOrchestrator, "t3code")
        XCTAssertEqual(codexComposite.title, "T3: Ed25519 Pairing Handshake")
        XCTAssertEqual(codexComposite.turns.count, 1)
        if let firstCodexTurn = codexComposite.turns.first {
            XCTAssertTrue(firstCodexTurn.assistantText.contains("nonce replay cache"), "Actual assistantText: \(firstCodexTurn.assistantText)")
        }

        guard let agSession = initial.sessions.first(where: { $0.tool == "antigravity" }) else {
            XCTFail("Missing antigravity session")
            return
        }
        XCTAssertEqual(agSession.turns.count, 1)
        if let firstAGTurn = agSession.turns.first {
            XCTAssertFalse(firstAGTurn.assistantText.contains(leakedSecret), "Leaked secret must not appear verbatim")
            XCTAssertFalse(firstAGTurn.assistantText.contains("1234567890abcdefghijklmnop"))
            XCTAssertTrue(firstAGTurn.assistantText.contains("***REDACTED***"), "Actual AG assistantText: \(firstAGTurn.assistantText)")
        }

        // (c) Ingest into AISessionStore (hubDB), verify fetchChanges(since: nextCursor) returns 0 new items
        let store = try AISessionStore(databaseURL: hubDB)
        try store.upsertSessions(initial.sessions)
        XCTAssertEqual(store.totalSessionCount(), 4)

        let noNewChanges = try await client.fetchChanges(from: pairedNode, sinceCursorMs: initial.nextCursorMs, limit: 50)
        XCTAssertTrue(noNewChanges.sessions.isEmpty, "Expected 0 new sessions at cursor \(initial.nextCursorMs)")
        XCTAssertEqual(noNewChanges.nextCursorMs, initial.nextCursorMs)

        // (d) Append a brand-new turn with newer timestamp to Codex .jsonl, verify incremental fetch returns ONLY that session
        let appendedTurnLines = [
            #"{"type":"response_item","timestamp_ms":1798444900000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Add incremental cursor pagination verification"}]}}"#,
            #"{"type":"response_item","timestamp_ms":1798444905000,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Verified incremental cursor returns only the updated session."}]}}"#,
        ].joined(separator: "\n") + "\n"
        let codexHandle = try FileHandle(forWritingTo: codexFile)
        try codexHandle.seekToEnd()
        try codexHandle.write(contentsOf: Data(appendedTurnLines.utf8))
        try codexHandle.close()

        let incremental = try await client.fetchChanges(from: pairedNode, sinceCursorMs: initial.nextCursorMs, limit: 50)
        XCTAssertEqual(incremental.sessions.count, 1, "Expected ONLY the updated Codex session")
        XCTAssertEqual(incremental.sessions.first?.globalID, codexComposite.globalID)
        XCTAssertEqual(incremental.sessions.first?.viaOrchestrator, "t3code")
        XCTAssertEqual(incremental.sessions.first?.turns.count, 2)
        XCTAssertEqual(incremental.nextCursorMs, 1_798_444_905_000)

        try store.upsertSessions(incremental.sessions)
        XCTAssertEqual(store.totalSessionCount(), 4)

        // (e) Exercise AISessionStore 3-layer queries (buildDigest, querySessions/FTS5, buildOutline, buildExcerpt, buildHandoff)
        let ftsCJK = store.querySessions(AISessionQueryFilter(query: "全文检索"))
        XCTAssertEqual(ftsCJK.count, 1)
        XCTAssertEqual(ftsCJK.first?.tool, "claude")

        let ftsEnglish = store.querySessions(AISessionQueryFilter(query: "pagination"))
        XCTAssertEqual(ftsEnglish.count, 1)
        XCTAssertEqual(ftsEnglish.first?.globalID, codexComposite.globalID)

        let digest = store.buildDigest(filter: AISessionQueryFilter(query: "Ed25519", limit: 10))
        XCTAssertTrue(digest.ok)
        XCTAssertEqual(digest.totalMatched, 1)
        XCTAssertEqual(digest.items.first?.globalID, codexComposite.globalID)
        XCTAssertEqual(digest.items.first?.turnCount, 2)

        guard let outline = store.buildOutline(globalID: codexComposite.globalID) else {
            XCTFail("Expected non-nil outline for \(codexComposite.globalID)")
            return
        }
        XCTAssertTrue(outline.ok)
        XCTAssertEqual(outline.viaOrchestrator, "t3code")
        XCTAssertEqual(outline.turnCount, 2)
        XCTAssertEqual(outline.outline.count, 2, "Actual outline: \(outline.outline)")
        if outline.outline.count >= 2 {
            XCTAssertTrue(outline.outline[1].userPreview.contains("incremental cursor"))
        }

        guard let excerpt = store.buildExcerpt(globalID: codexComposite.globalID, fromTurn: 2, toTurn: 2, maxChars: 2000) else {
            XCTFail("Expected non-nil excerpt for \(codexComposite.globalID)")
            return
        }
        XCTAssertTrue(excerpt.ok)
        XCTAssertFalse(excerpt.truncated)
        XCTAssertEqual(excerpt.turns.count, 1, "Actual excerpt turns: \(excerpt.turns)")
        if let firstExcerptTurn = excerpt.turns.first {
            XCTAssertEqual(firstExcerptTurn.turnIndex, 2)
            XCTAssertTrue(firstExcerptTurn.assistantText.contains("only the updated session"))
        }

        guard let handoff = store.buildHandoff(globalID: codexComposite.globalID, lastTurns: 2) else {
            XCTFail("Expected non-nil handoff markdown")
            return
        }
        XCTAssertTrue(handoff.contains("Session Handoff"))
        XCTAssertTrue(handoff.contains("T3: Ed25519 Pairing Handshake"))
        XCTAssertTrue(handoff.contains("Turn 2"))
        XCTAssertFalse(handoff.contains(leakedSecret))
    }
}

final class AISessionEndToEndTests: XCTestCase {
    static func verifyBinaryOrSkip(at binaryURL: URL) throws {
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: binaryURL.path),
            "Skipping E2E test because \(binaryURL.path) is not built"
        )
    }

    func testGoNodeToSwiftHubEndToEnd() async throws {
        try Self.verifyBinaryOrSkip(at: AISessionE2EHarness.prismNodeBinaryURL)
        try await AISessionE2EHarness.runFullCrossLanguageFlow()
    }
}

@Suite("AI 会话跨语言端到端校验")
struct AISessionEndToEndTestsSuite {
    @Test func missingBinaryThrowsCleanXCTSkip() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString)/prism-node-darwin-arm64")
        #expect(throws: XCTSkip.self) {
            try AISessionEndToEndTests.verifyBinaryOrSkip(at: missing)
        }
    }

    @Test func cliDigestSinceTodayFiltersAndOutputsValidJSON() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prism-cli-digest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("hub.sqlite"))
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let oldMs = nowMs - 10 * 86_400_000

        let todaySession = CanonicalSession(
            globalID: "local:antigravity:today-1",
            rawSessionID: "today-1",
            nodeID: "local",
            nodeName: "mbp-m4pro",
            platform: "macos",
            tool: "antigravity",
            projectPath: "/Users/dev/PrismKit",
            title: "Today real session verification",
            startedAtMs: nowMs - 60_000,
            updatedAtMs: nowMs,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: nowMs, userText: "Verify digest --since today", assistantText: "All green.")]
        )
        let staleSession = CanonicalSession(
            globalID: "local:codex:old-1",
            rawSessionID: "old-1",
            nodeID: "local",
            nodeName: "mbp-m4pro",
            platform: "macos",
            tool: "codex",
            projectPath: "/Users/dev/Old",
            title: "Ten days ago session",
            startedAtMs: oldMs,
            updatedAtMs: oldMs,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: oldMs, userText: "Old work", assistantText: "Done.")]
        )
        try store.upsertSessions([todaySession, staleSession])

        var cfg = AISessionConfig()
        cfg.gatewayPort = 65530 // unused port so CLI exercises direct store path deterministically
        var stdoutChunks: [String] = []
        var stderrChunks: [String] = []
        let exitCode = AISessionCLI.execute(
            args: ["digest", "--since", "today", "--no-flush", "--json"],
            config: cfg,
            store: store,
            writeStdout: { stdoutChunks.append($0) },
            writeStderr: { stderrChunks.append($0) }
        )
        #expect(exitCode == 0)
        #expect(stderrChunks.isEmpty)
        let jsonData = Data(stdoutChunks.joined().utf8)
        let decoded = try JSONDecoder().decode(AISessionDigestResponse.self, from: jsonData)
        #expect(decoded.ok)
        #expect(decoded.totalMatched == 1)
        #expect(decoded.items.first?.globalID == "local:antigravity:today-1")
    }
}
