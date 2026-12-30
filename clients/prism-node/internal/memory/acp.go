// SPDX-License-Identifier: MIT
package memory

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

const (
	acpClientName        = "PrismKit"
	acpClientVersion     = "1.0.0"
	acpDefaultTimeout    = 8 * time.Second
	acpInitializeTimeout = 20 * time.Second
	acpNewSessionTimeout = 30 * time.Second
	acpOptionTimeout     = 15 * time.Second
	acpFallbackTimeout   = 10 * time.Second
	acpMaxStderrBytes    = 4000
)

var acpEffortAliases = map[string][]string{
	"none":  {"off", "disabled", "0"},
	"max":   {"xhigh", "highest"},
	"xhigh": {"extra_high", "max"},
}

var acpThinkingIDCandidates = []string{
	"thought_level",
	"reasoning_effort",
	"effort",
	"thinking",
	"thinking_level",
	"reasoning",
}

// ACPCommandSpec describes a resolved ACP stdio subprocess command.
type ACPCommandSpec struct {
	Executable     string
	Args           []string
	DisplayCommand string
}

// ACPRunOptions configures a single ACP JSON-RPC agent execution.
type ACPRunOptions struct {
	Spec          ACPCommandSpec
	ModeName      string
	PromptPath    string
	VaultPath     string
	WorkDir       string // optional isolated worktree root; defaults to VaultPath
	Prompt        string
	Model         string
	ThinkingLevel string
	Preset        string
	ExtraEnv      map[string]string
	OnOutput      func(string)
}

// ACPRunResult summarizes the outcome of RunACP.
type ACPRunResult struct {
	ExitCode     int
	StopReason   string
	AgentName    string
	AgentVersion string
	SessionID    string
	Output       string
}

type acpOptionChoice struct {
	value string
	name  string
}

type acpConfigOption struct {
	id           string
	currentValue string
	values       []acpOptionChoice
}

type acpError struct {
	code int
	msg  string
}

func (e *acpError) Error() string { return e.msg }

// ACPClient implements a newline-delimited JSON-RPC 2.0 ACP stdio client.
type ACPClient struct {
	mu              sync.Mutex
	writeMu         sync.Mutex
	cmd             *exec.Cmd
	stdin           io.WriteCloser
	cancelled       bool
	closedEOF       bool
	activeSessionID string
	nextRequestID   int
	pending         map[int]chan map[string]any
}

// NewACPClient constructs an idle ACPClient ready for Run.
func NewACPClient() *ACPClient {
	return &ACPClient{
		nextRequestID: 1,
		pending:       make(map[int]chan map[string]any),
	}
}

// ResolveACPCommand resolves the executable, arguments, and display string for the active ACP preset.
func ResolveACPCommand(cfg Config, vaultPath string) (ACPCommandSpec, error) {
	switch cfg.AgentRunnerPreset {
	case RunnerAGY:
		bin := ResolveBinary("agy")
		if bin == "" {
			return ACPCommandSpec{}, &acpError{
				code: 127,
				msg:  "未找到 `agy` 可执行文件，请确认已安装 Antigravity CLI。",
			}
		}
		return ACPCommandSpec{
			Executable:     bin,
			Args:           []string{"acp", "--add-dir", vaultPath},
			DisplayCommand: "agy acp --add-dir " + vaultPath,
		}, nil

	case RunnerClaude:
		for _, candidate := range []string{"claude-code-acp", "claude-agent-acp"} {
			if bin := ResolveBinary(candidate); bin != "" {
				return ACPCommandSpec{
					Executable:     bin,
					Args:           nil,
					DisplayCommand: candidate,
				}, nil
			}
		}
		return ACPCommandSpec{}, &acpError{
			code: 127,
			msg:  "未找到 `claude-code-acp`（@agentclientprotocol/claude-agent-acp）。请先安装适配器，或切换为「自定义命令」填入 ACP 启动命令。",
		}

	case RunnerCodex:
		bin := ResolveBinary("codex-acp")
		if bin == "" {
			return ACPCommandSpec{}, &acpError{
				code: 127,
				msg:  "未找到 `codex-acp`（@agentclientprotocol/codex-acp）。请先安装适配器，或切换为「自定义命令」填入 ACP 启动命令。",
			}
		}
		return ACPCommandSpec{
			Executable:     bin,
			Args:           nil,
			DisplayCommand: "codex-acp",
		}, nil

	case RunnerCustom:
		raw := strings.TrimSpace(cfg.CustomACPCommand)
		if raw == "" {
			return ACPCommandSpec{}, &acpError{
				code: 2,
				msg:  "自定义 ACP 命令为空。请在设置中填写命令（如 `opencode acp` 或 `gemini --experimental-acp`）。",
			}
		}
		modelValue := cfg.AgentModel(RunnerCustom)
		effortValue := cfg.ThinkingCLIValue(RunnerCustom)
		var parts []string
		for _, token := range SplitShellArguments(raw) {
			isBareModel := token == "{model}"
			isBareThinking := token == "{thinking_level}"
			expanded := strings.ReplaceAll(token, "{vault_path}", vaultPath)
			expanded = strings.ReplaceAll(expanded, "{model}", modelValue)
			expanded = strings.ReplaceAll(expanded, "{thinking_level}", effortValue)
			if (isBareModel || isBareThinking) && expanded == "" {
				continue
			}
			parts = append(parts, expanded)
		}
		if len(parts) == 0 || parts[0] == "" {
			return ACPCommandSpec{}, &acpError{code: 2, msg: "自定义 ACP 命令解析失败。"}
		}
		bin := ResolveBinary(parts[0])
		if bin == "" {
			return ACPCommandSpec{}, &acpError{
				code: 127,
				msg:  fmt.Sprintf("未找到 ACP 可执行文件 `%s`。", parts[0]),
			}
		}
		return ACPCommandSpec{
			Executable:     bin,
			Args:           parts[1:],
			DisplayCommand: raw,
		}, nil

	default:
		return ACPCommandSpec{}, &acpError{
			code: 2,
			msg:  fmt.Sprintf("未知的 runner preset：%s", cfg.AgentRunnerPreset),
		}
	}
}

// TestACPConnection performs an ACP initialize handshake to verify connectivity and agent info.
func TestACPConnection(ctx context.Context, cfg Config, vaultPath string) ACPTestResult {
	if ctx == nil {
		ctx = context.Background()
	}
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, acpDefaultTimeout)
		defer cancel()
	}

	spec, err := ResolveACPCommand(cfg, vaultPath)
	if err != nil {
		return ACPTestResult{
			OK:    false,
			Error: err.Error(),
		}
	}

	client := NewACPClient()
	cmd, stdoutPipe, stderrPipe, stdinPipe, startErr := startACPProcess(spec, vaultPath, nil)
	if startErr != nil {
		return ACPTestResult{
			OK:             false,
			DisplayCommand: spec.DisplayCommand,
			Error:          "启动 ACP 进程失败：" + startErr.Error(),
		}
	}
	client.attach(cmd, stdinPipe)

	stderrBuf := newTailBuffer(acpMaxStderrBytes)
	stderrDone := make(chan struct{})
	go drainStderr(stderrPipe, stderrBuf, nil, stderrDone)
	go client.readStdout(stdoutPipe, vaultPath, func(string) {})

	watchDone := client.watchContext(ctx)
	defer func() {
		close(watchDone)
		client.shutdown(cmd)
		<-stderrDone
	}()

	initResp, reqErr := client.sendRequest(ctx, "initialize", acpInitializeParams(), 0)
	if reqErr != nil {
		detail := strings.TrimSpace(stderrBuf.String())
		if detail == "" {
			detail = "等待 initialize 响应超时或进程提前退出。"
		}
		return ACPTestResult{
			OK:             false,
			DisplayCommand: spec.DisplayCommand,
			Error:          "ACP 握手失败：" + detail,
		}
	}
	if rpcErr, ok := initResp["error"].(map[string]any); ok {
		return ACPTestResult{
			OK:             false,
			DisplayCommand: spec.DisplayCommand,
			Error:          "ACP initialize 返回错误：" + rpcErrorMessage(rpcErr),
		}
	}
	result, ok := initResp["result"].(map[string]any)
	if !ok {
		return ACPTestResult{
			OK:             false,
			DisplayCommand: spec.DisplayCommand,
			Error:          "ACP initialize 响应缺少 result 字段。",
		}
	}
	protoVer := intValue(result["protocolVersion"])
	if protoVer == 0 {
		protoVer = 1
	}
	agentName, agentVersion := parseAgentInfo(result)
	summary := agentName
	if agentVersion != "" {
		summary += " v" + agentVersion
	}
	return ACPTestResult{
		OK:              true,
		ProtocolVersion: protoVer,
		AgentName:       agentName,
		AgentVersion:    agentVersion,
		DisplayCommand:  spec.DisplayCommand,
		Summary:         summary,
	}
}

// DiscoverACPCapabilities performs initialize -> session/new -> optional model switch to discover
// available models and thinking/thought_level options via ACP.
func DiscoverACPCapabilities(ctx context.Context, cfg Config, vaultPath, selectedModel string) (*RunnerCatalog, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, acpDefaultTimeout)
		defer cancel()
	}

	spec, err := ResolveACPCommand(cfg, vaultPath)
	if err != nil {
		return nil, err
	}

	client := NewACPClient()
	cmd, stdoutPipe, stderrPipe, stdinPipe, startErr := startACPProcess(spec, vaultPath, nil)
	if startErr != nil {
		return nil, &acpError{code: 1, msg: "启动 ACP 进程失败：" + startErr.Error()}
	}
	client.attach(cmd, stdinPipe)

	stderrBuf := newTailBuffer(acpMaxStderrBytes)
	stderrDone := make(chan struct{})
	go drainStderr(stderrPipe, stderrBuf, nil, stderrDone)
	go client.readStdout(stdoutPipe, vaultPath, func(string) {})

	watchDone := client.watchContext(ctx)
	defer func() {
		close(watchDone)
		client.shutdown(cmd)
		<-stderrDone
	}()

	initResp, reqErr := client.sendRequest(ctx, "initialize", acpInitializeParams(), 0)
	if reqErr != nil {
		detail := strings.TrimSpace(stderrBuf.String())
		if detail == "" {
			detail = "等待 initialize 响应超时或进程提前退出。"
		}
		return nil, &acpError{code: 1, msg: "ACP 握手失败：" + detail}
	}
	if rpcErr, ok := initResp["error"].(map[string]any); ok {
		return nil, &acpError{code: 1, msg: "ACP initialize 返回错误：" + rpcErrorMessage(rpcErr)}
	}
	initResult, _ := initResp["result"].(map[string]any)
	agentName, _ := parseAgentInfo(initResult)

	sessionCwd := vaultPath
	if info, serr := os.Stat(vaultPath); serr != nil || !info.IsDir() {
		if home, herr := os.UserHomeDir(); herr == nil && home != "" {
			sessionCwd = home
		}
	}
	sessionResp, sErr := client.sendRequest(ctx, "session/new", map[string]any{
		"cwd":        sessionCwd,
		"mcpServers": []any{},
	}, 0)
	if sErr != nil {
		detail := strings.TrimSpace(stderrBuf.String())
		if detail == "" {
			detail = "ACP session/new 响应超时。"
		}
		return nil, &acpError{code: 1, msg: detail}
	}
	if rpcErr, ok := sessionResp["error"].(map[string]any); ok {
		return nil, &acpError{code: 1, msg: "ACP session/new 返回错误：" + rpcErrorMessage(rpcErr)}
	}
	sessionResult, _ := sessionResp["result"].(map[string]any)
	sessionID := stringFirst(sessionResult, "sessionId", "session_id")
	configOptions := extractConfigOptions(sessionResult)

	// Refresh configOptions for the selected model if it differs from currentValue.
	trimmedSelected := strings.TrimSpace(selectedModel)
	if sessionID != "" && trimmedSelected != "" {
		if modelOpt, ok := findConfigOption(configOptions, "model", []string{"model"}); ok {
			matchedValue := matchACPOptionValue(trimmedSelected, modelOpt.values, nil)
			if !strings.EqualFold(modelOpt.currentValue, matchedValue) {
				setResp, setErr := client.sendRequest(ctx, "session/set_config_option", map[string]any{
					"sessionId": sessionID,
					"configId":  modelOpt.id,
					"value":     matchedValue,
				}, 0)
				if setErr == nil && setResp["error"] == nil {
					if setResult, ok := setResp["result"].(map[string]any); ok {
						if updated := extractConfigOptions(setResult); len(updated) > 0 {
							configOptions = updated
						}
					}
				}
			}
		}
	}

	thinkingOptions := []ThinkingOption{}
	if thinkingOpt, ok := findConfigOption(configOptions, "thought_level", acpThinkingIDCandidates); ok {
		thinkingOptions = make([]ThinkingOption, 0, len(thinkingOpt.values))
		for _, v := range thinkingOpt.values {
			title := v.name
			if title == "" {
				title = ThinkingDisplayTitle(v.value)
			}
			thinkingOptions = append(thinkingOptions, ThinkingOption{
				ID:    v.value,
				Title: title,
			})
		}
	}

	discoveredModels := []DiscoveredModel{}
	if modelOpt, ok := findConfigOption(configOptions, "model", []string{"model"}); ok && len(modelOpt.values) > 0 {
		discoveredModels = make([]DiscoveredModel, 0, len(modelOpt.values))
		for _, v := range modelOpt.values {
			title := v.name
			if title == "" {
				title = v.value
			}
			discoveredModels = append(discoveredModels, DiscoveredModel{
				ID:                      v.value,
				Title:                   title,
				SupportedThinkingLevels: []ThinkingOption{},
			})
		}
	} else if modelsInfo, ok := sessionResult["models"].(map[string]any); ok {
		availableRaw := extractMapSlice(modelsInfo, "availableModels", "available_models")
		for _, entry := range availableRaw {
			id := strings.TrimSpace(stringFirst(entry, "modelId", "model_id"))
			if id == "" {
				continue
			}
			name := strings.TrimSpace(stringFirst(entry, "name"))
			if name == "" {
				name = id
			}
			discoveredModels = append(discoveredModels, DiscoveredModel{
				ID:                      id,
				Title:                   name,
				SupportedThinkingLevels: []ThinkingOption{},
			})
		}
	}

	return &RunnerCatalog{
		CacheKey:              cfg.CatalogCacheKey(),
		Models:                discoveredModels,
		DefaultThinkingLevels: thinkingOptions,
		SourceLabel:           fmt.Sprintf("ACP (%s)", agentName),
		FetchedAtMs:           time.Now().UnixMilli(),
	}, nil
}

// RunACP runs a complete ACP session turn using a fresh ACPClient.
func RunACP(ctx context.Context, opts ACPRunOptions) (ACPRunResult, error) {
	client := NewACPClient()
	return client.Run(ctx, opts)
}

// Cancel sends session/cancel if a session is active, closes stdin, kills the process tree,
// and unblocks any in-flight JSON-RPC requests.
func (c *ACPClient) Cancel() {
	c.mu.Lock()
	c.cancelled = true
	sid := c.activeSessionID
	cmd := c.cmd
	stdin := c.stdin
	c.mu.Unlock()

	if sid != "" {
		_ = c.writeJSON(map[string]any{
			"jsonrpc": "2.0",
			"method":  "session/cancel",
			"params":  map[string]any{"sessionId": sid},
		})
	}
	if stdin != nil {
		_ = stdin.Close()
	}
	if cmd != nil {
		killProcessTree(cmd)
	}
	c.signalAllPending()
}

// Run executes initialize -> session/new -> applySessionOptions -> session/prompt over ACP stdio.
func (c *ACPClient) Run(ctx context.Context, opts ACPRunOptions) (ACPRunResult, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	rootDir := strings.TrimSpace(opts.WorkDir)
	if rootDir == "" {
		rootDir = opts.VaultPath
	}
	var outBuf strings.Builder
	var outMu sync.Mutex
	onOutput := func(s string) {
		outMu.Lock()
		outBuf.WriteString(s)
		outMu.Unlock()
		if opts.OnOutput != nil {
			opts.OnOutput(s)
		}
	}
	result := ACPRunResult{ExitCode: 1}
	finalize := func(code int, err error) (ACPRunResult, error) {
		result.ExitCode = code
		outMu.Lock()
		result.Output = outBuf.String()
		outMu.Unlock()
		return result, err
	}

	trimmedModel := strings.TrimSpace(opts.Model)
	normalizedEffort := normalizedThinkingTokenForPreset(opts.Preset, opts.ThinkingLevel)

	c.mu.Lock()
	c.cancelled = false
	c.closedEOF = false
	c.activeSessionID = ""
	c.pending = make(map[int]chan map[string]any)
	c.mu.Unlock()

	extraEnv := make(map[string]string, len(opts.ExtraEnv)+6)
	for k, v := range opts.ExtraEnv {
		extraEnv[k] = v
	}
	extraEnv["PRISM_MEMORY_PROMPT_FILE"] = opts.PromptPath
	extraEnv["PRISM_MEMORY_VAULT"] = rootDir
	extraEnv["PRISM_MEMORY_MODE"] = opts.ModeName
	extraEnv["PRISM_MEMORY_MODEL"] = trimmedModel
	extraEnv["PRISM_MEMORY_THINKING_LEVEL"] = normalizedEffort

	onOutput(fmt.Sprintf("[$] Starting ACP: %s (%s) -> prompt: %s\n\n", opts.Spec.DisplayCommand, opts.ModeName, opts.PromptPath))

	if ctx.Err() != nil {
		onOutput("[ACP] Cancelled before launch.\n")
		return finalize(130, ctx.Err())
	}

	cmd, stdoutPipe, stderrPipe, stdinPipe, startErr := startACPProcess(opts.Spec, rootDir, extraEnv)
	if startErr != nil {
		onOutput("[ACP] Failed to launch process: " + startErr.Error() + "\n")
		return finalize(1, startErr)
	}
	c.attach(cmd, stdinPipe)

	stderrDone := make(chan struct{})
	go drainStderr(stderrPipe, nil, func(line string) {
		onOutput("[acp:stderr] " + line + "\n")
	}, stderrDone)
	go c.readStdout(stdoutPipe, rootDir, onOutput)

	watchDone := c.watchContext(ctx)
	defer func() {
		close(watchDone)
		c.shutdown(cmd)
		<-stderrDone
		c.mu.Lock()
		c.cmd = nil
		c.stdin = nil
		c.activeSessionID = ""
		c.mu.Unlock()
	}()

	// 1. Initialize handshake
	initResp, err := c.sendRequest(ctx, "initialize", acpInitializeParams(), acpInitializeTimeout)
	if err != nil {
		if c.isCancelled() || ctx.Err() != nil {
			onOutput("\n[ACP] Cancelled during initialize.\n")
			return finalize(130, context.Canceled)
		}
		onOutput("[ACP] Error: timed out or disconnected during initialize.\n")
		return finalize(1, err)
	}
	if rpcErr, ok := initResp["error"].(map[string]any); ok {
		msg := rpcErrorMessage(rpcErr)
		onOutput("[ACP] initialize error: " + msg + "\n")
		return finalize(1, errors.New(msg))
	}
	initResult, _ := initResp["result"].(map[string]any)
	agentName, agentVersion := parseAgentInfo(initResult)
	result.AgentName = agentName
	result.AgentVersion = agentVersion
	if agentVersion == "" {
		onOutput("[ACP] Connected to " + agentName + "\n")
	} else {
		onOutput("[ACP] Connected to " + agentName + " v" + agentVersion + "\n")
	}

	// 2. Create session
	sessionResp, err := c.sendRequest(ctx, "session/new", map[string]any{
		"cwd":        rootDir,
		"mcpServers": []any{},
	}, acpNewSessionTimeout)
	if err != nil {
		if c.isCancelled() || ctx.Err() != nil {
			onOutput("\n[ACP] Cancelled during session/new.\n")
			return finalize(130, context.Canceled)
		}
		onOutput("[ACP] Error: timed out or disconnected during session/new.\n")
		return finalize(1, err)
	}
	if rpcErr, ok := sessionResp["error"].(map[string]any); ok {
		msg := rpcErrorMessage(rpcErr)
		onOutput("[ACP] session/new error: " + msg + "\n")
		return finalize(1, errors.New(msg))
	}
	sessionResult, _ := sessionResp["result"].(map[string]any)
	sessionID := stringFirst(sessionResult, "sessionId", "session_id")
	if sessionID == "" {
		onOutput("[ACP] Error: session/new response missing sessionId.\n")
		return finalize(1, errors.New("session/new response missing sessionId"))
	}
	c.mu.Lock()
	c.activeSessionID = sessionID
	c.mu.Unlock()
	result.SessionID = sessionID
	onOutput("[ACP] Session created: " + sessionID + "\n\n")

	// 2b. Apply model & thinking level options when configured
	if trimmedModel != "" || normalizedEffort != "" {
		if ok := c.applySessionOptions(ctx, sessionID, sessionResult, trimmedModel, normalizedEffort, onOutput); !ok {
			onOutput("\n[ACP] Cancelled while configuring session options.\n")
			return finalize(130, context.Canceled)
		}
	}

	// 3. Send prompt turn
	promptResp, err := c.sendRequest(ctx, "session/prompt", map[string]any{
		"sessionId": sessionID,
		"prompt": []map[string]any{
			{
				"type": "text",
				"text": opts.Prompt,
			},
		},
	}, 0)
	if err != nil {
		if c.isCancelled() || ctx.Err() != nil {
			onOutput("\n[ACP] Cancelled by user.\n")
			return finalize(130, context.Canceled)
		}
		onOutput("\n[ACP] Error: agent disconnected before completing session/prompt.\n")
		return finalize(1, err)
	}
	if c.isCancelled() || ctx.Err() != nil {
		onOutput("\n[ACP] Cancelled by user.\n")
		return finalize(130, context.Canceled)
	}
	if rpcErr, ok := promptResp["error"].(map[string]any); ok {
		msg := rpcErrorMessage(rpcErr)
		onOutput("\n[ACP] session/prompt error: " + msg + "\n")
		return finalize(1, errors.New(msg))
	}

	promptResult, _ := promptResp["result"].(map[string]any)
	stopReason := stringFirst(promptResult, "stopReason", "stop_reason")
	if stopReason == "" {
		stopReason = "end_turn"
	}
	result.StopReason = stopReason
	normalizedStop := strings.ToLower(strings.TrimSpace(stopReason))
	if normalizedStop == "cancelled" {
		onOutput("\n\n[ACP] Cancelled (stopReason: " + stopReason + ")\n")
		return finalize(130, nil)
	}
	if normalizedStop == "refusal" || strings.Contains(normalizedStop, "error") {
		onOutput("\n\n[ACP] Failed (stopReason: " + stopReason + ")\n")
		return finalize(1, nil)
	}
	onOutput("\n\n[ACP] Completed (stopReason: " + stopReason + ")\n")
	return finalize(0, nil)
}

func (c *ACPClient) applySessionOptions(
	ctx context.Context,
	sessionID string,
	sessionResult map[string]any,
	desiredModel string,
	desiredEffort string,
	onOutput func(string),
) bool {
	configOptions := extractConfigOptions(sessionResult)
	hasConfigOptions := configOptions != nil
	modelsInfo, _ := sessionResult["models"].(map[string]any)

	// Apply model first (changing model may update available thought_level options).
	if desiredModel != "" {
		if option, ok := findConfigOption(configOptions, "model", []string{"model"}); ok {
			value := matchACPOptionValue(desiredModel, option.values, nil)
			resp, err := c.sendRequest(ctx, "session/set_config_option", map[string]any{
				"sessionId": sessionID,
				"configId":  option.id,
				"value":     value,
			}, acpOptionTimeout)
			if c.isCancelled() || ctx.Err() != nil {
				return false
			}
			if err != nil {
				onOutput(fmt.Sprintf("[ACP] Warning: timed out setting model '%s'.\n", value))
			} else if rpcErr, ok := resp["error"].(map[string]any); ok {
				onOutput(fmt.Sprintf("[ACP] Warning: failed to set model '%s': %s\n", value, rpcErrorMessage(rpcErr)))
			} else {
				onOutput(fmt.Sprintf("[ACP] Set model -> %s\n", value))
				if setResult, ok := resp["result"].(map[string]any); ok {
					if updated := extractConfigOptions(setResult); updated != nil {
						configOptions = updated
						hasConfigOptions = true
					}
				}
			}
		} else if modelsInfo != nil {
			availableRaw := extractMapSlice(modelsInfo, "availableModels", "available_models")
			available := make([]acpOptionChoice, 0, len(availableRaw))
			for _, entry := range availableRaw {
				id := stringFirst(entry, "modelId", "model_id")
				if id == "" {
					continue
				}
				name := stringFirst(entry, "name")
				if name == "" {
					name = id
				}
				available = append(available, acpOptionChoice{value: id, name: name})
			}
			modelID := matchACPOptionValue(desiredModel, available, nil)
			resp, err := c.sendRequest(ctx, "session/set_model", map[string]any{
				"sessionId": sessionID,
				"modelId":   modelID,
			}, acpOptionTimeout)
			if c.isCancelled() || ctx.Err() != nil {
				return false
			}
			if err != nil {
				onOutput(fmt.Sprintf("[ACP] Warning: timed out setting model '%s'.\n", modelID))
			} else if rpcErr, ok := resp["error"].(map[string]any); ok {
				onOutput(fmt.Sprintf("[ACP] Warning: failed to set model '%s': %s\n", modelID, rpcErrorMessage(rpcErr)))
			} else {
				onOutput(fmt.Sprintf("[ACP] Set model -> %s\n", modelID))
			}
		} else {
			resp, err := c.sendRequest(ctx, "session/set_config_option", map[string]any{
				"sessionId": sessionID,
				"configId":  "model",
				"value":     desiredModel,
			}, acpFallbackTimeout)
			if c.isCancelled() || ctx.Err() != nil {
				return false
			}
			if err != nil {
				onOutput(fmt.Sprintf("[ACP] Warning: timed out setting model '%s'.\n", desiredModel))
			} else if rpcErr, ok := resp["error"].(map[string]any); ok {
				if isMethodNotFoundError(rpcErr) {
					legacyResp, legacyErr := c.sendRequest(ctx, "session/set_model", map[string]any{
						"sessionId": sessionID,
						"modelId":   desiredModel,
					}, acpFallbackTimeout)
					if c.isCancelled() || ctx.Err() != nil {
						return false
					}
					if legacyErr != nil {
						onOutput(fmt.Sprintf("[ACP] Warning: timed out setting model '%s'.\n", desiredModel))
					} else if lErr, ok := legacyResp["error"].(map[string]any); ok {
						onOutput(fmt.Sprintf("[ACP] Notice: agent did not accept model '%s': %s\n", desiredModel, rpcErrorMessage(lErr)))
					} else {
						onOutput(fmt.Sprintf("[ACP] Set model -> %s\n", desiredModel))
					}
				} else {
					onOutput(fmt.Sprintf("[ACP] Warning: failed to set model '%s': %s\n", desiredModel, rpcErrorMessage(rpcErr)))
				}
			} else {
				onOutput(fmt.Sprintf("[ACP] Set model -> %s\n", desiredModel))
				if setResult, ok := resp["result"].(map[string]any); ok {
					if updated := extractConfigOptions(setResult); updated != nil {
						configOptions = updated
						hasConfigOptions = true
					}
				}
			}
		}
	}

	// Apply thinking / thought level after model selection.
	if desiredEffort != "" {
		if option, ok := findConfigOption(configOptions, "thought_level", acpThinkingIDCandidates); ok {
			value := matchACPOptionValue(desiredEffort, option.values, acpEffortAliases)
			resp, err := c.sendRequest(ctx, "session/set_config_option", map[string]any{
				"sessionId": sessionID,
				"configId":  option.id,
				"value":     value,
			}, acpOptionTimeout)
			if c.isCancelled() || ctx.Err() != nil {
				return false
			}
			if err != nil {
				onOutput(fmt.Sprintf("[ACP] Warning: timed out setting thinking level '%s'.\n", value))
			} else if rpcErr, ok := resp["error"].(map[string]any); ok {
				onOutput(fmt.Sprintf("[ACP] Warning: failed to set thinking level '%s': %s\n", value, rpcErrorMessage(rpcErr)))
			} else {
				onOutput(fmt.Sprintf("[ACP] Set thinking level -> %s\n", value))
			}
		} else if !hasConfigOptions {
			resp, err := c.sendRequest(ctx, "session/set_config_option", map[string]any{
				"sessionId": sessionID,
				"configId":  "thought_level",
				"value":     desiredEffort,
			}, acpFallbackTimeout)
			if c.isCancelled() || ctx.Err() != nil {
				return false
			}
			if err != nil {
				onOutput(fmt.Sprintf("[ACP] Warning: timed out setting thinking level '%s'.\n", desiredEffort))
			} else if rpcErr, ok := resp["error"].(map[string]any); ok {
				onOutput(fmt.Sprintf("[ACP] Notice: agent did not accept thinking level '%s': %s\n", desiredEffort, rpcErrorMessage(rpcErr)))
			} else {
				onOutput(fmt.Sprintf("[ACP] Set thinking level -> %s\n", desiredEffort))
			}
		} else {
			onOutput("[ACP] Agent did not advertise a thinking level option; using default.\n")
		}
	}

	return true
}

func (c *ACPClient) attach(cmd *exec.Cmd, stdin io.WriteCloser) {
	c.mu.Lock()
	c.cmd = cmd
	c.stdin = stdin
	c.mu.Unlock()
}

func (c *ACPClient) isCancelled() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.cancelled
}

func (c *ACPClient) watchContext(ctx context.Context) chan struct{} {
	done := make(chan struct{})
	go func() {
		select {
		case <-ctx.Done():
			c.Cancel()
		case <-done:
		}
	}()
	return done
}

func (c *ACPClient) shutdown(cmd *exec.Cmd) {
	c.mu.Lock()
	stdin := c.stdin
	c.mu.Unlock()
	if stdin != nil {
		_ = stdin.Close()
	}

	waitCh := make(chan struct{})
	go func() {
		_ = cmd.Wait()
		close(waitCh)
	}()

	select {
	case <-waitCh:
	case <-time.After(1500 * time.Millisecond):
		killProcessTree(cmd)
		select {
		case <-waitCh:
		case <-time.After(800 * time.Millisecond):
			if cmd.Process != nil {
				_ = cmd.Process.Kill()
			}
		}
	}
	c.signalAllPending()
}

func (c *ACPClient) signalAllPending() {
	c.mu.Lock()
	waiters := make([]chan map[string]any, 0, len(c.pending))
	for id, ch := range c.pending {
		waiters = append(waiters, ch)
		delete(c.pending, id)
	}
	c.mu.Unlock()
	for _, ch := range waiters {
		close(ch)
	}
}

func (c *ACPClient) sendRequest(ctx context.Context, method string, params map[string]any, timeout time.Duration) (map[string]any, error) {
	ch := make(chan map[string]any, 1)
	c.mu.Lock()
	if c.cancelled || c.closedEOF {
		c.mu.Unlock()
		return nil, errors.New("acp connection closed")
	}
	reqID := c.nextRequestID
	c.nextRequestID++
	c.pending[reqID] = ch
	c.mu.Unlock()

	payload := map[string]any{
		"jsonrpc": "2.0",
		"id":      reqID,
		"method":  method,
		"params":  params,
	}
	if err := c.writeJSON(payload); err != nil {
		c.mu.Lock()
		delete(c.pending, reqID)
		c.mu.Unlock()
		return nil, err
	}

	var timer <-chan time.Time
	var t *time.Timer
	if timeout > 0 {
		t = time.NewTimer(timeout)
		defer t.Stop()
		timer = t.C
	}

	select {
	case resp, ok := <-ch:
		if !ok || resp == nil {
			return nil, errors.New("acp connection closed while waiting for response")
		}
		return resp, nil
	case <-timer:
		c.mu.Lock()
		delete(c.pending, reqID)
		c.mu.Unlock()
		return nil, fmt.Errorf("acp request %s timed out", method)
	case <-ctx.Done():
		c.mu.Lock()
		delete(c.pending, reqID)
		c.mu.Unlock()
		return nil, ctx.Err()
	}
}

func (c *ACPClient) writeJSON(obj map[string]any) error {
	data, err := json.Marshal(obj)
	if err != nil {
		return err
	}
	data = append(data, '\n')

	c.mu.Lock()
	stdin := c.stdin
	c.mu.Unlock()
	if stdin == nil {
		return errors.New("acp stdin closed")
	}

	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	_, err = stdin.Write(data)
	return err
}

func (c *ACPClient) readStdout(r io.Reader, vaultPath string, onOutput func(string)) {
	reader := bufio.NewReader(r)
	for {
		line, err := reader.ReadBytes('\n')
		trimmed := strings.TrimSpace(string(line))
		if trimmed != "" {
			var msg map[string]any
			if jerr := json.Unmarshal([]byte(trimmed), &msg); jerr == nil && msg != nil {
				c.handleIncoming(msg, vaultPath, onOutput)
			}
		}
		if err != nil {
			break
		}
	}
	c.mu.Lock()
	c.closedEOF = true
	c.mu.Unlock()
	c.signalAllPending()
}

func (c *ACPClient) handleIncoming(msg map[string]any, vaultPath string, onOutput func(string)) {
	method, hasMethod := msg["method"].(string)
	rawID, hasID := msg["id"]
	if hasMethod && method != "" && hasID && rawID != nil {
		params, _ := msg["params"].(map[string]any)
		if params == nil {
			params = map[string]any{}
		}
		go c.handleReverseRequest(rawID, method, params, vaultPath, onOutput)
		return
	}
	if hasMethod && method != "" {
		params, _ := msg["params"].(map[string]any)
		c.handleNotification(method, params, onOutput)
		return
	}
	if id, ok := acpIntID(rawID); ok {
		c.mu.Lock()
		ch, exists := c.pending[id]
		if exists {
			delete(c.pending, id)
		}
		c.mu.Unlock()
		if exists {
			ch <- msg
		}
	}
}

func (c *ACPClient) handleNotification(method string, params map[string]any, onOutput func(string)) {
	if method != "session/update" {
		return
	}
	update, ok := params["update"].(map[string]any)
	if !ok {
		return
	}
	kind := stringFirst(update, "sessionUpdate", "session_update")
	switch kind {
	case "agent_message_chunk":
		if content, ok := update["content"].(map[string]any); ok {
			if text, ok := content["text"].(string); ok && text != "" {
				onOutput(text)
			}
		}
	case "tool_call":
		title := stringFirst(update, "title", "name")
		if title == "" {
			title = "tool"
		}
		status := stringFirst(update, "status")
		if status == "" {
			status = "running"
		}
		onOutput(fmt.Sprintf("\n[tool] %s (%s)\n", title, status))
	case "tool_call_update":
		status := stringFirst(update, "status")
		if status == "completed" || status == "failed" {
			title := stringFirst(update, "title", "name", "toolCallId", "tool_call_id")
			if title == "" {
				title = "tool"
			}
			onOutput(fmt.Sprintf("[tool] %s -> %s\n", title, status))
		}
	case "plan":
		entries := extractMapSlice(update, "entries")
		var items []string
		for _, entry := range entries {
			content := stringFirst(entry, "content")
			if content == "" {
				continue
			}
			status := stringFirst(entry, "status")
			if status == "" {
				status = "pending"
			}
			items = append(items, fmt.Sprintf("  - [%s] %s", status, content))
		}
		if len(items) > 0 {
			onOutput("\n[plan]\n" + strings.Join(items, "\n") + "\n")
		}
	}
}

func (c *ACPClient) handleReverseRequest(rawID any, method string, params map[string]any, vaultPath string, onOutput func(string)) {
	switch method {
	case "session/request_permission":
		options := extractMapSlice(params, "options")
		toolCall, _ := params["toolCall"].(map[string]any)
		if toolCall == nil {
			toolCall, _ = params["tool_call"].(map[string]any)
		}
		title := stringFirst(toolCall, "title", "name")
		if title == "" {
			title = "action"
		}
		if chosen := selectACPPermissionOption(options); chosen != nil {
			optionID := stringFirst(chosen, "optionId", "option_id")
			if optionID != "" {
				onOutput(fmt.Sprintf("[ACP] Permission approved: %s (%s)\n", title, optionID))
				_ = c.writeJSON(map[string]any{
					"jsonrpc": "2.0",
					"id":      rawID,
					"result": map[string]any{
						"outcome": map[string]any{
							"outcome":  "selected",
							"optionId": optionID,
						},
					},
				})
				return
			}
		}
		onOutput(fmt.Sprintf("[ACP] Permission cancelled (no options): %s\n", title))
		_ = c.writeJSON(map[string]any{
			"jsonrpc": "2.0",
			"id":      rawID,
			"result": map[string]any{
				"outcome": map[string]any{
					"outcome": "cancelled",
				},
			},
		})

	case "fs/read_text_file":
		rawPath, _ := params["path"].(string)
		if rawPath == "" {
			c.replyError(rawID, -32602, "Missing path parameter")
			return
		}
		targetPath := resolveACPVaultPath(rawPath, vaultPath)
		if _, ok := validatedACPRelativePath(targetPath, vaultPath); !ok {
			onOutput("[ACP] Blocked read outside Vault: " + rawPath + "\n")
			c.replyError(rawID, -32003, "Read denied: path is outside Vault root")
			return
		}
		data, err := os.ReadFile(targetPath)
		if err != nil {
			c.replyError(rawID, -32000, "Failed to read file: "+err.Error())
			return
		}
		content := string(data)
		startLine, hasLine := acpOptionalInt(params, "line")
		limit, hasLimit := acpOptionalInt(params, "limit")
		if hasLine || hasLimit {
			lines := strings.Split(content, "\n")
			startIdx := 0
			if hasLine && startLine > 1 {
				startIdx = startLine - 1
			}
			if startIdx >= len(lines) {
				content = ""
			} else if hasLimit && limit > 0 {
				endIdx := startIdx + limit
				if endIdx > len(lines) {
					endIdx = len(lines)
				}
				content = strings.Join(lines[startIdx:endIdx], "\n")
			} else {
				content = strings.Join(lines[startIdx:], "\n")
			}
		}
		_ = c.writeJSON(map[string]any{
			"jsonrpc": "2.0",
			"id":      rawID,
			"result":  map[string]any{"content": content},
		})

	case "fs/write_text_file":
		rawPath, _ := params["path"].(string)
		content, hasContent := params["content"].(string)
		if rawPath == "" || !hasContent {
			c.replyError(rawID, -32602, "Missing path or content parameter")
			return
		}
		targetPath := resolveACPVaultPath(rawPath, vaultPath)
		relPath, ok := validatedACPRelativePath(targetPath, vaultPath)
		if !ok {
			onOutput("[ACP] Blocked write outside Vault: " + rawPath + "\n")
			c.replyError(rawID, -32003, "Write denied: path is outside Vault root")
			return
		}
		relSlash := filepath.ToSlash(relPath)
		lowerRel := strings.ToLower(relSlash)
		if lowerRel == "00-raw" || strings.HasPrefix(lowerRel, "00-raw/") {
			onOutput("[ACP] Blocked write to read-only 00-Raw/: " + relSlash + "\n")
			c.replyError(rawID, -32003, "Write denied: 00-Raw/ is strictly read-only")
			return
		}
		if err := os.MkdirAll(filepath.Dir(targetPath), 0o755); err != nil {
			c.replyError(rawID, -32000, "Failed to write file: "+err.Error())
			return
		}
		if err := os.WriteFile(targetPath, []byte(content), 0o644); err != nil {
			c.replyError(rawID, -32000, "Failed to write file: "+err.Error())
			return
		}
		_ = c.writeJSON(map[string]any{
			"jsonrpc": "2.0",
			"id":      rawID,
			"result":  map[string]any{},
		})

	default:
		c.replyError(rawID, -32601, "Method not found: "+method)
	}
}

func (c *ACPClient) replyError(rawID any, code int, message string) {
	_ = c.writeJSON(map[string]any{
		"jsonrpc": "2.0",
		"id":      rawID,
		"error": map[string]any{
			"code":    code,
			"message": message,
		},
	})
}

func startACPProcess(spec ACPCommandSpec, workDir string, extraEnv map[string]string) (*exec.Cmd, io.ReadCloser, io.ReadCloser, io.WriteCloser, error) {
	cmd := exec.Command(spec.Executable, spec.Args...)
	if workDir != "" {
		if info, err := os.Stat(workDir); err == nil && info.IsDir() {
			cmd.Dir = workDir
		}
	}
	setProcessGroup(cmd)
	env := withExpandedPATH(os.Environ())
	for k, v := range extraEnv {
		env = append(env, k+"="+v)
	}
	cmd.Env = env

	stdinPipe, err := cmd.StdinPipe()
	if err != nil {
		return nil, nil, nil, nil, err
	}
	stdoutPipe, err := cmd.StdoutPipe()
	if err != nil {
		_ = stdinPipe.Close()
		return nil, nil, nil, nil, err
	}
	stderrPipe, err := cmd.StderrPipe()
	if err != nil {
		_ = stdinPipe.Close()
		_ = stdoutPipe.Close()
		return nil, nil, nil, nil, err
	}
	if err := cmd.Start(); err != nil {
		_ = stdinPipe.Close()
		_ = stdoutPipe.Close()
		_ = stderrPipe.Close()
		return nil, nil, nil, nil, err
	}
	return cmd, stdoutPipe, stderrPipe, stdinPipe, nil
}

func acpInitializeParams() map[string]any {
	return map[string]any{
		"protocolVersion": 1,
		"clientCapabilities": map[string]any{
			"fs": map[string]any{
				"readTextFile":  true,
				"writeTextFile": true,
			},
			"terminal": false,
		},
		"clientInfo": map[string]any{
			"name":    acpClientName,
			"version": acpClientVersion,
		},
	}
}

func parseAgentInfo(initResult map[string]any) (name, version string) {
	name = "ACP Agent"
	if info, ok := initResult["agentInfo"].(map[string]any); ok {
		if n := stringFirst(info, "name"); n != "" {
			name = n
		}
		version = stringFirst(info, "version")
	}
	return name, version
}

func extractConfigOptions(result map[string]any) []map[string]any {
	if result == nil {
		return nil
	}
	if raw, ok := result["configOptions"].([]any); ok {
		return anySliceToMaps(raw)
	}
	if raw, ok := result["config_options"].([]any); ok {
		return anySliceToMaps(raw)
	}
	return nil
}

func findConfigOption(options []map[string]any, category string, idCandidates []string) (acpConfigOption, bool) {
	lowerCategory := strings.ToLower(category)
	lowerIDs := make(map[string]bool, len(idCandidates))
	for _, id := range idCandidates {
		lowerIDs[strings.ToLower(id)] = true
	}

	var matched map[string]any
	for _, opt := range options {
		if strings.EqualFold(stringFirst(opt, "category"), lowerCategory) {
			matched = opt
			break
		}
	}
	if matched == nil {
		for _, opt := range options {
			if id := stringFirst(opt, "id"); lowerIDs[strings.ToLower(id)] {
				matched = opt
				break
			}
		}
	}
	if matched == nil {
		return acpConfigOption{}, false
	}
	id := stringFirst(matched, "id")
	if id == "" {
		return acpConfigOption{}, false
	}

	var values []acpOptionChoice
	for _, item := range extractMapSlice(matched, "options") {
		if nested := extractMapSlice(item, "options"); len(nested) > 0 {
			for _, sub := range nested {
				if val := stringFirst(sub, "value"); val != "" {
					name := stringFirst(sub, "name")
					if name == "" {
						name = val
					}
					values = append(values, acpOptionChoice{value: val, name: name})
				}
			}
		} else if val := stringFirst(item, "value"); val != "" {
			name := stringFirst(item, "name")
			if name == "" {
				name = val
			}
			values = append(values, acpOptionChoice{value: val, name: name})
		}
	}
	return acpConfigOption{
		id:           id,
		currentValue: stringFirst(matched, "currentValue", "current_value"),
		values:       values,
	}, true
}

func matchACPOptionValue(desired string, candidates []acpOptionChoice, aliases map[string][]string) string {
	if len(candidates) == 0 {
		return desired
	}
	for _, c := range candidates {
		if c.value == desired {
			return c.value
		}
	}
	lowerDesired := strings.ToLower(desired)
	for _, c := range candidates {
		if strings.ToLower(c.value) == lowerDesired {
			return c.value
		}
	}
	for _, c := range candidates {
		if strings.ToLower(c.name) == lowerDesired {
			return c.value
		}
	}
	if aliases != nil {
		for _, alias := range aliases[lowerDesired] {
			lowerAlias := strings.ToLower(alias)
			for _, c := range candidates {
				if strings.ToLower(c.value) == lowerAlias || strings.ToLower(c.name) == lowerAlias {
					return c.value
				}
			}
		}
	}
	// Prefix fallback: handles switching e.g. agy CLI `gemini-4-neon-high` -> agy ACP `gemini-4-neon`.
	bestValue := ""
	for _, c := range candidates {
		lowerVal := strings.ToLower(c.value)
		if strings.HasPrefix(lowerDesired, lowerVal+"-") && len(c.value) > len(bestValue) {
			bestValue = c.value
		}
	}
	if bestValue != "" {
		return bestValue
	}
	return desired
}

func selectACPPermissionOption(options []map[string]any) map[string]any {
	for _, o := range options {
		if stringFirst(o, "kind") == "allow_once" {
			return o
		}
	}
	for _, o := range options {
		if stringFirst(o, "kind") == "allow_always" {
			return o
		}
	}
	for _, o := range options {
		if strings.Contains(strings.ToLower(stringFirst(o, "kind")), "allow") {
			return o
		}
	}
	if len(options) > 0 {
		return options[0]
	}
	return nil
}

func resolveACPVaultPath(rawPath, vaultPath string) string {
	if filepath.IsAbs(rawPath) {
		return filepath.Clean(rawPath)
	}
	return filepath.Clean(filepath.Join(vaultPath, rawPath))
}

func validatedACPRelativePath(targetPath, vaultPath string) (string, bool) {
	canonicalVault, ok := canonicalPathForBoundaryChecked(vaultPath, 0)
	if !ok {
		return "", false
	}
	canonicalTarget, ok := canonicalPathForBoundaryChecked(targetPath, 0)
	if !ok {
		return "", false
	}

	rel, err := filepath.Rel(canonicalVault, canonicalTarget)
	if err != nil {
		return "", false
	}
	rel = filepath.Clean(rel)
	if rel == "." {
		return "", true
	}
	if rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", false
	}
	if runtime.GOOS == "windows" {
		if !strings.EqualFold(filepath.VolumeName(canonicalVault), filepath.VolumeName(canonicalTarget)) {
			return "", false
		}
	}
	return rel, true
}

const maxACPSymlinkHops = 40

func canonicalPathForBoundary(p string) string {
	out, ok := canonicalPathForBoundaryChecked(p, 0)
	if !ok {
		return filepath.Clean(p)
	}
	return out
}

func canonicalPathForBoundaryChecked(p string, depth int) (string, bool) {
	if depth > maxACPSymlinkHops {
		return "", false
	}
	abs, err := filepath.Abs(p)
	if err != nil {
		abs = filepath.Clean(p)
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		return filepath.Clean(resolved), true
	}
	// Walk up to the nearest existing component so symlinked parents and dangling symlinks resolve properly.
	var missing []string
	cursor := abs
	for {
		if info, err := os.Lstat(cursor); err == nil {
			if resolved, rerr := filepath.EvalSymlinks(cursor); rerr == nil {
				out := resolved
				for i := len(missing) - 1; i >= 0; i-- {
					out = filepath.Join(out, missing[i])
				}
				return filepath.Clean(out), true
			}
			if info.Mode()&os.ModeSymlink != 0 {
				linkTarget, lerr := os.Readlink(cursor)
				if lerr != nil {
					return "", false
				}
				if !filepath.IsAbs(linkTarget) {
					parentDir := filepath.Dir(cursor)
					if resolvedDir, derr := filepath.EvalSymlinks(parentDir); derr == nil {
						parentDir = resolvedDir
					}
					linkTarget = filepath.Join(parentDir, linkTarget)
				}
				next := linkTarget
				for i := len(missing) - 1; i >= 0; i-- {
					next = filepath.Join(next, missing[i])
				}
				return canonicalPathForBoundaryChecked(next, depth+1)
			}
			break
		}
		parent := filepath.Dir(cursor)
		if parent == cursor {
			break
		}
		missing = append(missing, filepath.Base(cursor))
		cursor = parent
	}
	return filepath.Clean(abs), true
}

func isMethodNotFoundError(rpcErr map[string]any) bool {
	code := intValue(rpcErr["code"])
	if code == -32601 || code == -32002 {
		return true
	}
	msg := strings.ToLower(rpcErrorMessage(rpcErr))
	return strings.Contains(msg, "not found") || strings.Contains(msg, "unknown method")
}

func rpcErrorMessage(rpcErr map[string]any) string {
	if msg, ok := rpcErr["message"].(string); ok && msg != "" {
		return msg
	}
	return "unknown error"
}

func acpIntID(raw any) (int, bool) {
	switch v := raw.(type) {
	case float64:
		return int(v), true
	case int:
		return v, true
	case int64:
		return int(v), true
	case json.Number:
		n, err := v.Int64()
		return int(n), err == nil
	case string:
		n, err := strconv.Atoi(strings.TrimSpace(v))
		return n, err == nil
	default:
		return 0, false
	}
}

func acpOptionalInt(m map[string]any, key string) (int, bool) {
	raw, exists := m[key]
	if !exists || raw == nil {
		return 0, false
	}
	return acpIntID(raw)
}

func intValue(raw any) int {
	n, _ := acpIntID(raw)
	return n
}

func stringFirst(m map[string]any, keys ...string) string {
	if m == nil {
		return ""
	}
	for _, k := range keys {
		if s, ok := m[k].(string); ok && s != "" {
			return s
		}
	}
	return ""
}

func extractMapSlice(m map[string]any, keys ...string) []map[string]any {
	if m == nil {
		return nil
	}
	for _, k := range keys {
		if raw, ok := m[k].([]any); ok {
			return anySliceToMaps(raw)
		}
	}
	return nil
}

func anySliceToMaps(raw []any) []map[string]any {
	out := make([]map[string]any, 0, len(raw))
	for _, item := range raw {
		if m, ok := item.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func normalizedThinkingTokenForPreset(preset, raw string) string {
	trimmed := strings.ToLower(strings.TrimSpace(raw))
	if trimmed == "" || trimmed == "auto" {
		return ""
	}
	if strings.EqualFold(strings.TrimSpace(preset), config.MemoryRunnerClaude) && trimmed == "none" {
		return ""
	}
	return trimmed
}

type tailBuffer struct {
	mu  sync.Mutex
	max int
	buf []byte
}

func newTailBuffer(max int) *tailBuffer {
	return &tailBuffer{max: max}
}

func (b *tailBuffer) Write(p []byte) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.buf = append(b.buf, p...)
	if len(b.buf) > b.max {
		b.buf = append([]byte(nil), b.buf[len(b.buf)-b.max:]...)
	}
}

func (b *tailBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return string(b.buf)
}

func drainStderr(r io.Reader, tail *tailBuffer, onLine func(string), done chan struct{}) {
	defer close(done)
	reader := bufio.NewReader(r)
	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 {
			if tail != nil {
				tail.Write(line)
			}
			if onLine != nil {
				trimmed := strings.TrimSpace(string(line))
				if trimmed != "" {
					onLine(trimmed)
				}
			}
		}
		if err != nil {
			break
		}
	}
}
