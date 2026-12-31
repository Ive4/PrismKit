// SPDX-License-Identifier: MIT
package gateway

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

func TestMemoryGatewayRoutes(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(vault, "10-Wiki"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(vault, "20-Memory"), 0o755); err != nil {
		t.Fatal(err)
	}
	_ = os.WriteFile(filepath.Join(vault, "10-Wiki", "go.md"), []byte("---\ntype: concept\nreviewed: true\n---\n# Go Language\n\nPure Go SQLite.\n"), 0o644)
	_ = os.WriteFile(filepath.Join(vault, "20-Memory", "profile.md"), []byte("# Profile\n\nUses Go.\n"), 0o644)
	_ = os.WriteFile(filepath.Join(vault, "20-Memory", "hot.md"), []byte("# Hot\n\nFocus.\n"), 0o644)

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	svc, err := memory.NewService(dataDir, cfg, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer svc.Close()

	srv := NewServer(ServerConfig{MemoryDelegate: svc})
	doReq := func(method, target string, body any, origin string) *httptest.ResponseRecorder {
		t.Helper()
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, target, &buf)
		req.RemoteAddr = "127.0.0.1:54321"
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		return rec
	}

	// Cross-origin POST rejected
	if rec := doReq(http.MethodPost, "/v1/memory/reindex", nil, "https://evil.example"); rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for cross-origin POST, got %d", rec.Code)
	}

	// Reindex
	if rec := doReq(http.MethodPost, "/v1/memory/reindex?full=1", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("reindex failed: %d %s", rec.Code, rec.Body.String())
	}
	// Status
	if rec := doReq(http.MethodGet, "/v1/memory/status", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("status failed: %d %s", rec.Code, rec.Body.String())
	}
	// Context
	if rec := doReq(http.MethodGet, "/v1/memory/context?max_chars=4000", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("context failed: %d %s", rec.Code, rec.Body.String())
	}
	// Search (single-hop + multi-hop passage params)
	if rec := doReq(http.MethodGet, "/v1/memory/search?q=SQLite&layer=wiki", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("search failed: %d %s", rec.Code, rec.Body.String())
	}
	mhRec := doReq(http.MethodGet, "/v1/memory/search?q=SQLite&hops=2&mode=passages&rerank=off", nil, "")
	if mhRec.Code != http.StatusOK {
		t.Fatalf("multi-hop search failed: %d %s", mhRec.Code, mhRec.Body.String())
	}
	var mhResp memory.SearchResponse
	if err := json.Unmarshal(mhRec.Body.Bytes(), &mhResp); err != nil {
		t.Fatalf("decode multi-hop search response: %v (%s)", err, mhRec.Body.String())
	}
	if mhResp.Hops != 2 || mhResp.Mode != "passages" || len(mhResp.Passages) == 0 {
		t.Fatalf("unexpected multi-hop gateway response: %+v", mhResp)
	}
	// Note (both /note and /get)
	if rec := doReq(http.MethodGet, "/v1/memory/note?ref=go", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("/note failed: %d %s", rec.Code, rec.Body.String())
	}
	if rec := doReq(http.MethodGet, "/v1/memory/get?ref=go", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("/get failed: %d %s", rec.Code, rec.Body.String())
	}
	// Links
	if rec := doReq(http.MethodGet, "/v1/memory/links?ref=go", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("/links failed: %d %s", rec.Code, rec.Body.String())
	}
	// Propose -> Inbox list -> Update -> Status -> Mark applied
	propRec := doReq(http.MethodPost, "/v1/memory/propose", memory.ProposeRequest{
		Kind: "decision", Title: "Go Language Choice", Content: "Pure Go zero CGO", TargetPath: "20-Memory/decisions.md",
	}, "")
	if propRec.Code != http.StatusOK {
		t.Fatalf("propose failed: %d %s", propRec.Code, propRec.Body.String())
	}
	var item memory.InboxItem
	_ = json.Unmarshal(propRec.Body.Bytes(), &item)
	if item.ID == "" || item.SimilarNotePath != "10-Wiki/go.md" {
		t.Fatalf("unexpected proposed item: %+v", item)
	}
	if rec := doReq(http.MethodGet, "/v1/memory/inbox?status=pending", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("inbox list failed: %d", rec.Code)
	}
	newTitle := "Go Choice Updated"
	updRec := doReq(http.MethodPost, "/v1/memory/inbox/update", memory.InboxUpdateRequest{ID: item.ID, Title: &newTitle}, "")
	if updRec.Code != http.StatusOK {
		t.Fatalf("inbox update failed: %d %s", updRec.Code, updRec.Body.String())
	}
	var updatedItem memory.InboxItem
	if err := json.Unmarshal(updRec.Body.Bytes(), &updatedItem); err != nil || updatedItem.ID != item.ID || updatedItem.Title != newTitle {
		t.Fatalf("expected bare InboxItem response on inbox/update, got %s", updRec.Body.String())
	}
	if rec := doReq(http.MethodPost, "/v1/memory/inbox/update", memory.InboxUpdateRequest{ID: "nonexistent-id", Title: &newTitle}, ""); rec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for missing inbox item update, got %d %s", rec.Code, rec.Body.String())
	}
	if rec := doReq(http.MethodPost, "/v1/memory/inbox/status", memory.InboxStatusRequest{ID: item.ID, Status: "discarded"}, ""); rec.Code != http.StatusOK {
		t.Fatalf("inbox status failed: %d %s", rec.Code, rec.Body.String())
	}
	if rec := doReq(http.MethodPost, "/v1/memory/inbox/mark-applied", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("mark-applied failed: %d", rec.Code)
	}
	// Lint / prepare-daily / prepare-weekly / verify / diff / commit-daily / runs
	for _, tc := range []struct{ m, u string }{
		{http.MethodGet, "/v1/memory/lint"},
		{http.MethodGet, "/v1/memory/prepare-daily?date=2026-12-29"},
		{http.MethodPost, "/v1/memory/prepare-daily"},
		{http.MethodGet, "/v1/memory/prepare-weekly?week=2026-W53"},
		{http.MethodPost, "/v1/memory/prepare-weekly"},
		{http.MethodGet, "/v1/memory/verify"},
		{http.MethodGet, "/v1/memory/diff"},
		{http.MethodPost, "/v1/memory/commit-daily"},
		{http.MethodGet, "/v1/memory/runs?limit=5"},
	} {
		rec := doReq(tc.m, tc.u, map[string]any{}, "")
		if rec.Code != http.StatusOK {
			t.Fatalf("%s %s failed: %d %s", tc.m, tc.u, rec.Code, rec.Body.String())
		}
	}

	// Verify target_date and target_week are surfaced by GET routes.
	dailyRec := doReq(http.MethodGet, "/v1/memory/prepare-daily?date=2026-12-15", nil, "")
	var db memory.DailyBundle
	if err := json.Unmarshal(dailyRec.Body.Bytes(), &db); err != nil || db.TargetDate != "2026-12-15" {
		t.Fatalf("expected target_date=2026-12-15, got %s", dailyRec.Body.String())
	}
	weeklyRec := doReq(http.MethodGet, "/v1/memory/prepare-weekly?week=2026-W51", nil, "")
	var wb memory.WeeklyBundle
	if err := json.Unmarshal(weeklyRec.Body.Bytes(), &wb); err != nil || wb.TargetWeek != "2026-W51" {
		t.Fatalf("expected target_week=2026-W51, got %s", weeklyRec.Body.String())
	}

	// 413 Request Entity Too Large when body > 4 MiB.
	oversized := bytes.Repeat([]byte("a"), (4<<20)+16)
	bigReq := httptest.NewRequest(http.MethodPost, "/v1/memory/propose", bytes.NewReader(oversized))
	bigReq.RemoteAddr = "127.0.0.1:54321"
	bigRec := httptest.NewRecorder()
	srv.ServeHTTP(bigRec, bigReq)
	if bigRec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("expected 413 for oversized body, got %d %s", bigRec.Code, bigRec.Body.String())
	}

	// Missing vault reindex returns HTTP 200 with ok=false (matches Swift).
	missingCfg := config.DefaultMemoryConfig()
	missingCfg.VaultPath = filepath.Join(t.TempDir(), "does-not-exist")
	missingSvc, err := memory.NewService(t.TempDir(), missingCfg, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer missingSvc.Close()
	missingSrv := NewServer(ServerConfig{MemoryDelegate: missingSvc})
	mReq := httptest.NewRequest(http.MethodPost, "/v1/memory/reindex", nil)
	mReq.RemoteAddr = "127.0.0.1:54321"
	mRec := httptest.NewRecorder()
	missingSrv.ServeHTTP(mRec, mReq)
	if mRec.Code != http.StatusOK || !bytes.Contains(mRec.Body.Bytes(), []byte(`"ok":false`)) {
		t.Fatalf("expected 200 ok=false on missing vault reindex, got %d %s", mRec.Code, mRec.Body.String())
	}
}
