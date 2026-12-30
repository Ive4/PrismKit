// SPDX-License-Identifier: MIT
package memory

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/hex"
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
	"unicode"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

// RunTaskOptions configures AgentRunner.RunTask for both distillation and repair tasks.
type RunTaskOptions struct {
	Cfg             Config
	RunsDir         string
	TaskKind        AgentTaskKind
	VaultPath       string
	WorkDirOverride string // optional isolated git worktree root
	Prompt          string
	TargetDate      string
	Qualifier       string
	RunID           string
	ExtraEnv        map[string]string
	OnOutput        func(string)
	OnLine          func(string)
}

// AgentRunner executes configured distillation and repair agents (ACP or CLI: claude, codex, agy, custom)
// with live streaming logs.
type AgentRunner struct {
	mu        sync.Mutex
	curCmd    *exec.Cmd
	curACP    *ACPClient
	cancelled bool
}

// NewAgentRunner constructs an AgentRunner.
func NewAgentRunner() *AgentRunner {
	return &AgentRunner{}
}

// Cancel terminates any currently running agent process or ACP session.
func (r *AgentRunner) Cancel() {
	r.mu.Lock()
	r.cancelled = true
	cmd := r.curCmd
	acp := r.curACP
	r.mu.Unlock()
	if acp != nil {
		acp.Cancel()
	}
	if cmd != nil {
		killProcessTree(cmd)
	}
}

func expandedSearchDirs() []string {
	home, _ := os.UserHomeDir()
	var candidates []string
	if runtime.GOOS == "windows" {
		if localApp := os.Getenv("LOCALAPPDATA"); localApp != "" {
			candidates = append(candidates,
				filepath.Join(localApp, "Programs", "Antigravity", "bin"),
				filepath.Join(localApp, "antigravity", "bin"),
				filepath.Join(localApp, "Programs", "nodejs"),
				filepath.Join(localApp, "PrismNode", "bin"),
			)
		}
		if appData := os.Getenv("APPDATA"); appData != "" {
			candidates = append(candidates, filepath.Join(appData, "npm"))
		}
		if home != "" {
			candidates = append(candidates,
				filepath.Join(home, ".local", "bin"),
				filepath.Join(home, ".opencode", "bin"),
				filepath.Join(home, ".bun", "bin"),
				filepath.Join(home, ".volta", "bin"),
				filepath.Join(home, ".cargo", "bin"),
				filepath.Join(home, ".asdf", "shims"),
				filepath.Join(home, ".mise", "shims"),
			)
		}
	} else {
		candidates = []string{
			"/opt/homebrew/bin",
			"/usr/local/bin",
		}
		if home != "" {
			candidates = append(candidates,
				filepath.Join(home, ".local", "bin"),
				filepath.Join(home, ".opencode", "bin"),
				filepath.Join(home, ".npm-global", "bin"),
				filepath.Join(home, ".nvm", "current", "bin"),
				filepath.Join(home, ".bun", "bin"),
				filepath.Join(home, ".volta", "bin"),
				filepath.Join(home, ".cargo", "bin"),
				filepath.Join(home, ".asdf", "shims"),
				filepath.Join(home, ".mise", "shims"),
			)
		}
		candidates = append(candidates, "/usr/bin", "/bin", "/usr/sbin", "/sbin")
	}

	if envPath := os.Getenv("PATH"); envPath != "" {
		candidates = append(candidates, filepath.SplitList(envPath)...)
	}

	seen := map[string]bool{}
	out := make([]string, 0, len(candidates))
	for _, entry := range candidates {
		trimmed := strings.TrimSpace(entry)
		if trimmed == "" || seen[trimmed] {
			continue
		}
		seen[trimmed] = true
		out = append(out, trimmed)
	}
	return out
}

func withExpandedPATH(env []string) []string {
	joined := strings.Join(expandedSearchDirs(), string(os.PathListSeparator))
	out := make([]string, 0, len(env)+1)
	replaced := false
	for _, kv := range env {
		if strings.HasPrefix(kv, "PATH=") || (runtime.GOOS == "windows" && len(kv) >= 5 && strings.EqualFold(kv[:5], "PATH=")) {
			out = append(out, "PATH="+joined)
			replaced = true
		} else {
			out = append(out, kv)
		}
	}
	if !replaced {
		out = append(out, "PATH="+joined)
	}
	return out
}

// SplitShellArguments splits a shell command string honoring single quotes, double quotes, and backslash escapes.
func SplitShellArguments(command string) []string {
	var args []string
	var cur strings.Builder
	hasToken := false
	inSingle := false
	inDouble := false
	escaped := false

	for _, ch := range command {
		if escaped {
			cur.WriteRune(ch)
			hasToken = true
			escaped = false
			continue
		}
		if inSingle {
			if ch == '\'' {
				inSingle = false
			} else {
				cur.WriteRune(ch)
			}
			hasToken = true
			continue
		}
		if inDouble {
			if ch == '\\' {
				escaped = true
			} else if ch == '"' {
				inDouble = false
			} else {
				cur.WriteRune(ch)
			}
			hasToken = true
			continue
		}
		switch ch {
		case '\\':
			escaped = true
			hasToken = true
		case '\'':
			inSingle = true
			hasToken = true
		case '"':
			inDouble = true
			hasToken = true
		case ' ', '\t', '\n', '\r':
			if hasToken {
				args = append(args, cur.String())
				cur.Reset()
				hasToken = false
			}
		default:
			cur.WriteRune(ch)
			hasToken = true
		}
	}
	if escaped {
		cur.WriteRune('\\')
		hasToken = true
	}
	if hasToken {
		args = append(args, cur.String())
	}
	return args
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
	exts := []string{""}
	if runtime.GOOS == "windows" {
		exts = []string{".cmd", ".exe", ".bat", ""}
	}
	for _, dir := range expandedSearchDirs() {
		for _, ext := range exts {
			cand := filepath.Join(dir, trimmed+ext)
			if info, err := os.Stat(cand); err == nil && !info.IsDir() {
				return cand
			}
		}
	}
	return ""
}

// RenderCustomCommand expands {prompt_file}, {vault_path}, {model}, and {thinking_level} placeholders
// with proper shell quoting.
func RenderCustomCommand(template, promptPath, vaultPath, model, thinkingLevel string) string {
	out := template
	if promptPath != "" {
		out = strings.ReplaceAll(out, "{prompt_file}", shellQuote(promptPath))
	}
	out = strings.ReplaceAll(out, "{vault_path}", shellQuote(vaultPath))
	trimmedModel := strings.TrimSpace(model)
	if trimmedModel == "" {
		out = strings.ReplaceAll(out, "{model}", "")
	} else {
		out = strings.ReplaceAll(out, "{model}", shellQuote(trimmedModel))
	}
	effort := normalizedThinkingTokenForPreset(RunnerCustom, thinkingLevel)
	if effort == "" {
		out = strings.ReplaceAll(out, "{thinking_level}", "")
	} else {
		out = strings.ReplaceAll(out, "{thinking_level}", shellQuote(effort))
	}
	return out
}

// BuildCLIArguments builds executable path, CLI args, and stdin prompt for cfg.
func BuildCLIArguments(cfg Config, prompt, vaultPath string) (bin string, args []string, stdinPrompt string, err error) {
	return BuildCLIArgumentsForTask(cfg, TaskDaily, prompt, vaultPath)
}

// BuildCLIArgumentsForTask builds executable path, CLI args, and stdin prompt tailored to taskKind.
func BuildCLIArgumentsForTask(cfg Config, taskKind AgentTaskKind, prompt, vaultPath string) (bin string, args []string, stdinPrompt string, err error) {
	model := cfg.AgentModel("")
	effort := cfg.ThinkingCLIValue("")
	if taskKind == "" {
		taskKind = TaskDaily
	}

	switch cfg.AgentRunnerPreset {
	case RunnerClaude:
		bin = ResolveBinary("claude")
		if bin == "" {
			return "", nil, "", errors.New("claude CLI not found")
		}
		if model != "" {
			args = append(args, "--model", model)
		}
		if effort != "" {
			args = append(args, "--effort", effort)
		}
		args = append(args, "-p", "-", "--add-dir", vaultPath)
		return bin, args, prompt, nil

	case RunnerCodex:
		bin = ResolveBinary("codex")
		if bin == "" {
			return "", nil, "", errors.New("codex CLI not found")
		}
		args = []string{"exec"}
		if model != "" {
			args = append(args, "--model", model)
		}
		if effort != "" {
			args = append(args, "-c", fmt.Sprintf(`model_reasoning_effort="%s"`, effort))
		}
		args = append(args, "-C", vaultPath, "-")
		return bin, args, prompt, nil

	case RunnerAGY:
		bin = ResolveBinary("agy")
		if bin == "" {
			return "", nil, "", errors.New("agy CLI not found")
		}
		// Flags MUST precede -p/--print (agy v1.6+ treats any token immediately after -p as the prompt).
		// Pipe the full bundle prompt via stdin to avoid OS ARG_MAX limits.
		args = []string{"--dangerously-skip-permissions", "--add-dir", vaultPath}
		if model != "" {
			args = append(args, "--model", model)
		}
		if effort != "" {
			args = append(args, "--effort", effort)
		}
		args = append(args, "-p", fmt.Sprintf("Execute the PrismKit AI Memory (%s) instructions provided on stdin.", taskKind))
		return bin, args, prompt, nil

	case RunnerCustom:
		tpl := strings.TrimSpace(cfg.CustomRunnerCommand)
		if tpl == "" {
			return "", nil, "", errors.New("custom runner command is empty")
		}
		cmdStr := RenderCustomCommand(tpl, "", vaultPath, model, effort)
		bin, args = shellCommand(cmdStr)
		return bin, args, "", nil

	default:
		return "", nil, "", fmt.Errorf("unknown runner preset: %s", cfg.AgentRunnerPreset)
	}
}

// BuildPrompt generates the full distillation prompt fed to the agent CLI or ACP session.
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

func rankCandidateNotes(issues []LintIssue, candidateNotes []NoteRecord, limit int) string {
	if limit <= 0 {
		limit = 250
	}
	tokenSet := map[string]bool{}
	var rawTargets []string
	splitTokens := func(s string) []string {
		return strings.FieldsFunc(s, func(r rune) bool {
			return unicode.IsSpace(r) || strings.ContainsRune("/|#[](){}:.,;\"'`-_", r)
		})
	}
	for _, issue := range issues {
		raw := strings.TrimSpace(issue.Detail)
		if raw == "" {
			raw = strings.TrimSpace(issue.Message)
		}
		if raw != "" {
			rawTargets = append(rawTargets, strings.ToLower(raw))
		}
		for _, tok := range splitTokens(raw) {
			lt := strings.ToLower(strings.TrimSpace(tok))
			if len([]rune(lt)) >= 2 {
				tokenSet[lt] = true
			}
		}
		stem := strings.TrimSuffix(filepath.Base(issue.Path), filepath.Ext(issue.Path))
		for _, tok := range splitTokens(stem) {
			lt := strings.ToLower(strings.TrimSpace(tok))
			if len([]rune(lt)) >= 2 {
				tokenSet[lt] = true
			}
		}
	}

	type scoredNote struct {
		note  NoteRecord
		score int
	}
	ranked := make([]scoredNote, len(candidateNotes))
	for i, note := range candidateNotes {
		lowerPath := strings.ToLower(note.Path)
		lowerTitle := strings.ToLower(note.Title)
		stem := strings.ToLower(strings.TrimSuffix(filepath.Base(note.Path), filepath.Ext(note.Path)))
		score := 0
		for _, raw := range rawTargets {
			if stem == raw || lowerTitle == raw {
				score += 10
			} else if strings.Contains(lowerPath, raw) || strings.Contains(lowerTitle, raw) {
				score += 5
			}
		}
		for tok := range tokenSet {
			if stem == tok || lowerTitle == tok {
				score += 4
			} else if strings.Contains(lowerPath, tok) || strings.Contains(lowerTitle, tok) {
				score += 1
			}
		}
		ranked[i] = scoredNote{note: note, score: score}
	}
	sort.Slice(ranked, func(i, j int) bool {
		if ranked[i].score != ranked[j].score {
			return ranked[i].score > ranked[j].score
		}
		return ranked[i].note.Path < ranked[j].note.Path
	})
	if len(ranked) > limit {
		ranked = ranked[:limit]
	}
	lines := make([]string, 0, len(ranked))
	for _, entry := range ranked {
		if entry.note.Title == "" {
			lines = append(lines, fmt.Sprintf("- `%s`", entry.note.Path))
		} else {
			lines = append(lines, fmt.Sprintf("- `%s` (%s)", entry.note.Path, entry.note.Title))
		}
	}
	return strings.Join(lines, "\n")
}

func skillSectionMarkdown(wikiSkillContent string) string {
	trimmed := strings.TrimSpace(wikiSkillContent)
	if trimmed == "" {
		return ""
	}
	return "\n## Active Wiki Skill\n\n" + trimmed + "\n"
}

// BuildBrokenLinksFixPrompt builds the automated repair prompt for broken wikilinks.
func BuildBrokenLinksFixPrompt(vaultPath string, issues []LintIssue, candidateNotes []NoteRecord, wikiSkillContent string) string {
	issueLines := make([]string, 0, len(issues))
	for idx, issue := range issues {
		target := issue.Detail
		if target == "" {
			target = issue.Message
		}
		if issue.Detail != "" && issue.Message != "" && issue.Detail != issue.Message {
			issueLines = append(issueLines, fmt.Sprintf("%d. `%s` -> `%s` (%s)", idx+1, issue.Path, target, issue.Message))
		} else {
			issueLines = append(issueLines, fmt.Sprintf("%d. `%s` -> `%s`", idx+1, issue.Path, target))
		}
	}
	issuesText := "(None)"
	if len(issueLines) > 0 {
		issuesText = strings.Join(issueLines, "\n")
	}

	topNotes := rankCandidateNotes(issues, candidateNotes, 250)
	if topNotes == "" {
		topNotes = "(No indexed notes)"
	}
	shownCount := len(candidateNotes)
	if shownCount > 250 {
		shownCount = 250
	}

	return fmt.Sprintf(`# PrismKit AI Memory — Broken Wikilinks Repair

Vault path: `+"`%s`"+`

## Broken Links to Repair (%d)

%s

## Candidate Existing Notes (top %d of %d)

%s
%s
## Strict Repair Rules

1. **Protected files — NEVER edit or delete existing lines** in `+"`00-Raw/`"+`, `+"`log.md`"+`, or any note with `+"`reviewed: true`"+` in frontmatter.
   - If a broken link lives inside a protected file (`+"`00-Raw/`"+`, `+"`log.md`"+`, or `+"`reviewed: true`"+`), fix it from the **target side**: create the missing note under `+"`10-Wiki/`"+` with valid frontmatter (and add it to `+"`10-Wiki/index.md`"+` / `+"`index.md`"+`), OR add the missing target name to `+"`aliases:`"+` in an existing non-reviewed note.
2. **Editable (non-reviewed) notes** may be fixed in one of three ways:
   - Update `+"`[[target]]`"+` to the exact path/stem/alias of the correct existing note listed above.
   - Create a concise stub note in `+"`10-Wiki/`"+` with valid YAML frontmatter if the concept deserves its own note (and index it).
   - Convert an obsolete placeholder wikilink to plain text if it was never meant to be a note link.
3. **Vault guardrails**:
   - Do NOT delete or rename any file under `+"`Learning/`"+`.
   - Respect the `+"`20-Memory/hot.md`"+` line count limit.
   - Keep all edits minimal, focused, and accurate.
4. **Verification**:
   - Finish by running `+"`prism-memory lint --json`"+` and `+"`prism-memory verify-vault --json`"+`.
   - Report a concise summary of every change made and any remaining issues.
   - Do NOT run `+"`git commit`"+` or `+"`git push`"+`.
`, vaultPath, len(issues), issuesText, shownCount, len(candidateNotes), topNotes, skillSectionMarkdown(wikiSkillContent))
}

// BuildLintIssuesFixPrompt builds the automated repair prompt for Vault lint findings.
func BuildLintIssuesFixPrompt(vaultPath, category string, issues []LintIssue, hotMaxLines int, wikiSkillContent string) string {
	return BuildLintIssuesFixPromptWithNotes(vaultPath, category, issues, nil, hotMaxLines, wikiSkillContent)
}

// BuildLintIssuesFixPromptWithNotes builds the automated repair prompt for Vault lint findings
// with optional ranked candidate notes for link/orphan/index repairs.
func BuildLintIssuesFixPromptWithNotes(vaultPath, category string, issues []LintIssue, candidateNotes []NoteRecord, hotMaxLines int, wikiSkillContent string) string {
	if hotMaxLines <= 0 {
		hotMaxLines = config.DefaultMemoryHotMaxLines
	}
	trimmedCat := strings.TrimSpace(category)
	filtered := issues
	if trimmedCat != "" && !strings.EqualFold(trimmedCat, "all") {
		var subset []LintIssue
		for _, issue := range issues {
			if strings.EqualFold(issue.Category, trimmedCat) {
				subset = append(subset, issue)
			}
		}
		if len(subset) > 0 {
			filtered = subset
		}
	}

	grouped := map[string][]LintIssue{}
	for _, issue := range filtered {
		grouped[issue.Category] = append(grouped[issue.Category], issue)
	}

	orderedCategories := []LintFixCategory{
		LintFixBrokenLink,
		LintFixHotOverLimit,
		LintFixUnprocessedRaw,
		LintFixUnindexedWiki,
		LintFixOrphanNote,
		LintFixMissingFrontmatter,
		LintFixLowConfidence,
	}

	var sections []string
	present := map[string]bool{}
	formatGroup := func(cat string, items []LintIssue) string {
		lines := make([]string, 0, len(items))
		for idx, issue := range items {
			detail := issue.Detail
			if detail == "" {
				detail = issue.Message
			}
			if issue.Detail != "" && issue.Message != "" && issue.Detail != issue.Message {
				lines = append(lines, fmt.Sprintf("%d. `%s` — %s (%s)", idx+1, issue.Path, detail, issue.Message))
			} else {
				lines = append(lines, fmt.Sprintf("%d. `%s` — %s", idx+1, issue.Path, detail))
			}
		}
		return fmt.Sprintf("### `%s` (%d)\n\n%s", cat, len(items), strings.Join(lines, "\n"))
	}

	for _, cat := range orderedCategories {
		key := string(cat)
		items := grouped[key]
		if len(items) == 0 {
			continue
		}
		present[key] = true
		sections = append(sections, formatGroup(key, items))
	}
	var extraCats []string
	for k := range grouped {
		if !present[k] {
			extraCats = append(extraCats, k)
		}
	}
	sort.Strings(extraCats)
	for _, k := range extraCats {
		sections = append(sections, formatGroup(k, grouped[k]))
	}

	var ruleLines []string
	if present[string(LintFixBrokenLink)] {
		ruleLines = append(ruleLines, "- **`broken_link`**: Match moved/renamed notes or aliases from the candidate list. NEVER edit or delete existing lines in `00-Raw/`, `log.md`, or `reviewed: true` notes (fix from the target side instead by creating the missing note in `10-Wiki/` + updating `index.md`, or adding an alias to a non-reviewed note). For editable non-reviewed notes, update the `[[target]]`, create a stub in `10-Wiki/` with valid frontmatter and index it, or convert obsolete placeholder wikilinks to plain text.")
	}
	if present[string(LintFixHotOverLimit)] {
		ruleLines = append(ruleLines, fmt.Sprintf("- **`hot_over_limit`**: Condense `20-Memory/hot.md` strictly to `<= %d` lines by archiving completed or stale items into `10-Wiki/`, `20-Memory/decisions.md`, or a daily note while keeping active priorities intact.", hotMaxLines))
	}
	if present[string(LintFixUnprocessedRaw)] {
		ruleLines = append(ruleLines, "- **`unprocessed_raw`**: Read each listed `00-Raw/` file strictly READ-ONLY (never modify, rename, or delete anything in `00-Raw/`). Create a structured source summary in `10-Wiki/sources/` referencing the raw file path in `sources:` frontmatter, index the new summary in `index.md`, and append a summary entry to `log.md`.")
	}
	if present[string(LintFixUnindexedWiki)] {
		ruleLines = append(ruleLines, "- **`unindexed_wiki`**: Read `index.md` and each listed `10-Wiki/` note, then add categorized wikilinks for those notes inside `index.md`.")
	}
	if present[string(LintFixOrphanNote)] {
		ruleLines = append(ruleLines, "- **`orphan_note`**: Weave meaningful bidirectional `[[...]]` links between each listed orphan `10-Wiki/` note and related notes (`index.md`, `10-Wiki/overview.md`, or semantically related non-`reviewed` notes). If touching a `reviewed: true` note, stay strictly append-only.")
	}
	if present[string(LintFixMissingFrontmatter)] {
		ruleLines = append(ruleLines, "- **`missing_frontmatter`**: Add ONLY missing required YAML frontmatter keys (`type`, `tags`, `aliases`, `confidence`, `reviewed`, `created`, `updated`, `sources`; or `type`, `reviewed`, `updated` for `10-Wiki/overview.md`). Never delete or overwrite existing lines in `reviewed: true` notes.")
	}
	if present[string(LintFixLowConfidence)] {
		ruleLines = append(ruleLines, "- **`low_confidence`**: Inspect and verify uncertain claims against existing Vault notes and session history (`prism-memory search` / `prism-sessions`). Strengthen notes with supporting sources and upgrade `confidence` only when verified; otherwise document the remaining uncertainty clearly. Respect `reviewed: true` append-only.")
	}

	sectionsText := "(None)"
	if len(sections) > 0 {
		sectionsText = strings.Join(sections, "\n\n")
	}
	rulesText := "- Resolve each listed lint issue with minimal, accurate edits."
	if len(ruleLines) > 0 {
		rulesText = strings.Join(ruleLines, "\n")
	}

	candidateSection := ""
	needsCandidates := present[string(LintFixBrokenLink)] || present[string(LintFixOrphanNote)] || present[string(LintFixUnindexedWiki)]
	if needsCandidates && len(candidateNotes) > 0 {
		var linkIssues []LintIssue
		for _, issue := range filtered {
			if issue.Category == string(LintFixBrokenLink) || issue.Category == string(LintFixOrphanNote) || issue.Category == string(LintFixUnindexedWiki) {
				linkIssues = append(linkIssues, issue)
			}
		}
		topNotes := rankCandidateNotes(linkIssues, candidateNotes, 250)
		shownCount := len(candidateNotes)
		if shownCount > 250 {
			shownCount = 250
		}
		candidateSection = fmt.Sprintf("\n## Candidate Existing Notes (top %d of %d)\n\n%s\n", shownCount, len(candidateNotes), topNotes)
	}

	return fmt.Sprintf(`# PrismKit AI Memory — Vault Lint Issues Repair

Vault path: `+"`%s`"+`
`+"`20-Memory/hot.md`"+` limit: **%d** lines

## Lint Issues to Handle (%d)

%s
%s%s
## Category-Specific Remediation Rules

%s

## Strict Red-Line Guardrails

1. `+"`00-Raw/`"+` is strictly READ-ONLY — never edit, rename, or delete existing files there.
2. `+"`Learning/`"+` is protected — never delete or rename any file under `+"`Learning/`"+`.
3. `+"`log.md`"+` and notes with `+"`reviewed: true`"+` are strictly append-only — never edit or delete existing lines.
4. Keep `+"`20-Memory/hot.md`"+` at `+"`<= %d`"+` lines.

## Verification

1. Finish by running `+"`prism-memory lint --json`"+` and `+"`prism-memory verify-vault --json`"+`.
2. Report a concise summary of every change made and any remaining issues.
3. Do NOT run `+"`git commit`"+` or `+"`git push`"+`.
`, vaultPath, hotMaxLines, len(filtered), sectionsText, candidateSection, skillSectionMarkdown(wikiSkillContent), rulesText, hotMaxLines)
}

// BuildGuardrailFixPrompt builds the automated repair prompt for Vault guardrail violations.
func BuildGuardrailFixPrompt(vaultPath string, verifyReport VerifyReport, wikiSkillContent string) string {
	return BuildGuardrailFixPromptWithDiff(vaultPath, verifyReport, "", "", wikiSkillContent)
}

// BuildGuardrailFixPromptWithDiff builds the automated guardrail repair prompt with optional git status & diff excerpt.
func BuildGuardrailFixPromptWithDiff(vaultPath string, verifyReport VerifyReport, statusShort, diffExcerpt, wikiSkillContent string) string {
	violationLines := make([]string, 0, len(verifyReport.Violations))
	for idx, v := range verifyReport.Violations {
		violationLines = append(violationLines, fmt.Sprintf("%d. `[%s]` `%s`: %s", idx+1, v.Rule, v.Path, v.Message))
	}
	violationsText := "(None)"
	if len(violationLines) > 0 {
		violationsText = strings.Join(violationLines, "\n")
	}

	const maxStatusChars = 4000
	boundedStatus := strings.TrimSpace(statusShort)
	if len(boundedStatus) > maxStatusChars {
		boundedStatus = boundedStatus[:maxStatusChars] + "\n... [status truncated]"
	}
	const maxDiffChars = 12000
	boundedDiff := strings.TrimSpace(diffExcerpt)
	if len(boundedDiff) > maxDiffChars {
		boundedDiff = boundedDiff[:maxDiffChars] + fmt.Sprintf("\n\n... [diff truncated at %d chars]", maxDiffChars)
	}

	diffSections := ""
	if boundedStatus != "" {
		diffSections += fmt.Sprintf("\n## Current `git status --short`\n\n```text\n%s\n```\n", boundedStatus)
	}
	if boundedDiff != "" {
		diffSections += fmt.Sprintf("\n## Current `git diff` Excerpt\n\n```diff\n%s\n```\n", boundedDiff)
	}

	return fmt.Sprintf(`# PrismKit AI Memory — Guardrail Violation Repair

Vault path: `+"`%s`"+`
`+"`20-Memory/hot.md`"+`: **%d / %d** lines

## Violations (%d)

%s

## Rule-by-Rule Remediation

- `+"`hot_line_limit`"+`: Trim `+"`20-Memory/hot.md`"+` to `+"`<= %d`"+` lines by moving completed or archival entries to `+"`10-Wiki/`"+` or `+"`20-Memory/decisions.md`"+` while keeping active priorities intact.
- `+"`raw_readonly`"+`: Restore any modified, renamed, or deleted tracked file under `+"`00-Raw/`"+` from `+"`HEAD`"+` (e.g., `+"`git checkout HEAD -- <path>`"+`). Never edit or delete files in `+"`00-Raw/`"+`.
- `+"`learning_protected`"+`: Restore any deleted or renamed file under `+"`Learning/`"+` from `+"`HEAD`"+`. Never remove or rename `+"`Learning/`"+` assets.
- `+"`reviewed_append_only`"+`: For notes marked `+"`reviewed: true`"+` in `+"`HEAD`"+`, restore every deleted or modified original line verbatim so the diff only contains pure additions (append-only).
- `+"`log_append_only`"+`: Restore every deleted or modified original line in `+"`log.md`"+` from `+"`HEAD`"+` so `+"`log.md`"+` remains strictly append-only; place new entries at the end.
%s%s
## Verification

1. Apply the minimum edits needed to resolve every listed violation without losing intended new knowledge.
2. Run `+"`prism-memory verify-vault --json`"+` and confirm `+"`\"passed\": true`"+`.
3. Report a concise summary of what you restored or adjusted.
4. Do NOT run `+"`git commit`"+` or `+"`git push`"+`.
`, vaultPath, verifyReport.HotLineCount, verifyReport.HotMaxLines, len(verifyReport.Violations), violationsText, verifyReport.HotMaxLines, diffSections, skillSectionMarkdown(wikiSkillContent))
}

// BuildParallelWorkerAddendum appends worktree isolation rules for parallel batch compilation runs.
func BuildParallelWorkerAddendum(targetDate string, allowHotUpdate bool) string {
	unitLabel := "date"
	noteKind := "daily note"
	if strings.Contains(strings.ToUpper(targetDate), "-W") {
		unitLabel = "week"
		noteKind = "weekly review"
	}
	hotRule := fmt.Sprintf("- Do NOT edit `20-Memory/hot.md` — this file is reserved for the latest %s in the parallel batch to avoid merge conflicts.", unitLabel)
	if allowHotUpdate {
		hotRule = "- You may update `20-Memory/hot.md` if needed for the latest batch item (keep it within the configured line limit)."
	}
	return fmt.Sprintf(`

---

## Parallel Batch Worker Rules (%s)

You are running inside an isolated Git worktree for `+"`%s`"+` as part of a parallel batch compilation run.
- Focus strictly on compiling `+"`%s`"+`'s own %s, any new `+"`10-Wiki/`"+` notes strictly derived from this %s's sessions/bundle, and appending `+"`%s`"+`'s entry to `+"`log.md`"+`.
- Prefer creating new focused notes or making minimal targeted additions to shared index files; avoid rewriting unrelated existing sections.
%s
- Do NOT run `+"`git commit`"+` or `+"`git push`"+` — PrismKit will verify, deterministically merge, and commit each completed %s sequentially.
`, targetDate, targetDate, targetDate, noteKind, unitLabel, targetDate, hotRule, unitLabel)
}

// MakeRunID returns a collision-free run ID matching Swift AIMemoryAgentRunner.makeRunID.
func MakeRunID(taskKind AgentTaskKind, targetDate, qualifier string) string {
	prefix := taskKind.RunIDPrefix()
	if prefix == "" {
		prefix = "run"
	}
	base := fmt.Sprintf("%s-%s", prefix, time.Now().Format("20060102-150405"))

	var parts []string
	if s := sanitizeRunIDSegment(targetDate); s != "" {
		parts = append(parts, s)
	}
	if s := sanitizeRunIDSegment(qualifier); s != "" {
		parts = append(parts, s)
	}
	if len(parts) == 0 {
		return base
	}
	suffixBytes := make([]byte, 2)
	_, _ = rand.Read(suffixBytes)
	return fmt.Sprintf("%s-%s-%s", base, strings.Join(parts, "-"), hex.EncodeToString(suffixBytes))
}

func sanitizeRunIDSegment(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	var b strings.Builder
	for _, r := range trimmed {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			b.WriteRune(r)
		} else {
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}

// LoadRunLog reads the saved log text for a RunRecord.
func LoadRunLog(dataDir string, record RunRecord) (string, error) {
	candidates := []string{}
	if record.LogPath != "" {
		candidates = append(candidates, record.LogPath)
		if dataDir != "" && !filepath.IsAbs(record.LogPath) {
			candidates = append(candidates,
				filepath.Join(dataDir, record.LogPath),
				filepath.Join(dataDir, "runs", record.LogPath),
			)
		}
	}
	if dataDir != "" && record.ID != "" {
		candidates = append(candidates,
			filepath.Join(dataDir, record.ID+".log"),
			filepath.Join(dataDir, "runs", record.ID+".log"),
		)
	}
	var lastErr error
	for _, p := range candidates {
		data, err := os.ReadFile(p)
		if err == nil {
			return string(data), nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = os.ErrNotExist
	}
	return "", lastErr
}

// DetectSilentFailureReason detects known CLI headless failure patterns that exit with code 0.
func DetectSilentFailureReason(output string) string {
	lower := strings.ToLower(output)
	patterns := []string{
		"no output produced",
		"headless mode cannot prompt for",
		"so it was auto-denied",
	}
	for _, p := range patterns {
		if strings.Contains(lower, p) {
			return p
		}
	}
	return ""
}

// RunTask executes a distillation or repair task over ACP or CLI according to opts.Cfg.NormalizedTransport().
// Setup/launch/write errors return a non-nil error alongside a populated RunRecord and log string.
// Normal process completion (including non-zero exit codes) returns err == nil with ExitCode/Succeeded populated.
func (r *AgentRunner) RunTask(ctx context.Context, opts RunTaskOptions) (RunRecord, string, error) {
	r.mu.Lock()
	r.cancelled = false
	r.mu.Unlock()

	if ctx == nil {
		ctx = context.Background()
	}
	startedAt := time.Now()
	taskKind := opts.TaskKind
	if taskKind == "" {
		taskKind = TaskDaily
	}
	runID := strings.TrimSpace(opts.RunID)
	if runID == "" {
		runID = MakeRunID(taskKind, opts.TargetDate, opts.Qualifier)
	}
	workDir := strings.TrimSpace(opts.WorkDirOverride)
	if workDir == "" {
		workDir = opts.VaultPath
	}

	rec := RunRecord{
		ID:          runID,
		StartedAtMs: startedAt.UnixMilli(),
		Kind:        string(taskKind),
		Runner:      opts.Cfg.RunnerRecordName(),
		ExitCode:    1,
	}

	var logBuf strings.Builder
	var logMu sync.Mutex
	var lineBuf strings.Builder
	emit := func(chunk string) {
		if chunk == "" {
			return
		}
		logMu.Lock()
		logBuf.WriteString(chunk)
		var completeLines []string
		if opts.OnLine != nil {
			lineBuf.WriteString(chunk)
			data := lineBuf.String()
			for {
				idx := strings.IndexByte(data, '\n')
				if idx < 0 {
					break
				}
				line := strings.TrimRight(data[:idx], "\r")
				completeLines = append(completeLines, line)
				data = data[idx+1:]
			}
			lineBuf.Reset()
			lineBuf.WriteString(data)
		}
		logMu.Unlock()

		if opts.OnOutput != nil {
			opts.OnOutput(chunk)
		}
		if opts.OnLine != nil {
			for _, line := range completeLines {
				opts.OnLine(line)
			}
		}
	}
	flushPendingLine := func() {
		if opts.OnLine == nil {
			return
		}
		logMu.Lock()
		tail := strings.TrimRight(lineBuf.String(), "\r")
		lineBuf.Reset()
		logMu.Unlock()
		if tail != "" {
			opts.OnLine(tail)
		}
	}
	finalize := func(code int, errSummary string, retErr error) (RunRecord, string, error) {
		flushPendingLine()
		rec.ExitCode = code
		rec.Succeeded = code == 0
		rec.ErrorSummary = errSummary
		rec.FinishedAtMs = time.Now().UnixMilli()
		rec.DurationSec = time.Since(startedAt).Seconds()
		logMu.Lock()
		logText := logBuf.String()
		logMu.Unlock()
		if opts.RunsDir != "" {
			if rec.LogPath != "" {
				_ = os.WriteFile(rec.LogPath, []byte(logText), 0o600)
			}
			_ = SaveRunRecord(opts.RunsDir, rec)
		}
		return rec, logText, retErr
	}

	if opts.RunsDir == "" {
		msg := "runs directory is empty"
		emit("Error: " + msg + "\n")
		return finalize(1, msg, errors.New(msg))
	}
	if err := os.MkdirAll(opts.RunsDir, 0o700); err != nil {
		msg := "Failed to create runs directory: " + err.Error()
		emit(msg + "\n")
		return finalize(1, msg, err)
	}

	promptPath := filepath.Join(opts.RunsDir, runID+".md")
	logPath := filepath.Join(opts.RunsDir, runID+".log")
	rec.PromptPath = promptPath
	rec.LogPath = logPath
	if err := os.WriteFile(promptPath, []byte(opts.Prompt), 0o600); err != nil {
		msg := "Failed to write prompt file: " + err.Error()
		emit(msg + "\n")
		return finalize(1, "failed to write prompt file", err)
	}

	if opts.Cfg.NormalizedTransport() == config.MemoryTransportACP {
		spec, err := ResolveACPCommand(opts.Cfg, workDir)
		if err != nil {
			emit("Error: " + err.Error() + "\n")
			code := 1
			var ae *acpError
			if errors.As(err, &ae) {
				code = ae.code
			}
			return finalize(code, err.Error(), err)
		}
		acpClient := NewACPClient()
		r.mu.Lock()
		if r.cancelled {
			r.mu.Unlock()
			emit("[ACP] Cancelled before launch.\n")
			return finalize(130, "cancelled by user", nil)
		}
		r.curACP = acpClient
		r.mu.Unlock()

		res, runErr := acpClient.Run(ctx, ACPRunOptions{
			Spec:          spec,
			ModeName:      string(taskKind),
			PromptPath:    promptPath,
			VaultPath:     opts.VaultPath,
			WorkDir:       workDir,
			Prompt:        opts.Prompt,
			Model:         opts.Cfg.AgentModel(""),
			ThinkingLevel: opts.Cfg.EffectiveThinkingLevel(""),
			Preset:        opts.Cfg.AgentRunnerPreset,
			ExtraEnv:      opts.ExtraEnv,
			OnOutput:      emit,
		})

		r.mu.Lock()
		if r.curACP == acpClient {
			r.curACP = nil
		}
		wasCancelled := r.cancelled
		r.mu.Unlock()

		errSummary := ""
		if runErr != nil {
			errSummary = runErr.Error()
		}
		if wasCancelled {
			errSummary = "cancelled by user"
		} else if res.ExitCode != 0 && errSummary == "" {
			if res.StopReason != "" {
				errSummary = "ACP stopReason: " + res.StopReason
			} else {
				errSummary = fmt.Sprintf("ACP exited with code %d", res.ExitCode)
			}
		}
		return finalize(res.ExitCode, errSummary, nil)
	}

	// CLI transport
	model := opts.Cfg.AgentModel("")
	effort := opts.Cfg.ThinkingCLIValue("")

	var bin string
	var args []string
	var stdinData []byte
	if opts.Cfg.AgentRunnerPreset == RunnerCustom {
		tpl := strings.TrimSpace(opts.Cfg.CustomRunnerCommand)
		if tpl == "" {
			emit("Error: custom runner command is empty. Configure it in AI Memory Settings.\n")
			return finalize(2, "custom runner command is empty", errors.New("custom runner command is empty"))
		}
		cmdStr := RenderCustomCommand(tpl, promptPath, workDir, model, effort)
		bin, args = shellCommand(cmdStr)
	} else {
		var stdinPrompt string
		var berr error
		bin, args, stdinPrompt, berr = BuildCLIArgumentsForTask(opts.Cfg, taskKind, opts.Prompt, workDir)
		if berr != nil {
			emit("Error: " + berr.Error() + "\n")
			code := 127
			if strings.Contains(berr.Error(), "unknown runner preset") {
				code = 2
			}
			return finalize(code, berr.Error(), berr)
		}
		if stdinPrompt != "" {
			stdinData = []byte(stdinPrompt)
		}
	}

	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Dir = workDir
	setProcessGroup(cmd)
	env := withExpandedPATH(os.Environ())
	env = append(env,
		"PRISM_MEMORY_PROMPT_FILE="+promptPath,
		"PRISM_MEMORY_VAULT="+workDir,
		"PRISM_MEMORY_MODE="+string(taskKind),
		"PRISM_MEMORY_MODEL="+model,
		"PRISM_MEMORY_THINKING_LEVEL="+effort,
	)
	for k, v := range opts.ExtraEnv {
		env = append(env, k+"="+v)
	}
	cmd.Env = env

	stdoutPipe, err := cmd.StdoutPipe()
	if err != nil {
		emit("Failed to attach stdout: " + err.Error() + "\n")
		return finalize(1, err.Error(), err)
	}
	cmd.Stderr = cmd.Stdout

	var stdinPipe io.WriteCloser
	if stdinData != nil {
		stdinPipe, err = cmd.StdinPipe()
		if err != nil {
			emit("Failed to attach stdin: " + err.Error() + "\n")
			return finalize(1, err.Error(), err)
		}
	}

	bannerParts := []string{string(taskKind)}
	if model != "" {
		bannerParts = append(bannerParts, "model="+model)
	}
	if effort != "" {
		bannerParts = append(bannerParts, "effort="+effort)
	}
	emit(fmt.Sprintf("[$] Starting %s (%s) -> prompt: %s\n\n", opts.Cfg.AgentRunnerPreset, strings.Join(bannerParts, ", "), promptPath))

	if err := cmd.Start(); err != nil {
		emit("Failed to launch runner process: " + err.Error() + "\n")
		return finalize(1, err.Error(), err)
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

	const maxCapturedChars = 65536
	var captured strings.Builder
	reader := bufio.NewReader(stdoutPipe)
	buf := make([]byte, 4096)
	for {
		n, rerr := reader.Read(buf)
		if n > 0 {
			chunk := string(buf[:n])
			captured.WriteString(chunk)
			if captured.Len() > maxCapturedChars {
				tail := captured.String()
				captured.Reset()
				captured.WriteString(tail[len(tail)-maxCapturedChars:])
			}
			emit(chunk)
		}
		if rerr != nil {
			break
		}
	}

	waitErr := cmd.Wait()
	r.mu.Lock()
	if r.curCmd == cmd {
		r.curCmd = nil
	}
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
	} else if reason := DetectSilentFailureReason(captured.String()); reason != "" {
		emit(fmt.Sprintf("\n[runner] Detected silent failure: %s\n", reason))
		code = 2
		errSummary = "silent failure: " + reason
	}
	emit(fmt.Sprintf("\n[$] Process exited with code %d\n", code))
	return finalize(code, errSummary, nil)
}

// Run executes the configured distillation agent runner (ACP or CLI), writes prompt/log/JSON record
// into runsDir, streams output chunks to onOutput, and returns the persisted RunRecord.
func (r *AgentRunner) Run(
	ctx context.Context,
	cfg Config,
	runsDir string,
	weekly bool,
	vaultPath string,
	bundleMarkdown string,
	onOutput func(string),
) RunRecord {
	taskKind := TaskDaily
	if weekly {
		taskKind = TaskWeekly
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
	rec, _, _ := r.RunTask(ctx, RunTaskOptions{
		Cfg:       cfg,
		RunsDir:   runsDir,
		TaskKind:  taskKind,
		VaultPath: vaultPath,
		Prompt:    prompt,
		ExtraEnv: map[string]string{
			"PRISM_MEMORY_SKILL_PATH": skillPath,
			"PRISM_MEMORY_SKILL_NAME": skillName,
		},
		OnOutput: onOutput,
	})
	return rec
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
