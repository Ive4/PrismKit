// SPDX-License-Identifier: MIT
package gateway

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

const DefaultPort = 11436

var errRequestTooLarge = errors.New("request entity too large")

// QueryFilter mirrors Mac AISessionQueryFilter for L1 digest/search routes.
type QueryFilter struct {
	Query   string
	NodeID  string
	Tools   []string
	Project string
	Days    int
	Limit   int
}

// ToolStat describes per-tool detection and indexed counts.
type ToolStat struct {
	Tool         string `json:"tool"`
	DisplayName  string `json:"display_name"`
	Detected     bool   `json:"detected"`
	SessionCount int    `json:"session_count"`
}

// StatusResponse is returned by GET /v1/sessions/status.
type StatusResponse struct {
	OK                bool           `json:"ok"`
	Enabled           bool           `json:"enabled"`
	RoleMode          string         `json:"role_mode"`
	SyncMode          string         `json:"sync_mode"`
	GatewayPort       int            `json:"gateway_port"`
	WorkerPort        int            `json:"worker_port,omitempty"`
	WorkerRunning     bool           `json:"worker_running"`
	RelayEnabled      bool           `json:"relay_enabled"`
	LocalNodeID       string         `json:"local_node_id"`
	NodeName          string         `json:"node_name"`
	Platform          string         `json:"platform"`
	TotalSessionCount int            `json:"total_session_count"`
	LocalSessionCount int            `json:"local_session_count"`
	PairedNodeCount   int            `json:"paired_node_count"`
	OnlineNodeCount   int            `json:"online_node_count"`
	CountsByTool      map[string]int `json:"counts_by_tool"`
	ToolStats         []ToolStat     `json:"tool_stats,omitempty"`
	Mode              string         `json:"mode,omitempty"`
}

// SyncResponse is returned by POST /v1/sessions/sync.
type SyncResponse struct {
	OK             bool   `json:"ok"`
	Full           bool   `json:"full,omitempty"`
	SyncedSessions int    `json:"synced_sessions,omitempty"`
	Error          string `json:"error,omitempty"`
}

// DigestItem is a single L1 session summary matching Mac AISessionDigestItem.
type DigestItem struct {
	GlobalID        string   `json:"global_id"`
	NodeID          string   `json:"node_id"`
	NodeName        string   `json:"node_name"`
	Tool            string   `json:"tool"`
	ViaOrchestrator string   `json:"via_orchestrator,omitempty"`
	ProjectName     string   `json:"project_name"`
	ProjectPath     string   `json:"project_path"`
	Title           string   `json:"title"`
	TurnCount       int      `json:"turn_count"`
	UpdatedAtMs     int64    `json:"updated_at_ms"`
	Models          []string `json:"models"`
	Snippet         string   `json:"snippet"`
}

// DigestResponse is returned by GET /v1/sessions/digest and /v1/sessions/search.
type DigestResponse struct {
	OK           bool         `json:"ok"`
	Query        string       `json:"query"`
	TotalMatched int          `json:"total_matched"`
	FlushedNodes bool         `json:"flushed_nodes"`
	Items        []DigestItem `json:"items"`
}

// OutlineTurn is a single L2 turn preview matching Mac AISessionOutlineTurn.
type OutlineTurn struct {
	TurnIndex        int    `json:"turn_index"`
	TimestampMs      int64  `json:"timestamp_ms"`
	UserPreview      string `json:"user_preview"`
	AssistantPreview string `json:"assistant_preview"`
	ToolCount        int    `json:"tool_count"`
	ApproxChars      int    `json:"approx_chars"`
}

// OutlineResponse is returned by GET /v1/sessions/outline.
type OutlineResponse struct {
	OK              bool          `json:"ok"`
	GlobalID        string        `json:"global_id"`
	NodeID          string        `json:"node_id"`
	NodeName        string        `json:"node_name"`
	Tool            string        `json:"tool"`
	ViaOrchestrator string        `json:"via_orchestrator,omitempty"`
	ProjectName     string        `json:"project_name"`
	ProjectPath     string        `json:"project_path"`
	GitBranch       string        `json:"git_branch"`
	Title           string        `json:"title"`
	Models          []string      `json:"models"`
	TouchedFiles    []string      `json:"touched_files"`
	StartedAtMs     int64         `json:"started_at_ms"`
	UpdatedAtMs     int64         `json:"updated_at_ms"`
	TurnCount       int           `json:"turn_count"`
	Outline         []OutlineTurn `json:"outline"`
}

// ExcerptResponse is returned by GET /v1/sessions/excerpt.
type ExcerptResponse struct {
	OK        bool                     `json:"ok"`
	GlobalID  string                   `json:"global_id"`
	Title     string                   `json:"title"`
	Tool      string                   `json:"tool"`
	NodeName  string                   `json:"node_name"`
	FromTurn  int                      `json:"from_turn"`
	ToTurn    int                      `json:"to_turn"`
	MaxChars  int                      `json:"max_chars"`
	Truncated bool                     `json:"truncated"`
	Turns     []protocol.CanonicalTurn `json:"turns"`
}

// HandoffResponse is returned by GET /v1/sessions/handoff.
type HandoffResponse struct {
	OK       bool   `json:"ok"`
	GlobalID string `json:"global_id"`
	Markdown string `json:"markdown"`
}

// ControlHealthResponse is returned by GET /v1/control/health.
type ControlHealthResponse struct {
	OK          bool   `json:"ok"`
	PID         int    `json:"pid"`
	RoleMode    string `json:"role_mode"`
	UICapable   bool   `json:"ui_capable"`
	GatewayPort int    `json:"gateway_port,omitempty"`
}

// Delegate supplies session queries, sync, and status to the loopback HTTP gateway.
type Delegate interface {
	GatewayStatus(ctx context.Context) StatusResponse
	GatewaySync(ctx context.Context, quickFlush bool, forceFullRescan bool) SyncResponse
	GatewayDigest(ctx context.Context, filter QueryFilter, quickFlush bool) DigestResponse
	GatewayOutline(ctx context.Context, globalID string) (*OutlineResponse, bool)
	GatewayExcerpt(ctx context.Context, globalID string, fromTurn, toTurn, maxChars int) (*ExcerptResponse, bool)
	GatewayHandoff(ctx context.Context, globalID string, lastTurns int) (*HandoffResponse, bool)
}

// MemoryDelegate supplies AI Memory & LLM Wiki operations to the loopback HTTP gateway.
type MemoryDelegate interface {
	Status() memory.StatusSummary
	Reindex(forceFull bool) (memory.ReindexResult, error)
	Context(project string, maxChars int) (memory.ContextResponse, bool)
	Search(filter memory.SearchFilter) memory.SearchResponse
	GetNote(ref string, maxChars int) (*memory.NoteRecord, bool)
	GetLinks(ref string) (*memory.LinksResponse, bool)
	Propose(req memory.ProposeRequest) (memory.InboxItem, error)
	ListInbox(status string, limit int) []memory.InboxItem
	UpdateInboxItem(req memory.InboxUpdateRequest) (memory.InboxItem, error)
	UpdateInboxStatus(id, status string) bool
	MarkPendingInboxApplied() int
	Lint() (memory.LintReport, bool)
	PrepareDailyWithOptions(opts memory.DailyBundleOptions) (memory.DailyBundle, error)
	PrepareWeeklyWithOptions(opts memory.WeeklyBundleOptions) (memory.WeeklyBundle, error)
	Verify() (memory.VerifyReport, bool)
	Diff() (memory.DiffReport, bool)
	CommitDaily(req memory.CommitRequest) (memory.CommitResponse, error)
	Runs(limit int) []memory.RunRecord
}

// ServerConfig configures the loopback-only HTTP gateway server.
type ServerConfig struct {
	Delegate       Delegate
	MemoryDelegate MemoryDelegate
	RoleMode       func() string
	UICapable      bool
	OnOpenUI       func() error
	OnShutdown     func()
}

// Server serves the loopback-only PrismNode HTTP Gateway (`127.0.0.1:<port>`).
type Server struct {
	mu         sync.RWMutex
	cfg        ServerConfig
	httpServer *http.Server
	listener   net.Listener
	boundPort  int
	running    bool
}

// NewServer constructs a Gateway HTTP server.
func NewServer(cfg ServerConfig) *Server {
	return &Server{cfg: cfg}
}

// SetDelegate replaces the active gateway delegate.
func (s *Server) SetDelegate(d Delegate) {
	s.mu.Lock()
	s.cfg.Delegate = d
	s.mu.Unlock()
}

// SetMemoryDelegate replaces the active AI Memory gateway delegate.
func (s *Server) SetMemoryDelegate(d MemoryDelegate) {
	s.mu.Lock()
	s.cfg.MemoryDelegate = d
	s.mu.Unlock()
}

// SetControlCallbacks updates the UI/shutdown control callbacks and UICapable flag.
func (s *Server) SetControlCallbacks(uiCapable bool, onOpenUI func() error, onShutdown func()) {
	s.mu.Lock()
	s.cfg.UICapable = uiCapable
	s.cfg.OnOpenUI = onOpenUI
	s.cfg.OnShutdown = onShutdown
	s.mu.Unlock()
}

// Start binds strictly to 127.0.0.1:<port> (port=0 picks an ephemeral port) and starts serving.
func (s *Server) Start(port int) error {
	if port < 0 || port > 65535 {
		return fmt.Errorf("invalid gateway port: %d", port)
	}
	s.mu.Lock()
	if s.running && (port == 0 || s.boundPort == port) {
		s.mu.Unlock()
		return nil
	}
	s.mu.Unlock()

	if s.IsRunning() {
		_ = s.Stop(context.Background())
	}

	addr := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	tcpAddr, ok := ln.Addr().(*net.TCPAddr)
	if !ok {
		_ = ln.Close()
		return fmt.Errorf("unexpected listener address type %T", ln.Addr())
	}

	hs := &http.Server{
		Handler:           s,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	s.mu.Lock()
	s.listener = ln
	s.httpServer = hs
	s.boundPort = tcpAddr.Port
	s.running = true
	s.mu.Unlock()

	go func() {
		_ = hs.Serve(ln)
		s.mu.Lock()
		if s.httpServer == hs {
			s.running = false
			s.boundPort = 0
			s.httpServer = nil
			s.listener = nil
		}
		s.mu.Unlock()
	}()
	return nil
}

// Stop gracefully shuts down the gateway HTTP server.
func (s *Server) Stop(ctx context.Context) error {
	s.mu.Lock()
	hs := s.httpServer
	s.httpServer = nil
	s.listener = nil
	s.running = false
	s.boundPort = 0
	s.mu.Unlock()

	if hs == nil {
		return nil
	}
	if ctx == nil {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
	}
	return hs.Shutdown(ctx)
}

// IsRunning reports whether the gateway server is currently listening.
func (s *Server) IsRunning() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.running
}

// BoundPort returns the actual TCP port the gateway is listening on (0 if stopped).
func (s *Server) BoundPort() int {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.boundPort
}

// ServeHTTP enforces loopback-only access, cross-origin POST protection, and routes all gateway endpoints.
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if !isLoopbackRemoteAddr(r.RemoteAddr) {
		writeError(w, http.StatusForbidden, "Loopback clients only")
		return
	}

	// Block cross-origin browser mutations (mirrors Mac AISessionGatewayServer.swift).
	if r.Method == http.MethodPost {
		origin := strings.ToLower(strings.TrimSpace(r.Header.Get("Origin")))
		if strings.HasPrefix(origin, "http://") || strings.HasPrefix(origin, "https://") {
			writeError(w, http.StatusForbidden, "Cross-origin browser request rejected")
			return
		}
	}

	s.mu.RLock()
	cfg := s.cfg
	boundPort := s.boundPort
	s.mu.RUnlock()

	path := r.URL.Path

	// Control routes work even if delegate is temporarily nil.
	switch {
	case r.Method == http.MethodGet && path == "/v1/control/health":
		roleMode := ""
		if cfg.RoleMode != nil {
			roleMode = cfg.RoleMode()
		} else if cfg.Delegate != nil {
			roleMode = cfg.Delegate.GatewayStatus(r.Context()).RoleMode
		}
		writeJSON(w, http.StatusOK, ControlHealthResponse{
			OK:          true,
			PID:         os.Getpid(),
			RoleMode:    roleMode,
			UICapable:   cfg.UICapable,
			GatewayPort: boundPort,
		})
		return

	case r.Method == http.MethodPost && path == "/v1/control/open-ui":
		if cfg.OnOpenUI == nil {
			writeError(w, http.StatusNotImplemented, "UI control not available in headless mode")
			return
		}
		if err := cfg.OnOpenUI(); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
		return

	case r.Method == http.MethodPost && path == "/v1/control/shutdown":
		if cfg.OnShutdown == nil {
			writeError(w, http.StatusNotImplemented, "Shutdown callback not configured")
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
		go cfg.OnShutdown()
		return
	}

	if strings.HasPrefix(path, "/v1/memory/") {
		s.serveMemory(w, r, cfg.MemoryDelegate, path)
		return
	}

	if cfg.Delegate == nil {
		writeError(w, http.StatusServiceUnavailable, "Sessions gateway delegate unavailable")
		return
	}

	q := r.URL.Query()

	switch {
	case r.Method == http.MethodGet && (path == "/v1/sessions/status" || path == "/health"):
		st := cfg.Delegate.GatewayStatus(r.Context())
		st.OK = true
		if boundPort > 0 {
			st.GatewayPort = boundPort
		}
		if st.CountsByTool == nil {
			st.CountsByTool = map[string]int{}
		}
		writeJSON(w, http.StatusOK, st)

	case r.Method == http.MethodPost && path == "/v1/sessions/sync":
		full := parseBoolQuery(q.Get("full"))
		resp := cfg.Delegate.GatewaySync(r.Context(), false, full)
		writeJSON(w, http.StatusOK, resp)

	case r.Method == http.MethodGet && (path == "/v1/sessions/digest" || path == "/v1/sessions/search"):
		var tools []string
		for _, raw := range strings.Split(q.Get("tool"), ",") {
			if t := strings.ToLower(strings.TrimSpace(raw)); t != "" {
				tools = append(tools, t)
			}
		}
		days, _ := strconv.Atoi(strings.TrimSpace(q.Get("days")))
		limit := 20
		if rawLimit := strings.TrimSpace(q.Get("limit")); rawLimit != "" {
			if v, err := strconv.Atoi(rawLimit); err == nil && v > 0 {
				limit = v
			}
		}
		filter := QueryFilter{
			Query:   q.Get("q"),
			NodeID:  strings.TrimSpace(q.Get("node")),
			Tools:   tools,
			Project: strings.TrimSpace(q.Get("project")),
			Days:    days,
			Limit:   limit,
		}
		noFlush := parseBoolQuery(q.Get("no_flush"))
		resp := cfg.Delegate.GatewayDigest(r.Context(), filter, !noFlush)
		if resp.Items == nil {
			resp.Items = []DigestItem{}
		}
		for i := range resp.Items {
			if resp.Items[i].Models == nil {
				resp.Items[i].Models = []string{}
			}
		}
		writeJSON(w, http.StatusOK, resp)

	case r.Method == http.MethodGet && path == "/v1/sessions/outline":
		id := strings.TrimSpace(q.Get("id"))
		if id == "" {
			writeError(w, http.StatusBadRequest, "Missing required query parameter: id")
			return
		}
		outline, ok := cfg.Delegate.GatewayOutline(r.Context(), id)
		if !ok || outline == nil {
			writeError(w, http.StatusNotFound, "Session not found: "+id)
			return
		}
		if outline.Models == nil {
			outline.Models = []string{}
		}
		if outline.TouchedFiles == nil {
			outline.TouchedFiles = []string{}
		}
		if outline.Outline == nil {
			outline.Outline = []OutlineTurn{}
		}
		writeJSON(w, http.StatusOK, outline)

	case r.Method == http.MethodGet && path == "/v1/sessions/excerpt":
		id := strings.TrimSpace(q.Get("id"))
		if id == "" {
			writeError(w, http.StatusBadRequest, "Missing required query parameter: id")
			return
		}
		fromTurn := 1
		if raw := strings.TrimSpace(q.Get("from")); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil {
				fromTurn = v
			}
		}
		toTurn := fromTurn + 3
		if raw := strings.TrimSpace(q.Get("to")); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil {
				toTurn = v
			}
		}
		maxChars := 6000
		if raw := strings.TrimSpace(q.Get("max_chars")); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil {
				maxChars = v
			}
		}
		excerpt, ok := cfg.Delegate.GatewayExcerpt(r.Context(), id, fromTurn, toTurn, maxChars)
		if !ok || excerpt == nil {
			writeError(w, http.StatusNotFound, "Session not found: "+id)
			return
		}
		if excerpt.Turns == nil {
			excerpt.Turns = []protocol.CanonicalTurn{}
		}
		for i := range excerpt.Turns {
			if excerpt.Turns[i].ToolSummary == nil {
				excerpt.Turns[i].ToolSummary = []string{}
			}
		}
		writeJSON(w, http.StatusOK, excerpt)

	case r.Method == http.MethodGet && path == "/v1/sessions/handoff":
		id := strings.TrimSpace(q.Get("id"))
		if id == "" {
			writeError(w, http.StatusBadRequest, "Missing required query parameter: id")
			return
		}
		lastTurns := 4
		rawLast := strings.TrimSpace(q.Get("last_turns"))
		if rawLast == "" {
			rawLast = strings.TrimSpace(q.Get("last"))
		}
		if rawLast != "" {
			if v, err := strconv.Atoi(rawLast); err == nil {
				lastTurns = v
			}
		}
		handoff, ok := cfg.Delegate.GatewayHandoff(r.Context(), id, lastTurns)
		if !ok || handoff == nil {
			writeError(w, http.StatusNotFound, "Session not found: "+id)
			return
		}
		writeJSON(w, http.StatusOK, handoff)

	default:
		writeError(w, http.StatusNotFound, "Endpoint not found: "+path)
	}
}

func (s *Server) serveMemory(w http.ResponseWriter, r *http.Request, md MemoryDelegate, path string) {
	if md == nil {
		writeError(w, http.StatusServiceUnavailable, "Memory gateway delegate unavailable")
		return
	}
	q := r.URL.Query()
	readBody := func() ([]byte, error) {
		defer r.Body.Close()
		const maxBodyBytes = 4 << 20
		if r.ContentLength > maxBodyBytes {
			return nil, errRequestTooLarge
		}
		data, err := io.ReadAll(io.LimitReader(r.Body, maxBodyBytes+1))
		if err != nil {
			return nil, err
		}
		if len(data) > maxBodyBytes {
			return nil, errRequestTooLarge
		}
		return data, nil
	}
	handleBodyErr := func(err error) {
		if err == errRequestTooLarge {
			writeError(w, http.StatusRequestEntityTooLarge, "Request entity too large")
			return
		}
		writeError(w, http.StatusBadRequest, err.Error())
	}

	switch {
	case r.Method == http.MethodGet && path == "/v1/memory/status":
		writeJSON(w, http.StatusOK, md.Status())

	case r.Method == http.MethodPost && path == "/v1/memory/reindex":
		full := parseBoolQuery(q.Get("full"))
		res, err := md.Reindex(full)
		if err != nil {
			writeJSON(w, http.StatusOK, map[string]any{"ok": false, "error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, res)

	case r.Method == http.MethodGet && path == "/v1/memory/context":
		maxChars := 8000
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("max_chars"))); err == nil && v > 0 {
			maxChars = v
		}
		resp, ok := md.Context(q.Get("project"), maxChars)
		if !ok {
			writeError(w, http.StatusNotFound, "Vault directory not found")
			return
		}
		writeJSON(w, http.StatusOK, resp)

	case r.Method == http.MethodGet && path == "/v1/memory/search":
		limit := 20
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("limit"))); err == nil && v > 0 {
			limit = v
		}
		var reviewed *bool
		if raw := strings.ToLower(strings.TrimSpace(q.Get("reviewed"))); raw != "" {
			switch raw {
			case "true", "1", "yes":
				b := true
				reviewed = &b
			case "false", "0", "no":
				b := false
				reviewed = &b
			}
		}
		hops := 0
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("hops"))); err == nil && v > 0 {
			hops = v
		}
		mode := strings.TrimSpace(q.Get("mode"))
		rerank := strings.TrimSpace(q.Get("rerank"))
		resp := md.Search(memory.SearchFilter{
			Query:    q.Get("q"),
			Layer:    q.Get("layer"),
			NoteType: q.Get("type"),
			Tag:      q.Get("tag"),
			Reviewed: reviewed,
			Smart:    q.Get("smart"),
			Limit:    limit,
			Hops:     hops,
			Mode:     mode,
			Rerank:   rerank,
		})
		writeJSON(w, http.StatusOK, resp)

	case r.Method == http.MethodGet && (path == "/v1/memory/note" || path == "/v1/memory/get"):
		ref := strings.TrimSpace(q.Get("ref"))
		if ref == "" {
			ref = strings.TrimSpace(q.Get("path"))
		}
		if ref == "" {
			writeError(w, http.StatusBadRequest, "Missing required query parameter: ref")
			return
		}
		maxChars := 20000
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("max_chars"))); err == nil && v > 0 {
			maxChars = v
		}
		note, ok := md.GetNote(ref, maxChars)
		if !ok || note == nil {
			writeError(w, http.StatusNotFound, "Note not found: "+ref)
			return
		}
		writeJSON(w, http.StatusOK, note)

	case r.Method == http.MethodGet && path == "/v1/memory/links":
		ref := strings.TrimSpace(q.Get("ref"))
		if ref == "" {
			ref = strings.TrimSpace(q.Get("path"))
		}
		if ref == "" {
			writeError(w, http.StatusBadRequest, "Missing required query parameter: ref")
			return
		}
		links, ok := md.GetLinks(ref)
		if !ok || links == nil {
			writeError(w, http.StatusNotFound, "Note not found: "+ref)
			return
		}
		writeJSON(w, http.StatusOK, links)

	case r.Method == http.MethodPost && path == "/v1/memory/propose":
		body, err := readBody()
		if err != nil {
			handleBodyErr(err)
			return
		}
		var req memory.ProposeRequest
		if err := memory.DecodeJSON(body, &req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		item, err := md.Propose(req)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, item)

	case r.Method == http.MethodGet && path == "/v1/memory/inbox":
		statusFilter := q.Get("status")
		if statusFilter == "" {
			statusFilter = memory.InboxPending
		}
		limit := 100
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("limit"))); err == nil && v > 0 {
			limit = v
		}
		items := md.ListInbox(statusFilter, limit)
		if items == nil {
			items = []memory.InboxItem{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "items": items})

	case r.Method == http.MethodPost && path == "/v1/memory/inbox/update":
		body, err := readBody()
		if err != nil {
			handleBodyErr(err)
			return
		}
		var req memory.InboxUpdateRequest
		if err := memory.DecodeJSON(body, &req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		item, err := md.UpdateInboxItem(req)
		if err != nil {
			if strings.Contains(strings.ToLower(err.Error()), "not found") {
				writeError(w, http.StatusNotFound, err.Error())
			} else {
				writeError(w, http.StatusBadRequest, err.Error())
			}
			return
		}
		writeJSON(w, http.StatusOK, item)

	case r.Method == http.MethodPost && path == "/v1/memory/inbox/status":
		body, err := readBody()
		if err != nil {
			handleBodyErr(err)
			return
		}
		var req memory.InboxStatusRequest
		if err := memory.DecodeJSON(body, &req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		if strings.TrimSpace(req.ID) == "" || strings.TrimSpace(req.Status) == "" {
			writeError(w, http.StatusBadRequest, "id and status are required")
			return
		}
		if !md.UpdateInboxStatus(req.ID, req.Status) {
			writeError(w, http.StatusBadRequest, "Failed to update inbox status (invalid id or status)")
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "id": req.ID, "status": req.Status})

	case r.Method == http.MethodPost && path == "/v1/memory/inbox/mark-applied":
		count := md.MarkPendingInboxApplied()
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "count": count})

	case r.Method == http.MethodGet && path == "/v1/memory/lint":
		report, ok := md.Lint()
		if !ok {
			writeError(w, http.StatusNotFound, "Vault directory not found")
			return
		}
		writeJSON(w, http.StatusOK, report)

	case (r.Method == http.MethodPost || r.Method == http.MethodGet) && path == "/v1/memory/prepare-daily":
		var since *int64
		var days *int
		targetDate := ""
		limit := 50
		if r.Method == http.MethodPost {
			body, err := readBody()
			if err != nil {
				handleBodyErr(err)
				return
			}
			if len(body) > 0 {
				var req struct {
					SinceCursorMs *int64 `json:"since_cursor_ms,omitempty"`
					Days          *int   `json:"days,omitempty"`
					Limit         int    `json:"limit,omitempty"`
					Date          string `json:"date,omitempty"`
					TargetDate    string `json:"target_date,omitempty"`
				}
				if json.Unmarshal(body, &req) == nil {
					since = req.SinceCursorMs
					days = req.Days
					if req.Limit > 0 {
						limit = req.Limit
					}
					if strings.TrimSpace(req.Date) != "" {
						targetDate = strings.TrimSpace(req.Date)
					} else if strings.TrimSpace(req.TargetDate) != "" {
						targetDate = strings.TrimSpace(req.TargetDate)
					}
				}
			}
		}
		if since == nil {
			rawSince := strings.TrimSpace(q.Get("since"))
			if rawSince == "" {
				rawSince = strings.TrimSpace(q.Get("since_cursor_ms"))
			}
			if v, err := strconv.ParseInt(rawSince, 10, 64); err == nil {
				since = &v
			}
		}
		if days == nil {
			if v, err := strconv.Atoi(strings.TrimSpace(q.Get("days"))); err == nil && v > 0 {
				days = &v
			}
		}
		if targetDate == "" {
			if rawDate := strings.TrimSpace(q.Get("date")); rawDate != "" {
				targetDate = rawDate
			} else if rawTarget := strings.TrimSpace(q.Get("target_date")); rawTarget != "" {
				targetDate = rawTarget
			}
		}
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("limit"))); err == nil && v > 0 {
			limit = v
		}
		bundle, err := md.PrepareDailyWithOptions(memory.DailyBundleOptions{
			SinceCursorMs: since,
			Days:          days,
			TargetDate:    targetDate,
			Limit:         limit,
		})
		if err != nil {
			writeError(w, http.StatusNotFound, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, bundle)

	case (r.Method == http.MethodPost || r.Method == http.MethodGet) && path == "/v1/memory/prepare-weekly":
		days := 7
		targetWeek := ""
		if r.Method == http.MethodPost {
			body, err := readBody()
			if err != nil {
				handleBodyErr(err)
				return
			}
			if len(body) > 0 {
				var req struct {
					Days       int    `json:"days,omitempty"`
					Week       string `json:"week,omitempty"`
					TargetWeek string `json:"target_week,omitempty"`
				}
				if json.Unmarshal(body, &req) == nil {
					if req.Days > 0 {
						days = req.Days
					}
					if strings.TrimSpace(req.Week) != "" {
						targetWeek = strings.TrimSpace(req.Week)
					} else if strings.TrimSpace(req.TargetWeek) != "" {
						targetWeek = strings.TrimSpace(req.TargetWeek)
					}
				}
			}
		}
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("days"))); err == nil && v > 0 {
			days = v
		}
		if targetWeek == "" {
			if rawWeek := strings.TrimSpace(q.Get("week")); rawWeek != "" {
				targetWeek = rawWeek
			} else if rawTarget := strings.TrimSpace(q.Get("target_week")); rawTarget != "" {
				targetWeek = rawTarget
			}
		}
		bundle, err := md.PrepareWeeklyWithOptions(memory.WeeklyBundleOptions{
			Days:       days,
			TargetWeek: targetWeek,
		})
		if err != nil {
			writeError(w, http.StatusNotFound, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, bundle)

	case r.Method == http.MethodGet && path == "/v1/memory/verify":
		report, ok := md.Verify()
		if !ok {
			writeError(w, http.StatusNotFound, "Vault directory not found")
			return
		}
		writeJSON(w, http.StatusOK, report)

	case r.Method == http.MethodGet && path == "/v1/memory/diff":
		report, ok := md.Diff()
		if !ok {
			writeError(w, http.StatusNotFound, "Vault directory not found")
			return
		}
		writeJSON(w, http.StatusOK, report)

	case r.Method == http.MethodPost && path == "/v1/memory/commit-daily":
		body, err := readBody()
		if err != nil {
			handleBodyErr(err)
			return
		}
		var req memory.CommitRequest
		if err := memory.DecodeJSON(body, &req); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		resp, err := md.CommitDaily(req)
		if err != nil {
			writeError(w, http.StatusConflict, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, resp)

	case r.Method == http.MethodGet && path == "/v1/memory/runs":
		limit := 20
		if v, err := strconv.Atoi(strings.TrimSpace(q.Get("limit"))); err == nil && v > 0 {
			limit = v
		}
		runs := md.Runs(limit)
		if runs == nil {
			runs = []memory.RunRecord{}
		}
		writeJSON(w, http.StatusOK, memory.RunsResponse{OK: true, Runs: runs})

	default:
		writeError(w, http.StatusNotFound, "Endpoint not found: "+path)
	}
}

func isLoopbackRemoteAddr(remoteAddr string) bool {
	if strings.TrimSpace(remoteAddr) == "" {
		return false
	}
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil {
		host = strings.Trim(remoteAddr, "[]")
	}
	ip := net.ParseIP(strings.TrimSpace(host))
	return ip != nil && ip.IsLoopback()
}

func parseBoolQuery(v string) bool {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "1", "true", "yes":
		return true
	default:
		return false
	}
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	data, err := json.Marshal(payload)
	if err != nil {
		data = []byte(`{"ok":false,"error":"json marshal error"}`)
		status = http.StatusInternalServerError
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_, _ = w.Write(data)
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]any{
		"ok":    false,
		"error": message,
	})
}
