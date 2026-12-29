// SPDX-License-Identifier: MIT

import XCTest
@testable import PrismKit

final class AIMemoryTests: XCTestCase {
    private func makeTempDir(_ label: String = "aimemory") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismkit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ url: URL, _ content: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func git(_ dir: URL, _ args: String...) {
        let res = AIMemoryVaultEngine.runGit(vaultURL: dir, args: args)
        XCTAssertEqual(res.exitCode, 0, "git \(args.joined(separator: " ")) failed: \(res.stderr)\(res.stdout)")
    }

    func testFrontmatterAndWikilinkParsing() {
        let md = """
        ---
        type: concept
        tags:
          - ai
          - memory
        aliases: [LLM Wiki, 记忆架构]
        confidence: high
        reviewed: true
        created: 2026-12-01
        updated: 2026-12-29
        sources:
          - 00-Raw/papers/llm-wiki.md
        ---

        # LLM Wiki 架构

        Reference [[20-Memory/profile|个人画像]], table [[10-Wiki/entities/tool\\|工具]], and heading [[20-Memory/decisions#ADR-1|决策]].
        Ignore `[[inline/code]]` and fenced:
        ```markdown
        [[fenced/example]]
        ```
        """

        let fm = AIMemoryVaultEngine.parseFrontmatter(md)
        XCTAssertTrue(fm.hasFrontmatter)
        XCTAssertEqual(fm.noteType, "concept")
        XCTAssertEqual(fm.tags, ["ai", "memory"])
        XCTAssertEqual(fm.aliases, ["LLM Wiki", "记忆架构"])
        XCTAssertEqual(fm.confidence, "high")
        XCTAssertTrue(fm.reviewed)
        XCTAssertEqual(fm.sources, ["00-Raw/papers/llm-wiki.md"])
        XCTAssertEqual(AIMemoryVaultEngine.extractTitle(body: fm.body, fallbackPath: "x.md"), "LLM Wiki 架构")

        let links = AIMemoryVaultEngine.extractWikilinks(fm.body)
        XCTAssertEqual(links.map(\.target), ["20-Memory/profile", "10-Wiki/entities/tool", "20-Memory/decisions"])
        XCTAssertEqual(links.map(\.alias), ["个人画像", "工具", "决策"])
    }

    func testStoreReindexSearchBacklinksAndInbox() throws {
        let root = try makeTempDir("store")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        let dbURL = root.appendingPathComponent("memory.sqlite")

        try write(vault.appendingPathComponent("index.md"), """
        # Index
        - [[10-Wiki/concepts/fts5-search|FTS5 检索]]
        """)
        try write(vault.appendingPathComponent("10-Wiki/overview.md"), """
        ---
        type: overview
        reviewed: false
        updated: 2026-12-29
        ---
        # Overview
        Connected to [[10-Wiki/concepts/fts5-search]].
        """)
        try write(vault.appendingPathComponent("10-Wiki/concepts/fts5-search.md"), """
        ---
        type: concept
        tags: [sqlite, search]
        aliases: [中文检索, CJK FTS]
        confidence: high
        reviewed: false
        created: 2026-12-20
        updated: 2026-12-29
        sources: [00-Raw/clippings/sqlite.md]
        ---
        # SQLite 中文检索方案
        使用双字 bigram 切词解决中文子串检索问题。See [[10-Wiki/concepts/missing-page]].
        """)
        try write(vault.appendingPathComponent("10-Wiki/concepts/orphan.md"), """
        ---
        type: concept
        tags: [misc]
        confidence: low
        reviewed: false
        created: 2026-12-20
        updated: 2026-12-29
        ---
        # 孤立概念
        没有任何入链。
        """)
        try write(vault.appendingPathComponent("00-Raw/clippings/sqlite.md"), "raw sqlite")
        try write(vault.appendingPathComponent("00-Raw/clippings/unprocessed.md"), "new raw drop")
        try write(vault.appendingPathComponent("20-Memory/hot.md"), (1...55).map { "line \($0)" }.joined(separator: "\n"))

        let store = try AIMemoryStore(databaseURL: dbURL)
        let stats1 = try store.reindexVault(vaultURL: vault, forceFull: false)
        XCTAssertEqual(stats1.total, 7)
        XCTAssertEqual(stats1.indexed, 7)

        // Incremental skip unchanged files
        let stats2 = try store.reindexVault(vaultURL: vault, forceFull: false)
        XCTAssertEqual(stats2.indexed, 0)
        XCTAssertEqual(stats2.total, 7)

        // CJK FTS5 search
        let search = store.searchNotes(query: "双字", layer: "wiki")
        XCTAssertEqual(search.totalMatched, 1)
        XCTAssertEqual(search.items.first?.path, "10-Wiki/concepts/fts5-search.md")

        // Alias lookup
        let byAlias = store.getNote(ref: "中文检索")
        XCTAssertEqual(byAlias?.path, "10-Wiki/concepts/fts5-search.md")

        // Backlinks & broken links
        let links = store.getLinks(ref: "10-Wiki/concepts/fts5-search.md")
        XCTAssertEqual(links?.incoming.count, 2)
        XCTAssertEqual(links?.broken.count, 1)

        // Deterministic Lint detects all 6 categories + hot over limit
        let lint = store.runLint(vaultURL: vault, hotMaxLines: 50)
        XCTAssertEqual(lint.healthLevel, "error")
        XCTAssertEqual(lint.unprocessedRaw, ["00-Raw/clippings/unprocessed.md"])
        XCTAssertEqual(lint.brokenLinks.count, 1)
        XCTAssertEqual(lint.orphanNotes, ["10-Wiki/concepts/orphan.md"])
        XCTAssertEqual(lint.unindexedWiki, ["10-Wiki/concepts/orphan.md", "10-Wiki/overview.md"])
        XCTAssertEqual(lint.missingFrontmatter.count, 1)
        XCTAssertEqual(lint.lowConfidence, ["10-Wiki/concepts/orphan.md"])
        XCTAssertEqual(lint.hotLineCount, 55)

        // Inbox lifecycle
        let proposed = try store.propose(kind: "decision", title: "Use SQLite", content: "Stay local", why: "fast", sessionGlobalID: "node:codex:1")
        XCTAssertEqual(store.pendingInboxCount(), 1)
        XCTAssertTrue(store.updateInboxStatus(id: proposed.id, status: .discarded))
        XCTAssertEqual(store.pendingInboxCount(), 0)
        XCTAssertTrue(store.updateInboxStatus(id: proposed.id, status: .pending))
        XCTAssertEqual(store.markPendingInboxApplied(), 1)
        XCTAssertEqual(store.pendingInboxCount(), 0)
    }

    func testPrepareDailyWatermarkAndSessionBundle() throws {
        let root = try makeTempDir("daily")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try write(vault.appendingPathComponent("20-Memory/hot.md"), "# Hot\n- task")

        let memStore = try AIMemoryStore(databaseURL: root.appendingPathComponent("memory.sqlite"))
        let sessStore = try AISessionStore(databaseURL: root.appendingPathComponent("hub.sqlite"))

        let oldSess = CanonicalSession(
            globalID: "n:claude:old",
            rawSessionID: "old",
            nodeID: "n",
            nodeName: "mac",
            platform: "macos",
            tool: "claude",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Old session",
            startedAtMs: 1_000,
            updatedAtMs: 2_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 1_000, userText: "Long enough user question about architecture", assistantText: "Detailed answer about Swift architecture", toolSummary: [])]
        )
        let newSess = CanonicalSession(
            globalID: "n:codex:new",
            rawSessionID: "new",
            nodeID: "n",
            nodeName: "mac",
            platform: "macos",
            tool: "codex",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Memory implementation",
            startedAtMs: 5_000,
            updatedAtMs: 6_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 5_000, userText: "Implement PrismKit AI Memory Phase 2 and 3", assistantText: "Built SQLite store, CLI, gateway, and UI workbench", toolSummary: [])]
        )
        try sessStore.upsertSessions([oldSess, newSess])
        memStore.setLastDailyCursorMs(3_000)
        _ = try memStore.propose(kind: "troubleshooting", title: "Escaped pipe", content: "Handle \\| in markdown tables")

        var cfg = AIMemoryConfig()
        cfg.vaultPath = vault.path
        let bundle = memStore.buildDailyBundle(vaultURL: vault, config: cfg, sessionStore: sessStore)
        XCTAssertEqual(bundle.sessionCount, 1)
        XCTAssertEqual(bundle.sessions.first?.globalID, "n:codex:new")
        XCTAssertEqual(bundle.nextCursorMs, 6_000)
        XCTAssertEqual(bundle.inboxItems.count, 1)
        XCTAssertTrue(bundle.markdownBrief.contains("Memory implementation"))
        XCTAssertTrue(bundle.markdownBrief.contains("Escaped pipe"))
    }

    func testVerifyVaultGuardrailsOnTempGitRepo() throws {
        let vault = try makeTempDir("gitguard")
        defer { try? FileManager.default.removeItem(at: vault) }

        try write(vault.appendingPathComponent("00-Raw/paper.md"), "immutable raw\n")
        try write(vault.appendingPathComponent("Learning/note.md"), "protected learning\n")
        try write(vault.appendingPathComponent("10-Wiki/locked.md"), """
        ---
        type: concept
        reviewed: true
        ---
        Original verified line.
        """)
        try write(vault.appendingPathComponent("20-Memory/hot.md"), "line 1\nline 2\n")
        try write(vault.appendingPathComponent("log.md"), "- 2026-12-29 init\n")

        git(vault, "init")
        git(vault, "config", "user.email", "test@example.com")
        git(vault, "config", "user.name", "Test")
        git(vault, "add", "-A")
        git(vault, "commit", "-m", "initial")

        // Clean repo passes
        XCTAssertTrue(AIMemoryVaultEngine.verifyVault(vaultURL: vault, hotMaxLines: 50).passed)

        // Append-only on reviewed: true and log.md passes
        try write(vault.appendingPathComponent("10-Wiki/locked.md"), """
        ---
        type: concept
        reviewed: true
        ---
        Original verified line.

        Appended new evidence.
        """)
        try write(vault.appendingPathComponent("log.md"), "- 2026-12-29 init\n- 2026-12-29 daily\n")
        XCTAssertTrue(AIMemoryVaultEngine.verifyVault(vaultURL: vault, hotMaxLines: 50).passed)

        // Violate all 5 rules
        try write(vault.appendingPathComponent("00-Raw/paper.md"), "tampered\n")
        try FileManager.default.removeItem(at: vault.appendingPathComponent("Learning/note.md"))
        try write(vault.appendingPathComponent("10-Wiki/locked.md"), """
        ---
        type: concept
        reviewed: true
        ---
        Deleted original line.
        """)
        try write(vault.appendingPathComponent("log.md"), "- rewritten\n")
        try write(vault.appendingPathComponent("20-Memory/hot.md"), (1...52).map { "l\($0)" }.joined(separator: "\n"))

        let report = AIMemoryVaultEngine.verifyVault(vaultURL: vault, hotMaxLines: 50)
        XCTAssertFalse(report.passed)
        let rules = Set(report.violations.map(\.rule))
        XCTAssertTrue(rules.contains("raw_readonly"))
        XCTAssertTrue(rules.contains("learning_protected"))
        XCTAssertTrue(rules.contains("reviewed_append_only"))
        XCTAssertTrue(rules.contains("log_append_only"))
        XCTAssertTrue(rules.contains("hot_line_limit"))
    }

    func testCLIAndGatewayLoopbackEndToEnd() throws {
        let root = try makeTempDir("e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try write(vault.appendingPathComponent("20-Memory/profile.md"), "# Profile\nSwift & macOS")
        try write(vault.appendingPathComponent("20-Memory/hot.md"), "# Hot\n- Test")

        var memCfg = AIMemoryConfig()
        memCfg.vaultPath = vault.path
        let memStore = try AIMemoryStore(databaseURL: root.appendingPathComponent("memory.sqlite"))
        try memStore.reindexVault(vaultURL: vault, forceFull: true)

        // Direct fallback CLI mode
        var out: [String] = []
        var err: [String] = []
        let proposeCode = AIMemoryCLI.execute(
            args: ["propose", "--kind", "idea", "--title", "CLI Test", "--content", "Works offline", "--json"],
            config: memCfg,
            store: memStore,
            useGateway: false,
            writeStdout: { out.append($0) },
            writeStderr: { err.append($0) }
        )
        XCTAssertEqual(proposeCode, 0, "stderr: \(err.joined())")
        XCTAssertTrue(out.joined().contains("CLI Test"))

        // Live Gateway loopback mode
        let delegate = MockMemoryGatewayDelegate(store: memStore, config: memCfg)
        let server = AISessionGatewayServer()
        server.memoryDelegate = delegate
        try server.start(port: 0)
        defer { server.stop() }
        let boundPort = server.boundPort
        XCTAssertGreaterThan(boundPort, 0)

        var sessCfg = AISessionConfig()
        sessCfg.gatewayPort = boundPort

        out.removeAll()
        err.removeAll()
        let searchCode = AIMemoryCLI.execute(
            args: ["search", "Swift", "--json"],
            config: memCfg,
            sessionConfig: sessCfg,
            store: memStore,
            useGateway: true,
            writeStdout: { out.append($0) },
            writeStderr: { err.append($0) }
        )
        XCTAssertEqual(searchCode, 0, "stderr: \(err.joined())")
        XCTAssertTrue(out.joined().contains("20-Memory/profile.md"))

        // Skill installer in isolated temp home
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        try AIMemorySkillInstaller.installAll(executablePath: "/Applications/PrismKit.app/Contents/MacOS/PrismKit", homeDirectory: fakeHome)
        XCTAssertTrue(AIMemorySkillInstaller.isCLIInstalled(homeDirectory: fakeHome))
        XCTAssertTrue(AIMemorySkillInstaller.isSkillInstalled(homeDirectory: fakeHome))
    }

    private final class MockMemoryGatewayDelegate: AIMemoryGatewayDelegate, @unchecked Sendable {
        let store: AIMemoryStore
        let config: AIMemoryConfig
        init(store: AIMemoryStore, config: AIMemoryConfig) {
            self.store = store
            self.config = config
        }
        func memoryGatewayStatus() -> AIMemoryStatusSummary {
            AIMemoryStatusSummary(
                ok: true, enabled: true, vaultPath: config.vaultPath, vaultExists: true,
                isGitRepo: false, totalNotes: store.totalNoteCount(), countsByLayer: store.countsByLayer(),
                pendingInboxCount: store.pendingInboxCount(), undistilledSessionCount: 0,
                lastDailyCursorMs: 0, lastIndexedAtMs: 0, lintHealth: "ok", lintIssueCount: 0,
                hotLineCount: 2, hotMaxLines: 50, gitDirtyCount: 0
            )
        }
        func memoryGatewayReindex(forceFull: Bool) -> [String: Any] { ["ok": true] }
        func memoryGatewayContext(project: String?, maxChars: Int) -> AIMemoryContextResponse? { nil }
        func memoryGatewaySearch(query: String, layer: String?, noteType: String?, tag: String?, reviewed: Bool?, limit: Int) -> AIMemorySearchResponse {
            store.searchNotes(query: query, layer: layer, noteType: noteType, tag: tag, reviewed: reviewed, limit: limit)
        }
        func memoryGatewayGetNote(ref: String, maxChars: Int) -> AIMemoryNoteRecord? { store.getNote(ref: ref, maxChars: maxChars) }
        func memoryGatewayGetLinks(ref: String) -> AIMemoryLinksResponse? { store.getLinks(ref: ref) }
        func memoryGatewayPropose(body: Data) -> Result<AIMemoryInboxItem, NSError> {
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let t = obj["title"] as? String, let c = obj["content"] as? String else {
                return .failure(NSError(domain: "test", code: 400))
            }
            return .success(try! store.propose(kind: "fact", title: t, content: c))
        }
        func memoryGatewayListInbox(status: String, limit: Int) -> [AIMemoryInboxItem] { store.listInbox(status: status, limit: limit) }
        func memoryGatewayUpdateInboxStatus(body: Data) -> Result<[String: Any], NSError> { .success(["ok": true]) }
        func memoryGatewayMarkPendingInboxApplied() -> Int { store.markPendingInboxApplied() }
        func memoryGatewayLint() -> AIMemoryLintReport? {
            store.runLint(vaultURL: URL(fileURLWithPath: config.vaultPath), hotMaxLines: config.hotMaxLines)
        }
        func memoryGatewayPrepareDaily(sinceCursorMs: Int64?, days: Int?, limit: Int) -> AIMemoryDailyBundle? { nil }
        func memoryGatewayPrepareWeekly(days: Int) -> AIMemoryWeeklyBundle? { nil }
        func memoryGatewayVerify() -> AIMemoryVerifyReport? { nil }
        func memoryGatewayDiff() -> AIMemoryDiffReport? { nil }
        func memoryGatewayCommitDaily(body: Data) -> Result<[String: Any], NSError> { .success(["ok": true]) }
    }
}
