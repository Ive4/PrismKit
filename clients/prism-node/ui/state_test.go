// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

func TestNodeAppServerPairingConfigAndIcons(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()

	// Seed a Codex session fixture
	cdx := filepath.Join(homeDir, ".codex", "sessions", "2026", "r1.jsonl")
	if err := os.MkdirAll(filepath.Dir(cdx), 0o755); err != nil {
		t.Fatal(err)
	}
	content := `{"type":"session_meta","timestamp_ms":1798444800000,"payload":{"id":"ui-codex-1","cwd":"/demo/App"}}` + "\n" +
		`{"type":"response_item","timestamp_ms":1798444801000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"测试 GUI 状态机"}]}}` + "\n" +
		`{"type":"response_item","timestamp_ms":1798444802000,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"运行正常"}]}}` + "\n"
	if err := os.WriteFile(cdx, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}

	app, err := NewNodeApp(dataDir, homeDir, nil)
	if err != nil {
		t.Fatalf("NewNodeApp failed: %v", err)
	}
	// Use ephemeral port via UpdateConfig? Config clamps >=1024; pick a high port.
	if err := app.UpdateConfig(func(c *config.NodeConfig) {
		c.Port = 39421
		c.NodeName = "Test-PC"
		c.AllowLAN = true
	}); err != nil {
		t.Fatalf("UpdateConfig failed: %v", err)
	}
	if app.Identity().NodeName != "Test-PC" {
		t.Fatalf("expected renamed NodeName=Test-PC, got %q", app.Identity().NodeName)
	}
	if !app.server.AllowLAN() {
		t.Fatalf("expected live AllowLAN=true")
	}

	if err := app.StartServer(); err != nil {
		t.Fatalf("StartServer failed: %v", err)
	}
	defer app.StopServer()

	running, port, _, _, _, _ := app.StatusSnapshot()
	if !running || port != 39421 {
		t.Fatalf("unexpected status: running=%v port=%d", running, port)
	}

	// Pairing ticket + QR generation + revocation
	code, uri, err := app.GeneratePairingTicket()
	if err != nil || len(code) != 6 || uri == "" {
		t.Fatalf("GeneratePairingTicket failed: code=%q uri=%q err=%v", code, uri, err)
	}
	gotCode, _, rem, qr := app.PairingSnapshot()
	if gotCode != code || rem <= 0 || qr == nil {
		t.Fatalf("unexpected pairing snapshot: code=%q rem=%d qr=%v", gotCode, rem, qr != nil)
	}
	app.RevokePairingTicket()
	if c, _, _, _ := app.PairingSnapshot(); c != "" {
		t.Fatalf("expected empty pairing code after revoke, got %q", c)
	}

	// Async scan + filter + Markdown formatting
	app.ScanAsync(true)
	deadline := time.Now().Add(3 * time.Second)
	for app.IsScanning() && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	hits := app.FilterSessions("GUI 状态机", "codex", 0)
	if len(hits) != 1 {
		t.Fatalf("expected 1 codex hit, got %d (total=%d)", len(hits), len(app.Sessions()))
	}
	md := formatSessionMarkdown(hits[0])
	if len(md) == 0 {
		t.Fatalf("expected non-empty markdown")
	}
	hf := formatHandoffMarkdown(hits[0], 2)
	if len(hf) == 0 {
		t.Fatalf("expected non-empty handoff")
	}

	// Verify PNG & ICO headers
	pngBytes := buildIconPNG(32)
	if !bytes.HasPrefix(pngBytes, []byte{0x89, 'P', 'N', 'G'}) {
		t.Fatalf("invalid PNG header")
	}
	icoBytes := buildIconICO(32)
	if len(icoBytes) < 22 || binary.LittleEndian.Uint16(icoBytes[0:2]) != 0 || binary.LittleEndian.Uint16(icoBytes[2:4]) != 1 {
		t.Fatalf("invalid ICO header")
	}

	// Verify shaper loads without error
	shaper, _ := loadShaper()
	if shaper == nil {
		t.Fatalf("expected non-nil text shaper")
	}
}
