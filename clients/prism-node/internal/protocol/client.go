// SPDX-License-Identifier: MIT
package protocol

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ParsePairingURI parses a frozen PrismSessionSync v1 pairing URI
// (`prism-node://pair?host=...&id=...&name=...&os=...&fp=...&code=...`)
// or a plain host / host:port / http(s)://host:port address.
func ParsePairingURI(raw string) (*ParsedPairingURI, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, errors.New("empty pairing uri or host")
	}
	lower := strings.ToLower(trimmed)
	if strings.HasPrefix(lower, "prism-node://") {
		u, err := url.Parse(trimmed)
		if err != nil {
			return nil, fmt.Errorf("invalid pairing uri: %w", err)
		}
		q := make(map[string]string)
		for k, vals := range u.Query() {
			if len(vals) > 0 {
				q[strings.ToLower(k)] = vals[0]
			}
		}
		host := strings.TrimSpace(q["host"])
		if host == "" {
			return nil, errors.New("pairing uri missing host parameter")
		}
		return &ParsedPairingURI{
			HostPort:    normalizeHostPort(host),
			NodeID:      strings.TrimSpace(q["id"]),
			NodeName:    strings.TrimSpace(q["name"]),
			Platform:    strings.ToLower(strings.TrimSpace(q["os"])),
			Fingerprint: strings.ToLower(strings.TrimSpace(q["fp"])),
			Code:        strings.TrimSpace(q["code"]),
		}, nil
	}

	if strings.HasPrefix(lower, "http://") {
		trimmed = trimmed[len("http://"):]
	} else if strings.HasPrefix(lower, "https://") {
		trimmed = trimmed[len("https://"):]
	}
	if slash := strings.IndexByte(trimmed, '/'); slash >= 0 {
		trimmed = trimmed[:slash]
	}
	trimmed = strings.TrimSpace(trimmed)
	if trimmed == "" {
		return nil, errors.New("empty host")
	}
	return &ParsedPairingURI{
		HostPort: normalizeHostPort(trimmed),
	}, nil
}

func normalizeHostPort(raw string) string {
	s := strings.TrimSpace(raw)
	lower := strings.ToLower(s)
	if strings.HasPrefix(lower, "http://") {
		s = s[len("http://"):]
	} else if strings.HasPrefix(lower, "https://") {
		s = s[len("https://"):]
	}
	if slash := strings.IndexByte(s, '/'); slash >= 0 {
		s = s[:slash]
	}
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if strings.HasPrefix(s, "[") {
		if closeIdx := strings.IndexByte(s, ']'); closeIdx > 0 {
			rest := s[closeIdx+1:]
			if strings.HasPrefix(rest, ":") && len(rest) > 1 {
				return s
			}
			return s[:closeIdx+1] + ":" + strconv.Itoa(DefaultPort)
		}
		return s
	}
	colonCount := strings.Count(s, ":")
	switch colonCount {
	case 0:
		return s + ":" + strconv.Itoa(DefaultPort)
	case 1:
		if strings.HasSuffix(s, ":") {
			return s + strconv.Itoa(DefaultPort)
		}
		return s
	default:
		// Bare IPv6 address without brackets.
		return "[" + s + "]:" + strconv.Itoa(DefaultPort)
	}
}

// RandomNonceHex generates a 32-character lowercase hex nonce (16 random bytes).
func RandomNonceHex() (string, error) {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

// SignAuthHeaders produces PrismSessionSync v1 Ed25519 request auth headers.
func SignAuthHeaders(identity *NodeIdentity, method, requestTarget string, tsMs int64, nonce string) (http.Header, error) {
	if identity == nil {
		return nil, errors.New("nil master identity")
	}
	priv, err := identity.PrivateKey()
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(nonce) == "" {
		nonce, err = RandomNonceHex()
		if err != nil {
			return nil, err
		}
	}
	tsStr := strconv.FormatInt(tsMs, 10)
	canonical := BuildAuthCanonicalString(method, requestTarget, tsStr, nonce)
	sig := ed25519.Sign(priv, []byte(canonical))
	hdr := make(http.Header)
	hdr.Set(HeaderMasterID, identity.NodeID)
	hdr.Set(HeaderTimestamp, tsStr)
	hdr.Set(HeaderNonce, nonce)
	hdr.Set(HeaderSignature, base64.StdEncoding.EncodeToString(sig))
	return hdr, nil
}

// Client is a PrismSessionSync v1 master-side HTTP client with Ed25519 authentication.
type Client struct {
	mu         sync.RWMutex
	identity   *NodeIdentity
	httpClient *http.Client
	nowFunc    func() time.Time
}

// NewClient creates a Master-side PrismSessionSync v1 client using a direct
// (proxy-bypassing) HTTP transport matching macOS AISessionNodeClient.
func NewClient(identity *NodeIdentity) *Client {
	transport := &http.Transport{
		Proxy:               nil,
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 4,
		IdleConnTimeout:     60 * time.Second,
	}
	return &Client{
		identity: identity,
		httpClient: &http.Client{
			Transport: transport,
			Timeout:   60 * time.Second,
		},
		nowFunc: time.Now,
	}
}

// SetIdentity updates the active client Ed25519 identity.
func (c *Client) SetIdentity(identity *NodeIdentity) {
	if identity == nil {
		return
	}
	cp := *identity
	c.mu.Lock()
	c.identity = &cp
	c.mu.Unlock()
}

// SetHTTPClient replaces the underlying HTTP client (primarily for tests).
func (c *Client) SetHTTPClient(hc *http.Client) {
	if hc == nil {
		return
	}
	c.mu.Lock()
	c.httpClient = hc
	c.mu.Unlock()
}

// SetNowFunc overrides the wall clock (primarily for tests).
func (c *Client) SetNowFunc(fn func() time.Time) {
	c.mu.Lock()
	if fn == nil {
		c.nowFunc = time.Now
	} else {
		c.nowFunc = fn
	}
	c.mu.Unlock()
}

func (c *Client) getState() (*NodeIdentity, *http.Client, func() time.Time) {
	c.mu.RLock()
	id := c.identity
	hc := c.httpClient
	nowFn := c.nowFunc
	c.mu.RUnlock()
	if nowFn == nil {
		nowFn = time.Now
	}
	return id, hc, nowFn
}

// CheckHealth queries GET /v1/health on hostPort.
func (c *Client) CheckHealth(ctx context.Context, hostPort string) (*HealthResponse, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	hp := normalizeHostPort(hostPort)
	if hp == "" {
		return nil, errors.New("invalid host_port")
	}
	_, hc, _ := c.getState()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+hp+"/v1/health", nil)
	if err != nil {
		return nil, err
	}
	resp, err := hc.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := readResponseBody(resp)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, decodeHTTPError(resp.StatusCode, body)
	}
	var out HealthResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("decode health response: %w", err)
	}
	if !out.OK {
		return nil, errors.New("remote health returned ok=false")
	}
	return &out, nil
}

// PairNode executes the full PrismSessionSync v1 Ed25519 pairing handshake
// against a remote node using a pairing URI or host[:port] and 6-digit code.
func (c *Client) PairNode(ctx context.Context, uriOrHostPort, code string) (*PairedNodeInfo, error) {
	parsed, err := ParsePairingURI(uriOrHostPort)
	if err != nil {
		return nil, err
	}
	effectiveCode := strings.TrimSpace(code)
	if effectiveCode == "" {
		effectiveCode = parsed.Code
	}
	if !isSixDigitCode(effectiveCode) {
		return nil, errors.New("pairing code must be 6 digits")
	}

	health, err := c.CheckHealth(ctx, parsed.HostPort)
	if err != nil {
		return nil, fmt.Errorf("health check failed: %w", err)
	}
	remoteNodeID := strings.TrimSpace(health.NodeID)
	if remoteNodeID == "" {
		remoteNodeID = parsed.NodeID
	}
	if remoteNodeID == "" {
		return nil, errors.New("remote health missing node_id")
	}
	remotePubRaw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(health.PubKey))
	if err != nil || len(remotePubRaw) != ed25519.PublicKeySize {
		return nil, errors.New("remote health missing valid pub_key")
	}
	computedFP := Fingerprint(ed25519.PublicKey(remotePubRaw))
	if isHex32(remoteNodeID) && !strings.EqualFold(remoteNodeID, computedFP) {
		return nil, errors.New("remote node_id does not match public key fingerprint")
	}
	if parsed.Fingerprint != "" && !strings.EqualFold(parsed.Fingerprint, computedFP) {
		return nil, errors.New("remote public key fingerprint does not match pairing URI")
	}

	master, hc, nowFn := c.getState()
	if master == nil {
		return nil, errors.New("client identity not configured")
	}
	masterPriv, err := master.PrivateKey()
	if err != nil {
		return nil, err
	}

	tsMs := nowFn().UnixMilli()
	pairMsg := BuildPairRequestMessage(remoteNodeID, effectiveCode, tsMs)
	masterSig := ed25519.Sign(masterPriv, pairMsg)

	reqBody, err := json.Marshal(PairExchangeRequest{
		Code:         effectiveCode,
		MasterID:     master.NodeID,
		MasterName:   master.NodeName,
		MasterPubKey: master.PublicKeyB64,
		TimestampMs:  tsMs,
		MasterSig:    base64.StdEncoding.EncodeToString(masterSig),
	})
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://"+parsed.HostPort+"/v1/pair/exchange", bytes.NewReader(reqBody))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")

	resp, err := hc.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := readResponseBody(resp)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, decodeHTTPError(resp.StatusCode, body)
	}

	var exResp PairExchangeResponse
	if err := json.Unmarshal(body, &exResp); err != nil {
		return nil, fmt.Errorf("decode pair exchange response: %w", err)
	}
	if !exResp.OK {
		return nil, errors.New("pair exchange returned ok=false")
	}
	respPubRaw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(exResp.NodePubKey))
	if err != nil || len(respPubRaw) != ed25519.PublicKeySize {
		return nil, errors.New("pair response has invalid node_pub_key")
	}
	verifiedFP := Fingerprint(ed25519.PublicKey(respPubRaw))
	if !strings.EqualFold(verifiedFP, strings.TrimSpace(exResp.FP)) || exResp.NodeID != remoteNodeID {
		return nil, errors.New("pair response fingerprint or node_id mismatch")
	}
	if parsed.Fingerprint != "" && !strings.EqualFold(parsed.Fingerprint, verifiedFP) {
		return nil, errors.New("pair response fingerprint does not match pairing URI")
	}
	nodeSigBytes, err := base64.StdEncoding.DecodeString(strings.TrimSpace(exResp.NodeSig))
	if err != nil || len(nodeSigBytes) != ed25519.SignatureSize {
		return nil, errors.New("pair response has invalid node_sig")
	}
	ackMsg := BuildPairResponseMessage(master.NodeID, effectiveCode, tsMs)
	if !ed25519.Verify(ed25519.PublicKey(respPubRaw), ackMsg, nodeSigBytes) {
		return nil, errors.New("pair response node_sig verification failed")
	}

	nodeName := strings.TrimSpace(exResp.NodeName)
	if nodeName == "" {
		nodeName = parsed.NodeName
	}
	if nodeName == "" {
		nodeName = exResp.NodeID
	}
	platform := strings.ToLower(strings.TrimSpace(exResp.Platform))
	if platform == "" {
		platform = parsed.Platform
	}
	if platform == "" {
		platform = "unknown"
	}

	return &PairedNodeInfo{
		NodeID:          exResp.NodeID,
		NodeName:        nodeName,
		Platform:        platform,
		HostPort:        parsed.HostPort,
		PublicKeyBase64: exResp.NodePubKey,
		Fingerprint:     verifiedFP,
		RoleMode:        health.RoleMode,
		RelayEnabled:    health.RelayEnabled,
	}, nil
}

// HTTPError represents a non-200 HTTP response from a remote PrismNode.
type HTTPError struct {
	StatusCode int
	Message    string
}

func (e *HTTPError) Error() string {
	if strings.TrimSpace(e.Message) != "" {
		return fmt.Sprintf("http %d: %s", e.StatusCode, e.Message)
	}
	return fmt.Sprintf("http %d", e.StatusCode)
}

// FetchChangesOptions configures GET /v1/sessions/changes with optional v2 cursor, summary mode, and byte budget.
type FetchChangesOptions struct {
	SinceMs       int64
	AfterID       string
	Limit         int
	MaxBytes      int
	SummaryOnly   bool
	CursorV2      bool
	IncludeRemote bool
	ExcludeNode   string
}

// FetchChanges queries GET /v1/sessions/changes with Ed25519 auth headers.
// When includeRemote is true, requests multi-master relayed sessions (`include_remote=1`).
// When excludeNode is non-empty, passes `exclude_node=<id>` to prevent relay echo.
func (c *Client) FetchChanges(ctx context.Context, hostPort string, sinceMs int64, limit int, includeRemote bool, excludeNode string) (*ChangesResponse, error) {
	return c.FetchChangesV2(ctx, hostPort, FetchChangesOptions{
		SinceMs:       sinceMs,
		Limit:         limit,
		IncludeRemote: includeRemote,
		ExcludeNode:   excludeNode,
	})
}

// FetchChangesV2 queries GET /v1/sessions/changes with optional 2D cursor, summary-only mode, and byte budget.
func (c *Client) FetchChangesV2(ctx context.Context, hostPort string, opts FetchChangesOptions) (*ChangesResponse, error) {
	limit := opts.Limit
	if limit <= 0 {
		limit = 50
	}
	if limit > 200 {
		limit = 200
	}
	sinceMs := opts.SinceMs
	if sinceMs < 0 {
		sinceMs = 0
	}
	q := url.Values{}
	q.Set("since", strconv.FormatInt(sinceMs, 10))
	q.Set("limit", strconv.Itoa(limit))
	if opts.CursorV2 {
		q.Set("cursor_v2", "1")
	}
	if afterID := strings.TrimSpace(opts.AfterID); afterID != "" {
		q.Set("after_id", afterID)
	}
	if opts.SummaryOnly {
		q.Set("mode", "summary")
	}
	if opts.MaxBytes > 0 {
		q.Set("max_bytes", strconv.Itoa(opts.MaxBytes))
	}
	if opts.IncludeRemote {
		q.Set("include_remote", "1")
	}
	if ex := strings.TrimSpace(opts.ExcludeNode); ex != "" {
		q.Set("exclude_node", ex)
	}
	target := "/v1/sessions/changes?" + q.Encode()
	body, err := c.signedGET(ctx, hostPort, target)
	if err != nil {
		return nil, err
	}
	var out ChangesResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("decode changes response: %w", err)
	}
	if !out.OK {
		return nil, errors.New("remote changes returned ok=false")
	}
	if out.Sessions == nil {
		out.Sessions = []CanonicalSession{}
	}
	for i := range out.Sessions {
		out.Sessions[i].NormalizeSlices()
	}
	return &out, nil
}

// FetchBatchTurns queries POST /v1/sessions/batch?body_sha256=<hex> with Ed25519 auth headers.
func (c *Client) FetchBatchTurns(ctx context.Context, hostPort string, reqPayload BatchTurnsRequest) (*BatchTurnsResponse, error) {
	if len(reqPayload.Items) == 0 {
		return &BatchTurnsResponse{OK: true, Sessions: []CanonicalSession{}}, nil
	}
	payloadBytes, err := json.Marshal(reqPayload)
	if err != nil {
		return nil, fmt.Errorf("marshal batch request: %w", err)
	}
	sum := sha256.Sum256(payloadBytes)
	q := url.Values{}
	q.Set("body_sha256", hex.EncodeToString(sum[:]))
	target := "/v1/sessions/batch?" + q.Encode()

	body, err := c.signedPOST(ctx, hostPort, target, payloadBytes)
	if err != nil {
		return nil, err
	}
	var out BatchTurnsResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("decode batch turns response: %w", err)
	}
	if !out.OK {
		return nil, errors.New("remote batch turns returned ok=false")
	}
	if out.Sessions == nil {
		out.Sessions = []CanonicalSession{}
	}
	for i := range out.Sessions {
		out.Sessions[i].NormalizeSlices()
	}
	return &out, nil
}

// SearchRemote queries GET /v1/sessions/search with Ed25519 auth headers.
func (c *Client) SearchRemote(ctx context.Context, hostPort string, query string, tools []string, days int, limit int) (*SearchResponse, error) {
	if limit <= 0 {
		limit = 30
	}
	if limit > 200 {
		limit = 200
	}
	if days < 0 {
		days = 0
	}
	q := url.Values{}
	q.Set("q", query)
	q.Set("days", strconv.Itoa(days))
	q.Set("limit", strconv.Itoa(limit))
	cleanTools := make([]string, 0, len(tools))
	for _, t := range tools {
		t = strings.ToLower(strings.TrimSpace(t))
		if t != "" && t != "all" {
			cleanTools = append(cleanTools, t)
		}
	}
	if len(cleanTools) > 0 {
		q.Set("tool", strings.Join(cleanTools, ","))
	}
	target := "/v1/sessions/search?" + q.Encode()
	body, err := c.signedGET(ctx, hostPort, target)
	if err != nil {
		return nil, err
	}
	var out SearchResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("decode search response: %w", err)
	}
	if !out.OK {
		return nil, errors.New("remote search returned ok=false")
	}
	if out.Sessions == nil {
		out.Sessions = []CanonicalSession{}
	}
	for i := range out.Sessions {
		out.Sessions[i].NormalizeSlices()
	}
	return &out, nil
}

// FetchDetail queries GET /v1/sessions/detail?id=<globalID> with Ed25519 auth headers.
func (c *Client) FetchDetail(ctx context.Context, hostPort string, globalID string) (*CanonicalSession, error) {
	gid := strings.TrimSpace(globalID)
	if gid == "" {
		return nil, errors.New("empty globalID")
	}
	q := url.Values{}
	q.Set("id", gid)
	target := "/v1/sessions/detail?" + q.Encode()
	body, err := c.signedGET(ctx, hostPort, target)
	if err != nil {
		return nil, err
	}
	var out DetailResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("decode detail response: %w", err)
	}
	if !out.OK {
		return nil, errors.New("remote detail returned ok=false")
	}
	out.Session.NormalizeSlices()
	return &out.Session, nil
}

func (c *Client) signedGET(ctx context.Context, hostPort string, requestTarget string) ([]byte, error) {
	return c.signedRequest(ctx, http.MethodGet, hostPort, requestTarget, nil)
}

func (c *Client) signedPOST(ctx context.Context, hostPort string, requestTarget string, bodyBytes []byte) ([]byte, error) {
	return c.signedRequest(ctx, http.MethodPost, hostPort, requestTarget, bodyBytes)
}

func (c *Client) signedRequest(ctx context.Context, method string, hostPort string, requestTarget string, bodyBytes []byte) ([]byte, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	hp := normalizeHostPort(hostPort)
	if hp == "" {
		return nil, errors.New("invalid host_port")
	}
	master, hc, nowFn := c.getState()
	if master == nil {
		return nil, errors.New("client identity not configured")
	}
	var bodyReader io.Reader
	if method == http.MethodPost {
		bodyReader = bytes.NewReader(bodyBytes)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://"+hp+requestTarget, bodyReader)
	if err != nil {
		return nil, err
	}
	signedTarget := req.URL.RequestURI()
	if signedTarget == "" {
		signedTarget = requestTarget
	}
	hdrs, err := SignAuthHeaders(master, method, signedTarget, nowFn().UnixMilli(), "")
	if err != nil {
		return nil, err
	}
	for k, vals := range hdrs {
		for _, v := range vals {
			req.Header.Set(k, v)
		}
	}
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	}
	req.Header.Set("Accept-Encoding", "gzip")

	resp, err := hc.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := readResponseBody(resp)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, decodeHTTPError(resp.StatusCode, body)
	}
	return body, nil
}

func readResponseBody(resp *http.Response) ([]byte, error) {
	var r io.Reader = resp.Body
	if strings.EqualFold(strings.TrimSpace(resp.Header.Get("Content-Encoding")), "gzip") {
		gr, err := gzip.NewReader(resp.Body)
		if err != nil {
			return nil, fmt.Errorf("open gzip response: %w", err)
		}
		defer gr.Close()
		r = gr
	}
	// Cap at 64 MiB to protect memory against malformed responses.
	return io.ReadAll(io.LimitReader(r, 64<<20))
}

func decodeHTTPError(status int, body []byte) error {
	var er ErrorResponse
	if json.Unmarshal(body, &er) == nil && strings.TrimSpace(er.Error) != "" {
		return &HTTPError{StatusCode: status, Message: er.Error}
	}
	return &HTTPError{StatusCode: status}
}

func isSixDigitCode(code string) bool {
	if len(code) != 6 {
		return false
	}
	for i := 0; i < len(code); i++ {
		if code[i] < '0' || code[i] > '9' {
			return false
		}
	}
	return true
}

func isHex32(s string) bool {
	if len(s) != 32 {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if !((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')) {
			return false
		}
	}
	return true
}
