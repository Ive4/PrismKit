// SPDX-License-Identifier: MIT
package memory

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

var (
	ansiEscapeRE     = regexp.MustCompile(`\x1B\[[0-9;?]*[A-Za-z]`)
	glogPrefixRE     = regexp.MustCompile(`^[IWEF]\d{4}\s`)
	modelIDTokenRE   = regexp.MustCompile(`^[A-Za-z0-9._:/\-\[\]]+$`)
	whitespaceSpanRE = regexp.MustCompile(`\s+`)
)

// ThinkingDisplayTitle formats a raw thinking level token for UI display.
func ThinkingDisplayTitle(rawValue string) string {
	trimmed := strings.TrimSpace(rawValue)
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

// DefaultThinkingOption builds a ThinkingOption from a raw level token.
func DefaultThinkingOption(token string) ThinkingOption {
	return ThinkingOption{
		ID:    token,
		Title: ThinkingDisplayTitle(token),
	}
}

func fallbackThinkingOptions(preset string) []ThinkingOption {
	var tokens []string
	switch strings.ToLower(strings.TrimSpace(preset)) {
	case RunnerClaude, RunnerCodex:
		tokens = []string{"low", "medium", "high", "xhigh", "max"}
	default:
		tokens = []string{"none", "low", "medium", "high", "xhigh", "max"}
	}
	opts := make([]ThinkingOption, 0, len(tokens))
	for _, tok := range tokens {
		opts = append(opts, DefaultThinkingOption(tok))
	}
	return opts
}

// ActiveThinkingOptions resolves the effective thinking-level options for cfg given an optional catalog.
func ActiveThinkingOptions(cfg Config, catalog *RunnerCatalog) []ThinkingOption {
	var resolved []ThinkingOption
	if catalog != nil && catalog.CacheKey == cfg.CatalogCacheKey() {
		trimmedModel := cfg.AgentModel("")
		if trimmedModel != "" {
			for _, m := range catalog.Models {
				if strings.EqualFold(m.ID, trimmedModel) && len(m.SupportedThinkingLevels) > 0 {
					resolved = append([]ThinkingOption(nil), m.SupportedThinkingLevels...)
					break
				}
			}
		}
		if len(resolved) == 0 && len(catalog.DefaultThinkingLevels) > 0 {
			resolved = append([]ThinkingOption(nil), catalog.DefaultThinkingLevels...)
		} else if len(resolved) == 0 {
			seen := map[string]bool{}
			for _, m := range catalog.Models {
				for _, opt := range m.SupportedThinkingLevels {
					k := strings.ToLower(opt.ID)
					if !seen[k] {
						seen[k] = true
						resolved = append(resolved, opt)
					}
				}
			}
		}
	}

	if len(resolved) == 0 {
		resolved = fallbackThinkingOptions(cfg.AgentRunnerPreset)
	}

	current := cfg.EffectiveThinkingLevel("")
	if current != "" {
		found := false
		for _, opt := range resolved {
			if strings.EqualFold(opt.ID, current) {
				found = true
				break
			}
		}
		if !found {
			resolved = append(resolved, DefaultThinkingOption(current))
		}
	}
	return resolved
}

// DiscoverRunnerCatalog discovers available models and thinking options for cfg across ACP or CLI.
func DiscoverRunnerCatalog(ctx context.Context, cfg Config, vaultPath string, sessionModels []string) RunnerCatalog {
	if ctx == nil {
		ctx = context.Background()
	}
	key := cfg.CatalogCacheKey()
	nowMs := time.Now().UnixMilli()

	if cfg.NormalizedTransport() == config.MemoryTransportACP {
		catalog, err := DiscoverACPCapabilities(ctx, cfg, vaultPath, cfg.AgentModel(""))
		if err != nil {
			return RunnerCatalog{
				CacheKey:              key,
				Models:                []DiscoveredModel{},
				DefaultThinkingLevels: []ThinkingOption{},
				SourceLabel:           "ACP",
				ErrorMessage:          err.Error(),
				FetchedAtMs:           nowMs,
			}
		}
		return *catalog
	}

	switch cfg.AgentRunnerPreset {
	case RunnerAGY:
		return discoverAgyCLI(ctx, key, vaultPath)
	case RunnerCodex:
		return discoverCodexCLI(ctx, key, vaultPath)
	case RunnerClaude:
		return discoverClaudeCLI(ctx, key, sessionModels)
	case RunnerCustom:
		return discoverCustomCLI(ctx, key, cfg.CustomRunnerCommand, vaultPath)
	default:
		return RunnerCatalog{
			CacheKey:              key,
			Models:                []DiscoveredModel{},
			DefaultThinkingLevels: []ThinkingOption{},
			SourceLabel:           cfg.AgentRunnerPreset,
			FetchedAtMs:           nowMs,
		}
	}
}

var resolveDiscoveryBinary = ResolveBinary

func discoverAgyCLI(ctx context.Context, cacheKey, vaultPath string) RunnerCatalog {
	bin := resolveDiscoveryBinary("agy")
	if bin == "" {
		return RunnerCatalog{
			CacheKey:              cacheKey,
			Models:                []DiscoveredModel{},
			DefaultThinkingLevels: []ThinkingOption{},
			SourceLabel:           "agy",
			ErrorMessage:          "未找到 `agy` 可执行文件，请确认已安装 Antigravity CLI。",
			FetchedAtMs:           time.Now().UnixMilli(),
		}
	}
	stdout, stderr, timedOut := runCaptureProcess(ctx, bin, []string{"models"}, vaultPath, 10*time.Second)
	models := ParseAgyModelsOutput(stdout)
	if len(models) > 0 {
		return RunnerCatalog{
			CacheKey:              cacheKey,
			Models:                models,
			DefaultThinkingLevels: []ThinkingOption{},
			SourceLabel:           "agy models",
			FetchedAtMs:           time.Now().UnixMilli(),
		}
	}
	errMsg := strings.TrimSpace(stderr)
	if timedOut {
		errMsg = "执行 `agy models` 超时，请稍后重试"
	} else if errMsg == "" {
		errMsg = "`agy models` 未返回可用模型，请确认已登录并可访问网络"
	}
	return RunnerCatalog{
		CacheKey:              cacheKey,
		Models:                []DiscoveredModel{},
		DefaultThinkingLevels: []ThinkingOption{},
		SourceLabel:           "agy models",
		ErrorMessage:          errMsg,
		FetchedAtMs:           time.Now().UnixMilli(),
	}
}

func codexHomeDirectory() string {
	if raw := strings.TrimSpace(os.Getenv("CODEX_HOME")); raw != "" {
		return raw
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".codex")
}

func discoverCodexCLI(ctx context.Context, cacheKey, vaultPath string) RunnerCatalog {
	codexHome := codexHomeDirectory()
	var models []DiscoveredModel
	var sourceParts []string

	if bin := resolveDiscoveryBinary("codex"); bin != "" {
		if live := fetchCodexAppServerModels(ctx, bin, vaultPath, 6*time.Second); len(live) > 0 {
			models = live
			sourceParts = append(sourceParts, "codex app-server")
		}
	}
	if len(models) == 0 {
		cachePath := filepath.Join(codexHome, "models_cache.json")
		if data, err := os.ReadFile(cachePath); err == nil {
			if cached := ParseCodexModelsCache(data); len(cached) > 0 {
				models = cached
				sourceParts = append(sourceParts, "models_cache.json")
			}
		}
	}

	configPath := filepath.Join(codexHome, "config.toml")
	if data, err := os.ReadFile(configPath); err == nil {
		if cfgModel := ParseCodexConfigModel(string(data)); cfgModel != "" {
			exists := false
			for _, m := range models {
				if strings.EqualFold(m.ID, cfgModel) {
					exists = true
					break
				}
			}
			if !exists {
				models = append([]DiscoveredModel{{
					ID:                      cfgModel,
					Title:                   cfgModel,
					SupportedThinkingLevels: []ThinkingOption{},
				}}, models...)
				sourceParts = append(sourceParts, "config.toml")
			}
		}
	}

	if len(models) > 0 {
		return RunnerCatalog{
			CacheKey:              cacheKey,
			Models:                models,
			DefaultThinkingLevels: []ThinkingOption{},
			SourceLabel:           strings.Join(sourceParts, " + "),
			FetchedAtMs:           time.Now().UnixMilli(),
		}
	}
	return RunnerCatalog{
		CacheKey:              cacheKey,
		Models:                []DiscoveredModel{},
		DefaultThinkingLevels: []ThinkingOption{},
		SourceLabel:           "codex",
		ErrorMessage:          "未获取到 Codex 模型列表，请先运行一次 codex 或手动输入模型 ID",
		FetchedAtMs:           time.Now().UnixMilli(),
	}
}

func fetchCodexAppServerModels(ctx context.Context, executable, vaultPath string, timeout time.Duration) []DiscoveredModel {
	runCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	cmd := exec.CommandContext(runCtx, executable, "app-server")
	if info, err := os.Stat(vaultPath); err == nil && info.IsDir() {
		cmd.Dir = vaultPath
	}
	setProcessGroup(cmd)
	cmd.Env = withExpandedPATH(os.Environ())

	stdinPipe, err := cmd.StdinPipe()
	if err != nil {
		return nil
	}
	stdoutPipe, err := cmd.StdoutPipe()
	if err != nil {
		_ = stdinPipe.Close()
		return nil
	}
	stderrPipe, err := cmd.StderrPipe()
	if err != nil {
		_ = stdinPipe.Close()
		_ = stdoutPipe.Close()
		return nil
	}
	if err := cmd.Start(); err != nil {
		return nil
	}

	go func() { _, _ = io.Copy(io.Discard, stderrPipe) }()

	writeJSON := func(obj map[string]any) {
		data, jerr := json.Marshal(obj)
		if jerr != nil {
			return
		}
		data = append(data, '\n')
		_, _ = stdinPipe.Write(data)
	}

	resultCh := make(chan map[string]any, 1)
	go func() {
		defer close(resultCh)
		reader := bufio.NewReader(stdoutPipe)
		for {
			line, rerr := reader.ReadBytes('\n')
			trimmed := strings.TrimSpace(string(line))
			if trimmed != "" {
				var obj map[string]any
				if json.Unmarshal([]byte(trimmed), &obj) == nil {
					id, ok := acpIntID(obj["id"])
					if ok && id == 1 {
						writeJSON(map[string]any{
							"jsonrpc": "2.0",
							"id":      2,
							"method":  "model/list",
							"params":  map[string]any{},
						})
					} else if ok && id == 2 {
						if res, ok := obj["result"].(map[string]any); ok {
							resultCh <- res
						}
						return
					}
				}
			}
			if rerr != nil {
				return
			}
		}
	}()

	writeJSON(map[string]any{
		"jsonrpc": "2.0",
		"id":      1,
		"method":  "initialize",
		"params": map[string]any{
			"clientInfo": map[string]any{
				"name":    acpClientName,
				"version": acpClientVersion,
			},
		},
	})

	var res map[string]any
	select {
	case res = <-resultCh:
	case <-runCtx.Done():
	}

	_ = stdinPipe.Close()
	killProcessTree(cmd)
	_ = cmd.Wait()

	if res == nil {
		return nil
	}
	return ParseCodexAppServerModelList(res)
}

func discoverClaudeCLI(ctx context.Context, cacheKey string, sessionModels []string) RunnerCatalog {
	home, _ := os.UserHomeDir()
	settingsPath := filepath.Join(home, ".claude", "settings.json")
	var settingsModels []string
	var settingsAPIKey, settingsBaseURL string
	if data, err := os.ReadFile(settingsPath); err == nil {
		settingsModels, settingsAPIKey, settingsBaseURL = ParseClaudeSettings(data)
	}

	var sources []string
	seen := map[string]bool{}
	result := []DiscoveredModel{}
	appendModel := func(m DiscoveredModel) {
		id := strings.TrimSpace(m.ID)
		if id == "" {
			return
		}
		k := strings.ToLower(id)
		if seen[k] {
			return
		}
		seen[k] = true
		if m.SupportedThinkingLevels == nil {
			m.SupportedThinkingLevels = []ThinkingOption{}
		}
		result = append(result, m)
	}

	apiKey := strings.TrimSpace(os.Getenv("ANTHROPIC_API_KEY"))
	if apiKey == "" {
		apiKey = settingsAPIKey
	}
	baseURL := strings.TrimSpace(os.Getenv("ANTHROPIC_BASE_URL"))
	if baseURL == "" {
		baseURL = settingsBaseURL
	}
	if baseURL == "" {
		baseURL = "https://api.anthropic.com"
	}

	if apiKey != "" {
		if apiModels := fetchAnthropicModels(ctx, baseURL, apiKey, 4*time.Second); len(apiModels) > 0 {
			sources = append(sources, "API /v1/models")
			for _, m := range apiModels {
				appendModel(m)
			}
		}
	}

	if envModel := strings.TrimSpace(os.Getenv("ANTHROPIC_MODEL")); envModel != "" {
		sources = append(sources, "ANTHROPIC_MODEL")
		appendModel(DiscoveredModel{ID: envModel, Title: envModel})
	}

	if len(settingsModels) > 0 {
		sources = append(sources, "settings.json")
		for _, m := range settingsModels {
			appendModel(DiscoveredModel{ID: m, Title: m})
		}
	}

	var cleanSession []string
	for _, m := range sessionModels {
		if t := strings.TrimSpace(m); t != "" {
			cleanSession = append(cleanSession, t)
		}
	}
	if len(cleanSession) > 0 {
		sources = append(sources, "历史会话")
		for _, m := range cleanSession {
			appendModel(DiscoveredModel{ID: m, Title: m})
		}
	}

	if len(result) > 0 {
		return RunnerCatalog{
			CacheKey:              cacheKey,
			Models:                result,
			DefaultThinkingLevels: []ThinkingOption{},
			SourceLabel:           strings.Join(sources, " + "),
			FetchedAtMs:           time.Now().UnixMilli(),
		}
	}
	return RunnerCatalog{
		CacheKey:              cacheKey,
		Models:                []DiscoveredModel{},
		DefaultThinkingLevels: []ThinkingOption{},
		SourceLabel:           "claude",
		ErrorMessage:          "未检测到本地 Claude 模型列表，可手动输入模型 ID 或切换 ACP 协议自动拉取",
		FetchedAtMs:           time.Now().UnixMilli(),
	}
}

func fetchAnthropicModels(ctx context.Context, baseURL, apiKey string, timeout time.Duration) []DiscoveredModel {
	trimmed := strings.TrimRight(strings.TrimSpace(baseURL), "/")
	endpoint := trimmed + "/v1/models"
	if strings.HasSuffix(trimmed, "/v1") {
		endpoint = trimmed + "/models"
	}
	parsed, err := url.Parse(endpoint)
	if err != nil {
		return nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, endpoint, nil)
	if err != nil {
		return nil
	}
	req.Header.Set("x-api-key", apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")
	if !strings.EqualFold(parsed.Hostname(), "api.anthropic.com") {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

	client := &http.Client{Timeout: timeout}
	resp, err := client.Do(req)
	if err != nil {
		return nil
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil
	}
	return ParseAnthropicModelsResponse(data)
}

func discoverCustomCLI(ctx context.Context, cacheKey, command, vaultPath string) RunnerCatalog {
	parts := SplitShellArguments(command)
	if len(parts) == 0 || parts[0] == "" {
		return RunnerCatalog{
			CacheKey:              cacheKey,
			Models:                []DiscoveredModel{},
			DefaultThinkingLevels: []ThinkingOption{},
			SourceLabel:           "自定义命令",
			FetchedAtMs:           time.Now().UnixMilli(),
		}
	}
	base := strings.ToLower(filepath.Base(parts[0]))
	base = strings.TrimSuffix(strings.TrimSuffix(strings.TrimSuffix(base, ".exe"), ".cmd"), ".bat")
	if base == "opencode" {
		if bin := resolveDiscoveryBinary(parts[0]); bin != "" {
			stdout, _, _ := runCaptureProcess(ctx, bin, []string{"models"}, vaultPath, 8*time.Second)
			models := ParseLinePerModelOutput(stdout)
			errMsg := ""
			if len(models) == 0 {
				errMsg = "`opencode models` 未返回可用模型"
			}
			return RunnerCatalog{
				CacheKey:              cacheKey,
				Models:                models,
				DefaultThinkingLevels: []ThinkingOption{},
				SourceLabel:           "opencode models",
				ErrorMessage:          errMsg,
				FetchedAtMs:           time.Now().UnixMilli(),
			}
		}
	}
	return RunnerCatalog{
		CacheKey:              cacheKey,
		Models:                []DiscoveredModel{},
		DefaultThinkingLevels: []ThinkingOption{},
		SourceLabel:           "自定义命令",
		FetchedAtMs:           time.Now().UnixMilli(),
	}
}

// ParseAgyModelsOutput parses `agy models` output, stripping ANSI escapes, CR progress lines, and log noise.
func ParseAgyModelsOutput(output string) []DiscoveredModel {
	stripped := ansiEscapeRE.ReplaceAllString(output, "")
	models := []DiscoveredModel{}
	seen := map[string]bool{}

	for _, rawLine := range strings.Split(stripped, "\n") {
		if idx := strings.LastIndex(rawLine, "\r"); idx >= 0 {
			rawLine = rawLine[idx+1:]
		}
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		if strings.Contains(line, "Fetching available models") ||
			strings.HasPrefix(line, "ERROR:") ||
			glogPrefixRE.MatchString(line) {
			continue
		}
		loc := whitespaceSpanRE.FindStringIndex(line)
		if loc == nil {
			continue
		}
		id := strings.TrimSpace(line[:loc[0]])
		title := strings.TrimSpace(line[loc[1]:])
		if id == "" || !modelIDTokenRE.MatchString(id) || seen[strings.ToLower(id)] {
			continue
		}
		seen[strings.ToLower(id)] = true
		if title == "" {
			title = id
		}
		models = append(models, DiscoveredModel{
			ID:                      id,
			Title:                   title,
			SupportedThinkingLevels: []ThinkingOption{},
		})
	}
	return models
}

// ParseCodexAppServerModelList parses the JSON-RPC result from `codex app-server` `model/list`.
func ParseCodexAppServerModelList(result map[string]any) []DiscoveredModel {
	data := extractMapSlice(result, "data")
	if len(data) == 0 {
		return []DiscoveredModel{}
	}
	models := make([]DiscoveredModel, 0, len(data))
	seen := map[string]bool{}

	for _, entry := range data {
		id := strings.TrimSpace(stringFirst(entry, "model", "id", "slug"))
		if id == "" || seen[strings.ToLower(id)] {
			continue
		}
		seen[strings.ToLower(id)] = true
		title := strings.TrimSpace(stringFirst(entry, "displayName", "display_name"))
		if title == "" {
			title = id
		}
		desc := strings.TrimSpace(stringFirst(entry, "description"))
		defaultEffort := strings.ToLower(strings.TrimSpace(stringFirst(entry, "defaultReasoningEffort", "default_reasoning_effort")))

		efforts := []ThinkingOption{}
		seenEfforts := map[string]bool{}
		rawEfforts := extractMapSlice(entry, "supportedReasoningEfforts", "supported_reasoning_efforts")
		for _, eff := range rawEfforts {
			tok := strings.ToLower(strings.TrimSpace(stringFirst(eff, "reasoningEffort", "effort")))
			if tok == "" || seenEfforts[tok] {
				continue
			}
			seenEfforts[tok] = true
			efforts = append(efforts, ThinkingOption{
				ID:          tok,
				Title:       ThinkingDisplayTitle(tok),
				Description: strings.TrimSpace(stringFirst(eff, "description")),
			})
		}

		models = append(models, DiscoveredModel{
			ID:                      id,
			Title:                   title,
			Description:             desc,
			DefaultThinkingLevel:    defaultEffort,
			SupportedThinkingLevels: efforts,
		})
	}
	return models
}

// ParseCodexModelsCache parses `$CODEX_HOME/models_cache.json`.
func ParseCodexModelsCache(data []byte) []DiscoveredModel {
	var root map[string]any
	if json.Unmarshal(data, &root) != nil {
		return []DiscoveredModel{}
	}
	rawModels := extractMapSlice(root, "models")
	if len(rawModels) == 0 {
		return []DiscoveredModel{}
	}

	hasListed := false
	for _, entry := range rawModels {
		if strings.EqualFold(stringFirst(entry, "visibility"), "list") {
			hasListed = true
			break
		}
	}
	filtered := rawModels
	if hasListed {
		filtered = make([]map[string]any, 0, len(rawModels))
		for _, entry := range rawModels {
			if strings.EqualFold(stringFirst(entry, "visibility"), "list") {
				filtered = append(filtered, entry)
			}
		}
	}

	sort.Slice(filtered, func(i, j int) bool {
		lp := intWithDefault(filtered[i]["priority"], 1<<30)
		rp := intWithDefault(filtered[j]["priority"], 1<<30)
		if lp != rp {
			return lp < rp
		}
		return strings.ToLower(stringFirst(filtered[i], "slug")) < strings.ToLower(stringFirst(filtered[j], "slug"))
	})

	models := make([]DiscoveredModel, 0, len(filtered))
	seen := map[string]bool{}
	for _, entry := range filtered {
		id := strings.TrimSpace(stringFirst(entry, "slug", "id"))
		if id == "" || seen[strings.ToLower(id)] {
			continue
		}
		seen[strings.ToLower(id)] = true
		title := strings.TrimSpace(stringFirst(entry, "display_name", "displayName"))
		if title == "" {
			title = id
		}
		desc := strings.TrimSpace(stringFirst(entry, "description"))
		defaultEffort := strings.ToLower(strings.TrimSpace(stringFirst(entry, "default_reasoning_level")))

		efforts := []ThinkingOption{}
		seenEfforts := map[string]bool{}
		for _, level := range extractMapSlice(entry, "supported_reasoning_levels") {
			tok := strings.ToLower(strings.TrimSpace(stringFirst(level, "effort")))
			if tok == "" || seenEfforts[tok] {
				continue
			}
			seenEfforts[tok] = true
			efforts = append(efforts, ThinkingOption{
				ID:          tok,
				Title:       ThinkingDisplayTitle(tok),
				Description: strings.TrimSpace(stringFirst(level, "description")),
			})
		}

		models = append(models, DiscoveredModel{
			ID:                      id,
			Title:                   title,
			Description:             desc,
			DefaultThinkingLevel:    defaultEffort,
			SupportedThinkingLevels: efforts,
		})
	}
	return models
}

// ParseCodexConfigModel extracts the top-level `model = "..."` value from `$CODEX_HOME/config.toml`.
func ParseCodexConfigModel(toml string) string {
	for _, rawLine := range strings.Split(toml, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if strings.HasPrefix(line, "[") {
			break
		}
		eq := strings.IndexByte(line, '=')
		if eq < 0 {
			continue
		}
		if strings.TrimSpace(line[:eq]) != "model" {
			continue
		}
		val := strings.TrimSpace(line[eq+1:])
		if hash := strings.IndexByte(val, '#'); hash >= 0 {
			val = strings.TrimSpace(val[:hash])
		}
		if len(val) >= 2 && ((val[0] == '"' && val[len(val)-1] == '"') || (val[0] == '\'' && val[len(val)-1] == '\'')) {
			val = val[1 : len(val)-1]
		}
		return strings.TrimSpace(val)
	}
	return ""
}

// ParseClaudeSettings extracts models, API key, and base URL from `~/.claude/settings.json`.
func ParseClaudeSettings(data []byte) (models []string, apiKey string, baseURL string) {
	var obj map[string]any
	if json.Unmarshal(data, &obj) != nil {
		return nil, "", ""
	}
	seen := map[string]bool{}
	add := func(raw string) {
		v := strings.TrimSpace(raw)
		if v == "" || seen[strings.ToLower(v)] {
			return
		}
		seen[strings.ToLower(v)] = true
		models = append(models, v)
	}

	add(stringFirst(obj, "model"))
	if env, ok := obj["env"].(map[string]any); ok {
		add(stringFirst(env, "ANTHROPIC_MODEL"))
		add(stringFirst(env, "ANTHROPIC_SMALL_FAST_MODEL"))
		apiKey = strings.TrimSpace(stringFirst(env, "ANTHROPIC_API_KEY"))
		baseURL = strings.TrimSpace(stringFirst(env, "ANTHROPIC_BASE_URL"))
	}
	return models, apiKey, baseURL
}

// ParseAnthropicModelsResponse parses the JSON payload returned by Anthropic `/v1/models`.
func ParseAnthropicModelsResponse(data []byte) []DiscoveredModel {
	var root map[string]any
	if json.Unmarshal(data, &root) != nil {
		return []DiscoveredModel{}
	}
	items := extractMapSlice(root, "data")
	models := make([]DiscoveredModel, 0, len(items))
	seen := map[string]bool{}
	for _, entry := range items {
		id := strings.TrimSpace(stringFirst(entry, "id"))
		if id == "" || seen[strings.ToLower(id)] {
			continue
		}
		seen[strings.ToLower(id)] = true
		display := strings.TrimSpace(stringFirst(entry, "display_name"))
		if display == "" {
			display = id
		}
		models = append(models, DiscoveredModel{
			ID:                      id,
			Title:                   display,
			SupportedThinkingLevels: []ThinkingOption{},
		})
	}
	return models
}

// ParseLinePerModelOutput parses one-model-ID-per-line CLI outputs (e.g., `opencode models`).
func ParseLinePerModelOutput(output string) []DiscoveredModel {
	stripped := ansiEscapeRE.ReplaceAllString(output, "")
	models := []DiscoveredModel{}
	seen := map[string]bool{}
	for _, rawLine := range strings.Split(stripped, "\n") {
		if idx := strings.LastIndex(rawLine, "\r"); idx >= 0 {
			rawLine = rawLine[idx+1:]
		}
		id := strings.TrimSpace(rawLine)
		if id == "" || strings.ContainsAny(id, " \t") || !modelIDTokenRE.MatchString(id) || seen[strings.ToLower(id)] {
			continue
		}
		seen[strings.ToLower(id)] = true
		models = append(models, DiscoveredModel{
			ID:                      id,
			Title:                   id,
			SupportedThinkingLevels: []ThinkingOption{},
		})
	}
	return models
}

func runCaptureProcess(ctx context.Context, executable string, args []string, cwd string, timeout time.Duration) (stdout, stderr string, timedOut bool) {
	runCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	cmd := exec.CommandContext(runCtx, executable, args...)
	if cwd != "" {
		if info, err := os.Stat(cwd); err == nil && info.IsDir() {
			cmd.Dir = cwd
		}
	}
	setProcessGroup(cmd)
	env := withExpandedPATH(os.Environ())
	env = append(env, "NO_COLOR=1")
	cmd.Env = env

	var outBuf, errBuf bytes.Buffer
	cmd.Stdout = &outBuf
	cmd.Stderr = &errBuf
	err := cmd.Run()
	if err != nil && runCtx.Err() == context.DeadlineExceeded {
		return outBuf.String(), errBuf.String(), true
	}
	return outBuf.String(), errBuf.String(), false
}

func intWithDefault(raw any, def int) int {
	if n, ok := acpIntID(raw); ok {
		return n
	}
	return def
}
