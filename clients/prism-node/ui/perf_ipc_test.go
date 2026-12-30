// SPDX-License-Identifier: MIT
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

func TestMarkdownCacheHitsAndEviction(t *testing.T) {
	c := newMarkdownCache()
	md := "# 标题\n\n包含 **加粗** 和 `inline`"

	b1 := c.getOrParse("s1", 0, "a", md)
	if c.misses != 1 || c.hits != 0 {
		t.Fatalf("expected 1 miss / 0 hits, got %d / %d", c.misses, c.hits)
	}
	if len(b1) != 2 || b1[1].cleanText != "包含 加粗 和 `inline`" {
		t.Fatalf("expected pre-cleaned text preserving inline backticks, got %+v", b1)
	}

	b2 := c.getOrParse("s1", 0, "a", md)
	if c.misses != 1 || c.hits != 1 || len(b2) != 2 {
		t.Fatalf("expected cache hit, got misses=%d hits=%d", c.misses, c.hits)
	}

	// Same key, changed content -> miss
	_ = c.getOrParse("s1", 0, "a", md+"!")
	if c.misses != 2 {
		t.Fatalf("expected miss on content change, got %d", c.misses)
	}

	// Switch session -> multi-session LRU retains both s1 and s2 entries
	_ = c.getOrParse("s2", 0, "a", md)
	if len(c.entries) != 2 || c.lru.Len() != 2 {
		t.Fatalf("expected multi-session LRU with 2 entries for s1+s2, got len=%d lru=%d", len(c.entries), c.lru.Len())
	}
	_ = c.getOrParse("s1", 0, "a", md+"!")
	if c.hits != 2 || c.misses != 3 {
		t.Fatalf("expected s1 cache hit after switching to s2, got misses=%d hits=%d", c.misses, c.hits)
	}
}

func TestSessionFilterCacheMemoization(t *testing.T) {
	now := time.Now()
	oldMs := now.Add(-10 * 24 * time.Hour).UnixMilli()
	freshMs := now.Add(-2 * time.Hour).UnixMilli()

	sessions := []protocol.CanonicalSession{
		{GlobalID: "g1", Title: "Fix Win32 Clipboard", ProjectName: "PrismKit", Tool: "codex", UpdatedAtMs: freshMs},
		{GlobalID: "g2", Title: "Old Linux Build", ProjectName: "Tools", Tool: "claude", UpdatedAtMs: oldMs},
		{GlobalID: "g3", Title: "T3 Orchestrated Task", ProjectName: "PrismKit", Tool: "codex", ViaOrchestrator: "t3code", UpdatedAtMs: freshMs},
	}

	var calls int
	getSummaries := func() []protocol.CanonicalSession {
		calls++
		return sessions
	}

	var fc SessionFilterCache
	r1 := fc.Filter(1, getSummaries, "prism", "all", 7, now)
	if len(r1) != 2 || calls != 1 || fc.misses != 1 || fc.hits != 0 {
		t.Fatalf("unexpected first filter: len=%d calls=%d hits=%d misses=%d", len(r1), calls, fc.hits, fc.misses)
	}

	// Identical params -> zero copy, zero rebuild, cache hit
	r2 := fc.Filter(1, getSummaries, "PRISM", "ALL", 7, now)
	if len(r2) != 2 || calls != 1 || fc.hits != 1 {
		t.Fatalf("expected cache hit: len=%d calls=%d hits=%d", len(r2), calls, fc.hits)
	}

	// Filter by orchestrator
	r3 := fc.Filter(1, getSummaries, "", "t3code", 0, now)
	if len(r3) != 1 || r3[0].GlobalID != "g3" {
		t.Fatalf("expected orchestrator match g3, got %+v", r3)
	}

	// Version bump forces re-index
	_ = fc.Filter(2, getSummaries, "", "all", 0, now)
	if calls != 2 {
		t.Fatalf("expected re-index on version bump, got calls=%d", calls)
	}
}

func TestSystemDarkModeCache(t *testing.T) {
	sysDarkCache.mu.Lock()
	origInit := sysDarkCache.initialized
	origVal := sysDarkCache.value
	origChecked := sysDarkCache.checkedAt
	origProbe := sysDarkCache.probeFn
	origFast := sysDarkCache.fastProbe
	sysDarkCache.mu.Unlock()
	defer func() {
		sysDarkCache.mu.Lock()
		sysDarkCache.initialized = origInit
		sysDarkCache.value = origVal
		sysDarkCache.checkedAt = origChecked
		sysDarkCache.refreshing = false
		sysDarkCache.probeFn = origProbe
		sysDarkCache.fastProbe = origFast
		sysDarkCache.mu.Unlock()
	}()

	var probes atomic.Int32
	sysDarkCache.mu.Lock()
	sysDarkCache.initialized = false
	sysDarkCache.value = false
	sysDarkCache.checkedAt = time.Time{}
	sysDarkCache.refreshing = false
	sysDarkCache.fastProbe = true
	sysDarkCache.probeFn = func() bool {
		return probes.Add(1)%2 == 1
	}
	sysDarkCache.mu.Unlock()

	if !detectSystemDarkMode() {
		t.Fatalf("expected first probe true")
	}
	if !detectSystemDarkMode() {
		t.Fatalf("expected cached true within TTL")
	}
	if probes.Load() != 1 {
		t.Fatalf("expected 1 probe within TTL, got %d", probes.Load())
	}

	// Expire TTL -> re-probe in fast mode
	sysDarkCache.mu.Lock()
	sysDarkCache.checkedAt = time.Now().Add(-systemDarkModeTTL - time.Second)
	sysDarkCache.mu.Unlock()
	if detectSystemDarkMode() {
		t.Fatalf("expected second probe false after TTL")
	}
	if probes.Load() != 2 {
		t.Fatalf("expected 2 probes after TTL, got %d", probes.Load())
	}

	// Slow mode returns cached immediately and refreshes async
	sysDarkCache.mu.Lock()
	sysDarkCache.fastProbe = false
	sysDarkCache.checkedAt = time.Now().Add(-systemDarkModeTTL - time.Second)
	sysDarkCache.mu.Unlock()
	if detectSystemDarkMode() {
		t.Fatalf("expected cached false immediately in slow mode")
	}
	deadline := time.Now().Add(time.Second)
	for probes.Load() < 3 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if probes.Load() != 3 {
		t.Fatalf("expected async refresh probe=3, got %d", probes.Load())
	}
}

func TestUIIPCServerAndRemoteClient(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()

	cdx := filepath.Join(homeDir, ".codex", "sessions", "2026", "ipc1.jsonl")
	if err := os.MkdirAll(filepath.Dir(cdx), 0o755); err != nil {
		t.Fatal(err)
	}
	content := `{"type":"session_meta","timestamp_ms":1798444800000,"payload":{"id":"ipc-codex-1","cwd":"/demo/IPC"}}` + "\n" +
		`{"type":"response_item","timestamp_ms":1798444801000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"IPC 测试消息"}]}}` + "\n" +
		`{"type":"response_item","timestamp_ms":1798444802000,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"IPC 正常响应"}]}}` + "\n"
	if err := os.WriteFile(cdx, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}

	var quitCalled atomic.Bool
	var ipc *uiIPCServer
	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
		OnChange: func() {
			if ipc != nil {
				ipc.Broadcast("state")
			}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	ipc, err = startUIIPCServer(app, func() {
		quitCalled.Store(true)
	})
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	// Unauthorized request must return 401
	resp, err := http.Get("http://" + ipc.Addr() + "/ui/state")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 without token, got %d", resp.StatusCode)
	}

	// Scan so we have a real summary + detail
	app.ScanAsync(true)
	deadline := time.Now().Add(3 * time.Second)
	for app.IsScanning() && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	if app.SessionCount() != 1 {
		t.Fatalf("expected 1 scanned session, got %d", app.SessionCount())
	}

	focusCh := make(chan struct{}, 1)
	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), nil, func() {
		select {
		case focusCh <- struct{}{}:
		default:
		}
	}, nil)
	if err != nil {
		t.Fatalf("NewRemoteNodeClient failed: %v", err)
	}
	defer client.Close()

	if client.SessionCount() != 1 {
		t.Fatalf("expected remote SessionCount=1, got %d", client.SessionCount())
	}
	sums := client.SessionSummaries()
	if len(sums) != 1 || len(sums[0].Turns) != 0 {
		t.Fatalf("expected lightweight summary with empty turns, got %+v", sums)
	}

	// On-demand detail load (async fetch)
	gid := sums[0].GlobalID
	_, _ = client.LoadSessionDetail(gid)
	var detail *protocol.CanonicalSession
	deadline = time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if d, ok := client.LoadSessionDetail(gid); ok {
			detail = d
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	if detail == nil || len(detail.Turns) == 0 {
		t.Fatalf("expected loaded detail with turns, got %+v", detail)
	}

	// Rescan bumps sessionsVersion and must invalidate cached session detail.
	prevVer := client.SessionsVersion()
	client.ScanAsync(true)
	deadline = time.Now().Add(3 * time.Second)
	for (app.IsScanning() || client.SessionsVersion() == prevVer) && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	client.mu.RLock()
	cachedLen := len(client.detailCache)
	client.mu.RUnlock()
	if cachedLen != 0 {
		t.Fatalf("expected detailCache cleared on version bump (%d -> %d), got len=%d", prevVer, client.SessionsVersion(), cachedLen)
	}

	// Config update round-trip
	if err := client.UpdateConfig(func(c *config.NodeConfig) {
		c.Theme = "dark"
		c.NodeName = "IPC-Node"
	}); err != nil {
		t.Fatalf("remote UpdateConfig failed: %v", err)
	}
	if app.Config().Theme != "dark" || app.Identity().NodeName != "IPC-Node" {
		t.Fatalf("daemon did not apply remote config: theme=%s name=%s", app.Config().Theme, app.Identity().NodeName)
	}

	// Pairing generate + local QR + revoke
	code, uri, err := client.GeneratePairingTicket()
	if err != nil || len(code) != 6 || uri == "" {
		t.Fatalf("remote GeneratePairingTicket failed: code=%q uri=%q err=%v", code, uri, err)
	}
	gotCode, _, rem, qr := client.PairingSnapshot()
	if gotCode != code || rem <= 0 || qr == nil {
		t.Fatalf("unexpected remote pairing snapshot: code=%q rem=%d qr=%v", gotCode, rem, qr != nil)
	}
	client.RevokePairingTicket()
	if c, _, _, _ := client.PairingSnapshot(); c != "" {
		t.Fatalf("expected revoked pairing code, got %q", c)
	}

	// SSE focus broadcast reaches client
	ipc.Broadcast("focus")
	select {
	case <-focusCh:
	case <-time.After(2 * time.Second):
		t.Fatalf("timed out waiting for SSE focus event")
	}

	// Verify SSE stream header/content directly as well
	req, _ := http.NewRequest(http.MethodGet, "http://"+ipc.Addr()+"/ui/events", nil)
	req.Header.Set(headerUIToken, ipc.Token())
	sseResp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	line, _ := bufio.NewReader(sseResp.Body).ReadString('\n')
	_ = sseResp.Body.Close()
	if !strings.Contains(line, "state") {
		t.Fatalf("expected initial SSE state line, got %q", line)
	}

	// Quit request invokes daemon callback
	client.RequestQuit()
	deadline = time.Now().Add(time.Second)
	for !quitCalled.Load() && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	if !quitCalled.Load() {
		t.Fatalf("expected daemon onQuit callback to run")
	}
}

func TestUIIPCNetworkInterfacesAndBinding(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()

	var ipc *uiIPCServer
	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
		OnChange: func() {
			if ipc != nil {
				ipc.Broadcast("state")
			}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	if err := app.UpdateConfig(func(c *config.NodeConfig) {
		c.Port = 39423
		c.AutoStartServer = true
	}); err != nil {
		t.Fatal(err)
	}
	if err := app.StartServer(); err != nil {
		t.Fatal(err)
	}
	defer app.StopServer()

	ipc, err = startUIIPCServer(app, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	// Unauthenticated /ui/interfaces must return 401
	unauth, err := http.Get("http://" + ipc.Addr() + "/ui/interfaces")
	if err != nil {
		t.Fatal(err)
	}
	_ = unauth.Body.Close()
	if unauth.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 without token on /ui/interfaces, got %d", unauth.StatusCode)
	}

	// Verify /ui/state exposes bound_ip and bind_interface inside status
	stateReq, _ := http.NewRequest(http.MethodGet, "http://"+ipc.Addr()+"/ui/state", nil)
	stateReq.Header.Set(headerUIToken, ipc.Token())
	stateResp, err := http.DefaultClient.Do(stateReq)
	if err != nil {
		t.Fatal(err)
	}
	var rawState struct {
		Status map[string]any `json:"status"`
	}
	if err := json.NewDecoder(stateResp.Body).Decode(&rawState); err != nil {
		_ = stateResp.Body.Close()
		t.Fatal(err)
	}
	_ = stateResp.Body.Close()
	if rawState.Status["bound_ip"] != "0.0.0.0" {
		t.Fatalf("expected status.bound_ip=0.0.0.0, got %#v", rawState.Status["bound_ip"])
	}
	if rawState.Status["bind_interface"] != "" {
		t.Fatalf("expected status.bind_interface='', got %#v", rawState.Status["bind_interface"])
	}

	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()

	boundIP, bindIface := client.BoundStatus()
	if boundIP != "0.0.0.0" || bindIface != "" {
		t.Fatalf("unexpected initial remote BoundStatus: (%q, %q)", boundIP, bindIface)
	}

	// GET /ui/interfaces & POST /ui/interfaces/refresh via RemoteNodeClient
	ifaces := client.NetworkInterfaces()
	refreshed := client.RefreshNetworkInterfaces()
	if ifaces == nil || refreshed == nil {
		t.Fatalf("expected non-nil slices from NetworkInterfaces/RefreshNetworkInterfaces")
	}

	// Binding to nonexistent interface must return error and NOT fall back to 0.0.0.0
	if err := client.UpdateConfig(func(c *config.NodeConfig) {
		c.BindInterface = "nonexistent-ipc-iface-xyz"
	}); err == nil {
		t.Fatalf("expected error when binding nonexistent interface over IPC")
	}
	running, _, errMsg, _, _, _ := client.StatusSnapshot()
	if running || errMsg == "" {
		t.Fatalf("expected stopped server with error message, got running=%v errMsg=%q", running, errMsg)
	}
	boundIP, bindIface = client.BoundStatus()
	if boundIP == "0.0.0.0" || bindIface != "nonexistent-ipc-iface-xyz" {
		t.Fatalf("expected boundIP empty and bindIface preserved on error, got (%q, %q)", boundIP, bindIface)
	}

	// Switching back to auto recovers live when AutoStartServer is true
	if err := client.UpdateConfig(func(c *config.NodeConfig) {
		c.BindInterface = ""
	}); err != nil {
		t.Fatalf("expected clean recovery to auto mode, got %v", err)
	}
	running, _, errMsg, _, _, _ = client.StatusSnapshot()
	if !running || errMsg != "" {
		t.Fatalf("expected server running with cleared errMsg after recovery, got running=%v errMsg=%q", running, errMsg)
	}
	boundIP, bindIface = client.BoundStatus()
	if boundIP != "0.0.0.0" || bindIface != "" {
		t.Fatalf("expected auto bound status after recovery, got (%q, %q)", boundIP, bindIface)
	}
}

func TestUIIPCMasterMultiMasterDiscoveryQueryAndControlCallbacks(t *testing.T) {
	ctx := context.Background()

	// Setup a live Worker node with one CJK session
	workerApp, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         t.TempDir(),
		HomeDir:         t.TempDir(),
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer workerApp.Close()

	seedCodexSession(t, workerApp.Hub().HomeDir(), "ipc-worker-1", "/repo/WorkerProj", "远端多机搜索测试", "来自远端节点响应", 1798446000000)
	if err := workerApp.UpdateConfig(func(c *config.NodeConfig) {
		c.NodeName = "IPC-Worker"
		c.Port = 39441
		c.HostOverride = "127.0.0.1"
		c.RoleMode = config.RoleNode
	}); err != nil {
		t.Fatal(err)
	}
	if err := workerApp.Start(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := workerApp.Hub().SyncLocal(ctx, true); err != nil {
		t.Fatal(err)
	}

	// Setup Master daemon + IPC server + control callbacks
	var ipc *uiIPCServer
	var openUICalled atomic.Bool
	var shutdownCalled atomic.Bool

	masterHome := t.TempDir()
	masterLocalApp := t.TempDir()
	seedCodexSession(t, masterHome, "ipc-master-1", "/repo/MasterProj", "本机主控工作台", "本机响应", 1798446100000)

	masterApp, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         t.TempDir(),
		HomeDir:         masterHome,
		LocalAppData:    masterLocalApp,
		DisableUDP:      true,
		DisableAutoSync: true,
		DiscoveryPort:   0,
		OnChange: func() {
			if ipc != nil {
				ipc.Broadcast("state")
			}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer masterApp.Close()

	masterApp.SetControlCallbacks(true, func() error {
		openUICalled.Store(true)
		return nil
	}, func() {
		shutdownCalled.Store(true)
	})

	if err := masterApp.UpdateConfig(func(c *config.NodeConfig) {
		c.NodeName = "IPC-Master"
		c.Port = 39442
		c.GatewayPort = 39443
		c.GatewayEnabled = true
		c.RoleMode = config.RoleNode
	}); err != nil {
		t.Fatal(err)
	}
	if err := masterApp.Start(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := masterApp.Hub().SyncLocal(ctx, true); err != nil {
		t.Fatal(err)
	}

	ipc, err = startUIIPCServer(masterApp, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()

	// 1. Role mode switching over IPC: node -> multi_master
	if err := client.SetRoleMode(config.RoleMultiMaster); err != nil {
		t.Fatalf("remote SetRoleMode(multi_master) failed: %v", err)
	}
	hs := client.HubStatus()
	if hs.RoleMode != config.RoleMultiMaster || !hs.WorkerRunning || !hs.GatewayRunning {
		t.Fatalf("expected multi_master running worker+gateway over IPC, got %+v", hs)
	}

	// Verify /v1/control/open-ui and /v1/control/shutdown callbacks on gateway
	gwBase := fmt.Sprintf("http://127.0.0.1:%d", hs.GatewayPort)
	respOpen, err := http.Post(gwBase+"/v1/control/open-ui", "application/json", nil)
	if err != nil {
		t.Fatalf("POST /v1/control/open-ui failed: %v", err)
	}
	_ = respOpen.Body.Close()
	if respOpen.StatusCode != http.StatusOK || !openUICalled.Load() {
		t.Fatalf("expected open-ui 200 and callback invoked, got status=%d called=%v", respOpen.StatusCode, openUICalled.Load())
	}
	respShut, err := http.Post(gwBase+"/v1/control/shutdown", "application/json", nil)
	if err != nil {
		t.Fatalf("POST /v1/control/shutdown failed: %v", err)
	}
	_ = respShut.Body.Close()
	deadline := time.Now().Add(time.Second)
	for !shutdownCalled.Load() && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	if respShut.StatusCode != http.StatusOK || !shutdownCalled.Load() {
		t.Fatalf("expected shutdown 200 and callback invoked, got status=%d called=%v", respShut.StatusCode, shutdownCalled.Load())
	}

	// 2. Sync mode switching over IPC
	if err := client.SetSyncMode(config.SyncLiveQueryOnly); err != nil {
		t.Fatalf("remote SetSyncMode failed: %v", err)
	}
	if client.Config().SyncMode != config.SyncLiveQueryOnly {
		t.Fatalf("expected sync_mode=live_query_only, got %q", client.Config().SyncMode)
	}
	if err := client.SetSyncMode(config.SyncIncrementalMirror); err != nil {
		t.Fatalf("remote SetSyncMode back to mirror failed: %v", err)
	}

	// 3. Opt-in discovery toggle over IPC (defaults OFF -> ON -> OFF)
	if client.IsDiscoveryScanning() {
		t.Fatalf("expected discovery OFF by default")
	}
	if err := client.SetDiscoveryScanning(true); err != nil {
		t.Fatalf("remote SetDiscoveryScanning(true) failed: %v", err)
	}
	if !client.IsDiscoveryScanning() {
		t.Fatalf("expected discovery ON after toggle")
	}
	client.TriggerDiscoveryRescan()
	if err := client.SetDiscoveryScanning(false); err != nil {
		t.Fatalf("remote SetDiscoveryScanning(false) failed: %v", err)
	}
	if client.IsDiscoveryScanning() {
		t.Fatalf("expected discovery OFF after disabling")
	}

	// 4. PairByURI + SyncNode + multi-node CountsByNode + DistinctProjects + QuerySessions over IPC
	code, uri, err := workerApp.GeneratePairingTicket()
	if err != nil {
		t.Fatal(err)
	}
	paired, err := client.PairByURI(uri, code)
	if err != nil || paired == nil {
		t.Fatalf("remote PairByURI failed: %v", err)
	}
	if len(client.PairedNodes()) != 1 {
		t.Fatalf("expected 1 paired node over IPC, got %d", len(client.PairedNodes()))
	}
	if _, err := client.SyncAllNodes(false, false); err != nil {
		t.Fatalf("remote SyncAllNodes failed: %v", err)
	}
	counts := client.CountsByNode()
	if counts[masterApp.Identity().NodeID] != 1 || counts[workerApp.Identity().NodeID] != 1 {
		t.Fatalf("unexpected remote CountsByNode: %+v", counts)
	}
	projs := client.DistinctProjects("")
	if len(projs) < 2 {
		t.Fatalf("expected >=2 DistinctProjects over IPC, got %+v", projs)
	}
	qRes, err := client.QuerySessions(store.QueryFilter{Query: "远端多机搜索", Limit: 20})
	if err != nil || len(qRes.Items) != 1 || qRes.Items[0].Session.NodeID != workerApp.Identity().NodeID {
		t.Fatalf("expected CJK QuerySessions hit over IPC, got res=%+v err=%v", qRes, err)
	}

	// ToggleNodeEnabled + UnpairNode over IPC
	if err := client.ToggleNodeEnabled(paired.NodeID, false); err != nil {
		t.Fatalf("remote ToggleNodeEnabled failed: %v", err)
	}
	if client.PairedNodes()[0].Enabled {
		t.Fatalf("expected paired node disabled over IPC")
	}
	if err := client.UnpairNode(paired.NodeID); err != nil {
		t.Fatalf("remote UnpairNode failed: %v", err)
	}
	if len(client.PairedNodes()) != 0 {
		t.Fatalf("expected 0 paired nodes after remote UnpairNode")
	}

	// 5. CLI & Skill status + InstallCLIAndSkill over IPC
	if client.IsCLIInstalled() || client.IsSkillInstalled() {
		t.Fatalf("expected CLI/Skill initially uninstalled in isolated temp dirs")
	}
	cliPaths, skillPaths, err := client.InstallCLIAndSkill()
	if err != nil || len(cliPaths) == 0 || len(skillPaths) == 0 {
		t.Fatalf("remote InstallCLIAndSkill failed: cli=%v skill=%v err=%v", cliPaths, skillPaths, err)
	}
	if !client.IsCLIInstalled() || !client.IsSkillInstalled() {
		t.Fatalf("expected CLI/Skill installed after remote InstallCLIAndSkill")
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func TestRemoteClientPostScanFilterCacheNoPoisoning(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()

	var ipc *uiIPCServer
	app, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
		OnChange: func() {
			if ipc != nil {
				ipc.Broadcast("state")
			}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()

	ipc, err = startUIIPCServer(app, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	var (
		blockSessions atomic.Bool
		inFlightCh    = make(chan struct{}, 1)
		releaseCh     = make(chan struct{})
		releaseOnce   sync.Once
		onChangeCount atomic.Int32
	)
	defer releaseOnce.Do(func() { close(releaseCh) })

	// Connect while hub.sqlite is completely empty (version=0, 0 sessions).
	client, err := NewRemoteNodeClient(ipc.Addr(), ipc.Token(), func() {
		onChangeCount.Add(1)
	}, nil, nil)
	if err != nil {
		t.Fatalf("NewRemoteNodeClient failed: %v", err)
	}
	defer client.Close()

	baseRT := http.DefaultTransport
	client.client.Transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/ui/sessions" && blockSessions.Load() {
			select {
			case inFlightCh <- struct{}{}:
			default:
			}
			select {
			case <-releaseCh:
			case <-r.Context().Done():
				return nil, r.Context().Err()
			}
		}
		return baseRT.RoundTrip(r)
	})

	now := time.Now()
	selfID := client.Identity().NodeID
	var fc SessionFilterCache

	// Initial empty render.
	sumVer, sumList := client.SessionSummariesWithVersion()
	if got := fc.FilterWithNode(sumVer, func() []protocol.CanonicalSession { return sumList }, "all", selfID, "", "all", 0, now); len(got) != 0 {
		t.Fatalf("expected 0 initial sessions, got %d", len(got))
	}

	// Block /ui/sessions so we deterministically render mid-transition (Bug #1 window).
	blockSessions.Store(true)
	seedCodexSession(t, homeDir, "race-sess-1", "/repo/Race", "验证 post-scan SSE 刷新", "不应被缓存毒化", now.UnixMilli())
	app.ScanAsync(true)

	// Wait until /ui/state has updated server SessionsVersion to >=1 while /ui/sessions is still blocked.
	deadline := time.Now().Add(4 * time.Second)
	for (client.SessionsVersion() == 0 || client.SessionCount() == 0) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if client.SessionsVersion() == 0 || client.SessionCount() != 1 {
		t.Fatalf("expected client server state bumped (ver>=1, count=1), got ver=%d count=%d", client.SessionsVersion(), client.SessionCount())
	}
	select {
	case <-inFlightCh:
	case <-time.After(2 * time.Second):
		t.Fatalf("expected /ui/sessions fetch to be in flight")
	}

	// Simulate Gio rendering frames DURING the race window using SessionSummariesWithVersion.
	midVer, midList := client.SessionSummariesWithVersion()
	if got := fc.FilterWithNode(midVer, func() []protocol.CanonicalSession { return midList }, "all", selfID, "", "all", 0, now); len(got) != 0 {
		t.Fatalf("expected 0 mid-flight summaries, got %d", len(got))
	}

	// Release /ui/sessions and wait for it to finish.
	prevChanges := onChangeCount.Load()
	releaseOnce.Do(func() { close(releaseCh) })
	deadline = time.Now().Add(3 * time.Second)
	for len(client.SessionSummaries()) == 0 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if len(client.SessionSummaries()) != 1 {
		t.Fatalf("expected 1 session after /ui/sessions completed, got %d", len(client.SessionSummaries()))
	}
	deadline = time.Now().Add(1 * time.Second)
	for onChangeCount.Load() == prevChanges && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}

	// FilterCache MUST immediately return the real session (never permanently stuck at []).
	postVer, postList := client.SessionSummariesWithVersion()
	if postVer == midVer {
		t.Fatalf("expected summaries version to advance after refreshSessions (%d -> %d)", midVer, postVer)
	}
	got := fc.FilterWithNode(postVer, func() []protocol.CanonicalSession { return postList }, "all", selfID, "", "all", 0, now)
	if len(got) != 1 || got[0].Title == "" {
		t.Fatalf("expected FilterCache to return 1 session after SSE refresh, got %d (%+v)", len(got), got)
	}
}

func TestRemoteClientSessionsLoadedRecoveryAndOutOfOrderGuard(t *testing.T) {
	dataDir := t.TempDir()
	homeDir := t.TempDir()
	seedCodexSession(t, homeDir, "recover-sess-1", "/repo/Recover", "版本零失败恢复测试", "重试后应加载成功", time.Now().UnixMilli())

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

	// Seed SQLite first, then open a fresh NodeApp so hub.sessionsVersion starts at 0 while DB already has 1 row.
	if _, err := app.Hub().SyncLocal(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	_ = app.Close()

	app2, err := NewNodeAppWithOptions(hub.Options{
		DataDir:         dataDir,
		HomeDir:         homeDir,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app2.Close()
	if app2.SessionsVersion() != 0 || app2.SessionCount() != 1 {
		t.Fatalf("expected restarted daemon at version=0 with 1 stored session, got ver=%d count=%d", app2.SessionsVersion(), app2.SessionCount())
	}

	ipc, err := startUIIPCServer(app2, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	// Proxy that fails the first /ui/sessions request with 500 to simulate transient startup failure.
	var sessCalls atomic.Int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/ui/sessions" && sessCalls.Add(1) == 1 {
			http.Error(w, `{"error":"transient"}`, http.StatusInternalServerError)
			return
		}
		target := "http://" + ipc.Addr() + r.URL.RequestURI()
		req, _ := http.NewRequestWithContext(r.Context(), r.Method, target, r.Body)
		req.Header = r.Header.Clone()
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		for k, vs := range resp.Header {
			for _, v := range vs {
				w.Header().Add(k, v)
			}
		}
		w.WriteHeader(resp.StatusCode)
		if fl, ok := w.(http.Flusher); ok && strings.HasPrefix(r.URL.Path, "/ui/events") {
			buf := make([]byte, 256)
			for {
				n, rerr := resp.Body.Read(buf)
				if n > 0 {
					_, _ = w.Write(buf[:n])
					fl.Flush()
				}
				if rerr != nil {
					return
				}
			}
		}
		_, _ = io.Copy(w, resp.Body)
	}))
	defer proxy.Close()

	proxyAddr := strings.TrimPrefix(proxy.URL, "http://")
	client, err := NewRemoteNodeClient(proxyAddr, ipc.Token(), nil, nil, nil)
	if err != nil {
		t.Fatalf("NewRemoteNodeClient failed: %v", err)
	}
	defer client.Close()

	// Even with server SessionsVersion fixed at 0, automatic retry must recover and populate summaries.
	deadline := time.Now().Add(3 * time.Second)
	for len(client.SessionSummaries()) == 0 && time.Now().Before(deadline) {
		time.Sleep(15 * time.Millisecond)
	}
	if len(client.SessionSummaries()) != 1 {
		t.Fatalf("expected recovery fetch to populate 1 session at version=0, got %d (calls=%d)", len(client.SessionSummaries()), sessCalls.Load())
	}

	// Verify out-of-order response guard: older version must NOT overwrite newer summaries.
	newer := []protocol.CanonicalSession{{GlobalID: "new-1", Title: "Newer"}}
	if !client.applySessionsDTO(ipcSessionsDTO{Version: 5, Sessions: newer}) {
		t.Fatalf("expected version 5 DTO to be accepted")
	}
	verAfterNew, _ := client.SessionSummariesWithVersion()
	if client.applySessionsDTO(ipcSessionsDTO{Version: 3, Sessions: nil}) {
		t.Fatalf("expected stale version 3 DTO to be rejected")
	}
	verAfterStale, listAfterStale := client.SessionSummariesWithVersion()
	if verAfterStale != verAfterNew || len(listAfterStale) != 1 || listAfterStale[0].GlobalID != "new-1" {
		t.Fatalf("stale DTO corrupted client cache: ver=%d->%d list=%+v", verAfterNew, verAfterStale, listAfterStale)
	}
}

func TestUIIPCLosslessCoalescedStateBroadcast(t *testing.T) {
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

	ipc, err := startUIIPCServer(app, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ipc.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+ipc.Addr()+"/ui/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set(headerUIToken, ipc.Token())
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()

	scanner := bufio.NewScanner(resp.Body)
	if !scanner.Scan() || strings.TrimSpace(scanner.Text()) != "data: state" {
		t.Fatalf("expected initial data: state, got %q (err=%v)", scanner.Text(), scanner.Err())
	}

	// Burst far more than the old 16-slot buffer without reading from the subscriber.
	for i := 0; i < 200; i++ {
		ipc.Broadcast("state")
	}
	ipc.Broadcast("quit")

	var sawState, sawQuit bool
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "data: state" {
			sawState = true
		} else if line == "data: quit" {
			sawQuit = true
			break
		}
	}
	if !sawState || !sawQuit {
		t.Fatalf("expected coalesced state and quit after burst, got sawState=%v sawQuit=%v err=%v", sawState, sawQuit, scanner.Err())
	}
}

func TestSessionFilterCacheEmptyAtZeroAndLocalUnknownNode(t *testing.T) {
	now := time.Now()
	var fc SessionFilterCache

	var items []protocol.CanonicalSession
	get := func() []protocol.CanonicalSession { return items }

	if got := fc.FilterWithNode(0, get, "all", "node-a", "", "all", 0, now); len(got) != 0 {
		t.Fatalf("expected 0 initially, got %d", len(got))
	}
	// Populate at version=0: cache must NOT stay poisoned with empty slice.
	items = []protocol.CanonicalSession{{GlobalID: "g0", NodeID: "node-a", Title: "At Zero", UpdatedAtMs: now.UnixMilli()}}
	if got := fc.FilterWithNode(0, get, "all", "node-a", "", "all", 0, now); len(got) != 1 {
		t.Fatalf("expected empty-at-zero to recover when items arrive, got %d", len(got))
	}

	// Filter "local" with empty selfNodeID must fail closed (0 results), not return all nodes.
	items = append(items, protocol.CanonicalSession{GlobalID: "g1", NodeID: "node-b", Title: "Remote", UpdatedAtMs: now.UnixMilli()})
	if got := fc.FilterWithNode(1, get, "local", "", "", "all", 0, now); len(got) != 0 {
		t.Fatalf("expected local filter with empty selfNodeID to return 0, got %d", len(got))
	}
	if got := fc.FilterWithNode(1, get, "local", "node-a", "", "all", 0, now); len(got) != 1 || got[0].GlobalID != "g0" {
		t.Fatalf("expected local filter with selfNodeID=node-a to return g0, got %+v", got)
	}
}
