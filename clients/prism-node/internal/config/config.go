// SPDX-License-Identifier: MIT
package config

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

const configFileName = "config.json"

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
	NodeName        string   `json:"node_name"`
	Port            int      `json:"port"`
	AllowLAN        bool     `json:"allow_lan"`
	BindInterface   string   `json:"bind_interface"`
	HostOverride    string   `json:"host_override"`
	PairTTLSeconds  int      `json:"pair_ttl_seconds"`
	AutoStartServer bool     `json:"auto_start_server"`
	MinimizeToTray  bool     `json:"minimize_to_tray"`
	Theme           string   `json:"theme"`
	DedupEnabled    bool     `json:"dedup_enabled"`
	RedactSecrets   bool     `json:"redact_secrets"`
	EnabledTools    []string `json:"enabled_tools"`
	CustomDirs      []string `json:"custom_dirs"`
	ExcludedPaths   []string `json:"excluded_paths"`
}

// DefaultConfig returns a fresh NodeConfig populated with safe defaults.
func DefaultConfig() *NodeConfig {
	return &NodeConfig{
		NodeName:        "",
		Port:            protocol.DefaultPort,
		AllowLAN:        false,
		BindInterface:   "",
		HostOverride:    "",
		PairTTLSeconds:  protocol.DefaultPairTTL,
		AutoStartServer: true,
		MinimizeToTray:  true,
		Theme:           "system",
		DedupEnabled:    true,
		RedactSecrets:   true,
		EnabledTools:    DefaultEnabledTools(),
		CustomDirs:      []string{},
		ExcludedPaths:   []string{},
	}
}

// Normalize clamps invalid ports/TTLs/themes and deduplicates slice entries.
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
	if c.ExcludedPaths == nil {
		c.ExcludedPaths = []string{}
	} else {
		c.ExcludedPaths = uniqueTrimmed(c.ExcludedPaths)
	}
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
