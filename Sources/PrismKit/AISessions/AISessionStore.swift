// SPDX-License-Identifier: MIT

import Foundation
import SQLite3

struct AISessionScanCursor: Equatable, Sendable {
    var path: String
    var mtimeMs: Int64
    var sizeBytes: Int64
    var lastOffset: Int64
    var updatedAtMs: Int64
    var walMtimeMs: Int64 = 0
    var walSizeBytes: Int64 = 0
    var fileInode: UInt64 = 0
}

struct AISessionDedupCandidate: Equatable, Sendable {
    var globalID: String
    var rawSessionID: String
    var nodeID: String
    var tool: String
    var viaOrchestrator: String?
    var projectPath: String
    var startedAtMs: Int64
    var updatedAtMs: Int64
    var turnCount: Int
    var firstUserText: String
}

struct AISessionTailAppend: Equatable, Sendable {
    var globalID: String
    var newTurns: [CanonicalTurn]
    var updatedAtMs: Int64
    var turnCount: Int
    var models: [String]
    var touchedFiles: [String]
    var title: String
    var gitBranch: String
    var projectPath: String
    var projectName: String
}

struct AISessionQueryFilter: Sendable {
    var query: String = ""
    var nodeID: String? = nil
    var tools: [String] = []
    var project: String? = nil
    var days: Int = 0
    var limit: Int = 50
    var includeTurns: Bool = false

    init(
        query: String = "",
        nodeID: String? = nil,
        tools: [String] = [],
        project: String? = nil,
        days: Int = 0,
        limit: Int = 50,
        includeTurns: Bool = false
    ) {
        self.query = query
        self.nodeID = nodeID
        self.tools = tools
        self.project = project
        self.days = days
        self.limit = limit
        self.includeTurns = includeTurns
    }
}

final class AISessionStore: @unchecked Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    let databaseURL: URL
    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.aisessions.store", qos: .userInitiated)
    private var db: OpaquePointer?

    init(databaseURL: URL = AISessionConfigStore.defaultDatabaseURL) throws {
        self.databaseURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.flatMap { sqlite3_errmsg($0).map { String(cString: $0) } } ?? "open failed"
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "AISessionStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: message])
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)
        try createSchema()
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func createSchema() throws {
        let sql = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;

        CREATE TABLE IF NOT EXISTS sessions (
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

        CREATE TABLE IF NOT EXISTS session_turns (
            global_id TEXT NOT NULL,
            turn_index INTEGER NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            user_text TEXT NOT NULL,
            assistant_text TEXT NOT NULL,
            tool_summary_json TEXT NOT NULL,
            PRIMARY KEY (global_id, turn_index),
            FOREIGN KEY (global_id) REFERENCES sessions(global_id) ON DELETE CASCADE
        );

        CREATE VIRTUAL TABLE IF NOT EXISTS sessions_fts USING fts5(
            global_id UNINDEXED,
            title,
            project_name,
            content,
            tokenize='unicode61'
        );

        CREATE TABLE IF NOT EXISTS scan_cursors (
            path TEXT PRIMARY KEY,
            mtime_ms INTEGER NOT NULL,
            size_bytes INTEGER NOT NULL,
            last_offset INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            wal_mtime_ms INTEGER NOT NULL DEFAULT 0,
            wal_size_bytes INTEGER NOT NULL DEFAULT 0,
            file_inode INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS node_cursors (
            node_id TEXT PRIMARY KEY,
            last_cursor_ms INTEGER NOT NULL,
            last_cursor_id TEXT NOT NULL DEFAULT '',
            last_synced_at_ms INTEGER NOT NULL,
            cached_session_count INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS store_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """
        try exec(sql)
        try migrateScanCursorsSchema()
        try migrateSyncV2Schema()
        try createIndexes()
    }

    private func createIndexes() throws {
        let sql = """
        CREATE INDEX IF NOT EXISTS idx_sessions_updated ON sessions(updated_at_ms DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_updated_asc ON sessions(updated_at_ms ASC, global_id ASC);
        CREATE INDEX IF NOT EXISTS idx_sessions_pending_turns ON sessions(turns_synced_ms, updated_at_ms DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_synced ON sessions(synced_at_ms ASC, global_id ASC);
        CREATE INDEX IF NOT EXISTS idx_sessions_node ON sessions(node_id, updated_at_ms DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_tool ON sessions(tool, updated_at_ms DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_project ON sessions(project_name, updated_at_ms DESC);
        """
        try exec(sql)
    }

    private func migrateSyncV2Schema() throws {
        var sessionColumns = Set<String>()
        try withStatement("PRAGMA table_info(sessions);") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                sessionColumns.insert(colString(stmt, 1).lowercased())
            }
        }
        let sessionAdds: [(name: String, ddl: String)] = [
            ("synced_at_ms", "ALTER TABLE sessions ADD COLUMN synced_at_ms INTEGER NOT NULL DEFAULT 0;"),
            ("origin_via_node_id", "ALTER TABLE sessions ADD COLUMN origin_via_node_id TEXT NOT NULL DEFAULT '';"),
            ("turns_synced_ms", "ALTER TABLE sessions ADD COLUMN turns_synced_ms INTEGER NOT NULL DEFAULT 0;"),
            ("turns_cursor", "ALTER TABLE sessions ADD COLUMN turns_cursor INTEGER NOT NULL DEFAULT -1;"),
            ("turns_target_ms", "ALTER TABLE sessions ADD COLUMN turns_target_ms INTEGER NOT NULL DEFAULT 0;"),
        ]
        var addedSynced = false
        var addedTurnsSynced = false
        for add in sessionAdds where !sessionColumns.contains(add.name) {
            try exec(add.ddl)
            if add.name == "synced_at_ms" { addedSynced = true }
            if add.name == "turns_synced_ms" { addedTurnsSynced = true }
        }
        if addedSynced {
            try exec("UPDATE sessions SET synced_at_ms = updated_at_ms WHERE synced_at_ms = 0;")
        }
        if addedTurnsSynced {
            try exec("UPDATE sessions SET turns_synced_ms = updated_at_ms WHERE turn_count = 0 OR EXISTS (SELECT 1 FROM session_turns WHERE session_turns.global_id = sessions.global_id);")
        }
        // Repair locally tail-appended rows where updated_at_ms moved past turns_synced_ms without updating hydration state.
        var needsTailRepair = false
        try? withStatement("""
        SELECT 1 FROM sessions
        WHERE turns_synced_ms < updated_at_ms
          AND origin_via_node_id = ''
          AND turns_cursor = -1
          AND turns_target_ms = 0
          AND turn_count > 0
        LIMIT 1;
        """) { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                needsTailRepair = true
            }
        }
        if needsTailRepair {
            try exec("""
            UPDATE sessions
            SET turns_synced_ms = updated_at_ms
            WHERE turns_synced_ms < updated_at_ms
              AND origin_via_node_id = ''
              AND turns_cursor = -1
              AND turns_target_ms = 0
              AND turn_count > 0
              AND (SELECT COUNT(*) FROM session_turns t WHERE t.global_id = sessions.global_id) >= turn_count;
            """)
        }
        var cursorColumns = Set<String>()
        try withStatement("PRAGMA table_info(node_cursors);") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                cursorColumns.insert(colString(stmt, 1).lowercased())
            }
        }
        if !cursorColumns.contains("last_cursor_id") {
            try exec("ALTER TABLE node_cursors ADD COLUMN last_cursor_id TEXT NOT NULL DEFAULT '';")
        }
    }

    private func migrateScanCursorsSchema() throws {
        var existingColumns = Set<String>()
        try withStatement("PRAGMA table_info(scan_cursors);") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                existingColumns.insert(colString(stmt, 1).lowercased())
            }
        }
        let additions: [(name: String, ddl: String)] = [
            ("wal_mtime_ms", "ALTER TABLE scan_cursors ADD COLUMN wal_mtime_ms INTEGER NOT NULL DEFAULT 0;"),
            ("wal_size_bytes", "ALTER TABLE scan_cursors ADD COLUMN wal_size_bytes INTEGER NOT NULL DEFAULT 0;"),
            ("file_inode", "ALTER TABLE scan_cursors ADD COLUMN file_inode INTEGER NOT NULL DEFAULT 0;"),
        ]
        for add in additions where !existingColumns.contains(add.name) {
            try exec(add.ddl)
        }
    }

    // MARK: - Metadata & Reconciliation

    func getMeta(_ key: String) -> String? {
        queue.sync {
            var value: String?
            try? withStatement("SELECT value FROM store_meta WHERE key = ? LIMIT 1;") { stmt in
                bindText(stmt, 1, key)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    value = colString(stmt, 0)
                }
            }
            return value
        }
    }

    func setMeta(_ key: String, value: String) {
        queue.sync {
            try? withStatement("""
            INSERT INTO store_meta (key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """) { stmt in
                bindText(stmt, 1, key)
                bindText(stmt, 2, value)
                try stepDone(stmt)
            }
        }
    }

    func clearScanCursors() {
        queue.sync {
            try? exec("DELETE FROM scan_cursors;")
        }
    }

    func deleteSessions(globalIDs: [String]) throws {
        let unique = Array(Set(globalIDs)).filter { !$0.isEmpty }
        guard !unique.isEmpty else { return }
        try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for gid in unique {
                    try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, gid)
                        try stepDone(stmt)
                    }
                    try withStatement("DELETE FROM sessions WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, gid)
                        try stepDone(stmt)
                    }
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    func allSessions(nodeID: String, includeTurns: Bool = false) -> [CanonicalSession] {
        queue.sync {
            var items: [CanonicalSession] = []
            try? withStatement("""
            SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                   project_path, project_name, git_branch, title, models_json, touched_files_json,
                   started_at_ms, updated_at_ms, turn_count
            FROM sessions WHERE node_id = ? ORDER BY updated_at_ms DESC, global_id ASC;
            """) { stmt in
                bindText(stmt, 1, nodeID)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    items.append(decodeSessionRow(stmt))
                }
            }
            if includeTurns {
                for i in items.indices {
                    items[i].turns = fetchTurnsLocked(globalID: items[i].globalID)
                }
            }
            return items
        }
    }

    func pruneSessions(nodeID: String, keepingGlobalIDs: Set<String>) throws {
        try queue.sync {
            var existingIDs: [String] = []
            try withStatement("SELECT global_id FROM sessions WHERE node_id = ?;") { stmt in
                bindText(stmt, 1, nodeID)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    existingIDs.append(colString(stmt, 0))
                }
            }
            let stale = existingIDs.filter { !keepingGlobalIDs.contains($0) }
            guard !stale.isEmpty else { return }
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for gid in stale {
                    try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, gid)
                        try stepDone(stmt)
                    }
                    try withStatement("DELETE FROM sessions WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, gid)
                        try stepDone(stmt)
                    }
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: - Writes

    private func nextSyncedAtMsLocked() -> Int64 {
        var maxSynced: Int64 = 0
        try? withStatement("SELECT COALESCE(MAX(synced_at_ms), 0) FROM sessions;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                maxSynced = sqlite3_column_int64(stmt, 0)
            }
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return max(now, maxSynced + 1)
    }

    func upsertSessions(_ sessions: [CanonicalSession], viaNodeID: String = "") throws {
        guard !sessions.isEmpty else { return }
        try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let encoder = JSONEncoder()
                let batchSyncMs = nextSyncedAtMsLocked()
                for session in sessions {
                    let modelsJSON = String(data: (try? encoder.encode(session.models)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                    let filesJSON = String(data: (try? encoder.encode(session.touchedFiles)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                    var effectiveTurnCount = max(session.turnCount, session.turns.count)
                    let ftsTurns: [CanonicalTurn]
                    var nextTurnsSyncedMs: Int64 = session.updatedAtMs
                    var nextTurnsCursor: Int64 = -1
                    var nextTurnsTargetMs: Int64 = 0
                    if session.turns.isEmpty {
                        let existingTurns = fetchTurnsLocked(globalID: session.globalID)
                        ftsTurns = existingTurns
                        var existingCount = existingTurns.count
                        var existingTurnsSyncedMs: Int64 = 0
                        var existingTurnsCursor: Int64 = -1
                        var existingTurnsTargetMs: Int64 = 0
                        try? withStatement("SELECT turn_count, turns_synced_ms, turns_cursor, turns_target_ms FROM sessions WHERE global_id = ? LIMIT 1;") { stmt in
                            bindText(stmt, 1, session.globalID)
                            if sqlite3_step(stmt) == SQLITE_ROW {
                                existingCount = max(existingCount, Int(sqlite3_column_int64(stmt, 0)))
                                existingTurnsSyncedMs = sqlite3_column_int64(stmt, 1)
                                existingTurnsCursor = sqlite3_column_int64(stmt, 2)
                                existingTurnsTargetMs = sqlite3_column_int64(stmt, 3)
                            }
                        }
                        effectiveTurnCount = max(effectiveTurnCount, existingCount)
                        if effectiveTurnCount == 0 {
                            nextTurnsSyncedMs = session.updatedAtMs
                        } else if existingTurnsSyncedMs >= session.updatedAtMs {
                            nextTurnsSyncedMs = existingTurnsSyncedMs
                        } else {
                            nextTurnsSyncedMs = existingTurnsSyncedMs
                            nextTurnsCursor = existingTurnsCursor
                            nextTurnsTargetMs = existingTurnsTargetMs
                        }
                    } else {
                        ftsTurns = session.turns
                    }

                    try withStatement("""
                    INSERT INTO sessions (
                        global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                        project_path, project_name, git_branch, title, models_json, touched_files_json,
                        started_at_ms, updated_at_ms, turn_count, synced_at_ms, origin_via_node_id,
                        turns_synced_ms, turns_cursor, turns_target_ms
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(global_id) DO UPDATE SET
                        raw_session_id = excluded.raw_session_id,
                        node_id = excluded.node_id,
                        node_name = excluded.node_name,
                        platform = excluded.platform,
                        tool = excluded.tool,
                        via_orchestrator = excluded.via_orchestrator,
                        project_path = excluded.project_path,
                        project_name = excluded.project_name,
                        git_branch = excluded.git_branch,
                        title = excluded.title,
                        models_json = excluded.models_json,
                        touched_files_json = excluded.touched_files_json,
                        started_at_ms = excluded.started_at_ms,
                        updated_at_ms = excluded.updated_at_ms,
                        turn_count = excluded.turn_count,
                        synced_at_ms = excluded.synced_at_ms,
                        origin_via_node_id = excluded.origin_via_node_id,
                        turns_synced_ms = excluded.turns_synced_ms,
                        turns_cursor = excluded.turns_cursor,
                        turns_target_ms = excluded.turns_target_ms;
                    """) { stmt in
                        bindText(stmt, 1, session.globalID)
                        bindText(stmt, 2, session.rawSessionID)
                        bindText(stmt, 3, session.nodeID)
                        bindText(stmt, 4, session.nodeName)
                        bindText(stmt, 5, session.platform)
                        bindText(stmt, 6, session.tool.lowercased())
                        bindOptionalText(stmt, 7, session.viaOrchestrator)
                        bindText(stmt, 8, session.projectPath)
                        bindText(stmt, 9, session.projectName)
                        bindText(stmt, 10, session.gitBranch)
                        bindText(stmt, 11, session.title)
                        bindText(stmt, 12, modelsJSON)
                        bindText(stmt, 13, filesJSON)
                        sqlite3_bind_int64(stmt, 14, session.startedAtMs)
                        sqlite3_bind_int64(stmt, 15, session.updatedAtMs)
                        sqlite3_bind_int64(stmt, 16, Int64(effectiveTurnCount))
                        sqlite3_bind_int64(stmt, 17, batchSyncMs)
                        bindText(stmt, 18, viaNodeID)
                        sqlite3_bind_int64(stmt, 19, nextTurnsSyncedMs)
                        sqlite3_bind_int64(stmt, 20, nextTurnsCursor)
                        sqlite3_bind_int64(stmt, 21, nextTurnsTargetMs)
                        try stepDone(stmt)
                    }

                    if !session.turns.isEmpty {
                        try withStatement("DELETE FROM session_turns WHERE global_id = ?;") { stmt in
                            bindText(stmt, 1, session.globalID)
                            try stepDone(stmt)
                        }
                        for turn in session.turns {
                            let summaryJSON = String(data: (try? encoder.encode(turn.toolSummary)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                            try withStatement("""
                            INSERT OR REPLACE INTO session_turns (
                                global_id, turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
                            ) VALUES (?, ?, ?, ?, ?, ?);
                            """) { stmt in
                                bindText(stmt, 1, session.globalID)
                                sqlite3_bind_int64(stmt, 2, Int64(turn.turnIndex))
                                sqlite3_bind_int64(stmt, 3, turn.timestampMs)
                                bindText(stmt, 4, turn.userText)
                                bindText(stmt, 5, turn.assistantText)
                                bindText(stmt, 6, summaryJSON)
                                try stepDone(stmt)
                            }
                        }
                    }

                    try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, session.globalID)
                        try stepDone(stmt)
                    }

                    let rawContent = ftsTurns.map { turn in
                        [turn.userText, turn.assistantText, turn.toolSummary.joined(separator: " ")]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                    }.joined(separator: "\n")
                    let filesText = session.touchedFiles.joined(separator: " ")
                    let fullContent = [rawContent, filesText, session.projectPath, session.tool, session.viaOrchestrator ?? ""]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")

                    try withStatement("INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);") { stmt in
                        bindText(stmt, 1, session.globalID)
                        bindText(stmt, 2, Self.tokenizeForFTS(session.title))
                        bindText(stmt, 3, Self.tokenizeForFTS(session.projectName))
                        bindText(stmt, 4, Self.tokenizeForFTS(fullContent))
                        try stepDone(stmt)
                    }
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    @discardableResult
    func upsertSessionSummaries(_ sessions: [CanonicalSession], viaNodeID: String) throws -> Int {
        guard !sessions.isEmpty else { return 0 }
        return try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let encoder = JSONEncoder()
                var batchSyncMs: Int64 = 0
                var changed = 0
                for raw in sessions {
                    var session = raw.summaryOnly
                    guard !session.globalID.isEmpty else { continue }

                    var found = false
                    var existingUpdatedAt: Int64 = 0
                    var existingTurnCount = 0
                    var existingTurnsSyncedMs: Int64 = 0
                    var existingTurnsCursor: Int64 = -1
                    var existingTurnsTargetMs: Int64 = 0
                    var existingTitle = ""
                    var existingOriginVia = ""
                    try? withStatement("""
                    SELECT updated_at_ms, turn_count, turns_synced_ms, turns_cursor, turns_target_ms, title, origin_via_node_id
                    FROM sessions WHERE global_id = ? LIMIT 1;
                    """) { stmt in
                        bindText(stmt, 1, session.globalID)
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            found = true
                            existingUpdatedAt = sqlite3_column_int64(stmt, 0)
                            existingTurnCount = Int(sqlite3_column_int64(stmt, 1))
                            existingTurnsSyncedMs = sqlite3_column_int64(stmt, 2)
                            existingTurnsCursor = sqlite3_column_int64(stmt, 3)
                            existingTurnsTargetMs = sqlite3_column_int64(stmt, 4)
                            existingTitle = colString(stmt, 5)
                            existingOriginVia = colString(stmt, 6)
                        }
                    }

                    if found {
                        if session.updatedAtMs < existingUpdatedAt { continue }
                        if session.updatedAtMs == existingUpdatedAt && session.turnCount < existingTurnCount { continue }
                        if session.updatedAtMs == existingUpdatedAt && existingTurnCount > session.turnCount {
                            session.turnCount = existingTurnCount
                        }
                    }

                    var nextTurnsSyncedMs: Int64 = 0
                    var nextTurnsCursor: Int64 = -1
                    var nextTurnsTargetMs: Int64 = session.updatedAtMs
                    if session.turnCount == 0 {
                        nextTurnsSyncedMs = session.updatedAtMs
                        nextTurnsTargetMs = 0
                    } else if found && existingTurnsSyncedMs >= session.updatedAtMs {
                        nextTurnsSyncedMs = existingTurnsSyncedMs
                        nextTurnsTargetMs = 0
                    } else if found && existingTurnsTargetMs == session.updatedAtMs {
                        nextTurnsSyncedMs = existingTurnsSyncedMs
                        nextTurnsCursor = existingTurnsCursor
                        nextTurnsTargetMs = existingTurnsTargetMs
                    }

                    if found &&
                        session.updatedAtMs == existingUpdatedAt &&
                        session.turnCount == existingTurnCount &&
                        session.title == existingTitle &&
                        existingTurnsSyncedMs >= nextTurnsSyncedMs {
                        if existingOriginVia.isEmpty && !viaNodeID.isEmpty {
                            try? withStatement("UPDATE sessions SET origin_via_node_id = ? WHERE global_id = ?;") { stmt in
                                bindText(stmt, 1, viaNodeID)
                                bindText(stmt, 2, session.globalID)
                                try stepDone(stmt)
                            }
                        }
                        continue
                    }

                    if batchSyncMs == 0 {
                        batchSyncMs = nextSyncedAtMsLocked()
                    }
                    let modelsJSON = String(data: (try? encoder.encode(session.models)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                    let filesJSON = String(data: (try? encoder.encode(session.touchedFiles)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                    try withStatement("""
                    INSERT INTO sessions (
                        global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                        project_path, project_name, git_branch, title, models_json, touched_files_json,
                        started_at_ms, updated_at_ms, turn_count, synced_at_ms, origin_via_node_id,
                        turns_synced_ms, turns_cursor, turns_target_ms
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(global_id) DO UPDATE SET
                        raw_session_id = excluded.raw_session_id,
                        node_id = excluded.node_id,
                        node_name = excluded.node_name,
                        platform = excluded.platform,
                        tool = excluded.tool,
                        via_orchestrator = excluded.via_orchestrator,
                        project_path = excluded.project_path,
                        project_name = excluded.project_name,
                        git_branch = excluded.git_branch,
                        title = excluded.title,
                        models_json = excluded.models_json,
                        touched_files_json = excluded.touched_files_json,
                        started_at_ms = excluded.started_at_ms,
                        updated_at_ms = excluded.updated_at_ms,
                        turn_count = excluded.turn_count,
                        synced_at_ms = excluded.synced_at_ms,
                        origin_via_node_id = excluded.origin_via_node_id,
                        turns_synced_ms = excluded.turns_synced_ms,
                        turns_cursor = excluded.turns_cursor,
                        turns_target_ms = excluded.turns_target_ms;
                    """) { stmt in
                        bindText(stmt, 1, session.globalID)
                        bindText(stmt, 2, session.rawSessionID)
                        bindText(stmt, 3, session.nodeID)
                        bindText(stmt, 4, session.nodeName)
                        bindText(stmt, 5, session.platform)
                        bindText(stmt, 6, session.tool.lowercased())
                        bindOptionalText(stmt, 7, session.viaOrchestrator)
                        bindText(stmt, 8, session.projectPath)
                        bindText(stmt, 9, session.projectName)
                        bindText(stmt, 10, session.gitBranch)
                        bindText(stmt, 11, session.title)
                        bindText(stmt, 12, modelsJSON)
                        bindText(stmt, 13, filesJSON)
                        sqlite3_bind_int64(stmt, 14, session.startedAtMs)
                        sqlite3_bind_int64(stmt, 15, session.updatedAtMs)
                        sqlite3_bind_int64(stmt, 16, Int64(session.turnCount))
                        sqlite3_bind_int64(stmt, 17, batchSyncMs)
                        bindText(stmt, 18, viaNodeID)
                        sqlite3_bind_int64(stmt, 19, nextTurnsSyncedMs)
                        sqlite3_bind_int64(stmt, 20, nextTurnsCursor)
                        sqlite3_bind_int64(stmt, 21, nextTurnsTargetMs)
                        try stepDone(stmt)
                    }

                    let existingTurns = found ? fetchTurnsLocked(globalID: session.globalID) : []
                    try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, session.globalID)
                        try stepDone(stmt)
                    }
                    let rawContent = existingTurns.map { turn in
                        [turn.userText, turn.assistantText, turn.toolSummary.joined(separator: " ")]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                    }.joined(separator: "\n")
                    let filesText = session.touchedFiles.joined(separator: " ")
                    let fullContent = [rawContent, filesText, session.projectPath, session.tool, session.viaOrchestrator ?? ""]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                    try withStatement("INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);") { stmt in
                        bindText(stmt, 1, session.globalID)
                        bindText(stmt, 2, Self.tokenizeForFTS(session.title))
                        bindText(stmt, 3, Self.tokenizeForFTS(session.projectName))
                        bindText(stmt, 4, Self.tokenizeForFTS(fullContent))
                        try stepDone(stmt)
                    }
                    changed += 1
                }
                try exec("COMMIT;")
                return changed
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    func pendingTurnHydrations(nodeID: String, limit: Int) -> [AISessionPendingHydration] {
        let clamped = max(1, min(limit, 200))
        return queue.sync {
            var out: [AISessionPendingHydration] = []
            try? withStatement("""
            SELECT global_id, updated_at_ms, turns_cursor, turns_target_ms
            FROM sessions
            WHERE (node_id = ? OR origin_via_node_id = ?)
              AND turn_count > 0
              AND turns_synced_ms < updated_at_ms
            ORDER BY updated_at_ms DESC, global_id ASC
            LIMIT ?;
            """) { stmt in
                bindText(stmt, 1, nodeID)
                bindText(stmt, 2, nodeID)
                sqlite3_bind_int64(stmt, 3, Int64(clamped))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append(AISessionPendingHydration(
                        globalID: colString(stmt, 0),
                        updatedAtMs: sqlite3_column_int64(stmt, 1),
                        turnsCursor: Int(sqlite3_column_int64(stmt, 2)),
                        turnsTargetMs: sqlite3_column_int64(stmt, 3)
                    ))
                }
            }
            return out
        }
    }

    func countPendingTurnHydrations(nodeID: String) -> Int {
        queue.sync {
            var count = 0
            try? withStatement("""
            SELECT COUNT(*)
            FROM sessions
            WHERE (node_id = ? OR origin_via_node_id = ?)
              AND turn_count > 0
              AND turns_synced_ms < updated_at_ms;
            """) { stmt in
                bindText(stmt, 1, nodeID)
                bindText(stmt, 2, nodeID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count = Int(sqlite3_column_int64(stmt, 0))
                }
            }
            return count
        }
    }

    func isSessionTurnsHydrated(globalID: String) -> (exists: Bool, hydrated: Bool, turnsCursor: Int, updatedAtMs: Int64) {
        queue.sync {
            var result: (Bool, Bool, Int, Int64) = (false, false, -1, 0)
            try? withStatement("""
            SELECT turn_count, turns_synced_ms, turns_cursor, updated_at_ms
            FROM sessions WHERE global_id = ? LIMIT 1;
            """) { stmt in
                bindText(stmt, 1, globalID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    let turnCount = Int(sqlite3_column_int64(stmt, 0))
                    let turnsSyncedMs = sqlite3_column_int64(stmt, 1)
                    let turnsCursor = Int(sqlite3_column_int64(stmt, 2))
                    let updatedAtMs = sqlite3_column_int64(stmt, 3)
                    let hydrated = (turnCount == 0 || turnsSyncedMs >= updatedAtMs)
                    result = (true, hydrated, hydrated ? -1 : turnsCursor, updatedAtMs)
                }
            }
            return result
        }
    }

    @discardableResult
    func applyHydratedTurns(
        response: AISessionBatchTurnsResponse,
        requestedAfterTurn: [String: Int?],
        viaNodeID: String,
        redactSecrets: Bool
    ) throws -> Int {
        try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let encoder = JSONEncoder()
                var batchSyncMs: Int64 = 0
                var completed = 0

                for missingID in (response.missingIDs ?? []) where !missingID.isEmpty {
                    try? withStatement("""
                    UPDATE sessions
                    SET turns_synced_ms = updated_at_ms, turns_cursor = -1, turns_target_ms = 0
                    WHERE global_id = ?;
                    """) { stmt in
                        bindText(stmt, 1, missingID)
                        try stepDone(stmt)
                    }
                }

                for raw in (response.sessions ?? []) {
                    let session = AISessionSanitizer.sanitizeSession(raw, redactSecrets: redactSecrets)
                    guard !session.globalID.isEmpty else { continue }
                    let existing = fetchSessionRowLocked(globalID: session.globalID)
                    if let existing, session.updatedAtMs < existing.updatedAtMs {
                        continue
                    }
                    let partialTurn = response.partialAfterTurn?[session.globalID]
                    let isPartial = partialTurn != nil
                    let afterTurn = requestedAfterTurn[session.globalID] ?? nil

                    if existing == nil {
                        if batchSyncMs == 0 { batchSyncMs = nextSyncedAtMsLocked() }
                        let modelsJSON = String(data: (try? encoder.encode(session.models)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                        let filesJSON = String(data: (try? encoder.encode(session.touchedFiles)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                        try withStatement("""
                        INSERT INTO sessions (
                            global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                            project_path, project_name, git_branch, title, models_json, touched_files_json,
                            started_at_ms, updated_at_ms, turn_count, synced_at_ms, origin_via_node_id,
                            turns_synced_ms, turns_cursor, turns_target_ms
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                        """) { stmt in
                            bindText(stmt, 1, session.globalID)
                            bindText(stmt, 2, session.rawSessionID)
                            bindText(stmt, 3, session.nodeID)
                            bindText(stmt, 4, session.nodeName)
                            bindText(stmt, 5, session.platform)
                            bindText(stmt, 6, session.tool.lowercased())
                            bindOptionalText(stmt, 7, session.viaOrchestrator)
                            bindText(stmt, 8, session.projectPath)
                            bindText(stmt, 9, session.projectName)
                            bindText(stmt, 10, session.gitBranch)
                            bindText(stmt, 11, session.title)
                            bindText(stmt, 12, modelsJSON)
                            bindText(stmt, 13, filesJSON)
                            sqlite3_bind_int64(stmt, 14, session.startedAtMs)
                            sqlite3_bind_int64(stmt, 15, session.updatedAtMs)
                            sqlite3_bind_int64(stmt, 16, Int64(max(session.turnCount, session.turns.count)))
                            sqlite3_bind_int64(stmt, 17, batchSyncMs)
                            bindText(stmt, 18, viaNodeID)
                            sqlite3_bind_int64(stmt, 19, isPartial ? 0 : session.updatedAtMs)
                            sqlite3_bind_int64(stmt, 20, Int64(partialTurn ?? -1))
                            sqlite3_bind_int64(stmt, 21, isPartial ? session.updatedAtMs : 0)
                            try stepDone(stmt)
                        }
                    }

                    if afterTurn == nil {
                        try withStatement("DELETE FROM session_turns WHERE global_id = ?;") { stmt in
                            bindText(stmt, 1, session.globalID)
                            try stepDone(stmt)
                        }
                    }
                    for turn in session.turns {
                        let summaryJSON = String(data: (try? encoder.encode(turn.toolSummary)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                        try withStatement("""
                        INSERT OR REPLACE INTO session_turns (
                            global_id, turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
                        ) VALUES (?, ?, ?, ?, ?, ?);
                        """) { stmt in
                            bindText(stmt, 1, session.globalID)
                            sqlite3_bind_int64(stmt, 2, Int64(turn.turnIndex))
                            sqlite3_bind_int64(stmt, 3, turn.timestampMs)
                            bindText(stmt, 4, turn.userText)
                            bindText(stmt, 5, turn.assistantText)
                            bindText(stmt, 6, summaryJSON)
                            try stepDone(stmt)
                        }
                    }

                    let effectiveUpdatedAt = max(existing?.updatedAtMs ?? 0, session.updatedAtMs)
                    if let partialTurn {
                        try withStatement("""
                        UPDATE sessions
                        SET turns_cursor = ?, turns_target_ms = ?
                        WHERE global_id = ?;
                        """) { stmt in
                            sqlite3_bind_int64(stmt, 1, Int64(partialTurn))
                            sqlite3_bind_int64(stmt, 2, effectiveUpdatedAt)
                            bindText(stmt, 3, session.globalID)
                            try stepDone(stmt)
                        }
                        continue
                    }

                    if batchSyncMs == 0 { batchSyncMs = nextSyncedAtMsLocked() }
                    let allTurns = fetchTurnsLocked(globalID: session.globalID)
                    let meta = existing ?? session
                    let mergedTurnCount = max(max(meta.turnCount, session.turnCount), allTurns.count)
                    try withStatement("""
                    UPDATE sessions
                    SET turn_count = ?, turns_synced_ms = ?, turns_cursor = -1, turns_target_ms = 0,
                        synced_at_ms = ?, origin_via_node_id = ?
                    WHERE global_id = ?;
                    """) { stmt in
                        sqlite3_bind_int64(stmt, 1, Int64(mergedTurnCount))
                        sqlite3_bind_int64(stmt, 2, effectiveUpdatedAt)
                        sqlite3_bind_int64(stmt, 3, batchSyncMs)
                        bindText(stmt, 4, viaNodeID)
                        bindText(stmt, 5, session.globalID)
                        try stepDone(stmt)
                    }
                    try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, session.globalID)
                        try stepDone(stmt)
                    }
                    let rawContent = allTurns.map { turn in
                        [turn.userText, turn.assistantText, turn.toolSummary.joined(separator: " ")]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                    }.joined(separator: "\n")
                    let filesText = meta.touchedFiles.joined(separator: " ")
                    let fullContent = [rawContent, filesText, meta.projectPath, meta.tool, meta.viaOrchestrator ?? ""]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                    try withStatement("INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);") { stmt in
                        bindText(stmt, 1, session.globalID)
                        bindText(stmt, 2, Self.tokenizeForFTS(meta.title))
                        bindText(stmt, 3, Self.tokenizeForFTS(meta.projectName))
                        bindText(stmt, 4, Self.tokenizeForFTS(fullContent))
                        try stepDone(stmt)
                    }
                    completed += 1
                }
                try exec("COMMIT;")
                return completed
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    func deleteNodeSessions(nodeID: String) throws {
        try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withStatement("DELETE FROM sessions_fts WHERE global_id IN (SELECT global_id FROM sessions WHERE node_id = ?);") { stmt in
                    bindText(stmt, 1, nodeID)
                    try stepDone(stmt)
                }
                try withStatement("DELETE FROM sessions WHERE node_id = ?;") { stmt in
                    bindText(stmt, 1, nodeID)
                    try stepDone(stmt)
                }
                try withStatement("DELETE FROM node_cursors WHERE node_id = ?;") { stmt in
                    bindText(stmt, 1, nodeID)
                    try stepDone(stmt)
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    func dedupCandidates(nodeID: String) -> [AISessionDedupCandidate] {
        queue.sync {
            var items: [AISessionDedupCandidate] = []
            try? withStatement("""
            SELECT s.global_id, s.raw_session_id, s.node_id, s.tool, s.via_orchestrator,
                   s.project_path, s.started_at_ms, s.updated_at_ms, s.turn_count,
                   COALESCE((
                       SELECT t.user_text FROM session_turns t
                       WHERE t.global_id = s.global_id AND TRIM(t.user_text) != ''
                       ORDER BY t.turn_index ASC LIMIT 1
                   ), '')
            FROM sessions s
            WHERE s.node_id = ?
            ORDER BY s.updated_at_ms DESC, s.global_id ASC;
            """) { stmt in
                bindText(stmt, 1, nodeID)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    items.append(AISessionDedupCandidate(
                        globalID: colString(stmt, 0),
                        rawSessionID: colString(stmt, 1),
                        nodeID: colString(stmt, 2),
                        tool: colString(stmt, 3),
                        viaOrchestrator: colOptionalString(stmt, 4),
                        projectPath: colString(stmt, 5),
                        startedAtMs: sqlite3_column_int64(stmt, 6),
                        updatedAtMs: sqlite3_column_int64(stmt, 7),
                        turnCount: Int(sqlite3_column_int64(stmt, 8)),
                        firstUserText: colString(stmt, 9)
                    ))
                }
            }
            return items
        }
    }

    func updateViaOrchestrator(globalID: String, viaOrchestrator: String) throws {
        guard !globalID.isEmpty else { return }
        let normalized = viaOrchestrator.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try queue.sync {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withStatement("UPDATE sessions SET via_orchestrator = ? WHERE global_id = ?;") { stmt in
                    bindText(stmt, 1, normalized)
                    bindText(stmt, 2, globalID)
                    try stepDone(stmt)
                }
                if sqlite3_changes(db) > 0, let row = fetchSessionRowLocked(globalID: globalID) {
                    var existingContent: String?
                    try? withStatement("SELECT content FROM sessions_fts WHERE global_id = ? LIMIT 1;") { stmt in
                        bindText(stmt, 1, globalID)
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            existingContent = colString(stmt, 0)
                        }
                    }
                    let extraToken = Self.tokenizeForFTS(normalized)
                    if let existingContent, !extraToken.isEmpty {
                        try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                            bindText(stmt, 1, globalID)
                            try stepDone(stmt)
                        }
                        let updatedContent = existingContent.isEmpty ? extraToken : existingContent + " " + extraToken
                        try withStatement("INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);") { stmt in
                            bindText(stmt, 1, globalID)
                            bindText(stmt, 2, Self.tokenizeForFTS(row.title))
                            bindText(stmt, 3, Self.tokenizeForFTS(row.projectName))
                            bindText(stmt, 4, updatedContent)
                            try stepDone(stmt)
                        }
                    }
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    func sessionSummaryForTailAppend(globalID: String) -> CanonicalSession? {
        queue.sync {
            guard var session = fetchSessionRowLocked(globalID: globalID) else { return nil }
            var maxTurnIndex = 0
            try? withStatement("SELECT COALESCE(MAX(turn_index), 0) FROM session_turns WHERE global_id = ?;") { stmt in
                bindText(stmt, 1, globalID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    maxTurnIndex = Int(sqlite3_column_int64(stmt, 0))
                }
            }
            session.turnCount = max(session.turnCount, maxTurnIndex)
            session.turns = []
            return session
        }
    }

    func sessionWatermarks(nodeID: String, tool: String) -> [String: Int64] {
        queue.sync {
            var map: [String: Int64] = [:]
            try? withStatement("SELECT global_id, updated_at_ms FROM sessions WHERE node_id = ? AND tool = ?;") { stmt in
                bindText(stmt, 1, nodeID)
                bindText(stmt, 2, tool.lowercased())
                while sqlite3_step(stmt) == SQLITE_ROW {
                    map[colString(stmt, 0)] = sqlite3_column_int64(stmt, 1)
                }
            }
            return map
        }
    }

    func applyTailAppends(_ appends: [AISessionTailAppend]) throws {
        guard !appends.isEmpty else { return }
        try queue.sync {
            let encoder = JSONEncoder()
            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for append in appends {
                    guard let existing = fetchSessionRowLocked(globalID: append.globalID) else { continue }
                    var maxTurnIndex = existing.turnCount
                    try? withStatement("SELECT COALESCE(MAX(turn_index), 0) FROM session_turns WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, append.globalID)
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            maxTurnIndex = max(maxTurnIndex, Int(sqlite3_column_int64(stmt, 0)))
                        }
                    }

                    for turn in append.newTurns {
                        let summaryJSON = String(data: (try? encoder.encode(turn.toolSummary)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                        try withStatement("""
                        INSERT OR REPLACE INTO session_turns (
                            global_id, turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
                        ) VALUES (?, ?, ?, ?, ?, ?);
                        """) { stmt in
                            bindText(stmt, 1, append.globalID)
                            sqlite3_bind_int64(stmt, 2, Int64(turn.turnIndex))
                            sqlite3_bind_int64(stmt, 3, turn.timestampMs)
                            bindText(stmt, 4, turn.userText)
                            bindText(stmt, 5, turn.assistantText)
                            bindText(stmt, 6, summaryJSON)
                            try stepDone(stmt)
                        }
                        if turn.turnIndex > maxTurnIndex { maxTurnIndex = turn.turnIndex }
                    }

                    let mergedModels = Array(Set(existing.models).union(append.models)).sorted()
                    let existingFilesSet = Set(existing.touchedFiles)
                    let newFiles = append.touchedFiles.filter { !existingFilesSet.contains($0) }
                    let mergedFiles = Array(existingFilesSet.union(append.touchedFiles)).sorted()
                    let mergedTitle = append.title.isEmpty ? existing.title : append.title
                    let mergedBranch = existing.gitBranch.isEmpty ? append.gitBranch : existing.gitBranch
                    let mergedProjectPath = existing.projectPath.isEmpty ? append.projectPath : existing.projectPath
                    let mergedProjectName = !existing.projectName.isEmpty
                        ? existing.projectName
                        : (!append.projectName.isEmpty ? append.projectName : CanonicalSession.inferProjectName(from: mergedProjectPath))
                    let mergedUpdatedAt = max(existing.updatedAtMs, append.updatedAtMs)
                    let mergedTurnCount = max(maxTurnIndex, max(existing.turnCount, append.turnCount))

                    let modelsJSON = String(data: (try? encoder.encode(mergedModels)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
                    let filesJSON = String(data: (try? encoder.encode(mergedFiles)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"

                    let batchSyncMs = nextSyncedAtMsLocked()
                    try withStatement("""
                    UPDATE sessions SET
                        project_path = ?,
                        project_name = ?,
                        git_branch = ?,
                        title = ?,
                        models_json = ?,
                        touched_files_json = ?,
                        updated_at_ms = ?,
                        turn_count = ?,
                        synced_at_ms = ?,
                        turns_synced_ms = ?,
                        turns_cursor = -1,
                        turns_target_ms = 0
                    WHERE global_id = ?;
                    """) { stmt in
                        bindText(stmt, 1, mergedProjectPath)
                        bindText(stmt, 2, mergedProjectName)
                        bindText(stmt, 3, mergedBranch)
                        bindText(stmt, 4, mergedTitle)
                        bindText(stmt, 5, modelsJSON)
                        bindText(stmt, 6, filesJSON)
                        sqlite3_bind_int64(stmt, 7, mergedUpdatedAt)
                        sqlite3_bind_int64(stmt, 8, Int64(mergedTurnCount))
                        sqlite3_bind_int64(stmt, 9, batchSyncMs)
                        sqlite3_bind_int64(stmt, 10, mergedUpdatedAt)
                        bindText(stmt, 11, append.globalID)
                        try stepDone(stmt)
                    }

                    var existingFTSContent: String?
                    try? withStatement("SELECT content FROM sessions_fts WHERE global_id = ? LIMIT 1;") { stmt in
                        bindText(stmt, 1, append.globalID)
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            existingFTSContent = colString(stmt, 0)
                        }
                    }

                    let finalFTSContent: String
                    if let existingFTSContent {
                        let newTurnsRaw = append.newTurns.map { turn in
                            [turn.userText, turn.assistantText, turn.toolSummary.joined(separator: " ")]
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n")
                        }.joined(separator: "\n")
                        let extraRaw = [newTurnsRaw, newFiles.joined(separator: " ")]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                        let extraTokens = Self.tokenizeForFTS(extraRaw)
                        finalFTSContent = extraTokens.isEmpty ? existingFTSContent : (existingFTSContent.isEmpty ? extraTokens : existingFTSContent + " " + extraTokens)
                    } else {
                        let allTurns = fetchTurnsLocked(globalID: append.globalID)
                        let rawContent = allTurns.map { turn in
                            [turn.userText, turn.assistantText, turn.toolSummary.joined(separator: " ")]
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n")
                        }.joined(separator: "\n")
                        let fullContent = [rawContent, mergedFiles.joined(separator: " "), mergedProjectPath, existing.tool, existing.viaOrchestrator ?? ""]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                        finalFTSContent = Self.tokenizeForFTS(fullContent)
                    }

                    try withStatement("DELETE FROM sessions_fts WHERE global_id = ?;") { stmt in
                        bindText(stmt, 1, append.globalID)
                        try stepDone(stmt)
                    }
                    try withStatement("INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);") { stmt in
                        bindText(stmt, 1, append.globalID)
                        bindText(stmt, 2, Self.tokenizeForFTS(mergedTitle))
                        bindText(stmt, 3, Self.tokenizeForFTS(mergedProjectName))
                        bindText(stmt, 4, finalFTSContent)
                        try stepDone(stmt)
                    }
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    func getScanCursor(for path: String) -> AISessionScanCursor? {
        queue.sync {
            var result: AISessionScanCursor?
            try? withStatement("SELECT path, mtime_ms, size_bytes, last_offset, updated_at_ms, wal_mtime_ms, wal_size_bytes, file_inode FROM scan_cursors WHERE path = ?;") { stmt in
                bindText(stmt, 1, path)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    result = AISessionScanCursor(
                        path: colString(stmt, 0),
                        mtimeMs: sqlite3_column_int64(stmt, 1),
                        sizeBytes: sqlite3_column_int64(stmt, 2),
                        lastOffset: sqlite3_column_int64(stmt, 3),
                        updatedAtMs: sqlite3_column_int64(stmt, 4),
                        walMtimeMs: sqlite3_column_int64(stmt, 5),
                        walSizeBytes: sqlite3_column_int64(stmt, 6),
                        fileInode: UInt64(bitPattern: sqlite3_column_int64(stmt, 7))
                    )
                }
            }
            return result
        }
    }

    func allScanCursors() -> [String: AISessionScanCursor] {
        queue.sync {
            var result: [String: AISessionScanCursor] = [:]
            try? withStatement("SELECT path, mtime_ms, size_bytes, last_offset, updated_at_ms, wal_mtime_ms, wal_size_bytes, file_inode FROM scan_cursors;") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let cursor = AISessionScanCursor(
                        path: colString(stmt, 0),
                        mtimeMs: sqlite3_column_int64(stmt, 1),
                        sizeBytes: sqlite3_column_int64(stmt, 2),
                        lastOffset: sqlite3_column_int64(stmt, 3),
                        updatedAtMs: sqlite3_column_int64(stmt, 4),
                        walMtimeMs: sqlite3_column_int64(stmt, 5),
                        walSizeBytes: sqlite3_column_int64(stmt, 6),
                        fileInode: UInt64(bitPattern: sqlite3_column_int64(stmt, 7))
                    )
                    result[cursor.path] = cursor
                }
            }
            return result
        }
    }

    func saveScanCursors(_ cursors: [AISessionScanCursor]) {
        guard !cursors.isEmpty else { return }
        queue.sync {
            try? exec("BEGIN IMMEDIATE TRANSACTION;")
            for cursor in cursors {
                try? withStatement("""
                INSERT INTO scan_cursors (path, mtime_ms, size_bytes, last_offset, updated_at_ms, wal_mtime_ms, wal_size_bytes, file_inode)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET
                    mtime_ms = excluded.mtime_ms,
                    size_bytes = excluded.size_bytes,
                    last_offset = excluded.last_offset,
                    updated_at_ms = excluded.updated_at_ms,
                    wal_mtime_ms = excluded.wal_mtime_ms,
                    wal_size_bytes = excluded.wal_size_bytes,
                    file_inode = excluded.file_inode;
                """) { stmt in
                    bindText(stmt, 1, cursor.path)
                    sqlite3_bind_int64(stmt, 2, cursor.mtimeMs)
                    sqlite3_bind_int64(stmt, 3, cursor.sizeBytes)
                    sqlite3_bind_int64(stmt, 4, cursor.lastOffset)
                    sqlite3_bind_int64(stmt, 5, cursor.updatedAtMs)
                    sqlite3_bind_int64(stmt, 6, cursor.walMtimeMs)
                    sqlite3_bind_int64(stmt, 7, cursor.walSizeBytes)
                    sqlite3_bind_int64(stmt, 8, Int64(bitPattern: cursor.fileInode))
                    try stepDone(stmt)
                }
            }
            try? exec("COMMIT;")
        }
    }

    func saveNodeCursor(nodeID: String, lastCursorMs: Int64, lastCursorID: String = "", syncedAtMs: Int64, cachedCount: Int) {
        queue.sync {
            try? withStatement("""
            INSERT INTO node_cursors (node_id, last_cursor_ms, last_cursor_id, last_synced_at_ms, cached_session_count)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(node_id) DO UPDATE SET
                last_cursor_ms = excluded.last_cursor_ms,
                last_cursor_id = excluded.last_cursor_id,
                last_synced_at_ms = excluded.last_synced_at_ms,
                cached_session_count = excluded.cached_session_count;
            """) { stmt in
                bindText(stmt, 1, nodeID)
                sqlite3_bind_int64(stmt, 2, lastCursorMs)
                bindText(stmt, 3, lastCursorID)
                sqlite3_bind_int64(stmt, 4, syncedAtMs)
                sqlite3_bind_int64(stmt, 5, Int64(cachedCount))
                try stepDone(stmt)
            }
        }
    }

    func loadNodeCursor(nodeID: String) -> (lastCursorMs: Int64, lastCursorID: String, syncedAtMs: Int64, cachedCount: Int)? {
        queue.sync {
            var result: (Int64, String, Int64, Int)?
            try? withStatement("""
            SELECT last_cursor_ms, last_cursor_id, last_synced_at_ms, cached_session_count
            FROM node_cursors
            WHERE node_id = ?
            LIMIT 1;
            """) { stmt in
                bindText(stmt, 1, nodeID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    result = (
                        sqlite3_column_int64(stmt, 0),
                        colString(stmt, 1),
                        sqlite3_column_int64(stmt, 2),
                        Int(sqlite3_column_int64(stmt, 3))
                    )
                }
            }
            return result
        }
    }

    // MARK: - Queries

    func totalSessionCount(nodeID: String? = nil) -> Int {
        queue.sync {
            var count = 0
            if let nodeID, !nodeID.isEmpty, nodeID != "all" {
                try? withStatement("SELECT COUNT(*) FROM sessions WHERE node_id = ?;") { stmt in
                    bindText(stmt, 1, nodeID)
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        count = Int(sqlite3_column_int64(stmt, 0))
                    }
                }
            } else {
                try? withStatement("SELECT COUNT(*) FROM sessions;") { stmt in
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        count = Int(sqlite3_column_int64(stmt, 0))
                    }
                }
            }
            return count
        }
    }

    func countsByTool(nodeID: String? = nil) -> [String: Int] {
        queue.sync {
            var map: [String: Int] = [:]
            let hasNode = nodeID != nil && !nodeID!.isEmpty && nodeID != "all"
            let sql = hasNode
                ? "SELECT tool, COUNT(*) FROM sessions WHERE node_id = ? GROUP BY tool;"
                : "SELECT tool, COUNT(*) FROM sessions GROUP BY tool;"
            try? withStatement(sql) { stmt in
                if hasNode, let nodeID { bindText(stmt, 1, nodeID) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    map[colString(stmt, 0)] = Int(sqlite3_column_int64(stmt, 1))
                }
            }
            return map
        }
    }

    func distinctProjects() -> [String] {
        queue.sync {
            var projects: [String] = []
            try? withStatement("SELECT DISTINCT project_name FROM sessions WHERE project_name != '' ORDER BY project_name COLLATE NOCASE ASC;") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    projects.append(colString(stmt, 0))
                }
            }
            return projects
        }
    }

    func distinctModels(forTools tools: [String], limit: Int = 30) -> [String] {
        let cleanedTools = tools.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedTools.isEmpty, limit > 0 else { return [] }
        return queue.sync {
            let placeholders = Array(repeating: "?", count: cleanedTools.count).joined(separator: ", ")
            let sql = "SELECT models_json FROM sessions WHERE tool IN (\(placeholders)) AND models_json != '[]' ORDER BY updated_at_ms DESC LIMIT 200;"
            var results: [String] = []
            var seen = Set<String>()
            try? withStatement(sql) { stmt in
                for (idx, tool) in cleanedTools.enumerated() {
                    bindText(stmt, Int32(idx + 1), tool)
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let raw = colString(stmt, 0)
                    guard let data = raw.data(using: .utf8),
                          let list = try? JSONDecoder().decode([String].self, from: data) else {
                        continue
                    }
                    for item in list {
                        let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
                        results.append(trimmed)
                        if results.count >= limit {
                            return
                        }
                    }
                }
            }
            return results
        }
    }

    func sessionDetail(globalID: String) -> CanonicalSession? {
        queue.sync {
            guard var session = fetchSessionRowLocked(globalID: globalID) else { return nil }
            session.turns = fetchTurnsLocked(globalID: globalID)
            session.turnCount = max(session.turnCount, session.turns.count)
            return session
        }
    }

    func loadSessionDetailSnapshot(globalID: String) -> (session: CanonicalSession?, hydrated: Bool, turnsCursor: Int) {
        queue.sync {
            guard var session = fetchSessionRowLocked(globalID: globalID) else {
                return (nil, false, -1)
            }
            var turnsSyncedMs: Int64 = 0
            var turnsCursor: Int = -1
            try? withStatement("""
            SELECT turns_synced_ms, turns_cursor
            FROM sessions WHERE global_id = ? LIMIT 1;
            """) { stmt in
                bindText(stmt, 1, globalID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    turnsSyncedMs = sqlite3_column_int64(stmt, 0)
                    turnsCursor = Int(sqlite3_column_int64(stmt, 1))
                }
            }
            session.turns = fetchTurnsLocked(globalID: globalID)
            session.turnCount = max(session.turnCount, session.turns.count)
            let hydrated = (session.turnCount == 0 || turnsSyncedMs >= session.updatedAtMs)
            return (session, hydrated, hydrated ? -1 : turnsCursor)
        }
    }

    func changedSessions(sinceCursorMs: Int64, limit: Int, nodeID: String? = nil) -> (sessions: [CanonicalSession], nextCursorMs: Int64, hasMore: Bool) {
        let clampedLimit = max(1, min(limit, 200))
        return queue.sync {
            let hasNode = nodeID != nil && !nodeID!.isEmpty && nodeID != "all"
            var sql = """
            SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                   project_path, project_name, git_branch, title, models_json, touched_files_json,
                   started_at_ms, updated_at_ms, turn_count
            FROM sessions
            WHERE updated_at_ms > ?
            """
            if hasNode {
                sql += " AND node_id = ?"
            }
            sql += " ORDER BY updated_at_ms ASC, global_id ASC LIMIT ?;"

            var items: [CanonicalSession] = []
            try? withStatement(sql) { stmt in
                var idx: Int32 = 1
                sqlite3_bind_int64(stmt, idx, sinceCursorMs)
                idx += 1
                if hasNode, let nodeID {
                    bindText(stmt, idx, nodeID)
                    idx += 1
                }
                sqlite3_bind_int64(stmt, idx, Int64(clampedLimit + 1))

                while sqlite3_step(stmt) == SQLITE_ROW {
                    items.append(decodeSessionRow(stmt))
                }
            }

            var hasMore = items.count > clampedLimit
            if hasMore {
                let extra = items[clampedLimit]
                items = Array(items.prefix(clampedLimit))
                if let boundaryTs = items.last?.updatedAtMs, extra.updatedAtMs == boundaryTs {
                    var seenIDs = Set(items.map(\.globalID))
                    var tieSQL = """
                    SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                           project_path, project_name, git_branch, title, models_json, touched_files_json,
                           started_at_ms, updated_at_ms, turn_count
                    FROM sessions
                    WHERE updated_at_ms = ?
                    """
                    if hasNode {
                        tieSQL += " AND node_id = ?"
                    }
                    tieSQL += " ORDER BY global_id ASC;"
                    try? withStatement(tieSQL) { stmt in
                        var idx: Int32 = 1
                        sqlite3_bind_int64(stmt, idx, boundaryTs)
                        idx += 1
                        if hasNode, let nodeID {
                            bindText(stmt, idx, nodeID)
                        }
                        while sqlite3_step(stmt) == SQLITE_ROW {
                            let row = decodeSessionRow(stmt)
                            if seenIDs.insert(row.globalID).inserted {
                                items.append(row)
                            }
                        }
                    }
                    var moreSQL = "SELECT 1 FROM sessions WHERE updated_at_ms > ?"
                    if hasNode {
                        moreSQL += " AND node_id = ?"
                    }
                    moreSQL += " LIMIT 1;"
                    hasMore = false
                    try? withStatement(moreSQL) { stmt in
                        var idx: Int32 = 1
                        sqlite3_bind_int64(stmt, idx, boundaryTs)
                        idx += 1
                        if hasNode, let nodeID {
                            bindText(stmt, idx, nodeID)
                        }
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            hasMore = true
                        }
                    }
                }
            }
            var hydrated: [CanonicalSession] = []
            hydrated.reserveCapacity(items.count)
            for var s in items {
                s.turns = fetchTurnsLocked(globalID: s.globalID)
                hydrated.append(s)
            }
            let nextCursor = hydrated.last?.updatedAtMs ?? sinceCursorMs
            return (hydrated, nextCursor, hasMore)
        }
    }

    func changedSessionsV2(
        sinceCursorMs: Int64,
        afterID: String,
        limit: Int,
        maxBytes: Int,
        summaryOnly: Bool,
        cursorV2: Bool,
        includeRemote: Bool,
        excludeNodeID: String,
        localNodeID: String
    ) -> (sessions: [CanonicalSession], nextCursorMs: Int64, nextCursorID: String, hasMore: Bool) {
        let clampedLimit = max(1, min(limit, 200))
        let safeSince = max(0, sinceCursorMs)
        let cleanAfterID = afterID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExclude = excludeNodeID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cursorCol = includeRemote ? "synced_at_ms" : "updated_at_ms"

        return queue.sync {
            var scopeClauses: [String] = []
            var scopeStrings: [String] = []
            if includeRemote {
                scopeClauses.append("(turn_count = 0 OR turns_synced_ms >= updated_at_ms)")
                if !cleanExclude.isEmpty {
                    scopeClauses.append("node_id != ? AND origin_via_node_id != ?")
                    scopeStrings.append(cleanExclude)
                    scopeStrings.append(cleanExclude)
                }
            } else {
                if !localNodeID.isEmpty {
                    scopeClauses.append("node_id = ?")
                    scopeStrings.append(localNodeID)
                }
                if !cleanExclude.isEmpty {
                    scopeClauses.append("node_id != ?")
                    scopeStrings.append(cleanExclude)
                }
            }
            let scopeSQL = scopeClauses.isEmpty ? "" : " AND " + scopeClauses.joined(separator: " AND ")

            let sql: String
            if safeSince > 0 {
                if cursorV2 && !cleanAfterID.isEmpty {
                    sql = """
                    SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                           project_path, project_name, git_branch, title, models_json, touched_files_json,
                           started_at_ms, updated_at_ms, turn_count, \(cursorCol)
                    FROM sessions
                    WHERE (\(cursorCol) > ? OR (\(cursorCol) = ? AND global_id > ?))\(scopeSQL)
                    ORDER BY \(cursorCol) ASC, global_id ASC
                    LIMIT ?;
                    """
                } else {
                    sql = """
                    SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                           project_path, project_name, git_branch, title, models_json, touched_files_json,
                           started_at_ms, updated_at_ms, turn_count, \(cursorCol)
                    FROM sessions
                    WHERE \(cursorCol) > ?\(scopeSQL)
                    ORDER BY \(cursorCol) ASC, global_id ASC
                    LIMIT ?;
                    """
                }
            } else {
                sql = """
                SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                       project_path, project_name, git_branch, title, models_json, touched_files_json,
                       started_at_ms, updated_at_ms, turn_count, \(cursorCol)
                FROM sessions
                WHERE 1=1\(scopeSQL)
                ORDER BY \(cursorCol) ASC, global_id ASC
                LIMIT ?;
                """
            }

            var items: [(session: CanonicalSession, cursor: Int64)] = []
            try? withStatement(sql) { stmt in
                var idx: Int32 = 1
                if safeSince > 0 {
                    sqlite3_bind_int64(stmt, idx, safeSince)
                    idx += 1
                    if cursorV2 && !cleanAfterID.isEmpty {
                        sqlite3_bind_int64(stmt, idx, safeSince)
                        idx += 1
                        bindText(stmt, idx, cleanAfterID)
                        idx += 1
                    }
                }
                for s in scopeStrings {
                    bindText(stmt, idx, s)
                    idx += 1
                }
                sqlite3_bind_int64(stmt, idx, Int64(clampedLimit + 1))

                while sqlite3_step(stmt) == SQLITE_ROW {
                    let sess = decodeSessionRow(stmt)
                    let cur = sqlite3_column_int64(stmt, 16)
                    items.append((sess, cur))
                }
            }

            var hasMore = items.count > clampedLimit
            if hasMore {
                items = Array(items.prefix(clampedLimit))
            }

            let encoder = JSONEncoder()
            var out: [CanonicalSession] = []
            out.reserveCapacity(items.count)
            var nextCursorMs = safeSince
            var nextCursorID = cleanAfterID
            var usedBytes = 0

            for (i, item) in items.enumerated() {
                var sess = item.session
                if !summaryOnly {
                    sess.turns = fetchTurnsLocked(globalID: sess.globalID)
                    sess.turnCount = max(sess.turnCount, sess.turns.count)
                } else {
                    sess.turns = []
                }
                if maxBytes > 0 {
                    let size = (try? encoder.encode(sess).count) ?? 0
                    if i > 0 && usedBytes + size > maxBytes {
                        hasMore = true
                        break
                    }
                    usedBytes += size
                }
                out.append(sess)
                nextCursorMs = item.cursor
                nextCursorID = sess.globalID
            }
            return (out, nextCursorMs, nextCursorID, hasMore)
        }
    }

    func loadBatchTurns(
        request: AISessionBatchTurnsRequest,
        allowRemote: Bool,
        localNodeID: String
    ) -> AISessionBatchTurnsResponse {
        let rawMax = request.maxBytes ?? AISessionSyncLimits.defaultBatchMaxBytes
        let maxBytes = min(max(rawMax, AISessionSyncLimits.minBatchMaxBytes), AISessionSyncLimits.maxBatchMaxBytes)
        let encoder = JSONEncoder()

        return queue.sync {
            var sessions: [CanonicalSession] = []
            var partialAfterTurn: [String: Int] = [:]
            var missingIDs: [String] = []
            var usedBytes = 0

            for item in request.items.prefix(200) {
                let gid = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !gid.isEmpty else { continue }
                guard var sess = fetchSessionRowLocked(globalID: gid),
                      allowRemote || localNodeID.isEmpty || sess.nodeID == localNodeID else {
                    missingIDs.append(gid)
                    continue
                }
                let allTurns = fetchTurnsLocked(globalID: gid)
                sess.turnCount = max(sess.turnCount, allTurns.count)

                let meta = sess.summaryOnly
                var itemBytes = (try? encoder.encode(meta).count) ?? 0
                let remaining = maxBytes - usedBytes
                let allowFirstOverBudget = sessions.isEmpty

                let candidates: [CanonicalTurn]
                if let afterTurn = item.afterTurn {
                    candidates = allTurns.filter { $0.turnIndex > afterTurn }
                } else {
                    candidates = allTurns
                }

                if candidates.isEmpty {
                    sessions.append(meta)
                    usedBytes += itemBytes
                    if usedBytes >= maxBytes { break }
                    continue
                }

                var selected: [CanonicalTurn] = []
                var isPartial = false
                var lastTurnIndex = 0
                var abortedForBudget = false

                for (idx, turn) in candidates.enumerated() {
                    let turnBytes = ((try? encoder.encode(turn).count) ?? 0) + 1
                    if !selected.isEmpty && itemBytes + turnBytes > remaining {
                        isPartial = true
                        lastTurnIndex = selected.last?.turnIndex ?? 0
                        break
                    }
                    if selected.isEmpty && !allowFirstOverBudget && itemBytes + turnBytes > remaining {
                        abortedForBudget = true
                        break
                    }
                    selected.append(turn)
                    itemBytes += turnBytes
                    lastTurnIndex = turn.turnIndex
                    if idx < candidates.count - 1 && itemBytes >= remaining {
                        isPartial = true
                        break
                    }
                }

                if abortedForBudget {
                    break
                }

                var sliced = meta
                sliced.turns = selected
                sessions.append(sliced)
                usedBytes += itemBytes
                if isPartial {
                    partialAfterTurn[gid] = lastTurnIndex
                    break
                }
                if usedBytes >= maxBytes {
                    break
                }
            }

            return AISessionBatchTurnsResponse(
                ok: true,
                nodeID: localNodeID,
                nodeName: nil,
                sessions: sessions,
                partialAfterTurn: partialAfterTurn.isEmpty ? nil : partialAfterTurn,
                missingIDs: missingIDs.isEmpty ? nil : missingIDs
            )
        }
    }

    func calendarEntries(fromMs: Int64, toMs: Int64) -> [AISessionCalendarEntry] {
        guard toMs > fromMs else { return [] }
        return queue.sync {
            let sql = """
            SELECT s.global_id, s.node_id, s.node_name, s.tool, s.project_name, s.title,
                   s.started_at_ms, s.updated_at_ms, s.turn_count,
                   (SELECT COUNT(*) FROM session_turns t WHERE t.global_id = s.global_id) AS turn_rows,
                   (SELECT COALESCE(SUM(LENGTH(t.user_text) + LENGTH(t.assistant_text)), 0) FROM session_turns t WHERE t.global_id = s.global_id) AS total_chars
            FROM sessions s
            WHERE s.updated_at_ms >= ? AND s.updated_at_ms < ?
            ORDER BY s.updated_at_ms ASC, s.global_id ASC;
            """
            var entries: [AISessionCalendarEntry] = []
            try? withStatement(sql) { stmt in
                sqlite3_bind_int64(stmt, 1, fromMs)
                sqlite3_bind_int64(stmt, 2, toMs)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    entries.append(decodeCalendarEntryRow(stmt))
                }
            }
            return entries
        }
    }

    func allCalendarEntries(upToMs: Int64 = Int64.max) -> [AISessionCalendarEntry] {
        return queue.sync {
            let sql = """
            SELECT s.global_id, s.node_id, s.node_name, s.tool, s.project_name, s.title,
                   s.started_at_ms, s.updated_at_ms, s.turn_count,
                   (SELECT COUNT(*) FROM session_turns t WHERE t.global_id = s.global_id) AS turn_rows,
                   (SELECT COALESCE(SUM(LENGTH(t.user_text) + LENGTH(t.assistant_text)), 0) FROM session_turns t WHERE t.global_id = s.global_id) AS total_chars
            FROM sessions s
            WHERE s.updated_at_ms >= 0 AND s.updated_at_ms <= ?
            ORDER BY s.updated_at_ms ASC, s.global_id ASC;
            """
            var entries: [AISessionCalendarEntry] = []
            try? withStatement(sql) { stmt in
                sqlite3_bind_int64(stmt, 1, upToMs)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    entries.append(decodeCalendarEntryRow(stmt))
                }
            }
            return entries
        }
    }

    func sessions(inRange startMs: Int64, endMs: Int64, limit: Int = 200, includeTurns: Bool = true) -> [CanonicalSession] {
        guard endMs > startMs else { return [] }
        let clampedLimit = max(1, min(limit, 500))
        return queue.sync {
            let sql = """
            SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                   project_path, project_name, git_branch, title, models_json, touched_files_json,
                   started_at_ms, updated_at_ms, turn_count
            FROM sessions
            WHERE updated_at_ms >= ? AND updated_at_ms < ?
            ORDER BY updated_at_ms ASC, global_id ASC
            LIMIT ?;
            """
            var items: [CanonicalSession] = []
            try? withStatement(sql) { stmt in
                sqlite3_bind_int64(stmt, 1, startMs)
                sqlite3_bind_int64(stmt, 2, endMs)
                sqlite3_bind_int64(stmt, 3, Int64(clampedLimit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    items.append(decodeSessionRow(stmt))
                }
            }
            if includeTurns {
                for i in items.indices {
                    items[i].turns = fetchTurnsLocked(globalID: items[i].globalID)
                    items[i].turnCount = max(items[i].turnCount, items[i].turns.count)
                }
            }
            return items
        }
    }

    func sessionsByGlobalIDs(_ globalIDs: [String], includeTurns: Bool = true) -> [CanonicalSession] {
        let uniqueIDs = Array(Set(globalIDs.filter { !$0.isEmpty }))
        guard !uniqueIDs.isEmpty else { return [] }
        return queue.sync {
            var items: [CanonicalSession] = []
            items.reserveCapacity(uniqueIDs.count)
            let chunkSize = 400
            var offset = 0
            while offset < uniqueIDs.count {
                let end = min(offset + chunkSize, uniqueIDs.count)
                let chunk = Array(uniqueIDs[offset..<end])
                offset = end
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let sql = """
                SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
                       project_path, project_name, git_branch, title, models_json, touched_files_json,
                       started_at_ms, updated_at_ms, turn_count
                FROM sessions
                WHERE global_id IN (\(placeholders));
                """
                try? withStatement(sql) { stmt in
                    for (idx, gid) in chunk.enumerated() {
                        bindText(stmt, Int32(idx + 1), gid)
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        items.append(decodeSessionRow(stmt))
                    }
                }
            }
            if includeTurns {
                for i in items.indices {
                    items[i].turns = fetchTurnsLocked(globalID: items[i].globalID)
                    items[i].turnCount = max(items[i].turnCount, items[i].turns.count)
                }
            }
            return items
        }
    }

    private func decodeCalendarEntryRow(_ stmt: OpaquePointer) -> AISessionCalendarEntry {
        AISessionCalendarEntry(
            globalID: colString(stmt, 0),
            nodeID: colString(stmt, 1),
            nodeName: colString(stmt, 2),
            tool: colString(stmt, 3),
            projectName: colString(stmt, 4),
            title: colString(stmt, 5),
            startedAtMs: sqlite3_column_int64(stmt, 6),
            updatedAtMs: sqlite3_column_int64(stmt, 7),
            turnCount: Int(sqlite3_column_int64(stmt, 8)),
            turnRows: Int(sqlite3_column_int64(stmt, 9)),
            totalChars: Int(sqlite3_column_int64(stmt, 10))
        )
    }

    func querySessions(_ filter: AISessionQueryFilter) -> [CanonicalSession] {
        let clampedLimit = max(1, min(filter.limit, 500))
        return queue.sync {
            querySessionsLocked(filter, limit: clampedLimit, includeTurns: filter.includeTurns)
        }
    }

    private func querySessionsLocked(_ filter: AISessionQueryFilter, limit: Int, includeTurns: Bool) -> [CanonicalSession] {
        let trimmedQuery = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsQuery = Self.buildFTSMatchQuery(trimmedQuery)
        let forceLikeFallback = !trimmedQuery.isEmpty && Self.containsSingleCharCJKToken(trimmedQuery)

        var results: [CanonicalSession] = []
        if !forceLikeFallback && !ftsQuery.isEmpty {
            var sql = """
            SELECT s.global_id, s.raw_session_id, s.node_id, s.node_name, s.platform, s.tool, s.via_orchestrator,
                   s.project_path, s.project_name, s.git_branch, s.title, s.models_json, s.touched_files_json,
                   s.started_at_ms, s.updated_at_ms, s.turn_count
            FROM sessions_fts f
            JOIN sessions s ON s.global_id = f.global_id
            WHERE sessions_fts MATCH ?
            """
            var bindStrings: [String] = [ftsQuery]
            var bindInts: [Int64] = []
            appendCommonFilters(filter, to: &sql, strings: &bindStrings, ints: &bindInts)
            sql += " ORDER BY bm25(sessions_fts), s.updated_at_ms DESC LIMIT ?;"
            bindInts.append(Int64(limit))

            try? withStatement(sql) { stmt in
                var paramIndex: Int32 = 1
                for s in bindStrings { bindText(stmt, paramIndex, s); paramIndex += 1 }
                for n in bindInts { sqlite3_bind_int64(stmt, paramIndex, n); paramIndex += 1 }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    results.append(decodeSessionRow(stmt))
                }
            }
        } else if trimmedQuery.isEmpty {
            var sql = """
            SELECT s.global_id, s.raw_session_id, s.node_id, s.node_name, s.platform, s.tool, s.via_orchestrator,
                   s.project_path, s.project_name, s.git_branch, s.title, s.models_json, s.touched_files_json,
                   s.started_at_ms, s.updated_at_ms, s.turn_count
            FROM sessions s
            WHERE 1=1
            """
            var bindStrings: [String] = []
            var bindInts: [Int64] = []
            appendCommonFilters(filter, to: &sql, strings: &bindStrings, ints: &bindInts)
            sql += " ORDER BY s.updated_at_ms DESC LIMIT ?;"
            bindInts.append(Int64(limit))

            try? withStatement(sql) { stmt in
                var paramIndex: Int32 = 1
                for s in bindStrings { bindText(stmt, paramIndex, s); paramIndex += 1 }
                for n in bindInts { sqlite3_bind_int64(stmt, paramIndex, n); paramIndex += 1 }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    results.append(decodeSessionRow(stmt))
                }
            }
        }

        if results.isEmpty && !trimmedQuery.isEmpty {
            results = fallbackLikeQueryLocked(filter: filter, query: trimmedQuery, limit: limit)
        }

        if includeTurns {
            for i in results.indices {
                results[i].turns = fetchTurnsLocked(globalID: results[i].globalID)
            }
        }
        return results
    }

    private func countSessionsLocked(_ filter: AISessionQueryFilter) -> Int {
        let trimmedQuery = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsQuery = Self.buildFTSMatchQuery(trimmedQuery)
        let forceLikeFallback = !trimmedQuery.isEmpty && Self.containsSingleCharCJKToken(trimmedQuery)

        if !forceLikeFallback && !ftsQuery.isEmpty {
            var sql = "SELECT COUNT(*) FROM sessions_fts f JOIN sessions s ON s.global_id = f.global_id WHERE sessions_fts MATCH ?"
            var strings: [String] = [ftsQuery]
            var ints: [Int64] = []
            appendCommonFilters(filter, to: &sql, strings: &strings, ints: &ints)
            var count = 0
            try? withStatement(sql) { stmt in
                var idx: Int32 = 1
                for s in strings { bindText(stmt, idx, s); idx += 1 }
                for n in ints { sqlite3_bind_int64(stmt, idx, n); idx += 1 }
                if sqlite3_step(stmt) == SQLITE_ROW { count = Int(sqlite3_column_int64(stmt, 0)) }
            }
            if count > 0 { return count }
            return countFallbackLikeLocked(filter: filter, query: trimmedQuery)
        }
        if trimmedQuery.isEmpty {
            var sql = "SELECT COUNT(*) FROM sessions s WHERE 1=1"
            var strings: [String] = []
            var ints: [Int64] = []
            appendCommonFilters(filter, to: &sql, strings: &strings, ints: &ints)
            var count = 0
            try? withStatement(sql) { stmt in
                var idx: Int32 = 1
                for s in strings { bindText(stmt, idx, s); idx += 1 }
                for n in ints { sqlite3_bind_int64(stmt, idx, n); idx += 1 }
                if sqlite3_step(stmt) == SQLITE_ROW { count = Int(sqlite3_column_int64(stmt, 0)) }
            }
            return count
        }
        return countFallbackLikeLocked(filter: filter, query: trimmedQuery)
    }

    private func appendCommonFilters(_ filter: AISessionQueryFilter, to sql: inout String, strings: inout [String], ints: inout [Int64]) {
        if let nodeID = filter.nodeID, !nodeID.isEmpty, nodeID != "all" {
            sql += " AND s.node_id = ?"
            strings.append(nodeID)
        }
        let normalizedTools = filter.tools.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty && $0 != "all" }
        if !normalizedTools.isEmpty {
            let placeholders = Array(repeating: "?", count: normalizedTools.count).joined(separator: ", ")
            sql += " AND s.tool IN (\(placeholders))"
            strings.append(contentsOf: normalizedTools)
        }
        if let project = filter.project, !project.isEmpty, project != "all" {
            sql += " AND (s.project_name = ? OR s.project_path LIKE ? ESCAPE '\\')"
            strings.append(project)
            strings.append("%\(Self.escapeLikePattern(project))%")
        }
        if filter.days > 0 {
            let cutoffMs = Int64(Date().timeIntervalSince1970 * 1000) - Int64(filter.days) * 86_400_000
            sql += " AND s.updated_at_ms >= ?"
            ints.append(cutoffMs)
        }
    }

    private func buildLikeWhereClause(query: String, sql: inout String, strings: inout [String]) {
        let tokens = query
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        let effectiveTokens = tokens.isEmpty ? [query] : Array(tokens.prefix(6))
        for token in effectiveTokens {
            let like = "%\(Self.escapeLikePattern(token))%"
            sql += """
             AND (s.title LIKE ? ESCAPE '\\' OR s.project_name LIKE ? ESCAPE '\\' OR s.project_path LIKE ? ESCAPE '\\' OR s.tool LIKE ? ESCAPE '\\' OR s.touched_files_json LIKE ? ESCAPE '\\' OR EXISTS (SELECT 1 FROM session_turns t WHERE t.global_id = s.global_id AND (t.user_text LIKE ? ESCAPE '\\' OR t.assistant_text LIKE ? ESCAPE '\\' OR t.tool_summary_json LIKE ? ESCAPE '\\')))
            """
            strings.append(contentsOf: Array(repeating: like, count: 8))
        }
    }

    private func fallbackLikeQueryLocked(filter: AISessionQueryFilter, query: String, limit: Int) -> [CanonicalSession] {
        var sql = """
        SELECT s.global_id, s.raw_session_id, s.node_id, s.node_name, s.platform, s.tool, s.via_orchestrator,
               s.project_path, s.project_name, s.git_branch, s.title, s.models_json, s.touched_files_json,
               s.started_at_ms, s.updated_at_ms, s.turn_count
        FROM sessions s
        WHERE 1=1
        """
        var strings: [String] = []
        var ints: [Int64] = []
        buildLikeWhereClause(query: query, sql: &sql, strings: &strings)
        appendCommonFilters(filter, to: &sql, strings: &strings, ints: &ints)
        sql += " ORDER BY s.updated_at_ms DESC LIMIT ?;"
        ints.append(Int64(limit))

        var rows: [CanonicalSession] = []
        try? withStatement(sql) { stmt in
            var idx: Int32 = 1
            for s in strings { bindText(stmt, idx, s); idx += 1 }
            for n in ints { sqlite3_bind_int64(stmt, idx, n); idx += 1 }
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(decodeSessionRow(stmt))
            }
        }
        return rows
    }

    private func countFallbackLikeLocked(filter: AISessionQueryFilter, query: String) -> Int {
        var sql = "SELECT COUNT(*) FROM sessions s WHERE 1=1"
        var strings: [String] = []
        var ints: [Int64] = []
        buildLikeWhereClause(query: query, sql: &sql, strings: &strings)
        appendCommonFilters(filter, to: &sql, strings: &strings, ints: &ints)
        var count = 0
        try? withStatement(sql) { stmt in
            var idx: Int32 = 1
            for s in strings { bindText(stmt, idx, s); idx += 1 }
            for n in ints { sqlite3_bind_int64(stmt, idx, n); idx += 1 }
            if sqlite3_step(stmt) == SQLITE_ROW { count = Int(sqlite3_column_int64(stmt, 0)) }
        }
        return count
    }

    static func escapeLikePattern(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - 3-Layer Progressive Disclosure Builders

    func buildDigest(filter: AISessionQueryFilter, flushedNodes: Bool = false) -> AISessionDigestResponse {
        var f = filter
        f.includeTurns = false
        let clampedLimit = max(1, min(f.limit, 500))
        let needle = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)

        return queue.sync {
            let matched = querySessionsLocked(f, limit: clampedLimit, includeTurns: false)
            let totalMatched = countSessionsLocked(f)
            let items: [AISessionDigestItem] = matched.map { s in
                let turns = fetchTurnsLocked(globalID: s.globalID)
                let snippet = Self.extractSnippet(from: turns, query: needle, fallbackTitle: s.title)
                return AISessionDigestItem(
                    globalID: s.globalID,
                    nodeID: s.nodeID,
                    nodeName: s.nodeName,
                    tool: s.tool,
                    viaOrchestrator: s.viaOrchestrator,
                    projectName: s.projectName,
                    projectPath: s.projectPath,
                    title: s.title,
                    turnCount: max(s.turnCount, turns.count),
                    updatedAtMs: s.updatedAtMs,
                    models: s.models,
                    snippet: snippet
                )
            }

            return AISessionDigestResponse(
                ok: true,
                query: filter.query,
                totalMatched: max(totalMatched, items.count),
                flushedNodes: flushedNodes,
                items: items
            )
        }
    }

    func buildOutline(globalID: String) -> AISessionOutlineResponse? {
        guard let detail = sessionDetail(globalID: globalID) else { return nil }
        let outlineTurns = detail.turns.map { t in
            AISessionOutlineTurn(
                turnIndex: t.turnIndex,
                timestampMs: t.timestampMs,
                userPreview: AISessionSanitizer.previewText(t.userText, maxChars: 120),
                assistantPreview: AISessionSanitizer.previewText(t.assistantText, maxChars: 160),
                toolCount: t.toolSummary.count,
                approxChars: t.userText.count + t.assistantText.count
            )
        }
        return AISessionOutlineResponse(
            ok: true,
            globalID: detail.globalID,
            nodeID: detail.nodeID,
            nodeName: detail.nodeName,
            tool: detail.tool,
            viaOrchestrator: detail.viaOrchestrator,
            projectName: detail.projectName,
            projectPath: detail.projectPath,
            gitBranch: detail.gitBranch,
            title: detail.title,
            models: detail.models,
            touchedFiles: detail.touchedFiles,
            startedAtMs: detail.startedAtMs,
            updatedAtMs: detail.updatedAtMs,
            turnCount: max(detail.turnCount, detail.turns.count),
            outline: outlineTurns
        )
    }

    func buildExcerpt(globalID: String, fromTurn: Int = 1, toTurn: Int = 5, maxChars: Int = 6000) -> AISessionExcerptResponse? {
        guard let detail = sessionDetail(globalID: globalID) else { return nil }
        let safeFrom = max(1, fromTurn)
        let safeTo = max(safeFrom, toTurn)
        let safeMax = max(200, min(maxChars, 100_000))

        let filtered = detail.turns.filter { $0.turnIndex >= safeFrom && $0.turnIndex <= safeTo }
        var acc = 0
        var truncated = false
        var chosen: [CanonicalTurn] = []

        for var turn in filtered {
            let cost = turn.userText.count + turn.assistantText.count + turn.toolSummary.joined(separator: " ").count
            if acc + cost <= safeMax {
                chosen.append(turn)
                acc += cost
            } else {
                let remaining = max(0, safeMax - acc)
                if remaining > 60 {
                    let toolsCost = turn.toolSummary.joined(separator: " ").count
                    var trimmedTools: [String] = []
                    let maxToolsBudget = min(toolsCost, max(0, remaining / 4))
                    var usedTools = 0
                    for tool in turn.toolSummary {
                        if usedTools + tool.count + 1 <= maxToolsBudget {
                            trimmedTools.append(tool)
                            usedTools += tool.count + 1
                        } else {
                            break
                        }
                    }
                    turn.toolSummary = trimmedTools
                    let textRemaining = max(40, remaining - usedTools)
                    let half = textRemaining / 2
                    if turn.userText.count > half {
                        turn.userText = String(turn.userText.prefix(half)) + "..."
                    }
                    let assistantBudget = max(20, textRemaining - turn.userText.count)
                    if turn.assistantText.count > assistantBudget {
                        turn.assistantText = String(turn.assistantText.prefix(assistantBudget)) + "..."
                    }
                    chosen.append(turn)
                }
                truncated = true
                break
            }
        }

        return AISessionExcerptResponse(
            ok: true,
            globalID: detail.globalID,
            title: detail.title,
            tool: detail.tool,
            nodeName: detail.nodeName,
            fromTurn: safeFrom,
            toTurn: safeTo,
            maxChars: safeMax,
            truncated: truncated,
            turns: chosen
        )
    }

    func buildHandoff(globalID: String, lastTurns: Int = 4) -> String? {
        guard let detail = sessionDetail(globalID: globalID) else { return nil }
        return Self.formatHandoffMarkdown(session: detail, lastTurns: lastTurns)
    }

    static func formatMarkdown(
        session: CanonicalSession,
        includeMetadataHeader: Bool = true,
        includeToolSummary: Bool = true
    ) -> String {
        var lines: [String] = []
        lines.append("# \(session.title.isEmpty ? session.rawSessionID : session.title)")
        lines.append("")
        if includeMetadataHeader {
            lines.append("- **Global ID**: `\(session.globalID)`")
            lines.append("- **Node**: \(session.nodeName) (`\(session.nodeID)`, \(session.platform))")
            if let via = session.viaOrchestrator, !via.isEmpty {
                lines.append("- **Tool**: \(AISessionToolCatalog.displayName(for: session.tool)) via \(AISessionToolCatalog.displayName(for: via))")
            } else {
                lines.append("- **Tool**: \(AISessionToolCatalog.displayName(for: session.tool))")
            }
            if !session.projectPath.isEmpty {
                lines.append("- **Project**: `\(session.projectPath)`")
            }
            if !session.gitBranch.isEmpty {
                lines.append("- **Branch**: `\(session.gitBranch)`")
            }
            if !session.models.isEmpty {
                lines.append("- **Models**: \(session.models.joined(separator: ", "))")
            }
            if !session.touchedFiles.isEmpty {
                lines.append("- **Touched Files**: \(session.touchedFiles.prefix(30).map { "`\($0)`" }.joined(separator: ", "))")
            }
            lines.append("")
        }

        for turn in session.turns {
            lines.append("## Turn \(turn.turnIndex)")
            if !turn.userText.isEmpty {
                lines.append("### User")
                lines.append(turn.userText)
                lines.append("")
            }
            if !turn.assistantText.isEmpty {
                lines.append("### Assistant")
                lines.append(turn.assistantText)
                lines.append("")
            }
            if includeToolSummary && !turn.toolSummary.isEmpty {
                lines.append("### Tools")
                for summary in turn.toolSummary {
                    lines.append("- `\(summary)`")
                }
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func formatHandoffMarkdown(session: CanonicalSession, lastTurns: Int = 5) -> String {
        let tail = lastTurns <= 0 ? session.turns : Array(session.turns.suffix(lastTurns))
        var lines: [String] = []
        lines.append("# Session Handoff: \(session.title.isEmpty ? session.rawSessionID : session.title)")
        lines.append("")
        lines.append("- **Source**: `\(session.globalID)` (\(AISessionToolCatalog.displayName(for: session.tool)) @ \(session.nodeName))")
        if !session.projectPath.isEmpty {
            lines.append("- **Project**: `\(session.projectPath)`")
        }
        if !session.gitBranch.isEmpty {
            lines.append("- **Branch**: `\(session.gitBranch)`")
        }
        let showingText = lastTurns <= 0 ? "(showing all \(tail.count))" : "(showing last \(tail.count))"
        lines.append("- **Total Turns**: \(max(session.turnCount, session.turns.count)) \(showingText)")
        if !session.touchedFiles.isEmpty {
            lines.append("")
            lines.append("## Touched Files")
            for file in session.touchedFiles.prefix(20) {
                lines.append("- `\(file)`")
            }
        }
        lines.append("")
        lines.append("## Recent Context")
        for turn in tail {
            lines.append("### Turn \(turn.turnIndex)")
            if !turn.userText.isEmpty {
                lines.append("**User:** " + AISessionSanitizer.previewText(turn.userText, maxChars: 600))
            }
            if !turn.assistantText.isEmpty {
                lines.append("**Assistant:** " + AISessionSanitizer.previewText(turn.assistantText, maxChars: 800))
            }
            if !turn.toolSummary.isEmpty {
                lines.append("**Tools:** " + turn.toolSummary.prefix(8).joined(separator: "; "))
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - CJK + Unicode61 FTS Tokenization

    /// Splits CJK runs into overlapping bigrams (and single characters for 1-char runs)
    /// while keeping ASCII/Latin words intact so SQLite FTS5 `unicode61` handles mixed queries cleanly.
    static func tokenizeForFTS(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var tokens: [String] = []
        var cjkBuffer: [Character] = []
        var wordBuffer: [Character] = []

        func flushCJK() {
            guard !cjkBuffer.isEmpty else { return }
            if cjkBuffer.count == 1 {
                tokens.append(String(cjkBuffer))
            } else {
                for i in 0..<(cjkBuffer.count - 1) {
                    tokens.append(String(cjkBuffer[i]) + String(cjkBuffer[i + 1]))
                }
            }
            cjkBuffer.removeAll(keepingCapacity: true)
        }

        func flushWord() {
            guard !wordBuffer.isEmpty else { return }
            tokens.append(String(wordBuffer))
            wordBuffer.removeAll(keepingCapacity: true)
        }

        for ch in text {
            if isCJKCharacter(ch) {
                flushWord()
                cjkBuffer.append(ch)
            } else if ch.isLetter || ch.isNumber || ch == "_" {
                flushCJK()
                wordBuffer.append(ch)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()
        return tokens.joined(separator: " ")
    }

    /// Tokenizes text for memory FTS5 indexing while preserving `tokenizeForFTS` behavior for sessions.
    /// - CJK runs produce overlapping bigrams (or a single character for 1-char runs).
    /// - ASCII letter/digit/underscore identifiers emit the original token first, followed by
    ///   lowercase deduplicated subwords split on `_` and camelCase boundaries (`aB`, `ABc`),
    ///   dropping pure single-letter fragments (length < 2 unless containing a digit such as `v2`).
    static func tokenizeForMemoryFTS(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var tokens: [String] = []
        var cjkBuffer: [Character] = []
        var wordBuffer: [Character] = []

        func flushCJK() {
            guard !cjkBuffer.isEmpty else { return }
            if cjkBuffer.count == 1 {
                tokens.append(String(cjkBuffer))
            } else {
                for i in 0..<(cjkBuffer.count - 1) {
                    tokens.append(String(cjkBuffer[i]) + String(cjkBuffer[i + 1]))
                }
            }
            cjkBuffer.removeAll(keepingCapacity: true)
        }

        func flushWord() {
            guard !wordBuffer.isEmpty else { return }
            let raw = String(wordBuffer)
            wordBuffer.removeAll(keepingCapacity: true)
            tokens.append(raw)

            let subwords = splitMemorySubwords(raw)
            if !subwords.isEmpty {
                var seen: Set<String> = [raw.lowercased()]
                for sub in subwords {
                    let lower = sub.lowercased()
                    guard !lower.isEmpty else { continue }
                    let hasDigit = lower.unicodeScalars.contains { $0.value >= 0x30 && $0.value <= 0x39 }
                    guard lower.count >= 2 || hasDigit else { continue }
                    if seen.insert(lower).inserted {
                        tokens.append(lower)
                    }
                }
            }
        }

        for ch in text {
            if isCJKCharacter(ch) {
                flushWord()
                cjkBuffer.append(ch)
            } else if ch.isLetter || ch.isNumber || ch == "_" {
                flushCJK()
                wordBuffer.append(ch)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()
        return tokens.joined(separator: " ")
    }

    private static func splitMemorySubwords(_ token: String) -> [String] {
        guard token.unicodeScalars.allSatisfy(\.isASCII) else { return [] }
        let hasSplitCandidate = token.contains("_") || token.unicodeScalars.contains { $0.value >= 0x41 && $0.value <= 0x5A }
        guard hasSplitCandidate else { return [] }

        var parts: [String] = []
        for segment in token.split(separator: "_", omittingEmptySubsequences: true) {
            let scalars = Array(segment.unicodeScalars)
            guard !scalars.isEmpty else { continue }
            var start = 0
            for i in 1..<scalars.count {
                let prev = scalars[i - 1]
                let curr = scalars[i]
                let next: Unicode.Scalar? = (i + 1 < scalars.count) ? scalars[i + 1] : nil
                let isLowerToUpper = isASCIILower(prev) && isASCIIUpper(curr)
                let isAcronymBoundary = isASCIIUpper(prev) && isASCIIUpper(curr) && (next.map(isASCIILower) ?? false)
                if isLowerToUpper || isAcronymBoundary {
                    parts.append(String(String.UnicodeScalarView(scalars[start..<i])))
                    start = i
                }
            }
            parts.append(String(String.UnicodeScalarView(scalars[start..<scalars.count])))
        }
        return parts
    }

    private static func isASCIIUpper(_ s: Unicode.Scalar) -> Bool {
        s.value >= 0x41 && s.value <= 0x5A
    }

    private static func isASCIILower(_ s: Unicode.Scalar) -> Bool {
        s.value >= 0x61 && s.value <= 0x7A
    }

    static func containsSingleCharCJKToken(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        for part in trimmed.split(whereSeparator: { $0.isWhitespace }) {
            let tokenized = tokenizeForFTS(String(part))
            for sub in tokenized.split(separator: " ") {
                if sub.count == 1, let ch = sub.first, isCJKCharacter(ch) {
                    return true
                }
            }
        }
        return false
    }

    static func buildFTSMatchQuery(_ rawQuery: String) -> String {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
        var clauses: [String] = []
        for part in parts {
            let tokenized = tokenizeForFTS(String(part))
            let subTokens = tokenized.split(separator: " ")
            for sub in subTokens {
                let hasSearchableScalar = sub.contains { $0.isLetter || $0.isNumber || isCJKCharacter($0) }
                guard hasSearchableScalar else { continue }
                let escaped = sub.replacingOccurrences(of: "\"", with: "\"\"")
                if sub.count == 2 && sub.allSatisfy(isCJKCharacter) {
                    clauses.append("\"\(escaped)\"")
                } else if sub.count == 1 && isCJKCharacter(sub.first!) {
                    clauses.append("\"\(escaped)\"")
                } else if sub.count >= 2 {
                    clauses.append("\"\(escaped)\"*")
                } else {
                    clauses.append("\"\(escaped)\"")
                }
            }
        }
        return clauses.joined(separator: " AND ")
    }

    private static func isCJKCharacter(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF,   // CJK Unified Ideographs
                 0x3400...0x4DBF,   // CJK Extension A
                 0x3040...0x309F,   // Hiragana
                 0x30A0...0x30FF,   // Katakana
                 0xAC00...0xD7AF:   // Hangul
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func extractSnippet(from turns: [CanonicalTurn], query: String, fallbackTitle: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let needles = [trimmed] + trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { $0 != trimmed }
            for needle in needles {
                for turn in turns {
                    if let range = turn.userText.range(of: needle, options: .caseInsensitive) {
                        let start = turn.userText.index(range.lowerBound, offsetBy: -24, limitedBy: turn.userText.startIndex) ?? turn.userText.startIndex
                        return AISessionSanitizer.previewText(String(turn.userText[start...]), maxChars: 140)
                    }
                    if let range = turn.assistantText.range(of: needle, options: .caseInsensitive) {
                        let start = turn.assistantText.index(range.lowerBound, offsetBy: -24, limitedBy: turn.assistantText.startIndex) ?? turn.assistantText.startIndex
                        return AISessionSanitizer.previewText(String(turn.assistantText[start...]), maxChars: 140)
                    }
                }
            }
        }
        if let first = turns.first, !first.userText.isEmpty {
            return AISessionSanitizer.previewText(first.userText, maxChars: 140)
        }
        if let first = turns.first, !first.assistantText.isEmpty {
            return AISessionSanitizer.previewText(first.assistantText, maxChars: 140)
        }
        return AISessionSanitizer.previewText(fallbackTitle, maxChars: 140)
    }

    // MARK: - Internal SQLite Helpers

    private func fetchSessionRowLocked(globalID: String) -> CanonicalSession? {
        var found: CanonicalSession?
        try? withStatement("""
        SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
               project_path, project_name, git_branch, title, models_json, touched_files_json,
               started_at_ms, updated_at_ms, turn_count
        FROM sessions WHERE global_id = ? LIMIT 1;
        """) { stmt in
            bindText(stmt, 1, globalID)
            if sqlite3_step(stmt) == SQLITE_ROW {
                found = decodeSessionRow(stmt)
            }
        }
        return found
    }

    private func fetchTurnsLocked(globalID: String) -> [CanonicalTurn] {
        var turns: [CanonicalTurn] = []
        let decoder = JSONDecoder()
        try? withStatement("""
        SELECT turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
        FROM session_turns WHERE global_id = ? ORDER BY turn_index ASC;
        """) { stmt in
            bindText(stmt, 1, globalID)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let idx = Int(sqlite3_column_int64(stmt, 0))
                let ts = sqlite3_column_int64(stmt, 1)
                let user = colString(stmt, 2)
                let assistant = colString(stmt, 3)
                let toolsJSON = colString(stmt, 4)
                let tools = (try? decoder.decode([String].self, from: Data(toolsJSON.utf8))) ?? []
                turns.append(CanonicalTurn(turnIndex: idx, timestampMs: ts, userText: user, assistantText: assistant, toolSummary: tools))
            }
        }
        return turns
    }

    private func decodeSessionRow(_ stmt: OpaquePointer) -> CanonicalSession {
        let decoder = JSONDecoder()
        let modelsJSON = colString(stmt, 11)
        let filesJSON = colString(stmt, 12)
        let models = (try? decoder.decode([String].self, from: Data(modelsJSON.utf8))) ?? []
        let files = (try? decoder.decode([String].self, from: Data(filesJSON.utf8))) ?? []
        return CanonicalSession(
            globalID: colString(stmt, 0),
            rawSessionID: colString(stmt, 1),
            nodeID: colString(stmt, 2),
            nodeName: colString(stmt, 3),
            platform: colString(stmt, 4),
            tool: colString(stmt, 5),
            viaOrchestrator: colOptionalString(stmt, 6),
            projectPath: colString(stmt, 7),
            projectName: colString(stmt, 8),
            gitBranch: colString(stmt, 9),
            title: colString(stmt, 10),
            models: models,
            touchedFiles: files,
            startedAtMs: sqlite3_column_int64(stmt, 13),
            updatedAtMs: sqlite3_column_int64(stmt, 14),
            turnCount: Int(sqlite3_column_int64(stmt, 15)),
            turns: []
        )
    }

    private func exec(_ sql: String) throws {
        guard let db else { return }
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? lastErrorMessage()
            if let errPtr { sqlite3_free(errPtr) }
            throw NSError(domain: "AISessionStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func withStatement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw NSError(domain: "AISessionStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: lastErrorMessage()])
        }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE {
            throw NSError(domain: "AISessionStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: lastErrorMessage()])
        }
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, Self.sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func colString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
    }

    private func colOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_text(stmt, index).map { String(cString: $0) }
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "database closed" }
        return sqlite3_errmsg(db).map { String(cString: $0) } ?? "sqlite error"
    }
}
