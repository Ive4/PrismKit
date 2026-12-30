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

func TestConfigMacParityFieldsAndCustomSources(t *testing.T) {
	dir := t.TempDir()

	// 1. Legacy JSON without the 6 new fields decodes with Mac parity defaults.
	legacyJSON := `{
  "node_name": "legacy-mac-parity",
  "port": 37225
}`
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(legacyJSON), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg, err := Load(dir)
	if err != nil {
		t.Fatalf("Load legacy failed: %v", err)
	}
	if cfg.CustomSources == nil || len(cfg.CustomSources) != 0 {
		t.Fatalf("expected empty non-nil CustomSources, got %#v", cfg.CustomSources)
	}
	if !cfg.DefaultRenderMarkdown || cfg.DefaultExpandToolSummary || cfg.HandoffDefaultTurns != 5 || !cfg.ExportIncludeMetadataHeader || !cfg.ExportIncludeToolSummary {
		t.Fatalf("unexpected Mac parity defaults: %+v", cfg)
	}

	// 2. Round-trip preserves non-defaults.
	cfg.DefaultRenderMarkdown = false
	cfg.DefaultExpandToolSummary = true
	cfg.HandoffDefaultTurns = 12
	cfg.ExportIncludeMetadataHeader = false
	cfg.ExportIncludeToolSummary = false
	cfg.CustomDirs = []string{filepath.Join("legacy", "dir")}
	cfg.CustomSources = []CustomSource{
		{ID: "  s1  ", Name: "  Notes  ", DirectoryPath: "  /tmp/notes/  ", Enabled: true},
		{ID: "", Name: "", DirectoryPath: "  /tmp/disabled-dir  ", Enabled: false},
		{ID: "", Name: "", DirectoryPath: "   ", Enabled: true},
		{ID: "dup-id", Name: "Notes Updated", DirectoryPath: "/tmp/notes", Enabled: true},
		{ID: "", Name: "", DirectoryPath: "  /tmp/extra-logs/  ", Enabled: true},
	}
	if err := Save(dir, cfg); err != nil {
		t.Fatalf("Save failed: %v", err)
	}
	reloaded, err := Load(dir)
	if err != nil {
		t.Fatalf("Load reloaded failed: %v", err)
	}
	if reloaded.DefaultRenderMarkdown || !reloaded.DefaultExpandToolSummary || reloaded.HandoffDefaultTurns != 12 || reloaded.ExportIncludeMetadataHeader || reloaded.ExportIncludeToolSummary {
		t.Fatalf("non-default Mac parity fields not preserved: %+v", reloaded)
	}
	if len(reloaded.CustomSources) != 3 {
		t.Fatalf("expected 3 normalized CustomSources, got %+v", reloaded.CustomSources)
	}
	if reloaded.CustomSources[0].ID != "dup-id" || reloaded.CustomSources[0].Name != "Notes Updated" || reloaded.CustomSources[0].DirectoryPath != filepath.Clean("/tmp/notes") {
		t.Fatalf("unexpected deduped CustomSources[0]: %+v", reloaded.CustomSources[0])
	}
	if reloaded.CustomSources[1].ID == "" || reloaded.CustomSources[1].Name != "disabled-dir" || reloaded.CustomSources[1].Enabled {
		t.Fatalf("unexpected normalized CustomSources[1]: %+v", reloaded.CustomSources[1])
	}
	if reloaded.CustomSources[2].ID == "" || reloaded.CustomSources[2].Name != "extra-logs" || !reloaded.CustomSources[2].Enabled {
		t.Fatalf("unexpected normalized CustomSources[2]: %+v", reloaded.CustomSources[2])
	}

	// EffectiveCustomDirs merges legacy CustomDirs and enabled CustomSources (deduped).
	reloaded.CustomDirs = append(reloaded.CustomDirs, "/tmp/notes/")
	effective := reloaded.EffectiveCustomDirs()
	want := []string{
		filepath.Clean(filepath.Join("legacy", "dir")),
		filepath.Clean("/tmp/notes"),
		filepath.Clean("/tmp/extra-logs"),
	}
	if len(effective) != len(want) {
		t.Fatalf("expected EffectiveCustomDirs=%v, got %v", want, effective)
	}
	for i := range want {
		if effective[i] != want[i] {
			t.Fatalf("EffectiveCustomDirs[%d]: want %q, got %q", i, want[i], effective[i])
		}
	}

	// 3. HandoffDefaultTurns == 0 ("all turns") preserved across Save/Load and Normalize.
	reloaded.HandoffDefaultTurns = 0
	if err := Save(dir, reloaded); err != nil {
		t.Fatalf("Save zero handoff failed: %v", err)
	}
	zeroLoaded, err := Load(dir)
	if err != nil {
		t.Fatalf("Load zero handoff failed: %v", err)
	}
	if zeroLoaded.HandoffDefaultTurns != 0 {
		t.Fatalf("expected HandoffDefaultTurns=0 preserved, got %d", zeroLoaded.HandoffDefaultTurns)
	}

	// 4. Negative HandoffDefaultTurns clamps to 0 (not 5).
	zeroLoaded.HandoffDefaultTurns = -7
	zeroLoaded.Normalize()
	if zeroLoaded.HandoffDefaultTurns != 0 {
		t.Fatalf("expected negative HandoffDefaultTurns clamped to 0, got %d", zeroLoaded.HandoffDefaultTurns)
	}
	negJSON := `{"handoff_default_turns":-12}`
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(negJSON), 0o600); err != nil {
		t.Fatal(err)
	}
	negLoaded, err := Load(dir)
	if err != nil {
		t.Fatalf("Load negative handoff failed: %v", err)
	}
	if negLoaded.HandoffDefaultTurns != 0 {
		t.Fatalf("expected decoded negative HandoffDefaultTurns=0, got %d", negLoaded.HandoffDefaultTurns)
	}
}

func TestMemoryConfigDefaultsAndTolariaParsing(t *testing.T) {
	dir := t.TempDir()
	// Legacy JSON without memory field retains defaults.
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(`{"node_name":"old"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if !cfg.Memory.Enabled || cfg.Memory.DeviceRole != MemoryRolePrimary || cfg.Memory.HotMaxLines != DefaultMemoryHotMaxLines || !cfg.Memory.AutoIndexOnLaunch || cfg.Memory.AgentRunnerPreset != MemoryRunnerClaude || cfg.Memory.AgentRunnerTransport != MemoryTransportACP || cfg.Memory.BatchConcurrency != DefaultBatchConcurrency || cfg.Memory.WeeklyDistillWeekday != 1 || !cfg.Memory.ShowTrayBadge || cfg.Memory.DefaultLandingTab != "overview" {
		t.Fatalf("unexpected Memory defaults: %+v", cfg.Memory)
	}
	if cfg.Memory.RunnerModelsByPreset == nil || cfg.Memory.RunnerThinkingByPreset == nil {
		t.Fatalf("expected non-nil runner maps in defaults: %+v", cfg.Memory)
	}

	// Partial memory object keeps unspecified defaults and clamps new fields.
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(`{"memory":{"vault_path":"/v","hot_max_lines":5,"agent_runner_preset":"codex","agent_runner_transport":"CLI","weekly_distill_weekday":0,"batch_concurrency":99}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg2, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if cfg2.Memory.VaultPath != "/v" || cfg2.Memory.HotMaxLines != 10 || cfg2.Memory.AgentRunnerPreset != MemoryRunnerCodex || cfg2.Memory.AgentRunnerTransport != MemoryTransportCLI || cfg2.Memory.WeeklyDistillWeekday != 1 || cfg2.Memory.BatchConcurrency != MaxBatchConcurrency || !cfg2.Memory.Enabled || !cfg2.Memory.ShowTrayBadge {
		t.Fatalf("unexpected partial Memory config: %+v", cfg2.Memory)
	}
	cfg2.Memory.WeeklyDistillWeekday = 8
	cfg2.Memory.BatchConcurrency = -2
	cfg2.Memory.AgentRunnerTransport = "bogus"
	cfg2.Memory.Normalize()
	if cfg2.Memory.WeeklyDistillWeekday != 1 || cfg2.Memory.BatchConcurrency != DefaultBatchConcurrency || cfg2.Memory.AgentRunnerTransport != MemoryTransportACP {
		t.Fatalf("unexpected clamped Memory config: %+v", cfg2.Memory)
	}

	// Runner helpers: model/thinking getters & setters, labels, cache keys, schedule text.
	m := DefaultMemoryConfig()
	m.AgentRunnerPreset = MemoryRunnerClaude
	m.AgentRunnerTransport = MemoryTransportACP
	m.SetAgentModel("", "  claude-sonnet-4-5  ")
	m.SetAgentThinkingLevel("", "none") // normalized away for claude
	if got := m.AgentModel(""); got != "claude-sonnet-4-5" {
		t.Fatalf("AgentModel = %q, want claude-sonnet-4-5", got)
	}
	if got := m.AgentThinkingLevel(""); got != "" {
		t.Fatalf("claude thinking 'none' = %q, want empty", got)
	}
	m.SetAgentThinkingLevel("", "HIGH")
	if got := m.EffectiveThinkingLevel(""); got != "high" {
		t.Fatalf("EffectiveThinkingLevel = %q, want high", got)
	}
	if got := m.ThinkingCLIValue(""); got != "high" {
		t.Fatalf("ThinkingCLIValue = %q, want high", got)
	}
	if got := m.CatalogCacheKey(); got != "claude|acp" {
		t.Fatalf("CatalogCacheKey = %q, want claude|acp", got)
	}
	if got := m.RunnerDisplayLabel(); got != "Claude Code · ACP · claude-sonnet-4-5 · High" {
		t.Fatalf("RunnerDisplayLabel = %q", got)
	}
	if got := m.RunnerRecordName(); got != "claude (acp) [claude-sonnet-4-5, high]" {
		t.Fatalf("RunnerRecordName = %q", got)
	}
	m.SetAgentModel("", "")
	if m.AgentModel("") != "" {
		t.Fatalf("expected cleared model")
	}
	if got := m.WeekdayTitle(1); got != "周日" {
		t.Fatalf("WeekdayTitle(1) = %q", got)
	}
	if got := m.WeekdayTitle(7); got != "周六" {
		t.Fatalf("WeekdayTitle(7) = %q", got)
	}
	if m.ScheduleSummaryText() == "" || m.ScheduleSettingsSubtitle() == "" {
		t.Fatalf("expected non-empty schedule summary/subtitle")
	}
	m.AgentRunnerPreset = MemoryRunnerCustom
	m.CustomACPCommand = "opencode acp --model {model}"
	if got := m.CatalogCacheKey(); got != "custom|acp|opencode acp --model {model}" {
		t.Fatalf("custom CatalogCacheKey = %q", got)
	}

	// DetectDefaultVaultPath picks up APPDATA even when homeDir is empty.
	appDataDir := t.TempDir()
	vaultDir := t.TempDir()
	tolariaDir := filepath.Join(appDataDir, "com.tolaria.app")
	if err := os.MkdirAll(tolariaDir, 0o755); err != nil {
		t.Fatal(err)
	}
	rawTolaria := `{"active":"` + filepath.ToSlash(vaultDir) + `"}`
	if err := os.WriteFile(filepath.Join(tolariaDir, "vaults.json"), []byte(rawTolaria), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("APPDATA", appDataDir)
	if got := DetectDefaultVaultPath(""); filepath.Clean(got) != filepath.Clean(filepath.ToSlash(vaultDir)) {
		t.Fatalf("DetectDefaultVaultPath('') = %q, want %q", got, vaultDir)
	}

	// Legacy "gemini" runner migrates cleanly to "agy"; "agy" stays "agy".
	for _, raw := range []string{`{"memory":{"agent_runner_preset":"gemini"}}`, `{"memory":{"agent_runner_preset":"agy"}}`} {
		if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(raw), 0o600); err != nil {
			t.Fatal(err)
		}
		c, err := Load(dir)
		if err != nil {
			t.Fatal(err)
		}
		if c.Memory.AgentRunnerPreset != MemoryRunnerAGY {
			t.Fatalf("raw=%s got runner=%q want %q", raw, c.Memory.AgentRunnerPreset, MemoryRunnerAGY)
		}
	}

	// Custom schedule & wiki skill defaults / clamping
	if DefaultWikiSkillName != "llm-wiki" {
		t.Fatalf("DefaultWikiSkillName = %q, want llm-wiki", DefaultWikiSkillName)
	}
	if cfg.Memory.WeeklyDistillMinute != 0 || cfg.Memory.WikiSkillSource != DefaultWikiSkillSource || cfg.Memory.WikiSkillName != DefaultWikiSkillName || cfg.Memory.WikiSkillCustomPath != "" {
		t.Fatalf("unexpected schedule/wiki skill defaults: %+v", cfg.Memory)
	}
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(`{"memory":{"weekly_distill_minute":99,"wiki_skill_source":"  ive4/skills  ","wiki_skill_name":""}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg3, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if cfg3.Memory.WeeklyDistillMinute != 0 || cfg3.Memory.WikiSkillSource != "ive4/skills" || cfg3.Memory.WikiSkillName != "" {
		t.Fatalf("unexpected normalized schedule/wiki skill config: %+v", cfg3.Memory)
	}

	// Legacy migration for ive4/skills + ai-memory-wiki -> llm-wiki
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(`{"memory":{"wiki_skill_source":"ive4/skills","wiki_skill_name":"ai-memory-wiki"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	cfgLegacy, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if cfgLegacy.Memory.WikiSkillName != "llm-wiki" {
		t.Fatalf("legacy default repo skill = %q, want llm-wiki", cfgLegacy.Memory.WikiSkillName)
	}
	// Custom repo keeps explicit ai-memory-wiki
	if err := os.WriteFile(filepath.Join(dir, configFileName), []byte(`{"memory":{"wiki_skill_source":"acme/custom","wiki_skill_name":"ai-memory-wiki"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	cfgCustom, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if cfgCustom.Memory.WikiSkillName != "ai-memory-wiki" {
		t.Fatalf("custom repo skill = %q, want ai-memory-wiki", cfgCustom.Memory.WikiSkillName)
	}

	// Tolaria vaults.json formats
	cases := []struct {
		raw  string
		want string
	}{
		{`{"active":"/vault/a"}`, "/vault/a"},
		{`{"activePath":"/vault/b"}`, "/vault/b"},
		{`{"vaults":[{"path":"/v1"},{"path":"/v2","active":true}]}`, "/v2"},
		{`{"vaults":["/v3"]}`, "/v3"},
		{`[{"path":"/v4"}]`, "/v4"},
	}
	for _, tc := range cases {
		if got := ParseTolariaVaultPath([]byte(tc.raw)); got != tc.want {
			t.Fatalf("ParseTolariaVaultPath(%s) = %q, want %q", tc.raw, got, tc.want)
		}
	}
}
