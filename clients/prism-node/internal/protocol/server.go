// SPDX-License-Identifier: MIT
package protocol

import (
	"compress/gzip"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// ServerStats exposes live runtime counters for the GUI dashboard.
type ServerStats struct {
	RequestsServed int64
	LastRequestMs  int64
	ActiveMasters  int
	PairingOpen    bool
}

// SessionProvider supplies canonical sessions to the HTTP server.
type SessionProvider interface {
	ListSessions(identity *NodeIdentity) ([]CanonicalSession, error)
}

// SummaryProvider is optionally implemented by SessionProvider to serve low-memory
// summaries (for empty-query search) and single-session on-demand detail loading.
type SummaryProvider interface {
	ScanSummaries(identity *NodeIdentity) []CanonicalSession
	LoadSessionDetail(identity *NodeIdentity, globalOrRawID string) (*CanonicalSession, bool)
}

// ChangesProvider is optionally implemented by SessionProvider to serve
// incremental session changes (including multi-master relay cursors) directly.
type ChangesProvider interface {
	ListChangedSessions(identity *NodeIdentity, sinceMs int64, limit int, includeRemote bool, excludeNodeID string) (sessions []CanonicalSession, nextCursorMs int64, hasMore bool, err error)
}

// ChangesV2Provider is optionally implemented by SessionProvider to serve
// 2D-cursor summary streams and byte-budgeted / turn-sliced batch hydration.
type ChangesV2Provider interface {
	ListChangedSessionsV2(identity *NodeIdentity, q ChangesQuery) (ChangesResponse, error)
	LoadBatchTurns(identity *NodeIdentity, req BatchTurnsRequest, allowRemote bool) (BatchTurnsResponse, error)
}

type fileStatKey struct {
	exists  bool
	modNano int64
	size    int64
}

func statFileKey(path string) fileStatKey {
	st, err := os.Stat(path)
	if err != nil {
		return fileStatKey{exists: false}
	}
	return fileStatKey{
		exists:  true,
		modNano: st.ModTime().UnixNano(),
		size:    st.Size(),
	}
}

// ServerConfig configures the PrismSessionSync v1 HTTP server.
type ServerConfig struct {
	DataDir      string
	Identity     *NodeIdentity
	Provider     SessionProvider
	AllowLAN     bool
	RoleMode     string
	RelayEnabled bool
	NowFunc      func() time.Time
}

// Server implements the PrismSessionSync v1 worker HTTP API.
type Server struct {
	dataDir      string
	identityMu   sync.RWMutex
	identity     *NodeIdentity
	provider              SessionProvider
	allowLAN              atomic.Bool
	restrictTailscaleOnly atomic.Bool
	roleModeMu            sync.RWMutex
	roleMode     string
	relayEnabled atomic.Bool
	nowFunc      func() time.Time

	requestsServed atomic.Int64
	lastRequestMs  atomic.Int64

	onMastersChangedMu sync.RWMutex
	onMastersChanged   func()

	onPairingClosedMu sync.RWMutex
	onPairingClosed   func(pairedMaster string)

	mastersCacheMu    sync.Mutex
	mastersCacheValid bool
	mastersCacheKey   fileStatKey
	mastersCache      []AuthorizedMaster

	pairMu           sync.Mutex
	ticketCacheValid bool
	ticketCacheKey   fileStatKey
	ticketCache      *PairTicket

	nonceMu    sync.Mutex
	nonceCache map[string]int64 // nonce -> seenAtMs

	mux *http.ServeMux
}

// NewServer constructs a configured HTTP handler for prism-node.
func NewServer(cfg ServerConfig) *Server {
	nowFn := cfg.NowFunc
	if nowFn == nil {
		nowFn = time.Now
	}
	s := &Server{
		dataDir:    cfg.DataDir,
		identity:   cfg.Identity,
		provider:   cfg.Provider,
		roleMode:   strings.TrimSpace(cfg.RoleMode),
		nowFunc:    nowFn,
		nonceCache: make(map[string]int64),
		mux:        http.NewServeMux(),
	}
	s.allowLAN.Store(cfg.AllowLAN)
	s.relayEnabled.Store(cfg.RelayEnabled)
	s.mux.HandleFunc("/v1/health", s.handleHealth)
	s.mux.HandleFunc("/v1/pair/exchange", s.handlePairExchange)
	s.mux.HandleFunc("/v1/sessions/changes", s.requireMasterAuth(s.handleChanges))
	s.mux.HandleFunc("/v1/sessions/batch", s.requireMasterAuth(s.handleBatch))
	s.mux.HandleFunc("/v1/sessions/search", s.requireMasterAuth(s.handleSearch))
	s.mux.HandleFunc("/v1/sessions/detail", s.requireMasterAuth(s.handleDetail))
	return s
}

// SetAllowLAN hot-toggles whether RFC1918 LAN clients are accepted.
func (s *Server) SetAllowLAN(allow bool) {
	s.allowLAN.Store(allow)
}

// AllowLAN reports whether RFC1918 LAN clients are currently accepted.
func (s *Server) AllowLAN() bool {
	return s.allowLAN.Load()
}

// SetRestrictTailscaleOnly restricts accepted sources to loopback and Tailscale
// ranges even when AllowLAN is enabled (used when bound to a userspace Tailscale interface).
func (s *Server) SetRestrictTailscaleOnly(restrict bool) {
	s.restrictTailscaleOnly.Store(restrict)
}

// RestrictTailscaleOnly reports whether LAN access is suppressed for a userspace Tailscale bind.
func (s *Server) RestrictTailscaleOnly() bool {
	return s.restrictTailscaleOnly.Load()
}

// SetRoleMode hot-updates the server's advertised role mode (e.g. node/master/multi_master).
func (s *Server) SetRoleMode(roleMode string) {
	s.roleModeMu.Lock()
	s.roleMode = strings.TrimSpace(roleMode)
	s.roleModeMu.Unlock()
}

// RoleMode returns the server's advertised role mode.
func (s *Server) RoleMode() string {
	s.roleModeMu.RLock()
	rm := s.roleMode
	s.roleModeMu.RUnlock()
	return rm
}

// SetRelayEnabled hot-toggles multi-master remote session relay on /v1/sessions/changes.
func (s *Server) SetRelayEnabled(enabled bool) {
	s.relayEnabled.Store(enabled)
}

// RelayEnabled reports whether multi-master remote session relay is active.
func (s *Server) RelayEnabled() bool {
	return s.relayEnabled.Load()
}

// SetIdentity updates the server's active NodeIdentity (e.g. after rename).
func (s *Server) SetIdentity(id *NodeIdentity) {
	if id == nil {
		return
	}
	cp := *id
	s.identityMu.Lock()
	s.identity = &cp
	s.identityMu.Unlock()
}

func (s *Server) getIdentity() *NodeIdentity {
	s.identityMu.RLock()
	id := s.identity
	s.identityMu.RUnlock()
	return id
}

// SetOnMastersChanged registers a callback invoked after a pairing exchange
// persists a new authorized master. The callback is called without holding server locks.
func (s *Server) SetOnMastersChanged(fn func()) {
	s.onMastersChangedMu.Lock()
	s.onMastersChanged = fn
	s.onMastersChangedMu.Unlock()
}

func (s *Server) notifyMastersChanged() {
	s.onMastersChangedMu.RLock()
	fn := s.onMastersChanged
	s.onMastersChangedMu.RUnlock()
	if fn != nil {
		fn()
	}
}

// SetOnPairingClosed registers a callback invoked whenever the one-time pairing
// ticket is removed (completion, expiry, or lockout). When pairing completed
// successfully, pairedMaster is the authorized master's display name; otherwise
// it is empty. The callback is called without holding server locks.
func (s *Server) SetOnPairingClosed(fn func(pairedMaster string)) {
	s.onPairingClosedMu.Lock()
	s.onPairingClosed = fn
	s.onPairingClosedMu.Unlock()
}

func (s *Server) notifyPairingClosed(pairedMaster string) {
	s.onPairingClosedMu.RLock()
	fn := s.onPairingClosed
	s.onPairingClosedMu.RUnlock()
	if fn != nil {
		fn(pairedMaster)
	}
}

func (s *Server) loadAuthorizedMastersCached() ([]AuthorizedMaster, error) {
	path := filepath.Join(s.dataDir, mastersFileName)
	key := statFileKey(path)

	s.mastersCacheMu.Lock()
	defer s.mastersCacheMu.Unlock()
	if s.mastersCacheValid && s.mastersCacheKey == key {
		return s.mastersCache, nil
	}
	masters, err := LoadAuthorizedMasters(s.dataDir)
	if err != nil {
		return nil, err
	}
	s.mastersCache = masters
	s.mastersCacheKey = key
	s.mastersCacheValid = true
	return masters, nil
}

func (s *Server) invalidateMastersCache() {
	s.mastersCacheMu.Lock()
	s.mastersCacheValid = false
	s.mastersCache = nil
	s.mastersCacheMu.Unlock()
}

// loadPairTicketCached must be called with s.pairMu held.
func (s *Server) loadPairTicketCached() (*PairTicket, error) {
	path := filepath.Join(s.dataDir, ticketFileName)
	key := statFileKey(path)
	if s.ticketCacheValid && s.ticketCacheKey == key {
		return s.ticketCache, nil
	}
	ticket, err := LoadPairTicket(s.dataDir)
	if err != nil {
		return nil, err
	}
	s.ticketCache = ticket
	s.ticketCacheKey = key
	s.ticketCacheValid = true
	return ticket, nil
}

// invalidateTicketCache must be called with s.pairMu held.
func (s *Server) invalidateTicketCache() {
	s.ticketCacheValid = false
	s.ticketCache = nil
}

// Stats returns a snapshot of live server metrics using stat-keyed file caches.
func (s *Server) Stats() ServerStats {
	masters, _ := s.loadAuthorizedMastersCached()
	s.pairMu.Lock()
	ticket, _ := s.loadPairTicketCached()
	pairingOpen := ticket.IsActive(s.nowMs())
	s.pairMu.Unlock()
	return ServerStats{
		RequestsServed: s.requestsServed.Load(),
		LastRequestMs:  s.lastRequestMs.Load(),
		ActiveMasters:  len(masters),
		PairingOpen:    pairingOpen,
	}
}

// ServeHTTP enforces the source IP allowlist before routing requests.
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	effectiveAllowLAN := s.allowLAN.Load() && !s.restrictTailscaleOnly.Load()
	if !IsAllowedSourceIP(r.RemoteAddr, effectiveAllowLAN) {
		writeJSON(w, http.StatusForbidden, ErrorResponse{OK: false, Error: "source ip not allowed"})
		return
	}
	s.mux.ServeHTTP(w, r)
}

func (s *Server) nowMs() int64 {
	return s.nowFunc().UnixMilli()
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{OK: false, Error: "method not allowed"})
		return
	}
	id := s.getIdentity()
	pub, err := id.PublicKey()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: "invalid node identity"})
		return
	}
	s.pairMu.Lock()
	ticket, _ := s.loadPairTicketCached()
	pairingOpen := ticket.IsActive(s.nowMs())
	s.pairMu.Unlock()

	writeJSON(w, http.StatusOK, HealthResponse{
		OK:           true,
		Proto:        ProtocolVersion,
		NodeID:       id.NodeID,
		NodeName:     id.NodeName,
		Platform:     id.Platform,
		PubKey:       id.PublicKeyB64,
		FP:           Fingerprint(pub),
		PairingOpen:  pairingOpen,
		RoleMode:     s.RoleMode(),
		RelayEnabled: s.RelayEnabled(),
	})
}

func (s *Server) handlePairExchange(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{OK: false, Error: "method not allowed"})
		return
	}
	var req PairExchangeRequest
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "invalid json body"})
		return
	}

	now := s.nowMs()

	notify := false
	pairingClosed := false
	pairedMasterName := ""
	defer func() {
		if pairingClosed {
			s.notifyPairingClosed(pairedMasterName)
		}
		if notify {
			s.notifyMastersChanged()
		}
	}()

	s.pairMu.Lock()
	defer s.pairMu.Unlock()

	ticket, err := s.loadPairTicketCached()
	if err != nil || !ticket.IsActive(now) {
		if ticket != nil && !ticket.IsActive(now) {
			_ = DeletePairTicket(s.dataDir)
			s.invalidateTicketCache()
			pairingClosed = true
		}
		writeJSON(w, http.StatusForbidden, ErrorResponse{OK: false, Error: "pairing is not open"})
		return
	}

	recordFail := func() {
		ticket.FailedAttempts++
		if ticket.FailedAttempts >= MaxPairAttempts {
			_ = DeletePairTicket(s.dataDir)
			pairingClosed = true
		} else {
			_ = SavePairTicket(s.dataDir, ticket)
		}
		s.invalidateTicketCache()
	}

	if !ConstantTimeCodeEqual(strings.TrimSpace(req.Code), ticket.Code) {
		recordFail()
		writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "invalid pairing code"})
		return
	}

	diff := now - req.TimestampMs
	if diff < 0 {
		diff = -diff
	}
	if diff > PairTimestampWindowMs {
		writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "timestamp out of window"})
		return
	}

	masterPubBytes, err := base64.StdEncoding.DecodeString(req.MasterPubKey)
	if err != nil || len(masterPubBytes) != ed25519.PublicKeySize {
		recordFail()
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "invalid master_pub_key"})
		return
	}
	masterPub := ed25519.PublicKey(masterPubBytes)
	masterFP := Fingerprint(masterPub)
	if strings.TrimSpace(req.MasterID) == "" || req.MasterID != masterFP {
		recordFail()
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "master_id does not match public key fingerprint"})
		return
	}

	masterSigBytes, err := base64.StdEncoding.DecodeString(req.MasterSig)
	if err != nil || len(masterSigBytes) != ed25519.SignatureSize {
		recordFail()
		writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "invalid master_sig encoding"})
		return
	}
	id := s.getIdentity()
	pairMsg := BuildPairRequestMessage(id.NodeID, ticket.Code, req.TimestampMs)
	if !ed25519.Verify(masterPub, pairMsg, masterSigBytes) {
		recordFail()
		writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "master_sig verification failed"})
		return
	}

	nodePriv, err := id.PrivateKey()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: "node key unavailable"})
		return
	}
	nodePub, err := id.PublicKey()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: "node key unavailable"})
		return
	}

	masterName := strings.TrimSpace(req.MasterName)
	if masterName == "" {
		masterName = masterFP[:8]
	}
	err = UpsertAuthorizedMaster(s.dataDir, AuthorizedMaster{
		MasterID:     req.MasterID,
		MasterName:   masterName,
		MasterPubKey: req.MasterPubKey,
		Fingerprint:  masterFP,
		PairedAtMs:   now,
	})
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: "failed to save authorized master"})
		return
	}
	s.invalidateMastersCache()
	_ = DeletePairTicket(s.dataDir)
	s.invalidateTicketCache()
	pairingClosed = true
	pairedMasterName = masterName
	notify = true

	nodeMsg := BuildPairResponseMessage(req.MasterID, ticket.Code, req.TimestampMs)
	nodeSig := ed25519.Sign(nodePriv, nodeMsg)

	writeJSON(w, http.StatusOK, PairExchangeResponse{
		OK:         true,
		NodeID:     id.NodeID,
		NodeName:   id.NodeName,
		Platform:   id.Platform,
		NodePubKey: id.PublicKeyB64,
		FP:         Fingerprint(nodePub),
		NodeSig:    base64.StdEncoding.EncodeToString(nodeSig),
	})
}

func (s *Server) requireMasterAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		masterID := strings.TrimSpace(r.Header.Get(HeaderMasterID))
		tsStr := strings.TrimSpace(r.Header.Get(HeaderTimestamp))
		nonce := strings.TrimSpace(r.Header.Get(HeaderNonce))
		sigB64 := strings.TrimSpace(r.Header.Get(HeaderSignature))

		if masterID == "" || tsStr == "" || nonce == "" || sigB64 == "" {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "missing auth headers"})
			return
		}
		if len(nonce) < 16 || len(nonce) > 128 {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "invalid nonce"})
			return
		}

		tsMs, err := strconv.ParseInt(tsStr, 10, 64)
		if err != nil {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "invalid timestamp"})
			return
		}
		now := s.nowMs()
		diff := now - tsMs
		if diff < 0 {
			diff = -diff
		}
		if diff > AuthTimestampWindowMs {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "timestamp expired"})
			return
		}

		masters, err := s.loadAuthorizedMastersCached()
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: "failed to load masters"})
			return
		}
		var matched *AuthorizedMaster
		for i := range masters {
			if masters[i].MasterID == masterID {
				matched = &masters[i]
				break
			}
		}
		if matched == nil {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "unauthorized master"})
			return
		}

		masterPub, err := matched.PublicKey()
		if err != nil {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "invalid stored master key"})
			return
		}
		sigBytes, err := base64.StdEncoding.DecodeString(sigB64)
		if err != nil || len(sigBytes) != ed25519.SignatureSize {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "invalid signature encoding"})
			return
		}

		requestTarget := r.URL.RequestURI()
		if requestTarget == "" {
			requestTarget = r.URL.Path
		}
		canonical := BuildAuthCanonicalString(r.Method, requestTarget, tsStr, nonce)
		if !ed25519.Verify(masterPub, []byte(canonical), sigBytes) {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "signature verification failed"})
			return
		}

		// Replay check & record only after signature verification succeeds.
		if !s.checkAndRecordNonce(masterID+":"+nonce, now) {
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "replayed nonce"})
			return
		}
		s.requestsServed.Add(1)
		s.lastRequestMs.Store(now)

		next(w, r)
	}
}

func (s *Server) checkAndRecordNonce(key string, nowMs int64) bool {
	s.nonceMu.Lock()
	defer s.nonceMu.Unlock()
	cutoff := nowMs - NonceReplayWindowMs
	for k, seenAt := range s.nonceCache {
		if seenAt < cutoff {
			delete(s.nonceCache, k)
		}
	}
	if _, exists := s.nonceCache[key]; exists {
		return false
	}
	s.nonceCache[key] = nowMs
	return true
}

func (s *Server) listSessions() ([]CanonicalSession, error) {
	if s.provider == nil {
		return []CanonicalSession{}, nil
	}
	sessions, err := s.provider.ListSessions(s.getIdentity())
	if err != nil {
		return nil, err
	}
	for i := range sessions {
		sessions[i].NormalizeSlices()
	}
	return sessions, nil
}

func (s *Server) handleChanges(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{OK: false, Error: "method not allowed"})
		return
	}
	q := r.URL.Query()
	var since int64
	if raw := strings.TrimSpace(q.Get("since")); raw != "" {
		v, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || v < 0 {
			writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "invalid since parameter"})
			return
		}
		since = v
	}
	limit := 50
	if raw := strings.TrimSpace(q.Get("limit")); raw != "" {
		v, err := strconv.Atoi(raw)
		if err != nil || v <= 0 {
			writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "invalid limit parameter"})
			return
		}
		limit = v
	}
	if limit > 200 {
		limit = 200
	}

	rawIncludeRemote := strings.ToLower(strings.TrimSpace(q.Get("include_remote")))
	reqIncludeRemote := rawIncludeRemote == "1" || rawIncludeRemote == "true"
	includeRemote := reqIncludeRemote && s.RelayEnabled()
	excludeNode := strings.TrimSpace(q.Get("exclude_node"))
	afterID := strings.TrimSpace(q.Get("after_id"))
	rawCursorV2 := strings.ToLower(strings.TrimSpace(q.Get("cursor_v2")))
	cursorV2 := rawCursorV2 == "1" || rawCursorV2 == "true" || afterID != ""
	summaryOnly := strings.EqualFold(strings.TrimSpace(q.Get("mode")), "summary")
	maxBytes := 0
	if raw := strings.TrimSpace(q.Get("max_bytes")); raw != "" {
		v, err := strconv.Atoi(raw)
		if err != nil || v < 0 {
			writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "invalid max_bytes parameter"})
			return
		}
		maxBytes = v
	}

	id := s.getIdentity()
	if cv2, ok := s.provider.(ChangesV2Provider); ok && (cursorV2 || summaryOnly || maxBytes > 0) {
		resp, err := cv2.ListChangedSessionsV2(id, ChangesQuery{
			SinceMs:       since,
			AfterID:       afterID,
			Limit:         limit,
			MaxBytes:      maxBytes,
			SummaryOnly:   summaryOnly,
			CursorV2:      cursorV2,
			IncludeRemote: includeRemote,
			ExcludeNodeID: excludeNode,
		})
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: err.Error()})
			return
		}
		resp.OK = true
		resp.NodeID = id.NodeID
		resp.NodeName = id.NodeName
		if resp.Sessions == nil {
			resp.Sessions = []CanonicalSession{}
		}
		for i := range resp.Sessions {
			resp.Sessions[i].NormalizeSlices()
		}
		writeJSONNegotiated(w, r, http.StatusOK, resp)
		return
	}

	if cp, ok := s.provider.(ChangesProvider); ok {
		batch, nextCursor, hasMore, err := cp.ListChangedSessions(id, since, limit, includeRemote, excludeNode)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: err.Error()})
			return
		}
		if batch == nil {
			batch = []CanonicalSession{}
		}
		nextCursorID := afterID
		if summaryOnly {
			for i := range batch {
				batch[i] = batch[i].Summary()
			}
		} else {
			for i := range batch {
				batch[i].NormalizeSlices()
			}
		}
		if cursorV2 && len(batch) > 0 {
			last := batch[len(batch)-1]
			nextCursorID = last.GlobalID
			if last.UpdatedAtMs > nextCursor {
				nextCursor = last.UpdatedAtMs
			}
		}
		writeJSONNegotiated(w, r, http.StatusOK, ChangesResponse{
			OK:           true,
			NodeID:       id.NodeID,
			NodeName:     id.NodeName,
			NextCursorMs: nextCursor,
			NextCursorID: nextCursorID,
			SummaryOnly:  summaryOnly,
			HasMore:      hasMore,
			Sessions:     batch,
		})
		return
	}

	sessions, err := s.listSessions()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: err.Error()})
		return
	}

	// Deterministic ascending sort by (UpdatedAtMs, GlobalID) for cursor pagination.
	sort.Slice(sessions, func(i, j int) bool {
		if sessions[i].UpdatedAtMs != sessions[j].UpdatedAtMs {
			return sessions[i].UpdatedAtMs < sessions[j].UpdatedAtMs
		}
		return sessions[i].GlobalID < sessions[j].GlobalID
	})

	filtered := make([]CanonicalSession, 0, len(sessions))
	for _, sess := range sessions {
		if excludeNode != "" && sess.NodeID == excludeNode {
			continue
		}
		if cursorV2 {
			if since <= 0 || sess.UpdatedAtMs > since || (sess.UpdatedAtMs == since && (afterID == "" || sess.GlobalID > afterID)) {
				filtered = append(filtered, sess)
			}
		} else if since <= 0 || sess.UpdatedAtMs > since {
			filtered = append(filtered, sess)
		}
	}

	hasMore := len(filtered) > limit
	batch := filtered
	if hasMore {
		end := limit
		if !cursorV2 {
			boundaryTs := filtered[limit-1].UpdatedAtMs
			for end < len(filtered) && filtered[end].UpdatedAtMs == boundaryTs {
				end++
			}
		}
		batch = filtered[:end]
		hasMore = len(filtered) > end
	}

	nextCursor := since
	nextCursorID := afterID
	if summaryOnly {
		for i := range batch {
			batch[i] = batch[i].Summary()
		}
	}
	if maxBytes > 0 && len(batch) > 1 {
		used := 0
		trimmed := make([]CanonicalSession, 0, len(batch))
		for i, sess := range batch {
			raw, _ := json.Marshal(sess)
			if i > 0 && used+len(raw) > maxBytes {
				hasMore = true
				break
			}
			trimmed = append(trimmed, sess)
			used += len(raw)
		}
		batch = trimmed
	}
	for _, sess := range batch {
		if sess.UpdatedAtMs > nextCursor {
			nextCursor = sess.UpdatedAtMs
			if cursorV2 {
				nextCursorID = sess.GlobalID
			}
		} else if cursorV2 && sess.UpdatedAtMs == nextCursor && sess.GlobalID > nextCursorID {
			nextCursorID = sess.GlobalID
		}
	}
	if batch == nil {
		batch = []CanonicalSession{}
	}

	writeJSONNegotiated(w, r, http.StatusOK, ChangesResponse{
		OK:           true,
		NodeID:       id.NodeID,
		NodeName:     id.NodeName,
		NextCursorMs: nextCursor,
		NextCursorID: nextCursorID,
		SummaryOnly:  summaryOnly,
		HasMore:      hasMore,
		Sessions:     batch,
	})
}

func (s *Server) handleBatch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{OK: false, Error: "method not allowed"})
		return
	}
	expectedHash := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("body_sha256")))
	if len(expectedHash) != 64 || !isHexString(expectedHash) {
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "missing or invalid body_sha256"})
		return
	}
	rawBody, err := io.ReadAll(io.LimitReader(r.Body, MaxBatchRequestBody+1))
	if err != nil {
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "failed to read request body"})
		return
	}
	if len(rawBody) > MaxBatchRequestBody {
		writeJSON(w, http.StatusRequestEntityTooLarge, ErrorResponse{OK: false, Error: "payload too large"})
		return
	}
	actualSum := sha256.Sum256(rawBody)
	if hex.EncodeToString(actualSum[:]) != expectedHash {
		writeJSON(w, http.StatusUnauthorized, ErrorResponse{OK: false, Error: "body_sha256 mismatch"})
		return
	}
	var req BatchTurnsRequest
	if err := json.Unmarshal(rawBody, &req); err != nil {
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "invalid json body"})
		return
	}
	if len(req.Items) > 200 {
		req.Items = req.Items[:200]
	}
	if req.MaxBytes <= 0 {
		req.MaxBytes = DefaultBatchMaxBytes
	} else if req.MaxBytes < MinBatchMaxBytes {
		req.MaxBytes = MinBatchMaxBytes
	} else if req.MaxBytes > MaxBatchMaxBytes {
		req.MaxBytes = MaxBatchMaxBytes
	}

	id := s.getIdentity()
	allowRemote := s.RelayEnabled()
	if cv2, ok := s.provider.(ChangesV2Provider); ok {
		resp, err := cv2.LoadBatchTurns(id, req, allowRemote)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: err.Error()})
			return
		}
		resp.OK = true
		resp.NodeID = id.NodeID
		resp.NodeName = id.NodeName
		if resp.Sessions == nil {
			resp.Sessions = []CanonicalSession{}
		}
		writeJSONNegotiated(w, r, http.StatusOK, resp)
		return
	}

	// Fallback for providers that only implement SummaryProvider / SessionProvider.
	resp := s.loadBatchTurnsFallback(id, req, allowRemote)
	writeJSONNegotiated(w, r, http.StatusOK, resp)
}

func (s *Server) loadBatchTurnsFallback(id *NodeIdentity, req BatchTurnsRequest, allowRemote bool) BatchTurnsResponse {
	resp := BatchTurnsResponse{
		OK:       true,
		NodeID:   id.NodeID,
		NodeName: id.NodeName,
		Sessions: []CanonicalSession{},
	}
	var byID map[string]CanonicalSession
	sp, hasSP := s.provider.(SummaryProvider)
	if !hasSP {
		all, err := s.listSessions()
		if err == nil {
			byID = make(map[string]CanonicalSession, len(all))
			for _, sess := range all {
				byID[sess.GlobalID] = sess
			}
		}
	}

	usedBytes := 0
	for _, item := range req.Items {
		gid := strings.TrimSpace(item.ID)
		if gid == "" {
			continue
		}
		var full *CanonicalSession
		if hasSP {
			if det, found := sp.LoadSessionDetail(id, gid); found && det != nil {
				full = det
			}
		} else if sVal, ok := byID[gid]; ok {
			cp := sVal
			full = &cp
		}
		if full == nil || (!allowRemote && id != nil && full.NodeID != id.NodeID) {
			resp.MissingIDs = append(resp.MissingIDs, gid)
			continue
		}
		sliced, lastTurn, isPartial, emittedBytes := SliceSessionTurnsByBudget(*full, item.AfterTurn, req.MaxBytes-usedBytes, len(resp.Sessions) == 0)
		if len(sliced.Turns) == 0 && len(full.Turns) > 0 && item.AfterTurn == nil && len(resp.Sessions) > 0 {
			break
		}
		resp.Sessions = append(resp.Sessions, sliced)
		usedBytes += emittedBytes
		if isPartial {
			if resp.PartialAfterTurn == nil {
				resp.PartialAfterTurn = make(map[string]int)
			}
			resp.PartialAfterTurn[gid] = lastTurn
			break
		}
		if usedBytes >= req.MaxBytes {
			break
		}
	}
	return resp
}

// SliceSessionTurnsByBudget slices a session's turns strictly past afterTurn to fit within
// remainingBytes, always emitting at least 1 turn when allowFirstOverBudget is true.
func SliceSessionTurnsByBudget(full CanonicalSession, afterTurn *int, remainingBytes int, allowFirstOverBudget bool) (sliced CanonicalSession, lastTurnIndex int, isPartial bool, usedBytes int) {
	full.NormalizeSlices()
	meta := full.Summary()
	metaRaw, _ := json.Marshal(meta)
	usedBytes = len(metaRaw)

	candidates := make([]CanonicalTurn, 0, len(full.Turns))
	for _, t := range full.Turns {
		if afterTurn != nil && t.TurnIndex <= *afterTurn {
			continue
		}
		candidates = append(candidates, t)
	}
	if len(candidates) == 0 {
		return meta, 0, false, usedBytes
	}

	selected := make([]CanonicalTurn, 0, len(candidates))
	for i, t := range candidates {
		tRaw, _ := json.Marshal(t)
		tSize := len(tRaw) + 1
		if len(selected) > 0 && usedBytes+tSize > remainingBytes {
			isPartial = true
			lastTurnIndex = selected[len(selected)-1].TurnIndex
			break
		}
		if len(selected) == 0 && !allowFirstOverBudget && usedBytes+tSize > remainingBytes {
			// Caller already packed previous sessions in this batch; leave this session untouched.
			return meta, 0, false, 0
		}
		selected = append(selected, t)
		usedBytes += tSize
		lastTurnIndex = t.TurnIndex
		if i < len(candidates)-1 && usedBytes >= remainingBytes {
			isPartial = true
			break
		}
	}
	meta.Turns = selected
	return meta, lastTurnIndex, isPartial, usedBytes
}

func isHexString(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return len(s) > 0
}

func (s *Server) handleSearch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{OK: false, Error: "method not allowed"})
		return
	}
	q := r.URL.Query()
	queryText := strings.ToLower(strings.TrimSpace(q.Get("q")))
	toolSet := parseCSVSet(q.Get("tool"))
	days := 0
	if raw := strings.TrimSpace(q.Get("days")); raw != "" {
		if v, err := strconv.Atoi(raw); err == nil && v > 0 {
			days = v
		}
	}
	limit := 50
	if raw := strings.TrimSpace(q.Get("limit")); raw != "" {
		if v, err := strconv.Atoi(raw); err == nil && v > 0 {
			limit = v
		}
	}
	if limit > 200 {
		limit = 200
	}

	var sessions []CanonicalSession
	var err error
	if queryText == "" {
		if sp, ok := s.provider.(SummaryProvider); ok {
			sessions = sp.ScanSummaries(s.getIdentity())
		} else {
			sessions, err = s.listSessions()
		}
	} else {
		sessions, err = s.listSessions()
	}
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: err.Error()})
		return
	}

	cutoffMs := int64(0)
	if days > 0 {
		cutoffMs = s.nowMs() - int64(days)*86_400_000
	}

	// Most recently updated first for search results.
	sort.Slice(sessions, func(i, j int) bool {
		if sessions[i].UpdatedAtMs != sessions[j].UpdatedAtMs {
			return sessions[i].UpdatedAtMs > sessions[j].UpdatedAtMs
		}
		return sessions[i].GlobalID < sessions[j].GlobalID
	})

	results := make([]CanonicalSession, 0)
	for _, sess := range sessions {
		if cutoffMs > 0 && sess.UpdatedAtMs < cutoffMs {
			continue
		}
		if len(toolSet) > 0 && !toolSet[strings.ToLower(sess.Tool)] && !toolSet[strings.ToLower(sess.ViaOrchestrator)] {
			continue
		}
		if queryText != "" && !sessionMatchesQuery(sess, queryText) {
			continue
		}
		results = append(results, sess.Summary())
		if len(results) >= limit {
			break
		}
	}

	id := s.getIdentity()
	writeJSONNegotiated(w, r, http.StatusOK, SearchResponse{
		OK:       true,
		NodeID:   id.NodeID,
		NodeName: id.NodeName,
		Sessions: results,
	})
}

func (s *Server) handleDetail(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{OK: false, Error: "method not allowed"})
		return
	}
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if id == "" {
		writeJSON(w, http.StatusBadRequest, ErrorResponse{OK: false, Error: "missing id parameter"})
		return
	}
	idObj := s.getIdentity()
	if sp, ok := s.provider.(SummaryProvider); ok {
		if sess, found := sp.LoadSessionDetail(idObj, id); found {
			sess.NormalizeSlices()
			writeJSONNegotiated(w, r, http.StatusOK, DetailResponse{
				OK:       true,
				NodeID:   idObj.NodeID,
				NodeName: idObj.NodeName,
				Session:  *sess,
			})
			return
		}
		writeJSON(w, http.StatusNotFound, ErrorResponse{OK: false, Error: "session not found"})
		return
	}
	sessions, err := s.listSessions()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, ErrorResponse{OK: false, Error: err.Error()})
		return
	}
	for _, sess := range sessions {
		if sess.GlobalID == id || sess.RawSessionID == id {
			sess.NormalizeSlices()
			writeJSONNegotiated(w, r, http.StatusOK, DetailResponse{
				OK:       true,
				NodeID:   idObj.NodeID,
				NodeName: idObj.NodeName,
				Session:  sess,
			})
			return
		}
	}
	writeJSON(w, http.StatusNotFound, ErrorResponse{OK: false, Error: "session not found"})
}

func parseCSVSet(raw string) map[string]bool {
	out := make(map[string]bool)
	for _, part := range strings.Split(raw, ",") {
		p := strings.ToLower(strings.TrimSpace(part))
		if p != "" {
			out[p] = true
		}
	}
	return out
}

func sessionMatchesQuery(s CanonicalSession, q string) bool {
	if strings.Contains(strings.ToLower(s.Title), q) ||
		strings.Contains(strings.ToLower(s.ProjectName), q) ||
		strings.Contains(strings.ToLower(s.ProjectPath), q) ||
		strings.Contains(strings.ToLower(s.GitBranch), q) ||
		strings.Contains(strings.ToLower(s.Tool), q) {
		return true
	}
	for _, f := range s.TouchedFiles {
		if strings.Contains(strings.ToLower(f), q) {
			return true
		}
	}
	for _, t := range s.Turns {
		if strings.Contains(strings.ToLower(t.UserText), q) || strings.Contains(strings.ToLower(t.AssistantText), q) {
			return true
		}
	}
	return false
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	data, err := json.Marshal(v)
	if err != nil {
		http.Error(w, `{"ok":false,"error":"marshal error"}`, http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_, _ = w.Write(data)
}

func writeJSONNegotiated(w http.ResponseWriter, r *http.Request, status int, v any) {
	data, err := json.Marshal(v)
	if err != nil {
		http.Error(w, `{"ok":false,"error":"marshal error"}`, http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Vary", "Accept-Encoding")
		w.WriteHeader(status)
		gz := gzip.NewWriter(w)
		_, _ = gz.Write(data)
		_ = gz.Close()
		return
	}
	w.WriteHeader(status)
	_, _ = w.Write(data)
}
