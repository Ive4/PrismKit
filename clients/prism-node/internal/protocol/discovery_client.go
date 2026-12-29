// SPDX-License-Identifier: MIT
package protocol

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	DiscoverySourceLAN       = "lan"
	DiscoverySourceTailscale = "tailscale"
)

// DiscoveredNode represents a PrismNode discovered on LAN or Tailscale.
type DiscoveredNode struct {
	ID           string `json:"id"`
	NodeID       string `json:"node_id,omitempty"`
	NodeName     string `json:"node_name"`
	Platform     string `json:"platform"`
	HostPort     string `json:"host_port"`
	Fingerprint  string `json:"fingerprint,omitempty"`
	Source       string `json:"source"` // "lan" | "tailscale"
	RoleMode     string `json:"role_mode,omitempty"`
	RelayEnabled bool   `json:"relay_enabled,omitempty"`
	PairingOpen  bool   `json:"pairing_open"`
	AllowLAN     bool   `json:"allow_lan"`
	Online       bool   `json:"online"`
	LastSeenMs   int64  `json:"last_seen_ms"`
}

// TailscalePeer describes a peer node parsed from `tailscale status --json`.
type TailscalePeer struct {
	ID                string `json:"id"`
	HostName          string `json:"host_name"`
	DNSName           string `json:"dns_name"`
	IPv4              string `json:"ipv4"`
	OS                string `json:"os"`
	Online            bool   `json:"online"`
	SuggestedHostPort string `json:"suggested_host_port"`
}

type tailscaleStatusJSON struct {
	BackendState string `json:"BackendState"`
	Peer         map[string]struct {
		HostName     string   `json:"HostName"`
		DNSName      string   `json:"DNSName"`
		TailscaleIPs []string `json:"TailscaleIPs"`
		OS           string   `json:"OS"`
		Online       bool     `json:"Online"`
	} `json:"Peer"`
}

// DiscoverTailscalePeers runs `tailscale status --json` across all discovered CLI
// candidates (preferring one reporting BackendState=="Running" or non-empty peers)
// and returns peers sorted online-first.
func DiscoverTailscalePeers(ctx context.Context, workerPort int) (bool, []TailscalePeer) {
	if workerPort <= 0 {
		workerPort = DefaultPort
	}
	candidates := tailscaleCLICandidates()
	if len(candidates) == 0 {
		return false, []TailscalePeer{}
	}

	var chosenRaw []byte
	for _, binPath := range candidates {
		out, err := runTailscaleStatusJSON(ctx, binPath, 2500*time.Millisecond)
		if err != nil || len(out) == 0 {
			continue
		}
		var st tailscaleStatusJSON
		if json.Unmarshal(out, &st) != nil {
			continue
		}
		if chosenRaw == nil {
			chosenRaw = out
		}
		if strings.EqualFold(strings.TrimSpace(st.BackendState), "running") || len(st.Peer) > 0 {
			chosenRaw = out
			break
		}
	}
	if chosenRaw == nil {
		return true, []TailscalePeer{}
	}
	peers := parseTailscaleStatusJSON(chosenRaw, workerPort)
	return true, peers
}

func parseTailscaleStatusJSON(data []byte, workerPort int) []TailscalePeer {
	if workerPort <= 0 {
		workerPort = DefaultPort
	}
	var status tailscaleStatusJSON
	if err := json.Unmarshal(data, &status); err != nil || len(status.Peer) == 0 {
		return []TailscalePeer{}
	}
	peers := make([]TailscalePeer, 0, len(status.Peer))
	for key, p := range status.Peer {
		hostName := strings.TrimSpace(p.HostName)
		if hostName == "" {
			hostName = key
		}
		dnsName := strings.Trim(strings.TrimSpace(p.DNSName), ".")
		var ipv4 string
		for _, ip := range p.TailscaleIPs {
			if !strings.Contains(ip, ":") {
				ipv4 = strings.TrimSpace(ip)
				break
			}
		}
		if ipv4 == "" && len(p.TailscaleIPs) > 0 {
			ipv4 = strings.TrimSpace(p.TailscaleIPs[0])
		}
		host := ipv4
		if host == "" {
			host = dnsName
		}
		if host == "" {
			continue
		}
		osName := strings.ToLower(strings.TrimSpace(p.OS))
		if osName == "" {
			osName = "unknown"
		}
		peers = append(peers, TailscalePeer{
			ID:                key,
			HostName:          hostName,
			DNSName:           dnsName,
			IPv4:              ipv4,
			OS:                osName,
			Online:            p.Online,
			SuggestedHostPort: net.JoinHostPort(host, strconv.Itoa(workerPort)),
		})
	}
	sort.Slice(peers, func(i, j int) bool {
		if peers[i].Online != peers[j].Online {
			return peers[i].Online && !peers[j].Online
		}
		li, lj := strings.ToLower(peers[i].HostName), strings.ToLower(peers[j].HostName)
		if li != lj {
			return li < lj
		}
		return peers[i].ID < peers[j].ID
	})
	return peers
}

// ParseDiscoveryBeacon decodes a UDP beacon packet, filters self by localNodeID,
// and resolves the preferred host:port and discovery source.
func ParseDiscoveryBeacon(data []byte, senderIP, localNodeID string, nowMs int64) (*DiscoveredNode, bool) {
	var pkt DiscoveryBeaconPacket
	if err := json.Unmarshal(data, &pkt); err != nil {
		return nil, false
	}
	if pkt.Type != BeaconType || pkt.NodeID == "" || pkt.Port <= 0 || pkt.Port > 65535 {
		return nil, false
	}
	if localNodeID != "" && pkt.NodeID == localNodeID {
		return nil, false
	}

	senderIP = strings.TrimSpace(senderIP)
	tsIP := strings.TrimSpace(pkt.TailscaleIP)
	var host, source string
	switch {
	case !pkt.AllowLAN && tsIP != "":
		host = tsIP
		source = DiscoverySourceTailscale
	case senderIP != "":
		host = senderIP
		if IsTailscaleIPv4(senderIP) {
			source = DiscoverySourceTailscale
		} else {
			source = DiscoverySourceLAN
		}
	case tsIP != "":
		host = tsIP
		source = DiscoverySourceTailscale
	default:
		return nil, false
	}

	nodeName := strings.TrimSpace(pkt.NodeName)
	if nodeName == "" {
		nodeName = pkt.NodeID
	}
	platform := strings.ToLower(strings.TrimSpace(pkt.Platform))
	if platform == "" {
		platform = "unknown"
	}
	return &DiscoveredNode{
		ID:           pkt.NodeID,
		NodeID:       pkt.NodeID,
		NodeName:     nodeName,
		Platform:     platform,
		HostPort:     net.JoinHostPort(host, strconv.Itoa(pkt.Port)),
		Fingerprint:  strings.ToLower(strings.TrimSpace(pkt.Fingerprint)),
		Source:       source,
		RoleMode:     strings.TrimSpace(pkt.RoleMode),
		RelayEnabled: pkt.RelayEnabled,
		PairingOpen:  pkt.PairingOpen,
		AllowLAN:     pkt.AllowLAN,
		Online:       true,
		LastSeenMs:   nowMs,
	}, true
}

// MergeDiscoveredNode deduplicates incoming into existing by NodeID (preferred) or HostPort.
func MergeDiscoveredNode(incoming DiscoveredNode, existing map[string]DiscoveredNode) {
	var key string
	if incoming.NodeID != "" {
		key = incoming.NodeID
		// Remove any earlier hostPort-only fallback entry for the same endpoint.
		if old, ok := existing[incoming.HostPort]; ok && old.NodeID == "" {
			delete(existing, incoming.HostPort)
		}
	} else {
		for k, v := range existing {
			if v.HostPort == incoming.HostPort {
				key = k
				break
			}
		}
		if key == "" {
			key = incoming.HostPort
		}
	}

	if prev, ok := existing[key]; ok {
		merged := incoming
		if merged.ID == "" {
			merged.ID = prev.ID
		}
		if merged.NodeID == "" {
			merged.NodeID = prev.NodeID
		}
		if merged.Fingerprint == "" {
			merged.Fingerprint = prev.Fingerprint
		}
		if merged.RoleMode == "" {
			merged.RoleMode = prev.RoleMode
		}
		if !merged.RelayEnabled && prev.RelayEnabled && incoming.NodeID == "" {
			merged.RelayEnabled = true
		}
		merged.PairingOpen = incoming.PairingOpen || (prev.PairingOpen && incoming.Source == DiscoverySourceTailscale && !incoming.Online)
		if prev.Source == DiscoverySourceLAN && incoming.Source == DiscoverySourceTailscale && prev.AllowLAN {
			merged.AllowLAN = true
		}
		existing[key] = merged
	} else {
		if incoming.ID == "" {
			incoming.ID = key
		}
		existing[key] = incoming
	}
}

// DiscoveryClient implements Bluetooth-style opt-in peer discovery over LAN UDP
// and Tailscale status probing. Performs ZERO network activity when stopped and
// immediately releases sockets and goroutines on Stop().
type DiscoveryClient struct {
	mu          sync.Mutex
	udpPort     int
	onUpdate    func([]DiscoveredNode)
	running     bool
	workerPort  int
	localNodeID string
	conn        net.PacketConn
	cancel      context.CancelFunc
	udpRescanCh chan struct{}
	tsRescanCh  chan struct{}
	peers       map[string]DiscoveredNode
	wg          sync.WaitGroup

	// Internal hooks for deterministic tests.
	probeTargetsOverride []*net.UDPAddr
	tailscaleDiscoverFn  func(ctx context.Context, workerPort int) (bool, []TailscalePeer)
	httpClient           *http.Client
	nowFunc              func() time.Time
}

// NewDiscoveryClient constructs a stopped DiscoveryClient.
// Passing udpPort <= 0 uses DiscoveryUDPPort (37226).
func NewDiscoveryClient(udpPort int, onUpdate func([]DiscoveredNode)) *DiscoveryClient {
	if udpPort <= 0 {
		udpPort = DiscoveryUDPPort
	}
	transport := &http.Transport{
		Proxy:               nil,
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 2,
		IdleConnTimeout:     15 * time.Second,
	}
	return &DiscoveryClient{
		udpPort:             udpPort,
		onUpdate:            onUpdate,
		peers:               make(map[string]DiscoveredNode),
		tailscaleDiscoverFn: DiscoverTailscalePeers,
		httpClient: &http.Client{
			Transport: transport,
			Timeout:   1500 * time.Millisecond,
		},
		nowFunc: time.Now,
	}
}

// IsRunning reports whether discovery is currently active.
func (c *DiscoveryClient) IsRunning() bool {
	c.mu.Lock()
	r := c.running
	c.mu.Unlock()
	return r
}

// Start opens the UDP socket and begins probing LAN and Tailscale peers.
// Calling Start while already running updates workerPort/localNodeID and triggers a rescan.
func (c *DiscoveryClient) Start(workerPort int, localNodeID string) error {
	if workerPort <= 0 {
		workerPort = DefaultPort
	}
	c.mu.Lock()
	c.workerPort = workerPort
	c.localNodeID = strings.TrimSpace(localNodeID)
	if c.running {
		udpCh := c.udpRescanCh
		tsCh := c.tsRescanCh
		c.mu.Unlock()
		signalNonBlocking(udpCh)
		signalNonBlocking(tsCh)
		return nil
	}

	// Bind on :udpPort so unsolicited LAN beacons are received, falling back to an
	// ephemeral UDP port if :udpPort is already held (e.g. local DiscoveryResponder).
	conn, err := net.ListenPacket("udp4", net.JoinHostPort("0.0.0.0", strconv.Itoa(c.udpPort)))
	if err != nil {
		conn, err = net.ListenPacket("udp4", "0.0.0.0:0")
		if err != nil {
			c.mu.Unlock()
			return err
		}
	}

	ctx, cancel := context.WithCancel(context.Background())
	c.conn = conn
	c.cancel = cancel
	c.udpRescanCh = make(chan struct{}, 1)
	c.tsRescanCh = make(chan struct{}, 1)
	c.peers = make(map[string]DiscoveredNode)
	c.running = true

	c.wg.Add(3)
	go c.udpReadLoop(ctx, conn)
	go c.udpProbeLoop(ctx, conn, c.udpRescanCh)
	go c.tailscaleLoop(ctx, c.tsRescanCh)
	c.mu.Unlock()
	return nil
}

func signalNonBlocking(ch chan struct{}) {
	if ch == nil {
		return
	}
	select {
	case ch <- struct{}{}:
	default:
	}
}

// TriggerRescan immediately triggers both UDP probe and Tailscale peer probe if running.
func (c *DiscoveryClient) TriggerRescan() {
	c.mu.Lock()
	running := c.running
	udpCh := c.udpRescanCh
	tsCh := c.tsRescanCh
	c.mu.Unlock()
	if !running {
		return
	}
	signalNonBlocking(udpCh)
	signalNonBlocking(tsCh)
}

// Stop cancels all probes, closes the UDP socket, waits for goroutines to exit,
// and clears discovered peers.
func (c *DiscoveryClient) Stop() {
	c.mu.Lock()
	if !c.running {
		c.mu.Unlock()
		return
	}
	c.running = false
	cancel := c.cancel
	c.cancel = nil
	conn := c.conn
	c.conn = nil
	c.udpRescanCh = nil
	c.tsRescanCh = nil
	c.peers = make(map[string]DiscoveredNode)
	c.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if conn != nil {
		_ = conn.Close()
	}
	c.wg.Wait()
}

// Peers returns a sorted snapshot of currently discovered nodes.
func (c *DiscoveryClient) Peers() []DiscoveredNode {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.sortedPeersLocked()
}

func (c *DiscoveryClient) nowMs() int64 {
	c.mu.Lock()
	fn := c.nowFunc
	c.mu.Unlock()
	if fn == nil {
		return time.Now().UnixMilli()
	}
	return fn().UnixMilli()
}

func (c *DiscoveryClient) pruneStalePeersLocked(nowMs int64) bool {
	cutoff := nowMs - 35_000
	removed := false
	for k, v := range c.peers {
		if v.LastSeenMs < cutoff {
			delete(c.peers, k)
			removed = true
		}
	}
	return removed
}

func (c *DiscoveryClient) pruneStalePeers() {
	c.mu.Lock()
	if !c.running {
		c.mu.Unlock()
		return
	}
	nowMs := time.Now().UnixMilli()
	if c.nowFunc != nil {
		nowMs = c.nowFunc().UnixMilli()
	}
	if !c.pruneStalePeersLocked(nowMs) {
		c.mu.Unlock()
		return
	}
	snapshot := c.sortedPeersLocked()
	cb := c.onUpdate
	c.mu.Unlock()

	if cb != nil {
		cb(snapshot)
	}
}

func (c *DiscoveryClient) upsertAndEmit(node DiscoveredNode) {
	c.mu.Lock()
	if !c.running {
		c.mu.Unlock()
		return
	}
	nowMs := time.Now().UnixMilli()
	if c.nowFunc != nil {
		nowMs = c.nowFunc().UnixMilli()
	}
	MergeDiscoveredNode(node, c.peers)
	c.pruneStalePeersLocked(nowMs)
	snapshot := c.sortedPeersLocked()
	cb := c.onUpdate
	c.mu.Unlock()

	if cb != nil {
		cb(snapshot)
	}
}

func (c *DiscoveryClient) sortedPeersLocked() []DiscoveredNode {
	out := make([]DiscoveredNode, 0, len(c.peers))
	for _, n := range c.peers {
		out = append(out, n)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].PairingOpen != out[j].PairingOpen {
			return out[i].PairingOpen && !out[j].PairingOpen
		}
		if out[i].Online != out[j].Online {
			return out[i].Online && !out[j].Online
		}
		li, lj := strings.ToLower(out[i].NodeName), strings.ToLower(out[j].NodeName)
		if li != lj {
			return li < lj
		}
		return out[i].HostPort < out[j].HostPort
	})
	return out
}

func (c *DiscoveryClient) udpReadLoop(ctx context.Context, conn net.PacketConn) {
	defer c.wg.Done()
	buf := make([]byte, 2048)
	for {
		n, addr, err := conn.ReadFrom(buf)
		if err != nil {
			return
		}
		if ctx.Err() != nil {
			return
		}
		if n <= 0 || n > 1536 {
			continue
		}
		var senderIP string
		if ua, ok := addr.(*net.UDPAddr); ok && ua.IP != nil {
			senderIP = ua.IP.String()
		}
		c.mu.Lock()
		localID := c.localNodeID
		c.mu.Unlock()
		if node, ok := ParseDiscoveryBeacon(buf[:n], senderIP, localID, c.nowMs()); ok {
			c.upsertAndEmit(*node)
		}
	}
}

func (c *DiscoveryClient) udpProbeLoop(ctx context.Context, conn net.PacketConn, rescanCh <-chan struct{}) {
	defer c.wg.Done()
	payload, _ := json.Marshal(DiscoveryProbePacket{Proto: ProtocolVersion, Type: ProbeType})

	sendProbe := func() {
		c.mu.Lock()
		targets := c.probeTargetsOverride
		port := c.udpPort
		c.mu.Unlock()
		if len(targets) == 0 {
			targets = ipv4BroadcastTargets(port)
		}
		for _, target := range targets {
			if ctx.Err() != nil {
				return
			}
			_, _ = conn.WriteTo(payload, target)
		}
	}

	sendProbe()
	ticker := time.NewTicker(6 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-rescanCh:
			sendProbe()
		case <-ticker.C:
			c.pruneStalePeers()
			sendProbe()
		}
	}
}

func (c *DiscoveryClient) tailscaleLoop(ctx context.Context, rescanCh <-chan struct{}) {
	defer c.wg.Done()
	c.probeTailscaleOnce(ctx)
	ticker := time.NewTicker(12 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-rescanCh:
			c.probeTailscaleOnce(ctx)
		case <-ticker.C:
			c.probeTailscaleOnce(ctx)
		}
	}
}

func (c *DiscoveryClient) probeTailscaleOnce(ctx context.Context) {
	c.mu.Lock()
	discoverFn := c.tailscaleDiscoverFn
	workerPort := c.workerPort
	localID := c.localNodeID
	hc := c.httpClient
	c.mu.Unlock()
	if discoverFn == nil || ctx.Err() != nil {
		return
	}
	avail, peers := discoverFn(ctx, workerPort)
	if !avail || len(peers) == 0 || ctx.Err() != nil {
		if ctx.Err() == nil {
			c.pruneStalePeers()
		}
		return
	}

	sem := make(chan struct{}, 8)
	var wg sync.WaitGroup
	for _, peer := range peers {
		if !peer.Online || peer.SuggestedHostPort == "" {
			continue
		}
		if ctx.Err() != nil {
			break
		}
		p := peer
		wg.Add(1)
		sem <- struct{}{}
		go func() {
			defer wg.Done()
			defer func() { <-sem }()
			if ctx.Err() != nil {
				return
			}
			reqCtx, cancel := context.WithTimeout(ctx, 1500*time.Millisecond)
			defer cancel()
			req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, "http://"+p.SuggestedHostPort+"/v1/health", nil)
			if err == nil {
				resp, err := hc.Do(req)
				if err == nil {
					body, rerr := readResponseBody(resp)
					_ = resp.Body.Close()
					if rerr == nil && resp.StatusCode == http.StatusOK {
						var h HealthResponse
						if json.Unmarshal(body, &h) == nil && h.OK && h.NodeID != "" {
							if localID != "" && h.NodeID == localID {
								return
							}
							name := strings.TrimSpace(h.NodeName)
							if name == "" {
								name = p.HostName
							}
							plat := strings.ToLower(strings.TrimSpace(h.Platform))
							if plat == "" {
								plat = p.OS
							}
							c.upsertAndEmit(DiscoveredNode{
								ID:           h.NodeID,
								NodeID:       h.NodeID,
								NodeName:     name,
								Platform:     plat,
								HostPort:     p.SuggestedHostPort,
								Fingerprint:  strings.ToLower(strings.TrimSpace(h.FP)),
								Source:       DiscoverySourceTailscale,
								RoleMode:     strings.TrimSpace(h.RoleMode),
								RelayEnabled: h.RelayEnabled,
								PairingOpen:  h.PairingOpen,
								AllowLAN:     false,
								Online:       true,
								LastSeenMs:   c.nowMs(),
							})
							return
						}
					}
				}
			}
		}()
	}
	wg.Wait()
	if ctx.Err() == nil {
		c.pruneStalePeers()
	}
}
