// SPDX-License-Identifier: MIT
package gateway

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type mockDelegate struct {
	lastSyncFull   bool
	lastDigestFilt QueryFilter
	lastQuickFlush bool
	lastExcerptArg [3]int
	lastHandoffN   int
}

func (m *mockDelegate) GatewayStatus(_ context.Context) StatusResponse {
	return StatusResponse{
		OK:                true,
		Enabled:           true,
		RoleMode:          "multi_master",
		SyncMode:          "incremental_mirror",
		LocalNodeID:       "node-aaa",
		NodeName:          "dev-box",
		Platform:          "windows",
		TotalSessionCount: 12,
		LocalSessionCount: 7,
		PairedNodeCount:   2,
		CountsByTool:      map[string]int{"codex": 5, "claude": 7},
	}
}

func (m *mockDelegate) GatewaySync(_ context.Context, _ bool, forceFullRescan bool) SyncResponse {
	m.lastSyncFull = forceFullRescan
	return SyncResponse{OK: true, Full: forceFullRescan, SyncedSessions: 3}
}

func (m *mockDelegate) GatewayDigest(_ context.Context, filter QueryFilter, quickFlush bool) DigestResponse {
	m.lastDigestFilt = filter
	m.lastQuickFlush = quickFlush
	return DigestResponse{
		OK:           true,
		Query:        filter.Query,
		TotalMatched: 1,
		FlushedNodes: quickFlush,
		Items: []DigestItem{
			{
				GlobalID:    "node-aaa:codex:s1",
				NodeID:      "node-aaa",
				NodeName:    "dev-box",
				Tool:        "codex",
				ProjectName: "prismkit",
				Title:       "Unified Multi-Master",
				TurnCount:   2,
				UpdatedAtMs: 1766900000000,
				Snippet:     "loop-free relay",
			},
		},
	}
}

func (m *mockDelegate) GatewayOutline(_ context.Context, globalID string) (*OutlineResponse, bool) {
	if globalID != "node-aaa:codex:s1" {
		return nil, false
	}
	return &OutlineResponse{
		OK:       true,
		GlobalID: globalID,
		NodeID:   "node-aaa",
		NodeName: "dev-box",
		Tool:     "codex",
		Title:    "Unified Multi-Master",
		Outline: []OutlineTurn{
			{TurnIndex: 1, UserPreview: "hi", AssistantPreview: "hello", ToolCount: 1, ApproxChars: 7},
		},
	}, true
}

func (m *mockDelegate) GatewayExcerpt(_ context.Context, globalID string, fromTurn, toTurn, maxChars int) (*ExcerptResponse, bool) {
	if globalID != "node-aaa:codex:s1" {
		return nil, false
	}
	m.lastExcerptArg = [3]int{fromTurn, toTurn, maxChars}
	return &ExcerptResponse{
		OK:       true,
		GlobalID: globalID,
		Title:    "Unified Multi-Master",
		Tool:     "codex",
		NodeName: "dev-box",
		FromTurn: fromTurn,
		ToTurn:   toTurn,
		MaxChars: maxChars,
		Turns: []protocol.CanonicalTurn{
			{TurnIndex: 1, UserText: "hi", AssistantText: "hello"},
		},
	}, true
}

func (m *mockDelegate) GatewayHandoff(_ context.Context, globalID string, lastTurns int) (*HandoffResponse, bool) {
	if globalID != "node-aaa:codex:s1" {
		return nil, false
	}
	m.lastHandoffN = lastTurns
	return &HandoffResponse{
		OK:       true,
		GlobalID: globalID,
		Markdown: "# Session Handoff: Unified Multi-Master\n",
	}, true
}

func TestGatewayLoopbackEnforcementAndCORS(t *testing.T) {
	del := &mockDelegate{}
	srv := NewServer(ServerConfig{Delegate: del})

	// Non-loopback RemoteAddr must be rejected with 403.
	req := httptest.NewRequest(http.MethodGet, "/v1/sessions/status", nil)
	req.RemoteAddr = "192.168.1.42:54321"
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for non-loopback IP, got %d", rec.Code)
	}

	// Cross-origin browser POST must be rejected with 403.
	reqPost := httptest.NewRequest(http.MethodPost, "/v1/sessions/sync", nil)
	reqPost.RemoteAddr = "127.0.0.1:54321"
	reqPost.Header.Set("Origin", "https://evil.example.com")
	recPost := httptest.NewRecorder()
	srv.ServeHTTP(recPost, reqPost)
	if recPost.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for cross-origin POST, got %d", recPost.Code)
	}

	// IPv6 loopback should be allowed.
	reqV6 := httptest.NewRequest(http.MethodGet, "/v1/sessions/status", nil)
	reqV6.RemoteAddr = "[::1]:54321"
	recV6 := httptest.NewRecorder()
	srv.ServeHTTP(recV6, reqV6)
	if recV6.Code != http.StatusOK {
		t.Fatalf("expected 200 for IPv6 loopback, got %d", recV6.Code)
	}
}

func TestGatewayLiveHTTPAndRoutes(t *testing.T) {
	del := &mockDelegate{}
	var openUICalled atomic.Int32
	shutdownCh := make(chan struct{}, 1)

	srv := NewServer(ServerConfig{
		Delegate:  del,
		UICapable: true,
		OnOpenUI: func() error {
			openUICalled.Add(1)
			return nil
		},
		OnShutdown: func() {
			select {
			case shutdownCh <- struct{}{}:
			default:
			}
		},
	})
	if err := srv.Start(0); err != nil {
		t.Fatalf("Start failed: %v", err)
	}
	defer srv.Stop(context.Background())

	port := srv.BoundPort()
	if port <= 0 || !srv.IsRunning() {
		t.Fatalf("expected running server with port > 0, got running=%v port=%d", srv.IsRunning(), port)
	}
	base := fmt.Sprintf("http://127.0.0.1:%d", port)
	client := &http.Client{Timeout: 5 * time.Second}
	defer client.CloseIdleConnections()

	// 1. /v1/sessions/status
	resp, err := client.Get(base + "/v1/sessions/status")
	if err != nil {
		t.Fatalf("GET status: %v", err)
	}
	var st StatusResponse
	if err := json.NewDecoder(resp.Body).Decode(&st); err != nil {
		t.Fatalf("decode status: %v", err)
	}
	resp.Body.Close()
	if !st.OK || st.GatewayPort != port || st.TotalSessionCount != 12 || st.RoleMode != "multi_master" {
		t.Fatalf("unexpected status: %+v", st)
	}

	// 2. POST /v1/sessions/sync?full=1
	resp, err = client.Post(base+"/v1/sessions/sync?full=1", "application/json", nil)
	if err != nil {
		t.Fatalf("POST sync: %v", err)
	}
	var syncResp SyncResponse
	if err := json.NewDecoder(resp.Body).Decode(&syncResp); err != nil {
		t.Fatalf("decode sync: %v", err)
	}
	resp.Body.Close()
	if !syncResp.OK || !syncResp.Full || !del.lastSyncFull {
		t.Fatalf("unexpected sync response: %+v", syncResp)
	}

	// 3. GET /v1/sessions/digest & /v1/sessions/search
	resp, err = client.Get(base + "/v1/sessions/search?q=relay&tool=codex,claude&node=node-aaa&project=prismkit&days=7&limit=10&no_flush=1")
	if err != nil {
		t.Fatalf("GET search: %v", err)
	}
	var dig DigestResponse
	if err := json.NewDecoder(resp.Body).Decode(&dig); err != nil {
		t.Fatalf("decode digest: %v", err)
	}
	resp.Body.Close()
	if !dig.OK || len(dig.Items) != 1 || dig.FlushedNodes {
		t.Fatalf("unexpected digest: %+v", dig)
	}
	if del.lastDigestFilt.Query != "relay" || len(del.lastDigestFilt.Tools) != 2 || del.lastDigestFilt.Days != 7 || del.lastDigestFilt.Limit != 10 {
		t.Fatalf("unexpected parsed filter: %+v", del.lastDigestFilt)
	}

	// 4. GET /v1/sessions/outline
	resp, err = client.Get(base + "/v1/sessions/outline?id=node-aaa:codex:s1")
	if err != nil {
		t.Fatalf("GET outline: %v", err)
	}
	var out OutlineResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatalf("decode outline: %v", err)
	}
	resp.Body.Close()
	if !out.OK || len(out.Outline) != 1 || out.Models == nil || out.TouchedFiles == nil {
		t.Fatalf("unexpected outline: %+v", out)
	}

	// 4b. Outline 404 & 400
	resp, _ = client.Get(base + "/v1/sessions/outline?id=missing")
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 for missing outline, got %d", resp.StatusCode)
	}
	resp, _ = client.Get(base + "/v1/sessions/outline")
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 for missing id, got %d", resp.StatusCode)
	}

	// 5. GET /v1/sessions/excerpt
	resp, err = client.Get(base + "/v1/sessions/excerpt?id=node-aaa:codex:s1&from=2&to=5&max_chars=3000")
	if err != nil {
		t.Fatalf("GET excerpt: %v", err)
	}
	var exc ExcerptResponse
	if err := json.NewDecoder(resp.Body).Decode(&exc); err != nil {
		t.Fatalf("decode excerpt: %v", err)
	}
	resp.Body.Close()
	if !exc.OK || del.lastExcerptArg != [3]int{2, 5, 3000} {
		t.Fatalf("unexpected excerpt: %+v args=%v", exc, del.lastExcerptArg)
	}

	// 6. GET /v1/sessions/handoff
	resp, err = client.Get(base + "/v1/sessions/handoff?id=node-aaa:codex:s1&last_turns=6")
	if err != nil {
		t.Fatalf("GET handoff: %v", err)
	}
	var ho HandoffResponse
	if err := json.NewDecoder(resp.Body).Decode(&ho); err != nil {
		t.Fatalf("decode handoff: %v", err)
	}
	resp.Body.Close()
	if !ho.OK || del.lastHandoffN != 6 || ho.Markdown == "" {
		t.Fatalf("unexpected handoff: %+v", ho)
	}

	// 7. Control routes
	resp, err = client.Get(base + "/v1/control/health")
	if err != nil {
		t.Fatalf("GET control/health: %v", err)
	}
	var ch ControlHealthResponse
	if err := json.NewDecoder(resp.Body).Decode(&ch); err != nil {
		t.Fatalf("decode control/health: %v", err)
	}
	resp.Body.Close()
	if !ch.OK || ch.PID <= 0 || !ch.UICapable || ch.RoleMode != "multi_master" {
		t.Fatalf("unexpected control health: %+v", ch)
	}

	resp, err = client.Post(base+"/v1/control/open-ui", "application/json", nil)
	if err != nil {
		t.Fatalf("POST open-ui: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || openUICalled.Load() != 1 {
		t.Fatalf("expected open-ui 200 and callback invoked, status=%d count=%d", resp.StatusCode, openUICalled.Load())
	}

	resp, err = client.Post(base+"/v1/control/shutdown", "application/json", nil)
	if err != nil {
		t.Fatalf("POST shutdown: %v", err)
	}
	resp.Body.Close()
	select {
	case <-shutdownCh:
	case <-time.After(2 * time.Second):
		t.Fatalf("expected OnShutdown callback to fire")
	}
}
