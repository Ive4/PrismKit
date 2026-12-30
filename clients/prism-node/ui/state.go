// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	qrcode "github.com/skip2/go-qrcode"
	"gioui.org/layout"
	"gioui.org/widget"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/service"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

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

// NodeApp wraps *hub.Hub directly and adds UI-specific concerns (QR image cache,
// toast notifications, GUI auto-start args, and non-reentrant authorized masters cache).
type NodeApp struct {
	hub *hub.Hub

	mu             sync.RWMutex
	hubStarted     bool
	scanPending    bool
	lastScanErr    string
	autoStartOn    bool
	masters        []protocol.AuthorizedMaster
	qrURI          string
	qrImg          image.Image
	pairCode       string
	pairExpiryMs   int64
	toastMsg       string
	toastIsError   bool
	toastUntil     time.Time
	toastWasActive bool

	detailMu        sync.RWMutex
	detailCache     map[string]*sessionDetailEntry
	detailLoading   map[string]bool
	detailFailedAt  map[string]time.Time
	detailAccessSeq atomic.Uint64

	onChange func()
	onQuit   func()
}

func NewNodeApp(dataDir, homeDir string, onChange func()) (*NodeApp, error) {
	return NewNodeAppWithOptions(hub.Options{
		DataDir:  dataDir,
		HomeDir:  homeDir,
		OnChange: onChange,
	})
}

func NewNodeAppWithOptions(opts hub.Options) (*NodeApp, error) {
	userOnChange := opts.OnChange
	opts.OnChange = nil

	h, err := hub.New(opts)
	if err != nil {
		return nil, err
	}

	app := &NodeApp{
		hub:            h,
		autoStartOn:    service.IsInstalled(),
		detailCache:    make(map[string]*sessionDetailEntry),
		detailLoading:  make(map[string]bool),
		detailFailedAt: make(map[string]time.Time),
		onChange:       userOnChange,
	}
	app.reloadMastersSilent()

	h.SetOnPairingCompleted(app.handlePairingCompleted)
	h.SetOnChange(func() {
		app.syncPairingCache()
		app.reloadMastersSilent()
		app.notify()
	})
	return app, nil
}

func (a *NodeApp) Hub() *hub.Hub {
	return a.hub
}

func (a *NodeApp) SetOnChange(fn func()) {
	a.mu.Lock()
	a.onChange = fn
	a.mu.Unlock()
}

func (a *NodeApp) SetOnQuit(fn func()) {
	a.mu.Lock()
	a.onQuit = fn
	a.mu.Unlock()
}

func (a *NodeApp) SetControlCallbacks(uiCapable bool, onOpenUI func() error, onShutdown func()) {
	a.hub.SetControlCallbacks(uiCapable, onOpenUI, onShutdown)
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
	a.mu.RLock()
	fn := a.onChange
	a.mu.RUnlock()
	if fn != nil {
		fn()
	}
}

func (a *NodeApp) reloadMastersSilent() {
	list, err := protocol.LoadAuthorizedMasters(a.hub.DataDir())
	if err != nil {
		return
	}
	a.mu.Lock()
	a.masters = list
	a.mu.Unlock()
}

// Start launches all role-appropriate runtime services via Hub.Start.
func (a *NodeApp) Start(ctx context.Context) error {
	a.mu.Lock()
	a.hubStarted = true
	a.mu.Unlock()
	return a.hub.Start(ctx)
}

// Stop stops all network services without closing hub.sqlite.
func (a *NodeApp) Stop(ctx context.Context) error {
	a.mu.Lock()
	a.hubStarted = false
	a.mu.Unlock()
	return a.hub.Stop(ctx)
}

// Close stops all runtime services and closes hub.sqlite.
func (a *NodeApp) Close() error {
	a.mu.Lock()
	a.hubStarted = false
	a.mu.Unlock()
	return a.hub.Close()
}

func (a *NodeApp) isHubStarted() bool {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.hubStarted
}

// Toast management.

func (a *NodeApp) ShowToast(msg string) {
	a.mu.Lock()
	a.toastMsg = msg
	a.toastIsError = false
	a.toastUntil = time.Now().Add(3 * time.Second)
	a.toastWasActive = msg != ""
	a.mu.Unlock()
	a.notify()
}

func (a *NodeApp) ShowErrorToast(msg string) {
	a.mu.Lock()
	a.toastMsg = msg
	a.toastIsError = true
	a.toastUntil = time.Now().Add(3 * time.Second)
	a.toastWasActive = msg != ""
	a.mu.Unlock()
	a.notify()
}

func (a *NodeApp) ToastIsError() bool {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.toastMsg == "" || time.Now().After(a.toastUntil) {
		return false
	}
	return a.toastIsError
}

func (a *NodeApp) CurrentToast() string {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.toastMsg == "" || time.Now().After(a.toastUntil) {
		return ""
	}
	return a.toastMsg
}

func (a *NodeApp) toastState() (string, bool, time.Time) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	if a.toastMsg == "" || time.Now().After(a.toastUntil) {
		return "", false, time.Time{}
	}
	return a.toastMsg, a.toastIsError, a.toastUntil
}

// ConsumeExpiredToast returns true exactly once when a visible toast expires.
func (a *NodeApp) ConsumeExpiredToast() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.toastWasActive && (a.toastMsg == "" || time.Now().After(a.toastUntil)) {
		a.toastWasActive = false
		a.toastMsg = ""
		a.toastIsError = false
		return true
	}
	return false
}

// Config, identity & status.

func (a *NodeApp) Config() config.NodeConfig {
	return a.hub.Config()
}

func (a *NodeApp) Identity() protocol.NodeIdentity {
	return a.hub.Identity()
}

func (a *NodeApp) HubStatus() hub.StatusSnapshot {
	snap := a.hub.StatusSnapshot()
	a.mu.RLock()
	snap.AutoStart = a.autoStartOn
	a.mu.RUnlock()
	return snap
}

func (a *NodeApp) StatusSnapshot() (running bool, port int, errMsg string, tsIP string, autoStart bool, stats protocol.ServerStats) {
	snap := a.HubStatus()
	return snap.WorkerRunning, snap.WorkerPort, snap.WorkerErr, snap.TailscaleIP, snap.AutoStart, snap.Stats
}

func (a *NodeApp) BoundStatus() (boundIP string, bindInterface string) {
	return a.hub.BoundStatus()
}

func (a *NodeApp) NetworkInterfaces() []protocol.NetworkInterfaceInfo {
	return a.hub.NetworkInterfaces()
}

func (a *NodeApp) RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo {
	return a.hub.RefreshNetworkInterfaces()
}

func (a *NodeApp) PollFlClashInboundChange() bool {
	return a.hub.PollFlClashInboundChange()
}

func (a *NodeApp) StartServer() error {
	return a.hub.StartWorkerServer()
}

func (a *NodeApp) StopServer() {
	a.hub.StopWorkerServer()
}

func (a *NodeApp) StartGatewayServer() error {
	return a.hub.StartGatewayServer()
}

func (a *NodeApp) StopGatewayServer() {
	a.hub.StopGatewayServer(context.Background())
}

func (a *NodeApp) UpdateConfig(fn func(*config.NodeConfig)) error {
	oldCfg := a.hub.Config()
	oldSnap := a.hub.StatusSnapshot()

	err := a.hub.UpdateConfig(fn)
	newCfg := a.hub.Config()

	// Preserve live worker bind/port recovery even when Start(ctx) was not invoked
	// (e.g. unit tests calling StartServer directly).
	if !a.isHubStarted() {
		bindChanged := newCfg.BindInterface != oldCfg.BindInterface
		portChanged := newCfg.Port != oldCfg.Port
		wantWorker := newCfg.RoleMode == config.RoleNode || newCfg.RoleMode == config.RoleMultiMaster
		if wantWorker && (bindChanged && (oldSnap.WorkerRunning || oldSnap.WorkerErr != "") || (portChanged && oldSnap.WorkerRunning)) {
			if rerr := a.hub.RestartWorkerServer(); rerr != nil && err == nil {
				err = rerr
			}
		}
	}
	return err
}

func (a *NodeApp) SetRoleMode(role string) error {
	return a.hub.SetRoleMode(role)
}

func (a *NodeApp) SetSyncMode(mode string) error {
	return a.hub.SetSyncMode(mode)
}

func (a *NodeApp) ToggleAutoStart(enable bool) error {
	if enable {
		args := []string{"--minimized", "--data-dir", a.hub.DataDir()}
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

// Worker pairing ticket & QR cache.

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

func (a *NodeApp) GeneratePairingTicket() (string, string, error) {
	code, uri, expiresAtMs, err := a.hub.GeneratePairingTicket()
	if err != nil {
		return "", "", err
	}
	qr := renderPairingQR(uri)
	a.mu.Lock()
	a.pairCode = code
	a.pairExpiryMs = expiresAtMs
	a.qrURI = uri
	a.qrImg = qr
	a.mu.Unlock()
	return code, uri, nil
}

func (a *NodeApp) RevokePairingTicket() {
	a.mu.Lock()
	a.pairCode = ""
	a.pairExpiryMs = 0
	a.qrURI = ""
	a.qrImg = nil
	a.mu.Unlock()
	a.hub.RevokePairingTicket()
}

func (a *NodeApp) syncPairingCache() {
	code, _, rem := a.hub.PairingTicketSnapshot()
	if code == "" || rem <= 0 {
		a.mu.Lock()
		a.pairCode = ""
		a.pairExpiryMs = 0
		a.qrURI = ""
		a.qrImg = nil
		a.mu.Unlock()
	}
}

func (a *NodeApp) handlePairingCompleted(masterName string) {
	a.syncPairingCache()
	name := strings.TrimSpace(masterName)
	msg := "配对完成，已自动关闭配对"
	if name != "" {
		msg = fmt.Sprintf("已与 %s 完成配对，已自动关闭配对", name)
	}
	a.mu.Lock()
	a.toastMsg = msg
	a.toastIsError = false
	a.toastUntil = time.Now().Add(3 * time.Second)
	a.toastWasActive = true
	a.mu.Unlock()
}

func (a *NodeApp) pairingExpiry() (string, string, int64) {
	code, uri, rem := a.hub.PairingTicketSnapshot()
	if code == "" || rem <= 0 {
		return "", "", 0
	}
	a.mu.RLock()
	cachedCode := a.pairCode
	cachedExp := a.pairExpiryMs
	a.mu.RUnlock()
	if cachedCode == code && cachedExp > time.Now().UnixMilli() {
		return code, uri, cachedExp
	}
	return code, uri, time.Now().UnixMilli() + int64(rem)*1000
}

func (a *NodeApp) PairingSnapshot() (code, uri string, remainingSec int, qr image.Image) {
	code, uri, remainingSec = a.hub.PairingTicketSnapshot()
	if code == "" || remainingSec <= 0 {
		return "", "", 0, nil
	}
	a.mu.RLock()
	if a.qrURI == uri && a.qrImg != nil {
		img := a.qrImg
		a.mu.RUnlock()
		return code, uri, remainingSec, img
	}
	a.mu.RUnlock()

	img := renderPairingQR(uri)
	a.mu.Lock()
	a.qrURI = uri
	a.qrImg = img
	a.mu.Unlock()
	return code, uri, remainingSec, img
}

// Authorized masters (non-reentrant cache).

func (a *NodeApp) MasterCount() int {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return len(a.masters)
}

func (a *NodeApp) Masters() []protocol.AuthorizedMaster {
	a.mu.RLock()
	defer a.mu.RUnlock()
	cp := make([]protocol.AuthorizedMaster, len(a.masters))
	copy(cp, a.masters)
	return cp
}

func (a *NodeApp) RevokeMaster(masterID string) error {
	err := a.hub.RevokeMaster(masterID)
	a.reloadMastersSilent()
	return err
}

func (a *NodeApp) RevokeAllMasters() error {
	err := a.hub.RevokeAllMasters()
	a.reloadMastersSilent()
	return err
}

// Master / Multi-Master sync & paired nodes.

func (a *NodeApp) SyncAllNodes(quickFlush, forceFullRescan bool) (int, error) {
	return a.hub.SyncAllNodes(context.Background(), quickFlush, forceFullRescan)
}

func (a *NodeApp) SyncNode(nodeID string) (int, error) {
	return a.hub.SyncNode(context.Background(), nodeID)
}

func (a *NodeApp) CheckNodesHealth(quickBudget bool) {
	a.hub.CheckNodesHealth(context.Background(), quickBudget)
}

func (a *NodeApp) CheckNodesHealthIfStale(minAgeMs int64, forceBypassBackoff bool) {
	a.hub.CheckNodesHealthIfStale(context.Background(), time.Duration(minAgeMs)*time.Millisecond, forceBypassBackoff)
}

func (a *NodeApp) SetUIVisible(visible bool) {
	a.hub.SetUIVisible(visible)
}

func (a *NodeApp) IsSyncing() bool {
	return a.hub.IsSyncing()
}

func (a *NodeApp) PairedNodes() []config.PairedNode {
	return a.hub.PairedNodes()
}

func (a *NodeApp) NodeStates() map[string]hub.NodeRuntimeState {
	return a.hub.NodeStates()
}

func (a *NodeApp) PairByURI(uriOrHost, code string) (*config.PairedNode, error) {
	return a.hub.PairByURI(context.Background(), uriOrHost, code)
}

func (a *NodeApp) PairDiscoveredNode(node protocol.DiscoveredNode, code string) (*config.PairedNode, error) {
	return a.hub.PairDiscoveredNode(context.Background(), node, code)
}

func (a *NodeApp) UnpairNode(nodeID string) error {
	return a.hub.UnpairNode(nodeID)
}

func (a *NodeApp) ToggleNodeEnabled(nodeID string, enabled bool) error {
	return a.hub.ToggleNodeEnabled(nodeID, enabled)
}

// Opt-in discovery.

func (a *NodeApp) IsDiscoveryScanning() bool {
	return a.hub.IsDiscoveryScanning()
}

func (a *NodeApp) SetDiscoveryScanning(enabled bool) error {
	return a.hub.SetDiscoveryScanning(enabled)
}

func (a *NodeApp) TriggerDiscoveryRescan() {
	a.hub.TriggerDiscoveryRescan()
}

func (a *NodeApp) DiscoveredNodes() []protocol.DiscoveredNode {
	return a.hub.DiscoveredNodes()
}

// Sessions & queries.

func (a *NodeApp) ScanAsync(forceClear bool) {
	a.mu.Lock()
	if a.scanPending {
		a.mu.Unlock()
		return
	}
	a.scanPending = true
	a.mu.Unlock()
	a.notify()

	go func() {
		var scanErr error
		defer func() {
			a.mu.Lock()
			a.scanPending = false
			if scanErr != nil {
				a.lastScanErr = scanErr.Error()
			} else {
				a.lastScanErr = ""
			}
			a.mu.Unlock()
			if scanErr != nil {
				fmt.Fprintf(os.Stderr, "PrismNode local scan failed: %v\n", scanErr)
				a.ShowToast("本地扫描失败: " + scanErr.Error())
			} else {
				a.notify()
			}
			debug.FreeOSMemory()
		}()
		_, scanErr = a.hub.SyncLocal(context.Background(), forceClear)
	}()
}

func (a *NodeApp) LastScanError() string {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.lastScanErr
}

func (a *NodeApp) IsScanning() bool {
	a.mu.RLock()
	pending := a.scanPending
	a.mu.RUnlock()
	return pending || a.hub.IsScanning()
}

func (a *NodeApp) SessionsVersion() uint64 {
	return a.hub.SessionsVersion()
}

func (a *NodeApp) SessionCount() int {
	return a.hub.StatusSnapshot().TotalSessionCount
}

func (a *NodeApp) Sessions() []protocol.CanonicalSession {
	return a.hub.SessionSummaries()
}

func (a *NodeApp) sessionSummariesWithVersion() (uint64, []protocol.CanonicalSession) {
	ver := a.hub.SessionsVersion()
	list := a.hub.SessionSummaries()
	return ver, list
}

func (a *NodeApp) SessionSummariesWithVersion() (uint64, []protocol.CanonicalSession) {
	return a.sessionSummariesWithVersion()
}

func (a *NodeApp) SessionSummaries() []protocol.CanonicalSession {
	return a.hub.SessionSummaries()
}

func (a *NodeApp) QuerySessions(filter store.QueryFilter) (store.QueryResult, error) {
	return a.hub.QuerySessions(context.Background(), filter)
}

func (a *NodeApp) CountsByNode() map[string]int {
	return a.hub.CountsByNode()
}

func (a *NodeApp) DistinctProjects(nodeID string) []string {
	return a.hub.DistinctProjects(nodeID)
}

func (a *NodeApp) loadSessionDetailSync(globalID string) (*protocol.CanonicalSession, bool) {
	if globalID == "" {
		return nil, false
	}
	return a.hub.LoadSessionDetail(context.Background(), globalID)
}

func (a *NodeApp) LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool) {
	if globalID == "" {
		return nil, false
	}
	now := time.Now()
	curVer := a.hub.SessionsVersion()

	a.detailMu.RLock()
	entry, hasEntry := a.detailCache[globalID]
	var staleSess *protocol.CanonicalSession
	if hasEntry && entry != nil {
		entry.lastAccess.Store(a.detailAccessSeq.Add(1))
		if entry.fetchedVersion == curVer {
			sess := entry.sess
			a.detailMu.RUnlock()
			return sess, true
		}
		staleSess = entry.sess
	}
	if a.detailLoading[globalID] || now.Before(a.detailFailedAt[globalID]) {
		a.detailMu.RUnlock()
		if staleSess != nil {
			return staleSess, true
		}
		return nil, false
	}
	a.detailMu.RUnlock()

	a.detailMu.Lock()
	if entry, ok := a.detailCache[globalID]; ok && entry != nil {
		entry.lastAccess.Store(a.detailAccessSeq.Add(1))
		if entry.fetchedVersion == curVer {
			sess := entry.sess
			a.detailMu.Unlock()
			return sess, true
		}
		staleSess = entry.sess
	}
	if a.detailLoading[globalID] || now.Before(a.detailFailedAt[globalID]) {
		a.detailMu.Unlock()
		if staleSess != nil {
			return staleSess, true
		}
		return nil, false
	}
	a.detailLoading[globalID] = true
	fetchVer := curVer
	a.detailMu.Unlock()

	go func() {
		defer func() {
			a.detailMu.Lock()
			delete(a.detailLoading, globalID)
			a.detailMu.Unlock()
		}()
		sess, ok := a.hub.LoadSessionDetail(context.Background(), globalID)
		if !ok || sess == nil {
			failNow := time.Now()
			a.detailMu.Lock()
			pruneExpiredCooldowns(a.detailFailedAt, failNow)
			a.detailFailedAt[globalID] = failNow.Add(detailErrorCooldown)
			a.detailMu.Unlock()
			return
		}
		a.detailMu.Lock()
		delete(a.detailFailedAt, globalID)
		var prev *protocol.CanonicalSession
		if existing := a.detailCache[globalID]; existing != nil {
			prev = existing.sess
		} else {
			prev = staleSess
		}
		changed := prev == nil || sessionDetailChanged(prev, sess)
		next := &sessionDetailEntry{
			sess:           sess,
			fetchedVersion: fetchVer,
		}
		next.lastAccess.Store(a.detailAccessSeq.Add(1))
		a.detailCache[globalID] = next
		evictLRUDetailEntry(a.detailCache, nil, detailCacheCap)
		a.detailMu.Unlock()
		if changed {
			a.notify()
		}
	}()
	if staleSess != nil {
		return staleSess, true
	}
	return nil, false
}

func (a *NodeApp) ToolStats() []ToolStat {
	return a.hub.ToolStats()
}

// FilterSessions provides a convenience full-text EN+CJK query wrapper backed by hub.QuerySessions.
func (a *NodeApp) FilterSessions(query, tool string, days int) []protocol.CanonicalSession {
	f := store.QueryFilter{
		Query: strings.TrimSpace(query),
		Limit: 200,
	}
	if t := strings.TrimSpace(tool); t != "" && !strings.EqualFold(t, "all") {
		f.Tools = []string{strings.ToLower(t)}
	}
	if days > 0 {
		f.SinceMs = time.Now().UnixMilli() - int64(days)*86_400_000
	}
	res, err := a.hub.QuerySessions(context.Background(), f)
	if err != nil {
		return nil
	}
	out := make([]protocol.CanonicalSession, 0, len(res.Items))
	for _, item := range res.Items {
		out = append(out, item.Session)
	}
	return out
}

// CLI & Skill status and installer.

func (a *NodeApp) IsCLIInstalled() bool {
	return a.hub.IsCLIInstalled()
}

func (a *NodeApp) IsSkillInstalled() bool {
	return a.hub.IsSkillInstalled()
}

func (a *NodeApp) InstallCLIAndSkill() ([]string, []string, error) {
	return a.hub.InstallCLIAndSkill()
}

// Export & OS helpers.

func (a *NodeApp) ExportSessionMarkdown(sess *protocol.CanonicalSession) (string, error) {
	if sess == nil {
		return "", fmt.Errorf("empty session")
	}
	cfg := a.hub.Config()
	md := hub.FormatMarkdownWithOptions(sess, cfg.ExportIncludeMetadataHeader, cfg.ExportIncludeToolSummary)
	dir := filepath.Join(a.hub.DataDir(), "exports")
	if home := a.hub.HomeDir(); home != "" {
		dl := filepath.Join(home, "Downloads")
		if info, err := os.Stat(dl); err == nil && info.IsDir() {
			dir = dl
		}
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	slug := sanitizeFilename(sess.Title)
	if slug == "" {
		slug = "session"
	}
	ts := time.Now().Format("20060102-150405")
	outPath := filepath.Join(dir, fmt.Sprintf("%s-%s.md", slug, ts))
	if err := os.WriteFile(outPath, []byte(md), 0o644); err != nil {
		return "", err
	}
	return outPath, nil
}

func sanitizeFilename(raw string) string {
	var b strings.Builder
	count := 0
	for _, r := range strings.TrimSpace(raw) {
		if count >= 40 {
			break
		}
		switch {
		case r == '/' || r == '\\' || r == ':' || r == '*' || r == '?' || r == '"' || r == '<' || r == '>' || r == '|':
			b.WriteRune('-')
		case r < 0x20:
			continue
		default:
			b.WriteRune(r)
		}
		count++
	}
	return strings.Trim(b.String(), " .-")
}

func (a *NodeApp) OpenDataDir() error {
	return openOSPath(a.hub.DataDir())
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
	return hub.FormatMarkdown(&s)
}

func formatSessionMarkdownWithConfig(s protocol.CanonicalSession, cfg config.NodeConfig) string {
	return hub.FormatMarkdownWithOptions(&s, cfg.ExportIncludeMetadataHeader, cfg.ExportIncludeToolSummary)
}

func formatHandoffMarkdown(s protocol.CanonicalSession, lastTurns int) string {
	return hub.FormatHandoffMarkdown(&s, lastTurns)
}

func formatHandoffMarkdownWithConfig(s protocol.CanonicalSession, cfg config.NodeConfig) string {
	return hub.FormatHandoffMarkdown(&s, cfg.HandoffDefaultTurns)
}

func formatFullMs(ms int64) string {
	if ms <= 0 {
		return "—"
	}
	return time.UnixMilli(ms).Local().Format("2006-01-02 15:04")
}

func formatByteSize(bytes int64) string {
	if bytes < 0 {
		bytes = 0
	}
	const (
		kb = 1024
		mb = 1024 * kb
		gb = 1024 * mb
	)
	switch {
	case bytes >= gb:
		return fmt.Sprintf("%.2f GB", float64(bytes)/float64(gb))
	case bytes >= mb:
		return fmt.Sprintf("%.1f MB", float64(bytes)/float64(mb))
	case bytes >= kb:
		return fmt.Sprintf("%.1f KB", float64(bytes)/float64(kb))
	default:
		return fmt.Sprintf("%d B", bytes)
	}
}

func uiPlatformDisplayLabel(platform string) string {
	switch strings.ToLower(strings.TrimSpace(platform)) {
	case "macos", "darwin":
		return "macOS"
	case "windows":
		return "Windows"
	case "linux":
		return "Linux"
	default:
		if strings.TrimSpace(platform) == "" {
			return "Unknown"
		}
		return platform
	}
}

func uiFormatGroupedFP(fp string) string {
	fp = strings.TrimSpace(fp)
	if len(fp) <= 12 {
		return fp
	}
	parts := make([]string, 0, (len(fp)+3)/4)
	for i := 0; i < len(fp); i += 4 {
		end := i + 4
		if end > len(fp) {
			end = len(fp)
		}
		parts = append(parts, fp[i:end])
	}
	return strings.Join(parts, " ")
}

func uiEditorSubmitted(gtx layout.Context, ed *widget.Editor) bool {
	submitted := false
	for {
		ev, ok := ed.Update(gtx)
		if !ok {
			break
		}
		if _, isSubmit := ev.(widget.SubmitEvent); isSubmit {
			submitted = true
		}
	}
	return submitted
}

func uiSessionToolLabel(s protocol.CanonicalSession) (string, bool) {
	if s.ViaOrchestrator != "" && !strings.EqualFold(s.ViaOrchestrator, s.Tool) {
		return s.ViaOrchestrator + " → " + s.Tool, true
	}
	if name, ok := toolDisplayNames[s.Tool]; ok {
		return name, false
	}
	return s.Tool, false
}

func roleDisplayTitle(role string) string {
	switch config.NormalizeRoleMode(role) {
	case config.RoleMaster:
		return "主控中心"
	case config.RoleMultiMaster:
		return "多 Master"
	default:
		return "工作节点"
	}
}

func syncIntervalShortLabel(mins int) string {
	switch mins {
	case 0:
		return "仅手动"
	case 5:
		return "5 分钟"
	case 15:
		return "15 分钟"
	case 30:
		return "30 分钟"
	case 60:
		return "60 分钟"
	default:
		if mins < 0 {
			return "仅手动"
		}
		return fmt.Sprintf("%d 分钟", mins)
	}
}

func preview(s string, maxRunes int) string {
	return store.PreviewText(s, maxRunes)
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
