// SPDX-License-Identifier: MIT
package protocol

import (
	"context"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestParseAndBuildPairingURI(t *testing.T) {
	uri := BuildPairingURI("100.64.1.9:37225", "abcd1234", "My Mac Studio", "macos", "0123456789abcdef0123456789abcdef", "654321")
	parsed, err := ParsePairingURI(uri)
	if err != nil {
		t.Fatalf("ParsePairingURI failed: %v", err)
	}
	if parsed.HostPort != "100.64.1.9:37225" || parsed.NodeID != "abcd1234" || parsed.NodeName != "My Mac Studio" || parsed.Platform != "macos" || parsed.Fingerprint != "0123456789abcdef0123456789abcdef" || parsed.Code != "654321" {
		t.Fatalf("unexpected parsed URI: %+v", parsed)
	}

	cases := []struct {
		in   string
		want string
	}{
		{"100.64.1.5", "100.64.1.5:37225"},
		{"100.64.1.5:40000", "100.64.1.5:40000"},
		{"http://192.168.1.10:37225/v1/health", "192.168.1.10:37225"},
		{"https://dev.tail.ts.net/", "dev.tail.ts.net:37225"},
		{"[::1]", "[::1]:37225"},
		{"[::1]:39000", "[::1]:39000"},
		{"fd7a:115c:a1e0::1", "[fd7a:115c:a1e0::1]:37225"},
	}
	for _, tc := range cases {
		p, err := ParsePairingURI(tc.in)
		if err != nil {
			t.Fatalf("ParsePairingURI(%q) err: %v", tc.in, err)
		}
		if p.HostPort != tc.want {
			t.Errorf("ParsePairingURI(%q).HostPort = %q, want %q", tc.in, p.HostPort, tc.want)
		}
	}

	if _, err := ParsePairingURI("   "); err == nil {
		t.Fatalf("expected error on empty input")
	}
	if _, err := ParsePairingURI("prism-node://pair?code=123456"); err == nil {
		t.Fatalf("expected error when host missing in pairing URI")
	}
}

type relayStubProvider struct {
	sessions          []CanonicalSession
	lastIncludeRemote bool
	lastExcludeNode   string
}

func (p *relayStubProvider) ListSessions(_ *NodeIdentity) ([]CanonicalSession, error) {
	return p.sessions, nil
}

func (p *relayStubProvider) ListChangedSessions(id *NodeIdentity, sinceMs int64, limit int, includeRemote bool, excludeNodeID string) ([]CanonicalSession, int64, bool, error) {
	p.lastIncludeRemote = includeRemote
	p.lastExcludeNode = excludeNodeID
	var out []CanonicalSession
	next := sinceMs
	for _, s := range p.sessions {
		if !includeRemote && s.NodeID != id.NodeID {
			continue
		}
		if excludeNodeID != "" && s.NodeID == excludeNodeID {
			continue
		}
		if s.UpdatedAtMs > sinceMs {
			out = append(out, s)
			if s.UpdatedAtMs > next {
				next = s.UpdatedAtMs
			}
		}
	}
	if len(out) > limit {
		return out[:limit], out[limit-1].UpdatedAtMs, true, nil
	}
	return out, next, false, nil
}

func TestClientServerE2EPairingSyncRelaySearchDetail(t *testing.T) {
	now := time.UnixMilli(1_766_900_500_000)
	workerDir := t.TempDir()
	workerID, err := LoadOrCreateIdentity(workerDir)
	if err != nil {
		t.Fatal(err)
	}
	workerID.NodeName = "win-workstation"

	masterDir := t.TempDir()
	masterID, err := LoadOrCreateIdentity(masterDir)
	if err != nil {
		t.Fatal(err)
	}
	masterID.NodeName = "mac-hub"

	provider := &relayStubProvider{
		sessions: []CanonicalSession{
			{
				GlobalID:     workerID.NodeID + ":codex:local1",
				RawSessionID: "local1",
				NodeID:       workerID.NodeID,
				NodeName:     workerID.NodeName,
				Platform:     workerID.Platform,
				Tool:         ToolCodex,
				ProjectName:  "prismkit",
				Title:        "Local Windows Session",
				StartedAtMs:  1_766_900_400_000,
				UpdatedAtMs:  1_766_900_410_000,
				TurnCount:    1,
				Turns:        []CanonicalTurn{{TurnIndex: 1, TimestampMs: 1_766_900_410_000, UserText: "hello win", AssistantText: "hi"}},
			},
			{
				GlobalID:     "peerC:claude:remote1",
				RawSessionID: "remote1",
				NodeID:       "peerC",
				NodeName:     "linux-server",
				Platform:     "linux",
				Tool:         ToolClaude,
				ProjectName:  "infra",
				Title:        "Relayed Linux Session",
				StartedAtMs:  1_766_900_420_000,
				UpdatedAtMs:  1_766_900_430_000,
				TurnCount:    1,
				Turns:        []CanonicalTurn{{TurnIndex: 1, TimestampMs: 1_766_900_430_000, UserText: "deploy", AssistantText: "done"}},
			},
			{
				GlobalID:     masterID.NodeID + ":gemini:echo1",
				RawSessionID: "echo1",
				NodeID:       masterID.NodeID,
				NodeName:     masterID.NodeName,
				Platform:     "macos",
				Tool:         ToolGemini,
				ProjectName:  "mac-proj",
				Title:        "Should Be Excluded",
				StartedAtMs:  1_766_900_440_000,
				UpdatedAtMs:  1_766_900_450_000,
				TurnCount:    1,
				Turns:        []CanonicalTurn{{TurnIndex: 1, TimestampMs: 1_766_900_450_000, UserText: "echo", AssistantText: "skip"}},
			},
		},
	}

	srv := NewServer(ServerConfig{
		DataDir:      workerDir,
		Identity:     workerID,
		Provider:     provider,
		AllowLAN:     true,
		RoleMode:     "multi_master",
		RelayEnabled: true,
		NowFunc:      func() time.Time { return now },
	})
	ts := httptest.NewServer(srv)
	defer ts.Close()
	hostPort := strings.TrimPrefix(ts.URL, "http://")

	client := NewClient(masterID)
	client.SetNowFunc(func() time.Time { return now })
	ctx := context.Background()

	// 1. Health reports role_mode & relay_enabled
	health, err := client.CheckHealth(ctx, hostPort)
	if err != nil {
		t.Fatalf("CheckHealth failed: %v", err)
	}
	if !health.OK || health.NodeID != workerID.NodeID || health.RoleMode != "multi_master" || !health.RelayEnabled {
		t.Fatalf("unexpected health: %+v", health)
	}

	// 2. Pair via URI
	ticket, err := CreatePairTicket(workerDir, hostPort, 300)
	if err != nil {
		t.Fatal(err)
	}
	uri := BuildPairingURI(hostPort, workerID.NodeID, workerID.NodeName, workerID.Platform, health.FP, ticket.Code)

	// Bad fingerprint rejected before exchange
	badURI := strings.Replace(uri, "fp="+health.FP, "fp=ffffffffffffffffffffffffffffffff", 1)
	if _, err := client.PairNode(ctx, badURI, ""); err == nil {
		t.Fatalf("expected fingerprint mismatch error")
	}

	paired, err := client.PairNode(ctx, uri, "")
	if err != nil {
		t.Fatalf("PairNode failed: %v", err)
	}
	if paired.NodeID != workerID.NodeID || paired.Fingerprint != health.FP || paired.RoleMode != "multi_master" || !paired.RelayEnabled {
		t.Fatalf("unexpected paired node info: %+v", paired)
	}

	// 3. FetchChanges with includeRemote=true & excludeNode=masterID.NodeID
	changes, err := client.FetchChanges(ctx, hostPort, 0, 50, true, masterID.NodeID)
	if err != nil {
		t.Fatalf("FetchChanges relay failed: %v", err)
	}
	if !provider.lastIncludeRemote || provider.lastExcludeNode != masterID.NodeID {
		t.Fatalf("provider did not receive relay flags: includeRemote=%v exclude=%q", provider.lastIncludeRemote, provider.lastExcludeNode)
	}
	if len(changes.Sessions) != 2 {
		t.Fatalf("expected 2 sessions (local + peerC, excluding master), got %d", len(changes.Sessions))
	}

	// 4. Disabling relay on server forces includeRemote=false even when client asks for include_remote=1
	srv.SetRelayEnabled(false)
	changesLocalOnly, err := client.FetchChanges(ctx, hostPort, 0, 50, true, masterID.NodeID)
	if err != nil {
		t.Fatalf("FetchChanges local-only failed: %v", err)
	}
	if provider.lastIncludeRemote || len(changesLocalOnly.Sessions) != 1 || changesLocalOnly.Sessions[0].NodeID != workerID.NodeID {
		t.Fatalf("expected only local session when relay disabled, got len=%d includeRemote=%v", len(changesLocalOnly.Sessions), provider.lastIncludeRemote)
	}

	// 5. SearchRemote & FetchDetail
	sr, err := client.SearchRemote(ctx, hostPort, "Windows", []string{ToolCodex}, 7, 10)
	if err != nil || len(sr.Sessions) != 1 || sr.Sessions[0].RawSessionID != "local1" || len(sr.Sessions[0].Turns) != 0 {
		t.Fatalf("unexpected SearchRemote: %+v err=%v", sr, err)
	}
	detail, err := client.FetchDetail(ctx, hostPort, workerID.NodeID+":codex:local1")
	if err != nil || len(detail.Turns) != 1 || detail.Turns[0].UserText != "hello win" {
		t.Fatalf("unexpected FetchDetail: %+v err=%v", detail, err)
	}
}
