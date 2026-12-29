// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/binary"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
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

func TestNodeAppBindInterfaceSelectionAndErrors(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()

	app, err := NewNodeApp(dataDir, homeDir, nil)
	if err != nil {
		t.Fatalf("NewNodeApp failed: %v", err)
	}
	if err := app.UpdateConfig(func(c *config.NodeConfig) {
		c.Port = 39424
		c.AutoStartServer = true
	}); err != nil {
		t.Fatalf("UpdateConfig failed: %v", err)
	}
	if err := app.StartServer(); err != nil {
		t.Fatalf("StartServer failed: %v", err)
	}
	defer app.StopServer()

	boundIP, bindIface := app.BoundStatus()
	if boundIP != "0.0.0.0" || bindIface != "" {
		t.Fatalf("expected initial auto bound status (0.0.0.0, ''), got (%q, %q)", boundIP, bindIface)
	}

	ifaces := app.RefreshNetworkInterfaces()
	var routable *protocol.NetworkInterfaceInfo
	var linkLocal *protocol.NetworkInterfaceInfo
	for i := range ifaces {
		if ifaces[i].IsLinkLocal && linkLocal == nil {
			linkLocal = &ifaces[i]
		}
		if !ifaces[i].IsLinkLocal && ifaces[i].IPv4 != "" && routable == nil {
			routable = &ifaces[i]
		}
	}

	// Nonexistent interface must fail cleanly (no silent fallback to 0.0.0.0)
	if err := app.UpdateConfig(func(c *config.NodeConfig) {
		c.BindInterface = "nonexistent-iface-xyz"
	}); err == nil {
		t.Fatalf("expected error for nonexistent interface")
	}
	running, _, errMsg, _, _, _ := app.StatusSnapshot()
	if running || errMsg == "" {
		t.Fatalf("expected stopped server with errMsg, got running=%v errMsg=%q", running, errMsg)
	}
	boundIP, bindIface = app.BoundStatus()
	if boundIP == "0.0.0.0" || bindIface != "nonexistent-iface-xyz" {
		t.Fatalf("expected no fallback to 0.0.0.0, got (%q, %q)", boundIP, bindIface)
	}

	// Link-local-only interface (e.g. disconnected Tailscale 169.254.x.x) must also fail cleanly
	if linkLocal != nil {
		if err := app.UpdateConfig(func(c *config.NodeConfig) {
			c.BindInterface = linkLocal.Name
		}); err == nil {
			t.Fatalf("expected error for link-local interface %q (%s)", linkLocal.Name, linkLocal.IPv4)
		}
		running, _, errMsg, _, _, _ = app.StatusSnapshot()
		if running || errMsg == "" {
			t.Fatalf("expected stopped server with errMsg for link-local iface, got running=%v errMsg=%q", running, errMsg)
		}
	}

	// Recover to auto mode
	if err := app.UpdateConfig(func(c *config.NodeConfig) {
		c.BindInterface = ""
	}); err != nil {
		t.Fatalf("expected recovery to auto mode, got %v", err)
	}
	running, _, errMsg, _, _, _ = app.StatusSnapshot()
	if !running || errMsg != "" {
		t.Fatalf("expected running server after recovery, got running=%v errMsg=%q", running, errMsg)
	}

	// Live switch to a real routable interface updates boundIP and pairing URI host
	if routable != nil {
		_, _, err := app.GeneratePairingTicket()
		if err != nil {
			t.Fatalf("GeneratePairingTicket failed: %v", err)
		}
		if err := app.UpdateConfig(func(c *config.NodeConfig) {
			c.BindInterface = routable.Name
		}); err != nil {
			t.Fatalf("binding to routable interface %q (%s) failed: %v", routable.Name, routable.IPv4, err)
		}
		boundIP, bindIface = app.BoundStatus()
		if boundIP != routable.IPv4 || bindIface != routable.Name {
			t.Fatalf("expected bound (%q, %q), got (%q, %q)", routable.IPv4, routable.Name, boundIP, bindIface)
		}
		_, uri, _, _ := app.PairingSnapshot()
		u, err := url.Parse(uri)
		if err != nil {
			t.Fatalf("invalid pairing URI %q: %v", uri, err)
		}
		if !strings.HasPrefix(u.Query().Get("host"), routable.IPv4+":") && u.Host != "" && !strings.HasPrefix(u.Host, routable.IPv4+":") {
			// Check both query param and raw URI string in case BuildPairingURI encodes host in query or authority
			if !strings.Contains(uri, routable.IPv4) {
				t.Fatalf("expected rebuilt pairing URI %q to contain bound IP %s", uri, routable.IPv4)
			}
		}

		// Fresh GeneratePairingTicket also uses bound IP
		_, uri2, err := app.GeneratePairingTicket()
		if err != nil {
			t.Fatalf("GeneratePairingTicket on bound iface failed: %v", err)
		}
		if !strings.Contains(uri2, routable.IPv4) {
			t.Fatalf("expected generated pairing URI %q to contain bound IP %s", uri2, routable.IPv4)
		}
		app.RevokePairingTicket()
	}
}

func TestNodeAppInitialBoundStatusAndRecoveryWithoutAutoStart(t *testing.T) {
	// Case A: NewNodeApp with pre-saved nonexistent BindInterface must NOT report 0.0.0.0
	missingDir := t.TempDir()
	missingCfg := config.DefaultConfig()
	missingCfg.Port = 39425
	missingCfg.AutoStartServer = false
	missingCfg.BindInterface = "nonexistent-init-iface"
	if err := config.Save(missingDir, missingCfg); err != nil {
		t.Fatal(err)
	}
	appMissing, err := NewNodeApp(missingDir, t.TempDir(), nil)
	if err != nil {
		t.Fatal(err)
	}
	bIP, bIface := appMissing.BoundStatus()
	if bIP != "" || bIface != "nonexistent-init-iface" {
		t.Fatalf("expected ('', 'nonexistent-init-iface') on init, got (%q, %q)", bIP, bIface)
	}

	// With AutoStartServer=false, StartServer fails -> clearing BindInterface must still recover & clear serverErr
	if err := appMissing.StartServer(); err == nil {
		t.Fatalf("expected StartServer error on nonexistent interface")
	}
	if err := appMissing.UpdateConfig(func(c *config.NodeConfig) {
		c.BindInterface = ""
	}); err != nil {
		t.Fatalf("expected recovery when clearing BindInterface with AutoStartServer=false, got %v", err)
	}
	defer appMissing.StopServer()
	running, _, errMsg, _, _, _ := appMissing.StatusSnapshot()
	bIP, bIface = appMissing.BoundStatus()
	if !running || errMsg != "" || bIP != "0.0.0.0" || bIface != "" {
		t.Fatalf("unexpected state after recovery: running=%v errMsg=%q bound=(%q,%q)", running, errMsg, bIP, bIface)
	}

	// Case B: NewNodeApp with pre-saved routable BindInterface resolves initial IP before StartServer
	ifaces := protocol.ListNetworkInterfaces()
	var routable *protocol.NetworkInterfaceInfo
	for i := range ifaces {
		if !ifaces[i].IsLinkLocal && ifaces[i].IPv4 != "" {
			routable = &ifaces[i]
			break
		}
	}
	if routable != nil {
		validDir := t.TempDir()
		validCfg := config.DefaultConfig()
		validCfg.Port = 39426
		validCfg.AutoStartServer = false
		validCfg.BindInterface = strings.ToUpper(routable.Name)
		if err := config.Save(validDir, validCfg); err != nil {
			t.Fatal(err)
		}
		appValid, err := NewNodeApp(validDir, t.TempDir(), nil)
		if err != nil {
			t.Fatal(err)
		}
		bIP, bIface = appValid.BoundStatus()
		if bIP != routable.IPv4 || bIface != routable.Name {
			t.Fatalf("expected canonical init bound (%q, %q), got (%q, %q)", routable.IPv4, routable.Name, bIP, bIface)
		}
	}
}
