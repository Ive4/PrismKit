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
	// Search
	if rec := doReq(http.MethodGet, "/v1/memory/search?q=SQLite&layer=wiki", nil, ""); rec.Code != http.StatusOK {
		t.Fatalf("search failed: %d %s", rec.Code, rec.Body.String())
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
	if rec := doReq(http.MethodPost, "/v1/memory/inbox/update", memory.InboxUpdateRequest{ID: item.ID, Title: &newTitle}, ""); rec.Code != http.StatusOK {
		t.Fatalf("inbox update failed: %d %s", rec.Code, rec.Body.String())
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
		{http.MethodPost, "/v1/memory/prepare-daily"},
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
}
