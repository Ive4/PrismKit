// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import SQLite3

private struct NoteSessionReferenceIndex: Sendable {
    struct Entry: Sendable {
        let path: String
        let title: String
    }

    private struct ColonToken: Sendable {
        let utf8: [UInt8]
        let noteIndex: Int
    }

    let notes: [Entry]
    private let exactColonTokenNotes: [String: [Int]]
    private let colonTokens: [ColonToken]
    private let rawFallbackUTF8: [[UInt8]]

    init(rows: [(path: String, title: String, sources: [String], body: String)]) {
        var entries: [Entry] = []
        entries.reserveCapacity(rows.count)
        var exactMap: [String: [Int]] = [:]
        var tokenList: [ColonToken] = []
        var rawList: [[UInt8]] = []
        rawList.reserveCapacity(rows.count)

        for (noteIndex, row) in rows.enumerated() {
            entries.append(Entry(path: row.path, title: row.title))
            var seenTokensForNote = Set<String>()

            func recordTokens(from text: String) {
                let bytes = Array(text.utf8)
                var start = 0
                var hasColon = false
                let count = bytes.count
                var i = 0
                while i <= count {
                    let isSep = (i == count) || Self.isDelimiter(bytes[i])
                    if isSep {
                        if hasColon && i > start {
                            let slice = Array(bytes[start..<i])
                            if let tokenStr = String(bytes: slice, encoding: .utf8),
                               seenTokensForNote.insert(tokenStr).inserted {
                                exactMap[tokenStr, default: []].append(noteIndex)
                                tokenList.append(ColonToken(utf8: slice, noteIndex: noteIndex))
                            }
                        }
                        start = i + 1
                        hasColon = false
                    } else if bytes[i] == 58 { // ':'
                        hasColon = true
                    }
                    i += 1
                }
            }

            var combinedBytes: [UInt8] = []
            for src in row.sources {
                recordTokens(from: src)
                if !combinedBytes.isEmpty { combinedBytes.append(10) }
                combinedBytes.append(contentsOf: src.utf8)
            }
            recordTokens(from: row.body)
            if !combinedBytes.isEmpty { combinedBytes.append(10) }
            combinedBytes.append(contentsOf: row.body.utf8)
            rawList.append(combinedBytes)
        }

        self.notes = entries
        self.exactColonTokenNotes = exactMap
        self.colonTokens = tokenList
        self.rawFallbackUTF8 = rawList
    }

    func isReferenced(_ globalID: String) -> Bool {
        guard !globalID.isEmpty, !notes.isEmpty else { return false }
        let needle = Array(globalID.utf8)
        if Self.isDirectColonQuery(needle) {
            if exactColonTokenNotes[globalID] != nil {
                return true
            }
            for token in colonTokens where token.utf8.count > needle.count {
                if Self.utf8Contains(haystack: token.utf8, needle: needle) {
                    return true
                }
            }
            return false
        }
        for raw in rawFallbackUTF8 {
            if Self.utf8Contains(haystack: raw, needle: needle) {
                return true
            }
        }
        return false
    }

    func referencedNotes(for globalID: String) -> [(path: String, title: String)] {
        guard !globalID.isEmpty, !notes.isEmpty else { return [] }
        let needle = Array(globalID.utf8)
        var matchedIndices: [Int] = []
        if Self.isDirectColonQuery(needle) {
            var seen = Set<Int>()
            if let exact = exactColonTokenNotes[globalID] {
                for idx in exact where seen.insert(idx).inserted {
                    matchedIndices.append(idx)
                }
            }
            for token in colonTokens where token.utf8.count > needle.count && !seen.contains(token.noteIndex) {
                if Self.utf8Contains(haystack: token.utf8, needle: needle) {
                    if seen.insert(token.noteIndex).inserted {
                        matchedIndices.append(token.noteIndex)
                    }
                }
            }
            matchedIndices.sort()
        } else {
            for (idx, raw) in rawFallbackUTF8.enumerated() {
                if Self.utf8Contains(haystack: raw, needle: needle) {
                    matchedIndices.append(idx)
                }
            }
        }
        return matchedIndices.map { (path: notes[$0].path, title: notes[$0].title) }
    }

    private static func isDirectColonQuery(_ bytes: [UInt8]) -> Bool {
        var hasColon = false
        for b in bytes {
            if isDelimiter(b) { return false }
            if b == 58 { hasColon = true }
        }
        return hasColon
    }

    private static func isDelimiter(_ byte: UInt8) -> Bool {
        if byte <= 0x20 { return true }
        switch byte {
        case 96, // `
             39, // '
             34, // "
             40, // (
             41, // )
             91, // [
             93, // ]
             123, // {
             125, // }
             60, // <
             62, // >
             44, // ,
             59, // ;
             124: // |
            return true
        default:
            return false
        }
    }

    private static func utf8Contains(haystack: [UInt8], needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBufferPointer { hBuf in
            guard let hBase = hBuf.baseAddress else { return false }
            return needle.withUnsafeBufferPointer { nBuf in
                guard let nBase = nBuf.baseAddress else { return false }
                return Darwin.memmem(hBase, hBuf.count, nBase, nBuf.count) != nil
            }
        }
    }
}

final class AIMemoryStore: @unchecked Sendable {
    private static let indexSchemaVersionKey = "index_schema_version"
    private static let indexSchemaVersion = "2"

    let databaseURL: URL
    let lock = NSLock()
    private let searchConfigBox = Locked<AIMemoryConfig?>(nil)
    private var db: OpaquePointer?

    func setSearchConfig(_ config: AIMemoryConfig) {
        searchConfigBox.set(config.normalized())
    }
    private var cachedNoteRefIndex: NoteSessionReferenceIndex?
    private var cachedNoteRefDataVersion: Int64 = -1
    private var cachedNoteRefLocalGen: UInt64 = 0
    private var localNotesMutationGen: UInt64 = 0

    init(databaseURL: URL = AIMemoryConfigStore.defaultDatabaseURL) throws {
        self.databaseURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let handle { sqlite3_close(handle) }
            throw NSError(domain: "AIMemoryStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)
        try createSchema()
    }

    deinit {
        lock.withLock {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }

    private func createSchema() throws {
        try lock.withLock {
            try exec("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;

            CREATE TABLE IF NOT EXISTS memory_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS notes (
                path TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                layer TEXT NOT NULL,
                note_type TEXT NOT NULL DEFAULT '',
                tags_json TEXT NOT NULL DEFAULT '[]',
                aliases_json TEXT NOT NULL DEFAULT '[]',
                confidence TEXT NOT NULL DEFAULT '',
                reviewed INTEGER NOT NULL DEFAULT 0,
                created TEXT NOT NULL DEFAULT '',
                updated TEXT NOT NULL DEFAULT '',
                sources_json TEXT NOT NULL DEFAULT '[]',
                line_count INTEGER NOT NULL DEFAULT 0,
                mtime_ms INTEGER NOT NULL DEFAULT 0,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                body TEXT NOT NULL DEFAULT ''
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
                path UNINDEXED,
                title,
                aliases,
                tags,
                body,
                tokenize='unicode61'
            );

            CREATE TABLE IF NOT EXISTS note_chunks (
                chunk_id TEXT PRIMARY KEY,
                path TEXT NOT NULL,
                ordinal INTEGER NOT NULL,
                heading_path TEXT NOT NULL DEFAULT '',
                start_line INTEGER NOT NULL,
                end_line INTEGER NOT NULL,
                char_count INTEGER NOT NULL,
                content TEXT NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_note_chunks_path ON note_chunks(path, ordinal);

            CREATE VIRTUAL TABLE IF NOT EXISTS note_chunks_fts USING fts5(
                chunk_id UNINDEXED,
                path UNINDEXED,
                title,
                heading_path,
                meta_tokens,
                body,
                tokenize='unicode61'
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS note_chunks_vocab USING fts5vocab(note_chunks_fts, row);

            CREATE TABLE IF NOT EXISTS note_links (
                source_path TEXT NOT NULL,
                raw_target TEXT NOT NULL,
                resolved_path TEXT,
                exists_flag INTEGER NOT NULL DEFAULT 0,
                alias TEXT
            );

            CREATE INDEX IF NOT EXISTS idx_note_links_source ON note_links(source_path);
            CREATE INDEX IF NOT EXISTS idx_note_links_resolved ON note_links(resolved_path);

            CREATE TABLE IF NOT EXISTS inbox_items (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                content TEXT NOT NULL,
                why TEXT NOT NULL DEFAULT '',
                project TEXT NOT NULL DEFAULT '',
                session_global_id TEXT NOT NULL DEFAULT '',
                tags_json TEXT NOT NULL DEFAULT '[]',
                status TEXT NOT NULL DEFAULT 'pending',
                target_path TEXT NOT NULL DEFAULT '',
                created_at_ms INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_inbox_status_created ON inbox_items(status, created_at_ms DESC);

            CREATE TABLE IF NOT EXISTS distilled_sessions (
                session_global_id TEXT PRIMARY KEY,
                distilled_updated_at_ms INTEGER NOT NULL,
                target_date TEXT NOT NULL DEFAULT '',
                run_id TEXT NOT NULL DEFAULT '',
                distilled_at_ms INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_distilled_sessions_date ON distilled_sessions(target_date);
            """)

            // Safe migration for existing databases missing target_path column.
            var hasTargetPath = false
            try withStatement("PRAGMA table_info(inbox_items);") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if colString(stmt, 1) == "target_path" {
                        hasTargetPath = true
                        break
                    }
                }
            }
            if !hasTargetPath {
                try exec("ALTER TABLE inbox_items ADD COLUMN target_path TEXT NOT NULL DEFAULT '';")
            }

            try ensureChunkSchemaMigratedLocked()
        }
    }

    func ensureChunkSchemaMigratedLocked() throws {
        if getMetaLocked(Self.indexSchemaVersionKey) == Self.indexSchemaVersion {
            return
        }

        var noteCount = 0
        try withStatement("SELECT COUNT(*) FROM notes;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                noteCount = Int(sqlite3_column_int(stmt, 0))
            }
        }

        if noteCount == 0 {
            setMetaLocked(Self.indexSchemaVersionKey, value: Self.indexSchemaVersion)
            return
        }

        var rows: [(path: String, title: String, aliases: [String], tags: [String], lineCount: Int, body: String)] = []
        rows.reserveCapacity(noteCount)
        try withStatement("SELECT path, title, aliases_json, tags_json, line_count, body FROM notes;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append((
                    path: colString(stmt, 0),
                    title: colString(stmt, 1),
                    aliases: decodeJSONStringArray(colString(stmt, 2)),
                    tags: decodeJSONStringArray(colString(stmt, 3)),
                    lineCount: Int(sqlite3_column_int(stmt, 4)),
                    body: colString(stmt, 5)
                ))
            }
        }

        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try exec("DELETE FROM note_chunks; DELETE FROM note_chunks_fts;")
            for row in rows {
                let bodyLines = AIMemoryVaultEngine.exactLineCount(row.body)
                let fmOffset = max(0, row.lineCount - bodyLines)
                let chunks = AIMemoryChunker.chunkMarkdownNote(
                    relPath: row.path,
                    rawOrBody: row.body,
                    frontmatterOffset: fmOffset
                )
                try insertChunksLocked(
                    title: row.title,
                    aliases: row.aliases,
                    tags: row.tags,
                    chunks: chunks
                )
            }
            setMetaLocked(Self.indexSchemaVersionKey, value: Self.indexSchemaVersion)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    private func deleteChunksLocked(path: String) throws {
        try withStatement("DELETE FROM note_chunks WHERE path = ?;") { stmt in
            bindText(stmt, 1, path)
            try stepDone(stmt)
        }
        try withStatement("DELETE FROM note_chunks_fts WHERE path = ?;") { stmt in
            bindText(stmt, 1, path)
            try stepDone(stmt)
        }
    }

    private func insertChunksLocked(
        title: String,
        aliases: [String],
        tags: [String],
        chunks: [AIMemoryNoteChunk]
    ) throws {
        guard !chunks.isEmpty else { return }
        let titleTokens = AISessionStore.tokenizeForMemoryFTS(title)
        let metaTokens = AISessionStore.tokenizeForMemoryFTS((aliases + tags).joined(separator: " "))

        try withStatement("""
        INSERT INTO note_chunks(chunk_id, path, ordinal, heading_path, start_line, end_line, char_count, content)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """) { chunkStmt in
            try withStatement("""
            INSERT INTO note_chunks_fts(chunk_id, path, title, heading_path, meta_tokens, body)
            VALUES (?, ?, ?, ?, ?, ?);
            """) { ftsStmt in
                for chunk in chunks {
                    sqlite3_reset(chunkStmt)
                    sqlite3_clear_bindings(chunkStmt)
                    bindText(chunkStmt, 1, chunk.chunkID)
                    bindText(chunkStmt, 2, chunk.path)
                    sqlite3_bind_int(chunkStmt, 3, Int32(chunk.ordinal))
                    bindText(chunkStmt, 4, chunk.headingPath)
                    sqlite3_bind_int(chunkStmt, 5, Int32(chunk.startLine))
                    sqlite3_bind_int(chunkStmt, 6, Int32(chunk.endLine))
                    sqlite3_bind_int(chunkStmt, 7, Int32(chunk.charCount))
                    bindText(chunkStmt, 8, chunk.content)
                    try stepDone(chunkStmt)

                    sqlite3_reset(ftsStmt)
                    sqlite3_clear_bindings(ftsStmt)
                    bindText(ftsStmt, 1, chunk.chunkID)
                    bindText(ftsStmt, 2, chunk.path)
                    bindText(ftsStmt, 3, titleTokens)
                    bindText(ftsStmt, 4, AISessionStore.tokenizeForMemoryFTS(chunk.headingPath))
                    bindText(ftsStmt, 5, metaTokens)
                    bindText(ftsStmt, 6, AISessionStore.tokenizeForMemoryFTS(chunk.content))
                    try stepDone(ftsStmt)
                }
            }
        }
    }

    // MARK: - Meta & Watermarks

    func getMeta(_ key: String) -> String? {
        lock.withLock {
            getMetaLocked(key)
        }
    }

    func setMeta(_ key: String, value: String) {
        lock.withLock {
            setMetaLocked(key, value: value)
        }
    }

    private func getMetaLocked(_ key: String) -> String? {
        var result: String?
        try? withStatement("SELECT value FROM memory_meta WHERE key = ? LIMIT 1;") { stmt in
            bindText(stmt, 1, key)
            if sqlite3_step(stmt) == SQLITE_ROW {
                result = colString(stmt, 0)
            }
        }
        return result
    }

    private func setMetaLocked(_ key: String, value: String) {
        try? withStatement("""
        INSERT INTO memory_meta(key, value) VALUES (?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value;
        """) { stmt in
            bindText(stmt, 1, key)
            bindText(stmt, 2, value)
            try stepDone(stmt)
        }
    }

    func lastDailyCursorMs() -> Int64 {
        Int64(getMeta("last_daily_cursor_ms") ?? "0") ?? 0
    }

    func setLastDailyCursorMs(_ value: Int64) {
        setMeta("last_daily_cursor_ms", value: String(max(0, value)))
    }

    func lastWeeklyCursorMs() -> Int64 {
        Int64(getMeta("last_weekly_cursor_ms") ?? "0") ?? 0
    }

    func setLastWeeklyCursorMs(_ value: Int64) {
        setMeta("last_weekly_cursor_ms", value: String(max(0, value)))
    }

    func lastIndexedAtMs() -> Int64 {
        Int64(getMeta("last_indexed_at_ms") ?? "0") ?? 0
    }

    // MARK: - Reindexing & Link Graph

    @discardableResult
    func reindexVault(vaultURL: URL, forceFull: Bool = false) throws -> (indexed: Int, removed: Int, total: Int) {
        let fm = FileManager.default
        let stdVault = vaultURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: stdVault.path, isDirectory: &isDir), isDir.boolValue else {
            return (0, 0, 0)
        }

        let basePath = stdVault.path
        var diskFiles: [(relPath: String, url: URL, mtimeMs: Int64, sizeBytes: Int64)] = []
        if let enumerator = fm.enumerator(
            at: stdVault,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                if name.hasPrefix(".") {
                    enumerator.skipDescendants()
                    continue
                }
                guard let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      rv.isRegularFile == true else { continue }
                guard url.pathExtension.lowercased() == "md" else { continue }
                let full = url.standardizedFileURL.path
                guard full.hasPrefix(basePath + "/") else { continue }
                let rel = AIMemoryVaultEngine.normalizeRelativePath(String(full.dropFirst(basePath.count + 1)))
                let mtimeMs = Int64((rv.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                let sizeBytes = Int64(rv.fileSize ?? 0)
                diskFiles.append((rel, url, mtimeMs, sizeBytes))
            }
        }

        return try lock.withLock {
            let storedVault = getMetaLocked("vault_path")
            let mustFull = forceFull || (storedVault != nil && storedVault != stdVault.path)

            var existingCursors: [String: (mtimeMs: Int64, sizeBytes: Int64)] = [:]
            if !mustFull {
                try withStatement("SELECT path, mtime_ms, size_bytes FROM notes;") { stmt in
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        existingCursors[colString(stmt, 0)] = (
                            sqlite3_column_int64(stmt, 1),
                            sqlite3_column_int64(stmt, 2)
                        )
                    }
                }
            }

            let diskPaths = Set(diskFiles.map(\.relPath))
            var removedCount = 0
            var indexedCount = 0

            try exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                if mustFull {
                    try exec("DELETE FROM notes; DELETE FROM notes_fts; DELETE FROM note_chunks; DELETE FROM note_chunks_fts; DELETE FROM note_links;")
                } else {
                    var toRemove: [String] = []
                    for oldPath in existingCursors.keys where !diskPaths.contains(oldPath) {
                        toRemove.append(oldPath)
                    }
                    for p in toRemove {
                        try withStatement("DELETE FROM notes WHERE path = ?;") { stmt in
                            bindText(stmt, 1, p)
                            try stepDone(stmt)
                        }
                        try withStatement("DELETE FROM notes_fts WHERE path = ?;") { stmt in
                            bindText(stmt, 1, p)
                            try stepDone(stmt)
                        }
                        try deleteChunksLocked(path: p)
                        removedCount += 1
                    }
                }

                for file in diskFiles {
                    if !mustFull,
                       let cursor = existingCursors[file.relPath],
                       cursor.mtimeMs == file.mtimeMs,
                       cursor.sizeBytes == file.sizeBytes {
                        continue
                    }
                    guard let rawText = try? String(contentsOf: file.url, encoding: .utf8) else {
                        continue
                    }
                    let parsed = AIMemoryVaultEngine.parseFrontmatter(rawText)
                    let title = AIMemoryVaultEngine.extractTitle(body: parsed.body, fallbackPath: file.relPath)
                    let layer = AIMemoryVaultEngine.classifyLayer(relativePath: file.relPath).rawValue
                    let lineCount = AIMemoryVaultEngine.exactLineCount(rawText)

                    try withStatement("""
                    INSERT INTO notes (
                        path, title, layer, note_type, tags_json, aliases_json, confidence,
                        reviewed, created, updated, sources_json, line_count, mtime_ms, size_bytes, body
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET
                        title = excluded.title,
                        layer = excluded.layer,
                        note_type = excluded.note_type,
                        tags_json = excluded.tags_json,
                        aliases_json = excluded.aliases_json,
                        confidence = excluded.confidence,
                        reviewed = excluded.reviewed,
                        created = excluded.created,
                        updated = excluded.updated,
                        sources_json = excluded.sources_json,
                        line_count = excluded.line_count,
                        mtime_ms = excluded.mtime_ms,
                        size_bytes = excluded.size_bytes,
                        body = excluded.body;
                    """) { stmt in
                        bindText(stmt, 1, file.relPath)
                        bindText(stmt, 2, title)
                        bindText(stmt, 3, layer)
                        bindText(stmt, 4, parsed.noteType)
                        bindText(stmt, 5, encodeJSONStringArray(parsed.tags))
                        bindText(stmt, 6, encodeJSONStringArray(parsed.aliases))
                        bindText(stmt, 7, parsed.confidence)
                        sqlite3_bind_int(stmt, 8, parsed.reviewed ? 1 : 0)
                        bindText(stmt, 9, parsed.created)
                        bindText(stmt, 10, parsed.updated)
                        bindText(stmt, 11, encodeJSONStringArray(parsed.sources))
                        sqlite3_bind_int(stmt, 12, Int32(lineCount))
                        sqlite3_bind_int64(stmt, 13, file.mtimeMs)
                        sqlite3_bind_int64(stmt, 14, file.sizeBytes)
                        bindText(stmt, 15, parsed.body)
                        try stepDone(stmt)
                    }

                    try withStatement("DELETE FROM notes_fts WHERE path = ?;") { stmt in
                        bindText(stmt, 1, file.relPath)
                        try stepDone(stmt)
                    }
                    try withStatement("INSERT INTO notes_fts(path, title, aliases, tags, body) VALUES (?, ?, ?, ?, ?);") { stmt in
                        bindText(stmt, 1, file.relPath)
                        bindText(stmt, 2, AISessionStore.tokenizeForFTS(title))
                        bindText(stmt, 3, AISessionStore.tokenizeForFTS(parsed.aliases.joined(separator: " ")))
                        bindText(stmt, 4, AISessionStore.tokenizeForFTS(parsed.tags.joined(separator: " ")))
                        bindText(stmt, 5, AISessionStore.tokenizeForFTS(parsed.body))
                        try stepDone(stmt)
                    }
                    try deleteChunksLocked(path: file.relPath)
                    let chunks = AIMemoryChunker.chunkMarkdownNote(
                        relPath: file.relPath,
                        rawOrBody: rawText,
                        frontmatterOffset: -1
                    )
                    try insertChunksLocked(
                        title: title,
                        aliases: parsed.aliases,
                        tags: parsed.tags,
                        chunks: chunks
                    )
                    indexedCount += 1
                }

                // Rebuild link graph when anything changed or full reindex ran
                if mustFull || indexedCount > 0 || removedCount > 0 {
                    try rebuildLinksLocked()
                }

                setMetaLocked(Self.indexSchemaVersionKey, value: Self.indexSchemaVersion)
                setMetaLocked("vault_path", value: stdVault.path)
                setMetaLocked("last_indexed_at_ms", value: String(Int64(Date().timeIntervalSince1970 * 1000)))
                try exec("COMMIT;")
                if mustFull || removedCount > 0 || indexedCount > 0 {
                    localNotesMutationGen &+= 1
                    cachedNoteRefIndex = nil
                }
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }

            return (indexedCount, removedCount, diskFiles.count)
        }
    }

    private func rebuildLinksLocked() throws {
        var exactPaths: Set<String> = []
        var lowerPathMap: [String: String] = [:]
        var lowerStemMap: [String: [String]] = [:]
        var lowerAliasMap: [String: String] = [:]
        var bodies: [(path: String, body: String)] = []

        try withStatement("SELECT path, aliases_json, body FROM notes;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = colString(stmt, 0)
                let aliases = decodeJSONStringArray(colString(stmt, 1))
                let body = colString(stmt, 2)
                exactPaths.insert(path)
                lowerPathMap[path.lowercased()] = path
                let filename = URL(fileURLWithPath: path).lastPathComponent
                let stem = filename.lowercased().hasSuffix(".md") ? String(filename.dropLast(3)).lowercased() : filename.lowercased()
                lowerStemMap[stem, default: []].append(path)
                for alias in aliases {
                    let key = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !key.isEmpty && lowerAliasMap[key] == nil {
                        lowerAliasMap[key] = path
                    }
                }
                bodies.append((path, body))
            }
        }

        try exec("DELETE FROM note_links;")
        for item in bodies {
            let links = AIMemoryVaultEngine.extractWikilinks(item.body)
            for link in links {
                let resolved = AIMemoryVaultEngine.resolveWikilinkTarget(
                    link.target,
                    exactPaths: exactPaths,
                    lowerPathMap: lowerPathMap,
                    lowerStemMap: lowerStemMap,
                    lowerAliasMap: lowerAliasMap
                )
                try withStatement("""
                INSERT INTO note_links(source_path, raw_target, resolved_path, exists_flag, alias)
                VALUES (?, ?, ?, ?, ?);
                """) { stmt in
                    bindText(stmt, 1, item.path)
                    bindText(stmt, 2, link.rawTarget)
                    bindOptionalText(stmt, 3, resolved)
                    sqlite3_bind_int(stmt, 4, resolved != nil ? 1 : 0)
                    bindOptionalText(stmt, 5, link.alias)
                    try stepDone(stmt)
                }
            }
        }
    }

    // MARK: - Counts, Search, Read & Links

    func totalNoteCount() -> Int {
        lock.withLock {
            var count = 0
            try? withStatement("SELECT COUNT(*) FROM notes;") { stmt in
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count = Int(sqlite3_column_int(stmt, 0))
                }
            }
            return count
        }
    }

    func countsByLayer() -> [String: Int] {
        lock.withLock {
            var map: [String: Int] = [:]
            try? withStatement("SELECT layer, COUNT(*) FROM notes GROUP BY layer;") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    map[colString(stmt, 0)] = Int(sqlite3_column_int(stmt, 1))
                }
            }
            return map
        }
    }

    func allNotes(includeBody: Bool = false) -> [AIMemoryNoteRecord] {
        lock.withLock {
            let linkCounts = fetchLinkCountsLocked()
            var results: [AIMemoryNoteRecord] = []
            try? withStatement("""
            SELECT path, title, layer, note_type, tags_json, aliases_json, confidence,
                   reviewed, created, updated, sources_json, line_count, mtime_ms, size_bytes, body
            FROM notes ORDER BY path ASC;
            """) { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    results.append(decodeNoteRow(stmt, query: "", includeBody: includeBody, linkCounts: linkCounts))
                }
            }
            return results
        }
    }

    func allLinksBySource() -> (bySource: [String: [AIMemoryLinkInfo]], incomingCounts: [String: Int]) {
        lock.withLock {
            var bySource: [String: [AIMemoryLinkInfo]] = [:]
            var incomingCounts: [String: Int] = [:]
            try? withStatement("SELECT source_path, raw_target, resolved_path, exists_flag, alias FROM note_links;") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let source = colString(stmt, 0)
                    let raw = colString(stmt, 1)
                    let resolved = colOptionalString(stmt, 2)
                    let exists = sqlite3_column_int(stmt, 3) != 0
                    let alias = colOptionalString(stmt, 4)
                    let target: String
                    if let pipeIdx = raw.firstIndex(of: "|") {
                        target = String(raw[..<pipeIdx]).replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespaces)
                    } else {
                        target = raw
                    }
                    bySource[source, default: []].append(AIMemoryLinkInfo(
                        target: target,
                        rawTarget: raw,
                        resolvedPath: resolved,
                        exists: exists,
                        alias: alias
                    ))
                    if let resolved, exists {
                        incomingCounts[resolved, default: 0] += 1
                    }
                }
            }
            return (bySource, incomingCounts)
        }
    }

    func searchNotes(
        query: String,
        layer: String? = nil,
        noteType: String? = nil,
        tag: String? = nil,
        reviewed: Bool? = nil,
        limit: Int = 20,
        hops: Int? = nil,
        mode: String = "notes",
        rerank: String = "auto",
        rerankSettings: AIMemoryRerankSettings? = nil,
        reranker: AIMemoryReranker = .shared
    ) -> AIMemorySearchResponse {
        let storedConfig = searchConfigBox.get()
        let resolvedHops = hops.map { max(1, min($0, 2)) } ?? (storedConfig?.defaultSearchHops ?? 1)
        let normalizedRerank = Self.normalizeRerankMode(rerank)
        let effectiveRerankSettings = rerankSettings ?? storedConfig.map { AIMemoryRerankSettings.fromConfig($0) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, min(limit, 200))
        let effectiveHops = (resolvedHops >= 2 && !trimmed.isEmpty) ? 2 : 1
        let normalizedMode = Self.normalizeSearchMode(mode)
        let wantsPassages = (normalizedMode == "passages" || normalizedMode == "hybrid")
        let shouldCaptureRerank = !trimmed.isEmpty && normalizedRerank != "off" && (effectiveRerankSettings?.isActive == true)

        let phase2: (response: AIMemorySearchResponse, rerankPool: [(chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)]) = lock.withLock {
            try? ensureChunkSchemaMigratedLocked()
            let linkCounts = fetchLinkCountsLocked()

            if effectiveHops >= 2 {
                return searchNotesMultiHopLocked(
                    query: trimmed,
                    layer: layer,
                    noteType: noteType,
                    tag: tag,
                    reviewed: reviewed,
                    limit: safeLimit,
                    mode: normalizedMode,
                    linkCounts: linkCounts,
                    captureTopChunksForRerank: shouldCaptureRerank
                )
            }

            var conditions: [String] = []
            var strings: [String] = []
            var ints: [Int64] = []

            let useLikeFallback = !trimmed.isEmpty && AISessionStore.containsSingleCharCJKToken(trimmed)
            let ftsQuery = trimmed.isEmpty ? "" : AISessionStore.buildFTSMatchQuery(trimmed)
            let useFTS = !trimmed.isEmpty && !useLikeFallback && !ftsQuery.isEmpty

            if !useFTS && !trimmed.isEmpty {
                let escaped = AISessionStore.escapeLikePattern(trimmed)
                let pat = "%\(escaped)%"
                conditions.append("(n.title LIKE ? ESCAPE '\\' OR n.path LIKE ? ESCAPE '\\' OR n.body LIKE ? ESCAPE '\\' OR n.aliases_json LIKE ? ESCAPE '\\' OR n.tags_json LIKE ? ESCAPE '\\')")
                strings.append(contentsOf: [pat, pat, pat, pat, pat])
            }

            appendStructuredFilters(
                layer: layer,
                noteType: noteType,
                tag: tag,
                reviewed: reviewed,
                conditions: &conditions,
                strings: &strings,
                ints: &ints
            )

            if useFTS {
                let ftsConditions = ["note_chunks_fts MATCH ?"] + conditions
                let ftsStrings = [ftsQuery] + strings
                let whereClause = " WHERE " + ftsConditions.joined(separator: " AND ")
                let sql = """
                SELECT c.chunk_id, c.path, c.heading_path, c.start_line, c.end_line, c.content,
                       bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0),
                       n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
                       n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
                FROM note_chunks_fts
                JOIN note_chunks c ON c.chunk_id = note_chunks_fts.chunk_id
                JOIN notes n ON n.path = c.path
                \(whereClause)
                ORDER BY bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0) ASC, n.mtime_ms DESC, c.ordinal ASC;
                """

                var orderedPaths: [String] = []
                var notesByPath: [String: AIMemoryNoteRecord] = [:]
                var matchedChunksByPath: [String: [AIMemoryMatchedChunk]] = [:]
                var allPassages: [AIMemoryMatchedChunk] = []
                var rerankPool: [(chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)] = []

                try? withStatement(sql) { stmt in
                    var bindIdx: Int32 = 1
                    for s in ftsStrings { bindText(stmt, bindIdx, s); bindIdx += 1 }
                    for v in ints { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let chunkID = colString(stmt, 0)
                        let path = colString(stmt, 1)
                        let headingPath = colString(stmt, 2)
                        let startLine = Int(sqlite3_column_int(stmt, 3))
                        let endLine = Int(sqlite3_column_int(stmt, 4))
                        let chunkContent = colString(stmt, 5)
                        let score = -sqlite3_column_double(stmt, 6)

                        if notesByPath[path] == nil {
                            var note = decodeNoteRow(stmt, query: trimmed, includeBody: false, linkCounts: linkCounts, columnOffset: 7)
                            let excerpt = makeSnippet(body: chunkContent, query: trimmed, fallbackTitle: note.title)
                            let formattedSnippet = formatChunkSnippet(
                                headingPath: headingPath,
                                startLine: startLine,
                                endLine: endLine,
                                excerpt: excerpt
                            )
                            note.snippet = formattedSnippet
                            let matched = AIMemoryMatchedChunk(
                                chunkID: chunkID,
                                path: path,
                                headingPath: headingPath,
                                startLine: startLine,
                                endLine: endLine,
                                snippet: excerpt,
                                score: score,
                                hop: 1,
                                viaTerms: nil
                            )
                            orderedPaths.append(path)
                            notesByPath[path] = note
                            matchedChunksByPath[path] = [matched]
                            if wantsPassages { allPassages.append(matched) }
                            if shouldCaptureRerank && rerankPool.count < AIMemoryReranker.maxCandidates {
                                rerankPool.append((matched, note))
                            }
                        } else if (matchedChunksByPath[path]?.count ?? 0) < 3 || wantsPassages || (shouldCaptureRerank && rerankPool.count < AIMemoryReranker.maxCandidates) {
                            let noteRecord = notesByPath[path]!
                            let excerpt = makeSnippet(body: chunkContent, query: trimmed, fallbackTitle: noteRecord.title)
                            let matched = AIMemoryMatchedChunk(
                                chunkID: chunkID,
                                path: path,
                                headingPath: headingPath,
                                startLine: startLine,
                                endLine: endLine,
                                snippet: excerpt,
                                score: score,
                                hop: 1,
                                viaTerms: nil
                            )
                            if (matchedChunksByPath[path]?.count ?? 0) < 3 {
                                matchedChunksByPath[path, default: []].append(matched)
                            }
                            if wantsPassages { allPassages.append(matched) }
                            if shouldCaptureRerank && rerankPool.count < AIMemoryReranker.maxCandidates {
                                rerankPool.append((matched, noteRecord))
                            }
                        }
                    }
                }

                let total = orderedPaths.count
                let items = orderedPaths.prefix(safeLimit).compactMap { path -> AIMemoryNoteRecord? in
                    guard var note = notesByPath[path] else { return nil }
                    note.matchedChunks = matchedChunksByPath[path]
                    return note
                }

                let resp = AIMemorySearchResponse(
                    ok: true,
                    query: trimmed,
                    totalMatched: total,
                    items: items,
                    hops: 1,
                    mode: normalizedMode,
                    passages: wantsPassages ? Array(allPassages.prefix(safeLimit)) : nil
                )
                return (resp, rerankPool)
            }

            let whereClause = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
            let orderClause = " ORDER BY n.mtime_ms DESC, n.path ASC"
            let countSQL = "SELECT COUNT(*) FROM notes n" + whereClause + ";"
            var total = 0
            try? withStatement(countSQL) { stmt in
                var bindIdx: Int32 = 1
                for s in strings { bindText(stmt, bindIdx, s); bindIdx += 1 }
                for v in ints { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    total = Int(sqlite3_column_int(stmt, 0))
                }
            }

            let sql = """
            SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
                   n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
            FROM notes n
            """ + whereClause + orderClause + " LIMIT \(safeLimit);"
            var items: [AIMemoryNoteRecord] = []
            try? withStatement(sql) { stmt in
                var bindIdx: Int32 = 1
                for s in strings { bindText(stmt, bindIdx, s); bindIdx += 1 }
                for v in ints { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    items.append(decodeNoteRow(stmt, query: trimmed, includeBody: false, linkCounts: linkCounts))
                }
            }

            var allPassages: [AIMemoryMatchedChunk] = []
            var rerankPool: [(chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)] = []
            if !trimmed.isEmpty && !items.isEmpty {
                let pat = "%\(AISessionStore.escapeLikePattern(trimmed))%"
                for idx in items.indices {
                    let notePath = items[idx].path
                    let noteTitle = items[idx].title
                    var chunks: [AIMemoryMatchedChunk] = []
                    try? withStatement("""
                    SELECT chunk_id, path, heading_path, start_line, end_line, content
                    FROM note_chunks
                    WHERE path = ? AND (content LIKE ? ESCAPE '\\' OR heading_path LIKE ? ESCAPE '\\')
                    ORDER BY ordinal ASC
                    LIMIT 3;
                    """) { stmt in
                        bindText(stmt, 1, notePath)
                        bindText(stmt, 2, pat)
                        bindText(stmt, 3, pat)
                        while sqlite3_step(stmt) == SQLITE_ROW {
                            let chunkID = colString(stmt, 0)
                            let path = colString(stmt, 1)
                            let headingPath = colString(stmt, 2)
                            let startLine = Int(sqlite3_column_int(stmt, 3))
                            let endLine = Int(sqlite3_column_int(stmt, 4))
                            let content = colString(stmt, 5)
                            let excerpt = makeSnippet(body: content, query: trimmed, fallbackTitle: noteTitle)
                            chunks.append(AIMemoryMatchedChunk(
                                chunkID: chunkID,
                                path: path,
                                headingPath: headingPath,
                                startLine: startLine,
                                endLine: endLine,
                                snippet: excerpt,
                                score: 1.0,
                                hop: 1,
                                viaTerms: nil
                            ))
                        }
                    }
                    if let first = chunks.first {
                        items[idx].matchedChunks = chunks
                        items[idx].snippet = formatChunkSnippet(
                            headingPath: first.headingPath,
                            startLine: first.startLine,
                            endLine: first.endLine,
                            excerpt: first.snippet
                        )
                        if wantsPassages { allPassages.append(contentsOf: chunks) }
                        if shouldCaptureRerank {
                            for ch in chunks where rerankPool.count < AIMemoryReranker.maxCandidates {
                                rerankPool.append((ch, items[idx]))
                            }
                        }
                    }
                }
            }

            let resp = AIMemorySearchResponse(
                ok: true,
                query: trimmed,
                totalMatched: total,
                items: items,
                hops: 1,
                mode: normalizedMode,
                passages: wantsPassages ? Array(allPassages.prefix(safeLimit)) : nil
            )
            return (resp, rerankPool)
        }

        if shouldCaptureRerank, let settings = effectiveRerankSettings {
            return applyRerankIfPossible(
                query: trimmed,
                baseResponse: phase2.response,
                rerankPool: phase2.rerankPool,
                limit: safeLimit,
                mode: normalizedMode,
                settings: settings,
                reranker: reranker
            )
        }
        return phase2.response
    }

    func getNote(ref: String, maxChars: Int = 20_000) -> AIMemoryNoteRecord? {
        let safeMax = max(200, min(maxChars, 100_000))
        return lock.withLock {
            guard let resolved = resolveRefLocked(ref) else { return nil }
            let linkCounts = fetchLinkCountsLocked()
            var record: AIMemoryNoteRecord?
            try? withStatement("""
            SELECT path, title, layer, note_type, tags_json, aliases_json, confidence,
                   reviewed, created, updated, sources_json, line_count, mtime_ms, size_bytes, body
            FROM notes WHERE path = ? LIMIT 1;
            """) { stmt in
                bindText(stmt, 1, resolved)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    var note = decodeNoteRow(stmt, query: "", includeBody: true, linkCounts: linkCounts)
                    if let body = note.body, body.count > safeMax {
                        note.body = String(body.prefix(safeMax)) + "\n\n... [truncated]"
                    }
                    record = note
                }
            }
            return record
        }
    }

    func getLinks(ref: String) -> AIMemoryLinksResponse? {
        lock.withLock {
            guard let resolved = resolveRefLocked(ref) else { return nil }
            var title = URL(fileURLWithPath: resolved).deletingPathExtension().lastPathComponent
            try? withStatement("SELECT title FROM notes WHERE path = ? LIMIT 1;") { stmt in
                bindText(stmt, 1, resolved)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    title = colString(stmt, 0)
                }
            }

            var outgoing: [AIMemoryLinkInfo] = []
            var broken: [AIMemoryLinkInfo] = []
            try? withStatement("SELECT raw_target, resolved_path, exists_flag, alias FROM note_links WHERE source_path = ?;") { stmt in
                bindText(stmt, 1, resolved)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let raw = colString(stmt, 0)
                    let target = raw.components(separatedBy: "|").first?.replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespaces) ?? raw
                    let dest = colOptionalString(stmt, 1)
                    let exists = sqlite3_column_int(stmt, 2) != 0
                    let alias = colOptionalString(stmt, 3)
                    let info = AIMemoryLinkInfo(target: target, rawTarget: raw, resolvedPath: dest, exists: exists, alias: alias)
                    outgoing.append(info)
                    if !exists { broken.append(info) }
                }
            }

            var incoming: [AIMemoryLinkInfo] = []
            try? withStatement("SELECT source_path, raw_target, alias FROM note_links WHERE resolved_path = ? AND exists_flag = 1;") { stmt in
                bindText(stmt, 1, resolved)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let src = colString(stmt, 0)
                    let raw = colString(stmt, 1)
                    let alias = colOptionalString(stmt, 2)
                    incoming.append(AIMemoryLinkInfo(target: src, rawTarget: raw, resolvedPath: src, exists: true, alias: alias))
                }
            }

            return AIMemoryLinksResponse(ok: true, path: resolved, title: title, outgoing: outgoing, incoming: incoming, broken: broken)
        }
    }

    private func resolveRefLocked(_ ref: String) -> String? {
        let trimmed = AIMemoryVaultEngine.normalizeRelativePath(ref.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return nil }
        var exactPaths: Set<String> = []
        var lowerPathMap: [String: String] = [:]
        var lowerStemMap: [String: [String]] = [:]
        var lowerAliasMap: [String: String] = [:]
        try? withStatement("SELECT path, aliases_json FROM notes;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = colString(stmt, 0)
                let aliases = decodeJSONStringArray(colString(stmt, 1))
                exactPaths.insert(path)
                lowerPathMap[path.lowercased()] = path
                let name = URL(fileURLWithPath: path).lastPathComponent
                let stem = name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)).lowercased() : name.lowercased()
                lowerStemMap[stem, default: []].append(path)
                for a in aliases {
                    let k = a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !k.isEmpty && lowerAliasMap[k] == nil { lowerAliasMap[k] = path }
                }
            }
        }
        return AIMemoryVaultEngine.resolveWikilinkTarget(
            trimmed,
            exactPaths: exactPaths,
            lowerPathMap: lowerPathMap,
            lowerStemMap: lowerStemMap,
            lowerAliasMap: lowerAliasMap
        )
    }

    // MARK: - L0 Context & Deterministic Lint

    func buildContext(
        vaultURL: URL,
        config: AIMemoryConfig,
        project: String? = nil,
        maxChars: Int = 8000
    ) -> AIMemoryContextResponse {
        let safeMax = max(500, min(maxChars, 50_000))
        let projectFilter = project?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let projectFilterLower = projectFilter.lowercased()
        var candidates: [(path: String, title: String)] = [
            ("20-Memory/profile.md", "Profile"),
            ("20-Memory/devices.md", "Devices"),
            ("20-Memory/hot.md", "Hot Memory"),
            ("20-Memory/decisions.md", "Decisions (ADR)"),
            ("10-Wiki/overview.md", "Wiki Overview"),
        ]
        if !projectFilter.isEmpty,
           !projectFilter.contains("/"),
           !projectFilter.contains("\\"),
           !projectFilter.contains("..") {
            let projectNotePath = "10-Wiki/Projects/\(projectFilter).md"
            candidates.append((projectNotePath, "Project: \(projectFilter)"))
        }
        let hotLines = AIMemoryVaultEngine.hotLineCount(vaultURL: vaultURL)
        var sections: [AIMemoryContextSection] = []
        var used = 0
        var truncated = false

        for item in candidates {
            let url = vaultURL.appendingPathComponent(item.path)
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var body = AIMemoryVaultEngine.parseFrontmatter(raw).body
            if item.path == "20-Memory/decisions.md" && !projectFilterLower.isEmpty {
                let blocks = body.components(separatedBy: "\n## ")
                let matched = blocks.enumerated().compactMap { idx, block -> String? in
                    if idx == 0 { return nil }
                    return block.lowercased().contains(projectFilterLower) ? ("## " + block) : nil
                }
                body = matched.isEmpty ? "" : matched.joined(separator: "\n\n")
            }
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let remaining = safeMax - used
            if remaining <= 80 {
                truncated = true
                break
            }
            var secTruncated = false
            if body.count > remaining {
                body = String(body.prefix(remaining)) + "\n... [truncated]"
                secTruncated = true
                truncated = true
            }
            used += body.count
            sections.append(AIMemoryContextSection(path: item.path, title: item.title, content: body, truncated: secTruncated))
        }

        let markdown = sections.map { "### \($0.title) (`\($0.path)`)\n\n\($0.content)" }.joined(separator: "\n\n---\n\n")
        return AIMemoryContextResponse(
            ok: true,
            vaultPath: vaultURL.path,
            deviceRole: config.deviceRole.rawValue,
            hotLineCount: hotLines,
            hotMaxLines: config.hotMaxLines,
            sections: sections,
            markdown: markdown,
            truncated: truncated
        )
    }

    func runLint(vaultURL: URL, hotMaxLines: Int) -> AIMemoryLintReport {
        let notes = allNotes(includeBody: true)
        let graph = allLinksBySource()
        return AIMemoryVaultEngine.runLint(
            vaultURL: vaultURL,
            notes: notes,
            linksBySource: graph.bySource,
            incomingCounts: graph.incomingCounts,
            hotMaxLines: hotMaxLines
        )
    }

    // MARK: - Session Distillation State Derivation

    private static let distilledMigrationMetaKey = "distilled_sessions_migrated_v1"

    func hasDistilledSessionTracking() -> Bool {
        lock.withLock {
            if getMetaLocked(Self.distilledMigrationMetaKey) == "1" {
                return true
            }
            var count = 0
            try? withStatement("SELECT COUNT(*) FROM distilled_sessions;") { stmt in
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count = Int(sqlite3_column_int(stmt, 0))
                }
            }
            return count > 0
        }
    }

    func ensureDistilledSessionsMigrated(sessionStore: AISessionStore?, calendar: Calendar = .current) {
        let needsMigration = lock.withLock {
            getMetaLocked(Self.distilledMigrationMetaKey) != "1"
        }
        guard needsMigration else { return }
        let cursor = lastDailyCursorMs()
        guard cursor > 0 else { return }
        guard let sessionStore else { return }
        let legacyEntries = sessionStore.allCalendarEntries(upToMs: cursor)
        lock.withLock {
            guard getMetaLocked(Self.distilledMigrationMetaKey) != "1" else { return }
            try? exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withStatement("""
                INSERT OR IGNORE INTO distilled_sessions (
                    session_global_id, distilled_updated_at_ms, target_date, run_id, distilled_at_ms
                ) VALUES (?, ?, ?, ?, ?);
                """) { stmt in
                    for entry in legacyEntries {
                        let dateKey = Self.localDateKey(fromMs: entry.updatedAtMs, calendar: calendar)
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, 1, entry.globalID)
                        sqlite3_bind_int64(stmt, 2, entry.updatedAtMs)
                        bindText(stmt, 3, dateKey)
                        bindText(stmt, 4, "legacy-watermark")
                        sqlite3_bind_int64(stmt, 5, cursor)
                        try stepDone(stmt)
                    }
                }
                setMetaLocked(Self.distilledMigrationMetaKey, value: "1")
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
            }
        }
    }

    func distilledSessionWatermarks() -> [String: Int64] {
        lock.withLock {
            distilledSessionWatermarksLocked()
        }
    }

    private func distilledSessionWatermarksLocked() -> [String: Int64] {
        var map: [String: Int64] = [:]
        try? withStatement("SELECT session_global_id, distilled_updated_at_ms FROM distilled_sessions;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                map[colString(stmt, 0)] = sqlite3_column_int64(stmt, 1)
            }
        }
        return map
    }

    func recordDistilledSessions(
        _ snapshots: [(globalID: String, updatedAtMs: Int64)],
        targetDate: String,
        runID: String = ""
    ) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        lock.withLock {
            try? exec("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withStatement("""
                INSERT INTO distilled_sessions (
                    session_global_id, distilled_updated_at_ms, target_date, run_id, distilled_at_ms
                ) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(session_global_id) DO UPDATE SET
                    distilled_updated_at_ms = MAX(distilled_sessions.distilled_updated_at_ms, excluded.distilled_updated_at_ms),
                    target_date = excluded.target_date,
                    run_id = excluded.run_id,
                    distilled_at_ms = excluded.distilled_at_ms;
                """) { stmt in
                    for snap in snapshots where !snap.globalID.isEmpty {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, 1, snap.globalID)
                        sqlite3_bind_int64(stmt, 2, snap.updatedAtMs)
                        bindText(stmt, 3, targetDate)
                        bindText(stmt, 4, runID)
                        sqlite3_bind_int64(stmt, 5, nowMs)
                        try stepDone(stmt)
                    }
                }
                setMetaLocked(Self.distilledMigrationMetaKey, value: "1")
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
            }
        }
    }

    private func loadNoteReferenceIndexLocked() -> NoteSessionReferenceIndex {
        var dataVersion: Int64 = 0
        try? withStatement("PRAGMA data_version;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                dataVersion = sqlite3_column_int64(stmt, 0)
            }
        }
        if let cached = cachedNoteRefIndex,
           cachedNoteRefDataVersion == dataVersion,
           cachedNoteRefLocalGen == localNotesMutationGen {
            return cached
        }
        var noteRows: [(path: String, title: String, sources: [String], body: String)] = []
        try? withStatement("SELECT path, title, sources_json, body FROM notes;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                noteRows.append((
                    path: colString(stmt, 0),
                    title: colString(stmt, 1),
                    sources: decodeJSONStringArray(colString(stmt, 2)),
                    body: colString(stmt, 3)
                ))
            }
        }
        let index = NoteSessionReferenceIndex(rows: noteRows)
        cachedNoteRefIndex = index
        cachedNoteRefDataVersion = dataVersion
        cachedNoteRefLocalGen = localNotesMutationGen
        return index
    }

    private func isSessionDistilled(
        globalID: String,
        updatedAtMs: Int64,
        distilledMap: [String: Int64],
        isMigrated: Bool,
        legacyWatermark: Int64,
        noteRefIndex: NoteSessionReferenceIndex
    ) -> Bool {
        if let dMs = distilledMap[globalID], dMs >= updatedAtMs {
            return true
        }
        if noteRefIndex.isReferenced(globalID) {
            return true
        }
        if !isMigrated && distilledMap.isEmpty && legacyWatermark > 0 && updatedAtMs <= legacyWatermark {
            return true
        }
        return false
    }

    func sessionMemoryLinks(
        for sessions: [CanonicalSession],
        lastDailyCursorMs: Int64? = nil
    ) -> [String: AISessionMemoryLink] {
        guard !sessions.isEmpty else { return [:] }
        let watermark = lastDailyCursorMs ?? lastDailyCursorMsInternal()
        let snapshot = lock.withLock { () -> (
            pendingInboxBySession: [String: [String]],
            isMigrated: Bool,
            distilledMap: [String: Int64],
            noteRefIndex: NoteSessionReferenceIndex
        ) in
            var pendingInboxBySession: [String: [String]] = [:]
            try? withStatement("SELECT id, session_global_id FROM inbox_items WHERE status = 'pending' AND session_global_id != '';") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = colString(stmt, 0)
                    let sid = colString(stmt, 1)
                    pendingInboxBySession[sid, default: []].append(id)
                }
            }
            return (
                pendingInboxBySession: pendingInboxBySession,
                isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                distilledMap: distilledSessionWatermarksLocked(),
                noteRefIndex: loadNoteReferenceIndexLocked()
            )
        }

        var result: [String: AISessionMemoryLink] = [:]
        result.reserveCapacity(sessions.count)

        for session in sessions {
            let gid = session.globalID
            let pendingIDs = snapshot.pendingInboxBySession[gid] ?? []
            let matchedNotes = snapshot.noteRefIndex.referencedNotes(for: gid)
            let notePaths = matchedNotes.map(\.path)
            let noteTitles = matchedNotes.map(\.title)

            let trackedDistilled: Bool = {
                if let dMs = snapshot.distilledMap[gid], dMs >= session.updatedAtMs { return true }
                return false
            }()
            let legacyDistilled = (!snapshot.isMigrated && snapshot.distilledMap.isEmpty && watermark > 0 && session.updatedAtMs <= watermark)

            let status: AISessionDistillStatus
            if !pendingIDs.isEmpty {
                status = .proposed
            } else if !notePaths.isEmpty || trackedDistilled || legacyDistilled {
                status = .distilled
            } else {
                status = .pending
            }

            result[gid] = AISessionMemoryLink(
                status: status,
                inboxItemIDs: pendingIDs,
                linkedNotePaths: notePaths,
                linkedNoteTitles: noteTitles
            )
        }
        return result
    }

    private func lastDailyCursorMsInternal() -> Int64 {
        lock.withLock {
            Int64(getMetaLocked("last_daily_cursor_ms") ?? "0") ?? 0
        }
    }

    // MARK: - Staging Inbox CRUD

    private func findSimilarNoteLocked(title: String) -> (path: String, title: String)? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }

        // 1. Direct normalized title substring match in non-raw/non-template notes first
        let lowerQuery = trimmed.lowercased()
        var bestDirect: (path: String, title: String)? = nil
        try? withStatement("""
        SELECT path, title FROM notes
        WHERE layer NOT IN ('raw', 'templates')
          AND (LOWER(title) = LOWER(?) OR LOWER(title) LIKE LOWER(?) ESCAPE '\\' OR LOWER(?) LIKE ('%' || LOWER(title) || '%'))
        ORDER BY CASE WHEN LOWER(title) = LOWER(?) THEN 0 ELSE 1 END, LENGTH(title) ASC
        LIMIT 1;
        """) { stmt in
            let escaped = AISessionStore.escapeLikePattern(trimmed)
            bindText(stmt, 1, trimmed)
            bindText(stmt, 2, "%\(escaped)%")
            bindText(stmt, 3, lowerQuery)
            bindText(stmt, 4, trimmed)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let candidateTitle = colString(stmt, 1)
                if candidateTitle.count >= 2 {
                    bestDirect = (colString(stmt, 0), candidateTitle)
                }
            }
        }
        if let bestDirect { return bestDirect }

        // 2. FTS5 title-column similarity search (supports CJK bigrams + ASCII words)
        if !AISessionStore.containsSingleCharCJKToken(trimmed) {
            let ftsTokens = AISessionStore.tokenizeForFTS(trimmed)
                .split(whereSeparator: \.isWhitespace)
                .map { String($0).replacingOccurrences(of: "\"", with: "") }
                .filter { $0.count >= 2 }
            let uniqueTokens = Array(NSOrderedSet(array: ftsTokens).compactMap { $0 as? String }.prefix(6))
            if uniqueTokens.count >= 2 {
                // Match notes sharing title tokens using OR for recall, ranked by BM25 on title.
                let orExpr = uniqueTokens.map { "title : \"\($0)\"" }.joined(separator: " OR ")
                var candidate: (path: String, title: String)? = nil
                try? withStatement("""
                SELECT n.path, n.title FROM notes n
                JOIN notes_fts f ON f.path = n.path
                WHERE n.layer NOT IN ('raw', 'templates')
                  AND notes_fts MATCH ?
                ORDER BY bm25(notes_fts, 10.0, 5.0, 2.0, 0.5) ASC
                LIMIT 1;
                """) { stmt in
                    bindText(stmt, 1, orExpr)
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        let p = colString(stmt, 0)
                        let t = colString(stmt, 1)
                        let candidateTokens = Set(
                            AISessionStore.tokenizeForFTS(t)
                                .split(whereSeparator: \.isWhitespace)
                                .map { String($0).lowercased() }
                        )
                        let queryTokens = Set(uniqueTokens.map { $0.lowercased() })
                        let overlap = candidateTokens.intersection(queryTokens).count
                        if overlap >= min(2, queryTokens.count) {
                            candidate = (p, t)
                        }
                    }
                }
                return candidate
            }
        }
        return nil
    }

    @discardableResult
    func propose(
        kind: String,
        title: String,
        content: String,
        why: String = "",
        project: String = "",
        sessionGlobalID: String = "",
        tags: [String] = [],
        targetPath: String = ""
    ) throws -> AIMemoryInboxItem {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var item = AIMemoryInboxItem(
            id: UUID().uuidString.lowercased(),
            kind: kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            content: content.trimmingCharacters(in: .whitespacesAndNewlines),
            why: why.trimmingCharacters(in: .whitespacesAndNewlines),
            project: project.trimmingCharacters(in: .whitespacesAndNewlines),
            sessionGlobalID: sessionGlobalID.trimmingCharacters(in: .whitespacesAndNewlines),
            tags: tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            status: AIMemoryInboxStatus.pending.rawValue,
            createdAtMs: now,
            updatedAtMs: now,
            targetPath: AIMemoryVaultEngine.normalizeRelativePath(targetPath.trimmingCharacters(in: .whitespacesAndNewlines))
        )
        try lock.withLock {
            try withStatement("""
            INSERT INTO inbox_items (
                id, kind, title, content, why, project, session_global_id,
                tags_json, status, target_path, created_at_ms, updated_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """) { stmt in
                bindText(stmt, 1, item.id)
                bindText(stmt, 2, item.kind)
                bindText(stmt, 3, item.title)
                bindText(stmt, 4, item.content)
                bindText(stmt, 5, item.why)
                bindText(stmt, 6, item.project)
                bindText(stmt, 7, item.sessionGlobalID)
                bindText(stmt, 8, encodeJSONStringArray(item.tags))
                bindText(stmt, 9, item.status)
                bindText(stmt, 10, item.targetPath)
                sqlite3_bind_int64(stmt, 11, item.createdAtMs)
                sqlite3_bind_int64(stmt, 12, item.updatedAtMs)
                try stepDone(stmt)
            }
            if let sim = findSimilarNoteLocked(title: item.title) {
                item.similarNotePath = sim.path
                item.similarNoteTitle = sim.title
            }
        }
        return item
    }

    func listInbox(status: String? = "pending", limit: Int = 100) -> [AIMemoryInboxItem] {
        let safeLimit = max(1, min(limit, 500))
        return lock.withLock {
            var sql = """
            SELECT id, kind, title, content, why, project, session_global_id,
                   tags_json, status, target_path, created_at_ms, updated_at_ms
            FROM inbox_items
            """
            let filterStatus = (status?.lowercased() == "all") ? nil : status?.lowercased()
            if filterStatus != nil {
                sql += " WHERE status = ?"
            }
            sql += " ORDER BY created_at_ms DESC LIMIT \(safeLimit);"
            var items: [AIMemoryInboxItem] = []
            try? withStatement(sql) { stmt in
                if let filterStatus { bindText(stmt, 1, filterStatus) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let title = colString(stmt, 2)
                    let sim = findSimilarNoteLocked(title: title)
                    items.append(AIMemoryInboxItem(
                        id: colString(stmt, 0),
                        kind: colString(stmt, 1),
                        title: title,
                        content: colString(stmt, 3),
                        why: colString(stmt, 4),
                        project: colString(stmt, 5),
                        sessionGlobalID: colString(stmt, 6),
                        tags: decodeJSONStringArray(colString(stmt, 7)),
                        status: colString(stmt, 8),
                        createdAtMs: sqlite3_column_int64(stmt, 10),
                        updatedAtMs: sqlite3_column_int64(stmt, 11),
                        targetPath: colString(stmt, 9),
                        similarNotePath: sim?.path ?? "",
                        similarNoteTitle: sim?.title ?? ""
                    ))
                }
            }
            return items
        }
    }

    @discardableResult
    func updateInboxItem(
        id: String,
        kind: String? = nil,
        title: String? = nil,
        content: String? = nil,
        why: String? = nil,
        project: String? = nil,
        targetPath: String? = nil
    ) -> AIMemoryInboxItem? {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return lock.withLock {
            var existing: AIMemoryInboxItem?
            try? withStatement("""
            SELECT id, kind, title, content, why, project, session_global_id,
                   tags_json, status, target_path, created_at_ms, updated_at_ms
            FROM inbox_items WHERE id = ? LIMIT 1;
            """) { stmt in
                bindText(stmt, 1, id)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    existing = AIMemoryInboxItem(
                        id: colString(stmt, 0),
                        kind: colString(stmt, 1),
                        title: colString(stmt, 2),
                        content: colString(stmt, 3),
                        why: colString(stmt, 4),
                        project: colString(stmt, 5),
                        sessionGlobalID: colString(stmt, 6),
                        tags: decodeJSONStringArray(colString(stmt, 7)),
                        status: colString(stmt, 8),
                        createdAtMs: sqlite3_column_int64(stmt, 10),
                        updatedAtMs: sqlite3_column_int64(stmt, 11),
                        targetPath: colString(stmt, 9)
                    )
                }
            }
            guard var item = existing else { return nil }

            if let kind {
                let cleaned = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !cleaned.isEmpty { item.kind = cleaned }
            }
            if let title {
                item.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let content {
                item.content = content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let why {
                item.why = why.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let project {
                item.project = project.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let targetPath {
                item.targetPath = AIMemoryVaultEngine.normalizeRelativePath(targetPath.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            item.updatedAtMs = now

            var updated = false
            try? withStatement("""
            UPDATE inbox_items
            SET kind = ?, title = ?, content = ?, why = ?, project = ?, target_path = ?, updated_at_ms = ?
            WHERE id = ?;
            """) { stmt in
                bindText(stmt, 1, item.kind)
                bindText(stmt, 2, item.title)
                bindText(stmt, 3, item.content)
                bindText(stmt, 4, item.why)
                bindText(stmt, 5, item.project)
                bindText(stmt, 6, item.targetPath)
                sqlite3_bind_int64(stmt, 7, item.updatedAtMs)
                bindText(stmt, 8, item.id)
                try stepDone(stmt)
                updated = sqlite3_changes(db) > 0
            }
            guard updated else { return nil }
            if let sim = findSimilarNoteLocked(title: item.title) {
                item.similarNotePath = sim.path
                item.similarNoteTitle = sim.title
            }
            return item
        }
    }

    func pendingInboxCount() -> Int {
        lock.withLock {
            var count = 0
            try? withStatement("SELECT COUNT(*) FROM inbox_items WHERE status = 'pending';") { stmt in
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count = Int(sqlite3_column_int(stmt, 0))
                }
            }
            return count
        }
    }

    @discardableResult
    func updateInboxStatus(id: String, status: AIMemoryInboxStatus) -> Bool {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return lock.withLock {
            var changed = false
            try? withStatement("UPDATE inbox_items SET status = ?, updated_at_ms = ? WHERE id = ?;") { stmt in
                bindText(stmt, 1, status.rawValue)
                sqlite3_bind_int64(stmt, 2, now)
                bindText(stmt, 3, id)
                try stepDone(stmt)
                changed = sqlite3_changes(db) > 0
            }
            return changed
        }
    }

    @discardableResult
    func markPendingInboxApplied() -> Int {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return lock.withLock {
            var count = 0
            try? withStatement("UPDATE inbox_items SET status = 'applied', updated_at_ms = ? WHERE status = 'pending';") { stmt in
                sqlite3_bind_int64(stmt, 1, now)
                try stepDone(stmt)
                count = Int(sqlite3_changes(db))
            }
            return count
        }
    }

    @discardableResult
    func markInboxApplied(ids: [String]) -> Int {
        let uniqueIDs = Array(Set(ids.filter { !$0.isEmpty }))
        guard !uniqueIDs.isEmpty else { return 0 }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return lock.withLock {
            var total = 0
            let chunkSize = 400
            var offset = 0
            while offset < uniqueIDs.count {
                let end = min(offset + chunkSize, uniqueIDs.count)
                let chunk = Array(uniqueIDs[offset..<end])
                offset = end
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try? withStatement("UPDATE inbox_items SET status = 'applied', updated_at_ms = ? WHERE status = 'pending' AND id IN (\(placeholders));") { stmt in
                    sqlite3_bind_int64(stmt, 1, now)
                    for (idx, id) in chunk.enumerated() {
                        bindText(stmt, Int32(idx + 2), id)
                    }
                    try stepDone(stmt)
                    total += Int(sqlite3_changes(db))
                }
            }
            return total
        }
    }

    @discardableResult
    func deleteInboxItem(id: String) -> Bool {
        lock.withLock {
            var changed = false
            try? withStatement("DELETE FROM inbox_items WHERE id = ?;") { stmt in
                bindText(stmt, 1, id)
                try stepDone(stmt)
                changed = sqlite3_changes(db) > 0
            }
            return changed
        }
    }

    // MARK: - Date Helpers & Distillation Calendar

    static func localDateKey(fromMs ms: Int64, calendar: Calendar = .current) -> String {
        guard ms >= 0 else { return "1970-01-01" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    static func localDateKey(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    static func localDayBoundsMs(forDateKey key: String, calendar: Calendar = .current) -> (startMs: Int64, endMs: Int64)? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              month >= 1, month <= 12,
              day >= 1, day <= 31 else {
            return nil
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let start = calendar.date(from: comps),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            return nil
        }
        return (Int64((start.timeIntervalSince1970 * 1000).rounded()), Int64((end.timeIntervalSince1970 * 1000).rounded()))
    }

    static func localMonthBoundsMs(year: Int, month: Int, calendar: Calendar = .current) -> (startMs: Int64, endMs: Int64, dayCount: Int)? {
        guard month >= 1, month <= 12 else { return nil }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let start = calendar.date(from: comps),
              let end = calendar.date(byAdding: .month, value: 1, to: start),
              let range = calendar.range(of: .day, in: .month, for: start) else {
            return nil
        }
        return (Int64((start.timeIntervalSince1970 * 1000).rounded()), Int64((end.timeIntervalSince1970 * 1000).rounded()), range.count)
    }

    private func preferredDailyFilename(dateKey: String, config: AIMemoryConfig) -> String {
        let devID = config.deviceID.isEmpty ? (Host.current().localizedName ?? ProcessInfo.processInfo.hostName) : config.deviceID
        return (config.deviceRole == .primary)
            ? "\(dateKey).md"
            : "\(dateKey)-\(sanitizeFilenameSegment(devID)).md"
    }

    private func existingDailyNotePaths(vaultURL: URL?, config: AIMemoryConfig) -> [String: String] {
        guard let vaultURL else { return [:] }
        let dailyDir = vaultURL.appendingPathComponent("20-Memory/daily", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dailyDir, includingPropertiesForKeys: nil) else {
            return [:]
        }
        var result: [String: String] = [:]
        var isExactMatch: Set<String> = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard file.pathExtension.lowercased() == "md" else { continue }
            let name = file.lastPathComponent
            let stem = file.deletingPathExtension().lastPathComponent
            guard stem.count >= 10 else { continue }
            let dateKey = String(stem.prefix(10))
            let chars = Array(dateKey)
            guard chars.count == 10, chars[4] == "-", chars[7] == "-",
                  chars[0].isNumber, chars[1].isNumber, chars[2].isNumber, chars[3].isNumber,
                  chars[5].isNumber, chars[6].isNumber, chars[8].isNumber, chars[9].isNumber else {
                continue
            }
            let preferred = preferredDailyFilename(dateKey: dateKey, config: config)
            let relPath = "20-Memory/daily/\(name)"
            if name == preferred {
                result[dateKey] = relPath
                isExactMatch.insert(dateKey)
            } else if !isExactMatch.contains(dateKey), result[dateKey] == nil {
                result[dateKey] = relPath
            }
        }
        return result
    }

    private func summarizeCalendarDay(
        dateKey: String,
        entries: [AISessionCalendarEntry],
        dailyNotePath: String?,
        vaultAvailable: Bool,
        todayKey: String,
        lastCursor: Int64,
        distilledMap: [String: Int64],
        isMigrated: Bool,
        noteRefIndex: NoteSessionReferenceIndex
    ) -> AIMemoryCalendarDaySummary {
        let hasDailyNote = dailyNotePath != nil
        var distilledCount = 0
        var undistilledCount = 0
        var lateSyncedCount = 0
        var deviceBreakdown: [String: Int] = [:]
        var toolBreakdown: [String: Int] = [:]

        for entry in entries {
            let deviceLabel = entry.nodeName.isEmpty ? entry.nodeID : entry.nodeName
            if !deviceLabel.isEmpty {
                deviceBreakdown[deviceLabel, default: 0] += 1
            }
            if !entry.tool.isEmpty {
                toolBreakdown[entry.tool.lowercased(), default: 0] += 1
            }
            let distilled = isSessionDistilled(
                globalID: entry.globalID,
                updatedAtMs: entry.updatedAtMs,
                distilledMap: distilledMap,
                isMigrated: isMigrated,
                legacyWatermark: lastCursor,
                noteRefIndex: noteRefIndex
            )
            if distilled {
                distilledCount += 1
            } else {
                undistilledCount += 1
                if hasDailyNote || (lastCursor > 0 && entry.updatedAtMs <= lastCursor) {
                    lateSyncedCount += 1
                }
            }
        }

        let state: AIMemoryDayDistillState
        if entries.isEmpty {
            state = hasDailyNote ? .distilled : .empty
        } else if undistilledCount == 0 {
            state = (vaultAvailable && !hasDailyNote) ? .missingDaily : .distilled
        } else if distilledCount > 0 || hasDailyNote {
            state = .partial
        } else {
            state = .pending
        }

        return AIMemoryCalendarDaySummary(
            dateKey: dateKey,
            totalSessions: entries.count,
            distilledSessions: distilledCount,
            undistilledSessions: undistilledCount,
            lateSyncedSessions: lateSyncedCount,
            hasDailyNote: hasDailyNote,
            dailyNotePath: dailyNotePath,
            deviceBreakdown: deviceBreakdown,
            toolBreakdown: toolBreakdown,
            state: state,
            isToday: dateKey == todayKey,
            isFuture: dateKey > todayKey
        )
    }

    func buildCalendarMonth(
        year: Int,
        month: Int,
        vaultURL: URL?,
        config: AIMemoryConfig,
        sessionStore: AISessionStore?,
        calendar: Calendar = .current
    ) -> AIMemoryCalendarMonthSummary {
        ensureDistilledSessionsMigrated(sessionStore: sessionStore, calendar: calendar)
        guard let bounds = Self.localMonthBoundsMs(year: year, month: month, calendar: calendar) else {
            return AIMemoryCalendarMonthSummary(
                year: year,
                month: month,
                days: [],
                pendingDayKeys: [],
                missingDailyDayKeys: [],
                totalSessionsInMonth: 0,
                totalUndistilledInMonth: 0,
                distilledDayCount: 0
            )
        }
        let entries = sessionStore?.calendarEntries(fromMs: bounds.startMs, toMs: bounds.endMs).filter(\.isMeaningful) ?? []
        var grouped: [String: [AISessionCalendarEntry]] = [:]
        for entry in entries {
            let key = Self.localDateKey(fromMs: entry.updatedAtMs, calendar: calendar)
            grouped[key, default: []].append(entry)
        }

        let dailyPaths = existingDailyNotePaths(vaultURL: vaultURL, config: config)
        let todayKey = Self.localDateKey(from: Date(), calendar: calendar)
        let lastCursor = lastDailyCursorMs()

        let snapshot = lock.withLock {
            (
                isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                distilledMap: distilledSessionWatermarksLocked(),
                noteRefIndex: loadNoteReferenceIndexLocked()
            )
        }

        var days: [AIMemoryCalendarDaySummary] = []
        days.reserveCapacity(bounds.dayCount)
        var pendingDayKeys: [String] = []
        var missingDailyDayKeys: [String] = []
        var totalSessions = 0
        var totalUndistilled = 0
        var distilledDayCount = 0

        for day in 1...bounds.dayCount {
            let dateKey = String(format: "%04d-%02d-%02d", year, month, day)
            let summary = summarizeCalendarDay(
                dateKey: dateKey,
                entries: grouped[dateKey] ?? [],
                dailyNotePath: dailyPaths[dateKey],
                vaultAvailable: vaultURL != nil,
                todayKey: todayKey,
                lastCursor: lastCursor,
                distilledMap: snapshot.distilledMap,
                isMigrated: snapshot.isMigrated,
                noteRefIndex: snapshot.noteRefIndex
            )
            totalSessions += summary.totalSessions
            totalUndistilled += summary.undistilledSessions
            if summary.state == .distilled {
                distilledDayCount += 1
            }
            if !summary.isFuture && summary.undistilledSessions > 0 {
                pendingDayKeys.append(dateKey)
            }
            if !summary.isFuture && summary.state == .missingDaily {
                missingDailyDayKeys.append(dateKey)
            }
            days.append(summary)
        }

        return AIMemoryCalendarMonthSummary(
            year: year,
            month: month,
            days: days,
            pendingDayKeys: pendingDayKeys,
            missingDailyDayKeys: missingDailyDayKeys,
            totalSessionsInMonth: totalSessions,
            totalUndistilledInMonth: totalUndistilled,
            distilledDayCount: distilledDayCount
        )
    }

    func recentBacklogDays(
        days: Int = 30,
        vaultURL: URL?,
        config: AIMemoryConfig,
        sessionStore: AISessionStore?,
        calendar: Calendar = .current
    ) -> [AIMemoryCalendarDaySummary] {
        guard let sessionStore, days > 0 else { return [] }
        ensureDistilledSessionsMigrated(sessionStore: sessionStore, calendar: calendar)
        let today = calendar.startOfDay(for: Date())
        guard let start = calendar.date(byAdding: .day, value: -days, to: today) else { return [] }
        let startMs = Int64((start.timeIntervalSince1970 * 1000).rounded())
        let endMs = Int64((today.timeIntervalSince1970 * 1000).rounded())
        let entries = sessionStore.calendarEntries(fromMs: startMs, toMs: endMs).filter(\.isMeaningful)
        guard !entries.isEmpty else { return [] }

        var grouped: [String: [AISessionCalendarEntry]] = [:]
        for entry in entries {
            let key = Self.localDateKey(fromMs: entry.updatedAtMs, calendar: calendar)
            grouped[key, default: []].append(entry)
        }

        let dailyPaths = existingDailyNotePaths(vaultURL: vaultURL, config: config)
        let todayKey = Self.localDateKey(from: today, calendar: calendar)
        let lastCursor = lastDailyCursorMs()
        let snapshot = lock.withLock {
            (
                isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                distilledMap: distilledSessionWatermarksLocked(),
                noteRefIndex: loadNoteReferenceIndexLocked()
            )
        }

        var result: [AIMemoryCalendarDaySummary] = []
        for dateKey in grouped.keys.sorted() where dateKey < todayKey {
            let summary = summarizeCalendarDay(
                dateKey: dateKey,
                entries: grouped[dateKey] ?? [],
                dailyNotePath: dailyPaths[dateKey],
                vaultAvailable: vaultURL != nil,
                todayKey: todayKey,
                lastCursor: lastCursor,
                distilledMap: snapshot.distilledMap,
                isMigrated: snapshot.isMigrated,
                noteRefIndex: snapshot.noteRefIndex
            )
            if summary.undistilledSessions > 0 {
                result.append(summary)
            }
        }
        return result
    }

    func calendarEntriesForDate(
        _ dateKey: String,
        sessionStore: AISessionStore?,
        calendar: Calendar = .current
    ) -> [AIMemoryCalendarDaySessionItem] {
        guard let sessionStore, let bounds = Self.localDayBoundsMs(forDateKey: dateKey, calendar: calendar) else {
            return []
        }
        ensureDistilledSessionsMigrated(sessionStore: sessionStore, calendar: calendar)
        let entries = sessionStore.calendarEntries(fromMs: bounds.startMs, toMs: bounds.endMs).filter(\.isMeaningful)
        let lastCursor = lastDailyCursorMs()
        let snapshot = lock.withLock {
            (
                isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                distilledMap: distilledSessionWatermarksLocked(),
                noteRefIndex: loadNoteReferenceIndexLocked()
            )
        }
        return entries
            .sorted { $0.updatedAtMs > $1.updatedAtMs }
            .map { entry in
                let distilled = isSessionDistilled(
                    globalID: entry.globalID,
                    updatedAtMs: entry.updatedAtMs,
                    distilledMap: snapshot.distilledMap,
                    isMigrated: snapshot.isMigrated,
                    legacyWatermark: lastCursor,
                    noteRefIndex: snapshot.noteRefIndex
                )
                return AIMemoryCalendarDaySessionItem(entry: entry, distilled: distilled)
            }
    }

    // MARK: - Daily & Weekly Bundles

    func countUndistilledSessions(sessionStore: AISessionStore?, sinceCursorMs: Int64? = nil) -> Int {
        guard let sessionStore else { return 0 }
        if let sinceCursorMs {
            let result = sessionStore.changedSessions(sinceCursorMs: sinceCursorMs, limit: 500)
            return result.sessions.filter { isMeaningfulSession($0) }.count
        }
        ensureDistilledSessionsMigrated(sessionStore: sessionStore)
        let entries = sessionStore.allCalendarEntries().filter(\.isMeaningful)
        guard !entries.isEmpty else { return 0 }
        let lastCursor = lastDailyCursorMs()
        let snapshot = lock.withLock {
            (
                isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                distilledMap: distilledSessionWatermarksLocked(),
                noteRefIndex: loadNoteReferenceIndexLocked()
            )
        }
        return entries.filter { entry in
            !isSessionDistilled(
                globalID: entry.globalID,
                updatedAtMs: entry.updatedAtMs,
                distilledMap: snapshot.distilledMap,
                isMigrated: snapshot.isMigrated,
                legacyWatermark: lastCursor,
                noteRefIndex: snapshot.noteRefIndex
            )
        }.count
    }

    func buildDailyBundle(
        vaultURL: URL,
        config: AIMemoryConfig,
        sessionStore: AISessionStore?,
        sinceCursorMs: Int64? = nil,
        days: Int? = nil,
        targetDate: String? = nil,
        includeAlreadyDistilled: Bool = false,
        maxSessions: Int = 50
    ) -> AIMemoryDailyBundle {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let todayStr = Self.localDateKey(from: Date())
        let normalizedTarget = targetDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeTargetDate: String = (normalizedTarget?.isEmpty == false && Self.localDayBoundsMs(forDateKey: normalizedTarget!) != nil)
            ? normalizedTarget!
            : todayStr
        let isTargetedDate = (normalizedTarget?.isEmpty == false && Self.localDayBoundsMs(forDateKey: normalizedTarget!) != nil)

        let devID = config.deviceID.isEmpty ? (Host.current().localizedName ?? ProcessInfo.processInfo.hostName) : config.deviceID
        let dailyFile = "20-Memory/daily/\(preferredDailyFilename(dateKey: activeTargetDate, config: config))"
        let dailyNoteExists = FileManager.default.fileExists(atPath: vaultURL.appendingPathComponent(dailyFile).path)

        let resolvedSince: Int64
        if let sinceCursorMs {
            resolvedSince = sinceCursorMs
        } else if let days, days > 0 {
            resolvedSince = nowMs - Int64(days) * 86_400_000
        } else {
            let saved = lastDailyCursorMs()
            resolvedSince = saved > 0 ? saved : (nowMs - 86_400_000)
        }

        var nextCursorMs = resolvedSince
        var digestItems: [AISessionDigestItem] = []
        var totalUndistilledForScope = 0
        var includedSessionIDs: Set<String> = []
        let allPending = listInbox(status: "pending", limit: 200)
        var scopedPending: [AIMemoryInboxItem] = allPending

        if let sessionStore {
            if isTargetedDate, let bounds = Self.localDayBoundsMs(forDateKey: activeTargetDate) {
                ensureDistilledSessionsMigrated(sessionStore: sessionStore)
                let lastCursor = lastDailyCursorMs()
                let snapshot = lock.withLock {
                    (
                        isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                        distilledMap: distilledSessionWatermarksLocked(),
                        noteRefIndex: loadNoteReferenceIndexLocked()
                    )
                }
                let dayEntries = sessionStore.calendarEntries(fromMs: bounds.startMs, toMs: bounds.endMs)
                    .filter(\.isMeaningful)
                let candidateEntries: [AISessionCalendarEntry]
                if includeAlreadyDistilled {
                    candidateEntries = dayEntries
                } else {
                    candidateEntries = dayEntries.filter { entry in
                        !isSessionDistilled(
                            globalID: entry.globalID,
                            updatedAtMs: entry.updatedAtMs,
                            distilledMap: snapshot.distilledMap,
                            isMigrated: snapshot.isMigrated,
                            legacyWatermark: lastCursor,
                            noteRefIndex: snapshot.noteRefIndex
                        )
                    }
                }
                totalUndistilledForScope = candidateEntries.count
                let selectedIDs = Array(candidateEntries.prefix(max(1, maxSessions))).map(\.globalID)
                let hydrated = sessionStore.sessionsByGlobalIDs(selectedIDs, includeTurns: true)
                for s in hydrated {
                    guard isMeaningfulSession(s) else { continue }
                    if s.updatedAtMs > nextCursorMs { nextCursorMs = s.updatedAtMs }
                    includedSessionIDs.insert(s.globalID)
                    let firstUser = s.turns.first?.userText ?? ""
                    let snippet = AISessionSanitizer.previewText(firstUser.isEmpty ? s.title : firstUser, maxChars: 160)
                    digestItems.append(AISessionDigestItem(
                        globalID: s.globalID,
                        nodeID: s.nodeID,
                        nodeName: s.nodeName,
                        tool: s.tool,
                        viaOrchestrator: s.viaOrchestrator,
                        projectName: s.projectName,
                        projectPath: s.projectPath,
                        title: s.title,
                        turnCount: max(s.turnCount, s.turns.count),
                        updatedAtMs: s.updatedAtMs,
                        models: s.models,
                        snippet: snippet
                    ))
                }
                if activeTargetDate != todayStr {
                    let allDayIDs = Set(dayEntries.map(\.globalID))
                    scopedPending = allPending.filter { item in
                        (!item.sessionGlobalID.isEmpty && allDayIDs.contains(item.sessionGlobalID))
                            || Self.localDateKey(fromMs: item.createdAtMs) == activeTargetDate
                    }
                }
            } else if sinceCursorMs != nil || days != nil {
                let changed = sessionStore.changedSessions(sinceCursorMs: resolvedSince, limit: max(1, min(maxSessions * 2, 500)))
                let meaningful = changed.sessions.filter { isMeaningfulSession($0) }
                totalUndistilledForScope = meaningful.count
                for s in meaningful {
                    if s.updatedAtMs > nextCursorMs {
                        nextCursorMs = s.updatedAtMs
                    }
                    includedSessionIDs.insert(s.globalID)
                    let firstUser = s.turns.first?.userText ?? ""
                    let snippet = AISessionSanitizer.previewText(firstUser.isEmpty ? s.title : firstUser, maxChars: 160)
                    digestItems.append(AISessionDigestItem(
                        globalID: s.globalID,
                        nodeID: s.nodeID,
                        nodeName: s.nodeName,
                        tool: s.tool,
                        viaOrchestrator: s.viaOrchestrator,
                        projectName: s.projectName,
                        projectPath: s.projectPath,
                        title: s.title,
                        turnCount: max(s.turnCount, s.turns.count),
                        updatedAtMs: s.updatedAtMs,
                        models: s.models,
                        snippet: snippet
                    ))
                    if digestItems.count >= maxSessions { break }
                }
            } else {
                ensureDistilledSessionsMigrated(sessionStore: sessionStore)
                let lastCursor = lastDailyCursorMs()
                let snapshot = lock.withLock {
                    (
                        isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                        distilledMap: distilledSessionWatermarksLocked(),
                        noteRefIndex: loadNoteReferenceIndexLocked()
                    )
                }
                let undistilledEntries = sessionStore.allCalendarEntries()
                    .filter(\.isMeaningful)
                    .filter { entry in
                        !isSessionDistilled(
                            globalID: entry.globalID,
                            updatedAtMs: entry.updatedAtMs,
                            distilledMap: snapshot.distilledMap,
                            isMigrated: snapshot.isMigrated,
                            legacyWatermark: lastCursor,
                            noteRefIndex: snapshot.noteRefIndex
                        )
                    }
                totalUndistilledForScope = undistilledEntries.count
                let selectedIDs = Array(undistilledEntries.prefix(max(1, maxSessions))).map(\.globalID)
                let hydrated = sessionStore.sessionsByGlobalIDs(selectedIDs, includeTurns: true)
                for s in hydrated {
                    guard isMeaningfulSession(s) else { continue }
                    if s.updatedAtMs > nextCursorMs {
                        nextCursorMs = s.updatedAtMs
                    }
                    includedSessionIDs.insert(s.globalID)
                    let firstUser = s.turns.first?.userText ?? ""
                    let snippet = AISessionSanitizer.previewText(firstUser.isEmpty ? s.title : firstUser, maxChars: 160)
                    digestItems.append(AISessionDigestItem(
                        globalID: s.globalID,
                        nodeID: s.nodeID,
                        nodeName: s.nodeName,
                        tool: s.tool,
                        viaOrchestrator: s.viaOrchestrator,
                        projectName: s.projectName,
                        projectPath: s.projectPath,
                        title: s.title,
                        turnCount: max(s.turnCount, s.turns.count),
                        updatedAtMs: s.updatedAtMs,
                        models: s.models,
                        snippet: snippet
                    ))
                }
            }
        }
        digestItems.sort { $0.updatedAtMs > $1.updatedAtMs }

        let lint = runLint(vaultURL: vaultURL, hotMaxLines: config.hotMaxLines)

        var md: [String] = []
        md.append("# Daily Distillation Bundle (\(activeTargetDate))")
        md.append("")
        md.append("- Vault: `\(vaultURL.path)`")
        md.append("- Device role: `\(config.deviceRole.rawValue)` (target: `\(dailyFile)`)")
        md.append("- Target date: `\(activeTargetDate)` (existing daily note: `\(dailyNoteExists ? "yes" : "no")`)")
        md.append("- Session cursor: `\(resolvedSince)` -> `\(nextCursorMs)`")
        md.append("- hot.md lines: `\(lint.hotLineCount)/\(config.hotMaxLines)`")
        md.append("- Lint health: `\(lint.healthLevel)` (\(lint.issues.count) issue(s))")
        md.append("")
        if dailyNoteExists {
            md.append("## Incremental Merge Notice")
            md.append("")
            md.append("`\(dailyFile)` already exists. Append or merge these newly synced or updated sessions into the existing daily note without deleting or overwriting previous sections.")
            md.append("")
        } else if isTargetedDate && includeAlreadyDistilled {
            md.append("## Missing Daily Note Backfill")
            md.append("")
            md.append("`\(dailyFile)` is missing even though sessions on `\(activeTargetDate)` were previously marked distilled. Create `\(dailyFile)` from all meaningful sessions listed below.")
            md.append("")
        }
        if totalUndistilledForScope > digestItems.count {
            md.append("> Batch notice: This bundle includes \(digestItems.count) of \(totalUndistilledForScope) undistilled session(s) for this scope. Remaining sessions stay marked pending for subsequent runs.")
            md.append("")
        }
        md.append("## Sessions (\(digestItems.count))")
        if digestItems.isEmpty {
            md.append("- (no new meaningful sessions)")
        } else {
            for item in digestItems {
                md.append("- `\(item.globalID)` [\(item.tool) / \(item.projectName.isEmpty ? "general" : item.projectName)] (\(item.turnCount) turns): **\(item.title)** — \(item.snippet)")
            }
        }
        md.append("")
        md.append("## Pending Staging Inbox (\(scopedPending.count))")
        if scopedPending.isEmpty {
            md.append("- (empty)")
        } else {
            for item in scopedPending {
                let ref = item.sessionGlobalID.isEmpty ? "" : " (session: `\(item.sessionGlobalID)`)"
                let why = item.why.isEmpty ? "" : " | why: \(item.why)"
                md.append("- [\(item.kind)] **\(item.title)**\(ref): \(item.content)\(why)")
            }
        }
        md.append("")
        md.append("## Unprocessed 00-Raw/ (\(lint.unprocessedRaw.count))")
        if lint.unprocessedRaw.isEmpty {
            md.append("- (none)")
        } else {
            for raw in lint.unprocessedRaw { md.append("- `\(raw)`") }
        }
        md.append("")
        md.append("## Deterministic Lint Issues (\(lint.issues.count))")
        if lint.issues.isEmpty {
            md.append("- (clean)")
        } else {
            for issue in lint.issues.prefix(40) {
                md.append("- [\(issue.severity)] `\(issue.path)` — \(issue.message)")
            }
        }

        return AIMemoryDailyBundle(
            ok: true,
            vaultPath: vaultURL.path,
            deviceRole: config.deviceRole.rawValue,
            deviceID: devID,
            sinceCursorMs: resolvedSince,
            nextCursorMs: nextCursorMs,
            sessionCount: digestItems.count,
            sessions: digestItems,
            inboxItems: scopedPending,
            unprocessedRaw: lint.unprocessedRaw,
            lintSummary: lint,
            hotLineCount: lint.hotLineCount,
            hotMaxLines: config.hotMaxLines,
            suggestedDailyPath: dailyFile,
            markdownBrief: md.joined(separator: "\n"),
            targetDate: activeTargetDate,
            dailyNoteExists: dailyNoteExists,
            totalUndistilledForScope: totalUndistilledForScope
        )
    }

    // MARK: - ISO Week Helpers & Weekly Reviews

    static func isoWeekCalendar(timeZone: TimeZone = .current) -> Calendar {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = timeZone
        return cal
    }

    static func isoWeekKey(from date: Date, timeZone: TimeZone = .current) -> String {
        let cal = isoWeekCalendar(timeZone: timeZone)
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", comps.yearForWeekOfYear ?? 1970, comps.weekOfYear ?? 1)
    }

    static func isoWeekBounds(
        forWeekKey weekKey: String,
        timeZone: TimeZone = .current
    ) -> (normalizedKey: String, startDate: Date, endDate: Date, startKey: String, endKey: String, startMs: Int64, endMs: Int64)? {
        let upper = weekKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let parts = upper.components(separatedBy: "-W")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let week = Int(parts[1]),
              year >= 1970, year <= 2200,
              week >= 1, week <= 53 else {
            return nil
        }
        let cal = isoWeekCalendar(timeZone: timeZone)
        var comps = DateComponents()
        comps.yearForWeekOfYear = year
        comps.weekOfYear = week
        comps.weekday = 2 // Monday in ISO 8601
        guard let startDate = cal.date(from: comps) else { return nil }
        let normalizedKey = String(format: "%04d-W%02d", year, week)
        guard isoWeekKey(from: startDate, timeZone: timeZone) == normalizedKey,
              let endDate = cal.date(byAdding: .day, value: 7, to: startDate),
              let sunday = cal.date(byAdding: .day, value: 6, to: startDate) else {
            return nil
        }
        let startKey = localDateKey(from: startDate, calendar: cal)
        let endKey = localDateKey(from: sunday, calendar: cal)
        let startMs = Int64((startDate.timeIntervalSince1970 * 1000).rounded())
        let endMs = Int64((endDate.timeIntervalSince1970 * 1000).rounded())
        return (normalizedKey, startDate, endDate, startKey, endKey, startMs, endMs)
    }

    private func existingWeeklyNotePaths(vaultURL: URL?) -> [String: String] {
        guard let vaultURL else { return [:] }
        let weeklyDir = vaultURL.appendingPathComponent("20-Memory/weekly", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: weeklyDir, includingPropertiesForKeys: nil) else {
            return [:]
        }
        var result: [String: String] = [:]
        var isExact: Set<String> = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard file.pathExtension.lowercased() == "md" else { continue }
            let name = file.lastPathComponent
            let stem = file.deletingPathExtension().lastPathComponent
            let upper = stem.uppercased()
            let parts = upper.components(separatedBy: "-W")
            guard parts.count >= 2,
                  let year = Int(parts[0]), parts[0].count == 4 else { continue }
            let weekDigits = parts[1].prefix(while: \.isNumber)
            guard !weekDigits.isEmpty, let week = Int(weekDigits), week >= 1, week <= 53 else { continue }
            let normKey = String(format: "%04d-W%02d", year, week)
            let relPath = "20-Memory/weekly/\(name)"
            if stem.uppercased() == normKey {
                result[normKey] = relPath
                isExact.insert(normKey)
            } else if !isExact.contains(normKey), result[normKey] == nil {
                result[normKey] = relPath
            }
        }
        return result
    }

    func buildWeeklySummaries(
        weeks: Int = 12,
        vaultURL: URL?,
        config: AIMemoryConfig,
        sessionStore: AISessionStore?,
        timeZone: TimeZone = .current
    ) -> [AIMemoryWeeklySummary] {
        let safeWeeks = max(1, min(weeks, 52))
        let cal = Self.isoWeekCalendar(timeZone: timeZone)
        let currentKey = Self.isoWeekKey(from: Date(), timeZone: timeZone)
        guard let currentBounds = Self.isoWeekBounds(forWeekKey: currentKey, timeZone: timeZone) else {
            return []
        }

        ensureDistilledSessionsMigrated(sessionStore: sessionStore, calendar: cal)
        let dailyPaths = existingDailyNotePaths(vaultURL: vaultURL, config: config)
        let weeklyPaths = existingWeeklyNotePaths(vaultURL: vaultURL)

        var weekSpecs: [(key: String, startKey: String, endKey: String, startMs: Int64, endMs: Int64)] = []
        weekSpecs.reserveCapacity(safeWeeks)
        for offset in 0..<safeWeeks {
            guard let monday = cal.date(byAdding: .weekOfYear, value: -offset, to: currentBounds.startDate) else { continue }
            let key = Self.isoWeekKey(from: monday, timeZone: timeZone)
            guard let b = Self.isoWeekBounds(forWeekKey: key, timeZone: timeZone) else { continue }
            weekSpecs.append((b.normalizedKey, b.startKey, b.endKey, b.startMs, b.endMs))
        }
        guard let oldestStartMs = weekSpecs.last?.startMs else { return [] }

        let entries = sessionStore?.calendarEntries(fromMs: oldestStartMs, toMs: currentBounds.endMs).filter(\.isMeaningful) ?? []
        var entriesByWeek: [String: [AISessionCalendarEntry]] = [:]
        for entry in entries {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.updatedAtMs) / 1000.0)
            let wKey = Self.isoWeekKey(from: date, timeZone: timeZone)
            entriesByWeek[wKey, default: []].append(entry)
        }

        let lastCursor = lastDailyCursorMs()
        let snapshot = lock.withLock {
            (
                isMigrated: getMetaLocked(Self.distilledMigrationMetaKey) == "1",
                distilledMap: distilledSessionWatermarksLocked(),
                noteRefIndex: loadNoteReferenceIndexLocked()
            )
        }

        return weekSpecs.map { spec in
            let matchingDailyPaths = dailyPaths.keys
                .filter { $0 >= spec.startKey && $0 <= spec.endKey }
                .sorted()
                .compactMap { dailyPaths[$0] }
            let wEntries = entriesByWeek[spec.key] ?? []
            let undistilledCount = wEntries.filter { entry in
                !isSessionDistilled(
                    globalID: entry.globalID,
                    updatedAtMs: entry.updatedAtMs,
                    distilledMap: snapshot.distilledMap,
                    isMigrated: snapshot.isMigrated,
                    legacyWatermark: lastCursor,
                    noteRefIndex: snapshot.noteRefIndex
                )
            }.count
            let weeklyPath = weeklyPaths[spec.key]
            let hasWeeklyNote = weeklyPath != nil
            let state: AIMemoryWeekDistillState
            if hasWeeklyNote {
                state = .completed
            } else if !matchingDailyPaths.isEmpty {
                state = .ready
            } else if !wEntries.isEmpty {
                state = .sessionsOnly
            } else {
                state = .empty
            }
            return AIMemoryWeeklySummary(
                weekKey: spec.key,
                startDateKey: spec.startKey,
                endDateKey: spec.endKey,
                dailyNoteCount: matchingDailyPaths.count,
                dailyNotePaths: matchingDailyPaths,
                totalSessions: wEntries.count,
                undistilledSessions: undistilledCount,
                hasWeeklyNote: hasWeeklyNote,
                weeklyNotePath: weeklyPath,
                state: state,
                isCurrentWeek: spec.key == currentKey
            )
        }
    }

    func buildWeeklyBundle(
        vaultURL: URL,
        config: AIMemoryConfig,
        days: Int = 7,
        targetWeek: String? = nil,
        sessionStore: AISessionStore? = nil,
        timeZone: TimeZone = .current
    ) -> AIMemoryWeeklyBundle {
        let safeDays = max(1, min(days, 31))
        let cal = Self.isoWeekCalendar(timeZone: timeZone)
        let currentWeekKey = Self.isoWeekKey(from: Date(), timeZone: timeZone)
        let trimmedWeek = targetWeek?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedWeekBounds = (trimmedWeek?.isEmpty == false)
            ? Self.isoWeekBounds(forWeekKey: trimmedWeek!, timeZone: timeZone)
            : nil

        let startKey: String
        let endKey: String
        let rangeStartMs: Int64
        let rangeEndMs: Int64
        let activeWeekKey: String

        if let b = resolvedWeekBounds {
            activeWeekKey = b.normalizedKey
            startKey = b.startKey
            endKey = b.endKey
            rangeStartMs = b.startMs
            rangeEndMs = b.endMs
        } else {
            let today = cal.startOfDay(for: Date())
            let cutoff = cal.date(byAdding: .day, value: -safeDays, to: today) ?? today
            let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? Date()
            activeWeekKey = currentWeekKey
            startKey = Self.localDateKey(from: cutoff, calendar: cal)
            endKey = Self.localDateKey(from: today, calendar: cal)
            rangeStartMs = Int64((cutoff.timeIntervalSince1970 * 1000).rounded())
            rangeEndMs = Int64((tomorrow.timeIntervalSince1970 * 1000).rounded())
        }

        let dailyDir = vaultURL.appendingPathComponent("20-Memory/daily", isDirectory: true)
        var dailyNotes: [AIMemoryContextSection] = []
        var coveredDateKeys: Set<String> = []
        if let files = try? FileManager.default.contentsOfDirectory(at: dailyDir, includingPropertiesForKeys: nil) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard file.pathExtension.lowercased() == "md" else { continue }
                let stem = file.deletingPathExtension().lastPathComponent
                let datePrefix = String(stem.prefix(10))
                let matchesRange = resolvedWeekBounds != nil
                    ? (datePrefix >= startKey && datePrefix <= endKey)
                    : (datePrefix >= startKey)
                if matchesRange, let raw = try? String(contentsOf: file, encoding: .utf8) {
                    coveredDateKeys.insert(datePrefix)
                    let body = AIMemoryVaultEngine.parseFrontmatter(raw).body
                    let clipped = body.count > 4000 ? String(body.prefix(4000)) + "\n... [truncated]" : body
                    dailyNotes.append(AIMemoryContextSection(
                        path: "20-Memory/daily/\(file.lastPathComponent)",
                        title: stem,
                        content: clipped,
                        truncated: body.count > 4000
                    ))
                }
            }
        }

        let weeklyPaths = existingWeeklyNotePaths(vaultURL: vaultURL)
        let suggestedWeeklyPath = weeklyPaths[activeWeekKey] ?? "20-Memory/weekly/\(activeWeekKey).md"
        let weeklyNoteExists = FileManager.default.fileExists(atPath: vaultURL.appendingPathComponent(suggestedWeeklyPath).path)

        var fallbackSessions: [AISessionDigestItem] = []
        let shouldIncludeFallbackSessions = (resolvedWeekBounds != nil) || dailyNotes.isEmpty
        if shouldIncludeFallbackSessions, let sessionStore {
            let entries = sessionStore.calendarEntries(fromMs: rangeStartMs, toMs: rangeEndMs)
                .filter(\.isMeaningful)
                .filter { entry in
                    let dKey = Self.localDateKey(fromMs: entry.updatedAtMs, calendar: cal)
                    return !coveredDateKeys.contains(dKey)
                }
            let selectedIDs = Array(entries.prefix(40)).map(\.globalID)
            let hydrated = sessionStore.sessionsByGlobalIDs(selectedIDs, includeTurns: true)
            for s in hydrated where isMeaningfulSession(s) {
                let firstUser = s.turns.first?.userText ?? ""
                let snippet = AISessionSanitizer.previewText(firstUser.isEmpty ? s.title : firstUser, maxChars: 160)
                fallbackSessions.append(AISessionDigestItem(
                    globalID: s.globalID,
                    nodeID: s.nodeID,
                    nodeName: s.nodeName,
                    tool: s.tool,
                    viaOrchestrator: s.viaOrchestrator,
                    projectName: s.projectName,
                    projectPath: s.projectPath,
                    title: s.title,
                    turnCount: max(s.turnCount, s.turns.count),
                    updatedAtMs: s.updatedAtMs,
                    models: s.models,
                    snippet: snippet
                ))
            }
            fallbackSessions.sort { $0.updatedAtMs > $1.updatedAtMs }
        }

        var seedIdeas: [String] = []
        if let ideasText = try? String(contentsOf: vaultURL.appendingPathComponent("20-Memory/ideas.md"), encoding: .utf8) {
            for line in ideasText.components(separatedBy: "\n") {
                if line.contains("#idea/seed") {
                    seedIdeas.append(line.trimmingCharacters(in: .whitespaces))
                }
            }
        }

        var recentLogLines: [String] = []
        if let logText = try? String(contentsOf: vaultURL.appendingPathComponent("log.md"), encoding: .utf8) {
            let lines = logText.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            recentLogLines = Array(lines.suffix(40))
        }

        let pending = listInbox(status: "pending", limit: 200)
        let lint = runLint(vaultURL: vaultURL, hotMaxLines: config.hotMaxLines)

        var md: [String] = []
        if resolvedWeekBounds != nil {
            md.append("# Weekly Synthesis Bundle (\(activeWeekKey): \(startKey) ~ \(endKey))")
        } else {
            md.append("# Weekly Synthesis Bundle (last \(safeDays) days)")
        }
        md.append("")
        md.append("- Target weekly note: `\(suggestedWeeklyPath)` (exists: `\(weeklyNoteExists ? "yes" : "no")`)")
        md.append("- Date range: `\(startKey)` ~ `\(endKey)`")
        md.append("- Daily notes: `\(dailyNotes.count)`")
        if !fallbackSessions.isEmpty {
            md.append("- Sessions without Daily notes (fallback): `\(fallbackSessions.count)`")
        }
        md.append("- Seed ideas (`#idea/seed`): `\(seedIdeas.count)`")
        md.append("- Pending inbox: `\(pending.count)`")
        md.append("- Lint health: `\(lint.healthLevel)` (\(lint.issues.count) issue(s))")
        md.append("")
        if weeklyNoteExists {
            md.append("## Incremental Update Notice")
            md.append("")
            md.append("`\(suggestedWeeklyPath)` already exists. Merge and refine insights without deleting existing validated conclusions.")
            md.append("")
        }
        md.append("## Daily Notes")
        if dailyNotes.isEmpty {
            md.append("- (no daily notes found for this period)")
        } else {
            for n in dailyNotes {
                md.append("### \(n.title) (`\(n.path)`)")
                md.append(n.content)
                md.append("")
            }
        }
        if !fallbackSessions.isEmpty {
            md.append("")
            md.append("## Sessions Without Daily Notes (\(fallbackSessions.count))")
            for item in fallbackSessions {
                md.append("- `\(item.globalID)` [\(item.tool) / \(item.projectName.isEmpty ? "general" : item.projectName)] (\(item.turnCount) turns): **\(item.title)** — \(item.snippet)")
            }
            md.append("")
        }
        if !seedIdeas.isEmpty {
            md.append("## Seed Ideas")
            for idea in seedIdeas { md.append(idea) }
            md.append("")
        }
        if !recentLogLines.isEmpty {
            md.append("## Recent Log Entries")
            for line in recentLogLines { md.append(line) }
        }

        return AIMemoryWeeklyBundle(
            ok: true,
            vaultPath: vaultURL.path,
            days: safeDays,
            dailyNotes: dailyNotes,
            seedIdeas: seedIdeas,
            recentLogLines: recentLogLines,
            inboxItems: pending,
            lintReport: lint,
            markdownBrief: md.joined(separator: "\n"),
            targetWeek: activeWeekKey,
            startDate: startKey,
            endDate: endKey,
            suggestedWeeklyPath: suggestedWeeklyPath,
            weeklyNoteExists: weeklyNoteExists,
            fallbackSessions: fallbackSessions
        )
    }

    private func isMeaningfulSession(_ s: CanonicalSession) -> Bool {
        let turnCount = max(s.turnCount, s.turns.count)
        guard turnCount >= 1 else { return false }
        let totalChars = s.turns.reduce(0) { $0 + $1.userText.count + $1.assistantText.count }
        if !s.turns.isEmpty && totalChars < 40 {
            return false
        }
        return true
    }

    private func sanitizeFilenameSegment(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: - SQLite Helpers

    func fetchLinkCountsLocked() -> (incoming: [String: Int], outgoing: [String: Int]) {
        var incoming: [String: Int] = [:]
        var outgoing: [String: Int] = [:]
        try? withStatement("SELECT source_path, COUNT(*) FROM note_links GROUP BY source_path;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                outgoing[colString(stmt, 0)] = Int(sqlite3_column_int(stmt, 1))
            }
        }
        try? withStatement("SELECT resolved_path, COUNT(*) FROM note_links WHERE exists_flag = 1 AND resolved_path IS NOT NULL GROUP BY resolved_path;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                incoming[colString(stmt, 0)] = Int(sqlite3_column_int(stmt, 1))
            }
        }
        return (incoming, outgoing)
    }

    func decodeNoteRow(
        _ stmt: OpaquePointer,
        query: String,
        includeBody: Bool,
        linkCounts: (incoming: [String: Int], outgoing: [String: Int]),
        columnOffset: Int32 = 0
    ) -> AIMemoryNoteRecord {
        let o = columnOffset
        let path = colString(stmt, o + 0)
        let title = colString(stmt, o + 1)
        let body = colString(stmt, o + 14)
        let snippet = makeSnippet(body: body, query: query, fallbackTitle: title)
        return AIMemoryNoteRecord(
            path: path,
            title: title,
            layer: colString(stmt, o + 2),
            noteType: colString(stmt, o + 3),
            tags: decodeJSONStringArray(colString(stmt, o + 4)),
            aliases: decodeJSONStringArray(colString(stmt, o + 5)),
            confidence: colString(stmt, o + 6),
            reviewed: sqlite3_column_int(stmt, o + 7) != 0,
            created: colString(stmt, o + 8),
            updated: colString(stmt, o + 9),
            sources: decodeJSONStringArray(colString(stmt, o + 10)),
            lineCount: Int(sqlite3_column_int(stmt, o + 11)),
            mtimeMs: sqlite3_column_int64(stmt, o + 12),
            sizeBytes: sqlite3_column_int64(stmt, o + 13),
            snippet: snippet,
            incomingLinkCount: linkCounts.incoming[path] ?? 0,
            outgoingLinkCount: linkCounts.outgoing[path] ?? 0,
            body: includeBody ? body : nil
        )
    }

    func formatChunkSnippet(
        headingPath: String,
        startLine: Int,
        endLine: Int,
        excerpt: String
    ) -> String {
        let prefix: String
        if headingPath.isEmpty {
            prefix = "[L\(startLine)-L\(endLine)]"
        } else {
            prefix = "[\(headingPath) · L\(startLine)-L\(endLine)]"
        }
        return excerpt.isEmpty ? prefix : "\(prefix) \(excerpt)"
    }

    func makeSnippet(body: String, query: String, fallbackTitle: String) -> String {
        let compact = body.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty else { return fallbackTitle }
        if !query.isEmpty, let range = compact.range(of: query, options: .caseInsensitive) {
            let start = compact.index(range.lowerBound, offsetBy: -50, limitedBy: compact.startIndex) ?? compact.startIndex
            let end = compact.index(range.upperBound, offsetBy: 110, limitedBy: compact.endIndex) ?? compact.endIndex
            let prefix = start > compact.startIndex ? "..." : ""
            let suffix = end < compact.endIndex ? "..." : ""
            return prefix + String(compact[start..<end]).trimmingCharacters(in: .whitespaces) + suffix
        }
        return AISessionSanitizer.previewText(compact, maxChars: 160)
    }

    private func encodeJSONStringArray(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private func decodeJSONStringArray(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "sqlite3_exec failed (\(rc))"
            sqlite3_free(errMsg)
            throw NSError(domain: "AIMemoryStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    func withStatement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "prepare failed"
            throw NSError(domain: "AIMemoryStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed"
            throw NSError(domain: "AIMemoryStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, index, value, -1, transient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func colString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    func colOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return colString(stmt, index)
    }
}
