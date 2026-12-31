// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

func TestMemoryCLIBinaryNameAndFallbackFlow(t *testing.T) {
	for _, name := range []string{"prism-memory", "/usr/local/bin/prism-memory", `C:\bin\prism-memory.exe`, "prism-memory.cmd"} {
		if !isMemoryBinaryName(name) {
			t.Fatalf("expected isMemoryBinaryName(%q) = true", name)
		}
	}
	if isMemoryBinaryName("prism-sessions") || isMemoryBinaryName("prism-node") {
		t.Fatal("unexpected true for non-memory binary name")
	}

	dataDir := t.TempDir()
	homeDir := t.TempDir()
	vault := t.TempDir()
	_ = os.MkdirAll(filepath.Join(vault, "10-Wiki"), 0o755)
	_ = os.MkdirAll(filepath.Join(vault, "20-Memory"), 0o755)
	_ = os.WriteFile(filepath.Join(vault, "10-Wiki", "alpha.md"), []byte("---\ntype: concept\nreviewed: true\n---\n# Alpha Note\n\nCross-platform Go memory.\n"), 0o644)
	_ = os.WriteFile(filepath.Join(vault, "20-Memory", "hot.md"), []byte("# Hot\n- active\n"), 0o644)

	// Bind and immediately close a loopback listener to obtain a guaranteed unused port.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	unusedPort := ln.Addr().(*net.TCPAddr).Port
	_ = ln.Close()

	cfg := config.DefaultConfig()
	cfg.GatewayPort = unusedPort
	cfg.Memory.VaultPath = vault
	if err := config.Save(dataDir, cfg); err != nil {
		t.Fatal(err)
	}

	env := cliEnv{dataDir: dataDir, homeDir: homeDir, localAppData: filepath.Join(homeDir, "AppData"), gatewayPort: unusedPort, execPath: "/bin/prism-node"}
	run := func(args ...string) (int, string, string) {
		var out, errBuf bytes.Buffer
		code := executeMemoryCLI(args, env, &out, &errBuf)
		return code, out.String(), errBuf.String()
	}

	if code, out, errS := run("reindex", "--full", "--json"); code != 0 || !strings.Contains(out, `"total":2`) {
		t.Fatalf("reindex failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("status", "--json"); code != 0 || !strings.Contains(out, `"total_notes":2`) {
		t.Fatalf("status failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("search", "Cross-platform", "--json"); code != 0 || !strings.Contains(out, "alpha.md") {
		t.Fatalf("search failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("search", "Cross-platform", "--multi-hop", "--passages", "--rerank", "--json"); code != 0 ||
		!strings.Contains(out, `"hops":2`) || !strings.Contains(out, `"mode":"passages"`) || !strings.Contains(out, `"passages":[`) {
		t.Fatalf("multi-hop passages search failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("get", "alpha", "--json"); code != 0 || !strings.Contains(out, "Alpha Note") {
		t.Fatalf("get failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("links", "alpha", "--json"); code != 0 || !strings.Contains(out, `"ok":true`) {
		t.Fatalf("links failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("context", "--json"); code != 0 || !strings.Contains(out, "Hot") {
		t.Fatalf("context failed (%d): %s / %s", code, out, errS)
	}

	code, propOut, errS := run("propose", "--kind", "decision", "--title", "Use Pure Go", "--content", "Zero CGO", "--target", "20-Memory/decisions.md", "--json")
	if code != 0 {
		t.Fatalf("propose failed (%d): %s / %s", code, propOut, errS)
	}
	var item memory.InboxItem
	if err := json.Unmarshal([]byte(propOut), &item); err != nil || item.ID == "" {
		t.Fatalf("decode propose output failed: %q err=%v", propOut, err)
	}
	if code, out, errS := run("inbox", "update", item.ID, "--title", "Use Pure Go SQLite", "--json"); code != 0 || !strings.Contains(out, "Use Pure Go SQLite") {
		t.Fatalf("inbox update failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("inbox", "list", "--status", "pending", "--json"); code != 0 || !strings.Contains(out, item.ID) {
		t.Fatalf("inbox list failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("inbox", "status", item.ID, "applied", "--json"); code != 0 {
		t.Fatalf("inbox status failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("inbox", "delete", item.ID, "--json"); code != 0 {
		t.Fatalf("inbox delete failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("lint", "--json"); code != 0 || !strings.Contains(out, `"ok":true`) {
		t.Fatalf("lint failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("prepare-daily", "--json"); code != 0 || !strings.Contains(out, "Daily Distillation Bundle") {
		t.Fatalf("prepare-daily failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("prepare-weekly", "--days", "7", "--json"); code != 0 || !strings.Contains(out, "Weekly Synthesis Bundle") {
		t.Fatalf("prepare-weekly failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("verify-vault", "--json"); code != 0 || !strings.Contains(out, `"passed":true`) {
		t.Fatalf("verify-vault failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("diff", "--json"); code != 0 || !strings.Contains(out, `"ok":true`) {
		t.Fatalf("diff failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("runs", "--json"); code != 0 || !strings.Contains(out, `"runs":[]`) {
		t.Fatalf("runs failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("install-cli", "--json"); code != 0 || !strings.Contains(out, "prism-memory") {
		t.Fatalf("install-cli failed (%d): %s / %s", code, out, errS)
	}
	// install-skill syncs a project-scoped Wiki Skill into <vault>/.agents/skills/ (not global).
	skillRepo := t.TempDir()
	skillDir := filepath.Join(skillRepo, "skills", "ai-memory-wiki")
	if err := os.MkdirAll(skillDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(skillDir, "SKILL.md"), []byte("---\nname: ai-memory-wiki\ndescription: CLI test skill\n---\n# Test\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, out, errS := run("install-skill", "--source", skillRepo, "--skill", "ai-memory-wiki", "--json"); code != 0 || !strings.Contains(out, "ai-memory-wiki") {
		t.Fatalf("install-skill failed (%d): %s / %s", code, out, errS)
	}
	if _, err := os.Stat(filepath.Join(vault, ".agents", "skills", "ai-memory-wiki", "SKILL.md")); err != nil {
		t.Fatalf("expected project-scoped SKILL.md in vault: %v", err)
	}
	if _, err := os.Stat(filepath.Join(homeDir, ".agents", "skills", "ai-memory-wiki", "SKILL.md")); !os.IsNotExist(err) {
		t.Fatalf("expected no global ai-memory-wiki skill write")
	}

	// Positional propose & -- preserving --json.
	code, posOut, errS := run("propose", "--json", "--", "Positional Title", "--json")
	if code != 0 || !strings.Contains(posOut, `"content":"--json"`) {
		t.Fatalf("positional propose with -- failed (%d): %s / %s", code, posOut, errS)
	}

	// --date on prepare-daily & --week on prepare-weekly (direct SQLite path).
	if code, out, errS := run("prepare-daily", "--date", "2026-12-15", "--json"); code != 0 || !strings.Contains(out, `"target_date":"2026-12-15"`) {
		t.Fatalf("prepare-daily --date failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("prepare-weekly", "--week", "2026-W51", "--json"); code != 0 || !strings.Contains(out, `"target_week":"2026-W51"`) {
		t.Fatalf("prepare-weekly --week failed (%d): %s / %s", code, out, errS)
	}
}

func TestMemoryCLIGatewayParityAndEnvVaultOverride(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	vaultA := t.TempDir()
	vaultB := t.TempDir()
	_ = os.MkdirAll(filepath.Join(vaultB, "10-Wiki"), 0o755)
	_ = os.WriteFile(filepath.Join(vaultB, "10-Wiki", "only-b.md"), []byte("# Only B\n\nAlt vault.\n"), 0o644)

	var seenRequests []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenRequests = append(seenRequests, r.Method+" "+r.URL.RequestURI())
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/v1/memory/search":
			_, _ = w.Write([]byte(`{"ok":true,"query":"test","total_matched":0,"items":[],"hops":2,"mode":"passages","passages":[]}`))
		case "/v1/memory/get":
			_, _ = w.Write([]byte(`{"path":"10-Wiki/a.md","title":"A","body":"hello"}`))
		case "/v1/memory/prepare-daily":
			_, _ = w.Write([]byte(`{"ok":true,"target_date":"2026-12-15","markdown_brief":"daily brief"}`))
		case "/v1/memory/prepare-weekly":
			_, _ = w.Write([]byte(`{"ok":true,"target_week":"2026-W51","markdown_brief":"weekly brief"}`))
		case "/v1/memory/inbox/update":
			_, _ = w.Write([]byte(`{"id":"i1","title":"Updated Bare"}`))
		case "/v1/memory/commit-daily":
			_, _ = w.Write([]byte(`{"ok":true,"summary":"committed via summary","applied_inbox":2}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	u, err := url.Parse(srv.URL)
	if err != nil {
		t.Fatal(err)
	}
	port, err := strconv.Atoi(u.Port())
	if err != nil {
		t.Fatal(err)
	}

	cfg := config.DefaultConfig()
	cfg.GatewayPort = port
	cfg.Memory.VaultPath = vaultA
	if err := config.Save(dataDir, cfg); err != nil {
		t.Fatal(err)
	}

	env := cliEnv{dataDir: dataDir, homeDir: homeDir, localAppData: filepath.Join(homeDir, "AppData"), gatewayPort: port, execPath: "/bin/prism-node"}
	run := func(args ...string) (int, string, string) {
		var out, errBuf bytes.Buffer
		code := executeMemoryCLI(args, env, &out, &errBuf)
		return code, out.String(), errBuf.String()
	}

	if code, out, errS := run("search", "test", "--hops", "2", "--mode", "passages", "--rerank", "--json"); code != 0 || !strings.Contains(out, `"hops":2`) {
		t.Fatalf("gateway search failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("search", "PIN 根证书", "--rerank", "off", "--hops", "5", "--json"); code != 0 {
		t.Fatalf("gateway search --rerank off failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("search", "direct", "--hops", "1", "--json"); code != 0 {
		t.Fatalf("gateway search --hops 1 failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("get", "a"); code != 0 || !strings.Contains(out, "hello") {
		t.Fatalf("gateway get failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("prepare-daily", "--date", "2026-12-15"); code != 0 || !strings.Contains(out, "daily brief") {
		t.Fatalf("gateway prepare-daily failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("prepare-weekly", "--week", "2026-W51"); code != 0 || !strings.Contains(out, "weekly brief") {
		t.Fatalf("gateway prepare-weekly failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("inbox", "update", "i1", "--title", "Updated Bare"); code != 0 || !strings.Contains(out, "Updated Bare") {
		t.Fatalf("gateway inbox update failed (%d): %s / %s", code, out, errS)
	}
	if code, out, errS := run("commit-daily", "--message", "test"); code != 0 || !strings.Contains(out, "committed via summary") {
		t.Fatalf("gateway commit-daily summary failed (%d): %s / %s", code, out, errS)
	}

	// Confirm exact HTTP method + path parity.
	expected := []string{
		"GET /v1/memory/search?",
		"GET /v1/memory/search?",
		"GET /v1/memory/search?",
		"GET /v1/memory/get?",
		"GET /v1/memory/prepare-daily?",
		"GET /v1/memory/prepare-weekly?",
		"POST /v1/memory/inbox/update",
		"POST /v1/memory/commit-daily",
	}
	if len(seenRequests) != len(expected) {
		t.Fatalf("unexpected gateway requests: %v", seenRequests)
	}
	for i, want := range expected {
		if !strings.HasPrefix(seenRequests[i], want) {
			t.Fatalf("request[%d] = %q, want prefix %q", i, seenRequests[i], want)
		}
	}
	if !strings.Contains(seenRequests[0], "hops=2") || !strings.Contains(seenRequests[0], "mode=passages") || !strings.Contains(seenRequests[0], "rerank=auto") {
		t.Fatalf("expected hops/mode/rerank params in %q", seenRequests[0])
	}
	if parsedURL, perr := url.Parse(strings.TrimPrefix(seenRequests[1], "GET ")); perr != nil {
		t.Fatalf("parse request[1]: %v", perr)
	} else {
		q1 := parsedURL.Query()
		if q1.Get("q") != "PIN 根证书" || q1.Get("rerank") != "off" || q1.Get("hops") != "2" {
			t.Fatalf("expected q='PIN 根证书', rerank=off, hops=2 (clamped from 5), got %v", q1)
		}
	}
	if !strings.Contains(seenRequests[2], "hops=1") {
		t.Fatalf("expected explicit hops=1 forwarded to gateway in %q", seenRequests[2])
	}
	if !strings.Contains(seenRequests[4], "date=2026-12-15") {
		t.Fatalf("expected date query param in %q", seenRequests[4])
	}
	if !strings.Contains(seenRequests[5], "week=2026-W51") {
		t.Fatalf("expected week query param in %q", seenRequests[5])
	}

	// PRISM_MEMORY_VAULT pointing to alternate vault must bypass the gateway.
	t.Setenv("PRISM_MEMORY_VAULT", vaultB)
	beforeCount := len(seenRequests)
	if code, out, errS := run("reindex", "--full", "--json"); code != 0 || !strings.Contains(out, `"total":1`) {
		t.Fatalf("PRISM_MEMORY_VAULT reindex failed (%d): %s / %s", code, out, errS)
	}
	if len(seenRequests) != beforeCount {
		t.Fatalf("expected PRISM_MEMORY_VAULT to bypass gateway, got extra requests: %v", seenRequests[beforeCount:])
	}
}
