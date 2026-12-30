// SPDX-License-Identifier: MIT
package memory

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

// TestHelperACPProcess acts as a mock ACP JSON-RPC 2.0 server over stdio when invoked as a subprocess.
func TestHelperACPProcess(t *testing.T) {
	if os.Getenv("PRISM_ACP_HELPER") != "1" {
		return
	}
	mode := os.Getenv("PRISM_ACP_HELPER_MODE")
	reader := bufio.NewReader(os.Stdin)
	writeMsg := func(obj map[string]any) {
		data, _ := json.Marshal(obj)
		_, _ = os.Stdout.Write(append(data, '\n'))
	}
	readMsg := func() (map[string]any, bool) {
		for {
			line, err := reader.ReadBytes('\n')
			trimmed := strings.TrimSpace(string(line))
			if trimmed != "" {
				var m map[string]any
				if json.Unmarshal([]byte(trimmed), &m) == nil {
					return m, true
				}
			}
			if err != nil {
				return nil, false
			}
		}
	}

	var observedModel string
	var observedThought string
	var sawCancel bool

	for {
		msg, ok := readMsg()
		if !ok {
			os.Exit(0)
		}
		method, _ := msg["method"].(string)
		id := msg["id"]
		params, _ := msg["params"].(map[string]any)

		switch method {
		case "initialize":
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      id,
				"result": map[string]any{
					"protocolVersion": 1,
					"agentInfo": map[string]any{
						"name":    "MockACP",
						"version": "2.3.4",
					},
				},
			})

		case "session/new":
			if mode == "legacy_models" {
				writeMsg(map[string]any{
					"jsonrpc": "2.0",
					"id":      id,
					"result": map[string]any{
						"sessionId": "sess-legacy",
						"models": map[string]any{
							"availableModels": []map[string]any{
								{"modelId": "legacy-fast", "name": "Legacy Fast"},
								{"modelId": "legacy-pro", "name": "Legacy Pro"},
							},
						},
					},
				})
				continue
			}
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      id,
				"result": map[string]any{
					"sessionId": "sess-123",
					"configOptions": []map[string]any{
						{
							"id":           "model",
							"category":     "model",
							"currentValue": "gemini-4-neon",
							"options": []map[string]any{
								{"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
								{"value": "claude-sonnet-4", "name": "Claude Sonnet 4"},
							},
						},
						{
							"id":           "thought_level",
							"category":     "thought_level",
							"currentValue": "medium",
							"options": []map[string]any{
								{"value": "off", "name": "Off"},
								{"value": "low", "name": "Low"},
								{"value": "medium", "name": "Medium"},
								{"value": "high", "name": "High"},
							},
						},
					},
				},
			})

		case "session/set_config_option":
			cfgID, _ := params["configId"].(string)
			val, _ := params["value"].(string)
			if cfgID == "model" {
				observedModel = val
				var thoughts []map[string]any
				if val == "claude-sonnet-4" {
					thoughts = []map[string]any{
						{"value": "low", "name": "Low"},
						{"value": "max", "name": "Max"},
					}
				} else {
					thoughts = []map[string]any{
						{"value": "off", "name": "Off"},
						{"value": "high", "name": "High"},
					}
				}
				writeMsg(map[string]any{
					"jsonrpc": "2.0",
					"id":      id,
					"result": map[string]any{
						"configOptions": []map[string]any{
							{
								"id":           "model",
								"category":     "model",
								"currentValue": val,
								"options": []map[string]any{
									{"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
									{"value": "claude-sonnet-4", "name": "Claude Sonnet 4"},
								},
							},
							{
								"id":           "thought_level",
								"category":     "thought_level",
								"currentValue": thoughts[0]["value"],
								"options":      thoughts,
							},
						},
					},
				})
			} else {
				observedThought = val
				writeMsg(map[string]any{
					"jsonrpc": "2.0",
					"id":      id,
					"result":  map[string]any{},
				})
			}

		case "session/set_model":
			observedModel, _ = params["modelId"].(string)
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      id,
				"result":  map[string]any{},
			})

		case "session/cancel":
			sawCancel = true
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "pending-prompt-cancel",
				"result":  map[string]any{},
			})

		case "session/prompt":
			if mode == "block_until_cancel" {
				for {
					m, ok := readMsg()
					if !ok {
						os.Exit(0)
					}
					if m["method"] == "session/cancel" {
						sawCancel = true
						break
					}
				}
				writeMsg(map[string]any{
					"jsonrpc": "2.0",
					"id":      id,
					"result":  map[string]any{"stopReason": "cancelled"},
				})
				_ = sawCancel
				continue
			}

			if mode == "refusal" {
				writeMsg(map[string]any{
					"jsonrpc": "2.0",
					"id":      id,
					"result":  map[string]any{"stopReason": "refusal"},
				})
				continue
			}

			// Emit streaming session/update notifications
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"update": map[string]any{
						"sessionUpdate": "plan",
						"entries": []map[string]any{
							{"content": "Inspect vault", "status": "completed"},
							{"content": "Write note", "status": "in_progress"},
						},
					},
				},
			})
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"update": map[string]any{
						"sessionUpdate": "tool_call",
						"title":         "write_note",
						"status":        "running",
					},
				},
			})
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"update": map[string]any{
						"sessionUpdate": "tool_call_update",
						"title":         "write_note",
						"status":        "completed",
					},
				},
			})
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"update": map[string]any{
						"sessionUpdate": "agent_message_chunk",
						"content": map[string]any{
							"text": fmt.Sprintf("model=%s thought=%s ", observedModel, observedThought),
						},
					},
				},
			})

			// Test reverse request: permission
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "perm-1",
				"method":  "session/request_permission",
				"params": map[string]any{
					"toolCall": map[string]any{"title": "edit file"},
					"options": []map[string]any{
						{"optionId": "deny", "kind": "reject_once"},
						{"optionId": "allow", "kind": "allow_once"},
					},
				},
			})
			permResp, _ := readMsg()
			outcome, _ := permResp["result"].(map[string]any)["outcome"].(map[string]any)
			if outcome["optionId"] != "allow" {
				writeMsg(map[string]any{
					"jsonrpc": "2.0",
					"id":      id,
					"error":   map[string]any{"code": -32000, "message": "expected allow option"},
				})
				continue
			}

			// Test reverse request: fs/read_text_file (in-vault with line/limit + out-of-vault block)
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "read-ok",
				"method":  "fs/read_text_file",
				"params": map[string]any{
					"path":  "10-Wiki/sample.md",
					"line":  2,
					"limit": 2,
				},
			})
			readResp, _ := readMsg()
			readContent := readResp["result"].(map[string]any)["content"].(string)

			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "read-escape",
				"method":  "fs/read_text_file",
				"params":  map[string]any{"path": "../secret.txt"},
			})
			readEscResp, _ := readMsg()
			readEscBlocked := readEscResp["error"] != nil

			// Test reverse request: fs/write_text_file (ok, outside vault blocked, 00-Raw/ blocked)
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "write-ok",
				"method":  "fs/write_text_file",
				"params": map[string]any{
					"path":    "10-Wiki/out.md",
					"content": "hello from acp\nread=" + readContent,
				},
			})
			writeOKResp, _ := readMsg()

			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "write-escape",
				"method":  "fs/write_text_file",
				"params": map[string]any{
					"path":    "../escape.md",
					"content": "bad",
				},
			})
			writeEscResp, _ := readMsg()
			writeEscBlocked := writeEscResp["error"] != nil

			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      "write-raw",
				"method":  "fs/write_text_file",
				"params": map[string]any{
					"path":    "00-Raw/source.md",
					"content": "tampered",
				},
			})
			writeRawResp, _ := readMsg()
			writeRawBlocked := writeRawResp["error"] != nil

			summary := fmt.Sprintf("writeOK=%v readEscBlocked=%v writeEscBlocked=%v writeRawBlocked=%v",
				writeOKResp["error"] == nil, readEscBlocked, writeEscBlocked, writeRawBlocked)
			writeMsg(map[string]any{
				"jsonrpc": "2.0",
				"id":      id,
				"result":  map[string]any{"stopReason": "end_turn"},
				"meta":    summary,
			})
			_ = summary
		}
	}
}

func mockACPConfig(t *testing.T, mode string) Config {
	t.Helper()
	t.Setenv("PRISM_ACP_HELPER", "1")
	t.Setenv("PRISM_ACP_HELPER_MODE", mode)
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cfg := config.DefaultMemoryConfig()
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportACP
	cfg.CustomACPCommand = fmt.Sprintf(`"%s" -test.run=^TestHelperACPProcess$`, exe)
	return cfg
}

func TestACPConnectionAndDiscovery(t *testing.T) {
	vault := t.TempDir()
	cfg := mockACPConfig(t, "")

	res := TestACPConnection(context.Background(), cfg, vault)
	if !res.OK {
		t.Fatalf("TestACPConnection failed: %s", res.Error)
	}
	if res.ProtocolVersion != 1 || res.AgentName != "MockACP" || res.AgentVersion != "2.3.4" {
		t.Fatalf("unexpected handshake info: %+v", res)
	}

	// Discover with selectedModel triggering session/set_config_option refresh
	cat, err := DiscoverACPCapabilities(context.Background(), cfg, vault, "claude-sonnet-4")
	if err != nil {
		t.Fatalf("DiscoverACPCapabilities failed: %v", err)
	}
	if len(cat.Models) != 2 {
		t.Fatalf("expected 2 models, got %d", len(cat.Models))
	}
	if len(cat.DefaultThinkingLevels) != 2 || cat.DefaultThinkingLevels[1].ID != "max" {
		t.Fatalf("expected refreshed thought_levels [low, max], got %+v", cat.DefaultThinkingLevels)
	}
	if cat.SourceLabel != "ACP (MockACP)" {
		t.Fatalf("unexpected SourceLabel: %s", cat.SourceLabel)
	}

	// Legacy models.availableModels fallback
	legacyCfg := mockACPConfig(t, "legacy_models")
	legacyCat, err := DiscoverACPCapabilities(context.Background(), legacyCfg, vault, "")
	if err != nil {
		t.Fatalf("legacy DiscoverACPCapabilities failed: %v", err)
	}
	if len(legacyCat.Models) != 2 || legacyCat.Models[0].ID != "legacy-fast" {
		t.Fatalf("unexpected legacy models: %+v", legacyCat.Models)
	}
}

func TestACPRunStreamingReverseRequestsAndGuards(t *testing.T) {
	vault := t.TempDir()
	parent := filepath.Dir(vault)
	if err := os.MkdirAll(filepath.Join(vault, "10-Wiki"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(vault, "00-Raw"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(vault, "10-Wiki", "sample.md"), []byte("line1\nline2\nline3\nline4\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(vault, "00-Raw", "source.md"), []byte("original"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(parent, "secret.txt"), []byte("topsecret"), 0o644); err != nil {
		t.Logf("skipping secret file creation in parent: %v", err)
	}

	cfg := mockACPConfig(t, "")
	// Prefix fallback: gemini-4-neon-high -> gemini-4-neon; alias fallback: none -> off
	cfg.SetAgentModel(RunnerCustom, "gemini-4-neon-high")
	cfg.SetAgentThinkingLevel(RunnerCustom, "none")

	spec, err := ResolveACPCommand(cfg, vault)
	if err != nil {
		t.Fatalf("ResolveACPCommand failed: %v", err)
	}

	var mu sync.Mutex
	var streamed strings.Builder
	res, err := RunACP(context.Background(), ACPRunOptions{
		Spec:          spec,
		ModeName:      "daily",
		PromptPath:    filepath.Join(t.TempDir(), "prompt.md"),
		VaultPath:     vault,
		Prompt:        "do work",
		Model:         cfg.AgentModel(""),
		ThinkingLevel: cfg.EffectiveThinkingLevel(""),
		Preset:        cfg.AgentRunnerPreset,
		OnOutput: func(s string) {
			mu.Lock()
			streamed.WriteString(s)
			mu.Unlock()
		},
	})
	if err != nil {
		t.Fatalf("RunACP error: %v", err)
	}
	if res.ExitCode != 0 || res.StopReason != "end_turn" {
		t.Fatalf("unexpected RunACP result: %+v\noutput:\n%s", res, res.Output)
	}

	out := streamed.String()
	for _, want := range []string{
		"[plan]",
		"[tool] write_note (running)",
		"[tool] write_note -> completed",
		"model=gemini-4-neon thought=off",
		"Permission approved: edit file (allow)",
		"Blocked read outside Vault",
		"Blocked write outside Vault",
		"Blocked write to read-only 00-Raw/",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("expected output to contain %q, got:\n%s", want, out)
		}
	}

	written, err := os.ReadFile(filepath.Join(vault, "10-Wiki", "out.md"))
	if err != nil {
		t.Fatalf("expected 10-Wiki/out.md to be written: %v", err)
	}
	if string(written) != "hello from acp\nread=line2\nline3" {
		t.Fatalf("unexpected written file content: %q", string(written))
	}
	rawAfter, _ := os.ReadFile(filepath.Join(vault, "00-Raw", "source.md"))
	if string(rawAfter) != "original" {
		t.Fatalf("00-Raw/source.md must remain untouched, got %q", string(rawAfter))
	}
	if _, err := os.Stat(filepath.Join(parent, "escape.md")); !os.IsNotExist(err) {
		t.Fatalf("escape.md outside vault must not exist")
	}
}

func TestACPStopReasonsAndCancel(t *testing.T) {
	vault := t.TempDir()

	// Refusal -> exit 1
	refCfg := mockACPConfig(t, "refusal")
	spec, err := ResolveACPCommand(refCfg, vault)
	if err != nil {
		t.Fatal(err)
	}
	refRes, err := RunACP(context.Background(), ACPRunOptions{
		Spec:      spec,
		ModeName:  "daily",
		VaultPath: vault,
		Prompt:    "hi",
		Preset:    RunnerCustom,
	})
	if err != nil || refRes.ExitCode != 1 || refRes.StopReason != "refusal" {
		t.Fatalf("expected refusal exit 1, got %+v err=%v", refRes, err)
	}

	// Context cancel -> exit 130
	cancelCfg := mockACPConfig(t, "block_until_cancel")
	cancelSpec, err := ResolveACPCommand(cancelCfg, vault)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
	defer cancel()
	cRes, _ := RunACP(ctx, ACPRunOptions{
		Spec:      cancelSpec,
		ModeName:  "daily",
		VaultPath: vault,
		Prompt:    "wait",
		Preset:    RunnerCustom,
	})
	if cRes.ExitCode != 130 {
		t.Fatalf("expected exit 130 on cancel, got %+v", cRes)
	}
}

func TestSplitShellArguments(t *testing.T) {
	tests := []struct {
		in   string
		want []string
	}{
		{`opencode acp --dir "/tmp/my vault"`, []string{"opencode", "acp", "--dir", "/tmp/my vault"}},
		{`cmd 'single quoted' a\ b ""`, []string{"cmd", "single quoted", "a b", ""}},
		{`tool --opt="x\"y" --end`, []string{"tool", `--opt=x"y`, "--end"}},
		{`   `, nil},
	}
	for _, tc := range tests {
		got := SplitShellArguments(tc.in)
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("SplitShellArguments(%q) = %#v, want %#v", tc.in, got, tc.want)
		}
	}
}

func TestCLIArgumentsAllPresets(t *testing.T) {
	binDir := t.TempDir()
	for _, name := range []string{"claude", "codex", "agy"} {
		p := filepath.Join(binDir, name)
		content := "#!/bin/sh\nexit 0\n"
		if runtime.GOOS == "windows" {
			p += ".cmd"
			content = "@echo off\r\n"
		}
		if err := os.WriteFile(p, []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))

	vault := "/tmp/test-vault"

	cfgClaude := config.DefaultMemoryConfig()
	cfgClaude.AgentRunnerPreset = RunnerClaude
	cfgClaude.SetAgentModel(RunnerClaude, "claude-sonnet-4")
	cfgClaude.SetAgentThinkingLevel(RunnerClaude, "high")
	_, args, stdin, err := BuildCLIArguments(cfgClaude, "hello", vault)
	if err != nil {
		t.Fatal(err)
	}
	wantClaude := []string{"--model", "claude-sonnet-4", "--effort", "high", "-p", "-", "--add-dir", vault}
	if !reflect.DeepEqual(args, wantClaude) || stdin != "hello" {
		t.Fatalf("claude args=%#v stdin=%q", args, stdin)
	}

	cfgCodex := config.DefaultMemoryConfig()
	cfgCodex.AgentRunnerPreset = RunnerCodex
	cfgCodex.SetAgentModel(RunnerCodex, "gpt-5-codex")
	cfgCodex.SetAgentThinkingLevel(RunnerCodex, "xhigh")
	_, args, stdin, err = BuildCLIArguments(cfgCodex, "codex-prompt", vault)
	if err != nil {
		t.Fatal(err)
	}
	wantCodex := []string{"exec", "--model", "gpt-5-codex", "-c", `model_reasoning_effort="xhigh"`, "-C", vault, "-"}
	if !reflect.DeepEqual(args, wantCodex) || stdin != "codex-prompt" {
		t.Fatalf("codex args=%#v stdin=%q", args, stdin)
	}

	cfgAGY := config.DefaultMemoryConfig()
	cfgAGY.AgentRunnerPreset = RunnerAGY
	cfgAGY.SetAgentModel(RunnerAGY, "gemini-4-neon")
	cfgAGY.SetAgentThinkingLevel(RunnerAGY, "medium")
	_, args, stdin, err = BuildCLIArgumentsForTask(cfgAGY, TaskFixBrokenLinks, "agy-prompt", vault)
	if err != nil {
		t.Fatal(err)
	}
	if len(args) < 9 || args[0] != "--dangerously-skip-permissions" || args[1] != "--add-dir" || args[2] != vault || args[3] != "--model" || args[4] != "gemini-4-neon" || args[5] != "--effort" || args[6] != "medium" || args[7] != "-p" || stdin != "agy-prompt" {
		t.Fatalf("unexpected agy args=%#v stdin=%q", args, stdin)
	}

	cfgCustom := config.DefaultMemoryConfig()
	cfgCustom.AgentRunnerPreset = RunnerCustom
	cfgCustom.CustomRunnerCommand = "my-cli --vault {vault_path} --model {model} --effort {thinking_level} --file {prompt_file}"
	cfgCustom.SetAgentModel(RunnerCustom, "my-model")
	cfgCustom.SetAgentThinkingLevel(RunnerCustom, "max")
	_, args, _, err = BuildCLIArguments(cfgCustom, "", vault)
	if err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(args, " ")
	for _, want := range []string{"my-model", "max", vault, "{prompt_file}"} {
		if !strings.Contains(joined, want) {
			t.Errorf("expected custom command %q to contain %q", joined, want)
		}
	}
}

func TestSilentFailureDetectionAndRunnerTask(t *testing.T) {
	if r := DetectSilentFailureReason("all good"); r != "" {
		t.Fatalf("expected no failure, got %q", r)
	}
	if r := DetectSilentFailureReason("Warning: No output produced by tool"); r != "no output produced" {
		t.Fatalf("unexpected match: %q", r)
	}
	if r := DetectSilentFailureReason("headless mode cannot prompt for confirmation"); r != "headless mode cannot prompt for" {
		t.Fatalf("unexpected match: %q", r)
	}
	if r := DetectSilentFailureReason("permission needed, so it was auto-denied."); r != "so it was auto-denied" {
		t.Fatalf("unexpected match: %q", r)
	}

	if runtime.GOOS == "windows" {
		return
	}
	vault := t.TempDir()
	workDir := t.TempDir()
	runsDir := t.TempDir()
	cfg := config.DefaultMemoryConfig()
	cfg.AgentRunnerPreset = RunnerCustom
	cfg.AgentRunnerTransport = config.MemoryTransportCLI
	cfg.CustomRunnerCommand = `echo "env=$PRISM_MEMORY_MODEL|$PRISM_MEMORY_THINKING_LEVEL|$PRISM_MEMORY_VAULT|$EXTRA_K"; echo "no output produced"`
	cfg.SetAgentModel(RunnerCustom, "m-1")
	cfg.SetAgentThinkingLevel(RunnerCustom, "high")

	runner := NewAgentRunner()
	var lines []string
	rec, logText, err := runner.RunTask(context.Background(), RunTaskOptions{
		Cfg:             cfg,
		RunsDir:         runsDir,
		TaskKind:        TaskFixLintIssues,
		VaultPath:       vault,
		WorkDirOverride: workDir,
		Prompt:          "check lint",
		TargetDate:      "2026-12-30",
		Qualifier:       "worker1",
		ExtraEnv:        map[string]string{"EXTRA_K": "ok"},
		OnLine: func(l string) {
			lines = append(lines, l)
		},
	})
	if err != nil {
		t.Fatalf("RunTask unexpected err: %v", err)
	}
	if rec.ExitCode != 2 || rec.Succeeded {
		t.Fatalf("expected silent failure override exit 2, got %+v", rec)
	}
	if !strings.Contains(logText, "m-1|high|"+workDir+"|ok") {
		t.Fatalf("expected env vars and workDir override in log, got:\n%s", logText)
	}
	if len(lines) == 0 {
		t.Fatalf("expected OnLine callback to receive lines")
	}
	loaded, lerr := LoadRunLog(runsDir, rec)
	if lerr != nil || loaded != logText {
		t.Fatalf("LoadRunLog mismatch: err=%v len=%d/%d", lerr, len(loaded), len(logText))
	}
	if !strings.HasPrefix(rec.ID, "fix_lint_issues-") || !strings.Contains(rec.ID, "2026-12-30-worker1-") {
		t.Fatalf("unexpected RunID format: %s", rec.ID)
	}
	id2 := MakeRunID(TaskDaily, "2026-12-30", "w")
	id3 := MakeRunID(TaskDaily, "2026-12-30", "w")
	if id2 == id3 {
		t.Fatalf("expected unique run IDs for parallel runs, got duplicate %s", id2)
	}
}

func TestFixPromptBuilders(t *testing.T) {
	issues := []LintIssue{
		{Category: string(LintFixBrokenLink), Path: "10-Wiki/a.md", Detail: "Go Concurrency", Message: "missing target"},
		{Category: string(LintFixHotOverLimit), Path: "20-Memory/hot.md", Detail: "65 lines", Message: "over limit"},
	}
	notes := []NoteRecord{
		{Path: "10-Wiki/unrelated.md", Title: "Cooking"},
		{Path: "10-Wiki/go-concurrency.md", Title: "Go Concurrency"},
	}

	brokenPrompt := BuildBrokenLinksFixPrompt("/vault", issues[:1], notes, "SKILL-BODY")
	if strings.Index(brokenPrompt, "go-concurrency.md") > strings.Index(brokenPrompt, "unrelated.md") {
		t.Errorf("expected candidate ranking to prioritize go-concurrency.md before unrelated.md")
	}
	if !strings.Contains(brokenPrompt, "SKILL-BODY") || !strings.Contains(brokenPrompt, "00-Raw/") {
		t.Errorf("broken link prompt missing skill or red-line rules")
	}

	lintPrompt := BuildLintIssuesFixPrompt("/vault", string(LintFixHotOverLimit), issues, 50, "LINT-SKILL")
	if !strings.Contains(lintPrompt, "hot_over_limit") || strings.Contains(lintPrompt, "broken_link") || !strings.Contains(lintPrompt, "LINT-SKILL") {
		t.Errorf("lint prompt filtering/skill content failed:\n%s", lintPrompt)
	}

	guardPrompt := BuildGuardrailFixPrompt("/vault", VerifyReport{
		HotLineCount: 60,
		HotMaxLines:  50,
		Violations:   []VerifyViolation{{Rule: RuleRawReadOnly, Path: "00-Raw/a.md", Message: "modified"}},
	}, "GUARD-SKILL")
	if !strings.Contains(guardPrompt, "raw_readonly") || !strings.Contains(guardPrompt, "GUARD-SKILL") {
		t.Errorf("guardrail prompt missing violation or skill content")
	}

	addendumNoHot := BuildParallelWorkerAddendum("2026-12-20", false)
	if !strings.Contains(addendumNoHot, "Do NOT edit `20-Memory/hot.md`") {
		t.Errorf("expected no-hot rule when allowHotUpdate=false")
	}
	addendumAllowHot := BuildParallelWorkerAddendum("2026-W52", true)
	if !strings.Contains(addendumAllowHot, "You may update `20-Memory/hot.md`") || !strings.Contains(addendumAllowHot, "weekly review") {
		t.Errorf("expected weekly allow-hot rule, got:\n%s", addendumAllowHot)
	}
}

func TestDiscoverParsersAndThinkingOptions(t *testing.T) {
	agyOut := "\x1b[32mFetching available models...\x1b[0m\r\n" +
		"I1230 01:00:00 log line\n" +
		"ERROR: transient\n" +
		"gemini-4-neon   Gemini 4 Neon\n" +
		"claude-sonnet-4\tClaude Sonnet 4\n" +
		"gemini-4-neon   Duplicate\n"
	agyModels := ParseAgyModelsOutput(agyOut)
	if len(agyModels) != 2 || agyModels[0].ID != "gemini-4-neon" || agyModels[1].Title != "Claude Sonnet 4" {
		t.Fatalf("unexpected agy models: %+v", agyModels)
	}

	cacheJSON := []byte(`{
		"models": [
			{"slug": "hidden-model", "visibility": "hide", "priority": 0},
			{"slug": "gpt-5-codex", "display_name": "GPT-5 Codex", "visibility": "list", "priority": 2, "default_reasoning_level": "medium", "supported_reasoning_levels": [{"effort": "low", "description": "fast"}, {"effort": "high", "description": "deep"}]},
			{"slug": "gpt-5-mini", "visibility": "list", "priority": 1}
		]
	}`)
	codexModels := ParseCodexModelsCache(cacheJSON)
	if len(codexModels) != 2 || codexModels[0].ID != "gpt-5-mini" || codexModels[1].ID != "gpt-5-codex" || len(codexModels[1].SupportedThinkingLevels) != 2 {
		t.Fatalf("unexpected codex cache models: %+v", codexModels)
	}

	cfgModel := ParseCodexConfigModel("# comment\nmodel = \"o4-mini\" # inline\n[profiles]\nmodel = \"ignored\"\n")
	if cfgModel != "o4-mini" {
		t.Fatalf("expected o4-mini, got %q", cfgModel)
	}

	claudeData := []byte(`{"model":"claude-sonnet-4","env":{"ANTHROPIC_MODEL":"claude-opus-4","ANTHROPIC_API_KEY":"k","ANTHROPIC_BASE_URL":"https://proxy.example"}}`)
	cm, ck, cb := ParseClaudeSettings(claudeData)
	if len(cm) != 2 || ck != "k" || cb != "https://proxy.example" {
		t.Fatalf("unexpected claude settings: models=%v key=%q base=%q", cm, ck, cb)
	}

	openCodeModels := ParseLinePerModelOutput("\x1b[1mopenrouter/claude-4\x1b[0m\nnot a model line\nanthropic/sonnet-4\n")
	if len(openCodeModels) != 2 || openCodeModels[0].ID != "openrouter/claude-4" {
		t.Fatalf("unexpected opencode models: %+v", openCodeModels)
	}

	// End-to-end DiscoverRunnerCatalog for codex cache + config.toml (stubbing out live binary lookup)
	prevResolve := resolveDiscoveryBinary
	resolveDiscoveryBinary = func(string) string { return "" }
	t.Cleanup(func() { resolveDiscoveryBinary = prevResolve })
	codexHome := t.TempDir()
	t.Setenv("CODEX_HOME", codexHome)
	if err := os.WriteFile(filepath.Join(codexHome, "models_cache.json"), cacheJSON, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexHome, "config.toml"), []byte("model = \"custom-toml-model\"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	codexCfg := config.DefaultMemoryConfig()
	codexCfg.AgentRunnerPreset = RunnerCodex
	codexCfg.AgentRunnerTransport = config.MemoryTransportCLI
	cat := DiscoverRunnerCatalog(context.Background(), codexCfg, t.TempDir(), nil)
	if len(cat.Models) != 3 || cat.Models[0].ID != "custom-toml-model" {
		t.Fatalf("unexpected codex catalog: %+v", cat)
	}

	// ActiveThinkingOptions uses per-model levels when matched
	codexCfg.SetAgentModel(RunnerCodex, "gpt-5-codex")
	opts := ActiveThinkingOptions(codexCfg, &cat)
	if len(opts) != 2 || opts[0].ID != "low" || opts[1].ID != "high" {
		t.Fatalf("unexpected ActiveThinkingOptions: %+v", opts)
	}

	// Claude CLI merges session models cleanly
	claudeCfg := config.DefaultMemoryConfig()
	claudeCfg.AgentRunnerPreset = RunnerClaude
	claudeCfg.AgentRunnerTransport = config.MemoryTransportCLI
	t.Setenv("ANTHROPIC_API_KEY", "")
	t.Setenv("ANTHROPIC_MODEL", "")
	cCat := DiscoverRunnerCatalog(context.Background(), claudeCfg, t.TempDir(), []string{"session-model-x"})
	foundSessionModel := false
	for _, m := range cCat.Models {
		if m.ID == "session-model-x" {
			foundSessionModel = true
		}
	}
	if !foundSessionModel {
		t.Fatalf("expected session-model-x in claude catalog: %+v", cCat)
	}
}

func TestRunnerTaskOverACP(t *testing.T) {
	vault := t.TempDir()
	workDir := t.TempDir()
	runsDir := t.TempDir()
	for _, dir := range []string{vault, workDir} {
		if err := os.MkdirAll(filepath.Join(dir, "10-Wiki"), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "10-Wiki", "sample.md"), []byte("a\nb\nc\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	cfg := mockACPConfig(t, "")
	cfg.SetAgentModel(RunnerCustom, "gemini-4-neon")
	cfg.SetAgentThinkingLevel(RunnerCustom, "high")

	runner := NewAgentRunner()
	rec, logText, err := runner.RunTask(context.Background(), RunTaskOptions{
		Cfg:             cfg,
		RunsDir:         runsDir,
		TaskKind:        TaskDaily,
		VaultPath:       vault,
		WorkDirOverride: workDir,
		Prompt:          "run acp",
		TargetDate:      "2026-12-30",
		Qualifier:       "wt1",
	})
	if err != nil {
		t.Fatalf("RunTask ACP failed: %v", err)
	}
	if !rec.Succeeded || rec.ExitCode != 0 {
		t.Fatalf("expected success, got %+v\nlog:\n%s", rec, logText)
	}
	if !strings.Contains(rec.Runner, "custom (acp)") || !strings.Contains(rec.Runner, "gemini-4-neon") {
		t.Fatalf("unexpected RunnerRecordName: %s", rec.Runner)
	}
	// WorkDirOverride must receive the ACP write, not vault.
	if _, err := os.Stat(filepath.Join(workDir, "10-Wiki", "out.md")); err != nil {
		t.Fatalf("expected out.md inside WorkDirOverride: %v", err)
	}
	if _, err := os.Stat(filepath.Join(vault, "10-Wiki", "out.md")); !os.IsNotExist(err) {
		t.Fatalf("vault must not be written when WorkDirOverride is set")
	}
}

func TestValidatedACPRelativePathBlocksDanglingSymlinks(t *testing.T) {
	base := t.TempDir()
	vault := filepath.Join(base, "vault")
	outside := filepath.Join(base, "outside")
	if err := os.MkdirAll(filepath.Join(vault, "00-Raw"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(vault, "10-Wiki"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(outside, 0o755); err != nil {
		t.Fatal(err)
	}

	probe := filepath.Join(vault, "dangling-abs.md")
	if err := os.Symlink(filepath.Join(outside, "missing.md"), probe); err != nil {
		t.Skipf("symlinks unavailable on this platform: %v", err)
	}
	if _, ok := validatedACPRelativePath(probe, vault); ok {
		t.Fatal("expected dangling symlink to outside path to be blocked")
	}

	relLink := filepath.Join(vault, "10-Wiki", "dangling-rel.md")
	if err := os.Symlink(filepath.Join("..", "..", "outside", "missing-rel.md"), relLink); err != nil {
		t.Fatal(err)
	}
	if _, ok := validatedACPRelativePath(relLink, vault); ok {
		t.Fatal("expected relative dangling symlink escaping vault to be blocked")
	}

	dirLink := filepath.Join(vault, "dirlink")
	if err := os.Symlink(filepath.Join(outside, "missingdir"), dirLink); err != nil {
		t.Fatal(err)
	}
	if _, ok := validatedACPRelativePath(filepath.Join(dirLink, "sub", "new.md"), vault); ok {
		t.Fatal("expected path under dangling directory symlink escaping vault to be blocked")
	}

	rawLink := filepath.Join(vault, "10-Wiki", "to-raw.md")
	if err := os.Symlink(filepath.Join("..", "00-Raw", "missing-raw.md"), rawLink); err != nil {
		t.Fatal(err)
	}
	rel, ok := validatedACPRelativePath(rawLink, vault)
	if !ok {
		t.Fatal("expected in-vault dangling symlink to resolve relative path")
	}
	if strings.ToLower(filepath.ToSlash(rel)) != "00-raw/missing-raw.md" {
		t.Fatalf("expected dangling symlink to resolve to 00-Raw/missing-raw.md, got %q", rel)
	}

	// Chained dangling symlink escaping vault
	chainB := filepath.Join(vault, "10-Wiki", "chain-b.md")
	chainA := filepath.Join(vault, "10-Wiki", "chain-a.md")
	if err := os.Symlink(filepath.Join("..", "..", "outside", "chain-target.md"), chainB); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(chainB, chainA); err != nil {
		t.Fatal(err)
	}
	if _, ok := validatedACPRelativePath(chainA, vault); ok {
		t.Fatal("expected chained dangling symlink escaping vault to be blocked")
	}

	// Symlink loop must be rejected
	loopA := filepath.Join(vault, "loop-a.md")
	loopB := filepath.Join(vault, "loop-b.md")
	if err := os.Symlink(loopB, loopA); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(loopA, loopB); err != nil {
		t.Fatal(err)
	}
	if _, ok := validatedACPRelativePath(loopA, vault); ok {
		t.Fatal("expected symlink loop to be rejected")
	}

	// Normal non-existent path inside vault stays allowed
	okRel, ok := validatedACPRelativePath(filepath.Join(vault, "10-Wiki", "new-dir", "note.md"), vault)
	if !ok || filepath.ToSlash(okRel) != "10-Wiki/new-dir/note.md" {
		t.Fatalf("expected normal in-vault path allowed, got rel=%q ok=%v", okRel, ok)
	}
}
