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

	// Out-of-range values normalized on save
	cfg.NodeName = "  my-pc  "
	cfg.BindInterface = "  Tailscale 2  "
	cfg.Port = 80
	cfg.PairTTLSeconds = 10
	cfg.Theme = "INVALID"
	cfg.AllowLAN = true
	cfg.CustomDirs = []string{" /a ", "/a", ""}
	cfg.ExcludedPaths = []string{" /secret ", "/secret"}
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
	if len(loaded.CustomDirs) != 1 || loaded.CustomDirs[0] != "/a" {
		t.Fatalf("unexpected custom dirs: %v", loaded.CustomDirs)
	}
	if len(loaded.ExcludedPaths) != 1 || loaded.ExcludedPaths[0] != "/secret" {
		t.Fatalf("unexpected excluded paths: %v", loaded.ExcludedPaths)
	}
	info, err := os.Stat(filepath.Join(dir, configFileName))
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Fatalf("expected 0600 perms, got %o", info.Mode().Perm())
	}
}
