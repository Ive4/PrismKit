// SPDX-License-Identifier: MIT

import Foundation
import SQLite3
import XCTest
@testable import PrismKit

final class AIMemorySAG2Tests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismkit-sag2-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func openRawDB(_ url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let handle else {
            throw NSError(domain: "AIMemorySAG2Tests", code: Int(rc))
        }
        return handle
    }

    private func execRaw(_ db: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "sqlite error \(rc)"
            sqlite3_free(err)
            throw NSError(domain: "AIMemorySAG2Tests", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func scalarInt(_ db: OpaquePointer, _ sql: String) -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              let stmt,
              sqlite3_step(stmt) == SQLITE_ROW else {
            return -1
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    // MARK: - Tokenization

    func testTokenizeForMemoryFTSAndLegacyPreserved() {
        // Legacy tokenizeForFTS must remain untouched.
        XCTAssertEqual(AISessionStore.tokenizeForFTS("AIMemoryVaultEngine"), "AIMemoryVaultEngine")
        XCTAssertEqual(AISessionStore.tokenizeForFTS("shunsync_v2_key"), "shunsync_v2_key")

        // Code subword + acronym splitting + deduplication.
        XCTAssertEqual(
            AISessionStore.tokenizeForMemoryFTS("AIMemoryVaultEngine"),
            "AIMemoryVaultEngine ai memory vault engine"
        )
        XCTAssertEqual(
            AISessionStore.tokenizeForMemoryFTS("shunsync_v2_key"),
            "shunsync_v2_key shunsync v2 key"
        )
        XCTAssertEqual(
            AISessionStore.tokenizeForMemoryFTS("HTMLParser"),
            "HTMLParser html parser"
        )
        XCTAssertEqual(
            AISessionStore.tokenizeForMemoryFTS("prism-memory"),
            "prism memory"
        )
        // Drop single-letter non-digit fragments, keep digit-containing fragments.
        XCTAssertEqual(
            AISessionStore.tokenizeForMemoryFTS("foo_a_b_bar"),
            "foo_a_b_bar foo bar"
        )
        XCTAssertEqual(
            AISessionStore.tokenizeForMemoryFTS("foo_1_bar"),
            "foo_1_bar foo 1 bar"
        )
        // CJK overlapping bigrams + single char + mixed CJK/ASCII.
        XCTAssertEqual(AISessionStore.tokenizeForMemoryFTS("中"), "中")
        XCTAssertEqual(AISessionStore.tokenizeForMemoryFTS("中文检索"), "中文 文检 检索")
        XCTAssertEqual(AISessionStore.tokenizeForMemoryFTS("零证书E2EE协议"), "零证 证书 E2EE 协议")
    }

    // MARK: - Chunker

    func testChunkerFrontmatterFenceAndHeadingHierarchy() {
        let raw = [
            "---",                  // 1
            "type: concept",        // 2
            "tags:",                // 3
            "  - sag2",             // 4
            "reviewed: true",       // 5
            "---",                  // 6
            "",                     // 7
            "# 主标题 #",            // 8 (heading-only parent -> skipped)
            "",                     // 9
            "## 代码示例",           // 10
            "```python",            // 11
            "# python comment",     // 12 (must NOT split heading!)
            "x = 1",                // 13
            "```",                  // 14
            "",                     // 15
            "~~~md",                // 16
            "# not heading either", // 17
            "```",                  // 18 (different fence char -> must NOT close ~~~)
            "~~~",                  // 19
            "",                     // 20
            "### 子节",              // 21
            "正文内容"               // 22
        ].joined(separator: "\n")

        let chunks = AIMemoryChunker.chunkMarkdownNote(relPath: "10-Wiki/demo.md", rawOrBody: raw, frontmatterOffset: -1)
        XCTAssertEqual(chunks.count, 2)

        XCTAssertEqual(chunks[0].chunkID, "10-Wiki/demo.md#0")
        XCTAssertEqual(chunks[0].ordinal, 0)
        XCTAssertEqual(chunks[0].headingPath, "主标题 > 代码示例")
        XCTAssertEqual(chunks[0].startLine, 10)
        XCTAssertEqual(chunks[0].endLine, 19)
        XCTAssertEqual(chunks[0].charCount, chunks[0].content.unicodeScalars.count)
        XCTAssertTrue(chunks[0].content.contains("# python comment"))
        XCTAssertTrue(chunks[0].content.contains("# not heading either"))

        XCTAssertEqual(chunks[1].chunkID, "10-Wiki/demo.md#1")
        XCTAssertEqual(chunks[1].ordinal, 1)
        XCTAssertEqual(chunks[1].headingPath, "主标题 > 代码示例 > 子节")
        XCTAssertEqual(chunks[1].startLine, 21)
        XCTAssertEqual(chunks[1].endLine, 22)
        XCTAssertEqual(chunks[1].content, "### 子节\n正文内容")
        XCTAssertEqual(chunks[1].charCount, chunks[1].content.unicodeScalars.count)
    }

    func testChunkerOverlapSplittingAndOversizedLines() {
        // 15 lines of 100 ASCII chars each -> > 1000 scalars -> splits with 1-line overlap.
        let lines = (1...15).map { idx in
            let prefix = String(format: "L%02d-", idx)
            return prefix + String(repeating: "a", count: 96)
        }
        let body = "# Long Section\n" + lines.joined(separator: "\n")
        let chunks = AIMemoryChunker.chunkMarkdownNote(relPath: "long.md", rawOrBody: body, frontmatterOffset: 0)
        XCTAssertGreaterThanOrEqual(chunks.count, 2)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.charCount, AIMemoryChunker.maxChars)
            XCTAssertEqual(chunk.charCount, chunk.content.unicodeScalars.count)
            XCTAssertEqual(chunk.headingPath, "Long Section")
        }
        // First line of chunk 1 must equal last non-empty line of chunk 0 (1-line overlap).
        let prevLast = chunks[0].content.components(separatedBy: "\n").last!
        let nextFirst = chunks[1].content.components(separatedBy: "\n").first!
        XCTAssertEqual(nextFirst, prevLast)
        XCTAssertEqual(chunks[1].startLine, chunks[0].endLine)

        // Single line >= 800 scalars must NOT overlap with next chunk.
        let hugeLine1 = String(repeating: "x", count: 850)
        let hugeLine2 = String(repeating: "y", count: 300)
        let noOverlapBody = hugeLine1 + "\n" + hugeLine2
        let noOvChunks = AIMemoryChunker.chunkMarkdownNote(relPath: "huge.md", rawOrBody: noOverlapBody, frontmatterOffset: 0)
        XCTAssertEqual(noOvChunks.count, 2)
        XCTAssertEqual(noOvChunks[0].startLine, 1)
        XCTAssertEqual(noOvChunks[0].endLine, 1)
        XCTAssertEqual(noOvChunks[1].startLine, 2)
        XCTAssertEqual(noOvChunks[1].endLine, 2)

        // Oversized single fenced code block (> 1000) splits inside block without hanging.
        let codeLines = (1...25).map { String(format: "let v%02d = \"%@\"", $0, String(repeating: "z", count: 40)) }
        let bigFence = "```swift\n" + codeLines.joined(separator: "\n") + "\n```"
        let bigFenceChunks = AIMemoryChunker.chunkMarkdownNote(relPath: "fence.md", rawOrBody: bigFence, frontmatterOffset: 0)
        XCTAssertGreaterThanOrEqual(bigFenceChunks.count, 2)
        for c in bigFenceChunks {
            XCTAssertLessThanOrEqual(c.charCount, AIMemoryChunker.maxChars)
        }
    }

    func testChunkerEmptyBodyAndCRLF() {
        let empty = AIMemoryChunker.chunkMarkdownNote(relPath: "empty.md", rawOrBody: "", frontmatterOffset: 0)
        XCTAssertEqual(empty.count, 1)
        XCTAssertEqual(empty[0].ordinal, 0)
        XCTAssertEqual(empty[0].content, "")
        XCTAssertEqual(empty[0].startLine, 1)
        XCTAssertEqual(empty[0].endLine, 1)
        XCTAssertEqual(empty[0].charCount, 0)

        let fmOnly = "---\ntype: concept\n---\n"
        let fmChunks = AIMemoryChunker.chunkMarkdownNote(relPath: "fm.md", rawOrBody: fmOnly, frontmatterOffset: -1)
        XCTAssertEqual(fmChunks.count, 1)
        XCTAssertEqual(fmChunks[0].content, "")
        XCTAssertEqual(fmChunks[0].startLine, 3)
        XCTAssertEqual(fmChunks[0].endLine, 3)

        let crlf = "---\r\ntype: note\r\n---\r\n# CRLF Title\r\n第一行\r第二行\r\n"
        let crlfChunks = AIMemoryChunker.chunkMarkdownNote(relPath: "crlf.md", rawOrBody: crlf, frontmatterOffset: -1)
        XCTAssertEqual(crlfChunks.count, 1)
        XCTAssertEqual(crlfChunks[0].headingPath, "CRLF Title")
        XCTAssertEqual(crlfChunks[0].startLine, 4)
        XCTAssertEqual(crlfChunks[0].endLine, 6)
        XCTAssertFalse(crlfChunks[0].content.contains("\r"))

        // Sibling empty heading (next.level == current.level) must be preserved, not dropped.
        let siblingEmpty = "## Empty A\n\n## Section B\nBody"
        let siblingChunks = AIMemoryChunker.chunkMarkdownNote(relPath: "./10-Wiki\\sibling.md", rawOrBody: siblingEmpty, frontmatterOffset: 0)
        XCTAssertEqual(siblingChunks.count, 2)
        XCTAssertEqual(siblingChunks[0].path, "10-Wiki/sibling.md")
        XCTAssertEqual(siblingChunks[0].chunkID, "10-Wiki/sibling.md#0")
        XCTAssertEqual(siblingChunks[0].headingPath, "Empty A")
        XCTAssertEqual(siblingChunks[0].content, "## Empty A")
        XCTAssertEqual(siblingChunks[1].headingPath, "Section B")

        // Frontmatter closing delimiter `...` is supported.
        let dotFM = "---\ntype: note\n...\n# DotFM\nHello\n"
        let dotChunks = AIMemoryChunker.chunkMarkdownNote(relPath: "dot.md", rawOrBody: dotFM, frontmatterOffset: -1)
        XCTAssertEqual(dotChunks.count, 1)
        XCTAssertEqual(dotChunks[0].startLine, 4)
        XCTAssertEqual(dotChunks[0].endLine, 5)

        // Closing fence line at end of chunk must NOT overlap into the next chunk.
        let fenceBlock = "```swift\n" + String(repeating: "let a = 1\n", count: 80) + "```"
        let tailText = String(repeating: "trailing paragraph text ", count: 20)
        let afterFenceChunks = AIMemoryChunker.chunkMarkdownNote(
            relPath: "fence-ov.md",
            rawOrBody: "# Code\n" + fenceBlock + "\n" + tailText,
            frontmatterOffset: 0
        )
        XCTAssertEqual(afterFenceChunks.count, 2)
        XCTAssertFalse(afterFenceChunks[1].content.hasPrefix("```"))
    }

    // MARK: - Schema v2 Migration

    func testSchemaV2AutoMigrationFromLegacyDB() throws {
        let root = try makeTempDir("migrate")
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("memory.sqlite")

        // Create a legacy v1 database containing notes without note_chunks or index_schema_version.
        let raw = try openRawDB(dbURL)
        try execRaw(raw, """
        CREATE TABLE memory_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE notes (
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
        INSERT INTO notes(path, title, layer, tags_json, aliases_json, line_count, mtime_ms, size_bytes, body)
        VALUES ('10-Wiki/legacy.md', 'Legacy Engine', 'wiki', '["shunsync_v2_key"]', '["AIMemoryVaultEngine"]', 8, 1000, 120, '# Section One\nMigrated body with shunsync_v2_key');
        """)
        sqlite3_close(raw)

        let store = try AIMemoryStore(databaseURL: dbURL)
        XCTAssertEqual(store.getMeta("index_schema_version"), "2")

        // Verify note_chunks, note_chunks_fts, and note_chunks_vocab populated.
        let check = try openRawDB(dbURL)
        defer { sqlite3_close(check) }
        XCTAssertEqual(scalarInt(check, "SELECT COUNT(*) FROM note_chunks;"), 1)
        XCTAssertEqual(scalarInt(check, "SELECT start_line FROM note_chunks WHERE path = '10-Wiki/legacy.md';"), 7)
        XCTAssertEqual(scalarInt(check, "SELECT end_line FROM note_chunks WHERE path = '10-Wiki/legacy.md';"), 8)
        XCTAssertGreaterThan(scalarInt(check, "SELECT COUNT(*) FROM note_chunks_vocab;"), 0)

        // Code subword search works immediately after migration.
        let res = store.searchNotes(query: "vault")
        XCTAssertEqual(res.totalMatched, 1)
        XCTAssertEqual(res.items.first?.path, "10-Wiki/legacy.md")
        XCTAssertEqual(res.hops, 1)
        XCTAssertEqual(res.mode, "notes")
    }

    // MARK: - Weighted BM25, Snippet Prefix, MatchedChunks & JSON Contract

    func testWeightedBM25RankingAndMatchedChunks() throws {
        let root = try makeTempDir("bm25")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        let dbURL = root.appendingPathComponent("memory.sqlite")

        try write(vault.appendingPathComponent("10-Wiki/body-hit.md"), """
        ---
        type: concept
        ---
        # General Overview
        Some background notes mentioning QuantumBridge once inside body.
        """)

        try write(vault.appendingPathComponent("10-Wiki/heading-hit.md"), """
        ---
        type: concept
        ---
        # Architecture
        ## QuantumBridge Design
        Details about the design.
        """)

        try write(vault.appendingPathComponent("10-Wiki/title-hit.md"), """
        ---
        type: concept
        tags: [core]
        ---
        # QuantumBridge
        Primary spec for AIMemoryVaultEngine and shunsync_v2_key.

        ## First Mention
        QuantumBridge section one.

        ## Second Mention
        QuantumBridge section two.

        ## Third Mention
        QuantumBridge section three.

        ## Fourth Mention
        QuantumBridge section four.
        """)

        let store = try AIMemoryStore(databaseURL: dbURL)
        try store.reindexVault(vaultURL: vault, forceFull: true)

        let resp = store.searchNotes(query: "QuantumBridge")
        XCTAssertEqual(resp.totalMatched, 3)
        XCTAssertEqual(resp.items.count, 3)
        // Expected weighted BM25 ranking: title (10.0) > heading_path (6.0) > body (1.0).
        XCTAssertEqual(resp.items.map(\.path), [
            "10-Wiki/title-hit.md",
            "10-Wiki/heading-hit.md",
            "10-Wiki/body-hit.md"
        ])

        let top = resp.items[0]
        XCTAssertEqual(resp.hops, 1)
        XCTAssertEqual(resp.mode, "notes")
        XCTAssertTrue(top.snippet.hasPrefix("[QuantumBridge"))
        XCTAssertTrue(top.snippet.contains(" · L"))
        XCTAssertEqual(top.matchedChunks?.count, 3)
        if let topChunks = top.matchedChunks {
            XCTAssertGreaterThan(topChunks[0].score, 0)
            XCTAssertEqual(topChunks[0].hop, 1)
            XCTAssertNil(topChunks[0].viaTerms)
            XCTAssertFalse(topChunks[0].snippet.hasPrefix("[QuantumBridge"), "MatchedChunk.snippet must be plain excerpt without location prefix")
        }

        // Single-char CJK LIKE fallback backfills matchedChunks and snippet location prefix.
        try write(vault.appendingPathComponent("10-Wiki/cjk-single.md"), """
        ---
        type: concept
        ---
        # 图谱笔记
        ## 检索章节
        龙是单字中文测试词。
        """)
        try store.reindexVault(vaultURL: vault, forceFull: false)
        let cjkResp = store.searchNotes(query: "龙")
        XCTAssertEqual(cjkResp.totalMatched, 1)
        XCTAssertEqual(cjkResp.hops, 1)
        XCTAssertEqual(cjkResp.mode, "notes")
        let cjkNote = try XCTUnwrap(cjkResp.items.first)
        XCTAssertTrue(cjkNote.snippet.hasPrefix("[图谱笔记 > 检索章节 · L5-L6]"))
        XCTAssertEqual(cjkNote.matchedChunks?.count, 1)
        XCTAssertEqual(cjkNote.matchedChunks?.first?.score, 1.0)
        XCTAssertEqual(cjkNote.matchedChunks?.first?.hop, 1)
        XCTAssertFalse(cjkNote.matchedChunks?.first?.snippet.hasPrefix("[") ?? true)

        // Code subword matching works through note_chunks_fts.
        let subwordResp = store.searchNotes(query: "v2")
        XCTAssertEqual(subwordResp.totalMatched, 1)
        XCTAssertEqual(subwordResp.items.first?.path, "10-Wiki/title-hit.md")

        // Delete file and reindex cleans up note_chunks and note_chunks_fts.
        try FileManager.default.removeItem(at: vault.appendingPathComponent("10-Wiki/body-hit.md"))
        let stats = try store.reindexVault(vaultURL: vault, forceFull: false)
        XCTAssertEqual(stats.removed, 1)
        let afterDelete = store.searchNotes(query: "QuantumBridge")
        XCTAssertEqual(afterDelete.totalMatched, 2)

        // JSON contract roundtrip check.
        let encoded = try JSONEncoder().encode(AIMemorySearchResponse(
            ok: true,
            query: "QuantumBridge",
            totalMatched: 1,
            items: [top],
            hops: 2,
            mode: "hybrid",
            activatedTerms: ["shunsync_v2_key"],
            passages: top.matchedChunks
        ))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["hops"] as? Int, 2)
        XCTAssertEqual(json["mode"] as? String, "hybrid")
        XCTAssertEqual(json["activated_terms"] as? [String], ["shunsync_v2_key"])
        let passages = try XCTUnwrap(json["passages"] as? [[String: Any]])
        XCTAssertEqual(passages.count, 3)
        XCTAssertNotNil(passages[0]["chunk_id"])
        XCTAssertNotNil(passages[0]["heading_path"])
        XCTAssertNotNil(passages[0]["start_line"])
        XCTAssertNotNil(passages[0]["end_line"])
    }

    func testGoldenVectorsFromFixtureFile() throws {
        // Resolve repo root from this test file's path so it works regardless of cwd.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PrismKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appendingPathComponent("scripts/fixtures/memory-sag2-vectors.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            throw XCTSkip("Golden fixture file not present at \(fixtureURL.path)")
        }

        let data = try Data(contentsOf: fixtureURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // Verify all tokenization_cases.
        let tokCases = try XCTUnwrap(root["tokenization_cases"] as? [[String: Any]])
        XCTAssertFalse(tokCases.isEmpty)
        for tc in tokCases {
            let id = try XCTUnwrap(tc["id"] as? String)
            let input = try XCTUnwrap(tc["input"] as? String)
            let expected = try XCTUnwrap(tc["expected"] as? String)
            XCTAssertEqual(AISessionStore.tokenizeForMemoryFTS(input), expected, "tokenization_case \(id)")
        }

        // Verify all chunking_cases.
        let chunkCases = try XCTUnwrap(root["chunking_cases"] as? [[String: Any]])
        XCTAssertFalse(chunkCases.isEmpty)
        for cc in chunkCases {
            let id = try XCTUnwrap(cc["id"] as? String)
            let path = try XCTUnwrap(cc["path"] as? String)
            let fmOffset = (cc["frontmatter_offset"] as? Int) ?? -1
            let rawMarkdown = try XCTUnwrap(cc["raw_markdown"] as? String)
            let expectedChunks = try XCTUnwrap(cc["expected_chunks"] as? [[String: Any]])

            if let expectedFM = cc["expected_frontmatter_lines"] as? Int, fmOffset < 0 {
                let actualFM = AIMemoryChunker.frontmatterLineCount(in: AIMemoryChunker.normalizedLines(rawMarkdown))
                XCTAssertEqual(actualFM, expectedFM, "frontmatter_lines \(id)")
            }

            let actual = AIMemoryChunker.chunkMarkdownNote(relPath: path, rawOrBody: rawMarkdown, frontmatterOffset: fmOffset)
            XCTAssertEqual(actual.count, expectedChunks.count, "chunk count \(id)")
            for (idx, exp) in expectedChunks.enumerated() {
                guard idx < actual.count else { break }
                let got = actual[idx]
                XCTAssertEqual(got.chunkID, exp["chunk_id"] as? String, "\(id)#\(idx) chunk_id")
                XCTAssertEqual(got.ordinal, exp["ordinal"] as? Int, "\(id)#\(idx) ordinal")
                XCTAssertEqual(got.headingPath, exp["heading_path"] as? String, "\(id)#\(idx) heading_path")
                XCTAssertEqual(got.startLine, exp["start_line"] as? Int, "\(id)#\(idx) start_line")
                XCTAssertEqual(got.endLine, exp["end_line"] as? Int, "\(id)#\(idx) end_line")
                XCTAssertEqual(got.charCount, exp["char_count"] as? Int, "\(id)#\(idx) char_count")
                XCTAssertEqual(got.content, exp["content"] as? String, "\(id)#\(idx) content")
            }
        }
    }

    // MARK: - Phase 2: Dual-Track Multi-Hop Evaluation & Benchmark

    func testMultiHopGoldenEvaluation() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = repoRoot.appendingPathComponent("scripts/fixtures/memory-sag2-vectors.json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            throw XCTSkip("Golden fixture file not present at \(fixtureURL.path)")
        }

        let data = try Data(contentsOf: fixtureURL)
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let mh = try XCTUnwrap(rootObj["multihop_eval"] as? [String: Any])
        let notes = try XCTUnwrap(mh["notes"] as? [[String: Any]])
        let queries = try XCTUnwrap(mh["queries"] as? [[String: Any]])

        let tempDir = try makeTempDir("multihop-eval")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vault = tempDir.appendingPathComponent("vault", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("memory.sqlite")

        for note in notes {
            let relPath = try XCTUnwrap(note["path"] as? String)
            let rawMarkdown = try XCTUnwrap(note["raw_markdown"] as? String)
            try write(vault.appendingPathComponent(relPath), rawMarkdown)
        }

        let store = try AIMemoryStore(databaseURL: dbURL)
        let stats = try store.reindexVault(vaultURL: vault, forceFull: true)
        XCTAssertEqual(stats.total, notes.count)

        // Verify corpus chunk count matches golden vector stats.
        let checkDB = try openRawDB(dbURL)
        defer { sqlite3_close(checkDB) }
        if let corpusStats = mh["corpus_stats"] as? [String: Any],
           let expectedN = corpusStats["chunk_count_n"] as? Int {
            XCTAssertEqual(scalarInt(checkDB, "SELECT COUNT(*) FROM note_chunks;"), expectedN)
        }

        // Verify mode normalization.
        XCTAssertEqual(AIMemoryStore.normalizeSearchMode("note"), "notes")
        XCTAssertEqual(AIMemoryStore.normalizeSearchMode("notes"), "notes")
        XCTAssertEqual(AIMemoryStore.normalizeSearchMode("passage"), "passages")
        XCTAssertEqual(AIMemoryStore.normalizeSearchMode("passages"), "passages")
        XCTAssertEqual(AIMemoryStore.normalizeSearchMode("hybrid"), "hybrid")

        var totalExpected = 0
        var totalRecalled = 0

        for qCase in queries {
            let id = try XCTUnwrap(qCase["id"] as? String)
            let queryText = try XCTUnwrap(qCase["query"] as? String)
            let hops = try XCTUnwrap(qCase["hops"] as? Int)
            let bridgeType = (qCase["bridge_type"] as? String) ?? ""
            let bridgeTerms = (qCase["bridge_terms"] as? [String]) ?? []
            let expectedPaths = try XCTUnwrap(qCase["expected_paths"] as? [String])
            let requiredHop2Paths = (qCase["required_hop2_paths"] as? [String]) ?? []

            let resp = store.searchNotes(query: queryText, limit: 10, hops: hops, mode: hops >= 2 ? "passage" : "note")
            XCTAssertEqual(resp.hops, hops, "hops mismatch for \(id)")
            XCTAssertEqual(resp.mode, hops >= 2 ? "passages" : "notes", "mode mismatch for \(id)")

            let returnedPaths = Set(resp.items.map(\.path))
            for expPath in expectedPaths {
                totalExpected += 1
                if returnedPaths.contains(expPath) { totalRecalled += 1 }
            }

            if hops >= 2 {
                let passages = try XCTUnwrap(resp.passages, "passages expected for \(id)")
                XCTAssertFalse(passages.isEmpty, "passages should be non-empty for \(id)")
                // Passages must be uniquely keyed by chunk_id and sorted descending by score.
                XCTAssertEqual(Set(passages.map(\.chunkID)).count, passages.count, "duplicate chunk_id in passages for \(id)")
                for i in 1..<passages.count {
                    XCTAssertGreaterThanOrEqual(passages[i - 1].score, passages[i].score, "passages order \(id)")
                }
            } else {
                XCTAssertNil(resp.activatedTerms, "single-hop must not emit activated_terms for \(id)")
                XCTAssertNil(resp.passages, "notes mode must omit passages for \(id)")
            }

            if bridgeType == "wikilink_explicit" {
                XCTAssertFalse((resp.activatedTerms ?? []).contains("\u{6240}\u{6709}"), "generic CJK stopword must not be activated")
            }

            for reqPath in requiredHop2Paths {
                let item = resp.items.first(where: { $0.path == reqPath })
                XCTAssertNotNil(item, "missing required hop2 path \(reqPath) for query \(id) (activated=\(resp.activatedTerms ?? []))")
                if let topChunk = item?.matchedChunks?.first {
                    XCTAssertEqual(topChunk.hop, 2, "expected hop=2 for \(reqPath) in \(id)")
                    XCTAssertFalse((topChunk.viaTerms ?? []).isEmpty, "expected via_terms for \(reqPath) in \(id)")
                    if bridgeType == "vocab_implicit", let expectedTerm = bridgeTerms.first {
                        XCTAssertTrue(
                            (resp.activatedTerms ?? []).contains(expectedTerm),
                            "expected activated_terms to contain \(expectedTerm) for \(id), got \(resp.activatedTerms ?? [])"
                        )
                        XCTAssertTrue(
                            (topChunk.viaTerms ?? []).contains(expectedTerm),
                            "expected via_terms on \(reqPath) to contain \(expectedTerm) for \(id), got \(topChunk.viaTerms ?? [])"
                        )
                    } else if bridgeType == "wikilink_explicit" {
                        XCTAssertTrue(
                            (topChunk.viaTerms ?? []).contains("[[wikilink]]"),
                            "expected [[wikilink]] via_term on \(reqPath) for \(id), got \(topChunk.viaTerms ?? [])"
                        )
                    }
                }
            }
        }

        let recall = totalExpected > 0 ? Double(totalRecalled) / Double(totalExpected) : 0
        print(String(format: "[SAG2 Eval] Recall@10 = %d/%d (%.1f%%)", totalRecalled, totalExpected, recall * 100))
        XCTAssertGreaterThanOrEqual(recall, 0.80, "Recall@10 must be >= 80%")
    }

    func testMultiHopPerformance500Notes() throws {
        let tempDir = try makeTempDir("bench-500")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vault = tempDir.appendingPathComponent("vault", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("memory.sqlite")

        let noteCount = 500
        for i in 0..<noteCount {
            let group = i % 50
            let next = (i + 1) % noteCount
            let bridge = "bridge\(group)token"
            let extra = (i == 0) ? "RareAnchorKeyword" : ((i == 125) ? "RareTargetSignal" : "")
            let md = """
            ---
            type: concept
            tags: [bench, group\(group)]
            ---
            # Note \(i) \(extra)
            ## Context
            Discussion about \(bridge) and system architecture item\(i).
            See also [[note-\(next)]].
            ## Details
            Implementation details for AIMemoryVaultEngine component \(i) with shunsync_v2_key patterns.
            """
            try write(vault.appendingPathComponent("10-Wiki/note-\(i).md"), md)
        }

        let store = try AIMemoryStore(databaseURL: dbURL)
        let t0 = CFAbsoluteTimeGetCurrent()
        let stats = try store.reindexVault(vaultURL: vault, forceFull: true)
        let reindexMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        XCTAssertEqual(stats.total, noteCount)

        // Warmup
        _ = store.searchNotes(query: "RareAnchorKeyword", limit: 20, hops: 1, mode: "notes")

        let iterations = 5
        let t1 = CFAbsoluteTimeGetCurrent()
        var hop1Resp: AIMemorySearchResponse?
        for _ in 0..<iterations {
            hop1Resp = store.searchNotes(query: "RareAnchorKeyword", limit: 20, hops: 1, mode: "notes")
        }
        let hop1AvgMs = ((CFAbsoluteTimeGetCurrent() - t1) * 1000) / Double(iterations)
        XCTAssertEqual(hop1Resp?.totalMatched, 1)

        let t2 = CFAbsoluteTimeGetCurrent()
        var hop2Resp: AIMemorySearchResponse?
        for _ in 0..<iterations {
            hop2Resp = store.searchNotes(query: "RareAnchorKeyword", limit: 20, hops: 2, mode: "hybrid")
        }
        let hop2AvgMs = ((CFAbsoluteTimeGetCurrent() - t2) * 1000) / Double(iterations)
        XCTAssertGreaterThan(hop2Resp?.totalMatched ?? 0, 1)

        print(String(format: "[SAG2 Bench 500 notes] reindex=%.1fms  1-hop=%.2fms  2-hop=%.2fms", reindexMs, hop1AvgMs, hop2AvgMs))
    }

    // MARK: - Phase 3: Reranker & Config Tests

    private final class StubRerankURLProtocol: URLProtocol {
        static let handlerBox = Locked<((URLRequest) -> (status: Int, body: Data, delaySec: TimeInterval))?>(nil)
        static let lastRequestBox = Locked<URLRequest?>(nil)
        static let requestCountBox = Locked<Int>(0)

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lastRequestBox.set(request)
            Self.requestCountBox.set(Self.requestCountBox.get() + 1)
            let result: (status: Int, body: Data, delaySec: TimeInterval) = Self.handlerBox.get()?(request) ?? (status: 500, body: Data(), delaySec: 0)
            let work = { [weak self] in
                guard let self else { return }
                let resp = HTTPURLResponse(
                    url: self.request.url ?? URL(string: "http://127.0.0.1/v1/rerank")!,
                    statusCode: result.status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                self.client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: result.body)
                self.client?.urlProtocolDidFinishLoading(self)
            }
            if result.delaySec > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + result.delaySec, execute: work)
            } else {
                work()
            }
        }

        override func stopLoading() {}
    }

    private func makeStubReranker() -> AIMemoryReranker {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubRerankURLProtocol.self]
        return AIMemoryReranker(session: URLSession(configuration: cfg))
    }

    func testRerankConfigBackwardCompatibilityAndEnvPrecedence() throws {
        // Legacy JSON missing all Phase 3 keys must decode cleanly with defaults.
        let legacyData = Data(#"{"enabled":true,"vaultPath":"/tmp/vault"}"#.utf8)
        let decoded = try JSONDecoder().decode(AIMemoryConfig.self, from: legacyData)
        XCTAssertEqual(decoded.defaultSearchHops, 1)
        XCTAssertEqual(decoded.rerankProvider, "off")
        XCTAssertEqual(decoded.rerankEndpoint, "")
        XCTAssertEqual(decoded.rerankModel, "")
        XCTAssertEqual(decoded.rerankAPIKey, "")
        XCTAssertEqual(decoded.rerankTimeoutMs, 1500)

        // Snake_case roundtrip & clamping.
        var cfg = AIMemoryConfig()
        cfg.defaultSearchHops = 5
        cfg.rerankProvider = "RERANK_API"
        cfg.rerankEndpoint = " https://api.example.com/v1/rerank "
        cfg.rerankModel = "bge-reranker-v2-m3"
        cfg.rerankAPIKey = "cfg-key"
        cfg.rerankTimeoutMs = 9999
        let normalized = cfg.normalized()
        XCTAssertEqual(normalized.defaultSearchHops, 2)
        XCTAssertEqual(normalized.rerankProvider, "rerank_api")
        XCTAssertEqual(normalized.rerankTimeoutMs, 5000)

        let encoded = try JSONEncoder().encode(normalized)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["default_search_hops"] as? Int, 2)
        XCTAssertEqual(json["rerank_provider"] as? String, "rerank_api")
        XCTAssertEqual(json["rerank_endpoint"] as? String, "https://api.example.com/v1/rerank")
        XCTAssertEqual(json["rerank_model"] as? String, "bge-reranker-v2-m3")
        XCTAssertEqual(json["rerank_api_key"] as? String, "cfg-key")
        XCTAssertEqual(json["rerank_timeout_ms"] as? Int, 5000)

        // Low bound clamping & zero default.
        XCTAssertEqual(AIMemoryConfig.normalizedRerankTimeoutMs(0), 1500)
        XCTAssertEqual(AIMemoryConfig.normalizedRerankTimeoutMs(20), 100)

        // Env var takes precedence over config API key.
        XCTAssertEqual(normalized.effectiveRerankAPIKey(environment: ["PRISM_MEMORY_RERANK_API_KEY": "env-override"]), "env-override")
        XCTAssertEqual(normalized.effectiveRerankAPIKey(environment: [:]), "cfg-key")
    }

    func testRerankerAPIAndOpenAIDecisionAndFallbacks() throws {
        defer {
            StubRerankURLProtocol.handlerBox.set(nil)
            StubRerankURLProtocol.lastRequestBox.set(nil)
            StubRerankURLProtocol.requestCountBox.set(0)
        }
        let reranker = makeStubReranker()

        let tempDir = try makeTempDir("rerank")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vault = tempDir.appendingPathComponent("vault", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("memory.sqlite")

        try write(vault.appendingPathComponent("10-Wiki/a-title.md"), """
        ---
        type: concept
        ---
        # AlphaSignal
        Overview of AlphaSignal.
        """)
        try write(vault.appendingPathComponent("10-Wiki/b-body.md"), """
        ---
        type: concept
        ---
        # Deep Dive
        Detailed AlphaSignal production note.
        """)

        let store = try AIMemoryStore(databaseURL: dbURL)
        try store.reindexVault(vaultURL: vault, forceFull: true)

        let baseline = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "hybrid")
        XCTAssertEqual(baseline.items.map(\.path), ["10-Wiki/a-title.md", "10-Wiki/b-body.md"])

        // 1. rerank_api succeeds and flips order; env key takes precedence.
        var cfg = AIMemoryConfig()
        cfg.rerankProvider = "rerank_api"
        cfg.rerankEndpoint = "https://api.example.com"
        cfg.rerankModel = "bge-reranker-v2-m3"
        cfg.rerankAPIKey = "config-secret"
        cfg.rerankTimeoutMs = 1500
        let envSettings = AIMemoryRerankSettings.fromConfig(cfg, environment: ["PRISM_MEMORY_RERANK_API_KEY": "env-secret"])

        StubRerankURLProtocol.requestCountBox.set(0)
        StubRerankURLProtocol.handlerBox.set { _ in
            let body = Data(#"{"results":[{"index":0,"relevance_score":0.05},{"index":1,"relevance_score":0.99}]}"#.utf8)
            return (200, body, 0)
        }
        let rrResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "hybrid", rerank: "auto", rerankSettings: envSettings, reranker: reranker)
        XCTAssertEqual(rrResp.items.map(\.path), ["10-Wiki/b-body.md", "10-Wiki/a-title.md"])
        XCTAssertEqual(StubRerankURLProtocol.lastRequestBox.get()?.url?.path, "/v1/rerank")
        XCTAssertEqual(StubRerankURLProtocol.lastRequestBox.get()?.value(forHTTPHeaderField: "Authorization"), "Bearer env-secret")

        // 2. openai_decision succeeds and flips order (keyless loopback allowed).
        let openAISettings = AIMemoryRerankSettings(
            provider: "openai_decision",
            endpoint: "http://127.0.0.1:11434/v1/chat/completions",
            model: "qwen2.5:1.5b",
            apiKey: "",
            timeoutMs: 1500
        )
        StubRerankURLProtocol.handlerBox.set { _ in
            let body = Data(#"{"choices":[{"message":{"content":"{\"scores\":[0.02,0.98]}"}}]}"#.utf8)
            return (200, body, 0)
        }
        let oaResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "hybrid", rerank: "auto", rerankSettings: openAISettings, reranker: reranker)
        XCTAssertEqual(oaResp.items.map(\.path), ["10-Wiki/b-body.md", "10-Wiki/a-title.md"])
        XCTAssertNil(StubRerankURLProtocol.lastRequestBox.get()?.value(forHTTPHeaderField: "Authorization"))

        // 3. Non-loopback without API key degrades silently without issuing network request.
        StubRerankURLProtocol.requestCountBox.set(0)
        let missingKeySettings = AIMemoryRerankSettings(
            provider: "rerank_api",
            endpoint: "https://api.example.com/v1/rerank",
            model: "m",
            apiKey: "",
            timeoutMs: 1500
        )
        let noKeyResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "notes", rerank: "auto", rerankSettings: missingKeySettings, reranker: reranker)
        XCTAssertEqual(noKeyResp.items.map(\.path), ["10-Wiki/a-title.md", "10-Wiki/b-body.md"])
        XCTAssertEqual(StubRerankURLProtocol.requestCountBox.get(), 0)

        // 4. Non-2xx degrades silently back to Phase 2 order.
        StubRerankURLProtocol.handlerBox.set { _ in (503, Data("unavailable".utf8), 0) }
        let errResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "notes", rerank: "auto", rerankSettings: openAISettings, reranker: reranker)
        XCTAssertEqual(errResp.items.map(\.path), ["10-Wiki/a-title.md", "10-Wiki/b-body.md"])

        // 5. Timeout degrades silently back to Phase 2 order.
        var slowSettings = openAISettings
        slowSettings.timeoutMs = 100
        StubRerankURLProtocol.handlerBox.set { _ in
            let body = Data(#"{"choices":[{"message":{"content":"{\"scores\":[0.01,0.99]}"}}]}"#.utf8)
            return (200, body, 0.5)
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let timeoutResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "notes", rerank: "auto", rerankSettings: slowSettings, reranker: reranker)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        XCTAssertEqual(timeoutResp.items.map(\.path), ["10-Wiki/a-title.md", "10-Wiki/b-body.md"])
        XCTAssertLessThan(elapsedMs, 450, "timeout must abort well before delayed 500ms response")

        // 6. rerank="off" bypasses network completely.
        StubRerankURLProtocol.requestCountBox.set(0)
        let offResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "notes", rerank: "off", rerankSettings: envSettings, reranker: reranker)
        XCTAssertEqual(offResp.items.map(\.path), ["10-Wiki/a-title.md", "10-Wiki/b-body.md"])
        XCTAssertEqual(StubRerankURLProtocol.requestCountBox.get(), 0)

        // 7. Trailing slash stripped from full endpoint URLs.
        XCTAssertEqual(
            AIMemoryReranker.resolveEndpointURL(base: "https://api.jina.ai/v1/rerank/", provider: "rerank_api")?.path,
            "/v1/rerank"
        )
        XCTAssertEqual(
            AIMemoryReranker.resolveEndpointURL(base: "https://api.openai.com/v1/chat/completions/", provider: "openai_decision")?.path,
            "/v1/chat/completions"
        )

        // 8. Scores already inside [0, 1] are NOT artificially min-max stretched.
        StubRerankURLProtocol.handlerBox.set { _ in
            let body = Data(#"{"results":[{"index":0,"relevance_score":0.50},{"index":1,"relevance_score":0.51}]}"#.utf8)
            return (200, body, 0)
        }
        let closeResp = store.searchNotes(query: "AlphaSignal", hops: 1, mode: "hybrid", rerank: "auto", rerankSettings: envSettings, reranker: reranker)
        // With 0.65 * raw + 0.35 * p2Norm, a-title keeps #1 because its Phase 2 advantage outweighs 0.01 delta.
        XCTAssertEqual(closeResp.items.map(\.path), ["10-Wiki/a-title.md", "10-Wiki/b-body.md"])

        // 9. limit > 24 preserves tail passages with scaled, monotonically non-increasing scores.
        let tailDir = try makeTempDir("rerank-tail")
        defer { try? FileManager.default.removeItem(at: tailDir) }
        let tailVault = tailDir.appendingPathComponent("vault", isDirectory: true)
        let tailDB = tailDir.appendingPathComponent("memory.sqlite")
        for i in 0..<28 {
            let heading = i < 2 ? "# TailSignal" : "# Note \(i)"
            try write(tailVault.appendingPathComponent("10-Wiki/n-\(String(format: "%02d", i)).md"), """
            ---
            type: concept
            ---
            \(heading)
            Body mentions TailSignal entry \(i).
            """)
        }
        let tailStore = try AIMemoryStore(databaseURL: tailDB)
        try tailStore.reindexVault(vaultURL: tailVault, forceFull: true)
        let tailRerankSettings = AIMemoryRerankSettings(
            provider: "rerank_api",
            endpoint: "http://127.0.0.1:11434/v1/rerank/",
            model: "bge-reranker-v2-m3",
            apiKey: "",
            timeoutMs: 1500
        )
        StubRerankURLProtocol.handlerBox.set { _ in
            let items = (0..<24).map { "{\"index\":\($0),\"relevance_score\":\(String(format: "%.3f", 0.90 - Double($0) * 0.02))}" }
            return (200, Data("{\"results\":[\(items.joined(separator: ","))]}".utf8), 0)
        }
        let tailResp = tailStore.searchNotes(query: "TailSignal", limit: 28, hops: 1, mode: "passages", rerank: "auto", rerankSettings: tailRerankSettings, reranker: reranker)
        XCTAssertEqual(StubRerankURLProtocol.lastRequestBox.get()?.url?.path, "/v1/rerank")
        let tailPassages = try XCTUnwrap(tailResp.passages)
        XCTAssertEqual(tailPassages.count, 28)
        for i in 1..<tailPassages.count {
            XCTAssertGreaterThanOrEqual(
                tailPassages[i - 1].score + 1e-12,
                tailPassages[i].score,
                "passages score must be monotonically non-increasing across head/tail boundary at index \(i)"
            )
        }
    }

    func testDefaultSearchHopsAndExplicitOverride() throws {
        let tempDir = try makeTempDir("default-hops")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vault = tempDir.appendingPathComponent("vault", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("memory.sqlite")

        try write(vault.appendingPathComponent("10-Wiki/a.md"), """
        ---
        type: concept
        ---
        # Alpha
        Alpha entry mentions bridgekey99.
        """)
        try write(vault.appendingPathComponent("10-Wiki/b.md"), """
        ---
        type: concept
        ---
        # Beta
        Beta entry also mentions bridgekey99.
        """)
        try write(vault.appendingPathComponent("10-Wiki/c.md"), """
        ---
        type: concept
        ---
        # Gamma
        Unrelated document.
        """)

        let store = try AIMemoryStore(databaseURL: dbURL)
        try store.reindexVault(vaultURL: vault, forceFull: true)

        var cfg = AIMemoryConfig()
        cfg.defaultSearchHops = 2
        store.setSearchConfig(cfg)

        // Omitting hops uses config.defaultSearchHops (2) -> bridges to b.md via bridgekey99.
        let defaultResp = store.searchNotes(query: "Alpha")
        XCTAssertEqual(defaultResp.hops, 2)
        XCTAssertTrue(defaultResp.items.contains(where: { $0.path == "10-Wiki/b.md" }))
        XCTAssertTrue((defaultResp.activatedTerms ?? []).contains("bridgekey99"))

        // Explicit hops=1 overrides defaultSearchHops=2.
        let overrideResp = store.searchNotes(query: "Alpha", hops: 1)
        XCTAssertEqual(overrideResp.hops, 1)
        XCTAssertFalse(overrideResp.items.contains(where: { $0.path == "10-Wiki/b.md" }))
        XCTAssertNil(overrideResp.activatedTerms)
    }
}
