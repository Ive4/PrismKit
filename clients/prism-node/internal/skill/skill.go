// SPDX-License-Identifier: MIT
package skill

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

const (
	// SkillName is the canonical installed skill directory name for sessions.
	SkillName = "ai-session-digest"

	// SkillNameMemory is the canonical installed skill directory name for AI Memory.
	SkillNameMemory = "ai-memory-wiki"

	// SkillMarkdown is the cross-platform SKILL.md content (matching Mac AISessionSkillInstaller.swift).
	SkillMarkdown = `---
name: ai-session-digest
description: Search, inspect, and hand off cross-tool and cross-device AI coding sessions indexed by PrismKit AI Sessions Hub using 3-layer progressive disclosure (` + "`digest` -> `outline` -> `excerpt`/`handoff`" + `).
---

# AI Session Digest (` + "`prism-sessions`" + `)

Use the ` + "`prism-sessions`" + ` CLI (zero MCP schema overhead) to recall prior decisions, code edits, debugging trails, and cross-device work without loading full transcripts into context.

## 3-Layer Progressive Disclosure Workflow

1. **L1 — Digest (Search & rank matches, ~140-char snippets)**
   ` + "```bash" + `
   prism-sessions digest "<keywords>" --limit 10 --json
   ` + "```" + `
   Optional filters: ` + "`--tool codex,claude`" + `, ` + "`--node <node_id>`" + `, ` + "`--project <name>`" + `, ` + "`--days 7`" + `, ` + "`--no-flush`" + `.

2. **L2 — Outline (Turn-by-turn previews & touched files)**
   ` + "```bash" + `
   prism-sessions outline "<global_id>" --json
   ` + "```" + `

3. **L3 — Excerpt or Handoff (Exact turns or continuation brief)**
   ` + "```bash" + `
   prism-sessions excerpt "<global_id>" --from 1 --to 4 --max-chars 6000 --json
   prism-sessions handoff "<global_id>" --last-turns 4 --json
   ` + "```" + `

## Other Commands

- ` + "`prism-sessions status --json`" + ` — index count, gateway port, and tool breakdown
- ` + "`prism-sessions sync --json`" + ` — trigger immediate local + remote node sync
- ` + "`prism-sessions install-cli`" + ` / ` + "`prism-sessions install-skill`" + ` — reinstall CLI wrapper or skill file
`

	// SkillMarkdownMemory is the cross-platform ai-memory-wiki SKILL.md content (matching Mac AIMemorySkillInstaller.swift).
	SkillMarkdownMemory = `---
name: ai-memory-wiki
description: Read, search, stage proposals, lint, prepare daily/weekly distillation bundles, and enforce red-line guardrails on the local LLM Wiki Vault via the ` + "`prism-memory`" + ` CLI.
---

# AI Memory & LLM Wiki (` + "`prism-memory`" + `)

Use the ` + "`prism-memory`" + ` CLI (zero MCP schema overhead) to work with the local LLM Wiki Vault safely and with minimal tokens. The Vault's Markdown files remain the single source of truth; PrismKit manages the derived CJK FTS5 index, wikilink graph, Staging Inbox, session watermarks, deterministic linter, and Git guardrails.

## Progressive Disclosure Read Workflow

1. **L0 — Context (profile, hot memory, project decisions, overview)**
   ` + "```bash" + `
   prism-memory context --project "<name>" --max-chars 6000 --json
   ` + "```" + `

2. **L1 — Search (SQLite FTS5 + CJK bigrams)**
   ` + "```bash" + `
   prism-memory search "<keywords>" --layer wiki --limit 10 --json
   ` + "```" + `
   Optional filters: ` + "`--layer wiki|memory|learning|raw|templates|root`" + `, ` + "`--type <note_type>`" + `, ` + "`--tag <tag>`" + `, ` + "`--reviewed true|false`" + `.

3. **L2/L3 — Exact Note & Wikilink Graph**
   ` + "```bash" + `
   prism-memory get "<path_or_alias>" --max-chars 20000 --json
   prism-memory links "<path_or_alias>" --json
   ` + "```" + `

## Frictionless Capture (Staging Inbox)

Never mutate the Vault during routine coding tasks when capturing a quick fact, decision, or bug lesson. Stage it into the inbox instead:

` + "```bash" + `
prism-memory propose --kind fact|decision|troubleshooting|idea|concept|entity --title "<title>" --content "<content>" --why "<reason>" --project "<name>" --session "<global_id>" --json
` + "```" + `

Place ` + "`--`" + ` before positional arguments if a value starts with ` + "`-`" + `.

## Daily & Weekly Compilation Workflow

1. **Prepare deterministic bundle** (sessions since watermark + pending inbox + unprocessed ` + "`00-Raw/`" + ` + zero-token lint):
   ` + "```bash" + `
   prism-memory prepare-daily --json
   prism-memory prepare-weekly --days 7 --json
   ` + "```" + `
2. **Drill down selectively** using ` + "`prism-sessions outline <global_id> --json`" + ` and ` + "`prism-sessions excerpt <global_id> --from 1 --to 6 --json`" + `.
3. **Compile edits in the Vault** following ` + "`<vault>/AGENTS.md`" + `.
4. **Enforce hard guardrails** (` + "`00-Raw/`" + ` read-only, ` + "`Learning/`" + ` protected, ` + "`reviewed: true`" + ` append-only, ` + "`hot.md`" + ` line limit, ` + "`log.md`" + ` append-only):
   ` + "```bash" + `
   prism-memory verify-vault --json
   ` + "```" + `
5. **Commit & advance watermark** only after verification passes:
   ` + "```bash" + `
   prism-memory commit-daily --mark-inbox-applied --message "daily: distill YYYY-MM-DD" --json
   ` + "```" + `
   Add ` + "`--push`" + ` only when syncing to remote.

## Maintenance Commands

- ` + "`prism-memory status --json`" + `
- ` + "`prism-memory reindex [--full] --json`" + `
- ` + "`prism-memory lint --json`" + `
- ` + "`prism-memory inbox list [--status pending|applied|discarded|all] --json`" + `
- ` + "`prism-memory inbox update <id> [--title ...] [--content ...] [--target ...] --json`" + `
- ` + "`prism-memory diff --json`" + `
- ` + "`prism-memory runs [--limit N] --json`" + `
- ` + "`prism-memory install-cli`" + ` / ` + "`prism-memory install-skill`" + `
`
)

// DirStatus reports installation and freshness status for a single skill directory.
type DirStatus struct {
	Dir       string `json:"dir"`
	Path      string `json:"path"`
	Installed bool   `json:"installed"`
	UpToDate  bool   `json:"up_to_date"`
}

// Options parameterizes installation paths and target OS for clean testing.
type Options struct {
	HomeDir      string
	LocalAppData string
	GOOS         string
}

func (o Options) normalized() (homeDir, localAppData, goos string, err error) {
	goos = strings.TrimSpace(o.GOOS)
	if goos == "" {
		goos = runtime.GOOS
	}
	homeDir = strings.TrimSpace(o.HomeDir)
	if homeDir == "" {
		homeDir, err = os.UserHomeDir()
		if err != nil {
			return "", "", "", fmt.Errorf("resolve home directory: %w", err)
		}
	}
	localAppData = strings.TrimSpace(o.LocalAppData)
	if localAppData == "" && goos == "windows" {
		if env := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); env != "" && strings.TrimSpace(o.HomeDir) == "" {
			localAppData = env
		} else {
			localAppData = filepath.Join(homeDir, "AppData", "Local")
		}
	}
	return homeDir, localAppData, goos, nil
}

// DefaultExecutablePath resolves the current prism-node executable path.
func DefaultExecutablePath() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", fmt.Errorf("resolve executable path: %w", err)
	}
	if resolved, rerr := filepath.EvalSymlinks(exe); rerr == nil && resolved != "" {
		return resolved, nil
	}
	return exe, nil
}

// PrimaryCLIPath returns the canonical CLI wrapper path for the current OS.
func PrimaryCLIPath(homeDir, localAppData string) (string, error) {
	return PrimaryCLIPathWithOptions(Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// PrimaryCLIPathWithOptions returns the primary CLI wrapper path for the specified options.
func PrimaryCLIPathWithOptions(opts Options) (string, error) {
	homeDir, localAppData, goos, err := opts.normalized()
	if err != nil {
		return "", err
	}
	if goos == "windows" {
		return filepath.Join(localAppData, "PrismNode", "bin", "prism-sessions.cmd"), nil
	}
	return filepath.Join(homeDir, ".local", "bin", "prism-sessions"), nil
}

// SkillPaths returns all target SKILL.md paths for the given home directory.
func SkillPaths(homeDir string) ([]string, error) {
	home, _, _, err := (Options{HomeDir: homeDir}).normalized()
	if err != nil {
		return nil, err
	}
	return []string{
		filepath.Join(home, ".agents", "skills", SkillName, "SKILL.md"),
		filepath.Join(home, ".gemini", "config", "skills", SkillName, "SKILL.md"),
	}, nil
}

// IsCLIInstalled reports whether the prism-sessions CLI wrapper is installed.
func IsCLIInstalled(homeDir, localAppData string) bool {
	return IsCLIInstalledWithOptions(Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// IsCLIInstalledWithOptions reports whether the CLI wrapper is installed for the given options.
func IsCLIInstalledWithOptions(opts Options) bool {
	_, _, goos, err := opts.normalized()
	if err != nil {
		return false
	}
	p, err := PrimaryCLIPathWithOptions(opts)
	if err != nil {
		return false
	}
	info, err := os.Stat(p)
	if err != nil || info.IsDir() {
		return false
	}
	if goos != "windows" && runtime.GOOS != "windows" {
		return info.Mode()&0o111 != 0
	}
	return true
}

// IsSkillInstalled reports whether every target SKILL.md file exists.
func IsSkillInstalled(homeDir string) bool {
	paths, err := SkillPaths(homeDir)
	if err != nil || len(paths) == 0 {
		return false
	}
	for _, p := range paths {
		info, serr := os.Stat(p)
		if serr != nil || info.IsDir() {
			return false
		}
	}
	return true
}

// InstallCLI writes the platform-appropriate prism-sessions CLI wrapper.
func InstallCLI(executablePath, homeDir, localAppData string) ([]string, error) {
	return InstallCLIWithOptions(executablePath, Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// InstallCLIWithOptions writes the CLI wrapper using explicit options.
func InstallCLIWithOptions(executablePath string, opts Options) ([]string, error) {
	homeDir, localAppData, goos, err := opts.normalized()
	if err != nil {
		return nil, err
	}
	exe := strings.TrimSpace(executablePath)
	if exe == "" {
		exe, err = DefaultExecutablePath()
		if err != nil {
			return nil, err
		}
	}

	if goos == "windows" {
		script := formatWindowsCmdWrapper(exe)
		primary := filepath.Join(localAppData, "PrismNode", "bin", "prism-sessions.cmd")
		if err := writeFileAtomic(primary, []byte(script), 0o755); err != nil {
			return nil, err
		}
		installed := []string{primary}
		localBinDir := filepath.Join(homeDir, ".local", "bin")
		if info, serr := os.Stat(localBinDir); serr == nil && info.IsDir() {
			secondary := filepath.Join(localBinDir, "prism-sessions.cmd")
			if err := writeFileAtomic(secondary, []byte(script), 0o755); err != nil {
				return installed, err
			}
			installed = append(installed, secondary)
		}
		return installed, nil
	}

	script := formatPOSIXWrapper(exe)
	target := filepath.Join(homeDir, ".local", "bin", "prism-sessions")
	if err := writeFileAtomic(target, []byte(script), 0o755); err != nil {
		return nil, err
	}
	return []string{target}, nil
}

// InstallSkill writes ai-session-digest SKILL.md to all standard skill directories.
func InstallSkill(homeDir string) ([]string, error) {
	paths, err := SkillPaths(homeDir)
	if err != nil {
		return nil, err
	}
	data := []byte(SkillMarkdown)
	for _, p := range paths {
		if err := writeFileAtomic(p, data, 0o644); err != nil {
			return nil, err
		}
	}
	return paths, nil
}

// InstallAll installs both the prism-sessions CLI wrapper and ai-session-digest Skill files.
func InstallAll(executablePath, homeDir, localAppData string) (cliPaths []string, skillPaths []string, err error) {
	return InstallAllWithOptions(executablePath, Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// InstallAllWithOptions installs CLI and Skill using explicit options.
func InstallAllWithOptions(executablePath string, opts Options) (cliPaths []string, skillPaths []string, err error) {
	cliPaths, err = InstallCLIWithOptions(executablePath, opts)
	if err != nil {
		return nil, nil, err
	}
	homeDir, _, _, err := opts.normalized()
	if err != nil {
		return cliPaths, nil, err
	}
	skillPaths, err = InstallSkill(homeDir)
	if err != nil {
		return cliPaths, nil, err
	}
	return cliPaths, skillPaths, nil
}

func formatPOSIXWrapper(executablePath string) string {
	return formatPOSIXSubcommandWrapper(executablePath, "sessions")
}

func formatPOSIXSubcommandWrapper(executablePath, subcmd string) string {
	escaped := strings.ReplaceAll(executablePath, "'", `'\''`)
	return fmt.Sprintf("#!/bin/sh\n# Installed by PrismNode AI Hub\nexec '%s' %s \"$@\"\n", escaped, subcmd)
}

func formatWindowsCmdWrapper(executablePath string) string {
	return formatWindowsSubcommandCmdWrapper(executablePath, "sessions")
}

func formatWindowsSubcommandCmdWrapper(executablePath, subcmd string) string {
	// Escape any double quotes defensively, though Windows file paths do not contain them.
	safe := strings.ReplaceAll(executablePath, `"`, `""`)
	return fmt.Sprintf("@echo off\r\nrem Installed by PrismNode AI Hub\r\n\"%s\" %s %%*\r\n", safe, subcmd)
}

// Memory CLI & Skill installers.

// PrimaryMemoryCLIPath returns the canonical prism-memory CLI wrapper path for the current OS.
func PrimaryMemoryCLIPath(homeDir, localAppData string) (string, error) {
	return PrimaryMemoryCLIPathWithOptions(Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// PrimaryMemoryCLIPathWithOptions returns the primary prism-memory CLI wrapper path.
func PrimaryMemoryCLIPathWithOptions(opts Options) (string, error) {
	homeDir, localAppData, goos, err := opts.normalized()
	if err != nil {
		return "", err
	}
	if goos == "windows" {
		return filepath.Join(localAppData, "PrismNode", "bin", "prism-memory.cmd"), nil
	}
	return filepath.Join(homeDir, ".local", "bin", "prism-memory"), nil
}

// MemorySkillPaths returns all target ai-memory-wiki SKILL.md paths for the given home directory.
func MemorySkillPaths(homeDir string) ([]string, error) {
	return skillPathsFor(SkillNameMemory, homeDir)
}

func skillPathsFor(skillName, homeDir string) ([]string, error) {
	home, _, _, err := (Options{HomeDir: homeDir}).normalized()
	if err != nil {
		return nil, err
	}
	return []string{
		filepath.Join(home, ".agents", "skills", skillName, "SKILL.md"),
		filepath.Join(home, ".gemini", "config", "skills", skillName, "SKILL.md"),
	}, nil
}

// IsMemoryCLIInstalled reports whether the prism-memory CLI wrapper is installed.
func IsMemoryCLIInstalled(homeDir, localAppData string) bool {
	return IsMemoryCLIInstalledWithOptions(Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// IsMemoryCLIInstalledWithOptions reports whether the prism-memory CLI wrapper is installed.
func IsMemoryCLIInstalledWithOptions(opts Options) bool {
	_, _, goos, err := opts.normalized()
	if err != nil {
		return false
	}
	p, err := PrimaryMemoryCLIPathWithOptions(opts)
	if err != nil {
		return false
	}
	info, err := os.Stat(p)
	if err != nil || info.IsDir() {
		return false
	}
	if goos != "windows" && runtime.GOOS != "windows" {
		return info.Mode()&0o111 != 0
	}
	return true
}

// IsMemorySkillInstalled reports whether every ai-memory-wiki SKILL.md target exists.
func IsMemorySkillInstalled(homeDir string) bool {
	paths, err := MemorySkillPaths(homeDir)
	if err != nil || len(paths) == 0 {
		return false
	}
	for _, p := range paths {
		info, serr := os.Stat(p)
		if serr != nil || info.IsDir() {
			return false
		}
	}
	return true
}

// InstallMemoryCLI writes the platform-appropriate prism-memory CLI wrapper.
func InstallMemoryCLI(executablePath, homeDir, localAppData string) ([]string, error) {
	return InstallMemoryCLIWithOptions(executablePath, Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// InstallMemoryCLIWithOptions writes the prism-memory CLI wrapper using explicit options.
func InstallMemoryCLIWithOptions(executablePath string, opts Options) ([]string, error) {
	homeDir, localAppData, goos, err := opts.normalized()
	if err != nil {
		return nil, err
	}
	exe := strings.TrimSpace(executablePath)
	if exe == "" {
		exe, err = DefaultExecutablePath()
		if err != nil {
			return nil, err
		}
	}

	if goos == "windows" {
		script := formatWindowsSubcommandCmdWrapper(exe, "memory")
		primary := filepath.Join(localAppData, "PrismNode", "bin", "prism-memory.cmd")
		if err := writeFileAtomic(primary, []byte(script), 0o755); err != nil {
			return nil, err
		}
		installed := []string{primary}
		localBinDir := filepath.Join(homeDir, ".local", "bin")
		if info, serr := os.Stat(localBinDir); serr == nil && info.IsDir() {
			secondary := filepath.Join(localBinDir, "prism-memory.cmd")
			if err := writeFileAtomic(secondary, []byte(script), 0o755); err != nil {
				return installed, err
			}
			installed = append(installed, secondary)
		}
		return installed, nil
	}

	script := formatPOSIXSubcommandWrapper(exe, "memory")
	target := filepath.Join(homeDir, ".local", "bin", "prism-memory")
	if err := writeFileAtomic(target, []byte(script), 0o755); err != nil {
		return nil, err
	}
	return []string{target}, nil
}

// InstallMemorySkill writes ai-memory-wiki SKILL.md to all standard skill directories.
func InstallMemorySkill(homeDir string) ([]string, error) {
	paths, err := MemorySkillPaths(homeDir)
	if err != nil {
		return nil, err
	}
	data := []byte(SkillMarkdownMemory)
	for _, p := range paths {
		if err := writeFileAtomic(p, data, 0o644); err != nil {
			return nil, err
		}
	}
	return paths, nil
}

// InstallAllMemory installs both prism-memory CLI and ai-memory-wiki Skill files.
func InstallAllMemory(executablePath, homeDir, localAppData string) (cliPaths []string, skillPaths []string, err error) {
	return InstallAllMemoryWithOptions(executablePath, Options{HomeDir: homeDir, LocalAppData: localAppData})
}

// InstallAllMemoryWithOptions installs prism-memory CLI and ai-memory-wiki Skill files with explicit options.
func InstallAllMemoryWithOptions(executablePath string, opts Options) (cliPaths []string, skillPaths []string, err error) {
	cliPaths, err = InstallMemoryCLIWithOptions(executablePath, opts)
	if err != nil {
		return nil, nil, err
	}
	homeDir, _, _, err := opts.normalized()
	if err != nil {
		return cliPaths, nil, err
	}
	skillPaths, err = InstallMemorySkill(homeDir)
	if err != nil {
		return cliPaths, nil, err
	}
	return cliPaths, skillPaths, nil
}

// SkillDirStatuses returns per-directory installation and content freshness status for a skill.
func SkillDirStatuses(skillName, expectedMarkdown, homeDir string) []DirStatus {
	paths, err := skillPathsFor(skillName, homeDir)
	if err != nil {
		return []DirStatus{}
	}
	labels := []string{"~/.agents/skills", "~/.gemini/config/skills"}
	out := make([]DirStatus, 0, len(paths))
	for i, p := range paths {
		label := filepath.Dir(filepath.Dir(p))
		if i < len(labels) {
			label = labels[i]
		}
		st := DirStatus{Dir: label, Path: p}
		data, rerr := os.ReadFile(p)
		if rerr == nil {
			st.Installed = true
			st.UpToDate = strings.TrimSpace(string(data)) == strings.TrimSpace(expectedMarkdown)
		}
		out = append(out, st)
	}
	return out
}

// SessionsSkillStatuses returns per-directory status for ai-session-digest.
func SessionsSkillStatuses(homeDir string) []DirStatus {
	return SkillDirStatuses(SkillName, SkillMarkdown, homeDir)
}

// MemorySkillStatuses returns per-directory status for ai-memory-wiki.
func MemorySkillStatuses(homeDir string) []DirStatus {
	return SkillDirStatuses(SkillNameMemory, SkillMarkdownMemory, homeDir)
}

func writeFileAtomic(path string, content []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return fmt.Errorf("create directory %s: %w", dir, err)
	}
	tmp, err := os.CreateTemp(dir, ".prism-tmp-*")
	if err != nil {
		return fmt.Errorf("create temp file in %s: %w", dir, err)
	}
	tmpName := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpName)
		}
	}()

	if _, err := tmp.Write(content); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("write %s: %w", path, err)
	}
	if err := tmp.Chmod(perm); err != nil && runtime.GOOS != "windows" {
		_ = tmp.Close()
		return fmt.Errorf("chmod %s: %w", path, err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("close %s: %w", path, err)
	}
	if err := os.Rename(tmpName, path); err != nil {
		// On Windows os.Rename fails if target exists in some environments; remove & retry.
		_ = os.Remove(path)
		if rerr := os.Rename(tmpName, path); rerr != nil {
			return fmt.Errorf("install %s: %w", path, rerr)
		}
	}
	cleanup = false
	if runtime.GOOS != "windows" {
		_ = os.Chmod(path, perm)
	}
	return nil
}
