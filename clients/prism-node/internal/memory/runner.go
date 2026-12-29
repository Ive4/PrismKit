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
	"sort"
	"strings"
	"sync"
	"time"
)

// AgentRunner executes configured distillation CLIs (claude, codex, gemini, custom) with live streaming logs.
type AgentRunner struct {
	mu        sync.Mutex
	curCmd    *exec.Cmd
	cancelled bool
}

// NewAgentRunner constructs an AgentRunner.
func NewAgentRunner() *AgentRunner {
	return &AgentRunner{}
}

// Cancel terminates any currently running agent process.
func (r *AgentRunner) Cancel() {
	r.mu.Lock()
	r.cancelled = true
	cmd := r.curCmd
	r.mu.Unlock()
	if cmd != nil {
		killProcessTree(cmd)
	}
}

// ResolveBinary locates an executable across PATH and common install locations (incl. Windows .cmd/.exe).
func ResolveBinary(name string) string {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return ""
	}
	if p, err := exec.LookPath(trimmed); err == nil && p != "" {
		return p
	}
	if strings.ContainsAny(trimmed, `/\`) {
		if info, err := os.Stat(trimmed); err == nil && !info.IsDir() {
			return trimmed
		}
		return ""
	}
	home, _ := os.UserHomeDir()
	var dirs []string
	var exts []string
	if runtime.GOOS == "windows" {
		exts = []string{".cmd", ".exe", ".bat", ""}
		if localApp := os.Getenv("LOCALAPPDATA"); localApp != "" {
			dirs = append(dirs,
				filepath.Join(localApp, "Programs", "nodejs"),
				filepath.Join(localApp, "PrismNode", "bin"),
			)
		}
		if appData := os.Getenv("APPDATA"); appData != "" {
			dirs = append(dirs, filepath.Join(appData, "npm"))
		}
		if home != "" {
			dirs = append(dirs, filepath.Join(home, ".local", "bin"))
		}
	} else {
		exts = []string{""}
		dirs = []string{
			"/opt/homebrew/bin",
			"/usr/local/bin",
			filepath.Join(home, ".local", "bin"),
			filepath.Join(home, ".npm-global", "bin"),
			filepath.Join(home, ".nvm", "current", "bin"),
			"/usr/bin",
			"/bin",
		}
	}
	for _, dir := range dirs {
		for _, ext := range exts {
			cand := filepath.Join(dir, trimmed+ext)
			if info, err := os.Stat(cand); err == nil && !info.IsDir() {
				return cand
			}
		}
	}
	return ""
}

// BuildPrompt generates the full distillation prompt fed to the agent CLI.
func BuildPrompt(weekly bool, vaultPath, bundleMarkdown string) string {
	mode := "daily"
	var instructions string
	if weekly {
		mode = "weekly"
		instructions = fmt.Sprintf(`Execute the `+"`weekly`"+` LLM Wiki synthesis protocol defined in `+"`%s/AGENTS.md`"+`:
1. Read `+"`AGENTS.md`"+`, `+"`index.md`"+`, `+"`10-Wiki/overview.md`"+`, and `+"`20-Memory/profile.md`"+`.
2. Review the weekly bundle below (past daily notes, `+"`#idea/seed`"+` items, pending Staging Inbox, recent log entries, and deterministic lint issues).
3. Synthesize recurring themes into `+"`10-Wiki/syntheses/`"+` or `+"`10-Wiki/concepts/`"+`, promote mature ideas with `+"`#idea/promoted`"+`, update `+"`10-Wiki/overview.md`"+` and `+"`index.md`"+`, prune completed items from `+"`20-Memory/hot.md`"+` (strictly <= 50 lines), and append a `+"`weekly`"+` entry to `+"`log.md`"+`.
4. Respect ALL red lines: NEVER modify `+"`00-Raw/`"+`, NEVER delete/rename `+"`Learning/`"+`, append-only on `+"`reviewed: true`"+` notes and `+"`log.md`"+`.
5. Finish by running `+"`prism-memory verify-vault --json`"+` and report a concise summary. Do NOT run `+"`git push`"+` unless explicitly instructed.`, vaultPath)
	} else {
		instructions = fmt.Sprintf(`Execute the `+"`daily`"+` LLM Wiki distillation protocol defined in `+"`%s/AGENTS.md`"+`:
1. Read `+"`AGENTS.md`"+`, `+"`index.md`"+`, `+"`10-Wiki/overview.md`"+`, `+"`20-Memory/profile.md`"+`, and `+"`20-Memory/hot.md`"+`.
2. Review the daily bundle below (new cross-tool sessions since watermark, pending Staging Inbox items, unprocessed `+"`00-Raw/`"+` files, and deterministic lint issues).
3. For high-signal troubleshooting or architecture sessions, drill down selectively using `+"`prism-sessions outline <global_id> --json`"+` and `+"`prism-sessions excerpt <global_id> --from 1 --to 6 --json`"+`.
4. Distill directly to disk:
   - Write/update the target daily note (`+"`20-Memory/daily/YYYY-MM-DD*.md`"+`).
   - Compile reusable knowledge/troubleshooting into `+"`10-Wiki/`"+` and update `+"`index.md`"+`.
   - Route durable preferences/decisions into `+"`20-Memory/profile.md`"+` / `+"`20-Memory/decisions.md`"+`.
   - Roll `+"`20-Memory/hot.md`"+` (strictly <= 50 lines).
   - Append a `+"`daily`"+` entry to `+"`log.md`"+`.
5. Respect ALL red lines: NEVER modify `+"`00-Raw/`"+`, NEVER delete/rename `+"`Learning/`"+`, append-only on `+"`reviewed: true`"+` notes and `+"`log.md`"+`.
6. Finish by running `+"`prism-memory verify-vault --json`"+` and report a concise summary. Do NOT run `+"`git push`"+` unless explicitly instructed.`, vaultPath)
	}
	return fmt.Sprintf("# PrismKit AI Memory — %s Compilation Run\n\n%s\n\n---\n\n%s\n", strings.ToUpper(mode), instructions, bundleMarkdown)
}

// BuildCopyablePrompt returns a short manual agent prompt users can paste into any AI tool.
func BuildCopyablePrompt(weekly bool, vaultPath string) string {
	mode := "daily"
	prep := "prism-memory prepare-daily --json"
	if weekly {
		mode = "weekly"
		prep = "prism-memory prepare-weekly --json"
	}
	return fmt.Sprintf(`Run the PrismKit AI Memory `+"`%s`"+` distillation workflow:
1. Run `+"`%s`"+` to fetch the deterministic incremental bundle (sessions since watermark, pending inbox proposals, unprocessed `+"`00-Raw/`"+`, and zero-token lint issues).
2. Read `+"`%s/AGENTS.md`"+`, `+"`index.md`"+`, `+"`10-Wiki/overview.md`"+`, `+"`20-Memory/profile.md`"+`, and `+"`20-Memory/hot.md`"+`.
3. For high-signal sessions, inspect selectively with `+"`prism-sessions outline <global_id> --json`"+` and `+"`prism-sessions excerpt <global_id> --from 1 --to 6 --json`"+`.
4. Compile updates into `+"`20-Memory/daily/`"+`, `+"`10-Wiki/`"+`, `+"`20-Memory/profile.md`"+` / `+"`decisions.md`"+` / `+"`hot.md`"+` (<= 50 lines), `+"`index.md`"+`, and append to `+"`log.md`"+`. Respect all safety red lines (`+"`00-Raw/`"+` read-only, `+"`Learning/`"+` protected, `+"`reviewed: true`"+` and `+"`log.md`"+` append-only).
5. Verify guardrails with `+"`prism-memory verify-vault --json`"+`. Only after it passes, run `+"`prism-memory commit-daily --mark-inbox-applied --json`"+` (add `+"`--push`"+` if you want remote sync).`, mode, prep, vaultPath)
}

// Run executes the configured agent runner, writes prompt & log & JSON record into runsDir,
// streams output chunks to onOutput, and returns the persisted RunRecord.
func (r *AgentRunner) Run(
	ctx context.Context,
	cfg Config,
	runsDir string,
	weekly bool,
	vaultPath string,
	bundleMarkdown string,
	onOutput func(string),
) RunRecord {
	r.mu.Lock()
	r.cancelled = false
	r.mu.Unlock()

	if onOutput == nil {
		onOutput = func(string) {}
	}
	startedAt := time.Now()
	kind := "daily"
	if weekly {
		kind = "weekly"
	}
	runID := fmt.Sprintf("%s-%s", kind, startedAt.Format("20060102-150405"))
	rec := RunRecord{
		ID:          runID,
		StartedAtMs: startedAt.UnixMilli(),
		Kind:        kind,
		Runner:      cfg.AgentRunnerPreset,
		ExitCode:    1,
	}

	if err := os.MkdirAll(runsDir, 0o700); err != nil {
		msg := "Failed to create runs directory: " + err.Error() + "\n"
		onOutput(msg)
		rec.ErrorSummary = strings.TrimSpace(msg)
		rec.FinishedAtMs = time.Now().UnixMilli()
		rec.DurationSec = time.Since(startedAt).Seconds()
		return rec
	}

	prompt := BuildPrompt(weekly, vaultPath, bundleMarkdown)
	promptPath := filepath.Join(runsDir, runID+".md")
	logPath := filepath.Join(runsDir, runID+".log")
	rec.PromptPath = promptPath
	rec.LogPath = logPath

	var logBuf strings.Builder
	var logMu sync.Mutex
	emit := func(s string) {
		logMu.Lock()
		logBuf.WriteString(s)
		logMu.Unlock()
		onOutput(s)
	}
	finalize := func(code int, errSummary string) RunRecord {
		rec.ExitCode = code
		rec.Succeeded = code == 0
		rec.ErrorSummary = errSummary
		rec.FinishedAtMs = time.Now().UnixMilli()
		rec.DurationSec = time.Since(startedAt).Seconds()
		logMu.Lock()
		logText := logBuf.String()
		logMu.Unlock()
		_ = os.WriteFile(logPath, []byte(logText), 0o600)
		_ = SaveRunRecord(runsDir, rec)
		return rec
	}

	if err := os.WriteFile(promptPath, []byte(prompt), 0o600); err != nil {
		emit("Failed to write prompt file: " + err.Error() + "\n")
		return finalize(1, "failed to write prompt file")
	}

	var bin string
	var args []string
	var stdinData []byte

	switch cfg.AgentRunnerPreset {
	case RunnerClaude:
		bin = ResolveBinary("claude")
		if bin == "" {
			emit("Error: `claude` CLI not found in PATH.\n")
			return finalize(127, "claude CLI not found")
		}
		args = []string{"-p", "-", "--add-dir", vaultPath}
		stdinData = []byte(prompt)
	case RunnerCodex:
		bin = ResolveBinary("codex")
		if bin == "" {
			emit("Error: `codex` CLI not found in PATH.\n")
			return finalize(127, "codex CLI not found")
		}
		args = []string{"exec", "-C", vaultPath, "-"}
		stdinData = []byte(prompt)
	case RunnerGemini:
		bin = ResolveBinary("gemini")
		if bin == "" {
			emit("Error: `gemini` CLI not found in PATH.\n")
			return finalize(127, "gemini CLI not found")
		}
		args = []string{"-p", prompt}
	case RunnerCustom:
		tpl := strings.TrimSpace(cfg.CustomRunnerCommand)
		if tpl == "" {
			emit("Error: custom runner command is empty. Configure it in AI Memory Settings.\n")
			return finalize(2, "custom runner command is empty")
		}
		cmdStr := strings.ReplaceAll(tpl, "{prompt_file}", shellQuote(promptPath))
		cmdStr = strings.ReplaceAll(cmdStr, "{vault_path}", shellQuote(vaultPath))
		bin, args = shellCommand(cmdStr)
	default:
		emit("Error: unknown runner preset: " + cfg.AgentRunnerPreset + "\n")
		return finalize(2, "unknown runner preset")
	}

	if ctx == nil {
		ctx = context.Background()
	}
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Dir = vaultPath
	setProcessGroup(cmd)
	env := os.Environ()
	env = append(env,
		"PRISM_MEMORY_PROMPT_FILE="+promptPath,
		"PRISM_MEMORY_VAULT="+vaultPath,
		"PRISM_MEMORY_MODE="+kind,
	)
	cmd.Env = env

	stdoutPipe, err := cmd.StdoutPipe()
	if err != nil {
		emit("Failed to attach stdout: " + err.Error() + "\n")
		return finalize(1, err.Error())
	}
	cmd.Stderr = cmd.Stdout

	var stdinPipe io.WriteCloser
	if stdinData != nil {
		stdinPipe, err = cmd.StdinPipe()
		if err != nil {
			emit("Failed to attach stdin: " + err.Error() + "\n")
			return finalize(1, err.Error())
		}
	}

	emit(fmt.Sprintf("[$] Starting %s (%s) -> prompt: %s\n\n", cfg.AgentRunnerPreset, kind, promptPath))
	if err := cmd.Start(); err != nil {
		emit("Failed to launch runner process: " + err.Error() + "\n")
		return finalize(1, err.Error())
	}

	r.mu.Lock()
	r.curCmd = cmd
	alreadyCancelled := r.cancelled
	r.mu.Unlock()
	if alreadyCancelled {
		killProcessTree(cmd)
	}

	if stdinPipe != nil {
		go func() {
			_, _ = stdinPipe.Write(stdinData)
			_ = stdinPipe.Close()
		}()
	}

	reader := bufio.NewReader(stdoutPipe)
	buf := make([]byte, 4096)
	for {
		n, rerr := reader.Read(buf)
		if n > 0 {
			emit(string(buf[:n]))
		}
		if rerr != nil {
			break
		}
	}

	waitErr := cmd.Wait()
	r.mu.Lock()
	r.curCmd = nil
	wasCancelled := r.cancelled
	r.mu.Unlock()

	code := 0
	errSummary := ""
	if waitErr != nil {
		var exitErr *exec.ExitError
		if errors.As(waitErr, &exitErr) {
			code = exitErr.ExitCode()
		} else {
			code = 1
		}
		errSummary = waitErr.Error()
		if wasCancelled {
			errSummary = "cancelled by user"
		}
	}
	emit(fmt.Sprintf("\n[$] Process exited with code %d\n", code))
	return finalize(code, errSummary)
}

// SaveRunRecord persists a RunRecord as <runsDir>/<id>.json atomically.
func SaveRunRecord(runsDir string, rec RunRecord) error {
	if rec.ID == "" {
		return errors.New("empty run record id")
	}
	if err := os.MkdirAll(runsDir, 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(rec, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	dest := filepath.Join(runsDir, rec.ID+".json")
	tmp := dest + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, dest); err != nil {
		_ = os.Remove(dest)
		return os.Rename(tmp, dest)
	}
	return nil
}

// ListRuns loads recent distillation RunRecords from runsDir (newest first).
func ListRuns(runsDir string, limit int) []RunRecord {
	if limit <= 0 {
		limit = 20
	}
	entries, err := os.ReadDir(runsDir)
	if err != nil {
		return []RunRecord{}
	}
	var records []RunRecord
	for _, e := range entries {
		if e.IsDir() || strings.ToLower(filepath.Ext(e.Name())) != ".json" {
			continue
		}
		data, rerr := os.ReadFile(filepath.Join(runsDir, e.Name()))
		if rerr != nil {
			continue
		}
		var rec RunRecord
		if json.Unmarshal(data, &rec) == nil && rec.ID != "" {
			records = append(records, rec)
		}
	}
	sort.Slice(records, func(i, j int) bool {
		if records[i].StartedAtMs != records[j].StartedAtMs {
			return records[i].StartedAtMs > records[j].StartedAtMs
		}
		return records[i].ID > records[j].ID
	})
	if len(records) > limit {
		records = records[:limit]
	}
	if records == nil {
		return []RunRecord{}
	}
	return records
}
