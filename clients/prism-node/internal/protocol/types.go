// SPDX-License-Identifier: MIT
package protocol

import "runtime"

const (
	ProtocolVersion = 1
	DefaultPort     = 37225
	DefaultPairTTL  = 300
	MaxPairAttempts = 5

	// Time windows in milliseconds.
	PairTimestampWindowMs = 120_000
	AuthTimestampWindowMs = 60_000
	NonceReplayWindowMs   = 120_000

	// Auth header names.
	HeaderMasterID  = "X-Prism-Master-ID"
	HeaderTimestamp = "X-Prism-Timestamp"
	HeaderNonce     = "X-Prism-Nonce"
	HeaderSignature = "X-Prism-Signature"

	// Sync paging & weak-network byte budget limits.
	DefaultSummaryPageLimit = 100
	DefaultBatchMaxBytes    = 96 * 1024
	MinBatchMaxBytes        = 16 * 1024
	MaxBatchMaxBytes        = 384 * 1024
	MaxBatchRequestBody     = 512 * 1024
)

// Tool identifier constants (lowercase, matching PrismSessionSync v1).
const (
	ToolAntigravity = "antigravity"
	ToolClaude      = "claude"
	ToolCodex       = "codex"
	ToolT3Code      = "t3code"
	ToolAlma        = "alma"
	ToolGemini      = "gemini"
	ToolOpenCode    = "opencode"
	ToolCursor      = "cursor"
	ToolWindsurf    = "windsurf"
	ToolPi          = "pi"
	ToolAmp         = "amp"
	ToolHermes      = "hermes"
	ToolAider       = "aider"
	ToolCustom      = "custom"
)

// AllTools lists every canonical tool identifier in PrismSessionSync v1.
var AllTools = []string{
	ToolAntigravity,
	ToolClaude,
	ToolCodex,
	ToolT3Code,
	ToolAlma,
	ToolGemini,
	ToolOpenCode,
	ToolCursor,
	ToolWindsurf,
	ToolPi,
	ToolAmp,
	ToolHermes,
	ToolAider,
	ToolCustom,
}

// CanonicalPlatform returns the wire platform string for the current OS.
func CanonicalPlatform() string {
	switch runtime.GOOS {
	case "darwin":
		return "macos"
	case "windows":
		return "windows"
	default:
		return "linux"
	}
}

// CanonicalTurn represents a single normalized user/assistant exchange.
type CanonicalTurn struct {
	TurnIndex     int      `json:"turn_index"`
	TimestampMs   int64    `json:"timestamp_ms"`
	UserText      string   `json:"user_text"`
	AssistantText string   `json:"assistant_text"`
	ToolSummary   []string `json:"tool_summary"`
}

// CanonicalSession represents a normalized AI coding session.
type CanonicalSession struct {
	GlobalID        string          `json:"global_id"`
	RawSessionID    string          `json:"raw_session_id"`
	NodeID          string          `json:"node_id"`
	NodeName        string          `json:"node_name"`
	Platform        string          `json:"platform"`
	Tool            string          `json:"tool"`
	ViaOrchestrator string          `json:"via_orchestrator,omitempty"`
	ProjectPath     string          `json:"project_path"`
	ProjectName     string          `json:"project_name"`
	GitBranch       string          `json:"git_branch"`
	Title           string          `json:"title"`
	Models          []string        `json:"models"`
	TouchedFiles    []string        `json:"touched_files"`
	StartedAtMs     int64           `json:"started_at_ms"`
	UpdatedAtMs     int64           `json:"updated_at_ms"`
	TurnCount       int             `json:"turn_count"`
	Turns           []CanonicalTurn `json:"turns"`
}

// Summary returns a shallow copy of the session with an empty turns slice
// while preserving TurnCount and metadata.
func (s CanonicalSession) Summary() CanonicalSession {
	cp := s
	if cp.Models == nil {
		cp.Models = []string{}
	}
	if cp.TouchedFiles == nil {
		cp.TouchedFiles = []string{}
	}
	cp.Turns = []CanonicalTurn{}
	return cp
}

// NormalizeSlices ensures slice fields are non-nil so JSON encodes [] instead of null.
func (s *CanonicalSession) NormalizeSlices() {
	if s.Models == nil {
		s.Models = []string{}
	}
	if s.TouchedFiles == nil {
		s.TouchedFiles = []string{}
	}
	if s.Turns == nil {
		s.Turns = []CanonicalTurn{}
	}
	for i := range s.Turns {
		if s.Turns[i].ToolSummary == nil {
			s.Turns[i].ToolSummary = []string{}
		}
	}
	if s.TurnCount == 0 && len(s.Turns) > 0 {
		s.TurnCount = len(s.Turns)
	}
}

// HealthResponse is returned by GET /v1/health.
type HealthResponse struct {
	OK           bool   `json:"ok"`
	Proto        int    `json:"proto"`
	NodeID       string `json:"node_id"`
	NodeName     string `json:"node_name"`
	Platform     string `json:"platform"`
	PubKey       string `json:"pub_key"`
	FP           string `json:"fp"`
	PairingOpen  bool   `json:"pairing_open"`
	RoleMode     string `json:"role_mode,omitempty"`
	RelayEnabled bool   `json:"relay_enabled,omitempty"`
}

// ParsedPairingURI holds fields extracted from a prism-node://pair URI or host[:port].
type ParsedPairingURI struct {
	HostPort    string `json:"host_port"`
	NodeID      string `json:"node_id,omitempty"`
	NodeName    string `json:"node_name,omitempty"`
	Platform    string `json:"platform,omitempty"`
	Fingerprint string `json:"fingerprint,omitempty"`
	Code        string `json:"code,omitempty"`
}

// PairedNodeInfo describes a remote node returned by a successful PairNode exchange.
type PairedNodeInfo struct {
	NodeID          string `json:"node_id"`
	NodeName        string `json:"node_name"`
	Platform        string `json:"platform"`
	HostPort        string `json:"host_port"`
	PublicKeyBase64 string `json:"public_key_base64"`
	Fingerprint     string `json:"fingerprint"`
	RoleMode        string `json:"role_mode,omitempty"`
	RelayEnabled    bool   `json:"relay_enabled,omitempty"`
}

// PairExchangeRequest is sent to POST /v1/pair/exchange.
type PairExchangeRequest struct {
	Code         string `json:"code"`
	MasterID     string `json:"master_id"`
	MasterName   string `json:"master_name"`
	MasterPubKey string `json:"master_pub_key"`
	TimestampMs  int64  `json:"timestamp_ms"`
	MasterSig    string `json:"master_sig"`
}

// PairExchangeResponse is returned by POST /v1/pair/exchange.
type PairExchangeResponse struct {
	OK         bool   `json:"ok"`
	NodeID     string `json:"node_id"`
	NodeName   string `json:"node_name"`
	Platform   string `json:"platform"`
	NodePubKey string `json:"node_pub_key"`
	FP         string `json:"fp"`
	NodeSig    string `json:"node_sig"`
}

// ChangesResponse is returned by GET /v1/sessions/changes.
type ChangesResponse struct {
	OK           bool               `json:"ok"`
	NodeID       string             `json:"node_id"`
	NodeName     string             `json:"node_name"`
	NextCursorMs int64              `json:"next_cursor_ms"`
	NextCursorID string             `json:"next_cursor_id,omitempty"`
	SummaryOnly  bool               `json:"summary_only,omitempty"`
	HasMore      bool               `json:"has_more"`
	Sessions     []CanonicalSession `json:"sessions"`
}

// ChangesQuery captures v1/v2 incremental sync parameters for GET /v1/sessions/changes.
type ChangesQuery struct {
	SinceMs       int64
	AfterID       string
	Limit         int
	MaxBytes      int
	SummaryOnly   bool
	CursorV2      bool
	IncludeRemote bool
	ExcludeNodeID string
}

// BatchTurnItem identifies a session (and optional turn resume cursor) for POST /v1/sessions/batch.
type BatchTurnItem struct {
	ID        string `json:"id"`
	AfterTurn *int   `json:"after_turn,omitempty"`
}

// BatchTurnsRequest is sent to POST /v1/sessions/batch.
type BatchTurnsRequest struct {
	Items    []BatchTurnItem `json:"items"`
	MaxBytes int             `json:"max_bytes,omitempty"`
}

// BatchTurnsResponse is returned by POST /v1/sessions/batch.
type BatchTurnsResponse struct {
	OK               bool               `json:"ok"`
	NodeID           string             `json:"node_id"`
	NodeName         string             `json:"node_name"`
	Sessions         []CanonicalSession `json:"sessions"`
	PartialAfterTurn map[string]int     `json:"partial_after_turn,omitempty"`
	MissingIDs       []string           `json:"missing_ids,omitempty"`
}

// SearchResponse is returned by GET /v1/sessions/search.
type SearchResponse struct {
	OK       bool               `json:"ok"`
	NodeID   string             `json:"node_id"`
	NodeName string             `json:"node_name"`
	Sessions []CanonicalSession `json:"sessions"`
}

// DetailResponse is returned by GET /v1/sessions/detail.
type DetailResponse struct {
	OK       bool             `json:"ok"`
	NodeID   string           `json:"node_id"`
	NodeName string           `json:"node_name"`
	Session  CanonicalSession `json:"session"`
}

// ErrorResponse is a standard error envelope.
type ErrorResponse struct {
	OK    bool   `json:"ok"`
	Error string `json:"error"`
}
