// SPDX-License-Identifier: MIT
package config

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

const configFileName = "config.json"

// Role modes for PrismNode.
const (
	RoleNode        = "node"
	RoleMaster      = "master"
	RoleMultiMaster = "multi_master"
)

// Sync modes for Master / Multi-Master hubs.
const (
	SyncIncrementalMirror = "incremental_mirror"
	SyncLiveQueryOnly     = "live_query_only"
)

// Defaults for Master gateway & sync scheduling.
const (
	DefaultGatewayPort             = 11436
	DefaultAutoSyncIntervalMinutes = 15
)

// CustomSource stores a user-configured custom session directory source.
type CustomSource struct {
	ID            string `json:"id"`
	Name          string `json:"name"`
	DirectoryPath string `json:"directory_path"`
	Enabled       bool   `json:"enabled"`
}

// PairedNode stores a paired remote peer node managed by a Master / Multi-Master node.
type PairedNode struct {
	NodeID             string `json:"node_id"`
	NodeName           string `json:"node_name"`
	Platform           string `json:"platform"`
	HostPort           string `json:"host_port"`
	PublicKeyBase64    string `json:"public_key_base64"`
	Fingerprint        string `json:"fingerprint"`
	Enabled            bool   `json:"enabled"`
	RoleMode           string `json:"role_mode,omitempty"`
	RelayEnabled       bool   `json:"relay_enabled,omitempty"`
	LastCursorMs       int64  `json:"last_cursor_ms"`
	LastSyncedAtMs     int64  `json:"last_synced_at_ms"`
	CachedSessionCount int    `json:"cached_session_count"`
}

// DefaultEnabledTools returns the 13 built-in AI coding tools enabled by default.
func DefaultEnabledTools() []string {
	return []string{
		protocol.ToolAntigravity,
		protocol.ToolClaude,
		protocol.ToolCodex,
		protocol.ToolT3Code,
		protocol.ToolAlma,
		protocol.ToolGemini,
		protocol.ToolOpenCode,
		protocol.ToolCursor,
		protocol.ToolWindsurf,
		protocol.ToolPi,
		protocol.ToolAmp,
		protocol.ToolHermes,
		protocol.ToolAider,
	}
}

// NodeConfig stores user preferences for the PrismNode GUI and daemon.
type NodeConfig struct {
	NodeName                    string         `json:"node_name"`
	Port                        int            `json:"port"`
	AllowLAN                    bool           `json:"allow_lan"`
	BindInterface               string         `json:"bind_interface"`
	HostOverride                string         `json:"host_override"`
	PairTTLSeconds              int            `json:"pair_ttl_seconds"`
	AutoStartServer             bool           `json:"auto_start_server"`
	MinimizeToTray              bool           `json:"minimize_to_tray"`
	Theme                       string         `json:"theme"`
	DedupEnabled                bool           `json:"dedup_enabled"`
	RedactSecrets               bool           `json:"redact_secrets"`
	EnabledTools                []string       `json:"enabled_tools"`
	CustomDirs                  []string       `json:"custom_dirs"`
	CustomSources               []CustomSource `json:"custom_sources"`
	ExcludedPaths               []string       `json:"excluded_paths"`
	DefaultRenderMarkdown       bool           `json:"default_render_markdown"`
	DefaultExpandToolSummary    bool           `json:"default_expand_tool_summary"`
	HandoffDefaultTurns         int            `json:"handoff_default_turns"`
	ExportIncludeMetadataHeader bool           `json:"export_include_metadata_header"`
	ExportIncludeToolSummary    bool           `json:"export_include_tool_summary"`
	RoleMode                    string         `json:"role_mode"`
	SyncMode                    string         `json:"sync_mode"`
	GatewayEnabled              bool           `json:"gateway_enabled"`
	GatewayPort                 int            `json:"gateway_port"`
	AutoSyncIntervalMinutes     int            `json:"auto_sync_interval_minutes"`
	RelayRemoteSessions         bool           `json:"relay_remote_sessions"`
	PairedNodes                 []PairedNode   `json:"paired_nodes"`
}

// DefaultConfig returns a fresh NodeConfig populated with safe defaults.
func DefaultConfig() *NodeConfig {
	return &NodeConfig{
		NodeName:                    "",
		Port:                        protocol.DefaultPort,
		AllowLAN:                    false,
		BindInterface:               "",
		HostOverride:                "",
		PairTTLSeconds:              protocol.DefaultPairTTL,
		AutoStartServer:             true,
		MinimizeToTray:              true,
		Theme:                       "system",
		DedupEnabled:                true,
		RedactSecrets:               true,
		EnabledTools:                DefaultEnabledTools(),
		CustomDirs:                  []string{},
		CustomSources:               []CustomSource{},
		ExcludedPaths:               []string{},
		DefaultRenderMarkdown:       true,
		DefaultExpandToolSummary:    false,
		HandoffDefaultTurns:         5,
		ExportIncludeMetadataHeader: true,
		ExportIncludeToolSummary:    true,
		RoleMode:                    RoleNode,
		SyncMode:                    SyncIncrementalMirror,
		GatewayEnabled:              true,
		GatewayPort:                 DefaultGatewayPort,
		AutoSyncIntervalMinutes:     DefaultAutoSyncIntervalMinutes,
		RelayRemoteSessions:         true,
		PairedNodes:                 []PairedNode{},
	}
}

// IsMaster reports whether the node runs in Master or Multi-Master role mode.
func (c *NodeConfig) IsMaster() bool {
	if c == nil {
		return false
	}
	return c.RoleMode == RoleMaster || c.RoleMode == RoleMultiMaster
}

// IsMultiMaster reports whether the node runs in Multi-Master role mode.
func (c *NodeConfig) IsMultiMaster() bool {
	if c == nil {
		return false
	}
	return c.RoleMode == RoleMultiMaster
}

// EffectiveRelayEnabled reports whether remote session relay is active.
func (c *NodeConfig) EffectiveRelayEnabled() bool {
	if c == nil {
		return false
	}
	return c.RoleMode == RoleMultiMaster && c.RelayRemoteSessions
}

// NormalizeRoleMode normalizes a role mode string, defaulting unknown values to RoleNode.
func NormalizeRoleMode(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case RoleNode:
		return RoleNode
	case RoleMaster:
		return RoleMaster
	case RoleMultiMaster:
		return RoleMultiMaster
	default:
		return RoleNode
	}
}

// NormalizeSyncMode normalizes a sync mode string, defaulting unknown values to SyncIncrementalMirror.
func NormalizeSyncMode(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case SyncIncrementalMirror:
		return SyncIncrementalMirror
	case SyncLiveQueryOnly:
		return SyncLiveQueryOnly
	default:
		return SyncIncrementalMirror
	}
}

// Normalize clamps invalid ports/TTLs/themes/modes and deduplicates slice entries.
func (c *NodeConfig) Normalize() {
	c.NodeName = strings.TrimSpace(c.NodeName)
	c.BindInterface = strings.TrimSpace(c.BindInterface)
	c.HostOverride = strings.TrimSpace(c.HostOverride)
	if c.Port < 1024 || c.Port > 65535 {
		c.Port = protocol.DefaultPort
	}
	if c.PairTTLSeconds < 60 || c.PairTTLSeconds > 3600 {
		c.PairTTLSeconds = protocol.DefaultPairTTL
	}
	switch strings.ToLower(strings.TrimSpace(c.Theme)) {
	case "light", "dark", "system":
		c.Theme = strings.ToLower(strings.TrimSpace(c.Theme))
	default:
		c.Theme = "system"
	}
	c.RoleMode = NormalizeRoleMode(c.RoleMode)
	c.SyncMode = NormalizeSyncMode(c.SyncMode)
	if c.GatewayPort < 1024 || c.GatewayPort > 65535 {
		c.GatewayPort = DefaultGatewayPort
	}
	if c.AutoSyncIntervalMinutes < 0 {
		c.AutoSyncIntervalMinutes = DefaultAutoSyncIntervalMinutes
	} else if c.AutoSyncIntervalMinutes > 1440 {
		c.AutoSyncIntervalMinutes = 1440
	}
	if c.HandoffDefaultTurns < 0 {
		c.HandoffDefaultTurns = 0
	}
	if c.EnabledTools == nil {
		c.EnabledTools = DefaultEnabledTools()
	} else {
		c.EnabledTools = uniqueTrimmedLower(c.EnabledTools)
	}
	if c.CustomDirs == nil {
		c.CustomDirs = []string{}
	} else {
		c.CustomDirs = uniqueTrimmed(c.CustomDirs)
	}
	c.CustomSources = normalizeCustomSources(c.CustomSources)
	if c.ExcludedPaths == nil {
		c.ExcludedPaths = []string{}
	} else {
		c.ExcludedPaths = uniqueTrimmed(c.ExcludedPaths)
	}
	c.PairedNodes = normalizePairedNodes(c.PairedNodes)
}

// EffectiveCustomDirs merges legacy CustomDirs and enabled CustomSources directories, deduplicated.
func (c *NodeConfig) EffectiveCustomDirs() []string {
	if c == nil {
		return []string{}
	}
	seen := make(map[string]bool, len(c.CustomDirs)+len(c.CustomSources))
	out := make([]string, 0, len(c.CustomDirs)+len(c.CustomSources))
	add := func(raw string) {
		t := strings.TrimSpace(raw)
		if t == "" {
			return
		}
		clean := filepath.Clean(t)
		if seen[clean] {
			return
		}
		seen[clean] = true
		out = append(out, clean)
	}
	for _, dir := range c.CustomDirs {
		add(dir)
	}
	for _, src := range c.CustomSources {
		if src.Enabled {
			add(src.DirectoryPath)
		}
	}
	return out
}

func normalizeCustomSources(sources []CustomSource) []CustomSource {
	if len(sources) == 0 {
		return []CustomSource{}
	}
	seen := make(map[string]int, len(sources))
	out := make([]CustomSource, 0, len(sources))
	for _, src := range sources {
		src.ID = strings.TrimSpace(src.ID)
		src.Name = strings.TrimSpace(src.Name)
		dir := strings.TrimSpace(src.DirectoryPath)
		if dir == "" {
			continue
		}
		src.DirectoryPath = filepath.Clean(dir)
		if src.Name == "" {
			base := filepath.Base(src.DirectoryPath)
			if base == "" || base == "." || base == string(filepath.Separator) {
				src.Name = src.DirectoryPath
			} else {
				src.Name = base
			}
		}
		if src.ID == "" {
			sum := sha256.Sum256([]byte(src.DirectoryPath))
			src.ID = "src-" + hex.EncodeToString(sum[:6])
		}
		if idx, exists := seen[src.DirectoryPath]; exists {
			out[idx] = src
			continue
		}
		seen[src.DirectoryPath] = len(out)
		out = append(out, src)
	}
	return out
}

func normalizePairedNodes(nodes []PairedNode) []PairedNode {
	if len(nodes) == 0 {
		return []PairedNode{}
	}
	seen := make(map[string]int, len(nodes))
	out := make([]PairedNode, 0, len(nodes))
	for _, n := range nodes {
		n.NodeID = strings.TrimSpace(n.NodeID)
		n.NodeName = strings.TrimSpace(n.NodeName)
		n.Platform = strings.ToLower(strings.TrimSpace(n.Platform))
		n.HostPort = strings.TrimSpace(n.HostPort)
		n.PublicKeyBase64 = strings.TrimSpace(n.PublicKeyBase64)
		n.Fingerprint = strings.ToLower(strings.TrimSpace(n.Fingerprint))
		if n.RoleMode != "" {
			switch strings.ToLower(strings.TrimSpace(n.RoleMode)) {
			case RoleNode, RoleMaster, RoleMultiMaster:
				n.RoleMode = strings.ToLower(strings.TrimSpace(n.RoleMode))
			default:
				n.RoleMode = ""
			}
		}
		if n.LastCursorMs < 0 {
			n.LastCursorMs = 0
		}
		if n.LastSyncedAtMs < 0 {
			n.LastSyncedAtMs = 0
		}
		if n.CachedSessionCount < 0 {
			n.CachedSessionCount = 0
		}
		if n.NodeID == "" && n.HostPort == "" {
			continue
		}
		key := n.NodeID
		if key == "" {
			key = "host:" + n.HostPort
		}
		if idx, exists := seen[key]; exists {
			out[idx] = n
			continue
		}
		seen[key] = len(out)
		out = append(out, n)
	}
	return out
}

// Load reads <dataDir>/config.json, returning defaults if absent or corrupted.
func Load(dataDir string) (*NodeConfig, error) {
	p := filepath.Join(dataDir, configFileName)
	data, err := os.ReadFile(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return DefaultConfig(), nil
		}
		return DefaultConfig(), err
	}
	cfg := DefaultConfig()
	if err := json.Unmarshal(data, cfg); err != nil {
		return DefaultConfig(), err
	}
	cfg.Normalize()
	return cfg, nil
}

// Save writes <dataDir>/config.json atomically with 0600 permissions.
func Save(dataDir string, cfg *NodeConfig) error {
	if cfg == nil {
		return errors.New("nil config")
	}
	cfg.Normalize()
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	p := filepath.Join(dataDir, configFileName)
	tmp := p + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	_ = os.Chmod(tmp, 0o600)
	if err := os.Rename(tmp, p); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func uniqueTrimmed(items []string) []string {
	seen := make(map[string]bool, len(items))
	out := make([]string, 0, len(items))
	for _, s := range items {
		t := strings.TrimSpace(s)
		if t == "" || seen[t] {
			continue
		}
		seen[t] = true
		out = append(out, t)
	}
	return out
}

func uniqueTrimmedLower(items []string) []string {
	seen := make(map[string]bool, len(items))
	out := make([]string, 0, len(items))
	for _, s := range items {
		t := strings.ToLower(strings.TrimSpace(s))
		if t == "" || seen[t] {
			continue
		}
		seen[t] = true
		out = append(out, t)
	}
	return out
}
