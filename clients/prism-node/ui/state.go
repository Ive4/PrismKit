// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"net"
	"net/http"
	"os/exec"
	"runtime"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	qrcode "github.com/skip2/go-qrcode"

	"github.com/lingcore/prismkit/clients/prism-node/internal/adapters"
	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/service"
)

type ToolStat struct {
	ID      string
	Name    string
	Count   int
	Enabled bool
}

var toolDisplayNames = map[string]string{
	protocol.ToolAntigravity: "Antigravity",
	protocol.ToolClaude:      "Claude Code",
	protocol.ToolCodex:       "Codex",
	protocol.ToolT3Code:      "T3 Code",
	protocol.ToolAlma:        "Alma / Herdr",
	protocol.ToolGemini:      "Gemini CLI",
	protocol.ToolOpenCode:    "OpenCode",
	protocol.ToolCursor:      "Cursor",
	protocol.ToolWindsurf:    "Windsurf",
	protocol.ToolPi:          "Pi",
	protocol.ToolAmp:         "Amp",
	protocol.ToolHermes:      "Hermes",
	protocol.ToolAider:       "Aider",
	protocol.ToolCustom:      "Custom",
}

const statsCacheTTL = 2 * time.Second

// NodeApp is the thread-safe controller backing both daemon/tray mode and direct tests/darwin UI.
type NodeApp struct {
	dataDir string
	homeDir string

	mu              sync.RWMutex
	cfg             *config.NodeConfig
	identity        *protocol.NodeIdentity
	scanner         *adapters.Scanner
	server          *protocol.Server
	httpServer      *http.Server
	discovery       *protocol.DiscoveryResponder
	listening       bool
	boundPort       int
	boundIP         string
	boundIface      string
	serverErr       string
	tailscaleIP     string
	ifaces          []protocol.NetworkInterfaceInfo
	autoStartOn     bool
	cachedStats     protocol.ServerStats
	statsCheckedAt  time.Time
	scanning        bool
	sessions        []protocol.CanonicalSession
	sessionsVersion uint64
	toolCounts      map[string]int
	masters         []protocol.AuthorizedMaster
	activeCode      string
	activeURI       string
	activeExpiry    int64
	activeQR        image.Image
	toastMsg        string
	toastUntil      time.Time
	toastWasActive  bool

	onChange func()
	onQuit   func()
}

func NewNodeApp(dataDir, homeDir string, onChange func()) (*NodeApp, error) {
	if strings.TrimSpace(dataDir) == "" {
		dataDir = protocol.DefaultDataDir()
	}
	cfg, err := config.Load(dataDir)
	if err != nil {
		cfg = config.DefaultConfig()
	}
	id, err := protocol.LoadOrCreateIdentity(dataDir)
	if err != nil {
		return nil, err
	}
	if cfg.NodeName != "" && cfg.NodeName != id.NodeName {
		if updated, uerr := protocol.UpdateNodeName(dataDir, cfg.NodeName); uerr == nil {
			id = updated
		}
	} else if cfg.NodeName == "" {
		cfg.NodeName = id.NodeName
	}

	scanner := adapters.NewScanner(homeDir)
	scanner.ApplyConfig(cfg)

	srv := protocol.NewServer(protocol.ServerConfig{
		DataDir:  dataDir,
		Identity: id,
		Provider: scanner,
		AllowLAN: cfg.AllowLAN,
	})

	initBoundIface := strings.TrimSpace(cfg.BindInterface)
	initBoundIP := "0.0.0.0"
	if initBoundIface != "" {
		if ip, info, rerr := protocol.ResolveInterfaceIPv4(initBoundIface); rerr == nil {
			initBoundIP = ip
			initBoundIface = info.Name
		} else {
			initBoundIP = ""
		}
	}

	app := &NodeApp{
		dataDir:     dataDir,
		homeDir:     homeDir,
		cfg:         cfg,
		identity:    id,
		scanner:     scanner,
		server:      srv,
		discovery:   protocol.NewDiscoveryResponder(),
		toolCounts:  make(map[string]int),
		boundIP:     initBoundIP,
		boundIface:  initBoundIface,
		tailscaleIP: protocol.DetectTailscaleIPv4(),
		ifaces:      protocol.ListNetworkInterfaces(),
		autoStartOn: service.IsInstalled(),
		onChange:    onChange,
	}
	srv.SetOnMastersChanged(func() {
		app.RefreshMasters()
	})
	app.RefreshMasters()
	app.loadExistingTicket()
	app.invalidateStatsCache()
	return app, nil
}

func (a *NodeApp) SetOnQuit(fn func()) {
	a.mu.Lock()
	a.onQuit = fn
	a.mu.Unlock()
}

func (a *NodeApp) RequestQuit() {
	a.mu.RLock()
	fn := a.onQuit
	a.mu.RUnlock()
	if fn != nil {
		fn()
	}
}

func (a *NodeApp) notify() {
	if a.onChange != nil {
		a.onChange()
	}
}

func (a *NodeApp) invalidateStatsCache() {
	a.mu.Lock()
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()
}

func (a *NodeApp) ShowToast(msg string) {
	a.mu.Lock()
	a.toastMsg = msg
	a.toastUntil = time.Now().Add(3 * time.Second)
	a.toastWasActive = msg != ""
	a.mu.Unlock()
	a.notify()
}

func (a *NodeApp) CurrentToast() string {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.toastMsg == "" || time.Now().After(a.toastUntil) {
		return ""
	}
	return a.toastMsg
}

func (a *NodeApp) toastState() (string, time.Time) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.toastMsg == "" || time.Now().After(a.toastUntil) {
		return "", time.Time{}
	}
	return a.toastMsg, a.toastUntil
}

// ConsumeExpiredToast returns true exactly once when a visible toast expires,
// allowing the UI to issue one final invalidate that cleanly removes the toast pill.
func (a *NodeApp) ConsumeExpiredToast() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.toastWasActive && (a.toastMsg == "" || time.Now().After(a.toastUntil)) {
		a.toastWasActive = false
		a.toastMsg = ""
		return true
	}
	return false
}

func (a *NodeApp) Config() config.NodeConfig {
	a.mu.RLock()
	defer a.mu.RUnlock()
	cp := *a.cfg
	cp.EnabledTools = append([]string{}, a.cfg.EnabledTools...)
	cp.CustomDirs = append([]string{}, a.cfg.CustomDirs...)
	cp.ExcludedPaths = append([]string{}, a.cfg.ExcludedPaths...)
	return cp
}

func (a *NodeApp) Identity() protocol.NodeIdentity {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return *a.identity
}

func (a *NodeApp) StatusSnapshot() (running bool, port int, errMsg string, tsIP string, autoStart bool, stats protocol.ServerStats) {
	now := time.Now()
	a.mu.RLock()
	running = a.listening
	port = a.boundPort
	if port == 0 {
		port = a.cfg.Port
	}
	errMsg = a.serverErr
	tsIP = a.tailscaleIP
	autoStart = a.autoStartOn
	needRefresh := a.statsCheckedAt.IsZero() || now.Sub(a.statsCheckedAt) >= statsCacheTTL
	stats = a.cachedStats
	a.mu.RUnlock()

	if needRefresh {
		fresh := a.server.Stats()
		a.mu.Lock()
		a.cachedStats = fresh
		a.statsCheckedAt = now
		a.mu.Unlock()
		stats = fresh
	}
	return
}

func (a *NodeApp) BoundStatus() (boundIP string, bindInterface string) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.boundIP == "" && a.boundIface == "" {
		return "0.0.0.0", a.cfg.BindInterface
	}
	return a.boundIP, a.boundIface
}

func (a *NodeApp) NetworkInterfaces() []protocol.NetworkInterfaceInfo {
	a.mu.RLock()
	defer a.mu.RUnlock()
	cp := make([]protocol.NetworkInterfaceInfo, len(a.ifaces))
	copy(cp, a.ifaces)
	return cp
}

func (a *NodeApp) RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo {
	fresh := protocol.ListNetworkInterfaces()
	ts := protocol.DetectTailscaleIPv4()
	a.mu.Lock()
	a.ifaces = fresh
	a.tailscaleIP = ts
	a.mu.Unlock()
	a.notify()
	cp := make([]protocol.NetworkInterfaceInfo, len(fresh))
	copy(cp, fresh)
	return cp
}

func (a *NodeApp) StartServer() error {
	a.mu.Lock()
	if a.listening {
		a.mu.Unlock()
		return nil
	}
	port := a.cfg.Port
	bindIface := strings.TrimSpace(a.cfg.BindInterface)
	a.mu.Unlock()

	freshIfaces := protocol.ListNetworkInterfaces()
	freshTS := protocol.DetectTailscaleIPv4()

	addr := fmt.Sprintf("0.0.0.0:%d", port)
	resolvedIP := "0.0.0.0"
	resolvedIface := ""
	if bindIface != "" {
		ip, info, err := protocol.ResolveInterfaceIPv4(bindIface)
		if err != nil {
			a.mu.Lock()
			a.ifaces = freshIfaces
			a.tailscaleIP = freshTS
			a.listening = false
			a.boundIP = ""
			a.boundIface = bindIface
			a.serverErr = err.Error()
			a.statsCheckedAt = time.Time{}
			a.mu.Unlock()
			a.notify()
			return err
		}
		resolvedIP = ip
		resolvedIface = info.Name
		addr = net.JoinHostPort(ip, strconv.Itoa(port))
	}

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		a.mu.Lock()
		a.ifaces = freshIfaces
		a.tailscaleIP = freshTS
		a.listening = false
		a.boundIP = resolvedIP
		a.boundIface = resolvedIface
		a.serverErr = err.Error()
		a.statsCheckedAt = time.Time{}
		a.mu.Unlock()
		a.notify()
		return err
	}
	hs := &http.Server{
		Handler:           a.server,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	a.mu.Lock()
	if a.listening {
		a.mu.Unlock()
		_ = ln.Close()
		return nil
	}
	a.httpServer = hs
	a.listening = true
	a.boundPort = ln.Addr().(*net.TCPAddr).Port
	a.boundIP = resolvedIP
	a.boundIface = resolvedIface
	a.ifaces = freshIfaces
	a.tailscaleIP = freshTS
	a.serverErr = ""
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()

	if a.discovery != nil {
		_ = a.discovery.StartOnInterface(protocol.DiscoveryUDPPort, resolvedIface, func() protocol.DiscoveryBeaconPacket {
			id := a.Identity()
			pub, _ := id.PublicKey()
			_, _, _, _, _, stats := a.StatusSnapshot()
			a.mu.RLock()
			p := a.boundPort
			allowLAN := a.cfg.AllowLAN
			bIP := a.boundIP
			bIface := a.boundIface
			tsIP := a.tailscaleIP
			a.mu.RUnlock()
			if bIface != "" {
				if protocol.IsTailscaleIPv4(bIP) {
					tsIP = bIP
				} else {
					tsIP = ""
				}
			}
			return protocol.DiscoveryBeaconPacket{
				NodeID:      id.NodeID,
				NodeName:    id.NodeName,
				Platform:    id.Platform,
				Port:        p,
				Fingerprint: protocol.Fingerprint(pub),
				TailscaleIP: tsIP,
				AllowLAN:    allowLAN,
				PairingOpen: stats.PairingOpen,
			}
		})
	}

	go func() {
		err := hs.Serve(ln)
		a.mu.Lock()
		if a.httpServer == hs {
			a.listening = false
			a.httpServer = nil
			if err != nil && err != http.ErrServerClosed {
				a.serverErr = err.Error()
			}
			a.statsCheckedAt = time.Time{}
		}
		a.mu.Unlock()
		a.notify()
	}()
	a.notify()
	return nil
}

func (a *NodeApp) StopServer() {
	if a.discovery != nil {
		a.discovery.Stop()
	}
	a.mu.Lock()
	hs := a.httpServer
	a.httpServer = nil
	a.listening = false
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()
	if hs != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_ = hs.Shutdown(ctx)
	}
	a.notify()
}

func (a *NodeApp) RestartServer() error {
	a.StopServer()
	return a.StartServer()
}

func (a *NodeApp) UpdateConfig(fn func(*config.NodeConfig)) error {
	a.mu.Lock()
	oldPort := a.cfg.Port
	oldName := a.cfg.NodeName
	oldAllowLAN := a.cfg.AllowLAN
	oldBindInterface := a.cfg.BindInterface
	wasListening := a.listening
	hadServerErr := a.serverErr != ""
	fn(a.cfg)
	a.cfg.Normalize()
	if err := config.Save(a.dataDir, a.cfg); err != nil {
		a.mu.Unlock()
		return err
	}
	newCfg := *a.cfg
	newCfg.EnabledTools = append([]string{}, a.cfg.EnabledTools...)
	newCfg.CustomDirs = append([]string{}, a.cfg.CustomDirs...)
	newCfg.ExcludedPaths = append([]string{}, a.cfg.ExcludedPaths...)
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()

	if newCfg.AllowLAN != oldAllowLAN {
		a.server.SetAllowLAN(newCfg.AllowLAN)
		if a.discovery != nil {
			a.discovery.TriggerBroadcast()
		}
	}
	if newCfg.NodeName != "" && newCfg.NodeName != oldName {
		if updated, err := protocol.UpdateNodeName(a.dataDir, newCfg.NodeName); err == nil {
			a.mu.Lock()
			a.identity = updated
			a.mu.Unlock()
			a.server.SetIdentity(updated)
			if a.discovery != nil {
				a.discovery.TriggerBroadcast()
			}
		}
	}
	a.scanner.ApplyConfig(&newCfg)

	bindChanged := newCfg.BindInterface != oldBindInterface
	if bindChanged {
		freshIfaces := protocol.ListNetworkInterfaces()
		freshTS := protocol.DetectTailscaleIPv4()
		a.mu.Lock()
		a.ifaces = freshIfaces
		a.tailscaleIP = freshTS
		a.mu.Unlock()
	}

	var restartErr error
	if bindChanged && (wasListening || hadServerErr) {
		if err := a.RestartServer(); err != nil {
			restartErr = err
		}
	} else if newCfg.Port != oldPort && wasListening {
		if err := a.RestartServer(); err != nil {
			a.ShowToast("端口重启失败: " + err.Error())
			restartErr = err
		}
	} else if bindChanged && !wasListening && !hadServerErr {
		a.mu.Lock()
		a.boundIface = newCfg.BindInterface
		if newCfg.BindInterface == "" {
			a.boundIP = "0.0.0.0"
		} else if ip, _, err := protocol.ResolveInterfaceIPv4(newCfg.BindInterface); err == nil {
			a.boundIP = ip
		} else {
			a.boundIP = ""
		}
		a.mu.Unlock()
	}

	// Rebuild active pairing ticket URI & QR so it immediately reflects the newly bound IP.
	if bindChanged || newCfg.Port != oldPort {
		a.mu.RLock()
		code := a.activeCode
		a.mu.RUnlock()
		if code != "" {
			uri, qr := a.buildURIAndQR(code)
			a.mu.Lock()
			if a.activeCode == code {
				a.activeURI = uri
				a.activeQR = qr
			}
			a.mu.Unlock()
		}
	}

	a.notify()
	return restartErr
}

func (a *NodeApp) isListening() bool {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.listening
}

func (a *NodeApp) ToggleAutoStart(enable bool) error {
	if enable {
		args := []string{"--minimized", "--data-dir", a.dataDir}
		if _, err := service.InstallWithArgs("", args); err != nil {
			return err
		}
	} else {
		if _, err := service.Uninstall(); err != nil {
			return err
		}
	}
	a.mu.Lock()
	a.autoStartOn = enable
	a.mu.Unlock()
	a.notify()
	return nil
}

func renderPairingQR(uri string) image.Image {
	if uri == "" {
		return nil
	}
	q, err := qrcode.New(uri, qrcode.Medium)
	if err != nil {
		return nil
	}
	q.ForegroundColor = color.NRGBA{R: 0x2E, G: 0x2D, B: 0x2B, A: 0xFF}
	q.BackgroundColor = color.NRGBA{R: 0xFF, G: 0xFF, B: 0xFF, A: 0xFF}
	q.DisableBorder = false
	return q.Image(220)
}

func (a *NodeApp) loadExistingTicket() {
	t, err := protocol.LoadPairTicket(a.dataDir)
	if err != nil || t == nil || !t.IsActive(time.Now().UnixMilli()) {
		return
	}
	uri, qr := a.buildURIAndQR(t.Code)
	a.mu.Lock()
	a.activeCode = t.Code
	a.activeURI = uri
	a.activeExpiry = t.ExpiresAtMs
	a.activeQR = qr
	a.mu.Unlock()
}

func (a *NodeApp) resolvePairingHost(cfg config.NodeConfig) string {
	host := strings.TrimSpace(cfg.HostOverride)
	if host != "" {
		return host
	}
	if bindIface := strings.TrimSpace(cfg.BindInterface); bindIface != "" {
		if ip, _, err := protocol.ResolveInterfaceIPv4(bindIface); err == nil && ip != "" {
			return ip
		}
		a.mu.RLock()
		bIP := a.boundIP
		a.mu.RUnlock()
		if bIP != "" && bIP != "0.0.0.0" {
			return bIP
		}
	}
	if ts := protocol.DetectTailscaleIPv4(); ts != "" {
		return ts
	}
	return "127.0.0.1"
}

func (a *NodeApp) buildURIAndQR(code string) (string, image.Image) {
	id := a.Identity()
	cfg := a.Config()
	pub, _ := id.PublicKey()
	fp := protocol.Fingerprint(pub)
	host := a.resolvePairingHost(cfg)
	port := cfg.Port
	a.mu.RLock()
	if a.boundPort > 0 {
		port = a.boundPort
	}
	a.mu.RUnlock()
	hostPort := host
	if _, _, err := net.SplitHostPort(host); err != nil {
		hostPort = net.JoinHostPort(host, strconv.Itoa(port))
	}
	uri := protocol.BuildPairingURI(hostPort, id.NodeID, id.NodeName, id.Platform, fp, code)
	return uri, renderPairingQR(uri)
}

func (a *NodeApp) GeneratePairingTicket() (string, string, error) {
	cfg := a.Config()
	host := a.resolvePairingHost(cfg)
	port := cfg.Port
	a.mu.RLock()
	if a.boundPort > 0 {
		port = a.boundPort
	}
	a.mu.RUnlock()
	hostPort := host
	if _, _, err := net.SplitHostPort(host); err != nil {
		hostPort = net.JoinHostPort(host, strconv.Itoa(port))
	}
	ticket, err := protocol.CreatePairTicket(a.dataDir, hostPort, cfg.PairTTLSeconds)
	if err != nil {
		return "", "", err
	}
	uri, qr := a.buildURIAndQR(ticket.Code)
	a.mu.Lock()
	a.activeCode = ticket.Code
	a.activeURI = uri
	a.activeExpiry = ticket.ExpiresAtMs
	a.activeQR = qr
	a.tailscaleIP = protocol.DetectTailscaleIPv4()
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()
	if a.discovery != nil {
		a.discovery.TriggerBroadcast()
	}
	a.notify()
	return ticket.Code, uri, nil
}

func (a *NodeApp) RevokePairingTicket() {
	_ = protocol.DeletePairTicket(a.dataDir)
	a.mu.Lock()
	a.activeCode = ""
	a.activeURI = ""
	a.activeExpiry = 0
	a.activeQR = nil
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()
	if a.discovery != nil {
		a.discovery.TriggerBroadcast()
	}
	a.notify()
}

func (a *NodeApp) pairingExpiry() (string, string, int64) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.activeCode, a.activeURI, a.activeExpiry
}

func (a *NodeApp) PairingSnapshot() (code, uri string, remainingSec int, qr image.Image) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.activeCode == "" {
		return "", "", 0, nil
	}
	rem := int((a.activeExpiry - time.Now().UnixMilli()) / 1000)
	if rem <= 0 {
		return "", "", 0, nil
	}
	return a.activeCode, a.activeURI, rem, a.activeQR
}

func (a *NodeApp) ScanAsync(forceClear bool) {
	a.mu.Lock()
	if a.scanning {
		a.mu.Unlock()
		return
	}
	a.scanning = true
	a.mu.Unlock()
	a.notify()

	go func() {
		if forceClear {
			a.scanner.ClearCache()
		}
		id := a.Identity()
		list := a.scanner.ScanSummaries(&id)
		sort.Slice(list, func(i, j int) bool {
			return list[i].UpdatedAtMs > list[j].UpdatedAtMs
		})
		counts := make(map[string]int)
		for _, s := range list {
			counts[s.Tool]++
		}
		a.mu.Lock()
		a.sessions = list
		a.sessionsVersion++
		a.toolCounts = counts
		a.scanning = false
		a.mu.Unlock()
		a.notify()
		// Return transient scan peak heap back to the OS for a lean idle tray footprint.
		debug.FreeOSMemory()
	}()
}

func (a *NodeApp) IsScanning() bool {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.scanning
}

func (a *NodeApp) SessionsVersion() uint64 {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.sessionsVersion
}

func (a *NodeApp) SessionCount() int {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return len(a.sessions)
}

func (a *NodeApp) MasterCount() int {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return len(a.masters)
}

func (a *NodeApp) Sessions() []protocol.CanonicalSession {
	a.mu.RLock()
	defer a.mu.RUnlock()
	cp := make([]protocol.CanonicalSession, len(a.sessions))
	copy(cp, a.sessions)
	return cp
}

func (a *NodeApp) sessionSummariesWithVersion() (uint64, []protocol.CanonicalSession) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	out := make([]protocol.CanonicalSession, len(a.sessions))
	for i, s := range a.sessions {
		out[i] = s.Summary()
	}
	return a.sessionsVersion, out
}

func (a *NodeApp) SessionSummaries() []protocol.CanonicalSession {
	_, out := a.sessionSummariesWithVersion()
	return out
}

func (a *NodeApp) LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool) {
	if globalID == "" {
		return nil, false
	}
	id := a.Identity()
	if det, ok := a.scanner.LoadSessionDetail(&id, globalID); ok && det != nil {
		det.NormalizeSlices()
		return det, true
	}
	return nil, false
}

func (a *NodeApp) ToolStats() []ToolStat {
	cfg := a.Config()
	enabled := make(map[string]bool, len(cfg.EnabledTools))
	for _, t := range cfg.EnabledTools {
		enabled[t] = true
	}
	a.mu.RLock()
	counts := make(map[string]int, len(a.toolCounts))
	for k, v := range a.toolCounts {
		counts[k] = v
	}
	a.mu.RUnlock()

	var stats []ToolStat
	for _, id := range config.DefaultEnabledTools() {
		stats = append(stats, ToolStat{
			ID:      id,
			Name:    toolDisplayNames[id],
			Count:   counts[id],
			Enabled: enabled[id],
		})
	}
	return stats
}

func (a *NodeApp) FilterSessions(query, tool string, days int) []protocol.CanonicalSession {
	q := strings.ToLower(strings.TrimSpace(query))
	var cutoff int64
	if days > 0 {
		cutoff = time.Now().UnixMilli() - int64(days)*86_400_000
	}
	all := a.Sessions()
	out := make([]protocol.CanonicalSession, 0, len(all))
	for _, s := range all {
		if cutoff > 0 && s.UpdatedAtMs < cutoff {
			continue
		}
		if tool != "" && tool != "all" && !strings.EqualFold(s.Tool, tool) {
			continue
		}
		if q != "" {
			matched := strings.Contains(strings.ToLower(s.Title), q) ||
				strings.Contains(strings.ToLower(s.ProjectName), q) ||
				strings.Contains(strings.ToLower(s.Tool), q) ||
				strings.Contains(strings.ToLower(s.ViaOrchestrator), q)
			if !matched {
				if det, ok := a.LoadSessionDetail(s.GlobalID); ok && det != nil {
					for _, t := range det.Turns {
						if strings.Contains(strings.ToLower(t.UserText), q) || strings.Contains(strings.ToLower(t.AssistantText), q) {
							matched = true
							s = *det
							break
						}
					}
				}
			}
			if !matched {
				continue
			}
		}
		out = append(out, s)
	}
	return out
}

func (a *NodeApp) RefreshMasters() {
	list, err := protocol.LoadAuthorizedMasters(a.dataDir)
	if err != nil {
		return
	}
	a.mu.Lock()
	a.masters = list
	a.statsCheckedAt = time.Time{}
	a.mu.Unlock()
	a.notify()
}

func (a *NodeApp) Masters() []protocol.AuthorizedMaster {
	a.mu.RLock()
	defer a.mu.RUnlock()
	cp := make([]protocol.AuthorizedMaster, len(a.masters))
	copy(cp, a.masters)
	return cp
}

func (a *NodeApp) RevokeMaster(masterID string) error {
	_, err := protocol.RevokeMaster(a.dataDir, masterID, false)
	if err == nil {
		a.RefreshMasters()
	}
	return err
}

func (a *NodeApp) RevokeAllMasters() error {
	_, err := protocol.RevokeMaster(a.dataDir, "", true)
	if err == nil {
		a.RefreshMasters()
	}
	return err
}

func (a *NodeApp) OpenDataDir() error {
	return openOSPath(a.dataDir)
}

func openOSPath(target string) error {
	if strings.TrimSpace(target) == "" {
		return nil
	}
	switch runtime.GOOS {
	case "windows":
		return exec.Command("explorer", target).Start()
	case "darwin":
		return exec.Command("open", target).Start()
	default:
		return exec.Command("xdg-open", target).Start()
	}
}

func formatSessionMarkdown(s protocol.CanonicalSession) string {
	var b strings.Builder
	b.WriteString("# " + s.Title + "\n\n")
	b.WriteString(fmt.Sprintf("- **Global ID**: `%s`\n", s.GlobalID))
	b.WriteString(fmt.Sprintf("- **Tool**: %s\n", s.Tool))
	if s.ProjectPath != "" {
		b.WriteString(fmt.Sprintf("- **Project**: `%s`\n", s.ProjectPath))
	}
	if s.GitBranch != "" {
		b.WriteString(fmt.Sprintf("- **Branch**: `%s`\n", s.GitBranch))
	}
	b.WriteString("\n")
	for _, t := range s.Turns {
		b.WriteString(fmt.Sprintf("## Turn %d\n", t.TurnIndex))
		if t.UserText != "" {
			b.WriteString("**User:**\n" + t.UserText + "\n\n")
		}
		if t.AssistantText != "" {
			b.WriteString("**Assistant:**\n" + t.AssistantText + "\n\n")
		}
	}
	return b.String()
}

func formatHandoffMarkdown(s protocol.CanonicalSession, lastTurns int) string {
	turns := s.Turns
	if lastTurns > 0 && len(turns) > lastTurns {
		turns = turns[len(turns)-lastTurns:]
	}
	var b strings.Builder
	b.WriteString("# Session Handoff: " + s.Title + "\n\n")
	b.WriteString(fmt.Sprintf("- **Source**: `%s` (%s @ %s)\n", s.GlobalID, s.Tool, s.NodeName))
	if s.ProjectPath != "" {
		b.WriteString(fmt.Sprintf("- **Project**: `%s`\n", s.ProjectPath))
	}
	b.WriteString("\n## Recent Context\n")
	for _, t := range turns {
		b.WriteString(fmt.Sprintf("### Turn %d\n", t.TurnIndex))
		if t.UserText != "" {
			b.WriteString("**User:** " + preview(t.UserText, 500) + "\n")
		}
		if t.AssistantText != "" {
			b.WriteString("**Assistant:** " + preview(t.AssistantText, 700) + "\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func preview(s string, maxRunes int) string {
	s = strings.Join(strings.Fields(s), " ")
	r := []rune(s)
	if len(r) <= maxRunes {
		return s
	}
	return string(r[:maxRunes]) + "..."
}

func formatRelativeMs(ms int64) string {
	if ms <= 0 {
		return "—"
	}
	d := time.Since(time.UnixMilli(ms))
	switch {
	case d < time.Minute:
		return "刚刚"
	case d < time.Hour:
		return fmt.Sprintf("%d 分钟前", int(d.Minutes()))
	case d < 24*time.Hour:
		return fmt.Sprintf("%d 小时前", int(d.Hours()))
	default:
		return fmt.Sprintf("%d 天前", int(d.Hours()/24))
	}
}
