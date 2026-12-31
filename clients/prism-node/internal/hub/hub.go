// SPDX-License-Identifier: MIT
package hub

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math/rand"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/adapters"
	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/gateway"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/service"
	"github.com/lingcore/prismkit/clients/prism-node/internal/skill"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

const (
	dbFileName             = "hub.sqlite"
	quickFlushBudget       = 1500 * time.Millisecond
	summaryPageLimit       = 100
	summaryMaxBytes        = 128 * 1024
	batchMaxItems          = 20
	perRequestTimeout      = 25 * time.Second
	retryMaxAttempts       = 3
	workerScanMinGap       = 2 * time.Second
	workerColdWaitBudget   = 2500 * time.Millisecond
	syncUpsertChunkSize    = 50
	healthBackoffThreshold = 3
	fullReconcileInterval  = 30 * time.Minute
)

var (
	healthCheckTimeout       = 3 * time.Second
	healthBackoffDuration    = 5 * time.Minute
	healthPollInterval       = 60 * time.Second
	startupSilentSyncDelay   = 4 * time.Second
	startupOfflineSkipWindow = 10 * time.Second
)

// Options configures a unified Hub instance.
type Options struct {
	DataDir         string
	HomeDir         string
	LocalAppData    string
	UICapable       bool
	OnOpenUI        func() error
	OnShutdown      func()
	OnChange        func()
	DisableUDP      bool
	DiscoveryPort   int
	DisableAutoSync bool
}

// NodeRuntimeState tracks live health/sync status of a paired remote peer.
type NodeRuntimeState struct {
	Online              bool   `json:"online"`
	Syncing             bool   `json:"syncing"`
	SyncPhase           string `json:"sync_phase,omitempty"`
	SyncedCount         int    `json:"synced_count,omitempty"`
	PendingTurns        int    `json:"pending_turns,omitempty"`
	LastError           string `json:"last_error,omitempty"`
	LastCheckedMs       int64  `json:"last_checked_ms,omitempty"`
	ConsecutiveFailures int    `json:"consecutive_failures,omitempty"`
}

// ToolStat describes per-tool counts and enablement for UI / gateway status.
type ToolStat struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Count    int    `json:"count"`
	Detected bool   `json:"detected"`
	Enabled  bool   `json:"enabled"`
}

// StatusSnapshot is a thread-safe runtime snapshot suitable for Desktop UI or CLI.
type StatusSnapshot struct {
	RoleMode          string               `json:"role_mode"`
	SyncMode          string               `json:"sync_mode"`
	WorkerRunning     bool                 `json:"worker_running"`
	WorkerPort        int                  `json:"worker_port"`
	WorkerErr         string               `json:"worker_err,omitempty"`
	BoundIP           string               `json:"bound_ip"`
	BindInterface     string               `json:"bind_interface"`
	GatewayRunning    bool                 `json:"gateway_running"`
	GatewayPort       int                  `json:"gateway_port"`
	GatewayErr        string               `json:"gateway_err,omitempty"`
	RelayEnabled      bool                 `json:"relay_enabled"`
	TailscaleIP       string               `json:"tailscale_ip,omitempty"`
	AutoStart         bool                 `json:"auto_start"`
	Stats             protocol.ServerStats `json:"stats"`
	TotalSessionCount int                  `json:"total_session_count"`
	LocalSessionCount int                  `json:"local_session_count"`
	PairedNodeCount   int                  `json:"paired_node_count"`
	Syncing           bool                 `json:"syncing"`
	LastSyncMs        int64                `json:"last_sync_ms,omitempty"`
	LastScanErr       string               `json:"last_scan_err,omitempty"`
	CLIInstalled      bool                           `json:"cli_installed"`
	SkillInstalled    bool                           `json:"skill_installed"`
	DatabasePath      string                         `json:"database_path,omitempty"`
	DatabaseSizeBytes int64                          `json:"database_size_bytes,omitempty"`
	FlClashInbound    *protocol.FlClashInboundStatus `json:"flclash_inbound,omitempty"`
}

// Hub is the unified cross-platform PrismNode controller managing config,
// Ed25519 identity, SQLite WAL+FTS5 store, local incremental scanner,
// worker server + UDP responder, loopback HTTP gateway, remote sync, and opt-in discovery.
type Hub struct {
	dataDir         string
	homeDir         string
	localAppData    string
	disableUDP      bool
	disableAutoSync bool

	mu               sync.RWMutex
	cfg              *config.NodeConfig
	identity         *protocol.NodeIdentity
	store            *store.Store
	memory           *memory.Service
	scanner          *adapters.Scanner
	client           *protocol.Client
	workerServer     *protocol.Server
	workerHTTP       *http.Server
	workerListening  bool
	workerBoundPort  int
	workerBoundIP    string
	workerBoundIface string
	workerErr        string
	udpResponder     *protocol.DiscoveryResponder
	gatewayServer    *gateway.Server
	gatewayErr       string
	discoveryClient  *protocol.DiscoveryClient
	discoveredNodes  []protocol.DiscoveredNode
	tailscaleIP       string
	ifaces            []protocol.NetworkInterfaceInfo
	flClashWatchInit  bool
	flClashLastPath   string
	flClashLastMod    int64
	flClashLastSize   int64
	flClashLastExists bool
	autoStartOn       bool
	nodeStates       map[string]NodeRuntimeState
	masters          []protocol.AuthorizedMaster
	activeCode       string
	activeURI        string
	activeExpiryMs   int64
	sessionsVersion  uint64
	scanning         bool
	syncing          bool
	lastSyncMs       int64
	lastLocalScanAt  time.Time
	lastScanErr      string
	started          bool

	uiVisible           bool
	healthPollCancel    context.CancelFunc
	healthMu            sync.Mutex
	healthInFlight      bool
	healthWaitCh        chan struct{}
	startupSyncCancel   context.CancelFunc
	manualSyncRan       bool
	fileWatcher         *adapters.FileWatcher
	hasInitialScan      bool
	lastFullReconcileAt time.Time

	periodicCancel     context.CancelFunc
	schedMemCancel     context.CancelFunc
	bgCtx              context.Context
	bgCancel           context.CancelFunc
	bgWG               sync.WaitGroup
	nodeSyncMu         sync.Mutex
	nodeSyncInFlight   map[string]*nodeSyncCall
	scanMu             sync.Mutex
	onChange           func()
	onPairingCompleted func(masterName string)
}

type nodeSyncCall struct {
	done  chan struct{}
	count int
	err   error
}

// New initializes a Hub backed by <DataDir>/config.json, node_identity.json, and hub.sqlite.
func New(opts Options) (*Hub, error) {
	dataDir := strings.TrimSpace(opts.DataDir)
	if dataDir == "" {
		dataDir = protocol.DefaultDataDir()
	}
	homeDir := strings.TrimSpace(opts.HomeDir)
	if homeDir == "" {
		if h, err := os.UserHomeDir(); err == nil {
			homeDir = h
		}
	}

	cfg, err := config.Load(dataDir)
	if err != nil {
		cfg = config.DefaultConfig()
	}
	cfg.Normalize()

	id, err := protocol.LoadOrCreateIdentity(dataDir)
	if err != nil {
		return nil, fmt.Errorf("load identity: %w", err)
	}
	if cfg.NodeName != "" && cfg.NodeName != id.NodeName {
		if updated, uerr := protocol.UpdateNodeName(dataDir, cfg.NodeName); uerr == nil {
			id = updated
		}
	} else if cfg.NodeName == "" {
		cfg.NodeName = id.NodeName
	}

	st, err := store.Open(filepath.Join(dataDir, dbFileName))
	if err != nil {
		return nil, fmt.Errorf("open store: %w", err)
	}

	memSvc, err := memory.NewService(dataDir, cfg.Memory, st, nil)
	if err != nil {
		_ = st.Close()
		return nil, fmt.Errorf("open memory service: %w", err)
	}

	scanner := adapters.NewScanner(homeDir)
	scanner.ApplyConfig(cfg)

	client := protocol.NewClient(id)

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

	bgCtx, bgCancel := context.WithCancel(context.Background())

	h := &Hub{
		dataDir:          dataDir,
		homeDir:          homeDir,
		localAppData:     strings.TrimSpace(opts.LocalAppData),
		disableUDP:       opts.DisableUDP,
		disableAutoSync:  opts.DisableAutoSync,
		cfg:              cfg,
		identity:         id,
		store:            st,
		memory:           memSvc,
		scanner:          scanner,
		client:           client,
		udpResponder:     protocol.NewDiscoveryResponder(),
		workerBoundIP:    initBoundIP,
		workerBoundIface: initBoundIface,
		tailscaleIP:      protocol.DetectTailscaleIPv4(),
		ifaces:           protocol.ListNetworkInterfaces(),
		autoStartOn:      service.IsInstalled(),
		nodeStates:       make(map[string]NodeRuntimeState),
		bgCtx:            bgCtx,
		bgCancel:         bgCancel,
		nodeSyncInFlight: make(map[string]*nodeSyncCall),
		onChange:         opts.OnChange,
	}

	provider := &hubSessionProvider{hub: h}
	h.workerServer = protocol.NewServer(protocol.ServerConfig{
		DataDir:      dataDir,
		Identity:     id,
		Provider:     provider,
		AllowLAN:     cfg.AllowLAN,
		RoleMode:     cfg.RoleMode,
		RelayEnabled: cfg.EffectiveRelayEnabled(),
	})
	h.workerServer.SetOnPairingClosed(func(pairedMaster string) {
		cleared := h.syncPairingTicketFromDisk()
		if pairedMaster != "" {
			if masters, err := protocol.LoadAuthorizedMasters(h.dataDir); err == nil {
				h.mu.Lock()
				h.masters = masters
				cb := h.onPairingCompleted
				h.mu.Unlock()
				if cb != nil {
					cb(pairedMaster)
				}
			} else {
				h.mu.RLock()
				cb := h.onPairingCompleted
				h.mu.RUnlock()
				if cb != nil {
					cb(pairedMaster)
				}
			}
			h.notify()
			return
		}
		if cleared {
			h.notify()
		}
	})

	h.gatewayServer = gateway.NewServer(gateway.ServerConfig{
		Delegate:       h,
		MemoryDelegate: memSvc,
		RoleMode:       func() string { return h.Config().RoleMode },
		UICapable:      opts.UICapable,
		OnOpenUI:       opts.OnOpenUI,
		OnShutdown:     opts.OnShutdown,
	})
	memSvc.SetOnChange(h.notify)
	memSvc.SetOnConfigUpdate(func(mutate func(*config.MemoryConfig)) {
		_ = h.UpdateConfig(func(c *config.NodeConfig) {
			mutate(&c.Memory)
		})
	})

	discPort := opts.DiscoveryPort
	if discPort <= 0 {
		discPort = protocol.DiscoveryUDPPort
	}
	h.discoveryClient = protocol.NewDiscoveryClient(discPort, func(nodes []protocol.DiscoveredNode) {
		h.mu.Lock()
		cp := make([]protocol.DiscoveredNode, len(nodes))
		copy(cp, nodes)
		h.discoveredNodes = cp
		h.mu.Unlock()
		h.notify()
	})

	h.RefreshMasters()
	h.loadExistingTicket()
	return h, nil
}

// SetOnChange registers a listener notified whenever hub state changes.
func (h *Hub) SetOnChange(fn func()) {
	h.mu.Lock()
	h.onChange = fn
	h.mu.Unlock()
}

// SetOnPairingCompleted registers a listener invoked when a one-time pairing
// exchange succeeds and the pairing window has been automatically closed.
func (h *Hub) SetOnPairingCompleted(fn func(masterName string)) {
	h.mu.Lock()
	h.onPairingCompleted = fn
	h.mu.Unlock()
}

// SetControlCallbacks updates gateway control callbacks (/v1/control/open-ui, /v1/control/shutdown).
func (h *Hub) SetControlCallbacks(uiCapable bool, onOpenUI func() error, onShutdown func()) {
	if h.gatewayServer != nil {
		h.gatewayServer.SetControlCallbacks(uiCapable, onOpenUI, onShutdown)
	}
}

func (h *Hub) notify() {
	h.mu.RLock()
	fn := h.onChange
	h.mu.RUnlock()
	if fn != nil {
		fn()
	}
}

// DataDir returns the hub state directory.
func (h *Hub) DataDir() string { return h.dataDir }

// HomeDir returns the home directory used for local tool session scanning.
func (h *Hub) HomeDir() string { return h.homeDir }

// Store returns the underlying SQLite session store.
func (h *Hub) Store() *store.Store { return h.store }

// Config returns a deep copy of the active NodeConfig.
func (h *Hub) Config() config.NodeConfig {
	h.mu.RLock()
	defer h.mu.RUnlock()
	cp := *h.cfg
	cp.EnabledTools = append([]string{}, h.cfg.EnabledTools...)
	cp.CustomDirs = append([]string{}, h.cfg.CustomDirs...)
	cp.CustomSources = append([]config.CustomSource{}, h.cfg.CustomSources...)
	cp.ExcludedPaths = append([]string{}, h.cfg.ExcludedPaths...)
	cp.PairedNodes = append([]config.PairedNode{}, h.cfg.PairedNodes...)
	return cp
}

// Identity returns a copy of the unified Ed25519 NodeIdentity.
func (h *Hub) Identity() protocol.NodeIdentity {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return *h.identity
}

// Start launches all role-appropriate runtime services (worker HTTP + UDP in node/multi_master,
// loopback gateway + periodic sync in master/multi_master).
func (h *Hub) Start(ctx context.Context) error {
	h.mu.Lock()
	if h.started {
		h.mu.Unlock()
		return nil
	}
	h.started = true
	cfg := *h.cfg
	h.mu.Unlock()

	if err := h.applyRuntimeServices(&cfg); err != nil {
		return err
	}
	h.startFileWatcher()
	if cfg.IsMaster() && !h.disableAutoSync && countEnabledPaired(cfg.PairedNodes) > 0 {
		go h.CheckNodesHealthIfStale(context.Background(), 0, true)
		h.scheduleStartupSilentSync()
	}
	if cfg.Memory.Enabled && cfg.Memory.AutoIndexOnLaunch && memory.VaultExists(cfg.Memory.VaultPath) {
		h.memory.ReindexAsync(false)
	}
	h.scheduleMemoryDistill()
	return nil
}

// Stop stops all network servers, UDP beacons, opt-in discovery, health polling,
// startup silent sync, file watcher, and periodic sync.
// The underlying SQLite store remains open until Close() is called.
func (h *Hub) Stop(ctx context.Context) error {
	h.mu.Lock()
	h.started = false
	cancel := h.periodicCancel
	h.periodicCancel = nil
	schedCancel := h.schedMemCancel
	h.schedMemCancel = nil
	healthCancel := h.healthPollCancel
	h.healthPollCancel = nil
	startupCancel := h.startupSyncCancel
	h.startupSyncCancel = nil
	bgCancel := h.bgCancel
	h.bgCancel = nil
	fw := h.fileWatcher
	h.fileWatcher = nil
	h.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if schedCancel != nil {
		schedCancel()
	}
	if healthCancel != nil {
		healthCancel()
	}
	if startupCancel != nil {
		startupCancel()
	}
	if bgCancel != nil {
		bgCancel()
	}
	if fw != nil {
		fw.Stop()
	}
	if h.discoveryClient != nil {
		h.discoveryClient.Stop()
	}
	h.StopWorkerServer()
	h.StopGatewayServer(ctx)
	h.bgWG.Wait()
	h.notify()
	return nil
}

// Close stops all services and closes the SQLite stores.
func (h *Hub) Close() error {
	_ = h.Stop(context.Background())
	var memErr error
	if h.memory != nil {
		memErr = h.memory.Close()
	}
	if h.store != nil {
		if err := h.store.Close(); err != nil {
			return err
		}
	}
	return memErr
}

func (h *Hub) applyRuntimeServices(cfg *config.NodeConfig) error {
	var errs []string

	// Worker HTTP + UDP beacon: active in `node` and `multi_master` (when AutoStartServer is true).
	wantWorker := cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster
	h.workerServer.SetRoleMode(cfg.RoleMode)
	h.workerServer.SetRelayEnabled(cfg.EffectiveRelayEnabled())
	if wantWorker {
		if err := h.StartWorkerServer(); err != nil {
			errs = append(errs, "worker: "+err.Error())
		}
	} else {
		h.StopWorkerServer()
	}

	// Loopback Gateway + Periodic Sync: active in `master` and `multi_master`.
	wantGateway := cfg.IsMaster() && cfg.GatewayEnabled
	if wantGateway {
		if err := h.StartGatewayServer(); err != nil {
			errs = append(errs, "gateway: "+err.Error())
		}
	} else {
		h.StopGatewayServer(context.Background())
	}

	if cfg.IsMaster() && !h.disableAutoSync && cfg.AutoSyncIntervalMinutes > 0 {
		h.schedulePeriodicSync(cfg.AutoSyncIntervalMinutes)
	} else {
		h.stopPeriodicSync()
	}

	if !cfg.IsMaster() && h.discoveryClient != nil && h.discoveryClient.IsRunning() {
		h.discoveryClient.Stop()
		h.mu.Lock()
		h.discoveredNodes = nil
		h.mu.Unlock()
	}

	h.notify()
	if len(errs) > 0 {
		return errors.New(strings.Join(errs, "; "))
	}
	return nil
}

func (h *Hub) schedulePeriodicSync(minutes int) {
	h.stopPeriodicSync()
	if minutes <= 0 {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	h.mu.Lock()
	h.periodicCancel = cancel
	h.mu.Unlock()

	interval := time.Duration(minutes) * time.Minute
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				_, _ = h.SyncAllNodes(ctx, false, false)
			}
		}
	}()
}

func (h *Hub) stopPeriodicSync() {
	h.mu.Lock()
	cancel := h.periodicCancel
	h.periodicCancel = nil
	h.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

// StartWorkerServer binds and starts the worker HTTP server and UDP discovery responder.
func (h *Hub) StartWorkerServer() error {
	h.mu.Lock()
	if h.workerListening {
		h.mu.Unlock()
		return nil
	}
	port := h.cfg.Port
	bindIface := strings.TrimSpace(h.cfg.BindInterface)
	roleMode := h.cfg.RoleMode
	relayEnabled := h.cfg.EffectiveRelayEnabled()
	h.mu.Unlock()

	h.workerServer.SetRoleMode(roleMode)
	h.workerServer.SetRelayEnabled(relayEnabled)

	freshIfaces := protocol.ListNetworkInterfacesFresh()
	freshTS := protocol.DetectTailscaleIPv4()

	addr := fmt.Sprintf("0.0.0.0:%d", port)
	resolvedIP := "0.0.0.0"
	resolvedIface := ""
	resolvedUserspace := false
	if bindIface != "" {
		ip, info, err := protocol.ResolveInterfaceIPv4From(freshIfaces, bindIface)
		if err != nil {
			h.mu.Lock()
			h.ifaces = freshIfaces
			h.tailscaleIP = freshTS
			h.workerListening = false
			h.workerBoundIP = ""
			h.workerBoundIface = bindIface
			h.workerErr = err.Error()
			h.mu.Unlock()
			h.notify()
			return err
		}
		resolvedIP = ip
		resolvedIface = info.Name
		resolvedUserspace = info.IsUserspace
		if !resolvedUserspace {
			addr = net.JoinHostPort(ip, strconv.Itoa(port))
		}
	}
	h.workerServer.SetRestrictTailscaleOnly(resolvedUserspace)

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		h.mu.Lock()
		h.ifaces = freshIfaces
		h.tailscaleIP = freshTS
		h.workerListening = false
		h.workerBoundIP = resolvedIP
		h.workerBoundIface = resolvedIface
		h.workerErr = err.Error()
		h.mu.Unlock()
		h.notify()
		return err
	}

	hs := &http.Server{
		Handler:           h.workerServer,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      120 * time.Second,
		IdleTimeout:       90 * time.Second,
	}

	actualPort := ln.Addr().(*net.TCPAddr).Port
	h.mu.Lock()
	if h.workerListening {
		h.mu.Unlock()
		_ = ln.Close()
		return nil
	}
	h.workerHTTP = hs
	h.workerListening = true
	h.workerBoundPort = actualPort
	h.workerBoundIP = resolvedIP
	h.workerBoundIface = resolvedIface
	h.ifaces = freshIfaces
	h.tailscaleIP = freshTS
	h.workerErr = ""
	h.mu.Unlock()

	if !h.disableUDP && h.udpResponder != nil && !resolvedUserspace {
		_ = h.udpResponder.StartOnInterface(protocol.DiscoveryUDPPort, resolvedIface, func() protocol.DiscoveryBeaconPacket {
			id := h.Identity()
			pub, _ := id.PublicKey()
			stats := h.workerServer.Stats()
			h.mu.RLock()
			p := h.workerBoundPort
			allowLAN := h.cfg.AllowLAN
			rm := h.cfg.RoleMode
			relay := h.cfg.EffectiveRelayEnabled()
			bIP := h.workerBoundIP
			bIface := h.workerBoundIface
			tsIP := h.tailscaleIP
			h.mu.RUnlock()
			if bIface != "" {
				if protocol.IsTailscaleIPv4(bIP) {
					tsIP = bIP
				} else {
					tsIP = ""
				}
			}
			return protocol.DiscoveryBeaconPacket{
				NodeID:       id.NodeID,
				NodeName:     id.NodeName,
				Platform:     id.Platform,
				Port:         p,
				Fingerprint:  protocol.Fingerprint(pub),
				TailscaleIP:  tsIP,
				AllowLAN:     allowLAN,
				PairingOpen:  stats.PairingOpen,
				RoleMode:     rm,
				RelayEnabled: relay,
			}
		})
	}

	go func() {
		err := hs.Serve(ln)
		h.mu.Lock()
		if h.workerHTTP == hs {
			h.workerListening = false
			h.workerHTTP = nil
			if err != nil && !errors.Is(err, http.ErrServerClosed) {
				h.workerErr = err.Error()
			}
		}
		h.mu.Unlock()
		h.notify()
	}()

	h.notify()
	return nil
}

// StopWorkerServer shuts down the worker HTTP server and UDP beacon responder.
func (h *Hub) StopWorkerServer() {
	if h.udpResponder != nil {
		h.udpResponder.Stop()
	}
	h.mu.Lock()
	hs := h.workerHTTP
	h.workerHTTP = nil
	h.workerListening = false
	h.workerBoundPort = 0
	h.mu.Unlock()
	if hs != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_ = hs.Shutdown(ctx)
	}
	h.notify()
}

// RestartWorkerServer stops and restarts the worker HTTP server.
func (h *Hub) RestartWorkerServer() error {
	h.StopWorkerServer()
	return h.StartWorkerServer()
}

// StartGatewayServer binds and starts the loopback-only HTTP gateway (`127.0.0.1:<gateway_port>`).
func (h *Hub) StartGatewayServer() error {
	cfg := h.Config()
	if err := h.gatewayServer.Start(cfg.GatewayPort); err != nil {
		h.mu.Lock()
		h.gatewayErr = err.Error()
		h.mu.Unlock()
		h.notify()
		return err
	}
	h.mu.Lock()
	h.gatewayErr = ""
	h.mu.Unlock()
	h.notify()
	return nil
}

// StopGatewayServer shuts down the loopback HTTP gateway.
func (h *Hub) StopGatewayServer(ctx context.Context) {
	if h.gatewayServer != nil {
		_ = h.gatewayServer.Stop(ctx)
	}
	h.mu.Lock()
	h.gatewayErr = ""
	h.mu.Unlock()
	h.notify()
}

// WorkerPort returns the active worker TCP port (or configured port if stopped).
func (h *Hub) WorkerPort() int {
	h.mu.RLock()
	defer h.mu.RUnlock()
	if h.workerBoundPort > 0 {
		return h.workerBoundPort
	}
	return h.cfg.Port
}

// GatewayPort returns the active loopback gateway TCP port (or 0 if stopped).
func (h *Hub) GatewayPort() int {
	if h.gatewayServer != nil && h.gatewayServer.IsRunning() {
		return h.gatewayServer.BoundPort()
	}
	return 0
}

// UpdateConfig mutates, normalizes, persists config.json, and hot-applies all runtime changes.
func (h *Hub) UpdateConfig(fn func(*config.NodeConfig)) error {
	h.mu.Lock()
	oldCfg := *h.cfg
	wasStarted := h.started
	wasWorkerListening := h.workerListening
	hadWorkerErr := h.workerErr != ""
	fn(h.cfg)
	h.cfg.Normalize()
	if err := config.Save(h.dataDir, h.cfg); err != nil {
		h.mu.Unlock()
		return err
	}
	newCfg := *h.cfg
	newCfg.EnabledTools = append([]string{}, h.cfg.EnabledTools...)
	newCfg.CustomDirs = append([]string{}, h.cfg.CustomDirs...)
	newCfg.CustomSources = append([]config.CustomSource{}, h.cfg.CustomSources...)
	newCfg.ExcludedPaths = append([]string{}, h.cfg.ExcludedPaths...)
	newCfg.PairedNodes = append([]config.PairedNode{}, h.cfg.PairedNodes...)
	h.mu.Unlock()

	if newCfg.AllowLAN != oldCfg.AllowLAN {
		h.workerServer.SetAllowLAN(newCfg.AllowLAN)
		if h.udpResponder != nil {
			h.udpResponder.TriggerBroadcast()
		}
	}
	if newCfg.NodeName != "" && newCfg.NodeName != oldCfg.NodeName {
		if updated, err := protocol.UpdateNodeName(h.dataDir, newCfg.NodeName); err == nil {
			h.mu.Lock()
			h.identity = updated
			h.mu.Unlock()
			h.workerServer.SetIdentity(updated)
			h.client.SetIdentity(updated)
			if h.udpResponder != nil {
				h.udpResponder.TriggerBroadcast()
			}
		}
	}
	h.workerServer.SetRoleMode(newCfg.RoleMode)
	h.workerServer.SetRelayEnabled(newCfg.EffectiveRelayEnabled())
	h.scanner.ApplyConfig(&newCfg)
	h.mu.RLock()
	fw := h.fileWatcher
	uiVis := h.uiVisible
	h.mu.RUnlock()
	if fw != nil {
		fw.UpdateRoots(h.scanner.WatchedRoots())
	}
	if uiVis {
		h.updateHealthTickerLocked(uiVis && newCfg.IsMaster() && countEnabledPaired(newCfg.PairedNodes) > 0)
	}
	if h.memory != nil {
		h.memory.SetConfig(newCfg.Memory)
		if wasStarted && newCfg.Memory.Enabled {
			vaultChanged := newCfg.Memory.VaultPath != oldCfg.Memory.VaultPath
			hotChanged := newCfg.Memory.HotMaxLines != oldCfg.Memory.HotMaxLines
			skillChanged := vaultChanged ||
				newCfg.Memory.WikiSkillSource != oldCfg.Memory.WikiSkillSource ||
				newCfg.Memory.WikiSkillName != oldCfg.Memory.WikiSkillName ||
				newCfg.Memory.WikiSkillCustomPath != oldCfg.Memory.WikiSkillCustomPath
			if vaultChanged && memory.VaultExists(newCfg.Memory.VaultPath) {
				h.memory.ReindexAsync(true)
			} else if hotChanged || skillChanged {
				h.notify()
			}
		}
	}

	var applyErr error
	if wasStarted {
		roleChanged := newCfg.RoleMode != oldCfg.RoleMode
		gwChanged := newCfg.GatewayEnabled != oldCfg.GatewayEnabled || newCfg.GatewayPort != oldCfg.GatewayPort
		workerPortChanged := newCfg.Port != oldCfg.Port
		bindChanged := newCfg.BindInterface != oldCfg.BindInterface

		if bindChanged {
			freshIfaces := protocol.ListNetworkInterfacesFresh()
			freshTS := protocol.DetectTailscaleIPv4()
			h.mu.Lock()
			h.ifaces = freshIfaces
			h.tailscaleIP = freshTS
			h.mu.Unlock()
		}

		if roleChanged {
			applyErr = h.applyRuntimeServices(&newCfg)
		} else {
			wantWorker := newCfg.RoleMode == config.RoleNode || newCfg.RoleMode == config.RoleMultiMaster
			if wantWorker && (bindChanged && (wasWorkerListening || hadWorkerErr) || (workerPortChanged && wasWorkerListening)) {
				if err := h.RestartWorkerServer(); err != nil {
					applyErr = err
				}
			}
			if gwChanged {
				if newCfg.IsMaster() && newCfg.GatewayEnabled {
					h.StopGatewayServer(context.Background())
					if err := h.StartGatewayServer(); err != nil && applyErr == nil {
						applyErr = err
					}
				} else {
					h.StopGatewayServer(context.Background())
				}
			}
			if newCfg.AutoSyncIntervalMinutes != oldCfg.AutoSyncIntervalMinutes {
				if newCfg.IsMaster() && !h.disableAutoSync && newCfg.AutoSyncIntervalMinutes > 0 {
					h.schedulePeriodicSync(newCfg.AutoSyncIntervalMinutes)
				} else {
					h.stopPeriodicSync()
				}
			}
		}
		if h.udpResponder != nil && (roleChanged || newCfg.RelayRemoteSessions != oldCfg.RelayRemoteSessions) {
			h.udpResponder.TriggerBroadcast()
		}
	}

	if newCfg.BindInterface != oldCfg.BindInterface || newCfg.Port != oldCfg.Port {
		h.mu.RLock()
		code := h.activeCode
		h.mu.RUnlock()
		if code != "" {
			uri := h.buildPairingURI(code)
			h.mu.Lock()
			if h.activeCode == code {
				h.activeURI = uri
			}
			h.mu.Unlock()
		}
	}

	h.notify()
	return applyErr
}

// SetRoleMode switches between node, master, and multi_master modes.
func (h *Hub) SetRoleMode(role string) error {
	norm := config.NormalizeRoleMode(role)
	return h.UpdateConfig(func(c *config.NodeConfig) {
		c.RoleMode = norm
	})
}

// SetSyncMode switches between incremental_mirror and live_query_only modes.
func (h *Hub) SetSyncMode(mode string) error {
	norm := config.NormalizeSyncMode(mode)
	return h.UpdateConfig(func(c *config.NodeConfig) {
		c.SyncMode = norm
	})
}

// ToggleAutoStart installs or uninstalls OS background auto-start for prism-node.
func (h *Hub) ToggleAutoStart(enable bool) error {
	if enable {
		args := []string{"daemon", "--data-dir", h.dataDir}
		if _, err := service.InstallWithArgs("", args); err != nil {
			return err
		}
	} else {
		if _, err := service.Uninstall(); err != nil {
			return err
		}
	}
	h.mu.Lock()
	h.autoStartOn = enable
	h.mu.Unlock()
	h.notify()
	return nil
}

// BoundStatus returns the currently bound worker IP and interface name.
func (h *Hub) BoundStatus() (boundIP, bindInterface string) {
	h.mu.RLock()
	defer h.mu.RUnlock()
	if h.workerBoundIP == "" && h.workerBoundIface == "" {
		return "0.0.0.0", h.cfg.BindInterface
	}
	return h.workerBoundIP, h.workerBoundIface
}

// NetworkInterfaces returns cached IPv4 interfaces.
func (h *Hub) NetworkInterfaces() []protocol.NetworkInterfaceInfo {
	h.mu.RLock()
	defer h.mu.RUnlock()
	cp := make([]protocol.NetworkInterfaceInfo, len(h.ifaces))
	copy(cp, h.ifaces)
	return cp
}

func flClashUserspaceTailnet(bindIface string, ifaces []protocol.NetworkInterfaceInfo) (tailnetName string, relevant bool) {
	if target := strings.TrimSpace(bindIface); target != "" {
		for _, info := range ifaces {
			if strings.EqualFold(info.Name, target) {
				if info.IsUserspace && info.IsTailscale {
					return info.DisplayName, true
				}
				return "", false
			}
		}
		return "", false
	}

	var userspace *protocol.NetworkInterfaceInfo
	for i := range ifaces {
		info := &ifaces[i]
		if !info.IsTailscale || !info.IsUp || info.IsLinkLocal {
			continue
		}
		if !info.IsUserspace {
			// Native kernel Tailscale is active; no FlClash userspace inbound needed.
			return "", false
		}
		if userspace == nil {
			userspace = info
		}
	}
	if userspace != nil {
		return userspace.DisplayName, true
	}
	return "", false
}

// RefreshNetworkInterfaces refreshes detected network interfaces and Tailscale IP.
func (h *Hub) RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo {
	fresh := protocol.ListNetworkInterfacesFresh()
	ts := protocol.DetectTailscaleIPv4()
	h.mu.Lock()
	h.ifaces = fresh
	h.tailscaleIP = ts
	bindIface := h.cfg.BindInterface
	port := h.workerBoundPort
	if port == 0 {
		port = h.cfg.Port
	}
	h.mu.Unlock()
	if tailnetName, relevant := flClashUserspaceTailnet(bindIface, fresh); relevant {
		_ = protocol.CheckFlClashInboundPort(port, tailnetName, true)
	}
	h.notify()
	cp := make([]protocol.NetworkInterfaceInfo, len(fresh))
	copy(cp, fresh)
	return cp
}

// PollFlClashInboundChange checks whether FlClash's accepted.json has changed
// since the previous poll. Returns true when a change occurred and refreshes
// the cached inbound status.
func (h *Hub) PollFlClashInboundChange() bool {
	h.mu.RLock()
	bindIface := h.cfg.BindInterface
	port := h.workerBoundPort
	if port == 0 {
		port = h.cfg.Port
	}
	ifacesCopy := append([]protocol.NetworkInterfaceInfo(nil), h.ifaces...)
	h.mu.RUnlock()

	tailnetName, relevant := flClashUserspaceTailnet(bindIface, ifacesCopy)
	if !relevant {
		return false
	}

	path, mod, size, exists := protocol.FlClashAcceptedFingerprint()
	h.mu.Lock()
	if !h.flClashWatchInit {
		h.flClashWatchInit = true
		h.flClashLastPath = path
		h.flClashLastMod = mod
		h.flClashLastSize = size
		h.flClashLastExists = exists
		h.mu.Unlock()
		return false
	}
	if h.flClashLastPath == path && h.flClashLastMod == mod && h.flClashLastSize == size && h.flClashLastExists == exists {
		h.mu.Unlock()
		return false
	}
	h.flClashLastPath = path
	h.flClashLastMod = mod
	h.flClashLastSize = size
	h.flClashLastExists = exists
	h.mu.Unlock()

	_ = protocol.CheckFlClashInboundPort(port, tailnetName, true)
	return true
}

// NodeStates returns a snapshot map of paired node runtime states.
func (h *Hub) NodeStates() map[string]NodeRuntimeState {
	h.mu.RLock()
	defer h.mu.RUnlock()
	out := make(map[string]NodeRuntimeState, len(h.nodeStates))
	for k, v := range h.nodeStates {
		out[k] = v
	}
	return out
}

// StatusSnapshot returns a comprehensive runtime snapshot for UI / CLI / diagnostics.
func (h *Hub) StatusSnapshot() StatusSnapshot {
	cfg := h.Config()
	id := h.Identity()
	totalCount, _ := h.store.TotalSessionCount()
	countsByNode, _ := h.store.CountsByNode()
	localCount := countsByNode[id.NodeID]
	stats := h.workerServer.Stats()

	h.mu.RLock()
	workerRunning := h.workerListening
	workerPort := h.workerBoundPort
	if workerPort == 0 {
		workerPort = cfg.Port
	}
	workerErr := h.workerErr
	boundIP := h.workerBoundIP
	boundIface := h.workerBoundIface
	gwErr := h.gatewayErr
	tsIP := h.tailscaleIP
	autoStart := h.autoStartOn
	syncing := h.syncing
	lastSyncMs := h.lastSyncMs
	lastScanErr := h.lastScanErr
	ifacesCopy := append([]protocol.NetworkInterfaceInfo(nil), h.ifaces...)
	h.mu.RUnlock()

	var flClash *protocol.FlClashInboundStatus
	if tailnetName, relevant := flClashUserspaceTailnet(cfg.BindInterface, ifacesCopy); relevant {
		st := protocol.CheckFlClashInboundPort(workerPort, tailnetName, false)
		if st.Detected {
			flClash = &st
		}
	}

	gwRunning := h.gatewayServer != nil && h.gatewayServer.IsRunning()
	gwPort := cfg.GatewayPort
	if gwRunning {
		gwPort = h.gatewayServer.BoundPort()
	}

	dbPath := filepath.Join(h.dataDir, dbFileName)
	var dbSize int64
	if info, err := os.Stat(dbPath); err == nil {
		dbSize = info.Size()
	}

	return StatusSnapshot{
		RoleMode:          cfg.RoleMode,
		SyncMode:          cfg.SyncMode,
		WorkerRunning:     workerRunning,
		WorkerPort:        workerPort,
		WorkerErr:         workerErr,
		BoundIP:           boundIP,
		BindInterface:     boundIface,
		GatewayRunning:    gwRunning,
		GatewayPort:       gwPort,
		GatewayErr:        gwErr,
		RelayEnabled:      cfg.EffectiveRelayEnabled(),
		TailscaleIP:       tsIP,
		AutoStart:         autoStart,
		Stats:             stats,
		TotalSessionCount: totalCount,
		LocalSessionCount: localCount,
		PairedNodeCount:   len(cfg.PairedNodes),
		Syncing:           syncing,
		LastSyncMs:        lastSyncMs,
		LastScanErr:       lastScanErr,
		CLIInstalled:      h.IsCLIInstalled(),
		SkillInstalled:    h.IsSkillInstalled(),
		DatabasePath:      dbPath,
		DatabaseSizeBytes: dbSize,
		FlClashInbound:    flClash,
	}
}

// SessionsVersion returns a monotonically increasing version bumped on store writes.
func (h *Hub) SessionsVersion() uint64 {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.sessionsVersion
}

// IsScanning reports whether a local scan is currently running.
func (h *Hub) IsScanning() bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.scanning
}

// IsSyncing reports whether a remote sync is currently running.
func (h *Hub) IsSyncing() bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.syncing
}

// SyncLocal scans local AI tool directories incrementally and upserts changed sessions into hub.sqlite.
// Returns the number of newly inserted or updated sessions.
func (h *Hub) SyncLocal(ctx context.Context, forceFullRescan bool) (int, error) {
	h.scanMu.Lock()
	defer h.scanMu.Unlock()

	if ctx != nil && ctx.Err() != nil {
		return 0, ctx.Err()
	}

	h.mu.Lock()
	h.scanning = true
	h.mu.Unlock()
	h.notify()
	var lastErr error
	defer func() {
		h.mu.Lock()
		h.scanning = false
		h.lastLocalScanAt = time.Now()
		if lastErr != nil {
			h.lastScanErr = lastErr.Error()
		} else {
			h.lastScanErr = ""
		}
		h.mu.Unlock()
		h.notify()
	}()

	id := h.Identity()

	// Layer 1 fast-path: when watcher is active and initial scan completed, skip
	// disk walking if there are no dirty paths and last full reconcile was < 30 min ago.
	if !forceFullRescan {
		h.mu.RLock()
		fw := h.fileWatcher
		initDone := h.hasInitialScan
		lastRec := h.lastFullReconcileAt
		h.mu.RUnlock()
		if fw != nil && fw.IsActive() && initDone && time.Since(lastRec) < fullReconcileInterval {
			dirty := fw.DrainDirtyPaths()
			if len(dirty) == 0 {
				return 0, nil
			}
			changed, err := h.runIncrementalScanLocked(ctx, &id, dirty, false)
			if err != nil {
				lastErr = err
				return changed, err
			}
			return changed, nil
		}
	}

	if forceFullRescan {
		h.scanner.ClearCache()
		_ = h.store.ClearScanCursors()
	}
	changed, err := h.runIncrementalScanLocked(ctx, &id, nil, forceFullRescan)
	if err != nil {
		lastErr = err
		return changed, err
	}
	return changed, nil
}

func (h *Hub) runIncrementalScanLocked(ctx context.Context, id *protocol.NodeIdentity, dirtyPaths []string, forceFullRescan bool) (int, error) {
	if ctx != nil && ctx.Err() != nil {
		return 0, ctx.Err()
	}
	var existingCursors map[string]store.ScanCursor
	if !forceFullRescan {
		loaded, err := h.store.AllScanCursors()
		if err != nil {
			return 0, err
		}
		existingCursors = loaded
	}

	res := h.scanner.ScanIncremental(id, existingCursors, dirtyPaths, h.store, forceFullRescan)
	totalChanged := 0

	// Layer 3: apply JSONL tail-appends atomically.
	for _, ta := range res.TailAppends {
		if ctx != nil && ctx.Err() != nil {
			return totalChanged, ctx.Err()
		}
		if err := h.store.AppendSessionTurns(ta.GlobalID, ta.NewTurns, ta.Meta); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				continue
			}
			return totalChanged, err
		}
		totalChanged++
	}
	if totalChanged > 0 {
		h.bumpSessionsVersion()
	}

	// Layer 2: upsert single-pass parsed full sessions in chunks.
	if len(res.Sessions) > 0 {
		changed, err := h.upsertSessionsChunked(ctx, res.Sessions)
		if err != nil {
			return totalChanged, err
		}
		totalChanged += changed
	}

	// Persist updated cursors (including WAL mtime/size & inode).
	if len(res.UpdatedCursors) > 0 {
		if err := h.store.SaveScanCursors(res.UpdatedCursors); err != nil {
			return totalChanged, err
		}
	}

	if forceFullRescan && dirtyPaths == nil {
		keep := make(map[string]bool, len(res.Sessions))
		for _, s := range res.Sessions {
			keep[s.GlobalID] = true
		}
		if err := h.store.PruneSessions(keep, id.NodeID); err != nil {
			return totalChanged, err
		}
		h.bumpSessionsVersion()
	}

	if dirtyPaths == nil {
		h.mu.Lock()
		h.hasInitialScan = true
		h.lastFullReconcileAt = time.Now()
		h.mu.Unlock()
	}
	return totalChanged, nil
}

func (h *Hub) upsertSessionsChunked(ctx context.Context, sessions []protocol.CanonicalSession) (int, error) {
	totalChanged := 0
	for start := 0; start < len(sessions); start += syncUpsertChunkSize {
		if ctx != nil && ctx.Err() != nil {
			return totalChanged, ctx.Err()
		}
		end := start + syncUpsertChunkSize
		if end > len(sessions) {
			end = len(sessions)
		}
		changed, err := h.store.UpsertSessions(sessions[start:end], "")
		if err != nil {
			return totalChanged, err
		}
		if changed > 0 {
			totalChanged += changed
			h.bumpSessionsVersion()
		}
	}
	return totalChanged, nil
}

// ScanAsync runs SyncLocal in a background goroutine and frees transient scan memory.
func (h *Hub) ScanAsync(forceFullRescan bool) {
	go func() {
		if _, err := h.SyncLocal(context.Background(), forceFullRescan); err != nil {
			fmt.Fprintf(os.Stderr, "prism-node local scan error: %v\n", err)
		}
		debug.FreeOSMemory()
	}()
}

func (h *Hub) bumpSessionsVersion() {
	h.mu.Lock()
	h.sessionsVersion++
	h.mu.Unlock()
	h.notify()
}

// SyncAllNodes refreshes local sessions and synchronizes all enabled paired remote peers.
// When quickFlush is true, enforces a bounded 1.5s concurrent flush budget.
func (h *Hub) SyncAllNodes(ctx context.Context, quickFlush bool, forceFullRescan bool) (int, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	// Cancel any pending startup silent sync because an explicit sync is running now.
	h.cancelStartupSilentSync(true)
	cfg := h.Config()
	if !quickFlush {
		h.mu.Lock()
		h.syncing = true
		h.mu.Unlock()
		h.notify()
		defer func() {
			h.mu.Lock()
			h.syncing = false
			h.mu.Unlock()
			h.notify()
		}()
	}

	totalSynced := 0
	if localChanged, err := h.SyncLocal(ctx, forceFullRescan); err == nil {
		totalSynced += localChanged
	}

	// Only Master and Multi-Master nodes pull from paired remote peers.
	if !cfg.IsMaster() {
		if !quickFlush {
			h.mu.Lock()
			h.lastSyncMs = time.Now().UnixMilli()
			h.mu.Unlock()
		}
		return totalSynced, nil
	}

	var enabledNodes []config.PairedNode
	for _, n := range cfg.PairedNodes {
		if n.Enabled {
			enabledNodes = append(enabledNodes, n)
		}
	}
	if len(enabledNodes) == 0 {
		if !quickFlush {
			h.mu.Lock()
			h.lastSyncMs = time.Now().UnixMilli()
			h.mu.Unlock()
		}
		return totalSynced, nil
	}

	if cfg.SyncMode == config.SyncLiveQueryOnly {
		h.CheckNodesHealth(ctx, quickFlush)
		return totalSynced, nil
	}

	// Decouple quickFlush from SyncNode lifecycle: kick off background sync under h.bgCtx
	// and wait at most quickFlushBudget for early completion without cancelling slow peers
	// or mislabeling them offline.
	if quickFlush {
		h.mu.RLock()
		bgCtx := h.bgCtx
		h.mu.RUnlock()
		if bgCtx == nil {
			bgCtx = context.Background()
		}
		doneCh := make(chan int, len(enabledNodes))
		for _, node := range enabledNodes {
			n := node
			h.mu.Lock()
			if h.bgCtx != nil {
				h.bgWG.Add(1)
				h.mu.Unlock()
				go func() {
					defer h.bgWG.Done()
					fetched, _ := h.SyncNode(bgCtx, n.NodeID)
					doneCh <- fetched
				}()
			} else {
				h.mu.Unlock()
				go func() {
					fetched, _ := h.SyncNode(bgCtx, n.NodeID)
					doneCh <- fetched
				}()
			}
		}
		timer := time.NewTimer(quickFlushBudget)
		defer timer.Stop()
		completed := 0
		for completed < len(enabledNodes) {
			select {
			case n := <-doneCh:
				totalSynced += n
				completed++
			case <-timer.C:
				return totalSynced, nil
			case <-ctx.Done():
				return totalSynced, nil
			}
		}
		return totalSynced, nil
	}

	var mu sync.Mutex
	var wg sync.WaitGroup
	var firstErr error
	for _, node := range enabledNodes {
		n := node
		wg.Add(1)
		go func() {
			defer wg.Done()
			fetched, err := h.SyncNode(ctx, n.NodeID)
			mu.Lock()
			totalSynced += fetched
			if err != nil && firstErr == nil {
				firstErr = err
			}
			mu.Unlock()
		}()
	}
	wg.Wait()

	h.mu.Lock()
	h.lastSyncMs = time.Now().UnixMilli()
	h.mu.Unlock()
	h.notify()
	return totalSynced, firstErr
}

type adaptiveBudget struct {
	maxBytes int
	limit    int
	maxLimit int
	minBytes int
	maxCap   int
}

func newAdaptiveBudget() *adaptiveBudget {
	return &adaptiveBudget{
		maxBytes: protocol.DefaultBatchMaxBytes,
		limit:    batchMaxItems,
		maxLimit: batchMaxItems,
		minBytes: protocol.MinBatchMaxBytes,
		maxCap:   protocol.MaxBatchMaxBytes,
	}
}

func (a *adaptiveBudget) onSuccess(elapsed time.Duration) {
	if elapsed < 1500*time.Millisecond {
		nextBytes := a.maxBytes + 32*1024
		if nextBytes > a.maxCap {
			nextBytes = a.maxCap
		}
		a.maxBytes = nextBytes
		if a.limit < a.maxLimit {
			a.limit += 2
			if a.limit > a.maxLimit {
				a.limit = a.maxLimit
			}
		}
	} else if elapsed > 6*time.Second {
		a.backoff()
	}
}

func (a *adaptiveBudget) backoff() {
	nextBytes := a.maxBytes / 2
	if nextBytes < a.minBytes {
		nextBytes = a.minBytes
	}
	a.maxBytes = nextBytes
	nextLimit := a.limit / 2
	if nextLimit < 1 {
		nextLimit = 1
	}
	a.limit = nextLimit
}

func isTransientSyncError(err error) bool {
	if err == nil {
		return false
	}
	var httpErr *protocol.HTTPError
	if errors.As(err, &httpErr) {
		switch httpErr.StatusCode {
		case http.StatusBadGateway, http.StatusServiceUnavailable, http.StatusGatewayTimeout, http.StatusTooManyRequests:
			return true
		default:
			return false
		}
	}
	if errors.Is(err, context.Canceled) {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	msg := strings.ToLower(err.Error())
	for _, tok := range []string{"timeout", "eof", "reset", "broken pipe", "temporary", "closed network"} {
		if strings.Contains(msg, tok) {
			return true
		}
	}
	return false
}

var retryBackoffs = []time.Duration{
	350 * time.Millisecond,
	1000 * time.Millisecond,
	2500 * time.Millisecond,
}

func runWithRetry[T any](ctx context.Context, budget *adaptiveBudget, fn func(attemptCtx context.Context, limit int, maxBytes int) (T, error)) (T, error) {
	var zero T
	var lastErr error
	for attempt := 0; attempt <= retryMaxAttempts; attempt++ {
		if ctx.Err() != nil {
			return zero, ctx.Err()
		}
		curLimit := batchMaxItems
		curMaxBytes := protocol.DefaultBatchMaxBytes
		if budget != nil {
			curLimit = budget.limit
			curMaxBytes = budget.maxBytes
		}
		attemptCtx, cancel := context.WithTimeout(ctx, perRequestTimeout)
		start := time.Now()
		res, err := fn(attemptCtx, curLimit, curMaxBytes)
		elapsed := time.Since(start)
		cancel()
		if err == nil {
			if budget != nil {
				budget.onSuccess(elapsed)
			}
			return res, nil
		}
		lastErr = err
		if attempt >= retryMaxAttempts || !isTransientSyncError(err) || ctx.Err() != nil {
			return zero, err
		}
		if budget != nil {
			budget.backoff()
		}
		wait := retryBackoffs[attempt]
		jitter := time.Duration(rand.Int63n(int64(wait/4) + 1))
		timer := time.NewTimer(wait + jitter)
		select {
		case <-ctx.Done():
			timer.Stop()
			return zero, ctx.Err()
		case <-timer.C:
		}
	}
	return zero, lastErr
}

// SyncNode pulls all sessions from a paired peer using two-phase progressive sync:
//   - Phase 1: lightweight 2D-cursor summary stream (`mode=summary&cursor_v2=1`), uncapped pages
//   - Phase 2: newest-first byte-budgeted batch turn hydration (`POST /v1/sessions/batch`)
//     with per-session turn-level resume and AIMD backoff.
//
// Automatically stays compatible with legacy v1 peers that return full turns on /v1/sessions/changes
// or lack /v1/sessions/batch.
func (h *Hub) SyncNode(ctx context.Context, nodeID string) (totalUpserted int, retErr error) {
	if ctx == nil {
		ctx = context.Background()
	}
	h.nodeSyncMu.Lock()
	if existing, ok := h.nodeSyncInFlight[nodeID]; ok {
		h.nodeSyncMu.Unlock()
		select {
		case <-existing.done:
			return existing.count, existing.err
		case <-ctx.Done():
			return 0, ctx.Err()
		}
	}
	call := &nodeSyncCall{done: make(chan struct{})}
	h.nodeSyncInFlight[nodeID] = call
	h.nodeSyncMu.Unlock()
	defer func() {
		call.count = totalUpserted
		call.err = retErr
		h.nodeSyncMu.Lock()
		delete(h.nodeSyncInFlight, nodeID)
		close(call.done)
		h.nodeSyncMu.Unlock()
	}()

	cfg := h.Config()
	var target *config.PairedNode
	for i := range cfg.PairedNodes {
		if cfg.PairedNodes[i].NodeID == nodeID {
			cp := cfg.PairedNodes[i]
			target = &cp
			break
		}
	}
	if target == nil {
		return 0, fmt.Errorf("paired node not found: %s", nodeID)
	}

	h.setNodeState(nodeID, NodeRuntimeState{
		Online:    h.nodeStates[nodeID].Online,
		Syncing:   true,
		SyncPhase: "summaries",
	})

	selfID := h.Identity().NodeID
	includeRemote := target.RelayEnabled || target.RoleMode == config.RoleMultiMaster
	cursorMs := target.LastCursorMs
	cursorID := target.LastCursorID
	if storedCur, found, err := h.store.GetNodeCursor(nodeID); err == nil && found {
		if storedCur.LastCursorMs > cursorMs || (storedCur.LastCursorMs == cursorMs && storedCur.LastCursorID > cursorID) {
			cursorMs = storedCur.LastCursorMs
			cursorID = storedCur.LastCursorID
		}
	}

	persistCursor := func(curMs int64, curID string, nowMs int64) {
		countsByNode, _ := h.store.CountsByNode()
		cachedCount := countsByNode[nodeID]
		_ = h.store.SaveNodeCursor(store.NodeCursor{
			NodeID:             nodeID,
			LastCursorMs:       curMs,
			LastCursorID:       curID,
			LastSyncedAtMs:     nowMs,
			CachedSessionCount: cachedCount,
		})
		h.mu.Lock()
		for i := range h.cfg.PairedNodes {
			if h.cfg.PairedNodes[i].NodeID == nodeID {
				h.cfg.PairedNodes[i].LastCursorMs = curMs
				h.cfg.PairedNodes[i].LastCursorID = curID
				h.cfg.PairedNodes[i].LastSyncedAtMs = nowMs
				h.cfg.PairedNodes[i].CachedSessionCount = cachedCount
				_ = config.Save(h.dataDir, h.cfg)
				h.lastSyncMs = nowMs
				break
			}
		}
		h.mu.Unlock()
	}

	summaryBudget := newAdaptiveBudget()
	// Start conservatively with limit=20 so first probe is safe against legacy v1 peers.
	summaryBudget.limit = 20
	summaryBudget.maxLimit = 20
	summaryBudget.maxBytes = summaryMaxBytes

	// Phase 1: Lightweight summary catalog catch-up (no hard 20-page cap).
	syncedSummaries := 0
	for {
		if ctx.Err() != nil {
			h.recordNodeFailure(nodeID, ctx.Err().Error(), time.Now().UnixMilli())
			return totalUpserted, ctx.Err()
		}

		page, err := runWithRetry(ctx, summaryBudget, func(attemptCtx context.Context, curLimit int, curMaxBytes int) (*protocol.ChangesResponse, error) {
			return h.client.FetchChangesV2(attemptCtx, target.HostPort, protocol.FetchChangesOptions{
				SinceMs:       cursorMs,
				AfterID:       cursorID,
				Limit:         curLimit,
				MaxBytes:      curMaxBytes,
				SummaryOnly:   true,
				CursorV2:      true,
				IncludeRemote: includeRemote,
				ExcludeNode:   selfID,
			})
		})
		if err != nil {
			h.recordNodeFailure(nodeID, err.Error(), time.Now().UnixMilli())
			return totalUpserted, err
		}
		if page.SummaryOnly && summaryBudget.maxLimit < 150 {
			summaryBudget.maxLimit = 150
			if summaryBudget.limit < summaryPageLimit {
				summaryBudget.limit = summaryPageLimit
			}
		}

		pageChanged := 0
		if len(page.Sessions) > 0 {
			batch := make([]protocol.CanonicalSession, 0, len(page.Sessions))
			for _, sess := range page.Sessions {
				// Defensive check: never overwrite our own locally authored sessions from a remote relay.
				if sess.NodeID == selfID {
					continue
				}
				if cfg.RedactSecrets {
					sess = SanitizeSession(sess, true)
				}
				batch = append(batch, sess)
			}
			if len(batch) > 0 {
				var uerr error
				if page.SummaryOnly {
					pageChanged, uerr = h.store.UpsertSessionSummaries(batch, target.NodeID)
				} else {
					// Legacy v1 peer returned full sessions with turns.
					pageChanged, uerr = h.store.UpsertSessions(batch, target.NodeID)
				}
				if uerr != nil {
					h.setNodeState(nodeID, NodeRuntimeState{
						Online:        true,
						Syncing:       false,
						LastError:     uerr.Error(),
						LastCheckedMs: time.Now().UnixMilli(),
					})
					return totalUpserted, uerr
				}
				totalUpserted += pageChanged
				syncedSummaries += len(batch)
			}
		}

		prevMs := cursorMs
		prevID := cursorID
		nextMs := page.NextCursorMs
		nextID := page.NextCursorID
		if !page.SummaryOnly && nextID == "" && len(page.Sessions) > 0 {
			last := page.Sessions[len(page.Sessions)-1]
			if nextMs <= 0 {
				nextMs = last.UpdatedAtMs
			}
			nextID = last.GlobalID
		}
		advanced := nextMs > prevMs || (nextMs == prevMs && nextID > prevID)
		if advanced {
			cursorMs = nextMs
			cursorID = nextID
			persistCursor(cursorMs, cursorID, time.Now().UnixMilli())
		}
		if pageChanged > 0 {
			h.bumpSessionsVersion()
		}
		h.setNodeState(nodeID, NodeRuntimeState{
			Online:      true,
			Syncing:     true,
			SyncPhase:   "summaries",
			SyncedCount: syncedSummaries,
		})
		if !page.HasMore || len(page.Sessions) == 0 || !advanced {
			break
		}
	}

	// Phase 2: Newest-first byte-budgeted turn hydration with per-session resume.
	turnBudget := newAdaptiveBudget()
	batchSupported := true
	for {
		if ctx.Err() != nil {
			h.recordNodeFailure(nodeID, ctx.Err().Error(), time.Now().UnixMilli())
			return totalUpserted, ctx.Err()
		}
		pending, err := h.store.PendingTurnHydrations(nodeID, turnBudget.limit)
		if err != nil {
			h.recordNodeFailure(nodeID, err.Error(), time.Now().UnixMilli())
			return totalUpserted, err
		}
		if len(pending) == 0 {
			break
		}
		remaining := h.store.CountPendingTurnHydrations(nodeID)
		h.setNodeState(nodeID, NodeRuntimeState{
			Online:       true,
			Syncing:      true,
			SyncPhase:    "turns",
			SyncedCount:  syncedSummaries,
			PendingTurns: remaining,
		})

		if !batchSupported {
			// Fallback for legacy v1 peers lacking POST /v1/sessions/batch.
			item := pending[0]
			det, derr := runWithRetry(ctx, turnBudget, func(attemptCtx context.Context, _ int, _ int) (*protocol.CanonicalSession, error) {
				return h.client.FetchDetail(attemptCtx, target.HostPort, item.GlobalID)
			})
			if derr != nil {
				var httpErr *protocol.HTTPError
				if errors.As(derr, &httpErr) && httpErr.StatusCode == http.StatusNotFound {
					_, _ = h.store.ApplyHydratedTurns(protocol.BatchTurnsResponse{MissingIDs: []string{item.GlobalID}}, nil, target.NodeID, nil)
					continue
				}
				h.recordNodeFailure(nodeID, derr.Error(), time.Now().UnixMilli())
				return totalUpserted, derr
			}
			reqMap := map[string]*int{item.GlobalID: nil}
			var sanitizeFn func(protocol.CanonicalSession) protocol.CanonicalSession
			if cfg.RedactSecrets {
				sanitizeFn = func(s protocol.CanonicalSession) protocol.CanonicalSession { return SanitizeSession(s, true) }
			}
			if done, uerr := h.store.ApplyHydratedTurns(protocol.BatchTurnsResponse{Sessions: []protocol.CanonicalSession{*det}}, reqMap, target.NodeID, sanitizeFn); uerr == nil && done > 0 {
				totalUpserted += done
				h.bumpSessionsVersion()
			}
			continue
		}

		items := make([]protocol.BatchTurnItem, 0, len(pending))
		reqMap := make(map[string]*int, len(pending))
		for _, p := range pending {
			var afterPtr *int
			if p.TurnsCursor >= 0 && p.TurnsTargetMs == p.UpdatedAtMs {
				v := p.TurnsCursor
				afterPtr = &v
			}
			items = append(items, protocol.BatchTurnItem{ID: p.GlobalID, AfterTurn: afterPtr})
			reqMap[p.GlobalID] = afterPtr
		}

		batchResp, berr := runWithRetry(ctx, turnBudget, func(attemptCtx context.Context, curLimit int, curMaxBytes int) (*protocol.BatchTurnsResponse, error) {
			sliceLen := curLimit
			if sliceLen < 1 {
				sliceLen = 1
			}
			if sliceLen > len(items) {
				sliceLen = len(items)
			}
			return h.client.FetchBatchTurns(attemptCtx, target.HostPort, protocol.BatchTurnsRequest{
				Items:    items[:sliceLen],
				MaxBytes: curMaxBytes,
			})
		})
		if berr != nil {
			var httpErr *protocol.HTTPError
			if errors.As(berr, &httpErr) && (httpErr.StatusCode == http.StatusNotFound || httpErr.StatusCode == http.StatusMethodNotAllowed) {
				batchSupported = false
				continue
			}
			h.recordNodeFailure(nodeID, berr.Error(), time.Now().UnixMilli())
			return totalUpserted, berr
		}

		var sanitizeFn func(protocol.CanonicalSession) protocol.CanonicalSession
		if cfg.RedactSecrets {
			sanitizeFn = func(s protocol.CanonicalSession) protocol.CanonicalSession { return SanitizeSession(s, true) }
		}
		completed, uerr := h.store.ApplyHydratedTurns(*batchResp, reqMap, target.NodeID, sanitizeFn)
		if uerr != nil {
			h.setNodeState(nodeID, NodeRuntimeState{
				Online:        true,
				Syncing:       false,
				LastError:     uerr.Error(),
				LastCheckedMs: time.Now().UnixMilli(),
			})
			return totalUpserted, uerr
		}
		if completed > 0 {
			totalUpserted += completed
			h.bumpSessionsVersion()
		}
		// Safety guard: avoid looping if server returned neither sessions nor missing IDs.
		if len(batchResp.Sessions) == 0 && len(batchResp.MissingIDs) == 0 {
			break
		}
	}

	nowMs := time.Now().UnixMilli()
	persistCursor(cursorMs, cursorID, nowMs)

	h.setNodeState(nodeID, NodeRuntimeState{
		Online:              true,
		Syncing:             false,
		SyncPhase:           "",
		SyncedCount:         syncedSummaries,
		PendingTurns:        0,
		LastError:           "",
		LastCheckedMs:       nowMs,
		ConsecutiveFailures: 0,
	})
	return totalUpserted, nil
}

func (h *Hub) triggerNodeSyncAsync(nodeID string) {
	h.mu.Lock()
	if h.bgCancel == nil || h.bgCtx == nil {
		h.mu.Unlock()
		return
	}
	syncCtx := h.bgCtx
	h.bgWG.Add(1)
	h.mu.Unlock()
	go func() {
		defer h.bgWG.Done()
		_, _ = h.SyncNode(syncCtx, nodeID)
	}()
}

func (h *Hub) setNodeState(nodeID string, state NodeRuntimeState) {
	h.mu.Lock()
	h.nodeStates[nodeID] = state
	h.mu.Unlock()
	h.notify()
}

func (h *Hub) recordNodeFailure(nodeID, errMsg string, nowMs int64) {
	h.mu.Lock()
	prev := h.nodeStates[nodeID]
	h.nodeStates[nodeID] = NodeRuntimeState{
		Online:              false,
		Syncing:             false,
		LastError:           errMsg,
		LastCheckedMs:       nowMs,
		ConsecutiveFailures: prev.ConsecutiveFailures + 1,
	}
	h.mu.Unlock()
	h.notify()
}

func countEnabledPaired(nodes []config.PairedNode) int {
	n := 0
	for _, node := range nodes {
		if node.Enabled {
			n++
		}
	}
	return n
}

func (h *Hub) startFileWatcher() {
	h.mu.Lock()
	if h.fileWatcher != nil {
		h.mu.Unlock()
		return
	}
	fw := adapters.NewFileWatcher(1500*time.Millisecond, func(dirty []string) {
		h.syncDirtyPaths(dirty)
	})
	h.fileWatcher = fw
	h.mu.Unlock()
	_ = fw.Start(h.scanner.WatchedRoots())
}

func (h *Hub) syncDirtyPaths(dirty []string) {
	if len(dirty) == 0 {
		return
	}
	h.scanMu.Lock()
	defer h.scanMu.Unlock()

	h.mu.Lock()
	started := h.started
	if !started {
		h.mu.Unlock()
		return
	}
	h.scanning = true
	h.mu.Unlock()
	h.notify()

	var lastErr error
	defer func() {
		h.mu.Lock()
		h.scanning = false
		h.lastLocalScanAt = time.Now()
		if lastErr != nil {
			h.lastScanErr = lastErr.Error()
		} else {
			h.lastScanErr = ""
		}
		h.mu.Unlock()
		h.notify()
	}()

	id := h.Identity()
	if _, err := h.runIncrementalScanLocked(context.Background(), &id, dirty, false); err != nil {
		lastErr = err
	}
}

func (h *Hub) cancelStartupSilentSync(markManual bool) {
	h.mu.Lock()
	if markManual {
		h.manualSyncRan = true
	}
	cancel := h.startupSyncCancel
	h.startupSyncCancel = nil
	h.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (h *Hub) scheduleStartupSilentSync() {
	h.mu.Lock()
	if h.manualSyncRan {
		h.mu.Unlock()
		return
	}
	if h.startupSyncCancel != nil {
		h.startupSyncCancel()
	}
	ctx, cancel := context.WithCancel(context.Background())
	h.startupSyncCancel = cancel
	delay := startupSilentSyncDelay
	offlineSkip := startupOfflineSkipWindow
	h.mu.Unlock()

	go func() {
		timer := time.NewTimer(delay)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
		}

		h.mu.Lock()
		if !h.started || h.manualSyncRan {
			h.startupSyncCancel = nil
			h.mu.Unlock()
			return
		}
		cfg := *h.cfg
		cfg.PairedNodes = append([]config.PairedNode{}, h.cfg.PairedNodes...)
		states := make(map[string]NodeRuntimeState, len(h.nodeStates))
		for k, v := range h.nodeStates {
			states[k] = v
		}
		h.mu.Unlock()

		if !cfg.IsMaster() || cfg.SyncMode != config.SyncIncrementalMirror {
			h.mu.Lock()
			h.startupSyncCancel = nil
			h.mu.Unlock()
			return
		}

		now := time.Now()
		var targets []config.PairedNode
		for _, n := range cfg.PairedNodes {
			if !n.Enabled {
				continue
			}
			st := states[n.NodeID]
			if st.LastCheckedMs > 0 && !st.Online && now.Sub(time.UnixMilli(st.LastCheckedMs)) < offlineSkip {
				// Skip nodes confirmed offline within the last 10s.
				continue
			}
			targets = append(targets, n)
		}

		if len(targets) > 0 {
			var wg sync.WaitGroup
			for _, n := range targets {
				node := n
				wg.Add(1)
				go func() {
					defer wg.Done()
					_, _ = h.SyncNode(ctx, node.NodeID)
				}()
			}
			wg.Wait()
		}

		h.mu.Lock()
		h.startupSyncCancel = nil
		h.mu.Unlock()
	}()
}

// SetUIVisible toggles visibility-driven 60s health polling.
// When visible and configured as master/multi_master with enabled paired nodes,
// runs a 60s ticker respecting backoff and staleness; when hidden, stops the ticker.
func (h *Hub) SetUIVisible(visible bool) {
	cfg := h.Config()
	h.mu.Lock()
	h.uiVisible = visible
	h.mu.Unlock()
	shouldPoll := visible && cfg.IsMaster() && countEnabledPaired(cfg.PairedNodes) > 0
	h.updateHealthTickerLocked(shouldPoll)
}

func (h *Hub) updateHealthTickerLocked(enable bool) {
	h.mu.Lock()
	oldCancel := h.healthPollCancel
	h.healthPollCancel = nil
	if !enable {
		h.mu.Unlock()
		if oldCancel != nil {
			oldCancel()
		}
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	h.healthPollCancel = cancel
	interval := healthPollInterval
	h.mu.Unlock()

	if oldCancel != nil {
		oldCancel()
	}
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				h.CheckNodesHealthIfStale(ctx, interval, false)
			}
		}
	}()
}

// CheckNodesHealthIfStale probes enabled paired peers with:
//   - single-flight coalescing across concurrent callers
//   - per-probe 3s timeout (healthCheckTimeout)
//   - minAge staleness skip per node
//   - 5-min backoff after 3 consecutive failures unless forceBypassBackoff is true
func (h *Hub) CheckNodesHealthIfStale(ctx context.Context, minAge time.Duration, forceBypassBackoff bool) {
	if ctx == nil {
		ctx = context.Background()
	}
	h.healthMu.Lock()
	if h.healthInFlight {
		waitCh := h.healthWaitCh
		h.healthMu.Unlock()
		if waitCh != nil {
			select {
			case <-waitCh:
			case <-ctx.Done():
			}
		}
		return
	}
	h.healthInFlight = true
	doneCh := make(chan struct{})
	h.healthWaitCh = doneCh
	h.healthMu.Unlock()

	defer func() {
		h.healthMu.Lock()
		h.healthInFlight = false
		h.healthWaitCh = nil
		close(doneCh)
		h.healthMu.Unlock()
	}()

	h.probeNodesHealth(ctx, false, minAge, forceBypassBackoff)
}

// CheckNodesHealth probes /v1/health on all enabled paired peers concurrently and
// refreshes their advertised role_mode and relay_enabled flags.
func (h *Hub) CheckNodesHealth(ctx context.Context, quickBudget bool) {
	if ctx == nil {
		ctx = context.Background()
	}
	h.probeNodesHealth(ctx, quickBudget, 0, true)
}

func (h *Hub) probeNodesHealth(ctx context.Context, quickBudget bool, minAge time.Duration, forceBypassBackoff bool) {
	cfg := h.Config()
	now := time.Now()
	h.mu.RLock()
	states := make(map[string]NodeRuntimeState, len(h.nodeStates))
	for k, v := range h.nodeStates {
		states[k] = v
	}
	h.mu.RUnlock()

	var nodes []config.PairedNode
	for _, n := range cfg.PairedNodes {
		if !n.Enabled {
			continue
		}
		st := states[n.NodeID]
		if st.LastCheckedMs > 0 {
			age := now.Sub(time.UnixMilli(st.LastCheckedMs))
			if minAge > 0 && age < minAge {
				continue
			}
			if !forceBypassBackoff && st.ConsecutiveFailures >= healthBackoffThreshold && age < healthBackoffDuration {
				continue
			}
		}
		nodes = append(nodes, n)
	}
	if len(nodes) == 0 {
		return
	}

	probeTimeout := healthCheckTimeout
	if quickBudget && quickFlushBudget < probeTimeout {
		probeTimeout = quickFlushBudget
	}

	var wg sync.WaitGroup
	for _, node := range nodes {
		n := node
		wg.Add(1)
		go func() {
			defer wg.Done()
			probeCtx, cancel := context.WithTimeout(ctx, probeTimeout)
			defer cancel()
			health, err := h.client.CheckHealth(probeCtx, n.HostPort)
			nowMs := time.Now().UnixMilli()
			if err != nil {
				h.recordNodeFailure(n.NodeID, err.Error(), nowMs)
				return
			}
			// Update peer role/relay metadata if it changed.
			resetStoreCursor := false
			var lastSyncedAt int64
			var cachedCount int
			h.mu.Lock()
			changed := false
			for i := range h.cfg.PairedNodes {
				if h.cfg.PairedNodes[i].NodeID == n.NodeID {
					if health.RoleMode != "" && h.cfg.PairedNodes[i].RoleMode != health.RoleMode {
						h.cfg.PairedNodes[i].RoleMode = health.RoleMode
						changed = true
					}
					if h.cfg.PairedNodes[i].RelayEnabled != health.RelayEnabled {
						// Reset cursor if peer newly enabled relay so synced_at_ms catches up cleanly.
						if health.RelayEnabled && !h.cfg.PairedNodes[i].RelayEnabled {
							h.cfg.PairedNodes[i].LastCursorMs = 0
							resetStoreCursor = true
							lastSyncedAt = h.cfg.PairedNodes[i].LastSyncedAtMs
							cachedCount = h.cfg.PairedNodes[i].CachedSessionCount
						}
						h.cfg.PairedNodes[i].RelayEnabled = health.RelayEnabled
						changed = true
					}
					break
				}
			}
			if changed {
				_ = config.Save(h.dataDir, h.cfg)
			}
			h.lastSyncMs = nowMs
			h.mu.Unlock()

			if resetStoreCursor {
				_ = h.store.SaveNodeCursor(store.NodeCursor{
					NodeID:             n.NodeID,
					LastCursorMs:       0,
					LastSyncedAtMs:     lastSyncedAt,
					CachedSessionCount: cachedCount,
				})
			}

			h.setNodeState(n.NodeID, NodeRuntimeState{
				Online:              true,
				Syncing:             false,
				LastError:           "",
				LastCheckedMs:       nowMs,
				ConsecutiveFailures: 0,
			})
		}()
	}
	wg.Wait()
}

// LiveRemoteSearch concurrently queries /v1/sessions/search across remote peers within a 1.5s budget.
func (h *Hub) LiveRemoteSearch(ctx context.Context, nodes []config.PairedNode, query string, tools []string, project string, days int, limit int) []protocol.CanonicalSession {
	if len(nodes) == 0 {
		return nil
	}
	if ctx == nil {
		ctx = context.Background()
	}
	runCtx, cancel := context.WithTimeout(ctx, quickFlushBudget)
	defer cancel()

	var mu sync.Mutex
	var collected []protocol.CanonicalSession
	var wg sync.WaitGroup
	projLower := strings.ToLower(strings.TrimSpace(project))

	for _, node := range nodes {
		n := node
		wg.Add(1)
		go func() {
			defer wg.Done()
			resp, err := h.client.SearchRemote(runCtx, n.HostPort, query, tools, days, limit)
			nowMs := time.Now().UnixMilli()
			if err != nil {
				h.recordNodeFailure(n.NodeID, err.Error(), nowMs)
				return
			}
			h.setNodeState(n.NodeID, NodeRuntimeState{
				Online:        true,
				Syncing:       false,
				LastError:     "",
				LastCheckedMs: nowMs,
			})
			mu.Lock()
			for _, sess := range resp.Sessions {
				if projLower != "" &&
					!strings.EqualFold(sess.ProjectName, project) &&
					!strings.Contains(strings.ToLower(sess.ProjectPath), projLower) {
					continue
				}
				collected = append(collected, sess)
			}
			mu.Unlock()
		}()
	}
	wg.Wait()
	return collected
}

// LiveRemoteDetail fetches full session turns on demand from the owning remote peer.
func (h *Hub) LiveRemoteDetail(ctx context.Context, globalID string) (*protocol.CanonicalSession, bool) {
	if ctx == nil {
		ctx = context.Background()
	}
	cfg := h.Config()
	for _, node := range cfg.PairedNodes {
		if !node.Enabled {
			continue
		}
		if strings.HasPrefix(globalID, node.NodeID+":") {
			sess, err := h.client.FetchDetail(ctx, node.HostPort, globalID)
			if err == nil && sess != nil {
				return sess, true
			}
		}
	}
	// Fallback: try enabled peers with relay enabled when globalID belongs to a transitive node.
	for _, node := range cfg.PairedNodes {
		if !node.Enabled || (!node.RelayEnabled && node.RoleMode != config.RoleMultiMaster) {
			continue
		}
		sess, err := h.client.FetchDetail(ctx, node.HostPort, globalID)
		if err == nil && sess != nil {
			return sess, true
		}
	}
	return nil, false
}

// PairByURI pairs with a remote node using a pairing URI or host[:port] + 6-digit code.
func (h *Hub) PairByURI(ctx context.Context, uriOrHostPort, code string) (*config.PairedNode, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	info, err := h.client.PairNode(ctx, uriOrHostPort, code)
	if err != nil {
		return nil, err
	}
	if info.NodeID == h.Identity().NodeID {
		return nil, errors.New("cannot pair node with itself")
	}

	paired := config.PairedNode{
		NodeID:          info.NodeID,
		NodeName:        info.NodeName,
		Platform:        info.Platform,
		HostPort:        info.HostPort,
		PublicKeyBase64: info.PublicKeyBase64,
		Fingerprint:     info.Fingerprint,
		Enabled:         true,
		RoleMode:        info.RoleMode,
		RelayEnabled:    info.RelayEnabled,
	}

	if err := h.UpdateConfig(func(c *config.NodeConfig) {
		filtered := make([]config.PairedNode, 0, len(c.PairedNodes)+1)
		for _, existing := range c.PairedNodes {
			if existing.NodeID != paired.NodeID {
				filtered = append(filtered, existing)
			}
		}
		filtered = append(filtered, paired)
		c.PairedNodes = filtered
	}); err != nil {
		return nil, err
	}

	shouldAutoSync := h.Config().SyncMode == config.SyncIncrementalMirror
	h.setNodeState(paired.NodeID, NodeRuntimeState{
		Online:        true,
		Syncing:       shouldAutoSync,
		LastCheckedMs: time.Now().UnixMilli(),
	})

	if shouldAutoSync {
		h.triggerNodeSyncAsync(paired.NodeID)
	}
	return &paired, nil
}

// PairDiscoveredNode pairs with a peer discovered via LAN/Tailscale discovery.
func (h *Hub) PairDiscoveredNode(ctx context.Context, node protocol.DiscoveredNode, code string) (*config.PairedNode, error) {
	uriOrHost := node.HostPort
	if node.NodeID != "" && node.Fingerprint != "" {
		uriOrHost = protocol.BuildPairingURI(node.HostPort, node.NodeID, node.NodeName, node.Platform, node.Fingerprint, code)
	}
	return h.PairByURI(ctx, uriOrHost, code)
}

// UnpairNode removes a paired peer and purges its cached sessions and sync cursor.
func (h *Hub) UnpairNode(nodeID string) error {
	nodeID = strings.TrimSpace(nodeID)
	if nodeID == "" {
		return errors.New("empty nodeID")
	}
	if err := h.UpdateConfig(func(c *config.NodeConfig) {
		filtered := make([]config.PairedNode, 0, len(c.PairedNodes))
		for _, n := range c.PairedNodes {
			if n.NodeID != nodeID {
				filtered = append(filtered, n)
			}
		}
		c.PairedNodes = filtered
	}); err != nil {
		return err
	}
	h.mu.Lock()
	delete(h.nodeStates, nodeID)
	h.mu.Unlock()
	if err := h.store.DeleteNodeSessions(nodeID); err != nil {
		return err
	}
	h.bumpSessionsVersion()
	return nil
}

// ToggleNodeEnabled pauses or resumes syncing with a paired node.
func (h *Hub) ToggleNodeEnabled(nodeID string, enabled bool) error {
	found := false
	err := h.UpdateConfig(func(c *config.NodeConfig) {
		for i := range c.PairedNodes {
			if c.PairedNodes[i].NodeID == nodeID {
				c.PairedNodes[i].Enabled = enabled
				found = true
				break
			}
		}
	})
	if err != nil {
		return err
	}
	if !found {
		return fmt.Errorf("paired node not found: %s", nodeID)
	}
	return nil
}

// PairedNodes returns a copy of configured paired peer nodes.
func (h *Hub) PairedNodes() []config.PairedNode {
	return h.Config().PairedNodes
}

// Pairing ticket & authorized masters (Worker / Multi-Master side).

func (h *Hub) loadExistingTicket() {
	t, err := protocol.LoadPairTicket(h.dataDir)
	if err != nil || t == nil || !t.IsActive(time.Now().UnixMilli()) {
		return
	}
	uri := h.buildPairingURI(t.Code)
	h.mu.Lock()
	h.activeCode = t.Code
	h.activeURI = uri
	h.activeExpiryMs = t.ExpiresAtMs
	h.mu.Unlock()
}

func (h *Hub) syncPairingTicketFromDisk() bool {
	t, err := protocol.LoadPairTicket(h.dataDir)
	if err != nil || t == nil || !t.IsActive(time.Now().UnixMilli()) {
		h.mu.Lock()
		changed := h.activeCode != "" || h.activeURI != "" || h.activeExpiryMs != 0
		if changed {
			h.activeCode = ""
			h.activeURI = ""
			h.activeExpiryMs = 0
		}
		h.mu.Unlock()
		if changed && h.udpResponder != nil {
			h.udpResponder.TriggerBroadcast()
		}
		return changed
	}
	uri := h.buildPairingURI(t.Code)
	h.mu.Lock()
	changed := h.activeCode != t.Code || h.activeURI != uri || h.activeExpiryMs != t.ExpiresAtMs
	if changed {
		h.activeCode = t.Code
		h.activeURI = uri
		h.activeExpiryMs = t.ExpiresAtMs
	}
	h.mu.Unlock()
	return changed
}

func (h *Hub) resolvePairingHost(cfg config.NodeConfig) string {
	if host := strings.TrimSpace(cfg.HostOverride); host != "" {
		return host
	}
	if bindIface := strings.TrimSpace(cfg.BindInterface); bindIface != "" {
		if ip, _, err := protocol.ResolveInterfaceIPv4(bindIface); err == nil && ip != "" {
			return ip
		}
		h.mu.RLock()
		bIP := h.workerBoundIP
		h.mu.RUnlock()
		if bIP != "" && bIP != "0.0.0.0" {
			return bIP
		}
	}
	if ts := protocol.DetectTailscaleIPv4(); ts != "" {
		return ts
	}
	return "127.0.0.1"
}

func (h *Hub) buildPairingURI(code string) string {
	id := h.Identity()
	cfg := h.Config()
	pub, _ := id.PublicKey()
	fp := protocol.Fingerprint(pub)
	host := h.resolvePairingHost(cfg)
	port := h.WorkerPort()
	hostPort := host
	if _, _, err := net.SplitHostPort(host); err != nil {
		hostPort = net.JoinHostPort(host, strconv.Itoa(port))
	}
	return protocol.BuildPairingURI(hostPort, id.NodeID, id.NodeName, id.Platform, fp, code)
}

// GeneratePairingTicket generates a short-lived 6-digit pairing ticket and URI.
func (h *Hub) GeneratePairingTicket() (code, uri string, expiresAtMs int64, err error) {
	cfg := h.Config()
	host := h.resolvePairingHost(cfg)
	port := h.WorkerPort()
	hostPort := host
	if _, _, splitErr := net.SplitHostPort(host); splitErr != nil {
		hostPort = net.JoinHostPort(host, strconv.Itoa(port))
	}
	ticket, err := protocol.CreatePairTicket(h.dataDir, hostPort, cfg.PairTTLSeconds)
	if err != nil {
		return "", "", 0, err
	}
	uri = h.buildPairingURI(ticket.Code)
	h.mu.Lock()
	h.activeCode = ticket.Code
	h.activeURI = uri
	h.activeExpiryMs = ticket.ExpiresAtMs
	h.tailscaleIP = protocol.DetectTailscaleIPv4()
	h.mu.Unlock()
	if h.udpResponder != nil {
		h.udpResponder.TriggerBroadcast()
	}
	h.notify()
	return ticket.Code, uri, ticket.ExpiresAtMs, nil
}

// RevokePairingTicket deletes any active pairing ticket.
func (h *Hub) RevokePairingTicket() {
	_ = protocol.DeletePairTicket(h.dataDir)
	h.mu.Lock()
	h.activeCode = ""
	h.activeURI = ""
	h.activeExpiryMs = 0
	h.mu.Unlock()
	if h.udpResponder != nil {
		h.udpResponder.TriggerBroadcast()
	}
	h.notify()
}

// PairingTicketSnapshot returns the active pairing code, URI, and remaining TTL in seconds.
func (h *Hub) PairingTicketSnapshot() (code, uri string, remainingSec int) {
	h.mu.RLock()
	defer h.mu.RUnlock()
	if h.activeCode == "" {
		return "", "", 0
	}
	rem := int((h.activeExpiryMs - time.Now().UnixMilli()) / 1000)
	if rem <= 0 {
		return "", "", 0
	}
	return h.activeCode, h.activeURI, rem
}

// RefreshMasters reloads authorized_masters.json into memory.
func (h *Hub) RefreshMasters() {
	masters, err := protocol.LoadAuthorizedMasters(h.dataDir)
	if err != nil {
		return
	}
	h.mu.Lock()
	h.masters = masters
	h.mu.Unlock()
	h.notify()
}

// Masters returns authorized remote master nodes allowed to pull from this node.
func (h *Hub) Masters() []protocol.AuthorizedMaster {
	h.RefreshMasters()
	h.mu.RLock()
	defer h.mu.RUnlock()
	cp := make([]protocol.AuthorizedMaster, len(h.masters))
	copy(cp, h.masters)
	return cp
}

// RevokeMaster revokes a single authorized master ID.
func (h *Hub) RevokeMaster(masterID string) error {
	if _, err := protocol.RevokeMaster(h.dataDir, masterID, false); err != nil {
		return err
	}
	h.RefreshMasters()
	return nil
}

// RevokeAllMasters revokes every authorized master.
func (h *Hub) RevokeAllMasters() error {
	if _, err := protocol.RevokeMaster(h.dataDir, "", true); err != nil {
		return err
	}
	h.RefreshMasters()
	return nil
}

// Opt-in peer discovery (Bluetooth-style: zero traffic until enabled).

// SetDiscoveryScanning starts or stops opt-in LAN + Tailscale peer discovery.
func (h *Hub) SetDiscoveryScanning(enabled bool) error {
	if !enabled {
		if h.discoveryClient != nil {
			h.discoveryClient.Stop()
		}
		h.mu.Lock()
		h.discoveredNodes = nil
		h.mu.Unlock()
		h.notify()
		return nil
	}
	cfg := h.Config()
	if !cfg.IsMaster() {
		return errors.New("discovery requires master or multi_master role")
	}
	err := h.discoveryClient.Start(cfg.Port, h.Identity().NodeID)
	h.notify()
	return err
}

// IsDiscoveryScanning reports whether opt-in peer discovery is currently running.
func (h *Hub) IsDiscoveryScanning() bool {
	return h.discoveryClient != nil && h.discoveryClient.IsRunning()
}

// TriggerDiscoveryRescan triggers an immediate LAN + Tailscale probe if discovery is running.
func (h *Hub) TriggerDiscoveryRescan() {
	if h.discoveryClient != nil {
		h.discoveryClient.TriggerRescan()
	}
}

// DiscoveredNodes returns all currently discovered peers.
func (h *Hub) DiscoveredNodes() []protocol.DiscoveredNode {
	h.mu.RLock()
	defer h.mu.RUnlock()
	cp := make([]protocol.DiscoveredNode, len(h.discoveredNodes))
	copy(cp, h.discoveredNodes)
	return cp
}

// NearbyUnpairedNodes returns discovered peers that are not already paired.
func (h *Hub) NearbyUnpairedNodes() []protocol.DiscoveredNode {
	paired := h.PairedNodes()
	pairedIDs := make(map[string]bool, len(paired))
	pairedHosts := make(map[string]bool, len(paired))
	for _, n := range paired {
		if n.NodeID != "" {
			pairedIDs[n.NodeID] = true
		}
		if n.HostPort != "" {
			pairedHosts[n.HostPort] = true
		}
	}
	all := h.DiscoveredNodes()
	out := make([]protocol.DiscoveredNode, 0, len(all))
	for _, d := range all {
		if d.NodeID != "" && pairedIDs[d.NodeID] {
			continue
		}
		if d.HostPort != "" && pairedHosts[d.HostPort] {
			continue
		}
		out = append(out, d)
	}
	return out
}

// Query & Metadata helpers.

func (h *Hub) resolveNodeFilter(raw string) string {
	n := strings.TrimSpace(raw)
	if n == "" || strings.EqualFold(n, "all") {
		return ""
	}
	if strings.EqualFold(n, "local") {
		return h.Identity().NodeID
	}
	return n
}

// SessionSummaries returns all indexed sessions (summaries) ordered by updated_at_ms DESC.
func (h *Hub) SessionSummaries() []protocol.CanonicalSession {
	list, err := h.store.AllSessions("")
	if err != nil {
		return []protocol.CanonicalSession{}
	}
	return list
}

// QuerySessions queries the persistent store and merges live remote results when in live_query_only mode.
func (h *Hub) QuerySessions(ctx context.Context, filter store.QueryFilter) (store.QueryResult, error) {
	rawNode := strings.TrimSpace(filter.NodeID)
	resolvedNode := h.resolveNodeFilter(rawNode)
	f := filter
	f.NodeID = resolvedNode

	res, err := h.store.QuerySessions(f)
	if err != nil {
		return store.QueryResult{}, err
	}

	cfg := h.Config()
	selfID := h.Identity().NodeID
	if cfg.IsMaster() && cfg.SyncMode == config.SyncLiveQueryOnly && !strings.EqualFold(rawNode, "local") && resolvedNode != selfID {
		var matchingNodes []config.PairedNode
		for _, n := range cfg.PairedNodes {
			if n.Enabled && (resolvedNode == "" || resolvedNode == n.NodeID) {
				matchingNodes = append(matchingNodes, n)
			}
		}
		if len(matchingNodes) > 0 {
			days := 0
			if f.SinceMs > 0 {
				diffMs := time.Now().UnixMilli() - f.SinceMs
				if diffMs > 0 {
					days = int((diffMs + 86_400_000 - 1) / 86_400_000)
				}
			}
			limit := f.Limit
			if limit <= 0 {
				limit = 50
			}
			remote := h.LiveRemoteSearch(ctx, matchingNodes, f.Query, f.Tools, f.Project, days, limit)
			seen := make(map[string]bool, len(res.Items))
			for _, it := range res.Items {
				seen[it.Session.GlobalID] = true
			}
			for _, rs := range remote {
				if seen[rs.GlobalID] {
					continue
				}
				seen[rs.GlobalID] = true
				res.Items = append(res.Items, store.QueryItem{
					Session: rs,
					Snippet: store.PreviewText(rs.Title, 140),
				})
			}
			sort.Slice(res.Items, func(i, j int) bool {
				return res.Items[i].Session.UpdatedAtMs > res.Items[j].Session.UpdatedAtMs
			})
			if len(res.Items) > res.TotalMatched {
				res.TotalMatched = len(res.Items)
			}
			if limit > 0 && len(res.Items) > limit {
				res.Items = res.Items[:limit]
			}
		}
	}
	return res, nil
}

// LoadSessionDetail fetches a hydrated session from SQLite. If the local session is only a summary
// (turns not yet hydrated) or missing in live_query_only mode, it fetches turns on demand via sliced
// POST /v1/sessions/batch (falling back to GET /v1/sessions/detail) and caches them locally.
func (h *Hub) LoadSessionDetail(ctx context.Context, globalID string) (*protocol.CanonicalSession, bool) {
	if ctx == nil {
		ctx = context.Background()
	}
	cfg := h.Config()
	exists, hydrated, turnsCursor, _ := h.store.IsSessionTurnsHydrated(globalID)
	if exists && hydrated {
		if detail, found, err := h.store.SessionDetail(globalID); err == nil && found && detail != nil {
			return detail, true
		}
	}
	if cfg.IsMaster() {
		if exists && !hydrated {
			if h.hydrateSessionOnDemand(ctx, globalID, turnsCursor) {
				if detail, found, err := h.store.SessionDetail(globalID); err == nil && found && detail != nil {
					return detail, true
				}
			}
		}
		if cfg.SyncMode == config.SyncLiveQueryOnly || !exists {
			if det, ok := h.LiveRemoteDetail(ctx, globalID); ok {
				return det, true
			}
		}
	}
	if exists {
		if detail, found, err := h.store.SessionDetail(globalID); err == nil && found && detail != nil {
			return detail, true
		}
	}
	return nil, false
}

func (h *Hub) hydrateSessionOnDemand(ctx context.Context, globalID string, initialCursor int) bool {
	cfg := h.Config()
	var candidates []config.PairedNode
	for _, n := range cfg.PairedNodes {
		if n.Enabled && strings.HasPrefix(globalID, n.NodeID+":") {
			candidates = append(candidates, n)
		}
	}
	for _, n := range cfg.PairedNodes {
		if n.Enabled && !strings.HasPrefix(globalID, n.NodeID+":") && (n.RelayEnabled || n.RoleMode == config.RoleMultiMaster) {
			candidates = append(candidates, n)
		}
	}
	var sanitizeFn func(protocol.CanonicalSession) protocol.CanonicalSession
	if cfg.RedactSecrets {
		sanitizeFn = func(s protocol.CanonicalSession) protocol.CanonicalSession { return SanitizeSession(s, true) }
	}
	for _, node := range candidates {
		budget := newAdaptiveBudget()
		cursor := initialCursor
		for {
			var afterPtr *int
			if cursor >= 0 {
				v := cursor
				afterPtr = &v
			}
			resp, err := runWithRetry(ctx, budget, func(attemptCtx context.Context, _ int, curMaxBytes int) (*protocol.BatchTurnsResponse, error) {
				return h.client.FetchBatchTurns(attemptCtx, node.HostPort, protocol.BatchTurnsRequest{
					Items:    []protocol.BatchTurnItem{{ID: globalID, AfterTurn: afterPtr}},
					MaxBytes: curMaxBytes,
				})
			})
			if err != nil {
				var httpErr *protocol.HTTPError
				if errors.As(err, &httpErr) && (httpErr.StatusCode == http.StatusNotFound || httpErr.StatusCode == http.StatusMethodNotAllowed) {
					det, derr := h.client.FetchDetail(ctx, node.HostPort, globalID)
					if derr == nil && det != nil {
						_, _ = h.store.ApplyHydratedTurns(protocol.BatchTurnsResponse{Sessions: []protocol.CanonicalSession{*det}}, map[string]*int{globalID: nil}, node.NodeID, sanitizeFn)
						h.bumpSessionsVersion()
						return true
					}
				}
				break
			}
			if _, uerr := h.store.ApplyHydratedTurns(*resp, map[string]*int{globalID: afterPtr}, node.NodeID, sanitizeFn); uerr != nil {
				break
			}
			nextCursor, partial := resp.PartialAfterTurn[globalID]
			if !partial {
				h.bumpSessionsVersion()
				return len(resp.Sessions) > 0
			}
			if nextCursor <= cursor {
				break
			}
			cursor = nextCursor
		}
	}
	return false
}

// ToolStats returns per-tool session counts, detection, and enabled states.
func (h *Hub) ToolStats() []ToolStat {
	cfg := h.Config()
	enabled := make(map[string]bool, len(cfg.EnabledTools))
	for _, t := range cfg.EnabledTools {
		enabled[strings.ToLower(t)] = true
	}
	detectedMap := h.scanner.DetectAvailableTools(&cfg)
	counts, _ := h.store.CountsByTool("")
	out := make([]ToolStat, 0, len(protocol.AllTools))
	for _, id := range protocol.AllTools {
		c := counts[id]
		out = append(out, ToolStat{
			ID:       id,
			Name:     ToolDisplayName(id),
			Count:    c,
			Detected: detectedMap[id] || c > 0,
			Enabled:  enabled[id],
		})
	}
	return out
}

// DistinctProjects returns distinct project names in the store.
func (h *Hub) DistinctProjects(nodeID string) []string {
	list, err := h.store.DistinctProjects(h.resolveNodeFilter(nodeID))
	if err != nil {
		return []string{}
	}
	return list
}

// CountsByNode returns session counts keyed by node_id.
func (h *Hub) CountsByNode() map[string]int {
	m, err := h.store.CountsByNode()
	if err != nil {
		return map[string]int{}
	}
	return m
}

// CountsByTool returns session counts keyed by tool.
func (h *Hub) CountsByTool(nodeID string) map[string]int {
	m, err := h.store.CountsByTool(h.resolveNodeFilter(nodeID))
	if err != nil {
		return map[string]int{}
	}
	return m
}

// CLI & Skill installers.

func (h *Hub) IsCLIInstalled() bool {
	return skill.IsCLIInstalled(h.homeDir, h.localAppData)
}

func (h *Hub) IsSkillInstalled() bool {
	return skill.IsSkillInstalled(h.homeDir)
}

func (h *Hub) InstallCLI() ([]string, error) {
	paths, err := skill.InstallCLI("", h.homeDir, h.localAppData)
	h.notify()
	return paths, err
}

func (h *Hub) InstallSkill() ([]string, error) {
	paths, err := skill.InstallSkill(h.homeDir)
	h.notify()
	return paths, err
}

func (h *Hub) InstallCLIAndSkill() ([]string, []string, error) {
	cliPaths, skillPaths, err := skill.InstallAll("", h.homeDir, h.localAppData)
	h.notify()
	return cliPaths, skillPaths, err
}

// gateway.Delegate implementation.

// GatewayStatus implements gateway.Delegate.
func (h *Hub) GatewayStatus(_ context.Context) gateway.StatusResponse {
	cfg := h.Config()
	id := h.Identity()
	counts, _ := h.store.CountsByTool("")
	if counts == nil {
		counts = map[string]int{}
	}
	total, _ := h.store.TotalSessionCount()
	byNode, _ := h.store.CountsByNode()
	localCount := byNode[id.NodeID]

	rawStats := h.ToolStats()
	gwStats := make([]gateway.ToolStat, 0, len(rawStats))
	for _, ts := range rawStats {
		gwStats = append(gwStats, gateway.ToolStat{
			Tool:         ts.ID,
			DisplayName:  ts.Name,
			Detected:     ts.Detected,
			SessionCount: ts.Count,
		})
	}

	h.mu.RLock()
	workerRunning := h.workerListening
	workerPort := h.workerBoundPort
	if workerPort == 0 {
		workerPort = cfg.Port
	}
	onlineNodes := 0
	for _, st := range h.nodeStates {
		if st.Online {
			onlineNodes++
		}
	}
	h.mu.RUnlock()

	gwPort := cfg.GatewayPort
	if h.gatewayServer != nil && h.gatewayServer.IsRunning() {
		gwPort = h.gatewayServer.BoundPort()
	}

	return gateway.StatusResponse{
		OK:                true,
		Enabled:           true,
		RoleMode:          cfg.RoleMode,
		SyncMode:          cfg.SyncMode,
		GatewayPort:       gwPort,
		WorkerPort:        workerPort,
		WorkerRunning:     workerRunning,
		RelayEnabled:      cfg.EffectiveRelayEnabled(),
		LocalNodeID:       id.NodeID,
		NodeName:          id.NodeName,
		Platform:          id.Platform,
		TotalSessionCount: total,
		LocalSessionCount: localCount,
		PairedNodeCount:   len(cfg.PairedNodes),
		OnlineNodeCount:   onlineNodes,
		CountsByTool:      counts,
		ToolStats:         gwStats,
		Mode:              "gateway",
	}
}

// GatewaySync implements gateway.Delegate.
func (h *Hub) GatewaySync(ctx context.Context, quickFlush bool, forceFullRescan bool) gateway.SyncResponse {
	synced, err := h.SyncAllNodes(ctx, quickFlush, forceFullRescan)
	if err != nil {
		return gateway.SyncResponse{
			OK:             false,
			Full:           forceFullRescan,
			SyncedSessions: synced,
			Error:          err.Error(),
		}
	}
	return gateway.SyncResponse{
		OK:             true,
		Full:           forceFullRescan,
		SyncedSessions: synced,
	}
}

// GatewayDigest implements gateway.Delegate.
func (h *Hub) GatewayDigest(ctx context.Context, filter gateway.QueryFilter, quickFlush bool) gateway.DigestResponse {
	flushed := false
	if quickFlush {
		_, _ = h.SyncAllNodes(ctx, true, false)
		flushed = true
	}

	var sinceMs int64
	if filter.Days > 0 {
		sinceMs = time.Now().UnixMilli() - int64(filter.Days)*86_400_000
	}
	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	}

	res, err := h.QuerySessions(ctx, store.QueryFilter{
		Query:   filter.Query,
		NodeID:  filter.NodeID,
		Tools:   filter.Tools,
		Project: filter.Project,
		SinceMs: sinceMs,
		Limit:   limit,
	})
	if err != nil {
		return gateway.DigestResponse{
			OK:           false,
			Query:        filter.Query,
			TotalMatched: 0,
			FlushedNodes: flushed,
			Items:        []gateway.DigestItem{},
		}
	}

	items := make([]gateway.DigestItem, 0, len(res.Items))
	for _, it := range res.Items {
		models := it.Session.Models
		if models == nil {
			models = []string{}
		}
		items = append(items, gateway.DigestItem{
			GlobalID:        it.Session.GlobalID,
			NodeID:          it.Session.NodeID,
			NodeName:        it.Session.NodeName,
			Tool:            it.Session.Tool,
			ViaOrchestrator: it.Session.ViaOrchestrator,
			ProjectName:     it.Session.ProjectName,
			ProjectPath:     it.Session.ProjectPath,
			Title:           it.Session.Title,
			TurnCount:       it.Session.TurnCount,
			UpdatedAtMs:     it.Session.UpdatedAtMs,
			Models:          models,
			Snippet:         it.Snippet,
		})
	}
	return gateway.DigestResponse{
		OK:           true,
		Query:        filter.Query,
		TotalMatched: res.TotalMatched,
		FlushedNodes: flushed,
		Items:        items,
	}
}

// GatewayOutline implements gateway.Delegate.
func (h *Hub) GatewayOutline(ctx context.Context, globalID string) (*gateway.OutlineResponse, bool) {
	detail, ok := h.LoadSessionDetail(ctx, globalID)
	if !ok || detail == nil {
		return nil, false
	}
	return BuildOutlineResponse(detail), true
}

// GatewayExcerpt implements gateway.Delegate.
func (h *Hub) GatewayExcerpt(ctx context.Context, globalID string, fromTurn, toTurn, maxChars int) (*gateway.ExcerptResponse, bool) {
	detail, ok := h.LoadSessionDetail(ctx, globalID)
	if !ok || detail == nil {
		return nil, false
	}
	return BuildExcerptResponse(detail, fromTurn, toTurn, maxChars), true
}

// GatewayHandoff implements gateway.Delegate.
func (h *Hub) GatewayHandoff(ctx context.Context, globalID string, lastTurns int) (*gateway.HandoffResponse, bool) {
	detail, ok := h.LoadSessionDetail(ctx, globalID)
	if !ok || detail == nil {
		return nil, false
	}
	return &gateway.HandoffResponse{
		OK:       true,
		GlobalID: detail.GlobalID,
		Markdown: FormatHandoffMarkdown(detail, lastTurns),
	}, true
}

// hubSessionProvider bridges Hub's SQLite store + incremental scanner into protocol.Server.
type hubSessionProvider struct {
	hub *Hub
}

func (p *hubSessionProvider) ensureFreshLocal() {
	p.hub.mu.RLock()
	last := p.hub.lastLocalScanAt
	fw := p.hub.fileWatcher
	initDone := p.hub.hasInitialScan
	lastRec := p.hub.lastFullReconcileAt
	p.hub.mu.RUnlock()
	if fw != nil && fw.IsActive() && initDone && time.Since(lastRec) < fullReconcileInterval {
		dirty := fw.DrainDirtyPaths()
		if len(dirty) == 0 {
			return
		}
		p.hub.syncDirtyPaths(dirty)
		return
	}
	if time.Since(last) >= workerScanMinGap {
		if initDone {
			p.hub.ScanAsync(false)
			return
		}
		// Bounded cold-start wait so huge local scan doesn't stall remote HTTP requests.
		done := make(chan struct{})
		go func() {
			defer close(done)
			_, _ = p.hub.SyncLocal(context.Background(), false)
		}()
		select {
		case <-done:
		case <-time.After(workerColdWaitBudget):
		}
	}
}

func (p *hubSessionProvider) ListSessions(id *protocol.NodeIdentity) ([]protocol.CanonicalSession, error) {
	p.ensureFreshLocal()
	scopeNode := id.NodeID
	cfg := p.hub.Config()
	if cfg.EffectiveRelayEnabled() {
		scopeNode = ""
	}
	summaries, err := p.hub.store.AllSessions(scopeNode)
	if err != nil {
		return nil, err
	}
	out := make([]protocol.CanonicalSession, 0, len(summaries))
	for _, s := range summaries {
		if det, ok, derr := p.hub.store.SessionDetail(s.GlobalID); derr == nil && ok && det != nil {
			out = append(out, *det)
		} else {
			out = append(out, s)
		}
	}
	return out, nil
}

func (p *hubSessionProvider) ScanSummaries(id *protocol.NodeIdentity) []protocol.CanonicalSession {
	p.ensureFreshLocal()
	scopeNode := id.NodeID
	cfg := p.hub.Config()
	if cfg.EffectiveRelayEnabled() {
		scopeNode = ""
	}
	list, err := p.hub.store.AllSessions(scopeNode)
	if err != nil {
		return []protocol.CanonicalSession{}
	}
	return list
}

func (p *hubSessionProvider) LoadSessionDetail(id *protocol.NodeIdentity, globalOrRawID string) (*protocol.CanonicalSession, bool) {
	p.ensureFreshLocal()
	det, found, err := p.hub.store.SessionDetail(globalOrRawID)
	if err != nil || !found || det == nil {
		return nil, false
	}
	cfg := p.hub.Config()
	if !cfg.EffectiveRelayEnabled() && id != nil && det.NodeID != id.NodeID {
		return nil, false
	}
	return det, true
}

func (p *hubSessionProvider) ListChangedSessions(id *protocol.NodeIdentity, sinceMs int64, limit int, includeRemote bool, excludeNodeID string) ([]protocol.CanonicalSession, int64, bool, error) {
	p.ensureFreshLocal()
	return p.hub.store.ChangedSessions(sinceMs, limit, includeRemote, excludeNodeID, id.NodeID)
}

func (p *hubSessionProvider) ListChangedSessionsV2(id *protocol.NodeIdentity, q protocol.ChangesQuery) (protocol.ChangesResponse, error) {
	p.ensureFreshLocal()
	return p.hub.store.ChangedSessionsV2(q, id.NodeID)
}

func (p *hubSessionProvider) LoadBatchTurns(id *protocol.NodeIdentity, req protocol.BatchTurnsRequest, allowRemote bool) (protocol.BatchTurnsResponse, error) {
	p.ensureFreshLocal()
	return p.hub.store.LoadBatchTurns(req, allowRemote, id.NodeID)
}
