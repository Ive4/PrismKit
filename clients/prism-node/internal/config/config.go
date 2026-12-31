// SPDX-License-Identifier: MIT
package config

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unicode"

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
	LastCursorID       string `json:"last_cursor_id,omitempty"`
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
	Memory                      MemoryConfig   `json:"memory"`
}

// Memory device roles and agent runner presets.
const (
	MemoryRolePrimary   = "primary"
	MemoryRoleSecondary = "secondary"

	MemoryRunnerClaude = "claude"
	MemoryRunnerCodex  = "codex"
	MemoryRunnerAGY    = "agy"
	MemoryRunnerCustom = "custom"

	MemoryTransportACP = "acp"
	MemoryTransportCLI = "cli"

	DefaultMemoryHotMaxLines = 50
	DefaultBatchConcurrency  = 4
	MinBatchConcurrency      = 1
	MaxBatchConcurrency      = 8
	DefaultWikiSkillSource   = "ive4/skills"
	DefaultWikiSkillName     = "llm-wiki"

	MemoryRerankOff            = "off"
	MemoryRerankAPI            = "rerank_api"
	MemoryRerankOpenAIDecision = "openai_decision"

	DefaultMemorySearchHops    = 1
	DefaultMemoryRerankTimeout = 1500
	MinMemoryRerankTimeout     = 100
	MaxMemoryRerankTimeout     = 5000
)

// MemoryConfig stores AI Memory & LLM Wiki settings inside config.json.
type MemoryConfig struct {
	Enabled                 bool              `json:"enabled"`
	VaultPath               string            `json:"vault_path"`
	DeviceRole              string            `json:"device_role"`
	DeviceID                string            `json:"device_id"`
	HotMaxLines             int               `json:"hot_max_lines"`
	AutoIndexOnLaunch       bool              `json:"auto_index_on_launch"`
	AgentRunnerPreset       string            `json:"agent_runner_preset"`
	AgentRunnerTransport    string            `json:"agent_runner_transport"`
	CustomRunnerCommand     string            `json:"custom_runner_command"`
	CustomACPCommand        string            `json:"custom_acp_command,omitempty"`
	RunnerModelsByPreset    map[string]string `json:"runner_models_by_preset,omitempty"`
	RunnerThinkingByPreset  map[string]string `json:"runner_thinking_by_preset,omitempty"`
	AutoPushOnCommit        bool              `json:"auto_push_on_commit"`
	ScheduledDistillEnabled bool              `json:"scheduled_distill_enabled"`
	DailyDistillHour        int               `json:"daily_distill_hour"`
	DailyDistillMinute      int               `json:"daily_distill_minute"`
	WeeklyDistillWeekday    int               `json:"weekly_distill_weekday"`
	WeeklyDistillHour       int               `json:"weekly_distill_hour"`
	WeeklyDistillMinute     int               `json:"weekly_distill_minute"`
	AutoCommitOnPass        bool              `json:"auto_commit_on_pass"`
	BatchConcurrency        int               `json:"batch_concurrency"`
	DefaultLandingTab       string            `json:"default_landing_tab"`
	ShowTrayBadge           bool              `json:"show_tray_badge"`
	WikiSkillSource         string            `json:"wiki_skill_source"`
	WikiSkillName           string            `json:"wiki_skill_name"`
	WikiSkillCustomPath     string            `json:"wiki_skill_custom_path"`
	DefaultSearchHops       int               `json:"default_search_hops"`
	RerankProvider          string            `json:"rerank_provider"`
	RerankEndpoint          string            `json:"rerank_endpoint"`
	RerankModel             string            `json:"rerank_model"`
	RerankAPIKey            string            `json:"rerank_api_key,omitempty"`
	RerankTimeoutMs         int               `json:"rerank_timeout_ms"`
}

// DefaultMemoryConfig returns backward-compatible defaults for AI Memory.
func DefaultMemoryConfig() MemoryConfig {
	home, _ := os.UserHomeDir()
	return MemoryConfig{
		Enabled:                 true,
		VaultPath:               DetectDefaultVaultPath(home),
		DeviceRole:              MemoryRolePrimary,
		DeviceID:                "",
		HotMaxLines:             DefaultMemoryHotMaxLines,
		AutoIndexOnLaunch:       true,
		AgentRunnerPreset:       MemoryRunnerClaude,
		AgentRunnerTransport:    MemoryTransportACP,
		CustomRunnerCommand:     "",
		CustomACPCommand:        "",
		RunnerModelsByPreset:    map[string]string{},
		RunnerThinkingByPreset:  map[string]string{},
		AutoPushOnCommit:        false,
		ScheduledDistillEnabled: false,
		DailyDistillHour:        22,
		DailyDistillMinute:      30,
		WeeklyDistillWeekday:    1,
		WeeklyDistillHour:       21,
		WeeklyDistillMinute:     0,
		AutoCommitOnPass:        false,
		BatchConcurrency:        DefaultBatchConcurrency,
		DefaultLandingTab:       "overview",
		ShowTrayBadge:           true,
		WikiSkillSource:         DefaultWikiSkillSource,
		WikiSkillName:           DefaultWikiSkillName,
		WikiSkillCustomPath:     "",
		DefaultSearchHops:       DefaultMemorySearchHops,
		RerankProvider:          MemoryRerankOff,
		RerankEndpoint:          "",
		RerankModel:             "",
		RerankAPIKey:            "",
		RerankTimeoutMs:         DefaultMemoryRerankTimeout,
	}
}

// Normalize clamps and cleans all MemoryConfig fields.
func (m *MemoryConfig) Normalize() {
	m.VaultPath = strings.TrimSpace(m.VaultPath)
	m.DeviceID = strings.TrimSpace(m.DeviceID)
	m.CustomRunnerCommand = strings.TrimSpace(m.CustomRunnerCommand)
	m.CustomACPCommand = strings.TrimSpace(m.CustomACPCommand)
	m.RunnerModelsByPreset = normalizeRunnerModels(m.RunnerModelsByPreset)
	m.RunnerThinkingByPreset = normalizeRunnerThinkingLevels(m.RunnerThinkingByPreset)
	m.WikiSkillSource = strings.TrimSpace(m.WikiSkillSource)
	m.WikiSkillName = strings.TrimSpace(m.WikiSkillName)
	m.WikiSkillCustomPath = strings.TrimSpace(m.WikiSkillCustomPath)
	if (m.WikiSkillSource == "" || strings.EqualFold(m.WikiSkillSource, DefaultWikiSkillSource)) &&
		strings.EqualFold(m.WikiSkillName, "ai-memory-wiki") {
		m.WikiSkillName = DefaultWikiSkillName
	}
	switch strings.ToLower(strings.TrimSpace(m.DeviceRole)) {
	case MemoryRolePrimary, MemoryRoleSecondary:
		m.DeviceRole = strings.ToLower(strings.TrimSpace(m.DeviceRole))
	default:
		m.DeviceRole = MemoryRolePrimary
	}
	if m.HotMaxLines == 0 {
		m.HotMaxLines = DefaultMemoryHotMaxLines
	} else if m.HotMaxLines < 10 {
		m.HotMaxLines = 10
	} else if m.HotMaxLines > 500 {
		m.HotMaxLines = 500
	}
	switch strings.ToLower(strings.TrimSpace(m.AgentRunnerPreset)) {
	case MemoryRunnerClaude, MemoryRunnerCodex, MemoryRunnerAGY, MemoryRunnerCustom:
		m.AgentRunnerPreset = strings.ToLower(strings.TrimSpace(m.AgentRunnerPreset))
	case "gemini":
		m.AgentRunnerPreset = MemoryRunnerAGY
	default:
		m.AgentRunnerPreset = MemoryRunnerClaude
	}
	m.AgentRunnerTransport = m.NormalizedTransport()
	if m.DailyDistillHour < 0 || m.DailyDistillHour > 23 {
		m.DailyDistillHour = 22
	}
	if m.DailyDistillMinute < 0 || m.DailyDistillMinute > 59 {
		m.DailyDistillMinute = 30
	}
	if m.WeeklyDistillWeekday < 1 || m.WeeklyDistillWeekday > 7 {
		m.WeeklyDistillWeekday = 1
	}
	if m.WeeklyDistillHour < 0 || m.WeeklyDistillHour > 23 {
		m.WeeklyDistillHour = 21
	}
	if m.WeeklyDistillMinute < 0 || m.WeeklyDistillMinute > 59 {
		m.WeeklyDistillMinute = 0
	}
	if m.BatchConcurrency <= 0 {
		m.BatchConcurrency = DefaultBatchConcurrency
	} else if m.BatchConcurrency < MinBatchConcurrency {
		m.BatchConcurrency = MinBatchConcurrency
	} else if m.BatchConcurrency > MaxBatchConcurrency {
		m.BatchConcurrency = MaxBatchConcurrency
	}
	switch strings.ToLower(strings.TrimSpace(m.DefaultLandingTab)) {
	case "overview", "sessions", "inbox", "last":
		m.DefaultLandingTab = strings.ToLower(strings.TrimSpace(m.DefaultLandingTab))
	default:
		m.DefaultLandingTab = "overview"
	}
	if m.DefaultSearchHops >= 2 {
		m.DefaultSearchHops = 2
	} else {
		m.DefaultSearchHops = DefaultMemorySearchHops
	}
	switch strings.ToLower(strings.TrimSpace(m.RerankProvider)) {
	case MemoryRerankAPI, MemoryRerankOpenAIDecision, MemoryRerankOff:
		m.RerankProvider = strings.ToLower(strings.TrimSpace(m.RerankProvider))
	default:
		m.RerankProvider = MemoryRerankOff
	}
	m.RerankEndpoint = strings.TrimSpace(m.RerankEndpoint)
	m.RerankModel = strings.TrimSpace(m.RerankModel)
	m.RerankAPIKey = strings.TrimSpace(m.RerankAPIKey)
	if m.RerankTimeoutMs <= 0 {
		m.RerankTimeoutMs = DefaultMemoryRerankTimeout
	} else if m.RerankTimeoutMs < MinMemoryRerankTimeout {
		m.RerankTimeoutMs = MinMemoryRerankTimeout
	} else if m.RerankTimeoutMs > MaxMemoryRerankTimeout {
		m.RerankTimeoutMs = MaxMemoryRerankTimeout
	}
}

// NormalizedTransport returns "acp" or "cli", defaulting unknown values to "acp".
func (m MemoryConfig) NormalizedTransport() string {
	switch strings.ToLower(strings.TrimSpace(m.AgentRunnerTransport)) {
	case MemoryTransportCLI:
		return MemoryTransportCLI
	default:
		return MemoryTransportACP
	}
}

// AgentModel returns the configured model override for preset (or the active preset when empty).
func (m MemoryConfig) AgentModel(preset string) string {
	key := m.resolvedPresetKey(preset)
	if len(m.RunnerModelsByPreset) == 0 {
		return ""
	}
	return strings.TrimSpace(m.RunnerModelsByPreset[key])
}

// SetAgentModel sets or clears the model override for preset (or the active preset when empty).
func (m *MemoryConfig) SetAgentModel(preset, model string) {
	if m == nil {
		return
	}
	key := m.resolvedPresetKey(preset)
	trimmed := strings.TrimSpace(model)
	if m.RunnerModelsByPreset == nil {
		if trimmed == "" {
			return
		}
		m.RunnerModelsByPreset = map[string]string{}
	}
	if trimmed == "" {
		delete(m.RunnerModelsByPreset, key)
	} else {
		m.RunnerModelsByPreset[key] = trimmed
	}
}

// AgentThinkingLevel returns the normalized thinking level for preset (or the active preset when empty).
func (m MemoryConfig) AgentThinkingLevel(preset string) string {
	key := m.resolvedPresetKey(preset)
	if len(m.RunnerThinkingByPreset) == 0 {
		return ""
	}
	return normalizeThinkingToken(key, m.RunnerThinkingByPreset[key])
}

// SetAgentThinkingLevel sets or clears the thinking level for preset (or the active preset when empty).
func (m *MemoryConfig) SetAgentThinkingLevel(preset, level string) {
	if m == nil {
		return
	}
	key := m.resolvedPresetKey(preset)
	normalized := normalizeThinkingToken(key, level)
	if m.RunnerThinkingByPreset == nil {
		if normalized == "" {
			return
		}
		m.RunnerThinkingByPreset = map[string]string{}
	}
	if normalized == "" {
		delete(m.RunnerThinkingByPreset, key)
	} else {
		m.RunnerThinkingByPreset[key] = normalized
	}
}

// EffectiveThinkingLevel returns the effective normalized thinking level for preset.
func (m MemoryConfig) EffectiveThinkingLevel(preset string) string {
	return m.AgentThinkingLevel(preset)
}

// ThinkingCLIValue returns the CLI/ACP thinking value for preset, or empty string when unset.
func (m MemoryConfig) ThinkingCLIValue(preset string) string {
	return m.AgentThinkingLevel(preset)
}

// CatalogCacheKey returns the cache key identifying the active runner/transport/command combo.
func (m MemoryConfig) CatalogCacheKey() string {
	preset := m.resolvedPresetKey("")
	transport := m.NormalizedTransport()
	if preset == MemoryRunnerCustom {
		cmd := m.CustomRunnerCommand
		if transport == MemoryTransportACP {
			cmd = m.CustomACPCommand
		}
		return preset + "|" + transport + "|" + cmd
	}
	return preset + "|" + transport
}

// RunnerDisplayLabel returns a human-readable summary of the active runner configuration.
func (m MemoryConfig) RunnerDisplayLabel() string {
	preset := m.resolvedPresetKey("")
	parts := []string{runnerPresetTitle(preset)}
	if m.NormalizedTransport() == MemoryTransportACP {
		parts = append(parts, "ACP")
	}
	if model := m.AgentModel(preset); model != "" {
		parts = append(parts, model)
	}
	if thinking := m.EffectiveThinkingLevel(preset); thinking != "" {
		parts = append(parts, thinkingDisplayTitle(thinking))
	}
	return strings.Join(parts, " · ")
}

// RunnerRecordName returns the canonical runner name persisted in RunRecord.Runner.
func (m MemoryConfig) RunnerRecordName() string {
	preset := m.resolvedPresetKey("")
	base := preset
	if m.NormalizedTransport() == MemoryTransportACP {
		base = preset + " (acp)"
	}
	var tags []string
	if model := m.AgentModel(preset); model != "" {
		tags = append(tags, model)
	}
	if effort := m.ThinkingCLIValue(preset); effort != "" {
		tags = append(tags, effort)
	}
	if len(tags) == 0 {
		return base
	}
	return fmt.Sprintf("%s [%s]", base, strings.Join(tags, ", "))
}

// CommandPreview renders a display preview of the resolved ACP/CLI command.
func (m MemoryConfig) CommandPreview(vaultDisplay string) string {
	preset := m.resolvedPresetKey("")
	model := m.AgentModel(preset)
	effort := m.ThinkingCLIValue(preset)

	if m.NormalizedTransport() == MemoryTransportACP {
		rawCustom := ""
		if preset == MemoryRunnerCustom {
			rawCustom = m.CustomACPCommand
		}
		customHasModel := strings.Contains(rawCustom, "{model}")
		customHasThinking := strings.Contains(rawCustom, "{thinking_level}")
		var base string
		if preset == MemoryRunnerCustom && rawCustom != "" {
			rendered := rawCustom
			if customHasModel {
				rendered = strings.ReplaceAll(rendered, "{model}", model)
			}
			if customHasThinking {
				rendered = strings.ReplaceAll(rendered, "{thinking_level}", effort)
			}
			base = rendered
		} else {
			base = strings.ReplaceAll(acpCommandHint(preset), "<vault>", vaultDisplay)
		}
		var annotations []string
		if model != "" && !customHasModel {
			annotations = append(annotations, "model="+model)
		}
		if effort != "" && !customHasThinking {
			annotations = append(annotations, "thought_level="+effort)
		}
		if len(annotations) == 0 {
			return base
		}
		return fmt.Sprintf("%s  [session: %s]", base, strings.Join(annotations, ", "))
	}

	switch preset {
	case MemoryRunnerClaude:
		parts := []string{"claude"}
		if model != "" {
			parts = append(parts, "--model", model)
		}
		if effort != "" {
			parts = append(parts, "--effort", effort)
		}
		parts = append(parts, "-p", "-", "--add-dir", vaultDisplay)
		return strings.Join(parts, " ")
	case MemoryRunnerCodex:
		parts := []string{"codex", "exec"}
		if model != "" {
			parts = append(parts, "--model", model)
		}
		if effort != "" {
			parts = append(parts, "-c", fmt.Sprintf("'model_reasoning_effort=\"%s\"'", effort))
		}
		parts = append(parts, "-C", vaultDisplay, "-")
		return strings.Join(parts, " ")
	case MemoryRunnerAGY:
		parts := []string{"agy", "--dangerously-skip-permissions", "--add-dir", vaultDisplay}
		if model != "" {
			parts = append(parts, "--model", model)
		}
		if effort != "" {
			parts = append(parts, "--effort", effort)
		}
		parts = append(parts, "-p", "\"<prompt>\"")
		return strings.Join(parts, " ")
	default:
		if m.CustomRunnerCommand == "" {
			return "my-agent --prompt {prompt_file} --vault {vault_path}"
		}
		rendered := m.CustomRunnerCommand
		if strings.Contains(rendered, "{model}") {
			rendered = strings.ReplaceAll(rendered, "{model}", model)
		}
		if strings.Contains(rendered, "{thinking_level}") {
			rendered = strings.ReplaceAll(rendered, "{thinking_level}", effort)
		}
		return rendered
	}
}

// ScheduleSummaryText returns a concise summary of the daily/weekly schedule.
func (m MemoryConfig) ScheduleSummaryText() string {
	return fmt.Sprintf(
		"每日 %02d:%02d · 每%s %02d:%02d（主力机）",
		m.DailyDistillHour,
		m.DailyDistillMinute,
		m.WeekdayTitle(m.WeeklyDistillWeekday),
		m.WeeklyDistillHour,
		m.WeeklyDistillMinute,
	)
}

// ScheduleSettingsSubtitle returns the settings subtitle describing the schedule.
func (m MemoryConfig) ScheduleSettingsSubtitle() string {
	return fmt.Sprintf(
		"主力机每天 %02d:%02d 运行今日整理，每%s %02d:%02d 运行每周升维",
		m.DailyDistillHour,
		m.DailyDistillMinute,
		m.WeekdayTitle(m.WeeklyDistillWeekday),
		m.WeeklyDistillHour,
		m.WeeklyDistillMinute,
	)
}

// WeekdayTitle converts a Swift-compatible weekday number (1=Sun..7=Sat) to its Chinese label.
func (m MemoryConfig) WeekdayTitle(weekday int) string {
	switch weekday {
	case 1:
		return "周日"
	case 2:
		return "周一"
	case 3:
		return "周二"
	case 4:
		return "周三"
	case 5:
		return "周四"
	case 6:
		return "周五"
	case 7:
		return "周六"
	default:
		return "周日"
	}
}

func (m MemoryConfig) resolvedPresetKey(preset string) string {
	p := strings.ToLower(strings.TrimSpace(preset))
	if p == "" {
		p = strings.ToLower(strings.TrimSpace(m.AgentRunnerPreset))
	}
	switch p {
	case MemoryRunnerClaude, MemoryRunnerCodex, MemoryRunnerAGY, MemoryRunnerCustom:
		return p
	case "gemini":
		return MemoryRunnerAGY
	default:
		return MemoryRunnerClaude
	}
}

func runnerPresetTitle(preset string) string {
	switch preset {
	case MemoryRunnerClaude:
		return "Claude Code"
	case MemoryRunnerCodex:
		return "Codex"
	case MemoryRunnerAGY:
		return "Antigravity (agy)"
	case MemoryRunnerCustom:
		return "自定义命令"
	default:
		return preset
	}
}

func acpCommandHint(preset string) string {
	switch preset {
	case MemoryRunnerClaude:
		return "claude-code-acp"
	case MemoryRunnerCodex:
		return "codex-acp"
	case MemoryRunnerAGY:
		return "agy acp --add-dir <vault>"
	default:
		return "opencode acp"
	}
}

func thinkingDisplayTitle(raw string) string {
	trimmed := strings.TrimSpace(raw)
	switch strings.ToLower(trimmed) {
	case "", "auto":
		return "默认"
	case "none", "off":
		return "Off"
	case "minimal":
		return "Minimal"
	case "low":
		return "Low"
	case "medium":
		return "Medium"
	case "high":
		return "High"
	case "xhigh":
		return "XHigh"
	case "max":
		return "Max"
	case "ultra":
		return "Ultra"
	case "persistent":
		return "Persistent"
	default:
		runes := []rune(trimmed)
		if len(runes) > 0 && unicode.IsLower(runes[0]) {
			runes[0] = unicode.ToUpper(runes[0])
			return string(runes)
		}
		return trimmed
	}
}

func normalizeThinkingToken(preset, raw string) string {
	trimmed := strings.ToLower(strings.TrimSpace(raw))
	if trimmed == "" || trimmed == "auto" {
		return ""
	}
	if preset == MemoryRunnerClaude && trimmed == "none" {
		return ""
	}
	return trimmed
}

func normalizeRunnerModels(raw map[string]string) map[string]string {
	result := map[string]string{}
	for rawKey, rawVal := range raw {
		key := strings.TrimSpace(rawKey)
		val := strings.TrimSpace(rawVal)
		if key == "" || val == "" {
			continue
		}
		result[key] = val
	}
	return result
}

func normalizeRunnerThinkingLevels(raw map[string]string) map[string]string {
	result := map[string]string{}
	for rawKey, rawLevel := range raw {
		key := strings.TrimSpace(rawKey)
		if key == "" {
			continue
		}
		normalized := normalizeThinkingToken(strings.ToLower(key), rawLevel)
		if normalized == "" {
			continue
		}
		result[key] = normalized
	}
	return result
}

// DetectDefaultVaultPath locates a local Obsidian/Tolaria vault directory if one exists.
func DetectDefaultVaultPath(homeDir string) string {
	home := strings.TrimSpace(homeDir)
	if home != "" {
		primary := filepath.Join(home, "Documents", "Ive4-Vualt")
		if info, err := os.Stat(primary); err == nil && info.IsDir() {
			return primary
		}
	}
	var tolariaCandidates []string
	if home != "" {
		tolariaCandidates = append(tolariaCandidates,
			filepath.Join(home, ".config", "com.tolaria.app", "vaults.json"),
			filepath.Join(home, "AppData", "Roaming", "com.tolaria.app", "vaults.json"),
		)
	}
	if appData := strings.TrimSpace(os.Getenv("APPDATA")); appData != "" {
		tolariaCandidates = append(tolariaCandidates, filepath.Join(appData, "com.tolaria.app", "vaults.json"))
	}
	for _, candidate := range tolariaCandidates {
		data, err := os.ReadFile(candidate)
		if err != nil {
			continue
		}
		if parsed := ParseTolariaVaultPath(data); parsed != "" {
			if info, serr := os.Stat(parsed); serr == nil && info.IsDir() {
				return parsed
			}
		}
	}
	return ""
}

// ParseTolariaVaultPath extracts the active vault path from Tolaria's vaults.json format.
func ParseTolariaVaultPath(data []byte) string {
	var raw any
	if err := json.Unmarshal(data, &raw); err != nil {
		return ""
	}
	if obj, ok := raw.(map[string]any); ok {
		for _, k := range []string{"active", "activePath"} {
			if s, ok := obj[k].(string); ok && strings.TrimSpace(s) != "" {
				return strings.TrimSpace(s)
			}
		}
		if list, ok := obj["vaults"].([]any); ok {
			// Prefer entry with active == true
			for _, item := range list {
				if m, ok := item.(map[string]any); ok {
					if active, ok := m["active"].(bool); ok && active {
						if p, ok := m["path"].(string); ok && strings.TrimSpace(p) != "" {
							return strings.TrimSpace(p)
						}
					}
				}
			}
			// Otherwise take first valid entry (object with path or string)
			for _, item := range list {
				if m, ok := item.(map[string]any); ok {
					if p, ok := m["path"].(string); ok && strings.TrimSpace(p) != "" {
						return strings.TrimSpace(p)
					}
				} else if s, ok := item.(string); ok && strings.TrimSpace(s) != "" {
					return strings.TrimSpace(s)
				}
			}
		}
	}
	if arr, ok := raw.([]any); ok {
		for _, item := range arr {
			if m, ok := item.(map[string]any); ok {
				if p, ok := m["path"].(string); ok && strings.TrimSpace(p) != "" {
					return strings.TrimSpace(p)
				}
			}
		}
	}
	return ""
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
		Memory:                      DefaultMemoryConfig(),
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
	c.Memory.Normalize()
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
			cleaned := strings.TrimRight(strings.ReplaceAll(src.DirectoryPath, "\\", "/"), "/")
			base := cleaned
			if idx := strings.LastIndexByte(cleaned, '/'); idx >= 0 {
				base = cleaned[idx+1:]
			}
			if base == "" || base == "." {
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
