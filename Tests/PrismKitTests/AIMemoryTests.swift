// SPDX-License-Identifier: MIT

import Combine
import SQLite3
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

        // Inbox lifecycle + editing + target_path
        let proposed = try store.propose(
            kind: "decision",
            title: "Use SQLite",
            content: "Stay local",
            why: "fast",
            sessionGlobalID: "node:codex:1",
            targetPath: "20-Memory/decisions.md"
        )
        XCTAssertEqual(proposed.targetPath, "20-Memory/decisions.md")
        XCTAssertEqual(store.pendingInboxCount(), 1)
        let edited = store.updateInboxItem(
            id: proposed.id,
            kind: "concept",
            title: "SQLite 中文检索方案",
            content: "Updated content with bigram details",
            why: "merge with existing note",
            project: "PrismKit",
            targetPath: "10-Wiki/concepts/fts5-search.md"
        )
        XCTAssertEqual(edited?.kind, "concept")
        XCTAssertEqual(edited?.targetPath, "10-Wiki/concepts/fts5-search.md")
        XCTAssertEqual(edited?.similarNotePath, "10-Wiki/concepts/fts5-search.md")
        XCTAssertEqual(edited?.similarNoteTitle, "SQLite 中文检索方案")

        let listed = store.listInbox(status: "pending")
        XCTAssertEqual(listed.first?.similarNotePath, "10-Wiki/concepts/fts5-search.md")

        XCTAssertTrue(store.updateInboxStatus(id: proposed.id, status: .discarded))
        XCTAssertEqual(store.pendingInboxCount(), 0)
        XCTAssertTrue(store.updateInboxStatus(id: proposed.id, status: .pending))
        XCTAssertEqual(store.markPendingInboxApplied(), 1)
        XCTAssertEqual(store.pendingInboxCount(), 0)
    }

    func testSessionMemoryLinksAndSimilarNoteMigration() throws {
        let root = try makeTempDir("links")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        let dbURL = root.appendingPathComponent("memory.sqlite")

        try write(vault.appendingPathComponent("10-Wiki/concepts/fts5-bigram.md"), """
        ---
        type: concept
        sources:
          - n:codex:from-source
        ---
        # SQLite FTS5 中文 bigram 检索
        使用重叠二元组实现中文检索。
        """)
        try write(vault.appendingPathComponent("20-Memory/decisions.md"), """
        # Decisions
        参考会话 n:claude:from-body 确认架构约定。
        """)

        let store = try AIMemoryStore(databaseURL: dbURL)
        try store.reindexVault(vaultURL: vault, forceFull: true)

        // Propose similar title triggers FTS5/substring detection
        let simItem = try store.propose(
            kind: "concept",
            title: "FTS5 中文 bigram",
            content: "Notes about bigram",
            sessionGlobalID: "n:codex:proposed"
        )
        XCTAssertEqual(simItem.similarNotePath, "10-Wiki/concepts/fts5-bigram.md")

        let sProposed = CanonicalSession(globalID: "n:codex:proposed", rawSessionID: "p", nodeID: "n", nodeName: "mac", platform: "macos", tool: "codex", updatedAtMs: 5_000, turnCount: 1)
        let sSource = CanonicalSession(globalID: "n:codex:from-source", rawSessionID: "s", nodeID: "n", nodeName: "mac", platform: "macos", tool: "codex", updatedAtMs: 5_000, turnCount: 1)
        let sBody = CanonicalSession(globalID: "n:claude:from-body", rawSessionID: "b", nodeID: "n", nodeName: "mac", platform: "macos", tool: "claude", updatedAtMs: 5_000, turnCount: 1)
        let sWatermark = CanonicalSession(globalID: "n:codex:old", rawSessionID: "o", nodeID: "n", nodeName: "mac", platform: "macos", tool: "codex", updatedAtMs: 1_500, turnCount: 1)
        let sPending = CanonicalSession(globalID: "n:codex:new", rawSessionID: "n", nodeID: "n", nodeName: "mac", platform: "macos", tool: "codex", updatedAtMs: 9_000, turnCount: 1)

        let links = store.sessionMemoryLinks(
            for: [sProposed, sSource, sBody, sWatermark, sPending],
            lastDailyCursorMs: 2_000
        )
        XCTAssertEqual(links["n:codex:proposed"]?.status, .proposed)
        XCTAssertEqual(links["n:codex:proposed"]?.inboxItemIDs, [simItem.id])
        XCTAssertEqual(links["n:codex:from-source"]?.status, .distilled)
        XCTAssertEqual(links["n:codex:from-source"]?.linkedNotePaths, ["10-Wiki/concepts/fts5-bigram.md"])
        XCTAssertEqual(links["n:claude:from-body"]?.status, .distilled)
        XCTAssertEqual(links["n:claude:from-body"]?.linkedNotePaths, ["20-Memory/decisions.md"])
        XCTAssertEqual(links["n:codex:old"]?.status, .distilled)
        XCTAssertEqual(links["n:codex:new"]?.status, .pending)
    }

    func testRunHistoryActivityAndBackwardCompatConfig() throws {
        let root = try makeTempDir("runs")
        defer { try? FileManager.default.removeItem(at: root) }
        let runsDir = root.appendingPathComponent("runs", isDirectory: true)
        let vault = root.appendingPathComponent("vault", isDirectory: true)

        let r1 = AIMemoryRunRecord(
            id: "daily-20261228-223000", startedAtMs: 1_000, finishedAtMs: 193_000, durationSec: 192,
            kind: "daily", runner: "claude", exitCode: 0, succeeded: true,
            changedFileCount: 7, appliedInboxCount: 4, commitHash: "a41c9e2",
            errorSummary: "", logPath: ""
        )
        let r2 = AIMemoryRunRecord(
            id: "weekly-20261229-210000", startedAtMs: 5_000, finishedAtMs: 100_000, durationSec: 95,
            kind: "weekly", runner: "codex", exitCode: 1, succeeded: false,
            changedFileCount: 0, appliedInboxCount: 0, commitHash: "",
            errorSummary: "exit 1", logPath: ""
        )
        try AIMemoryAgentRunner.saveRunRecord(r1, runsDirectory: runsDir)
        try AIMemoryAgentRunner.saveRunRecord(r2, runsDirectory: runsDir)
        let loaded = AIMemoryAgentRunner.loadRecentRuns(limit: 10, runsDirectory: runsDir)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first?.id, r2.id)

        try write(vault.appendingPathComponent("log.md"), """
        # Log
        - 2026-12-27 21:06 每周升维已提交 3f9c2aa
        ## [2026-12-28 22:30] daily | 今日整理已提交 a41c9e2
        - **2026-12-29 21:05** codex 投递「多主同步防回声」到收件箱
        """)
        let activity = AIMemoryVaultEngine.parseRecentLogActivity(vaultURL: vault, limit: 5)
        XCTAssertEqual(activity.count, 3)
        XCTAssertEqual(activity.first?.timestamp, "2026-12-29 21:05")
        XCTAssertTrue(activity.first?.summary.contains("多主同步防回声") == true)

        // Legacy AIMemoryConfig without new scheduling/UI keys decodes with safe defaults
        let legacyJSON = #"{"enabled":true,"vaultPath":"/tmp/v","deviceRole":"primary","hotMaxLines":60}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AIMemoryConfig.self, from: legacyJSON)
        XCTAssertFalse(decoded.scheduledDistillEnabled)
        XCTAssertEqual(decoded.dailyDistillHour, 22)
        XCTAssertEqual(decoded.dailyDistillMinute, 30)
        XCTAssertEqual(decoded.weeklyDistillWeekday, 1)
        XCTAssertEqual(decoded.weeklyDistillHour, 21)
        XCTAssertFalse(decoded.autoCommitOnPass)
        XCTAssertEqual(decoded.defaultLandingTab, .overview)
        XCTAssertTrue(decoded.showMenuBarBadge)
        XCTAssertEqual(decoded.hotMaxLines, 60)

        // AIMemoryRunnerPreset decodes "agy" and legacy "gemini" -> .agy
        XCTAssertEqual(try JSONDecoder().decode(AIMemoryRunnerPreset.self, from: Data(#""agy""#.utf8)), .agy)
        XCTAssertEqual(try JSONDecoder().decode(AIMemoryRunnerPreset.self, from: Data(#""gemini""#.utf8)), .agy)
        XCTAssertEqual(try JSONDecoder().decode(AIMemoryRunnerPreset.self, from: Data(#""claude""#.utf8)), .claude)
        XCTAssertEqual(try JSONDecoder().decode(AIMemoryRunnerPreset.self, from: Data(#""codex""#.utf8)), .codex)
        XCTAssertEqual(try JSONDecoder().decode(AIMemoryRunnerPreset.self, from: Data(#""custom""#.utf8)), .custom)
        let legacyRunnerCfg = try JSONDecoder().decode(AIMemoryConfig.self, from: Data(#"{"agentRunnerPreset":"gemini"}"#.utf8))
        XCTAssertEqual(legacyRunnerCfg.agentRunnerPreset, .agy)

        // Backward-compatible AISessionRoleMode & relayRemoteSessions decoding
        XCTAssertEqual(try JSONDecoder().decode(AISessionRoleMode.self, from: Data(#""node""#.utf8)), .workerNode)
        XCTAssertEqual(try JSONDecoder().decode(AISessionRoleMode.self, from: Data(#""worker_node""#.utf8)), .workerNode)
        XCTAssertEqual(try JSONDecoder().decode(AISessionRoleMode.self, from: Data(#""master""#.utf8)), .masterHub)
        XCTAssertEqual(try JSONDecoder().decode(AISessionRoleMode.self, from: Data(#""master_hub""#.utf8)), .masterHub)
        XCTAssertEqual(try JSONDecoder().decode(AISessionRoleMode.self, from: Data(#""multi_master""#.utf8)), .multiMaster)
        XCTAssertTrue(AISessionRoleMode.multiMaster.servesRemoteNodes)
        XCTAssertTrue(AISessionRoleMode.workerNode.servesRemoteNodes)
        XCTAssertFalse(AISessionRoleMode.masterHub.servesRemoteNodes)

        let legacySessionCfg = try JSONDecoder().decode(AISessionConfig.self, from: Data(#"{"roleMode":"master_hub"}"#.utf8))
        XCTAssertEqual(legacySessionCfg.roleMode, .masterHub)
        XCTAssertTrue(legacySessionCfg.relayRemoteSessions)

        // Legacy SQLite inbox_items table without target_path migrates cleanly
        let legacyDB = root.appendingPathComponent("legacy-memory.sqlite")
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(legacyDB.path, &rawDB), SQLITE_OK)
        let legacySQL = """
        CREATE TABLE inbox_items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            content TEXT NOT NULL,
            why TEXT NOT NULL DEFAULT '',
            project TEXT NOT NULL DEFAULT '',
            session_global_id TEXT NOT NULL DEFAULT '',
            tags_json TEXT NOT NULL DEFAULT '[]',
            status TEXT NOT NULL DEFAULT 'pending',
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL
        );
        INSERT INTO inbox_items VALUES ('leg-1','fact','Legacy','Body','','','', '[]','pending',100,100);
        """
        XCTAssertEqual(sqlite3_exec(rawDB, legacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        let migratedStore = try AIMemoryStore(databaseURL: legacyDB)
        let migratedItems = migratedStore.listInbox(status: "pending")
        XCTAssertEqual(migratedItems.count, 1)
        XCTAssertEqual(migratedItems.first?.id, "leg-1")
        XCTAssertEqual(migratedItems.first?.targetPath, "")
        let updatedLegacy = migratedStore.updateInboxItem(id: "leg-1", targetPath: "20-Memory/decisions.md")
        XCTAssertEqual(updatedLegacy?.targetPath, "20-Memory/decisions.md")
    }

    @MainActor
    func testControllerApplyConfigEmitsObjectWillChange() throws {
        let root = try makeTempDir("obs")
        defer { try? FileManager.default.removeItem(at: root) }
        var cfg = AIMemoryConfig()
        cfg.enabled = false
        cfg.vaultPath = ""
        cfg.agentRunnerPreset = .claude
        let controller = AIMemoryController(
            config: cfg,
            databaseURL: root.appendingPathComponent("memory.sqlite")
        )
        var changedCount = 0
        let cancellable = controller.objectWillChange.sink { _ in
            changedCount += 1
        }
        defer { cancellable.cancel() }

        cfg.agentRunnerPreset = .agy
        controller.applyConfig(cfg)
        XCTAssertEqual(changedCount, 1)
        XCTAssertEqual(controller.currentConfig.agentRunnerPreset, .agy)
    }

    @MainActor
    func testCustomScheduleConfigAndMatching() throws {
        // Backward-compatible decoding + clamping of weeklyDistillMinute & wikiSkill* fields
        let raw = Data(#"{"weeklyDistillMinute":75,"wikiSkillSource":"  ive4/skills  ","wikiSkillName":"  my-wiki  "}"#.utf8)
        let decoded = try JSONDecoder().decode(AIMemoryConfig.self, from: raw)
        XCTAssertEqual(decoded.weeklyDistillMinute, 59)
        XCTAssertEqual(decoded.wikiSkillSource, "ive4/skills")
        XCTAssertEqual(decoded.wikiSkillName, "my-wiki")
        XCTAssertEqual(decoded.wikiSkillCustomPath, "")

        let defaults = try JSONDecoder().decode(AIMemoryConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(defaults.weeklyDistillMinute, 0)
        XCTAssertEqual(defaults.wikiSkillSource, AIMemoryConfig.defaultWikiSkillSource)
        XCTAssertEqual(defaults.wikiSkillName, "llm-wiki")

        // Legacy migration: ive4/skills + ai-memory-wiki -> llm-wiki
        let legacyDefault = try JSONDecoder().decode(
            AIMemoryConfig.self,
            from: Data(#"{"wikiSkillSource":"ive4/skills","wikiSkillName":"ai-memory-wiki"}"#.utf8)
        )
        XCTAssertEqual(legacyDefault.wikiSkillName, "llm-wiki")

        let legacyEmptySrc = try JSONDecoder().decode(
            AIMemoryConfig.self,
            from: Data(#"{"wikiSkillSource":"","wikiSkillName":"ai-memory-wiki"}"#.utf8)
        )
        XCTAssertEqual(legacyEmptySrc.wikiSkillName, "llm-wiki")

        // Custom repo keeps explicit ai-memory-wiki name
        let customRepo = try JSONDecoder().decode(
            AIMemoryConfig.self,
            from: Data(#"{"wikiSkillSource":"acme/custom-skills","wikiSkillName":"ai-memory-wiki"}"#.utf8)
        )
        XCTAssertEqual(customRepo.wikiSkillName, "ai-memory-wiki")

        // Schedule matching: daily 22:58 -> matches at 23:02? No (window clamped at 1439 on same day, 23:02 is next day).
        // Matches 22:58..23:03? Wait: 22*60+58 = 1378, 1378+5 = 1383 = 23:03 -> cross-hour DOES match!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        var cfg = AIMemoryConfig()
        cfg.enabled = true
        cfg.scheduledDistillEnabled = true
        cfg.deviceRole = .primary
        cfg.dailyDistillHour = 22
        cfg.dailyDistillMinute = 58
        cfg.weeklyDistillWeekday = 4 // Wednesday in Calendar (1=Sun..7=Sat)
        cfg.weeklyDistillHour = 19
        cfg.weeklyDistillMinute = 45

        let crossHour = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 2))!
        let dailyMatch = AIMemoryController.scheduledRunMatch(for: crossHour, config: cfg, calendar: cal)
        XCTAssertEqual(dailyMatch?.weekly, false)
        XCTAssertEqual(dailyMatch?.metaKey, "last_auto_daily_date")
        XCTAssertEqual(dailyMatch?.dedupValue, "2026-12-29")

        // Outside window (23:04 > 23:03)
        let tooLate = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 4))!
        XCTAssertNil(AIMemoryController.scheduledRunMatch(for: tooLate, config: cfg, calendar: cal))

        // Weekly Wednesday 19:47 matches weekly
        let wed = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 19, minute: 47))!
        XCTAssertEqual(cal.component(.weekday, from: wed), 4)
        let weeklyMatch = AIMemoryController.scheduledRunMatch(for: wed, config: cfg, calendar: cal)
        XCTAssertEqual(weeklyMatch?.weekly, true)
        XCTAssertEqual(weeklyMatch?.metaKey, "last_auto_weekly_key")

        // Secondary device never triggers scheduled run
        cfg.deviceRole = .secondary
        XCTAssertNil(AIMemoryController.scheduledRunMatch(for: wed, config: cfg, calendar: cal))
    }

    func testProjectWikiSkillSyncDiscoverCustomAndPromptInjection() throws {
        let root = try makeTempDir("wikiskill")
        defer { try? FileManager.default.removeItem(at: root) }
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)

        // Global skill overview must NOT include ai-memory-wiki anymore
        let overviews = AIMemorySkillInstaller.allSkillOverviews(homeDirectory: fakeHome)
        XCTAssertEqual(overviews.map(\.skillName), ["ai-session-digest"])

        // Parse multiline YAML folded & literal block scalar descriptions
        let foldedMeta = AIMemorySkillInstaller.parseSkillFrontmatter("""
        ---
        name: llm-wiki
        description: >-
          Personal knowledge base gateway following the LLM Wiki architecture.
          Supports ingest, query, and lint.

          Second paragraph.
        nested:
          name: should-not-override
        ---
        # Body
        """)
        XCTAssertEqual(foldedMeta.name, "llm-wiki")
        XCTAssertEqual(foldedMeta.description, "Personal knowledge base gateway following the LLM Wiki architecture. Supports ingest, query, and lint.\nSecond paragraph.")

        // Create a local mock git repository mimicking real ive4/skills (llm-wiki, no ai-memory-wiki)
        let skillDir = repo.appendingPathComponent("skills/llm-wiki", isDirectory: true)
        try write(skillDir.appendingPathComponent("SKILL.md"), """
        ---
        name: llm-wiki
        description: >-
          Custom repo wiki skill
          spanning multiple lines.
        ---

        # Custom Wiki SOP

        UNIQUE-REPO-SOP-MARKER
        """)
        try write(skillDir.appendingPathComponent("notes.md"), "helper doc\n")
        try write(repo.appendingPathComponent("skills/other-skill/SKILL.md"), """
        ---
        name: other-skill
        description: Other tool
        ---
        # Other
        """)
        let gitInit = Process()
        gitInit.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        gitInit.currentDirectoryURL = repo
        gitInit.arguments = ["init", "-b", "main"]
        try gitInit.run(); gitInit.waitUntilExit()
        for args in [
            ["config", "user.email", "t@example.com"],
            ["config", "user.name", "Test"],
            ["add", "-A"],
            ["commit", "-m", "init"],
        ] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.currentDirectoryURL = repo
            p.arguments = args
            try p.run(); p.waitUntilExit()
        }

        // Discover skills
        let discovered = try AIMemorySkillInstaller.discoverRepoSkills(source: repo.path)
        XCTAssertEqual(discovered.map(\.name), ["llm-wiki", "other-skill"])
        XCTAssertEqual(discovered.first?.description, "Custom repo wiki skill spanning multiple lines.")

        // Sync using legacy requested name falls back cleanly to llm-wiki
        let legacySynced = try AIMemorySkillInstaller.syncWikiSkill(
            vaultURL: vault,
            source: repo.path,
            skillName: "ai-memory-wiki"
        )
        XCTAssertEqual(legacySynced.name, "llm-wiki")

        // Sync into <vault>/.agents/skills/llm-wiki/
        let synced = try AIMemorySkillInstaller.syncWikiSkill(
            vaultURL: vault,
            source: repo.path,
            skillName: "llm-wiki"
        )
        XCTAssertEqual(synced.name, "llm-wiki")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent(".agents/skills/llm-wiki/SKILL.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent(".agents/skills/llm-wiki/notes.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent(".agents/skills/llm-wiki/.prism-skill.json").path))
        // Zero writes to fake home global dirs
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent(".agents/skills/llm-wiki/SKILL.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent(".gemini/config/skills/llm-wiki/SKILL.md").path))

        // Build prompt injects active skill content and removes hardcoded Karpathy SOP
        let content = AIMemorySkillInstaller.readSkillContent(skill: synced)
        let prompt = AIMemoryAgentRunner.buildPrompt(
            weekly: false,
            vaultPath: vault.path,
            bundleMarkdown: "# Bundle",
            activeSkill: synced,
            skillContent: content
        )
        XCTAssertTrue(prompt.contains("UNIQUE-REPO-SOP-MARKER"))
        XCTAssertFalse(prompt.contains("#idea/promoted"))

        // Import custom single markdown skill into vault
        let customFile = root.appendingPathComponent("my-custom-wiki.md")
        try write(customFile, """
        ---
        name: my-custom-wiki
        description: Personal SOP
        ---
        # Personal
        PERSONAL-SKILL-MARKER
        """)
        let imported = try AIMemorySkillInstaller.importCustomWikiSkill(vaultURL: vault, localPath: customFile.path)
        XCTAssertTrue(imported.isCustom)
        XCTAssertEqual(imported.name, "my-custom-wiki")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent(".agents/skills/my-custom-wiki/SKILL.md").path))

        // Custom path resolution takes priority
        var cfg = AIMemoryConfig()
        cfg.vaultPath = vault.path
        cfg.wikiSkillCustomPath = customFile.path
        let active = AIMemorySkillInstaller.resolveActiveWikiSkill(vaultURL: vault, config: cfg)
        XCTAssertEqual(active?.isCustom, true)
        XCTAssertEqual(active?.name, "my-custom-wiki")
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

    func testLateSyncedAndUpdatedSessionDetectionAfterMigration() throws {
        let root = try makeTempDir("late-sync")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try write(vault.appendingPathComponent("20-Memory/hot.md"), "# Hot\n- task")

        let memStore = try AIMemoryStore(databaseURL: root.appendingPathComponent("memory.sqlite"))
        let sessStore = try AISessionStore(databaseURL: root.appendingPathComponent("hub.sqlite"))

        let oldSess = CanonicalSession(
            globalID: "n1:claude:old",
            rawSessionID: "old",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "claude",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Original master session",
            startedAtMs: 1_000,
            updatedAtMs: 2_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 1_000, userText: "Discuss Swift memory tracking architecture in detail", assistantText: "Propose per-session distillation table in SQLite", toolSummary: [])]
        )
        try sessStore.upsertSessions([oldSess])
        memStore.setLastDailyCursorMs(3_000)

        // Trigger one-time migration from legacy watermark.
        XCTAssertEqual(memStore.countUndistilledSessions(sessionStore: sessStore), 0)
        XCTAssertTrue(memStore.hasDistilledSessionTracking())

        // Remote offline device syncs a session whose timestamp is OLDER than the legacy watermark.
        let lateSess = CanonicalSession(
            globalID: "n2:codex:late",
            rawSessionID: "late",
            nodeID: "n2",
            nodeName: "win-pc",
            platform: "windows",
            tool: "codex",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Late-synced offline session",
            startedAtMs: 1_200,
            updatedAtMs: 1_500,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 1_200, userText: "Worked offline on Windows and synced three days later", assistantText: "Should still be detected as pending distillation", toolSummary: [])]
        )
        try sessStore.upsertSessions([lateSess])

        XCTAssertEqual(memStore.countUndistilledSessions(sessionStore: sessStore), 1)
        let links = memStore.sessionMemoryLinks(for: [oldSess, lateSess], lastDailyCursorMs: 3_000)
        XCTAssertEqual(links["n1:claude:old"]?.status, .distilled)
        XCTAssertEqual(links["n2:codex:late"]?.status, .pending)

        var cfg = AIMemoryConfig()
        cfg.vaultPath = vault.path
        let bundle = memStore.buildDailyBundle(vaultURL: vault, config: cfg, sessionStore: sessStore)
        XCTAssertEqual(bundle.sessionCount, 1)
        XCTAssertEqual(bundle.sessions.first?.globalID, "n2:codex:late")

        // Continuing an already-distilled session advances updatedAtMs and re-queues it.
        var resumedOld = oldSess
        resumedOld.updatedAtMs = 4_000
        try sessStore.upsertSessions([resumedOld])
        XCTAssertEqual(memStore.countUndistilledSessions(sessionStore: sessStore), 2)
        let linksAfterResume = memStore.sessionMemoryLinks(for: [resumedOld, lateSess], lastDailyCursorMs: 3_000)
        XCTAssertEqual(linksAfterResume["n1:claude:old"]?.status, .pending)
    }

    func testTargetDateBundleIncrementalMergeAndOverflowPreservation() throws {
        let root = try makeTempDir("target-date")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try write(vault.appendingPathComponent("20-Memory/hot.md"), "# Hot\n- task")
        try write(vault.appendingPathComponent("20-Memory/daily/2026-12-26.md"), "# 2026-12-26\nExisting notes")

        let memStore = try AIMemoryStore(databaseURL: root.appendingPathComponent("memory.sqlite"))
        let sessStore = try AISessionStore(databaseURL: root.appendingPathComponent("hub.sqlite"))

        guard let day26 = AIMemoryStore.localDayBoundsMs(forDateKey: "2026-12-26"),
              let day27 = AIMemoryStore.localDayBoundsMs(forDateKey: "2026-12-27") else {
            return XCTFail("Failed to compute local day bounds")
        }

        let s26a = CanonicalSession(
            globalID: "n1:claude:d26a",
            rawSessionID: "d26a",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "claude",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Day 26 first session",
            startedAtMs: day26.startMs + 3_600_000,
            updatedAtMs: day26.startMs + 3_600_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: day26.startMs + 3_600_000, userText: "First conversation on December 26 about calendar", assistantText: "Detailed design answer for the calendar view", toolSummary: [])]
        )
        let s26b = CanonicalSession(
            globalID: "n2:codex:d26b",
            rawSessionID: "d26b",
            nodeID: "n2",
            nodeName: "laptop",
            platform: "macos",
            tool: "codex",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Day 26 second session",
            startedAtMs: day26.startMs + 7_200_000,
            updatedAtMs: day26.startMs + 7_200_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: day26.startMs + 7_200_000, userText: "Second conversation on December 26 about overflow", assistantText: "Overflow sessions must remain pending after cap", toolSummary: [])]
        )
        let s27 = CanonicalSession(
            globalID: "n1:claude:d27",
            rawSessionID: "d27",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "claude",
            projectPath: "/repo",
            projectName: "PrismKit",
            title: "Day 27 session",
            startedAtMs: day27.startMs + 3_600_000,
            updatedAtMs: day27.startMs + 3_600_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: day27.startMs + 3_600_000, userText: "Conversation on December 27 about batch backfill", assistantText: "Process pending days sequentially from oldest", toolSummary: [])]
        )
        try sessStore.upsertSessions([s26a, s26b, s27])

        var cfg = AIMemoryConfig()
        cfg.vaultPath = vault.path
        cfg.deviceRole = .primary

        let bundle = memStore.buildDailyBundle(
            vaultURL: vault,
            config: cfg,
            sessionStore: sessStore,
            targetDate: "2026-12-26",
            maxSessions: 1
        )
        XCTAssertEqual(bundle.targetDate, "2026-12-26")
        XCTAssertEqual(bundle.suggestedDailyPath, "20-Memory/daily/2026-12-26.md")
        XCTAssertTrue(bundle.dailyNoteExists)
        XCTAssertEqual(bundle.totalUndistilledForScope, 2)
        XCTAssertEqual(bundle.sessionCount, 1)
        XCTAssertEqual(bundle.sessions.first?.globalID, "n1:claude:d26a")
        XCTAssertTrue(bundle.markdownBrief.contains("Incremental Merge Notice"))

        // Recording only the bundled session preserves the overflow session as undistilled.
        memStore.recordDistilledSessions(
            bundle.sessions.map { ($0.globalID, $0.updatedAtMs) },
            targetDate: "2026-12-26",
            runID: "run-1"
        )
        let remaining = memStore.buildDailyBundle(
            vaultURL: vault,
            config: cfg,
            sessionStore: sessStore,
            targetDate: "2026-12-26",
            maxSessions: 10
        )
        XCTAssertEqual(remaining.sessionCount, 1)
        XCTAssertEqual(remaining.sessions.first?.globalID, "n2:codex:d26b")

        let d27Bundle = memStore.buildDailyBundle(
            vaultURL: vault,
            config: cfg,
            sessionStore: sessStore,
            targetDate: "2026-12-27",
            maxSessions: 10
        )
        XCTAssertEqual(d27Bundle.sessionCount, 1)
        XCTAssertFalse(d27Bundle.dailyNoteExists)
    }

    func testCalendarMonthStatesAndRecentBacklogDays() throws {
        let root = try makeTempDir("calendar-month")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try write(vault.appendingPathComponent("20-Memory/hot.md"), "# Hot\n- task")
        try write(vault.appendingPathComponent("20-Memory/daily/2026-11-10.md"), "# 2026-11-10\nExisting")
        try write(vault.appendingPathComponent("20-Memory/daily/2026-11-11.md"), "# 2026-11-11\nDone")

        let memStore = try AIMemoryStore(databaseURL: root.appendingPathComponent("memory.sqlite"))
        let sessStore = try AISessionStore(databaseURL: root.appendingPathComponent("hub.sqlite"))

        guard let d10 = AIMemoryStore.localDayBoundsMs(forDateKey: "2026-11-10"),
              let d11 = AIMemoryStore.localDayBoundsMs(forDateKey: "2026-11-11"),
              let d12 = AIMemoryStore.localDayBoundsMs(forDateKey: "2026-11-12") else {
            return XCTFail("Failed to compute month test bounds")
        }

        let s10Done = CanonicalSession(
            globalID: "n1:claude:nov10a",
            rawSessionID: "nov10a",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "claude",
            title: "Nov 10 done",
            startedAtMs: d10.startMs + 1_000,
            updatedAtMs: d10.startMs + 2_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: d10.startMs + 1_000, userText: "Meaningful question on November tenth morning", assistantText: "Detailed answer that exceeds forty characters", toolSummary: [])]
        )
        let s10Late = CanonicalSession(
            globalID: "n2:codex:nov10b",
            rawSessionID: "nov10b",
            nodeID: "n2",
            nodeName: "win-pc",
            platform: "windows",
            tool: "codex",
            title: "Nov 10 late sync",
            startedAtMs: d10.startMs + 3_000,
            updatedAtMs: d10.startMs + 4_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: d10.startMs + 3_000, userText: "Late synced question from offline Windows node", assistantText: "Detailed answer that exceeds forty characters", toolSummary: [])]
        )
        let s11Done = CanonicalSession(
            globalID: "n1:claude:nov11",
            rawSessionID: "nov11",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "claude",
            title: "Nov 11 distilled",
            startedAtMs: d11.startMs + 1_000,
            updatedAtMs: d11.startMs + 2_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: d11.startMs + 1_000, userText: "Meaningful question on November eleventh", assistantText: "Detailed answer that exceeds forty characters", toolSummary: [])]
        )
        let s12Pending = CanonicalSession(
            globalID: "n1:codex:nov12",
            rawSessionID: "nov12",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "codex",
            title: "Nov 12 pending",
            startedAtMs: d12.startMs + 1_000,
            updatedAtMs: d12.startMs + 2_000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: d12.startMs + 1_000, userText: "Meaningful question on November twelfth", assistantText: "Detailed answer that exceeds forty characters", toolSummary: [])]
        )
        try sessStore.upsertSessions([s10Done, s10Late, s11Done, s12Pending])
        memStore.recordDistilledSessions(
            [(s10Done.globalID, s10Done.updatedAtMs), (s11Done.globalID, s11Done.updatedAtMs)],
            targetDate: "2026-11-11",
            runID: "run-cal"
        )

        var cfg = AIMemoryConfig()
        cfg.vaultPath = vault.path
        let month = memStore.buildCalendarMonth(year: 2026, month: 11, vaultURL: vault, config: cfg, sessionStore: sessStore)
        XCTAssertEqual(month.days.count, 30)
        XCTAssertEqual(month.totalSessionsInMonth, 4)
        XCTAssertEqual(month.totalUndistilledInMonth, 2)
        XCTAssertEqual(month.distilledDayCount, 1)
        XCTAssertEqual(month.pendingDayKeys, ["2026-11-10", "2026-11-12"])

        let day9 = month.days.first { $0.dateKey == "2026-11-09" }
        let day10 = month.days.first { $0.dateKey == "2026-11-10" }
        let day11 = month.days.first { $0.dateKey == "2026-11-11" }
        let day12 = month.days.first { $0.dateKey == "2026-11-12" }
        XCTAssertEqual(day9?.state, .empty)
        XCTAssertEqual(day10?.state, .partial)
        XCTAssertEqual(day10?.lateSyncedSessions, 1)
        XCTAssertEqual(day10?.dailyNotePath, "20-Memory/daily/2026-11-10.md")
        XCTAssertEqual(day11?.state, .distilled)
        XCTAssertEqual(day12?.state, .pending)

        // Verify recentBacklogDays picks up pending days prior to today (relative to clock date).
        let cal = Calendar.current
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: cal.startOfDay(for: Date()))!
        let twoDaysAgoKey = AIMemoryStore.localDateKey(from: twoDaysAgo, calendar: cal)
        let twoDaysAgoMs = Int64((twoDaysAgo.timeIntervalSince1970 * 1000).rounded()) + 60_000
        let recentPending = CanonicalSession(
            globalID: "n1:claude:recent-backlog",
            rawSessionID: "recent-backlog",
            nodeID: "n1",
            nodeName: "master",
            platform: "macos",
            tool: "claude",
            title: "Recent backlog session",
            startedAtMs: twoDaysAgoMs,
            updatedAtMs: twoDaysAgoMs,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: twoDaysAgoMs, userText: "Recent session waiting for day-by-day backfill", assistantText: "Detailed answer that exceeds forty characters", toolSummary: [])]
        )
        try sessStore.upsertSessions([recentPending])
        let backlog = memStore.recentBacklogDays(days: 7, vaultURL: vault, config: cfg, sessionStore: sessStore, calendar: cal)
        XCTAssertTrue(backlog.contains(where: { $0.dateKey == twoDaysAgoKey && $0.undistilledSessions == 1 }))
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

        // Skill & CLI installer status checks in isolated temp home
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        try AIMemorySkillInstaller.installAll(executablePath: "/Applications/PrismKit.app/Contents/MacOS/PrismKit", homeDirectory: fakeHome)
        XCTAssertTrue(AIMemorySkillInstaller.isCLIInstalled(homeDirectory: fakeHome))
        let overviews = AIMemorySkillInstaller.allSkillOverviews(homeDirectory: fakeHome)
        XCTAssertEqual(overviews.map(\.skillName), ["ai-session-digest"])
        let cliInfos = AIMemorySkillInstaller.cliStatuses(homeDirectory: fakeHome, version: "1.2.3")
        XCTAssertEqual(cliInfos.first(where: { $0.name == "prism-memory" })?.installed, true)
        XCTAssertEqual(cliInfos.first(where: { $0.name == "prism-memory" })?.version, "1.2.3")

        // Gateway inbox/update and runs routes
        let updateBody = try JSONSerialization.data(withJSONObject: ["id": "missing-id", "title": "New"])
        var updateReq = URLRequest(url: URL(string: "http://127.0.0.1:\(boundPort)/v1/memory/inbox/update")!)
        updateReq.httpMethod = "POST"
        updateReq.httpBody = updateBody
        updateReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let sem = DispatchSemaphore(value: 0)
        var updateStatus = 0
        URLSession.shared.dataTask(with: updateReq) { _, resp, _ in
            updateStatus = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 3)
        XCTAssertEqual(updateStatus, 404)

        out.removeAll()
        let runsCode = AIMemoryCLI.execute(
            args: ["runs", "--limit", "5", "--json"],
            config: memCfg,
            sessionConfig: sessCfg,
            store: memStore,
            useGateway: true,
            writeStdout: { out.append($0) },
            writeStderr: { err.append($0) }
        )
        XCTAssertEqual(runsCode, 0)
        XCTAssertTrue(out.joined().contains("\"runs\""))
    }

    func testACPConfigBackwardCompatibilityAndCommandResolution() throws {
        let root = try makeTempDir("acp-config")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)

        // Legacy config without transport/customACPCommand defaults to .cli
        let legacyJSON = Data(#"{"enabled":true,"vaultPath":"/tmp/v","agentRunnerPreset":"codex"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(AIMemoryConfig.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.agentRunnerTransport, .cli)
        XCTAssertEqual(decodedLegacy.customACPCommand, "")
        XCTAssertEqual(decodedLegacy.runnerDisplayLabel, "Codex")
        XCTAssertEqual(decodedLegacy.runnerRecordName, "codex")

        // Round-trip .acp + customACPCommand (including whitespace normalization)
        var acpCfg = AIMemoryConfig()
        acpCfg.agentRunnerPreset = .custom
        acpCfg.agentRunnerTransport = .acp
        acpCfg.customACPCommand = "  opencode acp --cwd {vault_path}  "
        let encoded = try JSONEncoder().encode(acpCfg)
        let decodedACP = try JSONDecoder().decode(AIMemoryConfig.self, from: encoded)
        XCTAssertEqual(decodedACP.agentRunnerTransport, .acp)
        XCTAssertEqual(decodedACP.customACPCommand, "opencode acp --cwd {vault_path}")
        XCTAssertEqual(decodedACP.runnerDisplayLabel, "\(AIMemoryRunnerPreset.custom.title) · ACP")
        XCTAssertEqual(decodedACP.runnerRecordName, "custom (acp)")

        // splitShellArguments handles quotes, spaces, and backslash escapes
        XCTAssertEqual(
            AIMemoryAgentRunner.splitShellArguments(#"/usr/bin/python3 '/tmp/my script.py' --flag "hello world" escaped\ arg"#),
            ["/usr/bin/python3", "/tmp/my script.py", "--flag", "hello world", "escaped arg"]
        )
        XCTAssertEqual(AIMemoryAgentRunner.splitShellArguments("   "), [])

        // commandPreview for CLI and ACP presets + custom
        var previewCfg = AIMemoryConfig()
        previewCfg.agentRunnerPreset = .agy
        previewCfg.agentRunnerTransport = .cli
        XCTAssertTrue(previewCfg.commandPreview(vaultDisplay: "~/Vault").contains("agy --dangerously-skip-permissions --add-dir ~/Vault"))
        previewCfg.agentRunnerTransport = .acp
        XCTAssertEqual(previewCfg.commandPreview(vaultDisplay: "~/Vault"), "agy acp --add-dir ~/Vault")
        previewCfg.agentRunnerPreset = .custom
        previewCfg.customACPCommand = ""
        XCTAssertEqual(previewCfg.commandPreview(vaultDisplay: "~/Vault"), AIMemoryRunnerPreset.custom.acpCommandHint)
        previewCfg.customACPCommand = "my-acp --root {vault_path}"
        XCTAssertEqual(previewCfg.commandPreview(vaultDisplay: "~/Vault"), "my-acp --root {vault_path}")

        // AIMemoryACPClient.resolveCommand for .custom: empty, missing binary, and valid executable
        var customCfg = AIMemoryConfig()
        customCfg.agentRunnerPreset = .custom
        customCfg.agentRunnerTransport = .acp
        customCfg.customACPCommand = "   "
        if case .failure(let err) = AIMemoryACPClient.resolveCommand(config: customCfg, vaultURL: vault) {
            XCTAssertEqual(err.code, 2)
        } else {
            XCTFail("Expected empty custom ACP command to fail")
        }

        customCfg.customACPCommand = "definitely-nonexistent-acp-bin-\(UUID().uuidString) --acp"
        if case .failure(let err) = AIMemoryACPClient.resolveCommand(config: customCfg, vaultURL: vault) {
            XCTAssertEqual(err.code, 127)
        } else {
            XCTFail("Expected missing ACP binary to fail with code 127")
        }

        let fakeBin = root.appendingPathComponent("fake-acp.sh")
        try write(fakeBin, "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)
        customCfg.customACPCommand = "'\(fakeBin.path)' --vault '{vault_path}' --flag"
        switch AIMemoryACPClient.resolveCommand(config: customCfg, vaultURL: vault) {
        case .success(let spec):
            XCTAssertEqual(spec.executable, fakeBin.path)
            XCTAssertEqual(spec.arguments, ["--vault", vault.path, "--flag"])
        case .failure(let err):
            XCTFail("Expected valid custom ACP binary to resolve, got: \(err)")
        }

        // Preset resolution matches binary availability on host
        for preset in [AIMemoryRunnerPreset.agy, .claude, .codex] {
            var presetCfg = AIMemoryConfig()
            presetCfg.agentRunnerPreset = preset
            presetCfg.agentRunnerTransport = .acp
            let resolved = AIMemoryACPClient.resolveCommand(config: presetCfg, vaultURL: vault)
            let expectedInstalled: Bool
            switch preset {
            case .agy:
                expectedInstalled = AIMemoryAgentRunner.resolveBinary("agy") != nil
            case .claude:
                expectedInstalled = AIMemoryAgentRunner.resolveBinary("claude-code-acp") != nil
                    || AIMemoryAgentRunner.resolveBinary("claude-agent-acp") != nil
            case .codex:
                expectedInstalled = AIMemoryAgentRunner.resolveBinary("codex-acp") != nil
            case .custom:
                expectedInstalled = false
            }
            if expectedInstalled {
                if case .success(let spec) = resolved {
                    XCTAssertFalse(spec.executable.isEmpty)
                    if preset == .agy {
                        XCTAssertEqual(spec.arguments, ["acp", "--add-dir", vault.path])
                    }
                } else {
                    XCTFail("Expected preset \(preset.rawValue) to resolve when binary is present")
                }
            } else {
                if case .failure(let err) = resolved {
                    XCTAssertEqual(err.code, 127)
                } else {
                    XCTFail("Expected preset \(preset.rawValue) to fail with code 127 when binary is absent")
                }
            }
        }
    }

    func testACPClientEndToEndMockServerAndRedLineGuard() throws {
        let root = try makeTempDir("acp-e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        let rawSource = vault.appendingPathComponent("00-Raw/source.md")
        let existingNote = vault.appendingPathComponent("10-Wiki/existing.md")
        let allowedOutput = vault.appendingPathComponent("10-Wiki/acp-generated.md")
        let escapedOutput = root.appendingPathComponent("escaped-outside-vault.md")
        let skillFile = vault.appendingPathComponent(".agents/skills/llm-wiki/SKILL.md")
        let traceURL = root.appendingPathComponent("acp-trace.json")

        try write(rawSource, "immutable raw content\n")
        try write(existingNote, "line1\nline2\nline3\nline4\n")
        try write(skillFile, """
        ---
        name: llm-wiki
        description: Mock skill for ACP test
        ---
        # Mock Skill
        ACP-SKILL-MARKER
        """)

        let mockServerScript = root.appendingPathComponent("mock_acp_server.py")
        let pythonSource = #"""
        #!/usr/bin/env python3
        import json
        import os
        import sys

        trace_path = sys.argv[1]

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
            sys.stdout.flush()

        def read_msg():
            line = sys.stdin.readline()
            if not line:
                return None
            return json.loads(line)

        def call_reverse(req_id, method, params):
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "method": method,
                "params": params,
            })
            return read_msg()

        trace = {
            "env": {
                "PRISM_TEST_EXTRA": os.environ.get("PRISM_TEST_EXTRA", ""),
                "PRISM_MEMORY_MODE": os.environ.get("PRISM_MEMORY_MODE", ""),
                "PRISM_MEMORY_VAULT": os.environ.get("PRISM_MEMORY_VAULT", ""),
                "PRISM_MEMORY_SKILL_NAME": os.environ.get("PRISM_MEMORY_SKILL_NAME", ""),
                "PRISM_MEMORY_SKILL_PATH": os.environ.get("PRISM_MEMORY_SKILL_PATH", ""),
            },
            "methods": [],
            "reverse": {},
        }

        while True:
            msg = read_msg()
            if msg is None:
                break
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}
            trace["methods"].append(method)

            if method == "initialize":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": 1,
                        "agentInfo": {
                            "name": "MockACPAgent",
                            "version": "1.2.3",
                        },
                    },
                })
            elif method == "session/new":
                trace["session_cwd"] = params.get("cwd", "")
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "sessionId": "mock-session-001",
                    },
                })
            elif method == "session/prompt":
                prompt_blocks = params.get("prompt") or []
                trace["prompt_text"] = prompt_blocks[0].get("text", "") if prompt_blocks else ""

                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "mock-session-001",
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": "Mock ACP chunk output."},
                        },
                    },
                })
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "mock-session-001",
                        "update": {
                            "sessionUpdate": "tool_call",
                            "title": "Edit Wiki Note",
                            "status": "running",
                        },
                    },
                })
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "mock-session-001",
                        "update": {
                            "sessionUpdate": "tool_call_update",
                            "title": "Edit Wiki Note",
                            "status": "completed",
                        },
                    },
                })

                # Reverse request 1: permission with integer id
                perm_int = call_reverse(101, "session/request_permission", {
                    "toolCall": {"title": "Write note"},
                    "options": [
                        {"optionId": "deny_once", "kind": "reject_once"},
                        {"optionId": "allow_once_opt", "kind": "allow_once"},
                    ],
                })
                trace["reverse"]["perm_int"] = perm_int

                # Reverse request 2: permission with string id
                perm_str = call_reverse("perm-str-202", "session/request_permission", {
                    "toolCall": {"title": "Read note"},
                    "options": [
                        {"optionId": "allow_always_opt", "kind": "allow_always"},
                    ],
                })
                trace["reverse"]["perm_str"] = perm_str

                # Reverse request 3: fs/read_text_file with line & limit
                read_resp = call_reverse(103, "fs/read_text_file", {
                    "path": "10-Wiki/existing.md",
                    "line": 2,
                    "limit": 2,
                })
                trace["reverse"]["read"] = read_resp

                # Reverse request 4: fs/write_text_file allowed inside Vault
                write_ok = call_reverse(104, "fs/write_text_file", {
                    "path": "10-Wiki/acp-generated.md",
                    "content": "# Generated\nWritten via ACP\n",
                })
                trace["reverse"]["write_ok"] = write_ok

                # Reverse request 5: fs/write_text_file to existing 00-Raw/source.md (must fail -32003)
                write_raw = call_reverse(105, "fs/write_text_file", {
                    "path": "00-Raw/source.md",
                    "content": "tampered content",
                })
                trace["reverse"]["write_raw"] = write_raw

                # Reverse request 6: fs/write_text_file outside Vault (must fail -32003)
                write_outside = call_reverse(106, "fs/write_text_file", {
                    "path": "../escaped-outside-vault.md",
                    "content": "escaped",
                })
                trace["reverse"]["write_outside"] = write_outside

                # Reverse request 7: unknown method (must fail -32601)
                unknown_resp = call_reverse("unk-107", "prism/unknown_method", {})
                trace["reverse"]["unknown"] = unknown_resp

                with open(trace_path, "w", encoding="utf-8") as f:
                    json.dump(trace, f, ensure_ascii=False)

                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "stopReason": "end_turn",
                    },
                })
        """#
        try write(mockServerScript, pythonSource)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockServerScript.path)

        var cfg = AIMemoryConfig()
        cfg.vaultPath = vault.path
        cfg.agentRunnerPreset = .custom
        cfg.agentRunnerTransport = .acp
        cfg.customACPCommand = "'\(mockServerScript.path)' '\(traceURL.path)'"

        // 1. Test ACP handshake via testConnection
        switch AIMemoryACPClient.testConnection(config: cfg, vaultURL: vault, timeoutSec: 8) {
        case .success(let info):
            XCTAssertEqual(info.protocolVersion, 1)
            XCTAssertEqual(info.agentName, "MockACPAgent")
            XCTAssertEqual(info.agentVersion, "1.2.3")
        case .failure(let err):
            XCTFail("ACP testConnection failed: \(err)")
        }

        // 2. Test generic taskKind run via AIMemoryAgentRunner.run(config:taskKind:...)
        let runner = AIMemoryAgentRunner()
        let capturedChunks = Locked<[String]>([])
        let fixCode = runner.run(
            config: cfg,
            taskKind: .fixBrokenLinks,
            vaultURL: vault,
            prompt: "Fix broken links test prompt",
            extraEnv: ["PRISM_TEST_EXTRA": "extra-env-value"],
            onOutput: { chunk in
                capturedChunks.update { $0.append(chunk) }
            }
        )
        XCTAssertEqual(fixCode, 0)

        let combinedOutput = capturedChunks.get().joined()
        XCTAssertTrue(combinedOutput.contains("Mock ACP chunk output."), "output: \(combinedOutput)")
        XCTAssertTrue(combinedOutput.contains("[tool] Edit Wiki Note (running)"), "output: \(combinedOutput)")
        XCTAssertTrue(combinedOutput.contains("[tool] Edit Wiki Note -> completed"), "output: \(combinedOutput)")
        XCTAssertTrue(combinedOutput.contains("Blocked write to read-only 00-Raw/"), "output: \(combinedOutput)")

        // Verify allowed file written and protected/outside files untouched
        XCTAssertEqual(try String(contentsOf: allowedOutput, encoding: .utf8), "# Generated\nWritten via ACP\n")
        XCTAssertEqual(try String(contentsOf: rawSource, encoding: .utf8), "immutable raw content\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedOutput.path))

        // Inspect trace JSON recorded by mock ACP server
        let traceData = try Data(contentsOf: traceURL)
        let trace = try XCTUnwrap(JSONSerialization.jsonObject(with: traceData) as? [String: Any])
        let envMap = try XCTUnwrap(trace["env"] as? [String: String])
        XCTAssertEqual(envMap["PRISM_TEST_EXTRA"], "extra-env-value")
        XCTAssertEqual(envMap["PRISM_MEMORY_MODE"], AIMemoryAgentTaskKind.fixBrokenLinks.rawValue)
        XCTAssertEqual(envMap["PRISM_MEMORY_VAULT"], vault.path)

        let reverse = try XCTUnwrap(trace["reverse"] as? [String: Any])

        // Integer id preserved
        let permInt = try XCTUnwrap(reverse["perm_int"] as? [String: Any])
        XCTAssertEqual(permInt["id"] as? Int, 101)
        let permIntOutcome = (permInt["result"] as? [String: Any])?["outcome"] as? [String: Any]
        XCTAssertEqual(permIntOutcome?["optionId"] as? String, "allow_once_opt")

        // String id preserved
        let permStr = try XCTUnwrap(reverse["perm_str"] as? [String: Any])
        XCTAssertEqual(permStr["id"] as? String, "perm-str-202")
        let permStrOutcome = (permStr["result"] as? [String: Any])?["outcome"] as? [String: Any]
        XCTAssertEqual(permStrOutcome?["optionId"] as? String, "allow_always_opt")

        // Read slice
        let readResp = try XCTUnwrap(reverse["read"] as? [String: Any])
        XCTAssertEqual((readResp["result"] as? [String: Any])?["content"] as? String, "line2\nline3")

        // Write allowed succeeded
        let writeOK = try XCTUnwrap(reverse["write_ok"] as? [String: Any])
        XCTAssertNotNil(writeOK["result"])
        XCTAssertNil(writeOK["error"])

        // Write to existing 00-Raw/source.md rejected with -32003
        let writeRaw = try XCTUnwrap(reverse["write_raw"] as? [String: Any])
        XCTAssertEqual((writeRaw["error"] as? [String: Any])?["code"] as? Int, -32003)

        // Write outside vault rejected with -32003
        let writeOutside = try XCTUnwrap(reverse["write_outside"] as? [String: Any])
        XCTAssertEqual((writeOutside["error"] as? [String: Any])?["code"] as? Int, -32003)

        // Unknown method rejected with -32601 and string id preserved
        let unknownResp = try XCTUnwrap(reverse["unknown"] as? [String: Any])
        XCTAssertEqual(unknownResp["id"] as? String, "unk-107")
        XCTAssertEqual((unknownResp["error"] as? [String: Any])?["code"] as? Int, -32601)

        // 3. Test weekly: false distill path via ACP + activeSkill env propagation
        try? FileManager.default.removeItem(at: traceURL)
        capturedChunks.set([])
        let distillCode = runner.run(
            config: cfg,
            weekly: false,
            vaultURL: vault,
            bundleMarkdown: "# Daily Bundle\nACP distill test content",
            onOutput: { chunk in
                capturedChunks.update { $0.append(chunk) }
            }
        )
        XCTAssertEqual(distillCode, 0)
        let distillOutput = capturedChunks.get().joined()
        XCTAssertTrue(distillOutput.contains("Mock ACP chunk output."))

        let distillTraceData = try Data(contentsOf: traceURL)
        let distillTrace = try XCTUnwrap(JSONSerialization.jsonObject(with: distillTraceData) as? [String: Any])
        let distillEnv = try XCTUnwrap(distillTrace["env"] as? [String: String])
        XCTAssertEqual(distillEnv["PRISM_MEMORY_MODE"], "daily")
        XCTAssertEqual(distillEnv["PRISM_MEMORY_SKILL_NAME"], "llm-wiki")
        XCTAssertEqual(
            URL(fileURLWithPath: distillEnv["PRISM_MEMORY_SKILL_PATH"] ?? "").resolvingSymlinksInPath().path,
            skillFile.resolvingSymlinksInPath().path
        )
        let sentPrompt = distillTrace["prompt_text"] as? String ?? ""
        XCTAssertTrue(sentPrompt.contains("ACP-SKILL-MARKER"))
        XCTAssertTrue(sentPrompt.contains("ACP distill test content"))
    }

    func testBrokenLinksAndGuardrailFixPromptBuilders() {
        let issues = [
            AIMemoryLintIssue(
                id: "broken-1",
                category: "broken_link",
                severity: "error",
                path: "10-Wiki/concepts/search.md",
                message: "Broken wikilink",
                detail: "[[10-Wiki/concepts/sqlite-fts5]] -> target not found"
            ),
            AIMemoryLintIssue(
                id: "broken-2",
                category: "broken_link",
                severity: "error",
                path: "20-Memory/decisions.md",
                message: "Broken link [[20-Memory/old-adr]]",
                detail: ""
            ),
        ]
        let existingNotes: [(path: String, title: String)] = [
            ("10-Wiki/concepts/fts5-search.md", "SQLite FTS5 Search"),
            ("20-Memory/adr-001.md", "ADR 001 Architecture"),
            ("10-Wiki/misc/unrelated.md", "Unrelated Topic"),
        ]

        let brokenWithHot = AIMemoryAgentRunner.buildBrokenLinksFixPrompt(
            vaultPath: "/tmp/test-vault",
            issues: issues,
            existingNotes: existingNotes,
            hotOverLimit: (lines: 67, max: 50)
        )
        XCTAssertTrue(brokenWithHot.contains("/tmp/test-vault"))
        XCTAssertTrue(brokenWithHot.contains("10-Wiki/concepts/search.md"))
        XCTAssertTrue(brokenWithHot.contains("[[10-Wiki/concepts/sqlite-fts5]] -> target not found"))
        XCTAssertTrue(brokenWithHot.contains("20-Memory/decisions.md"))
        XCTAssertTrue(brokenWithHot.contains("Broken link [[20-Memory/old-adr]]"))
        XCTAssertTrue(brokenWithHot.contains("10-Wiki/concepts/fts5-search.md"))
        XCTAssertTrue(brokenWithHot.contains("SQLite FTS5 Search"))
        XCTAssertTrue(brokenWithHot.contains("reviewed: true"))
        XCTAssertTrue(brokenWithHot.contains("00-Raw/"))
        XCTAssertTrue(brokenWithHot.contains("67"))
        XCTAssertTrue(brokenWithHot.contains("50"))
        XCTAssertTrue(brokenWithHot.contains("prism-memory lint --json"))
        XCTAssertTrue(brokenWithHot.contains("prism-memory verify-vault --json"))

        let brokenWithoutHot = AIMemoryAgentRunner.buildBrokenLinksFixPrompt(
            vaultPath: "/tmp/test-vault",
            issues: issues,
            existingNotes: existingNotes,
            hotOverLimit: nil
        )
        XCTAssertFalse(brokenWithoutHot.contains("67"))

        // Guardrail fix prompt
        let verifyReport = AIMemoryVerifyReport(
            ok: true,
            passed: false,
            vaultPath: "/tmp/test-vault",
            hotLineCount: 64,
            hotMaxLines: 50,
            changedFiles: ["00-Raw/paper.md", "10-Wiki/locked.md", "20-Memory/hot.md"],
            violations: [
                AIMemoryVerifyViolation(rule: "raw_readonly", path: "00-Raw/paper.md", message: "Modified read-only raw file"),
                AIMemoryVerifyViolation(rule: "reviewed_append_only", path: "10-Wiki/locked.md", message: "Deleted verified line"),
                AIMemoryVerifyViolation(rule: "hot_line_limit", path: "20-Memory/hot.md", message: "64 lines exceeds limit 50"),
            ]
        )
        let statusShort = " M 00-Raw/paper.md\n M 10-Wiki/locked.md\n M 20-Memory/hot.md"
        let diffExcerpt = "diff --git a/00-Raw/paper.md b/00-Raw/paper.md\n-immutable\n+tampered"

        let guardrailPrompt = AIMemoryAgentRunner.buildGuardrailFixPrompt(
            vaultPath: "/tmp/test-vault",
            verifyReport: verifyReport,
            statusShort: statusShort,
            diffExcerpt: diffExcerpt
        )
        XCTAssertTrue(guardrailPrompt.contains("/tmp/test-vault"))
        XCTAssertTrue(guardrailPrompt.contains("raw_readonly"))
        XCTAssertTrue(guardrailPrompt.contains("00-Raw/paper.md"))
        XCTAssertTrue(guardrailPrompt.contains("reviewed_append_only"))
        XCTAssertTrue(guardrailPrompt.contains("10-Wiki/locked.md"))
        XCTAssertTrue(guardrailPrompt.contains("hot_line_limit"))
        XCTAssertTrue(guardrailPrompt.contains("20-Memory/hot.md"))
        XCTAssertTrue(guardrailPrompt.contains("64"))
        XCTAssertTrue(guardrailPrompt.contains("50"))
        XCTAssertTrue(guardrailPrompt.contains(statusShort.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertTrue(guardrailPrompt.contains(diffExcerpt))
        XCTAssertTrue(guardrailPrompt.contains("prism-memory verify-vault --json"))

        // Very large diff excerpt is bounded (12,000 char cap)
        let hugeDiff = String(repeating: "+diff-line\n", count: 2_500)
        let boundedPrompt = AIMemoryAgentRunner.buildGuardrailFixPrompt(
            vaultPath: "/tmp/test-vault",
            verifyReport: verifyReport,
            statusShort: statusShort,
            diffExcerpt: hugeDiff
        )
        XCTAssertLessThan(boundedPrompt.count, hugeDiff.count)
    }

    func testBuildLintIssuesFixPromptAllSevenCategories() {
        XCTAssertEqual(AIMemoryAgentTaskKind.fixLintIssues.rawValue, "fix_lint_issues")
        XCTAssertTrue(AIMemoryAgentTaskKind.fixBrokenLinks.isHealthFixTask)
        XCTAssertTrue(AIMemoryAgentTaskKind.fixGuardrails.isHealthFixTask)
        XCTAssertTrue(AIMemoryAgentTaskKind.fixLintIssues.isHealthFixTask)
        XCTAssertFalse(AIMemoryAgentTaskKind.daily.isHealthFixTask)
        XCTAssertFalse(AIMemoryAgentTaskKind.weekly.isHealthFixTask)
        XCTAssertEqual(
            Set(AIMemoryLintFixCategory.allCases.map(\.rawValue)),
            Set([
                "broken_link",
                "hot_over_limit",
                "unprocessed_raw",
                "unindexed_wiki",
                "orphan_note",
                "missing_frontmatter",
                "low_confidence",
            ])
        )

        let issues = [
            AIMemoryLintIssue(
                id: "1",
                category: AIMemoryLintFixCategory.brokenLink.rawValue,
                severity: "error",
                path: "10-Wiki/concepts/search.md",
                message: "Broken wikilink",
                detail: "[[10-Wiki/concepts/missing-fts]]"
            ),
            AIMemoryLintIssue(
                id: "2",
                category: AIMemoryLintFixCategory.hotOverLimit.rawValue,
                severity: "error",
                path: "20-Memory/hot.md",
                message: "hot.md has 68 lines (limit 50)",
                detail: ""
            ),
            AIMemoryLintIssue(
                id: "3",
                category: AIMemoryLintFixCategory.unprocessedRaw.rawValue,
                severity: "warning",
                path: "00-Raw/clippings/new-paper.md",
                message: "Unprocessed raw note",
                detail: ""
            ),
            AIMemoryLintIssue(
                id: "4",
                category: AIMemoryLintFixCategory.unindexedWiki.rawValue,
                severity: "warning",
                path: "10-Wiki/concepts/unindexed-concept.md",
                message: "Missing from index.md",
                detail: ""
            ),
            AIMemoryLintIssue(
                id: "5",
                category: AIMemoryLintFixCategory.orphanNote.rawValue,
                severity: "warning",
                path: "10-Wiki/concepts/lonely-note.md",
                message: "No incoming wikilinks",
                detail: ""
            ),
            AIMemoryLintIssue(
                id: "6",
                category: AIMemoryLintFixCategory.missingFrontmatter.rawValue,
                severity: "warning",
                path: "10-Wiki/concepts/no-frontmatter.md",
                message: "Missing frontmatter keys: tags, sources",
                detail: ""
            ),
            AIMemoryLintIssue(
                id: "7",
                category: AIMemoryLintFixCategory.lowConfidence.rawValue,
                severity: "warning",
                path: "10-Wiki/concepts/tentative.md",
                message: "Low confidence claim",
                detail: ""
            ),
        ]
        let existingNotes: [(path: String, title: String)] = [
            ("10-Wiki/concepts/fts5-search.md", "FTS5 Search"),
            ("10-Wiki/overview.md", "Knowledge Overview"),
        ]

        let prompt = AIMemoryAgentRunner.buildLintIssuesFixPrompt(
            vaultPath: "/tmp/wave2-vault",
            issues: issues,
            existingNotes: existingNotes,
            hotMaxLines: 50
        )

        // Vault path & all 7 issue paths/details
        XCTAssertTrue(prompt.contains("/tmp/wave2-vault"))
        XCTAssertTrue(prompt.contains("10-Wiki/concepts/search.md"))
        XCTAssertTrue(prompt.contains("[[10-Wiki/concepts/missing-fts]]"))
        XCTAssertTrue(prompt.contains("20-Memory/hot.md"))
        XCTAssertTrue(prompt.contains("00-Raw/clippings/new-paper.md"))
        XCTAssertTrue(prompt.contains("10-Wiki/concepts/unindexed-concept.md"))
        XCTAssertTrue(prompt.contains("10-Wiki/concepts/lonely-note.md"))
        XCTAssertTrue(prompt.contains("10-Wiki/concepts/no-frontmatter.md"))
        XCTAssertTrue(prompt.contains("10-Wiki/concepts/tentative.md"))

        // Candidate existing notes
        XCTAssertTrue(prompt.contains("10-Wiki/concepts/fts5-search.md"))
        XCTAssertTrue(prompt.contains("FTS5 Search"))

        // Category & red-line guidance
        XCTAssertTrue(prompt.contains("00-Raw/"))
        XCTAssertTrue(prompt.contains("reviewed: true"))
        XCTAssertTrue(prompt.contains("log.md"))
        XCTAssertTrue(prompt.contains("index.md"))
        XCTAssertTrue(prompt.contains("10-Wiki/sources/"))
        XCTAssertTrue(prompt.contains("50"))
        XCTAssertTrue(prompt.contains("confidence"))
        XCTAssertTrue(prompt.contains("prism-memory lint --json"))
        XCTAssertTrue(prompt.contains("prism-memory verify-vault --json"))
    }

    func testSilentFailureDetectionAndACPRefusalExitCode() throws {
        let root = try makeTempDir("silent-fail")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)

        // 1. Unit-test detectSilentFailureReason(in:)
        XCTAssertNil(AIMemoryAgentRunner.detectSilentFailureReason(in: "All guardrails fixed cleanly.\n"))
        XCTAssertNotNil(AIMemoryAgentRunner.detectSilentFailureReason(
            in: #"agy: no output produced — a tool required the "read_file" permission that headless mode cannot prompt for, so it was auto-denied."#
        ))
        XCTAssertNotNil(AIMemoryAgentRunner.detectSilentFailureReason(in: "ERROR: NO OUTPUT PRODUCED"))
        XCTAssertNotNil(AIMemoryAgentRunner.detectSilentFailureReason(in: "Headless Mode Cannot Prompt For tool approval"))
        XCTAssertNotNil(AIMemoryAgentRunner.detectSilentFailureReason(in: "request failed; so it was auto-denied"))

        // 2. CLI mock script prints headless permission denial and exits 0 -> runner must return exit code 2
        let cliMock = root.appendingPathComponent("silent_fail_cli.sh")
        try write(cliMock, """
        #!/bin/sh
        echo 'agy: no output produced — a tool required the "read_file" permission that headless mode cannot prompt for, so it was auto-denied.'
        exit 0
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliMock.path)

        var cliCfg = AIMemoryConfig()
        cliCfg.vaultPath = vault.path
        cliCfg.agentRunnerPreset = .custom
        cliCfg.agentRunnerTransport = .cli
        cliCfg.customRunnerCommand = "'\(cliMock.path)'"

        let runner = AIMemoryAgentRunner()
        let cliChunks = Locked<[String]>([])
        let cliCode = runner.run(
            config: cliCfg,
            taskKind: .fixGuardrails,
            vaultURL: vault,
            prompt: "Repair guardrails",
            onOutput: { chunk in cliChunks.update { $0.append(chunk) } }
        )
        XCTAssertEqual(cliCode, 2)
        let cliOutput = cliChunks.get().joined()
        XCTAssertTrue(cliOutput.lowercased().contains("silent failure"), "output: \(cliOutput)")

        // 3. ACP mock server returning stopReason: "refusal" -> exit 1, and "cancelled" -> exit 130
        let acpMock = root.appendingPathComponent("refusal_acp_server.py")
        let acpScript = #"""
        #!/usr/bin/env python3
        import json
        import sys

        stop_reason = sys.argv[1]

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\n")
            sys.stdout.flush()

        for line in sys.stdin:
            if not line.strip():
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if method == "initialize":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": 1,
                        "agentInfo": {"name": "RefusalMock", "version": "1.0"},
                    },
                })
            elif method == "session/new":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"sessionId": "refusal-sess-1"},
                })
            elif method == "session/prompt":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"stopReason": stop_reason},
                })
        """#
        try write(acpMock, acpScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: acpMock.path)

        var acpCfg = AIMemoryConfig()
        acpCfg.vaultPath = vault.path
        acpCfg.agentRunnerPreset = .custom
        acpCfg.agentRunnerTransport = .acp
        acpCfg.customACPCommand = "'\(acpMock.path)' refusal"

        let refusalCode = runner.run(
            config: acpCfg,
            taskKind: .fixGuardrails,
            vaultURL: vault,
            prompt: "Repair guardrails",
            onOutput: { _ in }
        )
        XCTAssertEqual(refusalCode, 1)

        acpCfg.customACPCommand = "'\(acpMock.path)' cancelled"
        let cancelledCode = runner.run(
            config: acpCfg,
            taskKind: .fixGuardrails,
            vaultURL: vault,
            prompt: "Repair guardrails",
            onOutput: { _ in }
        )
        XCTAssertEqual(cancelledCode, 130)
    }

    func testRunnerModelAndThinkingConfigAndCLIArguments() throws {
        let root = try makeTempDir("runner-model-thinking")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)

        // 1. Legacy JSON without model/thinking fields decodes cleanly to defaults
        let legacyJSON = Data(#"{"enabled":true,"vaultPath":"/tmp/v","agentRunnerPreset":"claude"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(AIMemoryConfig.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.agentModel, "")
        XCTAssertEqual(decodedLegacy.agentThinkingLevel, .auto)
        XCTAssertEqual(decodedLegacy.runnerDisplayLabel, "Claude Code")
        XCTAssertEqual(decodedLegacy.runnerRecordName, "claude")

        // 2. Per-preset isolation
        var cfg = AIMemoryConfig()
        cfg.agentRunnerPreset = .claude
        cfg.agentModel = "  sonnet  "
        cfg.agentThinkingLevel = .high
        XCTAssertEqual(cfg.agentModel, "sonnet")
        XCTAssertEqual(cfg.agentThinkingLevel, .high)

        cfg.agentRunnerPreset = .codex
        XCTAssertEqual(cfg.agentModel, "")
        XCTAssertEqual(cfg.agentThinkingLevel, .auto)
        cfg.agentModel = "gpt-5.4"
        cfg.agentThinkingLevel = .xhigh

        cfg.agentRunnerPreset = .claude
        XCTAssertEqual(cfg.agentModel, "sonnet")
        XCTAssertEqual(cfg.agentThinkingLevel, .high)

        cfg.agentRunnerPreset = .codex
        XCTAssertEqual(cfg.agentModel, "gpt-5.4")
        XCTAssertEqual(cfg.agentThinkingLevel, .xhigh)

        // 3. Normalization & clamping + round-trip JSON encode/decode
        let rawJSON = Data(#"{"agentRunnerPreset":"codex","runnerModelsByPreset":{"claude":"  opus  ","codex":"  gpt-5.4 ","empty":"   "},"runnerThinkingByPreset":{"claude":"none","codex":"max","agy":"none"}}"#.utf8)
        var decodedNorm = try JSONDecoder().decode(AIMemoryConfig.self, from: rawJSON)
        XCTAssertEqual(decodedNorm.runnerModelsByPreset, ["claude": "opus", "codex": "gpt-5.4"])
        XCTAssertEqual(decodedNorm.runnerThinkingByPreset["codex"], .xhigh)
        XCTAssertNil(decodedNorm.runnerThinkingByPreset["claude"])
        XCTAssertEqual(decodedNorm.runnerThinkingByPreset["agy"], AIMemoryThinkingLevel.none)

        let roundTripped = try JSONDecoder().decode(AIMemoryConfig.self, from: JSONEncoder().encode(decodedNorm))
        XCTAssertEqual(roundTripped.runnerModelsByPreset, decodedNorm.runnerModelsByPreset)
        XCTAssertEqual(roundTripped.runnerThinkingByPreset, decodedNorm.runnerThinkingByPreset)

        // Setting .codex to .max clamps to .xhigh; setting .claude to .none clamps to .auto
        decodedNorm.agentRunnerPreset = .codex
        decodedNorm.agentThinkingLevel = .max
        XCTAssertEqual(decodedNorm.agentThinkingLevel, .xhigh)
        decodedNorm.agentRunnerPreset = .claude
        decodedNorm.agentThinkingLevel = .none
        XCTAssertEqual(decodedNorm.agentThinkingLevel, .auto)

        // 4. Display labels, record names, and command previews
        var preview = AIMemoryConfig()
        preview.agentRunnerTransport = .cli
        preview.agentRunnerPreset = .claude
        preview.agentModel = "sonnet"
        preview.agentThinkingLevel = .high
        XCTAssertEqual(preview.runnerDisplayLabel, "Claude Code · sonnet · High")
        XCTAssertEqual(preview.runnerRecordName, "claude [sonnet, high]")
        XCTAssertEqual(preview.commandPreview(vaultDisplay: "~/Vault"), "claude --model sonnet --effort high -p - --add-dir ~/Vault")

        preview.agentRunnerTransport = .acp
        XCTAssertEqual(preview.runnerDisplayLabel, "Claude Code · ACP · sonnet · High")
        XCTAssertEqual(preview.runnerRecordName, "claude (acp) [sonnet, high]")
        XCTAssertEqual(preview.commandPreview(vaultDisplay: "~/Vault"), "claude-code-acp  [session: model=sonnet, thought_level=high]")

        preview.agentRunnerTransport = .cli
        preview.agentRunnerPreset = .codex
        preview.agentModel = "gpt-5.4"
        preview.agentThinkingLevel = .xhigh
        XCTAssertEqual(preview.commandPreview(vaultDisplay: "~/Vault"), "codex exec --model gpt-5.4 -c 'model_reasoning_effort=\"xhigh\"' -C ~/Vault -")

        preview.agentRunnerPreset = .agy
        preview.agentModel = "gemini-2.5-pro"
        preview.agentThinkingLevel = .none
        XCTAssertEqual(preview.commandPreview(vaultDisplay: "~/Vault"), "agy --dangerously-skip-permissions --add-dir ~/Vault --model gemini-2.5-pro --effort none -p \"<prompt>\"")

        preview.agentRunnerPreset = .custom
        preview.agentModel = "custom-m"
        preview.agentThinkingLevel = .medium
        preview.customRunnerCommand = "my-agent --model {model} --effort {thinking_level} --vault {vault_path} --prompt {prompt_file}"
        XCTAssertEqual(preview.commandPreview(vaultDisplay: "~/Vault"), "my-agent --model custom-m --effort medium --vault {vault_path} --prompt {prompt_file}")

        preview.agentRunnerTransport = .acp
        preview.customACPCommand = "opencode acp --model {model}"
        XCTAssertEqual(preview.commandPreview(vaultDisplay: "~/Vault"), "opencode acp --model custom-m  [session: thought_level=medium]")

        // 5. buildCLIArguments across presets
        XCTAssertEqual(
            AIMemoryAgentRunner.buildCLIArguments(preset: .claude, vaultPath: "/v", taskKind: .daily, model: "", thinkingLevel: .auto),
            ["-p", "-", "--add-dir", "/v"]
        )
        XCTAssertEqual(
            AIMemoryAgentRunner.buildCLIArguments(preset: .claude, vaultPath: "/v", taskKind: .daily, model: "sonnet", thinkingLevel: .high),
            ["--model", "sonnet", "--effort", "high", "-p", "-", "--add-dir", "/v"]
        )
        XCTAssertEqual(
            AIMemoryAgentRunner.buildCLIArguments(preset: .codex, vaultPath: "/v", taskKind: .daily, model: "gpt-5.4", thinkingLevel: .xhigh),
            ["exec", "--model", "gpt-5.4", "-c", "model_reasoning_effort=\"xhigh\"", "-C", "/v", "-"]
        )
        let agyArgs = AIMemoryAgentRunner.buildCLIArguments(preset: .agy, vaultPath: "/v", taskKind: .daily, model: "gemini-2.5-pro", thinkingLevel: .none)
        let pIndex = try XCTUnwrap(agyArgs.firstIndex(of: "-p"))
        let modelIndex = try XCTUnwrap(agyArgs.firstIndex(of: "--model"))
        let effortIndex = try XCTUnwrap(agyArgs.firstIndex(of: "--effort"))
        XCTAssertLessThan(modelIndex, pIndex)
        XCTAssertLessThan(effortIndex, pIndex)
        XCTAssertEqual(agyArgs[modelIndex + 1], "gemini-2.5-pro")
        XCTAssertEqual(agyArgs[effortIndex + 1], "none")

        // 6. renderCustomCommand placeholder expansion & escaping
        let rendered = AIMemoryAgentRunner.renderCustomCommand(
            template: "run --prompt {prompt_file} --vault {vault_path} --model {model} --effort {thinking_level}",
            promptPath: "/tmp/p'1.md",
            vaultPath: "/tmp/my vault",
            model: "sonnet[1m]",
            thinkingLevel: .max
        )
        XCTAssertEqual(
            rendered,
            "run --prompt '/tmp/p'\\''1.md' --vault '/tmp/my vault' --model 'sonnet[1m]' --effort 'max'"
        )

        // 7. ACP resolveCommand expands placeholders and drops bare empty tokens
        let fakeBin = root.appendingPathComponent("fake-acp-vars.sh")
        try write(fakeBin, "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)
        var acpResolveCfg = AIMemoryConfig()
        acpResolveCfg.agentRunnerPreset = .custom
        acpResolveCfg.agentRunnerTransport = .acp
        acpResolveCfg.customACPCommand = "'\(fakeBin.path)' --vault '{vault_path}' {model} {thinking_level}"
        if case .success(let spec) = AIMemoryACPClient.resolveCommand(config: acpResolveCfg, vaultURL: vault) {
            XCTAssertEqual(spec.arguments, ["--vault", vault.path])
        } else {
            XCTFail("Expected fake ACP binary to resolve")
        }
        acpResolveCfg.agentModel = "claude-sonnet"
        acpResolveCfg.agentThinkingLevel = .high
        if case .success(let spec) = AIMemoryACPClient.resolveCommand(config: acpResolveCfg, vaultURL: vault) {
            XCTAssertEqual(spec.arguments, ["--vault", vault.path, "claude-sonnet", "high"])
        } else {
            XCTFail("Expected fake ACP binary with model/thinking to resolve")
        }
    }

    func testCustomCLIAndACPModelThinkingExecution() throws {
        let root = try makeTempDir("runner-model-exec")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)

        let runner = AIMemoryAgentRunner()

        // 1. Custom CLI script receives env vars and substituted {model} / {thinking_level}
        let cliTraceURL = root.appendingPathComponent("cli_trace.json")
        let cliScript = root.appendingPathComponent("cli_model_mock.py")
        let cliPython = #"""
        #!/usr/bin/env python3
        import json, os, sys
        with open(sys.argv[1], "w", encoding="utf-8") as f:
            json.dump({
                "args": sys.argv[2:],
                "env_model": os.environ.get("PRISM_MEMORY_MODEL", ""),
                "env_thinking": os.environ.get("PRISM_MEMORY_THINKING_LEVEL", ""),
            }, f)
        print("CLI model mock ok")
        """#
        try write(cliScript, cliPython)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliScript.path)

        var cliCfg = AIMemoryConfig()
        cliCfg.vaultPath = vault.path
        cliCfg.agentRunnerPreset = .custom
        cliCfg.agentRunnerTransport = .cli
        cliCfg.agentModel = "sonnet"
        cliCfg.agentThinkingLevel = .high
        cliCfg.customRunnerCommand = "'\(cliScript.path)' '\(cliTraceURL.path)' --model {model} --effort {thinking_level}"

        let cliCode = runner.run(
            config: cliCfg,
            taskKind: .daily,
            vaultURL: vault,
            prompt: "Test prompt",
            onOutput: { _ in }
        )
        XCTAssertEqual(cliCode, 0)
        let cliTrace = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cliTraceURL)) as? [String: Any])
        XCTAssertEqual(cliTrace["args"] as? [String], ["--model", "sonnet", "--effort", "high"])
        XCTAssertEqual(cliTrace["env_model"] as? String, "sonnet")
        XCTAssertEqual(cliTrace["env_thinking"] as? String, "high")

        // 2. Modern ACP server with configOptions (cascading thought_level after model change)
        let acpTraceURL = root.appendingPathComponent("acp_modern_trace.json")
        let acpModern = root.appendingPathComponent("acp_modern_mock.py")
        let acpModernPy = #"""
        #!/usr/bin/env python3
        import json, os, sys
        trace_path = sys.argv[1]
        trace = {
            "env_model": os.environ.get("PRISM_MEMORY_MODEL", ""),
            "env_thinking": os.environ.get("PRISM_MEMORY_THINKING_LEVEL", ""),
            "calls": [],
        }
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\n")
            sys.stdout.flush()
        for line in sys.stdin:
            if not line.strip():
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}
            trace["calls"].append({"method": method, "params": params})
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentInfo": {"name": "ModernMock", "version": "2.0"}}})
            elif method == "session/new":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "sessionId": "modern-sess-1",
                        "configOptions": [
                            {
                                "id": "model_cfg",
                                "category": "model",
                                "options": [
                                    {"group": "Recommended", "options": [{"value": "gemini-2.5-pro", "name": "Gemini 2.5 Pro"}]},
                                ],
                            },
                            {
                                "id": "old_effort",
                                "category": "thought_level",
                                "options": [{"value": "low", "name": "Low"}],
                            },
                        ],
                    },
                })
            elif method == "session/set_config_option":
                if params.get("configId") == "model_cfg":
                    send({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "configOptions": [
                                {
                                    "id": "model_cfg",
                                    "category": "model",
                                    "options": [{"value": "gemini-2.5-pro", "name": "Gemini 2.5 Pro"}],
                                },
                                {
                                    "id": "reasoning_depth",
                                    "category": "thought_level",
                                    "options": [
                                        {"value": "low", "name": "Low"},
                                        {"value": "extra_high", "name": "Extra High"},
                                    ],
                                },
                            ],
                        },
                    })
                else:
                    send({"jsonrpc": "2.0", "id": req_id, "result": {}})
            elif method == "session/prompt":
                with open(trace_path, "w", encoding="utf-8") as f:
                    json.dump(trace, f)
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        """#
        try write(acpModern, acpModernPy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: acpModern.path)

        var acpModernCfg = AIMemoryConfig()
        acpModernCfg.vaultPath = vault.path
        acpModernCfg.agentRunnerPreset = .custom
        acpModernCfg.agentRunnerTransport = .acp
        acpModernCfg.agentModel = "Gemini 2.5 Pro"
        acpModernCfg.agentThinkingLevel = .xhigh
        acpModernCfg.customACPCommand = "'\(acpModern.path)' '\(acpTraceURL.path)'"

        let modernCode = runner.run(
            config: acpModernCfg,
            taskKind: .daily,
            vaultURL: vault,
            prompt: "Test modern ACP",
            onOutput: { _ in }
        )
        XCTAssertEqual(modernCode, 0)
        let modernTrace = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: acpTraceURL)) as? [String: Any])
        XCTAssertEqual(modernTrace["env_model"] as? String, "Gemini 2.5 Pro")
        XCTAssertEqual(modernTrace["env_thinking"] as? String, "xhigh")
        let modernCalls = try XCTUnwrap(modernTrace["calls"] as? [[String: Any]])
        let setConfigCalls = modernCalls.filter { ($0["method"] as? String) == "session/set_config_option" }
        XCTAssertEqual(setConfigCalls.count, 2)
        let firstParams = try XCTUnwrap(setConfigCalls[0]["params"] as? [String: Any])
        let secondParams = try XCTUnwrap(setConfigCalls[1]["params"] as? [String: Any])
        XCTAssertEqual(firstParams["configId"] as? String, "model_cfg")
        XCTAssertEqual(firstParams["value"] as? String, "gemini-2.5-pro")
        XCTAssertEqual(secondParams["configId"] as? String, "reasoning_depth")
        XCTAssertEqual(secondParams["value"] as? String, "extra_high")

        // 3. Legacy ACP server with models.availableModels falls back to session/set_model
        let acpLegacyTraceURL = root.appendingPathComponent("acp_legacy_trace.json")
        let acpLegacy = root.appendingPathComponent("acp_legacy_mock.py")
        let acpLegacyPy = #"""
        #!/usr/bin/env python3
        import json, sys
        trace_path = sys.argv[1]
        trace = {"calls": []}
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\n")
            sys.stdout.flush()
        for line in sys.stdin:
            if not line.strip():
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}
            trace["calls"].append({"method": method, "params": params})
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentInfo": {"name": "LegacyMock", "version": "1.0"}}})
            elif method == "session/new":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "sessionId": "legacy-sess-1",
                        "models": {
                            "availableModels": [
                                {"modelId": "claude-opus-4-6", "name": "Claude Opus 4.6"},
                            ],
                        },
                    },
                })
            elif method == "session/set_model":
                send({"jsonrpc": "2.0", "id": req_id, "result": {}})
            elif method == "session/prompt":
                with open(trace_path, "w", encoding="utf-8") as f:
                    json.dump(trace, f)
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        """#
        try write(acpLegacy, acpLegacyPy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: acpLegacy.path)

        var acpLegacyCfg = AIMemoryConfig()
        acpLegacyCfg.vaultPath = vault.path
        acpLegacyCfg.agentRunnerPreset = .custom
        acpLegacyCfg.agentRunnerTransport = .acp
        acpLegacyCfg.agentModel = "Claude Opus 4.6"
        acpLegacyCfg.customACPCommand = "'\(acpLegacy.path)' '\(acpLegacyTraceURL.path)'"

        let legacyCode = runner.run(
            config: acpLegacyCfg,
            taskKind: .daily,
            vaultURL: vault,
            prompt: "Test legacy ACP",
            onOutput: { _ in }
        )
        XCTAssertEqual(legacyCode, 0)
        let legacyTrace = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: acpLegacyTraceURL)) as? [String: Any])
        let legacyCalls = try XCTUnwrap(legacyTrace["calls"] as? [[String: Any]])
        let setModelCalls = legacyCalls.filter { ($0["method"] as? String) == "session/set_model" }
        XCTAssertEqual(setModelCalls.count, 1)
        let setModelParams = try XCTUnwrap(setModelCalls[0]["params"] as? [String: Any])
        XCTAssertEqual(setModelParams["modelId"] as? String, "claude-opus-4-6")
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
        func memoryGatewayUpdateInboxItem(body: Data) -> Result<AIMemoryInboxItem, NSError> {
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let id = obj["id"] as? String else {
                return .failure(NSError(domain: "test", code: 400))
            }
            guard let item = store.updateInboxItem(id: id, title: obj["title"] as? String) else {
                return .failure(NSError(domain: "test", code: 404))
            }
            return .success(item)
        }
        func memoryGatewayUpdateInboxStatus(body: Data) -> Result<[String: Any], NSError> { .success(["ok": true]) }
        func memoryGatewayMarkPendingInboxApplied() -> Int { store.markPendingInboxApplied() }
        func memoryGatewayListRuns(limit: Int) -> [AIMemoryRunRecord] { [] }
        func memoryGatewayLint() -> AIMemoryLintReport? {
            store.runLint(vaultURL: URL(fileURLWithPath: config.vaultPath), hotMaxLines: config.hotMaxLines)
        }
        func memoryGatewayPrepareDaily(sinceCursorMs: Int64?, days: Int?, targetDate: String?, limit: Int) -> AIMemoryDailyBundle? { nil }
        func memoryGatewayPrepareWeekly(days: Int) -> AIMemoryWeeklyBundle? { nil }
        func memoryGatewayVerify() -> AIMemoryVerifyReport? { nil }
        func memoryGatewayDiff() -> AIMemoryDiffReport? { nil }
        func memoryGatewayCommitDaily(body: Data) -> Result<[String: Any], NSError> { .success(["ok": true]) }
    }
}
