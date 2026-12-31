// SPDX-License-Identifier: MIT
package hub

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/gateway"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

func newTestHub(t *testing.T, name, roleMode string, relay bool, syncMode string, workerPort, gatewayPort int) *Hub {
	t.Helper()
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	cfg := config.DefaultConfig()
	cfg.NodeName = name
	cfg.RoleMode = roleMode
	cfg.RelayRemoteSessions = relay
	cfg.SyncMode = syncMode
	cfg.Port = workerPort
	cfg.GatewayPort = gatewayPort
	cfg.GatewayEnabled = true
	cfg.AllowLAN = true
	cfg.HostOverride = "127.0.0.1"
	cfg.AutoSyncIntervalMinutes = 0
	if err := config.Save(dataDir, cfg); err != nil {
		t.Fatalf("save config %s: %v", name, err)
	}
	h, err := New(Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		LocalAppData:    filepath.Join(homeDir, "LocalApp"),
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("New hub %s: %v", name, err)
	}
	t.Cleanup(func() { _ = h.Close() })
	return h
}

func seedSession(t *testing.T, h *Hub, rawID, tool, project, title, userText, assistantText string, updatedAtMs int64) protocol.CanonicalSession {
	t.Helper()
	id := h.Identity()
	sess := protocol.CanonicalSession{
		GlobalID:     fmt.Sprintf("%s:%s:%s", id.NodeID, tool, rawID),
		RawSessionID: rawID,
		NodeID:       id.NodeID,
		NodeName:     id.NodeName,
		Platform:     id.Platform,
		Tool:         tool,
		ProjectPath:  "/work/" + project,
		ProjectName:  project,
		GitBranch:    "main",
		Title:        title,
		Models:       []string{"gpt-5"},
		TouchedFiles: []string{"internal/hub/hub.go"},
		StartedAtMs:  updatedAtMs - 5000,
		UpdatedAtMs:  updatedAtMs,
		TurnCount:    2,
		Turns: []protocol.CanonicalTurn{
			{
				TurnIndex:     1,
				TimestampMs:   updatedAtMs - 3000,
				UserText:      userText,
				AssistantText: assistantText,
				ToolSummary:   []string{"edit internal/hub/hub.go"},
			},
			{
				TurnIndex:     2,
				TimestampMs:   updatedAtMs,
				UserText:      "verify convergence",
				AssistantText: "all green",
				ToolSummary:   []string{"go test ./..."},
			},
		},
	}
	if _, err := h.Store().UpsertSessions([]protocol.CanonicalSession{sess}, ""); err != nil {
		t.Fatalf("seed session %s: %v", rawID, err)
	}
	return sess
}

func pickFreePort(t *testing.T) int {
	t.Helper()
	// Use ephemeral listener via gateway server pattern, then release.
	srv := gateway.NewServer(gateway.ServerConfig{})
	if err := srv.Start(0); err != nil {
		t.Fatalf("pickFreePort: %v", err)
	}
	p := srv.BoundPort()
	_ = srv.Stop(context.Background())
	return p
}

func TestRoleModeServicesAndSwitching(t *testing.T) {
	wPort := pickFreePort(t)
	gPort := pickFreePort(t)
	h := newTestHub(t, "mode-box", config.RoleNode, true, config.SyncIncrementalMirror, wPort, gPort)
	ctx := context.Background()

	// 1. node mode: worker running, NO gateway
	if err := h.Start(ctx); err != nil {
		t.Fatalf("Start node: %v", err)
	}
	st := h.StatusSnapshot()
	if !st.WorkerRunning || st.GatewayRunning {
		t.Fatalf("node mode expected worker=true gateway=false, got %+v", st)
	}

	// 2. switch to master mode: gateway running, NO worker
	if err := h.SetRoleMode(config.RoleMaster); err != nil {
		t.Fatalf("SetRoleMode master: %v", err)
	}
	st = h.StatusSnapshot()
	if st.WorkerRunning || !st.GatewayRunning {
		t.Fatalf("master mode expected worker=false gateway=true, got %+v", st)
	}

	// 3. switch to multi_master mode: BOTH running + relay enabled
	if err := h.SetRoleMode(config.RoleMultiMaster); err != nil {
		t.Fatalf("SetRoleMode multi_master: %v", err)
	}
	st = h.StatusSnapshot()
	if !st.WorkerRunning || !st.GatewayRunning || !st.RelayEnabled {
		t.Fatalf("multi_master mode expected worker=true gateway=true relay=true, got %+v", st)
	}
}

func TestMultiMasterBidirectionalAndTransitiveRelayZeroLoops(t *testing.T) {
	ctx := context.Background()

	// Topology: Worker C -> Master A <-> Master B
	workerC := newTestHub(t, "worker-c", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	masterA := newTestHub(t, "master-a", config.RoleMultiMaster, true, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	masterB := newTestHub(t, "master-b", config.RoleMultiMaster, true, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	if err := workerC.Start(ctx); err != nil {
		t.Fatalf("start workerC: %v", err)
	}
	if err := masterA.Start(ctx); err != nil {
		t.Fatalf("start masterA: %v", err)
	}
	if err := masterB.Start(ctx); err != nil {
		t.Fatalf("start masterB: %v", err)
	}

	nowMs := time.Now().UnixMilli()
	sessC := seedSession(t, workerC, "c1", protocol.ToolCodex, "alpha-app", "部署流水线排查", "排查中文检索问题", "已使用 CJK bigram 修复", nowMs-3000)
	sessA := seedSession(t, masterA, "a1", protocol.ToolClaude, "prismkit", "Master A Design", "design multi-master relay", "origin tracked relay ready", nowMs-2000)
	sessB := seedSession(t, masterB, "b1", protocol.ToolCursor, "web-ui", "Master B Frontend", "build workbench cards", "cards implemented", nowMs-1000)

	// Pair Master A -> Worker C
	codeC, uriC, _, err := workerC.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("workerC ticket: %v", err)
	}
	pairedC, err := masterA.PairByURI(ctx, uriC, codeC)
	if err != nil {
		t.Fatalf("masterA pair workerC: %v", err)
	}
	if pairedC.NodeID != workerC.Identity().NodeID {
		t.Fatalf("unexpected pairedC nodeID: %s", pairedC.NodeID)
	}
	if _, err := masterA.SyncNode(ctx, pairedC.NodeID); err != nil {
		t.Fatalf("masterA sync workerC: %v", err)
	}
	// Master A should already have A1 + C1
	if _, ok := masterA.LoadSessionDetail(ctx, sessC.GlobalID); !ok {
		t.Fatalf("masterA missing session C1 after pairing/sync")
	}

	// Pair Master B -> Master A
	codeA, uriA, _, err := masterA.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("masterA ticket: %v", err)
	}
	pairedA, err := masterB.PairByURI(ctx, uriA, codeA)
	if err != nil {
		t.Fatalf("masterB pair masterA: %v", err)
	}
	if !pairedA.RelayEnabled || pairedA.RoleMode != config.RoleMultiMaster {
		t.Fatalf("expected pairedA multi_master relay=true, got %+v", pairedA)
	}
	if _, err := masterB.SyncNode(ctx, pairedA.NodeID); err != nil {
		t.Fatalf("masterB sync masterA: %v", err)
	}

	// Pair Master A -> Master B (completes bidirectional link A <-> B)
	codeB, uriB, _, err := masterB.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("masterB ticket: %v", err)
	}
	pairedB, err := masterA.PairByURI(ctx, uriB, codeB)
	if err != nil {
		t.Fatalf("masterA pair masterB: %v", err)
	}
	if !pairedB.RelayEnabled || pairedB.RoleMode != config.RoleMultiMaster {
		t.Fatalf("expected pairedB multi_master relay=true, got %+v", pairedB)
	}
	if _, err := masterA.SyncNode(ctx, pairedB.NodeID); err != nil {
		t.Fatalf("masterA sync masterB: %v", err)
	}

	// Master B should now have B1, A1, AND transitive relayed C1!
	for _, want := range []protocol.CanonicalSession{sessA, sessB, sessC} {
		if _, ok := masterB.LoadSessionDetail(ctx, want.GlobalID); !ok {
			t.Fatalf("masterB missing session %s (%s)", want.GlobalID, want.Title)
		}
	}
	// Master A should also have A1, C1, AND B1!
	for _, want := range []protocol.CanonicalSession{sessA, sessB, sessC} {
		if _, ok := masterA.LoadSessionDetail(ctx, want.GlobalID); !ok {
			t.Fatalf("masterA missing session %s (%s)", want.GlobalID, want.Title)
		}
	}

	// Verify exact counts: zero duplicates!
	cntA, _ := masterA.Store().TotalSessionCount()
	cntB, _ := masterB.Store().TotalSessionCount()
	if cntA != 3 || cntB != 3 {
		t.Fatalf("expected exact count 3 on both masters, got A=%d B=%d", cntA, cntB)
	}

	// Run 3 more full bidirectional sync cycles — MUST converge with 0 changes (zero echo loops!).
	for round := 1; round <= 3; round++ {
		changedA, err := masterA.SyncAllNodes(ctx, false, false)
		if err != nil {
			t.Fatalf("round %d masterA sync err: %v", round, err)
		}
		changedB, err := masterB.SyncAllNodes(ctx, false, false)
		if err != nil {
			t.Fatalf("round %d masterB sync err: %v", round, err)
		}
		if changedA != 0 || changedB != 0 {
			t.Fatalf("round %d expected 0 changes (anti-loop convergence), got A=%d B=%d", round, changedA, changedB)
		}
	}

	// Query Master B via its live loopback HTTP Gateway (CJK FTS5 + 3-layer progressive disclosure).
	gwBase := fmt.Sprintf("http://127.0.0.1:%d", masterB.GatewayPort())
	httpClient := &http.Client{Timeout: 5 * time.Second}

	resp, err := httpClient.Get(gwBase + "/v1/sessions/digest?q=中文检索&no_flush=1")
	if err != nil {
		t.Fatalf("GET gateway digest CJK: %v", err)
	}
	var dig gateway.DigestResponse
	if err := json.NewDecoder(resp.Body).Decode(&dig); err != nil {
		t.Fatalf("decode digest: %v", err)
	}
	resp.Body.Close()
	if !dig.OK || len(dig.Items) != 1 || dig.Items[0].GlobalID != sessC.GlobalID {
		t.Fatalf("expected relayed CJK session C1 in digest, got %+v", dig)
	}

	// L2 Outline
	resp, err = httpClient.Get(gwBase + "/v1/sessions/outline?id=" + sessC.GlobalID)
	if err != nil {
		t.Fatalf("GET outline: %v", err)
	}
	var out gateway.OutlineResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatalf("decode outline: %v", err)
	}
	resp.Body.Close()
	if !out.OK || len(out.Outline) != 2 || out.NodeID != workerC.Identity().NodeID {
		t.Fatalf("unexpected outline: %+v", out)
	}

	// L3 Excerpt
	resp, err = httpClient.Get(gwBase + "/v1/sessions/excerpt?id=" + sessC.GlobalID + "&from=1&to=1&max_chars=500")
	if err != nil {
		t.Fatalf("GET excerpt: %v", err)
	}
	var exc gateway.ExcerptResponse
	if err := json.NewDecoder(resp.Body).Decode(&exc); err != nil {
		t.Fatalf("decode excerpt: %v", err)
	}
	resp.Body.Close()
	if !exc.OK || len(exc.Turns) != 1 || exc.Turns[0].TurnIndex != 1 {
		t.Fatalf("unexpected excerpt: %+v", exc)
	}

	// L3 Handoff
	resp, err = httpClient.Get(gwBase + "/v1/sessions/handoff?id=" + sessC.GlobalID + "&last_turns=2")
	if err != nil {
		t.Fatalf("GET handoff: %v", err)
	}
	var ho gateway.HandoffResponse
	if err := json.NewDecoder(resp.Body).Decode(&ho); err != nil {
		t.Fatalf("decode handoff: %v", err)
	}
	resp.Body.Close()
	if !ho.OK || !strings.Contains(ho.Markdown, "# Session Handoff:") || !strings.Contains(ho.Markdown, "CJK bigram") {
		t.Fatalf("unexpected handoff markdown: %+v", ho)
	}
}

func TestLiveQueryOnlyMode(t *testing.T) {
	ctx := context.Background()
	worker := newTestHub(t, "live-worker", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	master := newTestHub(t, "live-master", config.RoleMaster, false, config.SyncLiveQueryOnly, pickFreePort(t), pickFreePort(t))

	if err := worker.Start(ctx); err != nil {
		t.Fatalf("start worker: %v", err)
	}
	if err := master.Start(ctx); err != nil {
		t.Fatalf("start master: %v", err)
	}

	nowMs := time.Now().UnixMilli()
	sessW := seedSession(t, worker, "w-live-1", protocol.ToolClaude, "remote-proj", "Live Remote Debug", "inspect live query", "fetched on demand", nowMs)

	code, uri, _, err := worker.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("ticket: %v", err)
	}
	if _, err := master.PairByURI(ctx, uri, code); err != nil {
		t.Fatalf("pair: %v", err)
	}

	// Local SQLite on live_query_only master must remain empty (no mirroring).
	cnt, _ := master.Store().TotalSessionCount()
	if cnt != 0 {
		t.Fatalf("live_query_only should not mirror into local sqlite, got count=%d", cnt)
	}

	// Digest via gateway must still return the remote session!
	dig := master.GatewayDigest(ctx, gateway.QueryFilter{Query: "Live Remote", Limit: 10}, false)
	if !dig.OK || len(dig.Items) != 1 || dig.Items[0].GlobalID != sessW.GlobalID {
		t.Fatalf("expected live remote hit in digest, got %+v", dig)
	}

	// Outline & Handoff must fetch full detail on demand!
	out, ok := master.GatewayOutline(ctx, sessW.GlobalID)
	if !ok || out == nil || len(out.Outline) != 2 {
		t.Fatalf("expected live remote outline, got ok=%v out=%+v", ok, out)
	}
	ho, ok := master.GatewayHandoff(ctx, sessW.GlobalID, 1)
	if !ok || ho == nil || !strings.Contains(ho.Markdown, "Live Remote Debug") {
		t.Fatalf("expected live remote handoff, got ok=%v ho=%+v", ok, ho)
	}
}

func TestSyncLocalIncrementalFromRealJSONL(t *testing.T) {
	ctx := context.Background()
	h := newTestHub(t, "local-scan", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	// Write a minimal Claude Code JSONL file in homeDir/.claude/projects/demo/s1.jsonl
	projDir := filepath.Join(h.HomeDir(), ".claude", "projects", "demo")
	if err := os.MkdirAll(projDir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	sessionFile := filepath.Join(projDir, "sess-1.jsonl")
	lines := strings.Join([]string{
		`{"type":"user","cwd":"/work/demo","sessionId":"sess-1","timestamp":"2026-12-28T10:00:00Z","message":{"role":"user","content":"Implement SQLite WAL FTS5"}}`,
		`{"type":"assistant","cwd":"/work/demo","sessionId":"sess-1","timestamp":"2026-12-28T10:00:05Z","message":{"role":"assistant","model":"claude-sonnet-4","content":"Done implementing SQLite WAL FTS5."}}`,
	}, "\n") + "\n"
	if err := os.WriteFile(sessionFile, []byte(lines), 0o644); err != nil {
		t.Fatalf("write jsonl: %v", err)
	}

	changed, err := h.SyncLocal(ctx, false)
	if err != nil {
		t.Fatalf("SyncLocal #1: %v", err)
	}
	if changed != 1 {
		t.Fatalf("expected 1 scanned session, got %d", changed)
	}

	// Second incremental scan with unchanged file should report 0 changes.
	changed2, err := h.SyncLocal(ctx, false)
	if err != nil {
		t.Fatalf("SyncLocal #2: %v", err)
	}
	if changed2 != 0 {
		t.Fatalf("expected 0 changes on unchanged rescan, got %d", changed2)
	}

	dig := h.GatewayDigest(ctx, gateway.QueryFilter{Query: "FTS5", Limit: 10}, false)
	if !dig.OK || len(dig.Items) != 1 || dig.Items[0].Tool != protocol.ToolClaude {
		t.Fatalf("expected scanned claude session in digest, got %+v", dig)
	}
}

func TestRelayUpgradeCursorResetAndDetailIsolation(t *testing.T) {
	ctx := context.Background()

	// Peer B starts in node mode (relay disabled), Master A pairs and syncs B1.
	workerC := newTestHub(t, "c-relay-test", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	peerB := newTestHub(t, "b-relay-test", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	masterA := newTestHub(t, "a-relay-test", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	if err := workerC.Start(ctx); err != nil {
		t.Fatalf("start C: %v", err)
	}
	if err := peerB.Start(ctx); err != nil {
		t.Fatalf("start B: %v", err)
	}
	if err := masterA.Start(ctx); err != nil {
		t.Fatalf("start A: %v", err)
	}

	nowMs := time.Now().UnixMilli()
	sessB := seedSession(t, peerB, "b-local", protocol.ToolCodex, "proj-b", "B Local", "hello b", "world b", nowMs)
	// Also inject a cached remote session from C into peerB's store (with an earlier updated_at_ms than sessB).
	sessC := seedSession(t, workerC, "c-remote", protocol.ToolClaude, "proj-c", "C Remote", "hello c", "world c", nowMs-5000)
	if _, err := peerB.Store().UpsertSessions([]protocol.CanonicalSession{sessC}, workerC.Identity().NodeID); err != nil {
		t.Fatalf("seed remote C into peerB: %v", err)
	}

	// Pair Master A -> Peer B while Peer B is still in `node` mode (relay=false).
	codeB, uriB, _, err := peerB.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("ticket B: %v", err)
	}
	if _, err := masterA.PairByURI(ctx, uriB, codeB); err != nil {
		t.Fatalf("pair A->B: %v", err)
	}
	if _, err := masterA.SyncNode(ctx, peerB.Identity().NodeID); err != nil {
		t.Fatalf("initial sync A->B: %v", err)
	}

	// While peerB has relay disabled:
	// 1) Master A only receives sessB, NOT sessC.
	if _, ok := masterA.LoadSessionDetail(ctx, sessB.GlobalID); !ok {
		t.Fatalf("masterA missing sessB")
	}
	if _, ok := masterA.LoadSessionDetail(ctx, sessC.GlobalID); ok {
		t.Fatalf("masterA should NOT receive sessC while peerB relay is disabled")
	}
	// 2) Direct /v1/sessions/detail request to peerB for cached remote sessC must be rejected (404).
	if _, err := masterA.client.FetchDetail(ctx, fmt.Sprintf("127.0.0.1:%d", peerB.WorkerPort()), sessC.GlobalID); err == nil {
		t.Fatalf("expected peerB /v1/sessions/detail to refuse remote session when relay is disabled")
	}

	// Now upgrade peerB to multi_master with relay enabled.
	if err := peerB.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleMultiMaster
		c.RelayRemoteSessions = true
	}); err != nil {
		t.Fatalf("upgrade peerB: %v", err)
	}

	// CheckNodesHealth must reset BOTH config cursor AND store node_cursors row to 0.
	masterA.CheckNodesHealth(ctx, false)
	cur, found, err := masterA.Store().GetNodeCursor(peerB.Identity().NodeID)
	if err != nil || !found || cur.LastCursorMs != 0 {
		t.Fatalf("expected store node_cursor reset to 0 after peer enabled relay, got found=%v cur=%+v err=%v", found, cur, err)
	}

	// Next SyncNode pulls from cursor 0 with include_remote=1 and receives relayed sessC!
	if _, err := masterA.SyncNode(ctx, peerB.Identity().NodeID); err != nil {
		t.Fatalf("SyncNode after relay upgrade: %v", err)
	}
	if _, ok := masterA.LoadSessionDetail(ctx, sessC.GlobalID); !ok {
		t.Fatalf("expected masterA to receive relayed sessC after peerB upgraded to multi_master")
	}
	// And /v1/sessions/detail on peerB now serves sessC while relay is enabled.
	if det, err := masterA.client.FetchDetail(ctx, fmt.Sprintf("127.0.0.1:%d", peerB.WorkerPort()), sessC.GlobalID); err != nil || det == nil {
		t.Fatalf("expected peerB /v1/sessions/detail to serve sessC when relay is enabled, err=%v", err)
	}
}

func TestSyncLocalRoleNodeChunkedCommitsAndIncrementalBatch(t *testing.T) {
	ctx := context.Background()
	h := newTestHub(t, "node-chunked", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	var versions atomic.Uint64
	h.SetOnChange(func() {
		v := h.SessionsVersion()
		for {
			cur := versions.Load()
			if v <= cur {
				break
			}
			if versions.CompareAndSwap(cur, v) {
				break
			}
		}
	})

	tsMs := time.Now().Truncate(time.Second).UnixMilli()
	tsISO := func(ms int64) string { return time.UnixMilli(ms).UTC().Format(time.RFC3339) }

	// Seed 55 Antigravity transcripts (> syncUpsertChunkSize=50 to exercise multi-chunk commit).
	for i := 1; i <= 55; i++ {
		agPath := filepath.Join(h.HomeDir(), ".gemini", "antigravity", "brain", fmt.Sprintf("ag-chunk-%02d", i), ".system_generated", "logs", "transcript.jsonl")
		if err := os.MkdirAll(filepath.Dir(agPath), 0o755); err != nil {
			t.Fatal(err)
		}
		content := fmt.Sprintf(`{"type":"USER_INPUT","created_at":"%s","content":"<USER_REQUEST>\nChunk session %d\n</USER_REQUEST>"}
{"type":"PLANNER_RESPONSE","created_at":"%s","content":"Reply %d"}
`, tsISO(tsMs+int64(i*1000)), i, tsISO(tsMs+int64(i*1000)+500), i)
		if err := os.WriteFile(agPath, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	// Seed 1 Codex session + 1 T3 Code SQLite DB with 3 threads (1 merged + 2 standalone).
	codexPath := filepath.Join(h.HomeDir(), ".codex", "sessions", "2026", "cdx-node.jsonl")
	if err := os.MkdirAll(filepath.Dir(codexPath), 0o755); err != nil {
		t.Fatal(err)
	}
	codexContent := strings.Join([]string{
		fmt.Sprintf(`{"timestamp":"%s","type":"session_meta","payload":{"id":"cdx-node-1","cwd":"/repo/nodeproj"}}`, tsISO(tsMs)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Node mode merged task"}]}}`, tsISO(tsMs+500)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Merged worker reply"}]}}`, tsISO(tsMs+1500)),
	}, "\n") + "\n"
	if err := os.WriteFile(codexPath, []byte(codexContent), 0o644); err != nil {
		t.Fatal(err)
	}

	t3Path := filepath.Join(h.HomeDir(), ".t3", "userdata", "statev2.sqlite")
	if err := os.MkdirAll(filepath.Dir(t3Path), 0o755); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", t3Path)
	if err != nil {
		t.Fatal(err)
	}
	stmts := []string{
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, project_path TEXT, created_at_ms INTEGER, updated_at_ms INTEGER);`,
		`CREATE TABLE messages (id INTEGER PRIMARY KEY, thread_id TEXT, role TEXT, content TEXT, created_at_ms INTEGER);`,
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-n-m1', 'T3 Merged Node', '/repo/nodeproj', %d, %d);`, tsMs, tsMs+2000),
		fmt.Sprintf(`INSERT INTO messages VALUES (1, 't3-n-m1', 'user', 'Node mode merged task', %d);`, tsMs),
		fmt.Sprintf(`INSERT INTO messages VALUES (2, 't3-n-m1', 'assistant', 'Short', %d);`, tsMs+2000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-n-s1', 'T3 Standalone 1', '/repo/s1', %d, %d);`, tsMs+1000, tsMs+2000),
		fmt.Sprintf(`INSERT INTO messages VALUES (3, 't3-n-s1', 'user', 'T3 S1 prompt', %d);`, tsMs+1000),
		fmt.Sprintf(`INSERT INTO messages VALUES (4, 't3-n-s1', 'assistant', 'T3 S1 reply', %d);`, tsMs+2000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-n-s2', 'T3 Standalone 2', '/repo/s2', %d, %d);`, tsMs+2000, tsMs+3000),
		fmt.Sprintf(`INSERT INTO messages VALUES (5, 't3-n-s2', 'user', 'T3 S2 prompt', %d);`, tsMs+2000),
		fmt.Sprintf(`INSERT INTO messages VALUES (6, 't3-n-s2', 'assistant', 'T3 S2 reply', %d);`, tsMs+3000),
	}
	for _, st := range stmts {
		if _, err := db.Exec(st); err != nil {
			_ = db.Close()
			t.Fatal(err)
		}
	}
	_ = db.Close()

	// Cold-start SyncLocal in default RoleNode mode: 55 AG + 1 merged Codex + 2 standalone T3 = 58 sessions.
	changed, err := h.SyncLocal(ctx, false)
	if err != nil {
		t.Fatalf("cold-start SyncLocal: %v", err)
	}
	if changed != 58 {
		t.Fatalf("expected 58 synced sessions, got %d", changed)
	}
	if v := h.SessionsVersion(); v < 2 {
		t.Fatalf("expected at least 2 version bumps from chunked upsert of 58 sessions, got %d", v)
	}
	if notified := versions.Load(); notified < 2 {
		t.Fatalf("expected OnChange to observe sessionsVersion >= 2, got %d", notified)
	}
	st := h.StatusSnapshot()
	if st.TotalSessionCount != 58 || st.LocalSessionCount != 58 || st.LastScanErr != "" {
		t.Fatalf("unexpected status snapshot after cold-start sync: %+v", st)
	}

	// Unchanged incremental sync returns 0 changes.
	changedAgain, err := h.SyncLocal(ctx, false)
	if err != nil || changedAgain != 0 {
		t.Fatalf("expected 0 changes on unchanged rescan, got changed=%d err=%v", changedAgain, err)
	}

	// Incremental sync adding 2 new T3 threads (non-empty DB uses LoadSessionDetails batch path).
	db2, err := sql.Open("sqlite", t3Path)
	if err != nil {
		t.Fatal(err)
	}
	incStmts := []string{
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-n-s3', 'T3 Standalone 3', '/repo/s3', %d, %d);`, tsMs+4000, tsMs+5000),
		fmt.Sprintf(`INSERT INTO messages VALUES (7, 't3-n-s3', 'user', 'T3 S3 prompt', %d);`, tsMs+4000),
		fmt.Sprintf(`INSERT INTO messages VALUES (8, 't3-n-s3', 'assistant', 'T3 S3 reply', %d);`, tsMs+5000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-n-s4', 'T3 Standalone 4', '/repo/s4', %d, %d);`, tsMs+5000, tsMs+6000),
		fmt.Sprintf(`INSERT INTO messages VALUES (9, 't3-n-s4', 'user', 'T3 S4 prompt', %d);`, tsMs+5000),
		fmt.Sprintf(`INSERT INTO messages VALUES (10, 't3-n-s4', 'assistant', 'T3 S4 reply', %d);`, tsMs+6000),
	}
	for _, st := range incStmts {
		if _, err := db2.Exec(st); err != nil {
			_ = db2.Close()
			t.Fatal(err)
		}
	}
	_ = db2.Close()
	future := time.Now().Add(2 * time.Second)
	_ = os.Chtimes(t3Path, future, future)

	changedInc, err := h.SyncLocal(ctx, false)
	if err != nil {
		t.Fatalf("incremental SyncLocal: %v", err)
	}
	if changedInc != 2 {
		t.Fatalf("expected 2 incrementally synced sessions, got %d", changedInc)
	}
	if total := h.StatusSnapshot().TotalSessionCount; total != 60 {
		t.Fatalf("expected total 60 sessions after incremental sync, got %d", total)
	}
}

func TestSyncLocalRecordsLastScanErr(t *testing.T) {
	ctx := context.Background()
	h := newTestHub(t, "node-err", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	if err := h.Store().Close(); err != nil {
		t.Fatalf("close store: %v", err)
	}
	if _, err := h.SyncLocal(ctx, false); err == nil {
		t.Fatalf("expected SyncLocal error when store is closed")
	}
	if got := h.StatusSnapshot().LastScanErr; got == "" {
		t.Fatalf("expected LastScanErr to be populated after failed SyncLocal")
	}
}

func TestPairingAutoClosesOnCompletionAndLockout(t *testing.T) {
	ctx := context.Background()
	worker := newTestHub(t, "pair-worker", config.RoleNode, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	master := newTestHub(t, "pair-master", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	var completedName atomic.Value
	completedName.Store("")
	var completedCount atomic.Int32
	worker.SetOnPairingCompleted(func(masterName string) {
		completedCount.Add(1)
		completedName.Store(masterName)
	})

	if err := worker.Start(ctx); err != nil {
		t.Fatalf("start worker: %v", err)
	}
	if err := master.Start(ctx); err != nil {
		t.Fatalf("start master: %v", err)
	}

	code, uri, _, err := worker.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("GeneratePairingTicket: %v", err)
	}
	if gotCode, _, rem := worker.PairingTicketSnapshot(); gotCode != code || rem <= 0 {
		t.Fatalf("expected active ticket %q, got code=%q rem=%d", code, gotCode, rem)
	}
	if !worker.StatusSnapshot().Stats.PairingOpen {
		t.Fatalf("expected PairingOpen=true after ticket creation")
	}

	if _, err := master.PairByURI(ctx, uri, code); err != nil {
		t.Fatalf("PairByURI: %v", err)
	}

	if gotCode, gotURI, rem := worker.PairingTicketSnapshot(); gotCode != "" || gotURI != "" || rem != 0 {
		t.Fatalf("expected pairing ticket auto-closed after completion, got code=%q uri=%q rem=%d", gotCode, gotURI, rem)
	}
	if worker.StatusSnapshot().Stats.PairingOpen {
		t.Fatalf("expected PairingOpen=false after pairing completion")
	}
	if len(worker.Masters()) != 1 {
		t.Fatalf("expected 1 authorized master, got %d", len(worker.Masters()))
	}
	if completedCount.Load() != 1 || completedName.Load().(string) != "pair-master" {
		t.Fatalf("unexpected onPairingCompleted callback: count=%d name=%q", completedCount.Load(), completedName.Load().(string))
	}

	// Second ticket: 5 wrong codes should auto-close pairing without firing onPairingCompleted.
	code2, _, _, err := worker.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("GeneratePairingTicket 2: %v", err)
	}
	wrongCode := "000000"
	if code2 == wrongCode {
		wrongCode = "999999"
	}
	endpoint := fmt.Sprintf("http://127.0.0.1:%d/v1/pair/exchange", worker.WorkerPort())
	for i := 0; i < protocol.MaxPairAttempts; i++ {
		body := fmt.Sprintf(`{"code":%q,"master_id":"deadbeef","master_name":"bad","master_pub_key":"","timestamp_ms":%d,"master_sig":""}`, wrongCode, time.Now().UnixMilli())
		resp, err := http.Post(endpoint, "application/json", strings.NewReader(body))
		if err != nil {
			t.Fatalf("wrong attempt %d: %v", i+1, err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("wrong attempt %d: expected 401, got %d", i+1, resp.StatusCode)
		}
	}
	if gotCode, gotURI, rem := worker.PairingTicketSnapshot(); gotCode != "" || gotURI != "" || rem != 0 {
		t.Fatalf("expected pairing ticket auto-closed after lockout, got code=%q uri=%q rem=%d", gotCode, gotURI, rem)
	}
	if worker.StatusSnapshot().Stats.PairingOpen {
		t.Fatalf("expected PairingOpen=false after lockout")
	}
	if completedCount.Load() != 1 {
		t.Fatalf("expected onPairingCompleted count to stay 1 after lockout, got %d", completedCount.Load())
	}
}

func makeSampleMarkdownSession(turnCount int) *protocol.CanonicalSession {
	turns := make([]protocol.CanonicalTurn, 0, turnCount)
	for idx := 1; idx <= turnCount; idx++ {
		var tools []string
		if idx == 1 {
			tools = []string{"read_file(config.go)", "go test ./..."}
		}
		turns = append(turns, protocol.CanonicalTurn{
			TurnIndex:     idx,
			TimestampMs:   int64(1_700_000_000_000 + idx*1000),
			UserText:      fmt.Sprintf("User prompt %d", idx),
			AssistantText: fmt.Sprintf("Assistant reply %d", idx),
			ToolSummary:   tools,
		})
	}
	return &protocol.CanonicalSession{
		GlobalID:     "win-local:codex:sess-42",
		RawSessionID: "sess-42",
		NodeID:       "win-local",
		NodeName:     "Desk-PC",
		Platform:     "windows",
		Tool:         protocol.ToolCodex,
		ProjectPath:  "/work/PrismKit",
		ProjectName:  "PrismKit",
		GitBranch:    "main",
		Title:        "Settings Parity",
		Models:       []string{"gpt-5"},
		TouchedFiles: []string{"internal/config/config.go"},
		StartedAtMs:  1_700_000_000_000,
		UpdatedAtMs:  1_700_000_010_000,
		TurnCount:    turnCount,
		Turns:        turns,
	}
}

func TestFormatMarkdownWithOptionsAllCombos(t *testing.T) {
	sess := makeSampleMarkdownSession(2)

	// (true, true) matches FormatMarkdown
	bothOn := FormatMarkdownWithOptions(sess, true, true)
	if bothOn != FormatMarkdown(sess) {
		t.Fatalf("FormatMarkdownWithOptions(true, true) != FormatMarkdown")
	}
	for _, want := range []string{
		"# Settings Parity",
		"- **Global ID**: `win-local:codex:sess-42`",
		"- **Node**:",
		"- **Tool**:",
		"- **Project**: `/work/PrismKit`",
		"- **Branch**: `main`",
		"- **Models**: gpt-5",
		"- **Touched Files**:",
		"### Tools",
		"`read_file(config.go)`",
		"User prompt 1",
		"Assistant reply 2",
	} {
		if !strings.Contains(bothOn, want) {
			t.Fatalf("bothOn missing %q:\n%s", want, bothOn)
		}
	}

	// (false, true) omits metadata header, keeps tool summary
	noHeaderKeepTools := FormatMarkdownWithOptions(sess, false, true)
	if !strings.Contains(noHeaderKeepTools, "# Settings Parity") {
		t.Fatalf("noHeaderKeepTools missing title")
	}
	for _, forbid := range []string{"- **Global ID**:", "- **Node**:", "- **Tool**:", "- **Project**:", "- **Branch**:", "- **Models**:", "- **Touched Files**:"} {
		if strings.Contains(noHeaderKeepTools, forbid) {
			t.Fatalf("noHeaderKeepTools unexpectedly contains %q", forbid)
		}
	}
	if !strings.Contains(noHeaderKeepTools, "### Tools") || !strings.Contains(noHeaderKeepTools, "`read_file(config.go)`") {
		t.Fatalf("noHeaderKeepTools missing tools block")
	}

	// (true, false) keeps metadata header, omits tool summary
	keepHeaderNoTools := FormatMarkdownWithOptions(sess, true, false)
	if !strings.Contains(keepHeaderNoTools, "- **Global ID**: `win-local:codex:sess-42`") || !strings.Contains(keepHeaderNoTools, "- **Touched Files**:") {
		t.Fatalf("keepHeaderNoTools missing metadata header")
	}
	if strings.Contains(keepHeaderNoTools, "### Tools") || strings.Contains(keepHeaderNoTools, "read_file(config.go)") {
		t.Fatalf("keepHeaderNoTools unexpectedly contains tools block")
	}
	if !strings.Contains(keepHeaderNoTools, "User prompt 1") || !strings.Contains(keepHeaderNoTools, "Assistant reply 1") {
		t.Fatalf("keepHeaderNoTools missing turn body")
	}

	// (false, false) omits both metadata header and tool summary
	bothOff := FormatMarkdownWithOptions(sess, false, false)
	if !strings.Contains(bothOff, "# Settings Parity") || !strings.Contains(bothOff, "## Turn 1") || !strings.Contains(bothOff, "## Turn 2") {
		t.Fatalf("bothOff missing title or turn headings")
	}
	for _, forbid := range []string{"- **Global ID**:", "- **Touched Files**:", "### Tools", "read_file(config.go)"} {
		if strings.Contains(bothOff, forbid) {
			t.Fatalf("bothOff unexpectedly contains %q", forbid)
		}
	}
}

func TestFormatHandoffMarkdownAllVsLastTurns(t *testing.T) {
	sess := makeSampleMarkdownSession(4)

	allTurns := FormatHandoffMarkdown(sess, 0)
	for _, want := range []string{"- **Total Turns**: 4 (showing all 4)", "### Turn 1", "### Turn 2", "### Turn 3", "### Turn 4"} {
		if !strings.Contains(allTurns, want) {
			t.Fatalf("allTurns missing %q:\n%s", want, allTurns)
		}
	}

	lastTwo := FormatHandoffMarkdown(sess, 2)
	if !strings.Contains(lastTwo, "- **Total Turns**: 4 (showing last 2)") {
		t.Fatalf("lastTwo missing total line:\n%s", lastTwo)
	}
	if strings.Contains(lastTwo, "### Turn 1") || strings.Contains(lastTwo, "### Turn 2") {
		t.Fatalf("lastTwo unexpectedly included older turns:\n%s", lastTwo)
	}
	if !strings.Contains(lastTwo, "### Turn 3") || !strings.Contains(lastTwo, "### Turn 4") {
		t.Fatalf("lastTwo missing recent turns:\n%s", lastTwo)
	}
}

func TestStatusSnapshotDatabaseAndToolStatsDetection(t *testing.T) {
	h := newTestHub(t, "stats-box", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))

	wantDBPath := filepath.Join(h.DataDir(), "hub.sqlite")
	info, err := os.Stat(wantDBPath)
	if err != nil {
		t.Fatalf("expected hub.sqlite on disk: %v", err)
	}
	st := h.StatusSnapshot()
	if st.DatabasePath != wantDBPath {
		t.Fatalf("expected DatabasePath=%q, got %q", wantDBPath, st.DatabasePath)
	}
	if st.DatabaseSizeBytes != info.Size() || st.DatabaseSizeBytes <= 0 {
		t.Fatalf("expected DatabaseSizeBytes=%d (>0), got %d", info.Size(), st.DatabaseSizeBytes)
	}

	// Create a tool dir on disk with zero sessions and an enabled custom source containing Aider history.
	claudeDir := filepath.Join(h.HomeDir(), ".claude", "projects")
	customDir := filepath.Join(t.TempDir(), "custom-aider")
	if err := os.MkdirAll(claudeDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(customDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(customDir, ".aider.chat.history.md"), []byte("# aider"), 0o644); err != nil {
		t.Fatal(err)
	}

	if err := h.UpdateConfig(func(c *config.NodeConfig) {
		c.CustomSources = []config.CustomSource{
			{ID: "cs1", Name: "Custom Aider", DirectoryPath: customDir, Enabled: true},
		}
	}); err != nil {
		t.Fatalf("UpdateConfig: %v", err)
	}

	// Verify Hub.Config() deep-copies CustomSources.
	cfgCopy := h.Config()
	cfgCopy.CustomSources[0].Name = "Mutated"
	if got := h.Config().CustomSources[0].Name; got != "Custom Aider" {
		t.Fatalf("Config() did not deep-copy CustomSources: got %q", got)
	}

	statsMap := make(map[string]ToolStat)
	for _, ts := range h.ToolStats() {
		statsMap[ts.ID] = ts
	}
	if !statsMap[protocol.ToolClaude].Detected || statsMap[protocol.ToolClaude].Count != 0 {
		t.Fatalf("expected claude detected with 0 sessions, got %+v", statsMap[protocol.ToolClaude])
	}
	if !statsMap[protocol.ToolAider].Detected || !statsMap[protocol.ToolCustom].Detected {
		t.Fatalf("expected aider and custom detected from enabled CustomSource, got aider=%+v custom=%+v", statsMap[protocol.ToolAider], statsMap[protocol.ToolCustom])
	}

	// Disabling the custom source clears detection for aider and custom.
	if err := h.UpdateConfig(func(c *config.NodeConfig) {
		c.CustomSources[0].Enabled = false
	}); err != nil {
		t.Fatalf("UpdateConfig disable: %v", err)
	}
	statsMap = make(map[string]ToolStat)
	for _, ts := range h.ToolStats() {
		statsMap[ts.ID] = ts
	}
	if statsMap[protocol.ToolAider].Detected || statsMap[protocol.ToolCustom].Detected {
		t.Fatalf("expected aider and custom undetected after disabling CustomSource, got aider=%+v custom=%+v", statsMap[protocol.ToolAider], statsMap[protocol.ToolCustom])
	}
}

func TestPairByURIReturnsPromptlyWhileChangesDelayed(t *testing.T) {
	peerDir := t.TempDir()
	peerID, err := protocol.LoadOrCreateIdentity(peerDir)
	if err != nil {
		t.Fatal(err)
	}
	peerID.NodeName = "DelayedPeer"
	peerID.Platform = "linux"
	pairCode := "123456"
	if err := protocol.SavePairTicket(peerDir, &protocol.PairTicket{
		Code:        pairCode,
		CreatedAtMs: time.Now().UnixMilli(),
		ExpiresAtMs: time.Now().Add(5 * time.Minute).UnixMilli(),
	}); err != nil {
		t.Fatal(err)
	}

	changesStarted := make(chan struct{}, 1)
	releaseChanges := make(chan struct{})
	var releaseOnce sync.Once
	defer releaseOnce.Do(func() { close(releaseChanges) })

	sess := protocol.CanonicalSession{
		GlobalID:     peerID.NodeID + ":s1",
		RawSessionID: "s1",
		NodeID:       peerID.NodeID,
		NodeName:     peerID.NodeName,
		Platform:     "linux",
		Tool:         protocol.ToolClaude,
		Title:        "Async Initial Sync",
		UpdatedAtMs:  5000,
		TurnCount:    1,
		Turns:        []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 5000, UserText: "hi", AssistantText: "hello"}},
	}

	var srv *httptest.Server
	baseSrv := protocol.NewServer(protocol.ServerConfig{
		DataDir:  peerDir,
		Identity: peerID,
		AllowLAN: true,
		Provider: stubChangesProvider{fn: func(sinceMs int64) ([]protocol.CanonicalSession, int64, bool, error) {
			select {
			case changesStarted <- struct{}{}:
			default:
			}
			<-releaseChanges
			if sinceMs >= 5000 {
				return []protocol.CanonicalSession{}, sinceMs, false, nil
			}
			return []protocol.CanonicalSession{sess}, 5000, false, nil
		}},
	})
	srv = httptest.NewServer(baseSrv)
	defer srv.Close()

	master := newTestHub(t, "MasterFast", config.RoleMaster, false, config.SyncIncrementalMirror, 0, 0)
	defer master.Close()

	hostPort := strings.TrimPrefix(srv.URL, "http://")
	start := time.Now()
	paired, err := master.PairByURI(context.Background(), hostPort, pairCode)
	elapsed := time.Since(start)
	if err != nil {
		t.Fatalf("PairByURI failed: %v", err)
	}
	if elapsed >= 500*time.Millisecond {
		t.Fatalf("PairByURI blocked on initial sync for %v", elapsed)
	}

	select {
	case <-changesStarted:
	case <-time.After(2 * time.Second):
		t.Fatalf("expected async initial sync to call /v1/sessions/changes")
	}
	if !master.NodeStates()[paired.NodeID].Syncing {
		t.Fatalf("expected node state Syncing=true while background sync is in progress")
	}

	releaseOnce.Do(func() { close(releaseChanges) })

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if _, ok := master.LoadSessionDetail(context.Background(), sess.GlobalID); ok {
			if !master.NodeStates()[paired.NodeID].Syncing {
				return
			}
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("expected background sync to finish and store session %s", sess.GlobalID)
}

func TestSyncNodePersistsCursorPerPageOnFailure(t *testing.T) {
	peerDir := t.TempDir()
	peerID, err := protocol.LoadOrCreateIdentity(peerDir)
	if err != nil {
		t.Fatal(err)
	}
	peerID.NodeName = "PagedPeer"
	peerID.Platform = "windows"
	pairCode := "654321"
	if err := protocol.SavePairTicket(peerDir, &protocol.PairTicket{
		Code:        pairCode,
		CreatedAtMs: time.Now().UnixMilli(),
		ExpiresAtMs: time.Now().Add(5 * time.Minute).UnixMilli(),
	}); err != nil {
		t.Fatal(err)
	}

	var failPage2 atomic.Bool
	failPage2.Store(true)
	var mu sync.Mutex
	var seenSince []int64

	s1 := protocol.CanonicalSession{
		GlobalID:     peerID.NodeID + ":p1",
		RawSessionID: "p1",
		NodeID:       peerID.NodeID,
		NodeName:     peerID.NodeName,
		Platform:     "windows",
		Tool:         protocol.ToolCodex,
		Title:        "Page One",
		UpdatedAtMs:  2000,
		TurnCount:    1,
		Turns:        []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 2000, UserText: "one", AssistantText: "1"}},
	}
	s2 := protocol.CanonicalSession{
		GlobalID:     peerID.NodeID + ":p2",
		RawSessionID: "p2",
		NodeID:       peerID.NodeID,
		NodeName:     peerID.NodeName,
		Platform:     "windows",
		Tool:         protocol.ToolCodex,
		Title:        "Page Two",
		UpdatedAtMs:  4000,
		TurnCount:    1,
		Turns:        []protocol.CanonicalTurn{{TurnIndex: 1, TimestampMs: 4000, UserText: "two", AssistantText: "2"}},
	}

	baseSrv := protocol.NewServer(protocol.ServerConfig{
		DataDir:  peerDir,
		Identity: peerID,
		AllowLAN: true,
		Provider: stubChangesProvider{fn: func(sinceMs int64) ([]protocol.CanonicalSession, int64, bool, error) {
			mu.Lock()
			seenSince = append(seenSince, sinceMs)
			mu.Unlock()
			if sinceMs < 2000 {
				return []protocol.CanonicalSession{s1}, 2000, true, nil
			}
			if failPage2.Load() {
				return nil, sinceMs, false, fmt.Errorf("simulated page 2 boom")
			}
			if sinceMs < 4000 {
				return []protocol.CanonicalSession{s2}, 4000, false, nil
			}
			return []protocol.CanonicalSession{}, sinceMs, false, nil
		}},
	})
	srv := httptest.NewServer(baseSrv)
	defer srv.Close()

	master := newTestHub(t, "MasterPaged", config.RoleMaster, false, config.SyncLiveQueryOnly, 0, 0)
	defer master.Close()

	paired, err := master.PairByURI(context.Background(), strings.TrimPrefix(srv.URL, "http://"), pairCode)
	if err != nil {
		t.Fatalf("PairByURI: %v", err)
	}

	_, err = master.SyncNode(context.Background(), paired.NodeID)
	if err == nil || !strings.Contains(err.Error(), "simulated page 2 boom") {
		t.Fatalf("expected page 2 error, got %v", err)
	}
	cur, found, cerr := master.Store().GetNodeCursor(paired.NodeID)
	if cerr != nil || !found || cur.LastCursorMs != 2000 || cur.CachedSessionCount != 1 {
		t.Fatalf("expected persisted store cursor=2000 count=1 after page 2 failure, got found=%v cur=%+v err=%v", found, cur, cerr)
	}
	if cfgNode := master.PairedNodes()[0]; cfgNode.LastCursorMs != 2000 || cfgNode.CachedSessionCount != 1 {
		t.Fatalf("expected persisted config cursor=2000 count=1, got %+v", cfgNode)
	}

	failPage2.Store(false)
	mu.Lock()
	seenSince = nil
	mu.Unlock()

	if _, err := master.SyncNode(context.Background(), paired.NodeID); err != nil {
		t.Fatalf("retry SyncNode failed: %v", err)
	}
	mu.Lock()
	firstRetrySince := int64(-1)
	if len(seenSince) > 0 {
		firstRetrySince = seenSince[0]
	}
	mu.Unlock()
	if firstRetrySince != 2000 {
		t.Fatalf("expected retry to resume from since=2000, got %s", strconv.FormatInt(firstRetrySince, 10))
	}
	if _, ok := master.LoadSessionDetail(context.Background(), s2.GlobalID); !ok {
		t.Fatalf("expected page 2 session stored after retry")
	}
}

type stubChangesProvider struct {
	fn func(sinceMs int64) ([]protocol.CanonicalSession, int64, bool, error)
}

func (p stubChangesProvider) ListSessions(_ *protocol.NodeIdentity) ([]protocol.CanonicalSession, error) {
	return []protocol.CanonicalSession{}, nil
}

func (p stubChangesProvider) ListChangedSessions(_ *protocol.NodeIdentity, sinceMs int64, _ int, _ bool, _ string) ([]protocol.CanonicalSession, int64, bool, error) {
	return p.fn(sinceMs)
}
