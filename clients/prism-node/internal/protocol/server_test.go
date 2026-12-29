// SPDX-License-Identifier: MIT
package protocol

import (
	"bytes"
	"compress/gzip"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"
)

type stubProvider struct {
	sessions []CanonicalSession
}

func (p *stubProvider) ListSessions(_ *NodeIdentity) ([]CanonicalSession, error) {
	cp := make([]CanonicalSession, len(p.sessions))
	copy(cp, p.sessions)
	return cp, nil
}

type testMaster struct {
	id   string
	pub  ed25519.PublicKey
	priv ed25519.PrivateKey
}

func newTestMaster(t *testing.T) testMaster {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return testMaster{
		id:   Fingerprint(pub),
		pub:  pub,
		priv: priv,
	}
}

func (m testMaster) signRequest(req *http.Request, tsMs int64, nonce string) {
	tsStr := strconv.FormatInt(tsMs, 10)
	target := req.URL.RequestURI()
	if target == "" {
		target = req.URL.Path
	}
	canon := BuildAuthCanonicalString(req.Method, target, tsStr, nonce)
	sig := ed25519.Sign(m.priv, []byte(canon))
	req.Header.Set(HeaderMasterID, m.id)
	req.Header.Set(HeaderTimestamp, tsStr)
	req.Header.Set(HeaderNonce, nonce)
	req.Header.Set(HeaderSignature, base64.StdEncoding.EncodeToString(sig))
}

func randomNonce(t *testing.T) string {
	t.Helper()
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		t.Fatal(err)
	}
	return hex.EncodeToString(b)
}

func newTestServer(t *testing.T, now *time.Time, allowLAN bool, sessions []CanonicalSession) (*Server, *NodeIdentity, string) {
	t.Helper()
	dir := t.TempDir()
	id, err := LoadOrCreateIdentity(dir)
	if err != nil {
		t.Fatal(err)
	}
	srv := NewServer(ServerConfig{
		DataDir:  dir,
		Identity: id,
		Provider: &stubProvider{sessions: sessions},
		AllowLAN: allowLAN,
		NowFunc: func() time.Time {
			return *now
		},
	})
	return srv, id, dir
}

func doPair(t *testing.T, srv *Server, id *NodeIdentity, m testMaster, code string, tsMs int64) *httptest.ResponseRecorder {
	t.Helper()
	msg := BuildPairRequestMessage(id.NodeID, code, tsMs)
	sig := ed25519.Sign(m.priv, msg)
	body, _ := json.Marshal(PairExchangeRequest{
		Code:         code,
		MasterID:     m.id,
		MasterName:   "test-mac",
		MasterPubKey: base64.StdEncoding.EncodeToString(m.pub),
		TimestampMs:  tsMs,
		MasterSig:    base64.StdEncoding.EncodeToString(sig),
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/pair/exchange", bytes.NewReader(body))
	req.RemoteAddr = "100.64.10.2:54321"
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	return rec
}

func TestHealthAndPairingExchange(t *testing.T) {
	now := time.UnixMilli(1_766_900_000_000)
	srv, id, dir := newTestServer(t, &now, false, nil)

	// Health before ticket: pairing_open == false
	req := httptest.NewRequest(http.MethodGet, "/v1/health", nil)
	req.RemoteAddr = "127.0.0.1:12345"
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("health status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var h HealthResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &h); err != nil {
		t.Fatal(err)
	}
	if !h.OK || h.Proto != 1 || h.PairingOpen || len(h.FP) != 32 || h.FP != id.NodeID {
		t.Fatalf("unexpected health response: %+v", h)
	}

	// Create ticket & verify URI encoding
	ticket, err := CreatePairTicket(dir, "100.64.1.5:37225", 300)
	if err != nil {
		t.Fatal(err)
	}
	uri := BuildPairingURI("100.64.1.5:37225", id.NodeID, "My Mac Studio", id.Platform, h.FP, ticket.Code)
	if !strings.HasPrefix(uri, "prism-node://pair?") || !strings.Contains(uri, "name=My%20Mac%20Studio") || !strings.Contains(uri, "code="+ticket.Code) {
		t.Fatalf("unexpected pairing uri: %s", uri)
	}

	// Health shows pairing_open == true
	rec2 := httptest.NewRecorder()
	srv.ServeHTTP(rec2, req)
	_ = json.Unmarshal(rec2.Body.Bytes(), &h)
	if !h.PairingOpen {
		t.Fatalf("expected pairing_open=true")
	}

	// Exchange
	var closedCalls []string
	srv.SetOnPairingClosed(func(pairedMaster string) {
		closedCalls = append(closedCalls, pairedMaster)
	})
	master := newTestMaster(t)
	ts := now.UnixMilli()
	pairRec := doPair(t, srv, id, master, ticket.Code, ts)
	if pairRec.Code != http.StatusOK {
		t.Fatalf("pair failed: %d %s", pairRec.Code, pairRec.Body.String())
	}
	if len(closedCalls) != 1 || closedCalls[0] != "test-mac" {
		t.Fatalf("expected onPairingClosed([\"test-mac\"]), got %v", closedCalls)
	}
	var resp PairExchangeResponse
	if err := json.Unmarshal(pairRec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if !resp.OK || resp.NodeID != id.NodeID || resp.FP != id.NodeID {
		t.Fatalf("unexpected pair response: %+v", resp)
	}
	nodePub, _ := id.PublicKey()
	nodeSig, err := base64.StdEncoding.DecodeString(resp.NodeSig)
	if err != nil {
		t.Fatal(err)
	}
	expectedMsg := BuildPairResponseMessage(master.id, ticket.Code, ts)
	if !ed25519.Verify(nodePub, expectedMsg, nodeSig) {
		t.Fatalf("node_sig verification failed")
	}

	// Ticket must be deleted & authorized_masters.json must have 0600 perms.
	if _, err := os.Stat(filepath.Join(dir, ticketFileName)); !os.IsNotExist(err) {
		t.Fatalf("expected pair_ticket.json to be deleted after pairing")
	}
	mastersInfo, err := os.Stat(filepath.Join(dir, mastersFileName))
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && mastersInfo.Mode().Perm() != 0o600 {
		t.Fatalf("expected 0600 perms on authorized_masters.json, got %o", mastersInfo.Mode().Perm())
	}
}

func TestPairingLockoutAfterFiveWrongCodes(t *testing.T) {
	now := time.UnixMilli(1_766_900_000_000)
	srv, id, dir := newTestServer(t, &now, false, nil)
	ticket, err := CreatePairTicket(dir, "127.0.0.1:37225", 300)
	if err != nil {
		t.Fatal(err)
	}
	master := newTestMaster(t)
	wrongCode := "000000"
	if ticket.Code == wrongCode {
		wrongCode = "999999"
	}

	var closedCalls []string
	srv.SetOnPairingClosed(func(pairedMaster string) {
		closedCalls = append(closedCalls, pairedMaster)
	})
	for i := 1; i <= MaxPairAttempts; i++ {
		rec := doPair(t, srv, id, master, wrongCode, now.UnixMilli())
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d: expected 401, got %d (%s)", i, rec.Code, rec.Body.String())
		}
		if i < MaxPairAttempts && len(closedCalls) != 0 {
			t.Fatalf("attempt %d: did not expect onPairingClosed before lockout, got %v", i, closedCalls)
		}
	}
	if len(closedCalls) != 1 || closedCalls[0] != "" {
		t.Fatalf("expected onPairingClosed([\"\"]), got %v", closedCalls)
	}

	// Ticket must now be invalidated even with the right code.
	rec := doPair(t, srv, id, master, ticket.Code, now.UnixMilli())
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 after lockout, got %d (%s)", rec.Code, rec.Body.String())
	}
}

func TestAuthTimestampReplayAndSignatureGuards(t *testing.T) {
	now := time.UnixMilli(1_766_900_000_000)
	srv, id, dir := newTestServer(t, &now, false, nil)
	master := newTestMaster(t)
	if err := UpsertAuthorizedMaster(dir, AuthorizedMaster{
		MasterID:     master.id,
		MasterName:   "hub",
		MasterPubKey: base64.StdEncoding.EncodeToString(master.pub),
		Fingerprint:  master.id,
		PairedAtMs:   now.UnixMilli(),
	}); err != nil {
		t.Fatal(err)
	}

	// 1. Expired timestamp (>60s old)
	reqExp := httptest.NewRequest(http.MethodGet, "/v1/sessions/changes?since=0&limit=10", nil)
	reqExp.RemoteAddr = "127.0.0.1:9999"
	reqExp.RequestURI = "/v1/sessions/changes?since=0&limit=10"
	master.signRequest(reqExp, now.UnixMilli()-61_000, randomNonce(t))
	recExp := httptest.NewRecorder()
	srv.ServeHTTP(recExp, reqExp)
	if recExp.Code != http.StatusUnauthorized {
		t.Fatalf("expired ts: expected 401, got %d", recExp.Code)
	}

	// 2. Bad signature must NOT poison nonce cache
	nonce := randomNonce(t)
	reqBad := httptest.NewRequest(http.MethodGet, "/v1/sessions/changes?since=0&limit=10", nil)
	reqBad.RemoteAddr = "127.0.0.1:9999"
	reqBad.RequestURI = "/v1/sessions/changes?since=0&limit=10"
	master.signRequest(reqBad, now.UnixMilli(), nonce)
	reqBad.Header.Set(HeaderSignature, base64.StdEncoding.EncodeToString(make([]byte, 64)))
	recBad := httptest.NewRecorder()
	srv.ServeHTTP(recBad, reqBad)
	if recBad.Code != http.StatusUnauthorized {
		t.Fatalf("bad sig: expected 401, got %d", recBad.Code)
	}

	// 3. Valid request with same nonce succeeds
	reqOK := httptest.NewRequest(http.MethodGet, "/v1/sessions/changes?since=0&limit=10", nil)
	reqOK.RemoteAddr = "127.0.0.1:9999"
	reqOK.RequestURI = "/v1/sessions/changes?since=0&limit=10"
	master.signRequest(reqOK, now.UnixMilli(), nonce)
	recOK := httptest.NewRecorder()
	srv.ServeHTTP(recOK, reqOK)
	if recOK.Code != http.StatusOK {
		t.Fatalf("valid req: expected 200, got %d (%s)", recOK.Code, recOK.Body.String())
	}

	// 4. Replaying same nonce is rejected
	reqRep := httptest.NewRequest(http.MethodGet, "/v1/sessions/changes?since=0&limit=10", nil)
	reqRep.RemoteAddr = "127.0.0.1:9999"
	reqRep.RequestURI = "/v1/sessions/changes?since=0&limit=10"
	master.signRequest(reqRep, now.UnixMilli(), nonce)
	recRep := httptest.NewRecorder()
	srv.ServeHTTP(recRep, reqRep)
	if recRep.Code != http.StatusUnauthorized {
		t.Fatalf("replay nonce: expected 401, got %d", recRep.Code)
	}

	// 5. Revoked master is rejected
	if _, err := RevokeMaster(dir, master.id, false); err != nil {
		t.Fatal(err)
	}
	reqRev := httptest.NewRequest(http.MethodGet, "/v1/sessions/changes?since=0&limit=10", nil)
	reqRev.RemoteAddr = "127.0.0.1:9999"
	reqRev.RequestURI = "/v1/sessions/changes?since=0&limit=10"
	master.signRequest(reqRev, now.UnixMilli(), randomNonce(t))
	recRev := httptest.NewRecorder()
	srv.ServeHTTP(recRev, reqRev)
	if recRev.Code != http.StatusUnauthorized {
		t.Fatalf("revoked master: expected 401, got %d", recRev.Code)
	}
	_ = id
}

func TestSourceIPAllowlist(t *testing.T) {
	cases := []struct {
		addr     string
		allowLAN bool
		want     bool
	}{
		{"127.0.0.1:1234", false, true},
		{"[::1]:1234", false, true},
		{"100.64.0.5:1234", false, true},
		{"100.127.255.254:1234", false, true},
		{"[fd7a:115c:a1e0::1]:1234", false, true},
		{"192.168.1.20:1234", false, false},
		{"192.168.1.20:1234", true, true},
		{"10.0.0.8:1234", false, false},
		{"10.0.0.8:1234", true, true},
		{"172.16.5.4:1234", true, true},
		{"8.8.8.8:1234", true, false},
		{"1.1.1.1:1234", false, false},
	}
	for _, tc := range cases {
		got := IsAllowedSourceIP(tc.addr, tc.allowLAN)
		if got != tc.want {
			t.Errorf("IsAllowedSourceIP(%q, allowLAN=%v) = %v, want %v", tc.addr, tc.allowLAN, got, tc.want)
		}
	}
}

func TestChangesPaginationGzipSearchAndDetail(t *testing.T) {
	now := time.UnixMilli(1_766_900_100_000)
	sessions := make([]CanonicalSession, 0, 5)
	for i := 1; i <= 5; i++ {
		ts := int64(1_766_900_000_000 + i*1000)
		sessions = append(sessions, CanonicalSession{
			GlobalID:     fmt.Sprintf("node1:codex:s%d", i),
			RawSessionID: fmt.Sprintf("s%d", i),
			NodeID:       "node1",
			NodeName:     "dev-box",
			Platform:     "linux",
			Tool:         ToolCodex,
			ProjectPath:  "/repo/prism",
			ProjectName:  "prism",
			Title:        fmt.Sprintf("Fix issue %d", i),
			StartedAtMs:  ts - 500,
			UpdatedAtMs:  ts,
			TurnCount:    1,
			Turns: []CanonicalTurn{
				{TurnIndex: 1, TimestampMs: ts, UserText: "hello world", AssistantText: "done", ToolSummary: []string{"edit main.go"}},
			},
		})
	}
	srv, _, dir := newTestServer(t, &now, false, sessions)
	master := newTestMaster(t)
	_ = UpsertAuthorizedMaster(dir, AuthorizedMaster{
		MasterID:     master.id,
		MasterName:   "hub",
		MasterPubKey: base64.StdEncoding.EncodeToString(master.pub),
		Fingerprint:  master.id,
		PairedAtMs:   now.UnixMilli(),
	})

	fetchPage := func(since int64, limit int, useGzip bool) ChangesResponse {
		target := fmt.Sprintf("/v1/sessions/changes?since=%d&limit=%d", since, limit)
		req := httptest.NewRequest(http.MethodGet, target, nil)
		req.RemoteAddr = "100.64.2.3:8080"
		req.RequestURI = target
		if useGzip {
			req.Header.Set("Accept-Encoding", "gzip")
		}
		master.signRequest(req, now.UnixMilli(), randomNonce(t))
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("changes %s -> %d %s", target, rec.Code, rec.Body.String())
		}
		var bodyBytes []byte
		if useGzip {
			if rec.Header().Get("Content-Encoding") != "gzip" {
				t.Fatalf("expected gzip Content-Encoding")
			}
			gr, err := gzip.NewReader(rec.Body)
			if err != nil {
				t.Fatal(err)
			}
			bodyBytes, err = io.ReadAll(gr)
			_ = gr.Close()
			if err != nil {
				t.Fatal(err)
			}
		} else {
			bodyBytes = rec.Body.Bytes()
		}
		var out ChangesResponse
		if err := json.Unmarshal(bodyBytes, &out); err != nil {
			t.Fatal(err)
		}
		return out
	}

	p1 := fetchPage(0, 2, true)
	if len(p1.Sessions) != 2 || !p1.HasMore {
		t.Fatalf("page 1 unexpected: len=%d hasMore=%v", len(p1.Sessions), p1.HasMore)
	}
	p2 := fetchPage(p1.NextCursorMs, 2, false)
	if len(p2.Sessions) != 2 || !p2.HasMore {
		t.Fatalf("page 2 unexpected: len=%d hasMore=%v", len(p2.Sessions), p2.HasMore)
	}
	p3 := fetchPage(p2.NextCursorMs, 2, false)
	if len(p3.Sessions) != 1 || p3.HasMore {
		t.Fatalf("page 3 unexpected: len=%d hasMore=%v", len(p3.Sessions), p3.HasMore)
	}
	p4 := fetchPage(p3.NextCursorMs, 2, false)
	if len(p4.Sessions) != 0 || p4.HasMore {
		t.Fatalf("page 4 unexpected: len=%d hasMore=%v", len(p4.Sessions), p4.HasMore)
	}

	// Search returns summaries (empty turns)
	searchTarget := "/v1/sessions/search?q=issue%203&tool=codex&days=7&limit=10"
	sReq := httptest.NewRequest(http.MethodGet, searchTarget, nil)
	sReq.RemoteAddr = "100.64.2.3:8080"
	sReq.RequestURI = searchTarget
	master.signRequest(sReq, now.UnixMilli(), randomNonce(t))
	sRec := httptest.NewRecorder()
	srv.ServeHTTP(sRec, sReq)
	if sRec.Code != http.StatusOK {
		t.Fatalf("search failed: %d %s", sRec.Code, sRec.Body.String())
	}
	var sr SearchResponse
	_ = json.Unmarshal(sRec.Body.Bytes(), &sr)
	if len(sr.Sessions) != 1 || sr.Sessions[0].RawSessionID != "s3" || len(sr.Sessions[0].Turns) != 0 || sr.Sessions[0].TurnCount != 1 {
		t.Fatalf("unexpected search result: %+v", sr)
	}

	// Detail returns full turns
	detailTarget := "/v1/sessions/detail?id=node1:codex:s3"
	dReq := httptest.NewRequest(http.MethodGet, detailTarget, nil)
	dReq.RemoteAddr = "100.64.2.3:8080"
	dReq.RequestURI = detailTarget
	master.signRequest(dReq, now.UnixMilli(), randomNonce(t))
	dRec := httptest.NewRecorder()
	srv.ServeHTTP(dRec, dReq)
	if dRec.Code != http.StatusOK {
		t.Fatalf("detail failed: %d %s", dRec.Code, dRec.Body.String())
	}
	var dr DetailResponse
	_ = json.Unmarshal(dRec.Body.Bytes(), &dr)
	if len(dr.Session.Turns) != 1 || dr.Session.Turns[0].UserText != "hello world" {
		t.Fatalf("unexpected detail result: %+v", dr)
	}
}

func TestChangesPaginationKeepsTimestampTies(t *testing.T) {
	now := time.UnixMilli(1_766_900_100_000)
	sessions := make([]CanonicalSession, 0, 5)
	for i := 1; i <= 5; i++ {
		sessions = append(sessions, CanonicalSession{
			GlobalID:     fmt.Sprintf("node1:codex:tie%d", i),
			RawSessionID: fmt.Sprintf("tie%d", i),
			NodeID:       "node1",
			NodeName:     "dev-box",
			Platform:     "linux",
			Tool:         ToolCodex,
			Title:        fmt.Sprintf("Tie %d", i),
			StartedAtMs:  1_766_900_000_000,
			UpdatedAtMs:  1_766_900_050_000,
			TurnCount:    1,
			Turns:        []CanonicalTurn{{TurnIndex: 1, TimestampMs: 1_766_900_050_000, UserText: "u", AssistantText: "a"}},
		})
	}
	srv, _, dir := newTestServer(t, &now, false, sessions)
	master := newTestMaster(t)
	_ = UpsertAuthorizedMaster(dir, AuthorizedMaster{
		MasterID:     master.id,
		MasterName:   "hub",
		MasterPubKey: base64.StdEncoding.EncodeToString(master.pub),
		Fingerprint:  master.id,
		PairedAtMs:   now.UnixMilli(),
	})
	target := "/v1/sessions/changes?since=0&limit=2"
	req := httptest.NewRequest(http.MethodGet, target, nil)
	req.RemoteAddr = "100.64.2.3:8080"
	req.RequestURI = target
	master.signRequest(req, now.UnixMilli(), randomNonce(t))
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("changes -> %d %s", rec.Code, rec.Body.String())
	}
	var out ChangesResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if len(out.Sessions) != 5 || out.HasMore {
		t.Fatalf("expected all 5 tied sessions with hasMore=false, got len=%d hasMore=%v", len(out.Sessions), out.HasMore)
	}
}

type summaryStubProvider struct {
	listCalls    int
	summaryCalls int
	detailCalls  int
	sessions     []CanonicalSession
}

func (p *summaryStubProvider) ListSessions(_ *NodeIdentity) ([]CanonicalSession, error) {
	p.listCalls++
	return p.sessions, nil
}

func (p *summaryStubProvider) ScanSummaries(_ *NodeIdentity) []CanonicalSession {
	p.summaryCalls++
	out := make([]CanonicalSession, len(p.sessions))
	for i, s := range p.sessions {
		out[i] = s.Summary()
	}
	return out
}

func (p *summaryStubProvider) LoadSessionDetail(_ *NodeIdentity, id string) (*CanonicalSession, bool) {
	p.detailCalls++
	for i := range p.sessions {
		if p.sessions[i].GlobalID == id || p.sessions[i].RawSessionID == id {
			cp := p.sessions[i]
			return &cp, true
		}
	}
	return nil, false
}

func TestStatsCacheOnMastersChangedAndSummaryProvider(t *testing.T) {
	now := time.UnixMilli(1_766_900_200_000)
	dir := t.TempDir()
	id, err := LoadOrCreateIdentity(dir)
	if err != nil {
		t.Fatal(err)
	}
	provider := &summaryStubProvider{
		sessions: []CanonicalSession{{
			GlobalID:     "n:codex:s1",
			RawSessionID: "s1",
			NodeID:       id.NodeID,
			Tool:         ToolCodex,
			Title:        "Alpha",
			UpdatedAtMs:  now.UnixMilli(),
			TurnCount:    1,
			Turns:        []CanonicalTurn{{TurnIndex: 1, UserText: "deep needle", AssistantText: "ok"}},
		}},
	}
	srv := NewServer(ServerConfig{
		DataDir:  dir,
		Identity: id,
		Provider: provider,
		NowFunc:  func() time.Time { return now },
	})

	var callbackCount int
	var callbackActiveMasters int
	srv.SetOnMastersChanged(func() {
		callbackCount++
		// Calling Stats() inside the callback must NOT deadlock.
		callbackActiveMasters = srv.Stats().ActiveMasters
	})

	if st := srv.Stats(); st.ActiveMasters != 0 || st.PairingOpen {
		t.Fatalf("unexpected initial stats: %+v", st)
	}
	ticket, err := CreatePairTicket(dir, "127.0.0.1:37225", 300)
	if err != nil {
		t.Fatal(err)
	}
	// External disk write picked up by Stats()
	if st := srv.Stats(); !st.PairingOpen {
		t.Fatalf("expected PairingOpen=true after creating ticket externally")
	}

	master := newTestMaster(t)
	pairRec := doPair(t, srv, id, master, ticket.Code, now.UnixMilli())
	if pairRec.Code != http.StatusOK {
		t.Fatalf("pair failed: %d %s", pairRec.Code, pairRec.Body.String())
	}
	if callbackCount != 1 || callbackActiveMasters != 1 {
		t.Fatalf("unexpected callback state: count=%d activeMasters=%d", callbackCount, callbackActiveMasters)
	}
	if st := srv.Stats(); st.ActiveMasters != 1 || st.PairingOpen {
		t.Fatalf("unexpected post-pair stats: %+v", st)
	}

	// Empty-query search uses ScanSummaries (never ListSessions).
	sReq := httptest.NewRequest(http.MethodGet, "/v1/sessions/search?limit=10", nil)
	sReq.RemoteAddr = "127.0.0.1:9999"
	sReq.RequestURI = "/v1/sessions/search?limit=10"
	master.signRequest(sReq, now.UnixMilli(), randomNonce(t))
	sRec := httptest.NewRecorder()
	srv.ServeHTTP(sRec, sReq)
	if sRec.Code != http.StatusOK || provider.summaryCalls != 1 || provider.listCalls != 0 {
		t.Fatalf("expected ScanSummaries path: code=%d summaryCalls=%d listCalls=%d", sRec.Code, provider.summaryCalls, provider.listCalls)
	}

	// Detail uses LoadSessionDetail (never ListSessions).
	dReq := httptest.NewRequest(http.MethodGet, "/v1/sessions/detail?id=n:codex:s1", nil)
	dReq.RemoteAddr = "127.0.0.1:9999"
	dReq.RequestURI = "/v1/sessions/detail?id=n:codex:s1"
	master.signRequest(dReq, now.UnixMilli(), randomNonce(t))
	dRec := httptest.NewRecorder()
	srv.ServeHTTP(dRec, dReq)
	if dRec.Code != http.StatusOK || provider.detailCalls != 1 || provider.listCalls != 0 {
		t.Fatalf("expected LoadSessionDetail path: code=%d detailCalls=%d listCalls=%d", dRec.Code, provider.detailCalls, provider.listCalls)
	}

	// Non-empty query falls back to full ListSessions.
	qReq := httptest.NewRequest(http.MethodGet, "/v1/sessions/search?q=needle", nil)
	qReq.RemoteAddr = "127.0.0.1:9999"
	qReq.RequestURI = "/v1/sessions/search?q=needle"
	master.signRequest(qReq, now.UnixMilli(), randomNonce(t))
	qRec := httptest.NewRecorder()
	srv.ServeHTTP(qRec, qReq)
	if qRec.Code != http.StatusOK || provider.listCalls != 1 {
		t.Fatalf("expected full ListSessions for non-empty query: code=%d listCalls=%d", qRec.Code, provider.listCalls)
	}
}

func TestServerRestrictTailscaleOnlyBlocksLANWhenAllowLANTrue(t *testing.T) {
	now := time.UnixMilli(1_766_900_000_000)
	srv, _, _ := newTestServer(t, &now, true, nil)

	check := func(remoteAddr string) int {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, "/v1/health", nil)
		req.RemoteAddr = remoteAddr
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		return rec.Code
	}

	// Before restrictTailscaleOnly: LAN is allowed when AllowLAN=true.
	if code := check("192.168.1.50:12345"); code != http.StatusOK {
		t.Fatalf("expected LAN allowed with AllowLAN=true, got %d", code)
	}

	srv.SetRestrictTailscaleOnly(true)
	if !srv.RestrictTailscaleOnly() {
		t.Fatalf("expected RestrictTailscaleOnly()=true")
	}

	// LAN must now be rejected even though AllowLAN is still true.
	if code := check("192.168.1.50:12345"); code != http.StatusForbidden {
		t.Fatalf("expected LAN blocked when RestrictTailscaleOnly=true, got %d", code)
	}
	// Loopback and Tailscale remain allowed.
	if code := check("127.0.0.1:12345"); code != http.StatusOK {
		t.Fatalf("expected loopback allowed, got %d", code)
	}
	if code := check("100.64.1.2:12345"); code != http.StatusOK {
		t.Fatalf("expected Tailscale allowed, got %d", code)
	}

	// Turning restriction off restores AllowLAN behavior.
	srv.SetRestrictTailscaleOnly(false)
	if code := check("192.168.1.50:12345"); code != http.StatusOK {
		t.Fatalf("expected LAN allowed after clearing restriction, got %d", code)
	}
}
