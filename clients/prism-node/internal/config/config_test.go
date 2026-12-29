// SPDX-License-Identifier: MIT
package config

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestConfigLoadSaveAndNormalize(t *testing.T) {
	dir := t.TempDir()

	// Missing file returns defaults
	cfg, err := Load(dir)
	if err != nil {
		t.Fatalf("Load default failed: %v", err)
	}
	if cfg.Port != 37225 || !cfg.RedactSecrets || !cfg.DedupEnabled || !cfg.AutoStartServer || !cfg.MinimizeToTray || cfg.BindInterface != "" {
		t.Fatalf("unexpected defaults: %+v", cfg)
	}
	if cfg.RoleMode != RoleNode || cfg.SyncMode != SyncIncrementalMirror || !cfg.GatewayEnabled || cfg.GatewayPort != DefaultGatewayPort || cfg.AutoSyncIntervalMinutes != DefaultAutoSyncIntervalMinutes || !cfg.RelayRemoteSessions || len(cfg.PairedNodes) != 0 {
		t.Fatalf("unexpected master/hub defaults: %+v", cfg)
	}
	if cfg.IsMaster() || cfg.IsMultiMaster() || cfg.EffectiveRelayEnabled() {
		t.Fatalf("expected RoleNode helpers to be false")
	}

	// Out-of-range values normalized on save
	cfg.NodeName = "  my-pc  "
	cfg.BindInterface = "  Tailscale 2  "
	cfg.Port = 80
	cfg.PairTTLSeconds = 10
	cfg.Theme = "INVALID"
	cfg.AllowLAN = true
	cfg.CustomDirs = []string{" /a ", "/a", ""}
	cfg.ExcludedPaths = []string{" /secret ", "/secret"}
	cfg.RoleMode = "UNKNOWN_ROLE"
	cfg.SyncMode = "BOGUS"
	cfg.GatewayPort = 80
	cfg.AutoSyncIntervalMinutes = -5
	cfg.PairedNodes = []PairedNode{
		{NodeID: "  n1  ", NodeName: "  Mac ", Platform: " MACOS ", HostPort: " 100.64.0.2:37225 ", Fingerprint: " ABCD ", Enabled: true, RoleMode: "MULTI_MASTER", RelayEnabled: true, LastCursorMs: -1, CachedSessionCount: -2},
		{NodeID: "n1", NodeName: "Mac Updated", Platform: "macos", HostPort: "100.64.0.2:37225", Fingerprint: "abcd", Enabled: true, RoleMode: "multi_master", RelayEnabled: true, LastCursorMs: 100, CachedSessionCount: 7},
		{NodeID: "", HostPort: ""},
	}
	if err := Save(dir, cfg); err != nil {
		t.Fatalf("Save failed: %v", err)
	}

	loaded, err := Load(dir)
	if err != nil {
		t.Fatalf("Load saved failed: %v", err)
	}
	if loaded.NodeName != "my-pc" || loaded.BindInterface != "Tailscale 2" || loaded.Port != 37225 || loaded.PairTTLSeconds != 300 || loaded.Theme != "system" || !loaded.AllowLAN {
		t.Fatalf("unexpected normalized config: %+v", loaded)
	}
	if loaded.RoleMode != RoleNode || loaded.SyncMode != SyncIncrementalMirror || loaded.GatewayPort != DefaultGatewayPort || loaded.AutoSyncIntervalMinutes != DefaultAutoSyncIntervalMinutes {
		t.Fatalf("unexpected normalized hub fields: %+v", loaded)
	}
	if len(loaded.CustomDirs) != 1 || loaded.CustomDirs[0] != "/a" {
		t.Fatalf("unexpected custom dirs: %v", loaded.CustomDirs)
	}
	if len(loaded.ExcludedPaths) != 1 || loaded.ExcludedPaths[0] != "/secret" {
		t.Fatalf("unexpected excluded paths: %v", loaded.ExcludedPaths)
	}
	if len(loaded.PairedNodes) != 1 || loaded.PairedNodes[0].NodeID != "n1" || loaded.PairedNodes[0].NodeName != "Mac Updated" || loaded.PairedNodes[0].RoleMode != RoleMultiMaster || loaded.PairedNodes[0].LastCursorMs != 100 || loaded.PairedNodes[0].CachedSessionCount != 7 {
		t.Fatalf("unexpected normalized paired nodes: %+v", loaded.PairedNodes)
	}
	info, err := os.Stat(filepath.Join(dir, configFileName))
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Fatalf("expected 0600 perms, got %o", info.Mode().Perm())
	}
}

func TestConfigBackwardCompatibilityAndRoleHelpers(t *testing.T) {
	dir := t.TempDir()
	// Legacy v1 config.json without any master/multi-master keys
	legacyJSON := `{
  "node_name": "legacy-box",
  "port": 37225,
  "allow_lan": true,
  "theme": "dark"
}`
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(legacyJSON), 0o600); err != nil {
		t.Fatal(err)
	}

	cfg, err := Load(dir)
	if err != nil {
		t.Fatalf("Load legacy failed: %v", err)
	}
	if cfg.NodeName != "legacy-box" || !cfg.AllowLAN || cfg.Theme != "dark" {
		t.Fatalf("legacy fields lost: %+v", cfg)
	}
	if cfg.RoleMode != RoleNode || cfg.SyncMode != SyncIncrementalMirror || !cfg.GatewayEnabled || cfg.GatewayPort != 11436 || cfg.AutoSyncIntervalMinutes != 15 || !cfg.RelayRemoteSessions || cfg.PairedNodes == nil {
		t.Fatalf("legacy defaults mismatch: %+v", cfg)
	}

	// Explicit false / 0 / multi_master values must be preserved on reload
	cfg.RoleMode = RoleMultiMaster
	cfg.SyncMode = SyncLiveQueryOnly
	cfg.GatewayEnabled = false
	cfg.GatewayPort = 12345
	cfg.AutoSyncIntervalMinutes = 0
	cfg.RelayRemoteSessions = false
	if err := Save(dir, cfg); err != nil {
		t.Fatal(err)
	}
	reloaded, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if reloaded.RoleMode != RoleMultiMaster || reloaded.SyncMode != SyncLiveQueryOnly || reloaded.GatewayEnabled || reloaded.GatewayPort != 12345 || reloaded.AutoSyncIntervalMinutes != 0 || reloaded.RelayRemoteSessions {
		t.Fatalf("explicit values not preserved: %+v", reloaded)
	}
	if !reloaded.IsMaster() || !reloaded.IsMultiMaster() || reloaded.EffectiveRelayEnabled() {
		t.Fatalf("unexpected helper values for multi_master with relay=false")
	}

	reloaded.RelayRemoteSessions = true
	if !reloaded.EffectiveRelayEnabled() {
		t.Fatalf("expected EffectiveRelayEnabled=true for multi_master with relay=true")
	}
	reloaded.RoleMode = RoleMaster
	if !reloaded.IsMaster() || reloaded.IsMultiMaster() || reloaded.EffectiveRelayEnabled() {
		t.Fatalf("expected RoleMaster to have IsMaster=true, IsMultiMaster=false, EffectiveRelayEnabled=false")
	}

	// Upper clamp for AutoSyncIntervalMinutes
	reloaded.AutoSyncIntervalMinutes = 99999
	reloaded.Normalize()
	if reloaded.AutoSyncIntervalMinutes != 1440 {
		t.Fatalf("expected AutoSyncIntervalMinutes clamped to 1440, got %d", reloaded.AutoSyncIntervalMinutes)
	}
}
