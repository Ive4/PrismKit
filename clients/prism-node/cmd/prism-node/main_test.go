// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/gateway"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

func TestBeaconTailscaleIP(t *testing.T) {
	detectCalled := false
	detect := func() string {
		detectCalled = true
		return "100.64.1.1"
	}

	// Bound to Tailscale 2: uses bound IP and never calls detect.
	if got := beaconTailscaleIP("Tailscale 2", "100.64.2.9", detect); got != "100.64.2.9" {
		t.Fatalf("Tailscale 2: want 100.64.2.9, got %q", got)
	}
	if detectCalled {
		t.Fatalf("detect must not be called when bindIface is set")
	}

	// Bound to LAN: must not leak unrelated Tailscale IP.
	if got := beaconTailscaleIP("以太网", "192.168.11.123", detect); got != "" {
		t.Fatalf("LAN: want empty TailscaleIP, got %q", got)
	}
	if detectCalled {
		t.Fatalf("detect must not be called when bound to LAN")
	}

	// Bound to VPN (198.18.0.1): must not leak unrelated Tailscale IP.
	if got := beaconTailscaleIP("FlClash", "198.18.0.1", detect); got != "" {
		t.Fatalf("VPN: want empty TailscaleIP, got %q", got)
	}

	// Auto mode (empty bindIface): delegates to detect.
	if got := beaconTailscaleIP("", "0.0.0.0", detect); got != "100.64.1.1" {
		t.Fatalf("auto mode: want 100.64.1.1, got %q", got)
	}
	if !detectCalled {
		t.Fatalf("expected detect to be called in auto mode")
	}

	// Auto mode with nil detect returns empty.
	if got := beaconTailscaleIP("   ", "0.0.0.0", nil); got != "" {
		t.Fatalf("auto mode nil detect: want empty, got %q", got)
	}
}

func TestIsSessionsBinaryName(t *testing.T) {
	for _, yes := range []string{
		"prism-sessions",
		"/usr/local/bin/prism-sessions",
		`C:\Users\L\AppData\Local\PrismNode\bin\prism-sessions.cmd`,
		`C:\bin\prism-sessions.exe`,
	} {
		if !isSessionsBinaryName(yes) {
			t.Fatalf("expected %q to match prism-sessions binary", yes)
		}
	}
	for _, no := range []string{"prism-node", "/usr/local/bin/prism-node", `C:\bin\prism-node.exe`} {
		if isSessionsBinaryName(no) {
			t.Fatalf("expected %q NOT to match prism-sessions binary", no)
		}
	}
}

func TestSessionsCLIGatewayAndDirectFallback(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	localApp := filepath.Join(homeDir, "LocalApp")

	// Allocate an unused port by starting/stopping a gateway server.
	tmpSrv := gateway.NewServer(gateway.ServerConfig{})
	if err := tmpSrv.Start(0); err != nil {
		t.Fatalf("ephemeral port: %v", err)
	}
	gwPort := tmpSrv.BoundPort()
	_ = tmpSrv.Stop(context.Background())

	cfg := config.DefaultConfig()
	cfg.RoleMode = config.RoleMaster
	cfg.GatewayPort = gwPort
	cfg.AutoSyncIntervalMinutes = 0
	if err := config.Save(dataDir, cfg); err != nil {
		t.Fatalf("save config: %v", err)
	}

	h, err := hub.New(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		LocalAppData:    localApp,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("hub.New: %v", err)
	}
	id := h.Identity()
	sess := protocol.CanonicalSession{
		GlobalID:     id.NodeID + ":codex:cli-1",
		RawSessionID: "cli-1",
		NodeID:       id.NodeID,
		NodeName:     id.NodeName,
		Platform:     id.Platform,
		Tool:         protocol.ToolCodex,
		ProjectPath:  "/work/prismkit",
		ProjectName:  "prismkit",
		Title:        "CLI Gateway Verification",
		UpdatedAtMs:  time.Now().UnixMilli(),
		TurnCount:    1,
		Turns: []protocol.CanonicalTurn{
			{TurnIndex: 1, TimestampMs: time.Now().UnixMilli(), UserText: "test gateway parity", AssistantText: "parity verified"},
		},
	}
	if _, err := h.Store().UpsertSessions([]protocol.CanonicalSession{sess}, ""); err != nil {
		t.Fatalf("upsert: %v", err)
	}

	env := cliEnv{
		dataDir:      dataDir,
		homeDir:      homeDir,
		localAppData: localApp,
		gatewayPort:  gwPort,
		execPath:     "/usr/local/bin/prism-node",
	}

	// 1. Direct fallback mode (daemon/gateway NOT running).
	_ = h.Close()

	var out, errBuf bytes.Buffer
	code := executeSessionsCLI([]string{"status", "--json"}, env, &out, &errBuf)
	if code != 0 {
		t.Fatalf("fallback status failed (%d): %s", code, errBuf.String())
	}
	var st gateway.StatusResponse
	if err := json.Unmarshal(out.Bytes(), &st); err != nil {
		t.Fatalf("decode fallback status: %v (%s)", err, out.String())
	}
	if !st.OK || st.Mode != "direct_fallback" || st.TotalSessionCount != 1 {
		t.Fatalf("unexpected fallback status: %+v", st)
	}

	// Fallback digest + outline + excerpt + handoff
	out.Reset()
	code = executeSessionsCLI([]string{"digest", "parity", "--no-flush", "--json"}, env, &out, &errBuf)
	if code != 0 {
		t.Fatalf("fallback digest failed: %s", errBuf.String())
	}
	var dig gateway.DigestResponse
	if err := json.Unmarshal(out.Bytes(), &dig); err != nil || len(dig.Items) != 1 {
		t.Fatalf("unexpected fallback digest: err=%v resp=%+v", err, dig)
	}

	// 2. Gateway mode (hub daemon running on 127.0.0.1:gwPort).
	h2, err := hub.New(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		LocalAppData:    localApp,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("hub.New #2: %v", err)
	}
	defer h2.Close()
	if err := h2.Start(context.Background()); err != nil {
		t.Fatalf("hub.Start: %v", err)
	}

	out.Reset()
	errBuf.Reset()
	code = executeSessionsCLI([]string{"status", "--json"}, env, &out, &errBuf)
	if code != 0 {
		t.Fatalf("gateway status failed (%d): %s", code, errBuf.String())
	}
	st = gateway.StatusResponse{}
	if err := json.Unmarshal(out.Bytes(), &st); err != nil || st.Mode != "gateway" || st.TotalSessionCount != 1 {
		t.Fatalf("unexpected gateway status: err=%v st=%+v", err, st)
	}

	out.Reset()
	code = executeSessionsCLI([]string{"outline", sess.GlobalID, "--json"}, env, &out, &errBuf)
	if code != 0 {
		t.Fatalf("gateway outline failed: %s", errBuf.String())
	}
	var outline gateway.OutlineResponse
	if err := json.Unmarshal(out.Bytes(), &outline); err != nil || len(outline.Outline) != 1 {
		t.Fatalf("unexpected outline: err=%v out=%+v", err, outline)
	}

	out.Reset()
	code = executeSessionsCLI([]string{"excerpt", sess.GlobalID, "--from", "1", "--to", "1", "--json"}, env, &out, &errBuf)
	if code != 0 {
		t.Fatalf("gateway excerpt failed: %s", errBuf.String())
	}
	var exc gateway.ExcerptResponse
	if err := json.Unmarshal(out.Bytes(), &exc); err != nil || len(exc.Turns) != 1 {
		t.Fatalf("unexpected excerpt: err=%v exc=%+v", err, exc)
	}

	out.Reset()
	code = executeSessionsCLI([]string{"handoff", sess.GlobalID, "--last-turns", "1", "--json"}, env, &out, &errBuf)
	if code != 0 {
		t.Fatalf("gateway handoff failed: %s", errBuf.String())
	}
	var ho gateway.HandoffResponse
	if err := json.Unmarshal(out.Bytes(), &ho); err != nil || !strings.Contains(ho.Markdown, "CLI Gateway Verification") {
		t.Fatalf("unexpected handoff: err=%v ho=%+v", err, ho)
	}

	// 3. install-cli and install-skill via CLI
	out.Reset()
	code = executeSessionsCLI([]string{"install-cli", "--json"}, env, &out, &errBuf)
	if code != 0 || !strings.Contains(out.String(), `"ok":true`) {
		t.Fatalf("install-cli failed: code=%d out=%s err=%s", code, out.String(), errBuf.String())
	}
	out.Reset()
	code = executeSessionsCLI([]string{"install-skill", "--json"}, env, &out, &errBuf)
	if code != 0 || !strings.Contains(out.String(), `"ok":true`) {
		t.Fatalf("install-skill failed: code=%d out=%s err=%s", code, out.String(), errBuf.String())
	}
}
