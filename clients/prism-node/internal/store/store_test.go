// SPDX-License-Identifier: MIT
package store

import (
	"database/sql"
	"fmt"
	"path/filepath"
	"testing"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	_ "modernc.org/sqlite"
)

func openTestStore(t *testing.T) *Store {
	t.Helper()
	dbPath := filepath.Join(t.TempDir(), "hub.sqlite")
	st, err := Open(dbPath)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })
	return st
}

func makeSession(nodeID, tool, rawID, title, project string, updatedMs int64, turns []protocol.CanonicalTurn) protocol.CanonicalSession {
	return protocol.CanonicalSession{
		GlobalID:     fmt.Sprintf("%s:%s:%s", nodeID, tool, rawID),
		RawSessionID: rawID,
		NodeID:       nodeID,
		NodeName:     "node-" + nodeID,
		Platform:     "linux",
		Tool:         tool,
		ProjectPath:  "/workspace/" + project,
		ProjectName:  project,
		GitBranch:    "main",
		Title:        title,
		Models:       []string{"gpt-5"},
		TouchedFiles: []string{"main.go"},
		StartedAtMs:  updatedMs - 1000,
		UpdatedAtMs:  updatedMs,
		TurnCount:    len(turns),
		Turns:        turns,
	}
}

func TestStoreFTSEnglishCJKAndFilters(t *testing.T) {
	st := openTestStore(t)

	s1 := makeSession("nodeA", protocol.ToolClaude, "s1", "部署多主同步架构", "prismkit", 10000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 9500, UserText: "请帮我排查增量镜像和剪贴板同步的问题", AssistantText: "已检查 SQLite WAL 索引逻辑", ToolSummary: []string{"edit store.go"}},
	})
	s2 := makeSession("nodeB", protocol.ToolCodex, "s2", "Fix authentication replay cache", "backend-api", 20000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 19500, UserText: "Investigate Ed25519 signature nonce replay error", AssistantText: "Fixed nonce eviction window in server.go", ToolSummary: []string{"run go test"}},
	})
	s2.ViaOrchestrator = protocol.ToolT3Code
	s3 := makeSession("nodeA", protocol.ToolGemini, "s3", "优化搜索体验", "prismkit", 30000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 29500, UserText: "单字检索测试：热键设置", AssistantText: "完成热键和中文检索支持"},
	})

	changed, err := st.UpsertSessions([]protocol.CanonicalSession{s1, s2, s3}, "")
	if err != nil || changed != 3 {
		t.Fatalf("UpsertSessions = (%d, %v), want (3, nil)", changed, err)
	}

	// 1. Multi-char CJK bigram FTS5 hit
	res, err := st.QuerySessions(QueryFilter{Query: "增量镜像"})
	if err != nil {
		t.Fatalf("CJK query failed: %v", err)
	}
	if res.TotalMatched != 1 || len(res.Items) != 1 || res.Items[0].Session.GlobalID != s1.GlobalID {
		t.Fatalf("unexpected CJK query result: %+v", res)
	}
	if res.Items[0].Snippet == "" {
		t.Fatalf("expected non-empty snippet")
	}

	// 2. Single-char CJK LIKE fallback hit
	resSingle, err := st.QuerySessions(QueryFilter{Query: "热"})
	if err != nil {
		t.Fatalf("single-char CJK query failed: %v", err)
	}
	if resSingle.TotalMatched != 1 || len(resSingle.Items) != 1 || resSingle.Items[0].Session.GlobalID != s3.GlobalID {
		t.Fatalf("unexpected single-char CJK result: %+v", resSingle)
	}

	// 3. Mixed English + CJK FTS5 hit
	resMixed, err := st.QuerySessions(QueryFilter{Query: "SQLite 索引"})
	if err != nil {
		t.Fatalf("mixed query failed: %v", err)
	}
	if resMixed.TotalMatched != 1 || resMixed.Items[0].Session.GlobalID != s1.GlobalID {
		t.Fatalf("unexpected mixed query result: %+v", resMixed)
	}

	// 4. English prefix match + orchestrator tool filter + node filter
	resEN, err := st.QuerySessions(QueryFilter{
		Query:        "authenti",
		NodeID:       "nodeB",
		Tools:        []string{protocol.ToolT3Code},
		Project:      "backend-api",
		SinceMs:      15000,
		IncludeTurns: true,
	})
	if err != nil {
		t.Fatalf("EN filtered query failed: %v", err)
	}
	if resEN.TotalMatched != 1 || len(resEN.Items) != 1 || resEN.Items[0].Session.GlobalID != s2.GlobalID {
		t.Fatalf("unexpected EN filtered result: %+v", resEN)
	}
	if len(resEN.Items[0].Session.Turns) != 1 {
		t.Fatalf("expected IncludeTurns=true to hydrate turns")
	}

	// 5. Pagination (Limit + Offset) with empty query
	page1, err := st.QuerySessions(QueryFilter{Limit: 2, Offset: 0})
	if err != nil || page1.TotalMatched != 3 || len(page1.Items) != 2 {
		t.Fatalf("unexpected page1: %+v, err=%v", page1, err)
	}
	page2, err := st.QuerySessions(QueryFilter{Limit: 2, Offset: 2})
	if err != nil || page2.TotalMatched != 3 || len(page2.Items) != 1 {
		t.Fatalf("unexpected page2: %+v, err=%v", page2, err)
	}

	// 6. Counts & DistinctProjects & AllSessions & SessionDetail
	total, err := st.TotalSessionCount()
	if err != nil || total != 3 {
		t.Fatalf("TotalSessionCount = (%d, %v), want 3", total, err)
	}
	byNode, err := st.CountsByNode()
	if err != nil || byNode["nodeA"] != 2 || byNode["nodeB"] != 1 {
		t.Fatalf("unexpected CountsByNode: %v, err=%v", byNode, err)
	}
	byTool, err := st.CountsByTool("nodeA")
	if err != nil || byTool[protocol.ToolClaude] != 1 || byTool[protocol.ToolGemini] != 1 || len(byTool) != 2 {
		t.Fatalf("unexpected CountsByTool(nodeA): %v, err=%v", byTool, err)
	}
	projects, err := st.DistinctProjects("")
	if err != nil || len(projects) != 2 || projects[0] != "backend-api" || projects[1] != "prismkit" {
		t.Fatalf("unexpected DistinctProjects: %v, err=%v", projects, err)
	}
	allA, err := st.AllSessions("nodeA")
	if err != nil || len(allA) != 2 || allA[0].GlobalID != s3.GlobalID {
		t.Fatalf("unexpected AllSessions(nodeA): %+v, err=%v", allA, err)
	}
	detail, found, err := st.SessionDetail(s2.GlobalID)
	if err != nil || !found || len(detail.Turns) != 1 || detail.Turns[0].UserText == "" {
		t.Fatalf("unexpected SessionDetail: found=%v err=%v detail=%+v", found, err, detail)
	}
	// Raw ID lookup fallback
	detailRaw, found, err := st.SessionDetail("s2")
	if err != nil || !found || detailRaw.GlobalID != s2.GlobalID {
		t.Fatalf("unexpected raw SessionDetail: found=%v err=%v", found, err)
	}
}

func TestStoreMonotonicFreshnessAndAntiLoop(t *testing.T) {
	st := openTestStore(t)
	clock := int64(1_700_000_000_000)
	st.SetNowFunc(func() int64 { return clock })

	base := makeSession("nodeA", protocol.ToolCodex, "m1", "Initial Title", "repo", 5000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 4000, UserText: "first", AssistantText: "reply 1"},
		{TurnIndex: 2, TimestampMs: 5000, UserText: "second", AssistantText: "reply 2"},
	})
	n, err := st.UpsertSessions([]protocol.CanonicalSession{base}, "")
	if err != nil || n != 1 {
		t.Fatalf("initial upsert = (%d, %v), want 1", n, err)
	}

	// Capture initial synced_at_ms via ChangedSessions(includeRemote=true)
	_, cur1, _, err := st.ChangedSessions(0, 50, true, "", "nodeA")
	if err != nil || cur1 != clock {
		t.Fatalf("expected initial cursor=%d, got %d (err=%v)", clock, cur1, err)
	}

	// Advance wall clock; re-upserting identical session must NOT change synced_at_ms.
	clock += 5000
	n, err = st.UpsertSessions([]protocol.CanonicalSession{base}, "nodeB")
	if err != nil || n != 0 {
		t.Fatalf("identical re-upsert = (%d, %v), want 0", n, err)
	}
	batch, cur2, hasMore, err := st.ChangedSessions(cur1, 50, true, "", "nodeA")
	if err != nil || len(batch) != 0 || cur2 != cur1 || hasMore {
		t.Fatalf("expected zero changes after identical upsert, got len=%d cur=%d", len(batch), cur2)
	}

	// Older updated_at_ms must NEVER overwrite newer session.
	older := base
	older.UpdatedAtMs = 4000
	older.Title = "Stale Title"
	n, err = st.UpsertSessions([]protocol.CanonicalSession{older}, "nodeB")
	if err != nil || n != 0 {
		t.Fatalf("older upsert = (%d, %v), want 0", n, err)
	}

	// Poorer turn_count (even with newer updated_at_ms!) must NEVER overwrite richer session.
	poorer := base
	poorer.UpdatedAtMs = 6000
	poorer.TurnCount = 1
	poorer.Turns = base.Turns[:1]
	n, err = st.UpsertSessions([]protocol.CanonicalSession{poorer}, "nodeB")
	if err != nil || n != 0 {
		t.Fatalf("poorer turn_count upsert = (%d, %v), want 0", n, err)
	}

	// Summary-only update with newer updated_at_ms and >= turn_count preserves existing turns.
	summaryUpdate := base.Summary()
	summaryUpdate.UpdatedAtMs = 7000
	summaryUpdate.Title = "Updated Title"
	n, err = st.UpsertSessions([]protocol.CanonicalSession{summaryUpdate}, "nodeB")
	if err != nil || n != 1 {
		t.Fatalf("summary update = (%d, %v), want 1", n, err)
	}
	got, found, err := st.SessionDetail(base.GlobalID)
	if err != nil || !found || got.Title != "Updated Title" || len(got.Turns) != 2 || got.TurnCount != 2 {
		t.Fatalf("expected preserved 2 turns after summary update, got %+v", got)
	}

	// New turn arrives -> accepted & synced_at_ms advances.
	clock += 5000
	richer := base
	richer.UpdatedAtMs = 8000
	richer.Title = "Updated Title"
	richer.Turns = append(richer.Turns, protocol.CanonicalTurn{TurnIndex: 3, TimestampMs: 8000, UserText: "third", AssistantText: "reply 3"})
	richer.TurnCount = 3
	n, err = st.UpsertSessions([]protocol.CanonicalSession{richer}, "nodeB")
	if err != nil || n != 1 {
		t.Fatalf("richer update = (%d, %v), want 1", n, err)
	}
	got, _, _ = st.SessionDetail(base.GlobalID)
	if len(got.Turns) != 3 || got.TurnCount != 3 {
		t.Fatalf("expected 3 turns, got %d", len(got.Turns))
	}
}

func TestStoreMultiMasterRelayAndCyclicConvergence(t *testing.T) {
	// Simulate 4-node cyclic Multi-Master ring: A <-> B <-> C <-> D <-> A
	storeA := openTestStore(t)
	storeB := openTestStore(t)
	storeC := openTestStore(t)
	storeD := openTestStore(t)

	// Each node creates a local session with different historical updated_at_ms.
	_, _ = storeA.UpsertSessions([]protocol.CanonicalSession{
		makeSession("A", protocol.ToolClaude, "a1", "Session from A", "projA", 1000, []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 1000, UserText: "from A", AssistantText: "ok A"}}),
	}, "")
	_, _ = storeB.UpsertSessions([]protocol.CanonicalSession{
		makeSession("B", protocol.ToolCodex, "b1", "Session from B", "projB", 2000, []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 2000, UserText: "from B", AssistantText: "ok B"}}),
	}, "")
	_, _ = storeC.UpsertSessions([]protocol.CanonicalSession{
		makeSession("C", protocol.ToolGemini, "c1", "Session from C", "projC", 3000, []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 3000, UserText: "from C", AssistantText: "ok C"}}),
	}, "")
	_, _ = storeD.UpsertSessions([]protocol.CanonicalSession{
		makeSession("D", protocol.ToolCursor, "d1", "Session from D", "projD", 4000, []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 4000, UserText: "from D", AssistantText: "ok D"}}),
	}, "")

	// Track per-edge cursors: cursors[dst][src] = lastCursorMs
	nodes := map[string]*Store{"A": storeA, "B": storeB, "C": storeC, "D": storeD}
	edges := [][2]string{
		{"A", "B"}, {"B", "A"},
		{"B", "C"}, {"C", "B"},
		{"C", "D"}, {"D", "C"},
		{"D", "A"}, {"A", "D"},
	}
	cursors := map[string]int64{}

	syncEdge := func(dst, src string) (fetched int, applied int) {
		key := dst + "<-" + src
		cur := cursors[key]
		for {
			batch, nextCur, hasMore, err := nodes[src].ChangedSessions(cur, 50, true, dst, src)
			if err != nil {
				t.Fatalf("ChangedSessions %s->%s failed: %v", src, dst, err)
			}
			// Verify source NEVER sends dst's own sessions back to dst.
			for _, s := range batch {
				if s.NodeID == dst {
					t.Fatalf("relay echo bug: %s sent %s's own session %s back to %s", src, dst, s.GlobalID, dst)
				}
			}
			fetched += len(batch)
			if len(batch) > 0 {
				n, err := nodes[dst].UpsertSessions(batch, src)
				if err != nil {
					t.Fatalf("UpsertSessions on %s failed: %v", dst, err)
				}
				applied += n
			}
			cur = nextCur
			if !hasMore {
				break
			}
		}
		cursors[key] = cur
		return fetched, applied
	}

	// Run rounds until every node converges and zero new mutations happen.
	convergedRound := -1
	for round := 1; round <= 10; round++ {
		totalFetched, totalApplied := 0, 0
		for _, e := range edges {
			f, a := syncEdge(e[0], e[1])
			totalFetched += f
			totalApplied += a
		}
		if totalFetched == 0 && totalApplied == 0 {
			convergedRound = round
			break
		}
	}
	if convergedRound == -1 {
		t.Fatalf("multi-master cyclic ring failed to converge within 10 rounds (infinite loop!)")
	}

	// Every node must hold all 4 sessions.
	for name, st := range nodes {
		cnt, err := st.TotalSessionCount()
		if err != nil || cnt != 4 {
			t.Fatalf("node %s has %d sessions (err=%v), want 4", name, cnt, err)
		}
	}

	// Verify worker-only mode (includeRemote=false) only serves local sessions.
	localOnly, _, hasMore, err := storeB.ChangedSessions(0, 50, false, "", "B")
	if err != nil || hasMore || len(localOnly) != 1 || localOnly[0].NodeID != "B" {
		t.Fatalf("worker-only ChangedSessions on B unexpected: len=%d err=%v", len(localOnly), err)
	}
}

func TestStoreChangedSessionsTiePaginationAndCursorsAndPrune(t *testing.T) {
	st := openTestStore(t)

	// 5 sessions sharing identical updated_at_ms -> must stay together across page boundary
	var tied []protocol.CanonicalSession
	for i := 1; i <= 5; i++ {
		tied = append(tied, makeSession("local", protocol.ToolCodex, fmt.Sprintf("t%d", i), fmt.Sprintf("Tie %d", i), "p", 50000, []protocol.CanonicalTurn{
			{TurnIndex: 1, TimestampMs: 50000, UserText: "u", AssistantText: "a"},
		}))
	}
	tied = append(tied, makeSession("local", protocol.ToolCodex, "t6", "Later", "p", 60000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 60000, UserText: "u", AssistantText: "a"},
	}))
	if _, err := st.UpsertSessions(tied, ""); err != nil {
		t.Fatal(err)
	}

	batch1, cur1, hasMore1, err := st.ChangedSessions(0, 2, false, "", "local")
	if err != nil || len(batch1) != 5 || cur1 != 50000 || !hasMore1 {
		t.Fatalf("expected 5 tied sessions with cur=50000 hasMore=true, got len=%d cur=%d hasMore=%v err=%v", len(batch1), cur1, hasMore1, err)
	}
	batch2, cur2, hasMore2, err := st.ChangedSessions(cur1, 2, false, "", "local")
	if err != nil || len(batch2) != 1 || cur2 != 60000 || hasMore2 {
		t.Fatalf("expected 1 remaining session with cur=60000 hasMore=false, got len=%d cur=%d hasMore=%v err=%v", len(batch2), cur2, hasMore2, err)
	}

	// Scan cursors
	sc := []ScanCursor{
		{Path: "/a.jsonl", MtimeMs: 100, SizeBytes: 200, LastOffset: 50, UpdatedAtMs: 300},
		{Path: "/b.jsonl", MtimeMs: 110, SizeBytes: 210, LastOffset: 60, UpdatedAtMs: 310},
	}
	if err := st.SaveScanCursors(sc); err != nil {
		t.Fatal(err)
	}
	gotSC, found, err := st.GetScanCursor("/a.jsonl")
	if err != nil || !found || gotSC.SizeBytes != 200 || gotSC.LastOffset != 50 {
		t.Fatalf("unexpected GetScanCursor: %+v found=%v err=%v", gotSC, found, err)
	}
	allSC, err := st.AllScanCursors()
	if err != nil || len(allSC) != 2 {
		t.Fatalf("unexpected AllScanCursors: %+v err=%v", allSC, err)
	}
	if err := st.ClearScanCursors(); err != nil {
		t.Fatal(err)
	}
	allSC, _ = st.AllScanCursors()
	if len(allSC) != 0 {
		t.Fatalf("expected 0 scan cursors after clear, got %d", len(allSC))
	}

	// Node cursors & Meta
	if err := st.SaveNodeCursor(NodeCursor{NodeID: "peer1", LastCursorMs: 1234, LastSyncedAtMs: 5678, CachedSessionCount: 9}); err != nil {
		t.Fatal(err)
	}
	nc, found, err := st.GetNodeCursor("peer1")
	if err != nil || !found || nc.LastCursorMs != 1234 || nc.CachedSessionCount != 9 {
		t.Fatalf("unexpected GetNodeCursor: %+v found=%v err=%v", nc, found, err)
	}
	if err := st.SetMeta("schema_ver", "2"); err != nil {
		t.Fatal(err)
	}
	mv, found, err := st.GetMeta("schema_ver")
	if err != nil || !found || mv != "2" {
		t.Fatalf("unexpected GetMeta: %q found=%v err=%v", mv, found, err)
	}

	// PruneSessions keeps only specified local IDs and leaves remote nodes untouched
	_, _ = st.UpsertSessions([]protocol.CanonicalSession{
		makeSession("remoteX", protocol.ToolClaude, "r1", "Remote", "p", 70000, nil),
	}, "remoteX")
	if err := st.PruneSessions(map[string]bool{"local:codex:t6": true}, "local"); err != nil {
		t.Fatal(err)
	}
	cnt, _ := st.TotalSessionCount()
	if cnt != 2 {
		t.Fatalf("expected 2 sessions after prune (1 local + 1 remote), got %d", cnt)
	}

	// DeleteSessions & DeleteNodeSessions
	if err := st.DeleteSessions([]string{"local:codex:t6"}); err != nil {
		t.Fatal(err)
	}
	if err := st.DeleteNodeSessions("remoteX"); err != nil {
		t.Fatal(err)
	}
	cnt, _ = st.TotalSessionCount()
	if cnt != 0 {
		t.Fatalf("expected 0 sessions after deletes, got %d", cnt)
	}
}

func TestStoreMigratesLegacyHubSQLiteSchema(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "legacy_hub.sqlite")
	rawDB, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	// Create Mac v1 sessions table WITHOUT synced_at_ms or origin_via_node_id
	_, err = rawDB.Exec(`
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
		INSERT INTO sessions VALUES (
			'mac1:claude:s1','s1','mac1','MBP','macos','claude',NULL,
			'/proj','proj','main','Legacy Session','[]','[]',1000,2500,1
		);
	`)
	if err != nil {
		t.Fatal(err)
	}
	_ = rawDB.Close()

	st, err := Open(dbPath)
	if err != nil {
		t.Fatalf("Open on legacy db failed: %v", err)
	}
	defer st.Close()

	batch, nextCur, hasMore, err := st.ChangedSessions(0, 10, true, "", "mac1")
	if err != nil || hasMore || len(batch) != 1 || nextCur != 2500 {
		t.Fatalf("migrated ChangedSessions unexpected: len=%d cur=%d hasMore=%v err=%v", len(batch), nextCur, hasMore, err)
	}
}

func TestStoreCalendarEntriesSessionsByIDsAndDistinctModels(t *testing.T) {
	st := openTestStore(t)

	s1 := makeSession("n1", protocol.ToolClaude, "c1", "Short", "proj", 1000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 900, UserText: "hi", AssistantText: "ok"},
	})
	s1.Models = []string{"Claude-Sonnet-4", "claude-haiku-4"}

	longReply := "This is a sufficiently detailed assistant response exceeding forty characters in total."
	s2 := makeSession("n1", protocol.ToolCodex, "c2", "Long", "proj", 2000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 1900, UserText: "explain", AssistantText: longReply},
	})
	s2.Models = []string{"gpt-5", "claude-sonnet-4"}

	s3 := makeSession("n2", protocol.ToolClaude, "c3", "Outside", "proj", 5000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 4900, UserText: "later", AssistantText: longReply},
	})
	s3.Models = []string{"claude-opus-4", "gpt-5"}

	if _, err := st.UpsertSessions([]protocol.CanonicalSession{s1, s2, s3}, ""); err != nil {
		t.Fatalf("UpsertSessions failed: %v", err)
	}

	// CalendarEntries uses [fromMs, toMs)
	rangeEntries, err := st.CalendarEntries(1000, 5000)
	if err != nil {
		t.Fatalf("CalendarEntries failed: %v", err)
	}
	if len(rangeEntries) != 2 || rangeEntries[0].GlobalID != s1.GlobalID || rangeEntries[1].GlobalID != s2.GlobalID {
		t.Fatalf("unexpected CalendarEntries: %+v", rangeEntries)
	}
	if rangeEntries[0].IsMeaningful() {
		t.Fatalf("expected short entry (<40 chars) not meaningful: %+v", rangeEntries[0])
	}
	if !rangeEntries[1].IsMeaningful() || rangeEntries[1].TurnRows != 1 || rangeEntries[1].TotalChars <= 40 {
		t.Fatalf("expected long entry meaningful: %+v", rangeEntries[1])
	}
	if emptyEntries, err := st.CalendarEntries(3000, 3000); err != nil || len(emptyEntries) != 0 {
		t.Fatalf("expected empty CalendarEntries for empty range, got %+v err=%v", emptyEntries, err)
	}

	// AllCalendarEntries uses [0, upToMs]
	allEntries, err := st.AllCalendarEntries(5000)
	if err != nil || len(allEntries) != 3 {
		t.Fatalf("AllCalendarEntries(5000) = (%d, %v), want 3", len(allEntries), err)
	}
	capped, err := st.AllCalendarEntries(2000)
	if err != nil || len(capped) != 2 {
		t.Fatalf("AllCalendarEntries(2000) = (%d, %v), want 2", len(capped), err)
	}

	// DistinctModels dedupes case-insensitively, newest first (s3 -> s2 -> s1), and respects limit.
	models, err := st.DistinctModels([]string{protocol.ToolClaude, protocol.ToolCodex}, 3)
	if err != nil {
		t.Fatalf("DistinctModels failed: %v", err)
	}
	wantModels := []string{"claude-opus-4", "gpt-5", "claude-sonnet-4"}
	if len(models) != len(wantModels) {
		t.Fatalf("DistinctModels = %v, want %v", models, wantModels)
	}
	for i := range wantModels {
		if models[i] != wantModels[i] {
			t.Fatalf("DistinctModels[%d] = %q, want %q (all=%v)", i, models[i], wantModels[i], models)
		}
	}
	if none, err := st.DistinctModels(nil, 10); err != nil || len(none) != 0 {
		t.Fatalf("DistinctModels(nil) = (%v, %v), want empty", none, err)
	}

	// SessionsByGlobalIDs handles chunking (>400 IDs), deduplication, and includeTurns.
	manyIDs := make([]string, 0, 455)
	manyIDs = append(manyIDs, s1.GlobalID, s1.GlobalID, "  ")
	for i := 0; i < 450; i++ {
		manyIDs = append(manyIDs, fmt.Sprintf("missing:tool:%d", i))
	}
	manyIDs = append(manyIDs, s3.GlobalID)

	noTurns, err := st.SessionsByGlobalIDs(manyIDs, false)
	if err != nil || len(noTurns) != 2 {
		t.Fatalf("SessionsByGlobalIDs(false) = (%d, %v), want 2", len(noTurns), err)
	}
	for _, sess := range noTurns {
		if len(sess.Turns) != 0 {
			t.Fatalf("expected no turns loaded for %s", sess.GlobalID)
		}
	}

	withTurns, err := st.SessionsByGlobalIDs(manyIDs, true)
	if err != nil || len(withTurns) != 2 {
		t.Fatalf("SessionsByGlobalIDs(true) = (%d, %v), want 2", len(withTurns), err)
	}
	for _, sess := range withTurns {
		if len(sess.Turns) != 1 {
			t.Fatalf("expected 1 turn loaded for %s, got %d", sess.GlobalID, len(sess.Turns))
		}
	}
}

func TestStoreRawIDIndexAndSessionDetailDecode(t *testing.T) {
	st := openTestStore(t)

	var indexName string
	err := st.db.QueryRow(`SELECT name FROM sqlite_master WHERE type='index' AND name='idx_sessions_raw_id';`).Scan(&indexName)
	if err != nil || indexName != "idx_sessions_raw_id" {
		t.Fatalf("expected idx_sessions_raw_id index, got name=%q err=%v", indexName, err)
	}

	sess := makeSession("nodeA", protocol.ToolCodex, "raw-lookup-42", "Detail Decode", "prismkit", 12345, []protocol.CanonicalTurn{
		{TurnIndex: 0, TimestampMs: 12300, UserText: "hi", AssistantText: "ok", ToolSummary: []string{"edit a.go", "test"}},
	})
	if _, err := st.UpsertSessions([]protocol.CanonicalSession{sess}, ""); err != nil {
		t.Fatalf("UpsertSessions failed: %v", err)
	}

	det, found, err := st.SessionDetail("raw-lookup-42")
	if err != nil || !found || det == nil {
		t.Fatalf("SessionDetail fallback failed: found=%v err=%v", found, err)
	}
	if det.GlobalID != sess.GlobalID || len(det.Turns) != 1 || len(det.Turns[0].ToolSummary) != 2 || det.Turns[0].ToolSummary[0] != "edit a.go" {
		t.Fatalf("unexpected decoded detail: %+v", det)
	}
}
