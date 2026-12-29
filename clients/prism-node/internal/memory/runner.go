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

// AgentRunner executes configured distillation CLIs (claude, codex, agy, custom) with live streaming logs.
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
				filepath.Join(localApp, "Programs", "Antigravity", "bin"),
				filepath.Join(localApp, "antigravity", "bin"),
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
// When activeSkill and skillContent are provided, the project-scoped Skill replaces any built-in SOP.
func BuildPrompt(weekly bool, vaultPath, bundleMarkdown string, activeSkill *WikiSkillSummary, skillContent string) string {
	mode := "daily"
	if weekly {
		mode = "weekly"
	}
	trimmedSkill := strings.TrimSpace(skillContent)
	var instructions string
	if activeSkill != nil && trimmedSkill != "" {
		instructions = fmt.Sprintf(`Execute the `+"`%s`"+` Vault distillation run using the active project Wiki Skill (`+"`%s`"+` at `+"`%s`"+`).
1. Follow the workflow, conventions, and guardrails specified in the Active Wiki Skill below (along with `+"`%s/AGENTS.md`"+` if present).
2. Review the %s bundle below (incremental sessions since watermark, pending Staging Inbox proposals, unprocessed inputs, and deterministic lint issues).
3. Finish by running `+"`prism-memory verify-vault --json`"+` and report a concise summary. Do NOT run `+"`git push`"+` unless explicitly instructed.

## Active Wiki Skill (%s)

Path: `+"`%s`"+`

%s`, mode, activeSkill.Name, activeSkill.AbsolutePath, vaultPath, mode, activeSkill.Name, activeSkill.AbsolutePath, trimmedSkill)
	} else {
		instructions = fmt.Sprintf(`Execute the `+"`%s`"+` Vault distillation run following the workflow defined in `+"`%s/AGENTS.md`"+` (no project Wiki Skill is currently synced into `+"`%s/.agents/skills/`"+`).
1. Read `+"`%s/AGENTS.md`"+` and follow its compilation rules, directory layout, and red-line guardrails.
2. Review the %s bundle below (incremental sessions since watermark, pending Staging Inbox proposals, unprocessed inputs, and deterministic lint issues).
3. Finish by running `+"`prism-memory verify-vault --json`"+` and report a concise summary. Do NOT run `+"`git push`"+` unless explicitly instructed.`, mode, vaultPath, vaultPath, vaultPath, mode)
	}
	return fmt.Sprintf("# PrismKit AI Memory — %s Compilation Run\n\n%s\n\n---\n\n%s\n", strings.ToUpper(mode), instructions, bundleMarkdown)
}

// BuildCopyablePrompt returns a short manual agent prompt users can paste into any AI tool.
func BuildCopyablePrompt(weekly bool, vaultPath string, activeSkill *WikiSkillSummary) string {
	mode := "daily"
	prep := "prism-memory prepare-daily --json"
	if weekly {
		mode = "weekly"
		prep = "prism-memory prepare-weekly --json"
	}
	skillStep := fmt.Sprintf("2. Read and follow the workflow defined in `%s/AGENTS.md` (sync a project Wiki Skill into `%s/.agents/skills/` in AI Memory Settings → Runner if desired).", vaultPath, vaultPath)
	if activeSkill != nil {
		skillStep = fmt.Sprintf("2. Read and follow the project Wiki Skill `%s` (`%s`) and `%s/AGENTS.md` if present.", activeSkill.Name, activeSkill.AbsolutePath, vaultPath)
	}
	return fmt.Sprintf(`Run the PrismKit AI Memory `+"`%s`"+` distillation workflow:
1. Run `+"`%s`"+` to fetch the deterministic incremental bundle (sessions since watermark, pending inbox proposals, and lint issues).
%s
3. For high-signal sessions, inspect selectively with `+"`prism-sessions outline <global_id> --json`"+` and `+"`prism-sessions excerpt <global_id> --from 1 --to 6 --json`"+`.
4. Apply Vault updates directly on disk following the active skill/project rules.
5. Verify guardrails with `+"`prism-memory verify-vault --json`"+`. Only after it passes, run `+"`prism-memory commit-daily --mark-inbox-applied --json`"+` (add `+"`--push`"+` if you want remote sync).`, mode, prep, skillStep)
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

	activeSkill := ResolveActiveWikiSkill(vaultPath, cfg)
	skillContent := ""
	skillPath := ""
	skillName := ""
	if activeSkill != nil {
		skillContent = ReadSkillContent(activeSkill, maxWikiSkillContentLen)
		skillPath = activeSkill.AbsolutePath
		skillName = activeSkill.Name
	}
	prompt := BuildPrompt(weekly, vaultPath, bundleMarkdown, activeSkill, skillContent)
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
	case RunnerAGY:
		bin = ResolveBinary("agy")
		if bin == "" {
			emit("Error: `agy` CLI not found in PATH.\n")
			return finalize(127, "agy CLI not found")
		}
		// Flags MUST precede -p/--print (agy v1.6+ treats any token immediately after -p as the prompt).
		// Pipe the full bundle prompt via stdin to avoid OS ARG_MAX limits.
		args = []string{
			"--mode", "accept-edits",
			"--add-dir", vaultPath,
			"-p", fmt.Sprintf("Execute the PrismKit AI Memory distillation instructions provided on stdin. The full prompt is also saved at %s.", promptPath),
		}
		stdinData = []byte(prompt)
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
		"PRISM_MEMORY_SKILL_PATH="+skillPath,
		"PRISM_MEMORY_SKILL_NAME="+skillName,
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
