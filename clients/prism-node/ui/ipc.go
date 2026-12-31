// SPDX-License-Identifier: MIT
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

const (
	envUIAddr     = "PRISM_NODE_UI_ADDR"
	envUIToken    = "PRISM_NODE_UI_TOKEN"
	envUIManaged  = "PRISM_NODE_MANAGED"
	headerUIToken = "X-Prism-UI-Token"
)

type ipcPairingDTO struct {
	Code         string `json:"code"`
	URI          string `json:"uri"`
	ExpiresAtMs  int64  `json:"expires_at_ms"`
	RemainingSec int    `json:"remaining_sec"`
}

type ipcStateDTO struct {
	Config            config.NodeConfig               `json:"config"`
	Identity          protocol.NodeIdentity           `json:"identity"`
	Status            StatusSnapshotData              `json:"status"`
	HubStatus         hub.StatusSnapshot              `json:"hub_status"`
	Pairing           ipcPairingDTO                   `json:"pairing"`
	ToolStats         []hub.ToolStat                  `json:"tool_stats"`
	Masters           []protocol.AuthorizedMaster     `json:"masters"`
	PairedNodes       []config.PairedNode             `json:"paired_nodes"`
	NodeStates        map[string]hub.NodeRuntimeState `json:"node_states"`
	CountsByNode      map[string]int                  `json:"counts_by_node"`
	DiscoveryScanning bool                            `json:"discovery_scanning"`
	DiscoveredNodes   []protocol.DiscoveredNode       `json:"discovered_nodes"`
	SessionsVersion   uint64                          `json:"sessions_version"`
	SessionCount      int                             `json:"session_count"`
	MasterCount       int                             `json:"master_count"`
	IsScanning        bool                            `json:"is_scanning"`
	IsSyncing         bool                            `json:"is_syncing"`
	CLIInstalled      bool                            `json:"cli_installed"`
	SkillInstalled    bool                            `json:"skill_installed"`
	Toast             string                          `json:"toast"`
	ToastIsError      bool                            `json:"toast_is_error"`
	ToastUntilMs      int64                           `json:"toast_until_ms"`
}

type ipcSessionsDTO struct {
	Version  uint64                      `json:"version"`
	Sessions []protocol.CanonicalSession `json:"sessions"`
}

type ipcPairGenerateResp struct {
	Code string `json:"code"`
	URI  string `json:"uri"`
}

type ipcSyncResp struct {
	Synced int `json:"synced"`
}

type ipcInstallCLISkillResp struct {
	CLIPaths   []string `json:"cli_paths"`
	SkillPaths []string `json:"skill_paths"`
}

type ipcExportResp struct {
	Path string `json:"path"`
}

type sseSubscriber struct {
	notify       chan struct{}
	mu           sync.Mutex
	pendingState bool
	pendingFocus bool
	pendingQuit  bool
	closed       bool
}

type uiIPCServer struct {
	app    *NodeApp
	token  string
	addr   string
	ln     net.Listener
	httpSv *http.Server
	onQuit func()

	mu      sync.Mutex
	clients map[*sseSubscriber]struct{}
	closed  bool
}

func generateRandomToken() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func startUIIPCServer(app *NodeApp, onQuit func()) (*uiIPCServer, error) {
	tok, err := generateRandomToken()
	if err != nil {
		return nil, err
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	s := &uiIPCServer{
		app:     app,
		token:   tok,
		addr:    ln.Addr().String(),
		ln:      ln,
		onQuit:  onQuit,
		clients: make(map[*sseSubscriber]struct{}),
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/ui/state", s.auth(s.handleState))
	mux.HandleFunc("/ui/interfaces", s.auth(s.handleInterfaces))
	mux.HandleFunc("/ui/interfaces/refresh", s.auth(s.handleInterfacesRefresh))
	mux.HandleFunc("/ui/sessions", s.auth(s.handleSessions))
	mux.HandleFunc("/ui/sessions/query", s.auth(s.handleSessionsQuery))
	mux.HandleFunc("/ui/sessions/projects", s.auth(s.handleSessionsProjects))
	mux.HandleFunc("/ui/sessions/detail", s.auth(s.handleSessionDetail))
	mux.HandleFunc("/ui/sessions/export", s.auth(s.handleSessionExport))
	mux.HandleFunc("/ui/events", s.auth(s.handleEvents))
	mux.HandleFunc("/ui/server/start", s.auth(s.handleServerStart))
	mux.HandleFunc("/ui/server/stop", s.auth(s.handleServerStop))
	mux.HandleFunc("/ui/gateway/start", s.auth(s.handleGatewayStart))
	mux.HandleFunc("/ui/gateway/stop", s.auth(s.handleGatewayStop))
	mux.HandleFunc("/ui/role", s.auth(s.handleRole))
	mux.HandleFunc("/ui/sync-mode", s.auth(s.handleSyncMode))
	mux.HandleFunc("/ui/scan", s.auth(s.handleScan))
	mux.HandleFunc("/ui/sync/all", s.auth(s.handleSyncAll))
	mux.HandleFunc("/ui/sync/node", s.auth(s.handleSyncNode))
	mux.HandleFunc("/ui/nodes/health", s.auth(s.handleNodesHealth))
	mux.HandleFunc("/ui/visibility", s.auth(s.handleUIVisibility))
	mux.HandleFunc("/ui/nodes/pair", s.auth(s.handleNodesPair))
	mux.HandleFunc("/ui/nodes/pair-discovered", s.auth(s.handleNodesPairDiscovered))
	mux.HandleFunc("/ui/nodes/unpair", s.auth(s.handleNodesUnpair))
	mux.HandleFunc("/ui/nodes/toggle", s.auth(s.handleNodesToggle))
	mux.HandleFunc("/ui/discovery/toggle", s.auth(s.handleDiscoveryToggle))
	mux.HandleFunc("/ui/discovery/rescan", s.auth(s.handleDiscoveryRescan))
	mux.HandleFunc("/ui/pair/generate", s.auth(s.handlePairGenerate))
	mux.HandleFunc("/ui/pair/revoke", s.auth(s.handlePairRevoke))
	mux.HandleFunc("/ui/config", s.auth(s.handleConfig))
	mux.HandleFunc("/ui/autostart", s.auth(s.handleAutoStart))
	mux.HandleFunc("/ui/masters/revoke", s.auth(s.handleMastersRevoke))
	mux.HandleFunc("/ui/cli-skill/install", s.auth(s.handleInstallCLISkill))
	mux.HandleFunc("/ui/open-data-dir", s.auth(s.handleOpenDataDir))
	mux.HandleFunc("/ui/toast", s.auth(s.handleToast))
	mux.HandleFunc("/ui/quit", s.auth(s.handleQuit))
	s.registerMemoryRoutes(mux)

	s.httpSv = &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}
	go func() {
		_ = s.httpSv.Serve(ln)
	}()
	return s, nil
}

func (s *uiIPCServer) Addr() string  { return s.addr }
func (s *uiIPCServer) Token() string { return s.token }

func (s *uiIPCServer) Close() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	for sub := range s.clients {
		sub.mu.Lock()
		sub.closed = true
		sub.mu.Unlock()
		select {
		case sub.notify <- struct{}{}:
		default:
		}
		delete(s.clients, sub)
	}
	s.mu.Unlock()
	if s.httpSv != nil {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		_ = s.httpSv.Shutdown(ctx)
	}
}

func (s *uiIPCServer) Broadcast(event string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return
	}
	for sub := range s.clients {
		sub.mu.Lock()
		switch event {
		case "state":
			sub.pendingState = true
		case "focus":
			sub.pendingFocus = true
		case "quit":
			sub.pendingQuit = true
		default:
			sub.pendingState = true
		}
		sub.mu.Unlock()
		select {
		case sub.notify <- struct{}{}:
		default:
		}
	}
}

func (s *uiIPCServer) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		got := r.Header.Get(headerUIToken)
		if subtle.ConstantTimeCompare([]byte(got), []byte(s.token)) != 1 {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		next(w, r)
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func (s *uiIPCServer) buildStateDTO() ipcStateDTO {
	hubSnap := s.app.HubStatus()
	boundIP, bindIface := s.app.BoundStatus()
	code, uri, rem, _ := s.app.PairingSnapshot()
	_, _, expiryMs := s.app.pairingExpiry()
	toastMsg, toastIsError, toastUntil := s.app.toastState()
	toastUntilMs := int64(0)
	if toastMsg != "" {
		toastUntilMs = toastUntil.UnixMilli()
	}
	countsByNode := s.app.CountsByNode()
	if countsByNode == nil {
		countsByNode = map[string]int{}
	}
	nodeStates := s.app.NodeStates()
	if nodeStates == nil {
		nodeStates = map[string]hub.NodeRuntimeState{}
	}
	discovered := s.app.DiscoveredNodes()
	if discovered == nil {
		discovered = []protocol.DiscoveredNode{}
	}
	return ipcStateDTO{
		Config:   s.app.Config(),
		Identity: s.app.Identity(),
		Status: StatusSnapshotData{
			Running:       hubSnap.WorkerRunning,
			Port:          hubSnap.WorkerPort,
			ErrMsg:        hubSnap.WorkerErr,
			TailscaleIP:   hubSnap.TailscaleIP,
			BoundIP:       boundIP,
			BindInterface: bindIface,
			AutoStart:     hubSnap.AutoStart,
			Stats:         hubSnap.Stats,
		},
		HubStatus: hubSnap,
		Pairing: ipcPairingDTO{
			Code:         code,
			URI:          uri,
			ExpiresAtMs:  expiryMs,
			RemainingSec: rem,
		},
		ToolStats:         s.app.ToolStats(),
		Masters:           s.app.Masters(),
		PairedNodes:       s.app.PairedNodes(),
		NodeStates:        nodeStates,
		CountsByNode:      countsByNode,
		DiscoveryScanning: s.app.IsDiscoveryScanning(),
		DiscoveredNodes:   discovered,
		SessionsVersion:   s.app.SessionsVersion(),
		SessionCount:      hubSnap.TotalSessionCount,
		MasterCount:       s.app.MasterCount(),
		IsScanning:        s.app.IsScanning(),
		IsSyncing:         s.app.IsSyncing(),
		CLIInstalled:      hubSnap.CLIInstalled,
		SkillInstalled:    hubSnap.SkillInstalled,
		Toast:             toastMsg,
		ToastIsError:      toastIsError,
		ToastUntilMs:      toastUntilMs,
	}
}

func (s *uiIPCServer) handleState(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, http.StatusOK, s.buildStateDTO())
}

func (s *uiIPCServer) handleInterfaces(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, http.StatusOK, s.app.NetworkInterfaces())
}

func (s *uiIPCServer) handleInterfacesRefresh(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, http.StatusOK, s.app.RefreshNetworkInterfaces())
}

func (s *uiIPCServer) handleSessions(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	ver, list := s.app.sessionSummariesWithVersion()
	writeJSON(w, http.StatusOK, ipcSessionsDTO{
		Version:  ver,
		Sessions: list,
	})
}

func (s *uiIPCServer) handleSessionsQuery(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var filter store.QueryFilter
	if err := json.NewDecoder(r.Body).Decode(&filter); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	res, err := s.app.QuerySessions(filter)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *uiIPCServer) handleSessionsProjects(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	nodeID := strings.TrimSpace(r.URL.Query().Get("node"))
	writeJSON(w, http.StatusOK, s.app.DistinctProjects(nodeID))
}

func (s *uiIPCServer) handleSessionDetail(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if id == "" {
		http.Error(w, "missing id", http.StatusBadRequest)
		return
	}
	sess, ok := s.app.loadSessionDetailSync(id)
	if !ok || sess == nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	writeJSON(w, http.StatusOK, sess)
}

func (s *uiIPCServer) handleSessionExport(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var sess protocol.CanonicalSession
	if err := json.NewDecoder(r.Body).Decode(&sess); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	outPath, err := s.app.ExportSessionMarkdown(&sess)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, ipcExportResp{Path: outPath})
}

func (s *uiIPCServer) handleEvents(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	sub := &sseSubscriber{notify: make(chan struct{}, 1)}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.clients[sub] = struct{}{}
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		delete(s.clients, sub)
		s.mu.Unlock()
	}()

	_, _ = fmt.Fprintf(w, "data: state\n\n")
	flusher.Flush()

	ctx := r.Context()
	for {
		select {
		case <-ctx.Done():
			return
		case <-sub.notify:
			sub.mu.Lock()
			doState := sub.pendingState
			doFocus := sub.pendingFocus
			doQuit := sub.pendingQuit
			closed := sub.closed
			sub.pendingState = false
			sub.pendingFocus = false
			sub.pendingQuit = false
			sub.mu.Unlock()

			if doState {
				_, _ = fmt.Fprintf(w, "data: state\n\n")
				flusher.Flush()
			}
			if doFocus {
				_, _ = fmt.Fprintf(w, "data: focus\n\n")
				flusher.Flush()
			}
			if doQuit {
				_, _ = fmt.Fprintf(w, "data: quit\n\n")
				flusher.Flush()
				return
			}
			if closed {
				return
			}
		}
	}
}

func (s *uiIPCServer) handleServerStart(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if err := s.app.StartServer(); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleServerStop(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.app.StopServer()
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleGatewayStart(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if err := s.app.StartGatewayServer(); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleGatewayStop(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.app.StopGatewayServer()
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleRole(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Role string `json:"role"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.SetRoleMode(req.Role); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleSyncMode(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		SyncMode string `json:"sync_mode"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.SetSyncMode(req.SyncMode); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleScan(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		ForceClear bool `json:"forceClear"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	s.app.ScanAsync(req.ForceClear)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleSyncAll(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		QuickFlush      bool `json:"quickFlush"`
		ForceFullRescan bool `json:"forceFullRescan"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	n, err := s.app.SyncAllNodes(req.QuickFlush, req.ForceFullRescan)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"error": err.Error(), "synced": n})
		return
	}
	writeJSON(w, http.StatusOK, ipcSyncResp{Synced: n})
}

func (s *uiIPCServer) handleSyncNode(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		NodeID string `json:"nodeId"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	n, err := s.app.SyncNode(req.NodeID)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"error": err.Error(), "synced": n})
		return
	}
	writeJSON(w, http.StatusOK, ipcSyncResp{Synced: n})
}

func (s *uiIPCServer) handleNodesHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		QuickBudget        bool   `json:"quickBudget"`
		MinAgeMs           *int64 `json:"minAgeMs"`
		ForceBypassBackoff bool   `json:"forceBypassBackoff"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	if req.MinAgeMs != nil {
		s.app.CheckNodesHealthIfStale(*req.MinAgeMs, req.ForceBypassBackoff)
	} else {
		s.app.CheckNodesHealth(req.QuickBudget)
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleUIVisibility(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Visible bool `json:"visible"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	s.app.SetUIVisible(req.Visible)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleNodesPair(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		URIOrHost string `json:"uriOrHost"`
		Code      string `json:"code"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	paired, err := s.app.PairByURI(req.URIOrHost, req.Code)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, paired)
}

func (s *uiIPCServer) handleNodesPairDiscovered(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Node protocol.DiscoveredNode `json:"node"`
		Code string                  `json:"code"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	paired, err := s.app.PairDiscoveredNode(req.Node, req.Code)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, paired)
}

func (s *uiIPCServer) handleNodesUnpair(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		NodeID string `json:"nodeId"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.UnpairNode(req.NodeID); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleNodesToggle(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		NodeID  string `json:"nodeId"`
		Enabled bool   `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.ToggleNodeEnabled(req.NodeID, req.Enabled); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleDiscoveryToggle(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.SetDiscoveryScanning(req.Enabled); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleDiscoveryRescan(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.app.TriggerDiscoveryRescan()
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handlePairGenerate(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	code, uri, err := s.app.GeneratePairingTicket()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, ipcPairGenerateResp{Code: code, URI: uri})
}

func (s *uiIPCServer) handlePairRevoke(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	s.app.RevokePairingTicket()
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleConfig(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var next config.NodeConfig
	if err := json.NewDecoder(r.Body).Decode(&next); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.UpdateConfig(func(c *config.NodeConfig) {
		*c = next
	}); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, s.app.Config())
}

func (s *uiIPCServer) handleAutoStart(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Enable bool `json:"enable"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.app.ToggleAutoStart(req.Enable); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleMastersRevoke(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		MasterID string `json:"masterId"`
		All      bool   `json:"all"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	var err error
	if req.All {
		err = s.app.RevokeAllMasters()
	} else {
		err = s.app.RevokeMaster(req.MasterID)
	}
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleInstallCLISkill(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	cliPaths, skillPaths, err := s.app.InstallCLIAndSkill()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, ipcInstallCLISkillResp{
		CLIPaths:   cliPaths,
		SkillPaths: skillPaths,
	})
}

func (s *uiIPCServer) handleOpenDataDir(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if err := s.app.OpenDataDir(); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleToast(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Message string `json:"message"`
		IsError bool   `json:"is_error"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if req.IsError {
		s.app.ShowErrorToast(req.Message)
	} else {
		s.app.ShowToast(req.Message)
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *uiIPCServer) handleQuit(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	if s.onQuit != nil {
		go func() {
			time.Sleep(50 * time.Millisecond)
			s.onQuit()
		}()
	}
}

// RemoteNodeClient implements UIController inside the --window child process,
// talking to the parent daemon's authenticated loopback IPC server.
type RemoteNodeClient struct {
	baseURL    string
	token      string
	client     *http.Client
	longClient *http.Client
	sseCtx     context.Context
	cancel   context.CancelFunc
	onChange func()
	onFocus  func()
	onQuit   func()

	mu                sync.RWMutex
	cfg               config.NodeConfig
	identity          protocol.NodeIdentity
	status            StatusSnapshotData
	hubStatus         hub.StatusSnapshot
	ifaces            []protocol.NetworkInterfaceInfo
	pairCode          string
	pairURI           string
	pairExpiryMs      int64
	pairQR            image.Image
	pairQRURI         string
	toolStats         []ToolStat
	masters           []protocol.AuthorizedMaster
	pairedNodes       []config.PairedNode
	nodeStates        map[string]hub.NodeRuntimeState
	countsByNode      map[string]int
	discoveryScanning bool
	discoveredNodes   []protocol.DiscoveredNode
	sessionsVersion     uint64
	sessionCount        int
	masterCount         int
	summaries           []protocol.CanonicalSession
	loadedVersion       uint64
	summariesGen        uint64
	sessionsLoaded      bool
	sessionsFetching    bool
	sessionsRetryNeeded bool
	isScanning          bool
	isSyncing           bool
	cliInstalled      bool
	skillInstalled    bool
	toastMsg          string
	toastIsError      bool
	toastUntil        time.Time

	// detailCache holds only fresh entries matching the current sessionsVersion;
	// detailEntries holds all LRU-cached entries (fresh + stale) for stale-while-revalidate.
	detailCache     map[string]*protocol.CanonicalSession
	detailEntries   map[string]*sessionDetailEntry
	detailLoading   map[string]bool
	detailFailedAt  map[string]time.Time
	detailAccessSeq atomic.Uint64
}

const (
	detailCacheCap      = 16
	detailErrorCooldown = 5 * time.Second
)

type sessionDetailEntry struct {
	sess           *protocol.CanonicalSession
	fetchedVersion uint64
	lastAccess     atomic.Uint64
}

func sessionDetailChanged(a, b *protocol.CanonicalSession) bool {
	if a == nil || b == nil {
		return a != b
	}
	if a.GlobalID != b.GlobalID ||
		a.UpdatedAtMs != b.UpdatedAtMs ||
		a.TurnCount != b.TurnCount ||
		a.Title != b.Title ||
		len(a.Turns) != len(b.Turns) {
		return true
	}
	for i := range a.Turns {
		ta, tb := a.Turns[i], b.Turns[i]
		if ta.TurnIndex != tb.TurnIndex ||
			ta.TimestampMs != tb.TimestampMs ||
			ta.UserText != tb.UserText ||
			ta.AssistantText != tb.AssistantText ||
			len(ta.ToolSummary) != len(tb.ToolSummary) {
			return true
		}
		for j := range ta.ToolSummary {
			if ta.ToolSummary[j] != tb.ToolSummary[j] {
				return true
			}
		}
	}
	return false
}

func evictLRUDetailEntry(entries map[string]*sessionDetailEntry, fresh map[string]*protocol.CanonicalSession, maxCap int) {
	for len(entries) > maxCap {
		var victimID string
		var victimSeq uint64
		first := true
		for id, e := range entries {
			seq := e.lastAccess.Load()
			if first || seq < victimSeq {
				first = false
				victimID = id
				victimSeq = seq
			}
		}
		if victimID == "" {
			return
		}
		delete(entries, victimID)
		if fresh != nil {
			delete(fresh, victimID)
		}
	}
}

func pruneExpiredCooldowns(m map[string]time.Time, now time.Time) {
	if len(m) <= 64 {
		return
	}
	for id, until := range m {
		if !now.Before(until) {
			delete(m, id)
		}
	}
}

func (c *RemoteNodeClient) effectiveSessionsVersionLocked() uint64 {
	if c.sessionsVersion > c.loadedVersion {
		return c.sessionsVersion
	}
	return c.loadedVersion
}

func (c *RemoteNodeClient) markDetailCacheStaleLocked(currentVer uint64) {
	for id := range c.detailCache {
		entry := c.detailEntries[id]
		if entry == nil || entry.fetchedVersion < currentVer {
			delete(c.detailCache, id)
		}
	}
}

func NewRemoteNodeClient(addr, token string, onChange, onFocus, onQuit func()) (*RemoteNodeClient, error) {
	if addr == "" || token == "" {
		return nil, errors.New("missing IPC address or token")
	}
	ctx, cancel := context.WithCancel(context.Background())
	c := &RemoteNodeClient{
		baseURL:       "http://" + addr,
		token:         token,
		client:        &http.Client{Timeout: 20 * time.Second},
		longClient:    &http.Client{Timeout: 3 * time.Minute},
		sseCtx:        ctx,
		cancel:        cancel,
		onChange:      onChange,
		onFocus:       onFocus,
		onQuit:        onQuit,
		nodeStates:    make(map[string]hub.NodeRuntimeState),
		countsByNode:  make(map[string]int),
		detailCache:    make(map[string]*protocol.CanonicalSession),
		detailEntries:  make(map[string]*sessionDetailEntry),
		detailLoading:  make(map[string]bool),
		detailFailedAt: make(map[string]time.Time),
	}
	if err := c.fetchState(false); err != nil {
		cancel()
		return nil, err
	}
	_ = c.refreshInterfaces()
	if err := c.refreshSessions(); err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode initial session fetch failed (will retry): %v\n", err)
		c.triggerRefreshSessions()
	}
	go c.runSSELoop()
	return c, nil
}

func (c *RemoteNodeClient) Close() {
	c.cancel()
}

func (c *RemoteNodeClient) doJSON(method, path string, body any, out any) error {
	return c.doJSONWithClient(c.client, method, path, body, out)
}

func (c *RemoteNodeClient) doJSONWithClient(hc *http.Client, method, path string, body any, out any) error {
	if hc == nil {
		hc = c.client
	}
	var rd *bytes.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return err
		}
		rd = bytes.NewReader(raw)
	} else {
		rd = bytes.NewReader(nil)
	}
	req, err := http.NewRequestWithContext(c.sseCtx, method, c.baseURL+path, rd)
	if err != nil {
		return err
	}
	req.Header.Set(headerUIToken, c.token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := hc.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		var errBody struct {
			Error string `json:"error"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&errBody)
		if errBody.Error != "" {
			return errors.New(errBody.Error)
		}
		return fmt.Errorf("ipc %s returned %d", path, resp.StatusCode)
	}
	if out != nil {
		return json.NewDecoder(resp.Body).Decode(out)
	}
	return nil
}

func (c *RemoteNodeClient) refreshState() error {
	return c.fetchState(true)
}

func (c *RemoteNodeClient) fetchState(asyncSessions bool) error {
	var dto ipcStateDTO
	if err := c.doJSON(http.MethodGet, "/ui/state", nil, &dto); err != nil {
		return err
	}
	var qrImg image.Image
	if dto.Pairing.URI != "" {
		c.mu.RLock()
		if dto.Pairing.URI == c.pairQRURI {
			qrImg = c.pairQR
		}
		c.mu.RUnlock()
		if qrImg == nil {
			qrImg = renderPairingQR(dto.Pairing.URI)
		}
	}

	c.mu.Lock()
	needSessions := !c.sessionsLoaded || dto.SessionsVersion != c.loadedVersion
	if c.sessionsLoaded && dto.SessionsVersion > c.loadedVersion {
		c.markDetailCacheStaleLocked(dto.SessionsVersion)
	}
	c.cfg = dto.Config
	c.identity = dto.Identity
	c.status = dto.Status
	c.hubStatus = dto.HubStatus
	c.pairCode = dto.Pairing.Code
	c.pairURI = dto.Pairing.URI
	c.pairExpiryMs = dto.Pairing.ExpiresAtMs
	c.pairQR = qrImg
	c.pairQRURI = dto.Pairing.URI
	c.toolStats = dto.ToolStats
	c.masters = dto.Masters
	c.pairedNodes = dto.PairedNodes
	if dto.NodeStates != nil {
		c.nodeStates = dto.NodeStates
	} else {
		c.nodeStates = make(map[string]hub.NodeRuntimeState)
	}
	if dto.CountsByNode != nil {
		c.countsByNode = dto.CountsByNode
	} else {
		c.countsByNode = make(map[string]int)
	}
	c.discoveryScanning = dto.DiscoveryScanning
	c.discoveredNodes = dto.DiscoveredNodes
	c.sessionsVersion = dto.SessionsVersion
	c.sessionCount = dto.SessionCount
	c.masterCount = dto.MasterCount
	c.isScanning = dto.IsScanning
	c.isSyncing = dto.IsSyncing
	c.cliInstalled = dto.CLIInstalled
	c.skillInstalled = dto.SkillInstalled
	if dto.Toast != "" && dto.ToastUntilMs > 0 {
		c.toastMsg = dto.Toast
		c.toastIsError = dto.ToastIsError
		c.toastUntil = time.UnixMilli(dto.ToastUntilMs)
	} else if c.toastMsg == "" || time.Now().After(c.toastUntil) {
		c.toastMsg = ""
		c.toastIsError = false
		c.toastUntil = time.Time{}
	}
	c.mu.Unlock()

	if asyncSessions && needSessions {
		c.triggerRefreshSessions()
	}
	return nil
}

func (c *RemoteNodeClient) triggerRefreshSessions() {
	c.mu.Lock()
	c.sessionsRetryNeeded = true
	if c.sessionsFetching {
		c.mu.Unlock()
		return
	}
	c.sessionsFetching = true
	c.mu.Unlock()

	go func() {
		backoff := 100 * time.Millisecond
		const maxBackoff = 2 * time.Second
		const maxConsecutiveErrs = 5
		consecutiveErrs := 0

		for {
			if c.sseCtx.Err() != nil {
				c.mu.Lock()
				c.sessionsFetching = false
				c.mu.Unlock()
				return
			}
			c.mu.Lock()
			c.sessionsRetryNeeded = false
			c.mu.Unlock()

			err := c.refreshSessions()
			if err == nil {
				consecutiveErrs = 0
				backoff = 100 * time.Millisecond
				if c.onChange != nil {
					c.onChange()
				}
				c.mu.Lock()
				again := c.sessionsRetryNeeded || !c.sessionsLoaded || c.loadedVersion < c.sessionsVersion
				if !again {
					c.sessionsFetching = false
					c.mu.Unlock()
					return
				}
				c.mu.Unlock()
				continue
			}

			fmt.Fprintf(os.Stderr, "PrismNode session fetch failed (retry %d/%d): %v\n", consecutiveErrs+1, maxConsecutiveErrs, err)
			consecutiveErrs++
			if consecutiveErrs >= maxConsecutiveErrs {
				c.mu.Lock()
				if !c.sessionsRetryNeeded {
					c.sessionsFetching = false
					c.mu.Unlock()
					return
				}
				consecutiveErrs = 0
				c.mu.Unlock()
			}
			timer := time.NewTimer(backoff)
			select {
			case <-c.sseCtx.Done():
				timer.Stop()
				c.mu.Lock()
				c.sessionsFetching = false
				c.mu.Unlock()
				return
			case <-timer.C:
			}
			backoff *= 2
			if backoff > maxBackoff {
				backoff = maxBackoff
			}
		}
	}()
}

func (c *RemoteNodeClient) refreshInterfaces() error {
	var list []protocol.NetworkInterfaceInfo
	if err := c.doJSON(http.MethodGet, "/ui/interfaces", nil, &list); err != nil {
		return err
	}
	c.mu.Lock()
	c.ifaces = list
	c.mu.Unlock()
	return nil
}

func (c *RemoteNodeClient) applySessionsDTO(dto ipcSessionsDTO) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	// Ignore stale out-of-order responses that would roll back newer summaries.
	if c.sessionsLoaded && dto.Version < c.loadedVersion {
		return false
	}
	if !c.sessionsLoaded || dto.Version != c.loadedVersion {
		c.markDetailCacheStaleLocked(dto.Version)
	}
	c.summaries = dto.Sessions
	c.loadedVersion = dto.Version
	c.sessionsLoaded = true
	c.summariesGen++
	if dto.Version >= c.sessionsVersion {
		c.sessionsVersion = dto.Version
		c.sessionCount = len(dto.Sessions)
	}
	return true
}

func (c *RemoteNodeClient) refreshSessions() error {
	var dto ipcSessionsDTO
	if err := c.doJSON(http.MethodGet, "/ui/sessions", nil, &dto); err != nil {
		return err
	}
	c.applySessionsDTO(dto)
	return nil
}

func (c *RemoteNodeClient) runSSELoop() {
	for c.sseCtx.Err() == nil {
		req, err := http.NewRequestWithContext(c.sseCtx, http.MethodGet, c.baseURL+"/ui/events", nil)
		if err != nil {
			return
		}
		req.Header.Set(headerUIToken, c.token)
		sseClient := &http.Client{}
		resp, err := sseClient.Do(req)
		if err != nil {
			if c.sseCtx.Err() != nil {
				return
			}
			// Parent daemon died — exit window cleanly.
			if c.onQuit != nil {
				c.onQuit()
			}
			return
		}
		scanner := bufio.NewScanner(resp.Body)
		for scanner.Scan() {
			line := scanner.Text()
			if !strings.HasPrefix(line, "data:") {
				continue
			}
			ev := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
			switch ev {
			case "state":
				if err := c.refreshState(); err == nil && c.onChange != nil {
					c.onChange()
				}
			case "focus":
				if c.onFocus != nil {
					c.onFocus()
				}
			case "quit":
				_ = resp.Body.Close()
				if c.onQuit != nil {
					c.onQuit()
				}
				return
			}
		}
		_ = resp.Body.Close()
		if c.sseCtx.Err() != nil {
			return
		}
		time.Sleep(250 * time.Millisecond)
	}
}

func (c *RemoteNodeClient) Config() config.NodeConfig {
	c.mu.RLock()
	defer c.mu.RUnlock()
	cp := c.cfg
	cp.EnabledTools = append([]string{}, c.cfg.EnabledTools...)
	cp.CustomDirs = append([]string{}, c.cfg.CustomDirs...)
	cp.CustomSources = append([]config.CustomSource{}, c.cfg.CustomSources...)
	cp.ExcludedPaths = append([]string{}, c.cfg.ExcludedPaths...)
	cp.PairedNodes = append([]config.PairedNode{}, c.cfg.PairedNodes...)
	return cp
}

func (c *RemoteNodeClient) Identity() protocol.NodeIdentity {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.identity
}

func (c *RemoteNodeClient) HubStatus() hub.StatusSnapshot {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.hubStatus
}

func (c *RemoteNodeClient) StatusSnapshot() (bool, int, string, string, bool, protocol.ServerStats) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.status.Running, c.status.Port, c.status.ErrMsg, c.status.TailscaleIP, c.status.AutoStart, c.status.Stats
}

func (c *RemoteNodeClient) BoundStatus() (string, string) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.status.BoundIP, c.status.BindInterface
}

func (c *RemoteNodeClient) NetworkInterfaces() []protocol.NetworkInterfaceInfo {
	c.mu.RLock()
	defer c.mu.RUnlock()
	cp := make([]protocol.NetworkInterfaceInfo, len(c.ifaces))
	copy(cp, c.ifaces)
	return cp
}

func (c *RemoteNodeClient) RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo {
	var list []protocol.NetworkInterfaceInfo
	if err := c.doJSON(http.MethodPost, "/ui/interfaces/refresh", nil, &list); err == nil {
		c.mu.Lock()
		c.ifaces = list
		c.mu.Unlock()
	}
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return c.NetworkInterfaces()
}

func (c *RemoteNodeClient) StartServer() error {
	err := c.doJSON(http.MethodPost, "/ui/server/start", nil, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) StopServer() {
	_ = c.doJSON(http.MethodPost, "/ui/server/stop", nil, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) StartGatewayServer() error {
	err := c.doJSON(http.MethodPost, "/ui/gateway/start", nil, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) StopGatewayServer() {
	_ = c.doJSON(http.MethodPost, "/ui/gateway/stop", nil, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) SetRoleMode(role string) error {
	err := c.doJSON(http.MethodPost, "/ui/role", map[string]string{"role": role}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) SetSyncMode(mode string) error {
	err := c.doJSON(http.MethodPost, "/ui/sync-mode", map[string]string{"sync_mode": mode}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) UpdateConfig(fn func(*config.NodeConfig)) error {
	next := c.Config()
	fn(&next)
	var saved config.NodeConfig
	if err := c.doJSON(http.MethodPost, "/ui/config", next, &saved); err != nil {
		_ = c.refreshState()
		_ = c.refreshInterfaces()
		if c.onChange != nil {
			c.onChange()
		}
		return err
	}
	c.mu.Lock()
	c.cfg = saved
	c.mu.Unlock()
	_ = c.refreshState()
	_ = c.refreshInterfaces()
	if c.onChange != nil {
		c.onChange()
	}
	return nil
}

func (c *RemoteNodeClient) ToggleAutoStart(enable bool) error {
	err := c.doJSON(http.MethodPost, "/ui/autostart", map[string]bool{"enable": enable}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) PairingSnapshot() (string, string, int, image.Image) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.pairCode == "" {
		return "", "", 0, nil
	}
	rem := int((c.pairExpiryMs - time.Now().UnixMilli()) / 1000)
	if rem <= 0 {
		return "", "", 0, nil
	}
	return c.pairCode, c.pairURI, rem, c.pairQR
}

func (c *RemoteNodeClient) GeneratePairingTicket() (string, string, error) {
	var resp ipcPairGenerateResp
	if err := c.doJSON(http.MethodPost, "/ui/pair/generate", nil, &resp); err != nil {
		return "", "", err
	}
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return resp.Code, resp.URI, nil
}

func (c *RemoteNodeClient) RevokePairingTicket() {
	_ = c.doJSON(http.MethodPost, "/ui/pair/revoke", nil, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) ScanAsync(forceClear bool) {
	_ = c.doJSON(http.MethodPost, "/ui/scan", map[string]bool{"forceClear": forceClear}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) SyncAllNodes(quickFlush, forceFullRescan bool) (int, error) {
	var resp ipcSyncResp
	err := c.doJSONWithClient(c.longClient, http.MethodPost, "/ui/sync/all", map[string]bool{
		"quickFlush":      quickFlush,
		"forceFullRescan": forceFullRescan,
	}, &resp)
	_ = c.refreshState()
	_ = c.refreshSessions()
	if c.onChange != nil {
		c.onChange()
	}
	return resp.Synced, err
}

func (c *RemoteNodeClient) SyncNode(nodeID string) (int, error) {
	var resp ipcSyncResp
	err := c.doJSONWithClient(c.longClient, http.MethodPost, "/ui/sync/node", map[string]string{"nodeId": nodeID}, &resp)
	_ = c.refreshState()
	_ = c.refreshSessions()
	if c.onChange != nil {
		c.onChange()
	}
	return resp.Synced, err
}

func (c *RemoteNodeClient) CheckNodesHealth(quickBudget bool) {
	_ = c.doJSON(http.MethodPost, "/ui/nodes/health", map[string]bool{"quickBudget": quickBudget}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) CheckNodesHealthIfStale(minAgeMs int64, forceBypassBackoff bool) {
	_ = c.doJSON(http.MethodPost, "/ui/nodes/health", map[string]any{
		"minAgeMs":           minAgeMs,
		"forceBypassBackoff": forceBypassBackoff,
	}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) SetUIVisible(visible bool) {
	_ = c.doJSON(http.MethodPost, "/ui/visibility", map[string]bool{"visible": visible}, nil)
}

func (c *RemoteNodeClient) IsSyncing() bool {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.isSyncing
}

func (c *RemoteNodeClient) PairedNodes() []config.PairedNode {
	c.mu.RLock()
	defer c.mu.RUnlock()
	cp := make([]config.PairedNode, len(c.pairedNodes))
	copy(cp, c.pairedNodes)
	return cp
}

func (c *RemoteNodeClient) NodeStates() map[string]hub.NodeRuntimeState {
	c.mu.RLock()
	defer c.mu.RUnlock()
	out := make(map[string]hub.NodeRuntimeState, len(c.nodeStates))
	for k, v := range c.nodeStates {
		out[k] = v
	}
	return out
}

func (c *RemoteNodeClient) PairByURI(uriOrHost, code string) (*config.PairedNode, error) {
	var paired config.PairedNode
	err := c.doJSON(http.MethodPost, "/ui/nodes/pair", map[string]string{
		"uriOrHost": uriOrHost,
		"code":      code,
	}, &paired)
	_ = c.refreshState()
	_ = c.refreshSessions()
	if c.onChange != nil {
		c.onChange()
	}
	if err != nil {
		return nil, err
	}
	return &paired, nil
}

func (c *RemoteNodeClient) PairDiscoveredNode(node protocol.DiscoveredNode, code string) (*config.PairedNode, error) {
	var paired config.PairedNode
	err := c.doJSON(http.MethodPost, "/ui/nodes/pair-discovered", map[string]any{
		"node": node,
		"code": code,
	}, &paired)
	_ = c.refreshState()
	_ = c.refreshSessions()
	if c.onChange != nil {
		c.onChange()
	}
	if err != nil {
		return nil, err
	}
	return &paired, nil
}

func (c *RemoteNodeClient) UnpairNode(nodeID string) error {
	err := c.doJSON(http.MethodPost, "/ui/nodes/unpair", map[string]string{"nodeId": nodeID}, nil)
	_ = c.refreshState()
	_ = c.refreshSessions()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) ToggleNodeEnabled(nodeID string, enabled bool) error {
	err := c.doJSON(http.MethodPost, "/ui/nodes/toggle", map[string]any{
		"nodeId":  nodeID,
		"enabled": enabled,
	}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) IsDiscoveryScanning() bool {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.discoveryScanning
}

func (c *RemoteNodeClient) SetDiscoveryScanning(enabled bool) error {
	err := c.doJSON(http.MethodPost, "/ui/discovery/toggle", map[string]bool{"enabled": enabled}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) TriggerDiscoveryRescan() {
	_ = c.doJSON(http.MethodPost, "/ui/discovery/rescan", nil, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) DiscoveredNodes() []protocol.DiscoveredNode {
	c.mu.RLock()
	defer c.mu.RUnlock()
	cp := make([]protocol.DiscoveredNode, len(c.discoveredNodes))
	copy(cp, c.discoveredNodes)
	return cp
}

func (c *RemoteNodeClient) IsScanning() bool {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.isScanning
}

func (c *RemoteNodeClient) SessionsVersion() uint64 {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.sessionsVersion
}

func (c *RemoteNodeClient) SessionCount() int {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.sessionCount
}

func (c *RemoteNodeClient) MasterCount() int {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.masterCount
}

func (c *RemoteNodeClient) SessionSummaries() []protocol.CanonicalSession {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.summaries
}

func (c *RemoteNodeClient) SessionSummariesWithVersion() (uint64, []protocol.CanonicalSession) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.summariesGen, c.summaries
}

func (c *RemoteNodeClient) QuerySessions(filter store.QueryFilter) (store.QueryResult, error) {
	var res store.QueryResult
	err := c.doJSON(http.MethodPost, "/ui/sessions/query", filter, &res)
	return res, err
}

func (c *RemoteNodeClient) CountsByNode() map[string]int {
	c.mu.RLock()
	defer c.mu.RUnlock()
	out := make(map[string]int, len(c.countsByNode))
	for k, v := range c.countsByNode {
		out[k] = v
	}
	return out
}

func (c *RemoteNodeClient) DistinctProjects(nodeID string) []string {
	var list []string
	path := "/ui/sessions/projects"
	if strings.TrimSpace(nodeID) != "" {
		path += "?node=" + url.QueryEscape(nodeID)
	}
	if err := c.doJSON(http.MethodGet, path, nil, &list); err != nil {
		return []string{}
	}
	return list
}

func (c *RemoteNodeClient) LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool) {
	if globalID == "" {
		return nil, false
	}
	now := time.Now()
	c.mu.RLock()
	curVer := c.effectiveSessionsVersionLocked()
	entry, hasEntry := c.detailEntries[globalID]
	var staleSess *protocol.CanonicalSession
	if hasEntry && entry != nil {
		entry.lastAccess.Store(c.detailAccessSeq.Add(1))
		if _, isFresh := c.detailCache[globalID]; isFresh && entry.fetchedVersion == curVer {
			sess := entry.sess
			c.mu.RUnlock()
			return sess, true
		}
		staleSess = entry.sess
	}
	if c.detailLoading[globalID] || now.Before(c.detailFailedAt[globalID]) {
		c.mu.RUnlock()
		if staleSess != nil {
			return staleSess, true
		}
		return nil, false
	}
	c.mu.RUnlock()

	c.mu.Lock()
	curVer = c.effectiveSessionsVersionLocked()
	if entry, ok := c.detailEntries[globalID]; ok && entry != nil {
		entry.lastAccess.Store(c.detailAccessSeq.Add(1))
		if _, isFresh := c.detailCache[globalID]; isFresh && entry.fetchedVersion == curVer {
			sess := entry.sess
			c.mu.Unlock()
			return sess, true
		}
		staleSess = entry.sess
	}
	if c.detailLoading[globalID] || now.Before(c.detailFailedAt[globalID]) {
		c.mu.Unlock()
		if staleSess != nil {
			return staleSess, true
		}
		return nil, false
	}
	c.detailLoading[globalID] = true
	fetchVer := curVer
	c.mu.Unlock()

	go func() {
		defer func() {
			c.mu.Lock()
			delete(c.detailLoading, globalID)
			c.mu.Unlock()
		}()
		var sess protocol.CanonicalSession
		path := "/ui/sessions/detail?id=" + url.QueryEscape(globalID)
		if err := c.doJSON(http.MethodGet, path, nil, &sess); err != nil {
			failNow := time.Now()
			c.mu.Lock()
			pruneExpiredCooldowns(c.detailFailedAt, failNow)
			c.detailFailedAt[globalID] = failNow.Add(detailErrorCooldown)
			c.mu.Unlock()
			return
		}
		c.mu.Lock()
		delete(c.detailFailedAt, globalID)
		var prev *protocol.CanonicalSession
		if existing := c.detailEntries[globalID]; existing != nil {
			prev = existing.sess
		} else {
			prev = staleSess
		}
		changed := prev == nil || sessionDetailChanged(prev, &sess)
		next := &sessionDetailEntry{
			sess:           &sess,
			fetchedVersion: fetchVer,
		}
		next.lastAccess.Store(c.detailAccessSeq.Add(1))
		c.detailEntries[globalID] = next
		if fetchVer >= c.effectiveSessionsVersionLocked() {
			c.detailCache[globalID] = &sess
		}
		evictLRUDetailEntry(c.detailEntries, c.detailCache, detailCacheCap)
		c.mu.Unlock()
		if changed && c.onChange != nil {
			c.onChange()
		}
	}()
	if staleSess != nil {
		return staleSess, true
	}
	return nil, false
}

func (c *RemoteNodeClient) ToolStats() []ToolStat {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.toolStats
}

func (c *RemoteNodeClient) Masters() []protocol.AuthorizedMaster {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.masters
}

func (c *RemoteNodeClient) RevokeMaster(masterID string) error {
	err := c.doJSON(http.MethodPost, "/ui/masters/revoke", map[string]any{"masterId": masterID}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) RevokeAllMasters() error {
	err := c.doJSON(http.MethodPost, "/ui/masters/revoke", map[string]any{"all": true}, nil)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return err
}

func (c *RemoteNodeClient) IsCLIInstalled() bool {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.cliInstalled
}

func (c *RemoteNodeClient) IsSkillInstalled() bool {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.skillInstalled
}

func (c *RemoteNodeClient) InstallCLIAndSkill() ([]string, []string, error) {
	var resp ipcInstallCLISkillResp
	err := c.doJSON(http.MethodPost, "/ui/cli-skill/install", nil, &resp)
	_ = c.refreshState()
	if c.onChange != nil {
		c.onChange()
	}
	return resp.CLIPaths, resp.SkillPaths, err
}

func (c *RemoteNodeClient) ExportSessionMarkdown(sess *protocol.CanonicalSession) (string, error) {
	if sess == nil {
		return "", errors.New("empty session")
	}
	var resp ipcExportResp
	if err := c.doJSON(http.MethodPost, "/ui/sessions/export", sess, &resp); err != nil {
		return "", err
	}
	return resp.Path, nil
}

func (c *RemoteNodeClient) OpenDataDir() error {
	return c.doJSON(http.MethodPost, "/ui/open-data-dir", nil, nil)
}

func (c *RemoteNodeClient) ShowToast(msg string) {
	c.mu.Lock()
	c.toastMsg = msg
	c.toastIsError = false
	c.toastUntil = time.Now().Add(3 * time.Second)
	c.mu.Unlock()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) ShowErrorToast(msg string) {
	c.mu.Lock()
	c.toastMsg = msg
	c.toastIsError = true
	c.toastUntil = time.Now().Add(3 * time.Second)
	c.mu.Unlock()
	if c.onChange != nil {
		c.onChange()
	}
}

func (c *RemoteNodeClient) ToastIsError() bool {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.toastMsg == "" || time.Now().After(c.toastUntil) {
		return false
	}
	return c.toastIsError
}

func (c *RemoteNodeClient) CurrentToast() string {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.toastMsg == "" || time.Now().After(c.toastUntil) {
		return ""
	}
	return c.toastMsg
}

func (c *RemoteNodeClient) RequestQuit() {
	_ = c.doJSON(http.MethodPost, "/ui/quit", nil, nil)
}
