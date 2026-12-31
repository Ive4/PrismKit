// SPDX-License-Identifier: MIT

import Foundation
import SQLite3
import Testing
@testable import PrismKit

struct AISessionScannerOptimizationTests {
    private func makeTempDir(_ label: String = UUID().uuidString) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prism-scanner-opt-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    private func makeMinimalT3SQLite(at url: URL, threads: [(id: String, title: String, updatedAt: Int64, msgText: String)]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        guard let db else { return }
        defer { sqlite3_close_v2(db) }

        let schema = """
        CREATE TABLE IF NOT EXISTS threads (
            id TEXT PRIMARY KEY,
            title TEXT,
            project_path TEXT,
            created_at_ms INTEGER,
            updated_at_ms INTEGER
        );
        CREATE TABLE IF NOT EXISTS messages (
            thread_id TEXT,
            role TEXT,
            content TEXT,
            timestamp_ms INTEGER
        );
        """
        sqlite3_exec(db, schema, nil, nil, nil)
        sqlite3_exec(db, "DELETE FROM messages; DELETE FROM threads;", nil, nil, nil)

        for t in threads {
            let escapedTitle = t.title.replacingOccurrences(of: "'", with: "''")
            let escapedMsg = t.msgText.replacingOccurrences(of: "'", with: "''")
            sqlite3_exec(
                db,
                "INSERT INTO threads (id, title, project_path, created_at_ms, updated_at_ms) VALUES ('\(t.id)', '\(escapedTitle)', '/tmp/proj', \(t.updatedAt), \(t.updatedAt));",
                nil, nil, nil
            )
            sqlite3_exec(
                db,
                "INSERT INTO messages (thread_id, role, content, timestamp_ms) VALUES ('\(t.id)', 'user', '\(escapedMsg)', \(t.updatedAt));",
                nil, nil, nil
            )
        }
    }

    // MARK: - Schema Migration & WAL Cursor Detection

    @Test func scanCursorsSchemaMigrationPreservesLegacyRows() throws {
        let dir = try makeTempDir("migration")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("legacy.sqlite")

        // Create legacy scan_cursors table without new columns.
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        if let db {
            sqlite3_exec(db, """
            CREATE TABLE scan_cursors (
                path TEXT PRIMARY KEY,
                mtime_ms INTEGER NOT NULL,
                size_bytes INTEGER NOT NULL,
                last_offset INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            INSERT INTO scan_cursors (path, mtime_ms, size_bytes, last_offset, updated_at_ms)
            VALUES ('/tmp/old.jsonl', 1000, 200, 200, 1001);
            """, nil, nil, nil)
            sqlite3_close_v2(db)
        }

        let store = try AISessionStore(databaseURL: dbURL)
        let oldCursor = store.getScanCursor(for: "/tmp/old.jsonl")
        #expect(oldCursor != nil)
        #expect(oldCursor?.mtimeMs == 1000)
        #expect(oldCursor?.sizeBytes == 200)
        #expect(oldCursor?.walMtimeMs == 0)
        #expect(oldCursor?.walSizeBytes == 0)
        #expect(oldCursor?.fileInode == 0)

        let updated = AISessionScanCursor(
            path: "/tmp/new.sqlite",
            mtimeMs: 2000,
            sizeBytes: 4096,
            lastOffset: 4096,
            updatedAtMs: 2001,
            walMtimeMs: 2050,
            walSizeBytes: 8192,
            fileInode: 123456
        )
        store.saveScanCursors([updated])
        let loaded = store.getScanCursor(for: "/tmp/new.sqlite")
        #expect(loaded == updated)
    }

    @Test func walSidecarChangeTriggersRescanAndWatermarkFiltersUnchangedThreads() throws {
        let home = try makeTempDir("wal")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try AISessionStore(databaseURL: home.appendingPathComponent("hub.sqlite"))
        let adapters = AISessionAdapters(homeDirectory: home, nodeID: "node1", nodeName: "mac")

        let t3DB = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
        try makeMinimalT3SQLite(at: t3DB, threads: [
            (id: "t1", title: "Thread One", updatedAt: 100_000, msgText: "first message"),
        ])

        // Enable WAL mode and keep a writer connection open so subsequent inserts land in -wal only.
        var writerDB: OpaquePointer?
        #expect(sqlite3_open_v2(t3DB.path, &writerDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { if let writerDB { sqlite3_close_v2(writerDB) } }
        sqlite3_exec(writerDB, "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; PRAGMA synchronous = NORMAL;", nil, nil, nil)

        var cfg = AISessionConfig()
        cfg.enabledTools = ["t3code"]
        cfg.deduplicateOrchestrators = false

        // First scan picks up t1 and records initial main + WAL cursor.
        let scan1 = adapters.scanIncremental(config: cfg, existingCursors: [:], dirtyPaths: nil, store: store, forceFullRescan: false)
        #expect(scan1.sessions.count == 1)
        try store.upsertSessions(scan1.sessions)
        store.saveScanCursors(scan1.updatedCursors)

        // Second scan with no main or WAL changes skips DB entirely.
        let cursors1 = store.allScanCursors()
        let scan2 = adapters.scanIncremental(config: cfg, existingCursors: cursors1, dirtyPaths: nil, store: store, forceFullRescan: false)
        #expect(scan2.sessions.isEmpty)
        #expect(scan2.updatedCursors.isEmpty)

        // Insert t2 directly into WAL without checkpointing main DB file.
        sqlite3_exec(
            writerDB,
            """
            INSERT INTO threads (id, title, project_path, created_at_ms, updated_at_ms) VALUES ('t2', 'Thread Two', '/tmp/proj', 200000, 200000);
            INSERT INTO messages (thread_id, role, content, timestamp_ms) VALUES ('t2', 'user', 'second message', 200000);
            """,
            nil, nil, nil
        )

        let scan3 = adapters.scanIncremental(config: cfg, existingCursors: cursors1, dirtyPaths: nil, store: store, forceFullRescan: false)
        // Because -wal changed, DB WAS rescanned, AND watermark filtered out unchanged t1, returning only t2!
        #expect(scan3.sessions.count == 1)
        #expect(scan3.sessions.first?.rawSessionID == "t2")
        let updatedCursor = scan3.updatedCursors.first { $0.path == t3DB.path }
        #expect((updatedCursor?.walSizeBytes ?? 0) > 0)
    }

    // MARK: - Antigravity Direct Lookup (Ignore scratch/)

    @Test func antigravityDirectLookupIgnoresScratchAndArtifacts() throws {
        let home = try makeTempDir("ag-direct")
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default

        let brain = home.appendingPathComponent(".gemini/antigravity/brain")
        let validTranscript = brain.appendingPathComponent("conv-real/.system_generated/logs/transcript.jsonl")
        let scratchDecoy = brain.appendingPathComponent("conv-real/scratch/.system_generated/logs/transcript.jsonl")
        let artifactDecoy = brain.appendingPathComponent("conv-real/artifacts/nested/transcript.jsonl")

        try fm.createDirectory(at: validTranscript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: scratchDecoy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: artifactDecoy.deletingLastPathComponent(), withIntermediateDirectories: true)

        let validLine = "{\"role\":\"user\",\"content\":\"Real prompt\",\"timestamp_ms\":1700000001000}\n"
        let decoyLine = "{\"role\":\"user\",\"content\":\"Decoy prompt\",\"timestamp_ms\":1700000002000}\n"
        try validLine.write(to: validTranscript, atomically: true, encoding: .utf8)
        try decoyLine.write(to: scratchDecoy, atomically: true, encoding: .utf8)
        try decoyLine.write(to: artifactDecoy, atomically: true, encoding: .utf8)

        let adapters = AISessionAdapters(homeDirectory: home, nodeID: "node1", nodeName: "mac")
        var cfg = AISessionConfig()
        cfg.enabledTools = ["antigravity"]

        let result = adapters.scanIncremental(config: cfg, existingCursors: [:], dirtyPaths: nil, store: nil, forceFullRescan: false)
        #expect(result.sessions.count == 1)
        #expect(result.sessions.first?.rawSessionID == "conv-real")
        #expect(result.sessions.first?.turns.first?.userText == "Real prompt")
    }

    // MARK: - JSONL Tail Append, Partial Line, and Truncation Fallback

    @Test func jsonlTailAppendHandlesCompletePartialAndTruncatedFiles() throws {
        let home = try makeTempDir("tail-append")
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let store = try AISessionStore(databaseURL: home.appendingPathComponent("hub.sqlite"))
        let adapters = AISessionAdapters(homeDirectory: home, nodeID: "node1", nodeName: "mac")

        let fileURL = home.appendingPathComponent(".claude/projects/demo/session-tail.jsonl")
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let line1 = "{\"sessionId\":\"session-tail\",\"cwd\":\"/tmp/demo\",\"timestamp\":1700000001000,\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"Turn one question\"}}\n"
        let line2 = "{\"sessionId\":\"session-tail\",\"cwd\":\"/tmp/demo\",\"timestamp\":1700000002000,\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-4\",\"content\":\"Turn one answer\"}}\n"
        try (line1 + line2).write(to: fileURL, atomically: true, encoding: .utf8)

        var cfg = AISessionConfig()
        cfg.enabledTools = ["claude"]
        cfg.deduplicateOrchestrators = false

        // Initial full scan.
        let scan1 = adapters.scanIncremental(config: cfg, existingCursors: [:], dirtyPaths: nil, store: store, forceFullRescan: false)
        #expect(scan1.sessions.count == 1)
        #expect(scan1.tailAppends.isEmpty)
        try store.upsertSessions(scan1.sessions)
        store.saveScanCursors(scan1.updatedCursors)

        #expect(scan1.updatedCursors.count == 1)
        let savedCursorPath = try #require(scan1.updatedCursors.first?.path)
        #expect(savedCursorPath.hasSuffix("/.claude/projects/demo/session-tail.jsonl"))
        let cur1 = try #require(store.getScanCursor(for: savedCursorPath))
        #expect(cur1.fileInode != 0)
        #expect(cur1.lastOffset == cur1.sizeBytes)

        // Append a PARTIAL line without trailing newline.
        let partial = "{\"sessionId\":\"session-tail\",\"timestamp\":1700000003000,\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"Partial"
        let fh1 = try FileHandle(forWritingTo: fileURL)
        try fh1.seekToEnd()
        try fh1.write(contentsOf: Data(partial.utf8))
        try fh1.close()

        let scanPartial = adapters.scanIncremental(config: cfg, existingCursors: store.allScanCursors(), dirtyPaths: nil, store: store, forceFullRescan: false)
        #expect(scanPartial.sessions.isEmpty)
        #expect(scanPartial.tailAppends.isEmpty)
        // Cursor must NOT have been advanced past the incomplete trailing line.
        #expect(scanPartial.updatedCursors.isEmpty)

        // Finish writing the partial line + newline + assistant reply.
        let finish = " turn two\"}}\n{\"sessionId\":\"session-tail\",\"timestamp\":1700000004000,\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-4-opus\",\"content\":\"Turn two answer\"}}\n"
        let fh2 = try FileHandle(forWritingTo: fileURL)
        try fh2.seekToEnd()
        try fh2.write(contentsOf: Data(finish.utf8))
        try fh2.close()

        let scanAppend = adapters.scanIncremental(config: cfg, existingCursors: store.allScanCursors(), dirtyPaths: nil, store: store, forceFullRescan: false)
        #expect(scanAppend.sessions.isEmpty)
        #expect(scanAppend.tailAppends.count == 1)
        let append = try #require(scanAppend.tailAppends.first)
        #expect(append.newTurns.count == 1)
        #expect(append.newTurns.first?.turnIndex == 2)
        #expect(append.newTurns.first?.userText == "Partial turn two")
        #expect(append.newTurns.first?.assistantText == "Turn two answer")
        #expect(append.models.contains("claude-4-opus"))

        try store.applyTailAppends(scanAppend.tailAppends)
        store.saveScanCursors(scanAppend.updatedCursors)

        let hydratedAfterAppend = store.isSessionTurnsHydrated(globalID: "node1:claude:session-tail")
        #expect(hydratedAfterAppend.exists == true)
        #expect(hydratedAfterAppend.hydrated == true)

        let snapshotAfterAppend = store.loadSessionDetailSnapshot(globalID: "node1:claude:session-tail")
        #expect(snapshotAfterAppend.hydrated == true)
        #expect(snapshotAfterAppend.turnsCursor == -1)
        #expect(snapshotAfterAppend.session?.turns.count == 2)

        let detailAfterAppend = try #require(store.sessionDetail(globalID: "node1:claude:session-tail"))
        #expect(detailAfterAppend.turnCount == 2)
        #expect(detailAfterAppend.turns.count == 2)
        #expect(detailAfterAppend.turns[1].userText == "Partial turn two")

        // Verify FTS picked up the tail-appended text!
        let ftsHits = store.querySessions(AISessionQueryFilter(query: "Partial turn two"))
        #expect(ftsHits.count == 1)

        // Now truncate & rewrite the file -> must safely fall back to full file parse.
        let rewritten = "{\"sessionId\":\"session-tail\",\"cwd\":\"/tmp/demo\",\"timestamp\":1700000010000,\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"Fresh rewritten\"}}\n"
        try rewritten.write(to: fileURL, atomically: false, encoding: .utf8)

        let scanTrunc = adapters.scanIncremental(config: cfg, existingCursors: store.allScanCursors(), dirtyPaths: nil, store: store, forceFullRescan: false)
        #expect(scanTrunc.tailAppends.isEmpty)
        #expect(scanTrunc.sessions.count == 1)
        #expect(scanTrunc.sessions.first?.turns.count == 1)
        #expect(scanTrunc.sessions.first?.turns.first?.userText == "Fresh rewritten")
    }

    // MARK: - Lightweight Dedup Candidates & Reconcile Incremental

    @Test func dedupCandidatesAndReconcileIncrementalMatchWithoutLoadingTurns() throws {
        let dir = try makeTempDir("dedup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AISessionStore(databaseURL: dir.appendingPathComponent("hub.sqlite"))

        let runner = CanonicalSession(
            globalID: "node1:codex:r1",
            rawSessionID: "r1",
            nodeID: "node1",
            nodeName: "mac",
            platform: "macos",
            tool: "codex",
            projectPath: "/Users/dev/PrismKit",
            title: "Build Feature",
            startedAtMs: 1_700_000_000_000,
            updatedAtMs: 1_700_000_010_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_700_000_000_000, userText: "Optimize the disk scanner", assistantText: "Sure!")
            ]
        )
        try store.upsertSessions([runner])

        let candidates = store.dedupCandidates(nodeID: "node1")
        #expect(candidates.count == 1)
        #expect(candidates[0].firstUserText == "Optimize the disk scanner")
        #expect(candidates[0].viaOrchestrator == nil)

        // Incoming orchestrator matches existing runner via heuristic (same project, prompt, |Δt| <= 15s).
        let orchMatch = CanonicalSession(
            globalID: "node1:t3code:o1",
            rawSessionID: "o1",
            nodeID: "node1",
            nodeName: "mac",
            platform: "macos",
            tool: "t3code",
            projectPath: "/Users/dev/PrismKit",
            title: "T3 Build Feature",
            startedAtMs: 1_700_000_005_000,
            updatedAtMs: 1_700_000_015_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_700_000_005_000, userText: "optimize  the disk scanner", assistantText: "On it")
            ]
        )
        // Incoming orchestrator matching by explicit |child: hint.
        let orchChild = CanonicalSession(
            globalID: "node1:alma:o2",
            rawSessionID: "o2|child:r1",
            nodeID: "node1",
            nodeName: "mac",
            platform: "macos",
            tool: "alma",
            projectPath: "/other/path",
            title: "Alma Child Link",
            startedAtMs: 1_700_000_999_000,
            updatedAtMs: 1_700_000_999_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_700_000_999_000, userText: "Different prompt", assistantText: "Linked")
            ]
        )
        // Unmatched orchestrator with |child: hint should have hint stripped in output.
        let orchStandalone = CanonicalSession(
            globalID: "node1:t3code:o3",
            rawSessionID: "o3|child:nonexistent",
            nodeID: "node1",
            nodeName: "mac",
            platform: "macos",
            tool: "t3code",
            projectPath: "/Users/dev/Other",
            title: "Standalone",
            startedAtMs: 1_700_001_000_000,
            updatedAtMs: 1_700_001_000_000,
            turns: [
                CanonicalTurn(turnIndex: 1, timestampMs: 1_700_001_000_000, userText: "Unrelated task", assistantText: "Done")
            ]
        )

        let reconciled = AISessionDeduplicator.reconcileIncremental(
            scanned: [orchMatch, orchChild, orchStandalone],
            existingCandidates: candidates
        )
        #expect(reconciled.absorbedGlobalIDs == ["node1:t3code:o1", "node1:alma:o2"])
        #expect(reconciled.sessionsToUpsert.count == 1)
        #expect(reconciled.sessionsToUpsert.first?.rawSessionID == "o3")
        #expect(reconciled.orchestratorTagsToUpdate.count == 1)
        #expect(reconciled.orchestratorTagsToUpdate.first?.globalID == "node1:codex:r1")

        if let tag = reconciled.orchestratorTagsToUpdate.first {
            try store.updateViaOrchestrator(globalID: tag.globalID, viaOrchestrator: tag.viaOrchestrator)
        }
        let reloaded = store.sessionSummaryForTailAppend(globalID: "node1:codex:r1")
        #expect(reloaded?.viaOrchestrator == "t3code")
        #expect(reloaded?.turns.isEmpty == true)
        #expect(reloaded?.turnCount == 1)
    }

    // MARK: - FSEvents File Watcher

    @Test func fileWatcherDetectsDirtyPathsAndSupportsDrain() async throws {
        let dir = try makeTempDir("watcher")
        defer { try? FileManager.default.removeItem(at: dir) }

        let received = Locked<Set<String>>([])
        let watcher = AISessionFileWatcher(debounceSeconds: 0.2) { paths in
            received.update { $0.formUnion(paths) }
        }
        defer { watcher.stop() }

        let missing = dir.appendingPathComponent("does-not-exist").path
        watcher.start(paths: [dir.path, missing])
        #expect(watcher.isActive)

        let target = dir.appendingPathComponent("session.jsonl")
        try "hello\n".write(to: target, atomically: true, encoding: .utf8)
        let canonicalTarget = AISessionFileWatcher.canonicalPath(target.path)

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if received.get().contains(where: { $0 == canonicalTarget || $0.hasSuffix("/session.jsonl") }) {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(received.get().contains(where: { $0 == canonicalTarget || $0.hasSuffix("/session.jsonl") }))

        // Second write drained synchronously before debounce fires (or delivered via callback under load).
        let target2 = dir.appendingPathComponent("second.jsonl")
        try "world\n".write(to: target2, atomically: true, encoding: .utf8)
        let secondDeadline = Date().addingTimeInterval(3.0)
        var sawSecond = false
        while Date() < secondDeadline {
            let drained = watcher.drainPendingDirtyPaths()
            if drained.contains(where: { $0.hasSuffix("/second.jsonl") })
                || received.get().contains(where: { $0.hasSuffix("/second.jsonl") }) {
                sawSecond = true
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(sawSecond)

        watcher.stop()
        #expect(!watcher.isActive)
    }
}
