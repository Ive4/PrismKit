// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"image"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"gioui.org/layout"
	"gioui.org/op"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

func seedCodexSession(t *testing.T, homeDir, rawID, cwd, userText, assistantText string, tsMs int64) {
	t.Helper()
	cdx := filepath.Join(homeDir, ".codex", "sessions", "2026", rawID+".jsonl")
	if err := os.MkdirAll(filepath.Dir(cdx), 0o755); err != nil {
		t.Fatal(err)
	}
	content := fmt.Sprintf(`{"type":"session_meta","timestamp_ms":%d,"payload":{"id":%q,"cwd":%q}}`, tsMs, rawID, cwd) + "\n" +
		fmt.Sprintf(`{"type":"response_item","timestamp_ms":%d,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":%q}]}}`, tsMs+1000, userText) + "\n" +
		fmt.Sprintf(`{"type":"response_item","timestamp_ms":%d,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":%q}]}}`, tsMs+2000, assistantText) + "\n"
	if err := os.WriteFile(cdx, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestNodeAppServerPairingConfigAndIcons(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	seedCodexSession(t, homeDir, "ui-codex-1", "/demo/App", "测试 GUI 状态机", "运行正常", 1798444800000)

	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("NewNodeApp failed: %v", err)
	}
	defer app.Close()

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
	if !app.Config().AllowLAN {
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

	// Async scan + full-text filter + Markdown formatting & export
	app.ScanAsync(true)
	deadline := time.Now().Add(4 * time.Second)
	for (app.IsScanning() || app.SessionCount() == 0) && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	hits := app.FilterSessions("GUI 状态机", "codex", 0)
	if len(hits) != 1 {
		t.Fatalf("expected 1 codex hit, got %d (total=%d)", len(hits), len(app.Sessions()))
	}
	// Async non-blocking LoadSessionDetail: first call triggers background load, then cache hits.
	_, _ = app.LoadSessionDetail(hits[0].GlobalID)
	var det *protocol.CanonicalSession
	var ok bool
	detailDeadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(detailDeadline) {
		if det, ok = app.LoadSessionDetail(hits[0].GlobalID); ok && det != nil {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	if !ok || det == nil {
		t.Fatalf("LoadSessionDetail failed for %q", hits[0].GlobalID)
	}
	md := formatSessionMarkdown(*det)
	if len(md) == 0 {
		t.Fatalf("expected non-empty markdown")
	}
	hf := formatHandoffMarkdown(*det, 2)
	if len(hf) == 0 {
		t.Fatalf("expected non-empty handoff")
	}
	expPath, err := app.ExportSessionMarkdown(det)
	if err != nil || expPath == "" {
		t.Fatalf("ExportSessionMarkdown failed: path=%q err=%v", expPath, err)
	}
	if _, err := os.Stat(expPath); err != nil {
		t.Fatalf("exported markdown missing at %q: %v", expPath, err)
	}

	// Verify PNG, ICO, and monochrome tray icon headers
	pngBytes := buildIconPNG(32)
	if !bytes.HasPrefix(pngBytes, []byte{0x89, 'P', 'N', 'G'}) {
		t.Fatalf("invalid PNG header")
	}
	trayBytes := platformTrayIcon()
	if !bytes.HasPrefix(trayBytes, []byte{0x89, 'P', 'N', 'G'}) || len(trayBytes) < 100 {
		t.Fatalf("invalid tray PNG: len=%d", len(trayBytes))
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

func TestNodeAppMasterMultiMasterPairingDiscoveryAndCLISkill(t *testing.T) {
	ctx := context.Background()

	// 1. Setup Worker node with a CJK Codex session
	workerData := t.TempDir()
	workerHome := t.TempDir()
	seedCodexSession(t, workerHome, "worker-sess-1", "/work/Alpha", "排查跨节点同步延迟", "已完成增量游标优化", 1798444900000)

	workerApp, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         workerData,
		HomeDir:         workerHome,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("worker NewNodeApp failed: %v", err)
	}
	defer workerApp.Close()

	if err := workerApp.UpdateConfig(func(c *config.NodeConfig) {
		c.NodeName = "Worker-Box"
		c.Port = 39431
		c.HostOverride = "127.0.0.1"
		c.RoleMode = config.RoleNode
	}); err != nil {
		t.Fatal(err)
	}
	if err := workerApp.Start(ctx); err != nil {
		t.Fatalf("worker Start failed: %v", err)
	}
	if _, err := workerApp.Hub().SyncLocal(ctx, true); err != nil {
		t.Fatalf("worker SyncLocal failed: %v", err)
	}

	// 2. Setup Master node with local session + isolated temp home/localAppData for CLI/Skill test
	masterData := t.TempDir()
	masterHome := t.TempDir()
	masterLocalApp := t.TempDir()
	seedCodexSession(t, masterHome, "master-sess-1", "/work/Beta", "修复本地网关端口绑定", "已锁定 127.0.0.1", 1798445000000)

	masterApp, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         masterData,
		HomeDir:         masterHome,
		LocalAppData:    masterLocalApp,
		DisableUDP:      true,
		DisableAutoSync: true,
		DiscoveryPort:   0,
	})
	if err != nil {
		t.Fatalf("master NewNodeApp failed: %v", err)
	}
	defer masterApp.Close()

	if err := masterApp.UpdateConfig(func(c *config.NodeConfig) {
		c.NodeName = "Master-Hub"
		c.Port = 39432
		c.GatewayPort = 39433
		c.GatewayEnabled = true
		c.RoleMode = config.RoleNode
	}); err != nil {
		t.Fatal(err)
	}
	if err := masterApp.Start(ctx); err != nil {
		t.Fatalf("master Start failed: %v", err)
	}

	// In node mode, discovery must be rejected and gateway must be stopped.
	if masterApp.HubStatus().GatewayRunning {
		t.Fatalf("expected gateway stopped in node mode")
	}
	if err := masterApp.SetDiscoveryScanning(true); err == nil {
		t.Fatalf("expected discovery start error in node mode")
	}

	// Switch to master mode -> worker stops, gateway starts.
	if err := masterApp.SetRoleMode(config.RoleMaster); err != nil {
		t.Fatalf("SetRoleMode(master) failed: %v", err)
	}
	snap := masterApp.HubStatus()
	if snap.RoleMode != config.RoleMaster || snap.WorkerRunning || !snap.GatewayRunning {
		t.Fatalf("unexpected master status: %+v", snap)
	}

	// Switch to multi_master -> both worker and gateway run.
	if err := masterApp.SetRoleMode(config.RoleMultiMaster); err != nil {
		t.Fatalf("SetRoleMode(multi_master) failed: %v", err)
	}
	snap = masterApp.HubStatus()
	if snap.RoleMode != config.RoleMultiMaster || !snap.WorkerRunning || !snap.GatewayRunning {
		t.Fatalf("unexpected multi_master status: %+v", snap)
	}

	// Sync local sessions on master
	if _, err := masterApp.Hub().SyncLocal(ctx, true); err != nil {
		t.Fatal(err)
	}

	// Pair Master -> Worker
	code, uri, err := workerApp.GeneratePairingTicket()
	if err != nil {
		t.Fatalf("worker GeneratePairingTicket failed: %v", err)
	}
	paired, err := masterApp.PairByURI(uri, code)
	if err != nil || paired == nil {
		t.Fatalf("master PairByURI failed: %v", err)
	}
	if _, err := masterApp.SyncNode(paired.NodeID); err != nil {
		t.Fatalf("master SyncNode failed: %v", err)
	}
	if len(masterApp.PairedNodes()) != 1 {
		t.Fatalf("expected 1 paired node, got %d", len(masterApp.PairedNodes()))
	}
	if wCode, wURI, wRem, wQR := workerApp.PairingSnapshot(); wCode != "" || wURI != "" || wRem != 0 || wQR != nil {
		t.Fatalf("expected worker pairing auto-closed after completion, got code=%q uri=%q rem=%d qr=%v", wCode, wURI, wRem, wQR != nil)
	}
	if !strings.Contains(workerApp.CurrentToast(), "已自动关闭配对") {
		t.Fatalf("expected worker toast to mention auto-closed pairing, got %q", workerApp.CurrentToast())
	}

	// Verify multi-node counts, projects, and CJK full-text QuerySessions
	counts := masterApp.CountsByNode()
	if counts[masterApp.Identity().NodeID] != 1 || counts[workerApp.Identity().NodeID] != 1 {
		t.Fatalf("unexpected multi-node counts: %+v", counts)
	}
	projects := masterApp.DistinctProjects("")
	if len(projects) < 2 {
		t.Fatalf("expected >=2 distinct projects, got %+v", projects)
	}
	qRes, err := masterApp.QuerySessions(store.QueryFilter{Query: "增量游标", Limit: 20})
	if err != nil || len(qRes.Items) != 1 || qRes.Items[0].Session.NodeID != workerApp.Identity().NodeID {
		t.Fatalf("expected CJK FTS5 hit from worker node, got res=%+v err=%v", qRes, err)
	}

	// ToggleNodeEnabled + UnpairNode
	if err := masterApp.ToggleNodeEnabled(paired.NodeID, false); err != nil {
		t.Fatalf("ToggleNodeEnabled failed: %v", err)
	}
	if masterApp.PairedNodes()[0].Enabled {
		t.Fatalf("expected paired node disabled")
	}
	if err := masterApp.UnpairNode(paired.NodeID); err != nil {
		t.Fatalf("UnpairNode failed: %v", err)
	}
	if len(masterApp.PairedNodes()) != 0 {
		t.Fatalf("expected 0 paired nodes after unpair")
	}

	// CLI & Skill install into isolated temp directories
	if masterApp.IsCLIInstalled() || masterApp.IsSkillInstalled() {
		t.Fatalf("expected CLI and Skill initially uninstalled in temp dirs")
	}
	cliPaths, skillPaths, err := masterApp.InstallCLIAndSkill()
	if err != nil || len(cliPaths) == 0 || len(skillPaths) == 0 {
		t.Fatalf("InstallCLIAndSkill failed: cli=%v skill=%v err=%v", cliPaths, skillPaths, err)
	}
	if !masterApp.IsCLIInstalled() || !masterApp.IsSkillInstalled() {
		t.Fatalf("expected CLI and Skill installed after InstallCLIAndSkill")
	}

	// Verify PRISMNODE_* env overrides & flag precedence (used by PrismKit.app thin shell)
	t.Setenv("PRISMNODE_ROLE", "multi_master")
	t.Setenv("PRISMNODE_GATEWAY_PORT", "19436")
	t.Setenv("PRISMNODE_WORKER_PORT", "39455")
	role, gwPort, wkPort := resolveLaunchOverrides(launchOpts{})
	if role != "multi_master" || gwPort != 19436 || wkPort != 39455 {
		t.Fatalf("expected env overrides (multi_master, 19436, 39455), got (%q, %d, %d)", role, gwPort, wkPort)
	}
	role2, gwPort2, wkPort2 := resolveLaunchOverrides(launchOpts{role: "master", gatewayPort: 19437, workerPort: 39456})
	if role2 != "master" || gwPort2 != 19437 || wkPort2 != 39456 {
		t.Fatalf("expected explicit flag precedence (master, 19437, 39456), got (%q, %d, %d)", role2, gwPort2, wkPort2)
	}
}

func TestNodeAppBindInterfaceSelectionAndErrors(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()

	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("NewNodeApp failed: %v", err)
	}
	defer app.Close()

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
	appMissing, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         missingDir,
		HomeDir:         t.TempDir(),
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer appMissing.Close()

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
		appValid, err := NewNodeAppWithOptions(hub.Options{
			DataDir:         validDir,
			HomeDir:         t.TempDir(),
			DisableUDP:      true,
			DisableAutoSync: true,
		})
		if err != nil {
			t.Fatal(err)
		}
		defer appValid.Close()
		bIP, bIface = appValid.BoundStatus()
		if bIP != routable.IPv4 || bIface != routable.Name {
			t.Fatalf("expected canonical init bound (%q, %q), got (%q, %q)", routable.IPv4, routable.Name, bIP, bIface)
		}
	}
}

func TestNodeAppScanAsyncErrorSurfaced(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	seedCodexSession(t, homeDir, "err-sess-1", "/repo/Err", "扫描错误可见性", "测试", time.Now().UnixMilli())

	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	// Close the underlying store so SyncLocal returns a real SQLite error.
	_ = app.Hub().Store().Close()

	app.ScanAsync(true)
	deadline := time.Now().Add(3 * time.Second)
	for app.IsScanning() && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	if app.LastScanError() == "" {
		t.Fatalf("expected LastScanError to be populated when SyncLocal fails")
	}
	if !strings.Contains(app.CurrentToast(), "本地扫描失败") {
		t.Fatalf("expected failure toast to be shown, got %q", app.CurrentToast())
	}
	ver, list := app.SessionSummariesWithVersion()
	if ver != app.SessionsVersion() || len(list) != 0 {
		t.Fatalf("unexpected SessionSummariesWithVersion on closed store: ver=%d len=%d", ver, len(list))
	}
}

func TestNodeAppIPCPairingAutoClosesViaSSE(t *testing.T) {
	ctx := context.Background()
	var ipcPtr atomic.Pointer[uiIPCServer]

	workerApp, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         t.TempDir(),
		HomeDir:         t.TempDir(),
		DisableUDP:      true,
		DisableAutoSync: true,
		OnChange: func() {
			if srv := ipcPtr.Load(); srv != nil {
				srv.Broadcast("state")
			}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer workerApp.Close()
	if err := workerApp.UpdateConfig(func(c *config.NodeConfig) {
		c.NodeName = "SSE-Worker"
		c.Port = 39481
		c.HostOverride = "127.0.0.1"
		c.AllowLAN = true
		c.RoleMode = config.RoleNode
	}); err != nil {
		t.Fatal(err)
	}
	if err := workerApp.Start(ctx); err != nil {
		t.Fatal(err)
	}

	ipc, err := startUIIPCServer(workerApp, nil)
	if err != nil {
		t.Fatal(err)
	}
	ipcPtr.Store(ipc)
	defer ipc.Close()

	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()

	code, uri, err := client.GeneratePairingTicket()
	if err != nil || code == "" || uri == "" {
		t.Fatalf("client GeneratePairingTicket failed: code=%q uri=%q err=%v", code, uri, err)
	}
	if gotCode, _, rem, _ := client.PairingSnapshot(); gotCode != code || rem <= 0 {
		t.Fatalf("expected active remote pairing snapshot, got code=%q rem=%d", gotCode, rem)
	}

	masterApp, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         t.TempDir(),
		HomeDir:         t.TempDir(),
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer masterApp.Close()
	if err := masterApp.UpdateConfig(func(c *config.NodeConfig) {
		c.NodeName = "SSE-Master"
		c.Port = 39482
		c.GatewayPort = 39483
		c.GatewayEnabled = false
		c.RoleMode = config.RoleMaster
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := masterApp.PairByURI(uri, code); err != nil {
		t.Fatalf("master PairByURI failed: %v", err)
	}

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		gotCode, _, _, _ := client.PairingSnapshot()
		if gotCode == "" && strings.Contains(client.CurrentToast(), "已自动关闭配对") {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	gotCode, gotURI, gotRem, _ := client.PairingSnapshot()
	t.Fatalf("expected remote client pairing to auto-close via SSE, got code=%q uri=%q rem=%d toast=%q", gotCode, gotURI, gotRem, client.CurrentToast())
}

func TestFilterFullErrorToastAndConfigFormatting(t *testing.T) {
	now := time.Now()
	sessions := []protocol.CanonicalSession{
		{GlobalID: "g-codex", Title: "Codex Task", ProjectName: "PrismKit", Tool: protocol.ToolCodex, UpdatedAtMs: now.UnixMilli()},
		{GlobalID: "g-claude", Title: "Claude Task", ProjectName: "Other", Tool: protocol.ToolClaude, UpdatedAtMs: now.UnixMilli()},
		{GlobalID: "g-custom", Title: "Custom Source Task", ProjectName: "PrismKit", Tool: protocol.ToolCustom, UpdatedAtMs: now.UnixMilli()},
	}
	get := func() []protocol.CanonicalSession { return sessions }

	var fc SessionFilterCache
	// nil enabledTools allows everything; project filter is case-insensitive.
	allProj := fc.FilterFull(1, get, "all", "", "", "all", nil, "prismkit", 0, now)
	if len(allProj) != 2 {
		t.Fatalf("expected 2 PrismKit sessions, got %d (%+v)", len(allProj), allProj)
	}
	// Empty non-nil enabledTools hides built-in tools but keeps ToolCustom.
	onlyCustom := fc.FilterFull(1, get, "all", "", "", "all", []string{}, "all", 0, now)
	if len(onlyCustom) != 1 || onlyCustom[0].GlobalID != "g-custom" {
		t.Fatalf("expected only custom session with empty enabledTools, got %+v", onlyCustom)
	}
	// Specific enabledTools keeps matching built-in tool plus ToolCustom.
	codexAndCustom := fc.FilterFull(1, get, "all", "", "", "all", []string{protocol.ToolCodex}, "", 0, now)
	if len(codexAndCustom) != 2 {
		t.Fatalf("expected codex + custom sessions, got %+v", codexAndCustom)
	}

	// Config-driven Markdown & Handoff formatting.
	sess := protocol.CanonicalSession{
		GlobalID:    "n1:codex:1",
		Title:       "Parity Session",
		Tool:        protocol.ToolCodex,
		NodeName:    "Mac",
		ProjectName: "PrismKit",
		Turns: []protocol.CanonicalTurn{
			{TurnIndex: 0, UserText: "first q", AssistantText: "first a", ToolSummary: []string{"bash: ls"}},
			{TurnIndex: 1, UserText: "second q", AssistantText: "second a", ToolSummary: []string{"edit: a.go"}},
		},
	}
	cfg := config.DefaultConfig()
	cfg.ExportIncludeMetadataHeader = false
	cfg.ExportIncludeToolSummary = false
	md := formatSessionMarkdownWithConfig(sess, *cfg)
	if strings.Contains(md, "Global ID") || strings.Contains(md, "### Tools") {
		t.Fatalf("expected metadata header and tool summary omitted, got:\n%s", md)
	}
	cfg.HandoffDefaultTurns = 0
	hfAll := formatHandoffMarkdownWithConfig(sess, *cfg)
	if !strings.Contains(hfAll, "showing all 2") || !strings.Contains(hfAll, "first q") {
		t.Fatalf("expected all turns in handoff with HandoffDefaultTurns=0, got:\n%s", hfAll)
	}
	cfg.HandoffDefaultTurns = 1
	hfLast := formatHandoffMarkdownWithConfig(sess, *cfg)
	if !strings.Contains(hfLast, "showing last 1") || strings.Contains(hfLast, "first q") {
		t.Fatalf("expected only last 1 turn in handoff, got:\n%s", hfLast)
	}

	// Local & IPC error toast + SSE empty-toast preservation.
	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         t.TempDir(),
		HomeDir:         t.TempDir(),
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()

	app.ShowErrorToast("本地错误")
	if app.CurrentToast() != "本地错误" || !app.ToastIsError() {
		t.Fatalf("expected local error toast, got msg=%q isErr=%v", app.CurrentToast(), app.ToastIsError())
	}
	app.ShowToast("已复制")
	if app.CurrentToast() != "已复制" || app.ToastIsError() {
		t.Fatalf("expected normal toast after ShowToast, got msg=%q isErr=%v", app.CurrentToast(), app.ToastIsError())
	}

	ipc, err := startUIIPCServer(app, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()

	// Clear daemon toast so dto.Toast == "".
	app.ShowToast("")
	client.ShowErrorToast("路径不存在")
	if err := client.fetchState(false); err != nil {
		t.Fatal(err)
	}
	if client.CurrentToast() != "路径不存在" || !client.ToastIsError() {
		t.Fatalf("expected fetchState with empty dto.Toast to preserve active local error toast, got msg=%q isErr=%v", client.CurrentToast(), client.ToastIsError())
	}

	// Expired local toast should be cleared by fetchState.
	client.mu.Lock()
	client.toastUntil = time.Now().Add(-time.Second)
	client.mu.Unlock()
	if err := client.fetchState(false); err != nil {
		t.Fatal(err)
	}
	if client.CurrentToast() != "" || client.ToastIsError() {
		t.Fatalf("expected expired local toast cleared, got msg=%q isErr=%v", client.CurrentToast(), client.ToastIsError())
	}

	// IPC /ui/toast with is_error=true, then backward-compatible payload without is_error.
	postToast := func(body any) {
		t.Helper()
		raw, _ := json.Marshal(body)
		req, _ := http.NewRequest(http.MethodPost, "http://"+ipc.Addr()+"/ui/toast", bytes.NewReader(raw))
		req.Header.Set(headerUIToken, ipc.Token())
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("expected 200 from /ui/toast, got %d", resp.StatusCode)
		}
	}
	postToast(map[string]any{"message": "远程错误", "is_error": true})
	if err := client.fetchState(false); err != nil {
		t.Fatal(err)
	}
	if client.CurrentToast() != "远程错误" || !client.ToastIsError() {
		t.Fatalf("expected daemon error toast via IPC, got msg=%q isErr=%v", client.CurrentToast(), client.ToastIsError())
	}
	postToast(map[string]any{"message": "普通提示"})
	if err := client.fetchState(false); err != nil {
		t.Fatal(err)
	}
	if client.CurrentToast() != "普通提示" || client.ToastIsError() {
		t.Fatalf("expected backward-compatible normal toast via IPC, got msg=%q isErr=%v", client.CurrentToast(), client.ToastIsError())
	}
}

func TestMemoryStage4ABridgeAndIPCRoutes(t *testing.T) {
	// Weekday 1..7 alignment (Swift convention)
	if memoryWeekdayLabel(1) != "周日" || memoryWeekdayLabel(2) != "周一" || memoryWeekdayLabel(7) != "周六" {
		t.Fatalf("unexpected weekday labels: 1=%s 2=%s 7=%s", memoryWeekdayLabel(1), memoryWeekdayLabel(2), memoryWeekdayLabel(7))
	}

	// Runner command preview delegates to MemoryConfig.CommandPreview
	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = "/tmp/test-vault"
	cfg.AgentRunnerPreset = config.MemoryRunnerClaude
	cfg.AgentRunnerTransport = config.MemoryTransportACP
	cfg.SetAgentModel(config.MemoryRunnerClaude, "claude-opus-4-6")
	cfg.SetAgentThinkingLevel(config.MemoryRunnerClaude, "high")
	preview := memoryRunnerCommandPreview(cfg)
	if !strings.Contains(preview, "claude-code-acp") || !strings.Contains(preview, "claude-opus-4-6") || !strings.Contains(preview, "high") {
		t.Fatalf("unexpected ACP command preview: %q", preview)
	}

	// Tolaria multi-vault parsing + metadata inspection
	v1 := t.TempDir()
	v2 := t.TempDir()
	if err := os.WriteFile(filepath.Join(v1, "AGENTS.md"), []byte("# agents"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(v1, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}
	rawJSON := fmt.Sprintf(`{"activePath":%q,"vaults":[{"path":%q},{"path":%q}]}`, v2, v1, v2)
	paths := parseAllTolariaVaultPaths([]byte(rawJSON))
	if len(paths) != 2 || paths[0] != v2 || paths[1] != v1 {
		t.Fatalf("unexpected parsed tolaria vault paths: %v", paths)
	}
	info := inspectVaultInfo(v1, "tolaria")
	if !info.HasAgentsMD || !info.HasGit || info.Source != "tolaria" {
		t.Fatalf("unexpected vault info: %+v", info)
	}

	// IPC roundtrip for Stage 4A endpoints
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatalf("NewNodeAppWithOptions failed: %v", err)
	}
	defer app.Close()

	if err := app.UpdateConfig(func(c *config.NodeConfig) {
		c.Memory.Enabled = true
		c.Memory.VaultPath = v1
	}); err != nil {
		t.Fatal(err)
	}

	ipc, err := startUIIPCServer(app, func() {})
	if err != nil {
		t.Fatalf("startUIIPCServer failed: %v", err)
	}
	defer ipc.Close()

	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), nil, nil, nil)
	if err != nil {
		t.Fatalf("NewRemoteNodeClient failed: %v", err)
	}
	defer client.Close()

	// Calendar / Backlog / Weekly / Backfill
	if _, err := client.MemoryCalendarMonth(2026, 12); err != nil {
		t.Fatalf("MemoryCalendarMonth failed: %v", err)
	}
	if _, err := client.MemoryCalendarDayEntries("2026-12-29"); err != nil {
		t.Fatalf("MemoryCalendarDayEntries failed: %v", err)
	}
	if _, err := client.MemoryRecentBacklogDays(14); err != nil {
		t.Fatalf("MemoryRecentBacklogDays failed: %v", err)
	}
	if _, err := client.MemoryWeeklySummaries(12); err != nil {
		t.Fatalf("MemoryWeeklySummaries failed: %v", err)
	}
	_ = client.MemoryBackfillSnapshot()
	client.MemorySelectBackfillLogDate("2026-12-29")

	// Targeted prompt POST & GET
	prompt, err := client.MemoryCopyablePromptForTarget(memory.DistillStartOptions{
		Kind:       memory.TaskDaily,
		TargetDate: "2026-12-28",
	})
	if err != nil || !strings.Contains(prompt, "2026-12-28") {
		t.Fatalf("expected targeted prompt with 2026-12-28, got err=%v prompt=%q", err, prompt)
	}

	// Runner metadata endpoints
	if opts := client.MemoryActiveThinkingOptions(); opts == nil {
		t.Fatalf("expected non-nil thinking options slice")
	}
	_, _ = client.MemoryCachedRunnerCatalog()
	_ = client.MemoryLastACPTestResult()

	// Unified search
	if _, err := client.MemorySearchUnified("hello", 5); err != nil {
		t.Fatalf("MemorySearchUnified failed: %v", err)
	}

	// Inbox propose + DELETE roundtrip
	it, err := client.MemoryPropose(memory.ProposeRequest{
		Kind:    memory.ProposalFact,
		Title:   "IPC Delete Test",
		Content: "temporary item",
	})
	if err != nil || it == nil || it.ID == "" {
		t.Fatalf("MemoryPropose failed: it=%+v err=%v", it, err)
	}
	if !client.MemoryDeleteInboxItem(it.ID) {
		t.Fatalf("expected MemoryDeleteInboxItem(%s) to return true", it.ID)
	}
	if client.MemoryDeleteInboxItem(it.ID) {
		t.Fatalf("expected second MemoryDeleteInboxItem(%s) to return false", it.ID)
	}
}

func TestStateSessionDetailLRUCooldownAndStaleRevalidate(t *testing.T) {
	// 1. Verify LRU eviction promotes accessed entries instead of FIFO evicting them.
	entries := make(map[string]*sessionDetailEntry)
	fresh := make(map[string]*protocol.CanonicalSession)
	var seq uint64
	for i := 0; i < detailCacheCap; i++ {
		id := fmt.Sprintf("s-%02d", i)
		e := &sessionDetailEntry{
			sess:           &protocol.CanonicalSession{GlobalID: id},
			fetchedVersion: 1,
		}
		seq++
		e.lastAccess.Store(seq)
		entries[id] = e
		fresh[id] = e.sess
	}
	// Touch s-00 so s-01 becomes the least-recently-used entry.
	seq++
	entries["s-00"].lastAccess.Store(seq)
	extra := &sessionDetailEntry{
		sess:           &protocol.CanonicalSession{GlobalID: "s-new"},
		fetchedVersion: 1,
	}
	seq++
	extra.lastAccess.Store(seq)
	entries["s-new"] = extra
	fresh["s-new"] = extra.sess
	evictLRUDetailEntry(entries, fresh, detailCacheCap)
	if len(entries) != detailCacheCap {
		t.Fatalf("expected LRU cap %d, got %d", detailCacheCap, len(entries))
	}
	if _, ok := entries["s-00"]; !ok {
		t.Fatalf("expected recently accessed s-00 to remain in LRU cache")
	}
	if _, ok := entries["s-01"]; ok {
		t.Fatalf("expected least-recently-used s-01 to be evicted")
	}

	// 2. Verify NodeApp.LoadSessionDetail error cooldown and stale-while-revalidate.
	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         t.TempDir(),
		HomeDir:         t.TempDir(),
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()

	missingID := "nonexistent-session-id"
	if det, ok := app.LoadSessionDetail(missingID); ok || det != nil {
		t.Fatalf("expected miss for missing session, got ok=%v det=%v", ok, det)
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		app.detailMu.RLock()
		until := app.detailFailedAt[missingID]
		app.detailMu.RUnlock()
		if !until.IsZero() {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	app.detailMu.RLock()
	cooldownUntil := app.detailFailedAt[missingID]
	app.detailMu.RUnlock()
	if time.Until(cooldownUntil) < 3*time.Second {
		t.Fatalf("expected ~5s cooldown recorded for missing session, got remaining=%v", time.Until(cooldownUntil))
	}

	// Calling again during cooldown must NOT respawn detailLoading.
	_, _ = app.LoadSessionDetail(missingID)
	app.detailMu.RLock()
	reloading := app.detailLoading[missingID]
	app.detailMu.RUnlock()
	if reloading {
		t.Fatalf("expected cooldown to suppress immediate retry for %q", missingID)
	}

	// 3. Seed a cached entry with an older version and ensure stale session is returned immediately.
	cached := &protocol.CanonicalSession{GlobalID: "stale-id", Title: "old", UpdatedAtMs: 1}
	oldEntry := &sessionDetailEntry{sess: cached, fetchedVersion: 0}
	oldEntry.lastAccess.Store(app.detailAccessSeq.Add(1))
	app.detailMu.Lock()
	app.detailCache["stale-id"] = oldEntry
	app.detailFailedAt["stale-id"] = time.Now().Add(5 * time.Second)
	app.detailMu.Unlock()
	// Bump via version check mismatch (fetchedVersion 0 vs simulated stale)
	oldEntry.fetchedVersion = app.hub.SessionsVersion() + 99
	got, ok := app.LoadSessionDetail("stale-id")
	if !ok || got == nil || got.Title != "old" {
		t.Fatalf("expected stale session returned immediately, got ok=%v got=%+v", ok, got)
	}
}

type memoryRefreshCounterUI struct {
	UIController
	sessionsVer atomic.Uint64
	linksCalls  atomic.Int32
	statusCalls atomic.Int32
	status      memory.StatusSummary
	blockOnce   sync.Once
	enteredCh   chan struct{}
	releaseCh   chan struct{}
}

func (m *memoryRefreshCounterUI) SessionsVersion() uint64 { return m.sessionsVer.Load() }
func (m *memoryRefreshCounterUI) MemoryStatus() memory.StatusSummary {
	m.statusCalls.Add(1)
	if m.enteredCh != nil && m.releaseCh != nil {
		m.blockOnce.Do(func() {
			close(m.enteredCh)
			<-m.releaseCh
		})
	}
	return m.status
}
func (m *memoryRefreshCounterUI) MemoryDistillSnapshot() memory.DistillSnapshot {
	return memory.DistillSnapshot{}
}
func (m *memoryRefreshCounterUI) MemoryBackfillSnapshot() memory.BackfillQueueState {
	return memory.BackfillQueueState{}
}
func (m *memoryRefreshCounterUI) MemorySessionLinks() map[string]memory.SessionMemoryLink {
	m.linksCalls.Add(1)
	return map[string]memory.SessionMemoryLink{}
}
func (m *memoryRefreshCounterUI) MemoryToolStatus() MemoryToolStatus { return MemoryToolStatus{} }
func (m *memoryRefreshCounterUI) MemoryWikiSkillStatus() memory.WikiSkillStatus {
	return memory.WikiSkillStatus{}
}
func (m *memoryRefreshCounterUI) MemoryCachedRunnerCatalog() (memory.RunnerCatalog, bool) {
	return memory.RunnerCatalog{}, false
}
func (m *memoryRefreshCounterUI) MemoryActiveThinkingOptions() []memory.ThinkingOption {
	return nil
}
func (m *memoryRefreshCounterUI) MemoryLastACPTestResult() *memory.ACPTestResult { return nil }

func TestMemoryPassiveRefreshThrottlingAndLinksGating(t *testing.T) {
	fake := &memoryRefreshCounterUI{
		status: memory.StatusSummary{
			VaultExists: false,
			TotalNotes:  10,
		},
	}
	fake.sessionsVer.Store(1)
	var mc memoryViewCache

	waitIdle := func() {
		t.Helper()
		dl := time.Now().Add(2 * time.Second)
		for time.Now().Before(dl) {
			if mc.isInitialized() && !mc.isRefreshing() {
				return
			}
			time.Sleep(5 * time.Millisecond)
		}
		t.Fatalf("memoryViewCache refresh did not settle")
	}

	// Initial refresh fetches links once.
	mc.triggerRefresh(fake, nil, "", false)
	waitIdle()
	if fake.linksCalls.Load() != 1 || fake.statusCalls.Load() != 1 {
		t.Fatalf("initial refresh counts: links=%d status=%d, want 1/1", fake.linksCalls.Load(), fake.statusCalls.Load())
	}

	// Passive tick within 10s with same version & project is skipped completely.
	mc.triggerRefresh(fake, nil, "", false)
	time.Sleep(20 * time.Millisecond)
	if fake.statusCalls.Load() != 1 || fake.linksCalls.Load() != 1 {
		t.Fatalf("expected passive tick throttled, got links=%d status=%d", fake.linksCalls.Load(), fake.statusCalls.Load())
	}

	// Simulate >10s elapsed with unchanged status/version: status refreshes, heavy MemorySessionLinks is skipped.
	mc.mu.Lock()
	mc.lastRefresh = time.Now().Add(-memoryPassivePollInterval - time.Second)
	mc.mu.Unlock()
	mc.triggerRefresh(fake, nil, "", false)
	waitIdle()
	if fake.statusCalls.Load() != 2 || fake.linksCalls.Load() != 1 {
		t.Fatalf("expected links skipped when unchanged after interval, got links=%d status=%d", fake.linksCalls.Load(), fake.statusCalls.Load())
	}

	// Force refresh always refetches MemorySessionLinks.
	mc.triggerRefresh(fake, nil, "", true)
	waitIdle()
	if fake.linksCalls.Load() != 2 {
		t.Fatalf("expected forced refresh to call MemorySessionLinks, got %d", fake.linksCalls.Load())
	}

	// SessionsVersion bump triggers refresh and refetches MemorySessionLinks.
	fake.sessionsVer.Store(2)
	mc.triggerRefresh(fake, nil, "", false)
	waitIdle()
	if fake.linksCalls.Load() != 3 {
		t.Fatalf("expected version bump to refetch MemorySessionLinks, got %d", fake.linksCalls.Load())
	}

	// Concurrent passive + forced refresh: forced refresh must NOT be dropped.
	blocked := &memoryRefreshCounterUI{
		status:    memory.StatusSummary{VaultExists: false, TotalNotes: 10},
		enteredCh: make(chan struct{}),
		releaseCh: make(chan struct{}),
	}
	blocked.sessionsVer.Store(1)
	var mc2 memoryViewCache
	mc2.triggerRefresh(blocked, nil, "proj-a", false)
	select {
	case <-blocked.enteredCh:
	case <-time.After(2 * time.Second):
		t.Fatalf("timed out waiting for passive refresh to enter MemoryStatus")
	}
	// Fire a forced refresh while passive refresh is still running.
	mc2.triggerRefresh(blocked, nil, "proj-b", true)
	close(blocked.releaseCh)

	dl := time.Now().Add(2 * time.Second)
	for time.Now().Before(dl) {
		mc2.mu.RLock()
		done := mc2.initialized && !mc2.refreshing && !mc2.pendingForce && blocked.linksCalls.Load() >= 2
		mc2.mu.RUnlock()
		if done {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if blocked.statusCalls.Load() != 2 || blocked.linksCalls.Load() != 2 {
		t.Fatalf("expected queued forced refresh to run after passive refresh, got status=%d links=%d", blocked.statusCalls.Load(), blocked.linksCalls.Load())
	}
	mc2.mu.RLock()
	lastProj := mc2.lastCtxProj
	mc2.mu.RUnlock()
	if lastProj != "proj-b" {
		t.Fatalf("expected chained forced refresh to use latest ctxProject %q, got %q", "proj-b", lastProj)
	}

	// markDetailCacheStaleLocked(currentVer) preserves entries already fetched at >= currentVer.
	rc := &RemoteNodeClient{
		detailCache:   make(map[string]*protocol.CanonicalSession),
		detailEntries: make(map[string]*sessionDetailEntry),
	}
	rc.detailEntries["old"] = &sessionDetailEntry{sess: &protocol.CanonicalSession{GlobalID: "old"}, fetchedVersion: 1}
	rc.detailCache["old"] = rc.detailEntries["old"].sess
	rc.detailEntries["cur"] = &sessionDetailEntry{sess: &protocol.CanonicalSession{GlobalID: "cur"}, fetchedVersion: 2}
	rc.detailCache["cur"] = rc.detailEntries["cur"].sess
	rc.markDetailCacheStaleLocked(2)
	if _, ok := rc.detailCache["old"]; ok {
		t.Fatalf("expected version-1 entry cleared from detailCache on version 2")
	}
	if _, ok := rc.detailCache["cur"]; !ok {
		t.Fatalf("expected version-2 entry preserved in detailCache on version 2")
	}
}

func TestCrossPlatformBase(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{`d:\Projects\yudao-cloud\src\PageDefinitionDiscovery.java`, "PageDefinitionDiscovery.java"},
		{`/Users/ive4/Projects/PrismKit/Sources/App.swift`, "App.swift"},
		{`C:\mixed/path\dir/file.txt`, "file.txt"},
		{`d:\trailing\slash\`, "slash"},
		{`README.md`, "README.md"},
		{`   `, ""},
	}
	for _, tc := range cases {
		if got := crossPlatformBase(tc.in); got != tc.want {
			t.Fatalf("crossPlatformBase(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestCrossPlatformShortFilePathAndStem(t *testing.T) {
	shortCases := []struct {
		in   string
		max  int
		want string
	}{
		{`d:\Projects\yudao-cloud\sql\releases\3.2.5\README.md`, 2, "3.2.5/README.md"},
		{`/Users/ive4/Projects/PrismKit/Sources/App.swift`, 2, "Sources/App.swift"},
		{`C:\mixed/path\dir/file.txt`, 2, "dir/file.txt"},
		{`d:\trailing\slash\`, 2, "trailing/slash"},
		{`README.md`, 2, "README.md"},
		{`   `, 2, ""},
	}
	for _, tc := range shortCases {
		if got := crossPlatformShortFilePath(tc.in, tc.max); got != tc.want {
			t.Fatalf("crossPlatformShortFilePath(%q, %d) = %q, want %q", tc.in, tc.max, got, tc.want)
		}
	}

	stemCases := []struct {
		in   string
		want string
	}{
		{`d:\Vault\10-Wiki\Architecture.md`, "Architecture"},
		{`10-Wiki/Guide/Setup.md`, "Setup"},
		{`.gitignore`, ".gitignore"},
		{`plain`, "plain"},
	}
	for _, tc := range stemCases {
		if got := crossPlatformStem(tc.in); got != tc.want {
			t.Fatalf("crossPlatformStem(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestDrawFlowWrapClampsAndWraps(t *testing.T) {
	ops := new(op.Ops)
	gtx := layout.Context{
		Ops: ops,
		Constraints: layout.Constraints{
			Max: image.Pt(200, 500),
		},
	}
	items := []layout.Widget{
		func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{Size: image.Pt(110, 22)} },
		func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{Size: image.Pt(120, 22)} },
		func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{Size: image.Pt(350, 22)} },
	}
	dims := drawFlowWrap(gtx, 5, 5, items)
	if dims.Size.X > 200 {
		t.Fatalf("expected wrapped width <= 200, got %d", dims.Size.X)
	}
	if dims.Size.Y <= 22 {
		t.Fatalf("expected wrapped height > 22, got %d", dims.Size.Y)
	}
}
