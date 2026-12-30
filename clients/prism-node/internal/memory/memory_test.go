// SPDX-License-Identifier: MIT
package memory

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

func writeFile(t *testing.T, base, rel, content string) {
	t.Helper()
	full := filepath.Join(base, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", full, err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatalf("write %s: %v", full, err)
	}
}

func TestFrontmatterTitleAndWikilinks(t *testing.T) {
	raw := "---\r\ntype: concept\r\ntags: [sqlite, fts5]\r\naliases:\r\n  - FTS5中文\r\n  - \"CJK Bigram\"\r\nconfidence: High\r\nreviewed: true\r\ncreated: 2026-12-01\r\nupdated: 2026-12-20\r\nsources:\r\n  - 00-Raw/clip.md\r\n---\r\n# SQLite FTS5 中文检索\r\n\r\nSee [[10-Wiki/Tools/Tailscale|TS]] and [[Ed25519#签 名]].\r\nIn table: [[Foo\\|Bar]].\r\nIgnore `[[InlineCode]]`.\r\n```md\r\n[[FencedBlock]]\r\n```\r\n~~~\r\n[[TildeBlock]]\r\n~~~\r\n"

	fm := ParseFrontmatter(raw)
	if !fm.HasFrontmatter {
		t.Fatal("expected HasFrontmatter=true")
	}
	if fm.NoteType != "concept" || fm.Confidence != "high" || !fm.Reviewed {
		t.Fatalf("unexpected fm scalar fields: %+v", fm)
	}
	if len(fm.Tags) != 2 || fm.Tags[0] != "sqlite" || fm.Tags[1] != "fts5" {
		t.Fatalf("unexpected tags: %v", fm.Tags)
	}
	if len(fm.Aliases) != 2 || fm.Aliases[0] != "FTS5中文" || fm.Aliases[1] != "CJK Bigram" {
		t.Fatalf("unexpected aliases: %v", fm.Aliases)
	}
	if len(fm.Sources) != 1 || fm.Sources[0] != "00-Raw/clip.md" {
		t.Fatalf("unexpected sources: %v", fm.Sources)
	}
	title := ExtractTitle(fm.Body, "10-Wiki/Concepts/fts.md")
	if title != "SQLite FTS5 中文检索" {
		t.Fatalf("unexpected title: %q", title)
	}

	links := ExtractWikilinks(fm.Body)
	if len(links) != 3 {
		t.Fatalf("expected 3 wikilinks (code excluded), got %+v", links)
	}
	if links[0].Target != "10-Wiki/Tools/Tailscale" || links[0].Alias != "TS" {
		t.Fatalf("unexpected link[0]: %+v", links[0])
	}
	if links[1].Target != "Ed25519" {
		t.Fatalf("expected #heading stripped on link[1], got %+v", links[1])
	}
	if links[2].Target != "Foo" || links[2].Alias != "Bar" {
		t.Fatalf("expected escaped pipe parsed on link[2], got %+v", links[2])
	}

	exact := map[string]bool{"10-Wiki/Tools/Tailscale.md": true, "10-Wiki/Concepts/Ed25519.md": true}
	lowerPath := map[string]string{"10-wiki/tools/tailscale.md": "10-Wiki/Tools/Tailscale.md", "10-wiki/concepts/ed25519.md": "10-Wiki/Concepts/Ed25519.md"}
	lowerStem := map[string][]string{"tailscale": {"10-Wiki/Tools/Tailscale.md"}, "ed25519": {"10-Wiki/Concepts/Ed25519.md"}}
	lowerAlias := map[string]string{"ts-net": "10-Wiki/Tools/Tailscale.md"}

	if got := ResolveWikilinkTarget("10-Wiki/Tools/Tailscale", exact, lowerPath, lowerStem, lowerAlias); got != "10-Wiki/Tools/Tailscale.md" {
		t.Fatalf("exact no-.md resolution failed: %q", got)
	}
	if got := ResolveWikilinkTarget("ed25519", exact, lowerPath, lowerStem, lowerAlias); got != "10-Wiki/Concepts/Ed25519.md" {
		t.Fatalf("stem resolution failed: %q", got)
	}
	if got := ResolveWikilinkTarget("TS-Net", exact, lowerPath, lowerStem, lowerAlias); got != "10-Wiki/Tools/Tailscale.md" {
		t.Fatalf("alias resolution failed: %q", got)
	}
}

func TestStoreIndexSearchLinksContextInboxAndLint(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()

	writeFile(t, vault, "index.md", "# Index\n\n- [[10-Wiki/Concepts/SQLite-FTS5]]\n- [[10-Wiki/overview]]\n- [[10-Wiki/Projects/PrismKit]]\n")
	writeFile(t, vault, "10-Wiki/overview.md", "---\ntype: overview\nreviewed: true\nupdated: 2026-12-20\n---\n# Wiki Overview\n\nKnowledge map.\n")
	writeFile(t, vault, "10-Wiki/Concepts/SQLite-FTS5.md", "---\ntype: concept\ntags: [sqlite, search]\naliases: [FTS5中文]\nconfidence: high\nreviewed: true\ncreated: 2026-12-01\nupdated: 2026-12-28\nsources:\r\n  - 00-Raw/used.md\r\n  - darwin:codex:s-distilled\n---\n# SQLite FTS5 中文 bigram 检索\n\n使用重叠二元组实现中文全文检索。\nLinks to [[BrokenTarget]].\n")
	writeFile(t, vault, "10-Wiki/Tools/Orphan.md", "---\ntype: entity\ntags: [tool]\nconfidence: low\nreviewed: false\n---\n# Orphan Tool\n\nNeeds review.\n")
	writeFile(t, vault, "00-Raw/used.md", "used raw")
	writeFile(t, vault, "00-Raw/unused.md", "unused raw")
	writeFile(t, vault, "00-Raw/assets/img.png", "ignored asset")
	writeFile(t, vault, "20-Memory/profile.md", "---\ntype: memory-profile\n---\n# Profile\n\nDefault Chinese.\n")
	writeFile(t, vault, "20-Memory/devices.md", "---\ntype: memory-devices\n---\n# Devices\n\nmbp-m4pro primary.\n")
	writeFile(t, vault, "20-Memory/hot.md", "# Hot\n\nLine 1\nLine 2\n")
	writeFile(t, vault, "20-Memory/decisions.md", "# Decisions\n\n## ADR-001 PrismKit\nUse Go.\n\n## ADR-002 Other\nOther decision.\n")
	writeFile(t, vault, "10-Wiki/Projects/PrismKit.md", "---\ntype: project\ntags: [prismkit]\naliases: [PrismKitHub]\nconfidence: high\nreviewed: true\ncreated: 2026-12-01\nupdated: 2026-12-29\nsources: []\n---\n# PrismKit Project\n\nCross-platform AI hub.\n")
	writeFile(t, vault, "log.md", "# Log\n\n- [2026-12-28] daily | compiled a41c9e2 7 files\n- [2026-12-29] inbox | staged origin_via_node_id\n")

	ms, err := OpenStore(filepath.Join(dataDir, "memory.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()

	res, err := ms.ReindexVault(vault, false)
	if err != nil {
		t.Fatalf("ReindexVault: %v", err)
	}
	if res.Total != 12 || res.Indexed != 12 {
		t.Fatalf("expected 12 markdown files indexed, got %+v", res)
	}

	// Incremental reindex skips unchanged files
	res2, err := ms.ReindexVault(vault, false)
	if err != nil || res2.Indexed != 0 {
		t.Fatalf("expected 0 reindexed on unchanged vault, got %+v err=%v", res2, err)
	}

	// CJK bigram search
	sr := ms.SearchNotes(SearchFilter{Query: "中文全文", Layer: "wiki/Concepts"})
	if sr.TotalMatched != 1 || sr.Items[0].Path != "10-Wiki/Concepts/SQLite-FTS5.md" {
		t.Fatalf("CJK bigram + subfolder search failed: %+v", sr)
	}

	// Single-char CJK LIKE fallback
	sr1 := ms.SearchNotes(SearchFilter{Query: "检"})
	if sr1.TotalMatched < 1 {
		t.Fatalf("single CJK char LIKE fallback failed: %+v", sr1)
	}

	// Smart filters
	if got := ms.SearchNotes(SearchFilter{Smart: "low_confidence"}); got.TotalMatched != 1 || got.Items[0].Path != "10-Wiki/Tools/Orphan.md" {
		t.Fatalf("low_confidence smart filter failed: %+v", got)
	}
	if got := ms.SearchNotes(SearchFilter{Smart: "from_session"}); got.TotalMatched < 1 {
		t.Fatalf("from_session smart filter failed: %+v", got)
	}
	if got := ms.SearchNotes(SearchFilter{Smart: "unreviewed"}); got.TotalMatched < 1 {
		t.Fatalf("unreviewed smart filter failed: %+v", got)
	}

	// GetNote by alias
	note, ok := ms.GetNote("FTS5中文", 1000)
	if !ok || note.Path != "10-Wiki/Concepts/SQLite-FTS5.md" {
		t.Fatalf("GetNote by alias failed: ok=%v note=%+v", ok, note)
	}

	// GetLinks
	links, ok := ms.GetLinks("10-Wiki/Concepts/SQLite-FTS5.md")
	if !ok || len(links.Incoming) != 1 || len(links.Broken) != 1 {
		t.Fatalf("unexpected links: %+v", links)
	}

	// Context with project ADR filter, devices.md, project note, and char count
	cfg := config.DefaultMemoryConfig()
	ctxResp := ms.BuildContext(vault, cfg, "PrismKit", 6000)
	if !ctxResp.OK || ctxResp.TotalChars <= 0 || len(ctxResp.Sections) != 6 {
		t.Fatalf("expected 6 context sections (profile, devices, hot, decisions, overview, project), got %+v", ctxResp)
	}
	if ctxResp.Sections[1].Path != "20-Memory/devices.md" || ctxResp.Sections[1].Title != "Devices" {
		t.Fatalf("expected devices.md at index 1, got %+v", ctxResp.Sections[1])
	}
	if ctxResp.Sections[5].Path != "10-Wiki/Projects/PrismKit.md" || ctxResp.Sections[5].Title != "Project: PrismKit" {
		t.Fatalf("expected project note at index 5, got %+v", ctxResp.Sections[5])
	}
	if !strings.Contains(ctxResp.Markdown, "mbp-m4pro primary.") {
		t.Fatalf("expected devices.md content in markdown, got:\n%s", ctxResp.Markdown)
	}
	if !strings.Contains(ctxResp.Markdown, "ADR-001 PrismKit") || strings.Contains(ctxResp.Markdown, "ADR-002 Other") {
		t.Fatalf("expected ADR filtered to prismkit, got:\n%s", ctxResp.Markdown)
	}
	if !strings.Contains(ctxResp.Markdown, "Cross-platform AI hub.") {
		t.Fatalf("expected project note content in markdown, got:\n%s", ctxResp.Markdown)
	}
	for _, sec := range ctxResp.Sections {
		if sec.CharCount <= 0 {
			t.Fatalf("expected positive CharCount for %s", sec.Path)
		}
	}
	// Path traversal in project param is ignored safely
	if travResp := ms.BuildContext(vault, cfg, "../../etc/passwd", 6000); strings.Contains(travResp.Markdown, "../../etc/passwd") {
		t.Fatalf("unexpected path traversal section in context: %+v", travResp.Sections)
	}

	// Propose with similar-note detection
	item, err := ms.Propose(ProposeRequest{
		Kind:            ProposalConcept,
		Title:           "SQLite FTS5 中文 bigram",
		Content:         "Overlap details",
		Why:             "check dedup",
		Project:         "PrismKit",
		TargetPath:      `10-Wiki\Concepts\SQLite-FTS5.md`,
		SessionGlobalID: "darwin:codex:s-proposed",
		Tags:            []string{"sqlite"},
	})
	if err != nil {
		t.Fatalf("Propose: %v", err)
	}
	if item.TargetPath != "10-Wiki/Concepts/SQLite-FTS5.md" {
		t.Fatalf("expected normalized target_path, got %q", item.TargetPath)
	}
	if item.SimilarNotePath != "10-Wiki/Concepts/SQLite-FTS5.md" {
		t.Fatalf("expected similar note detected, got path=%q title=%q", item.SimilarNotePath, item.SimilarNoteTitle)
	}

	// UpdateInboxItem
	newTitle := "Updated FTS5 中文"
	newTarget := "20-Memory/decisions.md"
	updated, err := ms.UpdateInboxItem(InboxUpdateRequest{
		ID:         item.ID,
		Title:      &newTitle,
		TargetPath: &newTarget,
	})
	if err != nil || updated.Title != newTitle || updated.TargetPath != newTarget {
		t.Fatalf("UpdateInboxItem failed: err=%v item=%+v", err, updated)
	}

	// SessionDistillStates
	nowMs := time.Now().UnixMilli()
	ms.SetLastDailyCursorMs(nowMs - 10_000)
	states := ms.SessionDistillStates([]protocol.CanonicalSession{
		{GlobalID: "darwin:codex:s-distilled", UpdatedAtMs: nowMs},
		{GlobalID: "darwin:codex:s-proposed", UpdatedAtMs: nowMs},
		{GlobalID: "darwin:codex:s-old", UpdatedAtMs: nowMs - 60_000},
		{GlobalID: "darwin:codex:s-new", UpdatedAtMs: nowMs},
	})
	if states["darwin:codex:s-distilled"].Status != DistillDistilled || len(states["darwin:codex:s-distilled"].NotePaths) != 1 {
		t.Fatalf("expected s-distilled distilled with note path, got %+v", states["darwin:codex:s-distilled"])
	}
	if states["darwin:codex:s-proposed"].Status != DistillProposed || len(states["darwin:codex:s-proposed"].InboxIDs) != 1 {
		t.Fatalf("expected s-proposed proposed with inbox id, got %+v", states["darwin:codex:s-proposed"])
	}
	if states["darwin:codex:s-old"].Status != DistillDistilled {
		t.Fatalf("expected s-old distilled via watermark, got %+v", states["darwin:codex:s-old"])
	}
	if states["darwin:codex:s-new"].Status != DistillPending {
		t.Fatalf("expected s-new pending, got %+v", states["darwin:codex:s-new"])
	}

	// Lint checks
	lint := ms.RunLint(vault, 50)
	if lint.HealthLevel != "error" {
		t.Fatalf("expected health=error due to broken link, got %s", lint.HealthLevel)
	}
	if len(lint.UnprocessedRaw) != 1 || lint.UnprocessedRaw[0] != "00-Raw/unused.md" {
		t.Fatalf("unexpected unprocessedRaw: %v", lint.UnprocessedRaw)
	}
	if len(lint.BrokenLinks) != 1 {
		t.Fatalf("expected 1 broken link, got %+v", lint.BrokenLinks)
	}
	if len(lint.OrphanNotes) != 1 || lint.OrphanNotes[0] != "10-Wiki/Tools/Orphan.md" {
		t.Fatalf("unexpected orphanNotes: %v", lint.OrphanNotes)
	}
	if len(lint.UnindexedWiki) != 1 || lint.UnindexedWiki[0] != "10-Wiki/Tools/Orphan.md" {
		t.Fatalf("unexpected unindexedWiki: %v", lint.UnindexedWiki)
	}
	if len(lint.MissingFrontmatter) != 1 || lint.MissingFrontmatter[0].Path != "10-Wiki/Tools/Orphan.md" {
		t.Fatalf("unexpected missingFrontmatter: %+v", lint.MissingFrontmatter)
	}
	if len(lint.LowConfidence) != 1 || lint.LowConfidence[0] != "10-Wiki/Tools/Orphan.md" {
		t.Fatalf("unexpected lowConfidence: %v", lint.LowConfidence)
	}

	// RecentLogActivity
	act := RecentLogActivity(vault, 5)
	if len(act) != 2 || act[1].CommitHash != "a41c9e2" {
		t.Fatalf("unexpected log activity: %+v", act)
	}

	// Inbox status / mark applied / delete
	if !ms.UpdateInboxStatus(item.ID, InboxDiscarded) {
		t.Fatal("UpdateInboxStatus failed")
	}
	if !ms.UpdateInboxStatus(item.ID, InboxPending) {
		t.Fatal("UpdateInboxStatus reopen failed")
	}
	if applied := ms.MarkPendingInboxApplied(); applied != 1 {
		t.Fatalf("expected 1 marked applied, got %d", applied)
	}
	if !ms.DeleteInboxItem(item.ID) {
		t.Fatal("DeleteInboxItem failed")
	}
}

func initTestGitRepo(t *testing.T, dir string) {
	t.Helper()
	mustGit := func(args ...string) {
		t.Helper()
		res := RunGit(dir, args, 10*time.Second)
		if res.ExitCode != 0 {
			t.Fatalf("git %v failed (%d): %s %s", args, res.ExitCode, res.Stdout, res.Stderr)
		}
	}
	mustGit("init", "-b", "main")
	mustGit("config", "user.email", "test@prismkit.local")
	mustGit("config", "user.name", "PrismKit Test")
	writeFile(t, dir, "00-Raw/clip.md", "original raw\n")
	writeFile(t, dir, "Learning/course.md", "lesson 1\n")
	writeFile(t, dir, "10-Wiki/reviewed.md", "---\ntype: concept\nreviewed: true\n---\n# Reviewed\n\nKeep this line.\n")
	writeFile(t, dir, "20-Memory/hot.md", "line 1\nline 2\n")
	writeFile(t, dir, "log.md", "- [2026-12-01] init\n")
	mustGit("add", "-A")
	mustGit("commit", "-m", "initial")
}

func TestVerifyVaultAllFiveGuardrailsAndGitOps(t *testing.T) {
	dir := t.TempDir()
	initTestGitRepo(t, dir)

	// Clean repo passes
	rep := VerifyVault(dir, 50)
	if !rep.Passed || len(rep.Violations) != 0 {
		t.Fatalf("expected clean repo to pass, got %+v", rep)
	}

	// Positive append-only edits to log.md & reviewed.md still pass
	writeFile(t, dir, "log.md", "- [2026-12-01] init\n- [2026-12-02] daily\n")
	writeFile(t, dir, "10-Wiki/reviewed.md", "---\ntype: concept\nreviewed: true\n---\n# Reviewed\n\nKeep this line.\nAppended line.\n")
	writeFile(t, dir, "20-Memory/daily/2026-12-29.md", "# Daily\n\nAdded.\n")

	diff := BuildDiffReport(dir, 50)
	if !diff.IsGitRepo || !diff.VerifyReport.Passed || len(diff.Files) != 3 {
		t.Fatalf("expected valid append-only diff report with 3 files, got %+v", diff)
	}

	// Commit succeeds and returns short hash
	out, hash, err := CommitChanges(dir, "daily: append test", 50, false)
	if err != nil || hash == "" {
		t.Fatalf("CommitChanges failed: out=%q hash=%q err=%v", out, hash, err)
	}

	// Violate all 5 rules simultaneously:
	// 1. raw_readonly
	writeFile(t, dir, "00-Raw/clip.md", "tampered raw\n")
	// 2. learning_protected
	if err := os.Remove(filepath.Join(dir, "Learning", "course.md")); err != nil {
		t.Fatal(err)
	}
	// 3. reviewed_append_only
	writeFile(t, dir, "10-Wiki/reviewed.md", "---\ntype: concept\nreviewed: true\n---\n# Reviewed\n\nDeleted previous line.\n")
	// 4. hot_line_limit
	var hot strings.Builder
	for i := 0; i < 60; i++ {
		hot.WriteString("line\n")
	}
	writeFile(t, dir, "20-Memory/hot.md", hot.String())
	// 5. log_append_only
	writeFile(t, dir, "log.md", "- [2026-12-02] rewritten\n")

	bad := VerifyVault(dir, 50)
	if bad.Passed {
		t.Fatal("expected VerifyVault to fail when all 5 guardrails are violated")
	}
	rules := map[string]bool{}
	for _, v := range bad.Violations {
		rules[v.Rule] = true
	}
	for _, want := range []string{RuleRawReadOnly, RuleLearningProtected, RuleReviewedAppendOnly, RuleHotLineLimit, RuleLogAppendOnly} {
		if !rules[want] {
			t.Fatalf("missing expected violation rule %q in %+v", want, bad.Violations)
		}
	}

	// Commit must refuse when guardrails fail
	if _, _, err := CommitChanges(dir, "should fail", 50, false); err == nil {
		t.Fatal("expected CommitChanges to fail on violations")
	}

	// DiscardTrackedChanges restores non-00-Raw tracked files without touching 00-Raw
	if _, err := DiscardTrackedChanges(dir); err != nil {
		t.Fatalf("DiscardTrackedChanges failed: %v", err)
	}
	rawBytes, _ := os.ReadFile(filepath.Join(dir, "00-Raw", "clip.md"))
	if string(rawBytes) != "tampered raw\n" {
		t.Fatalf("DiscardTrackedChanges must not touch 00-Raw/, got %q", string(rawBytes))
	}
	if _, err := os.Stat(filepath.Join(dir, "Learning", "course.md")); err != nil {
		t.Fatalf("expected Learning/course.md restored, got %v", err)
	}
}

func TestDailyWeeklyBundlesRunsAndCustomAgentRunner(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	now := time.Now()
	today := now.Format("2006-01-02")

	writeFile(t, vault, "20-Memory/hot.md", "# Hot\n- focus\n")
	writeFile(t, vault, "20-Memory/daily/"+today+".md", "# Daily "+today+"\nCompleted task.\n")
	writeFile(t, vault, "20-Memory/ideas.md", "- idea one #idea/seed\n- promoted #idea/promoted\n")
	writeFile(t, vault, "log.md", "- ["+today+"] daily summary\n")

	ss, err := store.Open(filepath.Join(dataDir, "hub.sqlite"))
	if err != nil {
		t.Fatalf("open session store: %v", err)
	}
	defer ss.Close()
	_, err = ss.UpsertSessions([]protocol.CanonicalSession{
		{
			GlobalID:    "node1:codex:abc",
			NodeID:      "node1",
			NodeName:    "mbp",
			Platform:    "darwin",
			Tool:        protocol.ToolCodex,
			ProjectName: "PrismKit",
			Title:       "Fix sync echo",
			TurnCount:   2,
			UpdatedAtMs: now.UnixMilli(),
			Turns: []protocol.CanonicalTurn{
				{TurnIndex: 1, UserText: "How do we prevent multi-master echo loops in SQLite sync?", AssistantText: "Track origin_via_node_id and only advance synced_at_ms on real content changes."},
			},
		},
	}, "")
	if err != nil {
		t.Fatalf("UpsertSessions: %v", err)
	}

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	if runtime.GOOS == "windows" {
		cfg.AgentRunnerPreset = RunnerCustom
		cfg.CustomRunnerCommand = "echo hello-runner"
	} else {
		cfg.AgentRunnerPreset = RunnerCustom
		cfg.CustomRunnerCommand = "echo hello-runner"
	}

	svc, err := NewService(dataDir, cfg, ss, nil)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	defer svc.Close()

	if _, err := svc.Reindex(true); err != nil {
		t.Fatalf("Reindex: %v", err)
	}

	daily, ok := svc.PrepareDaily(nil, nil, 50)
	if !ok || daily.SessionCount != 1 || !strings.Contains(daily.MarkdownBrief, "Fix sync echo") {
		t.Fatalf("unexpected daily bundle: ok=%v count=%d", ok, daily.SessionCount)
	}
	weekly, ok := svc.PrepareWeekly(7)
	if !ok || len(weekly.DailyNotes) != 1 || len(weekly.SeedIdeas) != 1 {
		t.Fatalf("unexpected weekly bundle: ok=%v daily=%d seeds=%d", ok, len(weekly.DailyNotes), len(weekly.SeedIdeas))
	}

	// Copyable prompt
	if !strings.Contains(svc.CopyablePrompt(false), "prepare-daily") || !strings.Contains(svc.CopyablePrompt(true), "prepare-weekly") {
		t.Fatal("unexpected copyable prompt")
	}

	// Custom runner execution & persisted run history
	runner := NewAgentRunner()
	var output strings.Builder
	rec := runner.Run(context.Background(), cfg, svc.RunsDir(), false, vault, daily.MarkdownBrief, func(chunk string) {
		output.WriteString(chunk)
	})
	if !rec.Succeeded || rec.ExitCode != 0 || !strings.Contains(output.String(), "hello-runner") {
		t.Fatalf("custom runner failed: rec=%+v out=%q", rec, output.String())
	}
	runs := svc.Runs(10)
	if len(runs) != 1 || runs[0].ID != rec.ID {
		t.Fatalf("expected persisted run record, got %+v", runs)
	}

	// Scheduled distill respects disabled / secondary
	if svc.MaybeRunScheduledDistill(now) {
		t.Fatal("expected scheduler disabled by default")
	}
}

func TestCustomScheduleAndProjectWikiSkill(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	repo := t.TempDir()

	// Multiline YAML folded scalar description parsing
	fn, fd := ParseSkillFrontmatter("---\nname: llm-wiki\ndescription: >-\n  Personal knowledge base gateway.\n  Supports ingest and lint.\n\n  Second paragraph.\nnested:\n  name: ignored\n---\n# Body\n")
	if fn != "llm-wiki" || fd != "Personal knowledge base gateway. Supports ingest and lint.\nSecond paragraph." {
		t.Fatalf("unexpected folded frontmatter: name=%q desc=%q", fn, fd)
	}

	// Mock local repo mimicking real ive4/skills (llm-wiki, no ai-memory-wiki)
	writeFile(t, repo, "skills/llm-wiki/SKILL.md", "---\nname: llm-wiki\ndescription: >-\n  Repo skill\n  spanning lines.\n---\n\nGO-REPO-SOP-MARKER\n")
	writeFile(t, repo, "skills/llm-wiki/extra.md", "extra\n")
	writeFile(t, repo, "skills/alt-wiki/SKILL.md", "---\nname: alt-wiki\ndescription: Alt\n---\nALT\n")
	for _, args := range [][]string{
		{"init", "-b", "main"},
		{"config", "user.email", "t@example.com"},
		{"config", "user.name", "Test"},
		{"add", "-A"},
		{"commit", "-m", "init"},
	} {
		res := RunGit(repo, args, 10*time.Second)
		if res.ExitCode != 0 {
			t.Fatalf("git %v failed: %s", args, res.Stderr)
		}
	}

	discovered, err := DiscoverRepoSkills(context.Background(), repo)
	if err != nil || len(discovered) != 2 {
		t.Fatalf("DiscoverRepoSkills got %d err=%v", len(discovered), err)
	}
	if discovered[1].Description != "Repo skill spanning lines." {
		t.Fatalf("expected folded description, got %q", discovered[1].Description)
	}

	// Legacy requested name ai-memory-wiki falls back to llm-wiki
	legacySynced, err := SyncWikiSkill(context.Background(), vault, repo, "ai-memory-wiki")
	if err != nil || legacySynced.Name != "llm-wiki" {
		t.Fatalf("legacy SyncWikiSkill fallback failed: %+v err=%v", legacySynced, err)
	}

	synced, err := SyncWikiSkill(context.Background(), vault, repo, "llm-wiki")
	if err != nil {
		t.Fatalf("SyncWikiSkill failed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(vault, ".agents", "skills", "llm-wiki", "SKILL.md")); err != nil {
		t.Fatalf("expected synced SKILL.md in vault: %v", err)
	}
	if _, err := os.Stat(filepath.Join(vault, ".agents", "skills", "llm-wiki", ".prism-skill.json")); err != nil {
		t.Fatalf("expected provenance file in vault: %v", err)
	}

	// BuildPrompt injects active skill content and removes hardcoded SOP
	prompt := BuildPrompt(false, vault, "# Bundle", &synced, ReadSkillContent(&synced, 24000))
	if !strings.Contains(prompt, "GO-REPO-SOP-MARKER") || strings.Contains(prompt, "#idea/promoted") {
		t.Fatalf("unexpected injected prompt: %s", prompt)
	}

	// Import custom local SKILL.md
	customFile := filepath.Join(t.TempDir(), "custom-sop.md")
	if err := os.WriteFile(customFile, []byte("---\nname: custom-sop\ndescription: Custom\n---\nCUSTOM-MARKER\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	imported, err := ImportCustomWikiSkill(vault, customFile, "")
	if err != nil || !imported.IsCustom || imported.Name != "custom-sop" {
		t.Fatalf("ImportCustomWikiSkill failed: %+v err=%v", imported, err)
	}

	// Custom schedule window & dedup test
	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.Enabled = true
	cfg.ScheduledDistillEnabled = true
	cfg.DeviceRole = DeviceRolePrimary
	cfg.DailyDistillHour = 22
	cfg.DailyDistillMinute = 58
	cfg.WeeklyDistillWeekday = int(time.Wednesday) + 1
	cfg.WeeklyDistillHour = 19
	cfg.WeeklyDistillMinute = 45
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = "echo sched-ok"

	svc, err := NewService(dataDir, cfg, nil, nil)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	defer svc.Close()

	crossHour := time.Date(2026, 12, 29, 23, 2, 0, 0, time.Local) // Tuesday 23:02 within 22:58..23:03
	if !svc.MaybeRunScheduledDistill(crossHour) {
		t.Fatal("expected daily scheduled distill to fire inside 5-min cross-hour window")
	}
	if svc.MaybeRunScheduledDistill(crossHour) {
		t.Fatal("expected dedup to suppress second fire in same day")
	}
	// Wait for echo runner goroutine before switching to weekly
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && svc.DistillSnapshot().Running {
		time.Sleep(25 * time.Millisecond)
	}
	wed := time.Date(2026, 12, 30, 19, 47, 0, 0, time.Local) // Wednesday 19:47 within 19:45..19:50
	if !svc.MaybeRunScheduledDistill(wed) {
		t.Fatal("expected weekly scheduled distill to fire inside 5-min custom minute window")
	}
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && svc.DistillSnapshot().Running {
		time.Sleep(25 * time.Millisecond)
	}
}

func waitForIdle(t *testing.T, svc *Service, timeout time.Duration) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if !svc.DistillSnapshot().Running && !svc.BackfillSnapshot().IsRunning {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for service idle; distill=%+v backfill=%+v", svc.DistillSnapshot(), svc.BackfillSnapshot())
}

func TestServicePersistentSchedulerPendingCommitAndDiscovery(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	initTestGitRepo(t, vault)

	now := time.Now()
	today := LocalDateKey(now.UnixMilli(), time.Local)
	ss, err := store.Open(filepath.Join(dataDir, "hub.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer ss.Close()
	if _, err := ss.UpsertSessions([]protocol.CanonicalSession{
		{
			GlobalID:    "n1:codex:s-commit-1",
			NodeID:      "n1",
			NodeName:    "mbp",
			Platform:    "darwin",
			Tool:        protocol.ToolCodex,
			ProjectName: "PrismKit",
			Title:       "Distill commit test",
			TurnCount:   2,
			UpdatedAtMs: now.UnixMilli(),
			Turns: []protocol.CanonicalTurn{
				{TurnIndex: 1, UserText: "Test commit tracking", AssistantText: "Track distilled_sessions and run record."},
			},
		},
	}, ""); err != nil {
		t.Fatal(err)
	}

	// Custom script that writes a daily note when invoked in CLI mode.
	scriptPath := filepath.Join(t.TempDir(), "fake-agent.sh")
	scriptBody := "#!/bin/sh\nmkdir -p \"$PRISM_MEMORY_VAULT/20-Memory/daily\"\necho \"# Daily " + today + "\" > \"$PRISM_MEMORY_VAULT/20-Memory/daily/" + today + ".md\"\necho \"fake-agent-ok\"\n"
	if err := os.WriteFile(scriptPath, []byte(scriptBody), 0o755); err != nil {
		t.Fatal(err)
	}

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.Enabled = true
	cfg.AutoCommitOnPass = false
	cfg.ScheduledDistillEnabled = true
	cfg.DeviceRole = DeviceRolePrimary
	cfg.DailyDistillHour = 22
	cfg.DailyDistillMinute = 58
	cfg.WeeklyDistillWeekday = int(time.Thursday) + 1
	cfg.WeeklyDistillHour = 19
	cfg.WeeklyDistillMinute = 45
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = "sh " + scriptPath

	svc, err := NewService(dataDir, cfg, ss, nil)
	if err != nil {
		t.Fatal(err)
	}
	tue := time.Date(2026, 12, 29, 23, 0, 0, 0, time.Local) // Tuesday
	if !svc.MaybeRunScheduledDistill(tue) {
		t.Fatal("expected daily scheduled distill to fire")
	}
	waitForIdle(t, svc, 10*time.Second)
	if got := svc.Store().GetMeta(metaLastAutoDailyDate); got != "2026-12-29" {
		t.Fatalf("expected persisted daily meta 2026-12-29, got %q", got)
	}
	_ = svc.Close()

	// Restart Service: persistent meta key must still suppress second run on same day.
	svc2, err := NewService(dataDir, cfg, ss, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer svc2.Close()
	if svc2.MaybeRunScheduledDistill(tue) {
		t.Fatal("expected persisted last_auto_daily_date to suppress duplicate run after restart")
	}
	thu := time.Date(2026, 12, 31, 19, 46, 0, 0, time.Local) // Thursday
	if !svc2.MaybeRunScheduledDistill(thu) {
		t.Fatal("expected weekly scheduled distill to fire on weekday=5 (Thursday)")
	}
	waitForIdle(t, svc2, 10*time.Second)
	if got := svc2.Store().GetMeta(metaLastAutoWeeklyKey); got != ISOWeekKey(thu) {
		t.Fatalf("expected persisted weekly meta %q, got %q", ISOWeekKey(thu), got)
	}

	// Targeted StartDistillWithOptions -> CommitDaily records distilled_sessions + patches run record + Summary/Output.
	item, err := svc2.Propose(ProposeRequest{Kind: ProposalFact, Title: "Scoped Fact", Content: "Commit me"})
	if err != nil {
		t.Fatal(err)
	}
	if err := svc2.StartDistillWithOptions(DistillStartOptions{Kind: TaskDaily, TargetDate: today}); err != nil {
		t.Fatal(err)
	}
	waitForIdle(t, svc2, 10*time.Second)
	snap := svc2.DistillSnapshot()
	if !snap.HasResult || !snap.Succeeded || snap.LastRun == nil || snap.LastRunSucceeded == nil || !*snap.LastRunSucceeded {
		t.Fatalf("unexpected distill snapshot after run: %+v", snap)
	}
	if snap.AwaitingCommitTargetDate != today {
		t.Fatalf("expected AwaitingCommitTargetDate=%q, got %q", today, snap.AwaitingCommitTargetDate)
	}

	commitResp, err := svc2.CommitDaily(CommitRequest{Message: "daily: tracked", MarkInboxApplied: true})
	if err != nil {
		t.Fatalf("CommitDaily failed: %v", err)
	}
	if commitResp.Summary == "" || commitResp.Summary != commitResp.Output || commitResp.AppliedInbox != 1 || commitResp.CommitHash == "" {
		t.Fatalf("unexpected commitResp: %+v", commitResp)
	}
	wms, err := svc2.Store().DistilledSessionWatermarks()
	if err != nil || wms["n1:codex:s-commit-1"] == 0 {
		t.Fatalf("expected distilled_sessions watermark recorded, got %+v err=%v", wms, err)
	}
	if got := svc2.DistillSnapshot().AwaitingCommitTargetDate; got != "" {
		t.Fatalf("expected AwaitingCommitTargetDate cleared after commit, got %q", got)
	}
	runs := svc2.Runs(5)
	patched := false
	for _, r := range runs {
		if r.ID == snap.LastRun.ID && r.CommitHash == commitResp.CommitHash && r.AppliedInboxCount == 1 {
			patched = true
		}
	}
	if !patched {
		t.Fatalf("expected run record %s patched with hash %s and applied=1; got %+v", snap.LastRun.ID, commitResp.CommitHash, runs)
	}

	// Verify Inbox item was marked applied.
	if pending := svc2.ListInbox(InboxPending, 10); len(pending) != 0 {
		t.Fatalf("expected pending inbox empty after commit, got %+v (id=%s)", pending, item.ID)
	}

	// Verify config update callback invoked on ImportCustomWikiSkill.
	var updatedSkillName string
	svc2.SetOnConfigUpdate(func(mutate func(*config.MemoryConfig)) {
		c := svc2.Config()
		mutate(&c)
		updatedSkillName = c.WikiSkillName
	})
	customFile := filepath.Join(t.TempDir(), "my-wiki.md")
	_ = os.WriteFile(customFile, []byte("---\nname: my-wiki\ndescription: test\n---\n# SOP\n"), 0o644)
	if _, err := svc2.ImportCustomWikiSkill(customFile, ""); err != nil {
		t.Fatal(err)
	}
	if updatedSkillName != "my-wiki" {
		t.Fatalf("expected SetOnConfigUpdate to receive my-wiki, got %q", updatedSkillName)
	}

	// Verify Calendar & Weekly queries on Service.
	if _, err := svc2.CalendarMonth(now.Year(), int(now.Month())); err != nil {
		t.Fatalf("CalendarMonth failed: %v", err)
	}
	if _, err := svc2.RecentBacklogDays(7); err != nil {
		t.Fatalf("RecentBacklogDays failed: %v", err)
	}
	if _, err := svc2.CalendarEntriesForDate(today); err != nil {
		t.Fatalf("CalendarEntriesForDate failed: %v", err)
	}
	if weeks, err := svc2.WeeklySummaries(4); err != nil || len(weeks) == 0 {
		t.Fatalf("WeeklySummaries failed: len=%d err=%v", len(weeks), err)
	}

	// Verify RunnerCatalog caching & invalidation on SetConfig.
	cat1 := svc2.RunnerCatalog(context.Background(), false)
	if _, ok := svc2.CachedRunnerCatalog(); !ok || cat1.CacheKey != svc2.Config().CatalogCacheKey() {
		t.Fatalf("expected cached runner catalog matching key, got ok=%v cat=%+v", ok, cat1)
	}
	changedCfg := svc2.Config()
	changedCfg.AgentRunnerPreset = RunnerCodex
	svc2.SetConfig(changedCfg)
	if _, ok := svc2.CachedRunnerCatalog(); ok {
		t.Fatal("expected cache miss after switching runner preset")
	}
	svc2.InvalidateRunnerDiscovery()
}

func TestServiceParallelWorktreeBatchBackfill(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	initTestGitRepo(t, vault)

	day1 := time.Date(2026, 12, 10, 12, 0, 0, 0, time.Local)
	day2 := time.Date(2026, 12, 11, 12, 0, 0, 0, time.Local)
	d1Key := LocalDateKey(day1.UnixMilli(), time.Local)
	d2Key := LocalDateKey(day2.UnixMilli(), time.Local)

	ss, err := store.Open(filepath.Join(dataDir, "hub.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer ss.Close()
	if _, err := ss.UpsertSessions([]protocol.CanonicalSession{
		{
			GlobalID: "n1:codex:bf-1", NodeID: "n1", NodeName: "mbp", Platform: "darwin",
			Tool: protocol.ToolCodex, ProjectName: "P1", Title: "Backfill Day 1", TurnCount: 1,
			UpdatedAtMs: day1.UnixMilli(),
			Turns:       []protocol.CanonicalTurn{{TurnIndex: 1, UserText: "Summarize all architecture notes completed on day 1.", AssistantText: "Completed worktree isolation and merge engine verification for day 1."}},
		},
		{
			GlobalID: "n1:codex:bf-2", NodeID: "n1", NodeName: "mbp", Platform: "darwin",
			Tool: protocol.ToolCodex, ProjectName: "P2", Title: "Backfill Day 2", TurnCount: 1,
			UpdatedAtMs: day2.UnixMilli(),
			Turns:       []protocol.CanonicalTurn{{TurnIndex: 1, UserText: "Summarize all gateway and CLI updates completed on day 2.", AssistantText: "Completed HTTP gateway parity and CLI override tests for day 2."}},
		},
	}, ""); err != nil {
		t.Fatal(err)
	}

	// Script extracts target date from prompt or PRISM_MEMORY_VAULT and writes a unique daily note.
	scriptPath := filepath.Join(t.TempDir(), "wt-agent.sh")
	scriptBody := `#!/bin/sh
DAY=$(grep -oE '2026-12-1[01]' "$PRISM_MEMORY_PROMPT_FILE" | head -n 1)
mkdir -p "$PRISM_MEMORY_VAULT/20-Memory/daily"
echo "# Daily $DAY" > "$PRISM_MEMORY_VAULT/20-Memory/daily/$DAY.md"
echo "- [$DAY] parallel backfill" >> "$PRISM_MEMORY_VAULT/log.md"
echo "wrote $DAY"
`
	if err := os.WriteFile(scriptPath, []byte(scriptBody), 0o755); err != nil {
		t.Fatal(err)
	}

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.Enabled = true
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = "sh " + scriptPath
	cfg.BatchConcurrency = 2

	svc, err := NewService(dataDir, cfg, ss, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer svc.Close()

	if err := svc.StartBatchBackfill(BackfillStartOptions{
		Keys:        []string{d1Key, d2Key},
		IsWeekly:    false,
		Concurrency: 2,
		PushAtEnd:   false,
	}); err != nil {
		t.Fatalf("StartBatchBackfill failed: %v", err)
	}
	waitForIdle(t, svc, 15*time.Second)

	q := svc.BackfillSnapshot()
	if q.Concurrency != 2 || len(q.CompletedDates) != 2 || q.FailedCount() != 0 {
		t.Fatalf("unexpected parallel backfill state: %+v", q)
	}
	for _, k := range []string{d1Key, d2Key} {
		if _, err := os.Stat(filepath.Join(vault, "20-Memory", "daily", k+".md")); err != nil {
			t.Fatalf("expected merged daily note for %s: %v", k, err)
		}
	}
	wms, err := svc.Store().DistilledSessionWatermarks()
	if err != nil || wms["n1:codex:bf-1"] == 0 || wms["n1:codex:bf-2"] == 0 {
		t.Fatalf("expected both backfill sessions recorded in distilled_sessions, got %+v err=%v", wms, err)
	}
}

func TestServiceHealthFixTaskRunner(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	initTestGitRepo(t, vault)
	writeFile(t, vault, "10-Wiki/broken.md", "# Broken\n\nSee [[MissingTarget]].\n")

	scriptPath := filepath.Join(t.TempDir(), "fix-agent.sh")
	scriptBody := `#!/bin/sh
echo "# Broken" > "$PRISM_MEMORY_VAULT/10-Wiki/broken.md"
echo "fixed"
`
	if err := os.WriteFile(scriptPath, []byte(scriptBody), 0o755); err != nil {
		t.Fatal(err)
	}

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.Enabled = true
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = "sh " + scriptPath

	svc, err := NewService(dataDir, cfg, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer svc.Close()

	if _, err := svc.Reindex(true); err != nil {
		t.Fatal(err)
	}
	if err := svc.StartFixBrokenLinks(nil); err != nil {
		t.Fatalf("StartFixBrokenLinks failed: %v", err)
	}
	waitForIdle(t, svc, 10*time.Second)

	snap := svc.DistillSnapshot()
	if !snap.HasResult || !snap.Succeeded || snap.LastAgentTask != TaskFixBrokenLinks {
		t.Fatalf("expected fix_broken_links success, got %+v", snap)
	}
}

func TestStartFixHealthErrorsIncludesHotOverLimitWithBrokenLinks(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	initTestGitRepo(t, vault)
	writeFile(t, vault, "10-Wiki/broken.md", "# Broken\n\nSee [[MissingTarget]].\n")
	var hotLines []string
	for i := 0; i < 60; i++ {
		hotLines = append(hotLines, "line")
	}
	writeFile(t, vault, "20-Memory/hot.md", strings.Join(hotLines, "\n")+"\n")

	scriptPath := filepath.Join(t.TempDir(), "fix-both.sh")
	scriptBody := `#!/bin/sh
echo "# Broken" > "$PRISM_MEMORY_VAULT/10-Wiki/broken.md"
printf "trimmed\n" > "$PRISM_MEMORY_VAULT/20-Memory/hot.md"
echo "done"
`
	if err := os.WriteFile(scriptPath, []byte(scriptBody), 0o755); err != nil {
		t.Fatal(err)
	}

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.Enabled = true
	cfg.HotMaxLines = 50
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = "sh " + scriptPath

	svc, err := NewService(dataDir, cfg, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer svc.Close()

	if _, err := svc.Reindex(true); err != nil {
		t.Fatal(err)
	}
	if err := svc.StartFixHealthErrors(); err != nil {
		t.Fatalf("StartFixHealthErrors failed: %v", err)
	}
	waitForIdle(t, svc, 10*time.Second)

	snap := svc.DistillSnapshot()
	if !snap.HasResult || !snap.Succeeded || snap.LastRun == nil {
		t.Fatalf("expected fix health errors run to succeed, got %+v", snap)
	}
	promptBytes, err := os.ReadFile(snap.LastRun.PromptPath)
	if err != nil {
		t.Fatalf("read saved prompt %s: %v", snap.LastRun.PromptPath, err)
	}
	prompt := string(promptBytes)
	if !strings.Contains(prompt, "MissingTarget") {
		t.Fatalf("expected prompt to include broken link target:\n%s", prompt)
	}
	if !strings.Contains(prompt, "## Hot Memory Line Limit") || !strings.Contains(prompt, "60 lines") || !strings.Contains(prompt, "50 lines") {
		t.Fatalf("expected prompt to include hot_over_limit repair section:\n%s", prompt)
	}
}

func TestRollbackFailedBatchItemSerialUntracked(t *testing.T) {
	vault := t.TempDir()
	initTestGitRepo(t, vault)
	writeFile(t, vault, "10-Wiki/tracked.md", "v1\n")
	if _, _, err := CommitChanges(vault, "seed", 50, false); err != nil {
		t.Fatal(err)
	}
	writeFile(t, vault, "preexisting.md", "keep\n")
	before := UntrackedVaultFiles(vault)

	// Simulate serial retry run modifying a tracked file and creating a new untracked file.
	writeFile(t, vault, "10-Wiki/tracked.md", "v2\n")
	writeFile(t, vault, "10-Wiki/serial-new.md", "remove\n")
	writeFile(t, vault, "00-Raw/raw-new.md", "never delete raw\n")

	rollbackFailedBatchItem(vault, before, nil)

	if _, err := os.Stat(filepath.Join(vault, "10-Wiki/serial-new.md")); !os.IsNotExist(err) {
		t.Fatal("expected newly created untracked file from failed serial item to be deleted")
	}
	if _, err := os.Stat(filepath.Join(vault, "preexisting.md")); err != nil {
		t.Fatalf("expected preexisting untracked file preserved: %v", err)
	}
	if _, err := os.Stat(filepath.Join(vault, "00-Raw/raw-new.md")); err != nil {
		t.Fatalf("expected 00-Raw file never deleted: %v", err)
	}
	tracked, _ := os.ReadFile(filepath.Join(vault, "10-Wiki/tracked.md"))
	if string(tracked) != "v1\n" {
		t.Fatalf("expected tracked.md restored to v1, got %q", string(tracked))
	}
}

func TestRunnerCatalogResetsLoadingOnMidFlightConfigChange(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses POSIX sh helper script")
	}
	tmp := t.TempDir()
	startedFile := filepath.Join(tmp, "started")
	releaseFile := filepath.Join(tmp, "release")
	scriptPath := filepath.Join(tmp, "opencode")
	scriptBody := "#!/bin/sh\ntouch \"" + startedFile + "\"\nwhile [ ! -f \"" + releaseFile + "\" ]; do sleep 0.01; done\necho \"model-a\"\n"
	if err := os.WriteFile(scriptPath, []byte(scriptBody), 0o755); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.WriteFile(releaseFile, []byte("cleanup"), 0o644) }()

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = t.TempDir()
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = scriptPath

	svc, err := NewService(t.TempDir(), cfg, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer svc.Close()

	done := make(chan RunnerCatalog, 1)
	go func() {
		done <- svc.RunnerCatalog(context.Background(), true)
	}()

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(startedFile); err == nil && svc.IsLoadingRunnerCatalog() {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !svc.IsLoadingRunnerCatalog() {
		t.Fatal("expected IsLoadingRunnerCatalog=true while fetch is in flight")
	}

	// Switch runner config mid-flight so CatalogCacheKey changes.
	nextCfg := svc.Config()
	nextCfg.AgentRunnerPreset = RunnerClaude
	svc.SetConfig(nextCfg)
	if err := os.WriteFile(releaseFile, []byte("go"), 0o644); err != nil {
		t.Fatal(err)
	}

	<-done

	if svc.IsLoadingRunnerCatalog() {
		t.Fatal("expected IsLoadingRunnerCatalog=false after mid-flight config change completed")
	}
	if _, ok := svc.CachedRunnerCatalog(); ok {
		t.Fatal("expected stale catalog from old config key not to be exposed for new config key")
	}
}
