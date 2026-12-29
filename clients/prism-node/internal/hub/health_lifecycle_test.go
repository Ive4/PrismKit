// SPDX-License-Identifier: MIT
package hub

import (
	"context"
	"encoding/json"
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

func hostPortFromServer(s *httptest.Server) string {
	return strings.TrimPrefix(s.URL, "http://")
}

func TestHealthSingleFlightCooldownAndBackoff(t *testing.T) {
	var healthCalls atomic.Int32
	var statusCode atomic.Int32
	statusCode.Store(http.StatusOK)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/health" {
			healthCalls.Add(1)
			time.Sleep(60 * time.Millisecond)
			if statusCode.Load() != http.StatusOK {
				http.Error(w, "boom", int(statusCode.Load()))
				return
			}
			_ = json.NewEncoder(w).Encode(protocol.HealthResponse{
				OK:       true,
				NodeID:   "peer-1",
				RoleMode: config.RoleNode,
			})
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()

	h := newTestHub(t, "master-health", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	_ = h.UpdateConfig(func(c *config.NodeConfig) {
		c.PairedNodes = []config.PairedNode{{
			NodeID:   "peer-1",
			NodeName: "Peer 1",
			HostPort: hostPortFromServer(srv),
			Enabled:  true,
		}}
	})

	// 1. Single-flight coalescing across 5 concurrent callers.
	var wg sync.WaitGroup
	for i := 0; i < 5; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			h.CheckNodesHealthIfStale(context.Background(), 10*time.Second, false)
		}()
	}
	wg.Wait()
	if got := healthCalls.Load(); got != 1 {
		t.Fatalf("expected 1 single-flight health probe, got %d", got)
	}
	st := h.NodeStates()["peer-1"]
	if !st.Online || st.ConsecutiveFailures != 0 || st.LastCheckedMs == 0 {
		t.Fatalf("unexpected online state: %+v", st)
	}

	// 2. Cooldown skip within minAge.
	h.CheckNodesHealthIfStale(context.Background(), 10*time.Second, false)
	if got := healthCalls.Load(); got != 1 {
		t.Fatalf("expected cooldown skip (still 1 probe), got %d", got)
	}

	// 3. 3 consecutive failures activate 5-min backoff.
	statusCode.Store(http.StatusInternalServerError)
	for i := 0; i < 3; i++ {
		h.CheckNodesHealthIfStale(context.Background(), 0, true)
	}
	if got := healthCalls.Load(); got != 4 {
		t.Fatalf("expected 4 probes total after 3 forced failures, got %d", got)
	}
	st = h.NodeStates()["peer-1"]
	if st.Online || st.ConsecutiveFailures != 3 {
		t.Fatalf("expected offline with ConsecutiveFailures=3, got %+v", st)
	}

	// Backoff blocks non-forced probe even when minAge == 0.
	h.CheckNodesHealthIfStale(context.Background(), 0, false)
	if got := healthCalls.Load(); got != 4 {
		t.Fatalf("expected 5-min backoff to skip probe, got %d", got)
	}

	// 4. forceBypassBackoff overrides backoff; recovery resets ConsecutiveFailures.
	statusCode.Store(http.StatusOK)
	h.CheckNodesHealthIfStale(context.Background(), 0, true)
	if got := healthCalls.Load(); got != 5 {
		t.Fatalf("expected forced probe to execute (5 total), got %d", got)
	}
	st = h.NodeStates()["peer-1"]
	if !st.Online || st.ConsecutiveFailures != 0 {
		t.Fatalf("expected recovered online state with ConsecutiveFailures=0, got %+v", st)
	}
}

func TestStartupSilentSyncSkipsOfflineAndCancelsOnManualSync(t *testing.T) {
	origDelay := startupSilentSyncDelay
	startupSilentSyncDelay = 120 * time.Millisecond
	defer func() { startupSilentSyncDelay = origDelay }()

	var onlineChanges atomic.Int32
	var offlineChanges atomic.Int32

	onlineSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/health":
			_ = json.NewEncoder(w).Encode(protocol.HealthResponse{OK: true, NodeID: "online-1", RoleMode: config.RoleNode})
		case "/v1/sessions/changes":
			onlineChanges.Add(1)
			_ = json.NewEncoder(w).Encode(protocol.ChangesResponse{OK: true, Sessions: []protocol.CanonicalSession{}, NextCursorMs: 0, HasMore: false})
		default:
			http.NotFound(w, r)
		}
	}))
	defer onlineSrv.Close()

	offlineSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/health":
			http.Error(w, "offline", http.StatusServiceUnavailable)
		case "/v1/sessions/changes":
			offlineChanges.Add(1)
			http.Error(w, "offline", http.StatusServiceUnavailable)
		default:
			http.NotFound(w, r)
		}
	}))
	defer offlineSrv.Close()

	h := newTestHub(t, "master-startup", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	h.disableAutoSync = false
	_ = h.UpdateConfig(func(c *config.NodeConfig) {
		c.PairedNodes = []config.PairedNode{
			{NodeID: "online-1", NodeName: "Online", HostPort: hostPortFromServer(onlineSrv), Enabled: true},
			{NodeID: "offline-1", NodeName: "Offline", HostPort: hostPortFromServer(offlineSrv), Enabled: true},
		}
	})

	if err := h.Start(context.Background()); err != nil {
		t.Fatalf("Start: %v", err)
	}
	time.Sleep(350 * time.Millisecond)
	_ = h.Stop(context.Background())

	if onlineChanges.Load() < 1 {
		t.Fatalf("expected startup silent sync to pull online node, got %d", onlineChanges.Load())
	}
	if offlineChanges.Load() != 0 {
		t.Fatalf("expected startup silent sync to skip recently-confirmed offline node, got %d", offlineChanges.Load())
	}

	// Subtest: manual SyncAllNodes before T=+delay cancels startup silent sync.
	var cancelChanges atomic.Int32
	cancelSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/health":
			_ = json.NewEncoder(w).Encode(protocol.HealthResponse{OK: true, NodeID: "c-1", RoleMode: config.RoleNode})
		case "/v1/sessions/changes":
			cancelChanges.Add(1)
			_ = json.NewEncoder(w).Encode(protocol.ChangesResponse{OK: true, Sessions: []protocol.CanonicalSession{}})
		default:
			http.NotFound(w, r)
		}
	}))
	defer cancelSrv.Close()

	startupSilentSyncDelay = 200 * time.Millisecond
	h2 := newTestHub(t, "master-cancel", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	h2.disableAutoSync = false
	_ = h2.UpdateConfig(func(c *config.NodeConfig) {
		c.PairedNodes = []config.PairedNode{
			{NodeID: "c-1", NodeName: "CancelTest", HostPort: hostPortFromServer(cancelSrv), Enabled: true},
		}
	})
	if err := h2.Start(context.Background()); err != nil {
		t.Fatalf("Start h2: %v", err)
	}
	_, _ = h2.SyncAllNodes(context.Background(), false, false)
	if got := cancelChanges.Load(); got != 1 {
		t.Fatalf("expected 1 manual sync call, got %d", got)
	}
	time.Sleep(320 * time.Millisecond)
	_ = h2.Stop(context.Background())
	if got := cancelChanges.Load(); got != 1 {
		t.Fatalf("expected startup silent sync cancelled after manual sync (still 1), got %d", got)
	}
}

func TestSetUIVisibleHealthTicker(t *testing.T) {
	origInterval := healthPollInterval
	healthPollInterval = 40 * time.Millisecond
	defer func() { healthPollInterval = origInterval }()

	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/health" {
			calls.Add(1)
			_ = json.NewEncoder(w).Encode(protocol.HealthResponse{OK: true, NodeID: "p-vis", RoleMode: config.RoleNode})
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()

	h := newTestHub(t, "master-vis", config.RoleMaster, false, config.SyncIncrementalMirror, pickFreePort(t), pickFreePort(t))
	_ = h.UpdateConfig(func(c *config.NodeConfig) {
		c.PairedNodes = []config.PairedNode{{
			NodeID:   "p-vis",
			NodeName: "Vis Peer",
			HostPort: hostPortFromServer(srv),
			Enabled:  true,
		}}
	})

	h.SetUIVisible(true)
	time.Sleep(150 * time.Millisecond)
	h.SetUIVisible(false)
	countAfterStop := calls.Load()
	if countAfterStop < 1 {
		t.Fatalf("expected visibility ticker to fire at least once while visible, got %d", countAfterStop)
	}
	time.Sleep(120 * time.Millisecond)
	if calls.Load() != countAfterStop {
		t.Fatalf("expected ticker stopped when hidden (got %d after stop, want %d)", calls.Load(), countAfterStop)
	}
}
