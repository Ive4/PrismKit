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
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

const (
	envUIAddr     = "PRISM_NODE_UI_ADDR"
	envUIToken    = "PRISM_NODE_UI_TOKEN"
	headerUIToken = "X-Prism-UI-Token"
)

type ipcPairingDTO struct {
	Code         string `json:"code"`
	URI          string `json:"uri"`
	ExpiresAtMs  int64  `json:"expires_at_ms"`
	RemainingSec int    `json:"remaining_sec"`
}

type ipcToolStatDTO struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Count   int    `json:"count"`
	Enabled bool   `json:"enabled"`
}

type ipcStateDTO struct {
	Config          config.NodeConfig           `json:"config"`
	Identity        protocol.NodeIdentity       `json:"identity"`
	Status          StatusSnapshotData          `json:"status"`
	Pairing         ipcPairingDTO               `json:"pairing"`
	ToolStats       []ipcToolStatDTO            `json:"tool_stats"`
	Masters         []protocol.AuthorizedMaster `json:"masters"`
	SessionsVersion uint64                      `json:"sessions_version"`
	SessionCount    int                         `json:"session_count"`
	MasterCount     int                         `json:"master_count"`
	IsScanning      bool                        `json:"is_scanning"`
	Toast           string                      `json:"toast"`
	ToastUntilMs    int64                       `json:"toast_until_ms"`
}

type ipcSessionsDTO struct {
	Version  uint64                      `json:"version"`
	Sessions []protocol.CanonicalSession `json:"sessions"`
}

type ipcPairGenerateResp struct {
	Code string `json:"code"`
	URI  string `json:"uri"`
}

type uiIPCServer struct {
	app    *NodeApp
	token  string
	addr   string
	ln     net.Listener
	httpSv *http.Server
	onQuit func()

	mu      sync.Mutex
	clients map[chan string]struct{}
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
		clients: make(map[chan string]struct{}),
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/ui/state", s.auth(s.handleState))
	mux.HandleFunc("/ui/interfaces", s.auth(s.handleInterfaces))
	mux.HandleFunc("/ui/interfaces/refresh", s.auth(s.handleInterfacesRefresh))
	mux.HandleFunc("/ui/sessions", s.auth(s.handleSessions))
	mux.HandleFunc("/ui/sessions/detail", s.auth(s.handleSessionDetail))
	mux.HandleFunc("/ui/events", s.auth(s.handleEvents))
	mux.HandleFunc("/ui/server/start", s.auth(s.handleServerStart))
	mux.HandleFunc("/ui/server/stop", s.auth(s.handleServerStop))
	mux.HandleFunc("/ui/scan", s.auth(s.handleScan))
	mux.HandleFunc("/ui/pair/generate", s.auth(s.handlePairGenerate))
	mux.HandleFunc("/ui/pair/revoke", s.auth(s.handlePairRevoke))
	mux.HandleFunc("/ui/config", s.auth(s.handleConfig))
	mux.HandleFunc("/ui/autostart", s.auth(s.handleAutoStart))
	mux.HandleFunc("/ui/masters/revoke", s.auth(s.handleMastersRevoke))
	mux.HandleFunc("/ui/open-data-dir", s.auth(s.handleOpenDataDir))
	mux.HandleFunc("/ui/toast", s.auth(s.handleToast))
	mux.HandleFunc("/ui/quit", s.auth(s.handleQuit))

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
	for ch := range s.clients {
		close(ch)
		delete(s.clients, ch)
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
	for ch := range s.clients {
		select {
		case ch <- event:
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
	running, port, errMsg, tsIP, autoStart, stats := s.app.StatusSnapshot()
	boundIP, bindIface := s.app.BoundStatus()
	code, uri, rem, _ := s.app.PairingSnapshot()
	_, _, expiryMs := s.app.pairingExpiry()
	ts := s.app.ToolStats()
	toolDTOs := make([]ipcToolStatDTO, len(ts))
	for i, item := range ts {
		toolDTOs[i] = ipcToolStatDTO{
			ID:      item.ID,
			Name:    item.Name,
			Count:   item.Count,
			Enabled: item.Enabled,
		}
	}
	toastMsg, toastUntil := s.app.toastState()
	toastUntilMs := int64(0)
	if toastMsg != "" {
		toastUntilMs = toastUntil.UnixMilli()
	}
	return ipcStateDTO{
		Config:   s.app.Config(),
		Identity: s.app.Identity(),
		Status: StatusSnapshotData{
			Running:       running,
			Port:          port,
			ErrMsg:        errMsg,
			TailscaleIP:   tsIP,
			BoundIP:       boundIP,
			BindInterface: bindIface,
			AutoStart:     autoStart,
			Stats:         stats,
		},
		Pairing: ipcPairingDTO{
			Code:         code,
			URI:          uri,
			ExpiresAtMs:  expiryMs,
			RemainingSec: rem,
		},
		ToolStats:       toolDTOs,
		Masters:         s.app.Masters(),
		SessionsVersion: s.app.SessionsVersion(),
		SessionCount:    s.app.SessionCount(),
		MasterCount:     s.app.MasterCount(),
		IsScanning:      s.app.IsScanning(),
		Toast:           toastMsg,
		ToastUntilMs:    toastUntilMs,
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
	sess, ok := s.app.LoadSessionDetail(id)
	if !ok || sess == nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	writeJSON(w, http.StatusOK, sess)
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

	ch := make(chan string, 16)
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.clients[ch] = struct{}{}
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		delete(s.clients, ch)
		s.mu.Unlock()
	}()

	_, _ = fmt.Fprintf(w, "data: state\n\n")
	flusher.Flush()

	ctx := r.Context()
	for {
		select {
		case <-ctx.Done():
			return
		case ev, open := <-ch:
			if !open {
				return
			}
			_, _ = fmt.Fprintf(w, "data: %s\n\n", ev)
			flusher.Flush()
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
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	s.app.ShowToast(req.Message)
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
	baseURL  string
	token    string
	client   *http.Client
	sseCtx   context.Context
	cancel   context.CancelFunc
	onChange func()
	onFocus  func()
	onQuit   func()

	mu              sync.RWMutex
	cfg             config.NodeConfig
	identity        protocol.NodeIdentity
	status          StatusSnapshotData
	ifaces          []protocol.NetworkInterfaceInfo
	pairCode        string
	pairURI         string
	pairExpiryMs    int64
	pairQR          image.Image
	pairQRURI       string
	toolStats       []ToolStat
	masters         []protocol.AuthorizedMaster
	sessionsVersion uint64
	sessionCount    int
	masterCount     int
	summaries       []protocol.CanonicalSession
	loadedVersion   uint64
	isScanning      bool
	toastMsg        string
	toastUntil      time.Time

	detailCache   map[string]*protocol.CanonicalSession
	detailOrder   []string
	detailLoading map[string]bool
}

func NewRemoteNodeClient(addr, token string, onChange, onFocus, onQuit func()) (*RemoteNodeClient, error) {
	if addr == "" || token == "" {
		return nil, errors.New("missing IPC address or token")
	}
	ctx, cancel := context.WithCancel(context.Background())
	c := &RemoteNodeClient{
		baseURL:       "http://" + addr,
		token:         token,
		client:        &http.Client{Timeout: 8 * time.Second},
		sseCtx:        ctx,
		cancel:        cancel,
		onChange:      onChange,
		onFocus:       onFocus,
		onQuit:        onQuit,
		detailCache:   make(map[string]*protocol.CanonicalSession),
		detailLoading: make(map[string]bool),
	}
	if err := c.refreshState(); err != nil {
		cancel()
		return nil, err
	}
	_ = c.refreshInterfaces()
	_ = c.refreshSessions()
	go c.runSSELoop()
	return c, nil
}

func (c *RemoteNodeClient) Close() {
	c.cancel()
}

func (c *RemoteNodeClient) doJSON(method, path string, body any, out any) error {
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
	resp, err := c.client.Do(req)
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
	ts := make([]ToolStat, len(dto.ToolStats))
	for i, item := range dto.ToolStats {
		ts[i] = ToolStat{ID: item.ID, Name: item.Name, Count: item.Count, Enabled: item.Enabled}
	}

	c.mu.Lock()
	needSessions := dto.SessionsVersion != c.loadedVersion
	if needSessions {
		clear(c.detailCache)
		c.detailOrder = nil
	}
	c.cfg = dto.Config
	c.identity = dto.Identity
	c.status = dto.Status
	c.pairCode = dto.Pairing.Code
	c.pairURI = dto.Pairing.URI
	c.pairExpiryMs = dto.Pairing.ExpiresAtMs
	c.pairQR = qrImg
	c.pairQRURI = dto.Pairing.URI
	c.toolStats = ts
	c.masters = dto.Masters
	c.sessionsVersion = dto.SessionsVersion
	c.sessionCount = dto.SessionCount
	c.masterCount = dto.MasterCount
	c.isScanning = dto.IsScanning
	if dto.Toast != "" && dto.ToastUntilMs > 0 {
		c.toastMsg = dto.Toast
		c.toastUntil = time.UnixMilli(dto.ToastUntilMs)
	} else {
		c.toastMsg = ""
		c.toastUntil = time.Time{}
	}
	c.mu.Unlock()

	if needSessions {
		go func() {
			if err := c.refreshSessions(); err == nil && c.onChange != nil {
				c.onChange()
			}
		}()
	}
	return nil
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

func (c *RemoteNodeClient) refreshSessions() error {
	var dto ipcSessionsDTO
	if err := c.doJSON(http.MethodGet, "/ui/sessions", nil, &dto); err != nil {
		return err
	}
	c.mu.Lock()
	if dto.Version != c.loadedVersion {
		clear(c.detailCache)
		c.detailOrder = nil
	}
	c.summaries = dto.Sessions
	c.loadedVersion = dto.Version
	c.sessionsVersion = dto.Version
	c.sessionCount = len(dto.Sessions)
	c.mu.Unlock()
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
	cp.ExcludedPaths = append([]string{}, c.cfg.ExcludedPaths...)
	return cp
}

func (c *RemoteNodeClient) Identity() protocol.NodeIdentity {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.identity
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

func (c *RemoteNodeClient) LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool) {
	if globalID == "" {
		return nil, false
	}
	c.mu.Lock()
	if sess, ok := c.detailCache[globalID]; ok {
		c.mu.Unlock()
		return sess, true
	}
	if c.detailLoading[globalID] {
		c.mu.Unlock()
		return nil, false
	}
	c.detailLoading[globalID] = true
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
			return
		}
		c.mu.Lock()
		// Keep a tiny LRU cache (max 4 full sessions) to bound window RAM.
		if _, exists := c.detailCache[globalID]; !exists {
			c.detailOrder = append(c.detailOrder, globalID)
			for len(c.detailOrder) > 4 {
				evict := c.detailOrder[0]
				c.detailOrder = c.detailOrder[1:]
				delete(c.detailCache, evict)
			}
		}
		c.detailCache[globalID] = &sess
		c.mu.Unlock()
		if c.onChange != nil {
			c.onChange()
		}
	}()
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

func (c *RemoteNodeClient) OpenDataDir() error {
	return c.doJSON(http.MethodPost, "/ui/open-data-dir", nil, nil)
}

func (c *RemoteNodeClient) ShowToast(msg string) {
	c.mu.Lock()
	c.toastMsg = msg
	c.toastUntil = time.Now().Add(3 * time.Second)
	c.mu.Unlock()
	if c.onChange != nil {
		c.onChange()
	}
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
