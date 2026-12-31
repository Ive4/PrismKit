// SPDX-License-Identifier: MIT
package hub

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

func TestSyncNodeWeakNetLargeScaleAndSameMsTies(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	workerDir := t.TempDir()
	worker, err := New(Options{DataDir: workerDir, HomeDir: t.TempDir(), DisableUDP: true, DisableAutoSync: true})
	if err != nil {
		t.Fatalf("new worker: %v", err)
	}
	if err := worker.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleNode
		c.Port = 0
		c.AllowLAN = true
	}); err != nil {
		t.Fatalf("worker config: %v", err)
	}
	if err := worker.Start(ctx); err != nil {
		t.Fatalf("worker start: %v", err)
	}
	defer func() { _ = worker.Stop(context.Background()) }()

	workerID := worker.Identity()
	const totalSessions = 1050
	const tieCount = 300
	batch := make([]protocol.CanonicalSession, 0, totalSessions)
	for i := 0; i < totalSessions; i++ {
		var ts int64
		if i < tieCount {
			ts = 1_700_000_000_000
		} else {
			ts = 1_700_000_000_000 + int64(i)
		}
		gid := fmt.Sprintf("%s:claude:s-%04d", workerID.NodeID, i)
		batch = append(batch, protocol.CanonicalSession{
			GlobalID:     gid,
			RawSessionID: fmt.Sprintf("s-%04d", i),
			NodeID:       workerID.NodeID,
			NodeName:     workerID.NodeName,
			Platform:     "linux",
			Tool:         "claude",
			Title:        fmt.Sprintf("Session %04d", i),
			StartedAtMs:  ts - 10,
			UpdatedAtMs:  ts,
			TurnCount:    1,
			Turns: []protocol.CanonicalTurn{
				{TurnIndex: 1, TimestampMs: ts, UserText: fmt.Sprintf("user %d", i), AssistantText: fmt.Sprintf("assistant %d", i)},
			},
		})
	}
	if _, err := worker.Store().UpsertSessions(batch, ""); err != nil {
		t.Fatalf("seed worker sessions: %v", err)
	}

	masterDir := t.TempDir()
	master, err := New(Options{DataDir: masterDir, HomeDir: t.TempDir(), DisableUDP: true, DisableAutoSync: true})
	if err != nil {
		t.Fatalf("new master: %v", err)
	}
	if err := master.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleMaster
		c.GatewayEnabled = false
		c.SyncMode = config.SyncIncrementalMirror
	}); err != nil {
		t.Fatalf("master config: %v", err)
	}
	if err := master.Start(ctx); err != nil {
		t.Fatalf("master start: %v", err)
	}
	defer func() { _ = master.Stop(context.Background()) }()

	code, _, _, err := worker.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("worker ticket: %v", err)
	}
	paired, err := master.PairByURI(ctx, fmt.Sprintf("127.0.0.1:%d", worker.WorkerPort()), code)
	if err != nil {
		t.Fatalf("pair: %v", err)
	}

	// Single SyncNode call must break past the old 400-session cap and handle 300 same-ms ties cleanly.
	if _, err := master.SyncNode(ctx, paired.NodeID); err != nil {
		t.Fatalf("SyncNode failed: %v", err)
	}

	counts, err := master.Store().CountsByNode()
	if err != nil {
		t.Fatalf("CountsByNode: %v", err)
	}
	if got := counts[workerID.NodeID]; got != totalSessions {
		t.Fatalf("expected %d synced sessions, got %d", totalSessions, got)
	}
	if pending := master.Store().CountPendingTurnHydrations(workerID.NodeID); pending != 0 {
		t.Fatalf("expected 0 pending turn hydrations, got %d", pending)
	}
	// Verify both oldest tied session and newest session have hydrated turns.
	oldestID := fmt.Sprintf("%s:claude:s-0000", workerID.NodeID)
	newestID := fmt.Sprintf("%s:claude:s-%04d", workerID.NodeID, totalSessions-1)
	for _, gid := range []string{oldestID, newestID} {
		det, ok, err := master.Store().SessionDetail(gid)
		if err != nil || !ok || det == nil || len(det.Turns) != 1 {
			t.Fatalf("expected hydrated turn for %s, got ok=%v err=%v", gid, ok, err)
		}
	}
}

func TestSyncNodeGiantSessionSlicedResumeAndTransientRetry(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	workerDir := t.TempDir()
	worker, err := New(Options{DataDir: workerDir, HomeDir: t.TempDir(), DisableUDP: true, DisableAutoSync: true})
	if err != nil {
		t.Fatalf("new worker: %v", err)
	}
	if err := worker.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleNode
		c.AllowLAN = true
	}); err != nil {
		t.Fatalf("worker config: %v", err)
	}
	defer func() { _ = worker.Store().Close() }()
	workerID := worker.Identity()

	// Seed a giant session (~240 KB raw) + a small newer session.
	const giantTurns = 60
	turns := make([]protocol.CanonicalTurn, 0, giantTurns)
	chunk := strings.Repeat("Z", 3800)
	for i := 1; i <= giantTurns; i++ {
		turns = append(turns, protocol.CanonicalTurn{
			TurnIndex:     i,
			TimestampMs:   1_700_000_010_000 + int64(i),
			UserText:      fmt.Sprintf("turn-%02d-q", i),
			AssistantText: fmt.Sprintf("turn-%02d-%s", i, chunk),
		})
	}
	giantID := fmt.Sprintf("%s:codex:giant", workerID.NodeID)
	newestID := fmt.Sprintf("%s:codex:newest", workerID.NodeID)
	if _, err := worker.Store().UpsertSessions([]protocol.CanonicalSession{
		{
			GlobalID:     giantID,
			RawSessionID: "giant",
			NodeID:       workerID.NodeID,
			NodeName:     workerID.NodeName,
			Platform:     "linux",
			Tool:         "codex",
			Title:        "Giant Session",
			StartedAtMs:  1_700_000_010_000,
			UpdatedAtMs:  1_700_000_010_500,
			TurnCount:    giantTurns,
			Turns:        turns,
		},
		{
			GlobalID:     newestID,
			RawSessionID: "newest",
			NodeID:       workerID.NodeID,
			NodeName:     workerID.NodeName,
			Platform:     "linux",
			Tool:         "codex",
			Title:        "Newest Session",
			StartedAtMs:  1_700_000_020_000,
			UpdatedAtMs:  1_700_000_020_000,
			TurnCount:    1,
			Turns: []protocol.CanonicalTurn{
				{TurnIndex: 1, TimestampMs: 1_700_000_020_000, UserText: "latest q", AssistantText: "latest a"},
			},
		},
	}, ""); err != nil {
		t.Fatalf("seed giant sessions: %v", err)
	}

	// Wrap workerServer with a proxy that forces 16KB slices and injects transient 503 errors.
	var batchCalls atomic.Int32
	var mu sync.Mutex
	var firstRequestedIDs []string
	var sawAfterTurn bool

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/sessions/batch" {
			callNum := batchCalls.Add(1)
			raw, _ := io.ReadAll(r.Body)
			var req protocol.BatchTurnsRequest
			_ = json.Unmarshal(raw, &req)
			mu.Lock()
			if len(firstRequestedIDs) == 0 {
				for _, it := range req.Items {
					firstRequestedIDs = append(firstRequestedIDs, it.ID)
				}
			}
			for _, it := range req.Items {
				if it.AfterTurn != nil {
					sawAfterTurn = true
				}
			}
			mu.Unlock()
			if callNum == 2 {
				w.Header().Set("Content-Type", "application/json")
				w.WriteHeader(http.StatusServiceUnavailable)
				_, _ = w.Write([]byte(`{"ok":false,"error":"simulated transient 503"}`))
				return
			}
			// Rewrite max_bytes? Cannot mutate signed body hash, so serve directly via store with 16KB cap.
			req.MaxBytes = protocol.MinBatchMaxBytes
			resp, err := worker.Store().LoadBatchTurns(req, false, workerID.NodeID)
			if err != nil {
				w.WriteHeader(http.StatusInternalServerError)
				return
			}
			resp.NodeID = workerID.NodeID
			resp.NodeName = workerID.NodeName
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(resp)
			return
		}
		worker.workerServer.ServeHTTP(w, r)
	}))
	defer srv.Close()

	masterDir := t.TempDir()
	master, err := New(Options{DataDir: masterDir, HomeDir: t.TempDir(), DisableUDP: true, DisableAutoSync: true})
	if err != nil {
		t.Fatalf("new master: %v", err)
	}
	if err := master.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleMaster
		c.GatewayEnabled = false
		c.SyncMode = config.SyncIncrementalMirror
	}); err != nil {
		t.Fatalf("master config: %v", err)
	}
	defer func() { _ = master.Stop(context.Background()) }()
	defer func() { _ = master.Store().Close() }()

	code, _, _, err := worker.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("worker ticket: %v", err)
	}
	hostPort := strings.TrimPrefix(srv.URL, "http://")
	paired, err := master.PairByURI(ctx, hostPort, code)
	if err != nil {
		t.Fatalf("pair: %v", err)
	}

	if _, err := master.SyncNode(ctx, paired.NodeID); err != nil {
		t.Fatalf("SyncNode failed: %v", err)
	}

	mu.Lock()
	firstID := ""
	if len(firstRequestedIDs) > 0 {
		firstID = firstRequestedIDs[0]
	}
	gotAfterTurn := sawAfterTurn
	mu.Unlock()

	if firstID != newestID {
		t.Fatalf("expected newest session hydrated first (%s), got %s", newestID, firstID)
	}
	if !gotAfterTurn {
		t.Fatalf("expected sliced resume request with after_turn cursor")
	}

	det, ok, err := master.Store().SessionDetail(giantID)
	if err != nil || !ok || det == nil {
		t.Fatalf("giant session missing: ok=%v err=%v", ok, err)
	}
	if len(det.Turns) != giantTurns {
		t.Fatalf("expected %d turns hydrated for giant session, got %d", giantTurns, len(det.Turns))
	}
	if pending := master.Store().CountPendingTurnHydrations(workerID.NodeID); pending != 0 {
		t.Fatalf("expected 0 pending turns after completion, got %d", pending)
	}
}

func TestLoadSessionDetailOnDemandHydration(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	workerDir := t.TempDir()
	worker, err := New(Options{DataDir: workerDir, HomeDir: t.TempDir(), DisableUDP: true, DisableAutoSync: true})
	if err != nil {
		t.Fatalf("new worker: %v", err)
	}
	if err := worker.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleNode
		c.AllowLAN = true
	}); err != nil {
		t.Fatalf("worker config: %v", err)
	}
	if err := worker.Start(ctx); err != nil {
		t.Fatalf("worker start: %v", err)
	}
	defer func() { _ = worker.Stop(context.Background()) }()

	workerID := worker.Identity()
	gid := fmt.Sprintf("%s:claude:on-demand", workerID.NodeID)
	sess := protocol.CanonicalSession{
		GlobalID:     gid,
		RawSessionID: "on-demand",
		NodeID:       workerID.NodeID,
		NodeName:     workerID.NodeName,
		Platform:     "linux",
		Tool:         "claude",
		Title:        "On Demand",
		StartedAtMs:  1_700_000_000_000,
		UpdatedAtMs:  1_700_000_001_000,
		TurnCount:    2,
		Turns: []protocol.CanonicalTurn{
			{TurnIndex: 1, TimestampMs: 1_700_000_000_100, UserText: "u1", AssistantText: "a1"},
			{TurnIndex: 2, TimestampMs: 1_700_000_000_200, UserText: "u2", AssistantText: "a2"},
		},
	}
	if _, err := worker.Store().UpsertSessions([]protocol.CanonicalSession{sess}, ""); err != nil {
		t.Fatalf("seed worker: %v", err)
	}

	masterDir := t.TempDir()
	master, err := New(Options{DataDir: masterDir, HomeDir: t.TempDir(), DisableUDP: true, DisableAutoSync: true})
	if err != nil {
		t.Fatalf("new master: %v", err)
	}
	if err := master.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = config.RoleMaster
		c.GatewayEnabled = false
		c.SyncMode = config.SyncIncrementalMirror
	}); err != nil {
		t.Fatalf("master config: %v", err)
	}
	defer func() { _ = master.Stop(context.Background()) }()
	defer func() { _ = master.Store().Close() }()

	code, _, _, err := worker.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("ticket: %v", err)
	}
	paired, err := master.PairByURI(ctx, fmt.Sprintf("127.0.0.1:%d", worker.WorkerPort()), code)
	if err != nil {
		t.Fatalf("pair: %v", err)
	}

	// Insert only summary locally (simulating user clicking before Phase 2 finishes).
	if _, err := master.Store().UpsertSessionSummaries([]protocol.CanonicalSession{sess.Summary()}, paired.NodeID); err != nil {
		t.Fatalf("seed summary: %v", err)
	}
	exists, hydrated, _, _ := master.Store().IsSessionTurnsHydrated(gid)
	if !exists || hydrated {
		t.Fatalf("expected unhydrated summary row, got exists=%v hydrated=%v", exists, hydrated)
	}

	det, ok := master.LoadSessionDetail(ctx, gid)
	if !ok || det == nil || len(det.Turns) != 2 {
		t.Fatalf("expected on-demand hydration to return 2 turns, got ok=%v turns=%v", ok, det)
	}
	if _, hydratedAfter, _, _ := master.Store().IsSessionTurnsHydrated(gid); !hydratedAfter {
		t.Fatalf("expected local session marked hydrated after on-demand fetch")
	}
}
