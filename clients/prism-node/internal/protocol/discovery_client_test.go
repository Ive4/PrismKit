// SPDX-License-Identifier: MIT
package protocol

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestParseAndMergeDiscoveryNodes(t *testing.T) {
	pkt, _ := json.Marshal(DiscoveryBeaconPacket{
		Proto:        ProtocolVersion,
		Type:         BeaconType,
		NodeID:       "remote-1",
		NodeName:     "Linux Box",
		Platform:     "linux",
		Port:         37225,
		Fingerprint:  "ABCDEF01",
		TailscaleIP:  "100.64.2.8",
		AllowLAN:     false,
		PairingOpen:  true,
		RoleMode:     "multi_master",
		RelayEnabled: true,
	})

	// Self excluded
	if _, ok := ParseDiscoveryBeacon(pkt, "192.168.1.5", "remote-1", 1000); ok {
		t.Fatalf("expected self beacon to be ignored")
	}

	// AllowLAN=false prefers TailscaleIP
	node, ok := ParseDiscoveryBeacon(pkt, "192.168.1.5", "my-local", 1000)
	if !ok {
		t.Fatalf("expected beacon to parse")
	}
	if node.HostPort != "100.64.2.8:37225" || node.Source != DiscoverySourceTailscale || node.Fingerprint != "abcdef01" || node.RoleMode != "multi_master" || !node.RelayEnabled {
		t.Fatalf("unexpected parsed beacon: %+v", node)
	}

	// Merge upgrades hostPort-only fallback entry into nodeID-keyed entry
	peers := map[string]DiscoveredNode{}
	MergeDiscoveredNode(DiscoveredNode{
		ID:         "100.64.2.8:37225",
		NodeName:   "linux-ts",
		Platform:   "linux",
		HostPort:   "100.64.2.8:37225",
		Source:     DiscoverySourceTailscale,
		Online:     true,
		LastSeenMs: 900,
	}, peers)
	MergeDiscoveredNode(*node, peers)
	if len(peers) != 1 {
		t.Fatalf("expected 1 deduplicated peer, got %d: %+v", len(peers), peers)
	}
	if peers["remote-1"].NodeName != "Linux Box" || !peers["remote-1"].PairingOpen {
		t.Fatalf("unexpected merged peer: %+v", peers["remote-1"])
	}
}

func TestParseTailscaleStatusJSON(t *testing.T) {
	raw := []byte(`{
		"Peer": {
			"p1": {"HostName": "zeta", "DNSName": "zeta.ts.net.", "TailscaleIPs": ["100.64.1.2"], "OS": "Linux", "Online": false},
			"p2": {"HostName": "alpha", "DNSName": "alpha.ts.net.", "TailscaleIPs": ["fd7a::1", "100.64.1.1"], "OS": "macOS", "Online": true}
		}
	}`)
	peers := parseTailscaleStatusJSON(raw, 37225)
	if len(peers) != 2 {
		t.Fatalf("expected 2 peers, got %d", len(peers))
	}
	if !peers[0].Online || peers[0].HostName != "alpha" || peers[0].IPv4 != "100.64.1.1" || peers[0].SuggestedHostPort != "100.64.1.1:37225" || peers[0].OS != "macos" {
		t.Fatalf("unexpected first peer: %+v", peers[0])
	}
}

func TestDiscoveryClientOptInLifecycleUDPAndTailscale(t *testing.T) {
	// 1. Start a UDP DiscoveryResponder on an ephemeral port
	responder := NewDiscoveryResponder()
	err := responder.Start(0, func() DiscoveryBeaconPacket {
		return DiscoveryBeaconPacket{
			NodeID:       "udp-peer-1",
			NodeName:     "LAN-Worker",
			Platform:     "windows",
			Port:         37225,
			Fingerprint:  "11223344",
			AllowLAN:     true,
			PairingOpen:  true,
			RoleMode:     "node",
			RelayEnabled: false,
		}
	})
	if err != nil {
		t.Fatalf("responder Start failed: %v", err)
	}
	defer responder.Stop()
	responderPort := responder.LocalAddr().(*net.UDPAddr).Port

	// 2. Start a fake Tailscale health HTTP server for a second peer + one for self (must be excluded)
	peerDir := t.TempDir()
	peerID, _ := LoadOrCreateIdentity(peerDir)
	peerID.NodeName = "TS-Master"
	peerSrv := NewServer(ServerConfig{
		DataDir:      peerDir,
		Identity:     peerID,
		AllowLAN:     true,
		RoleMode:     "multi_master",
		RelayEnabled: true,
	})
	peerHTTP := httptest.NewServer(peerSrv)
	defer peerHTTP.Close()
	peerHP := strings.TrimPrefix(peerHTTP.URL, "http://")

	selfDir := t.TempDir()
	selfID, _ := LoadOrCreateIdentity(selfDir)
	selfSrv := NewServer(ServerConfig{DataDir: selfDir, Identity: selfID, AllowLAN: true})
	selfHTTP := httptest.NewServer(selfSrv)
	defer selfHTTP.Close()
	selfHP := strings.TrimPrefix(selfHTTP.URL, "http://")

	var mu sync.Mutex
	var latest []DiscoveredNode
	updateCh := make(chan struct{}, 16)

	client := NewDiscoveryClient(responderPort, func(nodes []DiscoveredNode) {
		mu.Lock()
		latest = append([]DiscoveredNode(nil), nodes...)
		mu.Unlock()
		select {
		case updateCh <- struct{}{}:
		default:
		}
	})
	// Route UDP probe directly to responder on loopback & inject mock Tailscale peers.
	client.probeTargetsOverride = []*net.UDPAddr{{IP: net.IPv4(127, 0, 0, 1), Port: responderPort}}
	client.tailscaleDiscoverFn = func(_ context.Context, _ int) (bool, []TailscalePeer) {
		return true, []TailscalePeer{
			{ID: "ts-peer", HostName: "ts-master", OS: "macos", Online: true, SuggestedHostPort: peerHP},
			{ID: "ts-self", HostName: "self-box", OS: "windows", Online: true, SuggestedHostPort: selfHP},
		}
	}

	// Stopped by default -> zero network activity
	if client.IsRunning() || len(client.Peers()) != 0 {
		t.Fatalf("expected stopped client with 0 peers")
	}

	if err := client.Start(DefaultPort, selfID.NodeID); err != nil {
		t.Fatalf("DiscoveryClient.Start failed: %v", err)
	}
	if !client.IsRunning() {
		t.Fatalf("expected IsRunning=true")
	}

	deadline := time.After(4 * time.Second)
	for {
		mu.Lock()
		got := append([]DiscoveredNode(nil), latest...)
		mu.Unlock()
		foundUDP := false
		foundTS := false
		foundSelf := false
		for _, n := range got {
			if n.NodeID == "udp-peer-1" {
				foundUDP = true
			}
			if n.NodeID == peerID.NodeID && n.RoleMode == "multi_master" && n.RelayEnabled {
				foundTS = true
			}
			if n.NodeID == selfID.NodeID {
				foundSelf = true
			}
		}
		if foundSelf {
			t.Fatalf("self node %s must be excluded from discovered peers", selfID.NodeID)
		}
		if foundUDP && foundTS {
			break
		}
		select {
		case <-updateCh:
		case <-deadline:
			t.Fatalf("timed out waiting for UDP + Tailscale discovery; got=%+v", got)
		}
	}

	// Stop releases socket & clears peers immediately; double-stop is safe.
	client.Stop()
	client.Stop()
	if client.IsRunning() || len(client.Peers()) != 0 {
		t.Fatalf("expected stopped client with 0 peers after Stop()")
	}
}

func TestDiscoveryClientTriggerRescanWakesBothUDPAndTailscale(t *testing.T) {
	var udpProbes atomic.Int32
	var tsProbes atomic.Int32

	responder := NewDiscoveryResponder()
	if err := responder.Start(0, func() DiscoveryBeaconPacket {
		udpProbes.Add(1)
		return DiscoveryBeaconPacket{
			NodeID:   "udp-rescan-peer",
			NodeName: "LAN-Peer",
			Platform: "linux",
			Port:     37225,
			AllowLAN: true,
		}
	}); err != nil {
		t.Fatalf("responder Start failed: %v", err)
	}
	defer responder.Stop()
	responderPort := responder.LocalAddr().(*net.UDPAddr).Port

	client := NewDiscoveryClient(responderPort, nil)
	client.probeTargetsOverride = []*net.UDPAddr{{IP: net.IPv4(127, 0, 0, 1), Port: responderPort}}
	client.tailscaleDiscoverFn = func(_ context.Context, _ int) (bool, []TailscalePeer) {
		tsProbes.Add(1)
		return true, nil
	}

	if err := client.Start(DefaultPort, "local-id"); err != nil {
		t.Fatalf("Start failed: %v", err)
	}
	defer client.Stop()

	waitFor := func(want int32) {
		t.Helper()
		deadline := time.Now().Add(2 * time.Second)
		for time.Now().Before(deadline) {
			if udpProbes.Load() >= want && tsProbes.Load() >= want {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatalf("expected both udpProbes and tsProbes >= %d, got udp=%d ts=%d", want, udpProbes.Load(), tsProbes.Load())
	}

	// Wait for initial probes (1 each), then TriggerRescan must wake BOTH (2 each).
	waitFor(1)
	client.TriggerRescan()
	waitFor(2)
}

func TestDiscoveryClientTailscaleSkipsUnresponsiveOrInvalidPeers(t *testing.T) {
	// 1. Active valid peer
	activeDir := t.TempDir()
	activeID, _ := LoadOrCreateIdentity(activeDir)
	activeID.NodeName = "Active-TS-Node"
	activeSrv := NewServer(ServerConfig{DataDir: activeDir, Identity: activeID, AllowLAN: true})
	activeHTTP := httptest.NewServer(activeSrv)
	defer activeHTTP.Close()
	activeHP := strings.TrimPrefix(activeHTTP.URL, "http://")

	// 2. Unresponsive peer (bound then immediately closed ephemeral port)
	closedLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("failed to allocate closed port: %v", err)
	}
	deadHP := closedLn.Addr().String()
	_ = closedLn.Close()

	// 3. Non-PrismKit HTTP server returning 200 with ok=false / non-health JSON
	invalidHTTP := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":false,"node_id":"fake-node"}`))
	}))
	defer invalidHTTP.Close()
	invalidHP := strings.TrimPrefix(invalidHTTP.URL, "http://")

	// 4. HTTP 404 server
	notFoundHTTP := httptest.NewServer(http.NotFoundHandler())
	defer notFoundHTTP.Close()
	notFoundHP := strings.TrimPrefix(notFoundHTTP.URL, "http://")

	client := NewDiscoveryClient(0, nil)
	client.probeTargetsOverride = []*net.UDPAddr{}
	client.tailscaleDiscoverFn = func(_ context.Context, _ int) (bool, []TailscalePeer) {
		return true, []TailscalePeer{
			{ID: "ts-dead", HostName: "dead-box", OS: "linux", Online: true, SuggestedHostPort: deadHP},
			{ID: "ts-invalid", HostName: "invalid-box", OS: "linux", Online: true, SuggestedHostPort: invalidHP},
			{ID: "ts-404", HostName: "web-box", OS: "macos", Online: true, SuggestedHostPort: notFoundHP},
			{ID: "ts-active", HostName: "active-box", OS: "macos", Online: true, SuggestedHostPort: activeHP},
		}
	}

	client.mu.Lock()
	client.running = true
	client.localNodeID = "local-node-id"
	client.mu.Unlock()

	client.probeTailscaleOnce(context.Background())

	peers := client.Peers()
	if len(peers) != 1 {
		t.Fatalf("expected exactly 1 active Tailscale peer, got %d: %+v", len(peers), peers)
	}
	if peers[0].NodeID != activeID.NodeID || peers[0].NodeName != "Active-TS-Node" {
		t.Fatalf("unexpected discovered peer: %+v", peers[0])
	}
}

func TestDiscoverTailscalePeersTriesAllCandidates(t *testing.T) {
	origCandidates := tailscaleCLICandidatesFn
	origRun := runTailscaleStatusFn
	defer func() {
		tailscaleCLICandidatesFn = origCandidates
		runTailscaleStatusFn = origRun
	}()

	tailscaleCLICandidatesFn = func() []string {
		return []string{"broken-ts", "stopped-ts", "running-ts"}
	}
	var calls []string
	runTailscaleStatusFn = func(_ context.Context, binPath string, _ time.Duration) ([]byte, error) {
		calls = append(calls, binPath)
		switch binPath {
		case "broken-ts":
			return nil, errors.New("exit status 1")
		case "stopped-ts":
			return []byte(`{"BackendState":"Stopped","Peer":{}}`), nil
		case "running-ts":
			return []byte(`{"BackendState":"Running","Peer":{"p1":{"HostName":"mac-mini","DNSName":"mac-mini.ts.net.","TailscaleIPs":["100.64.7.8"],"OS":"macOS","Online":true}}}`), nil
		default:
			return nil, errors.New("unexpected bin")
		}
	}

	avail, peers := DiscoverTailscalePeers(context.Background(), 37225)
	if !avail {
		t.Fatalf("expected avail=true")
	}
	if len(calls) != 3 {
		t.Fatalf("expected all 3 candidates to be tried, got %v", calls)
	}
	if len(peers) != 1 || peers[0].HostName != "mac-mini" || peers[0].IPv4 != "100.64.7.8" {
		t.Fatalf("unexpected peers: %+v", peers)
	}
}

func TestDiscoveryClientPrunesStalePeersWithoutNewUpserts(t *testing.T) {
	var mu sync.Mutex
	now := time.UnixMilli(1_766_900_000_000)
	var updates [][]DiscoveredNode

	client := NewDiscoveryClient(0, func(nodes []DiscoveredNode) {
		mu.Lock()
		cp := append([]DiscoveredNode(nil), nodes...)
		updates = append(updates, cp)
		mu.Unlock()
	})
	client.nowFunc = func() time.Time {
		mu.Lock()
		defer mu.Unlock()
		return now
	}
	client.tailscaleDiscoverFn = func(_ context.Context, _ int) (bool, []TailscalePeer) {
		return true, nil
	}

	client.mu.Lock()
	client.running = true
	client.mu.Unlock()

	client.upsertAndEmit(DiscoveredNode{
		ID:         "ts-old",
		NodeID:     "ts-old",
		NodeName:   "Old Peer",
		Platform:   "macos",
		HostPort:   "100.64.9.9:37225",
		Source:     DiscoverySourceTailscale,
		Online:     true,
		LastSeenMs: now.UnixMilli(),
	})
	if got := client.Peers(); len(got) != 1 {
		t.Fatalf("expected 1 peer after upsert, got %d", len(got))
	}

	// Advance clock past 35s TTL and run probeTailscaleOnce with no active peers.
	mu.Lock()
	now = now.Add(36 * time.Second)
	mu.Unlock()

	client.probeTailscaleOnce(context.Background())

	if got := client.Peers(); len(got) != 0 {
		t.Fatalf("expected stale peer to be pruned, got %+v", got)
	}
	mu.Lock()
	lastCount := len(updates)
	var lastLen int
	if lastCount > 0 {
		lastLen = len(updates[lastCount-1])
	}
	mu.Unlock()
	if lastCount < 2 || lastLen != 0 {
		t.Fatalf("expected onUpdate with empty slice after pruning; updates=%d lastLen=%d", lastCount, lastLen)
	}
}
