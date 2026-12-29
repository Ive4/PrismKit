// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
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
}
