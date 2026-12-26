// SPDX-License-Identifier: MIT

import Foundation
import SQLite3

/// 剪贴板历史的增量 SQLite（WAL）存储。
///
/// 表结构：
/// - `items(id TEXT PRIMARY KEY, last_used REAL NOT NULL, payload BLOB NOT NULL)`
/// - `groups(id TEXT PRIMARY KEY, sort_index INTEGER NOT NULL, payload BLOB NOT NULL)`
///
/// 每次操作按需打开并关闭连接，避免持锁影响备份导出/还原及 WAL 文件清理。
enum ClipboardSQLiteStore {
    static let fileName = "history.sqlite"
    static let schemaVersion: Int32 = 1

    enum StoreError: Error, LocalizedError {
        case openFailed(Int32, String)
        case execFailed(String)
        case stepFailed(Int32, String)
        case corruptPayload(String)

        var errorDescription: String? {
            switch self {
            case .openFailed(let code, let message):
                "SQLite open failed (\(code)): \(message)"
            case .execFailed(let message):
                "SQLite exec failed: \(message)"
            case .stepFailed(let code, let message):
                "SQLite step failed (\(code)): \(message)"
            case .corruptPayload(let message):
                "SQLite payload corrupt: \(message)"
            }
        }
    }

    static func sqliteURL(in directory: URL) -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// 列出主库及其 `-wal`/`-shm` 伴生文件。
    static func companionFiles(in directory: URL) -> [URL] {
        let base = sqliteURL(in: directory)
        return [
            base,
            directory.appendingPathComponent(fileName + "-wal"),
            directory.appendingPathComponent(fileName + "-shm"),
        ]
    }

    static func exists(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: sqliteURL(in: directory).path)
    }

    /// 加载全部历史条目（按 `last_used DESC`）与自定义分组（按 `sort_index ASC`）。
    /// 优先以 `READWRITE`（不带 `CREATE`）打开，确保崩溃遗留未 checkpoint `-wal` 时可正常恢复；失败时再回退 `READONLY`。
    static func loadAll(at url: URL) throws -> (items: [ClipboardItem], groups: [ClipboardGroup]) {
        var db: OpaquePointer?
        var openRC = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        if openRC != SQLITE_OK {
            if let failed = db {
                sqlite3_close_v2(failed)
                db = nil
            }
            openRC = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        }
        guard openRC == SQLITE_OK, let db else {
            let msg = db.map(errorMessage) ?? "unknown"
            if let db { sqlite3_close_v2(db) }
            throw StoreError.openFailed(openRC, msg)
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_busy_timeout(db, 3_000)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let items = try readItems(from: db, decoder: decoder)
        let groups = try readGroups(from: db, decoder: decoder)
        return (items, groups)
    }

    /// 全量替换数据库内容（用于首次从 `history.json` 迁移）。
    static func replaceAll(items: [ClipboardItem], groups: [ClipboardGroup], at url: URL) throws {
        try withWritableDB(at: url) { db in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601

            try exec("BEGIN IMMEDIATE;", on: db)
            do {
                try exec("DELETE FROM items; DELETE FROM groups;", on: db)
                try upsertItems(items, on: db, encoder: encoder)
                try replaceGroups(groups, on: db, encoder: encoder)
                try exec("COMMIT;", on: db)
            } catch {
                try? exec("ROLLBACK;", on: db)
                throw error
            }
        }
    }

    /// 增量写入：仅在一个事务里更新/插入变更条目、删除移除条目，并按需重写分组表。
    static func applyChanges(
        upserts: [ClipboardItem],
        deletes: [UUID],
        groups: [ClipboardGroup]?,
        at url: URL
    ) throws {
        try withWritableDB(at: url) { db in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601

            try exec("BEGIN IMMEDIATE;", on: db)
            do {
                if !deletes.isEmpty {
                    try deleteItems(deletes, on: db)
                }
                if !upserts.isEmpty {
                    try upsertItems(upserts, on: db, encoder: encoder)
                }
                if let groups {
                    try replaceGroups(groups, on: db, encoder: encoder)
                }
                try exec("COMMIT;", on: db)
            } catch {
                try? exec("ROLLBACK;", on: db)
                throw error
            }
        }
    }

    // MARK: - 私有辅助

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func withWritableDB(at url: URL, _ body: (OpaquePointer) throws -> Void) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openRC = sqlite3_open_v2(url.path, &db, flags, nil)
        guard openRC == SQLITE_OK, let db else {
            let msg = db.map(errorMessage) ?? "unknown"
            if let db { sqlite3_close_v2(db) }
            throw StoreError.openFailed(openRC, msg)
        }
        defer {
            sqlite3_close_v2(db)
            restrictPermissions(at: dir)
        }

        sqlite3_busy_timeout(db, 3_000)
        try exec("PRAGMA journal_mode = WAL;", on: db)
        try exec("PRAGMA synchronous = NORMAL;", on: db)
        try exec("""
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                last_used REAL NOT NULL,
                payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_items_last_used ON items(last_used DESC);
            CREATE TABLE IF NOT EXISTS groups (
                id TEXT PRIMARY KEY,
                sort_index INTEGER NOT NULL,
                payload BLOB NOT NULL
            );
            PRAGMA user_version = \(schemaVersion);
            """, on: db)

        try body(db)
    }

    private static func readItems(from db: OpaquePointer, decoder: JSONDecoder) throws -> [ClipboardItem] {
        var stmt: OpaquePointer?
        let sql = "SELECT payload FROM items ORDER BY last_used DESC;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            throw StoreError.execFailed(errorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        var result: [ClipboardItem] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw StoreError.stepFailed(rc, errorMessage(db))
            }
            let data = columnBlob(stmt, index: 0)
            guard !data.isEmpty else {
                throw StoreError.corruptPayload("empty item payload")
            }
            do {
                result.append(try decoder.decode(ClipboardItem.self, from: data))
            } catch {
                throw StoreError.corruptPayload(error.localizedDescription)
            }
        }
        return result
    }

    private static func readGroups(from db: OpaquePointer, decoder: JSONDecoder) throws -> [ClipboardGroup] {
        var stmt: OpaquePointer?
        let sql = "SELECT payload FROM groups ORDER BY sort_index ASC;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            throw StoreError.execFailed(errorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        var result: [ClipboardGroup] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw StoreError.stepFailed(rc, errorMessage(db))
            }
            let data = columnBlob(stmt, index: 0)
            guard !data.isEmpty else {
                throw StoreError.corruptPayload("empty group payload")
            }
            do {
                result.append(try decoder.decode(ClipboardGroup.self, from: data))
            } catch {
                throw StoreError.corruptPayload(error.localizedDescription)
            }
        }
        return result
    }

    private static func upsertItems(_ items: [ClipboardItem], on db: OpaquePointer, encoder: JSONEncoder) throws {
        var stmt: OpaquePointer?
        let sql = """
            INSERT INTO items (id, last_used, payload)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(id) DO UPDATE SET
                last_used = excluded.last_used,
                payload = excluded.payload;
            """
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            throw StoreError.execFailed(errorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        for item in items {
            let payload = try encoder.encode(item)
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: item.id.uuidString)
            sqlite3_bind_double(stmt, 2, item.lastUsed.timeIntervalSince1970)
            bindBlob(stmt, index: 3, data: payload)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw StoreError.stepFailed(rc, errorMessage(db))
            }
        }
    }

    private static func deleteItems(_ ids: [UUID], on db: OpaquePointer) throws {
        var stmt: OpaquePointer?
        let sql = "DELETE FROM items WHERE id = ?1;"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            throw StoreError.execFailed(errorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: id.uuidString)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw StoreError.stepFailed(rc, errorMessage(db))
            }
        }
    }

    private static func replaceGroups(_ groups: [ClipboardGroup], on db: OpaquePointer, encoder: JSONEncoder) throws {
        try exec("DELETE FROM groups;", on: db)
        guard !groups.isEmpty else { return }

        var stmt: OpaquePointer?
        let sql = "INSERT INTO groups (id, sort_index, payload) VALUES (?1, ?2, ?3);"
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let stmt else {
            throw StoreError.execFailed(errorMessage(db))
        }
        defer { sqlite3_finalize(stmt) }

        for (index, group) in groups.enumerated() {
            let payload = try encoder.encode(group)
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: group.id.uuidString)
            sqlite3_bind_int64(stmt, 2, Int64(index))
            bindBlob(stmt, index: 3, data: payload)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw StoreError.stepFailed(rc, errorMessage(db))
            }
        }
    }

    private static func exec(_ sql: String, on db: OpaquePointer) throws {
        var errorPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorPtr)
        if rc != SQLITE_OK {
            let message = errorPtr.map { String(cString: $0) } ?? errorMessage(db)
            if let errorPtr { sqlite3_free(errorPtr) }
            throw StoreError.execFailed(message)
        }
    }

    private static func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, sqliteTransient)
        }
    }

    private static func bindBlob(_ stmt: OpaquePointer, index: Int32, data: Data) {
        data.withUnsafeBytes { rawBuffer in
            if let base = rawBuffer.baseAddress, !rawBuffer.isEmpty {
                _ = sqlite3_bind_blob(stmt, index, base, Int32(rawBuffer.count), sqliteTransient)
            } else {
                _ = sqlite3_bind_blob(stmt, index, nil, 0, sqliteTransient)
            }
        }
    }

    private static func columnBlob(_ stmt: OpaquePointer, index: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0, let ptr = sqlite3_column_blob(stmt, index) else { return Data() }
        return Data(bytes: ptr, count: count)
    }

    private static func errorMessage(_ db: OpaquePointer) -> String {
        sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown sqlite error"
    }

    private static func restrictPermissions(at dir: URL) {
        let fm = FileManager.default
        for file in companionFiles(in: dir) where fm.fileExists(atPath: file.path) {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}
